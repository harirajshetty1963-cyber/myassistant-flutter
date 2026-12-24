import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/daily_quotes.dart';
import '../../design/neon_tokens.dart';
import '../../services/api_service.dart';

/// One day's line from the server (backend src/quotecards).
class QuoteDay {
  const QuoteDay({required this.date, required this.text});

  final String date;
  final String text;

  static QuoteDay? fromJson(Map<String, dynamic>? j) {
    final text = (j?['text'] as String?)?.trim() ?? '';
    final date = j?['date'] as String? ?? '';
    if (text.isEmpty || date.isEmpty) return null;
    return QuoteDay(date: date, text: text);
  }
}

/// THE DAY'S LINE (2026-10-18). The server writes a new one each India
/// day and the same line reaches everyone; the phone keeps the last one it
/// saw, and falls back to the built-in rotation ([DailyQuotes]) when it
/// has nothing for today — the home page never shows an empty line.
class QuoteOfDay {
  QuoteOfDay._();

  static const _prefsKey = 'quote_of_day_v1';

  /// The last answer from the server (today's, once fetched).
  static final ValueNotifier<QuoteDay?> current = ValueNotifier(null);
  static String? _raw;
  static DateTime? _lastTry;
  static bool _loaded = false;

  /// YYYY-MM-DD in India — the server's day.
  static String indiaToday([DateTime? now]) {
    final t = (now ?? DateTime.now()).toUtc().add(const Duration(hours: 5, minutes: 30));
    return '${t.year.toString().padLeft(4, '0')}-'
        '${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  }

  /// The line to show right now.
  static String line() {
    final d = current.value;
    if (d != null && d.date == indiaToday()) return d.text;
    return DailyQuotes.today();
  }

  /// Read the saved answer, then ask the server when the saved one is not
  /// today's. Cheap to call on every build: it throttles itself.
  static Future<void> ensureFresh() async {
    if (!_loaded) {
      _loaded = true;
      try {
        final p = await SharedPreferences.getInstance();
        final s = p.getString(_prefsKey);
        if (s != null) {
          final j = jsonDecode(s);
          if (j is Map<String, dynamic>) {
            _raw = s;
            current.value = QuoteDay.fromJson(j);
          }
        }
      } catch (_) {}
    }
    final d = current.value;
    if (d != null && d.date == indiaToday()) return;
    final last = _lastTry;
    if (last != null && DateTime.now().difference(last) < const Duration(minutes: 2)) return;
    await refresh();
  }

  /// Ask the server now. Returns the day, or null when it could not be read.
  static Future<QuoteDay?> refresh() async {
    _lastTry = DateTime.now();
    final j = await ApiService.getJson('/quote-cards/today',
        timeout: const Duration(seconds: 15));
    final d = QuoteDay.fromJson(j);
    if (d == null) return current.value;
    current.value = d;
    final s = jsonEncode(j);
    if (s != _raw) {
      _raw = s;
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString(_prefsKey, s);
      } catch (_) {}
    }
    return d;
  }
}

/// The day's line on Home: an accent rule down the left and the words. Only
/// to be read; its shareable pictures were removed (owner, 2026-12-25).
class DayLine extends StatelessWidget {
  const DayLine({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<QuoteDay?>(
      valueListenable: QuoteOfDay.current,
      builder: (context, _, __) {
        QuoteOfDay.ensureFresh();
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 3,
                decoration: BoxDecoration(
                  gradient: Neon.gBrand,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  QuoteOfDay.line(),
                  style: NeonType.manrope(NeonType.rowTitle, FontWeight.w500)
                      .copyWith(color: Neon.textHi, height: 1.4, letterSpacing: 0.1),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
