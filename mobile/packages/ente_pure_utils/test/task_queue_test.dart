import "dart:async";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter_test/flutter_test.dart";

void main() {
  test(
    "runTask completes all concurrent callers for the same queued key",
    () async {
      final queue = TaskQueue<String, String>(maxConcurrentTasks: 1);
      final blocker = Completer<String>();

      // Saturate the 1 concurrent slot so subsequent tasks stay queued in _taskMap.
      final holdingFuture = queue.runTask("blocker", () => blocker.future);

      var executions = 0;
      final first = queue.runTask("item-1", () async {
        executions++;
        return "thumbnail-bytes";
      });
      final second = queue.runTask("item-1", () async {
        executions++;
        return "should-not-run";
      });

      blocker.complete("done");
      await holdingFuture;

      expect(
        await Future.wait([first, second]).timeout(const Duration(seconds: 2)),
        ["thumbnail-bytes", "thumbnail-bytes"],
      );
      expect(executions, 1);
    },
  );

  test(
    "runTask deduplicates running keys without exceeding concurrency",
    () async {
      final queue = TaskQueue<String, String>(maxConcurrentTasks: 2);
      final releaseA = Completer<String>();
      final releaseB = Completer<String>();
      var aRuns = 0;
      var bRuns = 0;
      var cStarted = false;

      final firstA = queue.runTask("A", () {
        aRuns++;
        return releaseA.future;
      });
      final secondA = queue.runTask("A", () async {
        aRuns++;
        return "duplicate-A";
      });
      final taskB = queue.runTask("B", () {
        bRuns++;
        return releaseB.future;
      });
      final taskC = queue.runTask("C", () async {
        cStarted = true;
        return "result-C";
      });

      expect(aRuns, 1);
      expect(bRuns, 1);
      expect(queue.runningTasksCount, 2);
      expect(queue.pendingTasksCount, 1);
      expect(cStarted, isFalse);

      releaseA.complete("result-A");
      expect(
        await Future.wait([
          firstA,
          secondA,
        ]).timeout(const Duration(seconds: 2)),
        ["result-A", "result-A"],
      );
      expect(aRuns, 1);
      expect(await taskC.timeout(const Duration(seconds: 2)), "result-C");
      expect(cStarted, isTrue);

      releaseB.complete("result-B");
      expect(await taskB.timeout(const Duration(seconds: 2)), "result-B");
      expect(queue.runningTasksCount, 0);
      expect(queue.pendingTasksCount, 0);
    },
  );

  test("runTask propagates errors to all deduplicated callers", () async {
    final queue = TaskQueue<String, int>(maxConcurrentTasks: 1);
    final blocker = Completer<int>();
    final holdingFuture = queue.runTask("blocker", () => blocker.future);

    final first = queue.runTask("err-1", () async {
      throw StateError("boom");
    });
    final second = queue.runTask("err-1", () async => 42);

    // Attach expectation listeners before completing blocker so neither future
    // produces an unhandled async error.
    final firstCheck = expectLater(first, throwsA(isA<StateError>()));
    final secondCheck = expectLater(second, throwsA(isA<StateError>()));

    blocker.complete(0);
    await holdingFuture;
    await Future.wait([firstCheck, secondCheck]);
  });
}
