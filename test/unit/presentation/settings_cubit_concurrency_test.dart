import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nhasixapp/core/services/preferences_service.dart';
import 'package:nhasixapp/domain/entities/settings/network_settings.dart';
import 'package:nhasixapp/domain/entities/user_preferences.dart';
import 'package:nhasixapp/domain/repositories/settings_repository.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';

/// PreferencesService whose next save can be held open, simulating a slow
/// SharedPreferences write while a second update is issued concurrently.
class _GatedPreferencesService extends PreferencesService {
  // ignore: use_super_parameters -- super positional is the private `_prefs`.
  _GatedPreferencesService(SharedPreferences prefs, {Logger? logger})
    : super(prefs, logger: logger);

  bool gateNextSave = false;
  bool throwNextSave = false;
  final List<Completer<void>> _gates = [];

  void releaseGates() {
    for (final gate in _gates) {
      if (!gate.isCompleted) gate.complete();
    }
    _gates.clear();
  }

  @override
  Future<void> saveUserPreferences(UserPreferences preferences) async {
    if (throwNextSave) {
      throwNextSave = false;
      throw StateError('simulated write failure');
    }
    if (gateNextSave) {
      gateNextSave = false;
      final gate = Completer<void>();
      _gates.add(gate);
      await gate.future;
    }
    await super.saveUserPreferences(preferences);
  }
}

/// PreferencesService whose scoped clear always fails.
class _ThrowingClearService extends PreferencesService {
  // ignore: use_super_parameters -- super positional is the private `_prefs`.
  _ThrowingClearService(SharedPreferences prefs, {Logger? logger})
    : super(prefs, logger: logger);

  @override
  Future<void> clear() async => throw StateError('clear failed');
}

/// PreferencesService whose first [getUserPreferences] captures a snapshot,
/// then suspends — simulating a slow startup load that returns stale data.
class _GatedLoadPreferencesService extends PreferencesService {
  // ignore: use_super_parameters -- super positional is the private `_prefs`.
  _GatedLoadPreferencesService(SharedPreferences prefs, {Logger? logger})
    : super(prefs, logger: logger);

  bool gateNextLoad = false;
  Completer<void>? _loadGate;

  void releaseLoadGate() {
    final gate = _loadGate;
    if (gate != null && !gate.isCompleted) gate.complete();
    _loadGate = null;
  }

  @override
  Future<UserPreferences> getUserPreferences() async {
    if (!gateNextLoad) return super.getUserPreferences();
    gateNextLoad = false;
    final captured = await super.getUserPreferences();
    final gate = Completer<void>();
    _loadGate = gate;
    await gate.future;
    return captured;
  }
}

/// Minimal [SettingsRepository] fake: only the network-settings methods the
/// relay flow uses are implemented; everything else throws via noSuchMethod.
class _FakeSettingsRepository implements SettingsRepository {
  NetworkSettings stored = const NetworkSettings(
    connectionTimeout: 30,
    readTimeout: 30,
    maxRetries: 3,
    useProxy: false,
  );

  bool gateNextUpdate = false;
  bool throwOnUpdate = false;
  final List<Completer<void>> _gates = [];

  void releaseGates() {
    for (final gate in _gates) {
      if (!gate.isCompleted) gate.complete();
    }
    _gates.clear();
  }

  @override
  Future<NetworkSettings> getNetworkSettings() async => stored;

