import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart" show ValueListenable;
import "package:flutter/gestures.dart" show Drag;
import "package:flutter/rendering.dart" show ScrollDirection;
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";

class SelectionSheetAction {
  const SelectionSheetAction({
    required this.labelText,
    required this.onTap,
    this.onLongPress,
    this.hugeIcon,
    this.iconWidget,
    this.shouldShow = true,
    this.isCritical = false,
    this.gridOrder,
    this.key,
  }) : assert(hugeIcon != null || iconWidget != null);

  final String labelText;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final List<List<dynamic>>? hugeIcon;
  final Widget? iconWidget;
  final bool shouldShow;
  final bool isCritical;
  final int? gridOrder;
  final Key? key;
}

class SelectionActionSheet extends StatefulWidget {
  const SelectionActionSheet({
    required this.actions,
    required this.selectionControls,
    this.backgroundColor,
    this.backgroundScrollController,
    super.key,
  });

  final List<SelectionSheetAction> actions;
  final Widget selectionControls;
  final Color? backgroundColor;
  final ScrollController? backgroundScrollController;

  @override
  State<SelectionActionSheet> createState() => _SelectionActionSheetState();
}

class _SelectionActionSheetState extends State<SelectionActionSheet> {
  final _sheetController = DraggableScrollableController();
  final _railController = _RailController();
  InheritedGalleryBoundaries? _boundaries;
  ScrollController? _galleryController;
  ValueNotifier<bool>? _galleryScrolling;
  ValueListenable<bool>? _gallerySwipeActive;
  ScrollController? _actionsController;
  double? _minHeight;
  double? _railStartOffset;
  double _railPageExtent = 0;
  int _railTileCount = 0;
  double _minExtent = 0;
  double _maxExtent = 1;
  bool _isCollapsing = false;

  static const _duration = Motion.slow;

  double get _reveal =>
      const Interval(0.15, 1, curve: Curves.easeOutCubic).transform(_expansion);

  double get _conceal =>
      const Interval(0, 0.3, curve: Curves.easeOutCubic).transform(_expansion);

