import 'package:ente_base/models/accounts.dart';
import 'package:ente_base/models/key_attributes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the PQ key stays with the key attributes', () {
    final pqKeyAttributes = {
      'publicKey': 'pq-public-key',
      'encryptedSecretKey': 'pq-encrypted-secret-key',
      'secretKeyDecryptionNonce': 'pq-secret-key-nonce',
    };
    final fromSignIn = KeyAttributes.fromMap({
      'kekSalt': 'kek-salt',
      'encryptedKey': 'encrypted-key',
      'keyDecryptionNonce': 'key-nonce',
      'publicKey': 'public-key',
      'encryptedSecretKey': 'encrypted-secret-key',
      'secretKeyDecryptionNonce': 'secret-key-nonce',
      'memLimit': 67108864,
      'opsLimit': 2,
      'masterKeyEncryptedWithRecoveryKey': 'encrypted-master-key',
      'masterKeyDecryptionNonce': 'master-key-nonce',
      'recoveryKeyEncryptedWithMasterKey': 'encrypted-recovery-key',
      'recoveryKeyDecryptionNonce': 'recovery-key-nonce',
      'pqKeyAttributes': pqKeyAttributes,
    });

    final saved = KeyAttributes.fromJson(
      fromSignIn.copyWith(kekSalt: 'new-kek-salt').toJson(),
    );
    final forRust = accountsKeyAttributes(saved.toMap());

    expect(forRust.pqKeyAttributes?.publicKey, 'pq-public-key');
    expect(
      KeyAttributes.fromMap(forRust.toMap()).pqKeyAttributes,
      pqKeyAttributes,
    );
  });
}
