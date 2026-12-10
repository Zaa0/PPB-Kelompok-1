// Uji enkripsi pesan (AES-256-GCM) dan kesesuaian format dengan backend
// (App\Support\E2e.php di Laravel).
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:project_pertama/services/e2e_crypto.dart';

void main() {
  const kunciRoomHex = 'a0a1a2a3a4a5a6a7a8a9aaabacadaeaf'
      'b0b1b2b3b4b5b6b7b8b9babbbcbdbebf';
  const pesanPhp =
      'enc:v1:QEFCQ0RFRkdISUpLhbYXpmozoy39BvEvk5lmdgXiQOtVtonpukIC7vFJrw==';

  Uint8List dariHex(String s) {
    final out = Uint8List(s.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  final kunciRoom = dariHex(kunciRoomHex);

  group('E2eCrypto', () {
    test('membuka pesan terenkripsi buatan backend PHP', () async {
      expect(await E2eCrypto.dekripPesan(pesanPhp, kunciRoom), 'rapat jam 19.00');
    });

    test('pesan terenkripsi tidak memuat teks asli', () async {
      final sandi = await E2eCrypto.enkripPesan('soal uts jangan disebar dulu ya', kunciRoom);

      expect(sandi, startsWith('enc:v1:'));
      expect(sandi, isNot(contains('uts')));
      expect(await E2eCrypto.dekripPesan(sandi, kunciRoom), 'soal uts jangan disebar dulu ya');
      expect(await E2eCrypto.dekripPesan(sandi, E2eCrypto.acak(32)), isNull);
      expect(await E2eCrypto.dekripPesan('pesan polos', kunciRoom), isNull);
      // Teks sama tetap menghasilkan sandi berbeda tiap kirim (nonce acak).
      expect(await E2eCrypto.enkripPesan('soal uts jangan disebar dulu ya', kunciRoom), isNot(sandi));
    });

    test('pure Dart AES-GCM (mode HTTP LAN tanpa WebCrypto) cocok dengan backend PHP', () async {
      final prev = BrowserCryptography.defaultInstance;
      Cryptography.instance = DartCryptography.defaultInstance;
      try {
        expect(await E2eCrypto.dekripPesan(pesanPhp, kunciRoom), 'rapat jam 19.00');
        final sandi = await E2eCrypto.enkripPesan('pesan lewat wifi http', kunciRoom);
        expect(await E2eCrypto.dekripPesan(sandi, kunciRoom), 'pesan lewat wifi http');
      } finally {
        Cryptography.instance = prev;
      }
    });
  });
}
