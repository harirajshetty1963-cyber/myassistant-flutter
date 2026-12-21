// YOUR INBOX ON HOME (Inbox Triage, 2026-12-21): hidden without the route
// or a mailbox, the two sections, the FYI line, a failed source, keeping the
// last good view on a failed refresh, and the ✕ — with a fake server.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/features/home/inbox_triage_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _triage({List<String> failed = const []}) => {
      'connected': true,
      'needsReply': [
        {'uid': 'a', 'from': 'Ravi', 'subject': 'Deck for Friday?', 'why': 'Asks for the deck', 'hint': ''},
      ],
      'waiting': [
        {'uid': 'm1', 'to': 'Sharma ji', 'subject': 'Invoice'},
      ],
      'fyi': [{}, {}],
      'failed': failed,
    };

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pump(WidgetTester tester, Future<Map<String, dynamic>?> Function(bool) load) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: InboxTriageCard(load: load))),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('no answer (an older server, 404) shows nothing', (tester) async {
    await pump(tester, (_) async => null);
    expect(find.textContaining('Your Inbox'), findsNothing);
  });

  testWidgets('no mailbox connected shows nothing', (tester) async {
    await pump(tester, (_) async => {'connected': false});
    expect(find.textContaining('Your Inbox'), findsNothing);
  });

  testWidgets('needs reply, waiting and the FYI count', (tester) async {
    await pump(tester, (_) async => _triage());
    expect(find.text('Your Inbox · 1 to answer'), findsOneWidget);
    expect(find.text('Deck for Friday?'), findsOneWidget);
    expect(find.text('Ravi · Asks for the deck'), findsOneWidget);
    expect(find.text('Invoice'), findsOneWidget);
    expect(find.text('Reply'), findsOneWidget);
    expect(find.text('Nudge'), findsOneWidget);
    expect(find.text('2 more just for your information'), findsOneWidget);
  });

  testWidgets('a source that failed is said', (tester) async {
    await pump(tester, (_) async => _triage(failed: ['sent mail']));
    expect(find.textContaining('Unable to read your sent mail'), findsOneWidget);
  });

  testWidgets('a failed refresh keeps the last good view', (tester) async {
    var calls = 0;
    await pump(tester, (_) async => ++calls == 1 ? _triage() : null);
    await tester.tap(find.byTooltip('Check again'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('Deck for Friday?'), findsOneWidget);
  });

  testWidgets('the ✕ hides it', (tester) async {
    await pump(tester, (_) async => _triage());
    await tester.tap(find.byTooltip('Hide inbox'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Your Inbox'), findsNothing);
  });
}
