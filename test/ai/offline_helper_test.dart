// THE OFFLINE HELPER (owner, 2026-12-15): with no internet or no AI
// credits, the phone still opens apps, sets reminders, alarms and timers,
// tells the time and does sums, and says so plainly otherwise.
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/ai/offline_helper.dart';

void main() {
  // Monday 15 December 2026, 2:00 PM.
  final now = DateTime(2026, 12, 15, 14, 0);
  final opened = <String>[];
  final reminders = <(String, DateTime)>[];
  final alarms = <(int, int)>[];
  final timers = <Duration>[];
  final torches = <bool>[];
  var installed = true;

  late OfflineHelper helper;
  setUp(() {
    opened.clear();
    reminders.clear();
    alarms.clear();
    timers.clear();
    torches.clear();
    installed = true;
    helper = OfflineHelper(
      OfflineActions(
        openApp: (n) async {
          opened.add(n);
          return installed;
        },
        addReminder: (t, at) async {
          reminders.add((t, at));
          return true;
        },
        setAlarm: (h, m) async {
          alarms.add((h, m));
          return true;
        },
        setTimer: (d) async {
          timers.add(d);
          return true;
        },
        torch: (on) async {
          torches.add(on);
          return true;
        },
      ),
      now: () => now,
    );
  });

  group('opening apps', () {
    test('"open Swiggy" opens Swiggy', () async {
      expect(await helper.tryAnswer('Open Swiggy'), 'Opening Swiggy.');
      expect(opened, ['Swiggy']);
    });

    test('any app named is opened, with its usual name', () async {
      expect(await helper.tryAnswer('please launch whatsapp'), 'Opening WhatsApp.');
      expect(await helper.tryAnswer('open the phone pe app'), 'Opening PhonePe.');
      expect(await helper.tryAnswer('open my Notes Pro'), 'Opening Notes Pro.');
      expect(opened, ['WhatsApp', 'PhonePe', 'Notes Pro']);
    });

    test('Hindi and Kannada word order', () async {
      await helper.tryAnswer('swiggy kholo');
      await helper.tryAnswer('zomato open maadi');
      expect(opened, ['Swiggy', 'Zomato']);
    });

    test('a known app named anywhere in the sentence', () async {
      expect(await helper.tryAnswer('I want to order food on Swiggy'), 'Opening Swiggy.');
    });

    test('an app that is not on the phone is said so', () async {
      installed = false;
      expect(await helper.tryAnswer('open Rapido'), 'I could not find Rapido on this phone.');
    });
  });

  test('not installed: its Play Store page opens', () async {
    installed = false;
    final stores = <String>[];
    final withStore = OfflineHelper(
      OfflineActions(
        openApp: (_) async => false,
        openStore: (n) async {
          stores.add(n);
          return true;
        },
        addReminder: (_, __) async => true,
        setAlarm: (_, __) async => true,
        setTimer: (_) async => true,
        torch: (_) async => true,
      ),
      now: () => now,
    );
    expect(await withStore.tryAnswer('open Swiggy'), 'Swiggy is not installed. I have opened it in the Play Store.');
    expect(stores, ['Swiggy']);
  });

  group('reminders', () {
    test('"remind me to call Ravi at 5 pm" is set and confirmed', () async {
      final r = await helper.tryAnswer('Remind me to call Ravi at 5 pm');
      expect(reminders.single.$1, 'Call Ravi');
      expect(reminders.single.$2, DateTime(2026, 12, 15, 17, 0));
      expect(r, 'I have set a reminder: call Ravi, at 5:00 PM today.');
    });

    test('"in 10 minutes" and "tomorrow at 9 am"', () async {
      await helper.tryAnswer('remind me in 10 minutes to check the oven');
      await helper.tryAnswer('set a reminder to pay rent tomorrow at 9 am');
      expect(reminders[0].$1, 'Check the oven');
      expect(reminders[0].$2, DateTime(2026, 12, 15, 14, 10));
      expect(reminders[1].$1, 'Pay rent');
      expect(reminders[1].$2, DateTime(2026, 12, 16, 9, 0));
    });

    test('a time already past today goes to tomorrow; a bare hour to the evening', () async {
      await helper.tryAnswer('remind me to walk at 7 am');
      await helper.tryAnswer('remind me to call mom at 6');
      expect(reminders[0].$2, DateTime(2026, 12, 16, 7, 0));
      expect(reminders[1].$2, DateTime(2026, 12, 15, 18, 0));
    });

    test('no time given: asks for one and sets nothing', () async {
      final r = await helper.tryAnswer('remind me to buy milk');
      expect(r, contains('tell me the time'));
      expect(reminders, isEmpty);
    });
  });

  // Tuesday 15 December 2026, 2 PM.
  group('the right day and time, or none (2026-12-24)', () {
    test('weekdays and the day after tomorrow', () async {
      await helper.tryAnswer('remind me to call Ravi on Friday at 5 pm');
      await helper.tryAnswer('remind me to pay rent day after tomorrow at 9 am');
      await helper.tryAnswer('remind me to stretch on Tuesday at 10 am');
      expect(reminders[0], ('Call Ravi', DateTime(2026, 12, 18, 17)));
      expect(reminders[1], ('Pay rent', DateTime(2026, 12, 17, 9)));
      expect(reminders[2].$2, DateTime(2026, 12, 22, 10), reason: 'today at 10 is over');
    });

    test('a number of people is not the time', () async {
      await helper.tryAnswer('remind me to book a table for 2 at 8 pm');
      expect(reminders.single, ('Book a table for 2', DateTime(2026, 12, 15, 20)));
    });

    test('repeats and dates are said to be beyond it, never set wrongly', () async {
      for (final s in ['remind me every day at 9 am to walk', 'remind me on 25 December at 9 am to call mom',
          'remind me to pay on the 5th at 10 am']) {
        expect(await helper.tryAnswer(s), OfflineHelper.beyondLine, reason: s);
      }
      expect(reminders, isEmpty);
      expect(await helper.tryAnswer('set an alarm for 6 am on Friday'), contains('next 24 hours'));
      expect(alarms, isEmpty);
    });

    test('"may" the verb is not the month', () async {
      await helper.tryAnswer('remind me that I may leave at 5 pm');
      expect(reminders, hasLength(1));
    });

    test('a question naming an everyday word opens nothing', () async {
      for (final s in ['which phone is best under 20000', 'my contacts are missing', 'why is Swiggy so slow']) {
        expect(await helper.tryAnswer(s), isNull, reason: s);
      }
      expect(opened, isEmpty);
      expect(await helper.tryAnswer('open camera'), 'Opening Camera.');
    });
  });

  group('alarm, timer, torch', () {
    test('alarm', () async {
      expect(await helper.tryAnswer('set an alarm for 6 am'), 'Your alarm is set for 6:00 AM tomorrow.');
      expect(alarms.single, (6, 0));
    });

    test('timer', () async {
      expect(await helper.tryAnswer('set a timer for 10 minutes'), 'Your timer is set for 10 minutes.');
      expect(await helper.tryAnswer('5 second timer'), 'Your timer is set for 5 seconds.');
      expect(timers, [const Duration(minutes: 10), const Duration(seconds: 5)]);
    });

    test('torch on and off', () async {
      expect(await helper.tryAnswer('turn on the torch'), 'The torch is on.');
      expect(await helper.tryAnswer('switch off the flashlight'), 'The torch is off.');
      expect(torches, [true, false]);
    });
  });

  group('time, date and sums', () {
    test('time and date', () async {
      expect(await helper.tryAnswer('what time is it?'), 'It is 2:00 PM.');
      expect(await helper.tryAnswer("what's the date today"), 'Today is Tuesday, 15 December 2026.');
    });

    test('sums', () async {
      expect(await helper.tryAnswer('what is 25 times 4'), 'That is 100.');
      expect(await helper.tryAnswer('12.5 + 2.5'), 'That is 15.');
      expect(await helper.tryAnswer('10 divided by 4'), 'That is 2.50.');
      expect(await helper.tryAnswer('7 / 0'), 'A number cannot be divided by zero.');
    });
  });

  group('anything else', () {
    test('not something the phone can do alone: null', () async {
      expect(await helper.tryAnswer('explain quantum physics to me'), isNull);
      expect(await helper.tryAnswer(''), isNull);
    });

    test('offline: connect to the internet; credits out: never "recharge", try later', () async {
      expect(await helper.answer('write me a poem', OfflineReason.offline), OfflineHelper.offlineLine);
      expect(await helper.answer('write me a poem', OfflineReason.walletEmpty), OfflineHelper.laterLine);
      // Our own credits gone: the user is not asked to pay for our problem.
      expect(await helper.answer('write me a poem', OfflineReason.unavailable), OfflineHelper.laterLine);
      expect(OfflineHelper.laterLine, isNot(contains('recharge')));
      expect(await helper.answer('write me a poem', OfflineReason.unknown), isNull);
      expect(await helper.answer('open swiggy', OfflineReason.unknown), 'Opening Swiggy.');
    });

    test('an action that throws is reported, never a crash', () async {
      final broken = OfflineHelper(
        OfflineActions(
          openApp: (_) => Future.error(StateError('x')),
          addReminder: (_, __) => Future.error(StateError('x')),
          setAlarm: (_, __) async => false,
          setTimer: (_) async => false,
          torch: (_) async => false,
        ),
        now: () => now,
      );
      expect(await broken.tryAnswer('open swiggy'), 'I could not find Swiggy on this phone.');
      expect(await broken.tryAnswer('remind me to x at 5 pm'), 'I could not set the reminder. Please try again.');
    });
  });

  test('the app is found inside what the phone heard', () async {
    for (final said in ['open you tube', 'Open YouTube and play some songs', 'open YouTube app please',
        'open insta', 'open whats app', 'can you open youtube music']) {
      opened.clear();
      await helper.tryAnswer(said);
      expect(opened.length, 1, reason: said);
    }
    opened.clear();
    await helper.tryAnswer('open you tube');
    await helper.tryAnswer('Open YouTube and play some songs');
    await helper.tryAnswer('open insta');
    await helper.tryAnswer('open whats app');
    await helper.tryAnswer('can you open youtube music');
    await helper.tryAnswer('open keep notes and write milk');
    expect(opened, ['YouTube', 'YouTube', 'Instagram', 'WhatsApp', 'YouTube Music', 'Keep Notes']);
  });
}
