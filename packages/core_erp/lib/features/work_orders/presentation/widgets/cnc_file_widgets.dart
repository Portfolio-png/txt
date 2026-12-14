import 'package:flutter/material.dart';

import '../../../../core/media/cad_3d_viewer.dart';
import '../../../../core/media/cad_model.dart';
import '../../../../core/media/cnc_program.dart';
import '../../../../core/theme/soft_erp_theme.dart';

/// A part as a small picture beside the big one: its 3D file drawn small
/// (a code sign when it has none), its name and one line under it. Clicking
/// it brings the part up big.
class CncPartThumb extends StatelessWidget {
  const CncPartThumb({
    super.key,
    required this.model,
    required this.title,
    required this.note,
    required this.onTap,
    this.noteWarns = false,
    this.viewKey,
  });

  final CadModel? model;
  final String title;
  final String note;
  final bool noteWarns;
  final VoidCallback onTap;

  /// Keys the small drawing, so it is not rebuilt as another part's.
  final Key? viewKey;

  @override
  Widget build(BuildContext context) {
    final model = this.model;
    return Tooltip(
      message: 'Show $title',
      child: Material(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: SoftErpTheme.border),
            ),
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: model == null
                      ? Icon(Icons.code, color: SoftErpTheme.textSecondary)
                      : LayoutBuilder(
                          builder: (context, box) => IgnorePointer(
                            child: ClipRect(
                              child: OverflowBox(
                                alignment: Alignment.topCenter,
                                maxHeight: double.infinity,
                                child: Cad3dViewer(
                                  key: viewKey,
                                  model: model,
                                  height: (box.maxHeight - 20).clamp(
                                    40.0,
                                    400.0,
                                  ),
                                  showHeader: false,
                                  showFooter: false,
                                  allowFullScreen: false,
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 4),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                Text(
                  note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: noteWarns
                        ? SoftErpTheme.warningText
                        : SoftErpTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A CNC program as a card: its file name, the buttons beside it, and what
/// it says about itself — lines, units, tools, top speed and feed, and
/// whether it ends properly. Read as written; never simulated.
class CncProgramSummary extends StatelessWidget {
  const CncProgramSummary({
    super.key,
    required this.fileName,
    required this.program,
    this.actions = const <Widget>[],
  });

  final String fileName;
  final CncProgram program;
  final List<Widget> actions;

  static TextStyle get _soft =>
      TextStyle(fontSize: 14, height: 1.35, color: SoftErpTheme.textSecondary);

  static const String noEnd = 'No end instruction (M30) found.';

  /// What a program says about itself, in one line.
  static String factsOf(CncProgram program) {
    final unit = program.units.symbol;
    return <String>[
      '${program.blockCount} lines',
      switch (program.units) {
        CncUnits.millimetres => 'millimetres',
        CncUnits.inches => 'inches',
        CncUnits.unstated => 'units not stated',
      },
      if (program.tools.isNotEmpty)
        'tools ${program.tools.map((t) => 'T$t').join(', ')}',
      if (program.maxSpindleRpm != null)
        'up to ${CncProgram.number(program.maxSpindleRpm!)} rpm',
      if (program.maxFeed != null && unit.isNotEmpty)
        'feed up to ${CncProgram.number(program.maxFeed!)} $unit/min',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.code, size: 20, color: SoftErpTheme.textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    fileName,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
                ...actions,
              ],
            ),
            if (program.programName.isNotEmpty)
              Text(program.programName, style: _soft),
            const SizedBox(height: 2),
            Text(factsOf(program), style: _soft),
            if (!program.endsProperly) ...[
              const SizedBox(height: 4),
              Text(
                noEnd,
                style: TextStyle(fontSize: 14, color: SoftErpTheme.warningText),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The program's own lines, numbered, as the machine will read them.
class CncProgramListing extends StatelessWidget {
  const CncProgramListing({super.key, required this.program});

  final CncProgram program;

  @override
  Widget build(BuildContext context) {
    final digits = '${program.lines.length}'.length;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Scrollbar(
        child: ListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: program.lines.length,
          itemExtent: 22,
          itemBuilder: (context, i) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                SizedBox(
                  width: 10.0 * digits + 8,
                  child: Text(
                    '${i + 1}',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 13,
                      fontFamily: 'monospace',
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    program.lines[i],
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 14,
                      fontFamily: 'monospace',
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
