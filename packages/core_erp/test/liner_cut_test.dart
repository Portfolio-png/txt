import 'package:core_erp/features/production_pipelines/domain/pen_paper_baseline.dart';
import 'package:flutter_test/flutter_test.dart';

// Owner, 2026-12-04: edge trim = width ÷ liner size; the whole number is the
// strips the sheet gives, the fraction left is edge trim, halved for the two
// sides — and edge trim is one of the things the scrap is made of.
void main() {
  test('1000 mm ÷ 120 mm: 8 strips, 40 mm left, 20 mm each side', () {
    final cut = LinerCut.of(widthMm: 1000, linerMm: 120)!;
    expect(cut.strips, 8);
    expect(cut.ratio, closeTo(8.3333, 0.0001));
    expect(cut.edgeTrimTotalMm, 40);
    expect(cut.edgeTrimPerSideMm, 20);
    expect(cut.edgeTrimShare, closeTo(0.04, 1e-9));
  });

  test('an exact fit leaves no edge trim', () {
    final cut = LinerCut.of(widthMm: 960, linerMm: 120)!;
    expect(cut.strips, 8);
    expect(cut.edgeTrimTotalMm, 0);
  });

  test('a liner wider than the sheet gives no strips: all of it is trim', () {
    final cut = LinerCut.of(widthMm: 100, linerMm: 120)!;
    expect(cut.strips, 0);
    expect(cut.edgeTrimTotalMm, 100);
  });

  test('no width or no liner: nothing to cut', () {
    expect(LinerCut.of(widthMm: 0, linerMm: 120), isNull);
    expect(LinerCut.of(widthMm: 1000, linerMm: 0), isNull);
  });

  test('fractions stay exact: 1219.2 mm (48 in) ÷ 40.5 mm', () {
    final cut = LinerCut.of(widthMm: 1219.2, linerMm: 40.5)!;
    expect(cut.strips, 30);
    expect(cut.edgeTrimTotalMm, closeTo(4.2, 1e-9));
    expect(cut.edgeTrimPerSideMm, closeTo(2.1, 1e-9));
  });

  test(
    'the liner plans the sheet: strips across the width, trim left & right',
    () {
      final sheet = PenPaperBaseline.blank().copyWith(
        sheetWidthInches: 1000 / 25.4,
        sheetHeightInches: 2000 / 25.4,
        edgeTrimMm: 7,
        edgeTrimAxis: SheetCutAxis.rows,
      );
      final planned = sheet.withLinerCut(120);
      expect(planned.edgeTrimMm, closeTo(20, 1e-6));
      expect(planned.edgeTrimAxis, SheetCutAxis.columns);
      expect(planned.primaryAxis, SheetCutAxis.columns);
      expect(planned.bands.single.sizeMm, 120);
      expect(planned.bands.single.count, 8);
      expect(planned.overruns(SheetCutAxis.columns), isFalse);
      expect(planned.edgeTrimShare, closeTo(0.04, 1e-6));
    },
  );

  test('no width: the plan is left as it was', () {
    final sheet = PenPaperBaseline.blank().copyWith(edgeTrimMm: 5);
    expect(sheet.withLinerCut(120).edgeTrimMm, 5);
  });
}
