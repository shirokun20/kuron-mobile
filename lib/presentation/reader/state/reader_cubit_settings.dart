part of 'reader_cubit.dart';

extension ReaderSettings on ReaderCubit {
  /// Refreshes overlay auto-hide and brightness from the user preferences.
  ///
  /// Resolution order for the delay: `UserPreferences.readerAutoHideDelay`
  /// first, then the remote-config duration (the same value
  /// `AppDurations.readerAutoHideDelay` exposes), then the 3s fallback.
  /// Brightness is re-applied from `UserPreferences.readerBrightness`.
  /// Never throws: any failure keeps the current in-memory values.
  Future<void> _refreshReaderDisplayPrefs() async {
    try {
      final prefs = await userDataRepository?.getUserPreferences();
      if (prefs != null) {
        final seconds = prefs.readerAutoHideDelay;
        if (seconds > 0) _autoHideDelay = Duration(seconds: seconds);
        _autoHideUiEnabled = prefs.readerAutoHideUI;
        final brightness = prefs.readerBrightness;
        if (brightness > 0) _readerBrightness = brightness.clamp(0.2, 1.0);
        return;
      }
    } catch (_) {
      // Fall through to remote-config/default below.
    }
    try {
      final seconds =
          remoteConfigService.appConfig?.durations?.readerAutoHideDelaySeconds;
      if (seconds != null && seconds > 0) {
        _autoHideDelay = Duration(seconds: seconds);
      }
    } catch (_) {
      // Keep current value (3s default).
    }
  }

  /// Updates the reader brightness dimmer (1.0 = full brightness).
  ///
  /// Emits immediately so the overlay applies live. When [persist] is true
  /// (default), persists to `UserPreferences` so the next reader session
  /// restores it, guarding against out-of-order concurrent writes.
  Future<void> setReaderBrightness(double value, {bool persist = true}) async {
    final clamped = value.clamp(0.2, 1.0);
    _readerBrightness = clamped;
    if (!isClosed) _emit(state.copyWithBrightness(clamped));
    if (!persist) return;
    try {
      final repo = userDataRepository;
      if (repo == null) return;
      final prefs = await repo.getUserPreferences();
      // Drop stale write if a newer slider/programmatic update superseded it.
      if (isClosed || _readerBrightness != clamped) return;
      await repo.saveUserPreferences(prefs.copyWith(readerBrightness: clamped));
      _logger.i('Successfully saved reader brightness: $clamped');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save reader brightness: $e',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  void toggleUI() {
    if (!isClosed) {
      final newShowUI = !(state.showUI ?? true);
      _emit(state.copyWithUI(showUI: newShowUI));

      readerSettingsEntityRepository.saveShowUI(newShowUI).catchError((
        e,
        stackTrace,
      ) {
        _logger.e(
          'Failed to save show UI setting: $e',
          error: e,
          stackTrace: stackTrace,
        );
        // Settings will still apply for current session
      });

      // Start auto-hide timer
      if (newShowUI) {
        _startAutoHideTimer();
      } else {
        _stopAutoHideTimer();
      }
    }
  }

  void showUI() {
    if (!isClosed) {
      _emit(state.copyWithUI(showUI: true));
    }
    _startAutoHideTimer();
  }

  void hideUI() {
    if (!isClosed) {
      _emit(state.copyWithUI(showUI: false));
    }
    _stopAutoHideTimer();
  }

  // Auto-switch to continuous scroll on tall-image detection
  void onImageLoaded(int pageNumber, Size imageSize) {
    // Only check first few images to avoid performance overhead
    if (pageNumber > 3 || _hasDetectedWebtoon) return;

    final isWebtoon = WebtoonDetector.isWebtoon(imageSize);
    final aspectRatio = WebtoonDetector.getAspectRatio(imageSize);

    if (isWebtoon) {
      _hasDetectedWebtoon = true;
      final currentMode = state.readingMode ?? ReadingMode.singlePage;

      if (currentMode != ReadingMode.continuousScroll) {
        _logger.i(
          '🎨 Webtoon/Manhwa detected on page $pageNumber! '
          'AR=${aspectRatio?.toStringAsFixed(2)} (${imageSize.width.toInt()}x${imageSize.height.toInt()}px) '
          '→ Auto-switching from ${currentMode.name} to continuousScroll',
        );

        if (!isClosed) {
          _emit(state.copyWithMode(readingMode: ReadingMode.continuousScroll));
        }

        // Don't persist — session-only auto-switch preserves user preference
      }
    } else {
      // _logger.d('📖 Normal image detected on page $pageNumber: '
      //     'AR=${aspectRatio?.toStringAsFixed(2)} (${imageSize.width.toInt()}x${imageSize.height.toInt()}px)');
    }
  }

  Future<void> changeReadingMode(
    ReadingMode mode, {
    bool persistPreference = true,
    bool resetWebtoonDetection = true,
  }) async {
    if (!isClosed) {
      _emit(state.copyWithMode(readingMode: mode));
    }

    if (resetWebtoonDetection) {
      _hasDetectedWebtoon = false;
    }

    if (!persistPreference) {
      return;
    }

    try {
      await readerSettingsEntityRepository.saveReadingMode(mode);
      _logger.i('Successfully saved reading mode: ${mode.name}');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save reading mode: $e',
        error: e,
        stackTrace: stackTrace,
      );
      // Settings will still apply for current session
    }
  }

