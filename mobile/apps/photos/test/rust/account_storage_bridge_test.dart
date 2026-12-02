import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/user_details.dart';
import 'package:photos/src/rust/frb_generated.dart';

const _gb = 1 << 30;

UserDetails _details({Map<String, Object>? familyData}) => UserDetails.fromJson(
  jsonEncode({
    'email': 'member@example.org',
    'usage': 3 * _gb,
    'storageBonus': 10 * _gb,
    'subscription': {
      'productID': 'free',
      'storage': 10 * _gb,
      'originalTransactionID': '',
      'paymentProvider': '',
      'expiryTime': 1,
      'price': '',
      'period': '',
    },
    'familyData': ?familyData,
  }),
);

Map<String, Object> _family({int? memberLimit}) => {
  'storage': 200 * _gb,
  'expiryTime': 1,
  'members': [
    {
      'id': 'admin',
      'email': 'admin@example.org',
      'isAdmin': true,
      'status': 'SELF',
      'usage': 206 * _gb,
    },
    {
      'id': 'member',
      'email': ' member@example.org ',
      'isAdmin': false,
      'status': 'ACCEPTED',
      'usage': 3 * _gb,
      'storageLimit': ?memberLimit,
    },
    {
      'id': 'invited',
      'email': 'invited@example.org',
      'isAdmin': false,
      'status': 'INVITED',
      'usage': 30 * _gb,
    },
  ],
};

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  test(
    'storage totals come from Rust for personal, family and limited accounts',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      addTearDown(EntePhotosRust.dispose);

      final personal = _details();
      expect(personal.getTotalStorage(), 20 * _gb);
      expect(personal.getFamilyOrPersonalUsage(), 3 * _gb);
      expect(personal.getFreeStorage(), 17 * _gb);
      expect(personal.familyMemberStorageLimit(), isNull);

      final family = _details(familyData: _family());
      expect(family.getTotalStorage(), 210 * _gb);
      expect(family.getFamilyOrPersonalUsage(), 209 * _gb);
      expect(family.getFreeStorage(), 1 * _gb);
      expect(family.storage.used, 209 * _gb);
      expect(family.storage.total, 210 * _gb);

      final limited = _details(familyData: _family(memberLimit: 5 * _gb));
      expect(limited.getTotalStorage(), 210 * _gb);
      expect(limited.getFamilyOrPersonalUsage(), 209 * _gb);
      expect(limited.familyMemberStorageLimit(), 5 * _gb);
      expect(limited.getFreeStorage(), 2 * _gb);
      expect(limited.storage.used, 3 * _gb);
      expect(limited.storage.total, 5 * _gb);
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
