// THE DAY'S LINE ON HOME: words only, nothing to tap (owner, 2026-12-25).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/core/daily_quotes.dart';
import 'package:myassistant/features/home/quote_of_day.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => QuoteOfDay.current.value = null);

  test('reads the line from an answer with or without pictures', () {
    final old = QuoteDay.fromJson({
      'date': '2026-12-25', 'text': ' Start now. ', 'status': 'generating', 'total': 7,
      'cards': [{'style': 'divine', 'url': '/quote-cards/img/2026-12-25/divine.jpg'}],
    });
    expect(old?.text, 'Start now.');
    expect(QuoteDay.fromJson({'date': '2026-12-25', 'text': 'Start now.'})?.date, '2026-12-25');
    expect(QuoteDay.fromJson({'date': '2026-12-25', 'text': ''}), isNull);
    expect(QuoteDay.fromJson(null), isNull);
  });

  testWidgets("shows today's line, with no icon and nothing to tap", (tester) async {
    QuoteOfDay.current.value = QuoteDay(date: QuoteOfDay.indiaToday(), text: 'Start now.');
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: DayLine())));
    await tester.pump();
    expect(find.text('Start now.'), findsOneWidget);
    expect(find.byType(Icon), findsNothing);
    expect(find.descendant(of: find.byType(DayLine), matching: find.byType(GestureDetector)), findsNothing);
  });

  testWidgets("another day's line gives way to the built-in one", (tester) async {
    QuoteOfDay.current.value = const QuoteDay(date: '2020-01-01', text: 'Old line.');
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: DayLine())));
    expect(find.text('Old line.'), findsNothing);
    expect(find.text(DailyQuotes.today()), findsOneWidget);
  });
}
