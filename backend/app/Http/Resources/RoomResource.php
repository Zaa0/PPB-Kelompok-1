<?php

namespace App\Http\Resources;

use Illuminate\Http\Request;
use App\Support\Pesan;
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

        // Enkripsi end-to-end. Room "siap" begitu ada amplop kunci (dibuat
        // anggota pertama di perangkatnya). "pending" = anggota (atau tamu
        // yang boleh masuk) yang sudah punya kunci publik tapi belum menerima
        // amplop; anggota yang sudah memegang kunci menyegelnya untuk mereka.
        $punyaAmplop = $this->keys->whereNotNull('envelope');
        $tersegel = $punyaAmplop->pluck('user_id')->all();
        $siap = $tersegel !== [];
        $sayaPunya = in_array($user?->id, $tersegel);
        $pending = [];
        if (! $siap || $sayaPunya) {
            $tunggu = [];
            foreach ($this->members as $m) {
                if ($m->public_key && ! in_array($m->id, $tersegel)) {
                    $tunggu[$m->id] = $m->public_key;
                }
            }
            // Tamu yang minta kunci room terbuka (bukan anggota).
            foreach ($this->keys as $k) {
                if ($k->envelope === null && $k->user?->public_key) {
                    $tunggu[$k->user_id] = $k->user->public_key;
                }
            }
            foreach ($tunggu as $uid => $pub) {
                if ($uid !== $user?->id) {
                    $pending[] = ['user_id' => $uid, 'public_key' => $pub];
                }
            }
        }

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
                'has_key' => $sayaPunya,
                'pending' => $pending,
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
