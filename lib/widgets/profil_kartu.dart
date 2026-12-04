import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/app_data.dart';
import '../state/app_state.dart';
import '../screens/chat_room_screen.dart';

// Foto profil bulat; kalau belum pasang foto, tampil huruf awal namanya.
class AvatarProfil extends StatelessWidget {
  final String? url;
  final String name;
  final Color warna;
  final double radius;

  const AvatarProfil({
    super.key,
    required this.name,
    this.url,
    this.warna = const Color(0xFF3B82F6),
    this.radius = 20,
  });

  @override
  Widget build(BuildContext context) {
    final awalan = name.isNotEmpty ? name[0].toUpperCase() : '?';
    final foto = (url == null || url!.isEmpty)
        ? null
        : CircleAvatar(
            radius: radius,
            backgroundImage: NetworkImage(url!),
            backgroundColor: warna.withValues(alpha: 0.15),
          );
    return foto ??
        CircleAvatar(
          radius: radius,
          backgroundColor: warna.withValues(alpha: 0.15),
          child: Text(
            awalan,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: warna,
              fontSize: radius * 0.8,
            ),
          ),
        );
  }
}

// Kartu profil singkat (ala WhatsApp): nama, alias, NIM, peran, dan tombol
// chat pribadi. Ditampilkan sebagai bottom sheet.
Future<void> tampilkanProfilKartu(
  BuildContext context, {
  required String name,
  String realName = '',
  String? nim,
  bool isAdmin = false,
  bool isGuest = false,
  String? avatarUrl,
  bool isMe = false,
}) {
  final app = context.read<AppState>();
  return showModalBottomSheet(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AvatarProfil(
                name: name,
                url: avatarUrl,
                radius: 44,
                warna: colorForSender(name),
              ),
              const SizedBox(height: 10),
              Text(
                realName.isNotEmpty ? realName : name,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
              ),
              if (realName.isNotEmpty && realName != name)
                Text('@$name', style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (nim != null && nim.isNotEmpty) ...[
                    const Icon(Icons.badge_outlined, size: 15),
                    const SizedBox(width: 4),
                    Text('NIM $nim', style: const TextStyle(fontSize: 13)),
                    const SizedBox(width: 12),
                  ],
                  if (isAdmin)
                    const Chip(
                      label: Text('Admin', style: TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                      backgroundColor: Color(0xFF1E3A8A),
                      side: BorderSide.none,
                    )
                  else if (isGuest)
                    const Chip(
                      label: Text('Guest', style: TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                      backgroundColor: Color(0xFFF59E0B),
                      side: BorderSide.none,
                    ),
                ],
              ),
              const SizedBox(height: 14),
              if (isMe)
                const Text(
                  'Ini profil kamu.',
                  style: TextStyle(fontSize: 13, color: Colors.grey),
                )
              else if (nim == null || nim.isEmpty || isGuest)
                const Text(
                  'Chat pribadi hanya untuk akun mahasiswa.',
                  style: TextStyle(fontSize: 13, color: Colors.grey),
                )
              else ...[
                const Divider(height: 1),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(Icons.chat_bubble_outline_rounded),
                  title: const Text(
                    'Chat pribadi',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Terenkripsi end-to-end',
                    style: TextStyle(fontSize: 12),
                  ),
                  onTap: () async {
                    Navigator.pop(ctx);
                    try {
                      final room = await app.mulaiChatPribadi(nim);
                      if (!context.mounted) return;
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => ChatRoomScreen(room: room)),
                      );
                    } catch (e) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Belum bisa membuka chat pribadi. Coba lagi.',
                          ),
                        ),
                      );
                    }
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

// Bar kecil "membalas X" di atas kolom ketik, dengan tombol batal.
class BarBalas extends StatelessWidget {
  final ChatReply reply;
  final VoidCallback onBatal;
  final Color border;

  const BarBalas({
    super.key,
    required this.reply,
    required this.onBatal,
    required this.border,
  });

  @override
  Widget build(BuildContext context) {
    final aksen = Theme.of(context).colorScheme.primary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
      decoration: BoxDecoration(
        color: aksen.withValues(alpha: 0.08),
        border: Border(top: BorderSide(color: border)),
      ),
      child: Row(
        children: [
          Container(width: 3, height: 30, color: aksen),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Membalas ${reply.senderName}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: aksen,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  reply.ringkas,
                  style: const TextStyle(fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Batal balas',
            icon: const Icon(Icons.close, size: 18),
            onPressed: onBatal,
          ),
        ],
      ),
    );
  }
}
