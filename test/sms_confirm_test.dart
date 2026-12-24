// SEC-H5 (2026-12-17): the assistant never texts without the owner's tap.
// A send_sms action only puts the confirmation card up, with the real
// number and the full text; short codes and premium numbers are refused.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/features/assistant/state/assistant_engine.dart';

import 'helpers/fake_brain.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('short codes, premium-rate numbers and non-numbers are refused', () {
    expect(AssistantEngine.smsRefusal('+91 98765 43210'), isNull);
    expect(AssistantEngine.smsRefusal('09876543210'), isNull);
    expect(AssistantEngine.smsRefusal('56767'), isNotNull);
    expect(AssistantEngine.smsRefusal('1900-123-4567'), isNotNull);
    expect(AssistantEngine.smsRefusal('+91 1900 1234 56'), isNotNull);
    expect(AssistantEngine.smsRefusal('ravi'), isNotNull);
  });

  test('send_sms waits on the card; nothing is sent before the tap', () async {
    final sent = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('hari/sms'), (c) async {
      sent.add(c.arguments);
      return true;
    });
    final engine = AssistantEngine.instance;
    engine.debugUse(brain: FakeBrain());
    engine.debugHandleEvent({'type': 'send_sms', 'to': '+91 98765 43210', 'name': 'Ravi', 'message': 'Hello'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final card = engine.pendingConfirmation!;
    expect(card.action, 'send_sms');
    expect(card.question, contains('+91 98765 43210'));
    expect(card.question, contains('Hello'));
    expect(sent, isEmpty);
    await engine.confirm(false);
    expect(engine.pendingConfirmation, isNull);
    expect(sent, isEmpty);
  });

  // 2026-12-24: "yes, send it" took the card away without sending anything.
  test('words keep the card on screen; a spoken no drops it; neither sends', () async {
    final sent = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('hari/sms'), (c) async {
      sent.add(c.arguments);
      return true;
    });
    final engine = AssistantEngine.instance;
    engine.debugUse(brain: FakeBrain());
    engine.debugHandleEvent({'type': 'send_sms', 'to': '+91 98765 43210', 'name': 'Ravi', 'message': 'Hello'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    engine.debugRetireConfirmation('Yes, send it');
    expect(engine.pendingConfirmation?.action, 'send_sms');
    engine.debugRetireConfirmation('No, cancel that');
    expect(engine.pendingConfirmation, isNull);
    await engine.confirm(true);
    expect(sent, isEmpty, reason: 'a dropped text can never be sent later');
  });
}
