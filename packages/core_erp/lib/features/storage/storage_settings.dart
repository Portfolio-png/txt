import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../core/theme/soft_erp_theme.dart';
import '../../core/widgets/app_toast.dart';

/// Settings → Storage: where a server with no cloud bucket keeps its files,
/// and how much of its disk it may take (doc 20). The server encrypts what it
/// stores and keeps it in a hidden folder; this pane only sets the folder and
/// the limit, and shows the recovery code once.

const int _gb = 1024 * 1024 * 1024;

class StorageStatus {
  const StorageStatus({
    required this.available,
    this.configured = false,
    this.dir,
    this.suggestedDir,
    this.limitBytes,
    this.usedBytes = 0,
    this.minLimitBytes = 2 * _gb,
    this.diskDir,
    this.diskTotalBytes = 0,
    this.diskFreeBytes = 0,
    this.keyReady = false,
    this.version = 0,
  });

  factory StorageStatus.fromJson(Map<String, dynamic> json) {
    int asInt(Object? value) => value is num ? value.toInt() : 0;
    final disk = json['disk'] is Map<String, dynamic>
        ? json['disk'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return StorageStatus(
      available: json['available'] == true,
      configured: json['configured'] == true,
      dir: json['dir'] as String?,
      suggestedDir: json['suggestedDir'] as String?,
      limitBytes: json['limitBytes'] is num
          ? (json['limitBytes'] as num).toInt()
          : null,
      usedBytes: asInt(json['usedBytes']),
      minLimitBytes: json['minLimitBytes'] is num
          ? (json['minLimitBytes'] as num).toInt()
          : 2 * _gb,
      diskDir: disk['dir'] as String?,
      diskTotalBytes: asInt(disk['totalBytes']),
      diskFreeBytes: asInt(disk['freeBytes']),
      keyReady: json['keyReady'] == true,
      version: asInt(json['version']),
    );
  }

  /// False on a server that keeps its files in the cloud.
  final bool available;
  final bool configured;
  final String? dir;
  final String? suggestedDir;
  final int? limitBytes;
  final int usedBytes;
  final int minLimitBytes;
  final String? diskDir;
  final int diskTotalBytes;
  final int diskFreeBytes;

  /// False when the store is set up but its key is not on this PC.
  final bool keyReady;
  final int version;
}

class StorageRefusal implements Exception {
  const StorageRefusal(this.message, {this.code, this.status = 0});
  final String message;
  final String? code;
  final int status;
  @override
  String toString() => message;
}

/// What the pane asks the server.
abstract class StorageService {
  Future<StorageStatus> load({String? dir});

  /// Answers the new status and, on the first set up only, the recovery code.
  Future<(StorageStatus, String?)> save({
    required String dir,
    required int limitBytes,
    required int expectedVersion,
  });

