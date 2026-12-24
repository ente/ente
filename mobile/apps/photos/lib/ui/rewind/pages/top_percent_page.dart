import "package:material_ui/material_ui.dart";
import "package:photos/models/file/file.dart";
import "package:photos/ui/rewind/copy/rewind_copy.dart";
import "package:photos/ui/rewind/shell/rewind_page.dart";
import "package:photos/ui/rewind/shell/rewind_share.dart";
import "package:photos/ui/rewind/theme/rewind_assets.dart";
import "package:photos/ui/rewind/theme/rewind_motion.dart";
import "package:photos/ui/rewind/theme/rewind_text_styles.dart";
import "package:photos/ui/rewind/widgets/rewind_entrance.dart";
import "package:photos/ui/rewind/widgets/rewind_layer.dart";
import "package:photos/ui/rewind/widgets/rewind_rive.dart";
import "package:photos/ui/rewind/widgets/rewind_spread.dart";
import "package:photos/ui/rewind/widgets/rewind_stage.dart";
import "package:photos/ui/rewind/widgets/rewind_text.dart";

class TopPercentPage extends RewindPage {
  TopPercentPage({required this.percent, required this.count});

  static const pageKey = "top_percent";

  static const _night = Color(0xFF1A2A8F);
  static const _crowd = Size(390, 540);
  static const _textDelayMs = 900;

  final int percent;
  final int count;

  late final _crowdRive = rewindRiveWarm(RewindAssets.topPercent);

  @override
  String get key => pageKey;

  @override
  Duration? get reelHold =>
      const Duration(milliseconds: 2700 + RewindMotion.reelReadingMs);

  @override
  List<EnteFile> get reelThumbnails => const [];

  @override
  Future<bool> warmUp() async {
    await _crowdRive.value;
    return true;
  }

  @override
  void release() => _crowdRive.release();

  String get _trigger => switch (percent) {
    1 => "top1",
    <= 10 => "top10",
    _ => "top25",
  };

  @override
  Widget build(
    BuildContext context,
    double position, {
    required bool isActive,
  }) {
    final copy = RewindCopy.of(context);
    final small = percent >= 10;
    return RewindShareable(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          final wide = size.aspectRatio > RewindStage.size.aspectRatio;
          return Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: _night),
              RewindStage(
                children: [
                  RewindLayer(
                    rect: Offset.zero & _crowd,
                    position: position,
                    child: RewindSpread(
                      mirror: wide
                          ? RewindDucky(
                              RewindAssets.topPercent,
                              stateMachine: "Top",
                              warm: _crowdRive,
                            )
                          : const SizedBox.shrink(),
                      child: RewindDucky(
                        RewindAssets.topPercent,
                        stateMachine: "Top",
                        play: _trigger,
                        active: isActive,
                        warm: _crowdRive,
                      ),
                    ),
                  ),
                  RewindLayer(
                    rect: Rect.fromLTWH(25.8, small ? 558 : 564, 244, 30),
                    position: position,
                    child: RewindEntrance(
                      preset: RewindPreset.line,
                      active: isActive,
                      delayMs: _textDelayMs,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: RewindVoice(
                          copy.topPercentKicker,
                          builder: (text) => Text(
                            text,
                            style: RewindTextStyles.display(17, height: 1.05),
                          ),
                        ),
                      ),
                    ),
                  ),
                  RewindLayer(
                    rect: Rect.fromLTWH(26, small ? 612 : 602, 340, 82),
                    position: position,
                    child: RewindEntrance(
                      preset: RewindPreset.slap,
                      active: isActive,
                      delayMs: _textDelayMs + 200,
                      origin: Alignment.centerLeft,
                      child: RewindFitWidth(
                        width: 340,
                        child: RewindOutlinedText(
                          copy.topPercent(percent),
                          style: RewindTextStyles.display(
                            small ? 85 : 95.144,
                            color: const Color(0xFFFFD525),
                            height: 0.84,
                          ),
                          outline: 2.8,
                          shadow: const Offset(3.5, 4.2),
                        ),
                      ),
                    ),
                  ),
                  RewindLayer(
                    rect: Rect.fromLTWH(28, small ? 714 : 700, 316, 52),
                    position: position,
                    child: RewindEntrance(
                      preset: RewindPreset.line,
                      active: isActive,
                      delayMs: _textDelayMs + 500,
                      child: Text(
                        copy.memoriesSaved(count),
                        style: RewindTextStyles.body(19, height: 1.32),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
