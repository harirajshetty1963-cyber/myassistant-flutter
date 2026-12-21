// The brain hands a turn to the offline helper when the AI cannot answer
// (credits or wallet exhausted, no internet), and only then.
import 'dart:convert';
import 'dart:io';

import 'package:firebase_ai/firebase_ai.dart' show GenerateContentResponse;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myassistant/ai/brain.dart';
import 'package:myassistant/ai/cloud.dart';
import 'package:myassistant/ai/listen.dart';
import 'package:myassistant/ai/model_port.dart';
import 'package:myassistant/ai/offline_helper.dart';
import 'package:myassistant/ai/server_model_port.dart';
import 'package:myassistant/ai/tool_server.dart';

class _FailingModel implements ModelPort {
  _FailingModel(this.error);
  final Object error;
  @override
  Stream<GenerateContentResponse> stream(ModelRequest request) => Stream.error(error);
  @override
  Future<GenerateContentResponse> generate(ModelRequest request) => Future.error(error);
  @override
  Future<void> warmUp() async {}
}

AssistantBrain _brain(Object error) {
  final server = ToolServer(
    client: MockClient((req) async => http.Response(
        jsonEncode({'ok': true, 'sessionId': 's1', 'turnId': 't1', 'system': 'Be brief.', 'tools': []}), 200,
        headers: {'content-type': 'application/json'})),
    baseUrl: () => 'https://example.test',
    headers: () => const {},
    onStatus: (_) {},
  );
  return AssistantBrain(
      server: server, configs: AiConfigStore(fetch: () async => {}), cloud: CloudEngine(_FailingModel(error)));
}

void main() {
  final asked = <(String, OfflineReason)>[];
  setUp(() {
    asked.clear();
    AssistantBrain.offlineAnswer = (w, r) async {
      asked.add((w, r));
      return 'Opening Swiggy.';
    };
  });
  tearDown(() => AssistantBrain.offlineAnswer = null);

  test('the reason for each failure', () {
    expect(AssistantBrain.offlineReasonFor(ServerModelException(429, 'insufficient_quota')), OfflineReason.unavailable);
    expect(AssistantBrain.offlineReasonFor(ServerModelException(402, 'wallet')), OfflineReason.unavailable);
    expect(AssistantBrain.offlineReasonFor(ServerModelException(502, 'bad gateway')), OfflineReason.unavailable);
    // The server's own limits are not the wallet: never "recharge" (2026-12-21).
    expect(AssistantBrain.offlineReasonFor(ServerModelException(402,
        '{"error":"The daily usage limit has been reached. Please try again tomorrow.","code":"budget_exceeded"}')),
        OfflineReason.unavailable);
    expect(AssistantBrain.offlineReasonFor(ServerModelException(402, 'The daily usage limit has been reached. Please try again tomorrow.')),
        OfflineReason.unavailable);
    expect(AssistantBrain.offlineReasonFor(ServerModelException(402, "HD voice is part of the paid plans. The phone's voice is used instead.")),
        OfflineReason.unavailable);
    expect(AssistantBrain.offlineReasonFor(ServerModelException(402,
        'You have used your credits for today. Add credits in Wallet, or continue tomorrow.')), OfflineReason.unavailable);
    expect(AssistantBrain.offlineReasonFor(const SocketException('no route')), OfflineReason.offline);
    expect(AssistantBrain.offlineReasonFor(ServerModelException(400, 'bad request')), isNull);
    expect(AssistantBrain.offlineReasonFor(ServerModelException(0, 'could not be processed')), OfflineReason.unknown);
    expect(AssistantBrain.offlineReasonFor(StateError('bug')), isNull);
    // The server's own words for a stream error (tested on a phone, 2026-12-15).
    expect(statusOf({'message': 'x', 'status': 429}), 429);
    expect(statusOf({'message': 'x'}), 0);
    expect(statusOf('x'), 0);
  });

  test('credits exhausted: the phone answers, no error is shown', () async {
    CloudTranscriber.restUntil = null;
    final events = await _brain(ServerModelException(429, 'insufficient_quota')).turn(text: 'open swiggy').toList();
    expect(asked, [('open swiggy', OfflineReason.unavailable)]);
    expect(CloudTranscriber.resting, isTrue, reason: 'the phone hears the next words itself');
    expect(events.whereType<BrainFinalText>().single.text, 'Opening Swiggy.');
    expect(events.whereType<BrainError>(), isEmpty);
  });

  test("the user's wallet empty (402): the phone answers with that reason", () async {
    final events = await _brain(ServerModelException(402, 'credits')).turn(text: 'open swiggy').toList();
    expect(asked.single.$2, OfflineReason.unavailable, reason: 'never the recharge line');
    expect(events.whereType<BrainFinalText>(), isNotEmpty);
  });

  test('no internet: the phone answers with the offline reason', () async {
    final events = await _brain(const SocketException('offline')).turn(text: 'open swiggy').toList();
    expect(asked.single.$2, OfflineReason.offline);
    expect(events.whereType<BrainFinalText>(), isNotEmpty);
  });

  test('another failure keeps its plain error', () async {
    final events = await _brain(ServerModelException(400, 'bad request')).turn(text: 'open swiggy').toList();
    expect(asked, isEmpty);
    expect(events.whereType<BrainError>(), isNotEmpty);
  });

  test('unclear failure and nothing the phone can do: the plain error', () async {
    AssistantBrain.offlineAnswer = (w, r) async => null;
    final events = await _brain(ServerModelException(0, 'x')).turn(text: 'write a poem').toList();
    expect(events.whereType<BrainError>(), isNotEmpty);
    expect(events.whereType<BrainFinalText>(), isEmpty);
  });

  test('no helper installed: the plain error', () async {
    AssistantBrain.offlineAnswer = null;
    final events = await _brain(ServerModelException(429, 'quota')).turn(text: 'open swiggy').toList();
    expect(events.whereType<BrainError>().single.code, 'quota');
  });
}
