import 'dart:async';

import 'package:flutter/services.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/services/notification_service.dart';

import '../base/base_cubit.dart';
import 'ai_model_state.dart';

/// Manages the runtime ONNX model lifecycle for the "Model AI" settings
/// screen: status polling, download start/cancel, explicit delete.
///
/// No auto-download, no silent failures: every state comes from the native
/// `OnnxModelManager` via a thin method channel, with the pin
class AiModelCubit extends BaseCubit<AiModelState> {
  AiModelCubit({
    required super.logger,
    this._assetBundle,
    NotificationService? notificationService,
  }) : _notif =
           notificationService ??
           (getIt.isRegistered<NotificationService>()
               ? getIt<NotificationService>()
               : null),
       super(initialState: const AiModelState());

  // Distinct from the download-group id (777778) and PDF queue id (777777).
  static const int _aiModelNotificationId = 777771;

  /// Injected in tests (flutter_test does not bundle assets); production
  /// uses [rootBundle] which serves the app-bundled `assets/model.pin.json`.
  final AssetBundle? _assetBundle;

  final NotificationService? _notif;
  bool _wasDownloading = false;

  Timer? _poll;

  /// Manual refresh/download ops and poll ticks use SEPARATE generations:
  /// a 1s poll tick must never invalidate an in-flight start/delete/load,
  /// and a slow poll read must not pile up overlapping ticks.
  int _opGeneration = 0;
  int _pollGeneration = 0;
  bool _pollInFlight = false;

  /// Manual ops (refresh/start/delete/cancel) currently in flight. Poll
  /// ticks are suppressed entirely while any is running, and finishing
  /// an op bumps [_opGeneration] so a poll sharing its generation can
  /// never overwrite the op's result (success or failure).
  int _manualOpCount = 0;

  bool _isActiveOp(int generation) => !isClosed && generation == _opGeneration;
  bool _isActivePoll(int generation) =>
      !isClosed && generation == _pollGeneration;

  /// Ends a manual op: releases poll suppression and bumps the op
  /// generation (only if still current) so polls sharing it can never
  /// overwrite this op's outcome.
  void _endManualOp(int generation) {
    _manualOpCount--;
    if (generation == _opGeneration) _opGeneration++;
  }

  void _emitGuarded(AiModelState next) {
    if (isClosed) return;
    emit(next);
  }

  Future<void> refresh({
    bool silent = false,
    bool fromPoll = false,
    int? expectedOpGeneration,
  }) async {
    final int generation;
    final bool Function() isActive;
    if (fromPoll) {
      if (_pollInFlight || _manualOpCount > 0) return;
      _pollInFlight = true;
      generation = _pollGeneration;
      // A poll started before a newer manual op must never supersede
      // that op's result, however late its read lands.
      final capturedOp = _opGeneration;
      isActive = () => _isActivePoll(generation) && _opGeneration == capturedOp;
    } else if (expectedOpGeneration != null) {
      // Cancel-triggered refresh: adopt the caller's captured op
      // generation without bumping — if a newer manual op started
      // since, this result is dropped instead of superseding it.
      generation = expectedOpGeneration;
      isActive = () => _isActiveOp(generation);
    } else {
      generation = ++_opGeneration;
      _pollGeneration++;
      _manualOpCount++;
      isActive = () => _isActiveOp(generation);
    }
    try {
      if (!silent) _emitGuarded(state.copyWith(status: AiModelStatus.loading));
      final pin = await OnnxModelPin.load(bundle: _assetBundle);
      final map = await KuronNative.instance.getModelStatus(
        version: pin.version,
      );
      if (!isActive()) return;
      if (map == null) {
        _emitGuarded(
          state.copyWith(
            status: AiModelStatus.error,
            errorScreenMessage: 'Model status unavailable (channel null).',
          ),
        );
        return;
      }
      final modelState = (map['state'] as String?) ?? 'not_downloaded';
      _emitGuarded(
        state.copyWith(
          status: AiModelStatus.loaded,
          modelState: modelState,
          bytesReceived: (map['bytesReceived'] as num?)?.toInt() ?? 0,
          totalBytes: (map['totalBytes'] as num?)?.toInt(),
          version: map['version'] as String? ?? pin.version,
          sizeBytes: (map['sizeBytes'] as num?)?.toInt(),
          fileName: map['fileName'] as String? ?? pin.file,
          errorCode: map['errorCode'] as String?,
          errorMessage: map['errorMessage'] as String?,
          errorScreenMessage: null,
        ),
      );
      _syncDownloadNotification(
        modelState: modelState,
        bytesReceived: (map['bytesReceived'] as num?)?.toInt() ?? 0,
        totalBytes: (map['totalBytes'] as num?)?.toInt(),
      );
      _syncPoll(modelState);
    } on FormatException catch (e) {
      if (!isActive()) return;
      logWarning('AI model pin invalid: $e');
      _emitGuarded(
        state.copyWith(
          status: AiModelStatus.error,
          errorScreenMessage: 'Model pin invalid: $e',
        ),
      );
    } catch (e, st) {
      if (!isActive()) return;
      handleError(e, st, 'refresh AI model status');
      _emitGuarded(
        state.copyWith(
          status: AiModelStatus.error,
          errorScreenMessage: 'Failed to load model status: $e',
        ),
      );
    } finally {
      if (fromPoll) {
        _pollInFlight = false;
      } else if (expectedOpGeneration == null) {
        _endManualOp(generation);
      }
    }
  }

