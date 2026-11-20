<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

// Dukungan enkripsi end-to-end & chat pribadi:
// - key_salt di rooms  : garam (salt) untuk turunan kunci room di HP
// - public_key di users: kunci publik X25519 untuk chat pribadi (ECDH)
return new class extends Migration
{
    public function up(): void
    {
        Schema::table('rooms', function (Blueprint $table) {
            // invite_code kini bisa berisi hash SHA-256 (64 hex) untuk E2E.
            $table->string('invite_code', 128)->change();
            $table->string('key_salt', 64)->nullable()->after('invite_code');
        });

        Schema::table('users', function (Blueprint $table) {
            $table->text('public_key')->nullable()->after('alias');
        });
    }

    public function down(): void
    {
        Schema::table('rooms', function (Blueprint $table) {
            $table->dropColumn('key_salt');
        });
        Schema::table('users', function (Blueprint $table) {
            $table->dropColumn('public_key');
        });
    }
};
