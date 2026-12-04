<?php

namespace Tests\Feature;

use App\Models\Message;
use App\Models\Room;
use App\Models\RoomKey;
use App\Models\User;
use App\Support\E2e;
use Database\Seeders\DatabaseSeeder;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

// Enkripsi end-to-end & chat pribadi dilihat dari sisi server: server hanya
// menyimpan sandi dan amplop, menolak pesan polos, dan menjaga supaya orang
// luar tidak bisa membaca room yang bukan miliknya.
class E2eFlowTest extends TestCase
{
    use RefreshDatabase;

    private function akun(string $nama, string $nim): array
    {
        $res = $this->postJson('/api/register', [
            'name' => $nama,
            'email' => strtolower($nim).'@sampel.ac.id',
            'nim' => $nim,
            'password' => 'password123',
        ])->assertOk();

        return [
            'user' => User::find($res->json('user.id')),
            'token' => $res->json('token'),
            'priv' => E2e::acak(32),
        ];
    }

    // Daftarkan identitas seperti yang dilakukan aplikasi saat login.
    private function identitas(array $a): string
    {
        $pub = base64_encode(E2e::publikDariPriv($a['priv']));
        $salt = E2e::acak(16);

        $this->actingAs($a['user'], 'sanctum')->putJson('/api/me/keys', [
            'public_key' => $pub,
            'enc_priv' => E2e::bungkusIdentitas($a['priv'], 'password123', $salt, null, 1000),
            'enc_salt' => base64_encode($salt),
        ])->assertOk();

        return $pub;
    }

