import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LocalMediaMutationResult.fromMap', () {
    test('parses completed and cancelled payloads', () {
      final completed = LocalMediaMutationResult.fromMap({
        'status': 'completed',
        'affectedIDs': ['1', '2'],
        'missingIDs': ['3'],
      });
      expect(completed.isCompleted, isTrue);
      expect(completed.isCancelled, isFalse);
      expect(completed.affectedIDs, ['1', '2']);
      expect(completed.missingIDs, ['3']);

      final cancelled = LocalMediaMutationResult.fromMap({
        'status': 'cancelled',
        'affectedIDs': <String>[],
        'missingIDs': ['3'],
      });
      expect(cancelled.isCancelled, isTrue);
      expect(cancelled.isCompleted, isFalse);
      expect(cancelled.affectedIDs, isEmpty);
      expect(cancelled.missingIDs, ['3']);
    });

    test('rejects invalid payloads', () {
      final invalidPayloads = <Map<String, Object?>>[
        {'affectedIDs': <String>[], 'missingIDs': <String>[]},
        {
          'status': 'unknown',
          'affectedIDs': <String>[],
          'missingIDs': <String>[],
        },
        {'status': 'completed', 'affectedIDs': '1', 'missingIDs': <String>[]},
        {
          'status': 'completed',
          'affectedIDs': [1],
          'missingIDs': <String>[],
        },
        {'status': 'completed', 'affectedIDs': <String>[], 'missingIDs': null},
      ];

      for (final payload in invalidPayloads) {
        expect(
          () => LocalMediaMutationResult.fromMap(payload),
          throwsFormatException,
        );
      }
    });
  });

  group('LocalMediaClient', () {
    const channelName = 'test.ente.photos.platform/local_media';
    const channel = MethodChannel(channelName);

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('short-circuits empty input without invoking the channel', () async {
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls++;
            return null;
          });

      final client = LocalMediaClient(
        methodChannel: channel,
        isAndroidOverride: true,
      );

      final result = await client.deleteAssets(const []);
      expect(result.isCompleted, isTrue);
      expect(result.affectedIDs, isEmpty);
      expect(result.missingIDs, isEmpty);
      expect(calls, 0);
    });

    test(
      'forwards mutation methods and parses affected and missing IDs',
      () async {
        final recordedCalls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              recordedCalls.add(call);
              return {
                'status': 'completed',
                'affectedIDs': ['10'],
                'missingIDs': ['20'],
              };
            });

        final client = LocalMediaClient(
          methodChannel: channel,
          isAndroidOverride: true,
        );

        final deleteResult = await client.deleteAssets(['10', '20']);
        final trashResult = await client.moveToTrash(['10', '20']);
        final restoreResult = await client.restoreFromTrash(['10', '20']);

        expect(recordedCalls.map((call) => call.method), [
          'localMedia.deleteAssets',
          'localMedia.moveToTrash',
          'localMedia.restoreFromTrash',
        ]);
        for (final call in recordedCalls) {
          expect(call.arguments, {
            'localIDs': ['10', '20'],
          });
        }
        for (final result in [deleteResult, trashResult, restoreResult]) {
          expect(result.isCompleted, isTrue);
          expect(result.affectedIDs, ['10']);
          expect(result.missingIDs, ['20']);
        }
      },
    );

    test('translates local_media_unsupported to UnsupportedError', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'local_media_unsupported');
          });

      final client = LocalMediaClient(
        methodChannel: channel,
        isAndroidOverride: true,
      );

      expect(() => client.deleteAssets(['1']), throwsUnsupportedError);
    });

    test('throws UnsupportedError on non-Android platforms', () async {
      final client = LocalMediaClient(
        methodChannel: channel,
        isAndroidOverride: false,
      );

      expect(() => client.deleteAssets(['1']), throwsUnsupportedError);
      expect(() => client.moveToTrash(['1']), throwsUnsupportedError);
      expect(() => client.restoreFromTrash(['1']), throwsUnsupportedError);
    });
  });
}
