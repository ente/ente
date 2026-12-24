import 'package:ente_auth/models/watch/state.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:material_ui/material_ui.dart';

class WatchOmittedAccounts extends StatelessWidget {
  const WatchOmittedAccounts({super.key, required this.accounts});

  final List<OmittedAccount> accounts;

  @override
  Widget build(BuildContext context) => Material(
    color: context.componentColors.fillLight,
    borderRadius: BorderRadius.circular(Radii.button),
    clipBehavior: Clip.hardEdge,
    child: ExpansionTile(
      title: Text(
        accounts.length == 1
            ? pendingTranslation("1 account couldn't be added to your watch.")
            : pendingTranslation(
                "${accounts.length} accounts couldn't be added to your watch.",
              ),
      ),
      children: [
        for (final account in accounts)
          ListTile(
            title: Text(
              account.label.isEmpty
                  ? pendingTranslation("Unreadable account")
                  : account.label,
            ),
            subtitle: account.isHotp
                ? Text(context.strings.notSupportedForHOTP)
                : null,
          ),
      ],
    ),
  );
}
