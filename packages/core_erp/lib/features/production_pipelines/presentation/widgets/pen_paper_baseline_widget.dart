import 'dart:convert' show jsonEncode;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../sheet/sheet_style.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/widgets/pm_segmented_control.dart';
import '../../domain/pen_paper_baseline.dart';
import '../../domain/pipeline_stage_node.dart';
import '../../../units/domain/unit_family.dart';
import '../../../units/presentation/widgets/quantity_field.dart';

/// Write-only record for a sample production run's material flow, in kilograms.
/// Either the pipeline as a whole, or stage by stage.
class PenPaperBaselineWidget extends StatefulWidget {
  const PenPaperBaselineWidget({
    super.key,
    required this.baseline,
    required this.onChanged,
    this.readOnly = false,
    this.stageNodes = const [],
    this.showChrome = true,
    this.pipelineId,
    this.pipelineName = '',
    this.unattachedHint,
    this.itemName = '',
    this.sheetLabel = '',
    this.countFamily,
    this.followsSheetPlan = false,
    this.stockNoun = 'sheet',
    this.allowStageByStage = true,
  });

  final PenPaperBaseline baseline;
  final ValueChanged<PenPaperBaseline> onChanged;
  final bool readOnly;

  /// The pipeline's process nodes, in reading order. The stage-by-stage table
  /// titles a row per node — the node names are the work ("Piercing"), where the
  /// board's column labels are only positions ("Stage 2").
  final List<PipelineStageNode> stageNodes;

  /// Whether to draw the surrounding card and the title row. Hosts that already
  /// sit the widget inside their own titled section pass false, so the heading
  /// is not printed twice.
  final bool showChrome;

  /// The pipeline this sample is being recorded against. Stamped onto the
  /// baseline so the weights stay interpretable if the item is later moved to
  /// a different route.
  final String? pipelineId;
  final String pipelineName;

  /// What the strip says when there is no [pipelineId], in place of the
  /// default "pick a default pipeline". A host whose parts are routed rather
  /// than pointed at a pipeline names its own way to attach one.
  final String? unattachedHint;

  /// The part being made: what the Output row is called.
  final String itemName;

  /// The sheet planned in step 1 ("Steel / MS · 48 × 96 in · 1.6 mm"): what
  /// the Input row is called.
  final String sheetLabel;

  /// The Count family (Pc, doz, gro) the output pieces are typed in. Null
  /// when it is not seeded, and the field takes whole pieces.
  final UnitFamily? countFamily;

  /// Whether this host planned a sheet the figures can follow (the Raw sheet
  /// panel). Off, the widget is the plain trial-run record it always was:
  /// it shows what is stored and writes only when someone types.
  final bool followsSheetPlan;

  /// What one unit of the input is called — "sheet", "strip", "coil",
  /// "roll" — for the input count and its per-unit average.
  final String stockNoun;

  /// Whether Stage by Stage is offered. A strip, coil or roll records one
  /// row, weight in and pieces out, so the toggle is not drawn for them.
  final bool allowStageByStage;

  @override
  State<PenPaperBaselineWidget> createState() => _PenPaperBaselineWidgetState();
}

class _PenPaperBaselineWidgetState extends State<PenPaperBaselineWidget> {
  late bool _isGranular;

  late TextEditingController _wholeInputCtrl;
  late TextEditingController _wholeOutputCtrl;
  late TextEditingController _wholeInputQtyCtrl;
  late TextEditingController _wholeRejectionPctCtrl;
  late TextEditingController _wholeScrapCtrl;
  late TextEditingController _wholeLossCtrl;
  late TextEditingController _wholeNotesCtrl;

  /// Pieces out, in whole base units of Count, and the unit they were typed
  /// in. A count is an integer (the units contract), so it is not a text
  /// field's double like the weights beside it.
  int? _outputPieces;
  int? _outputUnitId;

  bool _wholeRecordScrap = true;

  /// Whether scrap is still the balance — in less out, rejection and weight
  /// loss — and so follows the weights as they are typed. Typing a different
  /// figure stops it; "Use" beside it puts the balance back. Not stored: a
  /// record whose scrap equals its balance simply reads as following it.
  bool _scrapAuto = true;
  bool _wholeRecordRejection = true;
  bool _wholeRecordWeightLoss = true;

  /// The row the fields were last filled from, or last sent up. A baseline
  /// coming back that matches it is this widget's own edit returning, and
  /// refilling the fields from it would move the cursor under the typing.
  String _shownJson = '';

  @override
  void initState() {
    super.initState();
    _isGranular = widget.baseline.isGranular;
    _wholeInputCtrl = TextEditingController();
    _wholeOutputCtrl = TextEditingController();
    _wholeInputQtyCtrl = TextEditingController();
    _wholeRejectionPctCtrl = TextEditingController();
    _wholeScrapCtrl = TextEditingController();
    _wholeLossCtrl = TextEditingController();
    _wholeNotesCtrl = TextEditingController();
    _fillWhole(_wholeRow);
    _ensureStageReconciliations();
    _syncWholeRow();
  }

