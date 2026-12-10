<?php

namespace Tests\Unit;

use App\Support\E2e;
use PHPUnit\Framework\TestCase;

class E2eCryptoTest extends TestCase
{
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

    public function test_aes_gcm_roundtrip_dengan_aad(): void
    {
        $kunci = E2e::acak(32);
        $nonce = E2e::acak(12);
        $terang = 'tes kecocokan';
        $aad = 'data-tambahan';

        $tersegel = E2e::aesGcmEnkrip($terang, $kunci, $nonce, $aad);

        $this->assertSame($terang, E2e::aesGcmDekrip($tersegel, $kunci, $nonce, $aad));
        $this->assertNull(E2e::aesGcmDekrip($tersegel, $kunci, $nonce, 'aad-salah'));
    }
}
