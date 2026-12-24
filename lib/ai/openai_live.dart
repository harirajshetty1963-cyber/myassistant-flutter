import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_ai/firebase_ai.dart'
    show FunctionCall, FunctionResponse;
import 'package:web_socket_channel/io.dart';

import '../core/log.dart';
import '../services/api_service.dart';
import 'listen.dart' show CloudTranscriber;
import 'live_voice.dart';

/// THE FAST VOICE ON OPENAI REALTIME (2026-10-02, the owner: "completely
/// remove Gemini as the API provider and use OpenAI").
///
/// The phone opens its own socket to OpenAI's realtime model with a
/// short-lived key the server mints (POST /ai/realtime/secret — the real
/// key never leaves the server; the session's voice, instructions, tools
/// and audio formats are set there too). This connector speaks the app's
/// existing [LiveSessionPort] interface, so the engine that drives the
/// conversation — turns, barge-in, tools, captions — is unchanged.
///
/// Audio: the mic hands 16 kHz PCM; the model takes 24 kHz, so each chunk
/// is resampled on the way out. Replies come back as 24 kHz PCM, which the
/// player already handles by rate.
class OpenAiLiveConnector implements LiveConnector {
  OpenAiLiveConnector({
    Future<Map<String, dynamic>?> Function(Map<String, Object?> body)?
        mintSecret,
    OpenAiLiveSession Function(String model, String secret)? open,
  })  : _mint = mintSecret ??
            ((body) => ApiService.postJson('/ai/realtime/secret', body)),
        _open = open ?? _dial;

  final Future<Map<String, dynamic>?> Function(Map<String, Object?> body) _mint;
  final OpenAiLiveSession Function(String model, String secret) _open;

  static OpenAiLiveSession _dial(String model, String secret) {
    final uri = Uri.parse(
        'wss://api.openai.com/v1/realtime?model=${Uri.encodeQueryComponent(model)}');
    final channel = IOWebSocketChannel.connect(uri,
        headers: {'Authorization': 'Bearer $secret'},
        pingInterval: const Duration(seconds: 20));
    return OpenAiLiveSession(
        channel.stream, (s) => channel.sink.add(s), () => channel.sink.close());
  }

  @override
  Future<LiveSessionPort> connect(LiveSetup setup,
      {String? resumeHandle}) async {
    final clock = Stopwatch()..start();
    final body = <String, Object?>{
      'model': setup.model,
      'voice': setup.voice,
      'instructions': setup.system,
      // Gemini-shaped declarations; the server turns them into OpenAI's.
      'tools': [for (final t in setup.tools) liveDeclarationFor(t).toJson()],
    };
    final minted = await _mint(body);
    final mintMs = clock.elapsedMilliseconds;
    final secret = (minted?['value'] ?? '').toString();
    if (secret.isEmpty) throw StateError('no realtime key from the server');
    final model = (minted?['model'] ?? setup.model).toString();
    final session = _open(model, secret);
    // The server's session cap rides on the key too (/ai/realtime/secret,
    // 2026-12-17): LiveVoice uses it when /ai/config did not say.
    final cap = minted?['maxSessionSec'];
    if (cap is num && cap >= 0) session.maxSessionSec = cap.round();
    try {
      await session.ready.timeout(const Duration(seconds: 12));
    } catch (_) {
      // A socket that never said hello is still open (and pinging) and
      // its realtime session still billed; each retry used to add one.
      await session.close();
      rethrow;
    }
    AppLog.add('live', 'realtime setup token=${mintMs}ms socketReady=${clock.elapsedMilliseconds - mintMs}ms');
    return session;
  }
}