  Future<StorageStatus> recover(String code);
}

class HttpStorageService implements StorageService {
  HttpStorageService({
    required this.baseUrl,
    required this.token,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String baseUrl;
  final String? Function() token;
  final http.Client _client;

  Map<String, String> get _headers => <String, String>{
    'Content-Type': 'application/json',
    if ((token() ?? '').isNotEmpty) 'Authorization': 'Bearer ${token()}',
  };

  Map<String, dynamic> _answer(http.Response response) {
    Map<String, dynamic> body;
    try {
      final decoded = jsonDecode(response.body);
      body = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } on FormatException {
      body = <String, dynamic>{};
    }
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        body['success'] != true) {
      throw StorageRefusal(
        response.statusCode == 403
            ? 'Only the owner account can change storage.'
            : '${body['error'] ?? 'The server could not answer (${response.statusCode}).'}',
        code: body['code'] as String?,
        status: response.statusCode,
      );
    }
    return body;
  }

  StorageStatus _status(Map<String, dynamic> body) => StorageStatus.fromJson(
    body['storage'] is Map<String, dynamic>
        ? body['storage'] as Map<String, dynamic>
        : const <String, dynamic>{},
  );

  @override
  Future<StorageStatus> load({String? dir}) async {
    final uri = Uri.parse('$baseUrl/api/storage').replace(
      queryParameters: dir == null || dir.isEmpty ? null : {'dir': dir},
    );
    return _status(_answer(await _client.get(uri, headers: _headers)));
  }

  @override
  Future<(StorageStatus, String?)> save({
    required String dir,
    required int limitBytes,
    required int expectedVersion,
  }) async {
    final body = _answer(
      await _client.put(
        Uri.parse('$baseUrl/api/storage'),
        headers: _headers,
        body: jsonEncode({
          'dir': dir,
          'limitBytes': limitBytes,
          'expectedVersion': expectedVersion,
        }),
      ),
    );
    return (_status(body), body['recoveryCode'] as String?);
  }

  @override
  Future<StorageStatus> recover(String code) async {
    return _status(
      _answer(
        await _client.post(
          Uri.parse('$baseUrl/api/storage/recover'),
          headers: _headers,
          body: jsonEncode({'code': code}),
        ),
      ),
    );
  }
}

/// "12.5 GB", "800 MB".
String formatStorageBytes(int bytes) {
  if (bytes >= _gb) {
    final gb = bytes / _gb;
    return '${gb >= 100 ? gb.round() : gb.toStringAsFixed(1)} GB';
  }
  final mb = bytes / (1024 * 1024);
  return '${mb < 1 && bytes > 0 ? '<1' : mb.round()} MB';
}

Future<String?> _pickFolderWithSystemDialog(String? initial) =>
    getDirectoryPath(initialDirectory: initial, confirmButtonText: 'Choose');

class StoragePane extends StatefulWidget {
  const StoragePane({super.key, required this.service, this.pickFolder});

  final StorageService service;

  /// Opens the system's folder chooser; tests pass their own.
  final Future<String?> Function(String? initial)? pickFolder;

  @override
  State<StoragePane> createState() => _StoragePaneState();
}

class _StoragePaneState extends State<StoragePane> {
  StorageStatus? _status;
  String? _loadError;
  bool _busy = false;
  final TextEditingController _dir = TextEditingController();
  final TextEditingController _code = TextEditingController();

  /// The limit on the slider, in whole GB.
  int _limitGb = 2;

