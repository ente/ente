import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;
import 'dart:isolate';

import 'package:worker_pool/src/errors.dart';

const String _kParentExitMessage = '__worker_pool_parent_exit__';

enum _PoolState { stopped, starting, running }

class WorkerPool {
  static final WorkerPool shared = WorkerPool();

  final int defaultWorkers;
  void Function(Object error, StackTrace stackTrace)? onError;

  WorkerPool({this.defaultWorkers = 4, this.onError}) {
    if (defaultWorkers < 1) {
      throw ArgumentError.value(
        defaultWorkers,
        'defaultWorkers',
        'Must be at least 1',
      );
    }
  }

  final List<_IsolateWorker> _workers = [];
  final Queue<_PendingTask> _queue = Queue<_PendingTask>();
  final Map<int, _PendingTask> _inFlight = {};

  _PoolState _state = _PoolState.stopped;
  Future<void>? _startFuture;
  int? _configuredWorkers;
  int _generation = 0;
  int _nextTaskId = 0;

  bool get isRunning => _state == _PoolState.running;

  Future<void> start({int? workers}) {
    final count = workers ?? defaultWorkers;
    if (count < 1) {
      throw ArgumentError.value(count, 'workers', 'Must be at least 1');
    }
    if (_state != _PoolState.stopped) {
      if (_configuredWorkers != count) {
        throw StateError(
          'WorkerPool already started with $_configuredWorkers workers '
          '(requested $count)',
        );
      }
      return _startFuture!;
    }

    _state = _PoolState.starting;
    _configuredWorkers = count;
    final gen = _generation;

    final startFuture = _startWorkers(count, gen);
    _startFuture = startFuture;
    return startFuture;
  }

  Future<void> _startWorkers(int count, int gen) async {
    final spawnErrors = <(Object, StackTrace)>[];

    await Future.wait(
      List.generate(
        count,
        (index) =>
            _spawnWorker(index, gen).catchError((Object e, StackTrace s) {
              spawnErrors.add((e, s));
            }),
      ),
    );

    if (gen != _generation) {
      return;
    }

    if (_workers.isEmpty) {
      _state = _PoolState.stopped;
      _startFuture = null;
      _configuredWorkers = null;
      final (error, stack) = spawnErrors.isNotEmpty
          ? spawnErrors.first
          : (
              WorkerException('Failed to start worker pool'),
              StackTrace.current,
            );
      _failQueued(error, stack);
      Error.throwWithStackTrace(error, stack);
    }

    for (final (error, stack) in spawnErrors) {
      _reportError(error, stack);
    }
  }

