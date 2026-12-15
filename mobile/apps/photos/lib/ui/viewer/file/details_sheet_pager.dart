import "package:flutter/widgets.dart";
import "package:photos/models/file/file.dart";

class DetailsSheetPager extends InheritedWidget {
  final List<EnteFile> files;
  final ValueChanged<EnteFile> onFileChanged;

  const DetailsSheetPager({
    super.key,
    required this.files,
    required this.onFileChanged,
    required super.child,
  });

  static DetailsSheetPager? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DetailsSheetPager>();

  @override
  bool updateShouldNotify(DetailsSheetPager oldWidget) => false;
}
