import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart' show Content;
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/routing/app_router.dart';
import 'package:nhasixapp/domain/entities/video_rail_section.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/source_directory/source_directory_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source_directory/source_directory_state.dart';
import 'package:nhasixapp/presentation/widgets/app_main_drawer_widget.dart';
import 'package:nhasixapp/presentation/widgets/app_scaffold_with_offline.dart';
import 'package:nhasixapp/presentation/widgets/error_widget.dart';
import 'package:nhasixapp/presentation/widgets/highlighted_text_widget.dart';
import 'package:nhasixapp/presentation/widgets/kuro_mascot.dart';
import 'package:nhasixapp/presentation/widgets/progress_indicator_widget.dart';
import 'package:nhasixapp/presentation/widgets/progressive_image_widget.dart';
import 'package:nhasixapp/presentation/widgets/shimmer_loading_widgets.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

/// Searchable side-menu directory list (`ui.directory`).
///
/// The [SourceDirectoryCubit] is owned by the route (see `AppRoute` +
/// `AppRouter.sourceDirectory`): this screen only reads it, so rebuilds
/// never recreate the cubit.
///
/// Modes (from [DirectorySpec.mode]):
/// * `azIndex` — full A–Z fetch with grouped text rows + alphabet scrubber.
/// * `letter` — per-letter fetch with a letter chip strip.
/// * `paginated` — card grid with load-more + explicit server search.
class SourceDirectoryScreen extends StatelessWidget {
  const SourceDirectoryScreen({required this.spec, super.key});

  final DirectorySpec spec;

  @override
  Widget build(BuildContext context) {
    final title = spec.title.trim().isEmpty
        ? AppLocalizations.of(context)!.directoryTitle
        : spec.title.trim();
    return AppScaffoldWithOffline(
      title: title,
      drawer: AppMainDrawerWidget(context: context),
      appBar: AppBar(title: Text(title), centerTitle: true),
      body: _SourceDirectoryBody(spec: spec),
    );
  }
}

class _SourceDirectoryBody extends StatefulWidget {
  const _SourceDirectoryBody({required this.spec});

  final DirectorySpec spec;

  @override
  State<_SourceDirectoryBody> createState() => _SourceDirectoryBodyState();
}