  /// Shown once, right after set up, until it is put away.
  String? _recoveryCode;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _dir.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _load({String? dir}) async {
    try {
      final status = await widget.service.load(dir: dir);
      if (!mounted) return;
      setState(() {
        _status = status;
        _loadError = null;
        if (dir == null) {
          _dir.text = status.dir ?? _defaultDir(status);
        }
        _limitGb = _clampGb(
          status.limitBytes == null ? _minGb(status) : status.limitBytes! ~/ _gb,
          status,
        );
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _loadError = '$error');
    }
  }

  String _defaultDir(StorageStatus status) {
    final suggested = status.suggestedDir ?? '';
    return suggested;
  }

  int _minGb(StorageStatus status) => (status.minLimitBytes / _gb).ceil();

  /// The most the slider offers: the disk's free space, plus what the store
  /// already holds when it stays on this disk.
  int _maxGb(StorageStatus status) {
    final sameFolder = status.configured && _dir.text.trim() == status.dir;
    final room = status.diskFreeBytes + (sameFolder ? status.usedBytes : 0);
    return room ~/ _gb;
  }

  int _clampGb(int value, StorageStatus status) {
    final low = _minGb(status);
    final high = _maxGb(status);
    if (high < low) return low;
    return value.clamp(low, high);
  }

  bool get _changed {
    final status = _status;
    if (status == null) return false;
    if (!status.configured) return true;
    return _dir.text.trim() != status.dir ||
        _limitGb * _gb != status.limitBytes;
  }

  Future<void> _choose() async {
    final picker = widget.pickFolder ?? _pickFolderWithSystemDialog;
    final picked = await picker(_dir.text.trim().isEmpty ? null : _dir.text);
    if (picked == null || picked.isEmpty || !mounted) return;
    setState(() => _dir.text = picked);
    await _load(dir: picked);
  }

  Future<void> _save() async {
    final status = _status;
    if (status == null) return;
    setState(() => _busy = true);
    try {
      final (next, code) = await widget.service.save(
        dir: _dir.text.trim(),
        limitBytes: _limitGb * _gb,
        expectedVersion: status.version,
      );
      if (!mounted) return;
      setState(() {
        _status = next;
        _dir.text = next.dir ?? _dir.text;
        if (code != null) _recoveryCode = code;
      });
      showAppToast(context, 'Storage saved', kind: AppToastKind.success);
    } on Object catch (error) {
      if (mounted) {
        showAppToast(context, '$error', kind: AppToastKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unlock() async {
    setState(() => _busy = true);
    try {
      final next = await widget.service.recover(_code.text);
      if (!mounted) return;
      setState(() {
        _status = next;
        _code.clear();
      });
      showAppToast(context, 'Files unlocked', kind: AppToastKind.success);
    } on Object catch (error) {
      if (mounted) {
        showAppToast(context, '$error', kind: AppToastKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    if (_loadError != null) {
      return _Card(
        children: [
          _Line(
            icon: CupertinoIcons.exclamationmark_circle,
            text: _loadError!,
            colour: SoftErpTheme.dangerText,
          ),
        ],
      );
    }
    if (status == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (!status.available) {
      return _Card(
        children: [
          _Line(
            icon: CupertinoIcons.cloud,
            text: 'This server keeps its files in the cloud.',
            colour: SoftErpTheme.textSecondary,
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_recoveryCode != null) ...[
          _RecoveryCode(
            code: _recoveryCode!,
            onDone: () => setState(() => _recoveryCode = null),
          ),
          const SizedBox(height: 16),
        ],
        if (status.configured && !status.keyReady) ...[
          _locked(),
          const SizedBox(height: 16),
        ],
        _disk(status),
        const SizedBox(height: 16),
        _settings(status),
      ],
    );
  }

  Widget _locked() {
    return _Card(
      children: [
        _Line(
          icon: CupertinoIcons.lock,
          text: 'Stored files are locked',
          colour: SoftErpTheme.warningText,
          bold: true,
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('storage_recovery_input'),
                controller: _code,
                style: const TextStyle(fontSize: 15, fontFamily: 'monospace'),
                decoration: const InputDecoration(
                  hintText: 'Recovery code',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton(
              key: const ValueKey('storage_unlock'),
              onPressed: _busy || _code.text.trim().isEmpty ? null : _unlock,
              child: const Text('Unlock', style: TextStyle(fontSize: 14)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _disk(StorageStatus status) {
    final total = status.diskTotalBytes;
    final free = status.diskFreeBytes;
    final ours = status.usedBytes;
    final others = (total - free - ours).clamp(0, total);
    double part(int bytes) => total <= 0 ? 0 : bytes / total;
    return _Card(
      children: [
        Row(
          children: [
            Icon(
              CupertinoIcons.device_desktop,
              size: 20,
              color: SoftErpTheme.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'This computer',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: SoftErpTheme.textPrimary,
                ),
              ),
            ),
            Text(
              '${formatStorageBytes(free)} free of ${formatStorageBytes(total)}',
              key: const ValueKey('storage_disk_free'),
              style: TextStyle(
                fontSize: 14,
                color: SoftErpTheme.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: 14,
            child: Row(
              children: [
                _Segment(part(ours), SoftErpTheme.accent),
                _Segment(part(others), SoftErpTheme.textMuted),
                _Segment(part(free), SoftErpTheme.border),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 18,
          runSpacing: 6,
          children: [
            _Key(SoftErpTheme.accent, 'Linesight ${formatStorageBytes(ours)}'),
            _Key(SoftErpTheme.textMuted, 'Other ${formatStorageBytes(others)}'),
            _Key(SoftErpTheme.border, 'Free ${formatStorageBytes(free)}'),
          ],
        ),
      ],
    );
  }

  Widget _settings(StorageStatus status) {
    final low = _minGb(status);
    final high = _maxGb(status);
    final roomy = high >= low;
    final slider = Slider(
      key: const ValueKey('storage_limit_slider'),
      min: low.toDouble(),
      max: (roomy ? high : low + 1).toDouble(),
      divisions: roomy && high > low ? high - low : null,
      value: _limitGb.toDouble().clamp(low.toDouble(), (roomy ? high : low + 1).toDouble()),
      label: '$_limitGb GB',
      onChanged: roomy && high > low && !_busy
          ? (value) => setState(() => _limitGb = value.round())
          : null,
    );
    return _Card(
      children: [
        Row(
          children: [
            Text(
              'Limit',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.textPrimary,
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message:
                  'The most disk space Linesight may use for files. At the '
                  'limit new files are refused; nothing is deleted. At least '
                  '2 GB.',
              child: Icon(
                CupertinoIcons.info_circle,
                size: 16,
                color: SoftErpTheme.textMuted,
              ),
            ),
            const Spacer(),
            Text(
              '$_limitGb GB',
              key: const ValueKey('storage_limit_value'),
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: SoftErpTheme.textPrimary,
              ),
            ),
          ],
        ),
        roomy
            ? slider
            : Tooltip(
                message: 'This disk has less than $low GB free',
                child: slider,
              ),
        if (status.configured && status.limitBytes != null)
          Text(
            '${formatStorageBytes(status.usedBytes)} of '
            '${formatStorageBytes(status.limitBytes!)} used',
            key: const ValueKey('storage_used'),
            style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
          ),
        const SizedBox(height: 18),
        Row(
          children: [
            Text(
              'File location',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.textPrimary,
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message:
                  'Files are encrypted and kept in a hidden folder here. '
                  'Changing the location moves them.',
              child: Icon(
                CupertinoIcons.lock_shield,
                size: 16,
                color: SoftErpTheme.textMuted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('storage_dir'),
                controller: _dir,
                enabled: !_busy,
                style: const TextStyle(fontSize: 14),
                decoration: const InputDecoration(
                  hintText: r'D:\Linesight',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (value) => _load(dir: value.trim()),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              key: const ValueKey('storage_choose_dir'),
              onPressed: _busy ? null : _choose,
              icon: const Icon(CupertinoIcons.folder, size: 18),
              label: const Text('Choose', style: TextStyle(fontSize: 14)),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Align(
          alignment: Alignment.centerRight,
          child: Tooltip(
            message: !roomy
                ? 'This disk has less than $low GB free'
                : _dir.text.trim().isEmpty
                ? 'Choose a file location'
                : '',
            child: FilledButton(
              key: const ValueKey('storage_save'),
              onPressed:
                  _busy || !roomy || !_changed || _dir.text.trim().isEmpty
                  ? null
                  : _save,
              child: Text(
                _busy
                    ? 'Saving…'
                    : status.configured
                    ? 'Save'
                    : 'Set up storage',
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The recovery code, shown once, right after set up.
class _RecoveryCode extends StatelessWidget {
  const _RecoveryCode({required this.code, required this.onDone});

  final String code;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('storage_recovery_code'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SoftErpTheme.warningBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.warningBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                CupertinoIcons.lock_shield_fill,
                size: 20,
                color: SoftErpTheme.warningText,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Recovery code',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.warningText,
                  ),
                ),
              ),
              Tooltip(
                message:
                    'Write it down or print it. It unlocks the files on a new '
                    'computer. It is shown only now.',
                child: Icon(
                  CupertinoIcons.info_circle,
                  size: 16,
                  color: SoftErpTheme.warningText,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SelectableText(
            code,
            style: TextStyle(
              fontSize: 18,
              height: 1.5,
              letterSpacing: 1.2,
              fontFamily: 'monospace',
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('storage_copy_code'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: code));
                  showAppToast(context, 'Copied', kind: AppToastKind.success);
                },
                icon: const Icon(CupertinoIcons.doc_on_doc, size: 16),
                label: const Text('Copy', style: TextStyle(fontSize: 14)),
              ),
              const SizedBox(width: 10),
              FilledButton(
                key: const ValueKey('storage_code_done'),
                onPressed: onDone,
                child: const Text(
                  'I have written it down',
                  style: TextStyle(fontSize: 14),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({
    required this.icon,
    required this.text,
    required this.colour,
    this.bold = false,
  });
  final IconData icon;
  final String text;
  final Color colour;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: colour),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 15,
              color: colour,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment(this.fraction, this.colour);
  final double fraction;
  final Color colour;

  @override
  Widget build(BuildContext context) {
    final flex = (fraction * 1000).round();
    if (flex <= 0) return const SizedBox.shrink();
    return Expanded(flex: flex, child: ColoredBox(color: colour));
  }
}

class _Key extends StatelessWidget {
  const _Key(this.colour, this.label);
  final Color colour;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: colour,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
        ),
      ],
    );
  }
}