/// One realtime session over a socket. Takes the incoming frames and two
/// callbacks rather than a socket type, so a test can drive it.
class OpenAiLiveSession
    implements LiveSessionPort, CancellableReply, TruncatableReply, ProbeableSession, SessionCapped {
  OpenAiLiveSession(Stream<dynamic> incoming, this._send, this._close) {
    _out = StreamController<LiveIn>(onListen: () {
      // connect() waits for OpenAI's acknowledgement before returning, so
      // the engine can subscribe after this first event has already arrived.
      if (_serverReady) _out.add(const LiveInReady());
    });
    // A socket that dies before anyone awaits [ready] must not be an
    // unhandled error; whoever awaits it still gets the failure.
    _ready.future.ignore();
    _sub = incoming.listen(_onFrame, onError: (Object e) {
      AppLog.add('live', 'realtime socket error: ${e.runtimeType}');
      _finish();
    }, onDone: _finish);
  }

  final void Function(String) _send;
  final Future<void> Function() _close;
  late final StreamController<LiveIn> _out;
  final _ready = Completer<void>();
  bool _serverReady = false;
  StreamSubscription<dynamic>? _sub;
  bool _closed = false;
  bool _responding = false;
  bool _cutOff = false;

  /// The reply being made, and the one she was told to stop making: what
  /// is still on its way from a cancelled reply is never passed on.
  String? _replyId;
  String? _cancelledId;
  DateTime? _speechStartedAt;
  Duration? _lastSpeechDuration;

  /// The calls of the response in progress. With parallel tool calls one
  /// response can ask for several; they go to the engine together when it
  /// ends, so their answers go back in one batch and ask for ONE reply.
  final List<FunctionCall> _calls = [];
  final _clock = Stopwatch()..start();
  int _pingMs = -1000;

  /// Seconds this session may run, from the key's answer; null = not said.
  @override
  int? maxSessionSec;

  /// Resolves once the server has acknowledged the session.
  Future<void> get ready => _ready.future;

  @override
  Stream<LiveIn> get messages => _out.stream;

  void _emit(LiveIn m) {
    if (!_out.isClosed) _out.add(m);
  }

  void _alive() {
    final ms = _clock.elapsedMilliseconds;
    if (ms - _pingMs < 500) return;
    _pingMs = ms;
    _emit(const LiveInPing());
  }

  void _onFrame(dynamic frame) {
    Map<String, dynamic> e;
    try {
      final decoded = frame is String
          ? jsonDecode(frame)
          : jsonDecode(utf8.decode(frame as List<int>));
      if (decoded is! Map<String, dynamic>) return;
      e = decoded;
    } catch (_) {
      return;
    }
    _alive();
    final type = (e['type'] ?? '').toString();
    switch (type) {
      case 'session.created':
      case 'session.updated':
        final first = !_serverReady;
        _serverReady = true;
        if (type == 'session.created') _tuneTurns();
        if (!_ready.isCompleted) _ready.complete();
        if (first && _out.hasListener) _emit(const LiveInReady());
      case 'input_audio_buffer.cleared':
        // The answer to [probe]: always passed on, whatever else arrived
        // just before it (the ordinary sign of life is thinned out).
        _emit(const LiveInPing());
      case 'response.created':
        // The model has taken the request: a sign of life the engine's hello
        // waits for, so never thinned out either.
        _emit(const LiveInPing());
        // A new reply while a cancellation is still unconfirmed: OpenAI makes
        // one reply at a time, so the cancelled one is over.
        if (_cutOff) _cancelConfirmed();
        _responding = true;
        final r = e['response'];
        final id = r is Map ? r['id'] : null;
        _replyId = id is String && id.isNotEmpty ? id : null;
      case 'input_audio_buffer.speech_started':
        _speechStartedAt = DateTime.now();
        // Not the server's call: the phone decides whether the owner is
        // talking over her (LiveVoice's measured check, which knows her own
        // echo) and then cancels the reply itself ([cancelReply]).
        break;
      case 'input_audio_buffer.speech_stopped':
        final started = _speechStartedAt;
        if (started != null) _lastSpeechDuration = DateTime.now().difference(started);
        _speechStartedAt = null;
        break;
      case 'conversation.item.input_audio_transcription.completed':
        final heard = (e['transcript'] ?? '').toString();
        if (heard.trim().isNotEmpty) {
          if (plausible(heard) &&
              !madeUp(heard) &&
              _transcriptConfidenceOkay(e['logprobs']) &&
              _transcriptLengthFitsAudio(heard)) {
            _emit(LiveInContent(heard: heard));
          } else {
            // Low-confidence audio guesses should never be shown as words the
            // user said (or fed into the text fallback).
            AppLog.add('live',
                'realtime: dropped an implausible or low-confidence transcript');
          }
        }
      case 'response.output_audio.delta':
      case 'response.audio.delta':
        if (_ofCancelled(e)) break;
        // The reply item being spoken: what [truncateHeard] cuts short.
        final item = e['item_id'];
        if (item is String && item.isNotEmpty) _audioItemId = item;
        final b64 = (e['delta'] ?? '').toString();
        if (b64.isNotEmpty) {
          _emit(LiveInContent(
              audio: [(Uint8List.fromList(base64Decode(b64)), 24000)]));
        }
      case 'response.output_audio_transcript.delta':
      case 'response.audio_transcript.delta':
        if (_ofCancelled(e)) break;
        final said = (e['delta'] ?? '').toString();
        if (said.isNotEmpty) _emit(LiveInContent(said: said));
      case 'response.function_call_arguments.done':
        final name = (e['name'] ?? '').toString();
        if (name.isEmpty) break;
        Map<String, Object?> args;
        try {
          final parsed = jsonDecode((e['arguments'] ?? '{}').toString());
          args = parsed is Map
              ? parsed.cast<String, Object?>()
              : <String, Object?>{};
        } catch (_) {
          args = <String, Object?>{};
        }
        _calls
            .add(FunctionCall(name, args, id: (e['call_id'] ?? '').toString()));
      case 'response.done':
        _responding = false;
        final resp = e['response'];
        final status = resp is Map ? '${resp['status'] ?? ''}' : '';
        final output = resp is Map ? resp['output'] : null;
        final calledTools = output is List &&
            output.any((o) => o is Map && o['type'] == 'function_call');
        // What this reply cost, whatever became of it (a cancelled reply
        // is billed for what was made): before the end of the turn, so the
        // turn's record carries it.
        final used = usageOf(resp is Map ? resp['usage'] : null);
        if (used != null) _emit(LiveInContent(usage: used));
        if (status == 'failed' || status == 'incomplete') {
          AppLog.add('live',
              'realtime response $status: ${resp is Map ? '${resp['status_details'] ?? ''}' : ''}');
        }
        // A response that ends in tool calls is not the end of her turn:
        // OpenAI closes it before the tools run, and she speaks the result
        // in the next response once the phone sends the outputs back. Told
        // "turn complete" here, the engine heard silence and gave up with
        // "no answer" (2026-10-02, the client's search).
        final calls = List.of(_calls);
        _calls.clear();
        if (calls.isNotEmpty && status != 'cancelled' && status != 'failed') {
          _emit(LiveInToolCall(calls));
        }
        if (calledTools && status == 'completed') break;
        // The reply they talked over: its turn already ended at the
        // interruption. Told "complete" again, the engine closed the NEW
        // turn with nothing said and gave up with "no answer".
        if (status == 'cancelled' && _cutOff) {
          _cancelConfirmed();
          break;
        }
        // The cancellation lost the race: the reply had already finished.
        _cutOff = false;
        _cancelledId = null;
        _emit(const LiveInContent(turnComplete: true));
      case 'error':
        final err = e['error'];
        final msg =
            err is Map ? '${err['message'] ?? err['code'] ?? err}' : '$err';
        AppLog.add('live', 'realtime: $msg');
        // No AI credits: the classic voice that takes over hears with the
        // phone's own recogniser from its first word (listen.dart).
        final code = err is Map ? '${err['code'] ?? err['type'] ?? ''}' : '';
        if (CloudTranscriber.creditsGone('$code $msg')) CloudTranscriber.restNow();
        if (!_ready.isCompleted) _ready.completeError(StateError(msg));
      default:
        break;
    }
  }

  void _finish() {
    if (_closed) return;
    _closed = true;
    if (!_ready.isCompleted) {
      _ready.completeError(StateError('the realtime socket closed'));
    }
    if (!_out.isClosed) _out.close();
  }

  /// How readily she answers once the owner stops (2026-11-10, Manish:
  /// "voice to text is very delayed and don't give the answer quickly").
  /// The server mints sessions with semantic_vad eagerness "low", which
  /// waits up to ~8 s for a speaker who might carry on — the dead air after
  /// every question. "medium" still lets the model judge whether the
  /// sentence is finished (no cut-offs on a short think-pause) but answers
  /// a finished one at once, with at most ~4 s of waiting. Interruption
  /// stays off: only the Interrupt button stops her.
  static String turnEagerness = 'medium';

  /// Her speaking pace (OpenAI's 0.25–1.5; 1.0 is her natural pace). Sent
  /// with the update so she always talks at a normal speed (2026-11-10,
  /// Manish: "it is talking fast, make it normal as it was").
  static double speakingSpeed = 1.0;

  void _tuneTurns() {
    final eagerness = turnEagerness;
    if (eagerness.isEmpty) return;
    _event({
      'type': 'session.update',
      'session': {
        'type': 'realtime',
        'audio': {
          'input': {
            'turn_detection': {
              'type': 'semantic_vad',
              'eagerness': eagerness,
              'create_response': true,
              'interrupt_response': false,
            },
          },
          'output': {'speed': speakingSpeed},
        },
      },
    });
    AppLog.add('live', 'realtime turns: semantic, eagerness $eagerness, speed $speakingSpeed');
  }

  void _event(Map<String, Object?> e) {
    if (_closed) return;
    try {
      _send(jsonEncode(e));
    } catch (err) {
      AppLog.add('live', 'realtime send failed: ${err.runtimeType}');
      _finish();
    }
  }

  /// The Interrupt button: the reply being made stops, and its done event
  /// (status cancelled) is not taken for the end of the next turn.
  @override
  void cancelReply() {
    if (!_responding) return;
    _cutOff = true;
    _cancelledId = _replyId;
    _event({'type': 'response.cancel'});
  }

  /// Is this event part of the reply she was told to stop making?
  bool _ofCancelled(Map<String, dynamic> e) {
    final cancelled = _cancelledId;
    return cancelled != null && e['response_id'] == cancelled;
  }

  /// THE CANCELLED REPLY IS OVER, AND THE ENGINE IS TOLD (2026-12-08, the
  /// client: "after reopening, its output breaks"). Its done event is not
  /// the end of a turn, so it was swallowed whole; the engine, which drops
  /// her audio from the moment of an interruption until it hears the
  /// cancelled reply has ended, never heard that, and dropped ALL of her
  /// next reply: silence, then the classic voice answered instead.
  void _cancelConfirmed() {
    _cutOff = false;
    _responding = false;
    _emit(const LiveInContent(replyCancelled: true));
  }

  /// A SIGN OF LIFE, PLEASE: clearing the (empty) microphone buffer changes
  /// nothing and is always answered (input_audio_buffer.cleared). Sent only
  /// while the microphone is closed ([LiveVoice.verify]).
  @override
  void probe() => _event({'type': 'input_audio_buffer.clear'});

  /// The reply item whose audio is being played.
  String? _audioItemId;

  /// She was cut off [audioEndMs] into her spoken reply: the model keeps
  /// only what was heard (OpenAI: conversation.item.truncate), instead of
  /// carrying on as if the owner heard all of it.
  @override
  void truncateHeard(int audioEndMs) {
    final id = _audioItemId;
    if (id == null || audioEndMs < 0) return;
    _event({
      'type': 'conversation.item.truncate',
      'item_id': id,
      'content_index': 0,
      'audio_end_ms': audioEndMs,
    });
  }

  @override
  void sendAudio(Uint8List pcm16) => _event({
        'type': 'input_audio_buffer.append',
        'audio': base64Encode(resample16to24(pcm16))
      });

  @override
  void sendText(String text) {
    _event({
      'type': 'conversation.item.create',
      'item': {
        'type': 'message',
        'role': 'user',
        'content': [
          {'type': 'input_text', 'text': text}
        ],
      },
    });
    // Keep every realtime turn spoken. In particular, the opening greeting
    // must produce audio even when the client is also showing its transcript.
    _event({
      'type': 'response.create',
      'response': {
        'output_modalities': ['audio']
      },
    });
  }

  /// Speak a fixed one-off line without treating it as conversational input.
  /// Response-level instructions override session prompts just for this
  /// greeting, so session copy cannot replace it with an unsolicited welcome.
  void speakFixedLine(String line) {
    final words = line.trim();
    if (words.isEmpty) return;
    _event({
      'type': 'response.create',
      'response': {
        'conversation': 'none',
        'input': [
          {
            'type': 'message',
            'role': 'user',
            'content': [
              {'type': 'input_text', 'text': words}
            ],
          }
        ],
        'instructions':
            'Speak only these exact words: "$words". Do not add a greeting, '
            'acknowledgment, invitation, or any other words. Use your configured voice.',
        'tools': [],
        'tool_choice': 'none',
        'output_modalities': ['audio'],
        'max_output_tokens': 32,
      },
    });
  }

  @override
  void sendToolResponses(List<FunctionResponse> responses) {
    for (final r in responses) {
      _event({
        'type': 'conversation.item.create',
        'item': {
          'type': 'function_call_output',
          'call_id': r.id ?? '',
          'output': jsonEncode(r.response)
        },
      });
    }
    _event({'type': 'response.create'});
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _sub?.cancel();
    // Not awaited: with no listener yet, a controller's close() never settles.
    if (!_out.isClosed) unawaited(_out.close());
    try {
      await _close();
    } catch (_) {}
  }

  /// OpenAI's usage of one reply as the six counts the server meters by;
  /// null when there is none. Text and audio are priced apart, cached
  /// input apart again.
  static Map<String, int>? usageOf(Object? usage) {
    if (usage is! Map) return null;
    int n(Object? v) => v is num && v > 0 ? v.toInt() : 0;
    final input = usage['input_token_details'];
    final output = usage['output_token_details'];
    final cached = input is Map ? input['cached_tokens_details'] : null;
    final out = <String, int>{
      // Without the breakdown everything is counted as text.
      'textIn': input is Map ? n(input['text_tokens']) : n(usage['input_tokens']),
      'audioIn': input is Map ? n(input['audio_tokens']) : 0,
      'cachedTextIn': cached is Map
          ? n(cached['text_tokens'])
          : (input is Map ? n(input['cached_tokens']) : 0),
      'cachedAudioIn': cached is Map ? n(cached['audio_tokens']) : 0,
      'textOut': output is Map ? n(output['text_tokens']) : n(usage['output_tokens']),
      'audioOut': output is Map ? n(output['audio_tokens']) : 0,
    }..removeWhere((_, v) => v == 0);
    return out.isEmpty ? null : out;
  }

  /// Latin and the Indian scripts are always plausible here; Arabic, CJK,
  /// Cyrillic and the rest only show up when the transcriber guessed wrong.
  /// LINES THE TRANSCRIBER INVENTS (2026-12-20): from silence or her own
  /// echo it sometimes writes text nobody said; Hariraj's record showed
  /// "You are ChatGPT, a large language model trained by OpenAI." as his
  /// words. Such a line is not kept as the user's.
  static final _madeUp = RegExp(
      r"you are chatgpt|large language model trained by|trained by openai|"
      r"thanks? (you )?for watching|please subscribe|like and subscribe|"
      r"subtitles? by|transcribed by|amara\.org",
      caseSensitive: false);
  static bool madeUp(String text) => _madeUp.hasMatch(text);

  static bool plausible(String text) {
    final letters =
        text.replaceAll(RegExp(r'[\s\d\p{P}\p{S}]', unicode: true), '');
    if (letters.isEmpty) return true;
    final ok = RegExp(r'[A-Za-zÀ-ɏऀ-෿]').allMatches(letters).length;
    return ok / letters.length >= 0.5;
  }

  static bool _transcriptConfidenceOkay(dynamic raw) {
    if (raw is! List || raw.isEmpty) return true;
    final values = <double>[];
    for (final item in raw) {
      if (item is Map && item['logprob'] is num) {
        values.add((item['logprob'] as num).toDouble());
      }
    }
    if (values.isEmpty) return true;
    final mean = values.reduce((a, b) => a + b) / values.length;
    return mean >= -1.2;
  }

  bool _transcriptLengthFitsAudio(String text) {
    final duration = _lastSpeechDuration;
    _lastSpeechDuration = null;
    if (duration == null || duration <= Duration.zero) return true;
    final words = RegExp(r"[\p{L}\p{N}]+(?:['’][\p{L}]+)?", unicode: true)
        .allMatches(text)
        .length;
    // A brief syllable should not become a full sentence through ASR
    // hallucination. This is deliberately permissive for natural speech.
    final maxWords = (duration.inMilliseconds / 1000 * 6 + 1).floor().clamp(3, 60);
    return words <= maxWords;
  }

  /// 16 kHz → 24 kHz, 16-bit mono: two input samples become three, the
  /// middle one halfway between. Good enough for speech, free of hiss.
  static Uint8List resample16to24(Uint8List pcm) {
    final n = pcm.length ~/ 2;
    if (n == 0) return Uint8List(0);
    final src = pcm.buffer.asByteData(pcm.offsetInBytes, n * 2);
    final outN = (n * 3) ~/ 2;
    final out = ByteData(outN * 2);
    for (var i = 0; i < outN; i++) {
      final pos = i * 2 / 3; // input index this output sample sits on
      final a = pos.floor();
      final b = a + 1 < n ? a + 1 : a;
      final t = pos - a;
      final sa = src.getInt16(a * 2, Endian.little);
      final sb = src.getInt16(b * 2, Endian.little);
      out.setInt16(i * 2, (sa + (sb - sa) * t).round().clamp(-32768, 32767),
          Endian.little);
    }
    return out.buffer.asUint8List();
  }
}

