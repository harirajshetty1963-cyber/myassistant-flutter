import 'dart:async';

import '../screens/chat_screen.dart' show ChatThreadScreen;
import '../screens/chat_group_screen.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'self_check.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:myassistant/services/api_service.dart';

import '../core/log.dart';
import '../features/home/ride_strip.dart';
import '../features/home/order_strip.dart';
import '../features/assistant/state/assistant_engine.dart';
import 'app_feedback.dart';
import 'app_update_service.dart';
import 'notification_service.dart';
import 'avatar_message_service.dart';
import 'brief_service.dart';
import 'call_service.dart';
import '../screens/listing/my_listing_screen.dart' show ListingNav;
import '../features/wallet/wallet_screen.dart' show WalletNav;
import 'listing_service.dart';
import 'connect_service.dart';

/// Registers this device with the backend so other people's agents can
/// reach the user.
///
/// The FCM token is stored against the USER's row, so registering it needs
/// a signed-in session. This used to run from main() before sign-in: the
/// PUT went out unauthenticated, failed silently, and no token was ever
/// stored — so a message from someone else's agent produced no
/// notification at all and only surfaced whenever the app next happened to
/// be opened. Registration is therefore split in two:
///
///   init()       at startup — listeners only, no permission prompt, no
///                network. Safe before anyone has signed in.
///   syncToken()  after sign-in — asks permission, then registers.
///
/// syncToken() is idempotent and re-tries on every call until it succeeds,
/// because the first attempt can legitimately fail (offline, permission
/// not yet granted) and a device that never registers is a person who
/// silently stops receiving messages.
class PushService {
  PushService._();
  static final PushService instance = PushService._();

  bool _listenerAttached = false;
  String? _registeredToken;

