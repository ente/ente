import 'package:flutter_test/flutter_test.dart';
import 'package:locker/services/collections/models/collection.dart';
import 'package:locker/services/files/sync/models/file.dart';

void main() {
  test('file metadata is reused until the corresponding JSON changes', () {
    final file = EnteFile()
      ..title = 'Original'
      ..mMdEncodedJson = '{"visibility":1}'
      ..pubMmdEncodedJson =
          '{"editedName":"First","info":{"type":"note","data":{"content":"Old"}}}';

    final private = file.magicMetadata;
    final public = file.pubMagicMetadata;
    expect(private.visibility, 1);
    expect(file.displayName, 'First');
    expect(file.pubMagicMetadata, same(public));

    file.pubMmdEncodedJson =
        '{"editedName":"Second","info":{"type":"note","data":{"content":"New"}}}';
    expect(file.displayName, 'Second');
    expect(file.pubMagicMetadata.info?['data']['content'], 'New');
    expect(file.magicMetadata, same(private));

    file.mMdEncodedJson = null;
    file.pubMmdEncodedJson = null;
    expect(file.magicMetadata.visibility, 0);
    expect(file.displayName, 'Original');
    expect(file.pubMagicMetadata.info, isNull);
  });

  test('collection metadata is refreshed independently for each field', () {
    final collection =
        Collection.fromMap({
            'id': 1,
            'owner': {'id': 1, 'email': ''},
            'type': 'folder',
            'attributes': <String, dynamic>{},
            'updationTime': 0,
          })
          ..mMdEncodedJson = '{"order":1}'
          ..mMdPubEncodedJson = '{"asc":true}'
          ..sharedMmdJson = '{"mute":true}';

    final private = collection.magicMetadata;
    final public = collection.pubMagicMetadata;
    final shared = collection.sharedMagicMetadata;
    collection.mMdPubEncodedJson = '{"asc":true}';
    expect(collection.pubMagicMetadata, same(public));

    collection.mMdPubEncodedJson = '{"asc":false}';
    expect(collection.pubMagicMetadata.asc, isFalse);
    expect(collection.magicMetadata, same(private));
    expect(collection.sharedMagicMetadata, same(shared));

    collection.mMdEncodedJson = '{"order":2}';
    collection.sharedMmdJson = null;
    expect(collection.magicMetadata.order, 2);
    expect(collection.sharedMagicMetadata.mute, isNull);
  });
}
