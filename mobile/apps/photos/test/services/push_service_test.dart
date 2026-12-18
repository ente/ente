import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/services/push_service.dart';

void main() {
  group('PushService.shouldSkipSentryForPushError', () {
    test('skips transient FCM timeout and unavailable service errors', () {
      expect(
        PushService.shouldSkipSentryForPushError(
          FirebaseException(
            plugin: 'firebase_messaging',
            code: 'unknown',
            message: 'The request timed out.',
          ),
        ),
        isTrue,
      );
      expect(
        PushService.shouldSkipSentryForPushError(
          FirebaseException(
            plugin: 'firebase_messaging',
            code: 'unknown',
            message: 'java.io.IOException: MISSING_INSTANCEID_SERVICE',
          ),
        ),
        isTrue,
      );
      expect(
        PushService.shouldSkipSentryForPushError(
          FirebaseException(
            plugin: 'firebase_messaging',
            code: 'unknown',
            message: 'java.io.IOException: SERVICE_NOT_AVAILABLE',
          ),
        ),
        isTrue,
      );
    });

    test('keeps other Firebase and non-Firebase errors reportable', () {
      expect(
        PushService.shouldSkipSentryForPushError(
          FirebaseException(
            plugin: 'firebase_messaging',
            code: 'unknown',
            message: 'unexpected error',
          ),
        ),
        isFalse,
      );
      expect(
        PushService.shouldSkipSentryForPushError(StateError('boom')),
        isFalse,
      );
    });
  });
}
