import 'package:ente_frb/accounts.dart';
import 'package:logging/logging.dart';

Future<void> logoutRemotely(
  AccountsClient client, {
  required String token,
  required bool isProduction,
}) async {
  try {
    await client.logout(token: token);
  } on AccountsError catch (e) {
    if (isProduction) rethrow;
    Logger('AccountSettings').info('Custom endpoint logout failed', e);
  }
}
