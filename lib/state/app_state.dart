import 'dart:async';

import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';

import '../data/api_client.dart';
import '../data/app_repository.dart';
import '../data/local_repository.dart';
import '../models/app_data.dart';
import '../services/notifications.dart';
import '../services/pengingat_acara.dart';
import '../services/e2e_crypto.dart';

// State terpusat aplikasi: identitas user/guest, daftar room, membership,
// dan isi chat per room. Screens tinggal konsumsi lewat provider.
//
// Ada dua mode yang jalan otomatis:
//  - ONLINE (api disediakan): auth & data lewat REST API Laravel, hasil
//    tetap dicache lokal (offline-first), dan polling tiap 1 detik
//    mengambil pesan baru saat chat dibuka.
//  - OFFLINE (tanpa api, atau API tidak terjangkau): semua in-memory /
//    cache lokal dengan data dummy, persis perilaku versi mock.
class AppState extends ChangeNotifier {
  final AppRepository? _repo;
  // Bukan final: bisa dibuat ulang saat user mengganti alamat server
  // di Pengaturan (misal IP laptop berubah di WiFi kampus).
  ApiClient? _api;

  // Nama parameter publik dipakai agar pemanggil mudah dibaca; field tetap privat.
  AppState({AppRepository? repository, ApiClient? api})
      : _repo = repository, // ignore: prefer_initializing_formals
        _api = api; // ignore: prefer_initializing_formals

  bool _hasSession = false;
  bool _isGuest = false;
  String _displayName = 'User'; // nama tampil (alias)
  String _realName = 'User'; // nama panjang asli (tidak bisa diubah)
  String _nim = ''; // NIM (fix, tidak bisa diubah)
  String _currentUserId = 'me';
  String? _token;

  bool get hasSession => _hasSession;
  bool get isGuest => _isGuest;
  bool get isOnline => _api != null;
  // Akses ke API untuk aksi khusus (pencarian NIM di chat pribadi).
  ApiClient? get api => _api;
  String? get token => _token;
  // Alamat server yang sedang dipakai (untuk tampil di Pengaturan).
  String get serverUrl => _api?.baseUrl ?? '-';
  String get userId => _currentUserId;
  String get displayName => _displayName;
  String get realName => _realName;
  String get nim => _nim;

  // Loading/error state (syarat RPS).
  bool _loadingRooms = false;
  bool get loadingRooms => _loadingRooms;
  bool _offline = false;
  int _gagalBeruntun = 0; // debounce: jangan langsung offline bila 1 request gagal
  bool get offlineMode => _offline;

  List<ChatRoom> _rooms = List.from(DummyData.rooms);
  Set<String> _myRoomIds = {}; // admin = pembuat room
  Set<String> _joinedIds = {};
  final Map<String, List<ChatMessage>> _messagesByRoom = {};
  final Map<String, List<RoomMember>> _membersByRoom = {}; // mock daftar nama
  final Map<String, int> _lastMessageId = {}; // polling ?after=
  final Map<String, int> _unreadByRoom = {}; // pesan belum dibaca per room
  final Map<String, DateTime> _lastSeen = {}; // terakhir dilihat per room
  Map<String, String>? _banner; // popup pesan baru di atas layar
  String? _openRoomId; // room yang sedang dibuka (polling aktif di sini)

  int _seq = 0; // pengaman id biar tidak bentrok
  Timer? _pollTimer;
  Timer? _roomsTimer;
  Timer? _bannerTimer;
  bool _pollInFlight = false;
  bool _roomsRefreshInFlight = false;
  String? _lastRoomsSig; // penanda perubahan daftar room (perf)

  // Chat yang di-pin ditaruh paling atas (urutan lain tidak berubah).
  List<ChatRoom> get rooms {
    if (_pinChat.isEmpty) return List.unmodifiable(_rooms);
    final urut = List<ChatRoom>.of(_rooms);
    urut.sort((a, b) {
      final pa = _pinChat.contains(a.id) ? 0 : 1;
      final pb = _pinChat.contains(b.id) ? 0 : 1;
      return pa.compareTo(pb);
    });
    return List.unmodifiable(urut);
  }

  String? get avatarUrl => _avatarUrl;
  bool dipin(String roomId) => _pinChat.contains(roomId);

  void togglePin(String roomId) {
    if (!_pinChat.remove(roomId)) _pinChat.add(roomId);
    unawaited(_repo?.saveSetting('pin_chat', jsonEncode(_pinChat.toList())));
    notifyListeners();
  }

  List<RoomAcara> acaraFor(String roomId) =>
      _acaraByRoom[roomId] ?? const [];

  Future<void> muatAcara(ChatRoom room) async {
    if (_api == null || _token == null) return;
    try {
      _acaraByRoom[room.id] = await _api!.fetchAcara(_token!, room.id);
      await jadwalkanPengingatAcara(room.id, room.name, _acaraByRoom[room.id]!);
      notifyListeners();
    } on ApiException catch (e) {
      _handleApiError(e);
    }
  }

