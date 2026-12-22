import 'package:flutter_test/flutter_test.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/services/entity_service.dart';
import 'package:photos/services/library_sharing_store.dart';
import 'package:photos/src/rust/api/user_entity_api.dart' show UserEntityError;

void main() {
  test('propagates remote sync failure', () async {
    const error = UserEntityError.other(message: 'diff failed');
    final entityService = _FailingSyncEntityService(error);

    await expectLater(
      LibrarySharingEntityStore(entityService).sync(),
      throwsA(same(error)),
    );
  });
}

class _FailingSyncEntityService implements EntityService {
  _FailingSyncEntityService(this._error);

  final Object _error;

  @override
  Future<int> syncEntity(EntityType type) async => throw _error;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
