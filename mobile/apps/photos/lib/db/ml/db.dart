import "dart:io" show File;

import "package:path/path.dart" show join;
import "package:path_provider/path_provider.dart";
import "package:photos/db/ml/base.dart";
import "package:photos/db/ml/rust_db.dart";

class MLDataDB {
  MLDataDB._();

  static const localGalleryDatabaseName = "ente.ml.offline.db";

  static IMLDataDB<int> get instance => RustMLDataDB.instance;
  static IMLDataDB<int> get localGalleryInstance =>
      RustMLDataDB.localGalleryInstance;

  static Future<bool> hasLocalGalleryDatabase() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    return File(
      join(documentsDirectory.path, localGalleryDatabaseName),
    ).exists();
  }

  static Future<void> releaseVectorIndexes() async {
    await RustMLDataDB.instance.releaseVectorIndexes();
    await RustMLDataDB.localGalleryInstance.releaseVectorIndexes();
  }
}
