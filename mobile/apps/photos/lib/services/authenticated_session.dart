import 'dart:io';

import 'package:ente_base/models/accounts.dart';
import 'package:ente_frb/session.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/accounts.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/session.dart';

Session? _session;
String? _sessionKey;
Future<Session>? _withPqKey;
final _logins = Expando<Object>();

Object loginIdentity(Session session) => _logins[session] ??= Object();

Session authenticatedSession() {
  final config = Configuration.instance;
  final authToken = config.getToken();
  final userId = config.getUserID();
  if (authToken == null || userId == null || !config.hasConfiguredAccount()) {
    throw StateError('Authenticated session is not available');
  }
  final baseUrl = endpointConfig.endpoint;
  final key = '$baseUrl|$userId';
  final current = _session;
  if (current != null && _sessionKey == key) {
    current.updateAuthToken(authToken: authToken);
    return current;
  }

  final keyAttributes = config.getKeyAttributes();
  if (keyAttributes == null) {
    throw StateError('Authenticated session is not available');
  }
  final encryptedRecoveryKey = keyAttributes.recoveryKeyEncryptedWithMasterKey;
  final recoveryKeyNonce = keyAttributes.recoveryKeyDecryptionNonce;
  if (encryptedRecoveryKey == null ||
      encryptedRecoveryKey.isEmpty ||
      recoveryKeyNonce == null ||
      recoveryKeyNonce.isEmpty) {
    throw StateError('Recovery key is not available');
  }
  final services = ServiceLocator.instance;
  final opened = openSession(
    input: OpenSessionInput(
      baseUrl: baseUrl,
      authToken: authToken,
      userId: userId,
      masterKey: config.getKey()!,
      keyAttributes: SessionKeyAttributes(
        publicKey: keyAttributes.publicKey,
        encryptedSecretKey: keyAttributes.encryptedSecretKey,
        secretKeyDecryptionNonce: keyAttributes.secretKeyDecryptionNonce,
        recoveryKeyEncryptedWithMasterKey: encryptedRecoveryKey,
        recoveryKeyDecryptionNonce: recoveryKeyNonce,
        pqKeyAttributes: accountsPqKeyAttributes(keyAttributes.pqKeyAttributes),
      ),
      userAgent:
          services.enteDio.options.headers[HttpHeaders.userAgentHeader]
              as String,
      clientPackage: services.packageInfo.packageName,
      clientVersion: services.packageInfo.version,
    ),
  );
  clearAuthenticatedSession();
  _session = opened;
  _sessionKey = key;
  return opened;
}

Future<Session> authenticatedSessionWithPqKey() async {
  final session = authenticatedSession();
  if (acceptsPq(session: session)) return session;
  return _withPqKey ??= _openWithPqKey(session).onError((Object e, s) {
    if (identical(session, _session)) _withPqKey = null;
    Error.throwWithStackTrace(e, s);
  });
}

Future<Session> _openWithPqKey(Session session) async {
  final requested = await requestPqKey(session: session);
  if (requested != null && identical(session, _session)) {
    final config = Configuration.instance;
    await config.setKeyAttributes(
      config.getKeyAttributes()!.copyWith(pqKeyAttributes: requested.toMap()),
    );
  }
  if (!identical(session, _session)) {
    throw StateError('Authenticated session is not available');
  }
  if (requested == null) return session;
  final key = _sessionKey;
  _session = null;
  final upgraded = authenticatedSession();
  if (_sessionKey == key) _logins[upgraded] = loginIdentity(session);
  return upgraded;
}

void clearAuthenticatedSession() {
  _session?.dispose();
  _session = null;
  _sessionKey = null;
  _withPqKey = null;
}
