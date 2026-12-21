import "dart:math" as math;
import "dart:ui";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/scheduler.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/photobook/book_binding.dart";
import "package:photos/ui/viewer/photobook/preview_book.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/image_util.dart";
import "package:url_launcher/url_launcher.dart";

const _wordmark = "packages/ente_components/assets/ente_wordmark.svg";

Future<void> showPhotobookSheet(
  BuildContext context,
  Collection collection,
  Uri origin,
  List<EnteFile> files,
) => Navigator.of(context).push(
  _PhotobookRoute(
    context,
    builder: (_) => _PhotobookSheet(
      collectionID: collection.id,
      origin: origin,
      files: files,
    ),
  ),
);

class _PhotobookRoute extends ModalBottomSheetRoute<void> {
  _PhotobookRoute(BuildContext context, {required super.builder})
    : super(
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        elevation: 0,
        showDragHandle: false,
        constraints: const BoxConstraints(maxWidth: 540),
        modalBarrierColor: const Color(0x99000000),
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        capturedThemes: InheritedTheme.capture(
          from: context,
          to: Navigator.of(context).context,
        ),
        sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : const AnimationStyle(
                duration: Duration(milliseconds: 610),
                reverseDuration: Duration(milliseconds: 260),
              ),
      );

  static final _blur = ImageFilter.blur(sigmaX: 4.5, sigmaY: 4.5);

  @override
  ImageFilter get filter => _blur;
}

class _PhotobookSheet extends StatefulWidget {
  const _PhotobookSheet({
    required this.collectionID,
    required this.origin,
    required this.files,
  });
  final int collectionID;
  final Uri origin;
  final List<EnteFile> files;

  @override
  State<_PhotobookSheet> createState() => _PhotobookSheetState();
}

class _PhotobookSheetState extends State<_PhotobookSheet> {
  late var _preview = _layout();
  late var _files = <int, EnteFile>{
    for (final file in widget.files)
      if (file.fileType == FileType.image ||
          file.fileType == FileType.livePhoto)
        ?file.uploadedFileID: file,
  };
  final _sizes = <int, Size>{};
  int? _relayoutFrame;
  bool _opening = false;