  Future<R> run<P, R>(FutureOr<R> Function(P) task, P param, {String? name}) {
    if (_state == _PoolState.stopped) {
      return Future<R>.error(
        WorkerCancelledException('WorkerPool is stopped'),
        StackTrace.current,
      );
    }

    final completer = Completer<R>();
    final pending = _PendingTask(
      id: _nextTaskId++,
      dispatch: (int id) => _TypedWorkRequest<P, R>(
        id: id,
        task: task,
        param: param,
        taskName: name,
      ),
      taskName: name,
      complete: (Object? value) {
        if (!completer.isCompleted) {
          completer.complete(value as R);
        }
      },
      completeError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    _queue.addLast(pending);
    _dispatch();
    return completer.future;
  }

  Future<void> stop() async {
    _generation++;
    _state = _PoolState.stopped;
    _startFuture = null;
    _configuredWorkers = null;

    _failQueued(
      WorkerCancelledException('WorkerPool stopped'),
      StackTrace.current,
    );

    final active = List<_PendingTask>.of(_inFlight.values);
    _inFlight.clear();

    final workers = List<_IsolateWorker>.of(_workers);
    _workers.clear();
    await Future.wait(workers.map((w) => w.stopAndAwaitExit()));

    for (final task in active) {
      task.completeError(
        WorkerCancelledException('WorkerPool stopped'),
        StackTrace.current,
      );
    }
  }

  Future<void> _spawnWorker(int index, int gen) async {
    final worker = _IsolateWorker(
      name: 'worker-pool-$index',
      generation: gen,
      onResponse: _handleResponse,
      onUncaughtError: _handleUncaughtError,
      onUnexpectedExit: _handleUnexpectedExit,
    );
    await worker.start();
    if (gen != _generation) {
      await worker.stopAndAwaitExit();
      return;
    }
    _workers.add(worker);
    if (_state == _PoolState.starting) {
      _state = _PoolState.running;
    }
    _dispatch();
  }

  void _dispatch() {
    if (_state == _PoolState.stopped) {
      return;
    }
    while (_queue.isNotEmpty) {
      final worker = _findIdleWorker();
      if (worker == null) {
        return;
      }
      final task = _queue.removeFirst();
      worker.activeTaskId = task.id;
      _inFlight[task.id] = task;
      try {
        worker.send(task.dispatch(task.id));
      } catch (error, stackTrace) {
        worker.activeTaskId = null;
        _inFlight.remove(task.id);
        task.completeError(error, stackTrace);
      }
    }
  }

  _IsolateWorker? _findIdleWorker() {
    for (final worker in _workers) {
      if (worker.activeTaskId == null && !worker.disposed) {
        return worker;
      }
    }
    return null;
  }

  void _handleResponse(_IsolateWorker worker, _WorkResponse response) {
    if (worker.generation != _generation || worker.disposed) {
      return;
    }
    if (worker.activeTaskId == response.id) {
      worker.activeTaskId = null;
    }
    final task = _inFlight.remove(response.id);
    _dispatch();
    if (task == null) {
      return;
    }
    switch (response) {
      case _WorkSuccess(:final result):
        task.complete(result);
      case _WorkFailure(:final error, :final stackTrace):
        final parsedStack = stackTrace.isEmpty
            ? StackTrace.current
            : StackTrace.fromString(stackTrace);
        task.completeError(error, parsedStack);
    }
  }

  void _reportError(Object error, StackTrace stackTrace) {
    final callback = onError;
    if (callback != null) {
      callback(error, stackTrace);
      return;
    }
    developer.log(
      error.toString(),
      name: 'WorkerPool',
      error: error,
      stackTrace: stackTrace,
    );
  }

  void _handleUncaughtError(
    _IsolateWorker worker,
    String errorMessage,
    String stackTrace,
  ) {
    if (worker.generation != _generation || worker.disposed) {
      return;
    }
    final activeId = worker.activeTaskId;
    final taskName = activeId == null ? null : _inFlight[activeId]?.taskName;
    final parsedStack = stackTrace.isEmpty
        ? StackTrace.current
        : StackTrace.fromString(stackTrace);
    _reportError(
      WorkerException(
        'Uncaught isolate error on ${worker.name}: $errorMessage',
        taskName: taskName,
      ),
      parsedStack,
    );
  }

  void _handleUnexpectedExit(_IsolateWorker worker) {
    if (worker.generation != _generation || worker.disposed) {
      return;
    }
    _workers.remove(worker);
    final activeId = worker.activeTaskId;
    worker.activeTaskId = null;
    unawaited(worker.stopAndAwaitExit());

    if (activeId != null) {
      final task = _inFlight.remove(activeId);
      if (task != null) {
        task.completeError(
          WorkerException(
            'Worker isolate exited unexpectedly',
            taskName: task.taskName,
          ),
          StackTrace.current,
        );
      }
    }

    _dispatch();
    final gen = _generation;
    unawaited(
      _spawnWorker(_workers.length, gen).catchError((Object e, StackTrace s) {
        if (gen == _generation) {
          _reportError(e, s);
          if (_workers.isEmpty) {
            _state = _PoolState.stopped;
            _startFuture = null;
            _configuredWorkers = null;
            _failQueued(e, s);
          }
        }
      }),
    );
  }

  void _failQueued(Object error, StackTrace stackTrace) {
    final queued = List<_PendingTask>.of(_queue);
    _queue.clear();
    for (final task in queued) {
      task.completeError(error, stackTrace);
    }
  }
}

class _PendingTask {
  final int id;
  final _WorkRequest Function(int id) dispatch;
  final String? taskName;
  final void Function(Object? value) complete;
  final void Function(Object error, StackTrace stackTrace) completeError;

  _PendingTask({
    required this.id,
    required this.dispatch,
    required this.taskName,
    required this.complete,
    required this.completeError,
  });
}

class _IsolateWorker {
  final String name;
  final int generation;
  final void Function(_IsolateWorker worker, _WorkResponse response) onResponse;
  final void Function(
    _IsolateWorker worker,
    String errorMessage,
    String stackTrace,
  )
  onUncaughtError;
  final void Function(_IsolateWorker worker) onUnexpectedExit;

  final ReceivePort _receivePort = ReceivePort();
  final ReceivePort _errorPort = ReceivePort();
  final ReceivePort _exitPort = ReceivePort();
  final Completer<SendPort> _handshakeCompleter = Completer<SendPort>();
  final Completer<void> _exitCompleter = Completer<void>();

  Isolate? _isolate;
  SendPort? _sendPort;
  StreamSubscription<dynamic>? _receiveSub;
  StreamSubscription<dynamic>? _errorSub;
  StreamSubscription<dynamic>? _exitSub;
  int? activeTaskId;
  bool disposed = false;
  bool _hasParentExitListener = false;