  /// Startup wiring. Deliberately does NOT request permission: at cold
  /// start the user has not seen the app yet, and a notification prompt
  /// before sign-in is both confusing and likely to be denied — which on
  /// Android is a decision that is awkward to reverse.
  Future<void> init() async {
    if (_listenerAttached) return;
    try {
      FirebaseMessaging.instance.onTokenRefresh.listen((token) {
        // A refreshed token makes the stored one dead, so push it up
        // immediately rather than waiting for the next sign-in.
        _registeredToken = null;
        _send(token);
      });

      // AGENT-TO-AGENT DELIVERY, receiving half. The push is only a nudge
      // (no message text on the lock screen); the words come from our own
      // inbox and are SPOKEN by Hari — that is the product: your assistant
      // tells you, you don't read a banner.
      FirebaseMessaging.onMessage.listen((m) {
        // The admin asked for a self-check (silent push, 2026-12-20): it
        // runs now instead of on the next open of the app.
        if (m.data['kind'] == 'selfcheck') {
          AppLog.add('push', 'self-check requested (foreground)');
          unawaited(SelfCheck.instance.runIfRequested(force: true));
          return;
        }
        // App is open in the foreground. DON'T speak unprompted — the user
        // may be reading, in a meeting, on another screen. A quiet toast
        // + the Home feed carry the news; the voice delivers it when the
        // user opens a conversation or taps the notification.
        if (m.data['kind'] == 'agent_message') {
          AppLog.add('push', 'agent message arrived (foreground)');
          if (m.data['avatar'] == '1') {
            // A VIDEO NOTE (2026-09-26) is only ever shown by its popup —
            // the voice path skips rows with media — so "tap the mic and
            // I'll read it" led nowhere and the note sat unread. It opens
            // here once nothing is using the speaker and mic and the app
            // is unlocked (showPending waits; after ten minutes it leaves
            // a notification instead).
            AppFeedback.toast('A new video note has been received from your circle.');
            unawaited(AvatarMessageService.instance.showPending());
          } else {
            AppFeedback.toast(
                'A new message has been received from your circle. Tap the microphone to hear it.');
          }
          BriefService.instance.refresh(force: true);
        }
        // URGENT ALERT, app open: ring it ourselves (Android won't). Both
        // rings use the same chime (owner, 2026-12-05). Seen = tapped
        // (openNotificationPayload).
        if (m.data['kind'] == 'agent_message_urgent') {
          final id = int.tryParse('${m.data['alertId']}') ?? 0;
          final n = int.tryParse('${m.data['ping']}') ?? 1;
          AppLog.add('push', 'urgent alert $id ping $n (foreground)');
          unawaited(ReminderNotifications.instance.showUrgent(
              id, m.notification?.title ?? 'Urgent Alert', m.notification?.body ?? '',
              ring: n));
          AppFeedback.toast('An urgent message has arrived. Tap the alert to read it.');
          BriefService.instance.refresh(force: true);
          return;
        }
        // Scheduled call, app in front: dial NOW, in front of the user —
        // that is the whole point of scheduling it.
        if (m.data['kind'] == 'scheduled_call') {
          AppLog.add('push', 'scheduled call arrived (foreground)');
          _placeScheduledCall(m);
        }
        // A booked cab moved on (driver assigned, arriving…): Home's ride
        // card refreshes; the notification itself is shown below.
        if (m.data['kind'] == 'ride_update') RideService.instance.refresh();
        if (m.data['kind'] == 'order_update') OrderService.instance.refresh();
        // A booking request from the public page: the badge moves at once.
        final isListing = m.data['kind'] == 'listing_request';
        if (isListing) ListingService.instance.newRequests.value++;
        // EVERYTHING ELSE (admin notices, update announcements, task
        // outcomes…): Android does not display pushes for a foregrounded
        // app — the app must. Silently dropping them here is why "send
        // from the admin panel" showed nothing whenever the app was open.
        final kind = (m.data['kind'] ?? '').toString();
        // A release announcement IS the trigger: start the update flow the
        // moment it lands (the sheet auto-downloads) — no reopen, no
        // background-swipe dance. The banner would be redundant noise.
        if (kind == 'app_update') {
          AppLog.add('push', 'update announced — checking now');
          _checkForUpdateNow();
          return;
        }
        // A TASK LIST CHANGED (2026-10-04): a silent push; the open chat refetches.
        if (kind == 'group_tasks') {
          final gid = int.tryParse('${m.data['groupId']}') ?? 0;
          if (ChatGroupScreen.pushed.value == gid) {
            // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
            ChatGroupScreen.pushed.notifyListeners();
          } else {
            ChatGroupScreen.pushed.value = gid;
          }
          return;
        }
        // A GROUP MESSAGE (2026-10-04): the open chat and the Meetings list
        // refresh at once; no banner for the group already on screen.
        final group = kind == 'group_message' ? _groupPayload(m) : null;
        if (group != null) {
          final gid = int.tryParse('${m.data['groupId']}') ?? 0;
          if (ChatGroupScreen.pushed.value == gid) {
            // ValueNotifier skips an unchanged value: re-notify for the same group.
            // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
            ChatGroupScreen.pushed.notifyListeners();
          } else {
            ChatGroupScreen.pushed.value = gid;
          }
          if (ChatGroupScreen.openGroupId == gid) return;
        }
        // A DIRECT MESSAGE, the same way (2026-10-04).
        final dm = kind == 'direct_message' ? _dmPayload(m) : null;
        if (dm != null) {
          final from = '${m.data['fromPhone']}';
          if (ChatThreadScreen.pushed.value == from) {
            // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
            ChatThreadScreen.pushed.notifyListeners();
          } else {
            ChatThreadScreen.pushed.value = from;
          }
          if (ChatThreadScreen.openPhone == from) return;
        }
        final n = m.notification;
        if (n != null &&
            kind != 'agent_message' &&
            kind != 'scheduled_call') {
          AppLog.add('push', 'displaying foreground push (kind=$kind)');
          ReminderNotifications.instance.showNow(
            n.title ?? 'MyAssistant',
            n.body ?? '',
            payload: isListing ? ListingNav.payload : (kind == 'wallet' ? WalletNav.payload : (group ?? dm)),
          );
        }
      });
      FirebaseMessaging.onMessageOpenedApp.listen((m) {
        // User tapped the notification — the app is coming to front.
        if (m.data['kind'] == 'app_update') {
          AppLog.add('push', 'update notification tapped');
          _checkForUpdateNow();
        }
        if (m.data['kind'] == 'agent_message_urgent') {
          AppLog.add('push', 'urgent alert opened from notification');
          unawaited(openUrgent(int.tryParse('${m.data['alertId']}')));
        }
        if (m.data['kind'] == 'agent_message') {
          AppLog.add('push', 'agent message opened from notification');
          _deliver(avatar: m.data['avatar'] == '1');
          BriefService.instance.refresh(force: true);
        }
        if (m.data['kind'] == 'scheduled_call') {
          AppLog.add('push', 'scheduled call opened from notification');
          _placeScheduledCall(m);
        }
        if (m.data['kind'] == 'group_message') {
          final g = _groupPayload(m);
          if (g != null) ReminderNotifications.route(g);
        }
        if (m.data['kind'] == 'direct_message') {
          final g = _dmPayload(m);
          if (g != null) ReminderNotifications.route(g);
        }
        if (m.data['kind'] == 'listing_request') unawaited(ListingNav.open());
        if (m.data['kind'] == 'wallet') unawaited(WalletNav.open());
      });
      // Cold start FROM the notification (app was killed).
      FirebaseMessaging.instance.getInitialMessage().then((m) {
        if (m != null && m.data['kind'] == 'app_update') {
          AppLog.add('push', 'update notification launched the app');
          _checkForUpdateNow();
        }
        if (m != null && m.data['kind'] == 'agent_message_urgent') {
          AppLog.add('push', 'urgent alert launched the app');
          unawaited(openUrgent(int.tryParse('${m.data['alertId']}')));
        }
        if (m != null && m.data['kind'] == 'agent_message') {
          AppLog.add('push', 'agent message launched the app');
          _deliver(avatar: m.data['avatar'] == '1');
        }
        if (m != null && m.data['kind'] == 'scheduled_call') {
          AppLog.add('push', 'scheduled call launched the app');
          _placeScheduledCall(m);
        }
        if (m != null && m.data['kind'] == 'group_message') {
          final g = _groupPayload(m);
          if (g != null) ReminderNotifications.route(g);
        }
        if (m != null && m.data['kind'] == 'direct_message') {
          final g = _dmPayload(m);
          if (g != null) ReminderNotifications.route(g);
        }
        if (m != null && m.data['kind'] == 'listing_request') unawaited(ListingNav.open());
        if (m != null && m.data['kind'] == 'wallet') unawaited(WalletNav.open());
      });
      _listenerAttached = true;
    } catch (e) {
      AppLog.add('push', 'init failed: $e');
    }
  }