  Future<void> _open({required bool importAlbum}) async {
    if (importAlbum) setState(() => _opening = true);
    try {
      final uri = importAlbum
          ? await CollectionsService.instance.createPhotobookURL(
              widget.collectionID,
              widget.origin,
            )
          : widget.origin;
      if (!mounted) return;
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw StateError("Could not open photobook");
      }
      if (importAlbum && mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) await showGenericErrorDialog(context: context, error: null);
    } finally {
      if (importAlbum && mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final strings = context.strings;
    final screen = MediaQuery.sizeOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final width = math.min(screen.width, 540.0);
    final scale = math.min(width / 786, screen.height / 1121);
    final stageHeight = 688 * scale;
    final pageSize = 321 * .971 * scale;
    return SizedBox(
      width: width,
      child: SingleChildScrollView(
        child: FutureBuilder(
          future: _preview,
          builder: (context, snapshot) {
            final pages = snapshot.data;
            final loading = snapshot.connectionState == ConnectionState.waiting;
            final hasBook = pages != null && pages.isNotEmpty;
            final empty = !loading && pages != null && pages.isEmpty;
            return Stack(
              fit: StackFit.passthrough,
              children: [
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: stageHeight / 2,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true,
                    onTap: () => Navigator.pop(context),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(top: stageHeight / 2),
                  child: BottomSheetComponent(
                    showCloseButton: false,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    backgroundColor: dark
                        ? const Color(0xff252628)
                        : const Color(0xfffbfaf7),
                    padding: EdgeInsets.fromLTRB(24, 254.5 * scale, 24, 10),
                    content: Column(
                      children: [
                        _PhotobookLogo(scale: scale),
                        const SizedBox(height: Spacing.md),
                        Text(
                          snapshot.hasError
                              ? strings.somethingWentWrong
                              : strings.photobookPreviewCaption,
                          textAlign: TextAlign.center,
                          style: TextStyles.display3.copyWith(
                            color: colors.textBase,
                            fontWeight: FontWeight.w500,
                            letterSpacing: -.46,
                          ),
                        ),
                        const SizedBox(height: Spacing.xl),
                        if (hasBook || loading)
                          FilledButton.icon(
                            onPressed: hasBook && !_opening
                                ? () => _open(importAlbum: true)
                                : null,
                            iconAlignment: IconAlignment.end,
                            icon: _opening
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.favorite_rounded, size: 20),
                            label: Text(strings.makeYourBook),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(239, 58),
                              backgroundColor: const Color(0xff00b900),
                              foregroundColor: colors.specialWhite,
                              textStyle: TextStyles.display3,
                            ),
                          )
                        else if (empty)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.fillBase.withValues(alpha: .06),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  HugeIcon(
                                    icon: HugeIcons
                                        .strokeRoundedInformationCircle,
                                    size: 16,
                                    color: colors.textLight,
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      strings.photobookPreviewAddPhotos,
                                      style: TextStyles.body.copyWith(
                                        color: colors.textLight,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const SizedBox(height: Spacing.sm),
                        TextButton(
                          onPressed: () => _open(importAlbum: false),
                          child: Text(
                            strings.subscriptionLearnMore,
                            style: TextStyles.bodyLink.copyWith(
                              color: colors.textLight,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  height: stageHeight,
                  child: hasBook
                      ? PreviewBook(pageSize: pageSize, pages: pages)
                      : empty
                      ? _EmptyBookCover(size: pageSize)
                      : loading
                      ? const Center(
                          child: CircularProgressIndicator.adaptive(),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _measureThumbnail(int id, ImageProvider provider) {
    getImageSize(provider).then((size) {
      if (!mounted || _sizes[id] == size) return;
      _sizes[id] = size;
      _relayoutFrame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
        _relayoutFrame = null;
        if (mounted) {
          setState(() {
            _preview = _layout();
          });
        }
      });
    }).ignore();
  }

  Future<List<Widget?>> _layout() async {
    if (_files.isEmpty) return [];
    final sheets = await photobookPreview(
      files: [
        for (final MapEntry(key: id, value: file) in _files.entries)
          PhotobookFile(
            id: id,
            fileType: file.fileType.index,
            name: file.displayName,
            createdAtMicros:
                file.pubMagicMetadata?.editedTime ?? file.creationTime ?? 0,
            width: _sizes[id]?.width.toInt() ?? file.width,
            height: _sizes[id]?.height.toInt() ?? file.height,
          ),
      ],
    );
    _files = {
      for (final slots in sheets)
        for (final slot in slots) slot.fileId: _files[slot.fileId]!,
    };
    return [
      for (final (index, slots) in sheets.indexed)
        if (index == sheets.length - 1)
          LayoutBuilder(
            builder: (context, size) => Align(
              alignment: const Alignment(0, .90),
              child: SvgPicture.asset(
                _wordmark,
                height: size.maxHeight * .031,
                colorFilter: const ColorFilter.mode(
                  Colors.black,
                  BlendMode.srcIn,
                ),
              ),
            ),
          )
        else if (slots.isEmpty)
          null
        else
          LayoutBuilder(
            builder: (context, size) => Stack(
              children: [
                for (final slot in slots)
                  Positioned(
                    left: size.maxWidth * slot.x / 100,
                    top: size.maxHeight * slot.y / 100,
                    width: size.maxWidth * slot.width / 100,
                    height: size.maxHeight * slot.height / 100,
                    child: _thumbnail(slot.fileId),
                  ),
              ],
            ),
          ),
    ];
  }

  Widget _thumbnail(int id) {
    final file = _files[id]!;
    final measure =
        (file.width == 0 || file.height == 0) && !_sizes.containsKey(id);
    return ThumbnailWidget(
      file,
      rawThumbnail: true,
      thumbnailSize: thumbnailLargeSize,
      useRequestedThumbnailSizeForLocalCache: true,
      useCachedThumbnailAsPlaceholder: true,
      onThumbnailLoaded: measure
          ? (provider) => _measureThumbnail(id, provider)
          : null,
    );
  }
}

class _EmptyBookCover extends StatelessWidget {
  const _EmptyBookCover({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Center(
        child: Transform.rotate(
          angle: -math.pi / 36,
          child: CustomPaint(
            painter: const BookBoard(left: false, cover: true),
            foregroundPainter: const BookSurface(
              left: false,
              cover: true,
              shade: 0,
            ),
            child: SizedBox(
              width: size * 61 / 60,
              height: size * 62 / 60,
              child: Center(
                child: HugeIcon(
                  icon: HugeIcons.strokeRoundedImage01,
                  size: size * .30,
                  color: const Color(0xff827660),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PhotobookLogo extends StatelessWidget {
  const _PhotobookLogo({required this.scale});

  final double scale;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Semantics(
      image: true,
      label: "Ente Photobook",
      excludeSemantics: true,
      child: SizedBox(
        height: 93 * scale,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SvgPicture.asset(
              _wordmark,
              width: 120 * scale,
              height: 36 * scale,
              colorFilter: ColorFilter.mode(colors.textBase, BlendMode.srcIn),
            ),
            Text(
              "photobook",
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontFamily: "Gochi Hand",
                package: TextStyles.fontPackage,
                fontSize: 52 * scale,
                height: 1,
                letterSpacing: 0,
                color: colors.green,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
