// YOUR PROMISES ON HOME (Promise Keeper, 2026-12): loading, error, empty,
// the list, and the ✕ — with a fake brief, no server.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/features/home/promises_card.dart';
import 'package:myassistant/models/brief.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime(2026, 12, 17, 9);
int _at(DateTime d) => d.millisecondsSinceEpoch;

void main() {
  late ValueNotifier<PromisesSnapshot> snap;
  late List<String> did;

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PromisesCard(
            listenable: snap,
            read: () => snap.value,
            retry: () async => did.add('retry'),
            markKept: (p) async {
              did.add('kept ${p.id}');
              return true;
            },
            clock: () => _now,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    did = [];
    snap = ValueNotifier(const PromisesSnapshot());
  });

  testWidgets('loading shows the card with placeholders', (tester) async {
    snap.value = const PromisesSnapshot(loading: true);
    await pump(tester);
    expect(find.text('Your Promises'), findsOneWidget);
    expect(find.byKey(const ValueKey('promises-skeleton')), findsNWidgets(2));
  });

  testWidgets('an error says so and offers Retry', (tester) async {
    snap.value = const PromisesSnapshot(failed: true);
    await pump(tester);
    expect(find.text('Unable to load your promises.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(did, ['retry']);
  });

  testWidgets('nothing promised: no card at all', (tester) async {
    await pump(tester);
    expect(find.text('Your Promises'), findsNothing);
    expect(find.byType(Card), findsNothing);
  });

  testWidgets('lists the soonest three, who it is for and when', (tester) async {
    snap.value = PromisesSnapshot(promises: [
      const PromiseItem(id: 1, text: 'Call the bank'),
      PromiseItem(id: 2, text: 'To Ravi: Send the quote', owedTo: 'Ravi', dueAtMs: _at(_now.add(const Duration(days: 1)))),
      PromiseItem(id: 3, text: 'Pay Meena back', dueAtMs: _at(_now.subtract(const Duration(hours: 3)))),
      PromiseItem(id: 4, text: 'Book the hall', dueAtMs: _at(DateTime(2026, 12, 19, 10))),
    ]);
    await pump(tester);
    expect(find.text('Your Promises · 4'), findsOneWidget);
    expect(find.text('Pay Meena back'), findsOneWidget);
    expect(find.text('Overdue'), findsOneWidget);
    expect(find.text('Send the quote'), findsOneWidget);
    expect(find.text('Due tomorrow · To Ravi'), findsOneWidget);
    expect(find.text('Due Sat 19 Dec'), findsOneWidget);
    expect(find.text('Call the bank'), findsNothing, reason: 'undated last, three shown');
    expect(find.text('+1 more'), findsOneWidget);
    final top = tester.getTopLeft(find.text('Pay Meena back')).dy;
    expect(top, lessThan(tester.getTopLeft(find.text('Send the quote')).dy));

    await tester.tap(find.byTooltip('Mark kept').first);
    await tester.pump();
    expect(did, ['kept 3']);
  });

  testWidgets('the ✕ hides it until a new promise comes', (tester) async {
    snap.value = const PromisesSnapshot(promises: [PromiseItem(id: 1, text: 'Call the bank')]);
    await pump(tester);
    await tester.tap(find.byTooltip('Hide promises'));
    await tester.pumpAndSettle();
    expect(find.text('Call the bank'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PromisesCard.dismissedKey), '1');

    snap.value = const PromisesSnapshot(
        promises: [PromiseItem(id: 1, text: 'Call the bank'), PromiseItem(id: 7, text: 'Water the plants')]);
    await tester.pumpAndSettle();
    expect(find.text('Water the plants'), findsOneWidget);
  });

  test('due text: the server label when there is no date', () {
    expect(PromisesCard.dueText(const PromiseItem(text: 'x', dueLabel: 'by friday'), _now), 'By friday');
    expect(PromisesCard.dueText(const PromiseItem(text: 'x'), _now), isNull);
    expect(PromisesCard.dueText(PromiseItem(text: 'x', dueAtMs: _at(_now.add(const Duration(hours: 2)))), _now),
        'Due today');
  });
}
