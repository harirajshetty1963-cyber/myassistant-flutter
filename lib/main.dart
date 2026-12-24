import 'dart:async';

import 'features/draft/draft_pad.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/material.dart';
import 'ai/offline_wiring.dart';
import 'ai/hd_voice.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

import 'ai/config.dart' show AiConfigStore;
import 'services/overlay_bridge.dart';
import 'core/build_error_note.dart';
import 'core/bundled_fonts.dart';
import 'core/store_build.dart';
import 'design/accent_controller.dart';
import 'design/motion.dart';
import 'design/theme_controller.dart';
import 'design/neon_tokens.dart';
import 'screens/auth/auth_screen.dart';
import 'screens/auth/assistant_setup_screen.dart';
import 'screens/auth/phone_verify_screen.dart';
import 'services/phone_verify_service.dart';
import 'screens/lock_screen.dart';
import 'screens/splash_screen.dart';
import 'services/api_service.dart';
import 'features/wallet/play_billing.dart';
import 'features/wallet/wallet_service.dart';
import 'features/wallet/wallet_screen.dart' show WalletNav;
import 'services/screen_awake.dart';
import 'services/self_check.dart';
import 'widgets/net_banner.dart';
import 'services/app_feedback.dart';
import 'services/app_lock.dart';
import 'services/auth_service.dart';
import 'services/sign_out_cleanup.dart';
import 'services/avatar_message_service.dart';
import 'services/brief_service.dart';
import 'services/clinic_service.dart';
import 'services/persona.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:firebase_core/firebase_core.dart';
import 'services/background_scan.dart';
import 'services/push_service.dart';
import 'services/telemetry.dart';
import 'theme/app_theme.dart';
import 'services/funnel.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // A widget that fails to build shows one calm sentence, not a grey box.
  installBuildErrorNote();
  // PORTRAIT ONLY: the app's layouts are built for an upright phone, so
  // turning it sideways must not rotate the UI.
  unawaited(SystemChrome.setPreferredOrientations(
      [DeviceOrientation.portraitUp]));
  // The splash's logo layers decode while startup runs (screens/splash_screen.dart).
  SplashScreen.precache();
  useBundledFonts();
  // Background call-recording scans (WorkManager) — cheap registration;
  // the periodic task itself only exists while AI call analysis is on.
  await BackgroundScan.init();
  // Every Manrope weight, asked for together and early (2026-09-24): the
  // clarity pass added Medium, Bold and ExtraBold, which a phone updating
  // from build 107 has never downloaded. They load while the rest of
  // startup runs, and runApp waits at most 400 ms for them (NeonType).
  final fonts = NeonType.preload();
  // A fresh /ai/config on every sign-in; sign-out empties it, so the next
  // account never inherits this one's shortcuts or voice.
  AuthService.instance.onSignIn(() async {
    await AiConfigStore.instance.refresh();
  });
  // A Google Play payment that was never credited is picked up at sign-in.
  if (kPlayStoreBuild) {
    AuthService.instance.onSignIn(() async {
      final uid = AuthService.instance.user?.id;
      if (uid != null && uid > 0) await PlayBilling.instance.recover(userId: uid);
    });
  }
  AuthService.instance.onSignOut(() async => AiConfigStore.instance.clear());
  // The next account starts clean, and an ended session returns to the
  // sign-in screen instead of leaving a dead screen on top of it.
  AuthService.instance.onSignOut(SignOutCleanup.run);
  // Refused for credits (any 402: live voice, a turn, a call): say why, with
  // the way out one tap away. At most once in ten minutes.
  ApiService.onPaymentRequired = (m) => WalletService.instance.onRefused(m,
      show: (t) => AppFeedback.showAction(t, actionLabel: 'Add Credits', onAction: () => unawaited(WalletNav.open())));
  try {
    await Firebase.initializeApp();
    // Crashes, unhandled errors, turn traces and usage — from here on.
    unawaited(Telemetry.instance.enable());
    // The notification listener and floating mic keep their own copy of
    // the session (lib/services/overlay_bridge.dart).
    OverlayBridge.install();
    await PushService.instance.init();
  } catch (e) {
    debugPrint('Firebase init failed (missing google-services.json?): $e');
  }
  // OTHER APPS' MUSIC KEEPS ITS VOLUME (2026-11-25, issue #6). On Android,
  // the global context is applied to the system AudioManager at once, at
  // every start: speakerphone on re-routed the whole phone, and music
  // playing in another app (over Bluetooth too) dropped in volume each
  // time the app was opened. The app's sounds play as media, which reach
  // the speaker or headphones without it.
  AudioPlayer.global.setAudioContext(AudioContext(
    android: const AudioContextAndroid(
      isSpeakerphoneOn: false,
      stayAwake: true,
      contentType: AndroidContentType.speech,
      usageType: AndroidUsageType.media,
      audioFocus: AndroidAudioFocus.none,
    ),
    iOS: AudioContextIOS(
      category: AVAudioSessionCategory.playAndRecord,
      options: const {
        AVAudioSessionOptions.defaultToSpeaker,
        AVAudioSessionOptions.allowBluetooth,
      },
    ),
  ));
  // Load the saved theme BEFORE the first frame (also sets the system
  // bars to match — light bars/dark icons or the other way around).
  await ThemeController.load();
  await AccentController.load();
  // Runtime server override (Diagnostics screen) — must resolve before
  // the first request, or the engine would connect to the wrong host.
  ApiService.loadServerOverride();
  // AWAITED, AND IT HAS TO BE. This used to be fire-and-forget alongside
  // runApp, which is a race: the session POST, the capability report and
  // the live socket all go out within the first second, and on a phone
  // where the platform channel answers a moment later they carry no
  // X-App-Build header at all. The server then records build 0 — and
  // every build gate reads that as "too old", which is how the client was
  // told his up-to-date app needed updating before it could open anything.
  //
  // He lost this race on all 288 of his turns while another tester on the
  // same APK never did, because it is decided by device timing and nothing
  // else. One platform channel call costs a few milliseconds; a build the
  // server never learns costs the feature.
  try {
    final info = await PackageInfo.fromPlatform();
    ApiService.appBuild = int.tryParse(info.buildNumber);
  } catch (_) {
    // Unknown build is survivable; a wrong one is not.
  }
  await fonts; // usually long done; never throws
  AppLock.instance.init(); // F1 — resolves before AuthGate finishes restoring
  // Before runApp, so back reaches it before the app's Navigator.
  WidgetsBinding.instance.addObserver(LockBackGuard(() => AuthGate.locked));
  // Signing out also clears this phone's copy of the identity video and
  // any downloaded video notes (2026-09-26).
  AvatarMessageService.wireSignOut();
  // …and the photo cards: the card, its photo and his signature on this
  // phone (review, 2026-09-26: they met the next account on a shared phone).
  // The screen stays on while the assistant talks (owner, 2026-11-04).
  ScreenAwake.instance.watch();
  // With no internet or no AI credits, the phone itself still opens apps,
  // sets reminders, alarms and timers (owner, 2026-12-15).
  installOfflineHelper();
  unawaited(HdVoice.load());
  // Profession-specific workspaces follow the signed-in account. Anything
  // cached for the clinic is dropped the moment the account (or its
  // persona) changes, so one doctor's patients never flash for another.
  Persona.bind();
  int? lastUid;
  String lastPersona = Persona.value;
  AuthService.instance.addListener(() {
    final u = AuthService.instance.user;
    if (u?.id != lastUid || Persona.value != lastPersona) {
      if (lastUid != null || lastPersona.isNotEmpty) {
        ClinicService.instance.clear();
      }
      // Another account on the same phone (or none): its offers, cashback
      // and wallet are its own (services/sign_out_cleanup.dart).
      if (lastUid != null && u?.id != lastUid) SignOutCleanup.forgetAccountCaches();
      lastUid = u?.id;
      lastPersona = Persona.value;
    }
  });
  runApp(const MyAssistantApp());
}

