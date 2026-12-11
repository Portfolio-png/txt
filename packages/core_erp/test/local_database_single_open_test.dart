import 'dart:io';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/database/sync_metadata_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Every repository asks for the local copy as the app starts, most of them
// before the first open has finished. Each used to start an open of its own.
// On a copy still being made, the second found tables and no stamp, took it
// for one from before stamps, and deleted the file under the first: a new
// computer (and any computer just after a rebuild) logged "Replica rebuilt …
// database has already been closed" and ran without a copy until the next
// launch. Seen in the real app on 2026-12-09 (doc 19, L14).

void main() {
  late Directory dir;
  late String path;
  final helper = LocalDatabaseHelper.instance;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('paper-single-open-');
    path = p.join(dir.path, 'replica', 'paper_local.db');
    LocalDatabaseHelper.lastRebuildReason = null;
  });

  tearDown(() async {
    await helper.close();
    helper.debugOpen = null;
    await dir.delete(recursive: true);
  });

  test('everyone who asks while the copy is being made shares one open', () async {
    var opens = 0;
    helper.debugOpen = () {
      opens += 1;
      return LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    };

    // As at sign-in: the replica starts, and a dozen repositories ask at once.
    final all = await Future.wait(<Future<Database>>[
      for (var i = 0; i < 12; i += 1) helper.database,
    ]);

    expect(opens, 1);
    expect(all.toSet(), hasLength(1));
    expect(LocalDatabaseHelper.lastRebuildReason, isNull, reason: 'nobody threw the new copy away');
    expect(all.first.isOpen, isTrue);
    expect(await SyncMetadataStore(all.first).read(SyncMetadataStore.schemaVersionKey), LocalDatabaseHelper.schemaStamp);
    // And asked again later, it is the same one.
    expect(await helper.database, same(all.first));
    expect(opens, 1);
  });

  test('an open that fails is tried again by the next one who asks', () async {
    var opens = 0;
    helper.debugOpen = () async {
      opens += 1;
      if (opens == 1) throw const FileSystemException('disk full');
      return LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    };
    final first = <Future<Database>>[helper.database, helper.database];
    for (final asked in first) {
      await expectLater(asked, throwsA(isA<FileSystemException>()));
    }
    expect(opens, 1, reason: 'both waited on the one that failed');
    expect((await helper.database).isOpen, isTrue);
    expect(opens, 2);
  });

  test('closing while it opens waits for it, and leaves nothing open', () async {
    helper.debugOpen = () => LocalDatabaseHelper.openAt(path, factory: databaseFactoryFfi);
    final asked = helper.database;
    await helper.close();
    expect((await asked).isOpen, isFalse);
    // The next ask opens it afresh, with what was there.
    final again = await helper.database;
    expect(again.isOpen, isTrue);
    expect(LocalDatabaseHelper.lastRebuildReason, isNull);
  });
}
