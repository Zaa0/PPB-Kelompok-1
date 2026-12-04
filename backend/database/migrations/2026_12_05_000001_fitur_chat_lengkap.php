<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::table('messages', function (Blueprint $table) {
            // Pesan yang dibalas (fitur "balas"). Kalau aslinya dihapus
            // permanen, rujukannya dilepas.
            $table->foreignId('reply_to_id')->nullable()->after('id')
                ->constrained('messages')->nullOnDelete();
            // Edit pesan & hapus untuk semua orang (barisnya ditandai, bukan
            // dibuang, supaya anggota lain tahu pesannya pernah ada).
            $table->timestamp('edited_at')->nullable()->after('text');
            $table->boolean('is_deleted')->default(false)->after('attachment_name');
        });

        Schema::table('users', function (Blueprint $table) {
            $table->string('avatar_path', 150)->nullable()->after('alias');
        });

        Schema::table('rooms', function (Blueprint $table) {
            // Pengumuman yang dipin admin (satu per room).
            $table->foreignId('pinned_message_id')->nullable()->after('created_by')
                ->constrained('messages')->nullOnDelete();
        });

        // Acara / jadwal per room (kuliah pengganti, zoom, rapat, dll).
        Schema::create('room_events', function (Blueprint $table) {
            $table->id();
            $table->foreignId('room_id')->constrained()->cascadeOnDelete();
            $table->string('title', 120);
            $table->string('description', 500)->nullable();
            $table->dateTime('starts_at');
            $table->string('place', 120)->nullable();
            $table->foreignId('created_by')->constrained('users')->cascadeOnDelete();
            $table->timestamps();
        });
    }

    public function down(): void
    {
        Schema::dropIfExists('room_events');
        Schema::table('rooms', fn (Blueprint $t) => $t->dropForeign(['pinned_message_id']));
        Schema::table('rooms', fn (Blueprint $t) => $t->dropColumn('pinned_message_id'));
        Schema::table('users', fn (Blueprint $t) => $t->dropColumn('avatar_path'));
        Schema::table('messages', fn (Blueprint $t) => $t->dropForeign(['reply_to_id']));
        Schema::table('messages', fn (Blueprint $t) => $t->dropColumn(['reply_to_id', 'edited_at', 'is_deleted']));
    }
};
