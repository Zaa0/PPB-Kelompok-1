import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/app_data.dart';
import '../state/app_state.dart';
import '../services/attachment_opener.dart';
import '../utils/attachment_kind.dart';
import '../widgets/profil_kartu.dart';
import '../widgets/teks_kaya.dart';
import 'attachment_viewer_screen.dart';
import 'video_player_screen.dart';

// Info room ala WhatsApp: deskripsi, kode undangan, acara/jadwal, lalu semua
// media, file, dan link yang pernah dikirim, serta daftar anggotanya.
// Media/file/link diambil dari pesan yang sudah dimuat & didekripsi di
// perangkat ini - server tidak menyimpan daftar terpisah.
class RoomInfoScreen extends StatefulWidget {
  final ChatRoom room;

  const RoomInfoScreen({super.key, required this.room});

  @override
  State<RoomInfoScreen> createState() => _RoomInfoScreenState();
}

class _RoomInfoScreenState extends State<RoomInfoScreen> {
  late final AppState _app = context.read<AppState>();

  @override
  void initState() {
    super.initState();
    _app.muatAcara(widget.room);
    _app.loadMembers(widget.room);
    if (_app.messagesFor(widget.room).isEmpty) {
      _app.loadMessages(widget.room);
    }
  }

  ChatRoom get _room => _app.rooms.firstWhere(
        (r) => r.id == widget.room.id,
        orElse: () => widget.room,
      );

