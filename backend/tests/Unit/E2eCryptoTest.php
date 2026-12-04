<?php

namespace Tests\Unit;

use App\Support\E2e;
use PHPUnit\Framework\TestCase;

class E2eCryptoTest extends TestCase
{
    private function hex(string $s): string
    {
        return (string) hex2bin($s);
    }

    public function test_x25519_sesuai_rfc_7748(): void
    {
        $a = $this->hex('77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a');
        $b = $this->hex('5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb');
        $pubA = $this->hex('8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a');
        $pubB = $this->hex('de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f');
        $rahasia = $this->hex('4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742');

        $this->assertSame(bin2hex($pubA), bin2hex(E2e::publikDariPriv($a)));
        $this->assertSame(bin2hex($pubB), bin2hex(E2e::publikDariPriv($b)));
        $this->assertSame(bin2hex($rahasia), bin2hex(E2e::ecdh($a, $pubB)));
        $this->assertSame(bin2hex($rahasia), bin2hex(E2e::ecdh($b, $pubA)));
    }

    public function test_hkdf_sesuai_rfc_5869(): void
    {
        $hasil = E2e::hkdf(
            str_repeat("\x0b", 22),
            $this->hex('000102030405060708090a0b0c'),
            $this->hex('f0f1f2f3f4f5f6f7f8f9'),
        );

        $this->assertSame(
            '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf',
            bin2hex($hasil),
        );
    }

    public function test_amplop_hanya_terbuka_oleh_penerima_dan_room_yang_tepat(): void
    {
        $priv = E2e::acak(32);
        $lain = E2e::acak(32);
        $kunci = E2e::acak(32);
        $aad = E2e::aadAmplop(7, 3);

        $amplop = E2e::segelKunci($kunci, E2e::publikDariPriv($priv), $aad);

        $this->assertSame(bin2hex($kunci), bin2hex((string) E2e::bukaAmplop($amplop, $priv, $aad)));
        $this->assertNull(E2e::bukaAmplop($amplop, $lain, $aad));
        $this->assertNull(E2e::bukaAmplop($amplop, $priv, E2e::aadAmplop(8, 3)));
        $this->assertNull(E2e::bukaAmplop('bukan-base64-valid==', $priv, $aad));
    }

    public function test_cadangan_identitas_hanya_terbuka_dengan_password_benar(): void
    {
        $priv = E2e::acak(32);
        $salt = E2e::acak(16);

        $bungkus = E2e::bungkusIdentitas($priv, 'password123', $salt, null, 1000);

        $this->assertSame(bin2hex($priv), bin2hex((string) E2e::bukaIdentitas($bungkus, 'password123', $salt, 1000)));
        $this->assertNull(E2e::bukaIdentitas($bungkus, 'password12', $salt, 1000));
        $this->assertNull(E2e::bukaIdentitas($bungkus, 'password123', E2e::acak(16), 1000));
    }

    public function test_pesan_terenkripsi_tidak_memuat_teks_asli(): void
    {
        $kunci = E2e::acak(32);

        $pesan = E2e::enkripPesan('soal uts jangan disebar dulu ya', $kunci);

        $this->assertStringStartsWith('enc:v1:', $pesan);
        $this->assertStringNotContainsString('uts', $pesan);
        $this->assertSame('soal uts jangan disebar dulu ya', E2e::dekripPesan($pesan, $kunci));
        $this->assertNull(E2e::dekripPesan($pesan, E2e::acak(32)));
        $this->assertNull(E2e::dekripPesan('pesan polos', $kunci));

        // Teks sama tetap menghasilkan sandi berbeda (nonce acak).
        $this->assertNotSame($pesan, E2e::enkripPesan('soal uts jangan disebar dulu ya', $kunci));
    }

    public function test_aes_gcm_fallback_openssl_sama_dengan_sodium(): void
    {
        if (! sodium_crypto_aead_aes256gcm_is_available()) {
            $this->markTestSkipped('AES-GCM libsodium tidak tersedia di prosesor ini');
        }

        $kunci = E2e::acak(32);
        $nonce = E2e::acak(12);
        $terang = 'tes kecocokan';
        $aad = 'data-tambahan';

        $tag = '';
        $ct = openssl_encrypt($terang, 'aes-256-gcm', $kunci, OPENSSL_RAW_DATA, $nonce, $tag, $aad, 16);

        $this->assertSame(
            bin2hex(sodium_crypto_aead_aes256gcm_encrypt($terang, $aad, $nonce, $kunci)),
            bin2hex($ct.$tag),
        );
        $this->assertSame($terang, E2e::aesGcmDekrip($ct.$tag, $kunci, $nonce, $aad));
    }
}
