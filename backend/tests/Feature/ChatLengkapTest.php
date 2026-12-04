<?php

namespace Tests\Feature;

use App\Models\Message;
use App\Models\Room;
use App\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Http\UploadedFile;
use Illuminate\Support\Facades\Storage;
use Tests\TestCase;

// Balas pesan, edit, hapus untuk semua orang, pin pengumuman, acara, dan
// foto profil - dilihat dari sisi server.
class ChatLengkapTest extends TestCase
{
    use RefreshDatabase;

    private array $a;
    private array $b;
    private Room $room;

    // Dua akun dalam satu room yang BELUM terenkripsi (agar tes ringkas:
    // teks polos masih diterima, fitur yang diuji bukan soal enkripsi).
    protected function setUp(): void
    {
        parent::setUp();
        // Tes seeder memakai akun demo sendiri (NIM-nya sama dengan akun uji).
        if ($this->name() === 'test_seeder_memuat_balasan_acara_dan_pin_demo') {
            return;
        }
        Storage::fake('public');

        $this->a = $this->akun('Andrian', '2401020157');
        $this->b = $this->akun('Fitri', '2401020135');
        $this->room = Room::create([
            'name' => 'Kelas', 'description' => 'Room kelas', 'category' => 'matkul',
            'invite_code' => 'UT-9001', 'allow_guest' => false, 'created_by' => $this->a['user']->id,
        ]);
        $this->room->members()->attach([$this->a['user']->id, $this->b['user']->id]);
    }

    private function akun(string $nama, string $nim): array
    {
        $res = $this->postJson('/api/register', [
            'name' => $nama, 'email' => strtolower($nim).'@sampel.ac.id',
            'nim' => $nim, 'password' => 'password123',
        ])->assertOk();

        return ['user' => User::find($res->json('user.id')), 'token' => $res->json('token')];
    }

    private function kirim(array $dari, string $teks, ?int $balas = null): array
    {
        return $this->actingAs($dari['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/messages", [
                'text' => $teks, 'reply_to_id' => $balas,
            ])
            ->assertCreated()->json('message');
    }

