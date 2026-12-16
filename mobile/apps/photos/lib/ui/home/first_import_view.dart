import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/home/referral_source_bubble.dart";
import "package:photos/ui/home/wizard_ducky_widget.dart";

class FirstImportView extends StatelessWidget {
  const FirstImportView({
    super.key,
    required this.asksQuestion,
    required this.isReady,
    required this.folderName,
    required this.answerController,
    required this.answerFocusNode,
    required this.answerTapGroup,
    required this.onContinue,
    this.help,
    this.back,
  });

  final bool asksQuestion;
  final bool isReady;
  final String? folderName;
  final TextEditingController answerController;
  final FocusNode answerFocusNode;
  final Object answerTapGroup;
  final VoidCallback onContinue;
  final Widget? help;
  final Widget? back;

  static const double _duckyMinHeight = 64;
  static const double _duckyBottomGap = 40;
  static const double _topGapShare = 118;
  static const double _bottomGapShare = 58;
  static const double _backBarHeight = Spacing.xs + kMinInteractiveDimension;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Scaffold(
      backgroundColor: colors.backgroundBase,
      body: TextFieldTapRegion(
        groupId: answerTapGroup,
        child: SafeArea(
          child: Stack(
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  return Column(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: back == null ? 0 : _backBarHeight,
                          ),
                          child: _buildStatus(context),
                        ),
                      ),
                      if (asksQuestion)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: constraints.maxHeight,
                          ),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(
                              Spacing.xxl,
                              0,
                              Spacing.xxl,
                              Spacing.xxl,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ReferralSourceBubble(
                                  controller: answerController,
                                  focusNode: answerFocusNode,
                                  tapGroup: answerTapGroup,
                                  onSubmitted: answerFocusNode.unfocus,
                                ),
                                const SizedBox(height: Spacing.xl),
                                ButtonComponent(
                                  key: const ValueKey("firstImportContinue"),
                                  label: context.strings.continueLabel,
                                  isDisabled: !isReady,
                                  shouldSurfaceExecutionStates: false,
                                  onTap: onContinue,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              if (back != null)
                PositionedDirectional(
                  top: Spacing.xs,
                  start: Spacing.xs,
                  child: back!,
                ),
              if (help != null)
                PositionedDirectional(
                  top: Spacing.sm,
                  end: Spacing.sm,
                  child: help!,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatus(BuildContext context) {
    final colors = context.componentColors;
    final strings = context.strings;
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = TextStyles.display2.copyWith(color: colors.textBase);
    final showsReady = asksQuestion && isReady;
    return LayoutBuilder(
      builder: (context, constraints) {
        final textWidth = math.max(0.0, constraints.maxWidth - 2 * Spacing.xxl);
        var titleHeight = 0.0;
        for (final title in [
          strings.gettingYourPhotosReady,
          strings.yourPhotosAreReady,
        ]) {
          final painter = TextPainter(
            text: TextSpan(text: title, style: titleStyle),
            textAlign: TextAlign.center,
            textDirection: Directionality.of(context),
            textScaler: scaler,
          )..layout(maxWidth: textWidth);
          titleHeight = math.max(titleHeight, painter.height);
          painter.dispose();
        }
        final subtitleHeight =
            scaler.scale(TextStyles.body.fontSize!) * TextStyles.body.height!;
        final textHeight = titleHeight + Spacing.sm + subtitleHeight;
        if (constraints.maxHeight < textHeight) {
          return const SizedBox.shrink();
        }
        final duckySpace = constraints.maxHeight - textHeight - _duckyBottomGap;
        final duckyHeight = math.min(
          WizardDuckyWidget.height,
          duckySpace *
              WizardDuckyWidget.height /
              (WizardDuckyWidget.height + _topGapShare + _bottomGapShare),
        );
        final showsDucky = duckyHeight >= _duckyMinHeight;
        final freeHeight =
            constraints.maxHeight -
            textHeight -
            (showsDucky ? duckyHeight + _duckyBottomGap : 0);
        final topGap =
            freeHeight *
            (asksQuestion
                ? _topGapShare / (_topGapShare + _bottomGapShare)
                : 0.5);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: topGap),
            Visibility(
              visible: showsDucky,
              maintainState: true,
              child: Padding(
                padding: const EdgeInsets.only(bottom: _duckyBottomGap),
                child: SizedBox(
                  height: math.max(0, duckyHeight),
                  child: WizardDuckyWidget(isDone: showsReady),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Spacing.xxl),
              child: _StatusText(
                isReady: showsReady,
                folderName: folderName,
                titleStyle: titleStyle,
                titleHeight: titleHeight,
                subtitleHeight: subtitleHeight,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _StatusText extends StatefulWidget {
  const _StatusText({
    required this.isReady,
    required this.folderName,
    required this.titleStyle,
    required this.titleHeight,
    required this.subtitleHeight,
  });

  final bool isReady;
  final String? folderName;
  final TextStyle titleStyle;
  final double titleHeight;
  final double subtitleHeight;

  @override
  State<_StatusText> createState() => _StatusTextState();
}

class _StatusTextState extends State<_StatusText> {
  static const _readyTextDelay = Duration(milliseconds: 400);
  static const _titleSwitchDuration = Duration(milliseconds: 560);
  static const _titleRise = 0.16;
  static const _incomingFade = Interval(0.4, 1, curve: Curves.easeOutCubic);
  static const _outgoingFade = Interval(0.6, 1, curve: Curves.easeInCubic);

  Timer? _readyTimer;
  late bool _showsReady = widget.isReady;

  @override
  void didUpdateWidget(_StatusText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isReady == widget.isReady) return;
    _readyTimer?.cancel();
    if (widget.isReady) {
      _readyTimer = Timer(_readyTextDelay, () {
        if (mounted) setState(() => _showsReady = true);
      });
    } else {
      setState(() => _showsReady = false);
    }
  }

  @override
  void dispose() {
    _readyTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final strings = context.strings;
    final title = _showsReady
        ? strings.yourPhotosAreReady
        : strings.gettingYourPhotosReady;
    final folderName = widget.folderName;
    return Column(
      children: [
        SizedBox(
          height: widget.titleHeight,
          child: AnimatedSwitcher(
            duration: _titleSwitchDuration,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.topCenter,
              children: [...previous, ?current],
            ),
            transitionBuilder: (child, animation) {
              final isIncoming = child.key == ValueKey(title);
              final fade = CurvedAnimation(
                parent: animation,
                curve: isIncoming ? _incomingFade : _outgoingFade,
              );
              final slide = Tween(
                begin: Offset(0, isIncoming ? _titleRise : -_titleRise),
                end: Offset.zero,
              ).animate(fade);
              return SlideTransition(
                position: slide,
                child: FadeTransition(opacity: fade, child: child),
              );
            },
            child: Semantics(
              key: ValueKey(title),
              liveRegion: true,
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: widget.titleStyle,
              ),
            ),
          ),
        ),
        const SizedBox(height: Spacing.sm),
        SizedBox(
          height: widget.subtitleHeight,
          child: AnimatedOpacity(
            opacity: !_showsReady && folderName != null ? 1 : 0,
            duration: Motion.slow,
            curve: Curves.easeOut,
            child: folderName == null
                ? null
                : Text(
                    strings.processingImport(folderName: folderName),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyles.body.copyWith(color: colors.textLight),
                  ),
          ),
        ),
      ],
    );
  }
}
