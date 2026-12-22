import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/services/preferences_service.dart';
import 'package:nhasixapp/domain/entities/user_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages -- test-only failing store below.
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// Store whose writes always report failure (platform returning false).
class _FailingStore extends InMemorySharedPreferencesStore {
  // ignore: use_super_parameters -- named super constructor form.
  _FailingStore(Map<String, Object> data) : super.withData(data);

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final quiet = Logger(level: Level.off);

  tearDown(() async {
    // Restore the default mock store for other tests in this isolate.
    SharedPreferences.setMockInitialValues({});
    await SharedPreferences.getInstance();
  });

  test('scoped clear removes owned keys, preserves unrelated keys', () async {
    SharedPreferences.setMockInitialValues({
      'theme': 'light',
      'blur_thumbnails': false,
      'kuron_fx_mode': 'satire',
      'custom_storage_root': '/tmp/dl',
      // Unrelated app state that Reset All must never wipe.
      'app_lock_pin_hash': 'abc',
      'auth_token': 'secret',
      'download_queue': '[1,2]',
      'favorites': '[]',
      'onboarding_done': true,
      'glossary_entries': '[]',
    });
    final prefs = await SharedPreferences.getInstance();
    final service = PreferencesService(prefs, logger: quiet);

    await service.clear();

    // Owned settings keys gone -> defaults apply.
    expect(prefs.getString('theme'), isNull);
    expect(prefs.getBool('blur_thumbnails'), isNull);
    expect(prefs.getString('kuron_fx_mode'), isNull);
    expect(prefs.getString('custom_storage_root'), isNull);

    // Unrelated keys survive the reset.
    expect(prefs.getString('app_lock_pin_hash'), 'abc');
    expect(prefs.getString('auth_token'), 'secret');
    expect(prefs.getString('download_queue'), '[1,2]');
    expect(prefs.getString('favorites'), '[]');
    expect(prefs.getBool('onboarding_done'), isTrue);
    expect(prefs.getString('glossary_entries'), '[]');
  });

  test('save surfaces failure when a platform write returns false', () async {
    SharedPreferencesStorePlatform.instance = _FailingStore({});
    final prefs = await SharedPreferences.getInstance();
    final service = PreferencesService(prefs, logger: quiet);

    await expectLater(
      service.saveUserPreferences(const UserPreferences()),
      throwsA(anything),
      reason: 'a false bool from Future.wait must not be swallowed',
    );
  });
}
