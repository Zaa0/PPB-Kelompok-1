// Uji alur enkripsi end-to-end & chat pribadi terhadap server Laravel betulan
// (bukan tiruan). Dijalankan manual saat backend hidup:
//
//   cd backend && php artisan serve --port=8010
//   flutter test test/e2e_integration_test.dart \
//     --dart-define=UNITALK_E2E_URL=http://127.0.0.1:8010/api
//
// Tanpa alamat server, tes ini dilewati supaya `flutter test` biasa tetap jalan.

import 'package:flutter_test/flutter_test.dart';
import 'package:project_pertama/data/api_client.dart';
import 'package:project_pertama/data/app_repository.dart';
import 'package:project_pertama/models/app_data.dart';
import 'package:project_pertama/services/e2e_crypto.dart';
import 'package:project_pertama/state/app_state.dart';

const _url = String.fromEnvironment('UNITALK_E2E_URL');

// Penyimpanan tiruan di memori (satu per "perangkat").
class _Repo implements AppRepository {
  SessionData? sesi;
  final Map<String, String> pengaturan = {};

  @override
  Future<void> init() async {}

  @override
  Future<SessionData?> loadSession() async => sesi;

  @override
  Future<void> saveSession(SessionData s) async => sesi = s;

  @override
  Future<void> clearSession() async => sesi = null;

  @override
  Future<String?> loadSetting(String key) async => pengaturan[key];

  @override
  Future<void> saveSetting(String key, String value) async =>
      pengaturan[key] = value;

  @override
  Future<void> clearAllData() async {
    sesi = null;
    pengaturan.clear();
  }

  @override
  Future<String?> findAccountNameByEmail(String email) async => null;

  @override
  Future<void> saveAccount({required String name, required String email}) async {}

  @override
  Future<List<ChatRoom>?> loadRooms() async => null;

  @override
  Future<void> saveRooms(List<ChatRoom> rooms) async {}

  @override
  Future<List<ChatMessage>?> loadMessages(String roomId) async => null;

  @override
  Future<void> saveMessages(String roomId, List<ChatMessage> messages) async {}
}

Future<AppState> _perangkat() async => AppState(repository: _Repo(), api: ApiClient(baseUrl: _url));

