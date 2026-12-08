import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart'
    show ContentSource, ContentSourceRegistry;
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/core/services/preferences_service.dart';
import 'package:nhasixapp/domain/entities/user_preferences.dart';
import 'package:nhasixapp/domain/repositories/app_lock_repository.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';
import 'package:nhasixapp/presentation/cubits/watch_hub/watch_hub_cubit.dart';

class _MockPreferencesService extends Mock implements PreferencesService {}

class _MockAppLockRepository extends Mock implements AppLockRepository {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockContentSource extends Mock implements ContentSource {}

String _pinHash(String pin) => sha256.convert(utf8.encode(pin)).toString();

void main() {
  late _MockPreferencesService prefs;
  late _MockAppLockRepository lockRepo;
  late _MockRemoteConfigService remote;
  late SourceVideoProfileResolver resolver;
  late ContentSourceRegistry registry;
  late WatchHubCubit cubit;

  _MockContentSource source(String id) {
    final s = _MockContentSource();
    when(() => s.id).thenReturn(id);
    return s;
  }

  setUp(() {
    prefs = _MockPreferencesService();
    lockRepo = _MockAppLockRepository();
    remote = _MockRemoteConfigService();
    when(() => remote.getConfig(any())).thenReturn(null);
    when(() => remote.getRawConfig(any())).thenReturn(null);
    when(() => remote.manifest).thenReturn(null);
    when(() => prefs.getUserPreferences())
        .thenAnswer((_) async => const UserPreferences());
    when(() => lockRepo.getPinHash()).thenAnswer((_) async => null);

    resolver = SourceVideoProfileResolver(remoteConfigService: remote);
    registry = ContentSourceRegistry();

    cubit = WatchHubCubit(
      preferencesService: prefs,
      appLockRepository: lockRepo,
      profileResolver: resolver,
      registry: registry,
      logger: Logger(level: Level.off),
      biometricAuth: () async => true,
    );
  });

  tearDown(() => cubit.close());

  group('WatchHubCubit initial state', () {
    test('starts with adult accessible when showNsfwContent defaults true', () {
      expect(cubit.state.activeRole, isNull);
      expect(cubit.state.showNsfwContent, isTrue);
      expect(cubit.state.watchAdultSessionGranted, isTrue);
      expect(cubit.state.isAdultUnlocked, isTrue);

      expect(cubit.canAccessSource('samehadaku'), isTrue);
      expect(cubit.canAccessSource('nhentai'), isTrue);
      expect(cubit.canAccessSource('hanime'), isTrue);
      expect(cubit.canAccessSource('erodrama'), isTrue);
      expect(cubit.canAccessSource('airugutv'), isTrue);
    });
  });

  group('init and cold-start guard', () {
    test('loads the persisted NSFW preference', () async {
      when(
        () => prefs.getUserPreferences(),
      ).thenAnswer((_) async => const UserPreferences(showNsfwContent: false));
      await cubit.init();
      expect(cubit.state.showNsfwContent, isFalse);
      expect(cubit.state.watchAdultSessionGranted, isFalse);
      expect(cubit.canAccessSource('hanime'), isFalse);
    });

    test(
      'switches away from a gated saved source to first SFW watch when NSFW is disabled',
      () async {
        when(
          () => prefs.getUserPreferences(),
        ).thenAnswer((_) async => const UserPreferences(showNsfwContent: false));
        registry.register(source('hanime'));
        registry.register(source('samehadaku'));
        expect(registry.currentSourceId, 'hanime');

        await cubit.init(savedSourceId: 'hanime');

        expect(registry.currentSourceId, 'samehadaku');
        expect(cubit.state.activeRole, WatchRole.anime);
      },
    );

    test('falls back to reading when no SFW watch source exists and NSFW is disabled', () async {
      when(
        () => prefs.getUserPreferences(),
      ).thenAnswer((_) async => const UserPreferences(showNsfwContent: false));
      registry.register(source('hanime'));

      await cubit.init(savedSourceId: 'hanime');

      expect(registry.currentSourceId, 'hanime');
      expect(cubit.state.activeRole, isNull);
    });

    test('uses a reading fallback source when one is registered and NSFW is disabled', () async {
      when(
        () => prefs.getUserPreferences(),
      ).thenAnswer((_) async => const UserPreferences(showNsfwContent: false));
      registry.register(source('hanime'));
      registry.register(source('nhentai'));

      await cubit.init(savedSourceId: 'hanime');

      expect(registry.currentSourceId, 'nhentai');
      expect(cubit.state.activeRole, isNull);
    });

    test('leaves an SFW saved source untouched', () async {
      registry.register(source('samehadaku'));

      await cubit.init(savedSourceId: 'samehadaku');

      expect(registry.currentSourceId, 'samehadaku');
      expect(cubit.state.activeRole, isNull);
    });
  });

  group('unlockAdultWithPin', () {
    test(
      'success grants the session without touching app-lock state',
      () async {
        when(() => lockRepo.getPinHash())
            .thenAnswer((_) async => _pinHash('1234'));

        final ok = await cubit.unlockAdultWithPin('1234');

        expect(ok, isTrue);
        expect(cubit.state.isAdultUnlocked, isTrue);
        expect(cubit.canAccessSource('hanime'), isTrue);
        verifyNever(() => lockRepo.saveSessionExpiry(any()));
      },
    );
  });

  group('NSFW gating and roles (PIN-free)', () {
    test('disabling showNsfwContent blocks adult and mixedAdult sources', () async {
      when(
        () => prefs.getUserPreferences(),
      ).thenAnswer((_) async => const UserPreferences(showNsfwContent: false));

      await cubit.refreshNsfwPreference();

      expect(cubit.state.isAdultUnlocked, isFalse);
      expect(cubit.canAccessSource('hanime'), isFalse);
      expect(cubit.canAccessSource('erodrama'), isFalse);
      expect(cubit.canAccessSource('samehadaku'), isTrue);
    });

    test('refreshNsfwPreference restores adult access when re-enabled', () async {
      when(
        () => prefs.getUserPreferences(),
      ).thenAnswer((_) async => const UserPreferences(showNsfwContent: false));
      await cubit.refreshNsfwPreference();
      expect(cubit.canAccessSource('hanime'), isFalse);

      when(
        () => prefs.getUserPreferences(),
      ).thenAnswer((_) async => const UserPreferences(showNsfwContent: true));
      await cubit.refreshNsfwPreference();

      expect(cubit.state.showNsfwContent, isTrue);
      expect(cubit.state.isAdultUnlocked, isTrue);
      expect(cubit.canAccessSource('hanime'), isTrue);
    });

    test('entering a single role releases Combined Home mode', () {
      var released = 0;
      final releasing = WatchHubCubit(
        preferencesService: prefs,
        appLockRepository: lockRepo,
        profileResolver: resolver,
        registry: registry,
        logger: Logger(level: Level.off),
        onEnterSingleRole: () => released++,
      );
      addTearDown(releasing.close);

      releasing.setActiveRole(WatchRole.anime);
      expect(releasing.state.activeRole, WatchRole.anime);
      expect(released, 1);

      releasing.setActiveRole(null);
      expect(releasing.state.activeRole, isNull);
      expect(released, 1);
    });
  });
}
