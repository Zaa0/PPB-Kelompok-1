import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:provider/provider.dart';

import '../data/api_client.dart';
import '../theme/chat_theme.dart';
import '../models/app_data.dart';
import '../state/app_state.dart';
import '../services/attachment_opener.dart';
import '../services/voice_recorder.dart';
import '../utils/attachment_kind.dart';
import '../widgets/attachment_card.dart';
import '../widgets/voice_note.dart';
import '../widgets/profil_kartu.dart';
import '../widgets/teks_kaya.dart';
import 'room_info_screen.dart';
import 'attachment_preview_screen.dart';
import 'attachment_viewer_screen.dart';
import 'video_player_screen.dart';
import 'welcome_screen.dart';

class ChatRoomScreen extends StatefulWidget {
  final ChatRoom room;
  final bool embedded; // true saat ditampilkan di panel kanan (desktop/tablet)
  final VoidCallback? onRoomDeleted;
  final VoidCallback? onClose;

  const ChatRoomScreen({
    super.key,
    required this.room,
    this.embedded = false,
    this.onRoomDeleted,
    this.onClose,
  });

  @override
  State<ChatRoomScreen> createState() => _ChatRoomScreenState();
}

class _ChatRoomScreenState extends State<ChatRoomScreen> {
  final TextEditingController _msgCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  late final AppState _app = context.read<AppState>();
  int _lastMsgCount = 0;
  bool _pinnedBottom = true; // sedang di posisi chat paling bawah?
  bool _sending = false; // pesan sedang dikirim ke server?
  Uint8List? _attachmentBytes; // lampiran yang siap dikirim
  String? _attachmentName;
  // Voice note: rekam langsung dari tombol mikrofon di bar input.
  final VoiceRecorder _recorder = VoiceRecorder();
  bool _merekam = false;
  int _rekamDetik = 0;
  Timer? _rekamTimer;
  ChatMessage? _balas; // pesan yang sedang dibalas (quote di atas input)

  @override
  void initState() {
    super.initState();
    // Muat riwayat sebelum polling agar request awal tidak bertumpuk.
    unawaited(_prepareChat());
    _scrollCtrl.addListener(_onScroll);
  }

  Future<void> _prepareChat() async {
    await _app.loadMessages(widget.room);
    if (!mounted) return;
    _app.startPolling(widget.room);
    unawaited(_app.loadMembers(widget.room));
  }

