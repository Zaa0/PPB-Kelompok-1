<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Attributes\Fillable;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

#[Fillable(['room_id', 'sender_id', 'text', 'attachment_path', 'attachment_name', 'reply_to_id', 'edited_at', 'is_deleted'])]
class Message extends Model
{
    protected function casts(): array
    {
        return [
            'edited_at' => 'datetime',
            'is_deleted' => 'boolean',
        ];
    }

    // Pesan yang dibalas oleh pesan ini.
    public function replyTo(): BelongsTo
    {
        return $this->belongsTo(self::class, 'reply_to_id');
    }

    public function room(): BelongsTo
    {
        return $this->belongsTo(Room::class);
    }

    public function sender(): BelongsTo
    {
        return $this->belongsTo(User::class, 'sender_id');
    }
}