  /// "group:<id>:<title>" for a group message push (title = the group's name).
  static String? _groupPayload(RemoteMessage m) {
    final id = int.tryParse('${m.data['groupId'] ?? ''}');
    if (id == null) return null;
    return 'group:$id:${m.notification?.title ?? 'Group'}';
  }

  /// "dm:<phone>:<name>" for a direct message push.
  static String? _dmPayload(RemoteMessage m) {
    final phone = '${m.data['fromPhone'] ?? ''}'.trim();
    if (phone.isEmpty) return null;
    return 'dm:$phone:${m.data['fromName'] ?? m.notification?.title ?? 'Chat'}';
  }

  /// Notification permission is off — say so ONCE per app run, with the
  /// way out, instead of failing silently forever.
  static bool _warnedNotifications = false;
  void _warnNotificationsOff() {
    if (_warnedNotifications) return;
    _warnedNotifications = true;
    AppFeedback.toast(
        'Notifications are disabled for this app. Please enable them in phone '
        'Settings → Apps so that messages and calls can reach you.');
  }

  /// A scheduled call landing on the phone: resolve the contact locally
  /// (same fuzzy matcher live calling uses) and dial — the user watches
  /// their own phone place the call, which is exactly what they asked
  /// for when they scheduled it. Best match wins; the user is holding
  /// the phone and can end a wrong call in one tap.
  Future<void> _placeScheduledCall(RemoteMessage m) async {
    final name = (m.data['name'] ?? '').toString().trim();
    if (name.isEmpty) return;
    try {
      final matches = await CallService.instance.findContacts(name);
      if (matches.isEmpty || matches.first.phones.isEmpty) {
        AppFeedback.toast("Unable to find $name in your contacts to place the call.");
        AppLog.add('push', 'scheduled call: no contact for "$name"');
        return;
      }
      final number = matches.first.phones.first.number;
      final ok = await CallService.instance.call(number);
      AppLog.add('push', 'scheduled call: dial ${ok ? 'started' : 'FAILED'}');
      if (!ok) AppFeedback.toast("Unable to start the call to $name.");
    } catch (e) {
      AppLog.add('push', 'scheduled call failed: $e');
      AppFeedback.toast("Unable to start the call to $name.");
    }
  }

  /// The notification a video note leaves when it could not open for a
  /// long while, or when the user chose to see the rest later: its tap
  /// goes the way a tapped video-note push does.
  Future<void> openVideoNotes() => _deliver(avatar: true);

