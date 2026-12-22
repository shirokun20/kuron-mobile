import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/domain/entities/ai_translation.dart';
import 'package:nhasixapp/presentation/cubits/ai_settings/ai_settings_cubit.dart';

import 'fakes.dart';

/// Provider repo whose first getProviders can be held open, returning
/// [gatedResult]; later calls return [immediateResult] at once.
class _GatedProviderRepository extends FakeAiProviderRepository {
  _GatedProviderRepository({
    required this.gatedResult,
    this.immediateResult = const [],
  });

  final List<AiProviderConfig> gatedResult;
  final List<AiProviderConfig> immediateResult;
  bool _gated = false;
  final Completer<void> gate = Completer<void>();

  void release() {
    if (!gate.isCompleted) gate.complete();
  }

  @override
  Future<List<AiProviderConfig>> getProviders() async {
    if (!_gated) {
      _gated = true;
      await gate.future;
      return gatedResult;
    }
    return immediateResult;
  }
}

AiSettingsCubit _cubit(FakeAiProviderRepository repo) => AiSettingsCubit(
  providerRepository: repo,
  preferencesRepository: FakeAiPreferencesRepository(),
  providerFactory: FakeAiProviderFactory(),
  cacheRepository: FakeCacheRepository(),
  modelCatalog: FakeAiModelCatalogRepository(),
  logger: Logger(level: Level.off),
);

AiProviderConfig _provider(String id) => AiProviderConfig(
  id: id,
  displayName: id,
  type: AiProviderType.gemini,
  model: 'm',
  apiKey: 'k',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('closing mid-load completes without emit-after-close', () async {
    final repo = _GatedProviderRepository(gatedResult: [_provider('p1')]);
    final cubit = _cubit(repo);

    await Future<void>.delayed(Duration.zero);
    await cubit.close();
    repo.release();

    // The in-flight load must settle silently after close.
    await pumpEventQueue();
    expect(cubit.state, isNot(isA<AiSettingsLoaded>()));
  });

  test('stale overlapping load cannot overwrite the newer load', () async {
    final repo = _GatedProviderRepository(
      gatedResult: [_provider('stale')],
      immediateResult: [_provider('fresh')],
    );
    final cubit = _cubit(repo);
    addTearDown(cubit.close);

    await Future<void>.delayed(Duration.zero);
    // Second load starts while the first is gated; it must win.
    final second = cubit.loadProviders();
    await Future<void>.delayed(Duration.zero);
    repo.release();
    await second;
    await pumpEventQueue();

    final loaded = cubit.state as AiSettingsLoaded;
    expect(loaded.providers.map((p) => p.id), contains('fresh'));
    expect(
      loaded.providers.map((p) => p.id),
      isNot(contains('stale')),
      reason: 'the older gated snapshot must be discarded by generation',
    );
  });
}
