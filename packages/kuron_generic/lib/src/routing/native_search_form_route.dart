// Verification-only native search-form route for OpenSpec
// `native-source-engine` task 2.1 (Dart half).
//
// Pure-Dart seam: decodes the engine `searchForm`/`submitForm` wire shapes
// into the existing typed form contract, preserving field kinds, typed
// defaults, options, and validation constraints. kuron_generic never touches
// MethodChannels, so this file stays dependency-free.
library;

import '../adapters/generic_adapter.dart';
import 'native_home_route.dart';
import '../config/typed_config/dynamic_search_form.dart';

/// Decoded native form: typed contract plus the engine-supplied per-field
/// defaults and validation constraints that have no slot on
/// [SearchFormFieldContract] yet. Defaults keep their wire types (numbers
/// stay numbers); constraints are preserved verbatim for future UI use.
class NativeSearchForm {
  const NativeSearchForm({
    required this.contract,
    this.defaults = const <String, Object?>{},
    this.constraints = const <String, Map<String, Object?>>{},
  });

  final DynamicSearchFormContract contract;

  /// `defaultValue` per field id, exactly as the engine sent it.
  final Map<String, Object?> defaults;

  /// `constraints` (`required`, `min`, `max`, `operators`) per field id.
  final Map<String, Map<String, Object?>> constraints;
}

/// Decoded native `submitForm` outcome.
///
/// Either field-level validation failed ([valid] false with per-field
/// messages, no result) or validation passed and [result] carries the
/// normalized list page. Raw maps are never exposed to callers.
class NativeSubmitOutcome {
  const NativeSubmitOutcome._({
    required this.valid,
    this.fieldErrors = const <String, String>{},
    this.result,
  });

  const NativeSubmitOutcome.invalid(Map<String, String> fieldErrors)
    : this._(valid: false, fieldErrors: fieldErrors);

  const NativeSubmitOutcome.validResult(AdapterSearchResult result)
    : this._(valid: true, result: result);

  final bool valid;

  /// Field id to message. Empty when [valid].
  final Map<String, String> fieldErrors;

  /// Normalized list page. Only set when [valid].
  final AdapterSearchResult? result;
}

/// Strict decoder from engine `searchForm`/`submitForm` data.
class NativeSearchFormMapper {
  const NativeSearchFormMapper._();

  /// Decodes engine `searchForm` data
  /// `{urlPattern, fields: [{id, kind, label?, placeholder?, queryParam?,
  /// defaultValue?, options?, constraints?}]}` into [NativeSearchForm].
  ///
  /// Throws [FormatException] on a missing field list. Field typing reuses
  /// [SearchFormFieldContract.fromEntry] so Dart and engine kinds map
  /// through the same table; `page` kinds become hidden transport fields.
  static NativeSearchForm fromSearchFormData(Map<String, Object?> data) {
    final fieldsRaw = data['fields'];
    if (fieldsRaw is! List) {
      throw FormatException('native searchForm data misses fields: $data');
    }
    final urlPattern = data['urlPattern'];
    final fields = <SearchFormFieldContract>[];
    final defaults = <String, Object?>{};
    final constraints = <String, Map<String, Object?>>{};
    for (final fieldRaw in fieldsRaw) {
      if (fieldRaw is! Map) {
        throw FormatException(
          'native searchForm field is not a map: $fieldRaw',
        );
      }
      final field = _stringKeyed(fieldRaw, 'field');
      final id = field['id'];
      if (id is! String || id.isEmpty) {
        throw FormatException('native searchForm field misses id: $field');
      }
      final kind = field['kind'];
      if (kind is! String || kind.isEmpty) {
        throw FormatException('native searchForm field misses kind: $field');
      }
      final entry = <String, Object?>{
        'type': kind,
        'queryParam': field['queryParam'] ?? id,
        if (field['label'] != null) 'label': field['label'],
        if (field['placeholder'] != null) 'placeholder': field['placeholder'],
        if (field['options'] != null) 'options': field['options'],
        if (field['operators'] != null) 'operators': field['operators'],
      };
      fields.add(SearchFormFieldContract.fromEntry(id, entry));
      final defaultValue = field['defaultValue'];
      if (defaultValue != null) defaults[id] = defaultValue;
      final rawConstraints = field['constraints'];
      if (rawConstraints is Map) {
        constraints[id] = _stringKeyed(rawConstraints, 'constraints');
      }
    }
    return NativeSearchForm(
      contract: DynamicSearchFormContract(
        urlPattern: urlPattern is String && urlPattern.isNotEmpty
            ? urlPattern
            : 'search',
        fields: fields,
        diagnostics: const [],
      ),
      defaults: defaults,
      constraints: constraints,
    );
  }

  /// Decodes engine `submitForm` data. `{valid: false, fieldErrors}`
  /// becomes [NativeSubmitOutcome.invalid] with verbatim messages; anything
  /// else decodes as a normalized list page via [NativeHomeResultMapper].
  static NativeSubmitOutcome fromSubmitData({
    required Map<String, Object?> data,
    required String sourceId,
    required int page,
  }) {
    if (data['valid'] == false) {
      final errorsRaw = data['fieldErrors'];
      final errors = <String, String>{};
      if (errorsRaw is Map) {
        for (final entry in errorsRaw.entries) {
          if (entry.key is! String) continue;
          final message = entry.value?.toString() ?? '';
          if (message.isNotEmpty) errors[entry.key as String] = message;
        }
      }
      return NativeSubmitOutcome.invalid(errors);
    }
    return NativeSubmitOutcome.validResult(
      NativeHomeResultMapper.fromEngineData(
        data: data,
        sourceId: sourceId,
        page: page,
      ),
    );
  }

  static Map<String, Object?> _stringKeyed(Map raw, String name) {
    final out = <String, Object?>{};
    for (final entry in raw.entries) {
      if (entry.key is! String) {
        throw FormatException('native searchForm $name has non-string key');
      }
      out[entry.key as String] = entry.value;
    }
    return out;
  }
}
