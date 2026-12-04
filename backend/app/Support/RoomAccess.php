<?php

namespace App\Support;

use App\Models\Room;
use App\Models\User;

/**
 * Siapa yang boleh ikut dalam sebuah room: anggota, atau tamu (guest) di
 * room yang mengizinkan tamu. Dipakai semua endpoint room supaya chat
 * pribadi dan room tertutup tidak bisa dibaca lewat ID saja.
 */
final class RoomAccess
{
    private function __construct() {}

    public static function boleh(User $user, Room $room): bool
    {
        if ($room->allow_guest && $user->is_guest) {
            return true;
        }

        return $room->members()->where('users.id', $user->id)->exists();
    }
}
