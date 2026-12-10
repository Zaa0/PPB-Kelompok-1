<?php

namespace App\Http\Resources;

use App\Support\Pesan;
use Illuminate\Http\Request;
use Illuminate\Http\Resources\Json\JsonResource;

/**
 * @mixin \App\Models\Room
 */
class RoomResource extends JsonResource
{
    // Pengumuman yang di-pin admin (null kalau tidak ada / sudah dihapus).
    private function pesanPin(): ?array
    {
        $this->resource->loadMissing('pinnedMessage.sender:id,name,alias,avatar_path');

        return $this->pinnedMessage !== null && ! $this->pinnedMessage->is_deleted
            ? Pesan::format($this->pinnedMessage)
            : null;
    }

    public function toArray(Request $request): array
    {
        $user = $request->user();

        // Chat pribadi: nama lawan bicara jadi judul room di daftar chat.
        $peerName = null;
        if ($this->category === 'pribadi') {
            $peer = $this->members->firstWhere('id', '!=', $user?->id);
            $peerName = $peer?->alias ?? $peer?->name;
        }

        $isMember = $user !== null && $this->members->contains('id', $user->id);
        $boleh = $user !== null && ($isMember || ($this->allow_guest && $user->is_guest));
        $siap = $this->e2e_key !== null && $this->e2e_key !== '';

        return [
            'id' => $this->id,
            'name' => $this->name,
            'category' => $this->category,
            'description' => $this->description,
            'invite_code' => $this->invite_code,
            'allow_guest' => $this->allow_guest,
            'created_by' => $this->created_by,
            'peer_name' => $peerName,
            'pinned_message' => $this->pesanPin(),
            'e2e' => [
                'ready' => $siap,
                'has_key' => $siap && $boleh,
                'key' => $siap && $boleh ? $this->e2e_key : null,
            ],
            'member_count' => $this->members_count ?? $this->members()->count(),
            'members' => $this->members->pluck('id'),
            'is_member' => $user !== null && $this->members->contains('id', $user->id),
            'is_admin' => $user !== null && $this->created_by === $user->id,
            'last_message' => $this->lastMessage === null ? null : [
                'text' => $this->lastMessage->text,
                'sender_id' => $this->lastMessage->sender_id,
                'sender_name' => $this->lastMessage->sender?->alias
                    ?? $this->lastMessage->sender?->name
                    ?? 'Guest',
                'created_at' => $this->lastMessage->created_at?->toIso8601String(),
            ],
        ];
    }
}
