import 'package:ente_frb/accounts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:photos/core/error-reporting/super_logging.dart';
import 'package:photos/core/errors.dart';
import 'package:photos/src/rust/api/library_sharing_api.dart';
import 'package:photos/src/rust/api/location_tags_api.dart';
import 'package:photos/src/rust/api/ml_db_api.dart';
import 'package:photos/src/rust/api/user_entity_api.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/contacts.dart';

void main() {
  group('SuperLogging.shouldSkipSentry', () {
    test('skips transient HTTP and Rust network errors', () {
      expect(
        SuperLogging.shouldSkipSentry(
          http.ClientException('Connection closed while receiving data'),
        ),
        isTrue,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const AccountsError_Network(timeout: false),
        ),
        isTrue,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const AccountsError_Network(timeout: true),
        ),
        isTrue,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const ContactsError_Network(
            message: 'tcp connect error: deadline has elapsed',
          ),
        ),
        isTrue,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const MlDbError_Network(message: 'operation timed out'),
        ),
        isTrue,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const UserEntityError_Network(message: 'tcp connect error'),
        ),
        isTrue,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const LibrarySharingError_Network(message: 'tcp connect error'),
        ),
        isTrue,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const LocationTagError_Network(message: 'tcp connect error'),
        ),
        isTrue,
      );
    });

    test('keeps non-network Rust errors reportable', () {
      expect(
        SuperLogging.shouldSkipSentry(
          const AccountsError_Other(message: 'unexpected'),
        ),
        isFalse,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const ContactsError_Other(message: 'HTTP 500 at /contacts/diff'),
        ),
        isFalse,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const MlDbError_Other(message: 'HTTP 500 at /files/data'),
        ),
        isFalse,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const MlDbError_Forbidden(message: 'HTTP 403 at /files/data/fetch'),
        ),
        isFalse,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const LibrarySharingError_Other(message: 'HTTP 500'),
        ),
        isFalse,
      );
      expect(
        SuperLogging.shouldSkipSentry(
          const LocationTagError_Other(message: 'HTTP 500'),
        ),
        isFalse,
      );
    });

    test('skips locally handled sync control errors', () {
      expect(SuperLogging.shouldSkipSentry(SyncStopRequestedError()), isTrue);
      expect(SuperLogging.shouldSkipSentry(UnauthorizedError()), isTrue);
      expect(
        SuperLogging.shouldSkipSentry(NoMediaLocationAccessError()),
        isTrue,
      );
    });
  });
}
