import 'dart:async' show TimeoutException;
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/log.dart';
import '../models/client.dart';
import '../models/reminder.dart';
import '../models/call_outcome.dart';
import '../models/user_document.dart';
import '../models/remote_config.dart';
import 'document_events.dart';
import 'net_status.dart';

/// All network traffic goes app → backend → AI providers.
/// The app never holds AI provider keys.
class ApiService {
  /// Compile-time BASE_URL wins when provided:
  ///   flutter run --dart-define=BASE_URL=http://192.168.1.5:3000
  static const String _envBaseUrl = String.fromEnvironment('BASE_URL');

  /// When no override is provided, default to the production backend.
  /// Diagnostics can override at runtime (persisted), --dart-define=BASE_URL
  /// overrides at build. Production is api.myassistantapp.tech (the Docker
  /// VPS, see backend deploy/docker-vps).
  static String get _defaultBaseUrl {
    if (_envBaseUrl.isNotEmpty) return _envBaseUrl;
    return 'https://api.myassistantapp.tech';
  }

  /// This install's Android versionCode (set once at startup).
  static int? appBuild;

  static String? _runtimeBaseUrl;

  /// The URL every request uses right now.
  static String get baseUrl => _runtimeBaseUrl ?? _defaultBaseUrl;

  static const String _serverPrefKey = 'server_url_override';

  /// Which server URLs may replace the default. The override exists so a
  /// moved server needs no rebuild — but every request carries the session
  /// token to it, and Diagnostics (reachable by voice) could point release
  /// builds at a plain-http host. Release builds accept https only; debug
  /// builds may use a local http server.
  ///
  /// AND ONLY OUR OWN SERVERS (2026-11-25): "any https address" still let
  /// someone talk a user into saying or pasting a stranger's URL, and the
  /// session token and every request then went there. A release build
  /// follows an override only to a host under [ownDomains].
  static bool overrideAllowed(String url, {bool release = kReleaseMode}) {
    if (!release) return url.startsWith('http');
    final u = Uri.tryParse(url);
    if (u == null || u.scheme != 'https' || u.host.isEmpty || u.userInfo.isNotEmpty) return false;
    final host = u.host.toLowerCase();
    return ownDomains.any((d) => host == d || host.endsWith('.$d'));
  }

  /// The domains this product's servers live under: production, and the
  /// development server the owner previews against.
  static const ownDomains = <String>[
    'myassistantapp.tech',
    '200-97-184-110.sslip.io',
  ];

  /// Load a saved runtime override (called once at app start).
  static Future<void> loadServerOverride() async {
    try {
      final p = await SharedPreferences.getInstance();
      final v = p.getString(_serverPrefKey);
      if (v != null && overrideAllowed(v)) _runtimeBaseUrl = v;
      AppLog.add(
          'api',
          'server = $baseUrl'
              '${_runtimeBaseUrl != null ? ' (runtime override)' : ''}');
    } catch (_) {}
  }

  /// Set (or clear with null/empty) the runtime server override.
  static Future<void> setServerOverride(String? url) async {
    final clean = url?.trim();
    final p = await SharedPreferences.getInstance();
    if (clean == null || clean.isEmpty) {
      _runtimeBaseUrl = null;
      await p.remove(_serverPrefKey);
    } else if (!overrideAllowed(clean)) {
      AppLog.add(
          'api', 'server override refused (release builds need https): $clean');
      return;
    } else {
      _runtimeBaseUrl = clean.replaceAll(RegExp(r'/+$'), '');
      await p.setString(_serverPrefKey, _runtimeBaseUrl!);
    }
    AppLog.add('api', 'server changed to $baseUrl');
  }

  /// Shared secret matching the backend's APP_API_KEY (dev/X-App-Key mode).
  /// Pass with: --dart-define=APP_API_KEY=...
  static const String _appApiKey = String.fromEnvironment('APP_API_KEY');