/// The live call IS the app: after the security gates the user lands
/// directly in a live voice conversation with their assistant
/// (HomeShell). Voice mode, history, clients, settings and MCP are
/// secondary screens behind ⋯ More.
class MyAssistantApp extends StatelessWidget {
  const MyAssistantApp({super.key});

  @override
  Widget build(BuildContext context) {
    // The whole tree re-creates when the theme flips: tokens are resolved
    // in build methods, and the KeyedSubtree defeats const-widget caching.
    // Two things repaint the whole app: the light/dark flip and the
    // user's accent colour. Both resolve inside build methods, so the
    // tree is rebuilt for either.
    return ValueListenableBuilder<Color>(
      valueListenable: AccentController.seed,
      builder: (_, __, ___) => ValueListenableBuilder<bool>(
      valueListenable: ThemeController.dark,
      builder: (_, dark, __) => MaterialApp(
        title: 'MyAssistant',
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: AppFeedback.messengerKey,
        // Lets the avatar-message popup appear from a push tap no matter
        // which screen is on top.
        navigatorKey: AvatarMessageService.navigatorKey,
        // Toasts wait while a sheet or dialog covers the screen, and do not
        // follow the user off the page they belonged to.
        navigatorObservers: [AppFeedback.observer],
        theme: AppTheme.light(),
        darkTheme: AppTheme.light(),
        themeMode: ThemeMode.light, // AppTheme reads Neon.isDark itself
        // F1 — the app lock, drawn over the Navigator so it covers every
        // screen, not only the first one (audit, 2026-09-27).
        builder: (context, child) => LockLayer(
            locked: () => AuthGate.locked,
            changes: AuthGate.lockChanges,
            // The connection, over every screen (widgets/net_banner.dart).
            child: NetBanner(child: child!)),
        home: KeyedSubtree(
            key: ValueKey('$dark|${AccentController.seed.value.toARGB32()}'),
            child: const AuthGate()),
      ),
      ),
    );
  }
}

