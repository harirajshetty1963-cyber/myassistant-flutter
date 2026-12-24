import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'net_status.dart';
import 'package:http/http.dart' as http;
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../core/log.dart';
import 'api_service.dart';
import 'push_service.dart';

/// A signed-in user, as returned by the backend.
class AppUser {
  final int id;
  final String? email;
  final String? name;
  final String provider; // email | google | apple
  final String? gender; // male | female | other | null (unset)
  final String? birthday; // YYYY-MM-DD | null

  /// The verified number in E.164, or null if none is on the account.
  final String? phone;

  /// Whether the number was proven by SMS OTP. An account without this
  /// cannot be addressed by another person's agent, so the app treats it
  /// as not yet finished signing up.
  final bool phoneVerified;

  /// The number step was skipped at registration while the server's
  /// testing switch is on: signing in again does not ask again.
  final bool phoneSkipped;

  /// What the user does, chosen at registration: doctor | professional |
  /// business | student | personal — or '' when not chosen yet. Decides
  /// which workspaces the app shows (see [Persona]).
  final String persona;

  /// Doctor's specialty ("Dentist") — optional free text.
  final String specialty;

  /// What they do in their own words ("Chartered Accountant"); '' if unset.
  final String profession;

  bool get isDoctor => persona == 'doctor';

  AppUser copyWith({String? persona, String? specialty, String? profession, String? gender, String? name}) =>
      AppUser(
        id: id,
        email: email,
        name: name ?? this.name,
        provider: provider,
        gender: gender ?? this.gender,
        birthday: birthday,
        phone: phone,
        phoneVerified: phoneVerified,
        phoneSkipped: phoneSkipped,
        persona: persona ?? this.persona,
        specialty: specialty ?? this.specialty,
        profession: profession ?? this.profession,
      );

  const AppUser({
    required this.id,
    this.email,
    this.name,
    required this.provider,
    this.gender,
    this.birthday,
    this.phone,
    this.phoneVerified = false,
    this.phoneSkipped = false,
    this.persona = '',
    this.specialty = '',
    this.profession = '',
  });

  factory AppUser.fromJson(Map<String, dynamic> j) => AppUser(
        id: j['id'] as int,
        email: j['email'] as String?,
        name: j['name'] as String?,
        provider: (j['provider'] as String?) ?? 'email',
        gender: j['gender'] as String?,
        birthday: j['birthday'] as String?,
        phone: j['phone'] as String?,
        phoneVerified: j['phoneVerified'] == true,
        phoneSkipped: j['phoneSkipped'] == true,
        persona: (j['persona'] as String?) ?? '',
        specialty: (j['specialty'] as String?) ?? '',
        profession: (j['profession'] as String?) ?? '',
      );
}

/// Thrown with a message safe to show directly in the UI.
class AuthException implements Exception {
  final String message;
  const AuthException(this.message);
  @override
  String toString() => message;
}

/// ALL sign-in flows end the same way: the backend returns a session token
/// (30-day JWT) + the user. We keep the token in secure storage and attach
/// it to every API call. Google/Apple are only used once, to prove identity
/// to the backend — the app never has to refresh their tokens.
class AuthService extends ChangeNotifier {
  AuthService._();
  static final AuthService instance = AuthService._();

  static const _storage = FlutterSecureStorage();
  static const _tokenKey = 'session_token';

  /// Must match the backend's GOOGLE_WEB_CLIENT_ID.
  /// Pass with: --dart-define=GOOGLE_WEB_CLIENT_ID=xxx.apps.googleusercontent.com
  ///
  /// 2026-09-23: moved from project 75982680339 (an account the owner can
  /// no longer administer) to 745518568956 (myassistant658). The server
  /// accepts the old client too (GOOGLE_WEB_CLIENT_ID_LEGACY) until every
  /// install is on this build.
  static const _googleWebClientId = String.fromEnvironment(
  'GOOGLE_WEB_CLIENT_ID',
  defaultValue: '745518568956-211gq0mf70kv5lq58nnv9k9gmfe9i3i1.apps.googleusercontent.com',
  );
  final _google = GoogleSignIn(
    serverClientId: _googleWebClientId.isEmpty ? null : _googleWebClientId,
  );