  // Return false + pesan lewat [salah] kalau server menolak.
  Future<bool> tambahAcara(
    ChatRoom room, {
    required String title,
    required DateTime startsAt,
    String description = '',
    String place = '',
    void Function(String pesan)? salah,
  }) async {
    try {
      final baru = await _api!.tambahAcara(
        _token!,
        room.id,
        title: title,
        startsAt: startsAt,
        description: description,
        place: place,
      );
      (_acaraByRoom[room.id] ??= []).add(baru);
      _acaraByRoom[room.id]!.sort((a, b) => a.startsAt.compareTo(b.startsAt));
      await jadwalkanPengingatAcara(room.id, room.name, _acaraByRoom[room.id]!);
      notifyListeners();
      return true;
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        _handleApiError(e);
      } else if (salah != null) {
        salah(e.message);
      }
      return false;
    }
  }

  Future<bool> hapusAcara(ChatRoom room, RoomAcara acara) async {
    try {
      await _api!.hapusAcara(_token!, acara.id);
    } on ApiException catch (e) {
      _handleApiError(e);
      return false;
    }
    _acaraByRoom[room.id]?.removeWhere((a) => a.id == acara.id);
    await jadwalkanPengingatAcara(room.id, room.name, _acaraByRoom[room.id] ?? []);
    notifyListeners();
    return true;
  }

  Future<bool> unggahAvatar(Uint8List bytes, String nama) async {
    if (_api == null || _token == null) return false;
    try {
      _avatarUrl = await _api!.unggahAvatar(_token!, bytes, nama);
      notifyListeners();
      return true;
    } on ApiException catch (e) {
      _handleApiError(e);
      rethrow;
    }
  }
  Map<String, String>? get banner => _banner;
  int unreadFor(String roomId) => _unreadByRoom[roomId] ?? 0;

  // Pengaturan tampilan & notifikasi (disimpan lokal).
  ThemeMode _themeMode = ThemeMode.system;
  ThemeMode get themeMode => _themeMode;
  bool _notifEnabled = true;
  bool get notifEnabled => _notifEnabled;

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    unawaited(_repo?.saveSetting(LocalRepository.themeKey, mode.name));
    notifyListeners();
  }

  void setNotifEnabled(bool aktif) {
    _notifEnabled = aktif;
    unawaited(_repo?.saveSetting(LocalRepository.notifKey, aktif ? '1' : '0'));
    notifyListeners();
  }

  // Ganti alamat server (misal IP laptop berubah di WiFi kampus).
  // Return false bila alamat tidak valid. Sesi lama diakhiri supaya
  // user login ulang ke server baru.
  Future<bool> setServerUrl(String url) async {
    var u = url.trim();
    if (u.isEmpty) return false;
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (!u.endsWith('/api')) u = '$u/api';
    if (Uri.tryParse(u) == null) return false;

    _api = ApiClient(baseUrl: u);
    unawaited(_repo?.saveSetting(LocalRepository.serverKey, u));
    _hasSession = false;
    _isGuest = false;
    _token = null;
    stopPolling();
    _offline = false;
    _gagalBeruntun = 0;
    _bersihkanE2E();
    _resetCacheSesi(sesiServer: true);
    unawaited(_repo?.clearSession());
    notifyListeners();
    return true;
  }

  void clearUnread(String roomId) {
    if (_unreadByRoom.remove(roomId) != null) notifyListeners();
  }

  void clearBanner() {
    if (_banner != null) {
      _bannerTimer?.cancel();
      _banner = null;
      notifyListeners();
    }
  }

  List<ChatRoom> get myRooms =>
      _rooms.where((r) => _myRoomIds.contains(r.id)).toList();

  bool isJoined(String roomId) => _joinedIds.contains(roomId);

  // ── Pulihkan data tersimpan ──

  // Dipanggil sekali sebelum runApp; belum ada listener jadi tidak perlu
  // notifyListeners di sini.
  Future<void> restore() async {
    final repo = _repo;
    if (repo == null) return;

    final session = await repo.loadSession();
    if (session != null) {
      _hasSession = true;
      _isGuest = session.isGuest;
      _displayName = session.displayName;
      if (session.realName != null) _realName = session.realName!;
      if (session.nim != null) _nim = session.nim!;
      _token = session.token;
      if (session.userId != null) _currentUserId = session.userId!;
      _sigapUnread = false;
    }

    final rooms = await repo.loadRooms();
    if (rooms == null) {
      // Pertama kali: seed dummy langsung disimpan supaya konsisten.
      await repo.saveRooms(_rooms);
    } else {
      _rooms = List.from(rooms);
    }
    for (final room in _rooms) {
      final msgs = await repo.loadMessages(room.id);
      if (msgs != null) _messagesByRoom[room.id] = msgs;
    }
    // Muat pengaturan tema & notifikasi.
    final theme = await repo.loadSetting(LocalRepository.themeKey);
    if (theme != null) {
      _themeMode = ThemeMode.values.firstWhere(
        (m) => m.name == theme,
        orElse: () => ThemeMode.system,
      );
    }
    final notif = await repo.loadSetting(LocalRepository.notifKey);
    if (notif != null) _notifEnabled = notif == '1';

    // Alamat server tersimpan (dipakai saat IP laptop berubah, misal
    // pindah WiFi di kampus) - buat ulang ApiClient dengan alamat itu.
    final server = await repo.loadSetting(LocalRepository.serverKey);
    if (server != null && server.isNotEmpty && _api != null) {
      _api = ApiClient(baseUrl: server);
    }

    final pin = await repo.loadSetting('pin_chat');
    if (pin != null && pin.isNotEmpty) {
      try {
        _pinChat = (jsonDecode(pin) as List<dynamic>).map((e) => '$e').toSet();
      } catch (_) {}
    }

    // Sesi online divalidasi di background: kalau token masih valid,
    // data langsung di-refresh dari API.
    if (_api != null && _token != null) {
      unawaited(_validateAndRefresh());
    }
  }

  Future<void> _validateAndRefresh() async {
    // Dijalankan lebih dulu: kalau server belum bisa dihubungi saat app
    // dibuka, timer inilah yang mencoba lagi sampai server hidup.
    _startRoomRefresh();
    try {
      final me = await _api!.me(_token!);
      _displayName = me.name;
      _realName = me.realName;
      _nim = me.nim ?? '';
      _avatarUrl = me.avatarUrl;
      _isGuest = me.isGuest;
      _currentUserId = '${me.userId}';
      _offline = false;
      _gagalBeruntun = 0;
      await _pastikanIdentitas();
      await refreshRooms(silent: true);
    } on ApiException catch (e) {
      _handleApiError(e);
    }
  }

  // Refresh daftar room tiap 5 detik saat online: room card selalu segar
  // (pesan terakhir, jumlah anggota) dan badge/banner belum dibaca jalan.
  void _startRoomRefresh() {
    _roomsTimer?.cancel();
    if (_api == null || _token == null) return;
    _roomsTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      // Tetap coba walau sempat offline: begitu server hidup lagi,
      // daftar room dan status koneksi pulih otomatis (BUG-01).
      if (_token != null && hasSession) {
        unawaited(refreshRooms(silent: true));
      }
    });
  }

  // Akhiri sesi dan kembali ke halaman awal (token mati, atau kunci
  // enkripsi akun hanya bisa dipulihkan dengan login ulang memakai password).
  // Kosongkan data per-room milik sesi yang berakhir: cache pesan/anggota,
  // penanda belum dibaca, dan kunci room tersimpan di perangkat. Tanpa ini,
  // akun berikutnya yang login di HP yang sama masih melihat chat akun
  // sebelumnya dan langsung memegang kunci room-nya (bypass "menunggu kunci").
  //
  // [sesiServer] = sesi yang berakhir adalah sesi login ke server. Sesi lokal
  // (mode tanpa server) sengaja tetap menyimpan room-nya.
  void _resetCacheSesi({required bool sesiServer}) {
    _unreadByRoom.clear();
    _lastSeen.clear();
    _bannerTimer?.cancel();
    _banner = null;
    _sigapUnread = false;
    if (!sesiServer) return;

    final idRoom = <String>{..._messagesByRoom.keys, ..._kunciRoom.keys};
    for (final id in idRoom) {
      unawaited(_repo?.saveMessages(id, []));
      unawaited(_repo?.saveSetting('e2e_kunci_$id', ''));
    }
    _messagesByRoom.clear();
    _membersByRoom.clear();
    _lastMessageId.clear();
    _lastRoomsSig = null;
    _myRoomIds = {};
    _joinedIds = {};
    _rooms = List.from(DummyData.rooms);
    unawaited(_repo?.saveRooms(_rooms));
    _acaraByRoom.clear();
    _sinkronPesan.clear();
  }

  void _keluarDariSesi() {
    _token = null;
    _hasSession = false;
    _isGuest = false;
    _displayName = 'User';
    _currentUserId = 'me';
    stopPolling();
    _roomsTimer?.cancel(); // sesi selesai: pewaktu refresh tidak diperlukan
    _bersihkanE2E();
    _resetCacheSesi(sesiServer: true);
    _saveSession(clear: true);
    notifyListeners();
  }

  void _handleApiError(ApiException e) {
    if (e.statusCode == 401) {
      _keluarDariSesi();
    } else if (e.statusCode != null && e.statusCode! < 500) {
      // Server menjawab (terlarang/tidak ditemukan/ditolak): koneksinya baik,
      // jangan dihitung sebagai gagal jaringan - kalau dihitung, tiga kali
      // 403 berturut-turut membuat aplikasi keliru masuk mode offline.
    } else {
      _gagalBeruntun++;
      // Ambang 3x gagal (≈15 detik refresh room): tunnel/jaringan sesekali
      // lambat itu normal - jangan ganggu demo. Bila tunnel benar-benar
      // mati, semua request gagal cepat sehingga banner muncul dalam ~15 dtk.
      if (_gagalBeruntun >= 3 || _offline) _offline = true;
    }
    notifyListeners();
  }

  // ── Auth via API (dipakai layar login saat online) ──

  Future<void> registerAndStart(
    String name,
    String email,
    String password, {
    required String nim,
  }) async {
    final res = await _api!.register(
      name: name,
      nim: nim,
      email: email,
      password: password,
    );
    _applyAuth(res);
    await _pastikanIdentitas(password: password);
    await refreshRooms(silent: true);
  }

  Future<void> loginAndStart(String email, String password) async {
    final res = await _api!.login(email: email, password: password);
    _applyAuth(res);
    await _pastikanIdentitas(password: password);
    await refreshRooms(silent: true);
  }

  Future<void> startGuestSession() async {
    if (_api != null && !_offline) {
      try {
        final res = await _api!.guest();
        _applyAuth(res);
        await _pastikanIdentitas();
        await refreshRooms(silent: true);
        return;
      } on ApiException catch (e) {
        // Server menjawab dengan error: tampilkan pesannya ke pengguna.
        if (e.statusCode != null) rethrow;
        // Server tidak terjangkau: lanjut ke sesi lokal (mode offline).
      }
    }
    startSession(isGuest: true, userName: 'Guest');
  }

  void _applyAuth(AuthResult res) {
    _token = res.token;
    _currentUserId = '${res.userId}';
    _hasSession = true;
    _isGuest = res.isGuest;
    _displayName = res.name;
    _realName = res.realName;
    _nim = res.nim ?? '';
    _avatarUrl = res.avatarUrl;
    _sigapUnread = false;
    _saveSession();
    _startRoomRefresh();
    notifyListeners();
  }

  // ── Sesi mock (offline) ──

  // Dipakai tombol login/guest saat offline: selalu set identitas baru.
  void startSession({required bool isGuest, String userName = 'User'}) {
    _hasSession = true;
    _isGuest = isGuest;
    _displayName = userName;
    _currentUserId = 'me';
    _token = null;
    _saveSession();
    notifyListeners();
  }

  // Versi senyap untuk HomeScreen yang dibangun langsung dengan parameter
  // (misal dari test). Sengaja tidak notifyListeners supaya aman dipanggil
  // dari initState. Saat online dengan sesi API, tidak menimpa apa pun.
  void ensureSession({required bool isGuest, required String userName}) {
    if (_hasSession) return;
    _hasSession = true;
    _isGuest = isGuest;
    _displayName = userName;
    _currentUserId = 'me';
    _saveSession();
  }

  Future<void> logout() async {
    final tokenLama = _api != null ? _token : null;
    _token = null;
    _hasSession = false;
    _isGuest = false;
    _displayName = 'User';
    _currentUserId = 'me';
    // Bersihkan lokal dulu (tanpa menunggu jaringan), lalu kabari server.
    stopPolling();
    _roomsTimer?.cancel();
    _bersihkanE2E();
    _resetCacheSesi(sesiServer: tokenLama != null);
    _saveSession(clear: true);
    notifyListeners();
    if (tokenLama != null) {
      try {
        await _api!.logout(tokenLama);
      } on ApiException {
        // Token sudah mati / server mati — lokal sudah bersih.
      }
    }
  }

  void rename(String alias) {
    final n = alias.trim();
    if (n.isEmpty) return;
    _displayName = n;
    _saveSession();
    notifyListeners();
    if (_api != null && _token != null) {
      unawaited(_updateAliasOnServer(n));
    }
  }

  Future<void> _updateAliasOnServer(String alias) async {
    try {
      await _api!.updateAlias(_token!, alias);
    } on ApiException catch (e) {
      _handleApiError(e);
    }
  }

  // ── Aturan akses ──

  bool isAdmin(ChatRoom room) =>
      _myRoomIds.contains(room.id) ||
      (room.createdById.isNotEmpty && room.createdById == userId);

  bool canPostIn(ChatRoom room) => !_isGuest || room.allowGuest;

  // ── Enkripsi end-to-end (ala WhatsApp) ──
  // Teks pesan dienkripsi di perangkat dengan kunci room acak. Kunci itu
  // disegel ("amplop") untuk tiap anggota lewat kunci publik identitasnya,
  // sehingga server hanya menyimpan sandi + amplop dan tidak bisa membaca
  // isi pesan. Kunci privat identitas disimpan per akun di perangkat;
  // cadangannya ada di server dalam keadaan terenkripsi dengan password.

  Uint8List? _priv; // kunci privat identitas akun yang sedang login
  Uint8List? _pub;
  // roomId -> kunci room. Nilai null = sudah dicek, perangkat ini belum
  // memegang kuncinya (menunggu amplop dari anggota lain).
  final Map<String, Uint8List?> _kunciRoom = {};
  final Map<String, Uint8List?> _kunciLama = {}; // kunci skema sebelum amplop
  final Map<String, List<KunciPending>> _pendingRoom = {};
  final Map<String, String> _previewMentah = {}; // sandi pesan terakhir per room
  final Map<String, DateTime> _percobaanKunci = {};
  // Siklus refresh pertama sesudah login: anggap semua pesan yang sudah ada
  // sudah dilihat, jangan munculkan badge/banner/notifikasi untuk pesan lama.
  bool _sigapUnread = false;

  // Chat yang di-pin pengguna (naik ke atas daftar; tersimpan di perangkat).
  Set<String> _pinChat = {};
  // Acara / jadwal per room (dari server).
  final Map<String, List<RoomAcara>> _acaraByRoom = {};
  // Jam server terakhir sinkron pesan per room (untuk ?since=).
  final Map<String, DateTime> _sinkronPesan = {};
  String? _avatarUrl; // URL foto profil akun yang login

  /// Perangkat ini memegang kunci room: pesan bisa dibaca & dikirim terenkripsi.
  bool punyaKunci(String roomId) => _kunciRoom[roomId] != null;

  /// Room sudah terenkripsi, tapi perangkat ini belum menerima kunci dari
  /// anggota lain. Sementara itu pesan tidak bisa dibaca/dikirim.
  bool menungguKunci(String roomId) {
    final i = _rooms.indexWhere((r) => r.id == roomId);
    final siap = i != -1 && _rooms[i].e2eReady;
    return siap && !punyaKunci(roomId) && _kunciRoom.containsKey(roomId);
  }

  Future<Uint8List?> _kunciRoomUntuk(String roomId) async {
    if (_kunciRoom.containsKey(roomId)) return _kunciRoom[roomId];
    Uint8List? kunci;
    final simpan = await _repo?.loadSetting('e2e_kunci_$roomId');
    if (simpan != null && simpan.isNotEmpty) {
      try {
        kunci = base64Decode(simpan);
      } catch (_) {}
    }
    _kunciRoom[roomId] = kunci;
    return kunci;
  }

  Future<void> _simpanKunciRoom(String roomId, Uint8List kunci) async {
    _kunciRoom[roomId] = kunci;
    await _repo?.saveSetting('e2e_kunci_$roomId', base64Encode(kunci));
  }

  void _bersihkanE2E() {
    _priv = null;
    _pub = null;
    _kunciRoom.clear();
    _kunciLama.clear();
    _pendingRoom.clear();
    _previewMentah.clear();
    _percobaanKunci.clear();
  }

  // Teks siap tampil: sandi didekripsi di perangkat; kalau kuncinya tidak ada
  // (belum diterima / bukan untuk kita) tampil sebagai pesan terkunci.
  Future<String> teksTampil(String roomId, String teks) async {
    if (!E2eCrypto.adalahTerenkripsi(teks)) return teks;
    final terang = await E2eCrypto.dekripPesan(
      teks,
      await _kunciRoomUntuk(roomId),
    );
    if (terang != null) return terang;
    // Pesan dari versi sebelumnya: coba kunci yang dulu tersimpan di sini.
    if (!_kunciLama.containsKey(roomId)) {
      Uint8List? lama;
      final simpan = await _repo?.loadSetting('rk_$roomId');
      if (simpan != null && simpan.isNotEmpty) {
        try {
          lama = base64Decode(simpan);
        } catch (_) {}
      }
      _kunciLama[roomId] = lama;
    }
    return await E2eCrypto.dekripPesan(teks, _kunciLama[roomId]) ??
        '🔒 Pesan terenkripsi';
  }

  // Dekripsi seluruh daftar pesan (dipakai setelah fetch dari server).
  Future<void> _terangiPesan(String roomId, List<ChatMessage> msgs) async {
    for (var i = 0; i < msgs.length; i++) {
      final balas = msgs[i].replyTo;
      if (balas != null && E2eCrypto.adalahTerenkripsi(balas.text)) {
        msgs[i] = msgs[i].copyWith(
          replyTo: ChatReply(
            id: balas.id,
            senderId: balas.senderId,
            senderName: balas.senderName,
            text: await teksTampil(roomId, balas.text),
            isDeleted: balas.isDeleted,
            attachmentName: balas.attachmentName,
            attachmentIsImage: balas.attachmentIsImage,
          ),
        );
      }
      if (!E2eCrypto.adalahTerenkripsi(msgs[i].text)) continue;
      msgs[i] = msgs[i].copyWith(text: await teksTampil(roomId, msgs[i].text));
    }
  }

  // Siapkan kunci identitas akun ini. [password] hanya diketahui saat login
  // dan dipakai untuk (a) membuka cadangan identitas di perangkat baru serta
  // (b) mengunggah cadangan terenkripsi supaya login di perangkat lain bisa.
  Future<void> _pastikanIdentitas({String? password}) async {
    final repo = _repo;
    final api = _api;
    final token = _token;
    if (repo == null || api == null || token == null || !hasSession) return;
    try {
      final uid = userId;
      final lokal = await repo.loadSetting('e2e_priv_$uid');
      var identitas = await api.fetchIdentitas(token);
      Uint8List? priv;
      var perluDaftar = false;

      if (lokal != null && lokal.isNotEmpty) {
        priv = base64Decode(lokal);
        final pubSaya = base64Encode(await E2eCrypto.publikDariPriv(priv));
        if (identitas.publicKey != null && identitas.publicKey != pubSaya) {
          // Server mendaftarkan identitas lain untuk akun ini (dibuat di
          // perangkat lain). Pakai identitas itu kalau bisa dipulihkan.
          if (identitas.encPriv != null) {
            priv = await _pulihkanIdentitas(identitas, password);
          } else {
            // Identitas lama tanpa cadangan: ganti dengan kunci perangkat ini.
            perluDaftar = true;
          }
        } else if (identitas.encPriv == null && !_isGuest) {
          perluDaftar = true; // daftarkan + lengkapi cadangannya
        }
      } else if (identitas.encPriv != null) {
        priv = await _pulihkanIdentitas(identitas, password);
      } else {
        priv = E2eCrypto.acak(32);
        perluDaftar = true;
      }
      if (priv == null) return; // perlu login dengan password

      if (perluDaftar) {
        final pub = base64Encode(await E2eCrypto.publikDariPriv(priv));
        String? encPriv;
        String? encSalt;
        if (password != null && !_isGuest) {
          final salt = E2eCrypto.acak(16);
          encPriv = await E2eCrypto.bungkusIdentitas(priv, password, salt);
          encSalt = base64Encode(salt);
        }
        try {
          await api.daftarkanIdentitas(
            token,
            publicKey: pub,
            encPriv: encPriv,
            encSalt: encSalt,
          );
        } on ApiException catch (e) {
          if (e.statusCode != 409) rethrow;
          // Perangkat lain lebih dulu mendaftarkan identitas: pakai punyaannya.
          identitas = await api.fetchIdentitas(token);
          if (identitas.publicKey != pub) {
            priv = await _pulihkanIdentitas(identitas, password);
            if (priv == null) return;
          }
        }
      }

      _priv = priv;
      _pub = await E2eCrypto.publikDariPriv(priv);
      await repo.saveSetting('e2e_priv_$uid', base64Encode(priv));
      notifyListeners();
    } on ApiException catch (e) {
      if (e.statusCode == 401) _handleApiError(e);
      // Gangguan jaringan: dicoba lagi di refresh berikutnya.
    } catch (_) {
      // Kripto belum tersedia di platform ini: chat terenkripsi akan menunggu.
    }
  }

  // Buka cadangan identitas dengan password. Kalau cadangannya rusak/tidak
  // cocok, buat identitas baru (server mencabut amplop lama milik akun).
  // Return null bila password tidak tersedia di perangkat ini.
  Future<Uint8List?> _pulihkanIdentitas(
    IdentitasServer identitas,
    String? password,
  ) async {
    final encPriv = identitas.encPriv;
    final encSalt = identitas.encSalt;
    if (encPriv == null || encSalt == null) return null;
    if (password == null) {
      _keluarDariSesi();
      return null;
    }
    final salt = base64Decode(encSalt);
    final pulih = await E2eCrypto.bukaIdentitas(encPriv, password, salt);
    if (pulih != null) return pulih;

    final api = _api;
    final token = _token;
    if (api == null || token == null) return null;
    final baru = E2eCrypto.acak(32);
    await api.gantiIdentitas(
      token,
      publicKey: base64Encode(await E2eCrypto.publikDariPriv(baru)),
      encPriv: await E2eCrypto.bungkusIdentitas(baru, password, salt),
      encSalt: encSalt,
      password: password,
    );
    return baru;
  }

  // Amplop kunci untuk semua room yang saya ikuti: nyalakan enkripsi room
  // lama, ambil amplop yang menunggu, dan segelkan kunci untuk anggota lain.
  Future<void> _syncKunci(List<ApiRoom> list) async {
    if (_api == null || _token == null || !hasSession) return;
    if (_priv == null) await _pastikanIdentitas();
    for (final r in list) {
      if (!r.isMember && !(_isGuest && r.room.allowGuest)) continue;
      try {
        await _syncKunciSatu(r.room, r.pendingKeys);
      } on ApiException catch (e) {
        if (e.statusCode == 401) {
          _handleApiError(e);
          return;
        }
        // Gangguan sementara: dicoba lagi di refresh berikutnya.
      }
    }
  }

  Future<void> _syncKunciSatu(ChatRoom room, List<KunciPending> pending) async {
    _pendingRoom[room.id] = pending;
    final api = _api;
    final token = _token;
    if (api == null || token == null) return;

    // Batasi frekuensi supaya room yang menunggu tidak terus-menerus ditanya.
    final terakhir = _percobaanKunci[room.id];
    if (terakhir != null &&
        DateTime.now().difference(terakhir) < const Duration(seconds: 2)) {
      return;
    }
    _percobaanKunci[room.id] = DateTime.now();

    final kunci = await _kunciRoomUntuk(room.id);
    if (!room.e2eReady) {
      // Room belum terenkripsi: anggota pertama yang online menyalakannya.
      // Kunci dibuat acak di sini; kode undangan tidak berhubungan dengannya.
      if (_priv == null) return;
      final baru = E2eCrypto.acak(32);
      final amplop = {
        userId: await E2eCrypto.segelKunci(
          baru,
          _pub!,
          E2eCrypto.aadAmplop(room.id, userId),
        ),
      };
      for (final t in pending) {
        final amplopT = await _segelUntuk(baru, room.id, t);
        if (amplopT != null) amplop[t.userId] = amplopT;
      }
      var kalahBalapan = false;
      await api.mulaiEnkripsiRoom(
        token,
        room.id,
        amplop,
        sudahAktif: () => kalahBalapan = true,
      );
      if (kalahBalapan) {
        await _ambilAmplop(room.id);
        return;
      }
      await _simpanKunciRoom(room.id, baru);
      _tandaiSiap(room.id);
    } else if (kunci == null) {
      await _ambilAmplop(room.id);
    } else if (pending.isNotEmpty) {
      for (final t in pending) {
        final amplopT = await _segelUntuk(kunci, room.id, t);
        if (amplopT == null) continue;
        await api.beriKunciRoom(token, room.id, t.userId, amplopT);
      }
    }
  }

  Future<String?> _segelUntuk(
    Uint8List kunci,
    String roomId,
    KunciPending penerima,
  ) async {
    if (penerima.publicKey.isEmpty) return null;
    try {
      return await E2eCrypto.segelKunci(
        kunci,
        base64Decode(penerima.publicKey),
        E2eCrypto.aadAmplop(roomId, penerima.userId),
      );
    } catch (_) {
      return null; // kunci publik penerima tidak valid
    }
  }

  void _tandaiSiap(String roomId) {
    final i = _rooms.indexWhere((r) => r.id == roomId);
    if (i != -1 && !_rooms[i].e2eReady) {
      _rooms[i] = _rooms[i].copyWith(e2eReady: true);
    }
  }

  // Ambil amplop kunci room untuk saya, lalu buka dengan kunci privat sendiri.
  Future<void> _ambilAmplop(String roomId) async {
    final api = _api;
    final token = _token;
    final priv = _priv;
    if (api == null || token == null || priv == null) return;
    final info = await api.fetchKunciRoom(token, roomId);
    final amplop = info.amplop;
    if (amplop == null) return; // belum ada anggota yang mengirimkan
    final kunci = await E2eCrypto.bukaAmplop(
      amplop,
      priv,
      E2eCrypto.aadAmplop(roomId, userId),
    );
    if (kunci == null) return;
    await _simpanKunciRoom(roomId, kunci);
    _tandaiSiap(roomId);

    // Pesan yang tadi terkunci dibaca ulang sekarang kuncinya sudah ada.
    final i = _rooms.indexWhere((r) => r.id == roomId);
    if (i == -1) return;
    if (_messagesByRoom[roomId] != null) {
      await loadMessages(_rooms[i]);
    } else {
      final mentah = _previewMentah[roomId];
      if (mentah != null) {
        final terang = await teksTampil(roomId, mentah);
        if (i < _rooms.length && _rooms[i].id == roomId) {
          _rooms[i] = _rooms[i].copyWith(lastMessage: terang);
        }
      }
      notifyListeners();
    }
  }

  // Versi _ambilAmplop yang dibatasi tiap 3 detik (dipanggil dari polling).
  Future<void> _ambilAmplopBilaAda(String roomId) async {
    final terakhir = _percobaanKunci[roomId];
    if (terakhir != null &&
        DateTime.now().difference(terakhir) < const Duration(seconds: 3)) {
      return;
    }
    _percobaanKunci[roomId] = DateTime.now();
    try {
      await _ambilAmplop(roomId);
    } on ApiException catch (e) {
      if (e.statusCode == 401) _handleApiError(e);
    }
  }

  // ── Chat pribadi (cari lawan lewat NIM, semacam add friend) ──

  Future<ChatRoom> mulaiChatPribadi(String nim) async {
    final r = await _api!.startDm(_token!, nim);
    final room = r.room;
    final i = _rooms.indexWhere((x) => x.id == room.id);
    if (i != -1) {
      _rooms[i] = room;
    } else {
      _rooms.add(room);
    }
    _joinedIds.add(room.id);
    _saveRooms();
    // Chat pribadi langsung terenkripsi: kuncinya disegel untuk saya & lawan.
    await _syncKunciSatu(room, r.pendingKeys);
    final siap = _rooms.firstWhere((x) => x.id == room.id);
    await loadMessages(siap);
    notifyListeners();
    return siap;
  }

  // ── Room ──

  // Ambil ulang daftar room dari API (dipakai juga setelah kick/ubah data).
  Future<void> refreshRooms({bool silent = false}) async {
    if (_api == null || _token == null || _roomsRefreshInFlight) return;
    _roomsRefreshInFlight = true;
    if (!silent) {
      _loadingRooms = true;
      notifyListeners();
    }
    var berubah = false;
    try {
      final list = await _api!.fetchRooms(_token!);
      // Perf: silent refresh tidak memancing rebuild kalau tidak ada yang
      // berubah (sig = gabungan identitas tiap room dari server).
      final sig = list
          .map(
            (r) =>
                '${r.room.id}:${r.room.lastMessage}:${r.room.memberCount}:'
                '${r.lastSenderId}:${r.pinned?.id}',
          )
          .join('|');
      berubah = sig != _lastRoomsSig;
      _rooms = list.map((r) => r.room).toList();
      // Enkripsi: siapkan kunci room, lalu preview pesan terakhir dibaca
      // di perangkat (kunci bisa baru saja diterima dari anggota lain).
      await _syncKunci(list);
      _previewMentah.clear();
      for (final r in _rooms) {
        if (!E2eCrypto.adalahTerenkripsi(r.lastMessage)) continue;
        _previewMentah[r.id] = r.lastMessage;
        final i = _rooms.indexWhere((x) => x.id == r.id);
        _rooms[i] = _rooms[i].copyWith(
          lastMessage: await teksTampil(r.id, r.lastMessage),
        );
      }
      for (final r in list) {
        final pin = r.pinned;
        if (pin == null || !E2eCrypto.adalahTerenkripsi(pin.text)) continue;
        final i = _rooms.indexWhere((x) => x.id == r.room.id);
        if (i != -1) {
          _rooms[i] = _rooms[i].copyWith(
            pinned: pin.copyWith(text: await teksTampil(r.room.id, pin.text)),
          );
        }
      }
      _myRoomIds = {for (final r in list) if (r.isAdmin) r.room.id};
      _joinedIds = {for (final r in list) if (r.isMember) r.room.id};
      _lastRoomsSig = sig;
      _offline = false;
      _gagalBeruntun = 0;
      _detectUnread(list, _rooms);
      if (berubah) _saveRooms();
    } on ApiException catch (e) {
      _handleApiError(e);
    } finally {
      _roomsRefreshInFlight = false;
      _loadingRooms = false;
      // Rebuild hanya kalau ada perubahan data, bukan tiap siklus refresh.
      if (berubah || !silent || _banner != null) notifyListeners();
    }
  }

  bool get _useApi => _api != null && _token != null && !_offline;

  Future<ChatRoom> createRoom({
    required String name,
    String description = '',
    String category = 'matkul',
  }) async {
    if (_useApi) {
      final r = await _api!.createRoom(
        _token!,
        name: name,
        description: description,
        category: category,
      );
      _rooms.add(r.room);
      _myRoomIds.add(r.room.id);
      // Enkripsi room langsung dinyalakan: kunci acak dibuat di sini.
      await _syncKunciSatu(r.room, r.pendingKeys);
      final room = _rooms.firstWhere((x) => x.id == r.room.id);
      _saveRooms();
      notifyListeners();
      return room;
    }

    // Mock offline (perilaku versi lama).
    final id = 'r${DateTime.now().millisecondsSinceEpoch}-${_seq++}';
    final room = ChatRoom(
      id: id,
      name: name.trim(),
      category: category,
      lastMessage: description.trim().isEmpty
          ? 'Room baru dibuat'
          : description.trim(),
      lastTime: 'Baru saja',
      unreadCount: 0,
      memberIds: [userId],
      createdById: userId,
      icon: iconForCategory(category),
      color: colorForCategory(category),
      inviteCode: _generateInviteCode(),
      allowGuest: category == 'topik',
    );
    _rooms.add(room);
    _myRoomIds.add(id);
    _saveRooms();
    notifyListeners();
    return room;
  }

  // null berarti kode tidak ditemukan (statusCode 404).
  Future<ChatRoom?> joinByCode(String code) async {
    if (_useApi) {
      try {
        final r = await _api!.joinByCode(_token!, code);
        final room = r.room;
        final i = _rooms.indexWhere((x) => x.id == room.id);
        if (i != -1) {
          _rooms[i] = room;
        } else {
          _rooms.add(room);
        }
        _joinedIds.add(room.id);
        if (r.isAdmin) _myRoomIds.add(room.id);
        _saveRooms();
        notifyListeners();
        // Kunci enkripsi room dikirim anggota yang sudah ada; cek apakah
        // amplopnya sudah menunggu (misalnya gabung ulang di perangkat lain).
        await _syncKunciSatu(room, r.pendingKeys);
        return _rooms.firstWhere((x) => x.id == room.id);
      } on ApiException catch (e) {
        if (e.statusCode == 404) return null;
        rethrow; // error lain ditampilkan di layar
      }
    }

    // Mock offline.
    final k = code.trim().toUpperCase();
    final i = _rooms.indexWhere((r) => r.inviteCode.toUpperCase() == k);
    if (i == -1) return null;
    final room = _rooms[i];
    if (!room.memberIds.contains(userId)) {
      _rooms[i] = room.copyWith(memberIds: [...room.memberIds, userId]);
    }
    _joinedIds.add(room.id);
    _saveRooms();
    notifyListeners();
    return _rooms[i];
  }

  Future<void> deleteRoom(ChatRoom room) async {
    if (_useApi) {
      await _api!.deleteRoom(_token!, room.id);
    }
    _rooms.removeWhere((r) => r.id == room.id);
    _myRoomIds.remove(room.id);
    _joinedIds.remove(room.id);
    _messagesByRoom.remove(room.id);
    _membersByRoom.remove(room.id);
    _saveRooms();
    notifyListeners();
  }

  String _generateInviteCode() {
    var n = 100 + _rooms.length + 1;
    while (_rooms.any((r) => r.inviteCode.toUpperCase() == 'UT-$n')) {
      n++;
    }
    return 'UT-$n';
  }

  // ── Chat ──

  // Pesan per room: diambil dari cache/dummy saat pertama dibuka, lalu
  // ditimpa hasil API kalau online.
  List<ChatMessage> messagesFor(ChatRoom room) {
    final ada = _messagesByRoom[room.id];
    if (ada != null) return ada;
    // Sesi server: tampilkan kosong sampai pesan aslinya dimuat (chat contoh
    // tidak boleh muncul sebentar lalu hilang, atau menetap kalau gagal muat).
    if (_token != null) return [];
    return _messagesByRoom.putIfAbsent(
      room.id,
      () => List.from(DummyData.messagesFor(room)),
    );
  }

  Future<void> loadMessages(ChatRoom room) async {
    if (!_useApi) return;
    try {
      final msgs = await _api!.fetchMessages(_token!, room.id);
      // E2E: pesan ciphertext dari server dibaca kembali di perangkat.
      await _terangiPesan(room.id, msgs);
      _messagesByRoom[room.id] = msgs;
      _trackLastMessageId(room.id, msgs);
      _catatSinkron(room.id, msgs);
      // Pakai jam pesan terakhir (jam server), bukan jam HP: kalau jam HP
      // lebih lambat, pesan yang sudah dibaca dianggap baru di refresh lalu.
      _lastSeen[room.id] = msgs.isEmpty ? DateTime.now() : msgs.last.createdAt;
      _unreadByRoom.remove(room.id);
      _saveMessages(room.id);
      _offline = false;
      _gagalBeruntun = 0;
      notifyListeners();
    } on ApiException catch (e) {
      _handleApiError(e);
    }
  }

  Future<bool> sendMessage(
    ChatRoom room,
    String text, {
    Uint8List? attachmentBytes,
    String? attachmentName,
    ChatMessage? replyTo, // pesan yang dibalas
  }) async {
    final t = text.trim();
    if (t.isEmpty && attachmentBytes == null) return true;
    final msgs = _messagesByRoom.putIfAbsent(room.id, () => []);
    final teksPesan = t.isNotEmpty ? t : 'Mengirim lampiran';

    if (_useApi) {
      try {
        // Enkripsi end-to-end: teks disandikan di perangkat sebelum dikirim.
        // Server tidak pernah menerima teks asli - kalau kunci room belum ada,
        // pesan ditahan (tidak dikirim polos) dan pengguna diminta menunggu.
        var teksKirim = t;
        if (t.isNotEmpty) {
          var kunci = await _kunciRoomUntuk(room.id);
          if (kunci == null) {
            await _syncKunciSatu(room, _pendingRoom[room.id] ?? const []);
            kunci = await _kunciRoomUntuk(room.id);
          }
          if (kunci == null) return false;
          teksKirim = await E2eCrypto.enkripPesan(t, kunci);
        }
        final m = await _api!.sendMessage(
          _token!,
          room.id,
          teksKirim,
          fileBytes: attachmentBytes,
          fileName: attachmentName,
          replyToId: replyTo == null || replyTo.pending ? null : int.tryParse(replyTo.id),
        );
        // Di layar sendiri tampilkan teks asli (kita yang mengenkripsinya);
        // kutipan balasannya dibaca juga (aslinya sandi).
        ChatReply? kutipan = m.replyTo;
        if (kutipan == null && replyTo != null) {
          kutipan = ChatReply(
            id: replyTo.id,
            senderId: replyTo.senderId,
            senderName: replyTo.senderName,
            text: replyTo.text,
            isDeleted: replyTo.isDeleted,
            attachmentName: replyTo.attachmentName,
            attachmentIsImage: replyTo.attachmentIsImage,
          );
        }
        msgs.add(m.copyWith(text: t, replyTo: kutipan));
        if (kutipan != null && E2eCrypto.adalahTerenkripsi(kutipan.text)) {
          msgs[msgs.length - 1] = msgs.last.copyWith(
            replyTo: ChatReply(
              id: kutipan.id,
              senderId: kutipan.senderId,
              senderName: kutipan.senderName,
              text: await teksTampil(room.id, kutipan.text),
              isDeleted: kutipan.isDeleted,
              attachmentName: kutipan.attachmentName,
              attachmentIsImage: kutipan.attachmentIsImage,
            ),
          );
        }
        _trackLastMessageId(room.id, [m]);
        _lastSeen[room.id] = m.createdAt;
        _bumpRoomLastMessage(room.id, teksPesan);
        _saveMessages(room.id);
        _offline = false;
      _gagalBeruntun = 0;
        notifyListeners();
        return true;
      } on ApiException catch (e) {
        // Kirim gagal → kalau token mati, sesi diakhiri;
        // kalau server mati dan ada lampiran, tidak bisa disimpan lokal.
        _handleApiError(e);
        // Server menjawab tapi menolak: jangan pura-pura terkirim secara lokal.
        if (e.statusCode != null || attachmentBytes != null) return false;
      }
    }

    // Mock / fallback offline (hanya teks; lampiran tidak didukung offline).
    msgs.add(
      ChatMessage(
        id: 'm${DateTime.now().millisecondsSinceEpoch}-${_seq++}',
        senderId: userId,
        senderName: _displayName,
        // Isi teks cadangan supaya bubble lampiran offline tidak kosong.
        text: t.isEmpty ? teksPesan : t,
        createdAt: DateTime.now(),
        pending: true,
        replyTo: replyTo == null
            ? null
            : ChatReply(
                id: replyTo.id,
                senderId: replyTo.senderId,
                senderName: replyTo.senderName,
                text: replyTo.text,
                isDeleted: replyTo.isDeleted,
                attachmentName: replyTo.attachmentName,
                attachmentIsImage: replyTo.attachmentIsImage,
              ),
      ),
    );
    _bumpRoomLastMessage(room.id, teksPesan);
    _saveMessages(room.id);
    _saveRooms();
    notifyListeners();
    return true;
  }

  // Balasan yang masuk lewat tombol "Balas" di notifikasi (Android/Windows).
  Future<void> replyFromNotification(String roomId, String pesan) async {
    final match = _rooms.where((r) => r.id == roomId).toList();
    if (match.isEmpty) return;
    await sendMessage(match.first, pesan);
  }

  // Hapus untuk semua orang. Di perangkat lain pesannya berubah jadi
  // "Pesan dihapus" lewat sinkron perubahan (polling).
  Future<bool> deleteMessage(ChatRoom room, ChatMessage message) async {
    if (_useApi) {
      try {
        await _api!.deleteMessage(_token!, message.id);
      } on ApiException catch (e) {
        _handleApiError(e);
        return false;
      }
    }
    final list = _messagesByRoom[room.id];
    final i = list?.indexWhere((m) => m.id == message.id) ?? -1;
    if (i != -1) {
      list![i] = list[i].copyWith(
        isDeleted: true,
        text: '',
        replyTo: list[i].replyTo,
      );
    }
    _saveMessages(room.id);
    notifyListeners();
    return true;
  }

  // Edit isi pesan sendiri. Teks disandikan dulu dengan kunci room.
  Future<bool> editMessage(ChatRoom room, ChatMessage message, String text) async {
    final t = text.trim();
    if (t.isEmpty || !_useApi) return false;
    try {
      final kunci = await _kunciRoomUntuk(room.id);
      final teksKirim = kunci == null ? t : await E2eCrypto.enkripPesan(t, kunci);
      final ubah = await _api!.editMessage(_token!, message.id, teksKirim);
      final list = _messagesByRoom[room.id];
      final i = list?.indexWhere((m) => m.id == message.id) ?? -1;
      if (i != -1) {
        list![i] = ubah.copyWith(text: t, replyTo: list[i].replyTo);
        if (_sinkronPesan[room.id] != null && ubah.updatedAt != null) {
          _sinkronPesan[room.id] = ubah.updatedAt!;
        }
      }
      _saveMessages(room.id);
      notifyListeners();
      return true;
    } on ApiException catch (e) {
      _handleApiError(e);
      return false;
    }
  }

  // Pasang / lepas pin pengumuman (hanya admin room).
  Future<bool> pinPesan(ChatRoom room, ChatMessage message) async {
    if (!_useApi) return false;
    try {
      final id = await _api!.pinPesan(_token!, room.id, message.id);
      final i = _rooms.indexWhere((r) => r.id == room.id);
      if (i != -1) {
        _rooms[i] = id == null
            ? _rooms[i].copyWith(lepasPin: true)
            : _rooms[i].copyWith(pinned: message);
      }
      notifyListeners();
      return true;
    } on ApiException catch (e) {
      _handleApiError(e);
      return false;
    }
  }

  // ── Polling: ambil pesan baru tiap 1 detik selama chat dibuka ──

  void startPolling(ChatRoom room) {
    if (_openRoomId == room.id && _pollTimer?.isActive == true) return;
    _pollTimer?.cancel();
    _openRoomId = room.id;
    if (_api == null || _token == null) return;
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) => _poll(room.id));
  }

  void stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _openRoomId = null;
  }

  Future<void> _poll(String roomId) async {
    // Jangan membuat request chat bertumpuk kalau server atau jaringan lambat.
    // Tetap coba meski sempat _offline agar chat langsung pulih begitu
    // koneksi kembali tanpa menunggu siklus refreshRooms (5 detik).
    if (_pollInFlight || _openRoomId != roomId ||
        _api == null || _token == null || _messagesByRoom[roomId] == null) {
      return;
    }
    _pollInFlight = true;
    try {
      if (menungguKunci(roomId)) {
        // Chat terbuka tapi kunci belum diterima: tanya server tiap beberapa
        // detik, begitu amplopnya datang pesan langsung bisa dibaca.
        await _ambilAmplopBilaAda(roomId);
        if (menungguKunci(roomId)) return;
      }
      final after = _lastMessageId[roomId];
      final sinkron = _sinkronPesan[roomId];
      final hasil = await _api!.syncMessages(
        _token!,
        roomId,
        after: after,
        since: after == null || sinkron == null
            ? null
            : sinkron.subtract(const Duration(seconds: 2)).millisecondsSinceEpoch ~/ 1000,
      );
      // Abaikan respons lama jika pengguna sudah menutup/pindah room.
      if (_openRoomId != roomId) return;
      final pulih = _offline;
      _offline = false;
      _gagalBeruntun = 0;
      final fresh = hasil.baru;
      final ubah = hasil.ubah;
      if (fresh.isEmpty && ubah.isEmpty) {
        if (pulih) notifyListeners();
        return;
      }
      // E2E: pesan dari server dibaca kembali di perangkat.
      await _terangiPesan(roomId, fresh);
      await _terangiPesan(roomId, ubah);
      final list = _messagesByRoom[roomId];
      if (list == null || _openRoomId != roomId) return;
      var berubah = false;
      for (final u in ubah) {
        final i = list.indexWhere((m) => m.id == u.id);
        if (i != -1) {
          list[i] = u;
          berubah = true;
        }
      }
      final ada = list.map((m) => m.id).toSet();
      for (final m in fresh) {
        if (!ada.contains(m.id)) {
          list.add(m);
          berubah = true;
        }
      }
      if (!berubah) return;
      _trackLastMessageId(roomId, fresh);
      _catatSinkron(roomId, [...fresh, ...ubah]);
      // Room ini sedang terbuka: pesan yang baru masuk sudah terlihat, jangan
      // ditandai belum dibaca saat daftar room di-refresh.
      _lastSeen[roomId] = list.last.createdAt;
      _saveMessages(roomId);
      notifyListeners();
    } on ApiException catch (e) {
      if (_openRoomId != roomId) return;
      // Dikeluarkan dari room / room dihapus: berhenti menanyakan.
      if (e.statusCode == 403 || e.statusCode == 404) {
        stopPolling();
        return;
      }
      _handleApiError(e);
    } finally {
      _pollInFlight = false;
    }
  }

  // Catat jam server terbaru di antara pesan yang barusan dimuat.
  void _catatSinkron(String roomId, List<ChatMessage> msgs) {
    for (final m in msgs) {
      final at = m.updatedAt;
      if (at == null) continue;
      final cur = _sinkronPesan[roomId];
      if (cur == null || at.isAfter(cur)) _sinkronPesan[roomId] = at;
    }
  }

  void _trackLastMessageId(String roomId, List<ChatMessage> msgs) {
    for (final m in msgs) {
      final v = int.tryParse(m.id);
      if (v != null) {
        final cur = _lastMessageId[roomId];
        if (cur == null || v > cur) _lastMessageId[roomId] = v;
      }
    }
  }

  void _bumpRoomLastMessage(String roomId, String text) {
    final i = _rooms.indexWhere((r) => r.id == roomId);
    if (i != -1) {
      _rooms[i] = _rooms[i].copyWith(lastMessage: text, lastTime: _formatNow());
    }
  }

  String _formatNow() {
    final dt = DateTime.now();
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  // ── Anggota ──

  // Versi offline memakai nama contoh; versi online diambil dari API.
  List<RoomMember> membersFor(ChatRoom room) {
    final ada = _membersByRoom[room.id];
    if (ada != null) return ada;
    if (_token != null) return [];
    return _membersByRoom.putIfAbsent(
      room.id,
      () => const [
        RoomMember(id: 'mock-budi', name: 'Budi'),
        RoomMember(id: 'mock-sari', name: 'Sari'),
        RoomMember(id: 'mock-rina', name: 'Rina'),
        RoomMember(id: 'mock-deni', name: 'Deni'),
      ],
    );
  }

  Future<void> loadMembers(ChatRoom room) async {
    if (!_useApi) return;
    try {
      _membersByRoom[room.id] = await _api!.fetchMembers(_token!, room.id);
      _offline = false;
      _gagalBeruntun = 0;
      notifyListeners();
    } on ApiException catch (e) {
      _handleApiError(e);
    }
  }

  // Return false bila server menolak/menolaknya (anggota tidak dikeluarkan).
  Future<bool> kickMember(ChatRoom room, RoomMember member) async {
    if (_useApi) {
      try {
        await _api!.kick(_token!, room.id, member.id);
      } on ApiException catch (e) {
        _handleApiError(e);
        return false;
      }
    }
    _membersByRoom[room.id]?.removeWhere((m) => m.id == member.id);
    notifyListeners();
    // jumlah anggota di daftar room ikut berubah
    if (_useApi) unawaited(refreshRooms(silent: true));
    return true;
  }

  // Deteksi pesan baru di room yang tidak sedang dibuka: naikkan badge
  // belum dibaca dan tampilkan banner di atas layar.
  void _detectUnread(List<ApiRoom> list, List<ChatRoom> tampilan) {
    final nol = DateTime.fromMillisecondsSinceEpoch(0);
    for (final r in list) {
      final at = r.lastAt;
      if (at == null || r.lastSenderId == null) continue;
      if (!_sigapUnread) {
        _lastSeen[r.room.id] = at;
        continue;
      }

      final dariSaya = '${r.lastSenderId}' == userId;
      final sudahDilihat =
          !at.isAfter(_lastSeen[r.room.id] ?? nol) ||
              r.room.id == _openRoomId;
      if (dariSaya || sudahDilihat) {
        _lastSeen[r.room.id] = at;
        continue;
      }

      final i = tampilan.indexWhere((x) => x.id == r.room.id);
      // Teks yang dipakai = versi yang sudah didekripsi di perangkat.
      final teks = i == -1 ? r.room.lastMessage : tampilan[i].lastMessage;

      _unreadByRoom[r.room.id] = (_unreadByRoom[r.room.id] ?? 0) + 1;
      _lastSeen[r.room.id] = at;
      _bannerTimer?.cancel();
      _banner = {
        'roomId': r.room.id,
        'roomName': r.room.name,
        'sender': r.lastSenderName ?? 'Guest',
        'text': teks,
      };
      _bannerTimer = Timer(const Duration(seconds: 4), () {
        _banner = null;
        notifyListeners();
      });
      // Notifikasi sistem (Android/Windows), kalau diaktifkan di pengaturan.
      if (_notifEnabled) {
        unawaited(showMessageNotification(
          roomId: r.room.id,
          roomName: r.room.name,
          sender: r.lastSenderName ?? 'Guest',
          text: teks,
        ));
      }
    }
    _sigapUnread = true;
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _roomsTimer?.cancel();
    _bannerTimer?.cancel();
    super.dispose();
  }

  // Bersihkan seluruh data lokal (dipakai tombol "Bersihkan data" di
  // pengaturan) lalu kembali ke kondisi awal seperti baru di-install.
  Future<void> resetLocalData() async {
    stopPolling();
    _roomsTimer?.cancel();
    _bannerTimer?.cancel();
    await _repo?.clearAllData();
    _rooms = List.from(DummyData.rooms);
    _messagesByRoom.clear();
    _membersByRoom.clear();
    _unreadByRoom.clear();
    _lastSeen.clear();
    _lastMessageId.clear();
    _myRoomIds = {};
    _joinedIds = {};
    _lastRoomsSig = null;
    _banner = null;
    _token = null;
    _hasSession = false;
    _isGuest = false;
    _displayName = 'User';
    _currentUserId = 'me';
    _bersihkanE2E();
    _saveSession(clear: true);
    notifyListeners();
  }

  // ── Akun mock (dipakai layar login saat offline) ──

  Future<String?> lookupAccountName(String email) async {
    return _repo?.findAccountNameByEmail(email);
  }

  Future<void> saveAccount({
    required String name,
    required String email,
  }) async {
    await _repo?.saveAccount(name: name, email: email);
  }

  // ── Penyimpanan (fire-and-forget; kegagalan tidak boleh mengganggu UI) ──

  void _saveSession({bool clear = false}) {
    final repo = _repo;
    if (repo == null) return;
    if (clear) {
      unawaited(repo.clearSession());
      return;
    }
    unawaited(
      repo.saveSession(
        SessionData(
          isGuest: _isGuest,
          displayName: _displayName,
          realName: _realName,
          nim: _nim,
          token: _token,
          userId: _currentUserId,
        ),
      ),
    );
  }

  void _saveRooms() {
    final repo = _repo;
    if (repo == null) return;
    unawaited(repo.saveRooms(_rooms));
  }

  void _saveMessages(String roomId) {
    final repo = _repo;
    if (repo == null) return;
    final msgs = _messagesByRoom[roomId];
    if (msgs == null) return;
    unawaited(repo.saveMessages(roomId, msgs));
  }
}
