import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../design/neon_tokens.dart';
import '../../services/api_service.dart';
import '../../widgets/neon_cards.dart';
import '../assistant/state/assistant_engine.dart';

/// One email in the triage card.
class TriageMail {
  const TriageMail({
    required this.uid,
    required this.who,
    required this.subject,
    this.why = '',
    this.hint = '',
  });

  final String uid;
  final String who; // the sender (needs reply) or the recipient (waiting)
  final String subject;
  final String why;
  final String hint;

  static TriageMail fromJson(Map<String, dynamic> j, {bool sent = false}) => TriageMail(
        uid: '${j['uid'] ?? ''}',
        who: ((sent ? j['to'] : j['from']) as String?)?.trim() ?? '',
        subject: (j['subject'] as String?)?.trim() ?? '',
        why: (j['why'] as String?)?.trim() ?? '',
        hint: (j['hint'] as String?)?.trim() ?? '',
      );
}

/// What GET /inbox/triage answered.
class InboxTriage {
  const InboxTriage({
    this.needsReply = const [],
    this.waiting = const [],
    this.fyiCount = 0,
    this.failed = const [],
  });

  final List<TriageMail> needsReply;
  final List<TriageMail> waiting;
  final int fyiCount;
  final List<String> failed;

  bool get isEmpty => needsReply.isEmpty && waiting.isEmpty;

  /// Null when the mailbox isn't connected: there is nothing to show.
  static InboxTriage? fromJson(Map<String, dynamic> j) {
    if (j['connected'] != true) return null;
    List<TriageMail> list(String k, {bool sent = false}) => ((j[k] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => TriageMail.fromJson(m.cast<String, dynamic>(), sent: sent))
        .where((m) => m.who.isNotEmpty || m.subject.isNotEmpty)
        .toList(growable: false);
    return InboxTriage(
      needsReply: list('needsReply'),
      waiting: list('waiting', sent: true),
      fyiCount: ((j['fyi'] as List?) ?? const []).length,
      failed: ((j['failed'] as List?) ?? const []).whereType<String>().toList(growable: false),
    );
  }
}

/// YOUR INBOX ON HOME (Inbox Triage, 2026-12-21). The mail that needs the
/// user's reply and the mail they sent that nobody answered, from
/// GET /inbox/triage. Each row hands the work to the assistant: "Reply"
/// drafts an answer, "Nudge" drafts a follow-up; both go through the
/// ordinary approval before anything is sent.
///
/// Hidden when the mailbox isn't connected, when nothing is waiting, and on
/// a server without the route (an older backend answers 404, which reads
/// the same as no answer). A later failed refresh keeps the last good view.
/// Dismissible until the set of mails changes.
class InboxTriageCard extends StatefulWidget {
  const InboxTriageCard({super.key, this.load});

  /// Test seam: defaults to GET /inbox/triage.
  final Future<Map<String, dynamic>?> Function(bool force)? load;

  /// Bumped by the assistant (deviceAction 'show_inbox_triage') to refresh.
  static final ValueNotifier<int> refresh = ValueNotifier(0);

  static const dismissedKey = 'home_inbox_triage_dismissed_v1';
  static const shown = 3;

  static String signature(InboxTriage t) =>
      [...t.needsReply.map((m) => 'r${m.uid}'), ...t.waiting.map((m) => 'w${m.uid}')].join('|');

  @override
  State<InboxTriageCard> createState() => _InboxTriageCardState();
}

class _InboxTriageCardState extends State<InboxTriageCard> {
  InboxTriage? _data;
  bool _loading = true;
  bool _refreshing = false;
  String? _dismissed;

