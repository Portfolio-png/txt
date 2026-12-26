import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../../core/services/socket_service.dart';
import 'owner_week.dart';

/// Pieces waiting at a step nearly or past the time set on it (doc 22 S3):
/// what the owner is told, as the server said it.
@immutable
class PipelineAlert {
  const PipelineAlert({
    required this.id,
    required this.workOrderId,
    required this.orderNo,
    required this.itemName,
    required this.nodeKey,
    required this.kind,
    required this.waitingSince,
    required this.dueAt,
    required this.raisedAt,
    required this.pieces,
    required this.stepName,
    required this.message,
    this.woNo = '',
    this.pass = 0,
    this.machineNames = '',
    this.nextSteps = '',
  });

  factory PipelineAlert.fromJson(Map<String, dynamic> json) {
    int whole(Object? value) => value is num ? value.toInt() : 0;
    DateTime when(Object? value) =>
        DateTime.tryParse('${value ?? ''}')?.toLocal() ??
        DateTime.fromMillisecondsSinceEpoch(0);
    return PipelineAlert(
      id: whole(json['id']),
      workOrderId: whole(json['workOrderId']),
      woNo: '${json['woNo'] ?? ''}',
      orderNo: '${json['orderNo'] ?? ''}',
      itemName: '${json['itemName'] ?? ''}',
      nodeKey: '${json['nodeKey'] ?? ''}',
      pass: whole(json['pass']),
      kind: switch (json['kind']) {
        'late' => PipelineAlertKind.late,
        'done' => PipelineAlertKind.done,
        _ => PipelineAlertKind.soon,
      },
      waitingSince: when(json['waitingSince']),
      dueAt: when(json['dueAt']),
      raisedAt: when(json['raisedAt']),
      pieces: whole(json['pieces']),
      stepName: '${json['stepName'] ?? ''}',
      machineNames: '${json['machineNames'] ?? ''}',
      nextSteps: '${json['nextSteps'] ?? ''}',
      message: '${json['message'] ?? ''}',
    );
  }

  final int id;
  final int workOrderId;
  final String woNo;
  final String orderNo;
  final String itemName;
  final String nodeKey;

  /// 0 the first go; 1, 2… a rework.
  final int pass;
  final PipelineAlertKind kind;
  final DateTime waitingSince;
  final DateTime dueAt;
  final DateTime raisedAt;
  final int pieces;

  /// The step, "(rework 1)" after it on a rework.
  final String stepName;
  final String machineNames;

  /// "Machine the parts → Inspect → Pack and ship", or "done".
  final String nextSteps;

  /// The whole of what the owner was told.
  final String message;

  /// The order the alert is about: its number, else the job's.
  String get order => orderNo.isNotEmpty ? orderNo : woNo;
}

enum PipelineAlertKind {
  /// A quarter of the time is left.
  soon('Soon'),

  /// The time is over.
  late('Late'),

  /// The step was marked done (doc 22, "Version 1").
  done('Done');

  const PipelineAlertKind(this.label);
  final String label;
}

/// "2 days", "1 day 4 hours", "5 hours", "40 minutes": as the server says it.
String pipelineWaited(Duration waited) {
  final s = waited.inSeconds < 0 ? 0 : waited.inSeconds;
  String plural(int n, String word) => '$n $word${n == 1 ? '' : 's'}';
  final days = s ~/ 86400;
  final hours = (s % 86400) ~/ 3600;
  final minutes = (s % 3600) ~/ 60;
  if (days > 0) {
    return hours > 0
        ? '${plural(days, 'day')} ${plural(hours, 'hour')}'
        : plural(days, 'day');
  }
  if (hours > 0) return plural(hours, 'hour');
  return plural(minutes < 1 ? 1 : minutes, 'minute');
}

