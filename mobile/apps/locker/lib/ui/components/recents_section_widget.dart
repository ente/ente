import 'dart:async';

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/services.dart';
import "package:locker/extensions/collection_extension.dart";
import "package:locker/models/selected_files.dart";
import 'package:locker/services/collections/models/collection.dart';
import 'package:locker/services/files/sync/models/file.dart';
import "package:locker/ui/components/empty_state_widget.dart";
import 'package:locker/ui/components/item_list_view.dart';
import 'package:locker/ui/pages/all_collections_page.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

class RecentsSectionWidget extends StatefulWidget {
  final List<Collection> collections;
  final List<EnteFile> recentFiles;
  final Future<Map<int, Set<int>>> Function() loadCollectionIDsByFileID;
  final SelectedFiles? selectedFiles;
  final ValueNotifier<List<EnteFile>>? displayedFilesNotifier;

  const RecentsSectionWidget({
    super.key,
    required this.collections,
    required this.recentFiles,
    required this.loadCollectionIDsByFileID,
    this.selectedFiles,
    this.displayedFilesNotifier,
  });

  @override
  State<RecentsSectionWidget> createState() => _RecentsSectionWidgetState();
}

class _RecentsSectionWidgetState extends State<RecentsSectionWidget> {
  final _logger = Logger('RecentsSectionWidget');
  final _selectedCollectionIds = <int>{};
  Set<int> _appliedCollectionIds = {};
  int _filtersComputationId = 0;
  late List<EnteFile> _displayedFiles;
  late List<Collection> _orderedCollections;

  @override
  void initState() {
    super.initState();
    _showAllFiles();
  }

  @override
  void didUpdateWidget(RecentsSectionWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collections != widget.collections &&
        _selectedCollectionIds.isNotEmpty) {
      final currentIds = widget.collections.map((c) => c.id).toSet();
      _selectedCollectionIds.retainAll(currentIds);
      _appliedCollectionIds.retainAll(currentIds);
      _orderedCollections = _orderedCollections
          .where((c) => currentIds.contains(c.id))
          .toList();
    }
    if (oldWidget.recentFiles != widget.recentFiles ||
        oldWidget.collections != widget.collections) {
      _updateFilteredFiles();
    }
  }

  @override
  Widget build(BuildContext context) {
    final filterChipsRow = _buildFilterChipsRow();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (filterChipsRow != null) ...[
          filterChipsRow,
          const SizedBox(height: 16),
        ],
        _buildRecentsTable(context),
      ],
    );
  }

  Widget? _buildFilterChipsRow() {
    if (_orderedCollections.isEmpty) {
      return null;
    }

    return _FilterChipsRow(
      chips: _buildFilterChipModels(context, _orderedCollections),
      onFilterIconTapped: () => _showFilterBottomSheet(context),
    );
  }

  void _showFilterBottomSheet(BuildContext context) {
    final navigator = Navigator.of(context);

    showBottomSheetComponent<void>(
      context: context,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setBottomSheetState) {
            return _FilterBottomSheet(
              chips: _buildFilterChipModels(
                context,
                _orderedCollections,
                afterTap: () => setBottomSheetState(() {}),
              ),
              onSeeAllCollections: () {
                navigator.pop();
                navigator.push(
                  MaterialPageRoute(
                    builder: (context) => const AllCollectionsPage(),
                  ),
                );
              },
              onClearAllFilters: () {
                _clearAllFilters();
                setBottomSheetState(() {});
              },
            );
          },
        );
      },
    );
  }

  List<_FilterChipViewModel> _buildFilterChipModels(
    BuildContext context,
    List<Collection> collections, {
    VoidCallback? afterTap,
  }) {
    return collections
        .map(
          (collection) => _FilterChipViewModel(
            key: 'c_${collection.id}',
            label: _collectionLabel(context, collection),
            isSelected: _appliedCollectionIds.contains(collection.id),
            onTap: () async {
              await _onCollectionSelected(collection.id);
              if (context.mounted) {
                afterTap?.call();
              }
            },
          ),
        )
        .toList();
  }

  Widget _buildRecentsTable(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      switchInCurve: Curves.easeInOutExpo,
      switchOutCurve: Curves.easeInOutExpo,
      layoutBuilder: (currentChild, previousChildren) {
        return Stack(
          alignment: Alignment.topCenter,
          children: <Widget>[...previousChildren, ?currentChild],
        );
      },
      child: _displayedFiles.isEmpty
          ? EmptyStateWidget(
              key: const ValueKey('empty_state'),
              assetPath: "assets/empty_state.png",
              subtitle: context.strings.noItemsMatchSelectedFilters,
            )
          : ItemListView(
              key: const ValueKey('items_list'),
              files: _displayedFiles,
              selectedFiles: widget.selectedFiles,
            ),
    );
  }

  Future<void> _onCollectionSelected(int collectionId) async {
    if (!mounted || !widget.collections.any((c) => c.id == collectionId)) {
      return;
    }
    unawaited(HapticFeedback.lightImpact());
    if (!_selectedCollectionIds.remove(collectionId)) {
      _selectedCollectionIds.add(collectionId);
    }
    await _updateFilteredFiles();
  }

  void _clearAllFilters() {
    if (!mounted) {
      return;
    }
    unawaited(HapticFeedback.lightImpact());
    _selectedCollectionIds.clear();
    _updateFilteredFiles();
  }

  Future<void> _updateFilteredFiles() async {
    final computationId = ++_filtersComputationId;
    if (_selectedCollectionIds.isEmpty) {
      setState(_showAllFiles);
      return;
    }

    final Map<int, Set<int>> collectionIDsByFileID;
    try {
      collectionIDsByFileID = await widget.loadCollectionIDsByFileID();
    } catch (error, stack) {
      _logger.warning('Failed to load collection membership', error, stack);
      if (mounted && computationId == _filtersComputationId) {
        _selectedCollectionIds
          ..clear()
          ..addAll(_appliedCollectionIds);
      }
      return;
    }
    if (!mounted || computationId != _filtersComputationId) {
      return;
    }

    final collectionsById = {for (final c in widget.collections) c.id: c};
    final availableIds = <int>{};
    final filteredFiles = <EnteFile>[];
    for (final file in widget.recentFiles) {
      final ids = collectionIDsByFileID[file.uploadedFileID];
      if (ids != null && ids.containsAll(_selectedCollectionIds)) {
        filteredFiles.add(file);
        availableIds.addAll(ids);
      }
    }
    setState(() {
      _appliedCollectionIds = _selectedCollectionIds.toSet();
      _displayedFiles = filteredFiles;
      _orderedCollections = [
        for (final id in _selectedCollectionIds) ?collectionsById[id],
        for (final collection in widget.collections)
          if (availableIds.contains(collection.id) &&
              !_selectedCollectionIds.contains(collection.id))
            collection,
      ];
    });
    _notifyAfterFrame();
  }

  void _showAllFiles() {
    _appliedCollectionIds = {};
    _displayedFiles = widget.recentFiles;
    _orderedCollections = widget.collections;
    _notifyAfterFrame();
  }

  void _notifyAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.displayedFilesNotifier?.value = _displayedFiles;
      }
    });
  }

  String _collectionLabel(BuildContext context, Collection collection) {
    final name = collection.displayName?.trim();
    if (name == null || name.isEmpty) {
      return context.strings.untitled;
    }
    return name;
  }
}

