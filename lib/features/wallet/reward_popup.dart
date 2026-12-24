import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/motion.dart';
import '../../design/neon_tokens.dart';
import 'wallet_service.dart';

/// ─────────────────────────────────────────────────────────────────────────
///  A GIFT, CELEBRATED ONCE (owner, 2026-12-02: "show an animated pop-up
///  that they have received free credits").
///
///  Two moments, both decided by the SERVER (it says `welcomed` or
///  `streak.justEarned` only in the answer that gave the credits), so a
///  gift is never announced twice and never announced without being given:
///    • welcome credits, the first time the wallet is read after a number
///      is verified;
///    • the coming-back gift, the first time the app is opened in a day.
///
///  The numbers shown are the real ones. "Worth ₹50" is the price of that
///  many credits in the smallest pack on sale, not an invented figure.
/// ─────────────────────────────────────────────────────────────────────────
class Reward {
  const Reward({required this.title, required this.credits, required this.lines, this.badge});
  final String title;
  final int credits;
  final List<String> lines;

  /// "Day 3" on the coming-back gift.
  final String? badge;

  /// What this answer of the server's is worth celebrating, if anything.
  static Reward? from(WalletSummary s) {
    if (!s.enabled) return null;
    if (s.welcomed && s.welcomeCredits > 0) {
      final worth = s.worth(s.welcomeCredits);
      return Reward(
        title: 'Welcome Gift',
        credits: s.welcomeCredits,
        lines: [
          if (worth != null) 'Worth $worth, added to your wallet.',
          if (s.freeDaily > 0) 'Plus ${WalletService.count(s.freeDaily)} free credits every day.',
        ],
      );
    }
    if (s.streakJustEarned && s.streakBonus > 0) {
      final toWeek = s.streakWeekAt - s.streakDays;
      return Reward(
        title: s.streakDays > 1 ? '${s.streakDays} Days in a Row' : 'Today\'s Gift',
        credits: s.streakBonus,
        badge: 'Day ${s.streakDays}',
        lines: [
          if (s.streakTomorrow > 0) 'Come back tomorrow for ${WalletService.count(s.streakTomorrow)} more.',
          if (toWeek > 0 && toWeek <= 6 && s.streakWeekBonus > 0)
            '${WalletService.count(s.streakWeekBonus)} bonus credits in $toWeek ${toWeek == 1 ? 'day' : 'days'}.',
        ],
      );
    }
    return null;
  }
}

/// Sits over Home. Reads the wallet when Home appears and when the app
/// comes back to the front (at most once in ten minutes), and shows the
/// gift the server just gave.
class RewardWatcher extends StatefulWidget {
  const RewardWatcher({super.key, required this.child, this.service});
  final Widget child;
  final WalletService? service;

  @override
  State<RewardWatcher> createState() => _RewardWatcherState();
}

class _RewardWatcherState extends State<RewardWatcher> with WidgetsBindingObserver {
  WalletService get _service => widget.service ?? WalletService.instance;
  DateTime? _checkedAt;
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // After Home's own first frames: a gift over a half-drawn screen is noise.
    Future.delayed(const Duration(milliseconds: 1200), _check);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (!mounted || _showing) return;
    final now = DateTime.now();
    if (_checkedAt != null && now.difference(_checkedAt!) < const Duration(minutes: 10)) return;
    _checkedAt = now;
    final s = await _service.load();
    if (!mounted || s == null) return;
    final reward = Reward.from(s);
    if (reward == null) return;
    _showing = true;
    try {
      await showReward(context, reward);
    } finally {
      _showing = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Future<void> showReward(BuildContext context, Reward reward) => showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close',
      barrierColor: Neon.scrim,
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (c, _, __) => RewardDialog(reward: reward),
      transitionBuilder: (c, a, _, child) => FadeTransition(opacity: a, child: child),
    );

class RewardDialog extends StatefulWidget {
  const RewardDialog({super.key, required this.reward});
  final Reward reward;