  @override
  Future<void> updateNetworkSettings(NetworkSettings settings) async {
    if (throwOnUpdate) throw StateError('relay write rejected');
    if (gateNextUpdate) {
      gateNextUpdate = false;
      final gate = Completer<void>();
      _gates.add(gate);
      await gate.future;
    }
    stored = settings;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final quietLogger = Logger(level: Level.off);

  Future<SettingsCubit> freshCubit(
    PreferencesService service, {
    SettingsRepository? repository,
  }) async {
    final cubit = SettingsCubit(
      preferencesService: service,
      logger: quietLogger,
      settingsRepository: repository,
    );
    await cubit.stream.firstWhere((state) => state is SettingsLoaded);
    return cubit;
  }

  test('concurrent preference updates both survive', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = _GatedPreferencesService(prefs, logger: quietLogger);
    final cubit = await freshCubit(service);
    addTearDown(cubit.close);

    final initial = cubit.state as SettingsLoaded;
    expect(initial.preferences.blurThumbnails, isTrue);
    expect(initial.preferences.showTitles, isTrue);

    service.gateNextSave = true;
    final pendingBlur = cubit.updateBlurThumbnails(false);
    // Let the gated save start and suspend, then issue a concurrent update.
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final pendingTitles = cubit.updateShowTitles(false);

    service.releaseGates();
    await Future.wait([pendingBlur, pendingTitles]);

    final settled = cubit.state as SettingsLoaded;
    expect(
      settled.preferences.blurThumbnails,
      isFalse,
      reason: 'first update must apply',
    );
    expect(
      settled.preferences.showTitles,
      isFalse,
      reason: 'concurrent update must survive the first emit',
    );

    // Persisted preferences must converge with the emitted state too.
    final persisted = await service.getUserPreferences();
    expect(persisted.blurThumbnails, isFalse);
    expect(persisted.showTitles, isFalse);
  });

