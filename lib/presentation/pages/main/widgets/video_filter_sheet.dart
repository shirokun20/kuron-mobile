import 'package:go_router/go_router.dart';
import 'package:kuron_generic/kuron_generic.dart'
    show
        DynamicSearchFormContract,
        SearchFormFieldContract,
        SearchFormFieldType;
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/domain/entities/search_filter.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/search/dynamic_form_search/dynamic_form_filter_parser.dart'
    show parseRaw;

/// In-home video quick filter sheet driven by the canonical
/// [DynamicSearchFormContract] (Genre, Sort, Year, Status, Type, ...).
///
/// Returns the committed [SearchFilter] with `query = "raw:<params>"` (page
/// reset to 1 by construction), or `null` when the sheet is dismissed. An
/// applied filter with an empty query means "clear the video filter".
Future<SearchFilter?> showVideoFilterSheet({
  required BuildContext context,
  required DynamicSearchFormContract contract,
  SearchFilter? initial,
}) {
  return showModalBottomSheet<SearchFilter?>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => _VideoFilterSheet(contract: contract, initial: initial),
  );
}

/// Priority order for the curated video facets (task: Genre, Sort, Year,
/// Status, Type). Remaining fields follow in contract order.
int _videoFieldPriority(String id) {
  final name = id.toLowerCase();
  if (name.contains('genre') || name.contains('tag')) return 0;
  if (name.contains('sort') || name.contains('order')) return 1;
  if (name.contains('year')) return 2;
  if (name.contains('status')) return 3;
  if (name.contains('type')) return 4;
  if (name.contains('query') ||
      name.contains('search') ||
      name.contains('title') ||
      name.contains('keyword')) {
    return -1;
  }
  return 10;
}

List<SearchFormFieldContract> _sheetFields(DynamicSearchFormContract contract) {
  final fields = contract.fields
      .where((field) {
        if (field.queryParam.trim().isEmpty) return false;
        return switch (field.type) {
          SearchFormFieldType.select ||
          SearchFormFieldType.radio ||
          SearchFormFieldType.checkbox ||
          SearchFormFieldType.sort ||
          SearchFormFieldType.tag => true,
          SearchFormFieldType.text ||
          SearchFormFieldType.hidden ||
          SearchFormFieldType.separator ||
          SearchFormFieldType.unknown => false,
        };
      })
      .toList(growable: false);
  fields.sort((a, b) {
    final priority = _videoFieldPriority(a.id)
        .compareTo(_videoFieldPriority(b.id));
    if (priority != 0) return priority;
    return a.id.compareTo(b.id);
  });
  return fields;
}

String _fieldLabel(SearchFormFieldContract field) {
  final label = field.label?.trim() ?? '';
  if (label.isNotEmpty) return label;
  return field.id
      .replaceAllMapped(
        RegExp('[_-]+(.)'),
        (match) => ' ${match.group(1)!.toUpperCase()}',
      )
      .replaceRange(0, 1, field.id.substring(0, 1).toUpperCase());
}

String _encodeFieldValue(SearchFormFieldContract field, String value) {
  var encoded = '${field.valuePrefix ?? ''}$value${field.valueSuffix ?? ''}';
  if (field.quoteIfContainsSpace && encoded.contains(' ')) {
    encoded = '"$encoded"';
  }
  return '${Uri.encodeComponent(field.queryParam)}=${Uri.encodeComponent(encoded)}';
}

class _VideoFilterSheet extends StatefulWidget {
  const _VideoFilterSheet({required this.contract, this.initial});

  final DynamicSearchFormContract contract;
  final SearchFilter? initial;

  @override
  State<_VideoFilterSheet> createState() => _VideoFilterSheetState();
}

class _VideoFilterSheetState extends State<_VideoFilterSheet> {
  late final List<SearchFormFieldContract> _fields;
  final Map<String, String?> _singleValues = {};
  final Map<String, List<String>> _multiValues = {};
  final Map<String, TextEditingController> _textControllers = {};

