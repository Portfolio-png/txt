import 'dart:async';
import 'dart:io';

import 'package:core_erp/features/work_orders/data/pipeline_alerts.dart';
import 'package:flutter/foundation.dart';
import 'package:local_notifier/local_notifier.dart';

/// The computer's own notification for an alert raised while the app is open
/// (doc 22 S3): on Windows a toast, on a Mac a notification. Elsewhere
/// (phones, tests) nothing; the bell still has it.
class DesktopAlerts {
  DesktopAlerts._();

  static bool _ready = false;
  static Future<void>? _setting;

  static bool get _desktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  static Future<void> _setUp() => _setting ??= () async {
    try {
      await localNotifier.setup(appName: 'Linesight');
      _ready = true;
    } catch (error) {
      debugPrint('[alerts] notifications not set up: $error');
    }
  }();

  /// Shows [alert]; [onClick] when it is pressed.
  static Future<void> show(PipelineAlert alert, {VoidCallback? onClick}) async {
    if (!_desktop) return;
    await _setUp();
    if (!_ready) return;
    final notification = LocalNotification(
      title:
          '${switch (alert.kind) {
            PipelineAlertKind.done => 'Done',
            PipelineAlertKind.late => 'Time up',
            PipelineAlertKind.soon => 'Soon late',
          }}: ${alert.order} · ${alert.stepName}',
      body: alert.message,
    );
    notification.onClick = onClick;
    try {
      await notification.show();
    } catch (error) {
      debugPrint('[alerts] notification not shown: $error');
    }
  }
}
