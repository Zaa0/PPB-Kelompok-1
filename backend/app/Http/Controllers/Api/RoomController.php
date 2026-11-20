<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Http\Resources\RoomResource;
use App\Models\Room;
use App\Models\User;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;

class RoomController extends Controller
{
    public function index(Request $request): JsonResponse
    {
        // Privasi: user hanya melihat room yang JADI ANGGOTANYA.
        // (Dulu semua room ikut terkirim - room orang lain bocor.)
        $rooms = Room::query()
            ->whereHas('members', fn ($q) => $q->where('users.id', $request->user()->id))
            ->with(['members:id,public_key', 'lastMessage.sender:id,name'])
            ->withCount('members')
            ->orderBy('id')
            ->get();

        return response()->json(['rooms' => RoomResource::collection($rooms)]);
    }

    public function store(Request $request): JsonResponse
    {
        if ($request->user()->is_guest) {
            return response()->json(['message' => 'Guest tidak bisa membuat room.'], 403);
        }

        $data = $request->validate([
            'name' => ['required', 'string', 'max:100'],
            'description' => ['nullable', 'string', 'max:200'],
            'category' => ['required', 'in:matkul,organisasi,topik'],
            // Enkripsi end-to-end: klien membuat kode undangan, server hanya
            // menyimpan HASH-nya (kode asli tidak pernah dikirim ke server).
            'invite_code_hash' => ['nullable', 'string', 'size:64', 'regex:/^[a-f0-9]{64}$/'],
        ]);

        $room = Room::create([
            'name' => $data['name'],
            'description' => $data['description'] ?? null,
            'category' => $data['category'],
            'invite_code' => $data['invite_code_hash'] ?? $this->newInviteCode(),
            'key_salt' => bin2hex(random_bytes(16)),
            // Room topik bebas otomatis boleh diisi guest, sama seperti konsep app.
            'allow_guest' => $data['category'] === 'topik',
            'created_by' => $request->user()->id,
        ]);
        $room->members()->attach($request->user()->id);

        return response()->json([
            'message' => 'Room dibuat',
            'room' => new RoomResource($this->freshRoom($room)),
        ], 201);
    }

    public function join(Request $request): JsonResponse
    {
        $data = $request->validate([
            'code' => ['required', 'string'],
        ]);

        $kode = strtoupper(trim($data['code']));
        // Kode baru disimpan sebagai hash (E2E); room demo lama masih plaintext.
        $hash = hash('sha256', $kode);
        $room = Room::where('invite_code', $hash)
            ->orWhere('invite_code', $kode)
            ->first();

        if (! $room) {
            return response()->json(['message' => 'Kode tidak ditemukan'], 404);
        }

        $room->members()->syncWithoutDetaching([$request->user()->id]);

        return response()->json([
            'message' => 'Berhasil gabung room',
            'room' => new RoomResource($this->freshRoom($room)),
        ]);
    }

    // Chat pribadi 1 lawan 1: cari lawan lewat NIM, server mencari/membuat
    // room pribadi berisi keduanya. Isi pesannya tetap terenkripsi di HP.
    public function dm(Request $request): JsonResponse
    {
        $data = $request->validate([
            'nim' => ['required', 'string', 'max:15'],
        ]);

        if ($request->user()->is_guest) {
            return response()->json(['message' => 'Guest tidak bisa memulai chat pribadi.'], 403);
        }

        $lawan = User::where('nim', trim($data['nim']))
            ->where('is_guest', false)
            ->first();

        if (! $lawan) {
            return response()->json(['message' => 'NIM tidak ditemukan'], 404);
        }
        if ($lawan->id === $request->user()->id) {
            return response()->json(['message' => 'Tidak bisa chat dengan diri sendiri'], 422);
        }

        // Sudah ada percakapan pribadi antara keduanya? Pakai yang itu.
        $room = Room::where('category', 'pribadi')
            ->whereHas('members', fn ($q) => $q->where('users.id', $request->user()->id))
            ->whereHas('members', fn ($q) => $q->where('users.id', $lawan->id))
            ->first();

        if (! $room) {
            $room = Room::create([
                'name' => 'Chat Pribadi',
                'category' => 'pribadi',
                'invite_code' => bin2hex(random_bytes(32)),
                'key_salt' => bin2hex(random_bytes(16)),
                'allow_guest' => false,
                'created_by' => $request->user()->id,
            ]);
            $room->members()->attach([$request->user()->id, $lawan->id]);
        } else {
            $room->members()->syncWithoutDetaching([$request->user()->id, $lawan->id]);
        }

        return response()->json([
            'message' => 'Chat pribadi siap',
            'room' => new RoomResource($this->freshRoom($room->fresh(['members:id,public_key', 'lastMessage.sender:id,name'])->loadCount('members'))),
        ]);
    }

    public function destroy(Request $request, Room $room): JsonResponse
    {
        if ($room->created_by !== $request->user()->id) {
            return response()->json(['message' => 'Hanya pembuat room yang bisa menghapus.'], 403);
        }

        // Pesan & membership ikut terhapus lewat FK cascade.
        $room->delete();

        return response()->json(['message' => 'Room dihapus']);
    }

    private function freshRoom(Room $room): Room
    {
        return $room->fresh(['members:id,public_key', 'lastMessage.sender:id,name'])->loadCount('members');
    }

    private function newInviteCode(): string
    {
        do {
            $code = 'UT-' . random_int(1000, 9999);
        } while (Room::where('invite_code', $code)->exists());

        return $code;
    }
}