  @override
  void initState() {
    super.initState();
    InboxTriageCard.refresh.addListener(_forced);
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _dismissed = p.getString(InboxTriageCard.dismissedKey));
    }).catchError((_) {});
    unawaited(_load(false));
  }

  @override
  void dispose() {
    InboxTriageCard.refresh.removeListener(_forced);
    super.dispose();
  }

  void _forced() => unawaited(_load(true));

  Future<void> _load(bool force) async {
    if (_refreshing) return;
    _refreshing = true;
    if (mounted && _data != null) setState(() {});
    Map<String, dynamic>? j;
    try {
      j = await (widget.load ??
          (f) => ApiService.getJson('/inbox/triage${f ? '?force=1' : ''}',
              timeout: const Duration(seconds: 30)))(force);
    } catch (_) {
      j = null;
    }
    _refreshing = false;
    if (!mounted) return;
    setState(() {
      _loading = false;
      // No answer: keep what was shown. An answer: it replaces it, and a
      // mailbox that was unlinked (connected false) clears it.
      if (j != null) _data = InboxTriage.fromJson(j);
    });
  }

  Future<void> _dismiss(InboxTriage t) async {
    final sig = InboxTriageCard.signature(t);
    setState(() => _dismissed = sig);
    try {
      (await SharedPreferences.getInstance()).setString(InboxTriageCard.dismissedKey, sig);
    } catch (_) {}
  }

  void _reply(TriageMail m) {
    AssistantEngine.instance.askAssistant(
        'Help me reply to the email from ${m.who} about "${m.subject}".'
        '${m.hint.isNotEmpty ? ' The reply should: ${m.hint}' : ''}');
  }

  void _nudge(TriageMail m) {
    AssistantEngine.instance.askAssistant(
        'Draft a short, polite follow-up to ${m.who} about "${m.subject}". '
        "They haven't replied to my last email.");
  }

  @override
  Widget build(BuildContext context) {
    final t = _data;
    if (_loading || t == null || t.isEmpty) return const SizedBox.shrink();
    if (_dismissed == InboxTriageCard.signature(t)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: GlassCard(
        padding: const EdgeInsets.fromLTRB(Neon.s4, Neon.s3, Neon.s1, Neon.s3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _header(t),
            if (t.needsReply.isNotEmpty) ...[
              _section('Needs your reply'),
              for (final m in t.needsReply.take(InboxTriageCard.shown))
                _row(m, m.why.isNotEmpty ? m.why : m.hint, 'Reply', () => _reply(m)),
              if (t.needsReply.length > InboxTriageCard.shown)
                _more(t.needsReply.length - InboxTriageCard.shown),
            ],
            if (t.waiting.isNotEmpty) ...[
              _section('Waiting on a reply'),
              for (final m in t.waiting.take(2)) _row(m, 'No reply yet', 'Nudge', () => _nudge(m)),
              if (t.waiting.length > 2) _more(t.waiting.length - 2),
            ],
            if (t.fyiCount > 0 || t.failed.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: Neon.s2, left: 44, right: Neon.s3),
                child: Text(
                  [
                    if (t.fyiCount > 0) '${t.fyiCount} more just for your information',
                    if (t.failed.isNotEmpty) 'Unable to read your ${t.failed.join(' or ')}',
                  ].join(' · '),
                  style: TextStyle(
                      color: t.failed.isNotEmpty ? Neon.warningInk : Neon.textLo, fontSize: NeonType.footnote),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _header(InboxTriage t) {
    final n = t.needsReply.length;
    return Row(
      children: [
        GlassTile(Icons.mark_email_unread_outlined, Neon.accentB, size: 32),
        const SizedBox(width: Neon.s3),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(n > 0 ? 'Your Inbox · $n to answer' : 'Your Inbox',
                style: NeonType.manrope(NeonType.rowTitle, FontWeight.w700).copyWith(color: Neon.textHi)),
          ),
        ),
        IconButton(
          tooltip: 'Check again',
          onPressed: _refreshing ? null : () => _load(true),
          icon: _refreshing
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Neon.textLo),
                )
              : Icon(Icons.refresh_rounded, size: 20, color: Neon.textLo),
        ),
        IconButton(
          tooltip: 'Hide inbox',
          onPressed: () => _dismiss(t),
          icon: Icon(Icons.close_rounded, size: 20, color: Neon.textLo),
        ),
      ],
    );
  }

  Widget _section(String label) => Padding(
        padding: const EdgeInsets.only(top: Neon.s2, left: 44),
        child: Text(label.toUpperCase(),
            style: TextStyle(
                color: Neon.textLo, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
      );

  Widget _more(int n) => Padding(
        padding: const EdgeInsets.only(top: Neon.s1, left: 44),
        child: Text('+$n more', style: TextStyle(color: Neon.textLo, fontSize: NeonType.footnote)),
      );

  Widget _row(TriageMail m, String meta, String action, VoidCallback onTap) {
    final title = m.subject.isEmpty ? m.who : m.subject;
    final sub = [if (m.subject.isNotEmpty) m.who, if (meta.isNotEmpty) meta].join(' · ');
    return Semantics(
      container: true,
      label: sub.isEmpty ? title : '$title, $sub',
      child: Row(
        children: [
          const SizedBox(width: 44),
          Expanded(
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: Neon.s1),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: NeonType.manrope(NeonType.body, FontWeight.w600).copyWith(color: Neon.textHi)),
                    if (sub.isNotEmpty)
                      Text(sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Neon.textLo, fontSize: NeonType.footnote)),
                  ],
                ),
              ),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Neon.violet, minimumSize: const Size(48, 48)),
            onPressed: onTap,
            child: Text(action),
          ),
        ],
      ),
    );
  }
}
