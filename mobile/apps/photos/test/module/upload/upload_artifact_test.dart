import 'package:flutter_test/flutter_test.dart';
import 'package:photos/module/upload/upload_artifact.dart';

void main() {
  group('isStagedOriginArtifactPath', () {
    test('matches staged origin files inside temp directory', () {
      expect(
        isStagedOriginArtifactPath(
          '/data/user/0/io.ente/cache/upload_file_abc_1.origin.staged',
          tempDirectory: '/data/user/0/io.ente/cache',
        ),
        isTrue,
      );
      expect(
        isStagedOriginArtifactPath(
          '/data/user/0/io.ente/cache/upload_file_abc_1.origin.staged',
          tempDirectory: '/data/user/0/io.ente/cache/',
        ),
        isTrue,
      );
    });

    test('rejects matching filename outside temp directory', () {
      expect(
        isStagedOriginArtifactPath(
          '/storage/emulated/0/DCIM/upload_file_abc_1.origin.staged',
          tempDirectory: '/data/user/0/io.ente/cache/',
        ),
        isFalse,
      );
      expect(
        isStagedOriginArtifactPath(
          '/data/user/0/io.ente/cache2/upload_file_abc_1.origin.staged',
          tempDirectory: '/data/user/0/io.ente/cache',
        ),
        isFalse,
      );
    });

    test('distinguishes non-staged files and encrypted temp artifacts', () {
      const tempDir = '/data/user/0/io.ente/cache/';
      const stagedPath = '${tempDir}upload_file_abc_1.origin.staged';

      expect(
        isStagedOriginArtifactPath(
          '${tempDir}upload_file_abc_1.encrypted',
          tempDirectory: tempDir,
        ),
        isFalse,
      );
      expect(
        isStagedOriginArtifactPath(
          '${tempDir}IMG_0001.jpg',
          tempDirectory: tempDir,
        ),
        isFalse,
      );
      expect(isUploadTempArtifactPath(stagedPath), isFalse);
    });
  });
}
