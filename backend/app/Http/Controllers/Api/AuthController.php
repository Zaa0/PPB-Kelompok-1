<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Models\User;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Hash;
use Illuminate\Support\Facades\Storage;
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
        ], [
            // Pesan sendiri supaya yang ditampilkan di aplikasi berbahasa
            // Indonesia (bawaan Laravel berbahasa Inggris).
            'name.required' => 'Nama harus diisi.',
            'name.max' => 'Nama maksimal 60 karakter.',
            'nim.required' => 'NIM harus diisi.',
            'nim.max' => 'NIM maksimal 15 karakter.',
            'nim.unique' => 'NIM ini sudah terdaftar. Login saja, atau pakai NIM lain.',
            'email.required' => 'Email harus diisi.',
            'email.email' => 'Format email tidak benar.',
            'email.max' => 'Email maksimal 120 karakter.',
            'email.unique' => 'Email ini sudah terdaftar. Login saja.',
            'password.required' => 'Password harus diisi.',
            'password.min' => 'Password minimal 6 karakter.',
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

    // Ubah NAMA TAMPIL (alias) di chat; nama asli & NIM tidak bisa diubah.
    public function updateAlias(Request $request): JsonResponse
    {
        $data = $request->validate([
            'alias' => ['nullable', 'string', 'max:60'],
        ]);

        $user = $request->user();
        $user->alias = trim((string) ($data['alias'] ?? '')) ?: null;
        $user->save();

        return response()->json([
            'message' => 'Nama tampil diperbarui',
            'user' => $this->formatUser($user),
        ]);
    }

    // Cari mahasiswa lain lewat NIM (semacam add friend di game).
    public function findByNim(Request $request, string $nim): JsonResponse
    {
        if ($request->user()->is_guest) {
            return response()->json(['message' => 'Guest tidak bisa mencari atau chat pribadi.'], 403);
        }

        $user = User::where('nim', trim($nim))
            ->where('is_guest', false)
            ->first(['id', 'name', 'alias', 'nim', 'avatar_path']);

        if (! $user) {
            return response()->json(['message' => 'NIM tidak ditemukan'], 404);
        }

        return response()->json(['user' => [
            'id' => $user->id,
            'name' => $user->alias ?? $user->name,
            'real_name' => $user->name,
            'nim' => $user->nim,
            'avatar_url' => $user->avatar_path ? '/attachments/' . $user->avatar_path : null,
        ]]);
    }

    // Unggah / ganti foto profil (ditampilkan di anggota, kartu profil, chat).
    public function avatar(Request $request): JsonResponse
    {
        if ($request->user()->is_guest) {
            return response()->json(['message' => 'Guest tidak bisa memasang foto profil.'], 403);
        }

        $request->validate([
            'file' => ['required', 'file', 'image', 'mimes:jpeg,jpg,png,webp,gif', 'max:5120'],
        ], [
            'file.image' => 'File harus berupa gambar.',
            'file.mimes' => 'Format foto harus JPG, PNG, WEBP, atau GIF.',
            'file.max' => 'Ukuran foto maksimal 5 MB.',
        ]);

        $user = $request->user();
        $ext = strtolower($request->file('file')->getClientOriginalExtension() ?: 'jpg');
        $lama = $user->avatar_path;
        $user->avatar_path = $request->file('file')->storeAs('avatars', uniqid() . '.' . $ext, 'public');
        $user->save();
        if ($lama) {
            Storage::disk('public')->delete($lama);
        }

        return response()->json(['message' => 'Foto profil diperbarui', 'user' => $this->formatUser($user)]);
    }

    public function hapusAvatar(Request $request): JsonResponse
    {
        $user = $request->user();
        if ($user->avatar_path) {
            Storage::disk('public')->delete($user->avatar_path);
            $user->avatar_path = null;
            $user->save();
        }

        return response()->json(['message' => 'Foto profil dihapus', 'user' => $this->formatUser($user)]);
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
            'avatar_url' => $user->avatar_path ? '/attachments/' . $user->avatar_path : null,
        ];
    }
}
