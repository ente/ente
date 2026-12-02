import 'dart:convert';

import 'package:collection/collection.dart';
import "package:ente_frb/accounts.dart"
    show FamilyStorage, MemberStorage, Storage, StorageSummary;
import "package:photos/gateways/billing/models/subscription.dart";
import "package:photos/gateways/storage_bonus/models/bonus.dart";
import "package:photos/src/rust/third_party/ente_frb_lib/accounts.dart"
    show storageSummary;

enum FamilyMemberStatus {
  self("SELF"),
  closed("CLOSED"),
  invited("INVITED"),
  accepted("ACCEPTED"),
  declined("DECLINED"),
  revoked("REVOKED"),
  removed("REMOVED"),
  left("LEFT");

  const FamilyMemberStatus(this.serverValue);

  final String serverValue;

  static FamilyMemberStatus fromServerValue(String? value) {
    return FamilyMemberStatus.values.firstWhereOrNull(
          (status) => status.serverValue == value,
        ) ??
        FamilyMemberStatus.accepted;
  }
}

class UserDetails {
  final String email;
  final int usage;
  final int fileCount;
  final int storageBonus;
  final int sharedCollectionsCount;
  final Subscription subscription;
  final FamilyData? familyData;
  final ProfileData? profileData;
  final BonusData? bonusData;

  const UserDetails(
    this.email,
    this.usage,
    this.fileCount,
    this.storageBonus,
    this.sharedCollectionsCount,
    this.subscription,
    this.familyData,
    this.profileData,
    this.bonusData,
  );

  bool isPartOfFamily() {
    return familyData?.members?.isNotEmpty ?? false;
  }

  bool hasPaidAddon() {
    return bonusData?.getAddOnBonuses().isNotEmpty ?? false;
  }

  FamilyMember? currentFamilyMember() {
    if (familyData?.members == null) {
      return null;
    }
    return familyData!.members!.firstWhereOrNull(
      (member) => member.email.trim() == email.trim(),
    );
  }

  bool isFamilyAdmin() {
    assert(isPartOfFamily(), "verify user is part of family before calling");
    final FamilyMember currentUserMember = currentFamilyMember()!;
    return currentUserMember.isAdmin;
  }

  bool hasConfiguredFamily() {
    final currentUserMember = currentFamilyMember();
    if (currentUserMember == null) {
      return false;
    }
    if (!currentUserMember.isAdmin) {
      return true;
    }
    return familyData!.members!.any(
      (member) => member.email.trim() != email.trim(),
    );
  }

  StorageSummary get storage {
    final family = familyData;
    return storageSummary(
      storage: Storage(
        email: email,
        usage: usage,
        subscriptionStorage: subscription.storage,
        bonus: storageBonus,
        family: family == null
            ? null
            : FamilyStorage(
                storage: family.storage,
                members: [
                  for (final member in family.members ?? const <FamilyMember>[])
                    MemberStorage(
                      email: member.email,
                      usage: member.usage,
                      active: member.isActive,
                      limit: member.storageLimit,
                    ),
                ],
              ),
      ),
    );
  }

  int getFamilyOrPersonalUsage() => storage.planUsed;

  int getFreeStorage() => storage.free;

  int getTotalStorage() => storage.planTotal;

  int? familyMemberStorageLimit() => storage.memberLimit;

  int getPlanPlusAddonStorage() {
    return (isPartOfFamily() ? familyData!.storage : subscription.storage) +
        bonusData!.totalAddOnBonus();
  }

  factory UserDetails.fromMap(Map<String, dynamic> map) {
    final profileData = map['profileData'];
    return UserDetails(
      map['email'] as String,
      map['usage'] as int,
      (map['fileCount'] ?? 0) as int,
      (map['storageBonus'] ?? 0) as int,
      (map['sharedCollectionsCount'] ?? 0) as int,
      Subscription.fromMap(map['subscription']),
      map['familyData'] != null ? FamilyData.fromMap(map['familyData']) : null,
      profileData == null ? null : ProfileData.fromJson(profileData),
      BonusData.fromJson(map['bonusData']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'email': email,
      'usage': usage,
      'fileCount': fileCount,
      'storageBonus': storageBonus,
      'sharedCollectionsCount': sharedCollectionsCount,
      'subscription': subscription.toMap(),
      'familyData': familyData?.toMap(),
      'profileData': profileData?.toJson(),
      'bonusData': bonusData?.toJson(),
    };
  }

  String toJson() => json.encode(toMap());

  factory UserDetails.fromJson(String source) =>
      UserDetails.fromMap(json.decode(source));
}

class FamilyMember {
  final String email;
  final int usage;
  final String id;
  final int? userID;
  final bool isAdmin;
  final FamilyMemberStatus status;
  final int? storageLimit;

  FamilyMember(
    this.email,
    this.usage,
    this.id,
    this.userID,
    this.isAdmin,
    this.status,
    this.storageLimit,
  );

  bool get isPending => status == FamilyMemberStatus.invited;

  bool get isActive =>
      status == FamilyMemberStatus.accepted ||
      status == FamilyMemberStatus.self;

  factory FamilyMember.fromMap(Map<String, dynamic> map) {
    return FamilyMember(
      (map['email'] ?? '') as String,
      (map['usage'] ?? 0) as int,
      map['id'] as String,
      map['userID'] as int?,
      map['isAdmin'] as bool,
      FamilyMemberStatus.fromServerValue(map['status'] as String?),
      map['storageLimit'] as int?,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'email': email,
      'usage': usage,
      'id': id,
      'userID': userID,
      'isAdmin': isAdmin,
      'status': status.serverValue,
      'storageLimit': storageLimit,
    };
  }

  String toJson() => json.encode(toMap());

  factory FamilyMember.fromJson(String source) =>
      FamilyMember.fromMap(json.decode(source));
}

class ProfileData {
  bool isEmailMFAEnabled;
  bool? isTwoFactorEnabled;

  ProfileData({this.isEmailMFAEnabled = false, this.isTwoFactorEnabled});

  factory ProfileData.fromJson(Map<String, dynamic> json) {
    return ProfileData(
      isEmailMFAEnabled: json['isEmailMFAEnabled'] ?? false,
      isTwoFactorEnabled: json['isTwoFactorEnabled'],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'isEmailMFAEnabled': isEmailMFAEnabled,
      'isTwoFactorEnabled': isTwoFactorEnabled,
    };
  }

  String toJsonString() => json.encode(toJson());
}

class FamilyData {
  final List<FamilyMember>? members;

  final int storage;
  final int expiryTime;
  final int adminBonus;

  FamilyData(this.members, this.storage, this.expiryTime, this.adminBonus);

  FamilyMember? getMemberByID(String id) {
    return members!.firstWhereOrNull((element) => element.id == id);
  }

  static FamilyData fromMap(Map<String, dynamic> map) {
    assert(map['members'] != null && map['members'].length >= 0);
    final members = List<FamilyMember>.from(
      map['members'].map((x) => FamilyMember.fromMap(x)),
    );
    return FamilyData(
      members,
      map['storage'] as int,
      map['expiryTime'] as int,
      (map['adminBonus'] ?? 0) as int,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'members': members?.map((x) => x.toMap()).toList(),
      'storage': storage,
      'expiryTime': expiryTime,
      'adminBonus': adminBonus,
    };
  }

  String toJson() => json.encode(toMap());

  factory FamilyData.fromJson(String source) =>
      FamilyData.fromMap(json.decode(source));
}
