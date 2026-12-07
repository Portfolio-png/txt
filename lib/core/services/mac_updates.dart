import 'dart:async';
import 'dart:io';

import 'package:auto_updater/auto_updater.dart';
import 'package:flutter/foundation.dart';

/// What the app needs from Sparkle — behind an interface so it can be tested
/// without the native plugin.
abstract class SparkleDriver {
  Future<void> setFeedURL(String url);
  Future<void> setScheduledCheckInterval(Duration every);

  /// Looks for an update quietly; Sparkle shows its own window when it finds one.
  Future<void> checkInBackground();

  /// Opens Sparkle's window now: "Install and Relaunch" for an update it holds.
  Future<void> checkNow();

  /// Sparkle's events as (type, version of the update or null).
  void listen(void Function(String type, String? version) onEvent);
}

class _PluginSparkle with UpdaterListener implements SparkleDriver {
  void Function(String type, String? version)? _onEvent;

  @override
  Future<void> setFeedURL(String url) => autoUpdater.setFeedURL(url);

  @override
  Future<void> setScheduledCheckInterval(Duration every) =>
      autoUpdater.setScheduledCheckInterval(every.inSeconds);

  @override
  Future<void> checkInBackground() => autoUpdater.checkForUpdates(inBackground: true);

  @override
  Future<void> checkNow() => autoUpdater.checkForUpdates(inBackground: false);

  @override
  void listen(void Function(String type, String? version) onEvent) {
    _onEvent = onEvent;
    autoUpdater.addListener(this);
  }

  String? _version(AppcastItem? item) => item?.displayVersionString ?? item?.versionString;

  @override
  void onUpdaterError(UpdaterError? error) => _onEvent?.call('error', null);
  @override
  void onUpdaterCheckingForUpdate(Appcast? appcast) => _onEvent?.call('checking', null);
  @override
  void onUpdaterUpdateAvailable(AppcastItem? item) => _onEvent?.call('available', _version(item));
  @override
  void onUpdaterUpdateNotAvailable(UpdaterError? error) => _onEvent?.call('none', null);
  @override
  void onUpdaterUpdateDownloaded(AppcastItem? item) => _onEvent?.call('downloaded', _version(item));
  @override
  void onUpdaterBeforeQuitForUpdate(AppcastItem? item) => _onEvent?.call('installing', _version(item));
}

/// New versions of the Mac app, from the server the app talks to
/// (Docs/architecture/15-mac-app-updates.md).
///
/// Each server publishes which build its Macs should run
/// (`GET /api/app/macos/appcast.xml`, public: Sparkle sends no login).
/// Sparkle checks it at launch and every [checkEvery], downloads a newer
/// build, verifies it was signed with Paper's update key, and asks — "Install
/// and Relaunch" quits through the app's quit guard, so unsaved work is asked
/// about first.
class MacUpdates {
  MacUpdates({SparkleDriver? driver, bool? isMacOS, this.launchRetryAfter = const Duration(seconds: 10)})
      : _driver = driver,
        _isMacOS = isMacOS ?? (!kIsWeb && Platform.isMacOS);

  /// Sparkle drops a check asked for while it is still starting up (seen on
  /// the proof app, 2026-12-07: the launch check did nothing, the same call
  /// 8 s later found the update). So the launch check is asked again after
  /// this, until Sparkle answers, [launchAttempts] times in all.
  final Duration launchRetryAfter;
  static const int launchAttempts = 3;
  bool _heardFromSparkle = false;

  static final MacUpdates instance = MacUpdates();

  /// Sparkle's own minimum is an hour.
  static const Duration checkEvery = Duration(hours: 4);

  SparkleDriver? _driver;

  /// The shared instance's Sparkle, in a test.
  @visibleForTesting
  set driver(SparkleDriver value) => _driver = value;

  final bool _isMacOS;
  bool _started = false;

  /// The version waiting to be installed, or null — the sidebar's
  /// "Restart to update" shows while it is set.
  final ValueNotifier<String?> updateReady = ValueNotifier<String?>(null);

  /// The feed of the server at [baseUrl].
  static String feedUrlFor(String baseUrl) =>
      '${baseUrl.trim().replaceFirst(RegExp(r'/+$'), '')}/api/app/macos/appcast.xml';

  /// Starts checking; once per launch. Off on other platforms, without a
  /// server (demo), and when the plugin is missing (tests, an old build).
  Future<void> start(String baseUrl) async {
    if (_started || !_isMacOS || baseUrl.trim().isEmpty) return;
    _started = true;
    try {
      final driver = _driver ??= _PluginSparkle();
      driver.listen(_onEvent);
      await driver.setFeedURL(feedUrlFor(baseUrl));
      await driver.setScheduledCheckInterval(checkEvery);
      await driver.checkInBackground();
      unawaited(_askAgainUntilHeard(driver));
    } catch (error) {
      debugPrint('Mac updates unavailable: $error');
    }
  }

  Future<void> _askAgainUntilHeard(SparkleDriver driver) async {
    for (var attempt = 2; attempt <= launchAttempts; attempt++) {
      await Future<void>.delayed(launchRetryAfter);
      if (_heardFromSparkle) return;
      try {
        await driver.checkInBackground();
      } catch (error) {
        debugPrint('Mac update check failed: $error');
        return;
      }
    }
  }

  void _onEvent(String type, String? version) {
    _heardFromSparkle = true;
    switch (type) {
      case 'available':
      case 'downloaded':
        updateReady.value = version ?? updateReady.value ?? 'new version';
      case 'none':
        updateReady.value = null;
    }
  }

  /// "Restart to update": Sparkle's window, with Install and Relaunch.
  Future<void> installNow() async {
    try {
      await _driver?.checkNow();
    } catch (error) {
      debugPrint('Mac update could not be opened: $error');
    }
  }
}
