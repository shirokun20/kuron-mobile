import 'dart:async';
import 'dart:collection';

import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

import '../../core/config/remote_config_service.dart';
import '../../core/config/source_loader.dart';
import '../../core/network/source_health_monitor.dart';
import '../../core/utils/source_config_display_utils.dart';
import '../../core/utils/source_shelf_badges.dart';
import '../../domain/entities/global_search_models.dart';
import '../../domain/repositories/global_search_repository.dart';

/// Callback type for checking if a source is accessible under current RBAC/NSFW rules.
typedef SourceAccessChecker = bool Function(String sourceId);

/// Callback type for checking if a source is under maintenance.
typedef SourceMaintenanceChecker = bool Function(String sourceId);

/// Callback type for checking if a source's search feature flag is enabled.
typedef SourceSearchFeatureChecker = bool Function(String sourceId);

/// Callback type for providing a usage score for source ranking (higher = earlier).
typedef SourceUsageScoreProvider = int Function(String sourceId);

/// Callback type for resolving display metadata for a source.
typedef SourceDisplayInfoProvider = SourceConfigDisplayInfo Function(
  String sourceId,
);

/// Callback type for checking whether a `requiresBypass` source already has
/// cached Cloudflare clearance (sync 0ms check, no network or WebView).
typedef BypassClearanceChecker = bool Function(String sourceId);

/// Returns `true` when [cookieHeader] contains a non-empty `cf_clearance`
/// cookie value at a proper cookie boundary.
bool hasValidCfClearanceHeader(String? cookieHeader) {
  if (cookieHeader == null || cookieHeader.isEmpty) return false;
  return RegExp(r'(?:^|;\s*)cf_clearance=[^;\s]+').hasMatch(cookieHeader);
}

/// Bounded, progressive, wave-based implementation of [GlobalSearchRepository].
///
/// Guarantees:
/// - Hard shared repository-wide concurrency cap (`maxConcurrency <= 3`) across
///   overlapping search sessions; slots remain held until the underlying
///   source Future settles.
/// - Waiters time out independently after `perSourceTimeout` when the pool is
///   saturated, returning a terminal `timeout` status without dispatching a
///   4th concurrent call.
/// - Per-source timeout (`<= 10s`, default `8s`), with timers cancelled on
///   completion, sync throw, and explicit handle cancellation.
/// - Wave execution (`waveSize <= 15`, default `12`) so large installs never
///   fan out across 100+ sources at once.
/// - Live eligibility re-check immediately before dispatching every queued
///   candidate (prevents disabled/revoked/removed sources from firing).
/// - Composite deduplication key `'${content.sourceId}:${content.id}'`.
/// - Cooperative idempotent cancellation via `OnCancelRegister`.
/// - Short in-memory LRU cache (`maxEntries = 12`, `ttl = 2 min`) that never
///   extends TTL on pure reads and uses an epoch guard against stale writes
///   after [clearCache].
class GlobalSearchRepositoryImpl implements GlobalSearchRepository {
  GlobalSearchRepositoryImpl({
    required this._registry,
    this._remoteConfigService,
    this._sourceLoader,
    this._healthMonitor,
    this._canAccessSource,
    this._isUnderMaintenance,
    this._isSearchFeatureEnabled,
    this._usageScoreProvider,
    this._displayInfoProvider,
    this._hasBypassClearance,
    Logger? logger,
    int maxConcurrency = GlobalSearchRepository.defaultMaxConcurrency,
    Duration perSourceTimeout = GlobalSearchRepository.defaultTimeout,
    this.maxCacheEntries = 12,
    this.cacheTtl = const Duration(minutes: 2),
    DateTime Function()? clock,
  }) : _logger = logger ?? Logger(),
       _maxConcurrency = maxConcurrency.clamp(1, 3),
       _perSourceTimeout = perSourceTimeout > const Duration(seconds: 10)
           ? const Duration(seconds: 10)
           : perSourceTimeout,
       _clock = clock ?? DateTime.now;

