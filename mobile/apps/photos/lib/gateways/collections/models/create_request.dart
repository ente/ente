import "package:photos/gateways/collections/models/metadata.dart";
import 'package:photos/models/collection/collection.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/collections.dart';

class CreateRequest {
  LockedCollectionKey key;
  String encryptedName;
  String nameDecryptionNonce;
  CollectionType type;
  CollectionAttributes? attributes;
  MetadataRequest? magicMetadata;

  CreateRequest({
    required this.key,
    required this.encryptedName,
    required this.nameDecryptionNonce,
    required this.type,
    this.attributes,
    this.magicMetadata,
  });

  CreateRequest copyWith({
    LockedCollectionKey? key,
    String? encryptedName,
    String? nameDecryptionNonce,
    CollectionType? type,
    CollectionAttributes? attributes,
    MetadataRequest? magicMetadata,
  }) => CreateRequest(
    key: key ?? this.key,
    encryptedName: encryptedName ?? this.encryptedName,
    nameDecryptionNonce: nameDecryptionNonce ?? this.nameDecryptionNonce,
    type: type ?? this.type,
    attributes: attributes ?? this.attributes,
    magicMetadata: magicMetadata ?? this.magicMetadata,
  );

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{};
    map['encryptedKey'] = key.encryptedKey;
    map['keyDecryptionNonce'] = key.keyDecryptionNonce;
    map['kekEncryptedKey'] = key.kekEncryptedKey;
    map['kekKeyDecryptionNonce'] = key.kekKeyDecryptionNonce;
    map['encryptedName'] = encryptedName;
    map['nameDecryptionNonce'] = nameDecryptionNonce;
    map['type'] = typeToString(type);
    if (attributes != null) {
      map['attributes'] = attributes!.toMap();
    }
    if (magicMetadata != null) {
      map['magicMetadata'] = magicMetadata!.toJson();
    }
    return map;
  }
}
