import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../ai/listen.dart' show RecordedAudio;
import '../ai/live_voice.dart' show LiveTurnAudio;
import '../ai/session_tape.dart' show TapePiece, SessionTape;
import '../core/log.dart';
import 'api_service.dart';
import 'privacy_prefs_service.dart';

/// HEARING A LIVE TURN (2026-10-01). The fast voice runs phone ↔ Gemini,
/// so the server never hears it; the owner needs to, for the testers who
/// said yes to "Help improve the assistant". Both halves of a finished
/// turn — what the microphone fed to Live and what Live spoke back — are
/// posted once the turn is recorded. The server keeps them only for a
/// consenting user (it checks too) and the admin panel plays them back.
///
/// Never on the hot path, never a failure anyone sees: a missed upload
/// is one AppLog line.
class TurnAudioUploader {
  TurnAudioUploader._();

  static const _timeout = Duration(seconds: 25);

  /// Only for a person whose "Help improve the assistant" is on, by their
  /// own choice or the server's policy (2026-12-24). The server never KEPT
  /// anyone else's audio, but it was still sent, which is not what the
  /// privacy policy says. Unknown (the choice could not be read) = no.
  static Future<bool> Function() allowed = _allowed;

  static Future<bool> _allowed() async {
    final prefs = PrivacyPrefsService.instance;
    if (!prefs.loaded) await prefs.loadOnce();
    return prefs.loaded && prefs.isOn;
  }

  /// Another account on this phone: the last one's answer is not theirs.
  static void forgetAccount() => _declinedAt = null;

  /// One classic-voice turn, recorded (record mode): the microphone's WAV
  /// goes up as the user half; the reply was text, so there is no agent
  /// half. Same endpoint, same review rules.
  static Future<void> sendUser(String turnId, DateTime startedAt, RecordedAudio audio) {
    final pcm = wavPcm(audio.bytes);
    if (pcm == null) return Future.value();
    return send(LiveTurnAudio(turnId: turnId, startedAt: startedAt, user: [pcm], agent: const []));
  }

  /// The samples of a 16-bit mono WAV (the recorder's output), or null
  /// when the bytes are not one.
  static Uint8List? wavPcm(Uint8List b) {
    if (b.length < 44 || String.fromCharCodes(b.sublist(0, 4)) != 'RIFF') return null;
    var i = 12;
    while (i + 8 <= b.length) {
      final id = String.fromCharCodes(b.sublist(i, i + 4));
      final size = b[i + 4] | (b[i + 5] << 8) | (b[i + 6] << 16) | (b[i + 7] << 24);
      if (id == 'data') {
        final end = (i + 8 + size).clamp(i + 8, b.length);
        return b.sublist(i + 8, end);
      }
      i += 8 + size + (size.isOdd ? 1 : 0);
    }
    return null;
  }

  static Future<void> send(LiveTurnAudio a) async {
    if (!await allowed()) return;
    final user = _join(a.user);
    final agent = _join(a.agent);
    if (user.length < 3200 && agent.length < 3200) return;
    try {
      final req = http.MultipartRequest(
          'POST', Uri.parse('${ApiService.baseUrl}/ai/turn-audio'))
        ..headers.addAll(Map.of(ApiService.authHeaders)..remove('Content-Type'))
        ..fields['turn_id'] = a.turnId
        ..fields['started_at'] = a.startedAt.millisecondsSinceEpoch.toString()
        ..fields['user_rate'] = a.userRate.toString()
        ..fields['agent_rate'] = a.agentRate.toString();
      if (user.isNotEmpty) {
        req.files.add(http.MultipartFile.fromBytes('user', user, filename: 'user.pcm'));
      }
      if (agent.isNotEmpty) {
        req.files.add(http.MultipartFile.fromBytes('agent', agent, filename: 'agent.pcm'));
      }
      final res = await req.send().timeout(_timeout);
      if (res.statusCode == 200 || res.statusCode == 204) {
        AppLog.add('live', 'turn audio ${res.statusCode == 204 ? 'declined' : 'uploaded'} '
            '(${(user.length + agent.length) ~/ 1024} KB)');
      } else {
        AppLog.add('live', 'turn audio not uploaded: ${res.statusCode}');
      }
    } catch (e) {
      AppLog.add('live', 'turn audio not uploaded: ${e.runtimeType}');
    }
  }

  /// When the server last said it keeps nothing for this account: pieces
  /// are not sent again for a while (2 MB each, for nothing).
  static DateTime? _declinedAt;

  /// One piece of the whole conversation (SessionTape, 2026-12-20). True
  /// when it needs no retry: stored, declined, or not wanted at all.
  static Future<bool> sendPiece(TapePiece p) async {
    if (!await allowed()) return true;
    final d = _declinedAt;
    if (d != null && DateTime.now().difference(d) < const Duration(minutes: 10)) return true;
    try {
      final req = http.MultipartRequest(
          'POST', Uri.parse('${ApiService.baseUrl}/ai/session-audio'))
        ..headers.addAll(Map.of(ApiService.authHeaders)..remove('Content-Type'))
        ..fields['tape_id'] = p.tapeId
        ..fields['piece'] = p.piece.toString()
        ..fields['offset_ms'] = p.offsetMs.toString()
        ..fields['started_at'] = p.startedAt.millisecondsSinceEpoch.toString()
        ..fields['rate'] = SessionTape.rate.toString()
        ..fields['events'] = jsonEncode(p.events);
      if (p.conversationId != null) req.fields['conversation_id'] = p.conversationId!;
      if (p.pcm.isNotEmpty) {
        req.files.add(http.MultipartFile.fromBytes('audio', p.pcm, filename: 'piece.pcm'));
      }
      final res = await req.send().timeout(const Duration(seconds: 40));
      if (res.statusCode == 204) {
        _declinedAt = DateTime.now();
        AppLog.add('live', 'conversation audio declined (help improve is off)');
        return true;
      }
      if (res.statusCode == 200) {
        _declinedAt = null;
        AppLog.add('live', 'conversation audio piece ${p.piece} uploaded (${p.pcm.length ~/ 1024} KB)');
        return true;
      }
      AppLog.add('live', 'conversation audio piece ${p.piece} not uploaded: ${res.statusCode}');
      // A refused piece (400) would be refused again.
      return res.statusCode >= 400 && res.statusCode < 500 && res.statusCode != 401 && res.statusCode != 429;
    } catch (e) {
      AppLog.add('live', 'conversation audio piece ${p.piece} not uploaded: ${e.runtimeType}');
      return false;
    }
  }

  static Uint8List _join(List<Uint8List> parts) {
    var n = 0;
    for (final p in parts) {
      n += p.length;
    }
    final out = Uint8List(n);
    var o = 0;
    for (final p in parts) {
      out.setRange(o, o + p.length, p);
      o += p.length;
    }
    return out;
  }
}
