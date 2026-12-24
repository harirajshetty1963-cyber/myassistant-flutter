import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/log.dart';
import 'app_feedback.dart';

/// Asks for a Play rating, with Play's own sheet, at a moment that earned it:
/// the owner has just completed something, has used the app for a while, and
/// nothing has gone wrong today. Never a question of our own first ("Do you
/// like the app?"): Google does not allow choosing who is asked by the answer.
///
/// Play decides whether the sheet really appears and never says, so nothing
/// here depends on it.
class ReviewPrompt {
  ReviewPrompt({
    this.clock = DateTime.now,
    this.fromPlay = _installedFromPlay,
    this.ask = _askPlay,
    this.pause = const Duration(seconds: 2),
  });
  static final ReviewPrompt instance = ReviewPrompt();

  final DateTime Function() clock;
  final Future<bool> Function() fromPlay;
  final Future<void> Function() ask;

  /// Lets the "done" moment finish before a sheet comes over it.
  final Duration pause;

  static const minDays = 7; // since the first thing completed
  static const minActiveDays = 5; // different days on which something was
  static const minDone = 10;
  static const quietAfterError = Duration(hours: 24);
  static const between = Duration(days: 120);
  static const maxAsks = 3;

  static const _first = 'review_first_v1';
  static const _days = 'review_days_v1';
  static const _lastDay = 'review_last_day_v1';
  static const _done = 'review_done_v1';
  static const _asked = 'review_asked_at_v1';
  static const _asks = 'review_asks_v1';

  bool _busy = false;

  /// The owner has just completed a reminder or kept a promise.
  Future<void> completed() async {
    if (_busy) return;
    _busy = true;
    try {
      final p = await SharedPreferences.getInstance();
      final now = clock();
      final today = '${now.year}-${now.month}-${now.day}';
      if (p.getInt(_first) == null) await p.setInt(_first, now.millisecondsSinceEpoch);
      if (p.getString(_lastDay) != today) {
        await p.setString(_lastDay, today);
        await p.setInt(_days, (p.getInt(_days) ?? 0) + 1);
      }
      await p.setInt(_done, (p.getInt(_done) ?? 0) + 1);
      if (!_due(p, now) || !await fromPlay()) return;
      if (pause > Duration.zero) await Future<void>.delayed(pause);
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) return;
      await p.setInt(_asked, now.millisecondsSinceEpoch);
      await p.setInt(_asks, (p.getInt(_asks) ?? 0) + 1);
      await ask();
    } catch (e) {
      AppLog.add('review', 'not asked: $e');
    } finally {
      _busy = false;
    }
  }

  bool _due(SharedPreferences p, DateTime now) {
    Duration since(String k) => now.difference(DateTime.fromMillisecondsSinceEpoch(p.getInt(k) ?? 0));
    final error = AppFeedback.lastErrorAt;
    return since(_first) >= const Duration(days: minDays) &&
        (p.getInt(_days) ?? 0) >= minActiveDays &&
        (p.getInt(_done) ?? 0) >= minDone &&
        (p.getInt(_asks) ?? 0) < maxAsks &&
        since(_asked) >= between &&
        (error == null || now.difference(error) >= quietAfterError);
  }

  static Future<bool> _installedFromPlay() async =>
      (await PackageInfo.fromPlatform()).installerStore == 'com.android.vending';

  static Future<void> _askPlay() async {
    if (await InAppReview.instance.isAvailable()) await InAppReview.instance.requestReview();
  }
}
