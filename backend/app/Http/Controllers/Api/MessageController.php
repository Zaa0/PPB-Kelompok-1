<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Models\Message;
use App\Models\Room;
use App\Support\RoomAccess;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Storage;

class MessageController extends Controller
{
    public function index(Request $request, Room $room): JsonResponse
    {
        // Hanya anggota room (atau tamu yang diizinkan) yang boleh membaca isi.
        if (! RoomAccess::boleh($request->user(), $room)) {
            return response()->json(['message' => 'Kamu belum gabung room ini.'], 403);
        }

        $query = $room->messages()->with('sender:id,name,alias')->orderBy('id');

        // ?after=<id> dipakai polling: ambil pesan baru saja.
        if ($after = $request->integer('after')) {
            $query->where('id', '>', $after);
        }

        return response()->json([
            'messages' => $query->get()->map(fn (Message $m) => $this->format($m, $this->isImage($m))),
        ]);
    }

    public function store(Request $request, Room $room): JsonResponse
    {
        // Keamanan: harus JADI ANGGOTA room (atau guest di room topik bebas).
        // (Dulu siapa pun bisa kirim ke room mana pun dan otomatis ikut
        // jadi anggota - bocor.)
        $isMember = $room->members()->where('users.id', $request->user()->id)->exists();
        $bolehGuest = $room->allow_guest && $request->user()->is_guest;
        if (! $isMember && ! $bolehGuest) {
            return response()->json(['message' => 'Kamu belum gabung room ini.'], 403);
        }

        if ($request->user()->is_guest && ! $room->allow_guest) {
            return response()->json(['message' => 'Guest hanya bisa mengirim pesan di room yang mengizinkan tamu.'], 403);
        }

        // Room yang sudah terenkripsi (dan semua chat pribadi) hanya menerima
        // teks terenkripsi - server menolak menyimpan pesan polos di situ.
        $wajibTerenkripsi = $room->category === 'pribadi' || $room->keys()->exists();

        $request->validate([
            // Teks boleh kosong kalau mengirim lampiran (dan sebaliknya).
            // Teks terenkripsi lebih panjang dari pesan aslinya.
            'text' => [
                'nullable', 'string', 'max:8000', 'required_without:file',
                $wajibTerenkripsi ? 'regex:/^enc:v1:[A-Za-z0-9+\/]+={0,2}$/' : 'string',
            ],
            'file' => ['nullable', 'file', 'max:10240'],
        ], [
            'text.regex' => 'Room ini terenkripsi: pesan harus dikirim dalam keadaan terenkripsi.',
            'text.required_without' => 'Pesan tidak boleh kosong.',
            'text.max' => 'Pesan terlalu panjang (maksimal 8000 karakter).',
            'file.max' => 'Ukuran file maksimal 10 MB.',
            'file.uploaded' => 'File gagal diunggah. Coba file yang lebih kecil.',
        ]);

        // Hapus auto-join: keanggotaan hanya lewat kode undangan / DM.
        // (Dulu siapa pun yang kirim pesan otomatis jadi anggota room.)

        $attachmentPath = null;
        $attachmentName = null;
        $isImage = false;

        if ($request->hasFile('file')) {
            $file = $request->file('file');
            // Simpan dengan ekstensi asli supaya is_image terdeteksi dari path.
            $ext = strtolower($file->getClientOriginalExtension() ?: 'bin');
            $attachmentPath = $file->storeAs('attachments', uniqid() . '.' . $ext, 'public');
            $attachmentName = $file->getClientOriginalName();
            $isImage = str_starts_with($file->getClientMimeType() ?? '', 'image/');
        }

        $message = $room->messages()->create([
            'sender_id' => $request->user()->id,
            'text' => $request->input('text'),
            'attachment_path' => $attachmentPath,
            'attachment_name' => $attachmentName,
        ]);

        return response()->json(['message' => $this->format($message, $isImage)], 201);
    }

    public function destroy(Request $request, Message $message): JsonResponse
    {
        $room = Room::findOrFail($message->room_id);

        $mayDelete = $message->sender_id === $request->user()->id
            || $room->created_by === $request->user()->id;

        if (! $mayDelete) {
            return response()->json(['message' => 'Tidak diizinkan menghapus pesan ini.'], 403);
        }

        $message->delete();

        return response()->json(['message' => 'Pesan dihapus']);
    }

    private function format(Message $m, bool $isImage = false): array
    {
        return [
            'id' => $m->id,
            'room_id' => $m->room_id,
            'sender_id' => $m->sender_id,
            'sender_name' => $m->sender?->alias ?? $m->sender?->name ?? 'Guest',
            'text' => $m->text,
            // Path relatif - Flutter menambahkan origin server supaya
            // bisa diakses dari HP (bukan localhost saja).
            'attachment_url' => $m->attachment_path
                ? '/attachments/' . $m->attachment_path
                : null,
            'attachment_name' => $m->attachment_name,
            // Ukuran file asli (byte) untuk kartu lampiran "PDF • 10 kB".
            'attachment_size' => $m->attachment_path && Storage::disk('public')->exists($m->attachment_path)
                ? Storage::disk('public')->size($m->attachment_path)
                : null,
            'is_image' => $isImage,
            'created_at' => $m->created_at?->toIso8601String(),
        ];
    }

    private function isImage(Message $m): bool
    {
        return $m->attachment_path !== null
            && preg_match('/\.(jpe?g|png|gif|webp)$/i', $m->attachment_path) === 1;
    }
}
