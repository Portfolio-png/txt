import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../units/domain/quantity.dart';
import '../../../units/domain/unit_family.dart';
import '../../../units/domain/units.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/length_unit_field.dart';
import '../../domain/pen_paper_baseline.dart';
import '../../domain/raw_stock_form.dart';
import '../../../items/domain/part_name.dart';

/// One block of the Raw sheet review: a heading and its label–value lines.
class RawSheetReviewSection {
  const RawSheetReviewSection(this.title, this.rows);

  final String title;
  final List<(String label, String value)> rows;
}

/// The Raw sheet review, as the sections both the screen and the printed
/// sheet show — one template, so what is printed is what was reviewed.
///
/// [partName] is the part being made, [sheetLabel] the sheet it is cut from
/// ("MS · First grade · 48 × 14 in · 23 ga"). No weight is worked out from
/// the alloy: the weights shown are the ones typed in Material data.
List<RawSheetReviewSection> rawSheetReviewSections({
  required PenPaperBaseline baseline,
  required String partName,
  required String sheetLabel,
  int? partNo,
  UnitFamily? countFamily,
}) {
  final resolvedPart = partNameWithNo(partName, partNo);
  String kg(double value) => '${_kg(value)} kg';
  String mm(double value) => '${_trim(value)} mm';

  final parts = baseline.yields.where((entry) => !entry.isOffcut).toList();
  final sheetAreaMm2 = baseline.sheetWidthMm * baseline.sheetHeightMm;
  final partsAreaMm2 = parts.fold<double>(0, (sum, e) => sum + e.areaMm2);
  final yieldPct = sheetAreaMm2 > 0 ? partsAreaMm2 / sheetAreaMm2 * 100 : 0.0;

  // The form the record is for, and only what was entered (user,
  // 2026-11-24): a coil's record does not show a Sheet heading, a "0 ×
  // sheet" or a plan that says nothing is planned. The sheet is one of four,
  // shown when it is the form chosen or holds a plan of its own.
  final form = baseline.lastForm;
  final sheetHasPlan = sheetAreaMm2 > 0 || parts.isNotEmpty;
  String? given(String value) => value.trim().isEmpty ? null : value.trim();
  void add(List<(String, String)> rows, String label, String? value) {
    if (value != null && value.trim().isNotEmpty) rows.add((label, value));
  }

  final sections = <RawSheetReviewSection>[
    RawSheetReviewSection('Part', [
      ('Part', resolvedPart.trim().isEmpty ? '—' : resolvedPart.trim()),
      if (baseline.pipelineName.trim().isNotEmpty)
        ('Pipeline', baseline.pipelineName.trim()),
    ]),
  ];

  if (form == RawForm.sheet || sheetHasPlan) {
    final rows = <(String, String)>[];
    // The label spells out the sheet's size; without one it only repeats
    // the alloy, which has its own line.
    if (sheetAreaMm2 > 0) add(rows, 'Sheet', given(sheetLabel));
    add(rows, 'Alloy', given(baseline.materialName));
    add(
      rows,
      'Grade',
      baseline.materialGrade.isEmpty ? null : '${baseline.materialGrade} grade',
    );
    add(rows, 'Vendor', given(baseline.vendorName));
    if (rows.isNotEmpty) sections.add(RawSheetReviewSection('Sheet', rows));
  }
  if (parts.isNotEmpty) {
    sections.add(
      RawSheetReviewSection('Shearing plan', [
        for (final entry in parts)
          (entry.label, '${entry.count} × ${entry.sizeLabel}'),
        if (baseline.edgeTrimMm > 0) ('Edge trim', mm(baseline.edgeTrimMm)),
        if (baseline.pieceCount > 0)
          ('Pieces per sheet', piecesText(baseline.pieceCount, countFamily)),
        if (sheetAreaMm2 > 0 && partsAreaMm2 > 0)
          ('Yield', '${yieldPct.toStringAsFixed(1)}%'),
      ]),
    );
  }

  // Material in and out is each form's own: every form shown gets its own.
  final inOut = <(RawForm, PenPaperStageReconciliation)>[];
  final sheetShown = form == RawForm.sheet || sheetHasPlan;
  if (sheetShown &&
      !baseline.isGranular &&
      baseline.stageReconciliations.isNotEmpty) {
    inOut.add((RawForm.sheet, baseline.stageReconciliations.first));
  }

  // Strip, coil and roll: the one chosen, and any other holding anything —
  // the order is the order they are offered in.
  for (final band in RawForm.values.where((f) => f.isBand)) {
    final plan = baseline.formOf(band);
    if (band != form && !plan.hasData) continue;
    String? length(int? nm, String unit) => nm == null || nm <= 0
        ? null
        : '${formatLengthFromNanometres(nm, unit)} $unit';
    final fromLength = plan.partsFromLength();
    final rows = <(String, String)>[];
    add(rows, 'Width', length(plan.widthNm, plan.widthUnit));
    if (plan.lengthKnown) add(rows, 'Length', length(plan.lengthNm, plan.lengthUnit));
    add(rows, 'Thickness', length(plan.thicknessNm, plan.thicknessUnit));
    add(rows, 'Pitch', length(plan.pitchNm, plan.pitchUnit));
    if (band.isFed) {
      // The feeder machine picked (2026-12-02); an older plan's typed make.
      add(rows, 'Feeder', given(plan.feederName));
      add(rows, 'Feeder make', given(plan.feederMake));
    }
    if (fromLength != null && fromLength > 0) {
      rows.add(('Parts from the length', '$fromLength'));
    }
    add(rows, 'Alloy', given(baseline.materialName));
    add(rows, 'Grade', plan.grade.isEmpty ? null : '${plan.grade} grade');
    add(rows, 'Vendor', given(plan.vendorName));
    if (rows.isNotEmpty) sections.add(RawSheetReviewSection(band.label, rows));
    // Its own material in and out, listed below with any other form's.
    if (!baseline.isGranular) inOut.add((band, plan.reconciliation));
  }

  final rows = baseline.stageReconciliations;
  final inOutSections = <(RawForm, List<(String, String)>)>[];
  for (final (of, row) in inOut) {
    // What went in is called what it is: the label typed, else the form.
    final inName = row.inputLabel.trim().isNotEmpty
        ? row.inputLabel.trim()
        : of.label.toLowerCase();
    final weighed = row.inputKg > 0 || row.outputKg > 0;
    final lines = <(String, String)>[
      if (row.sheetsIn > 0) ('In', '${row.sheetsIn} × $inName'),
      if (row.inputKg > 0) ('Weight in', kg(row.inputKg)),
      if (row.piecesOut > 0) ('Out', piecesText(row.piecesOut, countFamily)),
      if (row.outputKg > 0) ('Weight out', kg(row.outputKg)),
      if (row.recordScrap && row.scrapKg > 0) ('Scrap', kg(row.scrapKg)),
      if (row.recordRejection && row.rejectionKg > 0)
        ('Rejection', kg(row.rejectionKg)),
      if (row.recordWeightLoss && row.weightLossKg > 0)
        ('Weight loss', kg(row.weightLossKg)),
      if (weighed)
        (
          'Balance',
          // The tolerance the balance strip in Material data uses.
          row.balanceDeltaKg.abs() < 0.05
              ? 'Tally'
              : 'Difference ${kg(row.balanceDeltaKg.abs())} '
                    '(${row.balanceDeltaKg > 0 ? 'unaccounted' : 'over'})',
        ),
    ];
    if (lines.isNotEmpty) inOutSections.add((of, lines));
  }
  // One form's figures need no name on them; two are told apart by it.
  for (final (of, lines) in inOutSections) {
    sections.add(
      RawSheetReviewSection(
        inOutSections.length == 1
            ? 'Material in and out'
            : '${of.label} in and out',
        lines,
      ),
    );
  }
  if (baseline.isGranular && rows.isNotEmpty) {
    sections.add(
      RawSheetReviewSection('Material stage by stage', [
        for (final row in rows)
          (row.stageName, '${kg(row.inputKg)} in · ${kg(row.outputKg)} out'),
      ]),
    );
  }

  final notes = baseline.notes.trim().isNotEmpty
      ? baseline.notes.trim()
      : (baseline.isGranular
            ? (rows.isEmpty ? '' : rows.first.notes.trim())
            : (baseline.chosenReconciliation?.notes.trim() ?? ''));
  // A note the sample record wrote is not a note anybody made.
  if (notes.isNotEmpty && !PenPaperBaseline.isSampleNote(notes)) {
    sections.add(RawSheetReviewSection('Notes', [('', notes)]));
  }
  return sections;
}

