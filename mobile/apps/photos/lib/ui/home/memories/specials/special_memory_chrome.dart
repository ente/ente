import "dart:async";
import "dart:io";
import "dart:math";

import "package:ente_components/hugeicons.dart";
import "package:ente_components/theme/icon_sizes.dart";
import "package:ente_components/theme/spacing.dart";
import "package:ente_components/theme/text_styles.dart" as component;
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart";
import "package:flutter/services.dart";
import "package:intl/intl.dart" show Bidi;
import "package:material_ui/material_ui.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/memories/special_memory.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/services/memory_share_service.dart";
import "package:photos/ui/home/memories/memory_music_session.dart";
import "package:photos/ui/home/memories/memory_progress_indicator.dart";
import "package:photos/ui/home/memories/memory_viewer_constants.dart";
import "package:photos/ui/sharing/share_components.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/share_util.dart";

const kSpecialMemoryPhotoTop = 144.0;
const kSpecialMemoryPhotoAspectRatio = 4 / 5;
const kSpecialMemoryActionsHeight = kMinInteractiveDimension + Spacing.lg;

Locale specialMemoryDateLocale(BuildContext context) {
  final locale = Localizations.localeOf(context);
  if (locale.countryCode == null) {
    for (final device in WidgetsBinding.instance.platformDispatcher.locales) {
      if (device.languageCode == locale.languageCode &&
          device.countryCode != null) {
        return device;
      }
    }
  }
  return locale;
}

class SpecialMemoryScaffold extends StatelessWidget {
  final Widget child;

  const SpecialMemoryScaffold({required this.child, super.key});

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(backgroundColor: Colors.black, body: child),
    );
  }
}

class MemoryPhoto extends StatefulWidget {
  final EnteFile file;
  final bool loadsOriginal;
  final ValueChanged<Size>? onReady;
  final VoidCallback? onFailed;

  const MemoryPhoto(
    this.file, {
    this.loadsOriginal = false,
    this.onReady,
    this.onFailed,
    super.key,
  });

  @override
  State<MemoryPhoto> createState() => _MemoryPhotoState();
}

class _MemoryPhotoState extends State<MemoryPhoto> {
  static const _maximumOriginalSide = 2400;

  ImageProvider? _image;
  bool _showsOriginal = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final loadsOriginal =
        widget.loadsOriginal && widget.file.fileType != FileType.video;
    await Future.wait([_loadThumbnail(), if (loadsOriginal) _loadOriginal()]);
    if (mounted && _image == null) widget.onFailed?.call();
  }

  Future<void> _loadThumbnail() async {
    final Uint8List? bytes;
    try {
      bytes = await getThumbnail(widget.file);
    } catch (_) {
      return;
    }
    if (bytes == null) return;
    await _show(MemoryImage(bytes), isOriginal: false);
  }

  Future<void> _loadOriginal() async {
    final File? original;
    try {
      original = await getFile(widget.file);
    } catch (_) {
      return;
    }
    if (original == null) return;
    await _show(
      ResizeImage(
        FileImage(original),
        width: _maximumOriginalSide,
        height: _maximumOriginalSide,
        policy: ResizeImagePolicy.fit,
      ),
      isOriginal: true,
    );
  }

  Future<void> _show(ImageProvider image, {required bool isOriginal}) async {
    final size = await _decodedSize(image);
    if (size == null || !mounted || (_showsOriginal && !isOriginal)) return;
    final isFirst = _image == null;
    setState(() {
      _image = image;
      _showsOriginal = isOriginal;
    });
    if (isFirst) widget.onReady?.call(size);
  }

  Future<Size?> _decodedSize(ImageProvider image) {
    final decoded = Completer<Size?>();
    final stream = image.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        decoded.complete(
          Size(info.image.width.toDouble(), info.image.height.toDouble()),
        );
        info.dispose();
      },
      onError: (_, _) {
        stream.removeListener(listener);
        decoded.complete(null);
      },
    );
    stream.addListener(listener);
    return decoded.future;
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) return const ColoredBox(color: Color(0xFF1B1B1B));
    return Image(
      image: image,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      width: double.infinity,
      height: double.infinity,
    );
  }
}

class LeftPartClipper extends CustomClipper<Rect> {
  final double part;

  const LeftPartClipper(this.part);

  @override
  Rect getClip(Size size) {
    return Rect.fromLTWH(0, 0, size.width * part, size.height);
  }