  double get _expansion {
    if (_maxExtent <= _minExtent) return 1;
    if (!_sheetController.isAttached) return 0;
    return ((_sheetController.size - _minExtent) / (_maxExtent - _minExtent))
        .clamp(0.0, 1.0);
  }

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final boundaries = GalleryBoundariesProvider.of(context);
    if (_boundaries != boundaries ||
        _galleryController !=
            (widget.backgroundScrollController ??
                boundaries?.scrollControllerNotifier.value)) {
      _boundaries?.scrollControllerNotifier.removeListener(_bindGallery);
      _boundaries = boundaries;
      _boundaries?.scrollControllerNotifier.addListener(_bindGallery);
      _bindGallery();
    }
  }

  @override
  void didUpdateWidget(covariant SelectionActionSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.backgroundScrollController !=
        widget.backgroundScrollController) {
      _bindGallery();
    }
  }

  void _bindGallery() {
    _galleryController?.removeListener(_onGalleryScroll);
    _galleryScrolling?.removeListener(_onGalleryActivityChanged);
    _gallerySwipeActive?.removeListener(_onGalleryActivityChanged);
    _galleryController =
        widget.backgroundScrollController ??
        _boundaries?.scrollControllerNotifier.value;
    _galleryController?.addListener(_onGalleryScroll);
    _galleryScrolling = _galleryController?.positions.length == 1
        ? _galleryController!.position.isScrollingNotifier
        : null;
    _galleryScrolling?.addListener(_onGalleryActivityChanged);
    _gallerySwipeActive = _boundaries?.swipeActiveNotifier;
    _gallerySwipeActive?.addListener(_onGalleryActivityChanged);
    _isCollapsing = false;
  }

  void _onGalleryScroll() {
    if (_galleryController?.positions.length != 1) return;
    if (_galleryScrolling != _galleryController!.position.isScrollingNotifier ||
        _gallerySwipeActive != _boundaries?.swipeActiveNotifier) {
      _bindGallery();
    }
    if (_isCollapsing ||
        !_sheetController.isAttached ||
        (_galleryController!.position.userScrollDirection ==
                ScrollDirection.idle &&
            !(_gallerySwipeActive?.value ?? false)) ||
        _sheetController.size <= _minExtent + 0.001) {
      return;
    }
    _isCollapsing = true;
    unawaited(_moveTo(_minExtent));
  }

  void _onGalleryActivityChanged() {
    if (!(_galleryScrolling?.value ?? false) &&
        !(_gallerySwipeActive?.value ?? false)) {
      _isCollapsing = false;
    }
  }

  void _toggleSheet() {
    if (!_sheetController.isAttached) return;
    unawaited(
      _moveTo(
        _sheetController.size >= _maxExtent - 0.001 ? _minExtent : _maxExtent,
      ),
    );
  }

  Future<void> _moveTo(double extent) async {
    if (!_sheetController.isAttached) return;
    if (extent == _minExtent && (_actionsController?.hasClients ?? false)) {
      _actionsController!.jumpTo(0);
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _sheetController.jumpTo(extent);
    } else {
      await _sheetController.animateTo(
        extent,
        duration: _duration,
        curve: const Cubic(0.22, 1, 0.36, 1),
      );
    }
  }

  void _onSheetChanged() {
    if (!_sheetController.isAttached ||
        _sheetController.size <= _minExtent + 0.001) {
      if (_railStartOffset != null) _settleRail();
      _railStartOffset = null;
      return;
    }
    if (!_railController.hasClients) return;
    _railStartOffset ??= math.max(0.0, _railController.offset);
    final offset =
        _railStartOffset! *
        (1 -
            const Interval(
              0.15,
              0.3,
              curve: Curves.easeOutCubic,
            ).transform(_expansion));
    _railController.jumpTo(
      math.min(math.max(0.0, _railController.offset), offset),
    );
  }

  void _settleRail() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _railStartOffset != null || !_railController.hasClients) {
        return;
      }
      (_railController.position as _RailPosition).settle(
        animate: !MediaQuery.disableAnimationsOf(context),
      );
    });
  }

  void _reportMinHeight(double? height) {
    _minHeight = height;
    final boundaries = _boundaries;
    if (boundaries == null ||
        boundaries.selectionSheetMinHeightNotifier.value == height) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _boundaries == boundaries) {
        boundaries.setSelectionSheetMinHeight(_minHeight);
      }
    });
  }

  @override
  void dispose() {
    _boundaries?.scrollControllerNotifier.removeListener(_bindGallery);
    _galleryController?.removeListener(_onGalleryScroll);
    _galleryScrolling?.removeListener(_onGalleryActivityChanged);
    _gallerySwipeActive?.removeListener(_onGalleryActivityChanged);
    _sheetController.dispose();
    _railController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.actions
        .where((action) => action.shouldShow)
        .toList();
    final preferred =
        visible.where((action) => action.gridOrder != null).toList()
          ..sort((a, b) => a.gridOrder!.compareTo(b.gridOrder!));
    final grid = preferred.isEmpty ? visible.take(4).toList() : preferred;
    final rows = visible.where((action) => !grid.contains(action)).toList();
    if (visible.isEmpty) {
      _reportMinHeight(null);
      return const SizedBox.shrink();
    }
    final media = MediaQuery.of(context);
    final isLandscape = media.orientation == Orientation.landscape;
    final handlePadding = EdgeInsets.only(
      top: isLandscape ? Spacing.md : Spacing.lg,
      bottom: isLandscape ? Spacing.sm : Spacing.md,
    );
    final handleHeight = handlePadding.vertical + 5;
    final controlsSpacing = isLandscape ? Spacing.xs : Spacing.sm;
    final dividerSpacing = isLandscape ? Spacing.sm : Spacing.lg;
    final gridRowSpacing = isLandscape ? Spacing.sm : Spacing.md;
    final colors = context.componentColors;
    final sheetColor = widget.backgroundColor ?? colors.fillLight;
    final labelLineHeight =
        media.textScaler.scale(TextStyles.mini.fontSize!) *
        TextStyles.mini.height!;
    final rowHeight = math.max(48.0, labelLineHeight * 2 + Spacing.lg);
    final controlsHeight = math.max(
      44.0,
      media.textScaler.scale(TextStyles.body.fontSize!) *
              TextStyles.body.height! +
          Spacing.md * 2,
    );
    final dividerHeight = dividerSpacing * 2 + 1 + Spacing.xs;
    final baseHeight =
        controlsHeight + controlsSpacing + handleHeight + media.padding.bottom;

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth - media.padding.horizontal;
        final sheetWidth = math.min(
          640.0,
          availableWidth - (isLandscape ? Spacing.lg * 2 : 0),
        );
        final tileScale =
            media.textScaler.scale(TextStyles.mini.fontSize!) /
            TextStyles.mini.fontSize!;
        final minTileWidth = 64 * tileScale;
        final railExtent = sheetWidth - Spacing.md + Spacing.xs;
        final railPageTiles = math.max(
          1,
          (railExtent / (84 * tileScale + Spacing.xs) - 0.5).round(),
        );
        final railStride = railExtent / (railPageTiles + 0.5);
        final railTileWidth = railStride - Spacing.xs;
        final railPageExtent = railStride * railPageTiles;
        final gridWidth = sheetWidth - Spacing.md * 2;
        final availableColumns =
            isLandscape &&
                grid.length > 4 &&
                gridWidth >= minTileWidth * 8 + Spacing.xs * 7
            ? 8
            : gridWidth >= minTileWidth * 4 + Spacing.xs * 3
            ? 4
            : 2;
        final columns = math.min(availableColumns, grid.length);
        final gridRows = (grid.length / columns).ceil();
        final usesRail = gridRows > 1;
        final gridLabelWidth =
            (sheetWidth - Spacing.md * 2 - Spacing.xs * (columns - 1)) /
            columns;
        final labelWidth = usesRail
            ? math.min(gridLabelWidth, railTileWidth)
            : gridLabelWidth;
        double tileHeightFor(Iterable<SelectionSheetAction> actions) {
          var labelHeight = labelLineHeight;
          for (final action in actions) {
            final painter = TextPainter(
              text: TextSpan(text: action.labelText, style: TextStyles.mini),
              textDirection: Directionality.of(context),
              textScaler: media.textScaler,
              maxLines: 2,
              ellipsis: "…",
            )..layout(maxWidth: math.max(0, labelWidth));
            labelHeight = math.max(labelHeight, painter.height);
            painter.dispose();
          }
          return math.max(
            64.0,
            _SheetAction.iconSize +
                Spacing.sm * 2 +
                Spacing.xs * 3 +
                labelHeight,
          );
        }

        final tileHeight = tileHeightFor(grid);
        final railHeight = usesRail
            ? math.max(tileHeight, tileHeightFor(rows))
            : tileHeight;
        final gridHeight =
            gridRows * tileHeight + (gridRows - 1) * gridRowSpacing;
        final bottomSpacing = rows.isEmpty
            ? Spacing.sm
            : isLandscape
            ? Spacing.lg
            : Spacing.xxl;
        final fullHeight =
            baseHeight +
            gridHeight +
            bottomSpacing +
            (rows.isEmpty ? 0 : dividerHeight + rows.length * rowHeight);
        final availableHeight = math.min(
          constraints.maxHeight,
          media.size.height,
        );
        final maxHeight = math.min(
          fullHeight,
          math.max(
            0.0,
            availableHeight - media.viewPadding.top - kToolbarHeight,
          ),
        );
        if (maxHeight <= controlsHeight + controlsSpacing) {
          _reportMinHeight(null);
          return const SizedBox.shrink();
        }
        final minHeight = math.min(
          baseHeight + railHeight + Spacing.sm,
          maxHeight,
        );
        final peekHeight = usesRail
            ? minHeight
            : math.min(
                baseHeight +
                    gridHeight +
                    (rows.isEmpty ? Spacing.sm : dividerHeight + rowHeight / 2),
                maxHeight,
              );
        _reportMinHeight(minHeight);
        _minExtent = minHeight / availableHeight;
        _maxExtent = maxHeight / availableHeight;
        final peekExtent = peekHeight / availableHeight;
        final railTiles = [
          for (final action in [...grid, if (minHeight < maxHeight) ...rows])
            _SheetAction(action: action, height: railHeight),
        ];
        if (_railPageExtent != railPageExtent ||
            _railTileCount != railTiles.length) {
          _railPageExtent = railPageExtent;
          _railTileCount = railTiles.length;
          _settleRail();
        }
        final keyedRailTiles = [
          for (final action in grid)
            _SheetAction(key: action.key, action: action, height: railHeight),
          ...railTiles.skip(grid.length),
        ];

        return SafeArea(
          top: false,
          bottom: false,
          child: Align(
            alignment: Alignment.bottomCenter,
            heightFactor: 1,
            child: SizedBox(
              width: sheetWidth,
              child: DraggableScrollableSheet(
                controller: _sheetController,
                expand: false,
                initialChildSize: peekExtent,
                minChildSize: _minExtent,
                maxChildSize: _maxExtent,
                shouldCloseOnMinExtent: false,
                snap: true,
                snapSizes: peekExtent > _minExtent && peekExtent < _maxExtent
                    ? [peekExtent]
                    : null,
                snapAnimationDuration: MediaQuery.disableAnimationsOf(context)
                    ? const Duration(milliseconds: 1)
                    : null,
                builder: (context, scrollController) {
                  _actionsController = _minExtent == _maxExtent
                      ? null
                      : scrollController;
                  return Column(
                    children: [
                      SizedBox(
                        height: controlsHeight,
                        child: widget.selectionControls,
                      ),
                      SizedBox(height: controlsSpacing),
                      Expanded(
                        child: Material(
                          color: sheetColor,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(Radii.bottomSheet),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: SafeArea(
                            top: false,
                            child: CustomScrollView(
                              controller: _actionsController,
                              primary: false,
                              slivers: [
                                SliverPersistentHeader(
                                  pinned: true,
                                  delegate: _SheetHandle(
                                    height: handleHeight,
                                    backgroundColor: sheetColor,
                                    child: Semantics(
                                      button: true,
                                      label: context.strings.more,
                                      onTap: _toggleSheet,
                                      onIncrease: () => _moveTo(_maxExtent),
                                      onDecrease: () => _moveTo(_minExtent),
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: _toggleSheet,
                                        child: Padding(
                                          padding: handlePadding,
                                          child: Center(
                                            child: Container(
                                              width: 36,
                                              height: 5,
                                              decoration: BoxDecoration(
                                                color: colors.textLightest,
                                                borderRadius:
                                                    BorderRadius.circular(3),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                SliverToBoxAdapter(
                                  child: ListenableBuilder(
                                    listenable: _sheetController,
                                    builder: (context, gridView) {
                                      if (!usesRail) return gridView!;
                                      final collapsed =
                                          !_sheetController.isAttached ||
                                          _sheetController.size <=
                                              _minExtent + 0.001;
                                      final progress = collapsed
                                          ? 0.0
                                          : _expansion;
                                      final tileWidth =
                                          railTileWidth +
                                          (gridLabelWidth - railTileWidth) *
                                              progress;
                                      final tiles = collapsed
                                          ? keyedRailTiles
                                          : railTiles;
                                      return Stack(
                                        children: [
                                          if (progress < 1)
                                            IgnorePointer(
                                              key: const ValueKey("rail"),
                                              ignoring: !collapsed,
                                              child: SizedBox(
                                                height: railHeight,
                                                child: ListView.separated(
                                                  controller: _railController,
                                                  physics: _RailPagePhysics(
                                                    pageExtent: () =>
                                                        _railPageExtent,
                                                  ),
                                                  scrollDirection:
                                                      Axis.horizontal,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: Spacing.md,
                                                      ),
                                                  itemCount: railTiles.length,
                                                  separatorBuilder: (_, _) =>
                                                      const SizedBox(
                                                        width: Spacing.xs,
                                                      ),
                                                  itemBuilder:
                                                      (
                                                        context,
                                                        index,
                                                      ) => SizedBox(
                                                        width: tileWidth,
                                                        child: index < columns
                                                            ? tiles[index]
                                                            : Opacity(
                                                                opacity:
                                                                    collapsed
                                                                    ? 1
                                                                    : 1 - _conceal,
                                                                child:
                                                                    tiles[index],
                                                              ),
                                                      ),
                                                ),
                                              ),
                                            ),
                                          if (!collapsed)
                                            IgnorePointer(
                                              key: const ValueKey("grid"),
                                              ignoring: progress < 1,
                                              child: gridView,
                                            ),
                                        ],
                                      );
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: Spacing.md,
                                      ),
                                      child: Column(
                                        spacing: gridRowSpacing,
                                        children: [
                                          for (
                                            var start = 0;
                                            start < grid.length;
                                            start += columns
                                          )
                                            ListenableBuilder(
                                              listenable: _sheetController,
                                              builder: (context, child) {
                                                if (!usesRail) return child!;
                                                final opacity = start == 0
                                                    ? (_expansion == 1
                                                          ? 1.0
                                                          : 0.0)
                                                    : _reveal;
                                                return Opacity(
                                                  opacity: opacity,
                                                  child: Transform.translate(
                                                    offset: Offset(
                                                      0,
                                                      start == 0
                                                          ? 0
                                                          : Spacing.lg *
                                                                (1 - opacity),
                                                    ),
                                                    child: child,
                                                  ),
                                                );
                                              },
                                              child: Row(
                                                spacing: Spacing.xs,
                                                children: [
                                                  for (final action
                                                      in grid
                                                          .skip(start)
                                                          .take(columns))
                                                    Expanded(
                                                      child: _SheetAction(
                                                        key: action.key,
                                                        action: action,
                                                        height: tileHeight,
                                                      ),
                                                    ),
                                                  for (
                                                    var i = grid
                                                        .skip(start)
                                                        .take(columns)
                                                        .length;
                                                    i < columns;
                                                    i++
                                                  )
                                                    const Expanded(
                                                      child: SizedBox.shrink(),
                                                    ),
                                                ],
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                if (rows.isNotEmpty) ...[
                                  SliverToBoxAdapter(
                                    child: ListenableBuilder(
                                      listenable: _sheetController,
                                      builder: (context, child) {
                                        final enabled =
                                            _sheetController.isAttached
                                            ? _sheetController.size >=
                                                  _maxExtent - 0.001
                                            : peekExtent >= _maxExtent;
                                        return IgnorePointer(
                                          ignoring: !enabled,
                                          child: ExcludeSemantics(
                                            excluding: !enabled,
                                            child: Opacity(
                                              opacity: usesRail ? _reveal : 1,
                                              child: Transform.translate(
                                                offset: Offset(
                                                  0,
                                                  usesRail
                                                      ? Spacing.sm *
                                                            (1 - _reveal)
                                                      : 0,
                                                ),
                                                child: child,
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                      child: Column(
                                        children: [
                                          DividerComponent(
                                            padding: EdgeInsets.symmetric(
                                              horizontal: Spacing.lg,
                                              vertical: dividerSpacing,
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              top: Spacing.xs,
                                            ),
                                            child: Column(
                                              children: [
                                                for (final action in rows)
                                                  _SheetAction(
                                                    key: action.key,
                                                    action: action,
                                                    height: rowHeight,
                                                    isRow: true,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                                SliverToBoxAdapter(
                                  child: SizedBox(height: bottomSpacing),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RailPagePhysics extends ScrollPhysics {
  const _RailPagePhysics({required this.pageExtent, super.parent});

  final ValueGetter<double> pageExtent;

  double target(ScrollMetrics position, double velocity) {
    final tolerance = toleranceFor(position);
    final pageExtent = this.pageExtent();
    final page = (position.pixels / pageExtent).floor();
    final lower = page * pageExtent;
    final upper = math.min((page + 1) * pageExtent, position.maxScrollExtent);
    return (velocity > tolerance.velocity
            ? upper
            : velocity < -tolerance.velocity
            ? lower
            : position.pixels - lower < upper - position.pixels
            ? lower
            : upper)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
  }

  @override
  _RailPagePhysics applyTo(ScrollPhysics? ancestor) =>
      _RailPagePhysics(pageExtent: pageExtent, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if ((position is _RailPosition && !position.paging) ||
        (velocity <= 0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final tolerance = toleranceFor(position);
    final target = this.target(position, velocity);
    final distance = target - position.pixels;
    if (distance.abs() < tolerance.distance) return null;
    final spring = SpringDescription.withDampingRatio(
      mass: 0.5,
      stiffness: 300,
      ratio: 1,
    );
    final maxSpeed = math.sqrt(spring.stiffness / spring.mass) * distance;
    return ScrollSpringSimulation(
      spring,
      position.pixels,
      target,
      distance > 0
          ? math.min(velocity, maxSpeed)
          : math.max(velocity, maxSpeed),
      tolerance: tolerance,
    );
  }
}

class _RailController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _RailPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _RailPosition extends ScrollPositionWithSingleContext {
  _RailPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  bool paging = false;

  void settle({required bool animate}) {
    if (!animate) return jumpTo((physics as _RailPagePhysics).target(this, 0));
    paging = true;
    goBallistic(0);
  }

  @override
  void absorb(ScrollPosition other) {
    super.absorb(other);
    if (other is _RailPosition) paging = other.paging;
  }

  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    // Semantic scroll actions arrive as drags without a pointer kind.
    paging = details.kind != null;
    return super.drag(details, dragCancelCallback);
  }

  @override
  void goIdle() {
    paging = false;
    super.goIdle();
  }
}

class _SheetHandle extends SliverPersistentHeaderDelegate {
  _SheetHandle({
    required this.child,
    required this.backgroundColor,
    required this.height,
  });

  final Widget child;
  final Color backgroundColor;
  final double height;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => ColoredBox(color: backgroundColor, child: child);

  @override
  bool shouldRebuild(covariant _SheetHandle oldDelegate) =>
      child != oldDelegate.child ||
      backgroundColor != oldDelegate.backgroundColor ||
      height != oldDelegate.height;
}

class _SheetAction extends StatelessWidget {
  static const iconSize = 22.0;

  const _SheetAction({
    required this.action,
    required this.height,
    this.isRow = false,
    super.key,
  });

  final SelectionSheetAction action;
  final double height;
  final bool isRow;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final foregroundColor = action.onTap == null
        ? colors.textLightest
        : action.isCritical
        ? colors.warning
        : colors.textBase;
    final icon = action.hugeIcon != null
        ? HugeIcon(
            icon: action.hugeIcon!,
            size: iconSize,
            strokeWidth: 1.5 * 24 / iconSize,
            color: foregroundColor,
          )
        : IconTheme.merge(
            data: IconThemeData(size: iconSize, color: foregroundColor),
            child: action.iconWidget!,
          );
    final label = Text(
      action.labelText,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: isRow ? TextAlign.start : TextAlign.center,
      style: TextStyles.mini.copyWith(color: foregroundColor),
    );
    return Semantics(
      button: true,
      enabled: action.onTap != null,
      child: InkWell(
        onTap: action.onTap,
        onLongPress: action.onLongPress,
        borderRadius: isRow ? null : BorderRadius.circular(Radii.md),
        child: SizedBox(
          height: height,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: isRow ? Spacing.lg : 0,
              vertical: isRow ? 0 : Spacing.xs,
            ),
            child: isRow
                ? Row(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(Spacing.sm),
                        child: icon,
                      ),
                      const SizedBox(width: Spacing.md),
                      Expanded(child: label),
                    ],
                  )
                : Column(
                    mainAxisAlignment: MainAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(Spacing.sm),
                        child: icon,
                      ),
                      const SizedBox(height: Spacing.xs),
                      label,
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
