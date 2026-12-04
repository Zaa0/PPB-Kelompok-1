<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Attributes\Fillable;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

// Acara / jadwal sebuah room (kuliah pengganti, zoom, rapat, dll).
#[Fillable(['room_id', 'title', 'description', 'starts_at', 'place', 'created_by'])]
class RoomEvent extends Model
{
    protected $table = 'room_events';

    protected function casts(): array
    {
        return [
            'starts_at' => 'datetime',
        ];
    }

    public function room(): BelongsTo
    {
        return $this->belongsTo(Room::class);
    }

    public function creator(): BelongsTo
    {
        return $this->belongsTo(User::class, 'created_by');
    }
}