  final ContentSourceRegistry _registry;
  final RemoteConfigService? _remoteConfigService;
  final SourceLoader? _sourceLoader;
  final SourceHealthMonitor? _healthMonitor;
  final SourceAccessChecker? _canAccessSource;
  final SourceMaintenanceChecker? _isUnderMaintenance;
  final SourceSearchFeatureChecker? _isSearchFeatureEnabled;
  final SourceUsageScoreProvider? _usageScoreProvider;
  final SourceDisplayInfoProvider? _displayInfoProvider;
  final BypassClearanceChecker? _hasBypassClearance;
  final Logger _logger;
  final int _maxConcurrency;
  final Duration _perSourceTimeout;
  final int maxCacheEntries;
  final Duration cacheTtl;
  final DateTime Function() _clock;

  final LinkedHashMap<String, _GlobalSearchCacheEntry> _cache =
      LinkedHashMap<String, _GlobalSearchCacheEntry>();
  int _cacheEpoch = 0;

  // Repository-wide FIFO semaphore so overlapping handles share the cap.
  int _activeSlots = 0;
  final Queue<_SlotWaiter> _slotWaiters = Queue<_SlotWaiter>();

  Future<bool> _acquireSlot({
    required _SlotWaiter waiter,
    required Duration timeout,
  }) {
    if (waiter.isCancelled()) return Future<bool>.value(false);
    if (_activeSlots < _maxConcurrency) {
      _activeSlots++;
      return Future<bool>.value(true);
    }
    _slotWaiters.add(waiter);
    waiter.waitTimer = Timer(timeout, () {
      _slotWaiters.remove(waiter);
      if (!waiter.completer.isCompleted) {
        waiter.timedOut = true;
        waiter.completer.complete(false);
      }
    });
    return waiter.completer.future;
  }

  void _cancelWaiter(_SlotWaiter waiter) {
    waiter.waitTimer?.cancel();
    waiter.waitTimer = null;
    _slotWaiters.remove(waiter);
    if (!waiter.completer.isCompleted) {
      waiter.completer.complete(false);
    }
  }

  void _releaseSlot() {
    while (_slotWaiters.isNotEmpty) {
      final next = _slotWaiters.removeFirst();
      next.waitTimer?.cancel();
      next.waitTimer = null;
      if (next.isCancelled()) {
        if (!next.completer.isCompleted) next.completer.complete(false);
        continue;
      }
      if (!next.completer.isCompleted) {
        next.completer.complete(true);
        return;
      }
    }
    if (_activeSlots > 0) _activeSlots--;
  }

  @override
  void clearCache() {
    _cacheEpoch++;
    _cache.clear();
  }

