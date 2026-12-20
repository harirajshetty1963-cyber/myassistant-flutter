import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../services/audio/pcm_player.dart';

/// One piece of a conversation's recording, ready to upload.
class TapePiece {
  const TapePiece({
    required this.tapeId,
    required this.piece,
    required this.offsetMs,
    required this.startedAt,
    required this.pcm,
    required this.events,
    this.conversationId,
  });

  final String tapeId;
  final int piece;
  final int offsetMs;
  final DateTime startedAt;

  /// 16-bit little-endian stereo at [SessionTape.rate]: the microphone on
  /// the left, her voice on the right.
  final Uint8List pcm;
  final List<Map<String, Object?>> events;
  final String? conversationId;
}

/// A growing 16-bit channel whose index 0 is frame [base] of the tape.
class _Track {
  Int16List _d = Int16List(0);
  int base = 0;
  int length = 0;

  void _ensure(int n) {
    if (n <= _d.length) return;
    final next = Int16List(math.max(n, _d.length * 2 + SessionTape.rate));
    next.setRange(0, length, _d);
    _d = next;
  }

  int _clamp(int v) => v > 32767 ? 32767 : (v < -32768 ? -32768 : v);

  /// Writes (or with [mix], adds) [s] from tape frame [at]. Frames before
  /// [base] are already sent and are skipped.
  void put(int at, Int16List s, {bool mix = false}) {
    var from = 0;
    if (at < base) {
      from = base - at;
      if (from >= s.length) return;
    }
    final start = at + from - base;
    final end = start + s.length - from;
    _ensure(end);
    if (end > length) {
      _d.fillRange(length, end, 0);
      length = end;
    }
    for (var i = from; i < s.length; i++) {
      final j = start + i - from;
      _d[j] = mix ? _clamp(_d[j] + s[i]) : s[i];
    }
  }

  /// Silence from tape frame [at] to the end.
  void clearFrom(int at) {
    final i = math.max(0, at - base);
    if (i < length) _d.fillRange(i, length, 0);
  }

  int sample(int frame) {
    final i = frame - base;
    return i >= 0 && i < length ? _d[i] : 0;
  }

  /// Forgets everything before tape frame [upTo].
  void dropBefore(int upTo) {
    final n = upTo - base;
    if (n <= 0) return;
    if (n >= length) {
      length = 0;
    } else {
      _d.setRange(0, length - n, _d, n);
      length -= n;
    }
    base = upTo;
  }
}

/// THE WHOLE CONVERSATION, ON ONE TIMELINE (2026-12-20).
///
/// The per-turn recordings kept the user's words until she answered, then
/// her reply, one after the other; what the microphone heard while she
/// spoke was never kept, and that is exactly where a reply gets cut off.
/// The owner could not hear what stopped her.
///
/// This keeps every microphone frame (left) and her voice as it is heard
/// (right) on the player's clock, and hands them over in pieces of about
/// [pieceMs], each with the events in it (a reply begins, a cut-off and
/// its cause), so the admin panel can play the moment back. The server
/// places each piece at its offset (live/sessionAudio.js).
class SessionTape {
  SessionTape({
    required this.id,
    required int startUs,
    required this.send,
    DateTime? startedAt,
    this.pieceMs = 30000,
    this.maxMs = 60 * 60 * 1000,
  })  : _t0 = startUs,
        startedAt = startedAt ?? DateTime.now();

  static const rate = 16000;

  final String id;
  final DateTime startedAt;
  final int pieceMs;

  /// The tape stops growing here; the conversation itself carries on.
  final int maxMs;

  /// Uploads one piece; false when it did not arrive (kept for a retry).
  final Future<bool> Function(TapePiece) send;

  /// The server's conversation id, once known (the panel shows its words).
  String? conversationId;

  final int _t0;
  final _left = _Track();
  final _right = _Track();
  int _micCursor = 0;
  int _herEnd = 0;
  int _piece = 0;
  final _events = <Map<String, Object?>>[];
  final _unsent = <TapePiece>[];
  Timer? _timer;
  bool _closed = false;
  bool _sending = false;

  /// 16-bit little-endian bytes as samples, whatever their alignment.
  static Int16List _samples(Uint8List b) {
    final d = ByteData.sublistView(b);
    final out = Int16List(b.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = d.getInt16(i * 2, Endian.little);
    }
    return out;
  }

  int _frameAt(int us) => ((us - _t0) * rate / 1000000).round();
  int get _maxFrames => maxMs * rate ~/ 1000;