  Widget _judul(BuildContext context, String teks, int jumlah) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
      child: Text(
        jumlah >= 0 ? '$teks ($jumlah)' : teks,
        style: TextStyle(
          fontSize: 12,
          letterSpacing: 0.8,
          fontWeight: FontWeight.bold,
          color: cs.primary,
        ),
      ),
    );
  }

  Widget _kosong(String teks) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Text(
          teks,
          style: TextStyle(
            fontSize: 13,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final room = _room;
    final cs = Theme.of(context).colorScheme;
    final pribadi = room.isPribadi;
    final admin = app.isAdmin(room);

    // ── Kumpulkan media / file / link dari pesan room ini ──
    final media = <ChatMessage>[];
    final file = <ChatMessage>[];
    final link = <ChatMessage>[];
    for (final m in app.messagesFor(room).reversed) {
      if (m.isDeleted) continue;
      if (m.attachmentUrl != null) {
        (m.attachmentIsImage || _adalahVideo(m) ? media : file).add(m);
      }
      if (ekstrakLink(m.text).isNotEmpty) link.add(m);
    }
    final acara = app.acaraFor(room.id);
    final anggota = app.membersFor(room);
    final sekarang = DateTime.now();

    return Scaffold(
      appBar: AppBar(title: Text(pribadi ? 'Info chat' : 'Info room')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              // ── Kepala: identitas room ──
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
                child: Column(
                  children: [
                    Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [room.color, cs.primary],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(26),
                      ),
                      child: Icon(room.icon, color: Colors.white, size: 40),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      room.name,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (room.description.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        room.description,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (app.punyaKunci(room.id)) ...[
                          Icon(Icons.lock, size: 13, color: cs.primary),
                          const SizedBox(width: 4),
                        ],
                        Text(
                          pribadi
                              ? 'Chat pribadi • terenkripsi end-to-end'
                              : 'Grup ${room.category == 'matkul'
                                  ? 'mata kuliah'
                                  : room.category == 'organisasi'
                                      ? 'organisasi'
                                      : 'topik bebas'} • ${room.memberCount} anggota',
                          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              // ── Pengaturan chat ini ──
              Card(
                margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: Column(
                  children: [
                    SwitchListTile(
                      secondary: const Icon(Icons.push_pin_outlined),
                      title: const Text('Pin chat'),
                      subtitle: const Text('Selalu di atas daftar chat'),
                      value: app.dipin(room.id),
                      onChanged: (_) => app.togglePin(room.id),
                    ),
                    if (!pribadi)
                      ListTile(
                        leading: const Icon(Icons.vpn_key_outlined),
                        title: const Text('Kode undangan'),
                        subtitle: Text(
                          room.inviteCode.isEmpty ? '-' : room.inviteCode,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1,
                          ),
                        ),
                        trailing: const Icon(Icons.copy_rounded, size: 18),
                        onTap: room.inviteCode.isEmpty
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  ClipboardData(text: room.inviteCode),
                                );
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Kode undangan disalin')),
                                );
                              },
                      ),
                  ],
                ),
              ),

              // ── Acara / jadwal ──
              if (!pribadi) ...[
                _judul(context, 'Acara & jadwal', acara.length),
                if (acara.isEmpty)
                  _kosong('Belum ada acara. Admin bisa menambahkan jadwal '
                      'kuliah pengganti, Zoom, rapat, dan lainnya.')
                else
                  Card(
                    margin: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        for (final a in acara)
                          ListTile(
                            leading: Icon(
                              a.startsAt.isBefore(sekarang)
                                  ? Icons.check_circle_outline
                                  : Icons.event_available_outlined,
                              color: a.startsAt.isBefore(sekarang)
                                  ? cs.onSurfaceVariant
                                  : cs.primary,
                            ),
                            title: Text(
                              a.title,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                decoration: a.startsAt.isBefore(sekarang)
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                            ),
                            subtitle: Text(
                              [
                                formatTanggal(a.startsAt),
                                if (a.place.isNotEmpty) a.place,
                                if (a.description.isNotEmpty) a.description,
                              ].join('\n'),
                              style: const TextStyle(fontSize: 12.5, height: 1.35),
                            ),
                            isThreeLine:
                                a.description.isNotEmpty && a.place.isNotEmpty,
                            trailing: admin
                                ? IconButton(
                                    tooltip: 'Hapus acara',
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () => _hapusAcara(a),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  ),
                if (admin)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: FilledButton.tonalIcon(
                      onPressed: _tambahAcara,
                      icon: const Icon(Icons.add),
                      label: const Text('Tambah acara'),
                    ),
                  ),
                if (!admin && acara.isNotEmpty)
                  _kosong('Hanya admin room yang bisa menambah atau menghapus acara.'),
              ],

              // ── Media: foto & video ──
              _judul(context, 'Media', media.length),
              if (media.isEmpty)
                _kosong('Belum ada foto atau video di sini.')
              else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 4,
                      crossAxisSpacing: 4,
                    ),
                    itemCount: media.length,
                    itemBuilder: (context, i) {
                      final m = media[i];
                      final video = _adalahVideo(m);
                      return InkWell(
                        onTap: () => _bukaMedia(m),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.network(
                              m.attachmentUrl!,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Container(
                                color: cs.surfaceContainerHighest,
                                child: const Icon(Icons.broken_image_outlined),
                              ),
                            ),
                            if (video)
                              const Center(
                                child: CircleAvatar(
                                  radius: 18,
                                  backgroundColor: Colors.black54,
                                  child: Icon(
                                    Icons.play_arrow_rounded,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),

              // ── File ──
              _judul(context, 'File', file.length),
              if (file.isEmpty)
                _kosong('Belum ada dokumen atau file di sini.')
              else
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    children: [
                      for (final m in file)
                        ListTile(
                          leading: Icon(
                            _ikonFile(m),
                            color: cs.primary,
                          ),
                          title: Text(
                            m.attachmentName ?? 'file',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14),
                          ),
                          subtitle: Text(
                            '${m.senderName} • ${formatTanggal(m.createdAt)}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          onTap: () => _bukaMedia(m),
                        ),
                    ],
                  ),
                ),

              // ── Link ──
              _judul(context, 'Link', link.length),
              if (link.isEmpty)
                _kosong('Belum ada link yang dikirim di sini.')
              else
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    children: [
                      for (final m in link)
                        ListTile(
                          leading: const Icon(Icons.link),
                          title: Text(
                            ekstrakLink(m.text).first,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              color: cs.primary,
                              decoration: TextDecoration.underline,
                              decorationColor: cs.primary,
                            ),
                          ),
                          subtitle: Text(
                            m.text.trim(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          onTap: () => bukaLink(ekstrakLink(m.text).first),
                        ),
                    ],
                  ),
                ),

              // ── Anggota ──
              _judul(context, 'Anggota', anggota.length),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  children: [
                    if (anggota.isEmpty)
                      _kosong(_app.hasSession ? 'Memuat anggota…' : 'Belum ada anggota.'),
                    for (final m in anggota)
                      ListTile(
                        leading: AvatarProfil(name: m.name, url: m.avatarUrl, radius: 18),
                        title: Text(
                          m.name,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                        ),
                        subtitle: Text(
                          m.isAdmin
                              ? 'Admin${m.nim != null ? ' • NIM ${m.nim}' : ''}'
                              : (m.isGuest ? 'Guest' : 'NIM ${m.nim ?? '-'}'),
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        onTap: () => tampilkanProfilKartu(
                          context,
                          name: m.name,
                          realName: m.realName,
                          nim: m.nim,
                          isAdmin: m.isAdmin,
                          isGuest: m.isGuest,
                          avatarUrl: m.avatarUrl,
                          isMe: m.id == app.userId,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _adalahVideo(ChatMessage m) =>
      AttachmentInfo.detect(name: m.attachmentName, url: m.attachmentUrl).kind ==
      AttachmentKind.video;

  IconData _ikonFile(ChatMessage m) {
    switch (AttachmentInfo.detect(name: m.attachmentName, url: m.attachmentUrl).kind) {
      case AttachmentKind.audio:
        return Icons.graphic_eq_rounded;
      case AttachmentKind.sheet:
        return Icons.table_chart_outlined;
      case AttachmentKind.slide:
        return Icons.slideshow_rounded;
      case AttachmentKind.archive:
        return Icons.folder_zip_outlined;
      default:
        return Icons.description_outlined;
    }
  }

  // Buka seperti di chat: foto -> viewer, video -> pemutar, lainnya unduh.
  Future<void> _bukaMedia(ChatMessage m) async {
    final url = m.attachmentUrl;
    if (url == null) return;
    final nama = m.attachmentName ?? 'lampiran';
    if (_adalahVideo(m)) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => VideoPlayerScreen(url: url)),
      );
      return;
    }
    if (m.attachmentIsImage) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AttachmentViewerScreen(url: url, fileName: nama, isImage: true),
        ),
      );
      return;
    }
    final error = await AttachmentOpener.downloadAndOpen(url, nama);
    if (error != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
    }
  }

  // Admin: tambah acara. Pengingat notifikasi dijadwalkan otomatis.
  Future<void> _tambahAcara() async {
    final judul = TextEditingController();
    final ket = TextEditingController();
    final tempat = TextEditingController();
    var mulai = DateTime.now().add(const Duration(days: 1)).copyWith(
      hour: 19,
      minute: 0,
      second: 0,
      millisecond: 0,
      microsecond: 0,
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Tambah acara'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: judul,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Judul',
                    hintText: 'cth: Kuliah pengganti (Zoom)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: tempat,
                  decoration: const InputDecoration(
                    labelText: 'Tempat (opsional)',
                    hintText: 'cth: Zoom / Ruang 204',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ket,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Keterangan (opsional)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.calendar_month, size: 18),
                        label: Text(formatTanggal(mulai, tanpaJam: true)),
                        onPressed: () async {
                          final p = await showDatePicker(
                            context: ctx,
                            initialDate: mulai,
                            firstDate: DateTime.now(),
                            lastDate: DateTime.now().add(const Duration(days: 365)),
                          );
                          if (p != null) {
                            setDlg(() => mulai = DateTime(
                              p.year, p.month, p.day, mulai.hour, mulai.minute,
                            ));
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.schedule, size: 18),
                        label: Text(formatJam(mulai)),
                        onPressed: () async {
                          final j = await showTimePicker(context: ctx, initialTime: TimeOfDay.fromDateTime(mulai));
                          if (j != null) {
                            setDlg(() => mulai = DateTime(
                              mulai.year, mulai.month, mulai.day, j.hour, j.minute,
                            ));
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Tambah'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final title = judul.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Judul acara harus diisi')),
      );
      return;
    }
    if (!mulai.isAfter(DateTime.now())) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Waktu acara harus di masa depan')),
      );
      return;
    }
    final sukses = await _app.tambahAcara(
      widget.room,
      title: title,
      startsAt: mulai,
      description: ket.text.trim(),
      place: tempat.text.trim(),
      salah: (pesan) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(pesan)));
        }
      },
    );
    if (sukses && mounted) {
      // Beri tahu anggota lewat chat juga (terenkripsi seperti pesan lain).
      await _app.sendMessage(
        widget.room,
        '📌 Acara baru: $title\n${formatTanggal(mulai)}'
        '${tempat.text.trim().isEmpty ? '' : ' • ${tempat.text.trim()}'}',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Acara ditambahkan. Pengingat dijadwalkan H-1 jam.')),
      );
    }
  }

  Future<void> _hapusAcara(RoomAcara a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus acara?'),
        content: Text('"${a.title}" akan dihapus dari room ini.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final sukses = await _app.hapusAcara(widget.room, a);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(sukses ? 'Acara dihapus' : 'Gagal menghapus acara')),
    );
  }
}

const _hari = ['Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab', 'Min'];
const _bulan = [
  'Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun',
  'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des',
];

String formatJam(DateTime d) =>
    '${d.hour.toString().padLeft(2, '0')}.${d.minute.toString().padLeft(2, '0')}';

// "Jum, 12 Des 2026 • 19.00" (bahasa Indonesia, tanpa paket tambahan).
String formatTanggal(DateTime d, {bool tanpaJam = false}) {
  final h = _hari[d.weekday - 1];
  final b = _bulan[d.month - 1];
  final tgl = '$h, ${d.day} $b ${d.year}';
  return tanpaJam ? tgl : '$tgl • ${formatJam(d)}';
}
