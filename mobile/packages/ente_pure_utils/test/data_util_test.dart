import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatBytes', () {
    test('formats sizes with the requested decimals', () {
      expect(formatBytes(0), '0 bytes');
      expect(formatBytes(512), '512.00 bytes');
      expect(formatBytes(1536), '1.50 KB');
      expect(formatBytes(5 * 1024 * 1024, 1), '5.0 MB');
      expect(formatBytes(1024 * 1024 * 1024), '1.00 GB');
    });

    test('moves to the next unit when the rounded value reaches 1024', () {
      expect(formatBytes(1024 * 1024 - 6), '1023.99 KB');
      expect(formatBytes(1024 * 1024 - 1), '1.00 MB');
      expect(formatBytes(1024 * 1024 * 1024 - 1), '1.00 GB');
      expect(formatBytes(1024 * 1024 - 300, 0), '1 MB');
      expect(formatBytes(1023, 0), '1023 bytes');
    });

    test('keeps sizes of a petabyte or more in TB', () {
      expect(formatBytes(1024 * 1024 * 1024 * 1024 * 1024), '1024.00 TB');
      expect(formatBytes(3 * 1024 * 1024 * 1024 * 1024 * 1024), '3072.00 TB');
    });
  });
}
