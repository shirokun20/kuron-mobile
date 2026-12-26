import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/routing/app_route.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/search/dynamic_form_search_ui.dart';
import 'package:nhasixapp/presentation/search/search_form_contract_adapter.dart';
import 'package:nhasixapp/presentation/widgets/app_scaffold_with_offline.dart';
import 'package:nhasixapp/presentation/widgets/kuron_segmented_toggle.dart';

enum _SearchScope { local, global }

class SearchScreen extends StatefulWidget {
  final String? query;
  final bool returnToHomeOnApply;

  /// Optional injected service (avoids `getIt` lookup during widget tests).
  final RemoteConfigService? remoteConfigService;

  const SearchScreen({
    super.key,
    this.query,
    this.returnToHomeOnApply = false,
    this.remoteConfigService,
  });

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  int _configReloadNonce = 0;
  int _querySeedNonce = 0;
  late String _currentQuery;
  RemoteConfigService? _remoteConfigService;

  @override
  void initState() {
    super.initState();
    _currentQuery = widget.query?.trim() ?? '';
    _remoteConfigService =
        widget.remoteConfigService ??
        (getIt.isRegistered<RemoteConfigService>()
            ? getIt<RemoteConfigService>()
            : null);
  }

  Key _searchUiKey(String sourceId) => ValueKey('search-ui-$sourceId');

  Future<void> _reloadSearchUi(String sourceId) async {
    setState(() {
      _configReloadNonce++;
    });

    context.read<SourceCubit>().refreshSources();

    final l10n = AppLocalizations.of(context)!;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.reloadingSearchFilters)));
  }

  Future<void> _openGlobalSearch() async {
    final trimmed = _currentQuery.trim();
    final location = trimmed.isEmpty
        ? '${AppRoute.globalSearch}?from=local'
        : '${AppRoute.globalSearch}?from=local&q=${Uri.encodeComponent(trimmed)}';
    final result = await context.push<Object?>(location);
    if (!mounted) return;
    if (result is String) {
      setState(() {
        _currentQuery = result;
        _querySeedNonce++;
      });
    } else if (result == true) {
      context.pop(true);
    }
  }

  Widget _buildGlobalHelperLink(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: DesignTokens.spaceMd),
      child: Center(
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            Text(
              l10n.searchNotFoundHere,
              style: TextStyleConst.caption.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            TextButton(
              key: const Key('searchHelperGlobalLink'),
              onPressed: _openGlobalSearch,
              style: TextButton.styleFrom(
                foregroundColor: cs.primary,
                visualDensity: VisualDensity.compact,
                minimumSize: Size.zero,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                '${l10n.globalSearchAllSourcesAction} →',
                style: TextStyleConst.caption.copyWith(
                  color: cs.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return AppScaffoldWithOffline(
      title: l10n.searchTitle,
      actions: [
        IconButton(
          tooltip: l10n.reloadSearchUI,
          onPressed: () => _reloadSearchUi(
            context.read<SourceCubit>().state.activeSource?.id ?? 'nhentai',
          ),
          icon: const Icon(Icons.refresh),
        ),
      ],
      body: BlocBuilder<SourceCubit, SourceState>(
        builder: (context, sourceState) {
          final activeSource = sourceState.activeSource;
          final sourceId = activeSource?.id ?? 'nhentai';
          final sourceLabel = activeSource?.displayName.isNotEmpty == true
              ? activeSource!.displayName
              : sourceId;
          final remoteConfig = _remoteConfigService;
          final canonicalSearchForm = remoteConfig?.getCanonicalSearchForm(
            sourceId,
          );
          final searchForm = remoteConfig?.getSearchFormConfig(sourceId);

          return Column(
            children: [
              KuronSegmentedToggle<_SearchScope>(
                key: const Key('searchScopeToggle'),
                margin: const EdgeInsets.fromLTRB(
                  DesignTokens.spaceMd,
                  DesignTokens.spaceSm,
                  DesignTokens.spaceMd,
                  DesignTokens.spaceXs,
                ),
                items: [
                  KuronSegmentItem(
                    key: const Key('searchScopeLocalTab'),
                    value: _SearchScope.local,
                    label: sourceLabel,
                  ),
                  KuronSegmentItem(
                    key: const Key('searchScopeGlobalTab'),
                    value: _SearchScope.global,
                    label: l10n.allSources,
                  ),
                ],
                selected: _SearchScope.local,
                onSelected: (scope) {
                  if (scope == _SearchScope.global) {
                    _openGlobalSearch();
                  }
                },
              ),
              Expanded(
                child: Builder(
                  builder: (context) {
                    final helperLink = _buildGlobalHelperLink(context);

                    // Priority:
                    // 1) Canonical package-side contract -> DynamicFormSearchUI
                    // 2) Legacy searchForm -> DynamicFormSearchUI
                    // 3) Fallback
                    if (canonicalSearchForm != null) {
                      return DynamicFormSearchUI(
                        key: _searchUiKey(sourceId),
                        config: SearchFormContractAdapter.toSearchFormConfig(
                          canonicalSearchForm,
                        ),
                        sourceId: sourceId,
                        canonicalContract: canonicalSearchForm,
                        reloadSignal: _configReloadNonce,
                        initialQuery: _currentQuery,
                        externalQueryVersion: _querySeedNonce,
                        onQueryChanged: (value) => _currentQuery = value,
                        footer: helperLink,
                      );
                    }

                    if (searchForm != null) {
                      return DynamicFormSearchUI(
                        key: _searchUiKey(sourceId),
                        config: searchForm,
                        sourceId: sourceId,
                        reloadSignal: _configReloadNonce,
                        initialQuery: _currentQuery,
                        externalQueryVersion: _querySeedNonce,
                        onQueryChanged: (value) => _currentQuery = value,
                        footer: helperLink,
                      );
                    }

                    return _buildFallbackUI(sourceId, helperLink);
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildFallbackUI(String sourceId, Widget helperLink) {
    final l10n = AppLocalizations.of(context)!;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.search_off,
              size: 48,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              l10n.searchConfigUnavailable(sourceId),
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(l10n.checkInternetOrReload, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: () => _reloadSearchUi(sourceId),
              icon: const Icon(Icons.refresh),
              label: Text(l10n.retrySearch),
            ),
            helperLink,
          ],
        ),
      ),
    );
  }
}