  /// A tapped urgent alert: it is seen (the pings stop, the sender is
  /// told), and the assistant reads it out.
  Future<void> openUrgent(int? alertId) async {
    // Every way in comes here: its banners have done their work.
    unawaited(ReminderNotifications.instance.clearUrgent());
    unawaited(ConnectService.ackUrgent(alertId));
    BriefService.instance.refresh(force: true);
    await _deliver(avatar: false);
  }

  /// A tapped agent message: avatar media (the sender's AI face/voice)
  /// shows as a popup; anything without media is spoken by the assistant
  /// exactly as before. The popup service reports whether it consumed
  /// pending rows, so both can coexist in one inbox sweep.
  Future<void> _deliver({required bool avatar}) async {
    if (avatar) {
      final shown = await AvatarMessageService.instance.showPending();
      if (shown) {
        // Any remaining text-only rows still deserve their voice delivery.
        AssistantEngine.instance.announceIncomingMessages();
        return;
      }
    }
    final engine = AssistantEngine.instance;
    // Tapping a message notification means "tell me" — so the ASSISTANT
    // POPS UP: open the conversation screen, whose live session delivers
    // the message after the greeting and is already listening for the
    // reply. On a cold start HomeShell may not have wired the navigation
    // hook yet — wait briefly for it rather than falling back too soon.
    for (var i = 0; i < 10 && engine.onOpenConversation == null; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
    }
    if (!engine.requestConversationOpen()) {
      // Conversation already on screen (or no navigator): speak in place —
      // announceIncomingMessages hands the text to the live session when
      // one is active, else reads it out over the current screen.
      engine.announceIncomingMessages();
    }
  }

  /// Called once the user is signed in. Requests notification permission
  /// (the Android 13+ runtime prompt happens here) and registers the token.
  /// [force] re-sends the token even if this process already registered
  /// it. The server PRUNES tokens FCM reports dead, and it has no way to
  /// tell the device — so a phone that trusted its in-memory "already
  /// registered" state stayed unregistered until the next cold start.
  /// Resume passes force so every return to the app re-asserts the truth.
  Future<void> syncToken({bool force = false}) async {
    try {
      if (force) _registeredToken = null;
      AppLog.add('push', 'syncToken start (force=$force)');
      // The permission reply can be LOST: on Dhanush's SM-E156B the plugin
      // delivered Firebase replies from a background thread, FlutterJNI
      // threw, and the Dart future never completed — so syncToken hung
      // here forever and the device never registered. The OS permission is
      // long granted on these phones, so on timeout we PROCEED: getToken
      // doesn't need the prompt, and worst case notifications stay hidden
      // rather than the device staying unreachable.
      try {
        final settings = await FirebaseMessaging.instance
            .requestPermission()
            .timeout(const Duration(seconds: 8));
        final status = settings.authorizationStatus;
        if (status != AuthorizationStatus.authorized &&
            status != AuthorizationStatus.provisional) {
          // DO NOT return: bailing out here left fresh phones (a friend's
          // sideloaded install) completely unregistered — no token on the
          // server, so messages, document sends and scheduled calls all
          // silently died, not just banners. Data pushes work WITHOUT the
          // notification permission; register anyway and tell the user
          // how to get their banners back.
          AppLog.add('push',
              'permission ${status.name} — registering anyway (banners hidden)');
          _warnNotificationsOff();
        }
      } on TimeoutException {
        AppLog.add('push', 'permission reply lost — proceeding anyway');
      }

      // ONE-TIME identity reset. Devices that ran early builds carry a
      // Firebase installation FCM no longer recognises: every token minted
      // from it comes back "NotRegistered" on send, getToken() serves the
      // dead value from cache in milliseconds, and no push ever arrives.
      // The cure is deleteToken() FIRST (purges the local cache while the
      // old installation still exists) then an installations reset, so the
      // next mint happens under a fresh identity. Done once, remembered in
      // prefs — repeating it every launch would kill each good token at
      // the following startup.
      final prefs = await SharedPreferences.getInstance();
      // v2: the project finally has this package registered as a real
      // Firebase Android app (it was com.example.myassistant only — every
      // token ever minted was unsendable). One more clean mint under the
      // correct app id.
      // v4 (2026-09-05): deleteToken ONLY — no FirebaseInstallations
      // .delete(). v3 deleted the installation, and the next mint raced
      // it: the "fresh" token came out bound to the just-deleted
      // installation, so FCM rejected it as NotRegistered from birth.
      // deleteToken alone forces a re-mint under the CURRENT (healthy)
      // installation, which is all a dead-token cure needs now that the
      // wrong-package era config is history. The done-flag is only set
      // once a token is actually in hand, so a failed run retries on the
      // next launch instead of being remembered as cured.
      final resetDone = prefs.getBool('fcm_identity_reset_v5') ?? false;
      if (!resetDone) {
        try {
          await FirebaseMessaging.instance
              .deleteToken()
              .timeout(const Duration(seconds: 8));
          AppLog.add('push', 'token cache purged (v4)');
        } catch (e) {
          AppLog.add('push', 'deleteToken skipped: $e');
        }
      }
      // A fresh mint after an identity reset can take 30-60s, and this
      // device has also been seen losing the reply outright — so try a few
      // times with a pause rather than giving up on one 25s window. A
      // token minted between attempts is served from cache instantly.
      String? token;
      for (var attempt = 1; token == null && attempt <= 3; attempt++) {
        try {
          token = await FirebaseMessaging.instance
              .getToken()
              .timeout(const Duration(seconds: 20));
        } catch (e) {
          AppLog.add('push', 'getToken attempt $attempt failed: $e');
          if (attempt < 3) await Future.delayed(const Duration(seconds: 15));
        }
      }
      AppLog.add('push', 'token ${token == null ? "null" : token.substring(0, 12)}');
      if (token == null) {
        AppLog.add('push', 'no FCM token available');
        return;
      }
      if (!resetDone) await prefs.setBool('fcm_identity_reset_v5', true);
      if (token == _registeredToken) return; // already stored this one
      await _send(token);
    } catch (e) {
      AppLog.add('push', 'sync failed: $e');
    }
  }