  test('concurrent relay updates merge enabled + template', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = _GatedPreferencesService(prefs, logger: quietLogger);
    final repository = _FakeSettingsRepository();
    final cubit = await freshCubit(service, repository: repository);
    addTearDown(cubit.close);

    repository.gateNextUpdate = true;
    final pendingEnabled = cubit.updateIwaraRelay(enabled: true);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final pendingTemplate = cubit.updateIwaraRelay(
      template: 'https://relay.example/view?url={url}',
    );

    repository.releaseGates();
    await Future.wait([pendingEnabled, pendingTemplate]);

    final settled = cubit.state as SettingsLoaded;
    expect(
      settled.networkSettings?.iwaraProxyEnabled,
      isTrue,
      reason: 'first relay update must not be lost',
    );
    expect(
      settled.networkSettings?.iwaraProxyUrlTemplate,
      'https://relay.example/view?url={url}',
      reason: 'second relay update must merge onto the first',
    );
    expect(repository.stored.iwaraProxyEnabled, isTrue);
    expect(
      repository.stored.iwaraProxyUrlTemplate,
      'https://relay.example/view?url={url}',
    );
  });

  test('closing mid-save completes without emitting after close', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = _GatedPreferencesService(prefs, logger: quietLogger);
    final cubit = await freshCubit(service);

    final emissions = <SettingsState>[];
    final sub = cubit.stream.listen(emissions.add);
    addTearDown(sub.cancel);

    service.gateNextSave = true;
    final pending = cubit.updateBlurThumbnails(false);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    await cubit.close();
    service.releaseGates();

    // Must complete normally: no StateError from emitting after close.
    await pending;
    await Future<void>.delayed(Duration.zero);

    expect(emissions, isEmpty, reason: 'nothing may emit after close');
  });

  test(
    'failed save keeps loaded state with a recoverable field error',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service = _GatedPreferencesService(prefs, logger: quietLogger);
      final cubit = await freshCubit(service);
      addTearDown(cubit.close);

      service.throwNextSave = true;
      await cubit.updateBlurThumbnails(false);

      // The whole Settings body must not be replaced by a text-only error:
      // the last good preferences stay loaded and the failure rides along
      // as a transient, field-level error.
      final failed = cubit.state;
      expect(failed, isA<SettingsLoaded>());
      final failedLoaded = failed as SettingsLoaded;
      expect(failedLoaded.transientError, isNotNull);
      expect(failedLoaded.preferences.blurThumbnails, isTrue);

      // The next valid queued mutation must not be silently skipped: it
      // applies onto the preserved loaded state and clears the error.
      await cubit.updateShowTitles(false);

      final recovered = cubit.state;
      expect(recovered, isA<SettingsLoaded>());
      final recoveredLoaded = recovered as SettingsLoaded;
      expect(recoveredLoaded.preferences.showTitles, isFalse);
      expect(recoveredLoaded.preferences.blurThumbnails, isTrue);
      expect(recoveredLoaded.transientError, isNull);

      final persisted = await service.getUserPreferences();
      expect(persisted.showTitles, isFalse);
    },
  );

  test('reload waits for the in-flight mutation queue', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = _GatedPreferencesService(prefs, logger: quietLogger);
    final cubit = await freshCubit(service);
    addTearDown(cubit.close);

    service.gateNextSave = true;
    final pendingBlur = cubit.updateBlurThumbnails(false);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    var reloadCompleted = false;
    final pendingReload = cubit.reloadSettings().then(
      (_) => reloadCompleted = true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      reloadCompleted,
      isFalse,
      reason: 'reload must serialize behind the gated mutation',
    );

    service.releaseGates();
    await Future.wait([pendingBlur, pendingReload]);
    expect(reloadCompleted, isTrue);
    expect((cubit.state as SettingsLoaded).preferences.blurThumbnails, isFalse);
  });

  test('import waits for the in-flight mutation queue', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = _GatedPreferencesService(prefs, logger: quietLogger);
    final cubit = await freshCubit(service);
    addTearDown(cubit.close);

    service.gateNextSave = true;
    final pendingBlur = cubit.updateBlurThumbnails(false);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    var importCompleted = false;
    final pendingImport = cubit
        .importSettings('{}')
        .then((_) => importCompleted = true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      importCompleted,
      isFalse,
      reason: 'import must serialize behind the gated mutation',
    );

    service.releaseGates();
    await Future.wait([pendingBlur, pendingImport]);
    expect(importCompleted, isTrue);
  });

  test('resetToDefaults also clears relay preferences', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = _GatedPreferencesService(prefs, logger: quietLogger);
    final repository = _FakeSettingsRepository()
      ..stored = const NetworkSettings(
        connectionTimeout: 45,
        readTimeout: 30,
        maxRetries: 3,
        useProxy: false,
        iwaraProxyEnabled: true,
        iwaraProxyUrlTemplate: 'https://relay.example/view?url={url}',
      );
    final cubit = await freshCubit(service, repository: repository);
    addTearDown(cubit.close);

    expect(await cubit.resetToDefaults(), isTrue);

    expect(repository.stored.iwaraProxyEnabled, isFalse);
    expect(repository.stored.iwaraProxyUrlTemplate, isNull);
    // Unrelated network fields survive the relay reset.
    expect(repository.stored.connectionTimeout, 45);

    final loaded = cubit.state as SettingsLoaded;
    expect(loaded.networkSettings?.iwaraProxyEnabled, isFalse);
    expect(loaded.networkSettings?.iwaraProxyUrlTemplate, isNull);
  });

  test(
    'resetToDefaults returns false when the relay write is rejected',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service = _GatedPreferencesService(prefs, logger: quietLogger);
      final repository = _FakeSettingsRepository()..throwOnUpdate = true;
      final cubit = await freshCubit(service, repository: repository);
      addTearDown(cubit.close);

      // The relay write is part of the reset: its rejection must fail the
      // whole reset instead of silently reporting success.
      expect(await cubit.resetToDefaults(), isFalse);
    },
  );

  test('resetToDefaults returns false when the reset fails', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = _ThrowingClearService(prefs, logger: quietLogger);
    final cubit = await freshCubit(service);
    addTearDown(cubit.close);

    // Callers must gate DownloadBloc-defaults dispatch on this bool:
    // a caught failure must report false, never "success".
    expect(await cubit.resetToDefaults(), isFalse);
  });

  test('delayed startup snapshot never overwrites a queued reload', () async {
    SharedPreferences.setMockInitialValues({'blur_thumbnails': true});
    final prefs = await SharedPreferences.getInstance();
    final service = _GatedLoadPreferencesService(prefs, logger: quietLogger);
    service.gateNextLoad = true;

    // Constructor kicks off the (gated) initial load.
    final cubit = SettingsCubit(
      preferencesService: service,
      logger: quietLogger,
    );
    addTearDown(cubit.close);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    // External write lands while startup load is suspended; it holds a
    // stale snapshot (blur=true) captured before this write.
    await prefs.setBool('blur_thumbnails', false);

    var reloadCompleted = false;
    final pendingReload = cubit.reloadSettings().then(
      (_) => reloadCompleted = true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      reloadCompleted,
      isFalse,
      reason: 'reload must queue behind the startup load',
    );

    service.releaseLoadGate();
    await pendingReload;
    expect(reloadCompleted, isTrue);
    expect(
      (cubit.state as SettingsLoaded).preferences.blurThumbnails,
      isFalse,
      reason: 'queued reload must win over the stale startup snapshot',
    );
  });
}
