<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Attributes\Fillable;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;
use Illuminate\Database\Eloquent\Relations\BelongsToMany;
use Illuminate\Database\Eloquent\Relations\HasMany;
use Illuminate\Database\Eloquent\Relations\HasOne;

#[Fillable(['name', 'description', 'category', 'invite_code', 'e2e_key', 'allow_guest', 'created_by', 'pinned_message_id'])]
class Room extends Model
{
    protected function casts(): array
    {
        return [
            'allow_guest' => 'boolean',
        ];
    }

    public function creator(): BelongsTo
    {
        return $this->belongsTo(User::class, 'created_by');
    }

    public function members(): BelongsToMany
    {
        return $this->belongsToMany(User::class)->withTimestamps();
    }

    public function messages(): HasMany
    {
        return $this->hasMany(Message::class);
    }

    // Amplop kunci room tiap anggota (enkripsi end-to-end).
    public function keys(): HasMany
    {
        return $this->hasMany(RoomKey::class);
    }

    // Pengumuman yang di-pin admin (satu per room).
    public function pinnedMessage(): BelongsTo
    {
        return $this->belongsTo(Message::class, 'pinned_message_id');
    }

    // Acara / jadwal room.
    public function events(): HasMany
    {
        return $this->hasMany(RoomEvent::class);
    }

    // Pesan terakhir, buat preview di daftar room.
    public function lastMessage(): HasOne
    {
        return $this->hasOne(Message::class)->latestOfMany();
    }
}
