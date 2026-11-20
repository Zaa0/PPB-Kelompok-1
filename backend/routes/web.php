<?php

use Illuminate\Support\Facades\Route;
use Illuminate\Support\Facades\Storage;

// Lampiran chat (foto/dokumen) - nama file acak, aman dipakai <img> langsung.
Route::get('/', fn () => response()->json(['app' => 'UniTalk API', 'status' => 'ok']));

Route::get('/attachments/{path}', function (string $path) {
    abort_if(str_contains($path, '..'), 400);
    // CORS: browser (Flutter web) menolak memuat gambar dari server lain
    // tanpa header ini - HP tidak terkena karena tidak lewat browser.
    $response = Storage::disk('public')->response($path);
    $response->headers->set('Access-Control-Allow-Origin', '*');
    $response->headers->set('Access-Control-Allow-Headers', 'Origin, Content-Type, Accept');
    return $response;
})->where('path', '.*');

// Web app (hasil `flutter build web`) disajikan lewat backend juga - satu
// tunnel/publik = API + aplikasi. Teman tinggal buka /app di browser.
Route::get('/app', fn () => response()->file(public_path('app/index.html')));
Route::get('/app/{path}', function (string $path) {
    abort_if(str_contains($path, '..'), 400);
    $file = public_path('app/' . $path);
    if (is_file($file)) {
        return response()->file($file);
    }
    // SPA fallback: path tak dikenal tetap kembalikan index.html.
    return response()->file(public_path('app/index.html'));
})->where('path', '.*');
