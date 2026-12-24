import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../design/neon_tokens.dart';
import '../../models/brief.dart';
import '../../services/brief_service.dart';
import '../../widgets/neon_cards.dart';

/// What the Promises card shows, read from the brief.
class PromisesSnapshot {
  const PromisesSnapshot({this.loading = false, this.failed = false, this.promises = const []});
  final bool loading;
  final bool failed;
  final List<PromiseItem> promises;
}

/// YOUR PROMISES ON HOME (Promise Keeper, 2026-12). The open commitments
/// the assistant heard the user make (GET /brief → promises, from the
/// commitments table), soonest first: overdue, then by due date, the
/// undated last. Three at most, with "+N more".
///
/// Hidden when there are none. Dismissible: the ✕ hides it until a new
/// promise comes in (the set of ids is remembered, not a date).
class PromisesCard extends StatefulWidget {
  const PromisesCard({
    super.key,
    this.listenable,
    this.read,
    this.retry,
    this.markKept,
    this.clock = DateTime.now,
  });

  /// Test seams: default to [BriefService.instance].
  final Listenable? listenable;
  final PromisesSnapshot Function()? read;
  final Future<void> Function()? retry;
  final Future<bool> Function(PromiseItem p)? markKept;
  final DateTime Function() clock;

  static const dismissedKey = 'home_promises_dismissed_v1';
  static const shown = 3;

  /// Which promises a dismissal was for: their ids (text when no id).
  static String signature(List<PromiseItem> ps) {
    final keys = ps.map((p) => p.id?.toString() ?? p.text).toList()..sort();
    return keys.join('|');
  }

  /// Soonest first: overdue and dated ones by due time, undated last.
  static List<PromiseItem> ordered(List<PromiseItem> ps) {
    final out = List<PromiseItem>.of(ps);
    out.sort((a, b) {
      final x = a.dueAtMs, y = b.dueAtMs;
      if (x == null && y == null) return 0;
      if (x == null) return 1;
      if (y == null) return -1;
      return x.compareTo(y);
    });
    return out;
  }

  /// "Overdue" · "Due today" · "Due tomorrow" · "Due Fri 19 Dec" — or the
  /// server's label, or nothing.
  static String? dueText(PromiseItem p, DateTime now) {
    final ms = p.dueAtMs;
    if (ms == null) {
      final l = p.dueLabel?.trim() ?? '';
      return l.isEmpty ? null : l[0].toUpperCase() + l.substring(1);
    }
    final due = DateTime.fromMillisecondsSinceEpoch(ms);
    if (due.isBefore(now)) return 'Overdue';
    final days = DateTime(due.year, due.month, due.day)
        .difference(DateTime(now.year, now.month, now.day))
        .inDays;
    if (days == 0) return 'Due today';
    if (days == 1) return 'Due tomorrow';
    const wk = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return 'Due ${wk[due.weekday - 1]} ${due.day} ${mo[due.month - 1]}';
  }

  @override
  State<PromisesCard> createState() => _PromisesCardState();
}

class _PromisesCardState extends State<PromisesCard> {
  String? _dismissed;
  bool _prefsRead = false;
  bool _retrying = false;
  final _busy = <PromiseItem>{};

  Listenable get _listenable => widget.listenable ?? BriefService.instance;

