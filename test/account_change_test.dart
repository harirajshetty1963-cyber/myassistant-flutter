// ANOTHER ACCOUNT ON THE SAME PHONE (2026-12-24): nothing of the person who
// signed out is shown to, or decided for, the next one.
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/ai/live_voice.dart' show LiveTurnAudio;
import 'package:myassistant/features/assistant/state/assistant_engine.dart';
import 'package:myassistant/features/assistant/state/assistant_state.dart';
import 'package:myassistant/services/contacts_consent.dart';
import 'package:myassistant/services/privacy_prefs_service.dart';
import 'package:myassistant/services/sign_out_cleanup.dart';
import 'package:myassistant/services/turn_audio_uploader.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_brain.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final privacy = PrivacyPrefsService.instance;
  setUp(privacy.resetForTest);
  tearDown(() => PrivacyPrefsService.transport = apiTransport);

  test('consent is asked again of the next account', () async {
    SharedPreferences.setMockInitialValues({
      ContactsConsent.prefsKey: true,
      PrivacyPrefsService.prefsKey: true,
      'call_analysis_enabled_v1': true,
      'jyotish.today.v1': '{}',
      'app_theme_kept': true,
    });
    PrivacyPrefsService.transport = (m, p, [b]) async => {'helpImprove': true, 'effective': true};
    await privacy.load();
    expect(privacy.isOn, isTrue);
    await SignOutCleanup.run();
    expect(privacy.isOn, isFalse);
    expect(privacy.loaded, isFalse);
    expect(await ContactsConsent.decision(), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), {'app_theme_kept'}, reason: 'the phone keeps only what is its own');
  });

  test('an answer that arrives after its account left is dropped', () async {
    SharedPreferences.setMockInitialValues({});
    PrivacyPrefsService.transport = (m, p, [b]) async {
      privacy.reset(); // they signed out while the request was under way
      return {'helpImprove': true, 'effective': true};
    };
    await privacy.load();
    expect(privacy.isOn, isFalse);
  });

  test('voice audio leaves the phone only for someone who agreed', () async {
    SharedPreferences.setMockInitialValues({});
    var asked = 0;
    Map<String, dynamic>? answer;
    PrivacyPrefsService.transport = (m, p, [b]) async {
      asked++;
      return answer;
    };
    expect(await TurnAudioUploader.allowed(), isFalse, reason: 'unknown is a no');
    expect(await TurnAudioUploader.allowed(), isFalse);
    expect(asked, 1, reason: 'the server is not asked for every piece');
    privacy.reset();
    answer = {'helpImprove': false, 'effective': false};
    expect(await TurnAudioUploader.allowed(), isFalse);
    privacy.reset();
    answer = {'helpImprove': true, 'effective': true};
    expect(await TurnAudioUploader.allowed(), isTrue);
    await TurnAudioUploader.send(LiveTurnAudio(turnId: 't', startedAt: DateTime(2026), user: const [], agent: const []));
  });

  test('the conversation, cards and waiting text are cleared', () async {
    final engine = AssistantEngine.instance;
    engine.debugUse(brain: FakeBrain());
    engine.presentedText = 'A private draft';
    engine.transcript.add(TranscriptEntry(TranscriptRole.user, 'private'));
    engine.debugHandleEvent({'type': 'send_sms', 'to': '+91 98765 43210', 'name': 'Ravi', 'message': 'Hello'});
    engine.debugForgetPerson();
    expect(engine.presentedText, isNull);
    expect(engine.transcript, isEmpty);
    expect(engine.pendingConfirmation, isNull);
  });
}
