part of 'offline_search_cubit.dart';

/// Offline list scope: everything, comics only, or videos only.
/// Mirrors the Favorites Bookmarks/Watchlist media split.
enum OfflineMediaScope { all, comics, videos }

// Base state for offline search
abstract class OfflineSearchState extends BaseCubitState {
  const OfflineSearchState();
}

// Initial state before any search
class OfflineSearchInitial extends OfflineSearchState {
  const OfflineSearchInitial();

  @override
  List<Object?> get props => [];
}

// State when searching offline content
class OfflineSearchLoading extends OfflineSearchState {
  const OfflineSearchLoading();

  @override
  List<Object?> get props => [];
}

// State when offline search results are loaded
class OfflineSearchLoaded extends OfflineSearchState {
  const OfflineSearchLoaded({
    required this.query,
    required this.results,
    required this.totalResults,
    this.offlineSizes = const {},
    this.storageUsage = 0,
    this.formattedStorageUsage = '0 B',
    // NEW: Pagination fields
    this.currentPage = 1,
    this.totalPages = 1,
    this.hasMore = false,
    this.isLoadingMore = false,
    this.selectedSourceId,
    this.availableSourceIds = const [],
    this.sourceCounts = const {},
    this.isRefreshing = false,
    this.orderBy = 'created_at',
    this.descending = true,
    this.isListMode = false,
    this.mediaScope = OfflineMediaScope.all,
    this.comicCount = 0,
    this.videoCount = 0,
    this.videoSourceIds = const {},
    this.comicSourceIds = const {},
  });

  final String query;
  final List<ContentGroup> results;
  final int totalResults;
  final Map<String, String> offlineSizes;
  final int storageUsage;
  final String formattedStorageUsage;

  // NEW: Pagination fields
  final int currentPage;
  final int totalPages;
  final bool hasMore;
  final bool isLoadingMore;

  // NEW: Filter field
  final String? selectedSourceId;

  /// Distinct source buckets present in the offline store (unfiltered),
  /// driving the All + per-source FilterChip row.
  final List<String> availableSourceIds;

  /// Completed-download count per source id (unfiltered, whole store),
  /// keyed by source id. Drives the per-source mini-card counts.
  final Map<String, int> sourceCounts;

  /// Active media scope (All / Comics / Videos). Persisted by the cubit.
  final OfflineMediaScope mediaScope;

  /// Group counts in the current cache per media kind (unscoped totals,
  /// so switching scope never loses the other kind's count).
  final int comicCount;
  final int videoCount;

  /// Sources with at least one video / comic item in the current cache.
  /// Drives the per-source stat-card kind label.
  final Set<String> videoSourceIds;
  final Set<String> comicSourceIds;

  /// True while a fresh (non-paginated) reload is in flight on top of a
  /// previously loaded state. Lets the UI show a loading indicator without
  /// discarding the source buckets/counts it already had.
  final bool isRefreshing;

  // NEW: Sorting fields
  final String orderBy;
  final bool descending;

  // NEW: View Mode
  final bool isListMode;

  @override
  List<Object?> get props => [
    query,
    results,
    totalResults,
    offlineSizes,
    storageUsage,
    formattedStorageUsage,
    currentPage,
    totalPages,
    hasMore,
    isLoadingMore,
    selectedSourceId,
    availableSourceIds,
    sourceCounts,
    isRefreshing,
    orderBy,
    descending,
    isListMode,
    mediaScope,
    comicCount,
    videoCount,
    videoSourceIds,
    comicSourceIds,
  ];

  // Check if this is a search result or all content
  bool get isSearchResult => query.isNotEmpty;

  // Get display title for the results
  String get displayTitle {
    if (isSearchResult) {
      if (selectedSourceId != null) {
        return 'Results for "$query" in $selectedSourceId';
      }
      return 'Search Results for "$query"';
    } else {
      if (selectedSourceId != null) {
        return 'Offline Content ($selectedSourceId)';
      }
      return 'Offline Content';
    }
  }

  // Get results summary
  String get resultsSummary {
    if (totalResults == 0) {
      return 'No content found';
    } else if (totalResults == 1) {
      return '1 item found';
    } else {
      return '$totalResults items found';
    }
  }

  // Create a copy with updated fields
  OfflineSearchLoaded copyWith({
    String? query,
    List<ContentGroup>? results,
    int? totalResults,
    Map<String, String>? offlineSizes,
    int? storageUsage,
    String? formattedStorageUsage,
    int? currentPage,
    int? totalPages,
    bool? hasMore,
    bool? isLoadingMore,
    String? selectedSourceId,
    List<String>? availableSourceIds,
    Map<String, int>? sourceCounts,
    bool? isRefreshing,
    String? orderBy,
    bool? descending,
    bool? isListMode,
    OfflineMediaScope? mediaScope,
    int? comicCount,
    int? videoCount,
    Set<String>? videoSourceIds,
    Set<String>? comicSourceIds,
    bool clearSourceId = false,
  }) {
    return OfflineSearchLoaded(
      query: query ?? this.query,
      results: results ?? this.results,
      totalResults: totalResults ?? this.totalResults,
      offlineSizes: offlineSizes ?? this.offlineSizes,
      storageUsage: storageUsage ?? this.storageUsage,
      formattedStorageUsage:
          formattedStorageUsage ?? this.formattedStorageUsage,
      currentPage: currentPage ?? this.currentPage,
      totalPages: totalPages ?? this.totalPages,
      hasMore: hasMore ?? this.hasMore,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      selectedSourceId: clearSourceId
          ? null
          : (selectedSourceId ?? this.selectedSourceId),
      availableSourceIds: availableSourceIds ?? this.availableSourceIds,
      sourceCounts: sourceCounts ?? this.sourceCounts,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      orderBy: orderBy ?? this.orderBy,
      descending: descending ?? this.descending,
      isListMode: isListMode ?? this.isListMode,
      mediaScope: mediaScope ?? this.mediaScope,
      comicCount: comicCount ?? this.comicCount,
      videoCount: videoCount ?? this.videoCount,
      videoSourceIds: videoSourceIds ?? this.videoSourceIds,
      comicSourceIds: comicSourceIds ?? this.comicSourceIds,
    );
  }
}

// State when no offline content found
class OfflineSearchEmpty extends OfflineSearchState {
  const OfflineSearchEmpty({required this.query});

  final String query;

  @override
  List<Object?> get props => [query];

  // Get empty message based on query
  String get emptyMessage {
    if (query.isEmpty) {
      return 'No offline content available.\nDownload some content to read offline.';
    } else {
      return 'No offline content found for "$query".\nTry a different search term.';
    }
  }
}

// State when there's an error with offline search
class OfflineSearchError extends OfflineSearchState {
  const OfflineSearchError({required this.message, required this.query});

  final String message;
  final String query;

  @override
  List<Object?> get props => [message, query];
}
