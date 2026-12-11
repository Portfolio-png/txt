import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';

import '../../../../core/media/cad_3d_viewer.dart';
import '../../../../core/media/cad_model.dart';
import '../../../../core/media/cnc_program.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../domain/work_order_models.dart';

/// A file a person picked for an order.
class PickedOrderFile {
  const PickedOrderFile({required this.name, required this.bytes});
  final String name;
  final Uint8List bytes;
}

/// Stores a picked file and gives back the key it is kept under.
typedef OrderFileUpload =
    Future<String> Function({
      required Uint8List bytes,
      required String fileName,
      required String contentType,
    });

/// Reads a stored file back; null when it cannot be had.
typedef OrderFileFetch = Future<Uint8List?> Function(String key);

/// Asks the person for files with one of [extensions]; several when
/// [many] is true. Empty when none was picked.
typedef OrderFilePicker =
    Future<List<PickedOrderFile>> Function(
      String label,
      List<String> extensions, {
      bool many,
    });

/// The 3D formats Linesight reads.
const List<String> kOrderDrawingExtensions = <String>[
  'step',
  'stp',
  'x_t',
  'x_b',
  'xmt_txt',
  'xmt_bin',
  'stl',
  'obj',
  '3mf',
  'dxf',
  'iges',
  'igs',
];

/// What the order form needs to take an order in from a customer's files:
/// the machines it can go to, and where its files are kept.
class CncOrderSetup {
  const CncOrderSetup({
    required this.machines,
    required this.uploadFile,
    this.pickFiles,
  });

  final List<OrderMachine> machines;
  final OrderFileUpload uploadFile;

  /// The file dialog; the system's own when null.
  final OrderFilePicker? pickFiles;
}

/// One part of the order being written: a 3D file the customer sent, the
/// program that cuts it, how many, what to call it and which machine.
class CncPartDraft {
  CncPartDraft({this.cadKey = '', this.cadName = '', this.model});

  final String cadKey;
  final String cadName;
  final CadModel? model;
  String programKey = '';
  String programName = '';
  CncProgram? program;
  int? machineId;
  final TextEditingController partName = TextEditingController();
  final TextEditingController pieces = TextEditingController();

  /// The pieces typed, when they are a whole number of 1 or more.
  int? get piecesNow {
    final text = pieces.text.trim();
    if (!RegExp(r'^\d+$').hasMatch(text)) return null;
    final n = int.tryParse(text);
    return n == null || n < 1 ? null : n;
  }

  /// What the part is called on screen.
  String get label {
    final typed = partName.text.trim();
    if (typed.isNotEmpty) return typed;
    if (cadName.isNotEmpty) return _stem(cadName);
    if (programName.isNotEmpty) return _stem(programName);
    return 'New part';
  }

  List<String> get missing => <String>[
    if (piecesNow == null) 'the number of pieces',
  ];

  WorkOrderIntakePart toIntake() => WorkOrderIntakePart(
    quantity: piecesNow ?? 0,
    partName: partName.text,
    cadFileKey: cadKey,
    cadFileName: cadName,
    programFileKey: programKey,
    programFileName: programName,
    machineId: machineId,
  );

  void dispose() {
    partName.dispose();
    pieces.dispose();
  }
}

String _stem(String name) => name.replaceFirst(RegExp(r'\.[^.]+$'), '');

/// The parts of a CNC order. Held by the order form, which reads it when the
/// order is saved: each part becomes its own order line and its own job.
class CncOrderDraft extends ChangeNotifier {
  final List<CncPartDraft> parts = <CncPartDraft>[];

  /// The part shown big and edited on the right.
  int selected = 0;
  bool uploadingCad = false;
  bool uploadingProgram = false;

  CncPartDraft? get current =>
      parts.isEmpty ? null : parts[selected.clamp(0, parts.length - 1)];

  bool get busy => uploadingCad || uploadingProgram;

  /// What is missing before the order can be saved, in words, naming the
  /// part when there are several.
  List<String> get missing {
    if (parts.isEmpty) {
      return const <String>['the customer\'s 3D files or a CNC program'];
    }
    return <String>[
      for (final part in parts)
        for (final what in part.missing)
          parts.length == 1 ? what : '${part.label}: $what',
    ];
  }

