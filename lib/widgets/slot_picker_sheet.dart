import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../design/motion.dart';
import '../design/neon_tokens.dart';
import 'neon_cards.dart';

/// One free time the assistant found (find_meeting_slots).
class SlotOption {
  const SlotOption({required this.startMs, required this.endMs, required this.label});

  final int startMs;
  final int endMs;
  final String label; // "Tue 23 Dec, 4 pm", already in the user's clock

  static SlotOption? fromJson(Map<String, dynamic> j) {
    final s = (j['start'] as num?)?.toInt();
    final e = (j['end'] as num?)?.toInt();
    final l = (j['label'] as String?)?.trim() ?? '';
    if (s == null || e == null || l.isEmpty) return null;
    return SlotOption(startMs: s, endMs: e, label: l);
  }
}

/// FIND A TIME, ON SCREEN (2026-12-21). The assistant says three free
/// slots; this sheet shows them as chips so one tap picks. The pick goes
/// back to the assistant as words ("Book … on Tue 23 Dec, 4 pm"), so the
/// booking runs through the ordinary turn and its approval, and "none of
/// these" asks for other times the same way.
class SlotPickerSheet extends StatelessWidget {
  const SlotPickerSheet({
    super.key,
    required this.slots,
    required this.onPick,
    required this.onOther,
    this.who = '',
    this.title = '',
    this.durationMin = 30,
  });

  final List<SlotOption> slots;
  final String who;
  final String title;
  final int durationMin;
  final void Function(SlotOption slot) onPick;
  final VoidCallback onOther;

  /// What to book, in words the assistant can act on.
  static String bookingAsk(SlotOption s, {String who = '', String title = '', int durationMin = 30}) {
    final what = title.isNotEmpty ? '"$title"' : (who.isNotEmpty ? 'a meeting with $who' : 'it');
    return 'Book $what on ${s.label} for $durationMin minutes.';
  }

  static Future<void> show(
    BuildContext context, {
    required List<SlotOption> slots,
    required void Function(String ask) ask,
    String who = '',
    String title = '',
    int durationMin = 30,
  }) {
    return showAppSheet<void>(
      context: context,
      backgroundColor: Neon.bg,
      showDragHandle: true,
      builder: (c) => SlotPickerSheet(
        slots: slots,
        who: who,
        title: title,
        durationMin: durationMin,
        onPick: (s) {
          Navigator.pop(c);
          ask(bookingAsk(s, who: who, title: title, durationMin: durationMin));
        },
        onOther: () {
          Navigator.pop(c);
          ask('None of those work. Find other times${who.isNotEmpty ? ' with $who' : ''}.');
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final heading = who.isNotEmpty ? 'Pick a time with $who' : 'Pick a time';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Neon.s4, 0, Neon.s4, Neon.s4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const ToneTile(Icons.event_available_rounded, NeonTone.tip),
                const SizedBox(width: 10),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      heading,
                      style: GoogleFonts.interTight(
                        color: Neon.textHi,
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 46),
              child: Text(
                [if (title.isNotEmpty) title, '$durationMin minutes', 'from your calendar'].join(' · '),
                style: GoogleFonts.interTight(color: Neon.textLo, fontSize: 13, fontWeight: FontWeight.w500),
              ),
            ),
            const SizedBox(height: Neon.s3),
            Wrap(
              spacing: Neon.s2,
              runSpacing: Neon.s2,
              children: [
                for (final s in slots)
                  ActionChip(
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    avatar: Icon(Icons.schedule_rounded, size: 18, color: Neon.cyanInk),
                    label: Text(
                      s.label,
                      style: GoogleFonts.interTight(
                        color: Neon.textHi,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    backgroundColor: Neon.bg,
                    side: BorderSide(color: Neon.lineBright),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                    onPressed: () => onPick(s),
                  ),
              ],
            ),
            const SizedBox(height: Neon.s2),
            TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: onOther,
              child: Text(
                'None of these, find other times',
                style: GoogleFonts.interTight(color: Neon.violet, fontSize: 14, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
