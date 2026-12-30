import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:worker_pool/worker_pool.dart';

int _syncDouble(int value) => value * 2;

Future<int> _asyncDouble(int value) async {
  await Future<void>.delayed(const Duration(milliseconds: 5));
  return value * 2;
}

void _voidTask(int _) {}

String? _nullableTask(bool returnNull) => returnNull ? null : 'ok';

(int, String) _recordTask(int n) => (n, 'item-$n');

String _decodeWithCodec(Map<String, dynamic> args) {
  final codec = args['codec'] as String Function(int);
  return codec(args['value'] as int);
}

String _sampleCodec(int n) => 'v:$n';

Future<int> _slowTask(int delayMs) async {
  await Future<void>.delayed(Duration(milliseconds: delayMs));
  return delayMs;
}

int _throwFileSystemError(String path) {
  throw FileSystemException(
    'Write failed',
    path,
    const OSError('No space', 28),
  );
}

int _throwPathAccessError(String path) {
  throw PathAccessException(
    path,
    const OSError('Permission denied', 13),
    'Cannot open file',
  );
}

int _throwFormatError(String input) {
  throw FormatException('Bad input', input);
}

class _NonSendableException implements Exception {
  final ReceivePort port;
  _NonSendableException(this.port);

  @override
  String toString() => '_NonSendableException(port)';
}

int _throwNonSendable(int _) {
  final port = ReceivePort();
  try {
    throw _NonSendableException(port);
  } finally {
    port.close();
  }
}

Object _returnNonSendable(int _) {
  final port = ReceivePort();
  port.close();
  return port;
}