  List<WorkOrderIntakePart> get intakeParts =>
      parts.map((p) => p.toIntake()).toList(growable: false);

  void changed() => notifyListeners();

  @override
  void dispose() {
    for (final part in parts) {
      part.dispose();
    }
    super.dispose();
  }
}

/// The right half of the order form in a workspace whose orders start from
/// a customer's files (owner, 2026-12-12): "attach the coding file, then the
/// CAD files … one big image, and beside that 4 miniature images to swap
/// with that big image, and rest order and machine remains". Each 3D file is
/// its own part with its own program (owner: several files are "different
/// parts").
class CncOrderPartPanel extends StatefulWidget {
  const CncOrderPartPanel({
    super.key,
    required this.setup,
    required this.draft,
  });

  final CncOrderSetup setup;
  final CncOrderDraft draft;

  @override
  State<CncOrderPartPanel> createState() => _CncOrderPartPanelState();
}

class _CncOrderPartPanelState extends State<CncOrderPartPanel> {
  CncOrderDraft get _draft => widget.draft;

  static TextStyle get _soft =>
      TextStyle(fontSize: 14, height: 1.35, color: SoftErpTheme.textSecondary);
  static TextStyle get _label => TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
    color: SoftErpTheme.textSecondary,
  );

  @override
  void initState() {
    super.initState();
    _draft.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant CncOrderPartPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.draft != widget.draft) {
      oldWidget.draft.removeListener(_changed);
      widget.draft.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _draft.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  // --- files --------------------------------------------------------------

  Future<List<PickedOrderFile>> _pick(
    String label,
    List<String> extensions, {
    required bool many,
  }) async {
    final custom = widget.setup.pickFiles;
    if (custom != null) return custom(label, extensions, many: many);
    final groups = <XTypeGroup>[
      XTypeGroup(label: label, extensions: extensions),
    ];
    final picked = many
        ? await openFiles(acceptedTypeGroups: groups)
        : <XFile>[?await openFile(acceptedTypeGroups: groups)];
    return <PickedOrderFile>[
      for (final f in picked)
        PickedOrderFile(name: f.name, bytes: await f.readAsBytes()),
    ];
  }

  Future<String?> _store(PickedOrderFile file) async {
    try {
      return await widget.setup.uploadFile(
        bytes: file.bytes,
        fileName: file.name,
        contentType: lookupMimeType(file.name) ?? 'application/octet-stream',
      );
    } catch (_) {
      if (mounted) {
        showAppToast(
          context,
          '${file.name} was not stored: the server could not be reached. '
          'Try again.',
          kind: AppToastKind.error,
        );
      }
      return null;
    }
  }

  /// Each file picked becomes a part of its own.
  Future<void> _addCad() async {
    final files = await _pick('3D files', kOrderDrawingExtensions, many: true);
    if (files.isEmpty || !mounted) return;
    final wasEmpty = _draft.parts.isEmpty;
    _draft.uploadingCad = true;
    _draft.changed();
    for (final file in files) {
      if (file.bytes.isEmpty) {
        showAppToast(
          context,
          '${file.name} is empty.',
          kind: AppToastKind.error,
        );
        continue;
      }
      if (_draft.parts.any((p) => p.cadName == file.name)) {
        showAppToast(
          context,
          '${file.name} is already on this order.',
          kind: AppToastKind.warning,
        );
        continue;
      }
      final model = CadModel.parse(file.bytes, fileName: file.name);
      final key = await _store(file);
      if (!mounted) return;
      if (key == null) continue;
      final part = CncPartDraft(cadKey: key, cadName: file.name, model: model);
      part.partName.text = _stem(file.name);
      _draft.parts.add(part);
      _draft.changed();
    }
    if (wasEmpty) _draft.selected = 0;
    _draft.uploadingCad = false;
    _draft.changed();
  }

  /// A part with no 3D file: the customer sent only the program.
  Future<void> _addProgramOnlyPart() async {
    final part = CncPartDraft();
    _draft.parts.add(part);
    _draft.selected = _draft.parts.length - 1;
    _draft.changed();
    await _pickProgram();
    if (!mounted) return;
    if (part.programKey.isEmpty) {
      _draft.parts.remove(part);
      part.dispose();
      _draft.selected = 0;
      _draft.changed();
    }
  }

  void _show(int index) {
    if (index < 0 || index >= _draft.parts.length) return;
    _draft.selected = index;
    _draft.changed();
  }

  void _removeCurrent() {
    final part = _draft.current;
    if (part == null) return;
    _draft.parts.remove(part);
    part.dispose();
    final last = _draft.parts.length - 1;
    _draft.selected = last < 0 ? 0 : _draft.selected.clamp(0, last);
    _draft.changed();
  }

  /// Attaches the program to the part shown.
  Future<void> _pickProgram() async {
    final part = _draft.current;
    if (part == null) return;
    final files = await _pick(
      'CNC program',
      CncProgram.extensions,
      many: false,
    );
    if (files.isEmpty || !mounted) return;
    final file = files.first;
    final program = CncProgram.parse(file.bytes, fileName: file.name);
    if (!program.isText || program.blockCount == 0) {
      showAppToast(
        context,
        '${file.name} is not a CNC program: it has no instructions a machine '
        'could follow.',
        kind: AppToastKind.error,
      );
      return;
    }
    _draft.uploadingProgram = true;
    _draft.changed();
    final key = await _store(file);
    if (!mounted) return;
    _draft.uploadingProgram = false;
    if (key != null) {
      part.programKey = key;
      part.programName = file.name;
      part.program = program;
      if (part.partName.text.trim().isEmpty) {
        part.partName.text = _stem(file.name);
      }
    }
    _draft.changed();
  }

  void _removeProgram() {
    final part = _draft.current;
    if (part == null) return;
    part.programKey = '';
    part.programName = '';
    part.program = null;
    _draft.changed();
  }

  // --- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 760;
        final files = _filesArea();
        final details = _details();
        if (!wide) {
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: 420, child: files),
                const SizedBox(height: 18),
                details,
              ],
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 3, child: files),
            const SizedBox(width: 24),
            Expanded(flex: 2, child: SingleChildScrollView(child: details)),
          ],
        );
      },
    );
  }

  /// The part shown big, and beside it the order's other parts.
  Widget _filesArea() {
    final count = _draft.parts.length;
    return Column(
      key: const ValueKey<String>('cnc_order_files'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                count == 0 ? 'PARTS' : 'PARTS · $count',
                style: _label,
              ),
            ),
            if (count > 0) ...[
              Flexible(
                child: TextButton.icon(
                  key: const ValueKey<String>('cnc_order_add_program_part'),
                  onPressed: _draft.busy ? null : _addProgramOnlyPart,
                  icon: const Icon(Icons.code, size: 18),
                  label: const Text(
                    'From a program',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14),
                  ),
                ),
              ),
              Flexible(
                child: TextButton.icon(
                  key: const ValueKey<String>('cnc_order_add_cad'),
                  onPressed: _draft.busy ? null : _addCad,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text(
                    'Add 3D files',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Expanded(child: count == 0 ? _noParts() : _gallery()),
      ],
    );
  }

  Widget _noParts() {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.view_in_ar_outlined,
                size: 40,
                color: SoftErpTheme.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                'The files the customer sent: STEP, Parasolid, STL, OBJ, 3MF, '
                'IGES or DXF. Each file is a part of this order, with its own '
                'program, pieces and machine. Pick several at once.',
                textAlign: TextAlign.center,
                style: _soft,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                key: const ValueKey<String>('cnc_order_pick_cad'),
                onPressed: _draft.uploadingCad ? null : _addCad,
                icon: const Icon(Icons.upload_file_outlined, size: 20),
                label: Text(
                  _draft.uploadingCad ? 'Storing…' : 'Choose the 3D files',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15),
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                key: const ValueKey<String>('cnc_order_program_only'),
                onPressed: _draft.busy ? null : _addProgramOnlyPart,
                child: const Text(
                  'No 3D file? Start from the CNC program',
                  style: TextStyle(fontSize: 14),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _gallery() {
    final part = _draft.current!;
    final others = <int>[
      for (var i = 0; i < _draft.parts.length; i += 1)
        if (i != _draft.selected) i,
    ];
    final model = part.model;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              // The viewer's height is its drawing's alone; its header and
              // footer sit around it.
              final drawing = (box.maxHeight - 200).clamp(160.0, 4000.0);
              return SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (model != null)
                      Cad3dViewer(
                        key: ValueKey<String>('cnc_order_main_${part.cadKey}'),
                        model: model,
                        height: drawing,
                      )
                    else
                      SizedBox(
                        key: const ValueKey<String>('cnc_order_main_none'),
                        height: drawing + 110,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: SoftErpTheme.cardSurface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: SoftErpTheme.border),
                          ),
                          child: Center(
                            child: Text(
                              'No 3D file for this part: it is cut from its '
                              'program alone.',
                              textAlign: TextAlign.center,
                              style: _soft,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            others.isEmpty
                                ? part.label
                                : '${part.label} · click a small one to '
                                      'work on it',
                            overflow: TextOverflow.ellipsis,
                            style: _soft,
                          ),
                        ),
                        TextButton(
                          key: const ValueKey<String>('cnc_order_remove_part'),
                          onPressed: _removeCurrent,
                          child: const Text(
                            'Remove part',
                            style: TextStyle(fontSize: 14),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        if (others.isNotEmpty) ...[
          const SizedBox(width: 12),
          SizedBox(
            width: 140,
            child: LayoutBuilder(
              builder: (context, box) {
                // Four fit beside the big one; more scroll.
                final tile = ((box.maxHeight - 3 * 10) / 4).clamp(110.0, 190.0);
                return ListView.separated(
                  key: const ValueKey<String>('cnc_order_thumbs'),
                  itemCount: others.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, i) =>
                      SizedBox(height: tile, child: _thumb(others[i])),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _thumb(int index) {
    final part = _draft.parts[index];
    final model = part.model;
    final pieces = part.piecesNow;
    return Tooltip(
      message: 'Work on ${part.label}',
      child: Material(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('cnc_order_thumb_$index'),
          onTap: () => _show(index),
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
                                  key: ValueKey<String>(
                                    'cnc_order_thumb_view_${part.cadKey}',
                                  ),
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
                  part.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                Text(
                  [
                    pieces == null ? 'pieces?' : '$pieces pcs',
                    part.programKey.isEmpty ? 'no program' : 'program ✓',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: pieces == null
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

  /// The part shown: its program, pieces, name and machine.
  Widget _details() {
    final part = _draft.current;
    if (part == null) {
      return Padding(
        padding: const EdgeInsets.only(top: 28),
        child: Text(
          'Each part\'s program, pieces and machine are set here once its '
          '3D file is added.',
          style: _soft,
        ),
      );
    }
    final many = _draft.parts.length > 1;
    return Column(
      key: ValueKey<String>('cnc_order_details_${identityHashCode(part)}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          many
              ? 'PART ${_draft.selected + 1} OF ${_draft.parts.length}'
              : 'THE PART',
          style: _label,
        ),
        const SizedBox(height: 8),
        TextFormField(
          key: const ValueKey<String>('cnc_order_part_name'),
          controller: part.partName,
          style: const TextStyle(fontSize: 15),
          decoration: const InputDecoration(
            labelText: 'What to call it',
            border: OutlineInputBorder(),
          ),
          onChanged: (_) => _draft.changed(),
        ),
        const SizedBox(height: 14),
        TextFormField(
          key: const ValueKey<String>('cnc_order_pieces'),
          controller: part.pieces,
          keyboardType: TextInputType.number,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
          ],
          style: const TextStyle(fontSize: 15),
          decoration: const InputDecoration(
            labelText: 'Number of pieces',
            border: OutlineInputBorder(),
          ),
          onChanged: (_) => _draft.changed(),
          validator: (_) => part.piecesNow == null
              ? 'A whole number of pieces, 1 or more.'
              : null,
        ),
        const SizedBox(height: 6),
        Text(
          'No item is made in a master for it: the order keeps its own files '
          'and its own record.',
          style: _soft,
        ),
        const SizedBox(height: 22),
        Text('CNC PROGRAM FOR THIS PART', style: _label),
        const SizedBox(height: 8),
        _programCard(part),
        const SizedBox(height: 22),
        Text('MACHINE', style: _label),
        const SizedBox(height: 8),
        _machinePicker(part),
      ],
    );
  }

  Widget _programCard(CncPartDraft part) {
    final program = part.program;
    if (part.programKey.isEmpty || program == null) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: SoftErpTheme.border),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'The code the machine follows to cut this part (G-code): a '
                'text file from the CAM software, usually ending .nc or .tap. '
                'It can be added later.',
                style: _soft,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey<String>('cnc_order_pick_program'),
                onPressed: _draft.uploadingProgram ? null : _pickProgram,
                icon: const Icon(Icons.code, size: 20),
                label: Text(
                  _draft.uploadingProgram ? 'Storing…' : 'Attach the program',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final unit = program.units.symbol;
    final facts = <String>[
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
    ];
    return DecoratedBox(
      key: const ValueKey<String>('cnc_order_program'),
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
                    part.programName,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey<String>('cnc_order_replace_program'),
                  onPressed: _draft.uploadingProgram ? null : _pickProgram,
                  child: const Text('Replace', style: TextStyle(fontSize: 14)),
                ),
                TextButton(
                  key: const ValueKey<String>('cnc_order_remove_program'),
                  onPressed: _removeProgram,
                  child: const Text('Remove', style: TextStyle(fontSize: 14)),
                ),
              ],
            ),
            if (program.programName.isNotEmpty)
              Text(program.programName, style: _soft),
            const SizedBox(height: 2),
            Text(facts.join(' · '), style: _soft),
            if (!program.endsProperly) ...[
              const SizedBox(height: 4),
              Text(
                'No end instruction (M30) found.',
                style: TextStyle(fontSize: 14, color: SoftErpTheme.warningText),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _machinePicker(CncPartDraft part) {
    final machines = widget.setup.machines;
    if (machines.isEmpty) {
      return Text(
        'No machines yet. Add them in Masters → Machines; the part can go to '
        'one later.',
        style: _soft,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _machineTile(part, null, 'No machine yet', 'Choose one later', true),
        for (final m in machines)
          _machineTile(
            part,
            m.id,
            m.name,
            [
              if (m.kind.isNotEmpty) m.kind,
              if (!m.takesWork) m.statusLabel,
            ].join(' · '),
            m.takesWork,
          ),
      ],
    );
  }

  Widget _machineTile(
    CncPartDraft part,
    int? id,
    String name,
    String note,
    bool enabled,
  ) {
    final chosen = part.machineId == id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: chosen
            ? SoftErpTheme.accent.withValues(alpha: 0.10)
            : SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: ValueKey<String>('cnc_order_machine_${id ?? 'none'}'),
          borderRadius: BorderRadius.circular(10),
          onTap: enabled
              ? () {
                  part.machineId = id;
                  _draft.changed();
                }
              : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: chosen ? SoftErpTheme.accent : SoftErpTheme.border,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  chosen ? Icons.radio_button_checked : Icons.radio_button_off,
                  size: 20,
                  color: enabled
                      ? (chosen
                            ? SoftErpTheme.accent
                            : SoftErpTheme.textSecondary)
                      : SoftErpTheme.border,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: enabled
                              ? SoftErpTheme.textPrimary
                              : SoftErpTheme.textSecondary,
                        ),
                      ),
                      if (note.isNotEmpty)
                        Text(
                          note,
                          style: TextStyle(
                            fontSize: 13,
                            color: enabled
                                ? SoftErpTheme.textSecondary
                                : SoftErpTheme.warningText,
                          ),
                        ),
                    ],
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
