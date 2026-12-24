import 'package:ente_auth/models/code.dart';
import 'package:ente_strings/ente_strings.dart';

extension type const CodeFilter._(Object _value) {
  const CodeFilter.tag(String name) : this._(name);

  static const all = CodeFilter._(#all);
  static const untagged = CodeFilter._(#untagged);
  static const trash = CodeFilter._(#trash);

  String? get tagName => _value is String ? _value : null;

  String label(StringsLocalizations strings) => switch (_value) {
    #all => strings.all,
    #untagged => strings.untagged,
    #trash => strings.trash,
    _ => _value as String,
  };

  String? get semanticsIdentifier => switch (_value) {
    #all => 'auth_filter_all',
    #untagged => 'auth_filter_untagged',
    #trash => 'auth_filter_trash',
    _ => null,
  };

  bool includes(Code code) {
    if (code.hasError || code.isTrashed != (this == trash)) return false;
    return switch (_value) {
      #untagged => code.display.tags.every((tag) => tag.isEmpty),
      String tag => code.display.tags.contains(tag),
      _ => true,
    };
  }
}
