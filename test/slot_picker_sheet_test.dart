// FIND A TIME (2026-12-21): the chips, what a tap asks the assistant, and
// "none of these".
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/widgets/slot_picker_sheet.dart';

void main() {
  const slots = [
    SlotOption(startMs: 1, endMs: 2, label: 'Tue 22 Dec, 4 pm'),
    SlotOption(startMs: 3, endMs: 4, label: 'Wed 23 Dec, 11 am'),
  ];

  test('parses a slot; drops one without a label', () {
    expect(SlotOption.fromJson({'start': 1, 'end': 2, 'label': 'Tue 22 Dec, 4 pm'})!.label, 'Tue 22 Dec, 4 pm');
    expect(SlotOption.fromJson({'start': 1, 'end': 2}), isNull);
  });

  test('the booking ask names the meeting, the time and the length', () {
    expect(SlotPickerSheet.bookingAsk(slots[0], who: 'Ravi', durationMin: 45),
        'Book a meeting with Ravi on Tue 22 Dec, 4 pm for 45 minutes.');
    expect(SlotPickerSheet.bookingAsk(slots[0], title: 'Deck review'),
        'Book "Deck review" on Tue 22 Dec, 4 pm for 30 minutes.');
  });

  testWidgets('a chip picks; "none of these" asks again', (tester) async {
    final asked = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () => SlotPickerSheet.show(c, slots: slots, who: 'Ravi', ask: asked.add),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Pick a time with Ravi'), findsOneWidget);
    await tester.tap(find.text('Wed 23 Dec, 11 am'));
    await tester.pumpAndSettle();
    expect(asked.single, 'Book a meeting with Ravi on Wed 23 Dec, 11 am for 30 minutes.');
    expect(find.text('Pick a time with Ravi'), findsNothing);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('None of these, find other times'));
    await tester.pumpAndSettle();
    expect(asked.last, 'None of those work. Find other times with Ravi.');
  });
}
