// Uji kripto end-to-end: kesesuaian dengan standar (RFC 7748 & 5869),
// kesesuaian format dengan backend (fixture dihasilkan App\Support\E2e.php
// di Laravel, dipakai seeder), dan perilaku saat kunci/password salah.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:project_pertama/services/e2e_crypto.dart';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  // Fixture dari `php backend/tests/fixture_e2e.php` (input tetap, jadi
  // hasilnya selalu sama). Kalau format kripto berubah, buat ulang fixture-nya.
  const privPenerimaHex = '000102030405060708090a0b0c0d0e0f'
      '101112131415161718191a1b1c1d1e1f';
  const kunciRoomHex = 'a0a1a2a3a4a5a6a7a8a9aaabacadaeaf'
      'b0b1b2b3b4b5b6b7b8b9babbbcbdbebf';
  const amplopPhp =
      '3CzKMejkO72R3/fkdcyjNH60eBB9W9dlq6SuSjDDXUTg4eLj5OXm5+jp6uvs7e7v'
      'MDEyMzQ1Njc4OTo7oT9/vWyUvr2NyAMbabRnQlGbhdk+Y5yk8ZpXfE0pd84UvLV+TvpWH2h8'
      'JayW8rWJ';
  const pesanPhp =
      'enc:v1:QEFCQ0RFRkdISUpLhbYXpmozoy39BvEvk5lmdgXiQOtVtonpukIC7vFJrw==';
  const saltIdentitas = 'UFFSU1RVVldYWVpbXF1eXw==';
  const identitas1000 =
      'YGFiY2RlZmdoaWpr3qdg2T31Ok2OT/afjnMbgxhnsFVWiW/SZDgpr5PLxH3vXmGvZrZwpD+dbuoLi6iQ';
  const identitas100000 =
      'YWJjZGVmZ2hpamtsnFp7fYVvJp3gjHH1U4pVILJrsLTuySVA3Jzta3WOEftA2iSaL2qMGxr6yrOb8kZJ';

  Uint8List dariHex(String s) {
    final out = Uint8List(s.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  final privPenerima = dariHex(privPenerimaHex);
  final kunciRoom = dariHex(kunciRoomHex);
  final aad = E2eCrypto.aadAmplop('7', '3');

  group('E2eCrypto', () {
    test('X25519 sesuai RFC 7748', () async {
      final alice = dariHex(
        '77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a',
      );
      expect(
        hex(await E2eCrypto.publikDariPriv(alice)),
        '8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a',
      );
    });

    test('membuka amplop, pesan, dan cadangan identitas buatan backend', () async {
      expect(hex((await E2eCrypto.bukaAmplop(amplopPhp, privPenerima, aad))!), kunciRoomHex);
      expect(await E2eCrypto.dekripPesan(pesanPhp, kunciRoom), 'rapat jam 19.00');

      final salt = base64Decode(saltIdentitas);
      expect(
        hex((await E2eCrypto.bukaIdentitas(identitas100000, 'password123', salt))!),
        privPenerimaHex,
      );
    });

    test('amplop hanya terbuka oleh penerima dan di room yang tepat', () async {
      final orangLain = E2eCrypto.acak(32);
      expect(await E2eCrypto.bukaAmplop(amplopPhp, orangLain, aad), isNull);
      expect(await E2eCrypto.bukaAmplop(amplopPhp, privPenerima, E2eCrypto.aadAmplop('8', '3')), isNull);
      expect(await E2eCrypto.bukaAmplop('bukan-base64-valid==', privPenerima, aad), isNull);

      final buatanSendiri = await E2eCrypto.segelKunci(kunciRoom, await E2eCrypto.publikDariPriv(privPenerima), aad);
      expect(await E2eCrypto.bukaAmplop(buatanSendiri, privPenerima, aad), kunciRoom);
      expect(await E2eCrypto.bukaAmplop(buatanSendiri, orangLain, aad), isNull);
    });

    test('pesan terenkripsi tidak memuat teks asli', () async {
      final sandi = await E2eCrypto.enkripPesan('soal uts jangan disebar dulu ya', kunciRoom);

      expect(sandi, startsWith('enc:v1:'));
      expect(sandi, isNot(contains('uts')));
      expect(await E2eCrypto.dekripPesan(sandi, kunciRoom), 'soal uts jangan disebar dulu ya');
      expect(await E2eCrypto.dekripPesan(sandi, E2eCrypto.acak(32)), isNull);
      expect(await E2eCrypto.dekripPesan('pesan polos', kunciRoom), isNull);
      // Teks sama tetap menghasilkan sandi berbeda tiap kirim.
      expect(await E2eCrypto.enkripPesan('soal uts jangan disebar dulu ya', kunciRoom), isNot(sandi));
    });

    test('cadangan identitas hanya terbuka dengan password benar', () async {
      final salt = base64Decode(saltIdentitas);
      expect(
        (await E2eCrypto.bukaIdentitas(identitas1000, 'password123', salt, iterasi: 1000))!,
        privPenerima,
      );
      expect(await E2eCrypto.bukaIdentitas(identitas1000, 'password12', salt, iterasi: 1000), isNull);
      expect(
        await E2eCrypto.bukaIdentitas(identitas1000, 'password123', E2eCrypto.acak(16), iterasi: 1000),
        isNull,
      );

      final bungkus = await E2eCrypto.bungkusIdentitas(privPenerima, 'rahasia-ku', salt, iterasi: 1000);
      expect(await E2eCrypto.bukaIdentitas(bungkus, 'rahasia-ku', salt, iterasi: 1000), privPenerima);
    });
  });
}