  PromisesSnapshot _read() {
    if (widget.read != null) return widget.read!();
    final b = BriefService.instance;
    return PromisesSnapshot(
      loading: !b.loaded && !b.failed,
      failed: b.failed && b.brief.promises.isEmpty,
      promises: b.brief.promises,
    );
  }

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        _dismissed = p.getString(PromisesCard.dismissedKey);
        _prefsRead = true;
      });
    }).catchError((_) {
      if (mounted) setState(() => _prefsRead = true);
    });
  }

  Future<void> _dismiss(List<PromiseItem> ps) async {
    final sig = PromisesCard.signature(ps);
    setState(() => _dismissed = sig);
    try {
      (await SharedPreferences.getInstance()).setString(PromisesCard.dismissedKey, sig);
    } catch (_) {}
  }

  Future<void> _retry() async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      await (widget.retry ?? () => BriefService.instance.refresh(force: true))();
    } catch (_) {}
    if (mounted) setState(() => _retrying = false);
  }

  Future<void> _kept(PromiseItem p) async {
    if (_busy.contains(p)) return;
    setState(() => _busy.add(p));
    bool ok;
    try {
      ok = await (widget.markKept ?? BriefService.instance.completePromise)(p);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _busy.remove(p));
    if (!ok) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Unable to mark it kept. Please try again.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        if (!_prefsRead) return const SizedBox.shrink();
        final snap = _read();
        if (snap.promises.isNotEmpty) {
          if (_dismissed == PromisesCard.signature(snap.promises)) return const SizedBox.shrink();
          return _wrap(_list(snap.promises));
        }
        if (snap.loading) return _wrap(_loading());
        if (snap.failed) return _wrap(_error());
        return const SizedBox.shrink(); // nothing promised: no card
      },
    );
  }

  Widget _wrap(Widget child) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: GlassCard(
          padding: const EdgeInsets.fromLTRB(Neon.s4, Neon.s3, Neon.s1, Neon.s3),
          child: child,
        ),
      );

  Widget _header({String? count, VoidCallback? onClose}) => Row(
        children: [
          GlassTile(Icons.handshake_outlined, Neon.accentB, size: 32),
          const SizedBox(width: Neon.s3),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(count == null ? 'Your Promises' : 'Your Promises · $count',
                  style: NeonType.manrope(NeonType.rowTitle, FontWeight.w700).copyWith(color: Neon.textHi)),
            ),
          ),
          if (onClose != null)
            IconButton(
              tooltip: 'Hide promises',
              onPressed: onClose,
              icon: Icon(Icons.close_rounded, size: 20, color: Neon.textLo),
            )
          else
            const SizedBox(height: 48),
        ],
      );

  Widget _loading() => Semantics(
        label: 'Loading your promises',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _header(),
            for (final w in const [0.7, 0.5])
              Padding(
                padding: const EdgeInsets.only(top: Neon.s2, right: Neon.s3),
                child: FractionallySizedBox(
                  widthFactor: w,
                  child: Container(
                    key: const ValueKey('promises-skeleton'),
                    height: 12,
                    decoration: BoxDecoration(
                      color: Neon.line,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );

  Widget _error() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _header(),
          Row(
            children: [
              Icon(Icons.cloud_off_rounded, size: 16, color: Neon.textLo),
              const SizedBox(width: Neon.s2),
              Expanded(
                child: Text('Unable to load your promises.',
                    style: TextStyle(color: Neon.textLo, fontSize: NeonType.footnote)),
              ),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: Neon.violet, minimumSize: const Size(48, 48)),
                onPressed: _retrying ? null : _retry,
                child: const Text('Retry'),
              ),
            ],
          ),
        ],
      );

  Widget _list(List<PromiseItem> all) {
    final now = widget.clock();
    final ps = PromisesCard.ordered(all);
    final more = ps.length - PromisesCard.shown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(count: '${ps.length}', onClose: () => _dismiss(all)),
        for (final p in ps.take(PromisesCard.shown)) _row(p, now),
        if (more > 0)
          Padding(
            padding: const EdgeInsets.only(top: Neon.s1, left: 44),
            child: Text('+$more more',
                style: TextStyle(color: Neon.textLo, fontSize: NeonType.footnote)),
          ),
      ],
    );
  }

  Widget _row(PromiseItem p, DateTime now) {
    final who = p.owedTo;
    final prefix = who == null ? null : 'To $who: ';
    final title = prefix != null && p.text.startsWith(prefix) ? p.text.substring(prefix.length) : p.text;
    final due = PromisesCard.dueText(p, now);
    final overdue = due == 'Overdue';
    final meta = [if (due != null) due, if (who != null) 'To $who'].join(' · ');
    final busy = _busy.contains(p);
    return Semantics(
      container: true,
      label: meta.isEmpty ? title : '$title, $meta',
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
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: NeonType.manrope(NeonType.body, FontWeight.w600).copyWith(color: Neon.textHi)),
                    if (meta.isNotEmpty)
                      Text(meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: overdue ? Neon.error : Neon.textLo, fontSize: NeonType.footnote)),
                  ],
                ),
              ),
            ),
          ),
          if (p.id != null)
            IconButton(
              tooltip: 'Mark kept',
              onPressed: busy ? null : () => _kept(p),
              icon: Icon(Icons.check_circle_outline_rounded, size: 22, color: Neon.success),
            ),
        ],
      ),
    );
  }
}
