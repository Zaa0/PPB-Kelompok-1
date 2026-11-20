@echo off
title UniTalk Server Demo
echo ============================================================
echo   UNITALK - SERVER DEMO SATU LAPTOP (tanpa ribet WiFi)
echo ============================================================
echo.
echo Script ini menjalankan:
echo   1. API Laravel di port 8000 (semua perangkat)
echo   2. Tunnel internet publik via Cloudflare (gratis, tanpa daftar)
echo.
echo Setelah jalan, SEMUA HP/LAPTOP TEMAN konek dengan 2 cara:
echo   [A] Buka di browser:  https://ALAMAT-TUNNEL/app
echo   [B] APK UniTalk - Pengaturan - Alamat Server - ketik:
echo       ALAMAT-TUNNEL  (tanpa https:// juga boleh)
echo.
echo Alamat tunnel muncul di jendela di bawah (baris
echo "https://xxxx-xxxx.trycloudflare.com") - salin ke HP teman via WA.
echo.
echo !! Biarkan laptop ini MENYALA selama demo !!
echo ============================================================
pause

echo.
echo [1/2] Menjalankan API Laravel (port 8000)...
start "UniTalk API (jangan ditutup)" cmd /k "cd /d %~dp0backend && php artisan serve --host=0.0.0.0"

echo [2/2] Menjalankan tunnel publik Cloudflare...
start "UniTalk Tunnel (jangan ditutup)" cmd /k "%~dp0tools\cloudflared.exe tunnel --url http://localhost:8000"

timeout /t 8 > nul
echo.
echo SELESAI. Cek jendela "UniTalk Tunnel" untuk alamat
echo https://xxxx.trycloudflare.com lalu bagikan:
echo   - Browser HP/laptop teman : https://ALAMAT/app
echo   - APK                     : alamatnya di Pengaturan - Alamat Server
echo.
echo Jangan tutup kedua jendela itu selama demo berjalan.
pause
