// Enkripsi pesan chat (AES-256-GCM).
//
// Format pesan: "enc:v1:" + base64(nonce[12] + ciphertext + tag[16]).
// Sama persis dengan App\Support\E2e.php di backend.
// Berjalan cepat di Android, Windows, maupun browser (baik HTTPS maupun HTTP LAN).
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class E2eCrypto {
  E2eCrypto._();

  static const String awalanPesan = 'enc:v1:';

  static final AesGcm _aes = AesGcm.with256bits();
  static final Random _random = Random.secure();

  static bool adalahTerenkripsi(String teks) => teks.startsWith(awalanPesan);

  static Uint8List acak(int panjang) {
    final bytes = Uint8List(panjang);
    for (var i = 0; i < panjang; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  /// Isi: nonce(12) + teks terenkripsi + tag(16).
  static Future<String> enkripPesan(String teks, Uint8List kunci) async {
    // Generate nonce explicitly; HTTP LAN does not expose WebCrypto.subtle.
    final box = await _aes.encrypt(
      utf8.encode(teks),
      secretKey: SecretKey(kunci),
      nonce: acak(12),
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
    try {
      final baku = base64Decode(payload.substring(awalanPesan.length));
      if (baku.length < 12 + 16) return null;
      final nonce = baku.sublist(0, 12);
      final mac = Mac(baku.sublist(baku.length - 16));
      final cipher = baku.sublist(12, baku.length - 16);
      final buka = await _aes.decrypt(
        SecretBox(cipher, nonce: nonce, mac: mac),
        secretKey: SecretKey(kunci),
      );
      return utf8.decode(buka);
    } catch (_) {
      return null;
    }
  }
}
