<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Attributes\Fillable;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

/**
 * Amplop kunci room: salinan kunci room yang sudah disegel untuk satu anggota
 * (terenkripsi dengan kunci publik si anggota). Server tidak bisa membukanya.
 */
#[Fillable(['room_id', 'user_id', 'envelope'])]
class RoomKey extends Model
{
    public function room(): BelongsTo
    {
        return $this->belongsTo(Room::class);
    }

    public function user(): BelongsTo
    {
        return $this->belongsTo(User::class);
    }
}