  @override
  GlobalSearchHandle search({
    required String query,
    GlobalSearchFilter filter = const GlobalSearchFilter(),
    int waveSize = GlobalSearchRepository.defaultWaveSize,
  }) {
    final normalizedQuery = query.trim();
    final safeWaveSize = waveSize.clamp(1, 15);
    final cacheKey = '${normalizedQuery.toLowerCase()}::${filter.signature}';
    final startEpoch = _cacheEpoch;

    final healthSnapshot = _healthMonitor?.currentStatuses ?? const {};
    final preferredLang = filter.preferredLanguage?.trim().toLowerCase();

    final eligible = <_SearchCandidate>[];
    final skipped = <GlobalSourceResult>[];

    if (normalizedQuery.isNotEmpty) {
      for (final source in _registry.allSources) {
        final evaluation = _evaluateCandidate(source, normalizedQuery, filter);
        if (evaluation.skipReason != null) {
          skipped.add(
            GlobalSourceResult(
              sourceId: source.id,
              displayName: source.displayName,
              iconPath: source.iconPath,
              category: evaluation.category,
              safety: evaluation.safety,
              status: evaluation.skipStatus ?? GlobalSourceStatus.skipped,
              skipReason: evaluation.skipReason,
              requiresBypass: evaluation.info.requiresBypass,
              languages: evaluation.info.languages,
            ),
          );
          continue;
        }

        final health = healthSnapshot[source.id] ?? SourceHealthStatus.unknown;
        final healthRank = switch (health) {
          SourceHealthStatus.reachable => 0,
          SourceHealthStatus.unknown => 1,
          SourceHealthStatus.unreachable => 2,
        };
        final usageScore = _usageScoreProvider?.call(source.id) ?? 0;
        final langMatch =
            preferredLang != null &&
                preferredLang.isNotEmpty &&
                evaluation.info.languages.any(
                  (l) => l.toLowerCase() == preferredLang,
                )
            ? 0
            : 1;

        eligible.add(
          _SearchCandidate(
            source: source,
            info: evaluation.info,
            category: evaluation.category,
            safety: evaluation.safety,
            priority: source.globalSearchPriority,
            healthRank: healthRank,
            usageScore: usageScore,
            langRank: langMatch,
          ),
        );
      }

      eligible.sort((a, b) {
        final p = a.priority.compareTo(b.priority);
        if (p != 0) return p;
        final h = a.healthRank.compareTo(b.healthRank);
        if (h != 0) return h;
        final u = b.usageScore.compareTo(a.usageScore);
        if (u != 0) return u;
        final l = a.langRank.compareTo(b.langRank);
        if (l != 0) return l;
        final name = a.source.displayName.toLowerCase().compareTo(
          b.source.displayName.toLowerCase(),
        );
        if (name != 0) return name;
        return a.source.id.compareTo(b.source.id);
      });
    }

    final handle = _GlobalSearchSession(
      query: normalizedQuery,
      filter: filter,
      candidates: eligible,
      skippedResults: List<GlobalSourceResult>.unmodifiable(skipped),
      waveSize: safeWaveSize,
      maxConcurrency: _maxConcurrency,
      perSourceTimeout: _perSourceTimeout,
      logger: _logger,
      acquireSlot: (waiter) =>
          _acquireSlot(waiter: waiter, timeout: _perSourceTimeout),
      cancelWaiter: _cancelWaiter,
      releaseSlot: _releaseSlot,
      recheckEligibility: (candidate) {
        final liveSource = _registry.getSource(candidate.source.id);
        if (liveSource == null) {
          return (
            source: null,
            skipReason: GlobalSearchSkipReason.disabled,
            skipStatus: GlobalSourceStatus.skipped,
            info: candidate.info,
            category: candidate.category,
            safety: candidate.safety,
          );
        }
        final eval = _evaluateCandidate(liveSource, normalizedQuery, filter);
        return (
          source: eval.skipReason == null ? liveSource : null,
          skipReason: eval.skipReason,
          skipStatus: eval.skipStatus ?? GlobalSourceStatus.skipped,
          info: eval.info,
          category: eval.category,
          safety: eval.safety,
        );
      },
      lookupCachedResult: (sourceId) {
        final entry = _getValidCacheEntry(cacheKey);
        return entry?.resultsBySource[sourceId];
      },
      onFreshResults: (completedResults, freshCount) {
        if (freshCount <= 0 || startEpoch != _cacheEpoch) return;
        final existing = _getValidCacheEntry(cacheKey);
        final cachedAt = existing?.cachedAt ?? _clock();
        final merged = <String, GlobalSourceResult>{
          if (existing != null) ...existing.resultsBySource,
          ...completedResults,
        };
        _putCacheEntry(
          cacheKey,
          _GlobalSearchCacheEntry(cachedAt: cachedAt, resultsBySource: merged),
        );
      },
    );

    handle.startInitialWave();
    return handle;
  }

  _CandidateEvaluation _evaluateCandidate(
    ContentSource source,
    String query,
    GlobalSearchFilter filter,
  ) {
    final info = _resolveDisplayInfo(source.id);
    final category = _mapCategory(
      shelfCategoryFor(
        sourceId: source.id,
        contentMode: info.contentMode,
        watchRole: info.watchRole,
        videoLayout: info.videoLayout,
        contentType: info.contentType,
      ),
    );
    final safety = _mapSafety(
      shelfSafetyFor(
        sourceId: source.id,
        watchRole: info.watchRole,
        exposure: info.exposure,
        videoLayout: info.videoLayout,
        contentType: info.contentType,
      ),
    );
    final skipReason = _evaluateSkipReason(
      source: source,
      info: info,
      category: category,
      safety: safety,
      query: query,
      filter: filter,
    );
    final skipStatus =
        skipReason == GlobalSearchSkipReason.requiresBypass &&
            filter.includeBypass
        ? GlobalSourceStatus.cfRequired
        : (skipReason != null ? GlobalSourceStatus.skipped : null);
    return _CandidateEvaluation(
      info: info,
      category: category,
      safety: safety,
      skipReason: skipReason,
      skipStatus: skipStatus,
    );
  }

