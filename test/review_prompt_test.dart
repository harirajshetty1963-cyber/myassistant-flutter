// Play's rating sheet: only after real use, only on a Play install, never
// after something failed, and rarely.
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/services/app_feedback.dart';
import 'package:myassistant/services/review_prompt.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late bool play;
  late int asked;
  late ReviewPrompt prompt;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppFeedback.lastErrorAt = null;
    now = DateTime(2027, 1, 1, 10);
    play = true;
    asked = 0;
    prompt = ReviewPrompt(
        clock: () => now, fromPlay: () async => play, ask: () async => asked++, pause: Duration.zero);
  });

  /// [each] things completed on every one of [days] days.
  Future<void> use(int days, {int each = 2}) async {
    for (var d = 0; d < days; d++) {
      for (var i = 0; i < each; i++) {
        await prompt.completed();
      }
      now = now.add(const Duration(days: 1));
    }
  }

  test('not in the first week, however busy', () async {
    await use(7, each: 20);
    expect(asked, 0);
    await prompt.completed();
    expect(asked, 1);
  });

  test('not for someone who has hardly used it', () async {
    await prompt.completed();
    now = now.add(const Duration(days: 60));
    await use(3, each: 5);
    expect(asked, 0, reason: 'four different days');
  });

  test('never for a copy that did not come from Play', () async {
    play = false;
    await use(30);
    expect(asked, 0);
  });

  test('not within a day of a failure', () async {
    await use(7, each: 1);
    AppFeedback.lastErrorAt = now.subtract(const Duration(hours: 2));
    for (var i = 0; i < 5; i++) {
      await prompt.completed();
    }
    expect(asked, 0);
    now = now.add(const Duration(days: 1));
    await prompt.completed();
    expect(asked, 1);
  });

  test('at most once in 120 days, and three times in all', () async {
    await use(100);
    expect(asked, 1);
    await use(700);
    expect(asked, 3);
  });

  test('a failure is known by its words, when no tone was given', () {
    AppFeedback.show('Saved.');
    expect(AppFeedback.lastErrorAt, isNull);
    AppFeedback.show('Unable to save. Check your internet connection.');
    expect(AppFeedback.lastErrorAt, isNotNull);
  });
}
