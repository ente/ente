import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/search_service.dart";
import "package:photos/ui/map/map_screen.dart";
import "package:photos/ui/notification/toast.dart";

Future<void> openSearchMap(BuildContext context) async {
  if (!mapEnabled) {
    try {
      await setMapEnabled(true);
      if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
    } catch (e) {
      if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      showShortToast(context, context.strings.somethingWentWrong);
      return;
    }
  }

  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (context) =>
          MapScreen(filesFutureFn: SearchService.instance.getAllFilesForSearch),
    ),
  );
}