  _GlobalSearchCacheEntry? _getValidCacheEntry(String key) {
    final entry = _cache.remove(key);
    if (entry == null) return null;
    if (_clock().difference(entry.cachedAt) >= cacheTtl) {
      return null;
    }
    // Refresh LRU position without altering cachedAt timestamp.
    _cache[key] = entry;
    return entry;
  }

  void _putCacheEntry(String key, _GlobalSearchCacheEntry entry) {
    if (maxCacheEntries <= 0) return;
    _cache.remove(key);
    _cache[key] = entry;
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  SourceConfigDisplayInfo _resolveDisplayInfo(String sourceId) {
    final custom = _displayInfoProvider;
    if (custom != null) return custom(sourceId);
    final rc = _remoteConfigService;
    if (rc == null) {
      return SourceConfigDisplayInfo(sourceId: sourceId);
    }
    return resolveSourceConfigDisplayInfo(
      remoteConfigService: rc,
      sourceId: sourceId,
    );
  }

  bool _checkMaintenance(String sourceId) {
    final override = _isUnderMaintenance;
    if (override != null) return override(sourceId);
    return _sourceLoader?.isUnderMaintenance(sourceId) ?? false;
  }

  bool _checkSearchFeatureEnabled(String sourceId) {
    final override = _isSearchFeatureEnabled;
    if (override != null) return override(sourceId);
    final rc = _remoteConfigService;
    if (rc == null) return true;
    if (rc.getConfig(sourceId) == null && rc.getRawConfig(sourceId) == null) {
      return true;
    }
    return rc.isFeatureEnabled(sourceId, (f) => f.search);
  }

  GlobalSearchSkipReason? _evaluateSkipReason({
    required ContentSource source,
    required SourceConfigDisplayInfo info,
    required GlobalSearchMode category,
    required GlobalSearchSafety safety,
    required String query,
    required GlobalSearchFilter filter,
  }) {
    if (!info.isEnabled) return GlobalSearchSkipReason.disabled;
    if (_checkMaintenance(source.id)) return GlobalSearchSkipReason.maintenance;
    if (!_checkSearchFeatureEnabled(source.id)) {
      return GlobalSearchSkipReason.searchDisabled;
    }
    if (!source.participatesInGlobalSearch) {
      return GlobalSearchSkipReason.notParticipating;
    }
    if (!source.canHandleGlobalQuery(query)) {
      return GlobalSearchSkipReason.cannotHandleQuery;
    }
    if (_canAccessSource != null && !_canAccessSource(source.id)) {
      return GlobalSearchSkipReason.accessDenied;
    }
    if (filter.mode != GlobalSearchMode.all && category != filter.mode) {
      return GlobalSearchSkipReason.filteredMode;
    }
    if (filter.safety != GlobalSearchSafety.all && safety != filter.safety) {
      return GlobalSearchSkipReason.filteredSafety;
    }
    if (info.requiresBypass && !filter.includeBypass) {
      return GlobalSearchSkipReason.requiresBypass;
    }
    if (info.requiresBypass &&
        _hasBypassClearance != null &&
        !_hasBypassClearance(source.id)) {
      return GlobalSearchSkipReason.requiresBypass;
    }
    return null;
  }

  static GlobalSearchMode _mapCategory(SourceShelfCategory category) =>
      switch (category) {
        SourceShelfCategory.komik => GlobalSearchMode.read,
        SourceShelfCategory.movie => GlobalSearchMode.stream,
        SourceShelfCategory.hybrid => GlobalSearchMode.hybrid,
      };

  static GlobalSearchSafety _mapSafety(SourceSafety safety) => switch (safety) {
    SourceSafety.sfw => GlobalSearchSafety.sfw,
    SourceSafety.mixed => GlobalSearchSafety.mixed,
    SourceSafety.adult => GlobalSearchSafety.adult,
  };
}

class _CandidateEvaluation {
  const _CandidateEvaluation({
    required this.info,
    required this.category,
    required this.safety,
    required this.skipReason,
    this.skipStatus,
  });

