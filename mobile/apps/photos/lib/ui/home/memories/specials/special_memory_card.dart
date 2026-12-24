import "package:ente_components/ente_components.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/memories/special_memory.dart";
import "package:photos/theme/colors.dart";
import "package:photos/ui/home/memories/memory_card_constants.dart";
import "package:photos/ui/home/memories/specials/special_memory_chrome.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";

class SpecialMemoryCard extends StatelessWidget {
  final SpecialMemory memory;
  final Widget cover;
  final VoidCallback onTap;
  final double width;
  final double height;

  const SpecialMemoryCard({
    required this.memory,
    required this.cover,
    required this.width,
    required this.height,
    required this.onTap,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    if (!memory.isShowable) return const SizedBox.shrink();
    final isSeen = memory.memories.every((item) => item.isSeen());
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: kMemoryCardStripGap / 2.0,
      ),
      child: GestureDetector(
        onTap: onTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(kMemoryCardBorderRadius),
          child: Container(
            height: height,
            width: width,
            foregroundDecoration: isSeen
                ? const BoxDecoration(
                    color: Color(0xFFBFBFBF),
                    backgroundBlendMode: BlendMode.saturation,
                  )
                : null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                cover,
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Colors.transparent, Color(0xB8000000)],
                      stops: [0.53663, 0.89955],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Hero(
                      tag: specialMemoryTitleHeroTag(memory.id),
                      child: Text(
                        memory.title,
                        maxLines: 3,
                        style: TextStyle(
                          fontSize: 14,
                          height: 16 / 14,
                          fontFamily: TextStyles.outfitFontFamily,
                          package: TextStyles.fontPackage,
                          color: isSeen ? textFaintDark : Colors.white,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0,
                        ),
                        textAlign: TextAlign.left,
                      ),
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
}

class _Cover extends StatelessWidget {
  final EnteFile file;

  const _Cover(this.file);

  @override
  Widget build(BuildContext context) {
    return ThumbnailWidget(
      file,
      shouldShowSyncStatus: false,
      shouldShowFavoriteIcon: false,
      shouldShowVideoOverlayIcon: false,
      thumbnailSize: thumbnailLargeSize,
      key: Key("special-memory-${file.tag}"),
    );
  }
}

class ThenAndNowCover extends StatelessWidget {
  final ThenAndNowMemory memory;

  const ThenAndNowCover(this.memory, {super.key});

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _Cover(memory.now.file),
        ClipRect(
          clipper: const LeftPartClipper(0.5),
          child: _Cover(memory.then.file),
        ),
        const Center(
          child: SizedBox(
            width: 3,
            height: double.infinity,
            child: ColoredBox(color: Colors.black),
          ),
        ),
      ],
    );
  }
}

class YearInAFlashCover extends StatelessWidget {
  final YearInAFlashMemory memory;

  const YearInAFlashCover(this.memory, {super.key});

  @override
  Widget build(BuildContext context) {
    final first = memory.memories.firstOrNull;
    if (first == null) return const SizedBox.shrink();
    return Stack(
      fit: StackFit.expand,
      children: [
        _Cover(first.file),
        const Positioned(
          left: 8,
          top: 8,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color(0x8C000000),
              shape: BoxShape.circle,
            ),
            child: Padding(
              padding: EdgeInsets.all(4),
              child: Icon(
                Icons.fast_forward_rounded,
                size: 16,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
