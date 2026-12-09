import 'package:core_erp/core/theme/blueprint.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Raw material planning drawings in dark mode are a blueprint (owner,
// 2026-12-09); light mode stays exactly as it was.
void main() {
  tearDown(() => SoftErpTheme.usePalette(SoftErpPalette.light));

  final light = BoxDecoration(
    color: SoftErpTheme.cardSurface,
    borderRadius: BorderRadius.circular(8),
  );

  test('light mode: the panel, words and grid are what they were', () {
    SoftErpTheme.usePalette(SoftErpPalette.light);
    expect(Blueprint.on, isFalse);
    expect(identical(Blueprint.panel(light), light), isTrue);
    expect(Blueprint.text(Colors.grey), Colors.grey);
    const child = SizedBox();
    expect(identical(Blueprint.grid(child: child), child), isTrue);
  });

  test('dark mode: blue paper with a white frame, white words, a grid', () {
    SoftErpTheme.usePalette(SoftErpPalette.dark);
    expect(Blueprint.on, isTrue);
    final panel = Blueprint.panel(light);
    expect(panel.gradient, isA<RadialGradient>());
    expect((panel.gradient! as RadialGradient).colors, [Blueprint.paper, Blueprint.paperEdge]);
    expect(panel.borderRadius, light.borderRadius, reason: 'same shape as the light panel');
    expect(Blueprint.text(Colors.grey), Blueprint.white(0.86));
    expect(Blueprint.grid(child: const SizedBox()), isA<CustomPaint>());
  });

  test('a band keeps its hue on blueprint, lifted so it reads on blue', () {
    const clay = Color(0xFFC7734B);
    final pencil = Blueprint.pencil(clay);
    expect(HSLColor.fromColor(pencil).hue, closeTo(HSLColor.fromColor(clay).hue, 1));
    expect(pencil.computeLuminance(), greaterThan(clay.computeLuminance()));
  });

  testWidgets('light mode: a drawing panel lays out as the Container it replaced', (tester) async {
    SoftErpTheme.usePalette(SoftErpPalette.light);
    final deco = BoxDecoration(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: SoftErpTheme.border),
    );
    const pad = EdgeInsets.fromLTRB(14, 12, 14, 10);
    Future<Rect> boxIn(Widget panel) async {
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: SizedBox(width: 300, height: 200, child: panel)),
      ));
      return tester.getRect(find.byKey(const ValueKey('inner')));
    }

    const inner = SizedBox.expand(key: ValueKey('inner'));
    final before = await boxIn(Container(padding: pad, decoration: deco, child: inner));
    final after = await boxIn(Blueprint.sheet(light: deco, padding: pad, child: inner));
    expect(after, before);
  });
}
