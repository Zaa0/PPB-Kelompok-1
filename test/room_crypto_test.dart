// Uji kripto end-to-end: determinisme kunci, enkripsi-dekripsi bulat,
// ketahanan terhadap kunci salah, dan kesamaan kunci ECDH di kedua sisi.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:project_pertama/services/room_crypto.dart';

void main() {
  test('hashKode deterministik dan tidak menyimpan kode asli', () {
    final h1 = RoomCrypto.hashKode('UT-1234');
    final h2 = RoomCrypto.hashKode(' ut-1234 ');
    expect(h1, h2); // kapital & spasi tak pengaruh
    expect(h1.length, 64);
    expect(h1.contains('1234'), isFalse); // kode asli bocor?
  });

  test('kunci dari kode + salt sama untuk pihak yang berkode sama', () async {
    final a = await RoomCrypto.kunciDariKode('UT-5678', 'salt-demo');
    final b = await RoomCrypto.kunciDariKode('UT-5678', 'salt-demo');
    final c = await RoomCrypto.kunciDariKode('UT-9999', 'salt-demo');
    expect(a, b);
    expect(a, isNot(c)); // kode beda = kunci beda
  });

  test('enkrip -> dekrip mengembalikan teks asli', () async {
    final kunci = await RoomCrypto.kunciDariKode('UT-5678', 'salt-demo');
    const pesan = 'Rapat kelompok jam 19.00 di perpus ya!';
    final chip = await RoomCrypto.enkrip(pesan, kunci);
    expect(chip.startsWith('enc:v1:'), isTrue);
    expect(chip.contains(pesan), isFalse); // plaintext tak terlihat
    final terang = await RoomCrypto.dekrip(chip, kunci);
    expect(terang, pesan);
  });

  test('kunci salah tidak bisa membaca ciphertext', () async {
    final kunciBenar = await RoomCrypto.kunciDariKode('UT-5678', 'salt-demo');
    final kunciSalah = await RoomCrypto.kunciDariKode('UT-0000', 'salt-demo');
    final chip = await RoomCrypto.enkrip('rahasia', kunciBenar);
    expect(await RoomCrypto.dekrip(chip, kunciSalah), isNull);
    // Pesan lama tanpa awalan enc:v1: dibiarkan apa adanya.
    expect(await RoomCrypto.dekrip('pesan biasa', kunciBenar), isNull);
  });

  test('ECDH: dua pasang kunci menurunkan kunci rahasia yang sama', () async {
    final (privA, pubA) = await RoomCrypto.buatKeypair();
    final (privB, pubB) = await RoomCrypto.buatKeypair();

    final kunciA = await RoomCrypto.kunciDariEcdh(
      privateSeed: privA,
      peerPublicKey: pubB,
      salt: 'dm-salt',
    );
    final kunciB = await RoomCrypto.kunciDariEcdh(
      privateSeed: privB,
      peerPublicKey: pubA,
      salt: 'dm-salt',
    );
    expect(kunciA, kunciB);

    // Pesan A -> B tetap terbaca dengan kunci yang diturunkan sendiri.
    final chip = await RoomCrypto.enkrip('halo, ini chat pribadi', kunciA);
    expect(await RoomCrypto.dekrip(chip, kunciB), 'halo, ini chat pribadi');
  });

  test('enkripsi menghasilkan ciphertext berbeda tiap kirim (nonce acak)', () async {
    final kunci = await RoomCrypto.kunciDariKode('UT-5678', 'salt-demo');
    final c1 = await RoomCrypto.enkrip('sama', kunci);
    final c2 = await RoomCrypto.enkrip('sama', kunci);
    expect(c1, isNot(c2));
    final d = await RoomCrypto.dekrip(c2, kunci);
    expect(d, 'sama');
  });

  test('seed kunci privat 32 byte menghasilkan kunci publik stabil', () async {
    final seed = base64Decode(
      'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
    );
    final pub1 = await RoomCrypto.publikDariPriv(seed);
    final pub2 = await RoomCrypto.publikDariPriv(seed);
    expect(pub1, pub2);
  });
}
