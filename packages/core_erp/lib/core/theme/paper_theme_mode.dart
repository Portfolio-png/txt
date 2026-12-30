import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'soft_erp_theme.dart';

/// Which palette Paper draws with: light, dark, or whatever the computer is
/// set to. Swapping it swaps [SoftErpTheme]'s palette and redraws every widget
/// in place, so nothing is remounted and typed input survives.
///
/// The choice is made in Settings › Appearance and kept per computer under
/// [prefsKey]. Nothing saved means [defaultMode]: follow the computer
/// (Docs/architecture/17-dark-mode.md; light until step 4's polish was done). A developer build with
/// `--dart-define=PAPER_THEME=light|dark|system` overrides the saved choice.
class PaperThemeMode extends ChangeNotifier with WidgetsBindingObserver {
  PaperThemeMode({
    ThemeMode initial = ThemeMode.light,
    Brightness Function()? platformBrightness,
  }) : _mode = initial,
       _platformBrightness = platformBrightness ?? _systemBrightness {
    _brightness = _resolve();
    SoftErpTheme.usePalette(_paletteFor(_brightness));
  }

  /// The mode when nothing has been picked on this computer.
  static const ThemeMode defaultMode = ThemeMode.system;

  /// Where the choice is kept, as `light`, `dark` or `system`.
  static const String prefsKey = 'paper.themeMode';

  /// The stored word for a mode; [parse] reads it back.
  static String nameOf(ThemeMode mode) => switch (mode) {
    ThemeMode.dark => 'dark',
    ThemeMode.system => 'system',
    ThemeMode.light => 'light',
  };

  /// `light`, `dark` or `system`; anything else is light.
  static ThemeMode parse(String value) => switch (value.trim().toLowerCase()) {
    'dark' => ThemeMode.dark,
    'system' => ThemeMode.system,
    _ => ThemeMode.light,
  };

  static Brightness _systemBrightness() =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness;

  final Brightness Function() _platformBrightness;
  ThemeMode _mode;
  late Brightness _brightness;
  bool _observing = false;
  SharedPreferences? _prefs;

  ThemeMode get mode => _mode;
  Brightness get brightness => _brightness;
  bool get isDark => _brightness == Brightness.dark;

  /// Changing the mode always notifies (the setting shows which one is
  /// picked), redraws only when the brightness actually changes, and is
  /// saved once [restore] has connected the store.
  set mode(ThemeMode value) {
    if (value == _mode) return;
    _mode = value;
    final prefs = _prefs;
    if (prefs != null) unawaited(prefs.setString(prefsKey, nameOf(value)));
    if (!_apply()) notifyListeners();
  }

  /// Read the saved choice and save later changes. Call before the first
  /// frame so the app opens in its own colours. A non-empty [override] (the
  /// `PAPER_THEME` dart-define) wins over the saved choice and is not saved.
  Future<void> restore({String override = ''}) async {
    final prefs = await SharedPreferences.getInstance();
    if (override.trim().isNotEmpty) {
      mode = parse(override);
      return;
    }
    final saved = prefs.getString(prefsKey);
    mode = saved == null ? defaultMode : parse(saved);
    _prefs = prefs;
  }

  /// Follow the computer's light/dark switch while the mode is system.
  void observePlatform() {
    if (_observing) return;
    WidgetsBinding.instance.addObserver(this);
    _observing = true;
  }

  @override
  void didChangePlatformBrightness() {
    if (_mode == ThemeMode.system) _apply();
  }

  @override
  void dispose() {
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool _lightOnly = false;

  /// The phone apps are drawn light only (owner, 2026-12-30: their designs
  /// are light, and a tablet set to dark must not turn them dark). Kept
  /// apart from [mode], which is neither changed nor saved. Called while a
  /// widget is built, so the palette changes at once and the app is told
  /// after the frame.
  bool get lightOnly => _lightOnly;
  void holdLight(bool value) {
    if (value == _lightOnly) return;
    _lightOnly = value;
    final next = _resolve();
    if (next == _brightness) return;
    _brightness = next;
    SoftErpTheme.usePalette(_paletteFor(next));
    SchedulerBinding.instance.addPostFrameCallback((_) {
      notifyListeners();
      _redrawEverything();
    });
  }

  Brightness _resolve() => _lightOnly ? Brightness.light : switch (_mode) {
    ThemeMode.dark => Brightness.dark,
    ThemeMode.light => Brightness.light,
    ThemeMode.system => _platformBrightness(),
  };

  static SoftErpPalette _paletteFor(Brightness b) =>
      b == Brightness.dark ? SoftErpPalette.dark : SoftErpPalette.light;

  /// Whether the brightness changed (and listeners were told).
  bool _apply() {
    final next = _resolve();
    if (next == _brightness) return false;
    _brightness = next;
    SoftErpTheme.usePalette(_paletteFor(next));
    notifyListeners();
    _redrawEverything();
    return true;
  }

  /// Tokens are read during build, and a widget that did not change (a
  /// `const` one, or a subtree under an unchanged parent) is not rebuilt by
  /// its ancestor's rebuild. So every element is marked dirty: state is kept,
  /// every build reads the new palette.
  ///
  /// A CustomPainter that reads tokens inside `paint` and whose
  /// `shouldRepaint` compares only its own fields would keep the old colours
  /// (its widget rebuilds, but the painter says nothing changed). Every render
  /// object is also marked for paint, which runs `paint` regardless.
  static void _redrawEverything() {
    final binding = WidgetsBinding.instance;
    void markAll() {
      final root = binding.rootElement;
      if (root == null) return;
      void visit(Element e) {
        e.markNeedsBuild();
        e.renderObject?.markNeedsPaint();
        e.visitChildren(visit);
      }

      root.markNeedsBuild();
      root.visitChildren(visit);
    }

    // Marking dirty during a build is not allowed: wait for the frame to end.
    if (binding.schedulerPhase == SchedulerPhase.idle ||
        binding.schedulerPhase == SchedulerPhase.postFrameCallbacks) {
      markAll();
    } else {
      binding.addPostFrameCallback((_) => markAll());
    }
  }
}

/// Draws [child] light whatever the mode (the phone apps, owner 2026-12-30),
/// and gives the mode back when it goes.
class PaperLightOnly extends StatefulWidget {
  const PaperLightOnly({super.key, required this.child});

  final Widget child;

  @override
  State<PaperLightOnly> createState() => _PaperLightOnlyState();
}

class _PaperLightOnlyState extends State<PaperLightOnly> {
  PaperThemeMode? _mode;

  @override
  void initState() {
    super.initState();
    _mode = Provider.of<PaperThemeMode?>(context, listen: false);
    _mode?.holdLight(true);
  }

  @override
  void dispose() {
    _mode?.holdLight(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