  final SourceConfigDisplayInfo info;
  final GlobalSearchMode category;
  final GlobalSearchSafety safety;
  final GlobalSearchSkipReason? skipReason;
  final GlobalSourceStatus? skipStatus;
}

class _SearchCandidate {
  const _SearchCandidate({
    required this.source,
    required this.info,
    required this.category,
    required this.safety,
    required this.priority,
    required this.healthRank,
    required this.usageScore,
    required this.langRank,
  });

  final ContentSource source;
  final SourceConfigDisplayInfo info;
  final GlobalSearchMode category;
  final GlobalSearchSafety safety;
  final int priority;
  final int healthRank;
  final int usageScore;
  final int langRank;
}

class _GlobalSearchCacheEntry {
  const _GlobalSearchCacheEntry({
    required this.cachedAt,
    required this.resultsBySource,
  });

  final DateTime cachedAt;
  final Map<String, GlobalSourceResult> resultsBySource;
}

typedef _LiveRecheck = ({
  ContentSource? source,
  GlobalSearchSkipReason? skipReason,
  GlobalSourceStatus skipStatus,
  SourceConfigDisplayInfo info,
  GlobalSearchMode category,
  GlobalSearchSafety safety,
});

class _SlotWaiter {
  _SlotWaiter({required this.isCancelled}) : completer = Completer<bool>();

  final bool Function() isCancelled;
  final Completer<bool> completer;
  Timer? waitTimer;
  bool timedOut = false;
}

class _GlobalSearchSession implements GlobalSearchHandle {
  _GlobalSearchSession({
    required this.query,
    required this.filter,
    required this.candidates,
    required this.skippedResults,
    required this.waveSize,
    required this.maxConcurrency,
    required this.perSourceTimeout,
    required this.logger,
    required this.acquireSlot,
    required this.cancelWaiter,
    required this.releaseSlot,
    required this.recheckEligibility,
    required this.lookupCachedResult,
    required this.onFreshResults,
  }) {
    _controller = StreamController<GlobalSourceResult>(onCancel: cancel);
  }

  final String query;
  final GlobalSearchFilter filter;
  final List<_SearchCandidate> candidates;
  @override
  final List<GlobalSourceResult> skippedResults;
  @override
  final int waveSize;
  final int maxConcurrency;
  final Duration perSourceTimeout;
  final Logger logger;
  final Future<bool> Function(_SlotWaiter waiter) acquireSlot;
  final void Function(_SlotWaiter waiter) cancelWaiter;
  final void Function() releaseSlot;
  final _LiveRecheck Function(_SearchCandidate candidate) recheckEligibility;
  final GlobalSourceResult? Function(String sourceId) lookupCachedResult;
  final void Function(Map<String, GlobalSourceResult> completed, int freshCount)
  onFreshResults;

  late final StreamController<GlobalSourceResult> _controller;
  final Set<void Function()> _activeCancelCallbacks = <void Function()>{};
  final Set<Timer> _activeTimers = <Timer>{};
  final Set<_SlotWaiter> _activeWaiters = <_SlotWaiter>{};
  final Set<void Function()> _activeAbortTimers = <void Function()>{};
  final Set<String> _seenCompositeKeys = <String>{};

  int _nextIndex = 0;
  bool _cancelled = false;
  bool _isRunning = false;

  @override
  Stream<GlobalSourceResult> get stream => _controller.stream;

  @override
  int get totalEligibleCount => candidates.length;

  @override
  int get dispatchedCount => _nextIndex;

  @override
  int get remainingCount =>
      (candidates.length - _nextIndex).clamp(0, candidates.length);