/// The server's alerts: super admins only.
class PipelineAlertsService {
  PipelineAlertsService({
    http.Client? client,
    this.baseUrl = 'http://localhost:8080',
    this.useMockResponses = false,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  /// The demo build's alerts.
  static final List<PipelineAlert> mockAlerts = <PipelineAlert>[];

  String get _root => baseUrl.replaceFirst(RegExp(r'/$'), '');

  String _error(http.Response res, String fallback) {
    try {
      final body = jsonDecode(res.body);
      if (body is Map && body['error'] is String) {
        return body['error'] as String;
      }
    } catch (_) {}
    return fallback;
  }

  /// The alerts still open, latest first.
  Future<List<PipelineAlert>> open() async {
    if (useMockResponses) return List.of(mockAlerts);
    final res = await _client.get(Uri.parse('$_root/api/work-orders/alerts'));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_error(res, 'The alerts could not be read.'));
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    final list = body is Map ? body['alerts'] : null;
    return [
      for (final entry in list is List ? list : const [])
        if (entry is Map) PipelineAlert.fromJson(entry.cast<String, dynamic>()),
    ];
  }

  /// A key for this phone to read the alerts with while the app is closed
  /// (doc 22 S4). A new one ends the last.
  Future<String> newPhoneKey({String label = 'Android phone'}) async {
    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/alerts/devices'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'label': label}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        _error(res, 'This phone could not be set up for alerts.'),
      );
    }
    final key = (jsonDecode(utf8.decode(res.bodyBytes)) as Map)['key'];
    if (key is! String || key.isEmpty) {
      throw StateError('This phone could not be set up for alerts.');
    }
    return key;
  }

  /// The server, without a slash at the end.
  String get root => _root;

  /// The owner's week (skill cnc-owner-manager §0.5).
  Future<OwnerWeek> week() async {
    if (useMockResponses) return OwnerWeek(weekStart: DateTime.now());
    final res = await _client.get(Uri.parse('$_root/api/work-orders/week'));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_error(res, 'The week could not be read.'));
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    return OwnerWeek.fromJson(
      body is Map ? body.cast<String, dynamic>() : const <String, dynamic>{},
    );
  }

  /// An alert seen: it leaves the bell.
  Future<void> dismiss(int id) async {
    if (useMockResponses) {
      mockAlerts.removeWhere((one) => one.id == id);
      return;
    }
    final res = await _client.post(
      Uri.parse('$_root/api/work-orders/alerts/$id/dismiss'),
      headers: const {'Content-Type': 'application/json'},
      body: '{}',
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(_error(res, 'The alert could not be put away.'));
    }
  }
}

/// The open alerts, kept fresh: read when the bell is first shown, again
/// whenever the server says one was raised or cleared, and every few minutes
/// in case a word from it was missed. [onNew] hears each alert raised after
/// the first read, once.
class PipelineAlertsProvider extends ChangeNotifier {
  PipelineAlertsProvider({
    required PipelineAlertsService service,
    SocketService? socket,
    Duration every = const Duration(minutes: 5),
  }) : _service = service,
       _socket = socket,
       _every = every;

  final PipelineAlertsService _service;
  final SocketService? _socket;
  final Duration _every;

  List<PipelineAlert> _alerts = const <PipelineAlert>[];
  List<PipelineAlert> get alerts => _alerts;

  final Set<int> _known = <int>{};
  bool _read = false;
  bool _started = false;
  Timer? _timer;
  String? _failed;

  /// Why the last read failed, if it did.
  String? get failed => _failed;

  /// Where the alerts are read: the phone's background check reads there too.
  PipelineAlertsService get service => _service;

  /// Told of each alert raised after the first read.
  void Function(PipelineAlert alert)? onNew;

  void _onEvent(dynamic _) => unawaited(refresh());

  /// Starts reading; again does nothing.
  void start() {
    if (_started) return;
    _started = true;
    _socket?.on('pipeline_alerts', _onEvent);
    _timer = Timer.periodic(_every, (_) => unawaited(refresh()));
    unawaited(refresh());
  }

  Future<void> refresh() async {
    try {
      final read = await _service.open();
      final fresh = [
        for (final alert in read)
          if (!_known.contains(alert.id)) alert,
      ];
      _known.addAll(read.map((one) => one.id));
      final first = !_read;
      _read = true;
      _failed = null;
      _alerts = List.unmodifiable(read);
      notifyListeners();
      if (!first) {
        // Oldest first, as they were raised.
        for (final alert in fresh.reversed) {
          onNew?.call(alert);
        }
      }
    } catch (error) {
      _failed = '$error'.replaceFirst('Bad state: ', '');
      notifyListeners();
    }
  }

  Future<void> dismiss(PipelineAlert alert) async {
    _alerts = [
      for (final one in _alerts)
        if (one.id != alert.id) one,
    ];
    notifyListeners();
    try {
      await _service.dismiss(alert.id);
    } catch (error) {
      _failed = '$error'.replaceFirst('Bad state: ', '');
      await refresh();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _socket?.off('pipeline_alerts', _onEvent);
    super.dispose();
  }
}
