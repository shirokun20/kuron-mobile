import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart' show OnCancelRegister;
import 'package:kuron_generic/kuron_generic.dart'
    show
        DynamicSearchFormContract,
        NativeHomeRoutePolicy,
        NativeSearchExecutor,
        NativeSearchForm,
        NativeSearchFormMapper,
        NativeSubmitOutcome,
        resolveSearchFormConfig;
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/config/config_models.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/utils/tag_data_manager.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';
import 'package:nhasixapp/data/datasources/remote/search/dynamic_form_remote_option_datasource.dart';
import 'package:nhasixapp/domain/entities/search/dynamic_option.dart';
import 'package:nhasixapp/domain/entities/search_filter.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/presentation/cubits/base/base_cubit.dart';
import 'package:nhasixapp/presentation/pages/search/search_form_contract_adapter.dart';

part 'dynamic_form_search_state.dart';

class DynamicFormSearchCubit extends BaseCubit<DynamicFormSearchState> {
  final DynamicFormRemoteOptionDataSource _remoteOptionDataSource;
  final UserDataRepository _userDataRepository;
  final RemoteConfigService _remoteConfigService;

  /// Verification-only native form route (OpenSpec `native-source-engine`
  /// task 2.1). Null by default: the normal Dart form path is unchanged and
  /// legacy routing applies outside internal enrollment.
  final NativeSearchExecutor? _nativeSearchExecutor;
  final NativeHomeRoutePolicy? _nativeSearchPolicy;

  DynamicFormSearchCubit({
    required this._remoteOptionDataSource,
    required this._userDataRepository,
    required this._remoteConfigService,
    required super.logger,
    this._nativeSearchExecutor,
    this._nativeSearchPolicy,
  }) : super(initialState: const DynamicFormSearchState());