  /// Generic JSON request helper (POST/PUT/DELETE) used by MCP settings.
  /// Returns the decoded body, or null on any failure — callers surface a
  /// friendly message rather than an exception.
  ///
  /// [timeout] exists because this was the ONE helper here without one.
  /// Dart's http client has no default request deadline, so a half-open
  /// socket — the ordinary case of walking out of wifi range — left the
  /// request pending until the OS gave up minutes later. On the last
  /// onboarding step that meant a spinner that never resolved and an
  /// account that could not be finished; on Chat it meant a send button
  /// that span forever. Every caller already treats null as failure and
  /// says so, so a deadline simply lets them reach that path.
  static Future<Map<String, dynamic>?> sendJson(String path,
      {String method = 'POST',
      Object? body,
      Duration timeout = const Duration(seconds: 20)}) async {
    final visit = _visit;
    try {
      final uri = Uri.parse('$baseUrl$path');
      final headers = {..._authHeaders, 'Content-Type': 'application/json'};
      final payload = body == null ? null : jsonEncode(body);
      late final http.Response r;
      switch (method) {
        case 'PUT':
          r = await _client
              .put(uri, headers: headers, body: payload)
              .timeout(timeout);
        case 'PATCH':
          r = await _client
              .patch(uri, headers: headers, body: payload)
              .timeout(timeout);
        case 'DELETE':
          r = await _client
              .delete(uri, headers: headers, body: payload)
              .timeout(timeout);
        default:
          r = await _client
              .post(uri, headers: headers, body: payload)
              .timeout(timeout);
      }
      if (_leftSince(visit, path)) return null;
      if (r.statusCode >= 300) {
        _flagAuthFailure(r.statusCode);
        AppLog.add('api', '$method $path -> ${r.statusCode}');
        // A REFUSAL THE USER CAN ACT ON IS NOT A NULL. 409 carries the
        // server's own explanation ("that is a female name and a male
        // voice…"); swallowing it left the app saying "couldn't save",
        // which tells the user nothing about what to change.
        if (r.statusCode == 409 && r.body.isNotEmpty) {
          try {
            final d = jsonDecode(r.body);
            if (d is Map<String, dynamic>) return {...d, 'rejected': true};
          } catch (_) {/* fall through to null */}
        }
        return null;
      }
      final decoded = r.body.isEmpty ? {} : jsonDecode(r.body);
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } catch (e) {
      if (isConnectError(e)) NetStatus.instance.requestFailed();
      AppLog.add('api', '$method $path -> $e');
      return null;
    }
  }

  /// Fires when the backend rejects our session token (401) — the account
  /// was deleted, or the token expired. AuthService wires this to a
  /// re-verify + sign-out, so a deleted user's app returns to the login
  /// screen on its own instead of limping along on cached data until the
  /// next cold start. Throttled: one burst of failing calls is one signal.
  static void Function()? onSessionRejected;
  static DateTime _lastAuthReject = DateTime.fromMillisecondsSinceEpoch(0);

  /// For clients outside this file (the voice loop's session and posts):
  /// a 401 there means the same thing as a 401 here.
  static void noteAuthStatus(int status) => _flagAuthFailure(status);

  static void _flagAuthFailure(int status) {
    if (status != 401 || sessionToken == null) return;
    final now = DateTime.now();
    if (now.difference(_lastAuthReject) < const Duration(seconds: 30)) return;
    _lastAuthReject = now;
    onSessionRejected?.call();
  }

