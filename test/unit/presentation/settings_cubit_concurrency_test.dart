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

  test('valid mutation recovers cleanly after SettingsError', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = _GatedPreferencesService(prefs, logger: quietLogger);
    final cubit = await freshCubit(service);
    addTearDown(cubit.close);

    service.throwNextSave = true;
    await cubit.updateBlurThumbnails(false);
    expect(cubit.state, isA<SettingsError>());

    // The next valid queued mutation must not be silently skipped: the
    // cubit recovers from the error state and applies it.
    await cubit.updateShowTitles(false);

    final recovered = cubit.state;
    expect(recovered, isA<SettingsLoaded>());
    expect((recovered as SettingsLoaded).preferences.showTitles, isFalse);
    expect(recovered.preferences.blurThumbnails, isTrue);

    final persisted = await service.getUserPreferences();
    expect(persisted.showTitles, isFalse);
  });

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
