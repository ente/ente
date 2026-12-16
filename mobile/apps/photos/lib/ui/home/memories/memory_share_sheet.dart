import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/models/file_load_result.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:photos/ui/viewer/gallery/state/boundary_reporter_mixin.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";

enum MemoryShareSheetAction { shareMemory, shareVideo, shareItems }

class MemoryShareSheetResult {
  final MemoryShareSheetAction action;
  final List<Memory> selectedMemories;

  MemoryShareSheetResult({
    required this.action,
    required List<Memory> selectedMemories,
  }) : selectedMemories = List.unmodifiable(selectedMemories);
}

Future<MemoryShareSheetResult?> showMemoryShareSelectionSheet(
  BuildContext context, {
  required List<Memory> memories,
  required int initialIndex,
  required bool canShareMemoryLink,
}) {
  return showBottomSheetComponent<MemoryShareSheetResult>(
    context: context,
    builder: (_) => _MemoryShareSelectionSheet(
      memories: memories,
      initialIndex: initialIndex,
      canShareMemoryLink: canShareMemoryLink,
    ),
  );
}

class _MemoryShareSelectionSheet extends StatefulWidget {
  final List<Memory> memories;
  final int initialIndex;
  final bool canShareMemoryLink;

  const _MemoryShareSelectionSheet({
    required this.memories,
    required this.initialIndex,
    required this.canShareMemoryLink,
  });

  @override
  State<_MemoryShareSelectionSheet> createState() =>
      _MemoryShareSelectionSheetState();
}

class _MemoryShareSelectionSheetState
    extends State<_MemoryShareSelectionSheet> {
  late final List<Memory> _memories = List.unmodifiable(widget.memories);
  late final _files = _memories
      .map((memory) => memory.file)
      .toList(growable: false);
  late final SelectedFiles _selectedFiles;

  bool get _startsOnLastItem => widget.initialIndex == _memories.length - 1;

  bool get _hasSelection => _selectedFiles.files.isNotEmpty;

  bool get _areAllSelected => _files.every(_selectedFiles.isFileSelected);

  List<Memory> get _orderedSelection => _memories
      .where((memory) => _selectedFiles.isFileSelected(memory.file))
      .toList(growable: false);

  @override
  void initState() {
    super.initState();
    _selectedFiles = SelectedFiles()
      ..selectAll(
        _startsOnLastItem
            ? _files.toSet()
            : {_memories[widget.initialIndex].file},
      )
      ..addListener(_onSelectionChanged);
  }

  @override
  void dispose() {
    _selectedFiles.dispose();
    super.dispose();
  }

  void _onSelectionChanged() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final colors = context.componentColors;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final sheetHeight = math.min(
      screenHeight * _figmaSheetHeightRatio,
      screenHeight - 80,
    );

    return SizedBox(
      height: sheetHeight,
      child: GalleryBoundariesProvider(
        child: BottomSheetComponent(
          // Rebuild the reporter so sheet layout changes refresh the boundary.
          // ignore: prefer_const_constructors
          header: _MemoryShareSheetBoundary(
            position: BoundaryPosition.top,
            child: const _MemoryShareSheetHeader(),
          ),
          showCloseButton: false,
          padding: const EdgeInsets.symmetric(vertical: Spacing.xl),
          borderSide: BorderSide(color: colors.strokeDark),
          content: Expanded(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Spacing.xl),
                  child: _buildSelectionControls(l10n),
                ),
                const SizedBox(height: Spacing.lg),
                Expanded(child: _buildGrid()),
              ],
            ),
          ),
          actions: _buildActions(l10n, maxHeight: sheetHeight / 2),
        ),
      ),
    );
  }

  Widget _buildSelectionControls(StringsLocalizations l10n) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        SelectionSummaryChipComponent(
          key: const ValueKey("memory-share-select-all"),
          label: l10n.selectAll,
          icon: const HugeIcon(
            icon: HugeIcons.strokeRoundedTick02,
            size: IconSizes.small,
          ),
          semanticLabel: l10n.selectAll,
          isSelected: _areAllSelected,
          onTap: _areAllSelected ? null : _selectAll,
        ),
        SelectionSummaryChipComponent(
          key: const ValueKey("memory-share-selected-count"),
          label: l10n.selectedPhotos(count: _selectedFiles.files.length),
          icon: const HugeIcon(
            icon: HugeIcons.strokeRoundedCancel01,
            size: IconSizes.small,
          ),
          semanticLabel: l10n.clearSelection,
          isSelected: _hasSelection,
          onTap: _hasSelection ? _clearSelection : null,
        ),
      ],
    );
  }

  Widget _buildGrid() {
    return GalleryFilesState(
      child: Gallery(
        initialFiles: _files,
        asyncLoader: (_, _, {limit, asc}) async =>
            FileLoadResult(_files, false),
        tagPrefix: "memory_share_gallery",
        selectedFiles: _selectedFiles,
        enableFileGrouping: false,
        inSelectionMode: true,
        showSelectAll: false,
        disablePinnedGroupHeader: true,
        disableVerticalPaddingForScrollbar: true,
        fileToReveal: _startsOnLastItem
            ? null
            : _memories[widget.initialIndex].file,
        footer: const SizedBox.shrink(),
      ),
    );
  }

  List<Widget> _buildActions(
    StringsLocalizations l10n, {
    required double maxHeight,
  }) {
    final canShareVideo = flagService.memoryVideoExportEnabled;
    return [
      _MemoryShareSheetBoundary(
        position: BoundaryPosition.bottom,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (canShareVideo) ...[
                  _buildAction(
                    l10n.shareAsVideo,
                    MemoryShareSheetAction.shareVideo,
                    leading: const HugeIcon(
                      icon: HugeIcons.strokeRoundedVideo01,
                      size: IconSizes.small,
                    ),
                  ),
                  const SizedBox(height: Spacing.md),
                ],
                if (widget.canShareMemoryLink) ...[
                  _buildAction(
                    l10n.shareMemory,
                    MemoryShareSheetAction.shareMemory,
                    variant: canShareVideo
                        ? ButtonComponentVariant.secondary
                        : ButtonComponentVariant.primary,
                    leading: const HugeIcon(
                      icon: HugeIcons.strokeRoundedLink02,
                      size: IconSizes.small,
                    ),
                  ),
                  const SizedBox(height: Spacing.md),
                ],
                _buildAction(
                  l10n.shareItemCount(count: _selectedFiles.files.length),
                  MemoryShareSheetAction.shareItems,
                  variant: canShareVideo || widget.canShareMemoryLink
                      ? ButtonComponentVariant.secondary
                      : ButtonComponentVariant.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    ];
  }

  Widget _buildAction(
    String label,
    MemoryShareSheetAction action, {
    ButtonComponentVariant variant = ButtonComponentVariant.primary,
    Widget? leading,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.xl),
      child: ButtonComponent(
        label: label,
        variant: variant,
        density: ButtonComponentDensity.compact,
        leading: leading,
        isDisabled: !_hasSelection,
        shouldSurfaceExecutionStates: false,
        onTap: _hasSelection ? () => _complete(action) : null,
      ),
    );
  }

  void _clearSelection() => _selectedFiles.clearAll(fireEvent: false);

  void _selectAll() => _selectedFiles.replaceSelection(_files.toSet());

  void _complete(MemoryShareSheetAction action) {
    Navigator.of(context).pop(
      MemoryShareSheetResult(
        action: action,
        selectedMemories: _orderedSelection,
      ),
    );
  }
}

