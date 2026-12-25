import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// The server that ships beside the app in the Windows demo (doc 19).
///
/// The demo is one folder on one PC: `app\paper.exe`, `server\` and
/// `node\node.exe`. Signing in needs a server, so the app starts that one
/// itself when nothing answers on the demo's port, fills in the demo data
/// once, and only then shows the sign-in. Nothing goes over the internet.
///
/// Only in a build made with `--dart-define=PAPER_BUNDLED_SERVER=true` (the
/// demo workflow). Every other build never looks for it.
class BundledServer {
  BundledServer._();

  static const wanted = bool.fromEnvironment('PAPER_BUNDLED_SERVER');

  static const _email = 'super@paper.local';
  static const _password = 'Paper@12345';

  /// Where the demo keeps its data and the server's log.
  static String get dataDir => p.join(
    Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path,
    'LinesightDemo',
  );

  static String get logPath => p.join(dataDir, 'server.log');

  /// Starts the server if it is not running, then fills in the demo.
  /// Returns null when the app can sign in, or what went wrong.
  static Future<String?> ensureRunning(String baseUrl) async {
    final uri = Uri.parse(baseUrl);
    final port = uri.hasPort ? uri.port : 18080;
    final root = p.dirname(p.dirname(Platform.resolvedExecutable));
    final node = p.join(root, 'node', 'node.exe');
    final serverDir = p.join(root, 'server');
    final seed = p.join(serverDir, 'scripts', 'cnc-demo-seed.js');
    final entry = p.join(serverDir, 'demo-server.js');

    for (final path in [node, seed, entry]) {
      if (!File(path).existsSync()) {
        return 'The demo server was not found next to the app.\n'
            'Unzip the whole LinesightDemo folder first, then open '
            'app\\paper.exe from inside it.\n\nMissing: $path';
      }
    }
    Directory(dataDir).createSync(recursive: true);

    if (!await _answers(port)) {
      try {
        await Process.start(
          node,
          [entry],
          workingDirectory: serverDir,
          environment: {
            'DB_PATH': p.join(dataDir, 'paper.db'),
            'PAPER_UPLOAD_DIR': p.join(dataDir, 'uploads'),
            'PAPER_STORAGE_KEY_DIR': p.join(dataDir, 'storage-keys'),
            'PAPER_DEMO_LOG': logPath,
            'WORKSPACE_MODE': 'cnc',
            'HOST': '127.0.0.1',
            'PORT': '$port',
            'PAPER_SUPER_ADMIN_EMAIL': _email,
            'PAPER_SUPER_ADMIN_PASSWORD': _password,
          },
          // Keeps running when the app closes, with no window of its own; the
          // next open finds it already up. "Stop Linesight demo" ends it.
          mode: ProcessStartMode.detached,
        );
      } catch (error) {
        return 'Windows did not let the demo server start.\n\n$error';
      }
    }

    // Waits for the server (up to 90 s), fills the demo in on its first
    // start, and does nothing on later ones.
    try {
      final result = await Process.run(node, [
        seed,
        baseUrl,
        _email,
        _password,
      ], workingDirectory: serverDir).timeout(const Duration(seconds: 150));
      if (result.exitCode == 0) return null;
      return 'The demo server did not start.\n\n'
          '${'${result.stdout}\n${result.stderr}'.trim()}\n\n'
          '${_logTail()}';
    } on TimeoutException {
      return 'The demo server took too long to start.\n\n${_logTail()}';
    } catch (error) {
      return 'The demo server did not start.\n\n$error\n\n${_logTail()}';
    }
  }

  static Future<bool> _answers(int port) async {
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(seconds: 1),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _logTail() {
    try {
      final lines = const LineSplitter().convert(
        File(logPath).readAsStringSync(),
      );
      final tail = lines.skip(lines.length > 25 ? lines.length - 25 : 0);
      return 'Server log ($logPath):\n${tail.join('\n')}';
    } catch (_) {
      return 'Server log: $logPath';
    }
  }
}
