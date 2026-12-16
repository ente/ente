import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";

String collectionSortLabel(
  StringsLocalizations strings, {
  required bool ascending,
}) => ascending ? strings.sortAToZ : strings.sortZToA;

Future<bool?> showCollectionSortSheet(
  BuildContext context, {
  required bool ascending,
}) {
  return showBottomSheetComponent<bool>(
    context: context,
    builder: (sheetContext) => BottomSheetComponent(
      title: sheetContext.strings.sort,
      closeTooltip: sheetContext.strings.close,
      content: MenuGroupComponent(
        items: [
          for (final value in const [true, false])
            Semantics(
              selected: value == ascending,
              child: MenuComponent(
                title: collectionSortLabel(
                  sheetContext.strings,
                  ascending: value,
                ),
                trailing: value == ascending
                    ? Icon(
                        Icons.check,
                        color: sheetContext.componentColors.primary,
                      )
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(value),
              ),
            ),
        ],
      ),
    ),
  );
}
