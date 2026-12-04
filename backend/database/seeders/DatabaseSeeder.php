<?php

namespace Database\Seeders;

use App\Models\Message;
use App\Models\Room;
use App\Models\RoomEvent;
use App\Models\RoomKey;
use App\Models\User;
use App\Support\E2e;
use Illuminate\Database\Seeder;

class DatabaseSeeder extends Seeder
{
    /**
     * Data awal UniTalk: akun kelompok + mahasiswa contoh, 10 room dummy
     * (sama seperti versi mock), membership, dan isi chat per kategori.
     */
    public function run(): void
    {
        // ── Akun kelompok (password demo: password123) ──
        $kelompok = [
            ['Fitri Arfiana', 'fitri2401020135@student.umrah.ac.id', '2401020135'],
            ['Aisyah Nazwa', 'aisyah2401020136@student.umrah.ac.id', '2401020136'],
            ['Solahudin Putra', 'solahudin2401020137@student.umrah.ac.id', '2401020137'],
            ['Andrian Yuza', 'yuza2401020157@student.umrah.ac.id', '2401020157'],
            ['Salsadilla Frisca', 'salsa2401020164@student.umrah.ac.id', '2401020164'],
            ['Munfarida', 'munfarida2401020166@student.umrah.ac.id', '2401020166'],
        ];
        $users = [];
        foreach ($kelompok as [$name, $email, $nim]) {
            $users[$email] = User::create([
                'name' => $name,
                'email' => $email,
                'nim' => $nim,
                'password' => 'password123',
            ]);
        }

        // ── Mahasiswa contoh biar room terasa ramai ──
        foreach ([
            ['Budi', 'budi@sampel.ac.id', '2101020001'],
            ['Sari', 'sari@sampel.ac.id', '2101020002'],
            ['Rina', 'rina@sampel.ac.id', '2101020003'],
            ['Deni', 'deni@sampel.ac.id', '2101020004'],
        ] as [$name, $email, $nim]) {
            $users[$email] = User::create([
                'name' => $name,
                'email' => $email,
                'nim' => $nim,
                'password' => 'password123',
            ]);
        }
        $semuaUser = array_values($users);

        // ── Kunci enkripsi tiap akun demo ──
        // Sama seperti saat user pertama kali login: kunci dibuat di
        // "perangkat", kunci publik didaftarkan ke server, dan cadangan kunci
        // privatnya disimpan terenkripsi dengan password (password123).
        foreach ($semuaUser as $u) {
            $priv = E2e::acak(32);
            $salt = E2e::acak(16);
            $u->public_key = base64_encode(E2e::publikDariPriv($priv));
            $u->enc_priv = E2e::bungkusIdentitas($priv, 'password123', $salt);
            $u->enc_salt = base64_encode($salt);
            $u->save();
        }
        $budi = $users['budi@sampel.ac.id'];
        $sari = $users['sari@sampel.ac.id'];
        $rina = $users['rina@sampel.ac.id'];
        $deni = $users['deni@sampel.ac.id'];
        $yuza = $users['yuza2401020157@student.umrah.ac.id'];

        // ── 10 room dummy: [nama, kategori, kode, allowGuest, pembuat] ──
        $rooms = [
            ['Pemrograman Mobile', 'matkul', 'UT-1001', false, $yuza],
            ['Basis Data', 'matkul', 'UT-1002', false, $budi],
            ['Algoritma & Pemrograman', 'matkul', 'UT-1003', false, $sari],
            ['Kalkulus', 'matkul', 'UT-1004', false, $deni],
            ['BEM Fakultas', 'organisasi', 'UT-2001', false, $rina],
            ['Himpunan Mahasiswa IF', 'organisasi', 'UT-2002', false, $budi],
            ['UKM Robotika', 'organisasi', 'UT-2003', false, $yuza],
            ['Tips & Trik Kuliah', 'topik', 'UT-3001', true, $sari],
            ['Loker & Magang', 'topik', 'UT-3002', true, $deni],
            ['Sharing Tugas Akhir', 'topik', 'UT-3003', false, $rina],
        ];

        foreach ($rooms as [$name, $kategori, $kode, $allowGuest, $pembuat]) {
            $room = Room::create([
                'name' => $name,
                'description' => "Room $kategori: $name",
                'category' => $kategori,
                'invite_code' => $kode,
                'allow_guest' => $allowGuest,
                'created_by' => $pembuat->id,
            ]);

            // Semua user jadi anggota room dummy (biar terasa publik).
            foreach ($semuaUser as $u) {
                $room->members()->attach($u->id);
            }

            // Kunci room dibuat acak lalu disegel untuk tiap anggotanya -
            // persis langkah pertama yang dilakukan aplikasi di perangkat.
            $kunci = E2e::acak(32);
            RoomKey::insert(array_map(fn ($u) => [
                'room_id' => $room->id,
                'user_id' => $u->id,
                'envelope' => E2e::segelKunci($kunci, base64_decode($u->public_key), E2e::aadAmplop($room->id, $u->id)),
                'created_at' => now(),
                'updated_at' => now(),
            ], $semuaUser));

            // ── Isi chat contoh per kategori (sama seperti versi mock) ──
            $teks = match ($kategori) {
                'matkul' => [
                    [$sari, 'Selamat datang di ' . $name . ' 👋', '08:40'],
                    [$budi, 'Ada yang sudah baca materi minggu ini?', '08:45'],
                    [$yuza, 'Sudah, tapi bagian akhir masih belum paham', '08:50'],
                    [$rina, 'Nanti aku share catatannya ya', '08:52'],
                    [$deni, 'Tugas kelompok dikumpul kapan?', '09:10'],
                    [$sari, 'Minggu depan Jumat, jangan lupa ya', '09:12'],
                ],
                'organisasi' => [
                    [$rina, 'Halo semua, ini room ' . $name, '08:30'],
                    [$budi, 'Rapat rutin besok jam 14.00 di aula ya', '08:35'],
                    [$yuza, 'Siap, aku hadir', '08:37'],
                    [$deni, 'Yang belum bisa hadir tolong kabari', '08:40'],
                    [$sari, 'Nanti aku catat hasil rapatnya', '08:44'],
                ],
                default => [
                    [$deni, 'Halo! Ini room ' . $name, '09:00'],
                    [$sari, 'Boleh share pengalaman kalian di sini?', '09:05'],
                    [$yuza, 'Boleh banget, nanti aku tulis juga', '09:08'],
                    [$budi, 'Terima kasih infonya, sangat membantu', '09:15'],
                    [$rina, 'Kalau ada yang mau ditanyakan, langsung tulis aja', '09:20'],
                ],
            };

            // Contoh acara & pengumuman yang di-pin (hanya di room mata kuliah).
            if ($kategori === 'matkul') {
                RoomEvent::create([
                    'room_id' => $room->id,
                    'title' => 'Kuliah pengganti ' . $name,
                    'description' => 'Link Zoom dibagikan di grup ini sebelum acara dimulai.',
                    'starts_at' => now()->addDays(2)->setTime(19, 0),
                    'place' => 'Zoom',
                    'created_by' => $pembuat->id,
                ]);
                RoomEvent::create([
                    'room_id' => $room->id,
                    'title' => 'Pengumpulan tugas ' . $name,
                    'description' => 'Dikumpulkan lewat LMS sebelum jam tutup.',
                    'starts_at' => now()->addDays(5)->setTime(23, 59),
                    'place' => 'LMS',
                    'created_by' => $pembuat->id,
                ]);
            }

            $pertama = null;
            foreach ($teks as $i => [$pengirim, $isi, $jam]) {
                $pesan = Message::create([
                    'room_id' => $room->id,
                    'sender_id' => $pengirim->id,
                    // Pesan ketiga contoh "balas" pesan pertama.
                    'reply_to_id' => $i === 2 && $pertama !== null ? $pertama->id : null,
                    // Tersimpan terenkripsi, sama seperti pesan dari aplikasi.
                    'text' => E2e::enkripPesan($isi, $kunci),
                    'created_at' => \Illuminate\Support\Carbon::today()->setTimeFromTimeString($jam),
                    'updated_at' => \Illuminate\Support\Carbon::today()->setTimeFromTimeString($jam),
                ]);
                $pertama ??= $pesan;
            }

            // Pengumuman: pesan terakhir room mata kuliah di-pin admin.
            if ($kategori === 'matkul') {
                $room->pinned_message_id = $pertama?->id;
                $room->save();
            }
        }
    }
}
