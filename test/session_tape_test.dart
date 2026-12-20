import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/ai/openai_live.dart';
import 'package:myassistant/ai/session_tape.dart';
import 'package:myassistant/services/audio/barge_in.dart';

/// [ms] of 16 kHz mono at a constant [v].
Uint8List tone(int ms, int v) {
  final n = 16 * ms;
  final b = ByteData(n * 2);
  for (var i = 0; i < n; i++) {
    b.setInt16(i * 2, v, Endian.little);
  }
  return b.buffer.asUint8List();
}

int left(Uint8List pcm, int frame) => ByteData.sublistView(pcm).getInt16(frame * 4, Endian.little);
int right(Uint8List pcm, int frame) => ByteData.sublistView(pcm).getInt16(frame * 4 + 2, Endian.little);

void main() {
  test('mic left, her voice right, on one timeline, sent in pieces', () async {
    final sent = <TapePiece>[];
    final tape = SessionTape(id: 't', startUs: 0, send: (p) async {
      sent.add(p);
      return true;
    });
    // One second of microphone in 40 ms frames.
    for (var i = 1; i <= 25; i++) {
      tape.mic(tone(40, 100), i * 40000);
    }
    // Her voice heard from 0.5 s for 0.2 s.
    tape.her(tone(200, 900), 16000, 500000);
    tape.event('cut', 600000, 'voice: test');
    await tape.flush();
    expect(sent, hasLength(1));
    final p = sent.single;
    expect(p.offsetMs, 0);
    expect(p.pcm.length, 16000 * 4);
    expect(left(p.pcm, 100), 100);
    expect(right(p.pcm, 100), 0);
    expect(right(p.pcm, 8000 + 10), 900);
    expect(right(p.pcm, 8000 + 3300), 0);
    expect(p.events.single['kind'], 'cut');
    expect(p.events.single['atMs'], 600);

    // The next piece starts where the first ended.
    for (var i = 26; i <= 50; i++) {
      tape.mic(tone(40, 200), i * 40000);
    }
    await tape.close(2000000);
    expect(sent, hasLength(2));
    expect(sent[1].offsetMs, 1000);
    expect(left(sent[1].pcm, 0), 200);
    expect(sent[1].events.single['kind'], 'end');
  });

  test('what was queued after a stop is never heard, so it is not kept', () async {
    final sent = <TapePiece>[];
    final tape = SessionTape(id: 't', startUs: 0, send: (p) async {
      sent.add(p);
      return true;
    });
    for (var i = 1; i <= 25; i++) {
      tape.mic(tone(40, 1), i * 40000);
    }
    tape.her(tone(800, 900), 16000, 100000); // 0.1 s .. 0.9 s
    tape.herStopped(300000);
    await tape.flush();
    final p = sent.single;
    expect(right(p.pcm, 1600 + 10), 900);
    expect(right(p.pcm, 4800 + 10), 0);
    expect(right(p.pcm, 12000), 0);
  });

  test('a piece that failed to upload is sent again with the next', () async {
    var fail = true;
    final got = <int>[];
    final tape = SessionTape(id: 't', startUs: 0, send: (p) async {
      if (fail) return false;
      got.add(p.piece);
      return true;
    });
    tape.mic(tone(40, 1), 40000);
    await tape.flush();
    expect(got, isEmpty);
    fail = false;
    tape.mic(tone(40, 1), 80000);
    await tape.flush();
    expect(got, [0, 1]);
  });

  test('her voice from another rate is resampled to the tape', () async {
    final sent = <TapePiece>[];
    final tape = SessionTape(id: 't', startUs: 0, send: (p) async {
      sent.add(p);
      return true;
    });
    final her = ByteData(24000 * 2); // 1 s at 24 kHz
    for (var i = 0; i < 24000; i++) {
      her.setInt16(i * 2, 500, Endian.little);
    }
    tape.her(her.buffer.asUint8List(), 24000, 0);
    await tape.close(1000000);
    final pcm = sent.single.pcm;
    expect(pcm.length, closeTo(16000 * 4, 8));
    expect(right(pcm, 8000), 500);
  });

  test('the transcriber\'s invented lines are recognised', () {
    expect(OpenAiLiveSession.madeUp('You are ChatGPT, a large language model trained by OpenAI.'), isTrue);
    expect(OpenAiLiveSession.madeUp('Thank you for watching!'), isTrue);
    expect(OpenAiLiveSession.madeUp('Book the cheapest flight to Jaipur'), isFalse);
  });

  test('a confirmed barge-in can say what it measured', () {
    final d = BargeInDetector(warmupMs: 40, holdMs: 80);
    expect(d.describeLast(), 'no measurement');
    // Learn a little of her echo, then a loud voice over her.
    for (var i = 0; i < 4; i++) {
      d.feed(mic: 0.02, echo: 0.2, floor: 0.01, speechBar: 0.05, ms: 40);
    }
    var hit = false;
    for (var i = 0; i < 4 && !hit; i++) {
      hit = d.feed(mic: 0.6, echo: 0.2, floor: 0.01, speechBar: 0.05, ms: 40);
    }
    expect(hit, isTrue);
    expect(d.describeLast(), contains('mic 0.600 over bar'));
  });
}