  @override
  void didUpdateWidget(PenPaperBaselineWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A baseline reloaded from outside (a save elsewhere, Edit pressed, the
    // plan changed in step 1) shows here, unless it is this widget's own edit
    // coming back.
    if (widget.baseline.isGranular != oldWidget.baseline.isGranular) {
      _isGranular = widget.baseline.isGranular;
    }
    final inputsChanged =
        !identical(widget.baseline, oldWidget.baseline) ||
        widget.sheetLabel != oldWidget.sheetLabel ||
        widget.itemName != oldWidget.itemName;
    if (inputsChanged) {
      final row = _wholeRow;
      if (_json(row) != _shownJson) _fillWhole(row);
    }
    if (!listEquals(widget.stageNodes, oldWidget.stageNodes)) {
      _ensureStageReconciliations();
    }
    _syncWholeRow();
  }

  static String _json(PenPaperStageReconciliation row) =>
      jsonEncode(row.toJson());

  /// Whether Material data is still the sheet plan's: nobody has typed over
  /// it, so it follows the plan as the plan changes.
  bool get _followsPlan =>
      widget.followsSheetPlan &&
      widget.baseline.materialFromPlan &&
      !widget.baseline.isGranular;

  PenPaperStageReconciliation? get _storedWhole =>
      widget.baseline.stageReconciliations.firstOrNull;

  /// The whole-pipeline row as shown: the sheet plan's while it is followed,
  /// else what was recorded — named by the sheet and the part as they are now.
  PenPaperStageReconciliation get _wholeRow {
    final stored = _storedWhole;
    if (_followsPlan) {
      return widget.baseline.reconciliationFromPlan(
        sheetLabel: widget.sheetLabel,
        partName: widget.itemName.trim(),
        keepFrom: stored,
      );
    }
    final row =
        stored ??
        PenPaperStageReconciliation.empty.copyWith(inputSheets: 1, inputQty: 1);
    return row.copyWith(
      inputLabel: widget.sheetLabel.isEmpty ? null : widget.sheetLabel,
      outputLabel: widget.itemName.trim().isEmpty
          ? null
          : widget.itemName.trim(),
    );
  }

  void _fillWhole(PenPaperStageReconciliation row) {
    _shownJson = _json(row);
    _wholeRecordScrap = row.recordScrap;
    _wholeRecordRejection = row.recordRejection;
    _wholeRecordWeightLoss = row.recordWeightLoss;
    _wholeInputCtrl.text = _kg(row.inputKg);
    _wholeOutputCtrl.text = _kg(row.outputKg);
    final sheets = row.sheetsIn;
    _wholeInputQtyCtrl.text = sheets > 0 ? '$sheets' : '';
    _outputPieces = row.piecesOut > 0 ? row.piecesOut : null;
    _outputUnitId = row.outputUnitId;
    _wholeRejectionPctCtrl.text = row.rejectionPercent > 0
        ? _kg(row.rejectionPercent)
        : (row.inputKg > 0 && row.rejectionKg > 0
              ? _kg(row.rejectionKg / row.inputKg * 100)
              : '');
    _wholeScrapCtrl.text = _kg(row.scrapKg);
    _scrapAuto =
        row.scrapKg == 0 || (row.scrapKg - _balanceOf(row)).abs() < 0.0005;
    _wholeLossCtrl.text = _kg(row.weightLossKg);
    _wholeNotesCtrl.text = row.notes.isNotEmpty
        ? row.notes
        : widget.baseline.notes;
  }

  /// Puts the row on screen into the record, so what is saved is what is
  /// shown — not the defaults behind it. Only while editing: a read-only view
  /// writes nothing, and its host would only throw the write away.
  void _syncWholeRow() {
    if (!widget.followsSheetPlan || widget.readOnly || _isGranular) return;
    final stored = _storedWhole;
    final row = _wholeRow;
    if (widget.baseline.stageReconciliations.length == 1 &&
        stored != null &&
        _json(stored) == _json(row)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.readOnly || _isGranular) return;
      final now = _wholeRow;
      _shownJson = _json(now);
      widget.onChanged(
        _stamped(
          widget.baseline.copyWith(
            isGranular: false,
            stageReconciliations: [now],
          ),
        ),
      );
    });
  }

  /// Back to the sheet plan's figures after they were typed over.
  void _refillFromPlan() {
    final row = widget.baseline
        .copyWith(materialFromPlan: true, isGranular: false)
        .reconciliationFromPlan(
          sheetLabel: widget.sheetLabel,
          partName: widget.itemName.trim(),
          keepFrom: _storedWhole,
        );
    setState(() => _fillWhole(row));
    widget.onChanged(
      _stamped(
        widget.baseline.copyWith(
          materialFromPlan: true,
          isGranular: false,
          stageReconciliations: [row],
        ),
      ),
    );
  }

  /// Up to three places, the way a scale reads: 0.034 kg of blade dust is
  /// not "0.0".
  static String _kg(double value) {
    final text = value.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '');
    return text.endsWith('.') ? '${text}0' : text;
  }

  /// Records which pipeline the weights were measured on. Only stamps when a
  /// pipeline is actually selected, so an unattached record keeps whatever it
  /// already had rather than being blanked.
  PenPaperBaseline _stamped(PenPaperBaseline baseline) {
    if (widget.pipelineId == null || widget.pipelineId!.trim().isEmpty) {
      return baseline;
    }
    return baseline.copyWith(
      pipelineId: widget.pipelineId,
      pipelineName: widget.pipelineName,
    );
  }

  /// True when the record was captured on a different pipeline than the one the
  /// item now uses — the yields no longer describe the current route.
  bool get _pipelineDrifted {
    final recorded = widget.baseline.pipelineId;
    final current = widget.pipelineId;
    if (recorded == null || recorded.isEmpty) return false;
    if (current == null || current.isEmpty) return false;
    return recorded != current;
  }

  @override
  void dispose() {
    _wholeInputCtrl.dispose();
    _wholeOutputCtrl.dispose();
    _wholeInputQtyCtrl.dispose();
    _wholeRejectionPctCtrl.dispose();
    _wholeScrapCtrl.dispose();
    _wholeLossCtrl.dispose();
    _wholeNotesCtrl.dispose();
    super.dispose();
  }

  /// Stage-by-stage rows for the pipeline's nodes, when that is the mode and
  /// there are none yet or the nodes have changed. Only the rows are
  /// replaced: the sheet plan and everything else in the record stay.
  void _ensureStageReconciliations() {
    if (!_isGranular || widget.readOnly) return;
    final currentList = widget.baseline.stageReconciliations;
    final stages = widget.stageNodes;

    // Rebuilt when the node set changes, not only when the count does: a
    // renamed or reordered stage would otherwise keep the old titles.
    final namesDiffer =
        stages.isNotEmpty &&
        (currentList.length != stages.length ||
            !listEquals(
              currentList.map((row) => row.stageName).toList(growable: false),
              stages.map((node) => node.name).toList(growable: false),
            ));
    if (currentList.isEmpty || namesDiffer) {
      final rows = PenPaperBaseline.createDefaultForStages(
        stages,
      ).stageReconciliations;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.onChanged(
          _stamped(
            widget.baseline.copyWith(
              isGranular: true,
              stageReconciliations: rows,
            ),
          ),
        );
      });
    }
  }

  /// What scrap comes to by the balance: what went in, less what came out and
  /// the other losses being accounted for. Never below nothing — a weight
  /// half-typed would otherwise offer negative scrap.
  static double _balanceOf(PenPaperStageReconciliation row) {
    final kg =
        row.inputKg -
        row.outputKg -
        row.effectiveRejectionKg -
        row.effectiveWeightLossKg;
    return kg <= 0 ? 0 : (kg * 1000).roundToDouble() / 1000;
  }

  double get _scrapBalanceKg => _balanceOf(_wholeDraft);

  /// A weight, rejection or loss changed: scrap follows the balance while it
  /// still is the balance.
  void _weightsChanged() {
    if (_scrapAuto && _wholeRecordScrap) {
      _wholeScrapCtrl.text = _kg(_scrapBalanceKg);
    }
    setState(() {});
    _saveWholePipelineBaseline();
  }

  void _scrapTyped() {
    final typed = double.tryParse(_wholeScrapCtrl.text) ?? 0;
    setState(() => _scrapAuto = (typed - _scrapBalanceKg).abs() < 0.0005);
    _saveWholePipelineBaseline();
  }

  void _useScrapBalance() {
    setState(() {
      _scrapAuto = true;
      _wholeScrapCtrl.text = _kg(_scrapBalanceKg);
    });
    _saveWholePipelineBaseline();
  }

  /// The whole-pipeline row as typed. Typing over a count ([countsTyped]) is
  /// a statement that the plan's count was wrong, so it stops following the
  /// plan; a weight does not, because the plan never had weights to follow.
  void _saveWholePipelineBaseline({bool countsTyped = false}) {
    final row = _wholeDraft;
    _shownJson = _json(row);
    widget.onChanged(
      _stamped(
        widget.baseline.copyWith(
          isGranular: false,
          materialFromPlan: countsTyped ? false : null,
          stageReconciliations: [row],
          notes: row.notes,
        ),
      ),
    );
  }

  void _updateStageReconciliation(
    int index,
    PenPaperStageReconciliation updated,
  ) {
    final list = List<PenPaperStageReconciliation>.from(
      widget.baseline.stageReconciliations,
    );
    if (index >= 0 && index < list.length) {
      list[index] = updated;

      // Carry forward output kg to next stage input kg
      if (index + 1 < list.length) {
        final nextStage = list[index + 1];
        list[index + 1] = nextStage.copyWith(inputKg: updated.outputKg);
      }

      widget.onChanged(
        _stamped(
          widget.baseline.copyWith(
            isGranular: true,
            stageReconciliations: list,
          ),
        ),
      );
    }
  }

  /// The current whole-pipeline entry, read straight off the fields so the
  /// balance strip tracks typing rather than the last committed value.
  PenPaperStageReconciliation get _wholeDraft {
    final inputKg = double.tryParse(_wholeInputCtrl.text) ?? 0.0;
    // Rejection is entered as a share of input weight, so the stored kg is
    // derived from it rather than typed twice.
    final rejectionPercent = _wholeRecordRejection
        ? (double.tryParse(_wholeRejectionPctCtrl.text) ?? 0.0)
        : 0.0;
    final sheets = int.tryParse(_wholeInputQtyCtrl.text.trim());
    final pieces = _outputPieces;
    return (_storedWhole ?? PenPaperStageReconciliation.empty).copyWith(
      stageId: 'whole_pipeline',
      stageName: 'Entire Pipeline',
      recordScrap: _wholeRecordScrap,
      recordRejection: _wholeRecordRejection,
      recordWeightLoss: _wholeRecordWeightLoss,
      inputKg: inputKg,
      outputKg: double.tryParse(_wholeOutputCtrl.text) ?? 0.0,
      scrapKg: _wholeRecordScrap
          ? (double.tryParse(_wholeScrapCtrl.text) ?? 0.0)
          : 0.0,
      rejectionKg: inputKg * (rejectionPercent / 100.0),
      weightLossKg: _wholeRecordWeightLoss
          ? (double.tryParse(_wholeLossCtrl.text) ?? 0.0)
          : 0.0,
      inputSheets: sheets ?? 0,
      inputQty: (sheets ?? 0).toDouble(),
      outputPieces: pieces ?? 0,
      // Still written for readers from before pieces were whole.
      outputQty: (pieces ?? 0).toDouble(),
      outputUnitId: _outputUnitId,
      inputLabel: widget.sheetLabel.isEmpty ? null : widget.sheetLabel,
      outputLabel: widget.itemName.trim().isEmpty
          ? null
          : widget.itemName.trim(),
      rejectionPercent: rejectionPercent,
      notes: _wholeNotesCtrl.text.trim(),
    );
  }

  // --- build ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final stages = widget.baseline.stageReconciliations;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showChrome) ...[
          _buildHeader(),
          const SizedBox(height: 14),
        ] else ...[
          Align(alignment: Alignment.centerLeft, child: _buildModeToggle()),
          const SizedBox(height: 14),
        ],
        _buildAttachmentStrip(),
        const SizedBox(height: 12),
        if (!_isGranular)
          _buildWholePipelineForm()
        else
          _buildStageByStageForm(stages),
      ],
    );

    if (!widget.showChrome) {
      return body;
    }
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: body,
    );
  }

  /// Says what this record is attached to. A sample baseline is only meaningful
  /// against a route, so the pipeline is stated rather than implied.
  Widget _buildAttachmentStrip() {
    final attached =
        widget.pipelineId != null && widget.pipelineId!.trim().isNotEmpty;
    final recordedName = widget.baseline.pipelineName.trim();
    final drifted = _pipelineDrifted;

    final (Color tone, Color toneBg, IconData icon, String text) = !attached
        ? (
            SoftErpTheme.warningText,
            SoftErpTheme.warningBg,
            Icons.link_off_rounded,
            widget.unattachedHint ??
                'Not attached to a pipeline — pick a default pipeline so stages '
                    'and yields have a route to describe.',
          )
        : drifted
        ? (
            SoftErpTheme.warningText,
            SoftErpTheme.warningBg,
            Icons.warning_amber_rounded,
            'Recorded on ${recordedName.isEmpty ? 'another pipeline' : recordedName}, '
                'but this item now runs on ${widget.pipelineName}. Re-record to '
                'match the current route.',
          )
        : (
            SoftErpTheme.infoText,
            SoftErpTheme.infoBg,
            Icons.account_tree_outlined,
            'Attached to ${widget.pipelineName}',
          );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: toneBg,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        border: Border.all(color: tone.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: tone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: tone,
                fontSize: 13,
                height: 1.35,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(7),
          decoration: BoxDecoration(
            color: SoftErpTheme.accentSoft,
            borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
          ),
          child: const Icon(
            Icons.science_outlined,
            color: SoftErpTheme.accent,
            size: 18,
          ),
        ),
        const SizedBox(width: 10),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Sample Baseline Record',
                style: TextStyle(
                  color: SoftErpTheme.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
              SizedBox(height: 2),
              Text(
                'Weights from a trial run, in kilograms, for yield calculations.',
                style: TextStyle(
                  color: SoftErpTheme.textSecondary,
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _buildModeToggle(),
      ],
    );
  }

  Widget _buildModeToggle() {
    if (!widget.allowStageByStage) return const SizedBox.shrink();
    return IgnorePointer(
      ignoring: widget.readOnly,
      child: Opacity(
        opacity: widget.readOnly ? 0.55 : 1,
        child: PMFigmaSegmentedControl(
          variant: PMFigmaSegmentedControlVariant.soft,
          segmentWidth: 128,
          segmentHeight: 32,
          labelFontSize: 12.5,
          semanticLabel: 'Baseline detail level',
          value: _isGranular ? 'granular' : 'whole',
          segments: const [
            PMFigmaSegmentOption(key: 'whole', label: 'Whole Pipeline'),
            PMFigmaSegmentOption(key: 'granular', label: 'Stage by Stage'),
          ],
          onChanged: (key) {
            setState(() => _isGranular = key == 'granular');
            if (!_isGranular) {
              // Back to the plan's figures if they were still the plan's.
              if (widget.followsSheetPlan && widget.baseline.materialFromPlan) {
                _refillFromPlan();
              } else {
                _saveWholePipelineBaseline();
              }
              return;
            }
            // Kept in the record, so the choice survives a save and a reopen.
            widget.onChanged(
              _stamped(widget.baseline.copyWith(isGranular: true)),
            );
            _ensureStageReconciliations();
          },
        ),
      ),
    );
  }

  // --- whole pipeline ------------------------------------------------------

  Widget _buildWholePipelineForm() {
    final draft = _wholeDraft;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Said only once the counts are typed over — with the way back to
        // the plan's. Following the plan goes without saying.
        if (widget.followsSheetPlan && !_followsPlan) ...[
          _buildPlanStrip(),
          const SizedBox(height: 10),
        ],
        // Input and output side by side: the record is a comparison, and the
        // two halves only mean anything read against each other.
        LayoutBuilder(
          builder: (context, constraints) {
            // Side by side: the boxes are a number's width now, so even the
            // sheet's side panel holds both.
            final stacked = constraints.maxWidth < 380;
            final input = _MeasureColumn(
              title: 'Input Raw Material',
              accent: SoftErpTheme.infoText,
              // The title says it is the material; the name is enough.
              nameHeading: null,
              name: draft.inputName,
              nameKey: const ValueKey<String>('material-input-name'),
              weightController: _wholeInputCtrl,
              weightKey: const ValueKey<String>('material-input-kg'),
              readOnly: widget.readOnly,
              onChanged: _weightsChanged,
              perPiece: draft.inputKgPerPiece,
              perWhat: widget.stockNoun,
              qtyField: _numberWidth(
                _CellField(
                  key: const ValueKey<String>('material-input-sheets'),
                  controller: _wholeInputQtyCtrl,
                  suffix: '${widget.stockNoun}s',
                  hint: '1',
                  readOnly: widget.readOnly,
                  wholeOnly: true,
                  onChanged: () =>
                      _saveWholePipelineBaseline(countsTyped: true),
                ),
              ),
            );
            final output = _MeasureColumn(
              title: 'Output Product',
              accent: SoftErpTheme.successText,
              nameHeading: 'Part name',
              name: draft.outputName,
              nameKey: const ValueKey<String>('material-output-name'),
              weightController: _wholeOutputCtrl,
              weightKey: const ValueKey<String>('material-output-kg'),
              readOnly: widget.readOnly,
              onChanged: _weightsChanged,
              perPiece: draft.outputKgPerPiece,
              perWhat: 'piece',
              qtyField: QuantityField(
                fieldKey: const ValueKey<String>('material-output-pieces'),
                unitKey: const ValueKey<String>('material-output-unit'),
                family: widget.countFamily,
                baseValue: _outputPieces,
                unitId: _outputUnitId,
                enabled: !widget.readOnly,
                dense: true,
                boxWidth: _kNumberWidth,
                onChanged: (pieces, unitId) {
                  setState(() {
                    _outputPieces = pieces;
                    _outputUnitId = unitId;
                  });
                  _saveWholePipelineBaseline(countsTyped: true);
                },
              ),
            );
            if (stacked) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [input, const SizedBox(height: 12), output],
              );
            }
            // Each as tall as what it holds. Not IntrinsicHeight: that
            // measured the Qty's breakdown at the column's width while it was
            // laid out in the narrow box, and the card came up 19px short.
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: input),
                const SizedBox(width: 12),
                Expanded(child: output),
              ],
            );
          },
        ),
        // Everything that did not come out as good output, under both: three
        // columns, each its tick and name over its box.
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          decoration: BoxDecoration(
            color: SoftErpTheme.cardSurface,
            borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
            border: Border.all(color: SoftErpTheme.border),
          ),
          child: _buildLossRows(),
        ),
        if (_edgeTrimScrapText(draft) case final trim?) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.content_cut_rounded,
                size: 18,
                color: SoftErpTheme.textSecondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  trim,
                  key: const ValueKey<String>('material-edge-trim'),
                  style: const TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 14,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 14),
        _BalanceStrip(entry: draft),
        const SizedBox(height: 12),
        _notesField(
          controller: _wholeNotesCtrl,
          enabled: !widget.readOnly,
          onChanged: _saveWholePipelineBaseline,
        ),
      ],
    );
  }

  /// Edge trim as part of the scrap (owner, 2026-12-04): the share of the
  /// sheet the trim takes, in kilograms of what went in — no density needed,
  /// the sheet is one thickness throughout. Null with no trim, or on a strip,
  /// coil or roll, which have none.
  String? _edgeTrimScrapText(PenPaperStageReconciliation draft) {
    final baseline = widget.baseline;
    if (baseline.lastForm.isBand) return null;
    final share = baseline.edgeTrimShare;
    if (share <= 0) return null;
    final pct = (share * 100).toStringAsFixed(1);
    if (draft.inputKg <= 0) {
      return 'Edge trim takes $pct% of the sheet — part of the scrap. Type '
          'the weight in to see it in kg.';
    }
    final trimKg = draft.inputKg * share;
    final scrap = draft.effectiveScrapKg;
    final head =
        'Edge trim takes $pct% of the sheet: ≈ ${_kg(trimKg)} kg of the '
        '${_kg(draft.inputKg)} kg in, part of the scrap';
    if (scrap <= 0) return '$head.';
    return scrap >= trimKg
        ? '$head; the other ≈ ${_kg(scrap - trimKg)} kg of scrap is the rest.'
        : '$head — more than the ${_kg(scrap)} kg of scrap recorded.';
  }

  /// The counts were typed over the sheet plan's: says so, and offers the
  /// plan's back rather than leaving no way to undo it.
  Widget _buildPlanStrip() {
    return Row(
      children: [
        const Icon(
          Icons.edit_note_rounded,
          size: 16,
          color: SoftErpTheme.textSecondary,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Counts typed over the sheet plan.',
            key: const ValueKey<String>('material-plan-note'),
            style: const TextStyle(
              color: SoftErpTheme.textSecondary,
              fontSize: 13,
              height: 1.35,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (!widget.readOnly)
          TextButton.icon(
            key: const ValueKey<String>('material-refill'),
            onPressed: _refillFromPlan,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text(
              'Refill from sheet plan',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ),
      ],
    );
  }

  /// Scrap, rejection and weight loss. Each row carries its own account-for
  /// toggle rather than a separate strip of chips, so turning a loss on and
  /// entering it are the same gesture in the same place.
  Widget _buildLossRows() {
    // Three columns, each its tick and name over its box.
    Widget column(Widget row) => Expanded(child: row);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        column(
          _LossRow(
            label: 'Scrap',
            unit: 'kg',
            enabled: _wholeRecordScrap,
            controller: _wholeScrapCtrl,
            fieldKey: const ValueKey<String>('material-scrap-kg'),
            readOnly: widget.readOnly,
            // Typed over, the balance is offered beside it rather than lost.
            aside: _wholeRecordScrap && !_scrapAuto && !widget.readOnly
                ? Tooltip(
                    message: 'In − out − rejection − weight loss',
                    child: TextButton(
                      key: const ValueKey<String>('material-scrap-use-balance'),
                      onPressed: _useScrapBalance,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(0, 32),
                      ),
                      child: Text(
                        'Use ${_kg(_scrapBalanceKg)} kg',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  )
                : null,
            onToggle: () {
              setState(() => _wholeRecordScrap = !_wholeRecordScrap);
              _weightsChanged();
            },
            onChanged: _scrapTyped,
          ),
        ),
        const SizedBox(width: 8),
        column(
          _LossRow(
            label: 'Rejection',
            unit: '%',
            enabled: _wholeRecordRejection,
            controller: _wholeRejectionPctCtrl,
            fieldKey: const ValueKey<String>('material-rejection-pct'),
            readOnly: widget.readOnly,
            // Quoted as a share of input weight, so the kg it resolves to is
            // shown beside it rather than left to be worked out.
            resolved: _wholeRecordRejection
                ? '${_kg(_wholeDraft.rejectionFromPercentKg)} kg'
                : null,
            onToggle: () {
              setState(() => _wholeRecordRejection = !_wholeRecordRejection);
              _weightsChanged();
            },
            onChanged: _weightsChanged,
          ),
        ),
        const SizedBox(width: 8),
        column(
          _LossRow(
            label: 'Weight loss',
            unit: 'kg',
            enabled: _wholeRecordWeightLoss,
            controller: _wholeLossCtrl,
            fieldKey: const ValueKey<String>('material-weight-loss-kg'),
            readOnly: widget.readOnly,
            onToggle: () {
              setState(() => _wholeRecordWeightLoss = !_wholeRecordWeightLoss);
              _weightsChanged();
            },
            onChanged: _weightsChanged,
          ),
        ),
      ],
    );
  }

  // --- stage by stage ------------------------------------------------------

  Widget _buildStageByStageForm(List<PenPaperStageReconciliation> stages) {
    if (stages.isEmpty) {
      return const Text(
        'No stages to record yet.',
        style: TextStyle(color: SoftErpTheme.textSecondary, fontSize: 13),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < stages.length; index++) ...[
          if (index > 0) const SizedBox(height: 8),
          _StageRow(
            index: index,
            stage: stages[index],
            readOnly: widget.readOnly,
            onEdit: () => _openStageEditor(index),
          ),
        ],
      ],
    );
  }

  Future<void> _openStageEditor(int index) async {
    final stages = widget.baseline.stageReconciliations;
    if (index < 0 || index >= stages.length) return;
    final updated = await showErpFormDialog<PenPaperStageReconciliation>(
      context,
      maxWidth: 560,
      maxHeight: 720,
      child: _StageEditorDialog(
        index: index,
        stageCount: stages.length,
        stage: stages[index],
      ),
    );
    if (updated == null || !mounted) return;
    _updateStageReconciliation(index, updated);
  }
}

