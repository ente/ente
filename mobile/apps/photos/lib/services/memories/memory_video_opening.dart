import "dart:io";
import "dart:math";

import "package:flutter/widgets.dart";
import "package:native_video_editor/native_video_editor.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/services/memories/memory_video_image.dart";
import "package:photos/ui/home/memories/memory_viewer_cards.dart";

class MemoryVideoOpening {
  MemoryVideoOpening.fromViewer(
    BuildContext context, {
    required this.title,
    required List<Memory> memories,
  }) : locale = Localizations.localeOf(context),
       textDirection = Directionality.of(context),
       _viewerMediaQuery = MediaQuery.of(context),
       _viewerDateCaption = memoryDateRange(context, memories),
       _viewerTextStyle = DefaultTextStyle.of(context).style;

  final MediaQueryData _viewerMediaQuery;
  final String _viewerDateCaption;
  final TextStyle _viewerTextStyle;
  final String title;
  final Locale locale;
  final TextDirection textDirection;

  bool get disableAnimations => _viewerMediaQuery.disableAnimations;

  Future<SlideshowOpening> render(
    Directory directory, {
    required Size size,
    required int frameRate,
    required List<File> scratchFiles,
    required void Function() checkCancellation,
    Duration? firstVideoDuration,
    Duration? availableDuration,
  }) async {
    final mediaQuery = _viewerMediaQuery;
    final titleFile = File("${directory.path}/opening-title.png");
    final dateFile = File("${directory.path}/opening-date.png");
    for (final file in [titleFile, dateFile]) {
      checkCancellation();
      scratchFiles.add(file);
      await writeMemoryVideoImage(
        file,
        size: size,
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox.fromSize(
            size: mediaQuery.size,
            child: MediaQuery(
              data: mediaQuery.copyWith(disableAnimations: true),
              child: Directionality(
                textDirection: textDirection,
                child: DefaultTextStyle(
                  style: _viewerTextStyle,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (file == titleFile)
                        memoryViewerBottomScrim(mediaQuery.size.height),
                      MemoryOpeningTitle(
                        title: title,
                        dateCaption: _viewerDateCaption,
                        locale: locale,
                        showTitle: file == titleFile,
                        showDate: file == dateFile,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final animate = !disableAnimations;
    final fade = animate ? memoryOpeningFade.inMilliseconds : 1;
    final clipMs = firstVideoDuration?.inMilliseconds ?? 0;
    final hold = clipMs > 0
        ? clipMs.clamp(
            animate ? memoryOpeningDateDelayMs + memoryCardArrivalMs : 1,
            memoryOpeningHold.inMilliseconds,
          )
        : memoryOpeningHold.inMilliseconds;
    // Leave the last frame clear when the entire selection is shorter than the opening.
    final availableMs = availableDuration?.inMilliseconds ?? 0;
    final scale = availableMs > 0 && availableMs < hold + fade
        ? max(2, availableMs - (1000 / frameRate).ceil()) / (hold + fade)
        : 1.0;
    final holdMs = max(1, (hold * scale).round());
    final fadeMs = max(1, (fade * scale).round());
    final lastFrame = ((holdMs + fadeMs) * frameRate / 1000).ceil();
    List<double> opacitySamples(int delayMs) {
      final arrival = memoryCardArrivalCurve(delayMs);
      final arrivalMs = (delayMs + memoryCardArrivalMs) * scale;
      return List.generate(lastFrame + 1, (frame) {
        final elapsedMs = frame * 1000 / frameRate;
        if (!animate) return elapsedMs < holdMs ? 1.0 : 0.0;
        final opacity = arrival.transform(
          (elapsedMs / arrivalMs).clamp(0.0, 1.0),
        );
        final remaining = (1 - (elapsedMs - holdMs) / fadeMs).clamp(0.0, 1.0);
        return opacity * memoryOpeningDissolve.transform(remaining);
      });
    }

    return SlideshowOpening(
      path: titleFile.path,
      hold: Duration(milliseconds: holdMs),
      fade: Duration(milliseconds: fadeMs),
      subtitlePath: dateFile.path,
      titleOpacity: opacitySamples(0),
      subtitleOpacity: opacitySamples(memoryOpeningDateDelayMs),
      arrivalOffsetY: animate
          ? memoryCardArrivalOffset / mediaQuery.size.height
          : 0,
    );
  }
}
