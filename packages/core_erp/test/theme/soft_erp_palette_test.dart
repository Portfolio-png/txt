import 'dart:math' as math;

import 'package:core_erp/core/theme/paper_theme_mode.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/sheet/sheet_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// WCAG relative luminance.
double _luminance(Color c) {
  double ch(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double _contrast(Color a, Color b) {
  final la = _luminance(a), lb = _luminance(b);
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

typedef _Pick = Color Function(SoftErpPalette p);

void main() {
  tearDown(() => SoftErpTheme.usePalette(SoftErpPalette.light));

  test('light palette keeps the values Paper had before dark mode', () {
    const p = SoftErpPalette.light;
    final expected = <String, (Color, Color)>{
      'canvas': (p.canvas, const Color(0xFFE8E8F0)),
      'canvasAlt': (p.canvasAlt, const Color(0xFFA7B9F9)),
      'shellSurface': (p.shellSurface, const Color(0xFFF8F9FD)),
      'cardSurface': (p.cardSurface, const Color(0xFFFFFFFF)),
      'cardSurfaceAlt': (p.cardSurfaceAlt, const Color(0xFFF7F7FB)),
      'sectionSurface': (p.sectionSurface, const Color(0xFFF6F7FB)),
      'border': (p.border, const Color(0xFFE6E8F4)),
      'borderStrong': (p.borderStrong, const Color(0xFFDDE0F0)),
      'textPrimary': (p.textPrimary, const Color(0xFF303646)),
      'textSecondary': (p.textSecondary, const Color(0xFF6C7386)),
      'textMuted': (p.textMuted, const Color(0xFF94A3B8)),
      'accent': (p.accent, const Color(0xFF5E49E6)),
      'accentDark': (p.accentDark, const Color(0xFF4F43E8)),
      'accentDeeper': (p.accentDeeper, const Color(0xFF4740B7)),
      'accentSoft': (p.accentSoft, const Color(0xFFECEBFF)),
      'accentSurface': (p.accentSurface, const Color(0xFFF1EEFF)),
      'successBg': (p.successBg, const Color(0xFFEAF8EE)),
      'successText': (p.successText, const Color(0xFF0F8B45)),
      'warningBg': (p.warningBg, const Color(0xFFFFF6E9)),
      'warningText': (p.warningText, const Color(0xFF946200)),
      'warningBorder': (p.warningBorder, const Color(0xFFFDE68A)),
      'infoBg': (p.infoBg, const Color(0xFFEBF2FF)),
      'infoText': (p.infoText, const Color(0xFF2E57C7)),
      'dangerBg': (p.dangerBg, const Color(0xFFFDEDEE)),
      'dangerText': (p.dangerText, const Color(0xFFC62828)),
      'entityItem': (p.entityItem, const Color(0xFF2E57C7)),
      'entityItemBg': (p.entityItemBg, const Color(0xFFEBF2FF)),
      'entityItemBorder': (p.entityItemBorder, const Color(0xFFC7D6F5)),
      'entityVariant': (p.entityVariant, const Color(0xFF0D7C86)),
      'entityVariantBg': (p.entityVariantBg, const Color(0xFFE4F5F7)),
      'entityVariantBorder': (p.entityVariantBorder, const Color(0xFFB6E2E7)),
      // The text-field fill main.dart used to hard-code.
      'inputFill': (p.inputFill, const Color(0xFFF8F7FC)),
      // Shell colours that were literals in app_shell / app_sidebar /
      // app_topbar before dark mode step 2.
      'successBorder': (p.successBorder, const Color(0xFF9DD8A4)),
      'navTile': (p.navTile, const Color(0xFFEFEFF2)),
      'navTileRaised': (p.navTileRaised, const Color(0xFFFFFFFF)),
      'navTileChip': (p.navTileChip, const Color(0xFFE3E6FB)),
      'glassFill': (p.glassFill, const Color(0xCCFFFFFF)),
      'glassChip': (p.glassChip, const Color(0x6EFFFFFF)),
      'glassBorder': (p.glassBorder, const Color(0x40FFFFFF)),
      'avatarSurface': (p.avatarSurface, const Color(0xFFD9DCEC)),
    };
    for (final e in expected.entries) {
      expect(e.value.$1, e.value.$2, reason: e.key);
    }
  });

  // Each text colour against each surface it is drawn on. Dark must read at
  // least as well as light does, or reach the bar (4.5 = WCAG AA for text).
  final surfaces = <String, _Pick>{
    'canvas': (p) => p.canvas,
    'shellSurface': (p) => p.shellSurface,
    'cardSurface': (p) => p.cardSurface,
    'cardSurfaceAlt': (p) => p.cardSurfaceAlt,
    'sectionSurface': (p) => p.sectionSurface,
    'inputFill': (p) => p.inputFill,
    'navTile': (p) => p.navTile,
    'navTileRaised': (p) => p.navTileRaised,
    'canvasAlt': (p) => p.canvasAlt,
  };
  final pairs = <(String, _Pick, String, _Pick, double)>[
    for (final s in surfaces.entries) ...[
      ('textPrimary', (p) => p.textPrimary, s.key, s.value, 7),
      ('textSecondary', (p) => p.textSecondary, s.key, s.value, 4.5),
      ('accentDeeper', (p) => p.accentDeeper, s.key, s.value, 4.5),
      // Placeholders and greyed-out values: a step back, still legible.
      ('textMuted', (p) => p.textMuted, s.key, s.value, 3),
      // accent is both a fill under white text and a text colour on cards;
      // one violet cannot reach 4.5 both ways on dark, so it is balanced at
      // the 3:1 UI-element bar with margin. Split planned (doc 17, step 4).
      ('accent', (p) => p.accent, s.key, s.value, 3.5),
    ],
    ('successText', (p) => p.successText, 'successBg', (p) => p.successBg, 4.5),
    ('warningText', (p) => p.warningText, 'warningBg', (p) => p.warningBg, 4.5),
    ('infoText', (p) => p.infoText, 'infoBg', (p) => p.infoBg, 4.5),
    ('dangerText', (p) => p.dangerText, 'dangerBg', (p) => p.dangerBg, 4.5),
    (
      'entityItem',
      (p) => p.entityItem,
      'entityItemBg',
      (p) => p.entityItemBg,
      4.5,
    ),
    (
      'entityVariant',
      (p) => p.entityVariant,
      'entityVariantBg',
      (p) => p.entityVariantBg,
      4.5,
    ),
    (
      'accentDeeper',
      (p) => p.accentDeeper,
      'accentSoft',
      (p) => p.accentSoft,
      4.5,
    ),
    ('accent', (p) => p.accent, 'accentSurface', (p) => p.accentSurface, 3.5),
    ('white', (p) => Colors.white, 'accent', (p) => p.accent, 3.5),
    ('white', (p) => Colors.white, 'accentDark', (p) => p.accentDark, 4.5),
    (
      'textPrimary',
      (p) => p.textPrimary,
      'avatarSurface',
      (p) => p.avatarSurface,
      7,
    ),
    (
      'textSecondary',
      (p) => p.textSecondary,
      'navTileChip',
      (p) => p.navTileChip,
      4.5,
    ),
  ];

  test('dark text reads at least as well as light, or reaches the bar', () {
    final failures = <String>[];
    for (final (fg, pickFg, bg, pickBg, bar) in pairs) {
      final light = _contrast(
        pickFg(SoftErpPalette.light),
        pickBg(SoftErpPalette.light),
      );
      final dark = _contrast(
        pickFg(SoftErpPalette.dark),
        pickBg(SoftErpPalette.dark),
      );
      final need = math.min(light, bar);
      if (dark + 1e-9 < need) {
        failures.add(
          '$fg on $bg: dark ${dark.toStringAsFixed(2)} < '
          '${need.toStringAsFixed(2)} (light ${light.toStringAsFixed(2)})',
        );
      }
    }
    expect(failures, isEmpty);
  });

  test('dark surfaces are dark and dark text is light', () {
    const d = SoftErpPalette.dark;
    for (final s in surfaces.values) {
      expect(_luminance(s(d)), lessThan(0.05));
    }
    expect(_luminance(d.textPrimary), greaterThan(0.6));
  });

  group('PaperThemeMode', () {
    testWidgets('the phone apps are light on a device set to dark, and give the mode back', (tester) async {
      final mode = PaperThemeMode(
        initial: ThemeMode.system,
        platformBrightness: () => Brightness.dark,
      );
      expect(SoftErpTheme.isDark, isTrue);
      final show = ValueNotifier<bool>(true);
      await tester.pumpWidget(
        ChangeNotifierProvider<PaperThemeMode>.value(
          value: mode,
          child: ValueListenableBuilder<bool>(
            valueListenable: show,
            builder: (_, on, __) => on
                ? const PaperLightOnly(child: SizedBox())
                : const SizedBox(),
          ),
        ),
      );
      await tester.pump();
      expect(SoftErpTheme.isDark, isFalse);
      expect(mode.isDark, isFalse);
      expect(mode.mode, ThemeMode.system, reason: 'the mode itself is kept');
      show.value = false;
      await tester.pump();
      await tester.pump();
      expect(SoftErpTheme.isDark, isTrue);
    });

    test('parses the build flag; anything unknown is light', () {
      expect(PaperThemeMode.parse('dark'), ThemeMode.dark);
      expect(PaperThemeMode.parse(' System '), ThemeMode.system);
      expect(PaperThemeMode.parse(''), ThemeMode.light);
      expect(PaperThemeMode.parse('purple'), ThemeMode.light);
    });

    test('swaps the palette the tokens read and tells listeners', () {
      final mode = PaperThemeMode(platformBrightness: () => Brightness.light);
      expect(SoftErpTheme.cardSurface, SoftErpPalette.light.cardSurface);
      var told = 0;
      mode.addListener(() => told++);

      mode.mode = ThemeMode.dark;
      expect(mode.isDark, isTrue);
      expect(SoftErpTheme.isDark, isTrue);
      expect(SoftErpTheme.cardSurface, SoftErpPalette.dark.cardSurface);
      expect(SoftErpTheme.textPrimary, SoftErpPalette.dark.textPrimary);
      expect(told, 1);

      // System on a light computer: back to light.
      mode.mode = ThemeMode.system;
      expect(SoftErpTheme.isDark, isFalse);
      expect(told, 2);
    });

    test('system mode follows the computer', () {
      var platform = Brightness.dark;
      final mode = PaperThemeMode(
        initial: ThemeMode.system,
        platformBrightness: () => platform,
      );
      expect(SoftErpTheme.isDark, isTrue);
      platform = Brightness.light;
      mode.didChangePlatformBrightness();
      expect(SoftErpTheme.isDark, isFalse);
    });

    test('nothing saved follows the computer, and is not saved', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final mode = PaperThemeMode(platformBrightness: () => Brightness.dark);
      await mode.restore();
      expect(mode.mode, ThemeMode.system);
      expect(SoftErpTheme.isDark, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PaperThemeMode.prefsKey), isNull);
    });

    test('the saved choice is restored, and a new choice is saved', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PaperThemeMode.prefsKey: 'dark',
      });
      final mode = PaperThemeMode();
      await mode.restore();
      expect(mode.mode, ThemeMode.dark);
      expect(SoftErpTheme.isDark, isTrue);

      mode.mode = ThemeMode.system;
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PaperThemeMode.prefsKey), 'system');
    });

    test('the build flag overrides the saved choice and is not saved', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        PaperThemeMode.prefsKey: 'light',
      });
      final mode = PaperThemeMode();
      await mode.restore(override: 'dark');
      expect(SoftErpTheme.isDark, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PaperThemeMode.prefsKey), 'light');
    });

    test('picking a mode tells listeners even when the colours stay', () {
      final mode = PaperThemeMode(platformBrightness: () => Brightness.light);
      var told = 0;
      mode.addListener(() => told++);
      mode.mode = ThemeMode.system; // light → system(light): same colours
      expect(told, 1);
      expect(SoftErpTheme.isDark, isFalse);
    });
  });

  group('adapt (literal colours on either palette)', () {
    // The long tail: Tailwind-ish slates and tints written for light.
    const surfaces = [
      Color(0xFFFFFFFF),
      Color(0xFFF8FAFC),
      Color(0xFFF1F5F9),
      Color(0xFFEFF6FF),
      Color(0xFFFFF7ED),
      Color(0xFFECFDF3),
    ];
    const texts = [
      Color(0xFF0F172A),
      Color(0xFF334155),
      Color(0xFF475569),
      Color(0xFF64748B),
      Color(0xFF1D4ED8),
      Color(0xFFB45309),
      Color(0xFF047857),
      Color(0xFFB91C1C),
    ];

    test('light returns the colour untouched', () {
      for (final c in [...surfaces, ...texts]) {
        expect(SoftErpTheme.adapt(c), c);
      }
    });

    test('translucent colours are left alone in dark', () {
      SoftErpTheme.usePalette(SoftErpPalette.dark);
      for (final c in const [
        Color(0x66100D1F),
        Color(0x14000000),
        Color(0x40FFFFFF),
      ]) {
        expect(SoftErpTheme.adapt(c), c);
      }
    });

    test('dark: surfaces go dark, text goes light, and text still reads', () {
      SoftErpTheme.usePalette(SoftErpPalette.dark);
      for (final c in surfaces) {
        expect(_luminance(SoftErpTheme.adapt(c)), lessThan(0.05), reason: '$c');
      }
      // Every adapted text colour against every adapted surface: at least the
      // 3:1 bar, and slate body text at AA.
      for (final t in texts) {
        for (final bg in surfaces) {
          final ratio = _contrast(
            SoftErpTheme.adapt(t),
            SoftErpTheme.adapt(bg),
          );
          expect(ratio, greaterThanOrEqualTo(3), reason: '$t on $bg: $ratio');
        }
      }
      for (final t in const [
        Color(0xFF0F172A),
        Color(0xFF334155),
        Color(0xFF475569),
      ]) {
        final ratio = _contrast(
          SoftErpTheme.adapt(t),
          SoftErpTheme.adapt(const Color(0xFFFFFFFF)),
        );
        expect(ratio, greaterThanOrEqualTo(4.5), reason: '$t on white: $ratio');
      }
    });

    test('adaptFill darkens only light fills', () {
      SoftErpTheme.usePalette(SoftErpPalette.dark);
      // A pale panel goes dark …
      expect(
        _luminance(SoftErpTheme.adaptFill(const Color(0xFFF1F5F9))),
        lessThan(0.05),
      );
      // … a deliberate dark card and a red delete button stay, so the white
      // text on them keeps reading.
      for (final c in const [
        Color(0xFF0F172A),
        Color(0xFFDC2626),
        Color(0xFF2D8CFF),
      ]) {
        expect(SoftErpTheme.adaptFill(c), c, reason: '$c');
        expect(
          _contrast(Colors.white, SoftErpTheme.adaptFill(c)),
          greaterThanOrEqualTo(3),
        );
      }
    });

    test('adaptInk lightens dark ink and leaves light ink alone', () {
      SoftErpTheme.usePalette(SoftErpPalette.dark);
      expect(
        _luminance(SoftErpTheme.adaptInk(const Color(0xFF334155))),
        greaterThan(0.5),
      );
      // Light ink was written for a dark card, which adaptFill keeps dark.
      const onDarkCard = Color(0xFFCBD5E1);
      expect(SoftErpTheme.adaptInk(onDarkCard), onDarkCard);
      expect(
        _contrast(
          SoftErpTheme.adaptInk(onDarkCard),
          SoftErpTheme.adaptFill(const Color(0xFF0F172A)),
        ),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('coloured ink never sinks into the dark card (Jobs empty icon)', () {
      SoftErpTheme.usePalette(SoftErpPalette.dark);
      for (final c in const [
        Color(0xFF6C63FF),
        Color(0xFF1100FF),
        Color(0xFF3B82F6),
        Color(0xFF2563EB),
        Color(0xFF0EA5E9),
        Color(0xFFF59E0B),
        Color(0xFFDC2626),
        Color(0xFF16A34A),
      ]) {
        final ink = SoftErpTheme.adaptInk(c);
        expect(
          _contrast(ink, SoftErpPalette.dark.cardSurface),
          greaterThanOrEqualTo(4.5),
          reason: '${c.toARGB32().toRadixString(16)} -> '
              '${ink.toARGB32().toRadixString(16)}',
        );
        // Same hue: still recognisably the same colour.
        expect(
          (HSLColor.fromColor(ink).hue - HSLColor.fromColor(c).hue).abs(),
          lessThan(1.0),
        );
      }
    });

    test('light leaves fill and ink untouched too', () {
      for (final c in const [
        Color(0xFFF1F5F9),
        Color(0xFF0F172A),
        Color(0xFF334155),
      ]) {
        expect(SoftErpTheme.adaptFill(c), c);
        expect(SoftErpTheme.adaptInk(c), c);
      }
    });

    test('dark keeps the order: lighter in light is darker in dark', () {
      SoftErpTheme.usePalette(SoftErpPalette.dark);
      for (var v = 0; v < 255; v += 15) {
        final a = Color.fromARGB(255, v, v, v);
        final b = Color.fromARGB(255, v + 15, v + 15, v + 15);
        expect(
          _luminance(SoftErpTheme.adapt(a)),
          greaterThan(_luminance(SoftErpTheme.adapt(b))),
        );
      }
    });
  });

  // Scanners read codes off the screen: dark bars on white in both palettes.
  test('barcodes never follow the palette', () {
    expect(SoftErpTheme.barcodeInk, const Color(0xFF111827));
    expect(SoftErpTheme.barcodeBackground, isNull);
    SoftErpTheme.usePalette(SoftErpPalette.dark);
    expect(SoftErpTheme.barcodeInk, const Color(0xFF111827));
    expect(SoftErpTheme.barcodeBackground, SoftErpTheme.barcodePaper);
    expect(
      _contrast(SoftErpTheme.barcodeInk, SoftErpTheme.barcodePaper),
      greaterThan(15),
    );
  });

  // B: step 1 turned `static const TextStyle label = TextStyle(color: token)`
  // into a field set once, which never followed the palette. Styles read a
  // token at each use.
  test('shared styles follow the palette', () {
    expect(SheetStyle.label.color, SoftErpPalette.light.textSecondary);
    SoftErpTheme.usePalette(SoftErpPalette.dark);
    expect(SheetStyle.label.color, SoftErpPalette.dark.textSecondary);
    expect(SheetStyle.sectionTitle.color, SoftErpPalette.dark.textPrimary);
  });

  testWidgets('a const widget redraws in the new palette, keeping its state', (
    tester,
  ) async {
    final mode = PaperThemeMode(platformBrightness: () => Brightness.light);
    await tester.pumpWidget(
      const Directionality(textDirection: TextDirection.ltr, child: _Counter()),
    );
    await tester.tap(find.byType(_Counter));
    await tester.pump();
    Text text() => tester.widget<Text>(find.byType(Text));
    expect(text().data, '1');
    expect(text().style!.color, SoftErpPalette.light.textPrimary);

    mode.mode = ThemeMode.dark;
    await tester.pump();
    expect(text().data, '1', reason: 'state kept, not remounted');
    expect(text().style!.color, SoftErpPalette.dark.textPrimary);
  });

  testWidgets('a painter that never asks to repaint still repaints on a switch', (
    tester,
  ) async {
    final mode = PaperThemeMode(platformBrightness: () => Brightness.light);
    final painter = _StubbornPainter();
    await tester.pumpWidget(CustomPaint(painter: painter, size: const Size(10, 10)));
    expect(painter.painted.last, SoftErpPalette.light.canvas);

    mode.mode = ThemeMode.dark;
    await tester.pump();
    expect(painter.painted.last, SoftErpPalette.dark.canvas);
  });

  test('accent ink is the accent in light and reads as text in dark', () {
    final light = SoftErpPalette.light;
    expect(light.accentInk, light.accent);
    expect(light.accentDarkInk, light.accentDark);
    final dark = SoftErpPalette.dark;
    for (final bg in [
      dark.cardSurface,
      dark.cardSurfaceAlt,
      dark.sectionSurface,
      dark.canvas,
      dark.accentSoft,
      dark.accentSurface,
      dark.navTile,
    ]) {
      expect(_contrast(dark.accentInk, bg), greaterThanOrEqualTo(4.5));
      expect(_contrast(dark.accentDarkInk, bg), greaterThanOrEqualTo(4.5));
    }
  });
}

/// Reads the palette inside paint and never asks to repaint, as many of the
/// app's painters do.
class _StubbornPainter extends CustomPainter {
  final List<Color> painted = <Color>[];

  @override
  void paint(Canvas canvas, Size size) {
    painted.add(SoftErpTheme.canvas);
    canvas.drawRect(Offset.zero & size, Paint()..color = SoftErpTheme.canvas);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int taps = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: () => setState(() => taps++),
    child: Text('$taps', style: TextStyle(color: SoftErpTheme.textPrimary)),
  );
}
