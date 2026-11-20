<?php

namespace App\Http\Resources;

use Illuminate\Http\Request;
use Illuminate\Http\Resources\Json\JsonResource;

/**
 * @mixin \App\Models\Room
 */
class RoomResource extends JsonResource
{
    public function toArray(Request $request): array
    {
        $user = $request->user();

        // Chat pribadi: kirim kunci publik lawan bicara supaya HP bisa
        // menurunkan kunci room via ECDH (server hanya menyimpan kunci
        // publik, tidak pernah punya kunci privat).
        $peerPublicKey = null;
        if ($this->category === 'pribadi') {
            $peer = $this->members->firstWhere('id', '!=', $user?->id);
            $peerPublicKey = $peer?->public_key;
        }

        return [
            'id' => $this->id,
            'name' => $this->name,
            'category' => $this->category,
            'description' => $this->description,
            'invite_code' => $this->invite_code,
            'key_salt' => $this->key_salt,
            'allow_guest' => $this->allow_guest,
            'created_by' => $this->created_by,
            'peer_public_key' => $peerPublicKey,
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
