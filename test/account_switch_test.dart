// One phone, two people, or one person out and in again: nothing of the last
// session is used for the next, and the same person gets everything back
// (2026-12-25).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myassistant/features/assistant/state/assistant_engine.dart';
import 'package:myassistant/features/draft/draft_pad.dart';
import 'package:myassistant/features/home/order_strip.dart';
import 'package:myassistant/features/home/ride_strip.dart';
import 'package:myassistant/models/brief.dart';
import 'package:myassistant/services/api_service.dart';
import 'package:myassistant/services/auth_service.dart';
import 'package:myassistant/services/brief_service.dart';
import 'package:myassistant/services/call_notes_service.dart';
import 'package:myassistant/services/call_recording_watcher.dart';
import 'package:myassistant/services/home_widgets.dart';
import 'package:myassistant/services/notification_service.dart';
import 'package:myassistant/services/shortcut_runner.dart';
import 'package:myassistant/services/sign_out_cleanup.dart';
import 'package:myassistant/shell/home_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final auth = AuthService.instance;
  auth.onSignOut(SignOutCleanup.run);
  final asked = <String>[];
  late Map<String, Future<Object> Function()> answers;
  final client = MockClient((r) async {
    asked.add('${r.method} ${r.url.path} ${r.headers['Authorization']} ${r.body}');
    final a = answers[r.url.path];
    if (a == null) return http.Response('{"error":"no"}', 404);
    return http.Response(jsonEncode(await a()), 200, headers: {'content-type': 'application/json'});
  });
  void check(String name, Future<void> Function() body) =>
      test(name, () => http.runWithClient(body, () => client));

  void signIn(int id) {
    ApiService.sessionToken = 'T$id';
    auth.user = AppUser(id: id, provider: 'email');
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    asked.clear();
    answers = {};
    for (final c in [
      'plugins.it_nomads.com/flutter_secure_storage',
      'plugins.flutter.io/path_provider',
      'github.com/QuisApp/flutter_contacts',
      'xyz.canardoux.flutter_sound_player',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(c), (_) async => null);
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/permissions/methods'),
        (c) async => c.method == 'requestPermissions' ? {for (final p in c.arguments as List) p: 0} : 0);
  });

  check('signing out tells the server this phone is no longer theirs', () async {
    signIn(1);
    answers['/profile/details'] = () async => {'ok': true};
    await auth.signOut();
    expect(asked.where((a) => a.startsWith('PUT /profile/details Bearer T1') && a.contains('"fcm_token":""')),
        hasLength(1));
    expect(auth.isSignedIn, isFalse);
  });

  String kept(String text) =>
      jsonEncode({'text': text, 'at': DateTime.now().add(const Duration(hours: 3)).millisecondsSinceEpoch});

  check('signing out while offline reminders are sent keeps the rest for that person only', () async {
    SharedPreferences.setMockInitialValues({'offline_reminders_v1:1': [kept('one'), kept('two')]});
    signIn(1);
    final first = Completer<Object>();
    answers['/reminders'] = () => first.future;
    final syncing = ReminderNotifications.instance.sync();
    await pumpEventQueue();
    await auth.signOut();
    signIn(2);
    first.complete({'reminder': {'id': 9, 'text': 'one', 'dueAt': 0, 'done': false}});
    await syncing;
    expect(asked.where((a) => a.startsWith('POST /reminders') && a.contains('two')), isEmpty);
    expect(await ReminderNotifications.instance.offlineReminders(), isEmpty, reason: 'not the next person');
    signIn(1);
    final left = [for (final r in await ReminderNotifications.instance.offlineReminders()) r.$1];
    expect(left, contains('two'));
  });

  check('a reminder set before the account was read reaches whoever it is', () async {
    signIn(-1);
    await ReminderNotifications.instance.remind('call Ravi', DateTime.now().add(const Duration(hours: 2)));
    signIn(4);
    expect([for (final r in await ReminderNotifications.instance.offlineReminders()) r.$1], ['call Ravi']);
  });

  check('agreeing to call notes is each person’s own', () async {
    final watcher = CallRecordingWatcher.instance;
    signIn(1);
    answers['/calls/analysis'] = () async => {'enabled': true, 'consentAt': 5};
    expect(await watcher.consentAt(), 5);
    await auth.signOut();
    signIn(2);
    answers['/calls/analysis'] = () async => {'enabled': true, 'consentAt': 0};
    expect(await watcher.consentAt(), 0);
    // The last person's answer arriving late is not the next one's either.
    final late_ = Completer<Object>();
    answers['/calls/analysis'] = () => late_.future;
    final asking = watcher.consentAt();
    await pumpEventQueue();
    watcher.stop();
    late_.complete({'enabled': true, 'consentAt': 7});
    expect(await asking, 0);
    answers['/calls/analysis'] = () async => {'enabled': true, 'consentAt': 0};
    expect(await watcher.consentAt(), 0);
  });

  check('the background scan learns the answer again after signing in', () async {
    signIn(1);
    answers['/calls/analysis'] = () async => {'enabled': true, 'consentAt': 5};
    CallNotesService.instance.start();
    await pumpEventQueue();
    CallRecordingWatcher.instance.stop();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(CallNotesService.prefsKey), isTrue);
    await auth.signOut();
    expect(prefs.getBool(CallNotesService.prefsKey), isNull);
  });

  check('a ride, an order, a draft, the day widget and a running shortcut leave with their owner', () async {
    final widget = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('hari/widgets'), (c) async {
      if (c.method == 'saveDay') widget.add((c.arguments as Map)['next']);
      return null;
    });
    signIn(1);
    answers['/rides/active'] = () async => {'ride': {'id': 3, 'otp': '4821', 'status': 'accepted'}};
    answers['/orders/active'] = () async => {'orders': [{'id': 8, 'status': 'placed'}]};
    await RideService.instance.refresh();
    await OrderService.instance.refresh();
    DraftPad.instance.text.text = 'Notice to the tenant';
    await HomeWidgetsService.instance.syncDay(TodayBrief.fromJson({
      'agenda': [{'kind': 'reminder', 'title': 'Clinic review'}],
    }));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(ShortcutRunner.tailKey, '{}');
    expect(RideService.instance.ride.value?.otp, '4821');
    expect(OrderService.instance.orders.value, hasLength(1));
    expect(widget, [contains('Clinic review')]);

    await auth.signOut();
    expect(RideService.instance.ride.value, isNull);
    expect(OrderService.instance.orders.value, isEmpty);
    expect(DraftPad.instance.text.text, isEmpty);
    expect(widget.last, '');
    expect(prefs.getString(ShortcutRunner.tailKey), isNull);
  });

  testWidgets('signing back in to the same account starts Home again', (t) async {
    final ran = <bool>[];
    Future<void> visit() async {
      signIn(1);
      await t.pumpWidget(const MaterialApp(home: HomeShell()));
      await t.pump(const Duration(milliseconds: 400));
      ran.add(BriefService.instance.running);
    }

    final old = FlutterError.onError;
    FlutterError.onError = (_) {}; // drawn with the test font: not what is checked
    await visit();
    await t.pumpWidget(const SizedBox());
    // Partly on the test's clock, partly on the real one: both are moved on.
    var out = false;
    unawaited(auth.signOut().then((_) => out = true));
    for (var i = 0; i < 40 && !out; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(seconds: 1));
    }
    ran.add(out);
    ran.add(BriefService.instance.running);
    await visit();
    AssistantEngine.instance.cancelReconnect();
    CallRecordingWatcher.instance.stop();
    await t.pumpWidget(const SizedBox());
    unawaited(BriefService.instance.reset());
    await t.pump(const Duration(minutes: 2));
    FlutterError.onError = old;
    expect(ran, [true, true, false, true]);
  });
}