/// A count through the units module, spelt down the ladder once it reaches a
/// dozen: "2900 Pc (20 gro · 1 doz · 8 Pc)".
String piecesText(int count, UnitFamily? family) {
  final ladder = piecesLadder(count, family);
  final shown = piecesCount(count, family);
  return ladder == null ? shown : '$shown ($ladder)';
}

/// The count in pieces: "2900 Pc" — "2900 pcs" without the units master.
String piecesCount(int count, UnitFamily? family) => family == null
    ? '$count pcs'
    : Units.format(Quantity(count, family), display: const QtyDisplay.base());

/// The count down the gross–dozen–piece ladder, "20 gro · 1 doz · 8 Pc";
/// null below a dozen (it would only repeat the count) or without the units
/// master.
String? piecesLadder(int count, UnitFamily? family) =>
    family == null || count.abs() < 12
        ? null
        : Units.formatBreakdown(Quantity(count, family));

String _kg(double value) {
  final text = value.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '');
  return text.endsWith('.') ? '${text}0' : text;
}

String _trim(double value) => value == value.roundToDouble()
    ? value.toStringAsFixed(0)
    : value
          .toStringAsFixed(2)
          .replaceFirst(RegExp(r'0+$'), '')
          .replaceFirst(RegExp(r'\.$'), '');

