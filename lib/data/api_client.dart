import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'dart:typed_data';

import '../config/app_config.dart';
import '../models/app_data.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;

  ApiException(this.message, [this.statusCode]);

  @override
  String toString() => message;
}

class AuthResult {
  final String token;
  final int userId;
  final String name; // nama tampil (alias kalau ada)
  final String realName; // nama panjang asli
  final String? nim;
  final String? email;
  final bool isGuest;
  final String? publicKey; // kunci publik E2E (chat pribadi)

  const AuthResult({
    required this.token,
    required this.userId,
    required this.name,
    required this.realName,
    required this.nim,
    required this.email,
    required this.isGuest,
    this.publicKey,
  });
}

// Hasil pencarian mahasiswa lewat NIM (untuk chat pribadi).
class NimResult {
  final int userId;
  final String name;
  final String realName;
  final String nim;
  final String? publicKey;

  const NimResult({
    required this.userId,
    required this.name,
    required this.realName,
    required this.nim,
    this.publicKey,
  });
}

// Room dari API: model ChatRoom + flag hak akses untuk user sekarang
// + info pesan terakhir (buat deteksi belum dibaca & banner).
class ApiRoom {
  final ChatRoom room;
  final bool isAdmin;
  final bool isMember;
  final int? lastSenderId;
  final String? lastSenderName;
  final DateTime? lastAt;

  const ApiRoom({
    required this.room,
    required this.isAdmin,
    required this.isMember,
    this.lastSenderId,
    this.lastSenderName,
    this.lastAt,
  });
}

class ApiClient {
  final String _base;
  final http.Client _client;

  // Alamat dasar server (dipakai Pengaturan untuk tampilkan/ubah server).
  String get baseUrl => _base;

  // 30 detik: jalur tunnel internet + jaringan HP bisa lambat; 10 detik
  // terlalu ketat sampai app keliru dianggap offline.
  static const _timeout = Duration(seconds: 30);

  ApiClient({String? baseUrl, http.Client? client})
      : _base = baseUrl ?? apiBaseUrl(),
        _client = client ?? http.Client();

  // ── Auth ──

  Future<AuthResult> register({
    required String name,
    required String nim,
    required String email,
    required String password,
  }) async {
    final data = await _call(
      'POST',
      'register',
      body: {
        'name': name,
        'nim': nim,
        'email': email,
        'password': password,
      },
    );
    return _authFrom(data as Map<String, dynamic>);
  }

  Future<AuthResult> login({
    required String email,
    required String password,
  }) async {
    final data = await _call(
      'POST',
      'login',
      body: {'email': email, 'password': password},
    );
    return _authFrom(data as Map<String, dynamic>);
  }

  Future<AuthResult> guest() async {
    final data = await _call('POST', 'guest');
    return _authFrom(data as Map<String, dynamic>);
  }

  Future<void> logout(String token) async {
    await _call('POST', 'logout', token: token);
  }

  Future<AuthResult> me(String token) async {
    final data = await _call('GET', 'me', token: token);
    final user = (data as Map<String, dynamic>)['user'] as Map<String, dynamic>;
    return AuthResult(
      token: token,
      userId: (user['id'] as num).toInt(),
      name: (user['name'] ?? 'User') as String,
      realName: (user['real_name'] ?? user['name'] ?? 'User') as String,
      nim: user['nim'] as String?,
      email: user['email'] as String?,
      isGuest: user['is_guest'] == true,
      publicKey: user['public_key'] as String?,
    );
  }

  // Ubah NAMA TAMPIL (alias) dan/atau unggah kunci publik E2E.
  Future<void> updateAlias(
    String token,
    String alias, {
    String? publicKey,
  }) async {
    await _call(
      'PATCH',
      'me',
      token: token,
      body: {'alias': alias, 'public_key': ?publicKey},
    );
  }

  // Cari mahasiswa lain lewat NIM (add friend ala game).
  Future<NimResult> findByNim(String token, String nim) async {
    final data = await _call('GET', 'users/by-nim/$nim', token: token);
    final u = (data as Map<String, dynamic>)['user'] as Map<String, dynamic>;
    return NimResult(
      userId: (u['id'] as num).toInt(),
      name: (u['name'] ?? 'User') as String,
      realName: (u['real_name'] ?? u['name'] ?? 'User') as String,
      nim: (u['nim'] ?? '') as String,
      publicKey: u['public_key'] as String?,
    );
  }

  // Mulai/buka percakapan pribadi 1 lawan 1 dengan pemilik NIM.
  Future<ApiRoom> startDm(String token, String nim) async {
    final data = await _call(
      'POST',
      'rooms/dm',
      token: token,
      body: {'nim': nim},
    );
    return _roomFrom((data as Map<String, dynamic>)['room'] as Map<String, dynamic>);
  }

