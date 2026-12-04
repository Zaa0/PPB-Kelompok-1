<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Models\Room;
use App\Models\RoomKey;
use App\Models\User;
use App\Support\RoomAccess;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;

// Enkripsi end-to-end: identitas (kunci publik + cadangan terenkripsi) dan
// "amplop" kunci room. Server hanya menyimpan & meneruskan - tidak punya
// kunci untuk membuka isi pesan.
class KeyController extends Controller
{
    private const BASE64 = 'regex:/^[A-Za-z0-9+\/]+={0,2}$/';

    // Kunci identitas akun sendiri (dipakai login di perangkat lain).
    public function identitasSaya(Request $request): JsonResponse
    {
        $user = $request->user();

        return response()->json([
            'public_key' => $user->public_key,
            'enc_priv' => $user->enc_priv,
            'enc_salt' => $user->enc_salt,
        ]);
    }

    // Daftarkan identitas. Kalau akun sudah punya cadangan terenkripsi,
    // identitas tidak boleh ditimpa perangkat lain tanpa password.
    public function daftarkanIdentitas(Request $request): JsonResponse
    {
        $user = $request->user();
        $data = $request->validate([
            'public_key' => ['required', 'string', 'max:64', self::BASE64],
            'enc_priv' => ['nullable', 'string', 'max:512', self::BASE64],
            'enc_salt' => ['nullable', 'string', 'max:64', self::BASE64],
            'reset' => ['sometimes', 'boolean'],
            'password' => ['nullable', 'string'],
        ]);

        if (strlen((string) base64_decode($data['public_key'], true)) !== 32) {
            return response()->json(['message' => 'Kunci publik tidak valid'], 422);
        }

        $punyaCadangan = $user->enc_priv !== null;
        $identitasBerbeda = $data['public_key'] !== $user->public_key;

        if ($punyaCadangan && ! $identitasBerbeda) {
            return response()->json(['message' => 'Identitas sudah terdaftar']);
        }

        if ($punyaCadangan && $identitasBerbeda) {
            // Ganti identitas hanya kalau password akun cocok.
            $bolehReset = ! empty($data['reset'])
                && isset($data['password'])
                && Hash::check($data['password'], $user->password);

            if (! $bolehReset) {
                return response()->json([
                    'message' => 'Akun ini sudah punya kunci enkripsi. Login dengan password untuk memulihkannya.',
                    'public_key' => $user->public_key,
                    'enc_priv' => $user->enc_priv,
                    'enc_salt' => $user->enc_salt,
                ], 409);
            }
        }

        $user->public_key = $data['public_key'];
        if (! $user->is_guest && ! empty($data['enc_priv']) && ! empty($data['enc_salt'])) {
            $user->enc_priv = $data['enc_priv'];
            $user->enc_salt = $data['enc_salt'];
        }
        $user->save();

        if ($punyaCadangan && $identitasBerbeda) {
            // Amplop lama disegel untuk identitas yang sudah diganti: cabut,
            // supaya anggota room mengirimkan amplop baru untuk identitas ini.
            RoomKey::where('user_id', $user->id)->delete();
        }

        return response()->json(['message' => 'Identitas terdaftar']);
    }

    // Status kunci sebuah room untuk saya: sudah siap? saya sudah pegang?
    public function kunciRoom(Request $request, Room $room): JsonResponse
    {
        if (! RoomAccess::boleh($request->user(), $room)) {
            return response()->json(['message' => 'Kamu belum gabung room ini.'], 403);
        }

        $saya = $room->keys()->where('user_id', $request->user()->id)->whereNotNull('envelope');

        // Tamu bukan anggota room: catat bahwa dia menunggu kunci, supaya
        // anggota yang memegang kunci tahu harus menyegelkan untuk siapa.
        if ($request->user()->is_guest && ! $room->keys()->where('user_id', $request->user()->id)->exists()) {
            $room->keys()->create(['user_id' => $request->user()->id, 'envelope' => null]);
        }

        return response()->json([
            'ready' => $room->keys()->whereNotNull('envelope')->exists(),
            'has_key' => (clone $saya)->exists(),
            'envelope' => (clone $saya)->value('envelope'),
        ]);
    }

    // Anggota pertama menyalakan enkripsi room: kunci acak dibuat di
    // perangkatnya, lalu amplopnya dikirim sekalian untuk anggota yang sudah
    // punya kunci publik. Hanya boleh sekali (yang kalah balapan dapat 409).
    public function mulai(Request $request, Room $room): JsonResponse
    {
        $user = $request->user();
        if (! $room->members()->where('users.id', $user->id)->exists()) {
            return response()->json(['message' => 'Kamu belum gabung room ini.'], 403);
        }

        $data = $request->validate([
            'envelopes' => ['required', 'array', 'min:1'],
            'envelopes.*' => ['required', 'string', 'max:512', self::BASE64],
        ]);

        $anggota = $room->members()->pluck('users.id')->map(intval(...))->all();
        foreach ($data['envelopes'] as $userId => $amplop) {
            if (! in_array((int) $userId, $anggota, true)) {
                return response()->json(['message' => 'Amplop hanya untuk anggota room'], 422);
            }
        }

        $aktif = DB::transaction(function () use ($room, $data) {
            // Kunci baris room supaya dua perangkat tidak menyalakan enkripsi bersamaan.
            Room::where('id', $room->id)->lockForUpdate()->first();

            if (RoomKey::where('room_id', $room->id)->whereNotNull('envelope')->exists()) {
                return false;
            }

            RoomKey::insert(collect($data['envelopes'])->map(fn ($amplop, $userId) => [
                'room_id' => $room->id,
                'user_id' => (int) $userId,
                'envelope' => $amplop,
                'created_at' => now(),
                'updated_at' => now(),
            ])->values()->all());

            return true;
        });

        if (! $aktif) {
            return response()->json(['message' => 'Enkripsi room sudah aktif'], 409);
        }

        return response()->json(['message' => 'Enkripsi room aktif'], 201);
    }

    // Anggota yang sudah pegang kunci menyegelkannya untuk yang masih menunggu
    // (misalnya yang baru gabung lewat kode undangan).
    public function beri(Request $request, Room $room, string $userId): JsonResponse
    {
        $user = $request->user();
        // Wajib benar-benar memegang kunci (punya amplop). Baris penanda
        // "menunggu kunci" (envelope NULL) tidak dihitung - kalau dihitung,
        // tamu baru di room terbuka bisa menimpa amplop anggota lain.
        if (! $room->keys()->where('user_id', $user->id)->whereNotNull('envelope')->exists()) {
            return response()->json(['message' => 'Kamu belum memegang kunci room ini'], 403);
        }

        $penerima = User::find((int) $userId);
        $anggota = $penerima !== null
            && $room->members()->where('users.id', $penerima->id)->exists();
        // Tamu boleh menerima kunci hanya di room yang mengizinkan tamu.
        $tamuBoleh = $penerima !== null && $penerima->is_guest && $room->allow_guest;

        if (! $anggota && ! $tamuBoleh) {
            return response()->json(['message' => 'Penerima bukan anggota room'], 422);
        }

        $data = $request->validate([
            'envelope' => ['required', 'string', 'max:512', self::BASE64],
        ]);

        RoomKey::updateOrCreate(
            ['room_id' => $room->id, 'user_id' => $penerima->id],
            ['envelope' => $data['envelope']],
        );

        return response()->json(['message' => 'Amplop terkirim']);
    }
}