class _SourceDirectoryBodyState extends State<_SourceDirectoryBody> {
  final ListController _listController = ListController();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
  }

  void _onSearchChanged() {
    if (!mounted) return;
    context.read<SourceDirectoryCubit>().setSearchQuery(_searchController.text);
  }

  @override
  void dispose() {
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose();
    _listController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SourceDirectoryCubit, SourceDirectoryState>(
      builder: (context, state) {
        final l10n = AppLocalizations.of(context)!;
        if (state.isLoading && state.items.isEmpty) {
          return const _DirectoryShimmer();
        }
        if (state.errorMessage != null && state.items.isEmpty) {
          return Center(
            child: AppErrorWidget(
              title: l10n.directoryEmpty,
              message: state.errorMessage!,
              onRetry: () => context.read<SourceDirectoryCubit>().refresh(),
            ),
          );
        }
        final isCard = widget.spec.layout == 'card';
        return Column(
          children: [
            _SearchBar(
              controller: _searchController,
              focusNode: _searchFocusNode,
              hintText: l10n.searchHint,
              resultCount: state.filteredItems.length,
              showCount: _searchController.text.isNotEmpty,
              onClear: _searchController.clear,
            ),
            // In-flight feedback while rows stay visible (letter switch
            // with cached rows, server search, load-more tail).
            if ((state.isLoading || state.isLoadingMore) &&
                state.items.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
            if (widget.spec.isLetterMode)
              _LetterStrip(
                letters: widget.spec.letters,
                selected: state.selectedLetter,
                onSelect: (letter) =>
                    context.read<SourceDirectoryCubit>().selectLetter(letter),
              ),
            Expanded(
              child: isCard
                  ? _CardGrid(
                      state: state,
                      spec: widget.spec,
                      scrollController: _scrollController,
                    )
                  : _TextList(
                      state: state,
                      spec: widget.spec,
                      scrollController: _scrollController,
                      listController: _listController,
                      searchQuery: _searchController.text,
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _SearchBar extends StatelessWidget {
  const _SearchBar({
    required this.controller,
    required this.focusNode,
    required this.hintText,
    required this.resultCount,
    required this.showCount,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final int resultCount;
  final bool showCount;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(DesignTokens.radius2xl + 8),
              border: Border.all(
                color: colorScheme.outlineVariant.withValues(alpha: 0.3),
              ),
            ),
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              style: TextStyleConst.bodyLarge.copyWith(
                color: colorScheme.onSurface,
              ),
              decoration: InputDecoration(
                hintText: hintText,
                hintStyle: TextStyleConst.bodyLarge.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: colorScheme.onSurfaceVariant,
                ),
                suffixIcon: controller.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        onPressed: onClear,
                      )
                    : null,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
              ),
            ),
          ),
          if (showCount)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.filter_list_rounded,
                      size: 14,
                      color: colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '$resultCount',
                      style: TextStyleConst.labelMedium.copyWith(
                        color: colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _LetterStrip extends StatelessWidget {
  const _LetterStrip({
    required this.letters,
    required this.selected,
    required this.onSelect,
  });

  final List<String> letters;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        itemCount: letters.length,
        separatorBuilder: (_, _) => const SizedBox(width: DesignTokens.spaceSm),
        itemBuilder: (context, index) {
          final letter = letters[index];
          final isSelected = letter == selected;
          return ChoiceChip(
            label: Text(letter),
            selected: isSelected,
            onSelected: (_) => onSelect(letter),
            selectedColor: colorScheme.primary.withValues(alpha: 0.2),
            labelStyle: TextStyleConst.labelMedium.copyWith(
              color: isSelected
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          );
        },
      ),
    );
  }
}

class _TextListItem {
  const _TextListItem({this.isHeader = false, this.section, this.content});

  final bool isHeader;
  final String? section;
  final Content? content;
}

class _TextList extends StatelessWidget {
  const _TextList({
    required this.state,
    required this.spec,
    required this.scrollController,
    required this.listController,
    required this.searchQuery,
  });

  final SourceDirectoryState state;
  final DirectorySpec spec;
  final ScrollController scrollController;
  final ListController listController;
  final String searchQuery;

  Map<String, List<Content>> _grouped() {
    final sections = <String, List<Content>>{};
    for (final item in state.filteredItems) {
      final title = item.title.trim().toUpperCase();
      String section;
      if (title.startsWith('-')) {
        section = '-';
      } else if (title.isNotEmpty && RegExp(r'^[0-9]').hasMatch(title)) {
        section = '#';
      } else if (title.isNotEmpty && RegExp(r'^[A-Z]').hasMatch(title[0])) {
        section = title[0];
      } else {
        section = '#';
      }
      (sections[section] ??= []).add(item);
    }
    return sections;
  }

  @override
  Widget build(BuildContext context) {
    if (state.isLoadingMore && state.filteredItems.isEmpty) {
      return const Center(child: AppProgressIndicator());
    }
    if (state.filteredItems.isEmpty) {
      return _EmptyView(
        query: searchQuery,
        onServerSearch: spec.isPaginatedMode && searchQuery.trim().isNotEmpty
            ? () => context.read<SourceDirectoryCubit>().searchOnServer(
                searchQuery,
              )
            : null,
      );
    }

    // Letter mode with an explicit server order: keep fetch order, no
    // client-side A–Z regrouping.
    if (spec.isLetterMode) {
      return RefreshIndicator(
        onRefresh: () => context.read<SourceDirectoryCubit>().refresh(),
        child: ListView.builder(
          controller: scrollController,
          padding: const EdgeInsets.only(bottom: 16),
          itemCount: state.filteredItems.length,
          itemBuilder: (context, index) {
            final item = state.filteredItems[index];
            return _DirectoryTextTile(
              content: item,
              searchQuery: searchQuery,
              sourceId: spec.sourceId,
            );
          },
        ),
      );
    }

    final grouped = _grouped();
    final orderedSections = [
      ..._TextList._azOrder,
      ...List.generate(26, (i) => String.fromCharCode(65 + i)),
    ].where((s) => (grouped[s] ?? []).isNotEmpty).toList();
    final flat = <_TextListItem>[];
    for (final section in orderedSections) {
      flat.add(_TextListItem(isHeader: true, section: section));
      for (final item in grouped[section]!) {
        flat.add(_TextListItem(content: item));
      }
    }

    void scrollTo(String section) {
      final index = flat.indexWhere((e) => e.isHeader && e.section == section);
      if (index < 0) return;
      listController.animateToItem(
        index: index,
        scrollController: scrollController,
        alignment: 0,
        duration: (_) => DesignTokens.durationNormal,
        curve: (_) => Curves.easeInOut,
      );
      HapticFeedback.selectionClick();
    }

    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: () => context.read<SourceDirectoryCubit>().refresh(),
          child: SuperListView.builder(
            controller: scrollController,
            listController: listController,
            padding: const EdgeInsets.only(right: 36, bottom: 16),
            itemCount: flat.length,
            itemBuilder: (context, index) {
              final entry = flat[index];
              if (entry.isHeader) {
                return _SectionHeader(
                  letter: entry.section!,
                  count: grouped[entry.section!]!.length,
                );
              }
              return _DirectoryTextTile(
                content: entry.content!,
                searchQuery: searchQuery,
                sourceId: spec.sourceId,
              );
            },
          ),
        ),
        if (searchQuery.isEmpty)
          Positioned(
            right: 2,
            top: 8,
            bottom: 8,
            child: _AlphabetNavigator(
              sections: orderedSections,
              onSectionTap: scrollTo,
            ),
          ),
      ],
    );
  }

  static const List<String> _azOrder = ['-', '#'];
}

class _CardGrid extends StatelessWidget {
  const _CardGrid({
    required this.state,
    required this.spec,
    required this.scrollController,
  });

  final SourceDirectoryState state;
  final DirectorySpec spec;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context) {
    if (state.filteredItems.isEmpty &&
        !state.isLoading &&
        !state.isLoadingMore) {
      return _EmptyView(
        query: state.searchQuery,
        onServerSearch: state.searchQuery.trim().isNotEmpty
            ? () => context.read<SourceDirectoryCubit>().searchOnServer(
                state.searchQuery,
              )
            : null,
      );
    }
    return RefreshIndicator(
      onRefresh: () => context.read<SourceDirectoryCubit>().refresh(),
      child: CustomScrollView(
        controller: scrollController,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: DesignTokens.spaceSm,
                crossAxisSpacing: DesignTokens.spaceSm,
                childAspectRatio: 0.62,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  if (index == state.filteredItems.length) {
                    return const Center(child: AppProgressIndicator());
                  }
                  final item = state.filteredItems[index];
                  return _DirectoryCard(
                    content: item,
                    searchQuery: state.searchQuery,
                    sourceId: spec.sourceId,
                  );
                },
                childCount:
                    state.filteredItems.length + (state.isLoadingMore ? 1 : 0),
              ),
            ),
          ),
          if (state.hasNextPage && !state.isLoadingMore)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Center(
                  child: FilledButton.tonal(
                    onPressed: () =>
                        context.read<SourceDirectoryCubit>().loadMore(),
                    child: Text(
                      AppLocalizations.of(context)!.directoryLoadMore,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DirectoryTextTile extends StatelessWidget {
  const _DirectoryTextTile({
    required this.content,
    required this.searchQuery,
    required this.sourceId,
  });

  final Content content;
  final String searchQuery;
  final String sourceId;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Material(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
        child: InkWell(
          onTap: () => AppRouter.goToContentDetail(
            context,
            content.id,
            sourceId: sourceId,
            content: content,
          ),
          borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
          splashColor: colorScheme.primary.withValues(alpha: 0.08),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
              border: Border.all(
                color: colorScheme.outlineVariant.withValues(alpha: 0.2),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: HighlightedText(
                    text: content.title,
                    highlight: searchQuery,
                    style: TextStyleConst.bodyMedium.copyWith(
                      color: colorScheme.onSurface,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DirectoryCard extends StatelessWidget {
  const _DirectoryCard({
    required this.content,
    required this.searchQuery,
    required this.sourceId,
  });

  final Content content;
  final String searchQuery;
  final String sourceId;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => AppRouter.goToContentDetail(
        context,
        content.id,
        sourceId: sourceId,
        content: content,
      ),
      borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
          border: Border.all(
            color: colorScheme.outlineVariant.withValues(alpha: 0.2),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(12),
                ),
                child: content.coverUrl.isEmpty
                    ? Container(
                        color: colorScheme.surfaceContainerHighest,
                        child: Icon(
                          Icons.broken_image_outlined,
                          color: colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.5,
                          ),
                        ),
                      )
                    : ProgressiveImageWidget(
                        networkUrl: content.coverUrl,
                        fit: BoxFit.cover,
                        memCacheWidth: 400,
                        memCacheHeight: 600,
                        placeholder: const KuroThumbPlaceholder(),
                        errorWidget: Container(
                          color: colorScheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.broken_image_outlined,
                            color: colorScheme.onSurfaceVariant.withValues(
                              alpha: 0.5,
                            ),
                          ),
                        ),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(6),
              child: HighlightedText(
                text: content.title,
                highlight: searchQuery,
                style: TextStyleConst.labelSmall.copyWith(
                  color: colorScheme.onSurface,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.letter, required this.count});

  final String letter;
  final int count;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
            ),
            child: Center(
              child: Text(
                letter,
                style: TextStyleConst.headingSmall.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Container(
            width: 60,
            height: 2,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  colorScheme.primary.withValues(alpha: 0.5),
                  colorScheme.primary.withValues(alpha: 0.0),
                ],
              ),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            l10n.nItems(count),
            style: TextStyleConst.labelSmall.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _AlphabetNavigator extends StatelessWidget {
  const _AlphabetNavigator({
    required this.sections,
    required this.onSectionTap,
  });

  final List<String> sections;
  final ValueChanged<String> onSectionTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          width: 30,
          padding: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(DesignTokens.radiusXl),
            border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.3),
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: sections
                .map(
                  (section) => GestureDetector(
                    onTap: () => onSectionTap(section),
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      height: 18,
                      child: Center(
                        child: Text(
                          section,
                          style: TextStyleConst.labelSmall.copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.bold,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
        ),
      ),
    );
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView({required this.query, required this.onServerSearch});

  final String query;
  final VoidCallback? onServerSearch;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.search_off_rounded,
            size: 48,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            query.trim().isEmpty
                ? l10n.directoryEmpty
                : l10n.noResultsForQuery(query),
            style: TextStyleConst.bodyLarge.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          if (onServerSearch != null) ...[
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: onServerSearch,
              icon: const Icon(Icons.cloud_outlined, size: 18),
              label: Text(l10n.directorySearchOnServer),
            ),
          ],
        ],
      ),
    );
  }
}

class _DirectoryShimmer extends StatelessWidget {
  const _DirectoryShimmer();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: BaseShimmer(
            child: Container(
              height: 52,
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(28),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: 12,
            itemBuilder: (context, _) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: BaseShimmer(
                child: Container(
                  height: 56,
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