  Future<void> startDownload() async {
    if (isClosed) return;
    final generation = ++_opGeneration;
    _pollGeneration++;
    _manualOpCount++;
    try {
      _emitGuarded(state.copyWith(status: AiModelStatus.loading));
      final pin = await OnnxModelPin.load(bundle: _assetBundle);
      final ok = await KuronNative.instance.startModelDownload(
        url: pin.url,
        sha256: pin.sha256,
      );
      if (!_isActiveOp(generation)) return;
      if (!ok) {
        _emitGuarded(
          state.copyWith(
            status: AiModelStatus.error,
            errorScreenMessage: 'Could not start download (native ack false).',
          ),
        );
        return;
      }
      await refresh(silent: true);
    } on PlatformException catch (e, st) {
      if (!_isActiveOp(generation)) return;
      handleError(e, st, 'start AI model download');
      _emitGuarded(
        state.copyWith(
          status: AiModelStatus.error,
          errorCode: e.code,
          errorScreenMessage: 'Download failed to start: ${e.message}',
        ),
      );
    } catch (e, st) {
      if (!_isActiveOp(generation)) return;
      handleError(e, st, 'start AI model download');
      _emitGuarded(
        state.copyWith(
          status: AiModelStatus.error,
          errorScreenMessage: 'Download failed to start: $e',
        ),
      );
    } finally {
      _endManualOp(generation);
    }
  }

  Future<void> cancelDownload() async {
    if (isClosed) return;
    final opAtStart = ++_opGeneration;
    _pollGeneration++;
    _manualOpCount++;
    try {
      await KuronNative.instance.cancelModelDownload();
    } catch (e, st) {
      handleError(e, st, 'cancel AI model download');
    } finally {
      if (!isClosed && _opGeneration == opAtStart) {
        await refresh(silent: true, expectedOpGeneration: opAtStart);
      }
      _endManualOp(opAtStart);
    }
  }

  Future<void> deleteModel() async {
    if (isClosed) return;
    final generation = ++_opGeneration;
    _pollGeneration++;
    _manualOpCount++;
    try {
      _emitGuarded(state.copyWith(status: AiModelStatus.loading));
      await KuronNative.instance.deleteModel();
      if (!_isActiveOp(generation)) return;
      await refresh(silent: true);
    } catch (e, st) {
      if (!_isActiveOp(generation)) return;
      handleError(e, st, 'delete AI model');
      _emitGuarded(
        state.copyWith(
          status: AiModelStatus.error,
          errorScreenMessage: 'Failed to delete model: $e',
        ),
      );
    } finally {
      _endManualOp(generation);
    }
  }

  String _loc(
    String key, {
    Map<String, dynamic>? args,
    required String fallback,
  }) => _notif?.localize(key, args: args, fallback: fallback) ?? fallback;

  /// Mirrors the download lifecycle into a single Kuron task notification.
  /// Only the transition into/out of `downloading` is terminal; poll ticks are
  /// routed through the service's 500ms IPC throttle.
  void _syncDownloadNotification({
    required String modelState,
    required int bytesReceived,
    int? totalBytes,
  }) {
    final notif = _notif;
    if (notif == null) return;
    final hasTotal = totalBytes != null && totalBytes > 0;
    final progressPercent = hasTotal
        ? ((bytesReceived / totalBytes) * 100).round().clamp(0, 100)
        : 0;
    final fileName = state.fileName;

    if (modelState == 'downloading') {
      _wasDownloading = true;
      unawaited(
        notif.showTaskProgress(
          id: _aiModelNotificationId,
          title: fileName,
          speech: _loc(
            'kuronNotifAiDownloadSpeech',
            fallback: '🐾 Kuron: Mengunduh model AI...',
          ),
          meta: hasTotal
              ? '$progressPercent%'
              : _loc('kuronNotifAiDownloadingMeta', fallback: 'Mengunduh...'),
          progress: progressPercent,
          indeterminate: !hasTotal,
        ),
      );
      return;
    }

    if (!_wasDownloading) return;
    _wasDownloading = false;

    if (modelState == 'ready') {
      unawaited(
        notif.showTaskCompleted(
          id: _aiModelNotificationId,
          title: fileName,
          speech: _loc(
            'kuronNotifAiDoneSpeech',
            fallback: '🐾 Kuron: Model AI siap dipakai! ✨',
          ),
          meta: _loc('kuronNotifAiDoneMeta', fallback: 'Download complete'),
          autoCancelAfter: const Duration(seconds: 4),
        ),
      );
    } else if (modelState == 'error') {
      unawaited(
        notif.showTaskError(
          id: _aiModelNotificationId,
          title: fileName,
          speech: _loc(
            'kuronNotifAiErrorSpeech',
            fallback: '⚠️ Kuron: Gagal mengunduh model AI',
          ),
          meta: state.errorMessage ?? state.errorCode ?? 'Download error',
          autoCancelAfter: const Duration(seconds: 5),
        ),
      );
    } else {
      // Cancelled / not_downloaded: just clear the stuck progress card.
      unawaited(notif.cancelTaskNotification(_aiModelNotificationId));
    }
  }

  void _syncPoll(String modelState) {
    if (modelState == 'downloading') {
      _poll ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (isClosed) return;
        // Poll ticks run on their own generation + single-flight guard:
        // they never invalidate ops, and skip while one is in flight.
        refresh(silent: true, fromPoll: true);
      });
    } else {
      _poll?.cancel();
      _poll = null;
    }
  }

  @override
  Future<void> close() {
    _opGeneration++;
    _pollGeneration++;
    _poll?.cancel();
    _poll = null;
    if (_wasDownloading) {
      _wasDownloading = false;
      unawaited(_notif?.cancelTaskNotification(_aiModelNotificationId));
    }
    return super.close();
  }
}