  /// Uploads a piece every [pieceMs] until [close].
  void startTimer() {
    _timer ??= Timer.periodic(Duration(milliseconds: pieceMs), (_) => unawaited(flush()));
  }

  /// One microphone frame (16 kHz mono) that ended at [endUs].
  void mic(Uint8List pcm16, int endUs) {
    if (_closed || pcm16.length < 2) return;
    final s = _samples(pcm16);
    var at = _frameAt(endUs) - s.length;
    // Frames arrive with a little jitter: within 50 ms of where the last
    // one ended, it follows on, so the left channel has no clicks or gaps.
    if ((at - _micCursor).abs() < rate ~/ 20) at = _micCursor;
    if (at < 0) at = 0;
    if (at + s.length > _maxFrames) return;
    _left.put(at, s);
    _micCursor = at + s.length;
  }

  /// Her audio as scheduled on the player: heard from [heardUs].
  void her(Uint8List pcm16, int fromRate, int heardUs) {
    if (_closed || pcm16.length < 2) return;
    final pcm = fromRate == rate ? pcm16 : PcmPlayer.resample(pcm16, fromRate, rate);
    final s = _samples(pcm);
    final at = math.max(0, _frameAt(heardUs));
    if (at + s.length > _maxFrames) return;
    _right.put(at, s, mix: true);
    _herEnd = math.max(_herEnd, at + s.length);
  }

  /// The player stopped at [atUs]: what was queued after it was never heard.
  void herStopped(int atUs) {
    if (_closed) return;
    final at = _frameAt(atUs);
    if (at >= _herEnd) return;
    _right.clearFrom(at);
    _herEnd = math.max(_right.base, at);
  }

  /// Something worth finding on the timeline. Kinds: start, end, reply,
  /// heard, cut, ignored, interrupt, dropped, server.
  void event(String kind, int atUs, [String? detail]) {
    if (_closed) return;
    _events.add({
      'atMs': math.max(0, (atUs - _t0) ~/ 1000),
      'kind': kind,
      if (detail != null && detail.isNotEmpty) 'detail': detail,
    });
  }

  /// Sends what is ready: up to where the microphone has reached (her
  /// audio further ahead waits for the next piece), or everything when
  /// [last].
  Future<void> flush({bool last = false}) async {
    final end = last ? math.max(_micCursor, _herEnd) : _micCursor;
    final from = _left.base;
    if (end > from) {
      final n = end - from;
      final out = ByteData(n * 4);
      for (var i = 0; i < n; i++) {
        out.setInt16(i * 4, _left.sample(from + i), Endian.little);
        out.setInt16(i * 4 + 2, _right.sample(from + i), Endian.little);
      }
      final endMs = end * 1000 ~/ rate;
      final mine = last
          ? List.of(_events)
          : _events.where((e) => (e['atMs'] as int) < endMs).toList();
      _events.removeWhere(mine.contains);
      _unsent.add(TapePiece(
        tapeId: id,
        piece: _piece++,
        offsetMs: from * 1000 ~/ rate,
        startedAt: startedAt,
        pcm: out.buffer.asUint8List(),
        events: mine,
        conversationId: conversationId,
      ));
      _left.dropBefore(end);
      _right.dropBefore(end);
      // At most about two minutes wait for a retry; older pieces give way.
      while (_unsent.length > 4) {
        _unsent.removeAt(0);
      }
    } else if (last && _events.isNotEmpty) {
      _unsent.add(TapePiece(
        tapeId: id,
        piece: _piece++,
        offsetMs: from * 1000 ~/ rate,
        startedAt: startedAt,
        pcm: Uint8List(0),
        events: List.of(_events),
        conversationId: conversationId,
      ));
      _events.clear();
    }
    await _drain();
  }

  Future<void> _drain() async {
    if (_sending) return;
    _sending = true;
    try {
      while (_unsent.isNotEmpty) {
        final p = _unsent.first;
        var ok = false;
        try {
          ok = await send(p);
        } catch (_) {}
        if (!ok) break;
        _unsent.remove(p);
      }
    } finally {
      _sending = false;
    }
  }

  /// The conversation is over: the rest goes up and nothing more is kept.
  Future<void> close(int atUs) async {
    if (_closed) return;
    _timer?.cancel();
    _timer = null;
    event('end', atUs);
    await flush(last: true);
    _closed = true;
  }
}
