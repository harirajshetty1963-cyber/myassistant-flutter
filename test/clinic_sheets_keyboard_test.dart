// The clinic's forms stay above the keyboard. They once measured it from the
// page behind them, which never hears of it, and the keyboard covered the
// fields and the Save button (2026-12-25).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/screens/clinic/clinic_sheets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support_screens_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final server = ScreensServer('test/fixtures/screens.json')..persona = 'doctor';
  setUpAll(() => HttpOverrides.global = server);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final forms = <String, void Function(BuildContext)>{
    'choose a patient': pickPatient,
    'follow-up': scheduleFollowUp,
    'payment': recordPayment,
    'appointment': bookAppointment,
    'running late': (c) => runningLate(c, patientsLeft: 6),
  };
  for (final e in forms.entries) {
    testWidgets('${e.key}: nothing is behind the keyboard', (t) async {
      t.view.physicalSize = const Size(640, 1280);
      t.view.devicePixelRatio = 2;
      t.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      late BuildContext page;
      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: Builder(builder: (c) {
        page = c;
        return const SizedBox.expand();
      }))));
      e.value(page);
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      t.view.viewInsets = const FakeViewPadding(bottom: 560); // 280 dp
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      final sheet = find.byType(BottomSheet);
      final scroll = find.descendant(of: sheet, matching: find.byType(Scrollable));
      final inside = scroll.evaluate().isNotEmpty
          ? scroll.first
          : find.descendant(of: sheet, matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)).last;
      expect(t.getRect(inside).bottom, lessThan(640 - 280 + 0.01));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(minutes: 1));
    });
  }
}