  // Pantau posisi user: kalau lagi scroll ke atas, jangan paksa turun.
  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    _pinnedBottom = pos.maxScrollExtent - pos.pixels < 120;
  }

  void _scrollToBottom({bool animate = false}) {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (animate) {
      _scrollCtrl.animateTo(
        pos.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    } else {
      _scrollCtrl.jumpTo(pos.maxScrollExtent);
    }
  }

  @override
  void dispose() {
    _app.stopPolling();
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    _rekamTimer?.cancel();
    _recorder.buang();
    super.dispose();
  }

  Future<void> _sendMessage() async {
    final text = _msgCtrl.text.trim();
    if ((text.isEmpty && _attachmentBytes == null) || _sending) return;
    setState(() => _sending = true);
    // Input hanya dikosongkan kalau benar-benar terkirim; kalau gagal, teks &
    // lampiran tetap ada supaya tinggal tekan kirim sekali lagi.
    final dibalas = _balas;
    final sukses = await _app.sendMessage(
      widget.room,
      text,
      attachmentBytes: _attachmentBytes,
      attachmentName: _attachmentName,
      replyTo: dibalas?.isDeleted == true ? null : dibalas,
    );
    if (!mounted) return;
    if (sukses) _msgCtrl.clear();
    setState(() {
      _sending = false;
      if (sukses) {
        _attachmentBytes = null;
        _attachmentName = null;
        _balas = null;
      }
    });
    if (!sukses) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pesan gagal terkirim, coba lagi')),
      );
    }
  }

  // Lampiran selalu lewat layar preview dulu (ala WhatsApp): file tampil
  // (gambar/video langsung, dokumen kartu), user menulis pesan, lalu Kirim.
  Future<void> _pilihLampiran() async {
    final files = await FilePicker.pickFiles();
    if (files.isEmpty) return;
    final f = files.first;
    final ukuran = await f.length();
    if (ukuran != null && ukuran > 10 * 1024 * 1024) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Ukuran lampiran maksimal 10 MB')),
      );
      return;
    }
    final bytes = await f.readAsBytes();
    if (!mounted) return;

    final caption = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => AttachmentPreviewScreen(bytes: bytes, fileName: f.name),
      ),
    );
    if (caption == null || !mounted) return; // batal di layar preview

    setState(() => _sending = true);
    final sukses = await _app.sendMessage(
      widget.room,
      caption.trim(),
      attachmentBytes: bytes,
      attachmentName: f.name,
    );
    if (mounted) {
      setState(() => _sending = false);
      if (!sukses) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pesan gagal terkirim, coba lagi')),
        );
      }
    }
  }

  // ── Voice note ──

  Future<void> _mulaiRekam() async {
    final ok = await _recorder.mulai();
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Izin mikrofon ditolak atau tidak tersedia')),
      );
      return;
    }
    setState(() {
      _merekam = true;
      _rekamDetik = 0;
    });
    _rekamTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _rekamDetik++);
    });
  }

  Future<void> _selesaiRekam() async {
    _rekamTimer?.cancel();
    setState(() => _merekam = false);
    final hasil = await _recorder.selesai();
    if (!mounted) return;
    if (hasil == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Voice note gagal direkam')),
      );
      return;
    }
    final (bytes, detik) = hasil;
    final nama =
        'vn-${DateTime.now().millisecondsSinceEpoch}-$detik-detik.m4a';
    setState(() => _sending = true);
    final sukses = await _app.sendMessage(
      widget.room,
      '',
      attachmentBytes: bytes,
      attachmentName: nama,
    );
    if (mounted) {
      setState(() => _sending = false);
      if (!sukses) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Pesan gagal terkirim, coba lagi')),
        );
      }
    }
  }

  Future<void> _batalRekam() async {
    _rekamTimer?.cancel();
    setState(() => _merekam = false);
    await _recorder.batal();
  }

  // Guest diarahkan ke layar login, bukan sekadar kembali.
  void _goToLogin() {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final messages = app.messagesFor(widget.room);

    // Auto-scroll ala WA: saat chat dibuka langsung ke pesan terbaru;
    // pesan baru turun mengikuti kalau kita sedang di posisi paling bawah
    // (atau pesannya dari kita sendiri); kalau lagi baca chat di atas, tetap.
    if (messages.length != _lastMsgCount) {
      final firstLoad = _lastMsgCount == 0;
      final pesanDariSaya =
          messages.isNotEmpty && messages.last.isSentBy(app.userId);
      final adaPesanBaru =
          messages.length > _lastMsgCount && _lastMsgCount > 0;
      _lastMsgCount = messages.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (firstLoad || pesanDariSaya || (adaPesanBaru && _pinnedBottom)) {
          _scrollToBottom(animate: pesanDariSaya || adaPesanBaru);
        }
      });
    }

    final body = _buildBody(app);
    if (widget.embedded) {
      return Column(
        children: [
          _buildAppBar(app),
          Expanded(child: body),
        ],
      );
    }
    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(65),
        child: _buildAppBar(app),
      ),
      body: body,
    );
  }

  Widget _buildAppBar(AppState app) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF1E3A8A), Color(0xFF1D4ED8)],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              if (!widget.embedded)
                IconButton(
                  tooltip: 'Kembali',
                  icon: const Icon(
                    Icons.arrow_back_ios,
                    color: Colors.white,
                    size: 20,
                  ),
                  onPressed: () => Navigator.pop(context),
                ),
              Expanded(
                child: InkWell(
                  // Tekan judul = buka info room (anggota, media, acara).
                  onTap: _bukaInfo,
                  borderRadius: BorderRadius.circular(12),
                  child: Row(
                  children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: widget.room.color.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(widget.room.icon, color: Colors.white, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // Chat pribadi: judulnya nama lawan bicara.
                    Text(
                      widget.room.name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    // Gembok kecil = chat terenkripsi end-to-end dan kuncinya
                    // sudah ada di perangkat ini.
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (app.punyaKunci(widget.room.id)) ...[
                          const Icon(
                            Icons.lock,
                            size: 11,
                            color: Color(0xFF38BDF8),
                          ),
                          const SizedBox(width: 4),
                        ],
                        Flexible(
                          child: Text(
                            widget.room.isPribadi
                                ? 'Chat pribadi • terenkripsi end-to-end'
                                : '${widget.room.memberCount} anggota • ${widget.room.category == 'matkul'
                                    ? 'Mata Kuliah'
                                    : widget.room.category == 'organisasi'
                                    ? 'Organisasi'
                                    : 'Topik Bebas'}',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.7),
                              fontSize: 11,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
                  ],
                ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Menu room',
                icon: const Icon(Icons.more_vert, color: Colors.white),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                onSelected: (val) {
                  if (val == 'Info') {
                    _bukaInfo();
                  } else if (val == 'Anggota') {
                    _memberSheet();
                  } else if (val == 'Keluar') {
                    if (widget.embedded) {
                      widget.onClose?.call();
                    } else {
                      Navigator.pop(context);
                    }
                  } else if (val == 'HapusRoom') {
                    _confirmHapusRoom();
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Fitur "$val" belum tersedia'),
                        behavior: SnackBarBehavior.floating,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    );
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'Info',
                    child: Text('Info room'),
                  ),
                  const PopupMenuItem(
                    value: 'Anggota',
                    child: Text('Lihat Anggota'),
                  ),

                  const PopupMenuItem(
                    value: 'Keluar',
                    child: Text(
                      'Keluar dari Room',
                      style: TextStyle(color: Colors.red),
                    ),
                  ),
                  if (app.isAdmin(widget.room))
                    const PopupMenuItem(
                      value: 'HapusRoom',
                      child: Text(
                        'Hapus Room',
                        style: TextStyle(color: Colors.red),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(AppState app) {
    final messages = app.messagesFor(widget.room);
    return Column(
      children: [
        // Guest banner
        if (app.isGuest)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: Colors.orange.shade50,
            child: Row(
              children: [
                Icon(
                  Icons.info_outline,
                  color: Colors.orange.shade700,
                  size: 16,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.room.allowGuest
                        ? 'Kamu sedang mode Guest. Kamu tetap bisa mengirim pesan di room ini.'
                        : 'Kamu sedang mode Guest. Login untuk mengirim pesan.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.orange.shade700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _goToLogin,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: Size.zero,
                  ),
                  child: Text(
                    'Login',
                    style: TextStyle(
                      color: Colors.orange.shade800,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
        // Pengumuman yang di-pin admin: selalu terlihat di atas chat.
        if (_roomIni(app).pinned case final pin?)
          _PinBanner(pin: pin, onTap: _bukaInfo),
        // Messages
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: ListView.builder(
                controller: _scrollCtrl,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                itemCount: messages.length,
                itemBuilder: (context, i) {
                  final msg = messages[i];
                  final showDate = i == 0;
                  // Gabung bubble berurutan dari pengirim yang sama:
                  // nama+avatar hanya di awal grup, jam+centang di akhir grup.
                  final prev = i > 0 ? messages[i - 1] : null;
                  final next =
                      i + 1 < messages.length ? messages[i + 1] : null;
                  bool jedaTengah(ChatMessage? a, ChatMessage? b) =>
                      a == null ||
                      b == null ||
                      a.senderId != b.senderId ||
                      b.createdAt.difference(a.createdAt).inMinutes >= 5;
                  final mulaiGrup = jedaTengah(prev, msg);
                  final akhirGrup = jedaTengah(msg, next);
                  return Column(
                    children: [
                      if (showDate) const _DateDivider(date: 'Hari ini'),
                      _MessageBubble(
                        message: msg,
                        isMe: msg.isSentBy(app.userId),
                        showHeader: mulaiGrup,
                        showTime: akhirGrup,
                        // Tekan lama = menu pesan (balas, salin, edit, pin,
                        // hapus). Tekan nama/foto = kartu profil pengirim.
                        onLongPress: () => _menuPesan(msg, app),
                        onProfil: () => _bukaProfilAnggota(msg, app),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        // Input
        if (app.canPostIn(widget.room) && app.menungguKunci(widget.room.id))
          _buildTungguKunciBar()
        else if (app.canPostIn(widget.room))
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_balas != null)
                BarBalas(
                  reply: _balas!.kutipan,
                  onBatal: () => setState(() => _balas = null),
                  border: Theme.of(context).brightness == Brightness.dark
                      ? UniTalkChatTheme.darkBorder
                      : UniTalkChatTheme.lightBorder,
                ),
              _buildInputBar(),
            ],
          )
        else
          _buildGuestBar(),
      ],
    );
  }

  // Room terbaru menurut state (pin pengumuman bisa berubah saat chat terbuka).
  ChatRoom _roomIni(AppState app) => app.rooms.firstWhere(
        (r) => r.id == widget.room.id,
        orElse: () => widget.room,
      );

  void _bukaInfo() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RoomInfoScreen(room: _roomIni(context.read<AppState>())),
      ),
    );
  }

  void _bukaProfilAnggota(ChatMessage msg, AppState app) {
    RoomMember? m;
    for (final x in app.membersFor(widget.room)) {
      if (x.id == msg.senderId) m = x;
    }
    tampilkanProfilKartu(
      context,
      name: m?.name ?? msg.senderName,
      realName: m?.realName ?? '',
      nim: m?.nim,
      isAdmin: m?.isAdmin ?? false,
      isGuest: m?.isGuest ?? false,
      avatarUrl: m?.avatarUrl ?? msg.senderAvatar,
      isMe: msg.isSentBy(app.userId),
    );
  }

  // Tekan lama pada pesan: balas, salin, edit, pin, hapus.
  void _menuPesan(ChatMessage msg, AppState app) {
    final milikSaya = msg.isSentBy(app.userId);
    final admin = app.isAdmin(widget.room);
    final bisaKirim = app.canPostIn(widget.room) && !app.menungguKunci(widget.room.id);
    final sudahPin = _roomIni(app).pinned?.id == msg.id;
    final merah = Theme.of(context).colorScheme.error;

    Widget item(IconData ikon, String label, VoidCallback aksi, {bool bahaya = false}) =>
        ListTile(
          leading: Icon(ikon, color: bahaya ? merah : null),
          title: Text(label, style: TextStyle(color: bahaya ? merah : null)),
          onTap: () {
            Navigator.pop(context);
            aksi();
          },
        );

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                child: Text(
                  msg.isDeleted ? 'Pesan dihapus' : msg.text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontStyle: FontStyle.italic,
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (bisaKirim && !msg.isDeleted)
                item(Icons.reply_rounded, 'Balas', () {
                  setState(() => _balas = msg);
                }),
              if (!msg.isDeleted && msg.text.trim().isNotEmpty)
                item(Icons.copy_rounded, 'Salin teks', () {
                  Clipboard.setData(ClipboardData(text: msg.text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Teks disalin')),
                  );
                }),
              if (milikSaya && !msg.isDeleted && !msg.pending)
                item(Icons.edit_outlined, 'Edit pesan', () => _editPesan(msg)),
              if (admin && !msg.isDeleted)
                item(
                  sudahPin ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                  sudahPin ? 'Lepas pin pengumuman' : 'Pin sebagai pengumuman',
                  () async {
                    final ok = await app.pinPesan(widget.room, msg);
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(ok ? (sudahPin ? 'Pin dilepas' : 'Pesan dipin') : 'Gagal, coba lagi')),
                    );
                  },
                ),
              if (milikSaya || admin)
                item(Icons.delete_outline_rounded, 'Hapus untuk semua orang', () => _confirmHapus(msg), bahaya: true),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  void _editPesan(ChatMessage msg) {
    final ctrl = TextEditingController(text: msg.text);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit pesan'),
        content: TextField(
          controller: ctrl,
          maxLines: null,
          autofocus: true,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'Tulis ulang pesannya',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () async {
              final baru = ctrl.text.trim();
              Navigator.pop(ctx);
              if (baru.isEmpty || baru == msg.text) return;
              final ok = await _app.editMessage(widget.room, msg, baru);
              if (!mounted) return;
              if (!ok) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Gagal mengedit pesan, coba lagi')),
                );
              }
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
  }

  // ── Hapus pesan (pengirim / admin) ──
  void _confirmHapus(ChatMessage msg) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus pesan?'),
        content: Text('"${msg.text}" akan dihapus untuk semua anggota.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              await _app.deleteMessage(widget.room, msg);
            },
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
  }

  // ── Admin: lihat + keluarkan anggota ──
  void _memberSheet() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        final app = ctx.watch<AppState>();
        final members = app.membersFor(widget.room);
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Anggota (${widget.room.memberCount})',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Menampilkan ${members.length} anggota',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final m in members)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: AvatarProfil(name: m.name, url: m.avatarUrl, radius: 18),
                      title: Text(m.name),
                      // Tekan anggota = kartu profil singkat.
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
                      subtitle: m.isAdmin
                          ? const Text('Admin')
                          : (m.isGuest ? const Text('Guest') : null),
                      trailing: (app.isAdmin(widget.room) && m.id != app.userId)
                          ? TextButton(
                              onPressed: () async {
                                final ok = await app.kickMember(widget.room, m);
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      ok
                                          ? '${m.name} dikeluarkan'
                                          : 'Gagal mengeluarkan ${m.name}',
                                    ),
                                  ),
                                );
                              },
                              child: const Text(
                                'Keluarkan',
                                style: TextStyle(color: Colors.red),
                              ),
                            )
                          : null,
                    ),
                  if (!app.isAdmin(widget.room))
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        'Hanya admin room yang bisa mengeluarkan anggota.',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Admin: hapus room ──
  void _confirmHapusRoom() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus room?'),
        content: Text('"${widget.room.name}" akan dihapus untuk semua anggota.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await _app.deleteRoom(widget.room);
              } on ApiException catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(e.message)),
                );
                return;
              }
              if (!mounted) return;
              if (widget.embedded) {
                widget.onRoomDeleted?.call();
              } else {
                Navigator.pop(context, true); // true = home ikut hapus
              }
            },
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
  }

  Widget _buildInputBar() {
    final border = Theme.of(context).brightness == Brightness.dark
        ? UniTalkChatTheme.darkBorder
        : UniTalkChatTheme.lightBorder;
    // Sedang merekam voice note: bar input diganti bar rekam ala WA.
    if (_merekam) return _buildRekamBar(border);
    return Container(
      // Hanya garis pemisah tipis di atas - field-nya yang diberi kotak
      // sendiri supaya tidak ada kotak dobel/tumpang tindih.
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Lampirkan foto atau dokumen (maks 10 MB)',
                  icon: Icon(
                    Icons.attach_file_outlined,
                    color: _attachmentBytes != null
                        ? Theme.of(context).colorScheme.primary
                        : const Color(0xFF64748B),
                  ),
                  onPressed: _pilihLampiran,
                ),
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? UniTalkChatTheme.darkInputBg
                          : Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: border),
                    ),
                    child: TextField(
                      controller: _msgCtrl,
                      maxLines: null,
                      keyboardType: TextInputType.multiline,
                      textCapitalization: TextCapitalization.sentences,
                      onChanged: (v) {
                        // Di desktop/web: Enter mengirim, Shift+Enter baris baru.
                        if (v.endsWith('\n') &&
                            !HardwareKeyboard.instance.isShiftPressed) {
                          final bersih = v.substring(0, v.length - 1);
                          _msgCtrl.value = TextEditingValue(
                            text: bersih,
                            selection: TextSelection.collapsed(
                              offset: bersih.length,
                            ),
                          );
                          _sendMessage();
                        }
                      },
                      decoration: InputDecoration(
                        hintText: 'Tulis pesan...',
                        hintStyle: TextStyle(
                          fontSize: 14,
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurfaceVariant,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                      ),
                      onSubmitted: (_) => _sendMessage(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Tombol kirim dinamis ala chat modern: kosong = ikon suara,
                // ada teks = paper plane; saat mengirim tampil spinner.
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _msgCtrl,
                  builder: (context, value, _) {
                    final adaTeks = value.text.trim().isNotEmpty || _sending;
                    // Kosong: tombol jadi mikrofon (rekam voice note) -
                    // hanya di HP; di desktop/web tetap tombol kirim.
                    final bisaRekam = !kIsWeb &&
                        (defaultTargetPlatform == TargetPlatform.android ||
                            defaultTargetPlatform == TargetPlatform.iOS);
                    return Tooltip(
                      message: adaTeks ? 'Kirim pesan' : 'Rekam voice note',
                      child: GestureDetector(
                        onTap: adaTeks || !bisaRekam
                            ? _sendMessage
                            : _mulaiRekam,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            gradient: adaTeks
                                ? const LinearGradient(
                                    colors: [
                                      Color(0xFF1E3A8A),
                                      Color(0xFF3B82F6),
                                    ],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  )
                                : null,
                            color: adaTeks ? null : Colors.grey.shade300,
                            shape: BoxShape.circle,
                          ),
                          child: _sending
                              ? const Padding(
                                  padding: EdgeInsets.all(11),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 180),
                                  transitionBuilder: (child, anim) =>
                                      ScaleTransition(scale: anim, child: child),
                                  child: Icon(
                                    adaTeks
                                        ? Icons.send_rounded
                                        : Icons.keyboard_voice_rounded,
                                    key: ValueKey(adaTeks),
                                    color: adaTeks
                                        ? Colors.white
                                        : Colors.grey.shade500,
                                    size: 20,
                                  ),
                                ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Bar rekam voice note: timer merah + batal + kirim.
  Widget _buildRekamBar(Color border) {
    final durasi =
        '${(_rekamDetik ~/ 60).toString().padLeft(1, '0')}:${(_rekamDetik % 60).toString().padLeft(2, '0')}';
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Batal',
                  icon: const Icon(Icons.close, color: Color(0xFFEF4444)),
                  onPressed: _batalRekam,
                ),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    height: 44,
                    decoration: BoxDecoration(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? UniTalkChatTheme.darkInputBg
                          : Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: border),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.mic,
                            color: Colors.red.withValues(
                                alpha: 0.6 + 0.4 * (_rekamDetik % 2)),
                            size: 20),
                        const SizedBox(width: 10),
                        Text(
                          'Merekam... $durasi',
                          style: TextStyle(
                            fontSize: 13.5,
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: _selesaiRekam,
                  child: Tooltip(
                    message: 'Kirim voice note',
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          colors: [Color(0xFF1E3A8A), Color(0xFF3B82F6)],
                        ),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.send_rounded,
                          color: Colors.white, size: 20),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Chat sudah terenkripsi tapi kunci room belum sampai ke perangkat ini
  // (baru gabung): tunggu anggota yang sudah ada mengirimkan kuncinya.
  Widget _buildTungguKunciBar() {
    final gelap = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      decoration: BoxDecoration(
        color: gelap ? UniTalkChatTheme.darkSidebar : UniTalkChatTheme.lightSidebar,
        border: Border(
          top: BorderSide(
            color: gelap ? UniTalkChatTheme.darkBorder : UniTalkChatTheme.lightBorder,
          ),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Menunggu kunci enkripsi dari anggota room… Chat terenkripsi '
              'end-to-end bisa dibuka setelah kuncinya diterima.',
              style: TextStyle(
                fontSize: 12.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGuestBar() {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.shade200),
                  ),
                  child: Text(
                    'Login untuk mengirim pesan...',
                    style: TextStyle(
                      fontSize: 14,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                ElevatedButton(
                  onPressed: _goToLogin,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1E3A8A),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    elevation: 0,
                  ),
                  child: const Text('Login'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Pengumuman yang di-pin admin: strip kecil di atas daftar pesan.
class _PinBanner extends StatelessWidget {
  final ChatMessage pin;
  final VoidCallback onTap;

  const _PinBanner({required this.pin, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final gelap = Theme.of(context).brightness == Brightness.dark;
    final latar = gelap ? const Color(0xFF16233B) : const Color(0xFFEFF6FF);
    return Material(
      color: latar,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
          child: Row(
            children: [
              Icon(
                Icons.push_pin_rounded,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${pin.senderName}: ${pin.text}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: 18,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DateDivider extends StatelessWidget {
  final String date;
  const _DateDivider({required this.date});

  @override
  Widget build(BuildContext context) {
    final gelap = Theme.of(context).brightness == Brightness.dark;
    final bg = gelap
        ? UniTalkChatTheme.darkInputBg
        : UniTalkChatTheme.lightBubbleOther;
    final warnaTeks = gelap
        ? UniTalkChatTheme.darkTextSecondary
        : UniTalkChatTheme.lightTextSecondary;
    final garis = gelap
        ? UniTalkChatTheme.darkBorder
        : UniTalkChatTheme.lightBorder;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        children: [
          Expanded(child: Divider(color: garis)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: garis),
              ),
              child: Text(
                date,
                style: TextStyle(fontSize: 11, color: warnaTeks),
              ),
            ),
          ),
          Expanded(
            child: Divider(
              color: Theme.of(
                context,
              ).colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final bool isMe;
  final bool showHeader; // tampil avatar + nama (awal grup)
  final bool showTime; // tampil jam + centang (akhir grup)
  final VoidCallback? onLongPress; // menu pesan
  final VoidCallback? onProfil; // tekan nama/foto pengirim
  const _MessageBubble({
    required this.message,
    required this.isMe,
    this.showHeader = true,
    this.showTime = true,
    this.onLongPress,
    this.onProfil,
  });

  // Kutipan pesan yang dibalas (tidak ditampilkan untuk pesan terhapus).
  ChatReply? get _kutip => message.isDeleted ? null : message.replyTo;

  // Blok quote di atas isi bubble: nama pengirim asli + isi singkat.
  Widget _kutipanBalasan(BuildContext context, bool isMe) {
    final aksen = Theme.of(context).brightness == Brightness.dark
        ? UniTalkChatTheme.darkSenderName
        : UniTalkChatTheme.lightSenderName;
    final warnaNama = isMe ? Colors.white : aksen;
    final warnaIsi = isMe
        ? Colors.white.withValues(alpha: 0.8)
        : (Theme.of(context).brightness == Brightness.dark
            ? UniTalkChatTheme.darkTextSecondary
            : UniTalkChatTheme.lightTextSecondary);
    final balas = _kutip!;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: isMe ? 0.12 : 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: warnaNama, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            balas.senderName,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.bold,
              color: warnaNama,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            balas.ringkas,
            style: TextStyle(fontSize: 12, color: warnaIsi, fontStyle: balas.isDeleted ? FontStyle.italic : null),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  // Lampiran dibuka seperti WA: gambar -> viewer layar penuh (bisa zoom
  // + unduh), dokumen -> langsung diunduh lalu dibuka aplikasi bawaan.
  void _bukaLampiran(BuildContext context) {
    final url = message.attachmentUrl;
    if (url == null) return;
    if (message.attachmentIsImage) {
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => AttachmentViewerScreen(
          url: url,
          fileName: message.attachmentName ?? 'foto',
          isImage: true,
        ),
      ));
    } else {
      AttachmentOpener.downloadAndOpen(url, message.attachmentName ?? 'lampiran')
          .then((error) {
        if (error != null && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(error)),
          );
        }
      });
    }
  }

  // Kartu lampiran yang filenya belum tersinkron dari server (misal
  // dikirim saat offline) - tetap tampil informatif, bukan bubble kosong.
  Widget _kartuLampiranLokal(
    AttachmentInfo info,
    Color bg,
    Color teksUtama,
    Color teksSekunder,
    ChatMessage message,
  ) {
    return AttachmentDocCard(
      name: message.attachmentName ??
          (info.kind == AttachmentKind.audio
              ? 'Voice note'
              : 'Lampiran (menunggu sinkron)'),
      info: info,
      sizeBytes: message.attachmentSize,
      background: bg,
      textPrimary: teksUtama,
      textSecondary: teksSekunder,
    );
  }

  // Render lampiran sesuai jenis file (dideteksi dari nama/ekstensi,
  // atau dari URL bila nama tidak berekstensi).
  Widget _lampiranBubble(BuildContext context, ChatMessage message, bool isMe) {
    final url = message.attachmentUrl;
    final info = AttachmentInfo.detect(
      name: message.attachmentName,
      url: url,
    );
    final gelap = Theme.of(context).brightness == Brightness.dark;
    final bg = isMe
        ? Colors.white.withValues(alpha: 0.15)
        : (gelap ? const Color(0xFF16233B) : const Color(0xFFE2E8F0));
    final teksUtama = isMe
        ? Colors.white
        : (gelap
            ? UniTalkChatTheme.darkTextPrimary
            : UniTalkChatTheme.lightTextPrimary);
    final teksSekunder = isMe
        ? Colors.white.withValues(alpha: 0.75)
        : (gelap
            ? UniTalkChatTheme.darkTextSecondary
            : UniTalkChatTheme.lightTextSecondary);
    final aksen = isMe
        ? Colors.white
        : (gelap
            ? UniTalkChatTheme.darkSenderName
            : UniTalkChatTheme.lightSenderName);

    switch (info.kind) {
      case AttachmentKind.image:
        return InkWell(
          onTap: () => _bukaLampiran(context),
          borderRadius: BorderRadius.circular(14),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.network(
              message.attachmentUrl!,
              width: 240,
              fit: BoxFit.cover,
              loadingBuilder: (context, child, progress) => progress == null
                  ? child
                  : Container(
                      width: 240,
                      height: 160,
                      color: bg,
                      child: const Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
              errorBuilder: (_, _, _) => Container(
                width: 240,
                padding: const EdgeInsets.all(14),
                color: bg,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.broken_image_outlined, size: 18),
                    SizedBox(width: 8),
                    Text('Lampiran gagal dimuat',
                        style: TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ),
          ),
        );
      case AttachmentKind.video:
        if (url == null) return _kartuLampiranLokal(info, bg, teksUtama, teksSekunder, message);
        return InkWell(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => VideoPlayerScreen(url: url),
          )),
          child: AttachmentVideoCard(
            url: url,
            name: message.attachmentName ?? 'video',
            sizeBytes: message.attachmentSize,
            background: bg,
            textPrimary: teksUtama,
            textSecondary: teksSekunder,
          ),
        );
      case AttachmentKind.audio:
        // Voice note tanpa URL (pesan offline lama): tampil kartu, bukan
        // bubble kosong; dengan URL langsung pemutar di dalam bubble.
        if (url == null) {
          return _kartuLampiranLokal(info, bg, teksUtama, teksSekunder, message);
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: VoiceNotePlayer(
            url: url,
            color: aksen,
            waveformColor: teksSekunder.withValues(alpha: 0.5),
          ),
        );
      default:
        if (url == null) {
          return _kartuLampiranLokal(info, bg, teksUtama, teksSekunder, message);
        }
        return InkWell(
          onTap: () => _bukaLampiran(context),
          borderRadius: BorderRadius.circular(10),
          child: AttachmentDocCard(
            name: message.attachmentName ?? 'lampiran',
            info: info,
            sizeBytes: message.attachmentSize,
            background: bg,
            textPrimary: teksUtama,
            textSecondary: teksSekunder,
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: showTime ? 8 : 2,
        left: isMe ? 48 : 0,
        right: isMe ? 0 : 48,
      ),
      child: Row(
        mainAxisAlignment: isMe
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isMe) ...[
            // Slot avatar tetap ada biar bubble lanjutan tetap sejajar.
            if (showHeader)
              Padding(
                padding: const EdgeInsets.only(right: 8, bottom: 2),
                child: GestureDetector(
                  onTap: onProfil,
                  child: AvatarProfil(
                    name: message.senderName,
                    url: message.senderAvatar,
                    radius: 16,
                    warna: colorForSender(message.senderName),
                  ),
                ),
              )
            else
              const SizedBox(width: 40),
          ],
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                crossAxisAlignment: isMe
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                children: [
                  // Foto tampil menonjol di atas bubble (ala WhatsApp);
                  // lampiran lain (video/dokumen/VN) ikut di DALAM bubble.
                  if (message.attachmentUrl != null &&
                      message.attachmentIsImage &&
                      !message.isDeleted) ...[
                    _lampiranBubble(context, message, isMe),
                    const SizedBox(height: 4),
                  ],
                  if (!isMe && showHeader)
                    GestureDetector(
                      onTap: onProfil,
                      child: Padding(
                      padding: const EdgeInsets.only(bottom: 3, left: 4),
                      child: Text(
                        message.senderName,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Theme.of(context).brightness == Brightness.dark
                              ? UniTalkChatTheme.darkSenderName
                              : UniTalkChatTheme.lightSenderName,
                        ),
                      ),
                    ),
                    ),
                  // Bubble utama: lampiran (bukan foto) dan/atau teks.
                  // Kalau keduanya kosong, bubble tidak digambar sama sekali
                  // (tidak ada lagi bubble kosong).
                  if (message.isDeleted ||
                      message.text.trim().isNotEmpty ||
                      (message.attachmentUrl != null &&
                          !message.attachmentIsImage))
                    GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onLongPress: onLongPress,
                      child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: isMe
                            ? (Theme.of(context).brightness ==
                                    Brightness.dark
                                ? UniTalkChatTheme.darkBubbleMe
                                : UniTalkChatTheme.lightBubbleMe)
                            : (Theme.of(context).brightness == Brightness.dark
                                ? UniTalkChatTheme.darkBubbleOther
                                : UniTalkChatTheme.lightBubbleOther),
                        borderRadius: BorderRadius.only(
                          topLeft: const Radius.circular(16),
                          topRight: const Radius.circular(16),
                          bottomLeft: isMe
                              ? const Radius.circular(16)
                              : const Radius.circular(4),
                          bottomRight: isMe
                              ? const Radius.circular(4)
                              : const Radius.circular(16),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                      // Ada kutipan balasan: lebar bubble mengikuti isi
                      // supaya blok kutipannya pas dengan lebar bubble.
                      child: Builder(
                        builder: (ctx) {
                          final isi = Column(
                            crossAxisAlignment: _kutip == null
                                ? CrossAxisAlignment.start
                                : CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_kutip != null) _kutipanBalasan(ctx, isMe),
                              if (message.isDeleted)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.block,
                                      size: 14,
                                      color: isMe
                                          ? Colors.white70
                                          : UniTalkChatTheme.lightTextSecondary,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Pesan dihapus',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontStyle: FontStyle.italic,
                                        color: isMe
                                            ? Colors.white70
                                            : UniTalkChatTheme.lightTextSecondary,
                                      ),
                                    ),
                                  ],
                                )
                              else ...[
                                if (message.attachmentUrl != null &&
                                    !message.attachmentIsImage) ...[
                                  _lampiranBubble(context, message, isMe),
                                ],
                                if (message.text.trim().isNotEmpty) ...[
                                  if (message.attachmentUrl != null &&
                                      !message.attachmentIsImage)
                                    const SizedBox(height: 6),
                                  TeksKaya(
                                    text: message.text,
                                    warnaLink: isMe
                                        ? Colors.white
                                        : Theme.of(context).colorScheme.primary,
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: isMe
                                          ? Colors.white
                                          : (Theme.of(context).brightness ==
                                                  Brightness.dark
                                              ? UniTalkChatTheme.darkTextPrimary
                                              : UniTalkChatTheme.lightTextPrimary),
                                      height: 1.4,
                                    ),
                                  ),
                                ],
                              ],
                            ],
                          );
                          return _kutip == null ? isi : IntrinsicWidth(child: isi);
                        },
                      ),
                    ),
                    ),
                  if (showTime) ...[
                          if (message.edited)
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: Text(
                                'diedit',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Theme.of(context).brightness ==
                                          Brightness.dark
                                      ? UniTalkChatTheme.darkTextSecondary
                                      : UniTalkChatTheme.lightTextSecondary,
                                ),
                              ),
                            ),
                    const SizedBox(height: 3),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            message.timeLabel,
                            style: TextStyle(
                              fontSize: 10,
                              color: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? UniTalkChatTheme.darkTextSecondary
                                  : UniTalkChatTheme.lightTextSecondary,
                            ),
                          ),
                          // Centang terkirim: satu = masih lokal, dua = sudah di server.
                          if (isMe) ...[
                            const SizedBox(width: 3),
                            Icon(
                              message.pending ? Icons.done : Icons.done_all,
                              size: 12,
                              color: message.pending
                                  ? Colors.grey.shade400
                                  : const Color(0xFF3B82F6),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (isMe) const SizedBox(width: 4),
        ],
      ),
    );
  }
}