  @override
  int get skippedDisabledCount => skippedResults
      .where((r) => r.skipReason == GlobalSearchSkipReason.disabled)
      .length;

  @override
  bool get isRunning => _isRunning;

  void startInitialWave() {
    if (candidates.isEmpty) {
      if (!_controller.isClosed) {
        unawaited(_controller.close());
      }
      return;
    }
    loadNextWave();
  }

  @override
  bool loadNextWave() {
    if (_cancelled || _isRunning || _controller.isClosed) return false;
    if (_nextIndex >= candidates.length) return false;

    final start = _nextIndex;
    final end = (start + waveSize).clamp(0, candidates.length);
    _nextIndex = end;
    final wave = candidates.sublist(start, end);

    _isRunning = true;
    unawaited(_executeWave(wave));
    return true;
  }

  Future<void> _executeWave(List<_SearchCandidate> wave) async {
    final toFetch = <_SearchCandidate>[];
    var freshCount = 0;
    final freshMap = <String, GlobalSourceResult>{};

    for (final candidate in wave) {
      if (_cancelled || _controller.isClosed) break;

      final live = recheckEligibility(candidate);
      if (live.source == null) {
        _emit(
          GlobalSourceResult(
            sourceId: candidate.source.id,
            displayName: candidate.source.displayName,
            iconPath: candidate.source.iconPath,
            category: live.category,
            safety: live.safety,
            status: live.skipStatus,
            skipReason: live.skipReason,
            requiresBypass: live.info.requiresBypass,
            languages: live.info.languages,
          ),
        );
        continue;
      }

      final cached = lookupCachedResult(candidate.source.id);
      if (cached != null &&
          (cached.status == GlobalSourceStatus.loaded ||
              cached.status == GlobalSourceStatus.empty)) {
        for (final item in cached.items) {
          final sourceId = item.sourceId.isEmpty
              ? candidate.source.id
              : item.sourceId;
          _seenCompositeKeys.add('$sourceId:${item.id}');
        }
        _emit(cached);
      } else {
        toFetch.add(candidate);
      }
    }

    if (toFetch.isNotEmpty && !_cancelled && !_controller.isClosed) {
      var cursor = 0;
      final workerCount = toFetch.length < maxConcurrency
          ? toFetch.length
          : maxConcurrency;

      Future<void> worker() async {
        while (true) {
          if (_cancelled || _controller.isClosed) return;
          if (cursor >= toFetch.length) return;
          final candidate = toFetch[cursor++];
          final result = await _runCandidate(candidate);
          if (result != null &&
              (result.status == GlobalSourceStatus.loaded ||
                  result.status == GlobalSourceStatus.empty)) {
            freshMap[result.sourceId] = result;
            freshCount++;
          }
        }
      }

      await Future.wait<void>(
        List<Future<void>>.generate(workerCount, (_) => worker()),
      );
    }

    _isRunning = false;

    if (!_cancelled) {
      if (freshCount > 0) {
        onFreshResults(freshMap, freshCount);
      }
      if (remainingCount == 0 && !_controller.isClosed) {
        await _controller.close();
      }
    }
  }

