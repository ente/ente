import "dart:async";

import "package:material_ui/material_ui.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/app_navigation_service.dart";
import "package:photos/ui/rewind/story/rewind_story.dart";
import "package:photos/ui/rewind/story/rewind_story_view.dart";

class RewindEntry {
  const RewindEntry._(this._story);

  static RewindEntry? current() {
    final story = rewindService.story.value;
    if (story == null || !rewindService.revealed) return null;
    return RewindEntry._(story);
  }

  static Future<void> openWhenReady(BuildContext context) async {
    await rewindService.refresh();
    if (!context.mounted || AppNavigationService.instance.isGuestViewActive) {
      return;
    }
    await current()?.open(context);
  }

  final RewindStory _story;

  bool get opened => rewindService.progress.opened;

  bool get completed => rewindService.progress.completed;

  bool get dismissed => rewindService.progress.dismissed;

  bool get started => opened && !completed;

  int get resumeIndex => _story.resumeIndex(rewindService.progress.resumePage);

  int get pageCount => _story.pages.length;

  Future<void> dismiss() => rewindService.dismiss();

  Future<void> open(BuildContext context) async {
    await rewindService.revalidate();
    final story = rewindService.story.value;
    if (story == null || !context.mounted) return;
    memoriesCacheService.onMemoriesOpened();
    final progress = rewindService.progress;
    final resume = !progress.completed;
    unawaited(rewindService.markOpened());
    await Navigator.of(context).push(
      RewindStoryView(
        story: story,
        initialPage: resume ? progress.resumePage : null,
        initialStop: resume ? progress.resumeStop : 0,
        onSettled: (page, stop) {
          unawaited(progress.saveResume(page.key, stop));
          if (identical(page, story.pages.last)) {
            unawaited(progress.markCompleted());
          }
        },
      ).route(),
    );
  }
}
