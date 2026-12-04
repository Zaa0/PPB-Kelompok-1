<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Models\Room;
use App\Models\RoomEvent;
use App\Support\RoomAccess;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;

// Acara / jadwal room. Melihat: anggota (atau tamu yang diizinkan).
// Menambah/menghapus: admin room.
class EventController extends Controller
{
    public function index(Request $request, Room $room): JsonResponse
    {
        if (! RoomAccess::boleh($request->user(), $room)) {
            return response()->json(['message' => 'Kamu belum gabung room ini.'], 403);
        }

        $acara = $room->events()->orderBy('starts_at')->get();

        return response()->json([
            'events' => $acara->map(fn (RoomEvent $e) => $this->format($e)),
        ]);
    }

    public function store(Request $request, Room $room): JsonResponse
    {
        if ($room->created_by !== $request->user()->id) {
            return response()->json(['message' => 'Hanya admin room yang bisa menambah acara.'], 403);
        }

        $data = $request->validate([
            'title' => ['required', 'string', 'max:120'],
            'description' => ['nullable', 'string', 'max:500'],
            'starts_at' => ['required', 'date'],
            'place' => ['nullable', 'string', 'max:120'],
        ], [
            'title.required' => 'Judul acara harus diisi.',
            'title.max' => 'Judul acara maksimal 120 karakter.',
            'description.max' => 'Keterangan maksimal 500 karakter.',
            'starts_at.required' => 'Waktu acara harus diisi.',
            'starts_at.date' => 'Waktu acara tidak valid.',
            'place.max' => 'Tempat maksimal 120 karakter.',
        ]);

        $acara = $room->events()->create([
            'title' => trim($data['title']),
            'description' => $data['description'] ?? null,
            'starts_at' => $data['starts_at'],
            'place' => $data['place'] ?? null,
            'created_by' => $request->user()->id,
        ]);

        return response()->json(['message' => 'Acara ditambahkan', 'event' => $this->format($acara)], 201);
    }

    public function destroy(Request $request, RoomEvent $event): JsonResponse
    {
        $room = Room::findOrFail($event->room_id);
        if ($room->created_by !== $request->user()->id) {
            return response()->json(['message' => 'Hanya admin room yang bisa menghapus acara.'], 403);
        }

        $event->delete();

        return response()->json(['message' => 'Acara dihapus']);
    }

    private function format(RoomEvent $e): array
    {
        return [
            'id' => $e->id,
            'room_id' => $e->room_id,
            'title' => $e->title,
            'description' => $e->description,
            'starts_at' => $e->starts_at?->toIso8601String(),
            'place' => $e->place,
            'created_by' => $e->created_by,
        ];
    }
}
