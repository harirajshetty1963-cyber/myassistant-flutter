import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/log.dart';
import 'package:myassistant/design/own_fill.dart';

/// What the phone said to "send this picture to WhatsApp"
/// (android PosterShareBridge.shareImageTo).
enum PosterShareResult { ok, notInstalled, noFile, failed }

/// Where a one-tap WhatsApp share ended up.
enum WhatsAppShareOutcome {
  /// The poster (and its caption) opened in WhatsApp.
  poster,

  /// WhatsApp opened with the text only (no poster could be made).
  text,

  /// WhatsApp is not on the phone (or refused): the normal share sheet.
  sheet,

  /// Nothing could be opened.
  failed,
}

/// ONE TAP TO WHATSAPP (growth, 2026-12): the Dart side of
/// PosterShareBridge. A poster goes straight to WhatsApp (WhatsApp
/// Business next) with its caption; without WhatsApp the normal share
/// sheet opens instead, so a tap never ends in nothing.
///
/// Every outside call is a field, so tests drive it without a phone.
class PosterShare {
  PosterShare();
  static PosterShare instance = PosterShare();

  static const whatsapp = 'com.whatsapp';
  static const _channel = MethodChannel('hari/intent');

  /// The native call (hari/intent → shareImageTo). Returns its reason string.
  Future<String?> Function(Map<String, Object?> args) invokeShareImage =
      (args) => _channel.invokeMethod<String>('shareImageTo', args);

  /// Opens a URL in another app (the whatsapp:// text route).
  Future<bool> Function(Uri uri) launch =
      (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

  /// The normal share sheet, with the poster when there is one.
  Future<void> Function(String text, String? imagePath) shareSheet = (text, path) async {
    if (path != null && File(path).existsSync()) {
      await Share.shareXFiles([XFile(path, mimeType: 'image/png')], text: text);
    } else {
      await Share.share(text);
    }
  };

  static PosterShareResult parse(String? reason) => switch (reason) {
        'ok' => PosterShareResult.ok,
        'not_installed' => PosterShareResult.notInstalled,
        'no_file' => PosterShareResult.noFile,
        _ => PosterShareResult.failed,
      };

  /// Sends the image at [path] straight to [pkg] (WhatsApp by default; the
  /// bridge tries WhatsApp Business after it). [text] is the caption.
  Future<PosterShareResult> shareImageTo(String path,
      {String mime = 'image/png', String pkg = whatsapp, String? text}) async {
    try {
      return parse(await invokeShareImage({
        'path': path,
        'mime': mime,
        'pkg': pkg,
        if (text != null && text.isNotEmpty) 'text': text,
      }));
    } on MissingPluginException {
      return PosterShareResult.notInstalled; // not Android: the sheet
    } catch (e) {
      AppLog.add('share', 'shareImageTo failed: $e');
      return PosterShareResult.failed;
    }
  }

  /// The one tap: [poster] makes the picture (may give null), [text] goes
  /// with it. WhatsApp first; the share sheet when it is not installed.
  Future<WhatsAppShareOutcome> toWhatsApp({
    required String text,
    Future<String?> Function()? poster,
  }) async {
    String? path;
    if (poster != null) {
      try {
        path = await poster();
      } catch (e) {
        AppLog.add('share', 'poster not made: $e');
      }
    }
    if (path != null) {
      switch (await shareImageTo(path, text: text)) {
        case PosterShareResult.ok:
          return WhatsAppShareOutcome.poster;
        case PosterShareResult.notInstalled:
          return _sheet(text, path);
        case PosterShareResult.noFile:
        case PosterShareResult.failed:
          break; // try the text on its own
      }
    }
    try {
      final uri = Uri.parse('whatsapp://send?text=${Uri.encodeComponent(text)}');
      if (await launch(uri)) return WhatsAppShareOutcome.text;
    } catch (_) {}
    return _sheet(text, path);
  }

  Future<WhatsAppShareOutcome> _sheet(String text, String? path) async {
    try {
      await shareSheet(text, path);
      return WhatsAppShareOutcome.sheet;
    } catch (e) {
      AppLog.add('share', 'share sheet failed: $e');
      return WhatsAppShareOutcome.failed;
    }
  }
}

/// A square poster for WhatsApp (1080 × 1080), painted without a widget
/// tree: the AIRA name, a headline, one big line and a footer. Saved in
/// the cache's posters/ folder — the only folder the bridge hands out.
abstract final class SharePoster {
  static const size = 1080.0;

