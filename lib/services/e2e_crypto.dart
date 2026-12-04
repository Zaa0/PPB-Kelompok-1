// Kripto end-to-end (ala WhatsApp) - semua proses terjadi di perangkat user,
// server hanya menyimpan hasil enkripsi dan "amplop" kunci.
//
//  - Pesan chat      : AES-256-GCM dengan kunci room acak (awalan "enc:v1:").
//  - Kunci room      : dibuat acak oleh anggota pertama, lalu disegel
//                      ("amplop") untuk tiap anggota memakai kunci publik
//                      X25519 si anggota + HKDF. Kode undangan tidak berhubungan
//                      dengan kunci, jadi tidak bisa ditebak dari database.
//  - Identitas       : pasangan kunci X25519 per akun. Kunci privat disimpan
//                      di perangkat; cadangannya diunggah dalam keadaan
//                      terenkripsi dengan password (PBKDF2) supaya user bisa
//                      login di perangkat lain.
//
// Formatnya sama persis dengan App\Support\E2e.php di backend (dipakai seeder).
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class E2eCrypto {
  E2eCrypto._();

  static const String awalanPesan = 'enc:v1:';
  static const String infoAmplop = 'unitalk-amplop-v1';

  /// Banyak putaran PBKDF2 untuk kunci pembuka cadangan identitas.
  static int iterasiKdf = 100000;

  static final AesGcm _aes = AesGcm.with256bits();
  static final X25519 _x25519 = X25519();
  static final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final Random _random = Random.secure();

  static bool adalahTerenkripsi(String teks) => teks.startsWith(awalanPesan);

  static Uint8List acak(int panjang) {
    final bytes = Uint8List(panjang);
    for (var i = 0; i < panjang; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  // ── Identitas ──

  /// Kunci publik (32 byte) dari kunci privat (32 byte).
  static Future<Uint8List> publikDariPriv(Uint8List priv) async {
    final pair = await _x25519.newKeyPairFromSeed(priv);
    final pub = await pair.extractPublicKey();
    return Uint8List.fromList(pub.bytes);
  }

  /// Cadangan kunci privat, terenkripsi dengan kunci turunan password.
  /// Isi: nonce(12) + kunci privat terenkripsi(32) + tag(16).
  static Future<String> bungkusIdentitas(
    Uint8List priv,
    String password,
    Uint8List salt, {
    int? iterasi,
  }) async {
    final kdk = await _kunciDariPassword(password, salt, iterasi ?? iterasiKdf);
    final box = await _aes.encrypt(priv, secretKey: SecretKey(kdk));
    return base64Encode([...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  /// Buka cadangan identitas; null kalau password salah atau data rusak.
  static Future<Uint8List?> bukaIdentitas(
    String bungkus,
    String password,
    Uint8List salt, {
    int? iterasi,
  }) async {
    final kdk = await _kunciDariPassword(password, salt, iterasi ?? iterasiKdf);
    final buka = await _bukaAes(bungkus, kdk, panjang: 12 + 32 + 16);
    return buka == null ? null : Uint8List.fromList(buka);
  }

  static Future<Uint8List> _kunciDariPassword(
    String password,
    Uint8List salt,
    int iterasi,
  ) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterasi,
      bits: 256,
    );
    final kunci = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
    return Uint8List.fromList(await kunci.extractBytes());
  }

  // ── Amplop kunci room ──

  /// Data tambahan pencegah salah tempat: amplop room A tak berlaku di room B.
  static String aadAmplop(String roomId, String userId) =>
      '$infoAmplop|$roomId|$userId';

  /// Segel kunci room untuk satu penerima. Isi amplop (base64):
  /// kunci publik sementara(32) + salt(16) + nonce(12) + kunci terenkripsi(32)
  /// + tag(16).
  static Future<String> segelKunci(
    Uint8List kunci,
    Uint8List pubPenerima,
    String aad,
  ) async {
    final sementara = await _x25519.newKeyPair();
    final pubSementara = await sementara.extractPublicKey();
    final salt = acak(16);
    final kek = await _hkdfDariEcdh(
      sementara,
      SimplePublicKey(pubPenerima, type: KeyPairType.x25519),
      salt,
    );
    final tersegel = await _aes.encrypt(
      kunci,
      secretKey: SecretKey(kek),
      aad: utf8.encode(aad),
    );
    return base64Encode([
      ...pubSementara.bytes,
      ...salt,
      ...tersegel.nonce,
      ...tersegel.cipherText,
      ...tersegel.mac.bytes,
    ]);
  }

  /// Buka amplop dengan kunci privat penerima; null kalau bukan untuk dia.
  static Future<Uint8List?> bukaAmplop(
    String amplop,
    Uint8List priv,
    String aad,
  ) async {
    Uint8List baku;
    try {
      baku = base64Decode(amplop);
    } catch (_) {
      return null;
    }
    const panjang = 32 + 16 + 12 + 32 + 16;
    if (baku.length != panjang) return null;

    final pubSementara = baku.sublist(0, 32);
    final salt = baku.sublist(32, 48);
    final nonce = baku.sublist(48, 60);
    final tersegel = baku.sublist(60);

    try {
      final pasangan = await _x25519.newKeyPairFromSeed(priv);
      final kek = await _hkdfDariEcdh(
        pasangan,
        SimplePublicKey(pubSementara, type: KeyPairType.x25519),
        salt,
      );
      final terang = await _aes.decrypt(
        SecretBox(
          tersegel.sublist(0, tersegel.length - 16),
          nonce: nonce,
          mac: Mac(tersegel.sublist(tersegel.length - 16)),
        ),
        secretKey: SecretKey(kek),
        aad: utf8.encode(aad),
      );
      return Uint8List.fromList(terang);
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List> _hkdfDariEcdh(
    KeyPair pasangan,
    SimplePublicKey pubLain,
    Uint8List salt,
  ) async {
    final shared = await _x25519.sharedSecretKey(
      keyPair: pasangan,
      remotePublicKey: pubLain,
    );
    final kunci = await _hkdf.deriveKey(
      secretKey: shared,
      nonce: salt,
      info: utf8.encode(infoAmplop),
    );
    return Uint8List.fromList(await kunci.extractBytes());
  }

  // ── Pesan ──

  /// Isi: nonce(12) + teks terenkripsi + tag(16).
  static Future<String> enkripPesan(String teks, Uint8List kunci) async {
    final box = await _aes.encrypt(
      utf8.encode(teks),
      secretKey: SecretKey(kunci),
    );
    return '$awalanPesan${base64Encode([
      ...box.nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ])}';
  }

  /// null kalau bukan pesan terenkripsi, kunci tidak cocok, atau data rusak.
  static Future<String?> dekripPesan(String payload, Uint8List? kunci) async {
    if (kunci == null || !adalahTerenkripsi(payload)) return null;
    final buka = await _bukaAes(
      payload.substring(awalanPesan.length),
      kunci,
      panjangMin: 12 + 16,
    );
    return buka == null ? null : utf8.decode(buka);
  }

  /// Buka satu paket AES-GCM base64 (nonce di depan, tag di belakang).
  static Future<List<int>?> _bukaAes(
    String b64,
    Uint8List kunci, {
    int? panjang,
    int panjangMin = 0,
  }) async {
    try {
      final baku = base64Decode(b64);
      if (panjang != null ? baku.length != panjang : baku.length < panjangMin) {
        return null;
      }
      final nonce = baku.sublist(0, 12);
      final mac = Mac(baku.sublist(baku.length - 16));
      final cipher = baku.sublist(12, baku.length - 16);
      return await _aes.decrypt(
        SecretBox(cipher, nonce: nonce, mac: mac),
        secretKey: SecretKey(kunci),
      );
    } catch (_) {
      return null;
    }
  }
}
