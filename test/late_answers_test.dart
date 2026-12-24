// What the phone keeps through a refresh, and what a late answer may do after
// signing out: nothing (2026-12-25).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myassistant/models/brief.dart';
import 'package:myassistant/features/wallet/wallet_service.dart';
import 'package:myassistant/services/api_service.dart';
import 'package:myassistant/services/brief_service.dart';
import 'package:myassistant/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late List<Map<String, Object?>> shade;
  late Map<String, Future<Object> Function()> answers;

  setUpAll(() async {
    FlutterLocalNotificationsPlatform.instance = AndroidFlutterLocalNotificationsPlugin();
    messenger.setMockMethodCallHandler(const MethodChannel('flutter_timezone'), (_) async => 'Asia/Kolkata');
    messenger.setMockMethodCallHandler(const MethodChannel('dexterous.com/flutter/local_notifications'), (c) async {
      calls.add(c);
      return switch (c.method) {
        'initialize' || 'requestNotificationsPermission' || 'canScheduleExactNotifications' => true,
        'getActiveNotifications' => shade,
        _ => null,
      };
    });
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    shade = [];
    answers = {};
  });

  // The app keeps one client for as long as it runs: the first use sets it.
  final client = MockClient((r) async {
    final a = answers[r.url.path];
    if (a == null) return http.Response('{"error":"no"}', 404);
    return http.Response(jsonEncode(await a()), 200, headers: {'content-type': 'application/json'});
  });
  void check(String name, Future<void> Function() body) =>
      test(name, () => http.runWithClient(body, () => client));

  Map<String, Object?> shown(int id, String channel) => {'id': id, 'channelId': channel, 'tag': null};
  Map<String, Object?> reminder(int id, Duration when, {bool done = false}) =>
      {'id': id, 'text': 'r$id', 'dueAt': DateTime.now().add(when).millisecondsSinceEpoch, 'done': done};
  Iterable<Object?> ids(String method) =>
      calls.where((c) => c.method == method).map((c) => (c.arguments as Map)['id']);

  check('a refresh keeps rung reminders and urgent alerts, and clears the rest', () async {
    answers['/reminders'] = () async => {
          'reminders': [
            reminder(1, const Duration(minutes: -5)),
            reminder(2, const Duration(minutes: -5), done: true),
            reminder(3, const Duration(hours: 2)),
          ]
        };
    shade = [
      shown(1, 'hari_reminders_soft'), // rang, not done
      shown(2, 'hari_reminders_alarm'), // rang, done since
      shown(9, 'hari_reminders_soft'), // deleted since
      shown(1500000007, 'hari_reminders_soft'), // set offline, rang here
      shown(70, 'hari_emergency'),
      shown(71, 'hari_emergency_loud'),
      shown(80, 'hari_default'),
    ];
    await ReminderNotifications.instance.sync();
    expect(calls.map((c) => c.method), isNot(contains('cancelAll')));
    expect(ids('cancel').toSet(), {2, 9, 80});
    expect(ids('zonedSchedule'), [3]);
  });

  check('reading an urgent message takes all its banners away, and only those', () async {
    shade = [shown(70, 'hari_emergency'), shown(71, 'hari_emergency_loud'), shown(1, 'hari_reminders_soft')];
    await ReminderNotifications.instance.clearUrgent();
    expect(ids('cancel').toSet(), {70, 71});
  });

  check("reminders that arrive after signing out are not set on the next person's phone", () async {
    final reply = Completer<Object>();
    answers['/reminders'] = () => reply.future;
    final sync = ReminderNotifications.instance.sync();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await ReminderNotifications.instance.forgetAccount();
    reply.complete({'reminders': [reminder(5, const Duration(hours: 1))]});
    expect(await sync, isEmpty);
    expect(ReminderNotifications.instance.synced.value, isEmpty);
    expect(ids('zonedSchedule'), isEmpty);
  });

  check("a brief that arrives after signing out is not shown or saved, and the next person's loads", () async {
    final brief = BriefService.instance;
    final reply = Completer<Object>();
    var asked = 0;
    answers['/brief'] = () {
      asked++;
      return asked == 1 ? reply.future : Future.value({'promises': [{'id': 2, 'text': 'theirs'}]});
    };
    final first = brief.refresh(force: true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await brief.reset();
    await brief.refresh(); // the next person's Home opens
    reply.complete({'promises': [{'id': 1, 'text': 'the last person promised'}]});
    await first;
    expect(brief.brief.promises.map((PromiseItem p) => p.text), ['theirs']);
    final saved = (await SharedPreferences.getInstance()).getString('brief_cache_v1');
    expect(saved, contains('theirs'));
    expect(saved, isNot(contains('the last person promised')));
  });

  check("an answer to a session that has ended is no answer, whichever service asked", () async {
    ApiService.sessionToken = 'T1';
    final reply = Completer<Object>();
    answers['/wallet'] = () => reply.future;
    final load = WalletService.instance.load();
    final post = ApiService.postJson('/wallet', {});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    ApiService.sessionToken = null; // signed out
    WalletService.instance.reset();
    ApiService.sessionToken = 'T2'; // someone else signs in
    reply.complete({'enabled': true, 'total': 900});
    expect(await load, isNull);
    expect(await post, isNull);
    expect(WalletService.instance.summary.value, isNull);
  });

  check('a renewed token is still the same session', () async {
    ApiService.sessionToken = 'T1';
    final reply = Completer<Object>();
    answers['/wallet'] = () => reply.future;
    final load = ApiService.getJson('/wallet');
    ApiService.sessionToken = 'T1-new';
    reply.complete({'enabled': true});
    expect(await load, {'enabled': true});
  });
}
