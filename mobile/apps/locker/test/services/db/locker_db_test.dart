import 'package:ente_sharing/models/user.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/services/collections/models/collection.dart';
import 'package:locker/services/configuration.dart';
import 'package:locker/services/db/locker_db.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../test_utils/configuration_test_util.dart';

void main() {
  test('a shared folder removed by its owner is marked deleted', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await setupLockerConfigurationForTest('locker_db');
    addTearDown(() async {
      clearLockerConfigurationTestHandlers();
      await root.delete(recursive: true);
    });
    await Configuration.instance.setUserID(1);
    await LockerDB.instance.init();
    final db = await openDatabase(p.join(root.path, LockerDB.databaseName));
    addTearDown(db.close);
    await db.insert('collections', {
      'id': 7,
      'owner_id': 2,
      'type': 'folder',
      'updation_time': 10,
      'encrypted_key': 'sealed',
      'payload_encrypted_data': 'data',
      'payload_decryption_nonce': 'nonce',
    });

    await LockerDB.instance.updateCollections([
      Collection(
        7,
        User(id: 2, email: ''),
        null,
        null,
        null,
        null,
        null,
        CollectionType.folder,
        CollectionAttributes(),
        [],
        [],
        20,
        isDeleted: true,
      ),
    ]);

    final row = (await db.query('collections')).single;
    expect(row['is_deleted'], 1);
    expect(row['updation_time'], 20);
    expect(row['encrypted_key'], 'sealed');
  });
}
