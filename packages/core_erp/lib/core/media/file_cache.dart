import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Stored files (photos, documents) kept on this computer, so opening one is
/// instant after the first time (Docs/architecture/18-local-first-writes.md,
/// "Files").
///
/// A stored file's link changes on every read (a signed URL lives minutes),
/// so nothing keyed by its link was ever found again: every slot downloaded
/// its photo on every launch. Here a file is kept under a key that does not
/// change — `asset:<id>` (`:thumb` for its small copy), or the link without
/// its signature — in memory for drawing at once and on disk, per workspace,
/// across restarts. A miss reads the disk, then downloads once; the same
/// file asked for twice at once is downloaded once.
///
/// What is saved here goes in before it is sent ([put]): a photo picked on
/// this computer is never downloaded back.
class FileCache {
  FileCache({this.maxMemoryBytes = 96 * 1024 * 1024, this.maxDiskBytes = 1024 * 1024 * 1024, http.Client? client})
    : _client = client ?? http.Client();

  /// The app's own.
  static final FileCache instance = FileCache();

  static const int maxTotalDiskBytes = 2 * 1024 * 1024 * 1024;
  final int maxMemoryBytes;
  final int maxDiskBytes;
  http.Client _client;

  /// Newest last: the first is the one to drop.
  final LinkedHashMap<String, Uint8List> _memory = LinkedHashMap<String, Uint8List>();
  int _memoryBytes = 0;
  int _writtenSinceTrim = 0;
  final Map<String, Future<Uint8List?>> _inFlight = {};
  final Map<String, String> _inFlightUrl = {};
  Directory? _dir;

  /// Clears in-memory cached file bytes (called on sign-out).
  void clearMemory() {
    _memory.clear();
    _memoryBytes = 0;
  }