  Future<GlobalSourceResult?> _runCandidate(_SearchCandidate candidate) async {
    final liveBeforeSlot = recheckEligibility(candidate);
    if (liveBeforeSlot.source == null) {
      final skipped = GlobalSourceResult(
        sourceId: candidate.source.id,
        displayName: candidate.source.displayName,
        iconPath: candidate.source.iconPath,
        category: liveBeforeSlot.category,
        safety: liveBeforeSlot.safety,
        status: liveBeforeSlot.skipStatus,
        skipReason: liveBeforeSlot.skipReason,
        requiresBypass: liveBeforeSlot.info.requiresBypass,
        languages: liveBeforeSlot.info.languages,
      );
      _emit(skipped);
      return skipped;
    }

    final waiter = _SlotWaiter(isCancelled: () => _cancelled);
    _activeWaiters.add(waiter);
    final acquired = await acquireSlot(waiter);
    _activeWaiters.remove(waiter);
    if (!acquired) {
      if (waiter.timedOut && !_cancelled && !_controller.isClosed) {
        final timeoutResult = GlobalSourceResult(
          sourceId: candidate.source.id,
          displayName: candidate.source.displayName,
          iconPath: candidate.source.iconPath,
          category: liveBeforeSlot.category,
          safety: liveBeforeSlot.safety,
          status: GlobalSourceStatus.timeout,
          errorMessage: 'Timed out waiting for search slot',
          requiresBypass: liveBeforeSlot.info.requiresBypass,
          languages: liveBeforeSlot.info.languages,
        );
        _emit(timeoutResult);
        return timeoutResult;
      }
      return null;
    }
    if (_cancelled || _controller.isClosed) {
      releaseSlot();
      return null;
    }

    var slotReleased = false;
    void releaseOnce() {
      if (!slotReleased) {
        slotReleased = true;
        releaseSlot();
      }
    }

    try {
      if (_cancelled || _controller.isClosed) {
        releaseOnce();
        return null;
      }

      final live = recheckEligibility(candidate);
      final source = live.source;
      if (source == null) {
        releaseOnce();
        final skipped = GlobalSourceResult(
          sourceId: candidate.source.id,
          displayName: candidate.source.displayName,
          iconPath: candidate.source.iconPath,
          category: live.category,
          safety: live.safety,
          status: live.skipStatus,
          skipReason: live.skipReason,
          requiresBypass: live.info.requiresBypass,
          languages: live.info.languages,
        );
        _emit(skipped);
        return skipped;
      }

      _emit(
        GlobalSourceResult(
          sourceId: source.id,
          displayName: source.displayName,
          iconPath: source.iconPath,
          category: live.category,
          safety: live.safety,
          status: GlobalSourceStatus.loading,
          requiresBypass: live.info.requiresBypass,
          languages: live.info.languages,
        ),
      );

      final localCancels = <void Function()>[];
      var candidateAborted = false;
      var candidateSettled = false;

      void registerCancel(void Function() cb) {
        if (_cancelled || candidateAborted) {
          _safeInvokeCancel(cb);
          return;
        }
        if (candidateSettled) return;
        localCancels.add(cb);
        _activeCancelCallbacks.add(cb);
      }

      void cleanupCancels() {
        candidateSettled = true;
        for (final cb in localCancels) {
          _activeCancelCallbacks.remove(cb);
        }
        localCancels.clear();
      }

      void abortLocalCancels() {
        if (candidateAborted) return;
        candidateAborted = true;
        final callbacks = List<void Function()>.from(localCancels);
        localCancels.clear();
        for (final cb in callbacks) {
          _activeCancelCallbacks.remove(cb);
          _safeInvokeCancel(cb);
        }
      }

      Future<ContentListResult>? underlyingFuture;
      try {
        final rawResult = await _runWithTimeout(() {
          final future = source.search(
            SearchFilter(query: query, page: 1),
            onCancel: registerCancel,
          );
          underlyingFuture = future;
          return future;
        }, onTimeout: abortLocalCancels);

        candidateSettled = true;
        releaseOnce();

        if (_cancelled || _controller.isClosed) return null;

        final maxItems = source.globalSearchMaxResults.clamp(1, 10);
        final deduped = <Content>[];
        for (final content in rawResult.contents) {
          final effectiveSourceId = content.sourceId.isEmpty
              ? source.id
              : content.sourceId;
          final compositeKey = '$effectiveSourceId:${content.id}';
          if (!_seenCompositeKeys.add(compositeKey)) continue;
          deduped.add(content);
          if (deduped.length >= maxItems) break;
        }

        final result = GlobalSourceResult(
          sourceId: source.id,
          displayName: source.displayName,
          iconPath: source.iconPath,
          category: live.category,
          safety: live.safety,
          status: deduped.isEmpty
              ? GlobalSourceStatus.empty
              : GlobalSourceStatus.loaded,
          items: List<Content>.unmodifiable(deduped),
          requiresBypass: live.info.requiresBypass,
          languages: live.info.languages,
        );
        _emit(result);
        return result;
      } on TimeoutException {
        candidateAborted = true;
        final pending = underlyingFuture;
        if (pending != null) {
          // Strict hard cap: hold the slot until the underlying call settles.
          // Errors from the timed-out Future are swallowed cleanly.
          unawaited(
            pending
                .then<void>((_) {}, onError: (Object _, StackTrace _) {})
                .whenComplete(releaseOnce),
          );
        } else {
          releaseOnce();
        }
        if (_cancelled || _controller.isClosed) return null;
        final timeoutResult = GlobalSourceResult(
          sourceId: source.id,
          displayName: source.displayName,
          iconPath: source.iconPath,
          category: live.category,
          safety: live.safety,
          status: GlobalSourceStatus.timeout,
          errorMessage: 'Timed out after ${perSourceTimeout.inSeconds}s',
          requiresBypass: live.info.requiresBypass,
          languages: live.info.languages,
        );
        _emit(timeoutResult);
        return timeoutResult;
      } catch (e, stack) {
        candidateSettled = true;
        releaseOnce();
        if (_cancelled || _controller.isClosed) return null;
        logger.w(
          'Global search failed for ${source.id}: $e',
          error: e,
          stackTrace: stack,
        );
        final errorResult = GlobalSourceResult(
          sourceId: source.id,
          displayName: source.displayName,
          iconPath: source.iconPath,
          category: live.category,
          safety: live.safety,
          status: GlobalSourceStatus.error,
          errorMessage: sanitizeGlobalSearchError(e.toString()),
          requiresBypass: live.info.requiresBypass,
          languages: live.info.languages,
        );
        _emit(errorResult);
        return errorResult;
      } finally {
        cleanupCancels();
      }
    } catch (_) {
      releaseOnce();
      rethrow;
    }
  }

