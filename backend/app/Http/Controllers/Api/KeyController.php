<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Models\Room;
use App\Support\E2e;
use App\Support\RoomAccess;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;

// Kunci enkripsi per room. Hanya anggota room (atau tamu yang diizinkan di
// room terbuka) yang berhak mengambil kunci AES-256 room tersebut.
class KeyController extends Controller
{
    public function kunciRoom(Request $request, Room $room): JsonResponse
    {
        if (! RoomAccess::boleh($request->user(), $room)) {
            return response()->json(['message' => 'Kamu belum gabung room ini.'], 403);
        }

        if (! $room->e2e_key) {
            $room->e2e_key = E2e::buatKunciRoom();
            $room->save();
        }

        return response()->json([
            'ready' => true,
            'has_key' => true,
            'key' => $room->e2e_key,
        ]);
    }
}
