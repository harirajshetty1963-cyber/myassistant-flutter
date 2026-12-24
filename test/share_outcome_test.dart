// What a share says afterwards: nothing lost goes unmentioned.
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/services/share_intake_service.dart';

void main() {
  String? said({int saved = 0, int failed = 0, int skipped = 0, int tooLarge = 0, String? refusal, String? notice}) =>
      ShareIntakeService.outcome(
              saved: saved, failed: failed, skipped: skipped, tooLarge: tooLarge, refusal: refusal, notice: notice)
          ?.$1;

  test('all saved', () {
    expect(said(saved: 1), 'File received. Reading it now…');
    expect(said(saved: 4), 'Files received. Reading 4 files now…');
    expect(said(saved: 1, notice: 'Saved. It cannot be read.'), 'Saved. It cannot be read.');
  });

  test('some lost: both are said', () {
    expect(said(saved: 3, failed: 2),
        '3 files received. 2 files were not saved. Check your internet connection and share them again.');
    expect(said(saved: 1, tooLarge: 1), '1 file received. 1 file was not saved. The maximum is 20 MB each.');
    expect(said(saved: 2, skipped: 1, refusal: 'The file is empty.'),
        '2 files received. 1 file was not saved. The file is empty.');
    expect(said(saved: 1, failed: 1, tooLarge: 1),
        '1 file received. 2 files were not saved. Please share them again to see why.');
  });

  test('none saved', () {
    expect(said(tooLarge: 1), 'The file is too large to save (maximum 20 MB).');
    expect(said(failed: 1, tooLarge: 1), 'Unable to save. Check your internet connection.');
    expect(said(skipped: 1, refusal: 'The file is empty.'), 'The file is empty.');
    expect(said(skipped: 2), contains('Unable to read this file type'));
    expect(said(), isNull);
  });
}
