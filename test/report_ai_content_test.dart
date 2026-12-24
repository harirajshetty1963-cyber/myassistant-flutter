// REPORTING AI CONTENT (2026-12-24): Google Play asks for a way to report
// what the assistant makes, next to the content and without leaving the app.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/features/assistant/widgets/action_cards.dart';

void main() {
  testWidgets('a written piece can be reported; a reason is needed, words are not', (t) async {
    await t.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: ScriptCard(title: 'Speech', content: 'Words'))));
    await t.tap(find.byTooltip('Report'));
    await t.pumpAndSettle();
    expect(find.text('Report AI Content'), findsOneWidget);
    expect(find.text('Report a Problem'), findsNothing);
    await t.ensureVisible(find.text('Send Report'));
    await t.tap(find.text('Send Report'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Please choose a reason.'), findsOneWidget);
    await t.tap(find.text('False or Misleading'));
    await t.pump();
    final chip = t.widget<ChoiceChip>(find.ancestor(of: find.text('False or Misleading'), matching: find.byType(ChoiceChip)));
    expect(chip.selected, isTrue);
    await t.pump(const Duration(seconds: 6));
  });
}