/// Splash while restoring the session, then AuthScreen (signed out) or the
/// live assistant (signed in). Listens to AuthService so sign-in and sign-out
/// swap automatically. The first-run interview is handled by the agent
/// page itself as a glass sheet — no extra route.
/// DEV ONLY — skip the mandatory phone-verification step.
///
///     flutter run --dart-define=SKIP_PHONE_GATE=true
///
/// Exists so work can continue while Firebase Phone Auth is unavailable
/// (it needs the Blaze plan to send real SMS). Two things keep it from
/// ever reaching users: it is a COMPILE-TIME constant, so without the flag
/// the branch is not even built; and it is ANDed with kDebugMode, so
/// passing the flag to a release build still does nothing.
///
/// While this is on, the account has no verified number — so agent-to-agent
/// messaging will not find it, and nobody can send to it. Everything else
/// works normally.
const bool _skipPhoneGate =
    kDebugMode && bool.fromEnvironment('SKIP_PHONE_GATE');

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  /// Up while the session restores and the splash plays. A theme change
  /// rebuilds the entire tree from the root (see the KeyedSubtree in
  /// [MyAssistantApp]), so the State is recreated even though the app
  /// never left the foreground. Restoring the session is a
  /// once-per-process job: re-running it flashed the splash screen over a
  /// live app and re-ran the launch sequence behind it. Adaptive theme
  /// does that flip on its own at dusk and dawn. So this lives here, not
  /// in the State.
  static final ValueNotifier<bool> splash =
      ValueNotifier<bool>(!AuthService.instance.restored);
  static bool _restoreStarted = false;

  /// Whether the app lock (F1) is up now. [LockLayer] draws it over every
  /// screen; it applies where [_AuthGateState._gate] would reach the app
  /// itself — never over the splash, sign-in or number verification.
  static bool get locked {
    if (splash.value) return false;
    final auth = AuthService.instance;
    if (!auth.isSignedIn || _needsPhone(auth)) return false;
    return AppLock.instance.shouldLock;
  }

  /// What [locked] depends on.
  static final Listenable lockChanges =
      Listenable.merge([splash, AuthService.instance, AppLock.instance, PhoneGateSkip.active]);

  /// Registration is not finished until a number is VERIFIED: it is the
  /// address other people's agents deliver to, so an account without one
  /// can never be reached.
  ///
  /// id == -1 is the offline/server-hiccup placeholder AuthService falls
  /// back to, and it carries no phone state. Gating on it would strand an
  /// already-verified user behind a screen that cannot complete without a
  /// network — so an unknown user is let through, and the gate applies
  /// only when the server actually told us the number is missing.
  static bool _needsPhone(AuthService auth) {
    final u = auth.user;
    return !_skipPhoneGate && !PhoneGateSkip.active.value && u != null && u.id > 0 && !u.phoneVerified && !u.phoneSkipped;
  }

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> with WidgetsBindingObserver {
  bool get _restoring => AuthGate.splash.value;
  Timer? _selfCheckPoll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this); // F1 — relock on background
    // A self-check asked for while the app stays open (2026-12-20): it used
    // to wait until the app was left and reopened. The push brings it at
    // once; this catches a missed push within two minutes.
    _selfCheckPoll = Timer.periodic(const Duration(minutes: 2), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(SelfCheck.instance.runIfRequested());
      }
    });
    AppLock.instance.addListener(_onAuthChanged);
    AuthService.instance.addListener(_onAuthChanged);
    AuthGate.splash.addListener(_onAuthChanged);
    PhoneGateSkip.active.addListener(_onAuthChanged);
    if (_restoring && !AuthGate._restoreStarted) {
      AuthGate._restoreStarted = true;
      // THE SPLASH MUST BE SEEN. A cached session restores in ~50 ms,
      // which gave the animated opening exactly one frame — "the splash
      // screen is not visible". Hold it just long enough for the
      // entrance to play; a slow restore already takes longer anyway.
      final shownAt = DateTime.now();
      AuthService.instance.init().whenComplete(() {
        if (AuthService.instance.isSignedIn) unawaited(PhoneGateSkip.restore());
        const minShow = Duration(milliseconds: 1700);
        final left = minShow - DateTime.now().difference(shownAt);
        Future.delayed(left.isNegative ? Duration.zero : left,
            () => AuthGate.splash.value = false);
      });
    }
  }

  @override
  void dispose() {
    _selfCheckPoll?.cancel();
    PhoneGateSkip.active.removeListener(_onAuthChanged);
    AuthGate.splash.removeListener(_onAuthChanged);
    AuthService.instance.removeListener(_onAuthChanged);
    AppLock.instance.removeListener(_onAuthChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Ask again after the app has been away for a while (F1) — not for a
    // quick trip to the camera or a UPI app (AppLock.grace).
    if (state == AppLifecycleState.paused) AppLock.instance.notePaused();
    if (state == AppLifecycleState.resumed) AppLock.instance.noteResumed();
    // Coming BACK to the foreground refetches the home brief. Without this
    // the dashboard showed whatever the 5-minute timer last saw, which read
    // as "changes only appear after closing and reopening the app".
    if (state == AppLifecycleState.resumed) {
      BriefService.instance.refresh(force: true);
      // "Paste & edit" for text copied in another app (2026-10-04); after a
      // beat, because Android lets a window read the clipboard only once
      // it has focus again.
      if (AuthService.instance.isSignedIn) {
        Future.delayed(const Duration(milliseconds: 600), ClipboardOffer.instance.check);
      }
      // A doctor coming back between patients sees the current clinic day.
      if (Persona.isDoctor) ClinicService.instance.refresh();
      // Re-assert the FCM token too. Idempotent and instant when already
      // registered; rescues devices whose launch-time registration failed
      // (offline start) and would otherwise miss every push until the next
      // cold start.
      if (AuthService.instance.isSignedIn) {
        PushService.instance.syncToken(force: true);
        // The admin may have asked this phone for a self-check.
        unawaited(SelfCheck.instance.runIfRequested());
      }
    }
  }

  void _onAuthChanged() {
    if (mounted) setState(() {});
    // Signed in (at launch too): the admin may have asked for a self-check.
    if (AuthService.instance.isSignedIn) {
      Future.delayed(const Duration(seconds: 8), SelfCheck.instance.runIfRequested);
    }
  }

  /// FROM THE SPLASH INTO THE APP, NOT A CUT (2026-09-24). After the
  /// animated splash the app used to cut to Home in one frame, the dock
  /// and mic at full size — on every cold launch — and sign-in, unlock
  /// and setup-to-app were the same kind of cut. Each step now fades into
  /// the next. What shows, and when it starts, is unchanged: the next
  /// screen is built at once, only its first 280 ms are a fade.
  ///
  /// EXCEPT THE LOCK. Relocking switches INSTANTLY: a lock that faded in
  /// would leave private content showing under a half-drawn lock.
  @override
  Widget build(BuildContext context) {
    final gate = _gate();
    return AnimatedSwitcher(
      duration: gate is _Locked
          ? Duration.zero
          : const Duration(milliseconds: 280),
      reverseDuration: const Duration(milliseconds: 160),
      switchInCurve: Motion.easeFadeIn,
      switchOutCurve: Motion.easeFadeOut,
      layoutBuilder: (current, previous) => Stack(
        fit: StackFit.expand,
        children: [...previous, if (current != null) current],
      ),
      child: KeyedSubtree(key: ValueKey(gate.runtimeType), child: gate),
    );
  }

  Widget _gate() {
    if (_restoring) return const SplashScreen();
    final auth = AuthService.instance;
    if (!auth.isSignedIn) {
      Funnel.step('signin_shown');
      return const AuthScreen();
    }
    if (AuthGate._needsPhone(auth)) {
      Funnel.step('phone_shown');
      return const PhoneVerifyScreen();
    }
    Funnel.step('home_reached');

    // F1 — optional fingerprint/PIN wall in front of everything. The lock
    // itself is drawn over every screen by LockLayer; here the app stops
    // until unlock, its live voice session included.
    if (AppLock.instance.shouldLock) return const _Locked();
    // Last onboarding step: a first-time account names its assistant.
    return const AssistantSetupGate();
  }
}

/// Home while the app lock is up: nothing runs and nothing shows under
/// the lock ([LockLayer]).
class _Locked extends StatelessWidget {
  const _Locked();

  @override
  Widget build(BuildContext context) => ColoredBox(color: Neon.bg);
}
