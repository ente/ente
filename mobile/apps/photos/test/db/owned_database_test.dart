import "dart:io";
import "dart:isolate";

import "package:flutter_test/flutter_test.dart";
import "package:path/path.dart";
import "package:photos/db/common/base.dart";

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync("owned_database_test");
  });

  tearDown(() => directory.deleteSync(recursive: true));

  test("connections close when the isolate that opened them exits", () async {
    for (var round = 0; round < 20; round++) {
      expect(await _openAndExit(directory.path), isTrue);

      final timeout = Stopwatch()..start();
      while (_hasOpenFiles(directory.path)) {
        if (timeout.elapsed > const Duration(seconds: 10)) {
          fail("Connections are still open in round $round");
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
  }, skip: Platform.isLinux ? false : "Lists open files through /proc");
}

/// Returns whether the databases had open files before the isolate exited.
Future<bool> _openAndExit(String directory) => Isolate.run(() async {
  await Future.wait([
    for (var i = 0; i < 4; i++) _use(join(directory, "$i.db")),
  ]);
  return _hasOpenFiles(directory);
});

Future<void> _use(String path) async {
  final database = openOwnedDatabase(path, maxReaders: 2);
  await database.execute("CREATE TABLE IF NOT EXISTS items (id INTEGER)");
  await database.execute("INSERT INTO items VALUES (1)");
  await Future.wait([
    database.getAll("SELECT * FROM items"),
    database.getAll("SELECT COUNT(*) FROM items"),
  ]);
}

bool _hasOpenFiles(String directory) {
  return Directory("/proc/self/fd").listSync(followLinks: false).any((entry) {
    try {
      return Link(entry.path).targetSync().startsWith(directory);
    } on FileSystemException {
      return false;
    }
  });
}