  @override
  void initState() {
    super.initState();
    _fields = _sheetFields(widget.contract);
    for (final field in _fields) {
      switch (field.type) {
        case SearchFormFieldType.text:
          _textControllers[field.id] = TextEditingController();
        case SearchFormFieldType.select:
        case SearchFormFieldType.sort:
        case SearchFormFieldType.radio:
          _singleValues[field.id] = null;
        case SearchFormFieldType.checkbox:
        case SearchFormFieldType.tag:
          _multiValues[field.id] = <String>[];
        case SearchFormFieldType.hidden:
        case SearchFormFieldType.separator:
        case SearchFormFieldType.unknown:
          break;
      }
    }
    _restoreInitial(widget.initial);
  }

  @override
  void dispose() {
    for (final controller in _textControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _restoreInitial(SearchFilter? initial) {
    final query = initial?.query;
    if (query == null || !query.startsWith('raw:')) return;
    Map<String, List<String>> parsed;
    try {
      parsed = parseRaw(query.substring(4));
    } catch (_) {
      return;
    }
    for (final field in _fields) {
      final values = parsed[field.queryParam];
      if (values == null || values.isEmpty) continue;
      switch (field.type) {
        case SearchFormFieldType.text:
          _textControllers[field.id]?.text = values.join(' ');
        case SearchFormFieldType.select:
        case SearchFormFieldType.sort:
        case SearchFormFieldType.radio:
          final options = field.options.map((o) => o.value).toSet();
          if (options.contains(values.first)) {
            _singleValues[field.id] = values.first;
          }
        case SearchFormFieldType.checkbox:
        case SearchFormFieldType.tag:
          _multiValues[field.id] = values.toList(growable: true);
        case SearchFormFieldType.hidden:
        case SearchFormFieldType.separator:
        case SearchFormFieldType.unknown:
          break;
      }
    }
  }

  int get _activeCount {
    var count = 0;
    for (final controller in _textControllers.values) {
      if (controller.text.trim().isNotEmpty) count++;
    }
    for (final value in _singleValues.values) {
      if (value != null) count++;
    }
    for (final values in _multiValues.values) {
      if (values.isNotEmpty) count++;
    }
    return count;
  }

  void _resetAll() {
    setState(() {
      for (final controller in _textControllers.values) {
        controller.clear();
      }
      for (final key in _singleValues.keys) {
        _singleValues[key] = null;
      }
      for (final values in _multiValues.values) {
        values.clear();
      }
    });
  }

  SearchFilter _buildFilter() {
    final parts = <String>[];
    final tagItems = <FilterItem>[];
    for (final field in _fields) {
      switch (field.type) {
        case SearchFormFieldType.text:
          final text = _textControllers[field.id]?.text.trim() ?? '';
          if (text.isNotEmpty) parts.add(_encodeFieldValue(field, text));
        case SearchFormFieldType.select:
        case SearchFormFieldType.sort:
        case SearchFormFieldType.radio:
          final value = _singleValues[field.id];
          if (value != null && value.isNotEmpty) {
            parts.add(_encodeFieldValue(field, value));
          }
        case SearchFormFieldType.checkbox:
        case SearchFormFieldType.tag:
          final values = _multiValues[field.id] ?? const <String>[];
          for (final value in values) {
            final trimmed = value.trim();
            if (trimmed.isEmpty) continue;
            parts.add(_encodeFieldValue(field, trimmed));
            tagItems.add(FilterItem.include(trimmed));
          }
        case SearchFormFieldType.hidden:
        case SearchFormFieldType.separator:
        case SearchFormFieldType.unknown:
          break;
      }
    }
    final rawQuery = parts.isNotEmpty ? 'raw:${parts.join('&')}' : '';
    return SearchFilter(query: rawQuery, tags: tagItems);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.8,
          child: Column(
            children: [
              ListTile(
                title: Text(
                  l10n.videoFilterTitle,
                  style: TextStyleConst.headingSmall.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                trailing: TextButton(
                  onPressed: _activeCount == 0 ? null : _resetAll,
                  child: Text(l10n.reset),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: _fields.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            l10n.noResultsFound,
                            textAlign: TextAlign.center,
                            style: TextStyleConst.bodyMedium.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        itemCount: _fields.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 16),
                        itemBuilder: (context, index) {
                          final field = _fields[index];
                          return _buildField(context, theme, field);
                        },
                      ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => context.pop(),
                        child: Text(l10n.cancel),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: _fields.isEmpty
                            ? null
                            : () => context.pop(_buildFilter()),
                        child: Text(
                          _activeCount == 0
                              ? l10n.apply
                              : '${l10n.apply} ($_activeCount)',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildField(
    BuildContext context,
    ThemeData theme,
    SearchFormFieldContract field,
  ) {
    switch (field.type) {
      case SearchFormFieldType.text:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _fieldTitle(theme, field),
            const SizedBox(height: 8),
            TextField(
              controller: _textControllers[field.id],
              onChanged: (_) => setState(() {}),
              style: TextStyleConst.bodyMedium.copyWith(
                color: theme.colorScheme.onSurface,
              ),
              decoration: InputDecoration(
                hintText: field.placeholder?.trim().isNotEmpty == true
                    ? field.placeholder
                    : _fieldLabel(field),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                ),
              ),
            ),
          ],
        );
      case SearchFormFieldType.select:
      case SearchFormFieldType.sort:
      case SearchFormFieldType.radio:
        final selected = _singleValues[field.id];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _fieldTitle(theme, field),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  label: Text(l10nAll(context)),
                  selected: selected == null,
                  onSelected: (_) => setState(() {
                    _singleValues[field.id] = null;
                  }),
                  visualDensity: VisualDensity.compact,
                ),
                for (final option in field.options)
                  ChoiceChip(
                    label: Text(
                      option.label?.trim().isNotEmpty == true
                          ? option.label!
                          : option.value,
                    ),
                    selected: selected == option.value,
                    onSelected: (_) => setState(() {
                      _singleValues[field.id] = option.value;
                    }),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
        );
      case SearchFormFieldType.checkbox:
      case SearchFormFieldType.tag:
        final selected = _multiValues[field.id] ?? const <String>[];
        if (field.options.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _fieldTitle(theme, field),
              const SizedBox(height: 8),
              TextField(
                controller: _textControllers.putIfAbsent(
                  field.id,
                  TextEditingController.new,
                ),
                onChanged: (_) => setState(() {
                  final tokens =
                      _textControllers[field.id]?.text
                          .split(RegExp(r'[\s,]+'))
                          .map((token) => token.trim())
                          .where((token) => token.isNotEmpty)
                          .toList() ??
                      const <String>[];
                  _multiValues[field.id] = tokens;
                }),
                style: TextStyleConst.bodyMedium.copyWith(
                  color: theme.colorScheme.onSurface,
                ),
                decoration: InputDecoration(
                  hintText: field.placeholder?.trim().isNotEmpty == true
                      ? field.placeholder
                      : _fieldLabel(field),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                  ),
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _fieldTitle(theme, field),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final option in field.options)
                  FilterChip(
                    label: Text(
                      option.label?.trim().isNotEmpty == true
                          ? option.label!
                          : option.value,
                    ),
                    selected: selected.contains(option.value),
                    onSelected: (isSelected) => setState(() {
                      final values = _multiValues.putIfAbsent(
                        field.id,
                        () => <String>[],
                      );
                      if (isSelected) {
                        if (!values.contains(option.value)) {
                          values.add(option.value);
                        }
                      } else {
                        values.remove(option.value);
                      }
                    }),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
        );
      case SearchFormFieldType.hidden:
      case SearchFormFieldType.separator:
      case SearchFormFieldType.unknown:
        return const SizedBox.shrink();
    }
  }

  Widget _fieldTitle(ThemeData theme, SearchFormFieldContract field) {
    return Text(
      _fieldLabel(field),
      style: TextStyleConst.bodyMedium.copyWith(
        fontWeight: FontWeight.w700,
        color: theme.colorScheme.onSurface,
      ),
    );
  }

  String l10nAll(BuildContext context) =>
      AppLocalizations.of(context)!.manifestFilterAll;
}
