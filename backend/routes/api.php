<?php

use App\Http\Controllers\Api\AuthController;
use App\Http\Controllers\Api\EventController;
use App\Http\Controllers\Api\KeyController;
use App\Http\Controllers\Api\MemberController;
use App\Http\Controllers\Api\MessageController;
use App\Http\Controllers\Api\RoomController;
use Illuminate\Support\Facades\Route;

// ── Auth (terbuka) ──
Route::post('/register', [AuthController::class, 'register']);
Route::post('/login', [AuthController::class, 'login'])->middleware('throttle:10,1');
Route::post('/guest', [AuthController::class, 'guest']);

// ── Butuh token (Sanctum) ──
Route::middleware('auth:sanctum')->group(function () {
    Route::get('/me', [AuthController::class, 'me']);
    Route::patch('/me', [AuthController::class, 'updateAlias']);
    Route::post('/me/avatar', [AuthController::class, 'avatar']);
    Route::delete('/me/avatar', [AuthController::class, 'hapusAvatar']);
    Route::post('/logout', [AuthController::class, 'logout']);

    // Enkripsi end-to-end: identitas akun & amplop kunci room.
    Route::get('/me/keys', [KeyController::class, 'identitasSaya']);
    Route::put('/me/keys', [KeyController::class, 'daftarkanIdentitas']);
    Route::get('/rooms/{room}/keys', [KeyController::class, 'kunciRoom']);
    Route::post('/rooms/{room}/keys/init', [KeyController::class, 'mulai']);
    Route::post('/rooms/{room}/keys/{user}', [KeyController::class, 'beri']);

    // Chat pribadi: cari mahasiswa lewat NIM lalu mulai/buka percakapan.
    Route::get('/users/by-nim/{nim}', [AuthController::class, 'findByNim']);
    Route::post('/rooms/dm', [RoomController::class, 'dm']);

    Route::get('/rooms', [RoomController::class, 'index']);
    Route::post('/rooms/join', [RoomController::class, 'join']);
    Route::post('/rooms', [RoomController::class, 'store']);
    Route::delete('/rooms/{room}', [RoomController::class, 'destroy']);

    Route::get('/rooms/{room}/messages', [MessageController::class, 'index']);
    Route::post('/rooms/{room}/messages', [MessageController::class, 'store']);
    Route::patch('/messages/{message}', [MessageController::class, 'update']);
    Route::delete('/messages/{message}', [MessageController::class, 'destroy']);
    Route::post('/rooms/{room}/messages/{message}/pin', [MessageController::class, 'pin']);

    // Acara / jadwal room (kuliah pengganti, zoom, rapat, dll).
    Route::get('/rooms/{room}/events', [EventController::class, 'index']);
    Route::post('/rooms/{room}/events', [EventController::class, 'store']);
    Route::delete('/events/{event}', [EventController::class, 'destroy']);

    Route::get('/rooms/{room}/members', [MemberController::class, 'index']);
    Route::post('/rooms/{room}/kick', [MemberController::class, 'kick']);
});