/// The review on screen: each section a heading over its lines.
class RawSheetReviewCard extends StatelessWidget {
  const RawSheetReviewCard({super.key, required this.sections});

  final List<RawSheetReviewSection> sections;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, section) in sections.indexed) ...[
          if (index > 0) Divider(height: 22, color: SoftErpTheme.border),
          Text(
            section.title.toUpperCase(),
            style: TextStyle(
              color: SoftErpTheme.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 6),
          for (final (label, value) in section.rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: label.isEmpty
                  ? Text(value, style: const TextStyle(fontSize: 14))
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 140,
                          child: Text(
                            label,
                            style: TextStyle(
                              color: SoftErpTheme.textSecondary,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            value,
                            style: TextStyle(
                              color: SoftErpTheme.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
        ],
      ],
    );
  }
}

/// The PDF's built-in Helvetica has Latin-1 only: × · ³ print, a dash or an
/// arrow would come out as a missing glyph, so those are spelt plainly.
String _latin1(String text) {
  const plain = {'—': '-', '–': '-', '→': '->', '…': '...', '‘': "'", '’': "'"};
  final out = StringBuffer();
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    out.write(rune <= 0xFF ? char : (plain[char] ?? '?'));
  }
  return out.toString();
}

/// The same review as a printable A4 page, with the shearing plan drawn to
/// scale when the sheet has one.
Future<Uint8List> buildRawSheetReviewPdf({
  required PenPaperBaseline baseline,
  required List<RawSheetReviewSection> sections,
  required String partName,
}) {
  final doc = pw.Document(title: _latin1('Raw sheet - $partName'));
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(32),
      build: (context) => [
        pw.Text(
          'RAW MATERIAL',
          style: pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          _latin1(partName.trim().isEmpty ? 'Part' : partName.trim()),
          style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 12),
        if (baseline.sheetWidthMm > 0 && baseline.sheetHeightMm > 0) ...[
          _pdfCutPlan(baseline),
          pw.SizedBox(height: 12),
        ],
        for (final section in sections) ...[
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 8, bottom: 4),
            child: pw.Text(
              _latin1(section.title.toUpperCase()),
              style: pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.grey700,
              ),
            ),
          ),
          for (final (label, value) in section.rows)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 3),
              child: label.isEmpty
                  ? pw.Text(
                      _latin1(value),
                      style: const pw.TextStyle(fontSize: 10),
                    )
                  : pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.SizedBox(
                          width: 130,
                          child: pw.Text(
                            _latin1(label),
                            style: const pw.TextStyle(fontSize: 10),
                          ),
                        ),
                        pw.Expanded(
                          child: pw.Text(
                            _latin1(value),
                            style: pw.TextStyle(
                              fontSize: 10,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          pw.Divider(color: PdfColors.grey300, height: 10),
        ],
      ],
    ),
  );
  return doc.save();
}