// --- shared field styling ---------------------------------------------------

Widget _fieldLabel(String text) =>
    Text(text.toUpperCase(), style: SheetStyle.label);

InputDecoration _softDecoration({
  required String label,
  String? hint,
  String? suffix,
}) {
  OutlineInputBorder border(Color color) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
    borderSide: BorderSide(color: color),
  );
  return InputDecoration(
    labelText: label,
    hintText: hint,
    suffixText: suffix,
    isDense: true,
    filled: true,
    fillColor: SoftErpTheme.cardSurfaceAlt,
    labelStyle: const TextStyle(
      color: SoftErpTheme.textSecondary,
      fontSize: 13,
      fontWeight: FontWeight.w600,
    ),
    hintStyle: const TextStyle(color: SoftErpTheme.textSecondary, fontSize: 13),
    suffixStyle: const TextStyle(
      color: SoftErpTheme.textSecondary,
      fontSize: 13,
      fontWeight: FontWeight.w700,
    ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
    border: border(SoftErpTheme.border),
    enabledBorder: border(SoftErpTheme.border),
    focusedBorder: border(SoftErpTheme.accent),
  );
}

Widget _kgField({
  required TextEditingController controller,
  required String label,
  required String hint,
  required VoidCallback onChanged,
  bool enabled = true,
  String? Function(String?)? validator,
}) {
  return TextFormField(
    controller: controller,
    enabled: enabled,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    inputFormatters: [
      FilteringTextInputFormatter.allow(RegExp(r'^[0-9]*\.?[0-9]*')),
    ],
    style: const TextStyle(
      color: SoftErpTheme.textPrimary,
      fontSize: 14,
      fontWeight: FontWeight.w600,
    ),
    decoration: _softDecoration(label: label, hint: hint, suffix: 'kg'),
    validator: validator,
    onChanged: (_) => onChanged(),
  );
}

