import "package:defer_pointer/defer_pointer.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/foundation.dart";
import "package:flutter/material.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/models/file_load_result.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/map/map_footer_blend.dart";
import "package:photos/ui/viewer/actions/file_selection_overlay_bar.dart";
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";

class MapPullUpGallery extends StatefulWidget {
  final ValueListenable<List<EnteFile>?> visibleImages;
  final DraggableScrollableController controller;
  final SelectedFiles selectedFiles;
  final double bottomUnsafeArea;
  final bool hasLocationData;
  final Widget header;
  final double headerHeight;

  final Widget? content;
  final double minExtent;
  final double snapExtent;
  final double openExtent;
  final double maxExtent;

  static const grabberHeight = 16.0;

  const MapPullUpGallery({
    super.key,
    required this.visibleImages,
    required this.bottomUnsafeArea,
    required this.controller,
    required this.header,
    required this.headerHeight,
    required this.selectedFiles,
    required this.minExtent,
    required this.snapExtent,
    required this.openExtent,
    required this.maxExtent,
    this.content,
    this.hasLocationData = true,
  });

  @override
  State<MapPullUpGallery> createState() => _MapPullUpGalleryState();
}

class _MapPullUpGalleryState extends State<MapPullUpGallery> {
  late List<double> _snapSizes = [widget.snapExtent, widget.openExtent];

  @override
  void didUpdateWidget(MapPullUpGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.snapExtent != oldWidget.snapExtent ||
        widget.openExtent != oldWidget.openExtent) {
      _snapSizes = [widget.snapExtent, widget.openExtent];
    }
  }

  @override
  Widget build(BuildContext context) {
    return DeferredPointerHandler(
      child: GalleryBoundariesProvider(
        child: GalleryFilesState(
          child: SelectionState(
            selectedFiles: widget.selectedFiles,
            child: Stack(
              alignment: Alignment.bottomCenter,
              clipBehavior: Clip.none,
              children: [
                DraggableScrollableSheet(
                  controller: widget.controller,
                  expand: false,
                  initialChildSize: widget.minExtent,
                  minChildSize: widget.minExtent,
                  shouldCloseOnMinExtent: false,
                  maxChildSize: widget.maxExtent,
                  snap: true,
                  snapSizes: _snapSizes,
                  builder: (context, scrollController) =>
                      _buildSheetContent(scrollController, context),
                ),
                DeferPointer(
                  // Restore the view's safe-area insets for the overlay.
                  child: MediaQuery(
                    data: MediaQueryData.fromView(View.of(context)),
                    child: FileSelectionOverlayBar(
                      GalleryType.searchResults,
                      widget.selectedFiles,
                      backgroundColor: getEnteColorScheme(
                        context,
                      ).backgroundElevated2,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSheetContent(
    ScrollController scrollController,
    BuildContext context,
  ) {
    final textTheme = getEnteTextTheme(context);
    final colors = context.componentColors;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          top: MapFooterBlend.overlap - 1,
          child: ColoredBox(color: colors.backgroundBase),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SingleChildScrollView(
            controller: scrollController,
            physics: const AlwaysScrollableScrollPhysics(
              parent: ClampingScrollPhysics(),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: MapPullUpGallery.grabberHeight,
                  child: Center(
                    child: Container(
                      width: 40,
                      height: 5,
                      decoration: ShapeDecoration(
                        shape: const StadiumBorder(),
                        color: colors.textLighter,
                      ),
                    ),
                  ),
                ),
                widget.header,
              ],
            ),
          ),
        ),
        Positioned.fill(
          top: MapPullUpGallery.grabberHeight + widget.headerHeight,
          child: _GalleryWhenExpanded(
            bottomInset: widget.bottomUnsafeArea,
            child:
                widget.content ??
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  switchInCurve: Curves.easeInOutExpo,
                  switchOutCurve: Curves.easeInOutExpo,
                  child: ValueListenableBuilder<List<EnteFile>?>(
                    valueListenable: widget.visibleImages,
                    builder:
                        (
                          BuildContext context,
                          List<EnteFile>? images,
                          Widget? child,
                        ) {
                          if (images == null) {
                            return SizedBox(
                              height: MediaQuery.of(context).size.height * 0.2,
                              child: const EnteLoadingWidget(),
                            );
                          }

                          if (images.isEmpty) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 16),
                              child: SizedBox(
                                height:
                                    MediaQuery.of(context).size.height * 0.2,
                                child: Center(
                                  child: SingleChildScrollView(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          context.strings.noPhotosFoundHere,
                                          style: textTheme.large,
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          widget.hasLocationData
                                              ? context
                                                    .strings
                                                    .zoomOutToSeePhotos
                                              : context
                                                    .strings
                                                    .noImagesWithLocation,
                                          style: textTheme.smallFaint,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }

                          return AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            switchInCurve: Curves.easeInOutExpo,
                            switchOutCurve: Curves.easeInOutExpo,
                            layoutBuilder: (current, previous) => Stack(
                              alignment: Alignment.center,
                              children: [
                                for (final child in [...previous, ?current])
                                  HeroMode(
                                    key: child.key,
                                    enabled: child == current,
                                    child: IgnorePointer(
                                      ignoring: child != current,
                                      child: child,
                                    ),
                                  ),
                              ],
                            ),
                            child: Gallery(
                              key: ValueKey(images),
                              asyncLoader:
                                  (
                                    creationStartTime,
                                    creationEndTime, {
                                    limit,
                                    asc,
                                  }) async {
                                    FileLoadResult result;
                                    result = FileLoadResult(images, false);
                                    return result;
                                  },
                              reloadEvent: Bus.instance
                                  .on<LocalPhotosUpdatedEvent>(),
                              removalEventTypes: const {
                                EventType.deletedFromRemote,
                                EventType.deletedFromEverywhere,
                              },
                              tagPrefix: "map_gallery",
                              showSelectAll: true,
                              selectedFiles: widget.selectedFiles,
                            ),
                          );
                        },
                  ),
                ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: MapPullUpGallery.grabberHeight + widget.headerHeight - 1,
          height: 2,
          child: IgnorePointer(child: ColoredBox(color: colors.backgroundBase)),
        ),
      ],
    );
  }
}

class _GalleryWhenExpanded extends StatelessWidget {
  final Widget child;
  final double bottomInset;
  const _GalleryWhenExpanded({required this.child, required this.bottomInset});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final contentHeight = constraints.maxHeight - bottomInset;
      return contentHeight < 1 ? const SizedBox.shrink() : child;
    },
  );
}
