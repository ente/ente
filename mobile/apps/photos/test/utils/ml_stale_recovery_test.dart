import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/utils/ml_stale_recovery.dart';

DioException _dioError({int? statusCode, Object? data}) {
  final options = RequestOptions(path: '/collections/file');
  return DioException(
    requestOptions: options,
    response: statusCode == null
        ? null
        : Response(requestOptions: options, statusCode: statusCode, data: data),
  );
}

void main() {
  group('collection probe error matchers', () {
    test('isCollectionNotAccessibleError matches only coded 403', () {
      expect(
        isCollectionNotAccessibleError(
          _dioError(
            statusCode: 403,
            data: {'code': 'COLLECTION_NOT_ACCESSIBLE'},
          ),
        ),
        isTrue,
      );
      expect(
        isCollectionNotAccessibleError(_dioError(statusCode: 403, data: {})),
        isFalse,
      );
      expect(
        isCollectionNotAccessibleError(
          _dioError(statusCode: 403, data: {'message': 'forbidden'}),
        ),
        isFalse,
      );
      expect(
        isCollectionNotAccessibleError(
          _dioError(statusCode: 404, data: {'code': 'FILE_NOT_FOUND_IN_ALBUM'}),
        ),
        isFalse,
      );
      expect(
        isCollectionNotAccessibleError(
          _dioError(statusCode: 410, data: {'code': 'FILE_NOT_FOUND_IN_ALBUM'}),
        ),
        isFalse,
      );
      expect(
        isCollectionNotAccessibleError(
          _dioError(statusCode: 403, data: '<html>403</html>'),
        ),
        isFalse,
      );
      expect(isCollectionNotAccessibleError(_dioError()), isFalse);
    });

    test('isFileMissingFromAlbumError matches only coded 404 and 410', () {
      expect(
        isFileMissingFromAlbumError(
          _dioError(statusCode: 404, data: {'code': 'FILE_NOT_FOUND_IN_ALBUM'}),
        ),
        isTrue,
      );
      expect(
        isFileMissingFromAlbumError(
          _dioError(statusCode: 410, data: {'code': 'FILE_NOT_FOUND_IN_ALBUM'}),
        ),
        isTrue,
      );
      expect(
        isFileMissingFromAlbumError(_dioError(statusCode: 404, data: {})),
        isFalse,
      );
      expect(
        isFileMissingFromAlbumError(
          _dioError(
            statusCode: 403,
            data: {'code': 'COLLECTION_NOT_ACCESSIBLE'},
          ),
        ),
        isFalse,
      );
      expect(
        isFileMissingFromAlbumError(
          _dioError(statusCode: 404, data: '<html>404</html>'),
        ),
        isFalse,
      );
      expect(isFileMissingFromAlbumError(_dioError()), isFalse);
    });
  });

  group('stale collection probe and pruning planners', () {
    test('picks one sample file per distinct uncached collection', () {
      final result = collectUncachedCollectionProbes(
        const [
          (
            uploadedFileID: 1,
            instructionCollectionID: 10,
            currentCollectionIDs: {10},
          ),
          (
            uploadedFileID: 2,
            instructionCollectionID: 10,
            currentCollectionIDs: {10, 20},
          ),
          (
            uploadedFileID: 3,
            instructionCollectionID: 30,
            currentCollectionIDs: {30},
          ),
        ],
        uncachedCollectionIDs: const {10, 20},
      );

      expect(result.collectionSamples, {10: 1, 20: 2});
      expect(result.syncDroppedIds, isEmpty);
    });

    test('handles dead and live collection membership accurately', () {
      const pending = [
        (
          uploadedFileID: 1,
          instructionCollectionID: 10,
          currentCollectionIDs: {10, 20},
        ),
        (
          uploadedFileID: 2,
          instructionCollectionID: 20,
          currentCollectionIDs: {10, 20},
        ),
        (
          uploadedFileID: 3,
          instructionCollectionID: 10,
          currentCollectionIDs: {10},
        ),
      ];

      final plan = planStaleCollectionPruning(
        pending,
        syncDroppedIds: const {},
        deadCollections: const {10},
      );

      expect(plan.droppedIds, {1, 3});
      expect(plan.staleFileIds, {3});
    });

    test('drops files whose rows or instruction row vanished during sync', () {
      const pending = [
        (
          uploadedFileID: 1,
          instructionCollectionID: 10,
          currentCollectionIDs: <int>{},
        ),
        (
          uploadedFileID: 2,
          instructionCollectionID: 10,
          currentCollectionIDs: {20},
        ),
      ];

      final probes = collectUncachedCollectionProbes(
        pending,
        uncachedCollectionIDs: const {},
      );
      final plan = planStaleCollectionPruning(
        pending,
        syncDroppedIds: probes.syncDroppedIds,
        deadCollections: const {},
      );

      expect(probes.collectionSamples, isEmpty);
      expect(plan.droppedIds, {1, 2});
      expect(plan.staleFileIds, isEmpty);
    });

    test('drops nothing when probe succeeds and rows remain intact', () {
      const pending = [
        (
          uploadedFileID: 1,
          instructionCollectionID: 10,
          currentCollectionIDs: {10},
        ),
      ];

      final probes = collectUncachedCollectionProbes(
        pending,
        uncachedCollectionIDs: const {10},
      );
      final plan = planStaleCollectionPruning(
        pending,
        syncDroppedIds: probes.syncDroppedIds,
        deadCollections: const {},
      );

      expect(plan.droppedIds, isEmpty);
      expect(plan.staleFileIds, isEmpty);
    });
  });
}
