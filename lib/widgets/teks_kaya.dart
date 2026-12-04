import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

// Teks pesan dengan tautan yang dikenali: link tampil berwarna, bisa ditekan,
// dan terbuka di browser (atau aplikasi terkait).
final RegExp _polaLink = RegExp(
  r'(?:https?://|www\.)[^\s<>"\]]+',
  caseSensitive: false,
);

/// Semua link yang ada di sebuah teks (dipakai tab "Link" di info room).
List<String> ekstrakLink(String teks) => _polaLink
    .allMatches(teks)
    .map((m) => m.group(0)!)
    .where((l) => l.length > 4)
    .toList();

Future<void> bukaLink(String link) async {
  final url = Uri.tryParse(
    link.startsWith('http') ? link : 'https://$link',
  );
  if (url == null) return;
  try {
    await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (_) {
    // Tidak ada aplikasi yang bisa membuka link ini - dibiarkan.
  }
}

class TeksKaya extends StatefulWidget {
  final String text;
  final TextStyle style;
  final Color warnaLink;

  const TeksKaya({
    super.key,
    required this.text,
    required this.style,
    required this.warnaLink,
  });

  @override
  State<TeksKaya> createState() => _TeksKayaState();
}

class _TeksKayaState extends State<TeksKaya> {
  final List<TapGestureRecognizer> _tap = [];

  @override
  void dispose() {
    for (final t in _tap) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    var pos = 0;
    for (final m in _polaLink.allMatches(widget.text)) {
      if (m.start > pos) {
        spans.add(TextSpan(text: widget.text.substring(pos, m.start)));
      }
      final link = m.group(0)!;
      final tap = TapGestureRecognizer()..onTap = () => bukaLink(link);
      _tap.add(tap);
      spans.add(TextSpan(
        text: link,
        recognizer: tap,
        style: TextStyle(color: widget.warnaLink, decoration: TextDecoration.underline),
      ));
      pos = m.end;
    }
    if (pos < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(pos)));
    }
    return Text.rich(
      TextSpan(style: widget.style, children: spans),
    );
  }
}
