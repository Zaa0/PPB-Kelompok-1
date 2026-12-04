<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

// Enkripsi end-to-end:
// - room_keys : "amplop" kunci room untuk tiap anggota. Kunci room dibuat di
//               perangkat, server hanya menyimpan salinan tersegelnya.
// - users.enc_priv / enc_salt : cadangan kunci privat user dalam keadaan
//               terenkripsi dengan password (dipakai login di perangkat lain).
return new class extends Migration
{
    public function up(): void
    {
        Schema::create('room_keys', function (Blueprint $table) {
            $table->id();
            $table->foreignId('room_id')->constrained()->cascadeOnDelete();
            $table->foreignId('user_id')->constrained()->cascadeOnDelete();
            // null = baru minta kunci (tamu di room terbuka), amplopnya
            // menyusul dikirim anggota yang sudah memegang kunci.
            $table->string('envelope', 512)->nullable();
            $table->timestamps();

            $table->unique(['room_id', 'user_id']);
        });

        Schema::table('users', function (Blueprint $table) {
            $table->string('enc_priv', 512)->nullable()->after('public_key');
            $table->string('enc_salt', 64)->nullable()->after('enc_priv');
        });
    }

    public function down(): void
    {
        Schema::dropIfExists('room_keys');

        Schema::table('users', function (Blueprint $table) {
            $table->dropColumn(['enc_priv', 'enc_salt']);
        });
    }
};
