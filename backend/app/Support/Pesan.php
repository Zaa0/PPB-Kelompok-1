<?php

namespace App\Support;

use App\Models\Message;
use Illuminate\Support\Facades\Storage;

// Format JSON satu pesan - dipakai bersama oleh controller pesan, resource
// room (pesan terakhir & pin), dan acara. Teks dikirim apa adanya: di room
// terenkripsi isinya sandi (`enc:v1:...`) yang dibuka kembali di perangkat.
class Pesan
{
    public static function format(Message $m, ?bool $isImage = null): array
    {
        $m->loadMissing('replyTo.sender:id,name,alias');
        $isImage ??= self::adalahGambar($m);
        $terhapus = (bool) $m->is_deleted;

        $balas = null;
        if (! $terhapus && $m->replyTo !== null) {
            $asli = $m->replyTo;
            $balas = [
                'id' => $asli->id,
                'sender_id' => $asli->sender_id,
                'sender_name' => $asli->sender?->alias ?? $asli->sender?->name ?? 'Guest',
                'text' => $asli->is_deleted ? '' : (string) $asli->text,
                'is_deleted' => (bool) $asli->is_deleted,
                'attachment_name' => $asli->is_deleted ? null : $asli->attachment_name,
                'is_image' => ! $asli->is_deleted && self::adalahGambar($asli),
            ];
        }

        return [
            'id' => $m->id,
            'room_id' => $m->room_id,
            'sender_id' => $m->sender_id,
            'sender_name' => $m->sender?->alias ?? $m->sender?->name ?? 'Guest',
            'sender_avatar' => $m->sender?->avatar_path ? '/attachments/' . $m->sender->avatar_path : null,
            'text' => $terhapus ? '' : (string) $m->text,
            // Path relatif - Flutter menambahkan origin server supaya
            // bisa diakses dari HP (bukan localhost saja).
            'attachment_url' => $terhapus || $m->attachment_path === null
                ? null
                : '/attachments/' . $m->attachment_path,
            'attachment_name' => $terhapus ? null : $m->attachment_name,
            // Ukuran file asli (byte) untuk kartu lampiran "PDF • 10 kB".
            'attachment_size' => ! $terhapus && $m->attachment_path && Storage::disk('public')->exists($m->attachment_path)
                ? Storage::disk('public')->size($m->attachment_path)
                : null,
            'is_image' => ! $terhapus && $isImage,
            'is_deleted' => $terhapus,
            'edited' => ! $terhapus && $m->edited_at !== null,
            'reply_to' => $balas,
            'created_at' => $m->created_at?->toIso8601String(),
            'updated_at' => $m->updated_at?->toIso8601String(),
        ];
    }

    public static function adalahGambar(Message $m): bool
    {
        return $m->attachment_path !== null
            && preg_match('/\.(jpe?g|png|gif|webp)$/i', $m->attachment_path) === 1;
    }
}
