import "package:ente_strings/ente_strings.dart";
import 'package:material_ui/material_ui.dart';
import "package:photos/service_locator.dart";

class DeveloperSettingsWidget extends StatelessWidget {
  const DeveloperSettingsWidget({super.key});

  @override
  Widget build(BuildContext context) {
    if (!endpointConfig.isProduction) {
      final endpoint = endpointConfig.endpoint;
      final endpointURI = Uri.parse(endpoint);
      return Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Text(
          context.strings.customEndpoint(
            endpoint: "${endpointURI.host}:${endpointURI.port}",
          ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    } else {
      return const SizedBox.shrink();
    }
  }
}
