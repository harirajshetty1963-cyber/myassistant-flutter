// The theme paints its gradient over every FilledButton. A button that sets a
// colour of its own must say so with ownFill, or that colour never shows.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/design/own_fill.dart';
import 'package:myassistant/theme/app_theme.dart';

void main() {
  test('every filled button with its own colour keeps it', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('app_theme.dart') || f.path.endsWith('own_fill.dart')) continue;
      final parts = f.readAsStringSync().split('FilledButton.styleFrom(').skip(1);
      for (final p in parts) {
        // This call's own arguments: up to its closing bracket.
        var depth = 1, end = 0;
        while (end < p.length && depth > 0) {
          if (p[end] == '(') depth++;
          if (p[end] == ')') depth--;
          end++;
        }
        final args = p.substring(0, end);
        final own = RegExp(r'\bbackgroundColor:(?!\s*Neon\.accentFill\b)').hasMatch(args);
        if (own && !args.contains('ownFill')) bad.add('${f.path}: ${args.split('\n').first}');
      }
    }
    expect(bad, isEmpty);
  });

  testWidgets('ownFill leaves the theme gradient out', (t) async {
    Finder gradient() => find.descendant(
        of: find.byType(FilledButton),
        matching: find.byWidgetPredicate((w) =>
            w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).gradient != null));
    Future<void> show(ButtonStyle? style) => t.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Center(child: FilledButton(style: style, onPressed: () {}, child: const Text('Done')))));
    await show(null);
    expect(gradient(), findsOneWidget);
    await show(FilledButton.styleFrom(backgroundColor: Colors.green, backgroundBuilder: ownFill));
    expect(gradient(), findsNothing);
  });
}
