import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/services/native_backup_service.dart';
import 'package:nhasixapp/data/datasources/local/database_helper.dart';
import 'package:nhasixapp/data/repositories/settings_repository_impl.dart';
import 'package:nhasixapp/domain/entities/settings/network_settings.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockNativeBackupService extends Mock implements NativeBackupService {}

class _MockDatabaseHelper extends Mock implements DatabaseHelper {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late SettingsRepositoryImpl repo;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    repo = SettingsRepositoryImpl(
      sharedPreferences: prefs,
      nativeBackupService: _MockNativeBackupService(),
      databaseHelper: _MockDatabaseHelper(),
    );
  });

  test('network settings default with relay disabled', () async {
    const settings = NetworkSettings(
      connectionTimeout: 30,
      readTimeout: 30,
      maxRetries: 3,
      useProxy: false,
    );
    expect(settings.iwaraProxyEnabled, isFalse);
    expect(settings.iwaraProxyUrlTemplate, isNull);

    final loaded = await repo.getNetworkSettings();
    expect(loaded.iwaraProxyEnabled, isFalse);
    expect(loaded.iwaraProxyUrlTemplate, isNull);
  });

  test('relay toggle and template round-trip through prefs', () async {
    await repo.updateNetworkSettings(
      const NetworkSettings(
        connectionTimeout: 30,
        readTimeout: 30,
        maxRetries: 3,
        useProxy: false,
        iwaraProxyEnabled: true,
        iwaraProxyUrlTemplate: 'https://ss.ixq.pp.ua/view?url={url}',
      ),
    );

    final loaded = await repo.getNetworkSettings();
    expect(loaded.iwaraProxyEnabled, isTrue);
    expect(loaded.iwaraProxyUrlTemplate, 'https://ss.ixq.pp.ua/view?url={url}');
    // Existing fields survive alongside the new keys.
    expect(loaded.connectionTimeout, 30);
    expect(loaded.useProxy, isFalse);
  });

  test('legacy payload without relay keys loads disabled', () async {
    await repo.updateNetworkSettings(
      const NetworkSettings(
        connectionTimeout: 10,
        readTimeout: 20,
        maxRetries: 5,
        useProxy: true,
        userAgent: 'test-agent',
      ),
    );

    final loaded = await repo.getNetworkSettings();
    expect(loaded.iwaraProxyEnabled, isFalse);
    expect(loaded.iwaraProxyUrlTemplate, isNull);
    expect(loaded.connectionTimeout, 10);
    expect(loaded.userAgent, 'test-agent');
  });
}