class _FilterChipViewModel {
  const _FilterChipViewModel({
    required this.key,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  final String key;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;
}

class _FilterChipsRow extends StatelessWidget {
  const _FilterChipsRow({
    required this.chips,
    required this.onFilterIconTapped,
  });

  final List<_FilterChipViewModel> chips;
  final VoidCallback onFilterIconTapped;

  @override
  Widget build(BuildContext context) {
    final listKey = chips.map((chip) => chip.key).join('-');

    return Row(
      children: [
        IconButtonComponent(
          icon: const HugeIcon(icon: HugeIcons.strokeRoundedFilterHorizontal),
          variant: IconButtonComponentVariant.primary,
          shouldSurfaceExecutionStates: false,
          tooltip: context.strings.filters,
          onTap: onFilterIconTapped,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                return AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  child: SizedBox(
                    key: ValueKey(listKey),
                    width: constraints.maxWidth,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.only(right: 24),
                      child: Row(
                        children: chips.map((chip) {
                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            margin: const EdgeInsets.only(right: 8),
                            child: TagChipComponent(
                              label: chip.label,
                              state: chip.isSelected
                                  ? TagChipComponentState.selected
                                  : TagChipComponentState.unselected,
                              onTap: chip.onTap,
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _FilterBottomSheet extends StatelessWidget {
  const _FilterBottomSheet({
    required this.chips,
    required this.onSeeAllCollections,
    required this.onClearAllFilters,
  });

  final List<_FilterChipViewModel> chips;
  final VoidCallback onSeeAllCollections;
  final VoidCallback onClearAllFilters;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              _ActionPillButton(
                label: context.strings.seeAllCollections,
                onTap: onSeeAllCollections,
                colors: colors,
              ),
              const Spacer(),
              _ActionPillButton(
                label: context.strings.clearAllFilters,
                onTap: onClearAllFilters,
                colors: colors,
              ),
            ],
          ),
        ),
        BottomSheetComponent(
          title: context.strings.filters,
          content: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: chips.map((chip) {
                    return TagChipComponent(
                      label: chip.label,
                      state: chip.isSelected
                          ? TagChipComponentState.selected
                          : TagChipComponentState.unselected,
                      onTap: chip.onTap,
                    );
                  }).toList(),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ActionPillButton extends StatelessWidget {
  const _ActionPillButton({
    required this.label,
    required this.onTap,
    required this.colors,
  });

  final String label;
  final VoidCallback onTap;
  final ColorTokens colors;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: colors.fillLight,
          borderRadius: BorderRadius.circular(50),
          border: Border.all(color: colors.strokeFaint, width: 1),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
        child: Text(label, style: TextStyles.body),
      ),
    );
  }
}
