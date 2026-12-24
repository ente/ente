import 'package:ente_account_settings/src/account_settings_host.dart';
import 'package:ente_account_settings/src/ui/verify_password_page.dart';
import 'package:ente_frb/accounts.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:material_ui/material_ui.dart';

(String, String) changeEmailError(BuildContext context, Object error) {
  final strings = context.strings;
  if (error == const AccountsError.incorrectEmailCode()) {
    return (strings.incorrectCode, strings.authenticationFailedPleaseTryAgain);
  }
  final message = switch (error) {
    const AccountsError.emailAlreadyInUse() => strings.thisEmailIsAlreadyInUse,
    const AccountsError.emailCodeExpired() =>
      strings.yourVerificationCodeHasExpired,
    const AccountsError.emailCodeRateLimited() => strings.tooManyCodeRequests,
    const AccountsError.sessionInvalid() => strings.sessionExpired,
    AccountsError_Network() => strings.networkConnectionRefusedErr,
    _ => strings.verificationFailedPleaseTryAgain,
  };
  return (strings.oops, message);
}

Future<void> setEmailVerification(BuildContext context, bool enabled) async {
  final host = AccountSettings.instance.host;
  try {
    await host.session().setEmailMfa(enabled: enabled);
  } on AccountsError_SrpNotConfigured {
    if (!context.mounted) {
      return;
    }
    final verified = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => const VerifyPasswordPage()));
    if (verified != true) return;
    await host.session().setEmailMfa(enabled: enabled);
  }
  await host.onEmailMfaChanged(enabled);
}