    private function buatRoomTerenkripsi(array $a): array
    {
        $room = $this->actingAs($a['user'], 'sanctum')->postJson('/api/rooms', [
            'name' => 'Kripto', 'category' => 'matkul',
        ])->assertCreated()->json('room');

        $kunci = E2e::acak(32);
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$room['id']}/keys/init", [
                'envelopes' => [
                    $a['user']->id => E2e::segelKunci(
                        $kunci,
                        base64_decode($this->identitas($a)),
                        E2e::aadAmplop($room['id'], $a['user']->id),
                    ),
                ],
            ])->assertCreated();

        return ['room' => $room, 'kunci' => $kunci];
    }

    public function test_seeder_menyimpan_semua_chat_demo_terenkripsi(): void
    {
        $this->seed(DatabaseSeeder::class);

        $pesan = Message::all();
        $this->assertNotEmpty($pesan);
        foreach ($pesan as $m) {
            $this->assertStringStartsWith('enc:v1:', (string) $m->text);
        }
        $this->assertDatabaseCount('room_keys', Room::count() * User::count());
        // Kunci publik tersimpan sebagai base64 (sama seperti dari aplikasi),
        // bukan byte mentah - MySQL menolak byte mentah di kolom teks.
        foreach (User::all() as $u) {
            $this->assertSame(32, strlen((string) base64_decode((string) $u->public_key, true)));
        }

        // Akun demo membuka kunci room-nya sendiri, lalu membaca pesannya.
        $yuza = User::where('nim', '2401020157')->first();
        $priv = E2e::bukaIdentitas($yuza->enc_priv, 'password123', base64_decode($yuza->enc_salt));

        $room = Room::where('name', 'Pemrograman Mobile')->first();
        $amplop = RoomKey::where('room_id', $room->id)->where('user_id', $yuza->id)->value('envelope');
        $kunci = E2e::bukaAmplop($amplop, $priv, E2e::aadAmplop($room->id, $yuza->id));

        $teks = $room->messages()->orderBy('id')->pluck('text')
            ->map(fn ($t) => E2e::dekripPesan($t, $kunci))->all();

        $this->assertSame('Selamat datang di Pemrograman Mobile 👋', $teks[0]);
        $this->assertSame('Minggu depan Jumat, jangan lupa ya', end($teks));
    }

    public function test_anggota_baru_menerima_amplop_dari_anggota_lama(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        $b = $this->akun('Fitri', '2401020135');
        $pubB = $this->identitas($b);
        ['room' => $room, 'kunci' => $kunci] = $this->buatRoomTerenkripsi($a);

        // Fitri belum gabung: tidak bisa menyalakan/melihat kunci room Andrian.
        $this->actingAs($b['user'], 'sanctum')
            ->postJson("/api/rooms/{$room['id']}/keys/init", ['envelopes' => []])
            ->assertForbidden();
        $this->actingAs($b['user'], 'sanctum')
            ->getJson("/api/rooms/{$room['id']}/messages")->assertForbidden();

        // Room tidak bisa disalakan dua kali.
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$room['id']}/keys/init", [
                'envelopes' => [$a['user']->id => base64_encode(random_bytes(108))],
            ])->assertConflict();

        $this->actingAs($b['user'], 'sanctum')
            ->postJson('/api/rooms/join', ['code' => $room['invite_code']])->assertOk();

        // Fitri ikut room tapi belum pegang kunci; Andrian melihatnya menunggu.
        $this->actingAs($b['user'], 'sanctum')
            ->getJson("/api/rooms/{$room['id']}/keys")
            ->assertOk()
            ->assertJsonPath('ready', true)
            ->assertJsonPath('has_key', false)
            ->assertJsonPath('envelope', null);
        $this->actingAs($a['user'], 'sanctum')->getJson('/api/rooms')
            ->assertJsonPath('rooms.0.e2e.has_key', true)
            ->assertJsonPath('rooms.0.e2e.pending.0.user_id', $b['user']->id)
            ->assertJsonPath('rooms.0.e2e.pending.0.public_key', $pubB);

        // Yang belum pegang kunci tidak bisa membagikan kunci.
        $this->actingAs($b['user'], 'sanctum')
            ->postJson("/api/rooms/{$room['id']}/keys/{$a['user']->id}", ['envelope' => base64_encode(random_bytes(108))])
            ->assertForbidden();

        $amplop = E2e::segelKunci($kunci, base64_decode($pubB), E2e::aadAmplop($room['id'], $b['user']->id));
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$room['id']}/keys/{$b['user']->id}", ['envelope' => $amplop])
            ->assertOk();

        $diterima = $this->actingAs($b['user'], 'sanctum')
            ->getJson("/api/rooms/{$room['id']}/keys")
            ->assertJsonPath('has_key', true)
            ->json('envelope');

        $this->assertSame(bin2hex($kunci), bin2hex((string) E2e::bukaAmplop(
            $diterima,
            $b['priv'],
            E2e::aadAmplop($room['id'], $b['user']->id),
        )));
    }

    public function test_room_terenkripsi_menolak_pesan_polos(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        ['room' => $room, 'kunci' => $kunci] = $this->buatRoomTerenkripsi($a);

        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$room['id']}/messages", ['text' => 'pesan polos harus ditolak'])
            ->assertStatus(422);

        $sandi = E2e::enkripPesan('pesan rahasia', $kunci);
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$room['id']}/messages", ['text' => $sandi])
            ->assertCreated();

        $this->assertSame($sandi, Message::where('room_id', $room['id'])->value('text'));
        $this->assertSame('pesan rahasia', E2e::dekripPesan($sandi, $kunci));
    }

    public function test_identitas_tidak_bisa_ditimpa_tanpa_password(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        $pub = $this->identitas($a);
        $kunciLain = base64_encode(E2e::publikDariPriv(E2e::acak(32)));

        // Perangkat lain mencoba menimpa identitas akun ini: ditolak, dan
        // cadangan terenkripsi ikut dikirim supaya bisa dipulihkan dengan password.
        $this->actingAs($a['user'], 'sanctum')
            ->putJson('/api/me/keys', ['public_key' => $kunciLain])
            ->assertStatus(409)
            ->assertJsonPath('public_key', $pub)
            ->assertJsonPath('enc_priv', $a['user']->fresh()->enc_priv);

        $this->actingAs($a['user'], 'sanctum')
            ->putJson('/api/me/keys', ['public_key' => $kunciLain, 'reset' => true, 'password' => 'salah'])
            ->assertStatus(409);

        $this->actingAs($a['user'], 'sanctum')
            ->putJson('/api/me/keys', ['public_key' => $kunciLain, 'reset' => true, 'password' => 'password123'])
            ->assertOk();

        $this->assertSame($kunciLain, $a['user']->fresh()->public_key);

        // Kunci publik wajib 32 byte.
        $this->actingAs($a['user'], 'sanctum')
            ->putJson('/api/me/keys', ['public_key' => base64_encode('pendek')])
            ->assertStatus(422);
    }

    public function test_chat_pribadi_terenkripsi_dan_tidak_bisa_diserang_dari_luar(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        $b = $this->akun('Fitri', '2401020135');
        $c = $this->akun('Salsa', '2401020164');
        $pubB = $this->identitas($b);
        $this->identitas($a);

        $dm = $this->actingAs($a['user'], 'sanctum')
            ->postJson('/api/rooms/dm', ['nim' => '2401020135'])
            ->assertOk()
            ->assertJsonPath('room.peer_name', 'Fitri')
            ->json('room');

        // Chat pribadi wajib terenkripsi sejak awal.
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$dm['id']}/messages", ['text' => 'hai sayang'])
            ->assertStatus(422);

        $kunci = E2e::acak(32);
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$dm['id']}/keys/init", [
                'envelopes' => [
                    $a['user']->id => E2e::segelKunci($kunci, E2e::publikDariPriv($a['priv']), E2e::aadAmplop($dm['id'], $a['user']->id)),
                    $b['user']->id => E2e::segelKunci($kunci, base64_decode($pubB), E2e::aadAmplop($dm['id'], $b['user']->id)),
                ],
            ])->assertCreated();

        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$dm['id']}/messages", ['text' => E2e::enkripPesan('nanti ketemu di perpus ya', $kunci)])
            ->assertCreated();

        // Orang ketiga tidak bisa membaca, melihat anggota, mengambil amplop,
        // apalagi ikut chat pribadi lewat kode undangannya.
        foreach (["/api/rooms/{$dm['id']}/messages", "/api/rooms/{$dm['id']}/members", "/api/rooms/{$dm['id']}/keys"] as $url) {
            $this->actingAs($c['user'], 'sanctum')->getJson($url)->assertForbidden();
        }
        $this->actingAs($c['user'], 'sanctum')
            ->postJson('/api/rooms/join', ['code' => $dm['invite_code']])
            ->assertNotFound();

        // Chat pribadi tidak muncul di daftar room orang ketiga.
        $this->actingAs($c['user'], 'sanctum')->getJson('/api/rooms')
            ->assertOk()
            ->assertJsonCount(0, 'rooms');

        // Yang tersimpan di database hanya sandi.
        $tersimpan = Message::where('room_id', $dm['id'])->pluck('text')->all();
        $this->assertCount(1, $tersimpan);
        $this->assertStringStartsWith('enc:v1:', $tersimpan[0]);
        $this->assertStringNotContainsString('perpus', $tersimpan[0]);
    }

    public function test_pesan_validasi_daftar_berbahasa_indonesia(): void
    {
        $this->akun('Andrian', '2401020157');

        // NIM & email sudah dipakai: pesannya untuk pengguna, bukan bawaan Inggris.
        $duplikat = $this->postJson('/api/register', [
            'name' => 'Peniru',
            'email' => '2401020157@sampel.ac.id',
            'nim' => '2401020157',
            'password' => 'password123',
        ])->assertStatus(422);
        $this->assertStringContainsString(
            'NIM ini sudah terdaftar. Login saja, atau pakai NIM lain.',
            $duplikat->json('message'),
        );
        $this->assertStringNotContainsString('has already been taken', $duplikat->json('message'));

        $this->postJson('/api/register', [
            'name' => 'Budi',
            'email' => 'budi@sampel.ac.id',
            'nim' => '2101020099',
            'password' => 'abc',
        ])->assertStatus(422)->assertJsonPath('message', 'Password minimal 6 karakter.');
    }

    public function test_tamu_hanya_melihat_room_yang_mengizinkan_tamu(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        $this->identitas($a);
        $tertutup = $this->actingAs($a['user'], 'sanctum')->postJson('/api/rooms', [
            'name' => 'Rahasia Kelas', 'category' => 'matkul',
        ])->assertCreated()->json('room');
        $terbuka = $this->actingAs($a['user'], 'sanctum')->postJson('/api/rooms', [
            'name' => 'Loker', 'category' => 'topik',
        ])->assertCreated()->json('room');

        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$terbuka['id']}/messages", ['text' => 'ada lowongan magang'])
            ->assertCreated();

        // Andrian menyalakan enkripsi room terbuka (amplop untuk dirinya).
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$terbuka['id']}/keys/init", [
                'envelopes' => [
                    $a['user']->id => E2e::segelKunci(
                        E2e::acak(32),
                        base64_decode($a['user']->public_key),
                        E2e::aadAmplop($terbuka['id'], $a['user']->id),
                    ),
                ],
            ])->assertCreated();

        $tamu = $this->postJson('/api/guest')->assertOk();

        $this->actingAs(User::find($tamu->json('user.id')), 'sanctum')
            ->getJson('/api/rooms')
            ->assertOk()
            ->assertJsonCount(1, 'rooms')
            ->assertJsonPath('rooms.0.id', $terbuka['id']);

        // Tamu mendaftarkan kunci publik, lalu anggota menyegelkan kunci room
        // untuknya - setelah itu tamu bisa membaca chat terenkripsi.
        $tamuUser = User::find($tamu->json('user.id'));
        $pubTamu = base64_encode(E2e::publikDariPriv(E2e::acak(32)));
        $this->actingAs($tamuUser, 'sanctum')
            ->putJson('/api/me/keys', ['public_key' => $pubTamu])->assertOk();

        // Tamu membuka room (mintai kunci) - baru setelah itu dia muncul
        // sebagai penunggu di mata anggota yang memegang kunci.
        $this->actingAs($a['user'], 'sanctum')->getJson('/api/rooms')
            ->assertJsonPath('rooms.1.e2e.pending', []);
        $this->actingAs($tamuUser, 'sanctum')
            ->getJson("/api/rooms/{$terbuka['id']}/keys")
            ->assertOk()
            ->assertJsonPath('has_key', false);
        // Tamu yang masih menunggu kunci (baris penanda, envelope NULL) tidak
        // boleh menyegel amplop untuk orang lain.
        $amplopSampah = base64_encode(random_bytes(108));
        $this->actingAs($tamuUser, 'sanctum')
            ->postJson("/api/rooms/{$terbuka['id']}/keys/{$a['user']->id}", ['envelope' => $amplopSampah])
            ->assertForbidden();
        $this->actingAs($a['user'], 'sanctum')->getJson('/api/rooms')
            ->assertJsonPath('rooms.1.e2e.pending.0.user_id', $tamuUser->id);

        // Tamu tidak boleh meminta kunci room tertutup.
        $this->actingAs($tamuUser, 'sanctum')
            ->getJson("/api/rooms/{$tertutup['id']}/keys")->assertForbidden();
        $amplopTamu = E2e::segelKunci(E2e::acak(32), base64_decode($pubTamu), E2e::aadAmplop($terbuka['id'], $tamuUser->id));
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$tertutup['id']}/keys/{$tamuUser->id}", ['envelope' => $amplopTamu])
            ->assertForbidden(); // Andrian belum memegang kunci room ini
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$terbuka['id']}/keys/{$tamuUser->id}", ['envelope' => $amplopTamu])
            ->assertOk();
        $this->actingAs($tamuUser, 'sanctum')
            ->getJson("/api/rooms/{$terbuka['id']}/keys")
            ->assertJsonPath('has_key', true);

        // Tamu tidak bisa mencari mahasiswa untuk chat pribadi.
        $this->actingAs(User::find($tamu->json('user.id')), 'sanctum')
            ->getJson('/api/users/by-nim/2401020157')
            ->assertForbidden();
    }
}