  Future<void> toggleEnableZoom() async {
    final newEnableZoom = !(state.enableZoom ?? true);
    if (!isClosed) {
      _emit(state.copyWithUI(enableZoom: newEnableZoom));
    }
    try {
      final current = await getReaderSettingsUseCase();
      await saveReaderSettingsUseCase(
        current.copyWith(enableZoom: newEnableZoom),
      );
      _logger.i('Successfully saved enable zoom: $newEnableZoom');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save enable zoom: $e',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> setTapDirection(TapDirection direction) async {
    if (!isClosed) {
      _emit(state.copyWithMode(tapDirection: direction));
    }
    try {
      await readerSettingsEntityRepository.saveTapDirection(direction);
      _logger.i('Successfully saved tap direction: ${direction.name}');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save tap direction: $e',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> toggleKeepScreenOn() async {
    final newKeepScreenOn = !(state.keepScreenOn ?? false);

    try {
      if (newKeepScreenOn) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }

      if (!isClosed) {
        _emit(state.copyWithUI(keepScreenOn: newKeepScreenOn));
      }

      try {
        await readerSettingsEntityRepository.saveKeepScreenOn(newKeepScreenOn);
        _logger.i('Successfully saved keep screen on: $newKeepScreenOn');
      } catch (e, stackTrace) {
        _logger.e(
          'Failed to save keep screen on setting: $e',
          error: e,
          stackTrace: stackTrace,
        );
        // Settings will still apply for current session
      }
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to toggle wakelock: $e',
        error: e,
        stackTrace: stackTrace,
      );
      // Don't update state if wakelock operation failed
    }
  }

  Future<void> clearReaderPosition(String contentId) async {
    try {
      await readerRepository.deleteReaderPosition(contentId);
      _logger.i('🗑️ Cleared reader position for content: $contentId');
    } catch (e) {
      _logger.e('Failed to clear reader position: $e');
    }
  }

  Future<void> clearAllReaderPositions() async {
    try {
      await clearAllReaderPositionsUseCase();
      _logger.i('🗑️ Cleared all reader positions');
    } catch (e) {
      _logger.e('Failed to clear all reader positions: $e');
    }
  }

  Future<void> clearImageCache(String contentId) async {
    try {
      await LocalImagePreloader.clearContentCache(contentId);
      _logger.i('🖼️ Cleared image cache for content: $contentId');

      // Note: extended_image disk entries are untouched here (content-scoped
      // clear only); a full clear lives in LocalImagePreloader
      // behind Settings.
      _logger.i(
        'ℹ️ To clear network image cache, clear app data or restart app',
      );
    } catch (e) {
      _logger.e('Failed to clear image cache: $e');
    }
  }

  Future<void> resetReaderSettings() async {
    try {
      await readerSettingsEntityRepository.resetToDefaults();
      _logger.i('Successfully reset reader settings to defaults');

      _readerBrightness = 1.0;
      if (!isClosed) {
        _emit(
          state
              .copyWithUI(showUI: true, keepScreenOn: false)
              .copyWithMode(readingMode: ReadingMode.singlePage)
              .copyWithBrightness(1.0),
        );
      }
      // Best-effort: restore persisted brightness default (never throws).
      await setReaderBrightness(1.0);

      // Disable wakelock
      try {
        await WakelockPlus.disable();
      } catch (e, stackTrace) {
        _logger.e(
          'Failed to disable wakelock during reset: $e',
          error: e,
          stackTrace: stackTrace,
        );
      }
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to reset reader settings: $e',
        error: e,
        stackTrace: stackTrace,
      );

      // Still apply default settings to current state even if persistence failed
      if (!isClosed) {
        _readerBrightness = 1.0;
        _emit(
          state
              .copyWithUI(showUI: true, keepScreenOn: false)
              .copyWithMode(readingMode: ReadingMode.singlePage)
              .copyWithBrightness(1.0),
        );
      }

      // Try to disable wakelock anyway
      try {
        await WakelockPlus.disable();
      } catch (wakelockError) {
        _logger.e(
          'Failed to disable wakelock after reset error: $wakelockError',
        );
      }

      // Re-throw to let UI handle the error
      rethrow;
    }
  }
}