  /// "A build was published": check now, past the throttle. Quiet on a
  /// phone that can update quietly; the sheet only where it cannot. Small
  /// delay so a cold start has a navigator before a sheet tries to show.
  void _checkForUpdateNow() {
    // Self-update is off: an "update published" push does nothing.
    if (!AppUpdateService.enabled) {
      AppLog.add('push', 'update push ignored — in-app updates are off');
      return;
    }
    Future.delayed(const Duration(seconds: 2), () {
      final ctx = AvatarMessageService.navigatorKey.currentContext;
      if (ctx != null && ctx.mounted) {
        AppUpdateService.instance.check(ctx, force: true);
      }
    });
  }

  /// The account is leaving this phone: its messages and alerts must not
  /// keep arriving here. Tells the server, briefly; signing out never waits
  /// long for it, and the next account takes the phone over in any case.
  Future<void> release() async {
    _registeredToken = null;
    if (ApiService.sessionToken == null) return;
    try {
      await ApiService.sendJson('/profile/details', method: 'PUT', body: {'fcm_token': ''})
          .timeout(const Duration(seconds: 3));
    } catch (e) {
      AppLog.add('push', 'release failed: $e');
    }
  }

  /// Nobody is signed in: the next account registers this phone itself.
  void forgetAccount() => _registeredToken = null;

  int _sendAttempts = 0;

  Future<void> _send(String token) async {
    final session = ApiService.sessionToken;
    if (session == null) return;
    // sendJson returns null on ANY failure, including 401. Only remember
    // the token as registered when the server actually accepted it, so a
    // failed attempt is retried instead of being assumed done.
    final r = await ApiService.sendJson(
      '/profile/details',
      method: 'PUT',
      body: {'fcm_token': token},
    );
    if (r != null) {
      _registeredToken = token;
      _sendAttempts = 0;
      AppLog.add('push', 'device registered for notifications');
    } else {
      // Actually retry, here and now. "Will retry on the next launch" left
      // phones that first opened the app offline (or mid sign-in race)
      // unregistered for days — a person who silently receives nothing.
      // Bounded: resume/sign-in call syncToken again anyway.
      if (_sendAttempts < 3) {
        _sendAttempts++;
        AppLog.add('push', 'registration rejected — retry $_sendAttempts in 30s');
        Future.delayed(const Duration(seconds: 30), () {
          if (_registeredToken != token) _send(token);
        });
      } else {
        AppLog.add('push', 'registration rejected — retries exhausted');
      }
    }
  }
}
