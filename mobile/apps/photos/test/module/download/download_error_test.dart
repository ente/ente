import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photos/module/download/download_error.dart';
import 'package:photos/utils/device_storage_error.dart';

void main() {
  group('download decryption failures', () {
    test('are distinguishable from other download failures', () {
      final error = DownloadDecryptionError('encrypted-sha1');

      expect(error, isA<DownloadFailedError>());
      expect(error, isNot(isA<DownloadNoConnectionError>()));
      expect(error.encryptedFileSha1, 'encrypted-sha1');
      expect(error.toString(), 'Failed to decrypt downloaded file');
    });

    test('can be suppressed for an existing caller', () async {
      final result = await handleDownloadDecryptionFailureForCaller<int>(
        Future<int?>.error(DownloadDecryptionError('encrypted-sha1')),
        rethrowDecryptionFailure: false,
      );

      expect(result, isNull);
    });

    test('can be surfaced to a viewer sharing the same download', () async {
      final sharedDownload = Future<int?>.error(
        DownloadDecryptionError('encrypted-sha1'),
      );
      final existingCaller = handleDownloadDecryptionFailureForCaller<int>(
        sharedDownload,
        rethrowDecryptionFailure: false,
      );
      final viewer = handleDownloadDecryptionFailureForCaller<int>(
        sharedDownload,
        rethrowDecryptionFailure: true,
      );

      expect(await existingCaller, isNull);
      await expectLater(
        viewer,
        throwsA(
          isA<DownloadDecryptionError>().having(
            (error) => error.encryptedFileSha1,
            'encryptedFileSha1',
            'encrypted-sha1',
          ),
        ),
      );
    });
  });

  test('isDeviceStorageFullError recognizes ENOSPC and platform EDQUOT', () {
    final enospcCode = Platform.isWindows ? 112 : 28;
    expect(
      isDeviceStorageFullError(
        FileSystemException('Write failed', '/a', OSError('Full', enospcCode)),
      ),
      isTrue,
    );
    if (!Platform.isWindows) {
      final edquotCode = (Platform.isIOS || Platform.isMacOS) ? 69 : 122;
      expect(
        isDeviceStorageFullError(
          FileSystemException(
            'Write failed',
            '/a',
            OSError('Quota exceeded', edquotCode),
          ),
        ),
        isTrue,
      );
    }
    expect(
      isDeviceStorageFullError(
        const FileSystemException('Open failed', '/a', OSError('No entry', 2)),
      ),
      isFalse,
    );
  });
}
