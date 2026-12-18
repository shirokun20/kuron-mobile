// Repair-browser Back: an explicit user dismiss (`cancelled: true`) must
// return quietly without the `failedToOpenBrowser` toast. Real failures
// (`success != true` without cancellation) keep the toast.
import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/presentation/reader/reader_screen.dart';

void main() {
  test('cancelled Back dismisses quietly', () {
    expect(
      ReaderScreen.isRepairBrowserBackCancel(const {
        'success': false,
        'cancelled': true,
      }),
      isTrue,
    );
  });

  test('plain failure without cancellation keeps the toast', () {
    expect(
      ReaderScreen.isRepairBrowserBackCancel(const {
        'success': false,
        'cancelled': false,
      }),
      isFalse,
    );
  });

  test('platform failure without a payload keeps the toast', () {
    expect(ReaderScreen.isRepairBrowserBackCancel(null), isFalse);
  });

  test('success is never a cancel', () {
    expect(
      ReaderScreen.isRepairBrowserBackCancel(const {'success': true}),
      isFalse,
    );
  });
}
