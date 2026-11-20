// Kripto end-to-end ala WhatsApp (versi sederhana untuk demo):
// - Pesan dienkripsi AES-256-GCM DI PERANGKAT sebelum dikirim; server hanya
//   menyimpan ciphertext (awalan "enc:v1:") sehingga pemilik database tidak
//   bisa membaca isi pesan.
// - Kunci room grup diturunkan dari kode undangan (HKDF) - kode asli tidak
//   pernah dikirim ke server (server hanya simpan hash-nya).
// - Chat pribadi memakai ECDH X25519: dua HP menukar kunci publik lalu
//   menurunkan kunci rahasia yang sama tanpa server ikut tahu.
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart' as hashlib;

class RoomCrypto {
  static const _awalan = 'enc:v1:';
  static const _infoKunci = 'unitalk-room-key';

  static final AesGcm _aes = AesGcm.with256bits();
  static final X25519 _x25519 = X25519();
  static final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  /// Hash kode undangan (SHA-256 hex). Yang dikirim/disimpan server hanya
  /// ini, jadi pemilik database tidak bisa menurunkan kunci room.
  static String hashKode(String kode) {
    return hashlib.sha256
        .convert(utf8.encode(kode.toUpperCase().trim()))
        .toString();
  }

  /// Kunci room dari kode undangan + salt (dari server, bukan rahasia).
  static Future<Uint8List> kunciDariKode(String kode, String salt) async {
    final secret = await _hkdf.deriveKey(
      secretKey: SecretKey(utf8.encode(kode.toUpperCase().trim())),
      nonce: utf8.encode(salt),
      info: utf8.encode(_infoKunci),
    );
    return Uint8List.fromList(await secret.extractBytes());
  }

  /// Kunci chat pribadi dari ECDH (kunci privatku + kunci publik lawan).
  static Future<Uint8List> kunciDariEcdh({
    required Uint8List privateSeed,
    required Uint8List peerPublicKey,
    required String salt,
  }) async {
    final myPair = await _x25519.newKeyPairFromSeed(privateSeed);
    final peer = SimplePublicKey(peerPublicKey, type: KeyPairType.x25519);
    final shared = await _x25519.sharedSecretKey(
      keyPair: myPair,
      remotePublicKey: peer,
    );
    final secret = await _hkdf.deriveKey(
      secretKey: shared,
      nonce: utf8.encode(salt),
      info: utf8.encode(_infoKunci),
    );
    return Uint8List.fromList(await secret.extractBytes());
  }

  /// Enkripsi teks -> `enc:v1:<base64 nonce+cipher+tag>`.
  static Future<String> enkrip(String plaintext, Uint8List key) async {
    final box = await _aes.encrypt(
      utf8.encode(plaintext),
      secretKey: SecretKey(key),
    );
    final bytes = <int>[...box.nonce, ...box.cipherText, ...box.mac.bytes];
    return '$_awalan${base64Encode(bytes)}';
  }

  /// Dekripsi "enc:v1:..." -> teks asli; null kalau bukan ciphertext atau
  /// kunci tidak cocok (dipakai pesan lama yang masih plaintext).
  static Future<String?> dekrip(String payload, Uint8List? key) async {
    if (!payload.startsWith(_awalan) || key == null) return null;
    try {
      final raw = base64Decode(payload.substring(_awalan.length));
      final nonce = raw.sublist(0, 12);
      final mac = Mac(raw.sublist(raw.length - 16));
      final cipher = raw.sublist(12, raw.length - 16);
      final terang = await _aes.decrypt(
        SecretBox(cipher, nonce: nonce, mac: mac),
        secretKey: SecretKey(key),
      );
      return utf8.decode(terang);
    } catch (_) {
      return null; // kunci salah / pesan rusak
    }
  }

  // ── Chat pribadi: pasangan kunci X25519 ──
  // Kunci privat = seed acak 32 byte yang disimpan di perangkat (Hive);
  // kunci publiknya diunggah ke server untuk lawan bicara.

  static Future<(Uint8List priv, Uint8List pub)> buatKeypair() async {
    final pair = await _x25519.newKeyPair();
    final priv = await pair.extractPrivateKeyBytes();
    final pub = await pair.extractPublicKey();
    return (Uint8List.fromList(priv), Uint8List.fromList(pub.bytes));
  }

  static Future<Uint8List> publikDariPriv(Uint8List privSeed) async {
    final pair = await _x25519.newKeyPairFromSeed(privSeed);
    final pub = await pair.extractPublicKey();
    return Uint8List.fromList(pub.bytes);
  }
}
