import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";
import "package:photos/ui/notification/update/release/album_screen.dart";

class ChangeLogPostQuantumDemo extends StatelessWidget {
  const ChangeLogPostQuantumDemo({super.key});

  static const _openAt = 0.7;
  static const _closeAt = 6.2;

  @override
  Widget build(BuildContext context) => const ChangeLogDeviceFrame(
    child: ChangeLogTimeline(
      seconds: 7,
      restAt: 4,
      child: ChangeLogSheetScene(
        openAt: _openAt,
        closeAt: _closeAt,
        sheet: _VerifySheet(),
        child: ChangeLogAlbumScreen(),
      ),
    ),
  );
}

class _VerifySheet extends StatelessWidget {
  const _VerifySheet();

  static const _email = "maya@example.com";
  static const _words = [
    "river",
    "window",
    "velvet",
    "maple",
    "orbit",
    "garden",
    "silver",
    "puzzle",
    "ocean",
    "ladder",
    "winter",
    "rocket",
    "copper",
    "island",
    "melody",
    "forest",
    "anchor",
    "pencil",
    "saddle",
    "meadow",
    "mirror",
    "planet",
    "ribbon",
    "harvest",
  ];
  static const _wordsAt = 1.0;
  static const _stagger = 0.065;
  static final _wordsTo = _wordsAt + _words.length * _stagger + 0.3;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final strings = context.strings;
    final body = TextStyles.body.copyWith(color: colors.textLight);
    return BottomSheetComponent(
      title: strings.verify,
      padding: const EdgeInsets.fromLTRB(
        Spacing.xl,
        Spacing.xl,
        Spacing.xl,
        Spacing.xl + ChangeLogDeviceFrame.overflow,
      ),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(strings.thisIsPersonVerificationId(email: _email), style: body),
          const SizedBox(height: 20),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: colors.primary,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
            width: double.infinity,
            child: ChangeLogTimed(
              value: (t) => t.clamp(_wordsAt, _wordsTo),
              builder: (context, t, _) => Text.rich(
                TextSpan(
                  children: [
                    for (final (index, word) in _words.indexed)
                      TextSpan(
                        text: index == 0 ? word : " $word",
                        style: TextStyle(
                          color: colors.textReverse.withValues(
                            alpha: 0.25 + 0.75 * _lit(t - _wordsAt, index),
                          ),
                        ),
                      ),
                  ],
                ),
                style: TextStyles.large.copyWith(
                  fontFamily: "monospace",
                  letterSpacing: 0.5,
                  height: 1.5,
                ),
                textAlign: TextAlign.justify,
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(strings.howToViewShareeVerificationID, style: body),
        ],
      ),
    );
  }

  double _lit(double time, int index) =>
      changeLogSpan(time, index * _stagger, index * _stagger + 0.3);
}