  /// Small generic GET helper (used by the live-mode availability probe).
  /// [timeout] defaults to the 6s probe budget; endpoints that think
  /// before answering (mail triage runs a model) must pass their own or
  /// they fail as "unreachable" while the server is still working.
  static Future<Map<String, dynamic>?> getJson(String path,
      {Duration timeout = const Duration(seconds: 6)}) async {
    final visit = _visit;
    try {
      http.Response r;
      try {
        r = await _client
            .get(Uri.parse('$baseUrl$path'), headers: _authHeaders)
            .timeout(timeout);
      } catch (e) {
        // ONE RETRY on a dropped connection (product audit 2026-11-21):
        // on Indian mobile networks a socket reset or a failed handshake
        // is common and the second try usually works. Only fast transport
        // failures retry — a timeout does not, so a probe's budget holds —
        // and a GET is safe to repeat.
        if (!isConnectError(e) || e is TimeoutException) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 800));
        r = await _client
            .get(Uri.parse('$baseUrl$path'), headers: _authHeaders)
            .timeout(timeout);
      }
      if (_leftSince(visit, path)) return null;
      if (r.statusCode != 200) {
        _flagAuthFailure(r.statusCode);
        AppLog.add('api', '$path -> ${r.statusCode}');
        return null;
      }
      final body = jsonDecode(r.body);
      return body is Map<String, dynamic> ? body : null;
    } catch (e) {
      if (isConnectError(e)) NetStatus.instance.requestFailed();
      AppLog.add('api', '$path -> $e');
      return null;
    }
  }

  /// POST a JSON body and read a JSON answer. The twin of [getJson] —
  /// same auth headers, same "null rather than throw" contract, so a
  /// screen can treat a dead network and a refusal the same way.
  /// Told when the server refuses a request for lack of credits (402).
  static void Function(String message)? onPaymentRequired;

  static Future<Map<String, dynamic>?> postJson(String path, Object body,
      {Duration timeout = const Duration(seconds: 12)}) async {
    final visit = _visit;
    try {
      final r = await _client
          .post(Uri.parse('$baseUrl$path'),
              headers: _authHeaders, body: jsonEncode(body))
          .timeout(timeout);
      if (_leftSince(visit, path)) return null;
      if (r.statusCode < 200 || r.statusCode >= 300) {
        _flagAuthFailure(r.statusCode);
        AppLog.add('api', '$path -> ${r.statusCode}');
        // 402: the wallet cannot cover this. Still a null to the caller
        // (which falls back as on any failure); the reason is passed on.
        if (r.statusCode == 402) {
          try {
            final d = jsonDecode(r.body);
            // Voice refusals (/ai/…) are quiet: the standard or phone voice
            // simply carries on, with no "Add Credits" notice (2026-12-21).
            if (d is Map && d['error'] is String && d['code'] != 'budget_exceeded' && !path.startsWith('/ai/')) {
              onPaymentRequired?.call(d['error'] as String);
            }
          } catch (_) {}
        }
        return null;
      }
      if (r.body.isEmpty) return const {};
      final decoded = jsonDecode(r.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (e) {
      if (isConnectError(e)) NetStatus.instance.requestFailed();
      AppLog.add('api', '$path -> $e');
      return null;
    }
  }

  /// POST a JSON body and read the answer as it arrives (server-sent
  /// events — the Jyotish reading). Same auth headers as [postJson]. The
  /// caller reads `statusCode` and `stream`; a dead network throws, as
  /// http's send does.
  static Future<http.StreamedResponse> postStream(String path, Object body,
      {Duration timeout = const Duration(seconds: 30)}) async {
    final req = http.Request('POST', Uri.parse('$baseUrl$path'))
      ..headers.addAll({
        ..._authHeaders,
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
      })
      ..body = jsonEncode(body);
    try {
      final resp = await _client.send(req).timeout(timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        _flagAuthFailure(resp.statusCode);
        AppLog.add('api', '$path -> ${resp.statusCode}');
      }
      return resp;
    } catch (e) {
      if (isConnectError(e)) NetStatus.instance.requestFailed();
      rethrow;
    }
  }

  /// GET a protected binary resource (voice samples, for example).
  /// Uses the same authentication and failure logging as the JSON helpers.
  static Future<Uint8List?> getBytes(String path,
      {Duration timeout = const Duration(seconds: 40)}) async {
    final visit = _visit;
    try {
      final headers = Map<String, String>.of(_authHeaders)
        ..remove('Content-Type');
      final r = await _client
          .get(Uri.parse('$baseUrl$path'), headers: headers)
          .timeout(timeout);
      if (_leftSince(visit, path)) return null;
      if (r.statusCode < 200 || r.statusCode >= 300) {
        _flagAuthFailure(r.statusCode);
        AppLog.add('api', 'GET $path -> ${r.statusCode}');
        return null;
      }
      return r.bodyBytes;
    } catch (e) {
      if (isConnectError(e)) NetStatus.instance.requestFailed();
      AppLog.add('api', 'GET $path -> $e');
      return null;
    }
  }

  /// DELETE, for the places a resource is removed rather than changed.
  /// Same contract as [getJson] and [postJson]: null on anything that is
  /// not a success, so a caller never has to tell a refusal from a dead
  /// network.
  static Future<Map<String, dynamic>?> deleteJson(String path,
      {Duration timeout = const Duration(seconds: 12)}) async {
    final visit = _visit;
    try {
      final r = await _client
          .delete(Uri.parse('$baseUrl$path'), headers: _authHeaders)
          .timeout(timeout);
      if (_leftSince(visit, path)) return null;
      if (r.statusCode < 200 || r.statusCode >= 300) {
        _flagAuthFailure(r.statusCode);
        AppLog.add('api', '$path -> ${r.statusCode}');
        return null;
      }
      if (r.body.isEmpty) return const {};
      final decoded = jsonDecode(r.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (e) {
      if (isConnectError(e)) NetStatus.instance.requestFailed();
      AppLog.add('api', '$path -> $e');
      return null;
    }
  }

  /// Session JWT issued by the backend after any sign-in (email/Google/Apple).
  /// Managed by AuthService — set on sign-in, cleared on sign-out.
  static String? get sessionToken => _sessionToken;
  static String? _sessionToken;
  static set sessionToken(String? v) {
    if (v == null && _sessionToken != null) _visit++;
    _sessionToken = v;
  }

  /// One count for each session that ended here. An answer asked for in one
  /// session and arriving in the next is no answer: it was the last
  /// person's wallet, name or messages (2026-12-25). A renewed token is
  /// still the same session.
  static int _visit = 0;

  static bool _leftSince(int visit, String path) {
    if (visit == _visit) return false;
    AppLog.add('api', '$path -> dropped, signed out meanwhile');
    return true;
  }

  /// Last known GPS fix — set from LocationService;
  /// lets the backend answer "what's the weather" without a city name.
  static double? geoLat;
  static double? geoLng;

  /// One long-lived client: the TCP+TLS connection to the backend stays
  /// open between turns, saving a full handshake on every voice exchange.
  static final http.Client _client = http.Client();

  /// Public alias for feature modules that build their own requests.
  static Map<String, String> get authHeaders => _authHeaders;

  static Map<String, String> get _authHeaders => {
        'Content-Type': 'application/json',
        if (sessionToken != null)
          'Authorization': 'Bearer $sessionToken'
        else if (_appApiKey.isNotEmpty)
          'X-App-Key': _appApiKey,
        // Clock + place on EVERY call: the brief, the calendar and the
        // classic voice path all parse times server-side, and without
        // this header every user on earth was stamped IST (+330).
        'X-TZ-Offset': DateTime.now().timeZoneOffset.inMinutes.toString(),
        // Which build THIS install is — lets the server gate capabilities
        // (e.g. auto-SMS) so it never promises what the app can't do.
        if (appBuild != null) 'X-App-Build': appBuild.toString(),
        if (geoLat != null) 'X-Geo-Lat': geoLat!.toStringAsFixed(4),
        if (geoLng != null) 'X-Geo-Lng': geoLng!.toStringAsFixed(4),
        // THE CHARGE, because "I'm going out" is partly a question about
        // the phone. Read from a cached value, never inside this getter —
        // it runs on every single request.
        if (batteryPct != null) 'X-Battery': '$batteryPct',
        if (batteryPct != null) 'X-Charging': batteryCharging ? '1' : '0',
      };

  /// Last known battery level, refreshed by the app shell. Null until the
  /// first reading, and a null is simply not sent — the server leaves the
  /// charge out of its answer rather than guessing at it.
  static int? batteryPct;
  static bool batteryCharging = false;

  /// HAND A TASK OVER AND WALK AWAY — the home-screen widget's one call.
  ///
  /// Not a conversation: the server queues it, answers immediately, works
  /// on it with the phone in a pocket and pushes the outcome. Returns
  /// true when the server took it.
  static Future<bool> queueQuickTask(String task) async {
    final t = task.trim();
    if (t.isEmpty) return false;
    try {
      final r = await _client
          .post(Uri.parse('$baseUrl/tasks/quick'),
              headers: _authHeaders, body: jsonEncode({'task': t}))
          .timeout(const Duration(seconds: 20));
      return r.statusCode == 202;
    } catch (_) {
      return false;
    }
  }

  static RemoteConfig config = const RemoteConfig();

  /// Fire-and-forget connection warm-up. Called the instant the wake
  /// word fires so DNS/TLS (and a sleeping free-tier host) are already
  /// awake by the time the question finishes being spoken.
  static void warm() {
    http
        .get(Uri.parse('$baseUrl/health'))
        .timeout(const Duration(seconds: 8))
        .ignore();
  }

  /// Auth headers for Image.network on protected image endpoints.
  static Map<String, String> get imageHeaders =>
      Map.of(_authHeaders)..remove('Content-Type');

  // ---------------------------------------------------------------------
  // SAVED DOCUMENTS — Hari's long-term document memory. Upload once; the
  // backend analyzes it (title/date/summary/tags) and can recall it later
  // from a plain voice request in any chat.
  // ---------------------------------------------------------------------

  /// Save a file into Hari's memory. [note] is the user's own words —
  /// e.g. what the doctor suggested — recited back on recall. Pass
  /// [clientId] to file it straight into that person's case file.
  static Future<UserDocument> uploadDocument({
    required List<int> bytes,
    required String filename,
    required String mimeType,
    String note = '',
    int? clientId,
    String? person, // whose records this belongs to ("Prasant")
  }) async =>
      (await uploadDocumentDetailed(
        bytes: bytes,
        filename: filename,
        mimeType: mimeType,
        note: note,
        clientId: clientId,
        person: person,
      ))
          .document;

  /// Same upload, but returns WHERE the server actually filed it — the
  /// case file it landed in (if any), or the ambiguous candidates when a
  /// spoken person name matched several clients. Callers use this to tell
  /// the user the truth ("Saved to Manish's file" vs "Saved to your
  /// documents") instead of assuming.
  ///
  /// Throws [DocumentUploadException] with the server's message on any
  /// non-200 — nothing was saved in that case.
  static Future<DocumentUploadResult> uploadDocumentDetailed({
    required List<int> bytes,
    required String filename,
    required String mimeType,
    String note = '',
    int? clientId,
    String? person,
  }) async {
    final req = http.MultipartRequest('POST', Uri.parse('$baseUrl/docs'))
      ..headers.addAll(Map.of(_authHeaders)..remove('Content-Type'))
      ..fields['note'] = note
      ..files.add(http.MultipartFile.fromBytes('file', bytes,
          filename: filename, contentType: MediaType.parse(mimeType)));
    if (clientId != null) req.fields['clientId'] = clientId.toString();
    if (person != null && person.trim().isNotEmpty) {
      req.fields['person'] = person.trim();
    }
    final resp = await _client.send(req).timeout(const Duration(seconds: 90));
    final body = await resp.stream.bytesToString();
    if (resp.statusCode != 200) {
      throw DocumentUploadException(resp.statusCode, _errorMessage(body));
    }
    final j = jsonDecode(body) as Map<String, dynamic>;
    final result = DocumentUploadResult.fromJson(j);
    DocumentEvents.bump();
    return result;
  }

  /// POST one file as multipart/form-data (field "file") with the usual
  /// auth headers — the Jyotish horoscope reader (2026-11-23). The decoded
  /// JSON on 200; otherwise null, with the server's own sentence when it
  /// gave one ("Use a photo (JPEG or PNG) or a PDF…").
  static Future<({Map<String, dynamic>? json, String? message})> postFile(
    String path, {
    required List<int> bytes,
    required String filename,
    required String mimeType,
    Duration timeout = const Duration(seconds: 75),
  }) async {
    try {
      final req = http.MultipartRequest('POST', Uri.parse('$baseUrl$path'))
        ..headers.addAll(Map.of(_authHeaders)..remove('Content-Type'))
        ..files.add(http.MultipartFile.fromBytes('file', bytes,
            filename: filename, contentType: MediaType.parse(mimeType)));
      final resp = await _client.send(req).timeout(timeout);
      final body = await resp.stream.bytesToString();
      if (resp.statusCode != 200) {
        _flagAuthFailure(resp.statusCode);
        AppLog.add('api', '$path -> ${resp.statusCode}');
        String? message;
        try {
          final j = jsonDecode(body);
          if (j is Map && j['message'] is String) message = j['message'] as String;
        } catch (_) {}
        return (json: null, message: message);
      }
      final j = jsonDecode(body);
      return (json: j is Map<String, dynamic> ? j : null, message: null);
    } catch (e) {
      if (isConnectError(e)) NetStatus.instance.requestFailed();
      AppLog.add('api', '$path failed: $e');
      return (json: null, message: null);
    }
  }

  static String _errorMessage(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['error'] is String) return j['error'] as String;
    } catch (_) {}
    return '';
  }

  /// The user's OWN documents only (My documents) — never anything filed
  /// under a client/patient; those are read through [fetchClientProfile].
  /// Calls the assistant placed for the user, newest first — what the
  /// Calls screen shows, including what the other person actually said.
  static Future<List<CallOutcome>> fetchCallOutcomes({int limit = 50}) async {
    final r = await _client
        .get(Uri.parse('$baseUrl/outcomes?kind=agent_call&limit=$limit'),
            headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('outcomes ${r.statusCode}');
    }
    return CallOutcome.listFromJson(jsonDecode(r.body)['outcomes']);
  }

  /// [scope] personal (My Documents), clients (filed in case files) or all.
  static Future<List<UserDocument>> fetchDocuments(
      {String scope = 'personal'}) async {
    final r = await _client
        .get(Uri.parse('$baseUrl/docs?scope=$scope'), headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('docs ${r.statusCode}');
    }
    return UserDocument.listFromJson(jsonDecode(r.body)['documents']);
  }

  /// Permanently deletes a document from the account. Throws unless the
  /// server confirmed the deletion (404 = it was already gone, treated as
  /// success so a retry can't get stuck).
  static Future<void> deleteDocument(int id) async {
    final r = await _client
        .delete(Uri.parse('$baseUrl/docs/$id'), headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200 && r.statusCode != 404) {
      _flagAuthFailure(r.statusCode);
      throw Exception('docs ${r.statusCode}');
    }
    DocumentEvents.bump();
  }

  /// URL of the original file bytes (use with [imageHeaders] for auth).
  static String documentFileUrl(int id) => '$baseUrl/docs/$id/file';

  /// Downloads a saved document's raw bytes (auth required) so the app can
  /// share it out — WhatsApp, email, etc. Returns the bytes + mime type.
  static Future<({List<int> bytes, String mime})> downloadDocument(
      int id) async {
    final r = await _client
        .get(Uri.parse('$baseUrl/docs/$id/file'), headers: _authHeaders)
        .timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('docs ${r.statusCode}');
    }
    final mime = r.headers['content-type']?.split(';').first.trim() ??
        'application/octet-stream';
    return (bytes: r.bodyBytes, mime: mime);
  }

  // ---------------------------------------------------------------------
  // PROFESSIONAL MODE — clients / patients. One case file per person:
  // profile + dated notes + linked documents. Recalled by voice
  // ("pull up patient Ramesh's file") through the normal chat/voice loop.
  // ---------------------------------------------------------------------

  static Future<List<Client>> fetchClients() async {
    final r = await _client
        .get(Uri.parse('$baseUrl/clients'), headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('clients ${r.statusCode}');
    }
    return Client.listFromJson(jsonDecode(r.body)['clients']);
  }

  static Future<Client> createClient({
    required String name,
    String kind = 'client',
    String phone = '',
    String email = '',
    String summary = '',
    String tags = '',
  }) async {
    final r = await _client
        .post(Uri.parse('$baseUrl/clients'),
            headers: _authHeaders,
            body: jsonEncode({
              'name': name,
              'kind': kind,
              'phone': phone,
              'email': email,
              'summary': summary,
              'tags': tags,
            }))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('clients ${r.statusCode}');
    }
    return Client.fromJson((jsonDecode(r.body)
        as Map<String, dynamic>)['client'] as Map<String, dynamic>);
  }

  /// The full case file: profile + notes (newest first) + linked documents.
  static Future<
      ({
        Client client,
        List<ClientNote> notes,
        List<UserDocument> documents,
        Map<String, dynamic>? recall,
        double balance,
      })> fetchClientProfile(int id) async {
    final r = await _client
        .get(Uri.parse('$baseUrl/clients/$id'), headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('clients ${r.statusCode}');
    }
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    return (
      client: Client.fromJson(j['client'] as Map<String, dynamic>),
      notes: ClientNote.listFromJson(j['notes']),
      documents: UserDocument.listFromJson(j['documents']),
      recall: j['recall'] is Map
          ? (j['recall'] as Map).cast<String, dynamic>()
          : null,
      balance: (j['balance'] as num?)?.toDouble() ?? 0,
    );
  }

  static Future<Client> updateClient(int id, Map<String, dynamic> patch) async {
    final r = await _client
        .patch(Uri.parse('$baseUrl/clients/$id'),
            headers: _authHeaders, body: jsonEncode(patch))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('clients ${r.statusCode}');
    }
    return Client.fromJson((jsonDecode(r.body)
        as Map<String, dynamic>)['client'] as Map<String, dynamic>);
  }

  /// Deletes the person's card + notes. Their saved documents are KEPT
  /// (just unlinked) — the server never destroys files on card deletion.
  /// Deletes the case file AND the documents filed in it (the UI's
  /// confirmation says so). Throws unless the server confirmed.
  static Future<void> deleteClient(int id) async {
    final r = await _client
        .delete(Uri.parse('$baseUrl/clients/$id'), headers: _authHeaders)
        .timeout(const Duration(seconds: 30));
    if (r.statusCode != 200 && r.statusCode != 404) {
      _flagAuthFailure(r.statusCode);
      throw Exception('clients ${r.statusCode}');
    }
    DocumentEvents.bump();
  }

  static Future<ClientNote> addClientNote(int clientId, String text) async {
    final r = await _client
        .post(Uri.parse('$baseUrl/clients/$clientId/notes'),
            headers: _authHeaders, body: jsonEncode({'text': text}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('clients ${r.statusCode}');
    }
    return ClientNote.fromJson((jsonDecode(r.body)
        as Map<String, dynamic>)['note'] as Map<String, dynamic>);
  }

  /// Throws unless the server confirmed (404 = already gone).
  static Future<void> deleteClientNote(int clientId, int noteId) async {
    final r = await _client
        .delete(Uri.parse('$baseUrl/clients/$clientId/notes/$noteId'),
            headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200 && r.statusCode != 404) {
      _flagAuthFailure(r.statusCode);
      throw Exception('clients ${r.statusCode}');
    }
  }

  // ----------------------------------------------------------------------
  // Stocks & Market Data
  // ----------------------------------------------------------------------

  static Future<Map<String, dynamic>> fetchStocks() async {
    final r = await _client
        .get(Uri.parse('$baseUrl/stocks'), headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('stocks ${r.statusCode}');
    }
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  // ----------------------------------------------------------------------
  // ---------------- AGENT CALLS ----------------
  // "Call Allen Lobo and ask him what time he'll be home": the BACKEND
  // places the call and the AI talks on it; the app polls the
  // call state and speaks the contact's answer back to the user.

  /// Starts an agent call. Returns the call id, or throws:
  ///   AgentCallUnavailable — backend has no telephony configured
  ///                          (caller should fall back to direct dialing).
  static Future<String> startAgentCall({
    required String toNumber,
    required String contactName,
    required String task,
    String? lang,
    // What the USER said should happen if nobody answers. Zero means one
    // attempt: the assistant never decides to ring someone again.
    int retryTimes = 0,
    int retryGapMinutes = 0,
    // How the call should sound, when the user asked for something other
    // than ordinary courtesy. Null keeps the warm default.
    String? tone,
    // Whose voice makes the call: 'woman' (default) or 'man', when asked.
    String? voice,
  }) async {
    final r = await _client
        .post(
          Uri.parse('$baseUrl/agent-call'),
          headers: _authHeaders,
          body: jsonEncode({
            'toNumber': toNumber,
            'contactName': contactName,
            'task': task,
            if (retryTimes > 0) 'retryTimes': retryTimes,
            if (retryGapMinutes > 0) 'retryGapMinutes': retryGapMinutes,
            if (tone != null && tone.isNotEmpty) 'tone': tone,
            if (voice != null && voice.isNotEmpty) 'voice': voice,
            if (lang != null) 'lang': lang,
          }),
        )
        // The server answers once the calling service has taken the call
        // (a few seconds); 35 s so a slow moment is not mistaken for a
        // failure (2026-09-26).
        .timeout(const Duration(seconds: 35));
    if (r.statusCode == 503) throw AgentCallUnavailable();
    checkQuota(r.statusCode, r.body); // 402 → QuotaExceeded (upsell)
    if (r.statusCode != 202 && r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      // WHY it was refused, in plain words (2026-10-11) — not the server's
      // "say", which promises a direct dial this app no longer makes.
      String? reason;
      try {
        final j = jsonDecode(r.body);
        if (j is Map) reason = (j['reason'] ?? j['error'])?.toString();
      } catch (_) {}
      throw AgentCallFailed(
          r.statusCode,
          r.statusCode == 400
              ? "the saved number doesn't look like a valid phone number"
              : reason == 'call_service_rejected'
                  ? 'the calling service refused our caller number'
                  : 'the calling service did not accept the call');
    }
    final j = jsonDecode(r.body);
    final id = j is Map ? j['id']?.toString() : null;
    if (id == null || id.isEmpty) throw AgentCallFailed(r.statusCode, 'the calling service did not accept the call');
    return id;
  }

  // ---------------- PRIVACY (F2) ----------------

  /// Everything the server holds on this account, as pretty JSON —
  /// the user saves or shares the file from the Privacy screen.
  static Future<String> exportMyData() async {
    final r = await _client
        .get(Uri.parse('$baseUrl/privacy/export'), headers: _authHeaders)
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('export failed ${r.statusCode}');
    }
    return const JsonEncoder.withIndent('  ').convert(jsonDecode(r.body));
  }

  /// Permanent, irreversible account deletion (server erases every row
  /// and every stored file). Caller signs the user out afterwards.
  static Future<void> deleteMyAccount() async {
    final r = await _client
        .delete(Uri.parse('$baseUrl/privacy/account'), headers: _authHeaders)
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('delete failed ${r.statusCode}');
    }
  }

  /// One poll of an agent call. Terminal states:
  /// completed / no_answer / failed — `result` is the sentence to speak.
  static Future<({String state, String? result})> agentCallStatus(
      String id) async {
    final r = await _client
        .get(Uri.parse('$baseUrl/agent-call/$id'), headers: _authHeaders)
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('status ${r.statusCode}');
    }
    final j = jsonDecode(r.body);
    if (j is! Map) throw Exception('status: unexpected reply');
    return (state: (j['state'] ?? 'unknown').toString(), result: j['result']?.toString());
  }

  // ---------------- QUOTA ----------------

  /// Throws [QuotaExceeded] when the backend answers 402 (plan limit).
  static void checkQuota(int statusCode, String body) {
    if (statusCode != 402) return;
    String msg = 'You have reached your plan limit.';
    var serverLimit = false;
    try {
      final d = jsonDecode(body);
      msg = (d['error'] as String?) ?? msg;
      serverLimit = d['code'] == 'budget_exceeded';
    } catch (_) {}
    // The same "Add Credits" notice as every other 402 (2026-12-12), but
    // not for the server's own daily spend limit, which is not the wallet.
    if (!serverLimit) onPaymentRequired?.call(msg);
    throw QuotaExceeded(msg);
  }

  // ---------------- GOOGLE (GMAIL + CALENDAR) ----------------

  static Future<void> connectGoogle(String serverAuthCode) async {
    final r = await http
        .post(
          Uri.parse('$baseUrl/google/connect'),
          headers: _authHeaders,
          body: jsonEncode({'serverAuthCode': serverAuthCode}),
        )
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception(
          (jsonDecode(r.body)['error'] as String?) ?? 'link failed');
    }
  }

  /// True only when the server says the link is gone. A 5xx or a dead
  /// network used to read as "disconnected" while the server still held
  /// the grant and kept reading mail (audit, 2026-09-27).
  static Future<bool> disconnectGoogle() async {
    try {
      final r = await http
          .delete(Uri.parse('$baseUrl/google'), headers: _authHeaders)
          .timeout(const Duration(seconds: 15));
      _flagAuthFailure(r.statusCode);
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // ---------------- REMINDERS ----------------

  static Future<List<Reminder>> fetchReminders() async {
    final r = await http
        .get(Uri.parse('$baseUrl/reminders'), headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('reminders ${r.statusCode}');
    }
    return ((jsonDecode(r.body)['reminders'] as List?) ?? [])
        .map((j) => Reminder.fromJson(j as Map<String, dynamic>))
        .toList();
  }

  static Future<Reminder> createReminder(String text, DateTime? dueAt) async {
    final r = await http
        .post(
          Uri.parse('$baseUrl/reminders'),
          headers: _authHeaders,
          body: jsonEncode({
            'text': text,
            if (dueAt != null) 'dueAt': dueAt.millisecondsSinceEpoch,
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('reminders ${r.statusCode}');
    }
    return Reminder.fromJson(jsonDecode(r.body)['reminder']);
  }

  /// Throws unless the server confirmed, so a screen never says "Done"
  /// over a change that did not save.
  static Future<void> setReminderDone(int id, bool done) async {
    final r = await http
        .patch(
          Uri.parse('$baseUrl/reminders/$id'),
          headers: _authHeaders,
          body: jsonEncode({'done': done}),
        )
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      _flagAuthFailure(r.statusCode);
      throw Exception('reminders ${r.statusCode}');
    }
  }

  static Future<void> deleteReminder(int id) async {
    final r = await http
        .delete(Uri.parse('$baseUrl/reminders/$id'), headers: _authHeaders)
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200 && r.statusCode != 404) {
      _flagAuthFailure(r.statusCode);
      throw Exception('reminders ${r.statusCode}');
    }
  }
}

/// The backend has no telephony configured — agent calls are
/// unavailable; the app falls back to placing a normal direct call.
class AgentCallUnavailable implements Exception {}

/// The server refused to place a relayed call; [say] is its own sentence.
class AgentCallFailed implements Exception {
  AgentCallFailed(this.status, this.say);
  final int status;
  final String? say;
  @override
  String toString() => 'agent call failed: $status';
}

/// The backend answered 402: the current plan's allowance is used up.
/// [message] is a ready-to-speak upsell line from the server.
class QuotaExceeded implements Exception {
  final String message;
  QuotaExceeded(this.message);
  @override
  String toString() => message;
}
