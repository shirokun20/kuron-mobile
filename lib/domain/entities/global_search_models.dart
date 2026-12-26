import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:kuron_core/kuron_core.dart' show Content;

part 'global_search_models.freezed.dart';

/// Filter for content mode in global search.
enum GlobalSearchMode { all, read, stream, hybrid }

/// Filter for safety/exposure rating in global search.
enum GlobalSearchSafety { all, sfw, mixed, adult }

/// Per-source execution status during a global search session.
enum GlobalSourceStatus {
  loading,
  loaded,
  empty,
  timeout,
  error,
  cfRequired,
  skipped,
}

/// Explicit reason a source was skipped before hitting the network.
enum GlobalSearchSkipReason {
  disabled,
  maintenance,
  searchDisabled,
  notParticipating,
  cannotHandleQuery,
  accessDenied,
  requiresBypass,
  filteredMode,
  filteredSafety,
}

/// Active filter parameters for a global search session.
@freezed
abstract class GlobalSearchFilter with _$GlobalSearchFilter {
  const GlobalSearchFilter._();

  const factory GlobalSearchFilter({
    @Default(GlobalSearchMode.all) GlobalSearchMode mode,
    @Default(GlobalSearchSafety.all) GlobalSearchSafety safety,
    @Default(false) bool includeBypass,
    String? preferredLanguage,
  }) = _GlobalSearchFilter;

  /// Deterministic signature for LRU cache keys.
  String get signature =>
      '${mode.name}|${safety.name}|${includeBypass ? 1 : 0}|${preferredLanguage?.trim().toLowerCase() ?? ''}';
}

/// Result snapshot for a single source in a global search session.
@freezed
abstract class GlobalSourceResult with _$GlobalSourceResult {
  const factory GlobalSourceResult({
    required String sourceId,
    required String displayName,
    @Default('') String iconPath,
    @Default(GlobalSearchMode.read) GlobalSearchMode category,
    @Default(GlobalSearchSafety.sfw) GlobalSearchSafety safety,
    required GlobalSourceStatus status,
    @Default(<Content>[]) List<Content> items,
    String? errorMessage,
    GlobalSearchSkipReason? skipReason,
    @Default(false) bool requiresBypass,
    @Default(<String>[]) List<String> languages,
  }) = _GlobalSourceResult;
}

/// Active global search session handle supporting progressive streaming,
/// wave-based loading (`waveSize <= 15`), and cooperative cancellation.
abstract class GlobalSearchHandle {
  /// Progressive stream of per-source status updates.
  Stream<GlobalSourceResult> get stream;

  /// Number of sources per wave (default 12, capped at 15).
  int get waveSize;

  /// Total eligible sources queued across all waves for this session.
  int get totalEligibleCount;

  /// Number of eligible sources already dispatched or completed.
  int get dispatchedCount;

  /// Number of eligible sources not yet dispatched in any wave.
  int get remainingCount;

  /// Sources skipped BEFORE network execution (disabled, maintenance, etc.).
  List<GlobalSourceResult> get skippedResults;

  /// Count of sources skipped because `enabled == false`.
  int get skippedDisabledCount;

  /// True while the current wave has any in-flight worker tasks.
  bool get isRunning;

  /// Dispatches the next wave of up to [waveSize] eligible sources, reusing
  /// the same bounded worker pool, timeout, and cancellation handle.
  ///
  /// Returns `false` if already cancelled, running, or no remaining sources.
  bool loadNextWave();

  /// Aborts all registered `OnCancelRegister` callbacks, stops dispatching new
  /// sources, ignores late responses, and closes [stream].
  void cancel();
}

/// Returns a short, allowlisted user-safe label for [raw] error messages, or
/// `null` when no known safe category matches. Never returns arbitrary raw
/// text, URLs, tokens, cookies, HTML, or stack traces. Idempotent.
String? sanitizeGlobalSearchError(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final trimmed = raw.trim();
  const canonical = <String>{
    '403 missing_token',
    'CF challenge',
    'Timeout',
    'Network error',
    'SSL error',
  };
  if (canonical.contains(trimmed) ||
      RegExp(r'^HTTP [3-5]\d{2}$').hasMatch(trimmed)) {
    return trimmed;
  }

  final withoutUrls = trimmed
      .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '')
      .replaceAll(RegExp(r'(?<!\w)//\S+'), '');
  final lower = withoutUrls.toLowerCase();
  if (lower.contains('missing_token')) return '403 missing_token';
  if (lower.contains('captcha') ||
      lower.contains('challenge') ||
      lower.contains('cloudflare')) {
    return 'CF challenge';
  }
  if (lower.contains('timed out') || lower.contains('timeout')) {
    return 'Timeout';
  }
  if (lower.contains('socketexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('connection') ||
      lower.contains('network error')) {
    return 'Network error';
  }
  if (lower.contains('handshake') ||
      lower.contains('certificate') ||
      lower.contains('ssl') ||
      lower.contains('tls')) {
    return 'SSL error';
  }
  final statusMatch = RegExp(
    r'\b(?:http\s*/?\s*\d(?:\.\d)?\s+|status(?:\s+code)?\s*[:=]?\s*)?([3-5]\d{2})\b',
    caseSensitive: false,
  ).firstMatch(withoutUrls);
  if (statusMatch != null) return 'HTTP ${statusMatch.group(1)}';
  return null;
}