  /// Native `searchForm` for enrolled verification sources, or null when the
  /// verification route does not apply (route off, unenrolled, no executor).
  /// Callers use the normal Dart form path on null. After dispatch the
  /// executor owns the outcome: engine errors propagate, never fall back.
  Future<NativeSearchForm?> fetchNativeSearchForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    OnCancelRegister? onCancel,
  }) async {
    final executor = _nativeSearchExecutor;
    final policy = _nativeSearchPolicy;
    if (executor == null || policy == null) return null;
    if (!policy.isSearchFormEnrolled(sourceId, configRevision)) return null;
    final data = await executor.fetchSearchForm(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
      onCancel: onCancel,
    );
    return NativeSearchFormMapper.fromSearchFormData(data);
  }

  /// Returns true when [config] and [values] use a confirmed native-supported
  /// HTML GET `searchForm` shape. Unsupported or ambiguous semantics (REST
  /// `api` configs, POST patterns, field-level `urlPattern` overrides, or
  /// repeated values on scalar/joinMode fields) return false before dispatch
  /// so the caller stays on the legacy Dart path with zero native calls.
  static bool isSupportedNativeSubmitConfig(
    Map<String, dynamic> config,
    Map<String, Object?> values,
  ) {
    if (config['api'] is Map) return false;
    final searchForm = resolveSearchFormConfig(config);
    if (searchForm == null) return false;

    final scraper = config['scraper'];
    if (scraper is Map) {
      final rawUrlPattern = (searchForm['urlPattern'] as String?)?.trim();
      final patternKey = (rawUrlPattern != null && rawUrlPattern.isNotEmpty)
          ? rawUrlPattern
          : 'search';
      final urlPatterns = scraper['urlPatterns'];
      if (urlPatterns is Map) {
        final pattern = urlPatterns[patternKey];
        if (pattern is Map) {
          final method = pattern['method']?.toString().trim().toUpperCase();
          if (method == 'POST') return false;
        }
      }
    }

    final params = searchForm['params'];
    if (params is Map) {
      for (final entry in params.entries) {
        final fieldId = entry.key.toString();
        final def = entry.value;
        if (def is! Map) continue;
        final qp = def['queryParam']?.toString().trim();
        final hasFieldKey = values.containsKey(fieldId);
        final hasParamKey =
            qp != null && qp.isNotEmpty && values.containsKey(qp);
        if (!hasFieldKey && !hasParamKey) continue;

        final fieldPattern = def['urlPattern']?.toString().trim();
        if (fieldPattern != null && fieldPattern.isNotEmpty) {
          return false;
        }

        final rawVal = hasFieldKey ? values[fieldId] : values[qp];
        if (rawVal is List && rawVal.length > 1) {
          final joinMode = def['joinMode']?.toString().trim();
          if (joinMode != null && joinMode.isNotEmpty) return false;
          final type = def['type']?.toString().trim().toLowerCase() ?? 'text';
          final ui = def['ui'];
          final isMultiUi = ui is Map && ui['multi'] == true;
          final isMultiInput = def['multiInput'] == true;
          final isBracketParam = qp != null && qp.endsWith('[]');
          if (type != 'checkbox' &&
              type != 'tag' &&
              !isBracketParam &&
              !isMultiUi &&
              !isMultiInput) {
            return false;
          }
        }
      }
    }

    return true;
  }

  /// Native `submitForm` for enrolled verification sources, or null when the
  /// verification route does not apply. Invalid submissions decode to
  /// [NativeSubmitOutcome.invalid] with per-field messages; the caller
  /// surfaces them without reissuing the operation in Dart.
  Future<NativeSubmitOutcome?> submitNativeForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Map<String, Object?> values,
    int page = 1,
    OnCancelRegister? onCancel,
  }) async {
    final executor = _nativeSearchExecutor;
    final policy = _nativeSearchPolicy;
    if (executor == null || policy == null) return null;
    if (!policy.isSearchFormEnrolled(sourceId, configRevision)) return null;
    if (!isSupportedNativeSubmitConfig(config, values)) return null;
    final data = await executor.submitForm(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
      values: values,
      page: page,
      onCancel: onCancel,
    );
    return NativeSearchFormMapper.fromSubmitData(
      data: data,
      sourceId: sourceId,
      page: page,
    );
  }

  /// Resolves the raw config for [sourceId] and submits via native `submitForm`
  /// when enrolled, returning null when unenrolled.
  Future<NativeSubmitOutcome?> submitNativeFormForSource({
    required String sourceId,
    required Map<String, Object?> values,
    int page = 1,
    OnCancelRegister? onCancel,
  }) async {
    final rawConfig = _remoteConfigService.getRawConfig(sourceId);
    if (rawConfig == null) return null;
    return submitNativeForm(
      sourceId: sourceId,
      configRevision: rawConfig['version']?.toString() ?? '',
      config: rawConfig,
      values: values,
      page: page,
      onCancel: onCancel,
    );
  }

  static DynamicFormSearchCubit createDefault() {
    final dio = getIt<Dio>();
    final logger = getIt<Logger>();
    final configService = getIt<RemoteConfigService>();
    final tagDataManager = getIt<TagDataManager>();
    final userDataRepository = getIt<UserDataRepository>();

    return DynamicFormSearchCubit(
      remoteOptionDataSource: DynamicFormRemoteOptionDataSource(
        dio: dio,
        configService: configService,
        tagDataManager: tagDataManager,
      ),
      userDataRepository: userDataRepository,
      remoteConfigService: configService,
      logger: logger,
      nativeSearchExecutor: getIt.isRegistered<NativeSourceHomeClient>()
          ? getIt<NativeSourceHomeClient>()
          : null,
      nativeSearchPolicy: getIt.isRegistered<NativeHomeRoutePolicy>()
          ? getIt<NativeHomeRoutePolicy>()
          : null,
    );
  }

  Future<void> initialize({
    required String sourceId,
    required SearchFormConfig config,
    DynamicSearchFormContract? canonicalContract,
    OnCancelRegister? onCancel,
  }) async {
    Map<String, dynamic>? rawSearchForm;
    Map<String, dynamic> dataSources = const {};

    final rawSource = _remoteConfigService.getRawConfig(sourceId);
    final revision = rawSource?['version']?.toString() ?? '';
    final nativeForm = rawSource == null
        ? null
        : await fetchNativeSearchForm(
            sourceId: sourceId,
            configRevision: revision,
            config: rawSource,
            onCancel: onCancel,
          );

    if (nativeForm != null) {
      rawSearchForm = SearchFormContractAdapter.toRawSearchForm(
        nativeForm.contract,
      );
      final rawForm = resolveSearchFormConfig(rawSource!);
      if (rawForm is Map<String, dynamic>) {
        final dynamic ds = rawForm['dataSources'];
        if (ds is Map<String, dynamic>) {
          dataSources = ds;
        }
      }
    } else {
      final canonicalRaw = canonicalContract == null
          ? null
          : SearchFormContractAdapter.toRawSearchForm(canonicalContract);
      if (canonicalRaw != null) {
        rawSearchForm = canonicalRaw;
        final dynamic ds = canonicalRaw['dataSources'];
        if (ds is Map<String, dynamic>) {
          dataSources = ds;
        }
      } else {
        final rawForm = rawSource == null
            ? null
            : resolveSearchFormConfig(rawSource);
        if (rawForm is Map<String, dynamic>) {
          rawSearchForm = rawForm;
          final dynamic ds = rawForm['dataSources'];
          if (ds is Map<String, dynamic>) {
            dataSources = ds;
          }
        }
      }
    }

    emit(
      state.copyWith(rawSearchForm: rawSearchForm, dataSources: dataSources),
    );

    await Future.wait([
      loadPickerOptions(
        sourceId: sourceId,
        config: config,
        dataSources: dataSources,
      ),
      loadCheckboxOptions(
        sourceId: sourceId,
        config: config,
        rawSearchForm: rawSearchForm,
      ),
      loadSavedFilter(sourceId: sourceId),
    ]);
  }

  Future<void> reloadDynamicOptions({
    required String sourceId,
    required SearchFormConfig config,
    DynamicSearchFormContract? canonicalContract,
  }) async {
    emit(
      state.copyWith(
        optionCacheBySource: const {},
        loadingPickerSources: const {},
        pickerLoadErrorBySource: const {},
        checkboxOptionCache: const {},
        loadingCheckboxFields: const {},
        checkboxLoadErrorByField: const {},
      ),
    );

    await initialize(
      sourceId: sourceId,
      config: config,
      canonicalContract: canonicalContract,
    );
  }

  Future<void> loadPickerOptions({
    required String sourceId,
    required SearchFormConfig config,
    required Map<String, dynamic> dataSources,
  }) async {
    final sourceIds = <String>{};
    for (final entry in config.params.entries) {
      final dsId = state.pickerDataSource(entry.key, entry.value);
      if (dsId != null && dsId.isNotEmpty) {
        sourceIds.add(dsId);
      }
    }

    for (final dsId in sourceIds) {
      if (state.optionCacheBySource.containsKey(dsId)) continue;
      await loadPickerOptionsForSource(
        sourceId: sourceId,
        dataSourceId: dsId,
        sourceConfig: dataSources[dsId] as Map<String, dynamic>?,
      );
    }
  }

  Future<void> loadPickerOptionsForSource({
    required String sourceId,
    required String dataSourceId,
    Map<String, dynamic>? sourceConfig,
    bool force = false,
  }) async {
    if (state.loadingPickerSources.contains(dataSourceId)) return;
    if (!force && state.optionCacheBySource.containsKey(dataSourceId)) return;

    final config =
        sourceConfig ??
        (state.dataSources[dataSourceId] as Map<String, dynamic>?);
    if (config == null) return;

    final nextLoading = Set<String>.from(state.loadingPickerSources)
      ..add(dataSourceId);
    emit(state.copyWith(loadingPickerSources: nextLoading));

    try {
      final options = await _remoteOptionDataSource.fetchPickerOptions(
        sourceId: sourceId,
        dataSourceId: dataSourceId,
        sourceConfig: config,
      );

      final nextCache = Map<String, List<DynamicOption>>.from(
        state.optionCacheBySource,
      )..[dataSourceId] = options;

      final nextErrors = Map<String, String>.from(state.pickerLoadErrorBySource)
        ..remove(dataSourceId);

      emit(
        state.copyWith(
          optionCacheBySource: nextCache,
          pickerLoadErrorBySource: nextErrors,
        ),
      );
    } catch (e) {
      logWarning(
        'DynamicFormSearchCubit: failed loading source $dataSourceId: $e',
      );
      final nextCache = Map<String, List<DynamicOption>>.from(
        state.optionCacheBySource,
      )..[dataSourceId] = const [];

      final nextErrors = Map<String, String>.from(state.pickerLoadErrorBySource)
        ..[dataSourceId] = e.toString();

      emit(
        state.copyWith(
          optionCacheBySource: nextCache,
          pickerLoadErrorBySource: nextErrors,
        ),
      );
    } finally {
      final nextLoadingFinished = Set<String>.from(state.loadingPickerSources)
        ..remove(dataSourceId);
      emit(state.copyWith(loadingPickerSources: nextLoadingFinished));
    }
  }

  Future<void> loadCheckboxOptions({
    required String sourceId,
    required SearchFormConfig config,
    Map<String, dynamic>? rawSearchForm,
  }) async {
    for (final entry in config.params.entries) {
      final fieldName = entry.key;
      final field = entry.value;
      final rawField =
          state.rawFieldConfig(fieldName) ??
          (rawSearchForm?['params']?[fieldName] as Map<String, dynamic>?);
      if (!_isDynamicCheckboxField(fieldName, field, rawField)) continue;
      if (state.checkboxOptionCache.containsKey(fieldName)) continue;
      await loadCheckboxOptionsForField(
        sourceId: sourceId,
        fieldName: fieldName,
        rawField: rawField,
      );
    }
  }

  Future<void> loadCheckboxOptionsForField({
    required String sourceId,
    required String fieldName,
    Map<String, dynamic>? rawField,
    bool force = false,
  }) async {
    if (state.loadingCheckboxFields.contains(fieldName)) return;
    if (!force && state.checkboxOptionCache.containsKey(fieldName)) return;

    final config = rawField ?? state.rawFieldConfig(fieldName);
    if (config == null) return;

    final nextLoading = Set<String>.from(state.loadingCheckboxFields)
      ..add(fieldName);
    emit(state.copyWith(loadingCheckboxFields: nextLoading));

    try {
      final options = await _remoteOptionDataSource.fetchCheckboxOptions(
        sourceId: sourceId,
        rawField: config,
      );

      final nextCache = Map<String, List<DynamicOption>>.from(
        state.checkboxOptionCache,
      )..[fieldName] = options;

      final nextErrors = Map<String, String>.from(
        state.checkboxLoadErrorByField,
      )..remove(fieldName);

      emit(
        state.copyWith(
          checkboxOptionCache: nextCache,
          checkboxLoadErrorByField: nextErrors,
        ),
      );
    } catch (e) {
      logWarning(
        'DynamicFormSearchCubit: failed loading checkbox field $fieldName: $e',
      );
      final nextCache = Map<String, List<DynamicOption>>.from(
        state.checkboxOptionCache,
      )..[fieldName] = const [];

      final nextErrors = Map<String, String>.from(
        state.checkboxLoadErrorByField,
      )..[fieldName] = e.toString();

      emit(
        state.copyWith(
          checkboxOptionCache: nextCache,
          checkboxLoadErrorByField: nextErrors,
        ),
      );
    } finally {
      final nextLoadingFinished = Set<String>.from(state.loadingCheckboxFields)
        ..remove(fieldName);
      emit(state.copyWith(loadingCheckboxFields: nextLoadingFinished));
    }
  }

  Future<SearchFilter?> loadSavedFilter({required String sourceId}) async {
    try {
      emit(
        state.copyWith(isLoadingSavedFilter: true, clearSavedFilterError: true),
      );
      final saved = await _userDataRepository.getLastSearchFilter(sourceId);
      emit(state.copyWith(savedFilter: saved, isLoadingSavedFilter: false));
      return saved;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'loadSavedFilter');
      emit(
        state.copyWith(
          isLoadingSavedFilter: false,
          savedFilterError: e.toString(),
        ),
      );
      return null;
    }
  }

  Future<bool> saveSearchFilter({
    required String sourceId,
    required SearchFilter filter,
  }) async {
    try {
      emit(state.copyWith(isSavingFilter: true, clearSaveFilterError: true));
      await _userDataRepository.saveSearchFilter(sourceId, filter);
      logDebug(
        'DynamicFormSearchCubit: saved search filter for $sourceId '
        'query=${filter.query} sort=${filter.sortBy.name}',
      );
      emit(state.copyWith(savedFilter: filter, isSavingFilter: false));
      return true;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'saveSearchFilter');
      emit(
        state.copyWith(isSavingFilter: false, saveFilterError: e.toString()),
      );
      return false;
    }
  }

  Future<bool> clearSearchFilter({required String sourceId}) async {
    try {
      await _userDataRepository.clearSearchFilter(sourceId);
      emit(state.copyWith(clearSavedFilter: true));
      return true;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'clearSearchFilter');
      return false;
    }
  }

  bool _isDynamicCheckboxField(
    String name,
    SearchFormFieldConfig field,
    Map<String, dynamic>? rawField,
  ) {
    if (field.type != 'checkbox') return false;
    if (rawField == null) return false;
    final tagSourceUrl = rawField['tagSourceUrl'] as String?;
    final loadFromTags = rawField['loadFromTags'] as bool? ?? false;
    final tagType = rawField['tagType']?.toString();
    return (tagSourceUrl != null && tagSourceUrl.isNotEmpty) ||
        loadFromTags ||
        (tagType != null && tagType.isNotEmpty);
  }
}
