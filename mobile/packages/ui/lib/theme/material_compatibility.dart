import 'package:material_ui/material_ui.dart';

Widget buildWithLegacyMaterial(BuildContext context, Widget? child) {
  // ignore: deprecated_member_use
  return MaterialUiCompatibilityBridge(
    child: IconTheme(data: Theme.of(context).iconTheme, child: child!),
  );
}

WidgetBuilder materialSheetBuilder(BuildContext context, Widget child) {
  final sheet = Localizations.override(
    context: context,
    child: Theme(
      data: Theme.of(context),
      child: Material(type: MaterialType.transparency, child: child),
    ),
  );
  return (_) => sheet;
}