  /// Separate instance for the DATA link (Gmail + Calendar, read-only).
  /// forceCodeForRefreshToken makes Google hand us a serverAuthCode the
  /// backend can exchange for a long-lived refresh token.
  final _googleData = GoogleSignIn(
    serverClientId: _googleWebClientId.isEmpty ? null : _googleWebClientId,
    forceCodeForRefreshToken: true,
    scopes: const [
      'https://www.googleapis.com/auth/gmail.readonly',
      // D2 — reply drafts (kept: the draft fallback still uses it).
      'https://www.googleapis.com/auth/gmail.compose',
      // 2026-09-19 — the assistant now SENDS after a spoken confirmation
      // (same contract as the app-password path). Existing links without
      // this scope gracefully fall back to leaving a draft.
      'https://www.googleapis.com/auth/gmail.send',
      'https://www.googleapis.com/auth/calendar.readonly',
      // D3 — voice/preview event creation and edits.
      'https://www.googleapis.com/auth/calendar.events',
    ],
  );

  /// Ask for Gmail+Calendar access and hand the one-time code to the
  /// backend. Throws AuthException with a user-safe message on failure.
  Future<void> linkGoogleData() async {
    GoogleSignInAccount? account;
    try {
      account = await _googleData.signIn();
    } catch (_) {
      throw const AuthException('Unable to sign in with Google. Please try again.');
    }
    if (account == null) throw const AuthException('');
    final code = account.serverAuthCode;
    if (code == null) {
      throw const AuthException(
          "Unable to connect your Google account. Please try again shortly.");
    }
    await ApiService.connectGoogle(code);
  }

  AppUser? user;
  bool get isSignedIn => user != null;

  /// True right after a BRAND-NEW account was created (any provider) —
  /// the gate in main.dart uses this to show the one-time sign-up
  /// interview before landing on the home shell.
  bool lastSignInWasNew = false;

  /// Apple sign-in is iOS-only for now (Android needs a web-redirect setup).
  bool get appleAvailable => !kIsWeb && Platform.isIOS;

  /// Restore the previous session on app launch.
  /// Offline-friendly: if the server can't be reached we keep the saved
  /// session instead of logging the user out.
  ///
  /// INSTANT START: with a cached identity this returns without touching
  /// the network — the splash was costing every single launch a full
  /// /auth/me round-trip (up to 8s on a weak signal). The token is still
  /// validated, just in the background; a revoked one signs out a moment
  /// later instead of making every honest launch pay for the check.
  static const _userCacheKey = 'auth_user_json_v1';

  /// True once [init] has finished its first run for this process.
  ///
  /// The app root rebuilds its whole tree on a theme change, which
  /// destroys and recreates AuthGate — so without this the splash screen
  /// reappeared and the session was restored again every time the theme
  /// flipped, which adaptive mode does on its own at dusk and dawn.
  bool restored = false;

  Future<void> init() async {
    // A 401 mid-session means the account is gone (deleted from the admin
    // panel) or the token died. Re-verify against /auth/me — one flaky
    // proxy response must not log anyone out — then sign out for real, so
    // the app returns to the login screen instead of showing a ghost
    // account until the next cold start.
    ApiService.onSessionRejected = _onSessionRejected;
    String? token;
    try {
      token = await _storage.read(key: _tokenKey);
    } catch (e) {
      // Keystore hiccup (backup restore, OS update) — treat as signed out
      // rather than crash the launch.
      AppLog.add('auth', 'token read failed: $e');
    }
    if (token == null) {
      restored = true;
      return;
    }
    ApiService.sessionToken = token;
    String? cached;
    try {
      cached = await _storage.read(key: _userCacheKey);
    } catch (_) {}
    if (cached != null) {
      try {
        user = AppUser.fromJson(jsonDecode(cached));
        restored = true;
        // A restored session counts as signed in. After [user] is set: the
        // hooks ask whose session it is (2026-12-25).
        _runSignInHooks();
        notifyListeners();
        _validate(token); // background — no launch stall
        return;
      } catch (_) {} // corrupt cache → fall through to the blocking path
    }
    await _validate(token);
    restored = true;
    if (ApiService.sessionToken != null) _runSignInHooks();
    notifyListeners();
  }