  // ── Room ──

  Future<List<ApiRoom>> fetchRooms(String token) async {
    final data = await _call('GET', 'rooms', token: token);
    final list = (data as Map<String, dynamic>)['rooms'] as List<dynamic>;
    return list
        .map((j) => _roomFrom(j as Map<String, dynamic>))
        .toList();
  }

  Future<ApiRoom> createRoom(
    String token, {
    required String name,
    String description = '',
    required String category,
    String? inviteCodeHash, // hash kode undangan (E2E) - server tak lihat kode
  }) async {
    final data = await _call(
      'POST',
      'rooms',
      token: token,
      body: {
        'name': name,
        'description': description,
        'category': category,
        'invite_code_hash': ?inviteCodeHash,
      },
    );
    return _roomFrom((data as Map<String, dynamic>)['room'] as Map<String, dynamic>);
  }

  Future<ApiRoom> joinByCode(String token, String code) async {
    final data = await _call(
      'POST',
      'rooms/join',
      token: token,
      body: {'code': code},
    );
    return _roomFrom((data as Map<String, dynamic>)['room'] as Map<String, dynamic>);
  }

  Future<void> deleteRoom(String token, String roomId) async {
    await _call('DELETE', 'rooms/$roomId', token: token);
  }

  // ── Chat ──

  Future<List<ChatMessage>> fetchMessages(String token, String roomId, {int? after}) async {
    final path = after == null ? 'rooms/$roomId/messages' : 'rooms/$roomId/messages?after=$after';
    final data = await _call('GET', path, token: token);
    final list = (data as Map<String, dynamic>)['messages'] as List<dynamic>;
    return list.map((j) => _messageFrom(j as Map<String, dynamic>)).toList();
  }

  Future<ChatMessage> sendMessage(
    String token,
    String roomId,
    String text, {
    Uint8List? fileBytes,
    String? fileName,
  }) async {
    if (fileBytes != null) {
      // Multipart untuk lampiran (foto/dokumen).
      final uri = Uri.parse('$_base/rooms/$roomId/messages');
      final req = http.MultipartRequest('POST', uri)
        ..headers['Authorization'] = 'Bearer $token'
        ..headers['Accept'] = 'application/json'
        ..fields['text'] = text
        ..files.add(
          http.MultipartFile.fromBytes(
            'file',
            fileBytes,
            filename: fileName ?? 'lampiran',
          ),
        );
      http.Response res;
      try {
        final streamed = await req.send().timeout(_timeout);
        res = await http.Response.fromStream(streamed);
      } catch (_) {
        throw ApiException(
          'Tidak bisa terhubung ke server. Pastikan backend sudah jalan.',
        );
      }
      if (res.statusCode >= 400) {
        String message = 'Gagal mengirim lampiran (kode ${res.statusCode})';
        try {
          final j = jsonDecode(res.body);
          if (j is Map && j['message'] != null) message = j['message'].toString();
        } catch (_) {}
        throw ApiException(message, res.statusCode);
      }
      final data = jsonDecode(res.body);
      return _messageFrom(
        (data as Map<String, dynamic>)['message'] as Map<String, dynamic>,
      );
    }

    final data = await _call(
      'POST',
      'rooms/$roomId/messages',
      token: token,
      body: {'text': text},
    );
    return _messageFrom((data as Map<String, dynamic>)['message'] as Map<String, dynamic>);
  }

  Future<void> deleteMessage(String token, String messageId) async {
    await _call('DELETE', 'messages/$messageId', token: token);
  }

  // ── Member ──

  Future<List<RoomMember>> fetchMembers(String token, String roomId) async {
    final data = await _call('GET', 'rooms/$roomId/members', token: token);
    final list = (data as Map<String, dynamic>)['members'] as List<dynamic>;
    return list
        .map((j) => RoomMember(
              id: '${(j as Map<String, dynamic>)['id']}',
              name: (j['name'] ?? 'User') as String,
              realName: (j['real_name'] ?? j['name'] ?? 'User') as String,
              nim: j['nim'] as String?,
              isAdmin: j['is_admin'] == true,
              isGuest: j['is_guest'] == true,
            ))
        .toList();
  }

  Future<void> kick(String token, String roomId, String userId) async {
    await _call('POST', 'rooms/$roomId/kick', token: token, body: {'user_id': int.parse(userId)});
  }

  // ── Mapping & HTTP helper ──

  AuthResult _authFrom(Map<String, dynamic> data) {
    final user = data['user'] as Map<String, dynamic>;
    return AuthResult(
      token: (data['token'] ?? '') as String,
      userId: (user['id'] as num).toInt(),
      name: (user['name'] ?? 'User') as String,
      realName: (user['real_name'] ?? user['name'] ?? 'User') as String,
      nim: user['nim'] as String?,
      email: user['email'] as String?,
      isGuest: user['is_guest'] == true,
      publicKey: user['public_key'] as String?,
    );
  }

