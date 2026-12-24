import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../features/shopping/shop_handoff.dart';
import '../models/reminder.dart';
import '../core/log.dart';
import 'api_service.dart';
import 'auth_service.dart';
import 'focus_service.dart';

/// Turns backend reminders into LOCAL notifications, so "remind me to
/// call amma at 5" actually rings the phone at 5 — even if the app is
/// closed. Strategy: after every sync, cancel our old schedules and
/// re-schedule every future, not-done reminder (idempotent and simple).
///
/// Android manifest additions required (android/ is generated locally):
///   <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
///   <uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM"/>
///   <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver" />
///   <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver">
///     <intent-filter>
///       <action android:name="android.intent.action.BOOT_COMPLETED"/>
///       <action android:name="android.intent.action.QUICKBOOT_POWERON"/>
///     </intent-filter>
///   </receiver>
class ReminderNotifications {
  ReminderNotifications._();
  static final ReminderNotifications instance = ReminderNotifications._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  // v2 channel: reminders play on the ALARM stream, like a clock app —
  // the first live test fired silently because the phone was on mute and
  // the old channel used the notification stream, which mute silences.
  // (A new id is required: Android freezes a channel's audio attributes
  // at creation, so the old 'hari_reminders' can never be upgraded.)
  // WAKE-UP reminders: the alarm stream (audible on a muted phone), max
  // importance, and a full-screen intent so a locked or sleeping phone
  // shows the alarm instead of a banner nobody sees. Reserved for
  // reminders the user explicitly asked to be woken for.
  static const _alarmChannel = AndroidNotificationDetails(
    'hari_reminders_alarm',
    'Wake-Up Reminders',
    channelDescription: 'Reminders set to ring as a wake-up alarm',
    importance: Importance.max,
    priority: Priority.high,
    category: AndroidNotificationCategory.alarm,
    audioAttributesUsage: AudioAttributesUsage.alarm,
    fullScreenIntent: true,
  );

  // ORDINARY reminders: a normal notification on the notification stream.
  // An app that blares an alarm for "buy milk" gets uninstalled, so this
  // is the default and the loud channel is opt-in.
  static const _softChannel = AndroidNotificationDetails(
    'hari_reminders_soft',
    'Reminders',
    channelDescription: 'Everyday reminders set through your assistant',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
    category: AndroidNotificationCategory.reminder,
  );

  // The focus countdown is LOW importance (it sits in the shade, it never
  // pops or sounds), and only its end rings.
  static const int focusCountdownId = 0x3F0F0C01;
  static const int focusDoneId = 0x3F0F0C02;

  /// The shopping trip's "Shopping · 1 of 7 · Next: curd" (build 124).
  static const int shoppingId = 0x3F0F0C03;
  static const String shoppingPayload = 'shopping';

  /// A reminder's own payload, "reminder:<id>" (2026-09-30): its tap opens
  /// the reminder pop-up.
  static const String reminderPayload = 'reminder:';

  /// The reminders as last fetched: the pop-up watches for the next one
  /// due while the app is open.
  final ValueNotifier<List<Reminder>> synced = ValueNotifier(const []);

  /// Where a tapped notification goes ('focus', 'reminder:<id>'). The shell sets
  /// it once it can navigate; a tap that launched the app waits for it.
  static void Function(String payload)? _onOpen;
  static String? _launchPayload;
  static set onOpen(void Function(String payload)? f) {
    _onOpen = f;
    final p = _launchPayload;
    if (f != null && p != null) {
      _launchPayload = null;
      f(p);
    }
  }

  /// A tap's destination: the notification's payload, and for a tap on one
  /// of its buttons, "payload:button" ('shopping:next').
  @visibleForTesting
  static String? destinationOf(NotificationResponse r) {
    final p = r.payload;
    if (p == null || p.isEmpty) return null;
    final action = r.actionId;
    return action == null || action.isEmpty ? p : '$p:$action';
  }

