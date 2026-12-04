<?php

// Menghasilkan fixture (hasil kripto dengan input tetap) untuk
// test/e2e_crypto_test.dart di Flutter. Dijalankan dari folder backend:
//   php tests/fixture_e2e.php
// Dipakai untuk memastikan aplikasi dan backend memakai format kripto yang sama.

require __DIR__.'/../vendor/autoload.php';

use App\Support\E2e;

$urut = fn (int $dari, int $n) => pack('C*', ...range($dari, $dari + $n - 1));

$privPenerima = $urut(0x00, 32);
$kunciRoom = $urut(0xa0, 32);
$aad = E2e::aadAmplop('7', '3');

$saltIdentitas = $urut(0x50, 16);

echo 'priv_penerima_hex : ', bin2hex($privPenerima), PHP_EOL;
echo 'kunci_room_hex    : ', bin2hex($kunciRoom), PHP_EOL;
echo 'amplop            : ', E2e::segelDengan($urut(0xc0, 32), $urut(0xe0, 16), $kunciRoom, E2e::publikDariPriv($privPenerima), $aad, $urut(0x30, 12)), PHP_EOL;
echo 'pesan             : ', E2e::enkripPesan('rapat jam 19.00', $kunciRoom, $urut(0x40, 12)), PHP_EOL;
echo 'salt_identitas    : ', base64_encode($saltIdentitas), PHP_EOL;
echo 'identitas_1000    : ', E2e::bungkusIdentitas($privPenerima, 'password123', $saltIdentitas, $urut(0x60, 12), 1000), PHP_EOL;
echo 'identitas_100000  : ', E2e::bungkusIdentitas($privPenerima, 'password123', $saltIdentitas, $urut(0x61, 12), 100000), PHP_EOL;