  @override
  State<RewardDialog> createState() => _RewardDialogState();
}

class _RewardDialogState extends State<RewardDialog> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
  late final List<_Spark> _sparks = List.generate(26, (i) => _Spark(math.Random(i * 7 + 3)));
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = Motion.reduced(context);
    if (_still) {
      _c.value = 1;
    } else if (!_c.isAnimating && _c.value == 0) {
      _c.forward();
      HapticFeedback.mediumImpact();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.reward;
    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 320,
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
          decoration: BoxDecoration(
            color: Neon.surface,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: Neon.line),
            boxShadow: Neon.halo(Neon.violet, strength: 0.6),
          ),
          child: SingleChildScrollView(child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final t = _c.value;
              final pop = Curves.elasticOut.transform((t / 0.55).clamp(0.0, 1.0));
              final count = Curves.easeOutCubic.transform(((t - 0.15) / 0.7).clamp(0.0, 1.0));
              final rest = Curves.easeOut.transform(((t - 0.55) / 0.45).clamp(0.0, 1.0));
              return Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                  height: 112,
                  width: 220,
                  child: Stack(alignment: Alignment.center, children: [
                    if (!_still)
                      Positioned.fill(child: CustomPaint(painter: _SparkPainter(_sparks, t, Neon.violet, Neon.pink))),
                    Transform.scale(
                      scale: _still ? 1 : 0.4 + 0.6 * pop,
                      child: Container(
                        width: 76,
                        height: 76,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                              begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Neon.violet, Neon.pink]),
                          boxShadow: Neon.halo(Neon.violet),
                        ),
                        child: Icon(Icons.card_giftcard_rounded, size: 36, color: Neon.onAccent),
                      ),
                    ),
                  ]),
                ),
                if (r.badge != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                        color: Neon.violet.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(100)),
                    child: Text(r.badge!,
                        style: NeonType.manrope(12, FontWeight.w700).copyWith(color: Neon.textHi)),
                  ),
                  const SizedBox(height: 10),
                ],
                Text(r.title,
                    textAlign: TextAlign.center,
                    style: NeonType.manrope(20, FontWeight.w800).copyWith(color: Neon.textHi)),
                const SizedBox(height: 6),
                Semantics(
                  label: '${WalletService.count(r.credits)} credits added',
                  excludeSemantics: true,
                  child: Text('+${WalletService.count((r.credits * count).round())}',
                      style: NeonType.manrope(44, FontWeight.w800)
                          .copyWith(color: Neon.textHi, letterSpacing: -1.5, height: 1.1)),
                ),
                Text('Credits', style: TextStyle(color: Neon.textLo, fontSize: 14)),
                Opacity(
                  opacity: rest,
                  child: Column(children: [
                    const SizedBox(height: 12),
                    for (final line in r.lines)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(line,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Neon.textLo, fontSize: 14, height: 1.4)),
                      ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        child: const Text('Continue'),
                      ),
                    ),
                  ]),
                ),
              ]);
            },
          )),
        ),
      ),
    );
  }
}

class _Spark {
  _Spark(math.Random r)
      : angle = r.nextDouble() * 2 * math.pi,
        reach = 44 + r.nextDouble() * 56,
        size = 2 + r.nextDouble() * 3,
        delay = r.nextDouble() * 0.25,
        warm = r.nextBool();
  final double angle, reach, size, delay;
  final bool warm;
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.sparks, this.t, this.a, this.b);
  final List<_Spark> sparks;
  final double t;
  final Color a, b;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    for (final s in sparks) {
      final p = ((t - s.delay) / 0.6).clamp(0.0, 1.0);
      if (p <= 0 || p >= 1) continue;
      final d = Curves.easeOut.transform(p) * s.reach;
      final paint = Paint()..color = (s.warm ? b : a).withValues(alpha: (1 - p) * 0.9);
      canvas.drawCircle(c + Offset(math.cos(s.angle) * d, math.sin(s.angle) * d), s.size * (1 - p * 0.5), paint);
    }
  }

  @override
  bool shouldRepaint(_SparkPainter old) => old.t != t;
}