  static void _tapped(NotificationResponse r) {
    final p = destinationOf(r);
    if (p == null) return;
    route(p);
  }

  /// Opens a payload's destination now, or once the shell can navigate
  /// (a push that launched the app).
  static void route(String p) {
    final f = _onOpen;
    if (f != null) {
      f(p);
    } else {
      _launchPayload = p;
    }
  }

  Future<void> init() async {
    if (_ready) return;
    try {
      tzdata.initializeTimeZones();
      try {
        tz.setLocalLocation(
            tz.getLocation(await FlutterTimezone.getLocalTimezone()));
      } catch (_) {
        // Unknown zone name — tz.local falls back to UTC; times still fire,
        // just scheduled via absolute UTC instants (we pass exact moments).
      }
      await _plugin.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(),
        ),
        // A tap on a reminder or the focus timer opens its screen.
        onDidReceiveNotificationResponse: _tapped,
      );
      try {
        final launch = await _plugin.getNotificationAppLaunchDetails();
        final r = launch?.notificationResponse;
        if (launch?.didNotificationLaunchApp == true && r != null) _tapped(r);
      } catch (_) {}
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.requestNotificationsPermission();
      // The channel FCM banners land in (see manifest meta-data): named
      // and user-tunable instead of an auto-created "Miscellaneous".
      // Both reminder channels are created up front so their names and
      // importance are what the user sees in Android's settings — and so
      // the loud one can be turned down there without losing the quiet one.
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        'hari_reminders_soft',
        'Reminders',
        description: 'Everyday reminders set through your assistant',
        importance: Importance.defaultImportance,
      ));
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        'hari_reminders_alarm',
        'Wake-Up Reminders',
        description: 'Reminders set to ring as a wake-up alarm.',
        importance: Importance.max,
      ));
      // URGENT ALERTS from a contact (2026-11-21): a chime and a lock-screen
      // banner. Since 2026-12-05 both rings (the second 5 min later, only
      // if unseen) use this channel; urgent_alert.wav is our own generated
      // chime (tool/make_urgent_chime.py). The loud channel stays for
      // alerts already on a phone.
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        urgentChannel,
        'Urgent Alerts',
        description: 'An urgent message from a contact, sent through their assistant',
        importance: Importance.max,
        // The app's own chime (res/raw), unlike any other alert.
        sound: RawResourceAndroidNotificationSound('urgent_alert'),
        playSound: true,
      ));
      await android?.createNotificationChannel(AndroidNotificationChannel(
        urgentLoudChannel,
        'Urgent Alerts (Not Yet Seen)',
        description: 'Repeats an urgent alert, louder, until you open it',
        importance: Importance.max,
        sound: const RawResourceAndroidNotificationSound('urgent_alert_long'),
        playSound: true,
        audioAttributesUsage: AudioAttributesUsage.alarm,
        enableVibration: true,
        vibrationPattern: Int64List.fromList([0, 900, 300, 900, 300, 900]),
        enableLights: true,
      ));
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        'hari_default',
        'Messages & Alerts',
        description: 'Messages from your circle, call prompts and updates',
        importance: Importance.high,
      ));
      _ready = true;
    } catch (_) {
      // Notifications unavailable (e.g. manifest not set up) — reminders
      // still exist on the Today screen; nothing crashes.
    }
  }

  /// Show a notification RIGHT NOW on the general channel. Used for
  /// pushes that arrive while the app is in the foreground — Android
  /// hands those to the app instead of displaying them, and swallowing
  /// them made every admin/server notification invisible whenever the
  /// app was open (which is exactly when people test).
  Future<void> showNow(String title, String body, {String? payload}) async {
    if (!_ready) await init();
    if (!_ready) return;
    try {
      await _plugin.show(
        // Below the focus ids, whatever the clock says.
        DateTime.now().millisecondsSinceEpoch & 0x3EFFFFFF,
        title,
        body,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'hari_default',
            'Messages & Alerts',
            channelDescription:
                'Messages from your circle, call prompts and updates',
            importance: Importance.high,
            priority: Priority.high,
          ),
          iOS: DarwinNotificationDetails(),
        ),
        payload: payload,
      );
    } catch (_) {}
  }

  // Channel ids carry the tone: Android never changes a channel's sound
  // once created, so a new tone needs a new id.
  static const urgentChannel = 'hari_emergency';
  static const urgentLoudChannel = 'hari_emergency_loud';

  /// An urgent alert while the app is open (Android does not show the push
  /// itself then). Each [ring] gets its own banner: a replaced banner makes
  /// no sound on Android. [loud] uses the alarm-volume channel.
  Future<void> showUrgent(int alertId, String title, String body,
      {bool loud = false, int ring = 1}) async {
    if (!_ready) await init();
    if (!_ready) return;
    try {
      await _plugin.show(
        // Its own id per ring: replacing the first banner would be silent.
        0x3F000000 + ((alertId & 0x3FFFF) << 2) + (ring & 3),
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            loud ? urgentLoudChannel : urgentChannel,
            loud ? 'Urgent Alerts (Not Yet Seen)' : 'Urgent Alerts',
            importance: Importance.max,
            priority: Priority.max,
            category: AndroidNotificationCategory.alarm,
            audioAttributesUsage:
                loud ? AudioAttributesUsage.alarm : AudioAttributesUsage.notification,
            fullScreenIntent: loud,
            sound: RawResourceAndroidNotificationSound(
                loud ? 'urgent_alert_long' : 'urgent_alert'),
            visibility: NotificationVisibility.public,
          ),
          iOS: const DarwinNotificationDetails(
              interruptionLevel: InterruptionLevel.timeSensitive),
        ),
        payload: 'urgent:$alertId',
      );
    } catch (_) {}
  }

  /// Pull reminders from the backend and (re)schedule notifications.
  /// Fire-and-forget safe; call after sign-in, after every assistant
  /// answer, and whenever the Today screen edits a reminder.
  Future<List<Reminder>> sync() async {
    List<Reminder> reminders = const [];
    final visit = _visit;
    await _uploadOffline();
    try {
      reminders = await ApiService.fetchReminders();
    } catch (_) {
      return reminders;
    }
    // Signed out while this was on its way: these are the last person's.
    if (visit != _visit) return const [];
    synced.value = reminders;
    if (!_ready) await init();
    if (!_ready) return reminders;

    try {
      // A shopping trip's notification is not a reminder: it goes with the
      // rest below and is put back — unless the owner swiped it away.
      final shopTrip = await ShopHandoffRunner.instance.hasTrip();
      final shopShown = shopTrip && await shoppingShown();
      await _clearForSync(reminders);
      // Android 14+ never auto-grants exact alarms; scheduling in exact
      // mode without the grant THROWS. Detect once and fall back to
      // inexact (fires within a minute or so — late beats never).
      var mode = AndroidScheduleMode.exactAllowWhileIdle;
      try {
        final android = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        if (android != null &&
            await android.canScheduleExactNotifications() != true) {
          mode = AndroidScheduleMode.inexactAllowWhileIdle;
        }
      } catch (_) {}
      final now = DateTime.now();
      var scheduled = 0, failedCount = 0;
      for (final r in reminders) {
        if (visit != _visit) break;
        if (r.done || r.dueAt == null || r.dueAt!.isBefore(now)) continue;
        // PER-REMINDER isolation: one bad row must not abort the loop —
        // the old whole-loop try ran after cancelAll(), so a single throw
        // silently destroyed every scheduled reminder.
        try {
          await _plugin.zonedSchedule(
            r.id, // stable id → editing a reminder replaces its notification
            'Reminder',
            r.text,
            tz.TZDateTime.from(r.dueAt!, tz.local),
            NotificationDetails(
              android: r.isAlarm ? _alarmChannel : _softChannel,
              iOS: const DarwinNotificationDetails(),
            ),
            androidScheduleMode: mode,
            // A tap opens the reminder's pop-up (reminder_popup.dart).
            payload: '$reminderPayload${r.id}',
          );
          scheduled++;
        } catch (e) {
          failedCount++;
          AppLog.add('remind', 'schedule failed for #${r.id}: $e');
        }
      }
      AppLog.add('remind',
          'scheduled $scheduled reminder alarm(s)${failedCount > 0 ? ", $failedCount failed" : ""} (${mode == AndroidScheduleMode.exactAllowWhileIdle ? "exact" : "inexact"})');
      if (visit != _visit) {
        await _plugin.cancelAll();
        return const [];
      }
      // Reminders made offline and not yet on the server ring too.
      for (final o in await offlineReminders()) {
        await _scheduleOffline(o.$1, o.$2, mode);
      }
      // The clearing above also took a running focus countdown: put it back.
      await FocusService.instance.rearm();
      if (shopTrip) await ShopHandoffRunner.instance.rearm(stillShown: shopShown);
    } catch (e) {
      AppLog.add('remind', 'sync failed: $e');
    }
    return reminders;
  }

  /// One count for each time an account leaves this phone: an answer that
  /// was asked for before then is not used after it.
  int _visit = 0;

  /// Clears what [sync] is about to set again. What still needs the owner
  /// stays in the shade: this used to clear all of it, so a reminder that
  /// rang, or an urgent alert, was gone as soon as the app opened for
  /// something else (2026-12-25).
  Future<void> _clearForSync(List<Reminder> reminders) async {
    await _plugin.cancelAllPendingNotifications();
    final List<ActiveNotification> shown;
    try {
      shown = await _plugin.getActiveNotifications();
    } catch (_) {
      return; // the phone cannot say what is there: leave it
    }
    final open = {for (final r in reminders) if (!r.done) r.id};
    for (final n in shown) {
      if (n.id != null && !staysShown(n.channelId, n.id!, open)) await _plugin.cancel(n.id!, tag: n.tag);
    }
  }

  /// Whether a notification stays through a [sync]; [open] are the ids of
  /// the reminders not yet done.
  @visibleForTesting
  static bool staysShown(String? channel, int id, Set<int> open) => switch (channel) {
        urgentChannel || urgentLoudChannel => true,
        'hari_reminders_soft' || 'hari_reminders_alarm' => id >= _offlineIds || open.contains(id),
        _ => false,
      };

  /// The owner has opened or read an urgent message: its banners go.
  Future<void> clearUrgent() async {
    try {
      for (final n in await _plugin.getActiveNotifications()) {
        if (n.id != null && (n.channelId == urgentChannel || n.channelId == urgentLoudChannel)) {
          await _plugin.cancel(n.id!, tag: n.tag);
        }
      }
    } catch (e) {
      AppLog.add('remind', 'urgent banners not cleared: $e');
    }
  }

  // ---------------------------------------------------- offline reminders

  static const _offlineBase = 'offline_reminders_v1';

  /// One list per account (2026-12-24): a reminder set offline used to be
  /// uploaded into whichever account signed in next on this phone.
  static String get _offlineKey {
    final uid = AuthService.instance.user?.id;
    // -1: signed in offline, before the account was read. Whoever it is
    // finds the list once their id is known.
    return uid == null || uid <= 0 ? _offlineBase : '$_offlineBase:$uid';
  }

  /// The account left this phone: nothing of theirs rings here any more.
  /// What they set offline waits for them to sign in again.
  Future<void> forgetAccount() async {
    _visit++;
    synced.value = const [];
    try {
      if (!_ready) await init();
      if (_ready) await _plugin.cancelAll();
    } catch (e) {
      AppLog.add('remind', 'could not clear reminders: $e');
    }
  }

  /// Reminders set while the server could not be reached (the offline
  /// helper, 2026-12-15): kept on the phone, ringing from the phone, and
  /// sent to the server at the next [sync] that reaches it.
  Future<List<(String, DateTime)>> offlineReminders() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _offlineKey;
      // Saved before lists were per account: the person using the app now.
      final old = prefs.getStringList(_offlineBase);
      if (old != null && key != _offlineBase) {
        await prefs.setStringList(key, [...?prefs.getStringList(key), ...old]);
        await prefs.remove(_offlineBase);
      }
      final raw = prefs.getStringList(key) ?? const [];
      return [
        for (final r in raw)
          if (jsonDecode(r) case {'text': final String t, 'at': final int at})
            (t, DateTime.fromMillisecondsSinceEpoch(at)),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveOffline(List<(String, DateTime)> list, {String? key}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(key ?? _offlineKey, [
      for (final r in list) jsonEncode({'text': r.$1, 'at': r.$2.millisecondsSinceEpoch}),
    ]);
  }

  /// Saves the reminder on the server when it answers, otherwise on the
  /// phone (it rings from here, and is uploaded later). False only when
  /// neither worked.
  Future<bool> remind(String text, DateTime at) async {
    try {
      await ApiService.createReminder(text, at);
      sync().ignore();
      return true;
    } catch (_) {}
    try {
      final list = await offlineReminders();
      list.add((text, at));
      await _saveOffline(list);
      if (!_ready) await init();
      if (_ready) await _scheduleOffline(text, at, await _scheduleMode());
      AppLog.add('remind', 'saved on the phone until the server answers');
      return true;
    } catch (e) {
      AppLog.add('remind', 'offline reminder failed: $e');
      return false;
    }
  }

  Future<void> _scheduleOffline(String text, DateTime at, AndroidScheduleMode mode) async {
    if (!at.isAfter(DateTime.now())) return;
    try {
      await _plugin.zonedSchedule(
        offlineIdFor(text, at),
        'Reminder',
        text,
        tz.TZDateTime.from(at, tz.local),
        const NotificationDetails(android: _softChannel, iOS: DarwinNotificationDetails()),
        androidScheduleMode: mode,
      );
    } catch (e) {
      AppLog.add('remind', 'offline schedule failed: $e');
    }
  }

  static const _offlineIds = 1500000000;

  /// A notification id of its own, far above the server's reminder ids.
  @visibleForTesting
  static int offlineIdFor(String text, DateTime at) =>
      _offlineIds + (Object.hash(text, at.millisecondsSinceEpoch) & 0x1FFFFFFF) % 600000000;

  /// Sends the phone's reminders to the server; each one that is saved there
  /// leaves the phone's list (the server's copy rings from then on).
  Future<void> _uploadOffline() async {
    // Whose list this is, decided once: they may sign out while it is sent.
    final key = _offlineKey;
    final visit = _visit;
    final list = await offlineReminders();
    if (list.isEmpty || visit != _visit) return;
    final left = <(String, DateTime)>[];
    for (final r in list) {
      if (!r.$2.isAfter(DateTime.now())) continue; // already rang from the phone
      if (visit != _visit) {
        left.add(r); // waits for them to sign in again
        continue;
      }
      try {
        await ApiService.createReminder(r.$1, r.$2);
      } catch (_) {
        left.add(r);
      }
    }
    try {
      await _saveOffline(left, key: key);
    } catch (_) {}
  }

  Future<AndroidScheduleMode> _scheduleMode() async {
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (android != null && await android.canScheduleExactNotifications() != true) {
        return AndroidScheduleMode.inexactAllowWhileIdle;
      }
    } catch (_) {}
    return AndroidScheduleMode.exactAllowWhileIdle;
  }

  static String _clock(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'am' : 'pm'}';
  }

  /// The focus countdown in the notification shade (a count-down
  /// chronometer the system keeps ticking, so the app needs no timer of
  /// its own) and the "Focus done — take 5?" alert at [endsAt].
  Future<void> showFocus({required DateTime endsAt, required String label, required bool rest}) async {
    if (!_ready) await init();
    if (!_ready) return;
    final left = endsAt.difference(DateTime.now());
    if (left <= Duration.zero) return;
    try {
      await _plugin.show(
        focusCountdownId,
        rest ? 'Break' : (label.isEmpty ? 'Focus Session' : 'Focus Session: $label'),
        'Ends at ${_clock(endsAt)}',
        NotificationDetails(
          android: AndroidNotificationDetails(
            'hari_focus',
            'Focus Timer',
            channelDescription: 'The countdown during a focus session',
            importance: Importance.low,
            priority: Priority.low,
            ongoing: true,
            autoCancel: false,
            onlyAlertOnce: true,
            silent: true,
            showWhen: true,
            when: endsAt.millisecondsSinceEpoch,
            usesChronometer: true,
            chronometerCountDown: true,
            timeoutAfter: left.inMilliseconds,
            category: AndroidNotificationCategory.stopwatch,
          ),
        ),
        payload: 'focus',
      );
      await _plugin.zonedSchedule(
        focusDoneId,
        rest ? 'Break Over' : 'Focus Session Complete',
        rest
            ? 'Ready for the next focus session?'
            : label.isEmpty
                ? 'Well done. Take a five-minute break.'
                : 'Well done on $label. Take a five-minute break.',
        tz.TZDateTime.from(endsAt, tz.local),
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'hari_focus_done',
            'Focus Finished',
            channelDescription: 'When a focus session or break ends',
            importance: Importance.high,
            priority: Priority.high,
            category: AndroidNotificationCategory.reminder,
          ),
          iOS: DarwinNotificationDetails(),
        ),
        androidScheduleMode: await _scheduleMode(),
        payload: 'focus',
      );
    } catch (e) {
      AppLog.add('focus', 'notification failed: $e');
    }
  }

  /// Takes the countdown away, and the end alert too unless [keepAlert].
  Future<void> cancelFocus({bool keepAlert = false}) async {
    try {
      await _plugin.cancel(focusCountdownId);
      if (!keepAlert) await _plugin.cancel(focusDoneId);
    } catch (_) {}
  }

  /// THE SHOPPING TRIP (build 124): "Shopping · 1 of 7", "Next: curd", with
  /// Next and Done. Quiet (it sits in the shade while they shop, like the
  /// focus countdown). Both buttons bring the app to the front first:
  /// Android lets an app open another only while it is on screen, so Next
  /// opens the following thing from there.
  Future<void> showShopping(String title, String body, {required bool hasNext}) async {
    if (!_ready) await init();
    if (!_ready) return;
    try {
      await _plugin.show(
        shoppingId,
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            'hari_shopping',
            'Shopping',
            channelDescription: 'The next item on your list while you shop',
            importance: Importance.low,
            priority: Priority.low,
            ongoing: true,
            autoCancel: false,
            onlyAlertOnce: true,
            silent: true,
            showWhen: false,
            category: AndroidNotificationCategory.status,
            styleInformation: BigTextStyleInformation(body),
            actions: [
              if (hasNext)
                const AndroidNotificationAction('next', 'Next',
                    showsUserInterface: true, cancelNotification: false),
              const AndroidNotificationAction('done', 'Done', showsUserInterface: true),
            ],
          ),
        ),
        payload: shoppingPayload,
      );
    } catch (e) {
      AppLog.add('shop', 'notification failed: $e');
    }
  }

  Future<void> cancelShopping() async {
    try {
      await _plugin.cancel(shoppingId);
    } catch (e) {
      AppLog.add('shop', 'could not take the notification away: $e');
    }
  }

  /// Is the trip's notification still in the shade? When the phone cannot
  /// say, it is assumed to be (a trip is never ended on a guess).
  Future<bool> shoppingShown() async {
    try {
      final active = await _plugin.getActiveNotifications();
      return active.any((n) => n.id == shoppingId);
    } catch (_) {
      return true;
    }
  }
}