Widget _notesField({
  required TextEditingController controller,
  required VoidCallback onChanged,
  bool enabled = true,
}) {
  return TextFormField(
    controller: controller,
    enabled: enabled,
    maxLines: 2,
    style: const TextStyle(color: SoftErpTheme.textPrimary, fontSize: 13.5),
    decoration: _softDecoration(
      label: 'Notes',
      hint: 'e.g. Sample production trial from batch #1',
    ),
    onChanged: (_) => onChanged(),
  );
}

/// Pill toggle for which loss categories this record accounts for.
class _LossToggle extends StatelessWidget {
  const _LossToggle({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? SoftErpTheme.accentSoft
                : SoftErpTheme.cardSurfaceAlt,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? SoftErpTheme.accent : SoftErpTheme.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 15,
                color: selected
                    ? SoftErpTheme.accent
                    : SoftErpTheme.textSecondary,
              ),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  color: selected
                      ? SoftErpTheme.accentDeeper
                      : SoftErpTheme.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Yield and mass balance for the entry being edited. Recording input, output
/// and losses that do not add up is the mistake this record exists to catch, so
/// the discrepancy is shown rather than left to be derived later.
class _BalanceStrip extends StatelessWidget {
  const _BalanceStrip({required this.entry});

  final PenPaperStageReconciliation entry;

  @override
  Widget build(BuildContext context) {
    final delta = entry.balanceDeltaKg;
    final balanced = delta.abs() < 0.05;
    final tone = balanced ? SoftErpTheme.successText : SoftErpTheme.warningText;
    final toneBg = balanced ? SoftErpTheme.successBg : SoftErpTheme.warningBg;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Wrap(
        spacing: 22,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _metric('Yield', '${entry.yieldPercentage.toStringAsFixed(1)}%'),
          _metric(
            'Accounted',
            '${entry.totalAccountedKg.toStringAsFixed(1)} kg',
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: toneBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: tone.withValues(alpha: 0.25)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  balanced
                      ? Icons.check_circle_rounded
                      : Icons.error_outline_rounded,
                  size: 14,
                  color: tone,
                ),
                const SizedBox(width: 6),
                Text(
                  balanced
                      ? 'Balances'
                      : '${delta > 0 ? 'Unaccounted' : 'Over-accounted'} '
                            '${delta.abs().toStringAsFixed(1)} kg',
                  style: TextStyle(
                    color: tone,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metric(String label, String value) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldLabel(label),
        const SizedBox(height: 3),
        Text(
          value,
          style: const TextStyle(
            color: SoftErpTheme.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

/// One stage summary row in stage-by-stage mode.
class _StageRow extends StatelessWidget {
  const _StageRow({
    required this.index,
    required this.stage,
    required this.readOnly,
    required this.onEdit,
  });

  final int index;
  final PenPaperStageReconciliation stage;
  final bool readOnly;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final delta = stage.balanceDeltaKg;
    final balanced = delta.abs() < 0.05;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurfaceAlt,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: SoftErpTheme.accentSoft,
              shape: BoxShape.circle,
            ),
            child: Text(
              '${index + 1}',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: SoftErpTheme.accent,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  stage.stageName,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${stage.inputKg.toStringAsFixed(1)} kg in · '
                  '${stage.outputKg.toStringAsFixed(1)} kg out · '
                  '${stage.yieldPercentage.toStringAsFixed(1)}% yield',
                  style: const TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          if (!balanced) ...[
            const SizedBox(width: 8),
            Tooltip(
              message:
                  '${delta.abs().toStringAsFixed(1)} kg '
                  '${delta > 0 ? 'unaccounted for' : 'over-accounted'}',
              child: const Icon(
                Icons.error_outline_rounded,
                size: 16,
                color: SoftErpTheme.warningText,
              ),
            ),
          ],
          if (!readOnly) ...[
            const SizedBox(width: 6),
            TextButton.icon(
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 15),
              label: const Text('Edit'),
              style: TextButton.styleFrom(
                foregroundColor: SoftErpTheme.accent,
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Stage editor, on the app's form-dialog scaffold rather than a raw
/// AlertDialog. Pops the edited entry, or null when cancelled.
class _StageEditorDialog extends StatefulWidget {
  const _StageEditorDialog({
    required this.index,
    required this.stageCount,
    required this.stage,
  });

  final int index;
  final int stageCount;
  final PenPaperStageReconciliation stage;

  @override
  State<_StageEditorDialog> createState() => _StageEditorDialogState();
}

class _StageEditorDialogState extends State<_StageEditorDialog> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _inputCtrl;
  late final TextEditingController _outputCtrl;
  late final TextEditingController _scrapCtrl;
  late final TextEditingController _rejectionCtrl;
  late final TextEditingController _lossCtrl;
  late final TextEditingController _notesCtrl;

  late bool _recordScrap;
  late bool _recordRejection;
  late bool _recordWeightLoss;

  @override
  void initState() {
    super.initState();
    final stage = widget.stage;
    _recordScrap = stage.recordScrap;
    _recordRejection = stage.recordRejection;
    _recordWeightLoss = stage.recordWeightLoss;
    _inputCtrl = TextEditingController(text: stage.inputKg.toStringAsFixed(1));
    _outputCtrl = TextEditingController(
      text: stage.outputKg.toStringAsFixed(1),
    );
    _scrapCtrl = TextEditingController(text: stage.scrapKg.toStringAsFixed(1));
    _rejectionCtrl = TextEditingController(
      text: stage.rejectionKg.toStringAsFixed(1),
    );
    _lossCtrl = TextEditingController(
      text: stage.weightLossKg.toStringAsFixed(1),
    );
    _notesCtrl = TextEditingController(text: stage.notes);
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _outputCtrl.dispose();
    _scrapCtrl.dispose();
    _rejectionCtrl.dispose();
    _lossCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  PenPaperStageReconciliation get _draft => widget.stage.copyWith(
    recordScrap: _recordScrap,
    recordRejection: _recordRejection,
    recordWeightLoss: _recordWeightLoss,
    inputKg: double.tryParse(_inputCtrl.text) ?? 0,
    outputKg: double.tryParse(_outputCtrl.text) ?? 0,
    scrapKg: _recordScrap ? (double.tryParse(_scrapCtrl.text) ?? 0) : 0,
    rejectionKg: _recordRejection
        ? (double.tryParse(_rejectionCtrl.text) ?? 0)
        : 0,
    weightLossKg: _recordWeightLoss
        ? (double.tryParse(_lossCtrl.text) ?? 0)
        : 0,
    notes: _notesCtrl.text.trim(),
  );

  void _submit() {
    if (_formKey.currentState?.validate() != true) return;
    Navigator.of(context).pop(_draft);
  }

  @override
  Widget build(BuildContext context) {
    return ErpFormScaffold(
      title: 'Stage ${widget.index + 1} · ${widget.stage.stageName}',
      subtitle: 'Record this stage\'s material quantities in kilograms.',
      body: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: _kgField(
                    controller: _inputCtrl,
                    label: 'Input material',
                    hint: '100.0',
                    onChanged: () => setState(() {}),
                    validator: (value) {
                      final parsed = double.tryParse(value ?? '');
                      if (parsed == null || parsed <= 0) {
                        return 'Enter a weight above 0';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _kgField(
                    controller: _outputCtrl,
                    label: 'Good output',
                    hint: '90.0',
                    onChanged: () => setState(() {}),
                    validator: (value) => double.tryParse(value ?? '') == null
                        ? 'Enter a weight'
                        : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            _fieldLabel('Account for'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _LossToggle(
                  label: 'Scrap',
                  selected: _recordScrap,
                  onTap: () => setState(() => _recordScrap = !_recordScrap),
                ),
                _LossToggle(
                  label: 'Rejection',
                  selected: _recordRejection,
                  onTap: () =>
                      setState(() => _recordRejection = !_recordRejection),
                ),
                _LossToggle(
                  label: 'Weight loss',
                  selected: _recordWeightLoss,
                  onTap: () =>
                      setState(() => _recordWeightLoss = !_recordWeightLoss),
                ),
              ],
            ),
            if (_recordScrap || _recordRejection || _recordWeightLoss) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                children: [
                  if (_recordScrap)
                    SizedBox(
                      width: 152,
                      child: _kgField(
                        controller: _scrapCtrl,
                        label: 'Scrap',
                        hint: '0.0',
                        onChanged: () => setState(() {}),
                      ),
                    ),
                  if (_recordRejection)
                    SizedBox(
                      width: 152,
                      child: _kgField(
                        controller: _rejectionCtrl,
                        label: 'Rejection',
                        hint: '0.0',
                        onChanged: () => setState(() {}),
                      ),
                    ),
                  if (_recordWeightLoss)
                    SizedBox(
                      width: 152,
                      child: _kgField(
                        controller: _lossCtrl,
                        label: 'Weight loss',
                        hint: '0.0',
                        onChanged: () => setState(() {}),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            _BalanceStrip(entry: _draft),
            const SizedBox(height: 14),
            _notesField(
              controller: _notesCtrl,
              onChanged: () => setState(() {}),
            ),
          ],
        ),
      ),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 12),
          AppButton(
            label: widget.index + 1 < widget.stageCount
                ? 'Save stage'
                : 'Save stage',
            onPressed: _submit,
          ),
        ],
      ),
    );
  }
}

/// One side of the measurement table: what the material is, what it weighed and
/// how many pieces that was. Weight is the lot total, so the piece count is
/// what turns it into a per-piece average.
class _MeasureColumn extends StatelessWidget {
  const _MeasureColumn({
    required this.title,
    required this.accent,
    required this.nameHeading,
    required this.name,
    required this.weightController,
    required this.qtyField,
    required this.readOnly,
    required this.onChanged,
    required this.perPiece,
    required this.perWhat,
    this.nameKey,
    this.weightKey,
  });

  final String title;
  final Color accent;

  /// What the name is ("Part name"); null when the title already says it.
  final String? nameHeading;
  final String name;
  final Key? nameKey;
  final Key? weightKey;
  final TextEditingController weightController;
  final Widget qtyField;
  final bool readOnly;
  final VoidCallback onChanged;
  final double perPiece;

  /// What the average is per: a sheet in, a piece out.
  final String perWhat;

  static const _heading = SheetStyle.eyebrow;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.07),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(SoftErpTheme.radiusSm - 1),
              ),
              border: const Border(
                bottom: BorderSide(color: SoftErpTheme.border),
              ),
            ),
            child: Text(
              title,
              style: TextStyle(
                color: accent,
                fontSize: 13,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (nameHeading != null) ...[
                  Text(nameHeading!.toUpperCase(), style: _heading),
                  const SizedBox(height: 3),
                ],
                Text(
                  name.trim().isEmpty ? '—' : name,
                  key: nameKey,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                // Weight above Qty, each a number's width — not the column's.
                const Text('WEIGHT', style: _heading),
                const SizedBox(height: 4),
                _numberWidth(
                  _CellField(
                    key: weightKey,
                    controller: weightController,
                    suffix: 'kg',
                    hint: '0.0',
                    readOnly: readOnly,
                    onChanged: onChanged,
                  ),
                ),
                const SizedBox(height: 10),
                const Text('QTY', style: _heading),
                const SizedBox(height: 4),
                // Its own width: the count's breakdown under its box takes
                // the column's.
                qtyField,
                if (perPiece > 0) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Averages ${perPiece.toStringAsFixed(3)} kg per $perWhat',
                    style: const TextStyle(
                      color: SoftErpTheme.textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A number's box is a number's width: a few digits and a unit, not a line
/// of text. Narrower where the column is.
const double _kNumberWidth = 150;

Widget _numberWidth(Widget field) => Align(
  alignment: Alignment.centerLeft,
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: _kNumberWidth),
    child: field,
  ),
);

/// A compact cell input with its unit printed inside, so the table reads as a
/// grid rather than a stack of labelled form fields.
class _CellField extends StatelessWidget {
  const _CellField({
    super.key,
    required this.controller,
    required this.suffix,
    required this.hint,
    required this.readOnly,
    required this.onChanged,
    this.wholeOnly = false,
  });

  final TextEditingController controller;
  final String suffix;
  final String hint;
  final bool readOnly;
  final VoidCallback onChanged;

  /// Whole numbers only — sheets are not cut in fractions here.
  final bool wholeOnly;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      readOnly: readOnly,
      keyboardType: TextInputType.numberWithOptions(decimal: !wholeOnly),
      inputFormatters: [
        wholeOnly
            ? FilteringTextInputFormatter.digitsOnly
            : FilteringTextInputFormatter.allow(RegExp(r'^[0-9]*\.?[0-9]*')),
      ],
      onChanged: (_) => onChanged(),
      style: const TextStyle(
        color: SoftErpTheme.textPrimary,
        fontSize: 14,
        fontWeight: FontWeight.w700,
      ),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        suffixText: suffix,
        suffixStyle: const TextStyle(
          color: SoftErpTheme.textMuted,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        filled: true,
        fillColor: readOnly
            ? SoftErpTheme.sectionSurface
            : SoftErpTheme.cardSurface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          borderSide: const BorderSide(color: SoftErpTheme.borderStrong),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          borderSide: const BorderSide(color: SoftErpTheme.borderStrong),
        ),
      ),
    );
  }
}

/// A loss line: what it is, whether it is being accounted for, and how much —
/// all on one row, in the output column where the material actually went.
class _LossRow extends StatelessWidget {
  const _LossRow({
    required this.label,
    required this.unit,
    required this.enabled,
    required this.controller,
    required this.readOnly,
    required this.onToggle,
    required this.onChanged,
    this.resolved,
    this.aside,
    this.fieldKey,
  });

  final String label;
  final String unit;
  final bool enabled;
  final TextEditingController controller;
  final bool readOnly;
  final VoidCallback onToggle;
  final VoidCallback onChanged;

  /// What a percentage works out to in kg, shown next to it.
  final String? resolved;

  /// A control in place of [resolved] — scrap's "use the balance".
  final Widget? aside;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    final note =
        aside ??
        (resolved == null
            ? null
            : Text(
                resolved!,
                style: const TextStyle(
                  color: SoftErpTheme.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Its tick and name, over its box.
        InkWell(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
          onTap: readOnly ? null : onToggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Icon(
                  enabled ? Icons.check_circle_rounded : Icons.circle_outlined,
                  size: 15,
                  color: enabled ? SoftErpTheme.accent : SoftErpTheme.textMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: enabled
                          ? SoftErpTheme.textPrimary
                          : SoftErpTheme.textMuted,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        // Not ticked: the room is kept, so the three boxes stay level.
        enabled
            ? _numberWidth(
                _CellField(
                  key: fieldKey,
                  controller: controller,
                  suffix: unit,
                  hint: '0',
                  readOnly: readOnly,
                  onChanged: onChanged,
                ),
              )
            : const SizedBox(height: 36),
        if (note != null) ...[
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: FittedBox(fit: BoxFit.scaleDown, child: note),
          ),
        ],
      ],
    );
  }
}