    public function test_balas_pesan_membawa_kutipan(): void
    {
        $asli = $this->kirim($this->a, 'tugas dikumpul kapan?');
        $balasan = $this->kirim($this->b, 'Jumat ya', $asli['id']);

        $this->assertSame($asli['id'], $balasan['reply_to']['id']);
        $this->assertSame('Andrian', $balasan['reply_to']['sender_name']);
        $this->assertSame('tugas dikumpul kapan?', $balasan['reply_to']['text']);

        // Tidak bisa membalas pesan dari room lain / yang tidak ada.
        $this->actingAs($this->a['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/messages", ['text' => 'x', 'reply_to_id' => 99999])
            ->assertStatus(422);
    }

    public function test_edit_hanya_pengirim_dan_terlihat_orang_lain(): void
    {
        $pesan = $this->kirim($this->a, 'ketemu jam 7');

        $this->actingAs($this->b['user'], 'sanctum')
            ->patchJson("/api/messages/{$pesan['id']}", ['text' => 'bukan milikku'])
            ->assertForbidden();

        $ubah = $this->actingAs($this->a['user'], 'sanctum')
            ->patchJson("/api/messages/{$pesan['id']}", ['text' => 'ketemu jam 19'])
            ->assertOk()->json('message');
        $this->assertSame('ketemu jam 19', $ubah['text']);
        $this->assertTrue($ubah['edited']);

        // Orang lain tahu perubahannya lewat ?since= (polling).
        $sejak = now()->subSecond()->timestamp;
        $ubahLagi = $this->kirim($this->a, 'teks lama');
        $this->actingAs($this->a['user'], 'sanctum')
            ->patchJson("/api/messages/{$ubahLagi['id']}", ['text' => 'teks baru'])->assertOk();

        $daftar = $this->actingAs($this->b['user'], 'sanctum')
            ->getJson("/api/rooms/{$this->room->id}/messages?after={$ubahLagi['id']}&since={$sejak}")
            ->assertOk()->json();
        $this->assertSame([], $daftar['messages']);
        $this->assertSame('teks baru', collect($daftar['changes'])->firstWhere('id', $ubahLagi['id'])['text']);
        $this->assertTrue(collect($daftar['changes'])->contains(fn ($c) => $c['id'] === $pesan['id'] && $c['edited']));

        // Teks kosong tidak boleh saat edit.
        $this->actingAs($this->a['user'], 'sanctum')
            ->patchJson("/api/messages/{$pesan['id']}", ['text' => ''])
            ->assertStatus(422);
    }

    public function test_hapus_untuk_semua_orang(): void
    {
        $pesan = $this->kirim($this->a, 'pesan rahasia');

        $ini = $this->kirim($this->b, 'sebuah balasan', $pesan['id']);

        // Orang ketiga biasa tidak boleh; di sini Fitri bukan admin & bukan pengirim.
        $c = $this->akun('Salsa', '2401020164');
        $this->room->members()->attach($c['user']->id);
        $this->actingAs($c['user'], 'sanctum')
            ->deleteJson("/api/messages/{$pesan['id']}")->assertForbidden();

        $this->actingAs($this->a['user'], 'sanctum')
            ->deleteJson("/api/messages/{$pesan['id']}")->assertOk();

        // Isinya tidak terbaca lagi, tapi tandanya masih ada.
        $semua = $this->actingAs($this->b['user'], 'sanctum')
            ->getJson("/api/rooms/{$this->room->id}/messages")
            ->assertOk()->json('messages');
        $terhapus = collect($semua)->firstWhere('id', $pesan['id']);
        $this->assertTrue($terhapus['is_deleted']);
        $this->assertSame('', $terhapus['text']);

        // Balasan atas pesan yang dihapus tetap masuk akal.
        $balasan = collect($semua)->firstWhere('id', $ini['id']);
        $this->assertTrue($balasan['reply_to']['is_deleted']);
        $this->assertSame('', $balasan['reply_to']['text']);

        // Pesan yang sudah dihapus tidak bisa diedit.
        $this->actingAs($this->a['user'], 'sanctum')
            ->patchJson("/api/messages/{$pesan['id']}", ['text' => 'hidup lagi'])
            ->assertStatus(422);
    }

    public function test_pin_pengumuman_hanya_admin(): void
    {
        $pesan = $this->kirim($this->a, 'Rapat besok jam 2');

        $this->actingAs($this->b['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/messages/{$pesan['id']}/pin")->assertForbidden();

        $this->actingAs($this->a['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/messages/{$pesan['id']}/pin")
            ->assertOk()->assertJsonPath('pinned_message_id', $pesan['id']);

        // Pin terlihat di daftar room semua anggota, dengan isi sandinya.
        $this->actingAs($this->b['user'], 'sanctum')->getJson('/api/rooms')
            ->assertOk()->assertJsonPath('rooms.0.pinned_message.text', 'Rapat besok jam 2');

        // Pin kedua kalinya = lepas.
        $this->actingAs($this->a['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/messages/{$pesan['id']}/pin")
            ->assertOk()->assertJsonPath('pinned_message_id', null);

        // Menghapus pesan yang di-pin melepas pin juga.
        $this->actingAs($this->a['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/messages/{$pesan['id']}/pin")->assertOk();
        $this->actingAs($this->a['user'], 'sanctum')
            ->deleteJson("/api/messages/{$pesan['id']}")->assertOk();
        $this->actingAs($this->a['user'], 'sanctum')->getJson('/api/rooms')
            ->assertOk()->assertJsonPath('rooms.0.pinned_message', null);
    }

    public function test_acara_dikelola_admin_dan_dilihat_anggota(): void
    {
        $this->actingAs($this->b['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/events", ['title' => 'Zoom', 'starts_at' => '2030-01-01 19:00:00'])
            ->assertForbidden();

        $acara = $this->actingAs($this->a['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/events", [
                'title' => 'Kuliah pengganti',
                'description' => 'Link dibagikan di grup',
                'starts_at' => '2030-01-01 19:00:00',
                'place' => 'Zoom',
            ])->assertCreated()->json('event');
        $this->assertSame('Kuliah pengganti', $acara['title']);
        $this->assertSame('Zoom', $acara['place']);

        // Wajib ada judul & waktu.
        $this->actingAs($this->a['user'], 'sanctum')
            ->postJson("/api/rooms/{$this->room->id}/events", ['title' => ''])
            ->assertStatus(422);

        $this->actingAs($this->b['user'], 'sanctum')
            ->getJson("/api/rooms/{$this->room->id}/events")
            ->assertOk()->assertJsonCount(1, 'events');

        // Orang luar tidak bisa melihat.
        $c = $this->akun('Salsa', '2401020164');
        $this->actingAs($c['user'], 'sanctum')
            ->getJson("/api/rooms/{$this->room->id}/events")->assertForbidden();

        $this->actingAs($this->b['user'], 'sanctum')
            ->deleteJson("/api/events/{$acara['id']}")->assertForbidden();
        $this->actingAs($this->a['user'], 'sanctum')
            ->deleteJson("/api/events/{$acara['id']}")->assertOk();
        $this->actingAs($this->a['user'], 'sanctum')
            ->getJson("/api/rooms/{$this->room->id}/events")
            ->assertJsonCount(0, 'events');
    }

    public function test_foto_profil(): void
    {
        Storage::fake('public');

        $foto = UploadedFile::fake()->image('saya.png', 200, 200);
        $res = $this->actingAs($this->a['user'], 'sanctum')
            ->post('/api/me/avatar', ['file' => $foto])
            ->assertOk();

        $url = $res->json('user.avatar_url');
        $this->assertStringStartsWith('/attachments/avatars/', $url);
        Storage::disk('public')->assertExists(substr($url, strlen('/attachments/')));

        // Terlihat oleh anggota lain di daftar anggota.
        $this->actingAs($this->b['user'], 'sanctum')
            ->getJson("/api/rooms/{$this->room->id}/members")
            ->assertOk()
            ->assertJsonPath('members.0.avatar_url', $url) // Andrian (urut nama)
            ->assertJsonPath('members.1.avatar_url', null);

        // Bukan gambar ditolak.
        $this->actingAs($this->a['user'], 'sanctum')
            ->post('/api/me/avatar', ['file' => UploadedFile::fake()->create('dokumen.pdf', 50, 'application/pdf')])
            ->assertStatus(422);

        $this->actingAs($this->a['user'], 'sanctum')
            ->deleteJson('/api/me/avatar')->assertOk()
            ->assertJsonPath('user.avatar_url', null);
    }

    public function test_seeder_memuat_balasan_acara_dan_pin_demo(): void
    {
        $this->seed(\Database\Seeders\DatabaseSeeder::class);

        $room = Room::where('name', 'Pemrograman Mobile')->first();
        $this->assertNotNull($room->pinned_message_id);
        $this->assertTrue(Message::where('reply_to_id', '!=', null)->exists());
        $this->assertSame(2, $room->events()->count());
    }
}