  Future<ContentListResult> _runWithTimeout(
    Future<ContentListResult> Function() action, {
    required void Function() onTimeout,
  }) {
    final completer = Completer<ContentListResult>();
    late final Timer timer;
    late final void Function() abortOnCancel;
    timer = Timer(perSourceTimeout, () {
      _activeTimers.remove(timer);
      _activeAbortTimers.remove(abortOnCancel);
      if (!completer.isCompleted && !_cancelled) {
        onTimeout();
        completer.completeError(
          TimeoutException('Source search timed out', perSourceTimeout),
        );
      }
    });
    abortOnCancel = () {
      timer.cancel();
      _activeTimers.remove(timer);
      _activeAbortTimers.remove(abortOnCancel);
      if (!completer.isCompleted) {
        onTimeout();
        completer.completeError(
          TimeoutException('Source search cancelled', Duration.zero),
        );
      }
    };
    _activeTimers.add(timer);
    _activeAbortTimers.add(abortOnCancel);

    void clearTimer() {
      timer.cancel();
      _activeTimers.remove(timer);
      _activeAbortTimers.remove(abortOnCancel);
    }

    try {
      action().then(
        (value) {
          clearTimer();
          if (!completer.isCompleted) completer.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          clearTimer();
          if (!completer.isCompleted) completer.completeError(error, stack);
        },
      );
    } catch (error, stack) {
      clearTimer();
      if (!completer.isCompleted) completer.completeError(error, stack);
    }

    return completer.future;
  }

  void _emit(GlobalSourceResult result) {
    if (_cancelled || _controller.isClosed) return;
    _controller.add(result);
  }

  void _safeInvokeCancel(void Function() cb) {
    try {
      cb();
    } catch (e) {
      logger.w('Global search cancel callback failed: $e');
    }
  }

  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _isRunning = false;
    for (final waiter in List<_SlotWaiter>.from(_activeWaiters)) {
      cancelWaiter(waiter);
    }
    _activeWaiters.clear();
    for (final abort in List<void Function()>.from(_activeAbortTimers)) {
      abort();
    }
    _activeAbortTimers.clear();
    for (final timer in List<Timer>.from(_activeTimers)) {
      timer.cancel();
    }
    _activeTimers.clear();
    final callbacks = List<void Function()>.from(_activeCancelCallbacks);
    _activeCancelCallbacks.clear();
    for (final cb in callbacks) {
      _safeInvokeCancel(cb);
    }
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}