  ApiRoom _roomFrom(Map<String, dynamic> j) {
    final category = (j['category'] ?? 'matkul') as String;
    final last = j['last_message'] as Map<String, dynamic>?;
    return ApiRoom(
      isAdmin: j['is_admin'] == true,
      isMember: j['is_member'] == true,
      lastSenderId: last?['sender_id'] == null ? null : (last!['sender_id'] as num).toInt(),
      lastSenderName: last?['sender_name'] as String?,
      lastAt: DateTime.tryParse((last?['created_at'] ?? '') as String)?.toLocal(),
      room: ChatRoom(
        id: '${j['id']}',
        name: (j['name'] ?? '') as String,
        category: category,
        lastMessage: (last?['text'] ?? j['description'] ?? '') as String,
        lastTime: _shortTime(last?['created_at'] as String?),
        unreadCount: 0,
        memberIds: ((j['members'] as List<dynamic>?) ?? const [])
            .map((e) => '$e')
            .toList(),
        createdById: '${j['created_by'] ?? ''}',
        icon: category == 'pribadi'
            ? iconForCategory('pribadi')
            : iconForRoomName(j['name'] ?? ''),
        color: colorForCategory(category),
        inviteCode: (j['invite_code'] ?? '') as String,
        keySalt: (j['key_salt'] ?? '') as String,
        peerPublicKey: (j['peer_public_key'] ?? '') as String,
        allowGuest: j['allow_guest'] == true,
      ),
    );
  }

  ChatMessage _messageFrom(Map<String, dynamic> j) {
    final url = _urlLampiran(j['attachment_url'] as String?);
    final nama = j['attachment_name'] as String?;
    return ChatMessage(
      id: '${j['id']}',
      senderId: '${j['sender_id'] ?? ''}',
      senderName: (j['sender_name'] ?? 'Guest') as String,
      text: (j['text'] ?? '') as String,
      // URL lampiran dari server relatif (/attachments/..) - tambahkan
      // alamat server supaya bisa dimuat dari HP maupun web.
      attachmentUrl: url,
      // Nama asli file dari server; bila kosong, ambil dari akhiran URL
      // (misal .../abc.m4a) supaya jenis file tetap dikenali.
      attachmentName:
          nama ?? url?.split('?').first.split('/').last,
      attachmentSize: (j['attachment_size'] as num?)?.toInt(),
      // Flag foto dari server, atau deteksi dari ekstensi URL.
      attachmentIsImage: j['is_image'] == true ||
          (url != null &&
              const ['.jpg', '.jpeg', '.png', '.gif', '.webp'].any(
                (ext) => url.toLowerCase().split('?').first.endsWith(ext),
              )),
      // Konversi ke zona waktu lokal supaya jam di bubble konsisten.
      createdAt:
          DateTime.tryParse((j['created_at'] ?? '') as String)?.toLocal() ??
              DateTime.now(),
    );
  }

  // Ubah path lampiran relatif jadi URL penuh ke server.
  String? _urlLampiran(String? path) {
    if (path == null || path.isEmpty) return null;
    if (path.startsWith('http')) return path;
    return Uri.parse(_base).origin + path;
  }

  String _shortTime(String? iso) {
    final dt = DateTime.tryParse(iso ?? '')?.toLocal();
    if (dt == null) return '';
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Future<dynamic> _call(
    String method,
    String path, {
    String? token,
    Map<String, dynamic>? body,
  }) async {
    http.Response res;
    final uri = Uri.parse('$_base/$path');
    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json; charset=utf-8',
      if (token != null) 'Authorization': 'Bearer $token',
    };

    try {
      switch (method) {
        case 'POST':
          res = await _client
              .post(uri, headers: headers, body: jsonEncode(body ?? {}))
              .timeout(_timeout);
        case 'PATCH':
          res = await _client
              .patch(uri, headers: headers, body: jsonEncode(body ?? {}))
              .timeout(_timeout);
        case 'DELETE':
          res = await _client.delete(uri, headers: headers).timeout(_timeout);
        default:
          res = await _client.get(uri, headers: headers).timeout(_timeout);
      }
    } catch (_) {
      throw ApiException('Tidak bisa terhubung ke server. Pastikan backend sudah jalan.');
    }

    if (res.statusCode >= 400) {
      String message = 'Terjadi kesalahan (kode ${res.statusCode})';
      try {
        final j = jsonDecode(res.body);
        if (j is Map && j['message'] != null) {
          message = j['message'].toString();
        }
      } catch (_) {
        // Body bukan JSON, pakai pesan default.
      }
      throw ApiException(message, res.statusCode);
    }

    if (res.body.isEmpty) return null;
    return jsonDecode(res.body);
  }
}
