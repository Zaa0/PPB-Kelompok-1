# UniTalk

Aplikasi chat kampus untuk diskusi dan berbagi informasi antar mahasiswa **UMRAH**. Dibangun dengan **Flutter** (Android & web), backend **Laravel** (REST API), dan database **MySQL**. Pesan di dalam chat **terenkripsi end-to-end**, sehingga isinya tidak bisa dibaca dari database.

Tugas kelompok mata kuliah Pemrograman Perangkat Bergerak, Teknik Informatika, Universitas Maritim Raja Ali Haji (UMRAH).

## Status

Phase 4 - Quality Engineering & Release Candidate. Belum final.

## Kelompok 1

| Nama | NIM | Peran |
| ---- | --- | ----- |
| Andrian Yuza Swanda | 2401020157 | Lead developer |
| Fitri Arfiana | 2401020135 | QA & test case |
| Aisyah Nazwa Ramadhani | 2401020136 | Dokumentasi & desain |
| Sholahudin Putra Akbar | 2401020137 | Backend & data |
| Salsadilla Frisca Anjani | 2401020164 | UI/UX & aksesibilitas |
| Munfarida | 2401020166 | Demo & rilis |

Kontribusi masing-masing anggota bisa dilihat di [riwayat commit](https://github.com/Zaa0/PPB-Kelompok-1/commits/main/).

## Masalah yang diselesaikan

- Informasi kampus (kuliah pengganti, tugas, materi) tersebar di banyak grup WhatsApp dan sulit dicari.
- Materi kuliah tertimbun percakapan dan sulit ditemukan kembali.
- Di grup besar sering tidak jelas siapa yang berbicara.
- Isi chat pada umumnya tersimpan polos di server, sehingga admin database bisa membacanya.

## Fitur

**Akun & akses**
- Registrasi (nama, NIM, email, password), login, dan logout. Token per perangkat memakai Laravel Sanctum.
- Mode **Guest** tanpa akun. Tamu hanya bisa melihat dan menulis di room yang mengizinkan tamu, dan batasan ini dicek di server.
- Profil: ubah nama tampil, foto profil, daftar room saya, bantuan, tentang aplikasi.

**Room & chat**
- Dashboard room per kategori: **Mata Kuliah**, **Organisasi**, **Topik Bebas**, dan **Pribadi**.
- Pencarian room, buat room baru (kode undangan otomatis, format `UT-xxxx`), dan gabung lewat kode.
- **Chat pribadi** lewat NIM.
- Pesan: kirim teks, **balas**, **edit**, dan **hapus untuk semua orang**.
- Lampiran: foto, video, dokumen, dan **voice note**, dengan pratinjau sebelum dikirim. Link di dalam pesan bisa ditekan.
- **Pin pengumuman** di dalam room dan pin chat di daftar room.
- Pesan baru muncul otomatis (polling 1 detik saat chat dibuka, daftar room tiap 5 detik). Ada badge belum dibaca dan notifikasi lokal.

**Info grup & admin**
- Info room: anggota, kode undangan, media, file, link, dan **jadwal acara** dengan pengingat (H-1 jam dan tepat waktu).
- Admin room (pembuat room) bisa hapus pesan, keluarkan anggota, kelola acara, pin pengumuman, dan hapus room.

**Tampilan & ketahanan**
- Tema gelap (bawaan) dan terang, mengikuti pengaturan HP bila dipilih "Sistem".
- Responsif: satu kolom di HP, dua panel (daftar room + chat) di layar lebar.
- **Mode offline**: data terakhir tetap tampil dari cache saat server tidak terjangkau. Aplikasi masuk mode offline setelah 3 permintaan beruntun gagal dan pulih otomatis.
- Alamat server bisa diganti dari aplikasi (tombol ⚙️ atau menu Pengaturan) tanpa build ulang.

## Enkripsi end-to-end

- Pesan dienkripsi di perangkat dengan **AES-256-GCM** memakai kunci room acak.
- Kunci room disegel untuk tiap anggota dengan kunci publik identitasnya (**X25519 + HKDF**), sehingga server hanya menyimpan sandi (`enc:v1:…`) dan amplop kunci.
- Server menolak pesan polos (HTTP 422) di room terenkripsi dan semua chat pribadi.
- Kunci privat dicadangkan di server dalam keadaan terenkripsi dengan password akun (**PBKDF2** 100.000 iterasi + AES-GCM), sehingga login di perangkat baru tetap bisa membuka chat.
- Anggota baru mendapat kunci room dari anggota lama yang sudah memegang kunci.

Catatan: lampiran file belum dienkripsi. Lihat bagian [Keterbatasan](#keterbatasan).

## Arsitektur

```
HP (APK)  ─┐
Browser (/app) ─┼── HTTP/JSON ──▶ Laravel API (port 8000) ──▶ MySQL (db: unitalk)
HP lain ────────┘                      │
                                       ├── storage/app/public (lampiran, foto profil)
                                       └── Sanctum (token login)
```

- Klien Flutter hanya berbicara lewat REST API; tidak pernah membaca database langsung.
- Cache lokal: **Hive** (room & pesan) dan **shared_preferences** (sesi, tema, alamat server, kunci enkripsi, chat yang di-pin).
- Realtime memakai **polling**, bukan WebSocket. Ini lebih sederhana, cukup untuk skala satu kelas, dan tetap jalan lewat tunnel.

### Teknologi

| Lapisan | Teknologi |
| ------- | --------- |
| Klien | Flutter / Dart (satu kode untuk Android dan web) |
| State management | provider |
| Jaringan | http (REST JSON + multipart untuk file) |
| Penyimpanan lokal | hive_ce, shared_preferences |
| Kripto | cryptography, crypto |
| Backend | Laravel 13, PHP 8.3 |
| Database | MySQL |
| Auth | Laravel Sanctum |
| Lainnya | file_picker, video_player, just_audio, record, flutter_local_notifications, url_launcher, open_filex, timezone |

### Database

Enam tabel aplikasi: `users`, `rooms`, `room_user`, `messages`, `room_keys`, `room_events`, ditambah tabel token Sanctum dan tabel bawaan Laravel. Struktur dibuat lewat 10 berkas migrasi di `backend/database/migrations`.

### API

30 rute REST di `backend/routes/api.php` (auth, akun & kunci enkripsi, room, pesan, anggota, acara), ditambah 3 rute non-API: cek status (`/`), file lampiran (`/attachments/…`), dan aplikasi web (`/app`). Semua rute selain `register`, `login`, dan `guest` memerlukan token Bearer.

Keamanan di sisi server:
- Otorisasi dicek ulang di setiap operasi (anggota, pengirim, atau admin room).
- Validasi input dengan pesan berbahasa Indonesia.
- Login dibatasi 10 percobaan per menit per IP.
- Password di-hash (bcrypt).
- Batas ukuran: lampiran 10 MB, foto profil 5 MB, teks 8.000 karakter.

## Menjalankan backend (Laragon)

Prasyarat: PHP 8.3, Composer, MySQL (misalnya lewat Laragon).

```bash
# 1. Nyalakan MySQL (Laragon), lalu buat database
mysql -u root -e "CREATE DATABASE IF NOT EXISTS unitalk CHARACTER SET utf8mb4"

# 2. Siapkan backend
cd backend
composer install
copy .env.example .env          # jika .env belum ada; sesuaikan DB_USERNAME/DB_PASSWORD MySQL
php artisan key:generate
php artisan migrate:fresh --seed   # PERHATIAN: menghapus isi database lalu mengisi data demo
php artisan serve --host=0.0.0.0 --port=8000
```

API berjalan di `http://localhost:8000`.

## Akun demo

Seeder membuat 10 akun (6 anggota Kelompok 1 dan 4 mahasiswa contoh), 10 room dengan pesan terenkripsi, contoh balasan, acara, dan satu pengumuman yang di-pin. **Password semua akun: `password123`.**

| Nama | Email |
| ---- | ----- |
| Andrian Yuza | yuza2401020157@student.umrah.ac.id |
| Fitri Arfiana | fitri2401020135@student.umrah.ac.id |
| Aisyah Nazwa | aisyah2401020136@student.umrah.ac.id |
| Sholahudin Putra | solahudin2401020137@student.umrah.ac.id |
| Salsadilla Frisca | salsa2401020164@student.umrah.ac.id |
| Munfarida | munfarida2401020166@student.umrah.ac.id |

Mode Guest tidak perlu akun: tekan "Masuk sebagai Guest".

## Menjalankan aplikasi

```bash
flutter pub get
flutter run -d chrome
flutter run --dart-define=API_URL=http://10.0.2.2:8000/api  # emulator Android
```

Demo dengan HP fisik (satu WiFi/hotspot dengan laptop):

```bash
flutter run --dart-define=API_URL=http://<IP-LAPTOP>:8000/api
```

Atau, pada aplikasi yang sudah terpasang, buka ⚙️ di halaman awal → **Alamat Server** dan isi `<IP-LAPTOP>:8000` (tanpa `http://`).

Untuk demo lewat internet, `mulai-server-demo.bat` menyalakan API sekaligus tunnel Cloudflare.

## Build

```bash
flutter build apk --release                      # APK Android
flutter build web --release --base-href=/app/    # lalu salin build/web ke backend/public/app
```

- APK ada di `build/app/outputs/flutter-apk/app-release.apk`. Selalu pakai `--release`; build debug jauh lebih besar.
- Build web dilayani Laravel di `/app`. Setelah build baru, muat ulang browser 2× karena service worker.
- Butuh JDK 17 dan Android SDK untuk build APK.

## Menjalankan test

```bash
flutter analyze                  # analisis statis Dart
flutter test                     # unit + widget test (32 tes)
cd backend && php artisan test   # feature test API (29 tes)
```

Tes Flutter mencakup kripto (cocok dua arah dengan PHP), klien API, dan layar. Ada juga tes integrasi terhadap server sungguhan yang dilewati kecuali server uji aktif.

## Responsif

- Android/HP: satu kolom, navigasi bawah, tombol aksi berbentuk FAB.
- Tablet, laptop, PC, dan web (≥ 900 px): dua panel, daftar room di kiri dan chat di kanan.
- Konten dibatasi lebarnya di layar besar. Diuji pada lebar 320, 360, 800, dan 1400 px.

## Struktur

```
lib/
├── main.dart                   entry point: siapkan penyimpanan → pulihkan sesi → jalankan aplikasi
├── config/app_config.dart      alamat API bawaan per platform
├── data/
│   ├── api_client.dart         satu-satunya jalan ke server (HTTP/JSON, multipart)
│   ├── app_repository.dart     kontrak penyimpanan lokal
│   └── local_repository.dart   cache offline (Hive + shared_preferences)
├── models/app_data.dart        ChatRoom, ChatMessage, RoomMember, RoomAcara, dll.
├── state/app_state.dart        state terpusat: sesi, room, pesan, polling, enkripsi, offline
├── screens/                    welcome, home, chat_room, room_info, settings, pratinjau & viewer lampiran
├── services/                   e2e_crypto, notifications, pengingat_acara, voice_recorder, attachment_opener
├── widgets/                    kartu profil, teks kaya (link), kartu lampiran, voice note
├── utils/attachment_kind.dart  deteksi jenis file → ikon & warna
└── theme/chat_theme.dart       tema gelap & terang
backend/                        API Laravel (controller, model, migrasi, seeder, tes)
test/                           tes Flutter
```

## Keterbatasan

Belum dibuat (rencana pengembangan):

- Enkripsi file lampiran, verifikasi "kode keamanan" antar perangkat, dan forward secrecy per pesan.
- WebSocket (pesan dorong seketika) dan notifikasi saat aplikasi tertutup.
- Pengiriman otomatis pesan yang ditulis saat offline.
- Reaksi emoji, tanda dibaca, indikator "sedang mengetik…", dan pencarian pesan di dalam room.
- Panggilan suara/video.
- Pembatasan email kampus saat daftar, penyimpanan kunci di keystore HP, dan signed release APK.

## Dokumentasi

Panduan lengkap (arsitektur, alur data, skenario pengujian, runbook demo, riwayat bug, dan tanya-jawab) ada di folder `docs/`.