  @override
  bool shouldReclip(LeftPartClipper oldClipper) => oldClipper.part != part;
}

class SpecialMemoryGestures extends StatelessWidget {
  final ValueChanged<bool> onHold;
  final VoidCallback? onPreviousMemory;
  final VoidCallback? onNextMemory;
  final Widget child;

  const SpecialMemoryGestures({
    required this.onHold,
    required this.onPreviousMemory,
    required this.onNextMemory,
    required this.child,
    super.key,
  });

  static bool isPreviousTap(BuildContext context, TapUpDetails details) {
    return details.localPosition.dx < MediaQuery.sizeOf(context).width * 0.2;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => onHold(true),
      onPointerUp: (_) => onHold(false),
      onPointerCancel: (_) => onHold(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: () {},
        onLongPressMoveUpdate: (details) {
          final offset = details.offsetFromOrigin;
          if (offset.dy > kMemoryHoldSwipeDownDistance &&
              offset.dy > offset.dx.abs() &&
              ModalRoute.of(context)?.isCurrent == true) {
            unawaited(Navigator.maybePop(context));
          }
        },
        onTapUp: onPreviousMemory == null && onNextMemory == null
            ? null
            : (details) {
                final onMemory = isPreviousTap(context, details)
                    ? onPreviousMemory
                    : onNextMemory;
                onMemory?.call();
              },
        onVerticalDragUpdate: (details) {
          if (details.delta.dy > dragSensitivity &&
              ModalRoute.of(context)?.isCurrent == true) {
            unawaited(Navigator.maybePop(context));
          }
        },
        child: child,
      ),
    );
  }
}

class SpecialMemoryLoadFailure extends StatelessWidget {
  final VoidCallback onRetry;
  final bool isPreview;

  const SpecialMemoryLoadFailure({
    required this.onRetry,
    required this.isPreview,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          context.strings.couldNotLoadPhotos,
          textAlign: TextAlign.center,
          style: component.TextStyles.body.copyWith(color: Colors.white),
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: onRetry,
          style: TextButton.styleFrom(foregroundColor: Colors.white),
          child: Text(context.strings.retry),
        ),
      ],
    );
    return Center(
      child: isPreview
          ? SingleChildScrollView(primary: false, child: content)
          : content,
    );
  }
}

String specialMemoryTitleHeroTag(String memoryID) {
  return "special-memory-title-$memoryID";
}

Future<void> shareSpecialMemoryLink(
  BuildContext context,
  SpecialMemory memory,
) async {
  final dialog = createProgressDialog(context, context.strings.creatingLink);
  await dialog.show();
  try {
    final (url, _) = await MemoryShareService.instance
        .getOrCreateSpecialMemoryLink(memory: memory, title: memory.title);
    await dialog.hide();
    if (!context.mounted) return;
    await shareText(formatMemoryShareText(memory.title, url), context: context);
  } catch (e) {
    await dialog.hide();
    if (context.mounted) {
      await showGenericErrorBottomSheet(context: context, error: e);
    }
  }
}

class SpecialMemoryHeader extends StatelessWidget {
  final String memoryID;
  final String title;
  final String? subtitle;
  final Widget progress;
  final VoidCallback? onDateTap;
  final String? titleHeroTag;
  final bool useAppBarSemantics;
  final bool isPreview;
  final VoidCallback? onShare;

  const SpecialMemoryHeader({
    required this.memoryID,
    required this.title,
    required this.progress,
    this.subtitle,
    this.onDateTap,
    this.titleHeroTag,
    this.useAppBarSemantics = false,
    this.isPreview = true,
    this.onShare,
    super.key,
  });

  static bool useCompactLandscape(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (size.width <= size.height) return false;
    if (size.height <= 360) return true;

    final padding = MediaQuery.paddingOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    double lineHeight(TextStyle style) =>
        scaler.scale(style.fontSize!) * style.height!;
    final labelsHeight =
        lineHeight(component.TextStyles.display3) +
        lineHeight(component.TextStyles.mini);
    final headerHeight =
        max(padding.top, 40.0) +
        kMemoryProgressHeight +
        Spacing.md +
        labelsHeight;
    final availableHeight =
        size.height -
        headerHeight -
        padding.bottom -
        kSpecialMemoryActionsHeight;
    return availableHeight < labelsHeight + kMinInteractiveDimension;
  }