  static Future<String?> save({
    required String headline,
    required String big,
    String sub = '',
    String footer = '',
    String name = 'aira_poster',
  }) async {
    final bytes = await render(headline: headline, big: big, sub: sub, footer: footer);
    if (bytes == null) return null;
    final dir = Directory('${(await getTemporaryDirectory()).path}/posters');
    await dir.create(recursive: true);
    final file = File('${dir.path}/$name.png');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// The poster as PNG bytes (null when the engine cannot encode).
  static Future<Uint8List?> render({
    required String headline,
    required String big,
    String sub = '',
    String footer = '',
  }) async {
    const s = size;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec, const Rect.fromLTWH(0, 0, s, s));
    c.drawRect(
      const Rect.fromLTWH(0, 0, s, s),
      Paint()
        ..shader = ui.Gradient.linear(const Offset(0, 0), const Offset(s, s),
            const [Color(0xFF0B0820), Color(0xFF2A1260), Color(0xFF5B1A6E)], const [0, 0.6, 1]),
    );
    c.drawCircle(const Offset(s * 0.85, s * 0.12), 260,
        Paint()..color = const Color(0xFF22D3EE).withValues(alpha: 0.14));
    c.drawCircle(const Offset(s * 0.1, s * 0.95), 320,
        Paint()..color = const Color(0xFFEC4899).withValues(alpha: 0.12));
    var y = 90.0;
    y += _text(c, 'AIRA', y, 64, FontWeight.w900, const Color(0xFF22D3EE), spacing: 6);
    y += 24;
    y += _text(c, 'Your personal AI assistant', y, 34, FontWeight.w500, const Color(0xCCFFFFFF));
    y = 380;
    y += _text(c, headline, y, 50, FontWeight.w700, Colors.white);
    y += 30;
    y += _text(c, big, y, 120, FontWeight.w900, const Color(0xFFFDE047), maxLines: 2);
    if (sub.isNotEmpty) {
      y += 30;
      _text(c, sub, y, 38, FontWeight.w500, const Color(0xE6FFFFFF), maxLines: 3);
    }
    if (footer.isNotEmpty) {
      _text(c, footer, s - 150, 40, FontWeight.w700, Colors.white, maxLines: 2);
    }
    final img = await rec.endRecording().toImage(s.toInt(), s.toInt());
    try {
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      img.dispose();
    }
  }

  static double _text(Canvas c, String t, double y, double fontSize, FontWeight w, Color color,
      {int maxLines = 2, double spacing = 0}) {
    final tp = TextPainter(
      text: TextSpan(
          text: t,
          style: TextStyle(
              fontSize: fontSize, fontWeight: w, color: color, letterSpacing: spacing, height: 1.15)),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(minWidth: size - 160, maxWidth: size - 160);
    tp.paint(c, Offset(80, y));
    final h = tp.height;
    tp.dispose();
    return h;
  }
}

/// The green one-tap button: "WhatsApp". [poster] is optional.
class WhatsAppShareButton extends StatefulWidget {
  const WhatsAppShareButton({
    super.key,
    required this.text,
    this.poster,
    this.label = 'WhatsApp',
    this.share,
    this.compact = false,
  });

  /// What goes with it (built at tap time, so it is current).
  final String Function() text;
  final Future<String?> Function()? poster;
  final String label;

  /// An icon-only button (for tight rows).
  final bool compact;

  /// Test seam: defaults to [PosterShare.instance].
  final PosterShare? share;

  static const green = Color(0xFF25D366);

  @override
  State<WhatsAppShareButton> createState() => _WhatsAppShareButtonState();
}

class _WhatsAppShareButtonState extends State<WhatsAppShareButton> {
  bool _busy = false;

  Future<void> _go() async {
    if (_busy) return;
    HapticFeedback.selectionClick();
    setState(() => _busy = true);
    final out = await (widget.share ?? PosterShare.instance)
        .toWhatsApp(text: widget.text(), poster: widget.poster);
    if (!mounted) return;
    setState(() => _busy = false);
    if (out == WhatsAppShareOutcome.failed) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Unable to open sharing. Please try again.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = _busy
        ? const SizedBox(
            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
        : const Icon(Icons.chat_rounded, size: 18);
    if (widget.compact) {
      return IconButton.filled(
        tooltip: 'Share on ${widget.label}',
        style: IconButton.styleFrom(
            backgroundColor: WhatsAppShareButton.green, foregroundColor: Colors.white),
        onPressed: _busy ? null : _go,
        icon: icon,
      );
    }
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundBuilder: ownFill,
        backgroundColor: WhatsAppShareButton.green,
        foregroundColor: Colors.white,
        minimumSize: const Size(48, 48),
      ),
      onPressed: _busy ? null : _go,
      icon: icon,
      label: Text(widget.label),
    );
  }
}
