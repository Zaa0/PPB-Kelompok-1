<?php

namespace App\Support;

/**
 * Enkripsi pesan chat menggunakan AES-256-GCM (OpenSSL bawaan PHP, tidak
 * membutuhkan ekstensi sodium).
 *
 * Format pesan: "enc:v1:" + base64(nonce[12] + ciphertext + tag[16]).
 * Sama persis dengan E2eCrypto di aplikasi Flutter.
 */
final class E2e
{
    public const AWALAN_PESAN = 'enc:v1:';

    private function __construct() {}

    public static function acak(int $panjang): string
    {
        return random_bytes($panjang);
    }

    public static function buatKunciRoom(): string
    {
        return base64_encode(self::acak(32));
    }

    public static function aesGcmEnkrip(string $terang, string $kunci, string $nonce, string $aad = ''): string
    {
        $tag = '';
        $ct = openssl_encrypt($terang, 'aes-256-gcm', $kunci, OPENSSL_RAW_DATA, $nonce, $tag, $aad, 16);
        if ($ct === false) {
            throw new \RuntimeException('Enkripsi AES-GCM gagal');
        }

        return $ct.$tag;
    }

    public static function aesGcmDekrip(string $tersegel, string $kunci, string $nonce, string $aad = ''): ?string
    {
        if (strlen($tersegel) < 16) {
            return null;
        }

        $tag = substr($tersegel, -16);
        $ct = substr($tersegel, 0, -16);
        $hasil = openssl_decrypt($ct, 'aes-256-gcm', $kunci, OPENSSL_RAW_DATA, $nonce, $tag, $aad);

        return $hasil === false ? null : $hasil;
    }

    public static function enkripPesan(string $teks, string $kunci, ?string $nonce = null): string
    {
        $nonce = $nonce ?? self::acak(12);

        return self::AWALAN_PESAN.base64_encode($nonce.self::aesGcmEnkrip($teks, $kunci, $nonce));
    }

    public static function dekripPesan(string $payload, string $kunci): ?string
    {
        if (! str_starts_with($payload, self::AWALAN_PESAN)) {
            return null;
        }

        $baku = base64_decode(substr($payload, strlen(self::AWALAN_PESAN)), true);
        if ($baku === false || strlen($baku) < 12 + 16) {
            return null;
        }

        return self::aesGcmDekrip(substr($baku, 12), $kunci, substr($baku, 0, 12));
    }
}
