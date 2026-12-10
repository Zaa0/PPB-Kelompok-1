<?php

namespace Tests\Feature;

use App\Models\Message;
use App\Models\Room;
use App\Models\User;
use App\Support\E2e;
use Database\Seeders\DatabaseSeeder;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

// Enkripsi pesan & chat pribadi: server menyimpan ciphertext, menolak pesan
// polos di room terenkripsi & DM, dan memastikan orang luar tidak bisa
// mengambil kunci atau membaca isi room yang bukan haknya.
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
        ];
    }

    public function test_seeder_menyimpan_semua_chat_demo_terenkripsi(): void
    {
        $this->seed(DatabaseSeeder::class);

        $pesan = Message::all();
        $this->assertNotEmpty($pesan);
        foreach ($pesan as $m) {
            $this->assertStringStartsWith('enc:v1:', (string) $m->text);
        }

        $room = Room::where('name', 'Pemrograman Mobile')->first();
        $this->assertNotEmpty($room->e2e_key);
        $kunci = base64_decode((string) $room->e2e_key, true);

        $teks = $room->messages()->orderBy('id')->pluck('text')
            ->map(fn ($t) => E2e::dekripPesan($t, $kunci))->all();

        $this->assertSame('Selamat datang di Pemrograman Mobile 👋', $teks[0]);
        $this->assertSame('Minggu depan Jumat, jangan lupa ya', end($teks));
    }

    public function test_anggota_baru_langsung_menerima_kunci_room(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        $b = $this->akun('Fitri', '2401020135');

        $room = $this->actingAs($a['user'], 'sanctum')->postJson('/api/rooms', [
            'name' => 'Kripto', 'category' => 'matkul',
        ])->assertCreated()->json('room');

        $this->assertTrue($room['e2e']['ready']);
        $this->assertTrue($room['e2e']['has_key']);
        $this->assertNotEmpty($room['e2e']['key']);

        // Fitri belum gabung: ditolak mengambil kunci maupun membaca pesan.
        $this->actingAs($b['user'], 'sanctum')
            ->getJson("/api/rooms/{$room['id']}/keys")->assertForbidden();
        $this->actingAs($b['user'], 'sanctum')
            ->getJson("/api/rooms/{$room['id']}/messages")->assertForbidden();

        // Setelah gabung via kode undangan, Fitri langsung menerima kunci room.
        $gabung = $this->actingAs($b['user'], 'sanctum')
            ->postJson('/api/rooms/join', ['code' => $room['invite_code']])
            ->assertOk()->json('room');

        $this->assertSame($room['e2e']['key'], $gabung['e2e']['key']);

        $kunci = base64_decode($gabung['e2e']['key'], true);
        $sandi = E2e::enkripPesan('halo dari fitri', $kunci);
        $this->actingAs($b['user'], 'sanctum')
            ->postJson("/api/rooms/{$room['id']}/messages", ['text' => $sandi])
            ->assertCreated();
    }

    public function test_room_terenkripsi_menolak_pesan_polos(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        $room = $this->actingAs($a['user'], 'sanctum')->postJson('/api/rooms', [
            'name' => 'Kripto', 'category' => 'matkul',
        ])->assertCreated()->json('room');
        $kunci = base64_decode($room['e2e']['key'], true);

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

    public function test_chat_pribadi_terenkripsi_dan_tidak_bisa_diserang_dari_luar(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        $b = $this->akun('Fitri', '2401020135');
        $c = $this->akun('Salsa', '2401020164');

        $dm = $this->actingAs($a['user'], 'sanctum')
            ->postJson('/api/rooms/dm', ['nim' => '2401020135'])
            ->assertOk()
            ->assertJsonPath('room.peer_name', 'Fitri')
            ->json('room');

        $this->assertNotEmpty($dm['e2e']['key']);
        $kunci = base64_decode($dm['e2e']['key'], true);

        // Chat pribadi wajib terenkripsi sejak awal.
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$dm['id']}/messages", ['text' => 'hai sayang'])
            ->assertStatus(422);

        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$dm['id']}/messages", ['text' => E2e::enkripPesan('nanti ketemu di perpus ya', $kunci)])
            ->assertCreated();

        // Lawan bicara langsung mendapat kunci yang sama dan bisa membalas.
        $dmB = $this->actingAs($b['user'], 'sanctum')->getJson('/api/rooms')
            ->assertOk()->json('rooms.0');
        $this->assertSame($dm['e2e']['key'], $dmB['e2e']['key']);
        $this->actingAs($b['user'], 'sanctum')
            ->postJson("/api/rooms/{$dm['id']}/messages", ['text' => E2e::enkripPesan('siap ketemu di perpus', $kunci)])
            ->assertCreated();

        // Orang ketiga tidak bisa membaca, melihat anggota, mengambil kunci,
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

        // Yang tersimpan di database hanya ciphertext.
        $tersimpan = Message::where('room_id', $dm['id'])->pluck('text')->all();
        $this->assertCount(2, $tersimpan);
        foreach ($tersimpan as $t) {
            $this->assertStringStartsWith('enc:v1:', $t);
            $this->assertStringNotContainsString('perpus', $t);
        }
    }

    public function test_tamu_hanya_melihat_room_yang_mengizinkan_tamu(): void
    {
        $a = $this->akun('Andrian', '2401020157');
        $tertutup = $this->actingAs($a['user'], 'sanctum')->postJson('/api/rooms', [
            'name' => 'Rahasia Kelas', 'category' => 'matkul',
        ])->assertCreated()->json('room');
        $terbuka = $this->actingAs($a['user'], 'sanctum')->postJson('/api/rooms', [
            'name' => 'Loker', 'category' => 'topik',
        ])->assertCreated()->json('room');

        $kunciTerbuka = base64_decode($terbuka['e2e']['key'], true);
        $this->actingAs($a['user'], 'sanctum')
            ->postJson("/api/rooms/{$terbuka['id']}/messages", [
                'text' => E2e::enkripPesan('ada lowongan magang', $kunciTerbuka),
            ])
            ->assertCreated();

        $tamu = $this->postJson('/api/guest')->assertOk();
        $tamuUser = User::find($tamu->json('user.id'));

        $roomsTamu = $this->actingAs($tamuUser, 'sanctum')
            ->getJson('/api/rooms')
            ->assertOk()
            ->assertJsonCount(1, 'rooms')
            ->assertJsonPath('rooms.0.id', $terbuka['id'])
            ->json('rooms');

        $this->assertSame($terbuka['e2e']['key'], $roomsTamu[0]['e2e']['key']);

        // Tamu tidak boleh mengambil kunci atau mengirim ke room tertutup.
        $this->actingAs($tamuUser, 'sanctum')
            ->getJson("/api/rooms/{$tertutup['id']}/keys")->assertForbidden();

        // Tamu boleh mengirim pesan terenkripsi di room terbuka.
        $this->actingAs($tamuUser, 'sanctum')
            ->postJson("/api/rooms/{$terbuka['id']}/messages", [
                'text' => E2e::enkripPesan('halo dari tamu', $kunciTerbuka),
            ])
            ->assertCreated();

        // Tamu tidak bisa mencari mahasiswa untuk chat pribadi.
        $this->actingAs($tamuUser, 'sanctum')
            ->getJson('/api/users/by-nim/2401020157')
            ->assertForbidden();
    }

    public function test_pesan_validasi_daftar_berbahasa_indonesia(): void
    {
        $this->akun('Andrian', '2401020157');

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
}
