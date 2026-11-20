<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Models\User;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Hash;
use Illuminate\Support\Str;
use Illuminate\Validation\ValidationException;

class AuthController extends Controller
{
    public function register(Request $request): JsonResponse
    {
        $data = $request->validate([
            'name' => ['required', 'string', 'max:60'],
            // NIM fix: sekali diisi saat daftar, tidak bisa diubah lagi.
            'nim' => ['required', 'string', 'max:15', 'unique:users,nim'],
            'email' => ['required', 'email', 'max:120', 'unique:users,email'],
            'password' => ['required', 'string', 'min:6'],
        ]);

        $user = User::create([
            'name' => $data['name'],
            'nim' => $data['nim'],
            'email' => strtolower($data['email']),
            'password' => $data['password'],
            'is_guest' => false,
        ]);

        return $this->respondWithToken($user, 'Registrasi berhasil');
    }

    public function login(Request $request): JsonResponse
    {
        $data = $request->validate([
            'email' => ['required', 'email'],
            'password' => ['required', 'string'],
        ]);

        $user = User::where('email', strtolower($data['email']))->first();

        if (! $user || ! Hash::check($data['password'], $user->password)) {
            throw ValidationException::withMessages([
                'email' => ['Email atau password salah.'],
            ]);
        }

        return $this->respondWithToken($user, 'Login berhasil');
    }

    // Buat user guest sementara tanpa email, langsung dapat token.
    public function guest(Request $request): JsonResponse
    {
        $user = User::create([
            'name' => 'Guest' . Str::padLeft((string) random_int(0, 999), 3, '0'),
            'email' => null,
            'password' => Str::random(32),
            'is_guest' => true,
        ]);

        return $this->respondWithToken($user, 'Mode guest aktif');
    }

    public function logout(Request $request): JsonResponse
    {
        $request->user()->currentAccessToken()->delete();

        return response()->json(['message' => 'Logout berhasil']);
    }

    public function me(Request $request): JsonResponse
    {
        return response()->json(['user' => $this->formatUser($request->user())]);
    }

    // Ubah NAMA TAMPIL (alias) dan/atau kunci publik E2E; nama asli & NIM
    // tidak bisa diubah. Kunci publik dipakai lawan bicara untuk turunan
    // kunci chat pribadi (ECDH) - server tidak pernah punya kunci privat.
    public function updateAlias(Request $request): JsonResponse
    {
        $data = $request->validate([
            'alias' => ['nullable', 'string', 'max:60'],
            'public_key' => ['nullable', 'string', 'max:200'],
        ]);

        $user = $request->user();
        $user->alias = trim((string) ($data['alias'] ?? '')) ?: null;
        if (array_key_exists('public_key', $data)) {
            $user->public_key = $data['public_key'];
        }
        $user->save();

        return response()->json([
            'message' => 'Profil diperbarui',
            'user' => $this->formatUser($user),
        ]);
    }

    // Cari mahasiswa lain lewat NIM (semacam add friend di game).
    public function findByNim(Request $request, string $nim): JsonResponse
    {
        $user = User::where('nim', trim($nim))
            ->where('is_guest', false)
            ->first(['id', 'name', 'alias', 'nim', 'public_key']);

        if (! $user) {
            return response()->json(['message' => 'NIM tidak ditemukan'], 404);
        }

        return response()->json(['user' => [
            'id' => $user->id,
            'name' => $user->alias ?? $user->name,
            'real_name' => $user->name,
            'nim' => $user->nim,
            'public_key' => $user->public_key,
        ]]);
    }

    private function respondWithToken(User $user, string $message): JsonResponse
    {
        return response()->json([
            'message' => $message,
            'token' => $user->createToken('unitalk')->plainTextToken,
            'user' => $this->formatUser($user),
        ]);
    }

    private function formatUser(User $user): array
    {
        return [
            'id' => $user->id,
            'name' => $user->alias ?? $user->name, // nama tampil (alias)
            'real_name' => $user->name, // nama panjang asli
            'nim' => $user->nim,
            'email' => $user->email,
            'is_guest' => $user->is_guest,
            'public_key' => $user->public_key,
        ];
    }
}
