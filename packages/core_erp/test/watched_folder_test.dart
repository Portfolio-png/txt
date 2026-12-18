import 'dart:io';

import 'package:core_erp/features/work_orders/data/watched_folder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('hidden files and downloads still on their way are not listed', () {
    for (final name in ['housing.step', 'PO 77.pdf', 'bracket.nc']) {
      expect(LocalWatchedFolder.shows(name), isTrue, reason: name);
    }
    for (final name in [
      '.DS_Store',
      '~\$quote.xlsx',
      'housing.step.crdownload',
      'lid.stl.part',
      'cover.download',
      'desktop.ini',
    ]) {
      expect(LocalWatchedFolder.shows(name), isFalse, reason: name);
    }
  });

  test(
    'a folder is listed newest first, and another is chosen and kept',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final dir = await Directory.systemTemp.createTemp('watched-');
      addTearDown(() => dir.delete(recursive: true));
      final now = DateTime.now();
      for (final (name, hours) in [
        ('old.step', 30),
        ('new.stl', 1),
        ('.hidden', 0),
      ]) {
        final file = File('${dir.path}/$name')..writeAsStringSync(name);
        file.setLastModifiedSync(now.subtract(Duration(hours: hours)));
      }
      Directory('${dir.path}/a folder').createSync();

      final folder = LocalWatchedFolder();
      final listed = await folder.files(dir.path);
      expect(listed.map((f) => f.name), ['new.stl', 'old.step']);
      expect(listed.first.size, 'new.stl'.length);
      expect(String.fromCharCodes(await folder.read(listed.last)), 'old.step');

      await folder.choose(dir.path);
      expect(await folder.where(), (path: dir.path, chosen: true));
      // A chosen folder since deleted is not watched.
      await folder.choose('${dir.path}/gone');
      expect((await folder.where()).chosen, isFalse);
    },
  );

  test('how long ago a file came', () {
    final now = DateTime(2026, 12, 16, 15, 30);
    expect(folderFileAge(now, now: now), 'Just now');
    expect(
      folderFileAge(DateTime(2026, 12, 16, 15, 10), now: now),
      '20 min ago',
    );
    expect(folderFileAge(DateTime(2026, 12, 16, 9), now: now), '6 h ago');
    expect(folderFileAge(DateTime(2026, 12, 15, 22), now: now), 'Yesterday');
    expect(folderFileAge(DateTime(2026, 12, 2, 9), now: now), '02-12-2026');
  });
}