  @override
  Widget build(BuildContext context) {
    final safePadding = MediaQuery.paddingOf(context);
    final subtitle = this.subtitle;
    final onDateTap = this.onDateTap;
    final onShare = this.onShare;
    final subtitleText = subtitle == null
        ? null
        : Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textDirection: !isPreview || onDateTap != null
                ? null
                : Bidi.detectRtlDirectionality(subtitle)
                ? TextDirection.rtl
                : TextDirection.ltr,
            style: component.TextStyles.mini.copyWith(color: Colors.white),
          );
    final heading = Hero(
      tag: titleHeroTag ?? specialMemoryTitleHeroTag(memoryID),
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: component.TextStyles.display3.copyWith(color: Colors.white),
      ),
    );
    final labels = Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (useAppBarSemantics)
          Semantics(
            header: true,
            namesRoute:
                defaultTargetPlatform != TargetPlatform.iOS &&
                defaultTargetPlatform != TargetPlatform.macOS,
            child: heading,
          )
        else
          heading,
        if (subtitleText != null)
          if (onDateTap == null)
            subtitleText
          else
            GestureDetector(
              onTap: onDateTap,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: subtitleText),
                  const SizedBox(width: Spacing.sm),
                  const Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: Colors.white,
                  ),
                ],
              ),
            ),
      ],
    );
    final scrim = SizedBox(
      width: double.infinity,
      height: safePadding.top + 124,
      child: const IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xB8000000),
                Color(0x70000000),
                Colors.transparent,
              ],
              stops: [0, 0.6, 1],
            ),
          ),
        ),
      ),
    );
    return Stack(
      clipBehavior: isPreview ? Clip.none : Clip.hardEdge,
      children: [
        if (isPreview)
          Positioned(top: 0, left: 0, right: 0, child: scrim)
        else
          scrim,
        Padding(
          padding: EdgeInsets.only(top: max(safePadding.top, 40)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  safePadding.left + 16,
                  0,
                  safePadding.right + 16,
                  0,
                ),
                child: progress,
              ),
              const SizedBox(height: 12),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  safePadding.left + 16,
                  0,
                  safePadding.right + 16,
                  0,
                ),
                child: ConstrainedBox(
                  constraints: isPreview
                      ? const BoxConstraints(minHeight: 52)
                      : const BoxConstraints.tightFor(height: 52),
                  child: Row(
                    children: [
                      _MemoryChromeButton(
                        tooltip: context.strings.close,
                        icon: HugeIcons.strokeRoundedCancel01,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: labels),
                      if (onShare != null)
                        _MemoryChromeButton(
                          tooltip: context.strings.shareLink,
                          icon: sharePlatformHugeIcon,
                          onPressed: onShare,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class SpecialMemoryActions extends StatelessWidget {
  final MemoryAudioScope? audio;
  final VoidCallback? onShare;

  const SpecialMemoryActions({this.audio, this.onShare, super.key});

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final audio = this.audio;
    final onShare = this.onShare;
    return Positioned(
      left: padding.left + Spacing.lg,
      right: padding.right + Spacing.lg,
      bottom: padding.bottom + Spacing.lg,
      child: Row(
        children: [
          if (audio != null)
            MemoryAudioMuteButton(
              audio,
              backgroundColor: Colors.transparent,
              iconSize: IconSizes.medium,
            ),
          const Spacer(),
          if (onShare != null)
            _MemoryChromeButton(
              tooltip: context.strings.shareLink,
              icon: sharePlatformHugeIcon,
              padding: const EdgeInsets.fromLTRB(9, 12, 15, 12),
              onPressed: onShare,
            ),
        ],
      ),
    );
  }
}

class _MemoryChromeButton extends StatelessWidget {
  final String tooltip;
  final List<List<dynamic>> icon;
  final EdgeInsets padding;
  final VoidCallback onPressed;

  const _MemoryChromeButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.padding = const EdgeInsets.all(8),
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 48,
      child: IconButton(
        tooltip: tooltip,
        padding: padding,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(48),
          maximumSize: const Size.square(48),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          overlayColor: Colors.white.withValues(alpha: 0.08),
        ),
        onPressed: onPressed,
        icon: HugeIcon(icon: icon, color: Colors.white, size: IconSizes.medium),
      ),
    );
  }
}

void tickHaptic() {
  unawaited(HapticFeedback.selectionClick());
}
