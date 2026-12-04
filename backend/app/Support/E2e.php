<?php

namespace App\Support;

/**
 * Kripto end-to-end di sisi server.
 *
 * Server TIDAK PERNAH memegang kunci pesan. Helper ini hanya dipakai seeder
 * untuk menyiapkan data demo terenkripsi (kunci room acak, "amplop" kunci
 * untuk tiap anggota, teks pesan) dengan format yang sama persis dengan
 * yang dibuat aplikasi di perangkat user.
 *
 * Bahan yang dipakai (sama dengan aplikasi):
 *  - X25519        : tukar kunci (ECDH) antara pengirim & penerima amplop
 *  - HKDF-SHA256   : turunkan kunci enkripsi dari hasil ECDH
 *  - AES-256-GCM   : enkripsi terautentikasi (pesan, amplop, cadangan kunci)
 *  - PBKDF2-SHA256 : turunkan kunci pembuka cadangan dari password
 */
final class E2e
{
    public const AWALAN_PESAN = 'enc:v1:';

    public const INFO_AMPLOP = 'unitalk-amplop-v1';

    public const ITERASI_KDF = 100000;

    private function __construct() {}

    public static function acak(int $panjang): string
    {
        return random_bytes($panjang);
    }

    // ── X25519 ──

    public static function publikDariPriv(string $priv): string
    {
        return sodium_crypto_scalarmult_base($priv);
    }

    public static function ecdh(string $priv, string $pub): string
    {
        $hasil = sodium_crypto_scalarmult($priv, $pub);

        if ($hasil === false) {
            throw new \RuntimeException('Kunci publik tidak valid');
        }

        return $hasil;
    }

    public static function hkdf(string $ikm, string $salt, string $info, int $panjang = 32): string
    {
        return hash_hkdf('sha256', $ikm, $panjang, $info, $salt);
    }

    public static function pbkdf2(string $password, string $salt, int $iterasi = self::ITERASI_KDF, int $panjang = 32): string
    {
        return hash_pbkdf2('sha256', $password, $salt, $iterasi, $panjang, true);
    }

    // ── AES-256-GCM (nonce 12 byte, tag 16 byte menempel di akhir ciphertext) ──

    public static function aesGcmEnkrip(string $terang, string $kunci, string $nonce, string $aad = ''): string
    {
        if (sodium_crypto_aead_aes256gcm_is_available()) {
            $hasil = sodium_crypto_aead_aes256gcm_encrypt($terang, $aad, $nonce, $kunci);
        } else {
            // Prosesor tanpa dukungan AES-GCM di libsodium: pakai OpenSSL.
            $tag = '';
            $ct = openssl_encrypt($terang, 'aes-256-gcm', $kunci, OPENSSL_RAW_DATA, $nonce, $tag, $aad, 16);
            $hasil = $ct === false ? false : $ct.$tag;
        }

        if ($hasil === false) {
            throw new \RuntimeException('Enkripsi AES-GCM gagal');
        }

        return $hasil;
    }

    public static function aesGcmDekrip(string $tersegel, string $kunci, string $nonce, string $aad = ''): ?string
    {
        if (strlen($tersegel) < 16) {
            return null;
        }

        if (sodium_crypto_aead_aes256gcm_is_available()) {
            $hasil = sodium_crypto_aead_aes256gcm_decrypt($tersegel, $aad, $nonce, $kunci);
        } else {
            $tag = substr($tersegel, -16);
            $ct = substr($tersegel, 0, -16);
            $hasil = openssl_decrypt($ct, 'aes-256-gcm', $kunci, OPENSSL_RAW_DATA, $nonce, $tag, $aad);
        }

        return $hasil === false ? null : $hasil;
    }

    // ── Amplop: kunci room disegel untuk satu penerima ──
    // Isi amplop (base64): kunci publik sementara(32) + salt(16) + nonce(12)
    // + kunci room terenkripsi(32) + tag(16). Hanya pemilik kunci privat
    // penerima yang bisa membukanya - server tinggal meneruskan amplopnya.

    /** Data tambahan pencegah salah tempat: amplop room A tak berlaku di room B. */
    public static function aadAmplop(int|string $roomId, int|string $userId): string
    {
        return self::INFO_AMPLOP.'|'.$roomId.'|'.$userId;
    }

    public static function segelKunci(string $kunci, string $pubPenerima, string $aad, ?string $nonce = null): string
    {
        $privSementara = self::acak(32);
        $salt = self::acak(16);
        $nonce = $nonce ?? self::acak(12);

        return self::segelDengan($privSementara, $salt, $kunci, $pubPenerima, $aad, $nonce);
    }

    /** Parameternya eksplisit supaya hasilnya bisa diuji dan dibuat fixture. */
    public static function segelDengan(string $privSementara, string $salt, string $kunci, string $pubPenerima, string $aad, string $nonce): string
    {
        $kek = self::hkdf(self::ecdh($privSementara, $pubPenerima), $salt, self::INFO_AMPLOP);

        return base64_encode(
            self::publikDariPriv($privSementara).$salt.$nonce.self::aesGcmEnkrip($kunci, $kek, $nonce, $aad)
        );
    }

    public static function bukaAmplop(string $amplop, string $privPenerima, string $aad): ?string
    {
        $baku = base64_decode($amplop, true);
        if ($baku === false || strlen($baku) !== 32 + 16 + 12 + 32 + 16) {
            return null;
        }

        $pubSementara = substr($baku, 0, 32);
        $salt = substr($baku, 32, 16);
        $nonce = substr($baku, 48, 12);
        $tersegel = substr($baku, 60);

        try {
            $kek = self::hkdf(self::ecdh($privPenerima, $pubSementara), $salt, self::INFO_AMPLOP);
        } catch (\RuntimeException) {
            return null;
        }

        return self::aesGcmDekrip($tersegel, $kek, $nonce, $aad);
    }

    // ── Pesan: teks chat terenkripsi dengan kunci room ──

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

    // ── Identitas: cadangan kunci privat yang dienkripsi dengan password ──
    // Isi (base64): nonce(12) + kunci privat terenkripsi(32) + tag(16).
    // Disimpan server supaya user bisa login di perangkat lain; server tetap
    // tidak bisa membukanya karena tidak menyimpan password mentah.

    public static function bungkusIdentitas(string $priv, string $password, string $salt, ?string $nonce = null, ?int $iterasi = null): string
    {
        $kdk = self::pbkdf2($password, $salt, $iterasi ?? self::ITERASI_KDF);
        $nonce = $nonce ?? self::acak(12);

        return base64_encode($nonce.self::aesGcmEnkrip($priv, $kdk, $nonce));
    }

    public static function bukaIdentitas(string $bungkus, string $password, string $salt, ?int $iterasi = null): ?string
    {
        $baku = base64_decode($bungkus, true);
        if ($baku === false || strlen($baku) !== 12 + 32 + 16) {
            return null;
        }

        $kdk = self::pbkdf2($password, $salt, $iterasi ?? self::ITERASI_KDF);

        return self::aesGcmDekrip(substr($baku, 12), $kdk, substr($baku, 0, 12));
    }
}