// Tunggu sampai kondisi terpenuhi (maksimal ~15 detik), dengan menyegarkan
// daftar room seperti yang dilakukan aplikasi tiap beberapa detik.
Future<bool> _tunggu(AppState app, bool Function() siap) async {
  for (var i = 0; i < 40; i++) {
    await app.refreshRooms(silent: true);
    if (siap()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  return siap();
}

ChatRoom _room(AppState app, String id) => app.rooms.firstWhere((r) => r.id == id);

void main() {
  final unik = DateTime.now().millisecondsSinceEpoch.toString();
  final emailA = 'uji-a-$unik@sampel.ac.id';
  final emailB = 'uji-b-$unik@sampel.ac.id';
  final nimA = '91${unik.substring(unik.length - 8)}';
  final nimB = '92${unik.substring(unik.length - 8)}';
  final apps = <AppState>[];

  setUpAll(() async {
    E2eCrypto.iterasiKdf = 1000; // di uji dipersingkat, hasil formatnya sama
  });

  tearDownAll(() {
    for (final a in apps) {
      a.dispose();
    }
    E2eCrypto.iterasiKdf = 100000;
  });

  test('enkripsi end-to-end: room, anggota baru, tamu, perangkat kedua, chat pribadi', () async {
    final a = await _perangkat();
    final b = await _perangkat();
    apps.addAll([a, b]);
    await a.registerAndStart('Uji Andrian', emailA, 'rahasia-a', nim: nimA);
    await b.registerAndStart('Uji Fitri', emailB, 'rahasia-b', nim: nimB);

    // ── Andrian buat room: enkripsi langsung aktif ──
    final buatanA = await a.createRoom(name: 'Uji E2E', category: 'topik');
    expect(a.punyaKunci(buatanA.id), isTrue, reason: 'pembuat langsung memegang kunci');
    expect(
      (await a.sendMessage(_room(a, buatanA.id), 'materi rahasia jangan disebar')),
      isTrue,
    );

    // ── Fitri gabung lewat kode undangan ──
    final gabung = await b.joinByCode(buatanA.inviteCode);
    expect(gabung, isNotNull);
    expect(b.menungguKunci(gabung!.id), isTrue, reason: 'belum punya kunci setelah gabung');

    // Sebelum kuncinya dikirim, pesan Fitri ditahan - tidak pernah dikirim polos.
    expect(await b.sendMessage(_room(b, gabung.id), 'coba kirim tanpa kunci'), isFalse);
    final mentah = await b.api!.fetchMessages(b.token!, gabung.id);
    expect(mentah.every((m) => m.text.startsWith('enc:v1:')), isTrue);

    // Andrian (yang sudah pegang kunci) menyegelkannya untuk Fitri.
    expect(
      await _tunggu(b, () => b.punyaKunci(gabung.id)),
      isTrue,
      reason: 'anggota baru menerima kunci dari anggota lama',
    );
    await b.loadMessages(_room(b, gabung.id));
    expect(
      b.messagesFor(_room(b, gabung.id)).map((m) => m.text),
      contains('materi rahasia jangan disebar'),
    );
    expect(await b.sendMessage(_room(b, gabung.id), 'siap, makasih infonya'), isTrue);

    // ── Isi yang tersimpan di server hanyalah sandi ──
    await _tunggu(a, () => a.messagesFor(_room(a, buatanA.id)).length >= 2);
    await a.loadMessages(_room(a, buatanA.id));
    expect(
      a.messagesFor(_room(a, buatanA.id)).map((m) => m.text),
      contains('siap, makasih infonya'),
    );
    final diServer = await a.api!.fetchMessages(a.token!, buatanA.id);
    expect(diServer.length, 2);
    for (final m in diServer) {
      expect(m.text, startsWith('enc:v1:'));
      expect(m.text, isNot(contains('rahasia')));
      expect(m.text, isNot(contains('makasih')));
    }

    // ── Perangkat kedua Andrian: pulihkan kunci dengan password ──
    final a2 = await _perangkat();
    apps.add(a2);
    await a2.loginAndStart(emailA, 'rahasia-a');
    await _tunggu(a2, () => a2.punyaKunci(buatanA.id));
    expect(a2.punyaKunci(buatanA.id), isTrue, reason: 'perangkat kedua bisa membaca room yang sama');
    await a2.loadMessages(_room(a2, buatanA.id));
    expect(
      a2.messagesFor(_room(a2, buatanA.id)).map((m) => m.text),
      containsAll(['materi rahasia jangan disebar', 'siap, makasih infonya']),
    );

    // ── Tamu masuk room terbuka dan ikut menerima kunci ──
    final tamu = await _perangkat();
    apps.add(tamu);
    await tamu.startGuestSession();
    await tamu.refreshRooms(silent: true);
    expect(tamu.rooms.map((r) => r.id), contains(buatanA.id), reason: 'tamu melihat room yang mengizinkan tamu');
    expect(await _tunggu(tamu, () => tamu.punyaKunci(buatanA.id)), isTrue);
    await tamu.loadMessages(_room(tamu, buatanA.id));
    expect(
      tamu.messagesFor(_room(tamu, buatanA.id)).map((m) => m.text),
      contains('siap, makasih infonya'),
    );

    // ── Chat pribadi lewat NIM: terenkripsi, judul = nama lawan ──
    final dariA = await a.mulaiChatPribadi(nimB);
    expect(dariA.isPribadi, isTrue);
    expect(dariA.name, 'Uji Fitri', reason: 'judul chat pribadi = nama lawan');
    expect(await a.sendMessage(dariA, 'nanti ketemu di perpus ya'), isTrue);

    expect(
      await _tunggu(b, () => b.punyaKunci(dariA.id)),
      isTrue,
      reason: 'lawan bicara menerima kunci chat pribadi',
    );
    final dariB = b.rooms.firstWhere((r) => r.id == dariA.id);
    expect(dariB.name, 'Uji Andrian');
    await b.loadMessages(dariB);
    expect(b.messagesFor(dariB).map((m) => m.text), contains('nanti ketemu di perpus ya'));

    final dmDiServer = await a.api!.fetchMessages(a.token!, dariA.id);
    expect(dmDiServer.single.text, startsWith('enc:v1:'));
    expect(dmDiServer.single.text, isNot(contains('perpus')));

    // ── Balas pesan ──
    await a.loadMessages(_room(a, buatanA.id));
    final asli = a.messagesFor(_room(a, buatanA.id)).first;
    expect(await a.sendMessage(_room(a, buatanA.id), 'siap, aku catat ya', replyTo: asli), isTrue);
    expect(a.messagesFor(_room(a, buatanA.id)).last.replyTo?.ringkas, 'materi rahasia jangan disebar');

    await b.loadMessages(_room(b, buatanA.id));
    expect(b.messagesFor(_room(b, buatanA.id)).last.replyTo?.ringkas, 'materi rahasia jangan disebar',
        reason: 'perangkat lain membaca kutipan balasan (sandinya dibuka di perangkat)');

    // ── Edit pesan: perangkat lain tahu lewat polling ──
    final milikB = b.messagesFor(_room(b, buatanA.id)).firstWhere((m) => m.text == 'siap, makasih infonya');
    expect(await b.editMessage(_room(b, buatanA.id), milikB, 'sudah aku kerjakan'), isTrue);
    a.startPolling(_room(a, buatanA.id));
    var terlihat = false;
    for (var i = 0; i < 20 && !terlihat; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      terlihat = a.messagesFor(_room(a, buatanA.id)).any((m) => m.text == 'sudah aku kerjakan' && m.edited);
    }
    a.stopPolling();
    expect(terlihat, isTrue, reason: 'hasil edit sampai ke perangkat lain tanpa buka ulang chat');

    // ── Hapus untuk semua orang ──
    expect(await b.deleteMessage(_room(b, buatanA.id), milikB), isTrue);
    expect(b.messagesFor(_room(b, buatanA.id)).firstWhere((m) => m.id == milikB.id).isDeleted, isTrue);
    a.startPolling(_room(a, buatanA.id));
    var terhapus = false;
    for (var i = 0; i < 20 && !terhapus; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      terhapus = a.messagesFor(_room(a, buatanA.id)).any((m) => m.id == milikB.id && m.isDeleted);
    }
    a.stopPolling();
    expect(terhapus, isTrue);

    // ── Pin pengumuman (admin) & acara ──
    expect(await a.pinPesan(_room(a, buatanA.id), asli), isTrue);
    await b.refreshRooms(silent: true);
    expect(b.rooms.firstWhere((r) => r.id == buatanA.id).pinned?.id, asli.id, reason: 'pin terlihat anggota lain');
    expect(await b.pinPesan(_room(b, buatanA.id), asli), isFalse, reason: 'bukan admin');

    expect(
      await a.tambahAcara(_room(a, buatanA.id),
          title: 'Kuliah pengganti', startsAt: DateTime.now().add(const Duration(days: 1)), place: 'Zoom'),
      isTrue,
    );
    await b.muatAcara(_room(b, buatanA.id));
    expect(b.acaraFor(buatanA.id).single.title, 'Kuliah pengganti');
    expect(await a.hapusAcara(_room(a, buatanA.id), a.acaraFor(buatanA.id).single), isTrue);

    // ── Logout lalu akun lain di perangkat yang sama ──
    // Pesan & kunci milik akun sebelumnya tidak boleh terbawa.
    await a2.logout();
    final c = a2; // perangkat yang sama dipakai akun baru
    await c.registerAndStart('Uji Salsa', 'uji-c-$unik@sampel.ac.id', 'rahasia-c', nim: '93${unik.substring(unik.length - 8)}');
    await c.refreshRooms(silent: true);
    expect(c.hasSession, isTrue);
    expect(c.rooms.map((r) => r.id), isNot(contains(buatanA.id)), reason: 'room akun sebelumnya tidak terbawa');
    expect(c.messagesFor(buatanA).length, 0, reason: 'chat akun sebelumnya tidak terbawa');
  }, timeout: const Timeout(Duration(minutes: 3)), skip: _url.isEmpty);
}