  Future<void> _validate(String token) async {
    try {
      final r = await http.get(
        Uri.parse('${ApiService.baseUrl}/auth/me'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 8));
      // The user may have signed out (or in as someone else) while this
      // ran in the background: a late answer about the OLD token must not
      // restore it, nor sign out the new session.
      if (ApiService.sessionToken != token) return;
      if (r.statusCode == 200) {
        final body = jsonDecode(r.body);
        final m = body['user'];
        user = AppUser.fromJson(m);
        _storage.write(key: _userCacheKey, value: jsonEncode(m)).catchError((_) {});
        _adoptRenewedToken(body);
        // Returning user: re-assert the token. FCM rotates it on reinstall,
        // restore and app-data clear, and a stale token silently drops
        // every notification.
        PushService.instance.syncToken();
      } else if (r.statusCode == 401) {
        sessionEnded = true;
        await _clear(); // token expired or account gone
      } else {
        // Server hiccup — stay signed in with the cached identity.
        user ??= const AppUser(id: -1, provider: 'cached');
      }
    } catch (_) {
      // Signed out meanwhile: a stand-in user here would look signed in
      // with no session behind it.
      if (ApiService.sessionToken != token) return;
      user ??= const AppUser(id: -1, provider: 'cached'); // offline — stay signed in
    }
    notifyListeners();
  }

