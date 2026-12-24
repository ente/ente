import 'dart:convert';

import "package:locker/services/files/sync/models/common_keys.dart";

const subTypeDefaultHidden = 1;
const subTypeSharedFilesCollection = 2;

const subTypeKey = 'subType';

const muteKey = "mute";

const orderKey = "order";

class CollectionMagicMetadata {
  // 0 = visible, 1 = archived, 2 = hidden.
  int visibility;

  int? subType;

  // Higher values give a collection higher display priority.
  int? order;

  CollectionMagicMetadata({required this.visibility, this.subType, this.order});

  Map<String, dynamic> toJson() {
    final result = {magicKeyVisibility: visibility};
    if (subType != null) {
      result[subTypeKey] = subType!;
    }
    if (order != null) {
      result[orderKey] = order!;
    }
    return result;
  }

  factory CollectionMagicMetadata.fromEncodedJson(String encodedJson) =>
      CollectionMagicMetadata.fromJson(jsonDecode(encodedJson));

  factory CollectionMagicMetadata.fromJson(dynamic json) =>
      CollectionMagicMetadata.fromMap(json);

  static CollectionMagicMetadata fromMap(Map<String, dynamic> map) {
    return CollectionMagicMetadata(
      visibility: map[magicKeyVisibility] ?? visibleVisibility,
      subType: map[subTypeKey],
      order: map[orderKey],
    );
  }
}

class CollectionPubMagicMetadata {
  static const _sortByFileName = "fileName";

  bool? asc;

  String? sortBy;

  bool get isNameAscending => sortBy != _sortByFileName || asc == true;

  int? coverID;

  CollectionPubMagicMetadata({this.asc, this.sortBy, this.coverID});

  static Map<String, dynamic> nameSortUpdate({required bool ascending}) => {
    "asc": ascending,
    "sortBy": _sortByFileName,
  };

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> result = {"asc": asc ?? false};
    if (sortBy != null) {
      result["sortBy"] = sortBy!;
    }
    if (coverID != null) {
      result["coverID"] = coverID!;
    }
    return result;
  }

  factory CollectionPubMagicMetadata.fromEncodedJson(String encodedJson) =>
      CollectionPubMagicMetadata.fromJson(jsonDecode(encodedJson));

  factory CollectionPubMagicMetadata.fromJson(dynamic json) =>
      CollectionPubMagicMetadata.fromMap(json);

  static CollectionPubMagicMetadata fromMap(Map<String, dynamic> map) {
    return CollectionPubMagicMetadata(
      asc: map["asc"] as bool?,
      sortBy: map["sortBy"] as String?,
      coverID: map["coverID"],
    );
  }
}

class ShareeMagicMetadata {
  // 0 = visible, 1 = archived, 2 = hidden.
  int visibility;

  bool? mute;

  ShareeMagicMetadata({required this.visibility, this.mute});

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> result = {magicKeyVisibility: visibility};
    if (mute != null) {
      result[muteKey] = mute!;
    }
    return result;
  }

  factory ShareeMagicMetadata.fromEncodedJson(String encodedJson) =>
      ShareeMagicMetadata.fromJson(jsonDecode(encodedJson));

  factory ShareeMagicMetadata.fromJson(dynamic json) =>
      ShareeMagicMetadata.fromMap(json);

  static ShareeMagicMetadata fromMap(Map<String, dynamic> map) {
    return ShareeMagicMetadata(
      visibility: map[magicKeyVisibility] ?? visibleVisibility,
      mute: map[muteKey],
    );
  }
}