  _IsolateWorker({
    required this.name,
    required this.generation,
    required this.onResponse,
    required this.onUncaughtError,
    required this.onUnexpectedExit,
  });

  Future<void> start() async {
    _receiveSub = _receivePort.listen((dynamic message) {
      if (disposed) {
        return;
      }
      if (message is SendPort && !_handshakeCompleter.isCompleted) {
        _sendPort = message;
        _handshakeCompleter.complete(message);
        return;
      }
      if (message is _WorkResponse) {
        onResponse(this, message);
      }
    });

    _errorSub = _errorPort.listen((dynamic message) {
      if (disposed) {
        return;
      }
      if (message is List && message.length >= 2) {
        onUncaughtError(
          this,
          message[0]?.toString() ?? 'Unknown isolate error',
          message[1]?.toString() ?? '',
        );
      }
    });

    _exitSub = _exitPort.listen((_) {
      if (!_exitCompleter.isCompleted) {
        _exitCompleter.complete();
      }
      if (!_handshakeCompleter.isCompleted) {
        _handshakeCompleter.completeError(
          WorkerException('Worker isolate exited before handshake'),
          StackTrace.current,
        );
        return;
      }
      if (!disposed) {
        onUnexpectedExit(this);
      }
    });

    try {
      _isolate = await Isolate.spawn(
        _workerMain,
        _receivePort.sendPort,
        debugName: name,
        errorsAreFatal: false,
        onError: _errorPort.sendPort,
        onExit: _exitPort.sendPort,
      );
      final sendPort = await _handshakeCompleter.future;
      if (!disposed) {
        Isolate.current.addOnExitListener(
          sendPort,
          response: _kParentExitMessage,
        );
        _hasParentExitListener = true;
      }
    } catch (_) {
      await stopAndAwaitExit();
      rethrow;
    }
  }

  void send(_WorkRequest request) {
    _sendPort!.send(request);
  }

  Future<void> stopAndAwaitExit() async {
    if (disposed) {
      return;
    }
    disposed = true;
    final sendPort = _sendPort;
    if (_hasParentExitListener && sendPort != null) {
      Isolate.current.removeOnExitListener(sendPort);
      _hasParentExitListener = false;
    }
    final isolate = _isolate;
    if (isolate != null) {
      isolate.kill(priority: Isolate.immediate);
      await _exitCompleter.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
    }
    await _receiveSub?.cancel();
    await _errorSub?.cancel();
    await _exitSub?.cancel();
    _receivePort.close();
    _errorPort.close();
    _exitPort.close();
  }
}

sealed class _WorkRequest {
  int get id;
  String? get taskName;
  FutureOr<Object?> execute();
}

final class _TypedWorkRequest<P, R> implements _WorkRequest {
  @override
  final int id;
  final FutureOr<R> Function(P) task;
  final P param;
  @override
  final String? taskName;

  const _TypedWorkRequest({
    required this.id,
    required this.task,
    required this.param,
    this.taskName,
  });

  @override
  FutureOr<Object?> execute() => task(param);
}

sealed class _WorkResponse {
  final int id;

  const _WorkResponse(this.id);
}

final class _WorkSuccess extends _WorkResponse {
  final Object? result;

  const _WorkSuccess(super.id, this.result);
}

final class _WorkFailure extends _WorkResponse {
  final Object error;
  final String stackTrace;

  const _WorkFailure(super.id, this.error, this.stackTrace);
}

Future<void> _workerMain(SendPort mainPort) async {
  final workerPort = ReceivePort();
  mainPort.send(workerPort.sendPort);

  try {
    await for (final dynamic message in workerPort) {
      if (message == _kParentExitMessage) {
        break;
      }
      if (message is! _WorkRequest) {
        continue;
      }
      try {
        final result = await message.execute();
        try {
          mainPort.send(_WorkSuccess(message.id, result));
        } catch (sendError, sendStack) {
          mainPort.send(
            _WorkFailure(
              message.id,
              WorkerException(
                sendError.toString(),
                errorType: sendError.runtimeType.toString(),
                taskName: message.taskName,
              ),
              sendStack.toString(),
            ),
          );
        }
      } catch (error, stackTrace) {
        final stackString = stackTrace.toString();
        try {
          mainPort.send(_WorkFailure(message.id, error, stackString));
        } catch (_) {
          mainPort.send(
            _WorkFailure(
              message.id,
              WorkerException(
                error.toString(),
                errorType: error.runtimeType.toString(),
                taskName: message.taskName,
              ),
              stackString,
            ),
          );
        }
      }
    }
  } finally {
    workerPort.close();
  }
}