Future<void> _writeLoopTask(String path) async {
  final file = File(path);
  for (var i = 0; i < 500; i++) {
    await file.writeAsString('chunk-$i\n', mode: FileMode.append, flush: true);
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

Future<void> _waitForFileExists(String path) async {
  final file = File(path);
  for (var i = 0; i < 200; i++) {
    if (file.existsSync() && file.lengthSync() > 0) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Timed out waiting for worker to write $path');
}

int _blockingTask(int delayMs) {
  sleep(Duration(milliseconds: delayMs));
  return delayMs;
}

Future<int> _fireAndForgetErrorTask(int _) async {
  unawaited(Future<void>.error(StateError('background boom')));
  await Future<void>.delayed(const Duration(milliseconds: 50));
  return 42;
}

int _exitIsolateTask(int _) {
  Isolate.exit();
}

void _registerWorkerExitListener(SendPort exitPort) {
  Isolate.current.addOnExitListener(exitPort, response: 'worker-exited');
}

Future<void> _idleParentIsolateMain(SendPort workerExitPort) async {
  final pool = WorkerPool(defaultWorkers: 1);
  await pool.start(workers: 1);
  await pool.run(_registerWorkerExitListener, workerExitPort);
  Isolate.exit();
}

Future<void> _hangWithOpenPortTask(SendPort startedPort) async {
  final extraPort = ReceivePort();
  try {
    startedPort.send('started');
    await Completer<void>().future;
  } finally {
    extraPort.close();
  }
}

Future<void> _activeParentIsolateMain(SendPort workerExitPort) async {
  final pool = WorkerPool(defaultWorkers: 1);
  await pool.start(workers: 1);
  await pool.run(_registerWorkerExitListener, workerExitPort);

  final startedPort = ReceivePort();
  try {
    unawaited(pool.run(_hangWithOpenPortTask, startedPort.sendPort));
    await startedPort.first;
  } finally {
    startedPort.close();
  }
  Isolate.exit();
}

void main() {
  late WorkerPool pool;

  setUp(() {
    pool = WorkerPool(defaultWorkers: 2);
  });

  tearDown(() async {
    await pool.stop();
  });

  test(
    'executes sync, async, void, nullable, record, and codec tear-off tasks',
    () async {
      await pool.start(workers: 2);
      expect(pool.isRunning, isTrue);

      expect(await pool.run(_syncDouble, 21, name: 'syncDouble'), 42);
      expect(await pool.run(_asyncDouble, 15, name: 'asyncDouble'), 30);
      await pool.run<int, void>(_voidTask, 1, name: 'voidTask');
      expect(await pool.run(_nullableTask, true, name: 'nullableTrue'), isNull);
      expect(await pool.run(_nullableTask, false, name: 'nullableFalse'), 'ok');
      expect(await pool.run(_recordTask, 7, name: 'recordTask'), (7, 'item-7'));
      expect(
        await pool.run<Map<String, dynamic>, String>(_decodeWithCodec, {
          'codec': _sampleCodec,
          'value': 9,
        }, name: 'codec'),
        'v:9',
      );
    },
  );

  test(
    'start is idempotent for same count and throws on conflicting count',
    () async {
      final first = pool.start(workers: 2);
      final second = pool.start(workers: 2);
      expect(identical(first, second), isTrue);
      expect(() => pool.start(workers: 3), throwsStateError);
      await first;
      expect(identical(pool.start(workers: 2), first), isTrue);
    },
  );

  test(
    'tasks queued while start() is in flight run once workers come up',
    () async {
      final startFuture = pool.start(workers: 2);
      final resultFuture = pool.run(_syncDouble, 8, name: 'queuedAtStartup');
      await startFuture;
      expect(await resultFuture, 16);
    },
  );

  test(
    'rejects run() when stopped before start or after stop without respawning',
    () async {
      await expectLater(
        pool.run(_syncDouble, 1),
        throwsA(isA<WorkerCancelledException>()),
      );
      expect(pool.isRunning, isFalse);

      await pool.start(workers: 1);
      await pool.stop();
      expect(pool.isRunning, isFalse);

      await expectLater(
        pool.run(_syncDouble, 1),
        throwsA(isA<WorkerCancelledException>()),
      );
      expect(pool.isRunning, isFalse);
    },
  );

  test('handles stop() racing with start() cleanly', () async {
    final startFuture = pool.start(workers: 2);
    final stopFuture = pool.stop();
    await Future.wait([startFuture, stopFuture]);
    expect(pool.isRunning, isFalse);
    await expectLater(
      pool.run(_syncDouble, 2),
      throwsA(isA<WorkerCancelledException>()),
    );
  });

  test('queues FIFO on 1 worker and runs concurrently on 2 workers', () async {
    await pool.start(workers: 1);
    final order = <String>[];
    final first = pool.run(_slowTask, 40).then((_) => order.add('first'));
    final second = pool.run(_slowTask, 20).then((_) => order.add('second'));
    final third = pool.run(_slowTask, 10).then((_) => order.add('third'));
    await Future.wait([first, second, third]);
    expect(order, ['first', 'second', 'third']);

    await pool.stop();
    await pool.start(workers: 2);
    final sw = Stopwatch()..start();
    await Future.wait([pool.run(_slowTask, 80), pool.run(_slowTask, 80)]);
    sw.stop();
    expect(sw.elapsedMilliseconds, lessThan(150));
  });

  test('preserves typed Dart exceptions and worker stack traces', () async {
    await pool.start(workers: 1);

    try {
      await pool.run(_throwFileSystemError, '/tmp/file.enc', name: 'fs');
      fail('Expected FileSystemException');
    } on FileSystemException catch (e, s) {
      expect(e.path, '/tmp/file.enc');
      expect(e.osError?.errorCode, 28);
      expect(s.toString(), contains('_throwFileSystemError'));
    }

    try {
      await pool.run(_throwPathAccessError, '/storage/emulated/0/.trashed-x');
      fail('Expected PathAccessException');
    } on PathAccessException catch (e, s) {
      expect(e.osError?.errorCode, 13);
      expect(s.toString(), contains('_throwPathAccessError'));
    }

    try {
      await pool.run(_throwFormatError, 'bad');
      fail('Expected FormatException');
    } on FormatException catch (e, s) {
      expect(e.source, 'bad');
      expect(s.toString(), contains('_throwFormatError'));
    }
  });

  test(
    'handles unsendable request, error, and result without wedging worker',
    () async {
      await pool.start(workers: 1);

      final unsendableParam = ReceivePort();
      try {
        await expectLater(
          pool.run((ReceivePort p) => 1, unsendableParam, name: 'badParam'),
          throwsArgumentError,
        );
      } finally {
        unsendableParam.close();
      }

      try {
        await pool.run(_throwNonSendable, 1, name: 'badError');
        fail('Expected WorkerException');
      } on WorkerException catch (e, s) {
        expect(e.errorType, '_NonSendableException');
        expect(e.taskName, 'badError');
        expect(s.toString(), contains('_throwNonSendable'));
      }

      try {
        await pool.run(_returnNonSendable, 1, name: 'badResult');
        fail('Expected WorkerException');
      } on WorkerException catch (e, s) {
        expect(e.taskName, 'badResult');
        expect(s.toString(), isNotEmpty);
      }

      expect(await pool.run(_syncDouble, 12, name: 'stillAlive'), 24);
    },
  );

  test('stop() awaits active worker exit before failing active job', () async {
    final dir = await Directory.systemTemp.createTemp('worker_pool_stop_');
    addTearDown(() async {
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    });
    final filePath = '${dir.path}/active.txt';

    await pool.start(workers: 1);
    final activeFuture = pool.run(_writeLoopTask, filePath, name: 'writeLoop');
    final queuedFuture = pool.run(_syncDouble, 5, name: 'queued');

    final activeExpectation = expectLater(
      activeFuture,
      throwsA(isA<WorkerCancelledException>()),
    );
    final queuedExpectation = expectLater(
      queuedFuture,
      throwsA(isA<WorkerCancelledException>()),
    );

    await _waitForFileExists(filePath);
    await pool.stop();

    await activeExpectation;
    await queuedExpectation;

    // Worker has exited, so deleting the file must not race with ongoing writes.
    await File(filePath).delete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(File(filePath).existsSync(), isFalse);

    await pool.start(workers: 1);
    expect(await pool.run(_syncDouble, 9), 18);
  });

  test('stop() leaves tasks of a pool restarted during its wait', () async {
    await pool.start(workers: 1);
    final old = pool.run(_blockingTask, 400);
    final oldExpectation = expectLater(
      old,
      throwsA(isA<WorkerCancelledException>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final stopFuture = pool.stop();
    await pool.start(workers: 1);
    final fresh = pool.run(_slowTask, 600);
    await stopFuture;
    await oldExpectation;
    expect(await fresh, 600);
  });

  test(
    'reports uncaught async isolate errors via onError without wedging worker',
    () async {
      final reported = Completer<(Object, StackTrace)>();
      pool.onError = (error, stack) {
        if (!reported.isCompleted) {
          reported.complete((error, stack));
        }
      };

      await pool.start(workers: 1);
      expect(
        await pool.run(_fireAndForgetErrorTask, 1, name: 'fireForget'),
        42,
      );

      final (error, stack) = await reported.future.timeout(
        const Duration(seconds: 2),
      );
      expect(
        error,
        isA<WorkerException>().having(
          (e) => e.taskName,
          'taskName',
          'fireForget',
        ),
      );
      expect(error.toString(), contains('background boom'));
      expect(stack.toString(), isNotEmpty);
      expect(await pool.run(_syncDouble, 10, name: 'afterUncaught'), 20);
    },
  );

  test('recovers when a worker isolate exits unexpectedly', () async {
    await pool.start(workers: 1);
    await expectLater(
      pool.run(_exitIsolateTask, 1, name: 'exitTask'),
      throwsA(
        isA<WorkerException>().having(
          (e) => e.taskName,
          'taskName',
          'exitTask',
        ),
      ),
    );
    expect(await pool.run(_syncDouble, 11, name: 'respawned'), 22);
  });

  test(
    'idle worker exits when parent isolate exits without calling stop()',
    () async {
      final workerExitPort = ReceivePort();
      Isolate? parentIsolate;
      addTearDown(() {
        parentIsolate?.kill(priority: Isolate.immediate);
        workerExitPort.close();
      });

      parentIsolate = await Isolate.spawn(
        _idleParentIsolateMain,
        workerExitPort.sendPort,
      );

      expect(
        await workerExitPort.first.timeout(const Duration(seconds: 2)),
        'worker-exited',
      );
    },
  );

  test('active worker with pending async task and extra open ReceivePort exits '
      'when parent isolate exits without calling stop()', () async {
    final workerExitPort = ReceivePort();
    Isolate? parentIsolate;
    addTearDown(() {
      parentIsolate?.kill(priority: Isolate.immediate);
      workerExitPort.close();
    });

    parentIsolate = await Isolate.spawn(
      _activeParentIsolateMain,
      workerExitPort.sendPort,
    );

    expect(
      await workerExitPort.first.timeout(const Duration(seconds: 2)),
      'worker-exited',
    );
  });
}