/// The sheet as a scaled outline: each strip, and each piece cut from it.
/// Capped, so a plan of thousands of tiny blanks still prints quickly.
pw.Widget _pdfCutPlan(PenPaperBaseline baseline) {
  const maxWidth = 380.0;
  const maxHeight = 240.0;
  final sheetW = baseline.sheetWidthMm;
  final sheetH = baseline.sheetHeightMm;
  final scale = math.min(maxWidth / sheetW, maxHeight / sheetH);
  final primary = baseline.primaryAxis;
  final secondary = baseline.secondaryAxis;
  final columns = primary == SheetCutAxis.columns;

  final boxes = <pw.Widget>[];
  void box(
    double along,
    double alongSize,
    double across,
    double acrossSize,
    PdfColor fill,
  ) {
    if (boxes.length > 600) return;
    final x = columns ? along : across;
    final y = columns ? across : along;
    final w = columns ? alongSize : acrossSize;
    final h = columns ? acrossSize : alongSize;
    boxes.add(
      pw.Positioned(
        left: x * scale,
        top: y * scale,
        child: pw.Container(
          width: math.max(0.5, w * scale),
          height: math.max(0.5, h * scale),
          decoration: pw.BoxDecoration(
            color: fill,
            border: pw.Border.all(color: PdfColors.blueGrey600, width: 0.4),
          ),
        ),
      ),
    );
  }

  final acrossStart = baseline.trimMm(secondary);
  final acrossSpan = baseline.usableSpanMm(secondary);
  final gap = math.max(0.0, baseline.kerfMm);
  for (final span in baseline.bandSpansMm(primary)) {
    var at = span.startMm;
    for (var i = 0; i < span.count; i++) {
      final cuts = baseline.subCutsFor(span.index);
      if (cuts.isEmpty) {
        box(at, span.sizeMm, acrossStart, acrossSpan, PdfColors.blue50);
      } else {
        // The strip blanked: its pieces walked along it, a gap between each.
        final limit =
            acrossStart + baseline.regionExtentMm(span.index, secondary);
        var across = acrossStart;
        var first = true;
        for (final group in cuts) {
          if (!group.isComplete) continue;
          for (var n = 0; n < group.count; n++) {
            final step = (first ? 0.0 : gap) + group.sizeMm;
            if (across + step > limit + 0.001) break;
            box(
              at,
              span.sizeMm,
              across + step - group.sizeMm,
              group.sizeMm,
              PdfColors.green50,
            );
            across += step;
            first = false;
          }
        }
      }
      at += span.sizeMm + gap;
    }
  }

  return pw.Container(
    width: sheetW * scale,
    height: sheetH * scale,
    decoration: pw.BoxDecoration(
      color: PdfColors.grey100,
      border: pw.Border.all(color: PdfColors.grey800, width: 0.8),
    ),
    child: pw.Stack(children: boxes),
  );
}

/// Opens the printed review in a preview that prints or saves a PDF.
Future<void> showRawSheetReviewPrint(
  BuildContext context, {
  required PenPaperBaseline baseline,
  required List<RawSheetReviewSection> sections,
  required String partName,
}) {
  final safeName = partName.trim().isEmpty
      ? 'part'
      : partName.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-');
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: SizedBox(
        width: 860,
        height: math.min(MediaQuery.of(context).size.height - 40, 820),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Raw material review',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: PdfPreview(
                build: (_) => buildRawSheetReviewPdf(
                  baseline: baseline,
                  sections: sections,
                  partName: partName,
                ),
                allowPrinting: true,
                allowSharing: true,
                canChangeOrientation: false,
                canChangePageFormat: false,
                canDebug: false,
                pdfFileName: 'raw-sheet-$safeName.pdf',
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
