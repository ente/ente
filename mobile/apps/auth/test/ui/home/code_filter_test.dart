import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/models/code_display.dart';
import 'package:ente_auth/ui/home/code_filter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Untagged is distinct from named tags, Trash and unreadable codes', () {
    final active = Code.fromOTPAuthUrl(
      'otpauth://totp/Ente?secret=JBSWY3DPEHPK3PXP',
    );
    final named = active.copyWith(display: CodeDisplay(tags: ['Untagged']));
    final trashed = active.copyWith(display: CodeDisplay(trashed: true));
    final codes = [active, named, trashed, Code.withError('invalid', '')];

    expect(codes.where(CodeFilter.untagged.includes), [same(active)]);
    expect(codes.where(const CodeFilter.tag('Untagged').includes), [
      same(named),
    ]);
    expect(codes.where(CodeFilter.trash.includes), [same(trashed)]);
    expect(codes.where(CodeFilter.all.includes), [same(active), same(named)]);
  });
}