  /// Re-fetch the account (e.g. after onboarding updated
  /// name/gender) so the avatar and greetings pick changes up at once.
  Future<void> refreshUser() async {
    final token = ApiService.sessionToken;
    if (token == null) return;
    try {
      final r = await http.get(
        Uri.parse('${ApiService.baseUrl}/auth/me'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 8));
      // A late answer about an account that has since signed out is dropped.
      if (ApiService.sessionToken != token) return;
      if (r.statusCode == 200) {
        final m = jsonDecode(r.body)['user'];
        user = AppUser.fromJson(m);
        _storage.write(key: _userCacheKey, value: jsonEncode(m)).catchError((_) {});
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Applies a profile change the server has ALREADY accepted, without
  /// waiting for /auth/me — so the UI switches workspaces instantly and a
  /// failed refresh can't revert it. The next refreshUser() overwrites it
  /// with the server's copy anyway.
  /// The gender the server has just saved (male, female or other).
  void applyGender(String gender) {
    final u = user;
    if (u == null) return;
    user = u.copyWith(gender: gender);
    notifyListeners();
  }

  /// The user's own name, after the server saved it (Settings, 2026-12-14).
  void applyName(String name) {
    final u = user;
    if (u == null) return;
    user = u.copyWith(name: name);
    notifyListeners();
  }

  void applyPersona(String persona, {String? specialty, String? profession}) {
    final u = user;
    if (u == null) return;
    user = u.copyWith(
        persona: persona, specialty: specialty, profession: profession);
    notifyListeners();
  }

  // ---------------- EMAIL ----------------

  Future<void> signUp(
          {required String email,
          required String password,
          String? name,
          String? gender}) =>
      _post('/auth/signup',
          {'email': email, 'password': password, 'name': name, 'gender': gender});

  Future<void> logIn({required String email, required String password}) =>
      _post('/auth/login', {'email': email, 'password': password});

  /// FORGOT PASSWORD (2026-12-14): a 6-digit code goes to the phone number
  /// the account verified. Returns the server's words (the same for every
  /// email address, so they do not tell whether it has an account).
  Future<String> requestPasswordReset(String email) async {
    final data = await _send('/auth/forgot', {'email': email.trim()});
    final said = '${data['message'] ?? ''}'.trim();
    return said.isEmpty ? 'If this email address has an account, a code is on its way.' : said;
  }

  /// Sets a new password with the code, and signs in.
  Future<void> resetPassword({required String email, required String code, required String password}) async {
    final data = await _send('/auth/reset', {'email': email.trim(), 'code': code.trim(), 'password': password});
    await _signedIn(data);
  }

  // ---------------- GOOGLE ----------------

  Future<void> signInWithGoogle() async {
    final account = await _google.signIn();
    // Backing out of the Google sheet is a choice, not an error: an empty
    // message keeps the red error box hidden.
    if (account == null) throw const AuthException('');
    final idToken = (await account.authentication).idToken;
    if (idToken == null) {
      throw const AuthException(
          "Unable to sign in with Google. Please try again shortly.");
    }
    await _post('/auth/google', {'idToken': idToken});
  }

  // ---------------- APPLE ----------------

  Future<void> signInWithApple() async {
    final cred = await SignInWithApple.getAppleIDCredential(
      scopes: [AppleIDAuthorizationScopes.email, AppleIDAuthorizationScopes.fullName],
    );
    if (cred.identityToken == null) {
      throw const AuthException('Unable to sign in with Apple. Please try again.');
    }
    // Apple sends the name ONLY on the very first sign-in — forward it
    // so the backend can store it.
    final name = [cred.givenName, cred.familyName]
        .where((s) => s != null && s.isNotEmpty)
        .join(' ');
    await _post('/auth/apple', {
      'identityToken': cred.identityToken,
      if (name.isNotEmpty) 'name': name,
    });
  }

  // ---------------- SESSION ----------------

  Future<void> signOut({bool accountGone = false}) async {
    // First, while the server still knows who is asking.
    if (!accountGone) await PushService.instance.release();
    try {
      await _google.signOut();
    } catch (_) {}
    await _clear();
    notifyListeners();
  }

  /// Set when the server ended the session (expired or revoked), so the
  /// login screen can say so instead of silently appearing.
  bool sessionEnded = false;

  /// /auth/me hands back a fresh token once the current one is a week old
  /// (sliding renewal) — keep it so regular users are never signed out.
  void _adoptRenewedToken(dynamic body) {
    final fresh = body is Map ? body['token'] : null;
    // Never resurrect a session that was signed out meanwhile.
    if (ApiService.sessionToken == null) return;
    if (fresh is String && fresh.isNotEmpty && fresh != ApiService.sessionToken) {
      ApiService.sessionToken = fresh;
      _storage.write(key: _tokenKey, value: fresh).catchError((_) {});
    }
  }

  bool _rejectCheckRunning = false;

  Future<void> _onSessionRejected() async {
    if (_rejectCheckRunning || !isSignedIn) return;
    _rejectCheckRunning = true;
    try {
      final token = ApiService.sessionToken;
      if (token == null) return;
      final r = await http.get(
        Uri.parse('${ApiService.baseUrl}/auth/me'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 8));
      // Only an authoritative 401 signs the user out; network errors and
      // 5xx keep the session — the account may be fine and the server not.
      // And only for the token that was checked: a newer sign-in stands.
      if (r.statusCode == 401 && ApiService.sessionToken == token) {
        sessionEnded = true; // the login screen explains why
        await _clear();
        notifyListeners(); // AuthGate swaps to the login screen
      }
    } catch (_) {
      // Unreachable server proves nothing about the account.
    } finally {
      _rejectCheckRunning = false;
    }
  }

  /// Run on every way out — sign-out, a rejected session, a deleted account.
  /// Services holding the previous user's data register here: the home
  /// brief (agenda, promises, messages) survived sign-out and was shown to
  /// the next account, and the assistant's live session kept streaming.
  /// A hook list rather than direct calls, so this file needs no imports
  /// of the services that depend on it.
  final List<Future<void> Function()> _signOutHooks = [];
  void onSignOut(Future<void> Function() hook) => _signOutHooks.add(hook);

  /// The other side: run once there is a session — a restored one at
  /// launch, or a fresh sign-in. The AI config refreshes itself here
  /// (main.dart). Not awaited: nothing waits on them.
  final List<Future<void> Function()> _signInHooks = [];
  void onSignIn(Future<void> Function() hook) => _signInHooks.add(hook);

  void _runSignInHooks() {
    for (final hook in _signInHooks) {
      hook().catchError((_) {});
    }
  }

  Future<void> _clear() async {
    user = null;
    ApiService.sessionToken = null;
    for (final key in const [_tokenKey, _userCacheKey]) {
      try {
        await _storage.delete(key: key);
      } catch (e) {
        // The clean-up below still has to run.
        AppLog.add('auth', 'clearing $key failed: $e');
      }
    }
    for (final hook in _signOutHooks) {
      try {
        await hook().timeout(const Duration(seconds: 3));
      } catch (e) {
        // One service failing to clean up, or never finishing (a player that
        // does not answer), must not keep the user signed in.
        AppLog.add('auth', 'sign-out clean-up: $e');
      }
    }
  }

  /// Permanently deletes the account on the server, then signs out here.
  /// Throws (and stays signed in) if the server refused.
  Future<void> deleteAccount() async {
    await ApiService.deleteMyAccount();
    await signOut(accountGone: true);
  }

  /// Shared tail of every flow: call the backend, store token, set user.
  Future<void> _post(String path, Map<String, dynamic> body) async {
    final data = await _send(path, body);
    await _signedIn(data);
  }

  /// The request every sign-in route shares; the server's own words on refusal.
  Future<Map<String, dynamic>> _send(String path, Map<String, dynamic> body) async {
    late http.Response r;
    try {
      r = await http
          .post(
            Uri.parse('${ApiService.baseUrl}$path'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      // Say which it is: their internet, or our server (2026-10-09).
      await NetStatus.instance.check();
      throw AuthException(NetStatus.instance.state.value == NetState.offline
          ? 'No internet connection. Check Wi-Fi or mobile data and retry.'
          : 'Unable to reach the server. Please try again shortly.');
    }

    final Map<String, dynamic> data;
    try {
      data = jsonDecode(r.body) as Map<String, dynamic>;
    } catch (_) {
      throw AuthException(r.statusCode == 429
          ? 'Too many sign-in attempts. Please wait a few minutes and try again.'
          : "Unable to sign you in. Please try again shortly.");
    }

    if (r.statusCode != 200) {
      final msg = data['error'] as String?;
      throw AuthException(msg == null || msg.isEmpty
          ? "Unable to sign you in. Please try again shortly."
          : msg[0].toUpperCase() + msg.substring(1));
    }
    return data;
  }

  Future<void> _signedIn(Map<String, dynamic> data) async {
    final token = data['token'] as String;
    sessionEnded = false;
    try {
      await _storage.write(key: _tokenKey, value: token);
    } catch (e) {
      // Signed in for this visit; the next launch asks again.
      AppLog.add('auth', 'token write failed: $e');
    }
    ApiService.sessionToken = token;
    user = AppUser.fromJson(data['user']);
    lastSignInWasNew = (data['isNew'] as bool?) ?? false;
    // Register this device NOW that there is a session to attach it to.
    // Doing it at app start meant the request went out unauthenticated and
    // the token was never stored, so incoming agent messages arrived with
    // no notification at all. Not awaited — sign-in must not wait on a
    // permission prompt.
    PushService.instance.syncToken();
    _runSignInHooks();
    notifyListeners();
  }
}
