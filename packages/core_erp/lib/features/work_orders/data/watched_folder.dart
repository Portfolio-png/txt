import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One file in the watched folder.
@immutable
class FolderFile {
  const FolderFile({
    required this.path,
    required this.name,
    required this.size,
    required this.modified,
  });

  final String path;
  final String name;
  final int size;
  final DateTime modified;
}

/// Where the watched folder is: [path] null when there is none, [chosen]
/// false when it is this computer's Downloads.
typedef FolderPlace = ({String? path, bool chosen});

/// The folder on this computer that a customer's files arrive in (owner,
/// 2026-12-16): Downloads unless another is chosen. Where a browser or
/// WhatsApp saves them is the person's own setting; this only watches the
/// folder and lists what is in it.
abstract class WatchedFolder {
  Future<FolderPlace> where();

  /// Watches [path] from now on; null goes back to Downloads.
  Future<void> choose(String? path);

  /// Its files, newest first. Throws when it cannot be read.
  Future<List<FolderFile>> files(String path);

  /// Fires when something in [path] comes, goes or changes.
  Stream<void> changes(String path);

  Future<Uint8List> read(FolderFile file);
}

/// The watched folder on this computer, kept in its own preferences: a PC
/// watches its own folder, whoever signs in.
class LocalWatchedFolder implements WatchedFolder {
  LocalWatchedFolder({Future<SharedPreferences> Function()? prefs})
    : _prefs = prefs ?? SharedPreferences.getInstance;

  static const String prefsKey = 'linesight.watched_folder';

  /// The most listed: a Downloads folder can hold years of files.
  static const int most = 300;

  final Future<SharedPreferences> Function() _prefs;

  @override
  Future<FolderPlace> where() async {
    final kept = (await _prefs()).getString(prefsKey)?.trim() ?? '';
    if (kept.isNotEmpty && Directory(kept).existsSync()) {
      return (path: kept, chosen: true);
    }
    final String? downloads;
    try {
      downloads = (await getDownloadsDirectory())?.path;
    } catch (_) {
      return (path: null, chosen: false);
    }
    if (downloads == null) return (path: null, chosen: false);
    // In the Mac's sandbox Downloads is a link to the real one, and a link
    // is not watched.
    try {
      return (
        path: Directory(downloads).resolveSymbolicLinksSync(),
        chosen: false,
      );
    } catch (_) {
      return (path: downloads, chosen: false);
    }
  }

  @override
  Future<void> choose(String? path) async {
    final prefs = await _prefs();
    final text = path?.trim() ?? '';
    text.isEmpty
        ? await prefs.remove(prefsKey)
        : await prefs.setString(prefsKey, text);
  }

  @override
  Future<List<FolderFile>> files(String path) async {
    final found = <FolderFile>[];
    await for (final entity in Directory(path).list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!shows(name)) continue;
      try {
        final stat = await entity.stat();
        found.add(
          FolderFile(
            path: entity.path,
            name: name,
            size: stat.size,
            modified: stat.modified,
          ),
        );
      } catch (_) {
        // Gone, or not ours to read, between the listing and now.
      }
    }
    found.sort((a, b) => b.modified.compareTo(a.modified));
    return found.length > most ? found.sublist(0, most) : found;
  }

  /// Hidden files and downloads still on their way are not listed.
  @visibleForTesting
  static bool shows(String name) {
    if (name.isEmpty || name.startsWith('.') || name.startsWith('~')) {
      return false;
    }
    final lower = name.toLowerCase();
    const unfinished = <String>[
      '.crdownload',
      '.part',
      '.partial',
      '.download',
      '.tmp',
    ];
    return !unfinished.any(lower.endsWith) && lower != 'desktop.ini';
  }

  @override
  Stream<void> changes(String path) {
    try {
      return Directory(path).watch().map((_) {});
    } catch (_) {
      // Not watched here: the list is read again when the column opens.
      return const Stream<void>.empty();
    }
  }

  @override
  Future<Uint8List> read(FolderFile file) => File(file.path).readAsBytes();
}

/// "2 min ago", "Yesterday", or the day.
String folderFileAge(DateTime modified, {DateTime? now}) {
  final at = now ?? DateTime.now();
  final gone = at.difference(modified);
  if (gone.inMinutes < 1) return 'Just now';
  if (gone.inHours < 1) return '${gone.inMinutes} min ago';
  if (gone.inDays < 1 && at.day == modified.day) return '${gone.inHours} h ago';
  final today = DateTime(at.year, at.month, at.day);
  final day = DateTime(modified.year, modified.month, modified.day);
  if (today.difference(day).inDays == 1) return 'Yesterday';
  final dd = modified.day.toString().padLeft(2, '0');
  final mm = modified.month.toString().padLeft(2, '0');
  return '$dd-$mm-${modified.year}';
}
