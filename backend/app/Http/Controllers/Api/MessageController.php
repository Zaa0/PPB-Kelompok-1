<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Models\Message;
use App\Models\Room;
use App\Support\Pesan;
use App\Support\RoomAccess;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\Storage;

class MessageController extends Controller
{
    public function index(Request $request, Room $room): JsonResponse
    {
        // Hanya anggota room (atau tamu yang diizinkan) yang boleh membaca isi.
        if (! RoomAccess::boleh($request->user(), $room)) {
            return response()->json(['message' => 'Kamu belum gabung room ini.'], 403);
        }

        $muat = ['sender:id,name,alias,avatar_path', 'replyTo.sender:id,name,alias,avatar_path'];
        $query = $room->messages()->with($muat)->orderBy('id');

        // ?after=<id> dipakai polling: ambil pesan baru saja.
        $after = $request->integer('after');
        if ($after) {
            $query->where('id', '>', $after);
        }

        $hasil = [
            'messages' => $query->get()->map(fn (Message $m) => Pesan::format($m)),
        ];

        // ?since=<unix> dipakai polling: pesan lama yang berubah (diedit,
        // dihapus, dibalas) sejak waktu itu, supaya perangkat lain ikut
        // mendapat perubahannya - bukan hanya pesan yang baru dikirim.
        $since = $request->integer('since');
        if ($since && $after) {
            $ubah = $room->messages()->with($muat)
                ->where('updated_at', '>', Carbon::createFromTimestamp($since))
                ->where('id', '<=', $after)
                ->orderBy('id')->get();
            $hasil['changes'] = $ubah->map(fn (Message $m) => Pesan::format($m));
        }

        return response()->json($hasil);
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

        $this->validasiTeks($request, $room);
        $request->validate([
            'file' => ['nullable', 'file', 'max:10240'],
            'reply_to_id' => ['nullable', 'integer'],
        ], $this->pesanValidasi());
        $balasId = $request->input('reply_to_id');

        if ($balasId !== null) {
            $asli = $room->messages()->find($balasId);
            if ($asli === null) {
                return response()->json(['message' => 'Pesan yang dibalas tidak ditemukan.'], 422);
            }
        }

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
            'reply_to_id' => $balasId,
            'attachment_path' => $attachmentPath,
            'attachment_name' => $attachmentName,
        ]);

        return response()->json(['message' => Pesan::format($message, $isImage)], 201);
    }

    // Edit isi pesan sendiri. Lampiran tidak bisa diubah.
    public function update(Request $request, Message $message): JsonResponse
    {
        if ($message->sender_id !== $request->user()->id) {
            return response()->json(['message' => 'Hanya pengirim yang bisa mengedit pesan.'], 403);
        }
        if ($message->is_deleted) {
            return response()->json(['message' => 'Pesan yang sudah dihapus tidak bisa diedit.'], 422);
        }

        $room = Room::findOrFail($message->room_id);
        $this->validasiTeks($request, $room, wajib: true);

        $message->text = $request->input('text');
        $message->edited_at = now();
        $message->save();

        return response()->json(['message' => Pesan::format($message)]);
    }

    // Hapus untuk semua orang: barisnya ditandai (bukan dibuang) supaya
    // anggota lain ikut tahu, dan balasan atas pesan ini tetap masuk akal.
    public function destroy(Request $request, Message $message): JsonResponse
    {
        $room = Room::findOrFail($message->room_id);

        $mayDelete = $message->sender_id === $request->user()->id
            || $room->created_by === $request->user()->id;

        if (! $mayDelete) {
            return response()->json(['message' => 'Tidak diizinkan menghapus pesan ini.'], 403);
        }

        $message->is_deleted = true;
        $message->save();
        $room->where('pinned_message_id', $message->id)->update(['pinned_message_id' => null]);

        return response()->json(['message' => 'Pesan dihapus']);
    }

    // Admin menempelkan satu pesan jadi pengumuman di atas chat (pin).
    public function pin(Request $request, Room $room, Message $message): JsonResponse
    {
        if ($room->created_by !== $request->user()->id) {
            return response()->json(['message' => 'Hanya admin room yang bisa mem-pin pesan.'], 403);
        }
        if ((int) $message->room_id !== (int) $room->id || $message->is_deleted) {
            return response()->json(['message' => 'Pesan ini tidak bisa di-pin.'], 422);
        }

        $room->pinned_message_id = $room->pinned_message_id === $message->id ? null : $message->id;
        $room->save();

        return response()->json([
            'message' => $room->pinned_message_id === null ? 'Pin dilepas' : 'Pesan dipin',
            'pinned_message_id' => $room->pinned_message_id,
        ]);
    }

    private function validasiTeks(Request $request, Room $room, bool $wajib = false): void
    {
        // Room yang sudah terenkripsi (dan semua chat pribadi) hanya menerima
        // teks terenkripsi - server menolak menyimpan pesan polos di situ.
        $wajibTerenkripsi = $room->category === 'pribadi' || $room->keys()->exists();

        $aturanTeks = [
            $wajib ? 'required' : 'nullable', 'string', 'max:8000',
            ...($wajib ? [] : ['required_without:file']),
            $wajibTerenkripsi ? 'regex:/^enc:v1:[A-Za-z0-9+\/]+={0,2}$/' : 'string',
        ];

        $request->validate([
            // Teks boleh kosong kalau mengirim lampiran (dan sebaliknya).
            // Teks terenkripsi lebih panjang dari pesan aslinya.
            'text' => $aturanTeks,
        ], $this->pesanValidasi());
    }

    private function pesanValidasi(): array
    {
        return [
            'text.regex' => 'Room ini terenkripsi: pesan harus dikirim dalam keadaan terenkripsi.',
            'text.required_without' => 'Pesan tidak boleh kosong.',
            'text.required' => 'Pesan tidak boleh kosong.',
            'text.max' => 'Pesan terlalu panjang (maksimal 8000 karakter).',
            'file.max' => 'Ukuran file maksimal 10 MB.',
            'file.uploaded' => 'File gagal diunggah. Coba file yang lebih kecil.',
        ];
    }
}
