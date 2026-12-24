import 'package:ente_frb/accounts.dart' show KeyAttributes;
import 'package:ente_frb/session.dart' show Session;
import 'package:flutter/widgets.dart';

abstract class AccountSettingsHost {
  Session session();
  KeyAttributes get keyAttributes;
  String? getEmail();
  Future<void> onEmailMfaChanged(bool enabled);
  Future<void> logoutLocally();
  Future<void> logoutThisDevice(BuildContext context);
}

class AccountSettings {
  AccountSettings._privateConstructor();

  static final AccountSettings instance = AccountSettings._privateConstructor();

  AccountSettingsHost? _host;

  void init({required AccountSettingsHost host}) {
    _host = host;
  }

  AccountSettingsHost get host {
    final host = _host;
    if (host == null) {
      throw StateError('AccountSettings.init must be called first');
    }
    return host;
  }
}
