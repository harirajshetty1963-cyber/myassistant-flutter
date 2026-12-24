import 'package:shared_preferences/shared_preferences.dart';

import '../features/calendar/calendar_service.dart';
import '../features/cashback/cashback_service.dart';
import '../features/draft/draft_pad.dart';
import '../features/home/order_strip.dart';
import '../features/home/ride_strip.dart';
import '../features/jyotish/today_horoscope.dart';
import '../features/wallet/wallet_service.dart';
import '../features/pricecompare/price_service.dart';
import '../models/brief.dart';
import 'assistant_identity.dart';
import 'avatar_message_service.dart';
import 'call_notes_service.dart';
import 'contacts_consent.dart';
import 'contacts_sync_service.dart';
import 'home_widgets.dart';
import 'notification_service.dart';
import 'phone_verify_service.dart';
import 'privacy_prefs_service.dart';
import 'push_service.dart';
import 'shortcut_runner.dart';
import 'turn_audio_uploader.dart';

/// WHAT SIGNING OUT LEAVES BEHIND (launch readiness, 2026-11-25).
///
/// Two things went wrong when an account left this phone:
///
/// 1. The next account inherited the previous one's local state. The
///    "assistant already named" mark and the cached name were never
///    cleared, so a new account skipped the naming step and met the last
///    person's assistant; recent price searches, price watches and the
///    calendar month kept in memory were shown to whoever signed in next.
///
/// 2. When the SERVER ended the session (a password change, "sign out
///    everywhere", a paused account) the sign-in screen appeared at the
///    root, underneath whatever screen was open: every request on that
///    screen failed and nothing explained why. The user's own Sign Out
///    already returned to the root; an ended session now does too.
///
/// Registered once in main() as an AuthService sign-out hook, so it runs
/// for every way out. What belongs to the PHONE rather than the account
/// stays: permissions, the welcome mark, theme and the app lock.
class SignOutCleanup {
  SignOutCleanup._();

  /// SharedPreferences keys that belong to the account that just left.
  static const accountKeys = <String>[
    'assistant_named_v1', // AssistantSetupGate: the naming step is done
    'assistant_display_name', // AssistantIdentity: the cached name
    'price_compare.recent.v1', // PriceService
    'price_compare.watches.v1',
    'cal_extras_v1', // CalendarService: saved festival and holiday windows
    PhoneGateSkip.prefKey, // the testing skip of number verification
    // Consent is a person's, not the phone's (2026-12-24): the next account
    // is asked itself before its contacts or call recordings are uploaded.
    ContactsConsent.prefsKey,
    ContactsSyncService.lastSyncKey,
    PrivacyPrefsService.prefsKey,
    CallNotesService.prefsKey,
    'jyotish.today.v1', // TodayHoroscope: from their birth details
    ShortcutRunner.tailKey, // the rest of a shortcut that was under way
    'call_notes_intro_v1', // home_shell: the call notes introduction
  ];

  /// What is held in memory for the signed-in account and shown on Home:
  /// its cashback and its wallet. Cleared when the account
  /// leaves AND when another one arrives without a sign-out in between
  /// (main.dart watches the user id), so nobody opens the app on the last
  /// person's cards (review, 2026-12-08).
  static void forgetAccountCaches() {
    CashbackService.instance.reset();
    WalletService.instance.reset();
    PrivacyPrefsService.instance.reset();
    TurnAudioUploader.forgetAccount();
    CallNotesService.instance.forgetAccount();
    PushService.instance.forgetAccount();
    TodayHoroscopeService.instance.reset();
    RideService.instance.reset();
    OrderService.instance.reset();
    DraftPad.instance.reset();
    // The home screen widget still showed the last person's next appointment.
    HomeWidgetsService.instance.syncDay(const TodayBrief()).ignore();
  }

  static Future<void> run() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in accountKeys) {
        await prefs.remove(k);
      }
    } catch (_) {
      // A store that cannot be read has nothing to hand to the next account.
    }
    AssistantIdentity.notifier.value = AssistantIdentity.fallback;
    PriceService.instance.reset();
    forgetAccountCaches();
    PhoneGateSkip.active.value = false;
    CalendarService.reset();
    // Their reminders stop ringing here; the server still has them.
    await ReminderNotifications.instance.forgetAccount();
    // Back to the root, where AuthGate shows the sign-in screen.
    try {
      AvatarMessageService.navigatorKey.currentState?.popUntil((r) => r.isFirst);
    } catch (_) {
      // No navigator yet (signed out before the first frame).
    }
  }
}