// The reference sheet is 634px on the 812px Share memory viewport.
// Source: https://www.figma.com/design/BuBNPPytxlVnqfmCUW0mgz/Ente-Visual-Design?node-id=18629-312441&m=dev
const double _figmaSheetHeightRatio = 634 / 812;

class _MemoryShareSheetHeader extends StatelessWidget {
  const _MemoryShareSheetHeader();

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final colors = context.componentColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.xl),
      child: SizedBox(
        height: 38,
        child: Row(
          children: [
            Expanded(
              child: Text(
                l10n.shareMemory,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.h1Bold.copyWith(color: colors.textBase),
              ),
            ),
            const SizedBox(width: Spacing.md),
            IconButtonComponent(
              key: const ValueKey("memory-share-close"),
              tooltip: l10n.close,
              variant: IconButtonComponentVariant.circular,
              shouldSurfaceExecutionStates: false,
              icon: const HugeIcon(
                icon: HugeIcons.strokeRoundedCancel01,
                size: IconSizes.small,
              ),
              onTap: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }
}

class _MemoryShareSheetBoundary extends StatefulWidget {
  final BoundaryPosition position;
  final Widget child;

  const _MemoryShareSheetBoundary({
    required this.position,
    required this.child,
  });

  @override
  State<_MemoryShareSheetBoundary> createState() =>
      _MemoryShareSheetBoundaryState();
}

class _MemoryShareSheetBoundaryState extends State<_MemoryShareSheetBoundary>
    with BoundaryReporter {
  @override
  Widget build(BuildContext context) {
    return boundaryWidget(position: widget.position, child: widget.child);
  }
}
