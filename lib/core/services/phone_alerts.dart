import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

/// Alerts on an Android phone while the app is closed (doc 22 S4).
///
/// A sign-in lasts 12 hours and a new phone sign-in ends the last, so the
/// phone asks the server once, while signed in, for a key of its own that can
/// read the open alerts and nothing else. Every 15 minutes Android wakes
/// [phoneAlertsDispatcher], which reads the alerts with that key and shows a
/// notification for each one it has not shown before. Tapping it opens the
/// app on the order.
class PhoneAlerts {
  PhoneAlerts._();

  static const _task = 'paper.pipeline-alerts';
  static const _channelId = 'pipeline_alerts';
  static const _channelName = 'Late steps';
  static const _keyKey = 'paper.phone-alerts.key';
  static const _urlKey = 'paper.phone-alerts.url';
  static const _toldKey = 'paper.phone-alerts.told';

  static const FlutterSecureStorage _secure = FlutterSecureStorage();
  static final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  /// The order a tapped notification asked for, until the app can open it.
  static final ValueNotifier<String?> pendingOrder = ValueNotifier(null);

  static bool get _here => !kIsWeb && Platform.isAndroid;

  /// Before the first frame: the notification channel, the tap that opened
  /// the app, and the background check's entry point.
  static Future<void> setUp() async {
    if (!_here) return;
    try {
      await _initNotifications(onTap: _tapped);
      final launch = await _notifications.getNotificationAppLaunchDetails();
      final order = launch?.notificationResponse?.payload;
      if (launch?.didNotificationLaunchApp == true &&
          order != null &&
          order.isNotEmpty) {
        pendingOrder.value = order;
      }
      await Workmanager().initialize(phoneAlertsDispatcher);
    } catch (error) {
      debugPrint('[PhoneAlerts] set up failed: $error');
    }
  }

  static void _tapped(NotificationResponse response) {
    final order = response.payload;
    if (order != null && order.isNotEmpty) pendingOrder.value = order;
  }

  /// A super admin signed in on the phone: a fresh key for this phone, the
  /// alerts open now counted as told (the bell has them), and the check every
  /// 15 minutes. Asks for permission to notify the first time.
  static Future<void> enable({
    required Future<String> Function() newKey,
    required String baseUrl,
  }) async {
    if (!_here) return;
    try {
      await _notifications
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
      final root = baseUrl.replaceFirst(RegExp(r'/$'), '');
      final key = await newKey();
      await _secure.write(key: _keyKey, value: key);
      await _secure.write(key: _urlKey, value: root);
      final open = await _feed(root, key);
      if (open != null) {
        await _remember({for (final alert in open) alert['id'] as int});
      }
      await Workmanager().registerPeriodicTask(
        _task,
        _task,
        frequency: const Duration(minutes: 15),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        constraints: Constraints(networkType: NetworkType.connected),
      );
    } catch (error) {
      debugPrint('[PhoneAlerts] enable failed: $error');
    }
  }

  /// One background look: a notification for each alert not shown before.
  /// False only when it should be tried again soon (no network, a server
  /// error); a key the server no longer takes stops the checks.
  static Future<bool> checkOnce() async {
    final key = await _secure.read(key: _keyKey);
    final root = await _secure.read(key: _urlKey);
    if (key == null || root == null) return true;
    final List<Map<String, dynamic>>? open;
    try {
      open = await _feed(root, key);
    } on _KeyEnded {
      await _secure.delete(key: _keyKey);
      await Workmanager().cancelByUniqueName(_task);
      return true;
    } catch (_) {
      return false;
    }
    if (open == null) return false;
    final told = await _told();
    await _initNotifications();
    for (final alert in open.reversed) {
      final id = alert['id'] as int;
      if (told.contains(id)) continue;
      await _show(alert);
    }
    await _remember({for (final alert in open) alert['id'] as int});
    return true;
  }

  static Future<List<Map<String, dynamic>>?> _feed(
    String root,
    String key,
  ) async {
    final res = await http
        .get(
          Uri.parse('$root/api/work-orders/alerts/feed'),
          headers: {'X-Alerts-Key': key},
        )
        .timeout(const Duration(seconds: 30));
    if (res.statusCode == 401) throw const _KeyEnded();
    if (res.statusCode < 200 || res.statusCode >= 300) return null;
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    final list = body is Map ? body['alerts'] : null;
    return [
      for (final entry in list is List ? list : const [])
        if (entry is Map && entry['id'] is int) entry.cast<String, dynamic>(),
    ];
  }

  static Future<void> _initNotifications({
    void Function(NotificationResponse)? onTap,
  }) async {
    await _notifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: onTap,
    );
  }

  static Future<void> _show(Map<String, dynamic> alert) async {
    final kind = '${alert['kind'] ?? ''}';
    final order = '${alert['orderNo'] ?? ''}'.isNotEmpty
        ? '${alert['orderNo']}'
        : '${alert['woNo'] ?? ''}';
    final message = '${alert['message'] ?? ''}';
    await _notifications.show(
      id: alert['id'] as int,
      title:
          '${switch (kind) {
            'done' => 'Done',
            'late' => 'Time up',
            _ => 'Soon late',
          }}: $order · ${alert['stepName'] ?? ''}',
      body: message,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: 'Steps done, and steps past their time',
          importance: Importance.high,
          priority: Priority.high,
          styleInformation: BigTextStyleInformation(message),
        ),
      ),
      payload: order,
    );
  }

  /// The ids shown already, kept only while they are still open so the list
  /// never grows.
  static Future<Set<int>> _told() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return {
      for (final one in prefs.getStringList(_toldKey) ?? const <String>[])
        if (int.tryParse(one) != null) int.parse(one),
    };
  }

  static Future<void> _remember(Set<int> open) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_toldKey, [for (final id in open) '$id']);
  }
}

class _KeyEnded implements Exception {
  const _KeyEnded();
}

/// Android's background entry point: it runs with the app closed.
@pragma('vm:entry-point')
void phoneAlertsDispatcher() {
  Workmanager().executeTask((task, _) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      return await PhoneAlerts.checkOnce();
    } catch (error) {
      debugPrint('[PhoneAlerts] background check failed: $error');
      return false;
    }
  });
}
