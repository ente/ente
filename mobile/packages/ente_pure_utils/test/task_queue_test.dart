import "dart:async";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter_test/flutter_test.dart";

void main() {
  test(
    "runTask completes all concurrent callers for the same queued key",
    () async {
      final queue = TaskQueue<String>(maxConcurrentTasks: 1);
      final blocker = Completer<void>();

      // Saturate the 1 concurrent slot so subsequent tasks stay queued in _taskMap.
      final holdingFuture = queue.addTask("blocker", () => blocker.future);

      var executions = 0;
      final first = queue.runTask<String>("item-1", () async {
        executions++;
        return "thumbnail-bytes";
      });
      final second = queue.runTask<String>("item-1", () async {
        executions++;
        return "should-not-run";
      });

      blocker.complete();
      await holdingFuture;

      expect(
        await Future.wait([first, second]).timeout(const Duration(seconds: 2)),
        ["thumbnail-bytes", "thumbnail-bytes"],
      );
      expect(executions, 1);
    },
  );

  test("runTask propagates errors to all deduplicated callers", () async {
    final queue = TaskQueue<String>(maxConcurrentTasks: 1);
    final blocker = Completer<void>();
    final holdingFuture = queue.addTask("blocker", () => blocker.future);

    final first = queue.runTask<int>("err-1", () async {
      throw StateError("boom");
    });
    final second = queue.runTask<int>("err-1", () async => 42);

    // Attach expectation listeners before completing blocker so neither future
    // produces an unhandled async error.
    final firstCheck = expectLater(first, throwsA(isA<StateError>()));
    final secondCheck = expectLater(second, throwsA(isA<StateError>()));

    blocker.complete();
    await holdingFuture;
    await Future.wait([firstCheck, secondCheck]);
  });
}