  /// Keeps files on disk under this workspace (server + user) from now on.
  /// Without it (tests, before sign-in) they are kept in memory only.
  Future<void> open(String namespace) async {
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory(p.join(base.path, 'file_cache', namespace));
      await dir.create(recursive: true);
      _dir = dir;
      _memory.clear();
      _memoryBytes = 0;
      unawaited(_trim(dir));
    } catch (error) {
      debugPrint('File cache on disk unavailable: $error');
    }
  }

  /// Whether files are kept on disk (signed in, not a test).
  bool get onDisk => _dir != null;

  /// For tests: keep files in [dir].
  @visibleForTesting
  void useDirectory(Directory? dir, {http.Client? client}) {
    _dir = dir;
    if (client != null) _client = client;
    _memory.clear();
    _memoryBytes = 0;
  }

  /// A key that stays the same across reads of [url]: a signed link without
  /// its signature (both S3 presigned URLs and server-hosted `/api/assets/`
  /// signed URLs), or server asset paths normalized across host/domain swaps.
  static String keyOfUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final path = uri.path;
    if (path.startsWith('/api/assets/local/') ||
        path.startsWith('/api/assets/view/')) {
      return path;
    }
    if (!uri.hasQuery) return url;
    final signed = uri.queryParameters.keys.any((k) {
      final lower = k.toLowerCase();
      return lower.startsWith('x-amz-') ||
          lower.startsWith('x-goog-') ||
          lower == 'signature' ||
          lower == 'expires' ||
          lower == 'sig' ||
          lower == 'exp' ||
          lower == 'token';
    });
    return signed ? uri.replace(query: '').toString().replaceFirst(RegExp(r'\?$'), '') : url;
  }

  /// The file's key for a stored asset.
  static String assetKey(int assetId, {bool thumb = false}) =>
      'asset:$assetId${thumb ? ':thumb' : ''}';

  /// The bytes under [key] if they are in memory — for drawing at once.
  Uint8List? peek(String key) {
    final bytes = _memory.remove(key);
    if (bytes != null) _memory[key] = bytes; // most recent
    return bytes;
  }

  /// The bytes under [key], from memory or disk; null when not kept here.
  Future<Uint8List?> read(String key) async {
    final hot = peek(key);
    if (hot != null) return hot;
    final file = _fileOf(key);
    if (file == null) return null;
    try {
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      _remember(key, bytes);
      // Touched: the disk trim drops the least recently used.
      unawaited(file.setLastModified(DateTime.now()).catchError((_) {}));
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// Keeps [bytes] under [key] (and under [alsoAs], the same file by other
  /// names: its asset key and its link).
  Future<void> put(String key, Uint8List bytes, {Iterable<String> alsoAs = const []}) async {
    var wrote = false;
    for (final k in [key, ...alsoAs]) {
      _remember(k, bytes);
      final file = _fileOf(k);
      if (file == null) continue;
      try {
        await file.writeAsBytes(bytes, flush: false);
        _writtenSinceTrim += bytes.length;
        wrote = true;
      } catch (_) {}
    }
    final dir = _dir;
    if (wrote && dir != null && _writtenSinceTrim >= (maxDiskBytes ~/ 10)) {
      _writtenSinceTrim = 0;
      unawaited(_trim(dir));
    }
  }

  /// The bytes under [key]: kept here, else downloaded from [url] once and
  /// kept. Null when neither works (offline, never seen). If a newer [url]
  /// (e.g. a refreshed signed link) arrives while an earlier link for the same
  /// [key] is still failing/timing out in flight, the fresh link is tried
  /// instead of returning the stale failing attempt.
  Future<Uint8List?> fetch(String key, String url) {
    final running = _inFlight[key];
    if (running != null && _inFlightUrl[key] == url) return running;
    final token = '$key\n$url';
    final run = () async {
      final kept = await read(key);
      if (kept != null) return kept;
      if (url.isEmpty) return null;
      try {
        final response = await _client.get(Uri.parse(url)).timeout(const Duration(seconds: 60));
        if (response.statusCode < 200 || response.statusCode >= 300) return null;
        final bytes = response.bodyBytes;
        if (bytes.isEmpty) return null;
        await put(key, bytes);
        return bytes;
      } catch (_) {
        return null;
      }
    }();
    _inFlight[key] = run;
    _inFlightUrl[key] = url;
    return run.whenComplete(() {
      if (_inFlightUrl[key] == url) {
        _inFlight.remove(key);
        _inFlightUrl.remove(key);
      } else if ('$key\n${_inFlightUrl[key]}' == token) {
        _inFlight.remove(key);
        _inFlightUrl.remove(key);
      }
    });
  }

  /// A small record kept under [key] (a record's photo list, a company's
  /// documents): what a screen shows at once while it asks the server.
  Future<Object?> readJson(String key) async {
    final bytes = await read('json:$key');
    if (bytes == null) return null;
    try {
      return jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
  }

  Future<void> putJson(String key, Object? value) =>
      put('json:$key', Uint8List.fromList(utf8.encode(jsonEncode(value))));

  /// The file kept under [key] as a file on disk named [fileName] — to open
  /// with the computer's own app (a PDF, a spreadsheet). Null when not kept
  /// or there is no disk.
  Future<File?> asFile(String key, String fileName) async {
    final dir = _dir;
    final bytes = await read(key);
    if (dir == null || bytes == null) return null;
    final safe = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final open = Directory(p.join(dir.path, 'open', _hash(key)));
    await open.create(recursive: true);
    final file = File(p.join(open.path, safe.isEmpty ? 'file' : safe));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  void _remember(String key, Uint8List bytes) {
    final old = _memory.remove(key);
    if (old != null) _memoryBytes -= old.length;
    if (bytes.length > maxMemoryBytes ~/ 4) return; // a big document: disk only
    _memory[key] = bytes;
    _memoryBytes += bytes.length;
    while (_memoryBytes > maxMemoryBytes && _memory.isNotEmpty) {
      final first = _memory.keys.first;
      _memoryBytes -= _memory.remove(first)!.length;
    }
  }

  File? _fileOf(String key) {
    final dir = _dir;
    return dir == null ? null : File(p.join(dir.path, _hash(key)));
  }

  static String _hash(String key) => sha1.convert(utf8.encode(key)).toString();

  /// For tests: run disk trim immediately on the current directory.
  @visibleForTesting
  Future<void> trimNow() async {
    final dir = _dir;
    if (dir != null) await _trim(dir);
  }

  /// Drops the least recently used files once the workspace folder passes
  /// [maxDiskBytes] (including opened scratch copies in `open/`) and enforces
  /// an aggregate cap across sibling workspace folders.
  Future<void> _trim(Directory dir) async {
    try {
      await _trimDir(dir, maxDiskBytes);
      final parent = dir.parent;
      if (p.basename(parent.path) == 'file_cache' && await parent.exists()) {
        await _trimDir(parent, maxTotalDiskBytes);
      }
    } catch (_) {}
  }

  static Future<void> _trimDir(Directory dir, int limitBytes) async {
    final files = <File, FileStat>{};
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) files[entity] = await entity.stat();
    }
    var total = files.values.fold<int>(0, (sum, s) => sum + s.size);
    if (total <= limitBytes) return;
    final oldest = files.entries.toList()
      ..sort((a, b) => a.value.modified.compareTo(b.value.modified));
    for (final entry in oldest) {
      if (total <= limitBytes * 0.8) break;
      total -= entry.value.size;
      await entry.key.delete().catchError((_) => entry.key);
    }
    // Remove any now-empty `open/<hash>` directories left behind.
    final openDir = Directory(p.join(dir.path, 'open'));
    if (await openDir.exists()) {
      await for (final sub in openDir.list(followLinks: false)) {
        if (sub is Directory) {
          final isEmpty = await sub.list(followLinks: false).isEmpty;
          if (isEmpty) await sub.delete().catchError((_) => sub);
        }
      }
    }
  }
}
