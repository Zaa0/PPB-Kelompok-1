// Pengingat acara: notifikasi lokal terjadwal H-1 jam dan tepat waktu.
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:project_pertama/models/app_data.dart';
import 'package:project_pertama/services/notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

// Notifikasi yang sudah dijadwalkan per room (supaya bisa diganti/batal).
final Map<String, List<int>> _terjadwal = {};

Future<void> jadwalkanPengingatAcara(
  String roomId,
  String namaRoom,
  List<RoomAcara> acara,
) async {
  if (defaultTargetPlatform != TargetPlatform.android || !notificationsReady) {
    return;
  }
  tzdata.initializeTimeZones();
  final utc = tz.getLocation('UTC');

  // Batalkan jadwal lama room ini, lalu pasang ulang.
  for (final id in _terjadwal.remove(roomId) ?? const <int>[]) {
    await notifPlugin.cancel(id: id);
  }

  final ids = <int>[];
  for (final a in acara) {
    final mulai = tz.TZDateTime.from(a.startsAt, utc);
    for (final offset in const [Duration(hours: 1), Duration.zero]) {
      final waktu = mulai.subtract(offset);
      if (!waktu.isAfter(tz.TZDateTime.now(utc))) continue;
      final id = 200000 + int.parse(a.id) * 2 + (offset == Duration.zero ? 1 : 0);
      final detail = NotificationDetails(
        android: AndroidNotificationDetails(
          'unitalk_acara',
          'Pengingat acara',
          channelDescription: 'Pengingat acara & jadwal room UniTalk',
          importance: Importance.high,
          priority: Priority.high,
        ),
      );
      await notifPlugin.zonedSchedule(
        id: id,
        title: offset == Duration.zero ? 'Acara dimulai: ${a.title}' : 'Sebentar lagi: ${a.title}',
        body: [
          namaRoom,
          if (a.place.isNotEmpty) 'Tempat: ${a.place}',
          if (offset == Duration.zero && a.description.isNotEmpty) a.description,
        ].join(' • '),
        scheduledDate: waktu,
        notificationDetails: detail,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: roomId,
      );
      ids.add(id);
    }
  }
  _terjadwal[roomId] = ids;
}
