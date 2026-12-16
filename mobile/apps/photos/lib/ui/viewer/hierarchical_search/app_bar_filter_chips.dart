import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/models/search/hierarchical/hierarchical_search_filter.dart";
import "package:photos/ui/viewer/gallery/state/inherited_search_filter_data.dart";
import "package:photos/ui/viewer/gallery/state/search_filter_data_provider.dart";
import "package:photos/ui/viewer/hierarchical_search/chip_widgets/hierarchical_filter_chip.dart";
import "package:photos/ui/viewer/hierarchical_search/filter_options_bottom_sheet.dart";
import "package:photos/utils/hierarchical_search_util.dart";

class AppBarFilterChips extends StatefulWidget {
  const AppBarFilterChips({super.key, this.animateRecommendations = false});

  final bool animateRecommendations;

  static const bottomPadding = 8.0;

  static double chipHeight(BuildContext context) {
    return FilterChipComponent.heightForTextScale(context);
  }

  static double preferredHeight(BuildContext context) {
    return chipHeight(context) + bottomPadding;
  }

  static double appBarHeight(BuildContext context) {
    return kToolbarHeight + preferredHeight(context);
  }

  @override
  State<AppBarFilterChips> createState() => _AppBarFilterChipsState();
}

class _AppBarFilterChipsState extends State<AppBarFilterChips> {
  var _filterChipKeys = <HierarchicalSearchFilter, GlobalKey>{};
  List<HierarchicalSearchFilter> _previousRecommendations = const [];
  SearchFilterDataProvider? _searchFilterDataProvider;
  HierarchicalSearchFilter? _filterToRevealAfterApply;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inheritedSearchFilterData = InheritedSearchFilterData.of(context);
    assert(
      inheritedSearchFilterData.isHierarchicalSearchable,
      "Do not use this widget if gallery is not hierarchical searchable",
    );
    final searchFilterDataProvider =
        inheritedSearchFilterData.searchFilterDataProvider!;
    if (_searchFilterDataProvider == searchFilterDataProvider) {
      return;
    }
    _searchFilterDataProvider?.removeListener(
      fromApplied: true,
      listener: _onFiltersUpdate,
    );
    _searchFilterDataProvider?.removeListener(
      fromRecommended: true,
      listener: _onFiltersUpdate,
    );
    _searchFilterDataProvider = searchFilterDataProvider;
    searchFilterDataProvider.addListener(
      toApplied: true,
      listener: _onFiltersUpdate,
    );
    searchFilterDataProvider.addListener(
      toRecommended: true,
      listener: _onFiltersUpdate,
    );
  }

  @override
  void dispose() {
    _searchFilterDataProvider?.removeListener(
      fromApplied: true,
      listener: _onFiltersUpdate,
    );
    _searchFilterDataProvider?.removeListener(
      fromRecommended: true,
      listener: _onFiltersUpdate,
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final searchFilterDataProvider = _searchFilterDataProvider!;
    final appliedFilters = searchFilterDataProvider.appliedFilters;
    final recommendations = getRecommendedFiltersForAppBar(
      searchFilterDataProvider,
    );
    final oldKeys = _filterChipKeys;
    _filterChipKeys = {
      for (final filter in [...appliedFilters, ...recommendations])
        filter:
            oldKeys.remove(filter) ??
            oldKeys.remove(
              _previousRecommendations
                  .where(
                    (previous) =>
                        oldKeys.containsKey(previous) &&
                        filter.isSameFilter(previous),
                  )
                  .firstOrNull,
            ) ??
            GlobalKey(),
    };
    _previousRecommendations = recommendations;
    final hasFilters = appliedFilters.isNotEmpty || recommendations.isNotEmpty;
    if (!hasFilters && !widget.animateRecommendations) {
      return const SizedBox.shrink();
    }

    final chipHeight = AppBarFilterChips.chipHeight(context);
    final chips = Padding(
      padding: const EdgeInsets.only(bottom: AppBarFilterChips.bottomPadding),
      child: SizedBox(
        width: double.infinity,
        height: chipHeight,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              if (hasFilters)
                _buildAllFiltersButton(
                  context,
                  searchFilterDataProvider,
                  chipHeight,
                ),
              for (final filter in appliedFilters)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: _buildFilterChip(filter),
                ),
              for (final filter in recommendations)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: _buildFilterChip(filter),
                ),
            ],
          ),
        ),
      ),
    );
    return widget.animateRecommendations
        ? AnimatedOpacity(
            opacity: hasFilters ? 1 : 0,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.easeInOut,
            child: chips,
          )
        : chips;
  }

  Widget _buildAllFiltersButton(
    BuildContext context,
    SearchFilterDataProvider searchFilterDataProvider,
    double chipHeight,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: SizedBox(
        height: chipHeight,
        child: Center(
          child: IconButtonComponent(
            icon: const HugeIcon(
              icon: HugeIcons.strokeRoundedMenu08,
              size: IconSizes.small,
            ),
            variant: IconButtonComponentVariant.primary,
            shouldSurfaceExecutionStates: false,
            tooltip: context.strings.filter,
            onTap: () => showBottomSheetComponent(
              context: context,
              builder: (_) =>
                  FilterOptionsBottomSheet(searchFilterDataProvider),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterChip(HierarchicalSearchFilter filter) {
    return KeyedSubtree(
      key: _filterChipKeys[filter]!,
      child: HierarchicalFilterChip(
        filter: filter,
        apply: () => _applyFilter(filter),
        remove: () => _removeFilter(filter),
      ),
    );
  }

  void _applyFilter(HierarchicalSearchFilter filter) {
    _filterToRevealAfterApply = filter;
    _searchFilterDataProvider!.applyFilters([filter]);
  }

  void _removeFilter(HierarchicalSearchFilter filter) {
    _searchFilterDataProvider!.removeAppliedFilters([filter]);
  }

  void _onFiltersUpdate() {
    setState(() {});
    _revealPendingAppliedFilter();
  }

  void _revealPendingAppliedFilter() {
    final filter = _filterToRevealAfterApply;
    if (filter == null) {
      return;
    }
    if (!_searchFilterDataProvider!.appliedFilters.contains(filter)) {
      return;
    }

    _filterToRevealAfterApply = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final chipContext = _filterChipKeys[filter]?.currentContext;
      if (chipContext == null) {
        return;
      }
      Scrollable.ensureVisible(
        chipContext,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }
}
