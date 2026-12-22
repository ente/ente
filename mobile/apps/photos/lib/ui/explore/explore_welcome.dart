import "dart:math" as math;

import "package:flutter/widgets.dart";
import "package:photos/ui/explore/explore_common.dart";

/// The first screen: what Ente is for, and the way in.
class ExploreWelcome extends StatefulWidget {
  const ExploreWelcome({
    required this.onExplore,
    required this.onSignIn,
    super.key,
  });

  final VoidCallback onExplore;
  final VoidCallback onSignIn;

  @override
  State<ExploreWelcome> createState() => _ExploreWelcomeState();
}

class _ExploreWelcomeState extends State<ExploreWelcome>
    with TickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..forward();
  late final AnimationController _float = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 6),
  )..repeat();

  @override
  void dispose() {
    _enter.dispose();
    _float.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExploreFrame(
      color: kExploreGreen,
      builder: (context, h) {
        // The prototype is 844 tall. On a taller phone the art and the words
        // move down together and the buttons stay at the bottom.
        final dy = (h - kExploreH) * 0.45;
        return AnimatedBuilder(
          animation: Listenable.merge([_enter, _float]),
          builder: (context, _) {
            final t = _enter.value * 1300;
            final art = kExploreOut.transform(exploreAt(t, 50, 900));
            final words = Curves.easeOutCubic.transform(exploreAt(t, 350, 550));
            final buttons = Curves.easeOutCubic.transform(
              exploreAt(t, 700, 550),
            );
            final bob = math.sin(_float.value * math.pi * 2) * 5;
            return Stack(
              children: [
                Positioned(
                  left: 28,
                  top: 68,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        "ente",
                        style: exploreOutfit(
                          20,
                          FontWeight.w700,
                          const Color(0xFFFFFFFF),
                          spacing: -0.4,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        "Photos",
                        style: exploreInter(
                          14,
                          FontWeight.w500,
                          const Color(0xD1FFFFFF),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  left: 51,
                  top: 87 + dy + bob + (1 - art) * 26,
                  width: 288,
                  height: 370,
                  child: Opacity(
                    opacity: art,
                    child: Transform.scale(
                      scale: 0.9 + 0.1 * art,
                      child: Image.asset(
                        "assets/explore/splash-collage.png",
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 28,
                  right: 28,
                  top: 478 + dy + (1 - words) * 14,
                  child: Opacity(
                    opacity: words,
                    child: Column(
                      children: [
                        Text(
                          "Your memories are\nworth protecting",
                          textAlign: TextAlign.center,
                          style: exploreOutfit(
                            30,
                            FontWeight.w600,
                            const Color(0xFFFFFFFF),
                            line: 36,
                            spacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          "Backup your photos with 100% privacy",
                          textAlign: TextAlign.center,
                          style: exploreInter(
                            15,
                            FontWeight.w400,
                            const Color(0xE0FFFFFF),
                            line: 22,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: 28,
                  right: 28,
                  bottom: 48 - (1 - buttons) * 14,
                  child: Opacity(
                    opacity: buttons,
                    child: Column(
                      children: [
                        ExploreButton(
                          label: "Tell me more",
                          color: const Color(0xFFFFFFFF),
                          textColor: kExploreInk,
                          onTap: widget.onExplore,
                        ),
                        const SizedBox(height: 10),
                        ExploreButton(
                          label: "Sign up or log in",
                          color: const Color(0x33FFFFFF),
                          textColor: const Color(0xFFFFFFFF),
                          onTap: widget.onSignIn,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

/// The second screen: asking for the photos.
class ExploreAccess extends StatefulWidget {
  const ExploreAccess({required this.onGrant, required this.busy, super.key});

  final VoidCallback onGrant;
  final bool busy;

  @override
  State<ExploreAccess> createState() => _ExploreAccessState();
}

class _ExploreAccessState extends State<ExploreAccess>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..forward();

  // Where each sample print stands in the art at the bottom of the screen.
  static const _prints = [
    (
      asset: "print-133",
      left: -24.0,
      top: 62.0,
      turn: -10.0,
      w: 210.0,
      h: 260.0,
      wait: 120.0,
    ),
    (
      asset: "print-138",
      left: 204.0,
      top: 44.0,
      turn: 9.0,
      w: 210.0,
      h: 260.0,
      wait: 200.0,
    ),
    (
      asset: "print-111",
      left: 83.0,
      top: 92.0,
      turn: -2.0,
      w: 224.0,
      h: 278.0,
      wait: 300.0,
    ),
  ];

  @override
  void dispose() {
    _enter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExploreFrame(
      color: const Color(0xFFF4F4F4),
      builder: (context, h) {
        final dy = (h - kExploreH) * 0.3;
        return AnimatedBuilder(
          animation: _enter,
          builder: (context, _) {
            final t = _enter.value * 1100;
            final words = Curves.easeOutCubic.transform(exploreAt(t, 0, 450));
            return Stack(
              children: [
                for (final p in _prints)
                  Positioned(
                    left: p.left,
                    top: h - 400 + p.top,
                    width: p.w,
                    height: p.h,
                    child: _print(p.asset, p.turn, exploreAt(t, p.wait, 700)),
                  ),
                Positioned(
                  left: 24,
                  right: 24,
                  top: 122 + dy + (1 - words) * 12,
                  child: Opacity(
                    opacity: words,
                    child: Column(
                      children: [
                        Text(
                          "We need access\nto your photos",
                          textAlign: TextAlign.center,
                          style: exploreOutfit(
                            30,
                            FontWeight.w700,
                            const Color(0xFF000000),
                            line: 32,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Text(
                          "Don’t worry! Nothing leaves your device",
                          textAlign: TextAlign.center,
                          style: exploreInter(
                            14,
                            FontWeight.w400,
                            const Color(0xFF666666),
                            line: 20,
                          ),
                        ),
                        const SizedBox(height: 32),
                        Opacity(
                          opacity: widget.busy ? 0.6 : 1,
                          child: ExploreButton(
                            label: "Grant permission",
                            color: const Color(0xFF000000),
                            textColor: const Color(0xFFFFFFFF),
                            height: 58,
                            radius: 20,
                            style: exploreOutfit(
                              16,
                              FontWeight.w600,
                              const Color(0xFFFFFFFF),
                            ),
                            onTap: widget.busy ? () {} : widget.onGrant,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          "By continuing, you accept our Terms of service "
                          "and Privacy Policy.",
                          textAlign: TextAlign.center,
                          style: exploreInter(
                            12,
                            FontWeight.w400,
                            const Color(0xFF828282),
                            line: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _print(String asset, double turn, double progress) {
    final p = kExploreOut.transform(progress);
    return Opacity(
      opacity: exploreClamp(progress * 3),
      child: Transform.translate(
        offset: Offset(0, (1 - p) * 90),
        child: Transform.rotate(
          angle: (turn + (1 - p) * turn * 0.6) * math.pi / 180,
          child: Container(
            padding: const EdgeInsets.fromLTRB(11, 11, 11, 40),
            decoration: const BoxDecoration(
              color: Color(0xFFFBF8F1),
              boxShadow: [
                BoxShadow(
                  color: Color(0x29000000),
                  offset: Offset(0, 10),
                  blurRadius: 24,
                ),
              ],
            ),
            child: Image.asset(
              "assets/explore/$asset.jpg",
              fit: BoxFit.cover,
              alignment: const Alignment(0, -0.3),
              width: double.infinity,
              height: double.infinity,
            ),
          ),
        ),
      ),
    );
  }
}
