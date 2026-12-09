import "dart:async";

import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:fake_async/fake_async.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/compute_control_event.dart";
import "package:photos/events/user_idle_event.dart";
import "package:photos/main.dart";
import "package:photos/services/machine_learning/compute_controller.dart";

void main() {
  late bool previousIsProcessBg;
  late _FakeDeviceHealthSource healthSource;
  ComputeController? controller;
  late List<bool> controlEvents;
  late int idleEvents;
  late StreamSubscription<ComputeControlEvent> controlSub;
  late StreamSubscription<UserIdleEvent> idleSub;

  Future<void> flushBus() => Future<void>.delayed(Duration.zero);

  setUpAll(() {
    previousIsProcessBg = isProcessBg;
    isProcessBg = false;
  });

  tearDownAll(() {
    isProcessBg = previousIsProcessBg;
  });

  setUp(() {
    healthSource = _FakeDeviceHealthSource(_healthySnapshot());
    controlEvents = <bool>[];
    idleEvents = 0;
    controlSub = Bus.instance.on<ComputeControlEvent>().listen((event) {
      controlEvents.add(event.shouldRun);
    });
    idleSub = Bus.instance.on<UserIdleEvent>().listen((_) {
      idleEvents++;
    });
  });

  tearDown(() async {
    await controller?.dispose();
    controller = null;
    await controlSub.cancel();
    await idleSub.cancel();
  });

  test(
    'legacy mode (continuousML=false) pauses ML on interaction and resumes on idle',
    () {
      fakeAsync((async) {
        controller = ComputeController(
          deviceHealthSource: healthSource,
          isContinuousMLEnabled: () => false,
        );
        unawaited(controller!.init());
        async.flushMicrotasks();

        expect(controller!.shouldRunCompute, isFalse);
        expect(controlEvents, isEmpty);

        async.elapse(controller!.kDefaultInteractionTimeout);
        async.flushMicrotasks();
        expect(controller!.shouldRunCompute, isTrue);
        expect(controlEvents, [true]);

        controller!.onUserInteraction();
        async.flushMicrotasks();
        expect(controller!.shouldRunCompute, isFalse);
        expect(controlEvents, [true, false]);

        async.elapse(controller!.kDefaultInteractionTimeout);
        async.flushMicrotasks();
        expect(controller!.shouldRunCompute, isTrue);
        expect(controlEvents, [true, false, true]);
      });
    },
  );

  test(
    'continuousML allows ML during interaction while keeping regular stream gated',
    () async {
      controller = ComputeController(
        deviceHealthSource: healthSource,
        isContinuousMLEnabled: () => true,
      );
      await controller!.init();
      await flushBus();

      expect(controller!.shouldRunCompute, isTrue);
      expect(controlEvents, [true]);
      expect(controller!.requestCompute(ml: true), isTrue);

      controller!.onUserInteraction();
      await flushBus();
      expect(controller!.shouldRunCompute, isTrue);
      expect(controlEvents, [true]);
      expect(controller!.requestCompute(stream: true), isFalse);

      controller!.releaseCompute(ml: true);
      expect(controller!.requestCompute(ml: true), isTrue);
      controller!.releaseCompute(ml: true);
    },
  );

  test(
    'continuousML emits UserIdleEvent on idle timeout and allows regular stream',
    () {
      fakeAsync((async) {
        controller = ComputeController(
          deviceHealthSource: healthSource,
          isContinuousMLEnabled: () => true,
        );
        unawaited(controller!.init());
        async.flushMicrotasks();

        expect(controlEvents, [true]);
        expect(idleEvents, 0);
        expect(controller!.requestCompute(stream: true), isFalse);

        controller!.onUserInteraction();
        async.elapse(controller!.kDefaultInteractionTimeout);
        async.flushMicrotasks();

        expect(idleEvents, 1);
        expect(controller!.requestCompute(stream: true), isTrue);
        controller!.releaseCompute(stream: true);
      });
    },
  );

  test('continuousML notifies waiting ML when stream releases compute', () {
    fakeAsync((async) {
      controller = ComputeController(
        deviceHealthSource: healthSource,
        isContinuousMLEnabled: () => true,
      );
      unawaited(controller!.init());
      async.flushMicrotasks();

      async.elapse(controller!.kDefaultInteractionTimeout);
      async.flushMicrotasks();
      expect(controller!.requestCompute(stream: true), isTrue);
      expect(controller!.requestCompute(ml: true), isFalse);

      controller!.releaseCompute(stream: true);
      async.flushMicrotasks();

      expect(controller!.computeState, ComputeRunState.idle);
      expect(controlEvents, [true, true]);
    });
  });

  test(
    'continuousML stops on unhealthy device and compute blockers and resumes on recovery',
    () async {
      controller = ComputeController(
        deviceHealthSource: healthSource,
        isContinuousMLEnabled: () => true,
      );
      await controller!.init();
      await flushBus();
      expect(controlEvents, [true]);

      healthSource.emit(_unhealthySnapshot());
      await flushBus();
      expect(controller!.shouldRunCompute, isFalse);
      expect(controlEvents, [true, false]);

      healthSource.emit(_healthySnapshot());
      await flushBus();
      expect(controller!.shouldRunCompute, isTrue);
      expect(controlEvents, [true, false, true]);

      controller!.blockCompute(blocker: 'test-blocker');
      await flushBus();
      expect(controller!.shouldRunCompute, isFalse);
      expect(controlEvents, [true, false, true, false]);

      controller!.unblockCompute(blocker: 'test-blocker');
      await flushBus();
      expect(controller!.shouldRunCompute, isTrue);
      expect(controlEvents, [true, false, true, false, true]);
    },
  );
}

class _FakeDeviceHealthSource implements DeviceHealthSource {
  _FakeDeviceHealthSource(this._snapshot);

  DeviceHealthSnapshot _snapshot;
  final _controller = StreamController<DeviceHealthSnapshot>.broadcast();

  void emit(DeviceHealthSnapshot snapshot) {
    _snapshot = snapshot;
    _controller.add(snapshot);
  }

  @override
  Future<DeviceHealthSnapshot> getSnapshot() async => _snapshot;

  @override
  Stream<DeviceHealthSnapshot> get updates => _controller.stream;
}

DeviceHealthSnapshot _healthySnapshot() => DeviceHealthSnapshot(
  platform: DeviceHealthPlatform.android,
  observedAt: DateTime.now(),
  battery: const DeviceBatterySnapshot(
    status: DeviceSignalStatus.available,
    levelPercent: 80,
    temperatureCelsius: 30,
    health: DeviceBatteryHealth.good,
  ),
  thermal: const DeviceThermalSnapshot(
    status: DeviceSignalStatus.available,
    state: DeviceThermalState.nominal,
  ),
);

DeviceHealthSnapshot _unhealthySnapshot() => DeviceHealthSnapshot(
  platform: DeviceHealthPlatform.android,
  observedAt: DateTime.now(),
  battery: const DeviceBatterySnapshot(
    status: DeviceSignalStatus.available,
    levelPercent: 10,
    temperatureCelsius: 30,
    health: DeviceBatteryHealth.good,
  ),
  thermal: const DeviceThermalSnapshot(
    status: DeviceSignalStatus.available,
    state: DeviceThermalState.nominal,
  ),
);
