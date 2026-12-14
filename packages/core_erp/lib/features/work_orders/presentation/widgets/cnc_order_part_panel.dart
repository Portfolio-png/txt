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
import '../../../../core/widgets/labelled_field.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import 'cnc_file_widgets.dart';
import 'order_pipeline_picker.dart';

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
/// where its files are kept, and the pipelines it can go through.
class CncOrderSetup {
  const CncOrderSetup({
    required this.uploadFile,
    required this.pipelines,
    this.pickFiles,
  });

  /// Where the pipelines an order can go through are read and changed.
  final ProcessRouteService pipelines;
  final OrderFileUpload uploadFile;

  /// The file dialog; the system's own when null.
  final OrderFilePicker? pickFiles;
}

/// One part of the order being written: a 3D file the customer sent, the
/// program that cuts it, how many and what to call it. Its pieces are handed
/// out to machines in Production, once the order is saved.
class CncPartDraft {
  CncPartDraft({this.cadKey = '', this.cadName = '', this.model});

  String cadKey;
  String cadName;
  CadModel? model;
  String programKey = '';
  String programName = '';
  CncProgram? program;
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

  /// The part whose file, name, pieces and program are shown.
  int selected = 0;
  bool uploadingCad = false;
  bool uploadingProgram = false;

  /// What every part of the order goes through; null until the pipelines
  /// are read, and the server then uses the default one.
  StagePipeline? pipeline;

  /// The stages of [pipeline] this order does without.
  Set<int> skipStageIds = const <int>{};

  /// Another pipeline is gone through whole. The same one, changed, keeps
  /// what was left out of it.
  void choosePipeline(StagePipeline one) {
    final ids = {for (final s in one.stages) s.stageId};
    final still = pipeline?.id == one.id
        ? skipStageIds.intersection(ids)
        : const <int>{};
    skipStageIds = still.length == ids.length ? const <int>{} : still;
    pipeline = one;
    notifyListeners();
  }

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

  /// A 3D file read and stored; null, and why said, when it cannot be taken.
  Future<({String key, CadModel model})?> _readCad(PickedOrderFile file) async {
    if (file.bytes.isEmpty) {
      showAppToast(context, '${file.name} is empty.', kind: AppToastKind.error);
      return null;
    }
    if (_draft.parts.any((p) => p.cadName == file.name)) {
      showAppToast(
        context,
        '${file.name} is already on this order.',
        kind: AppToastKind.warning,
      );
      return null;
    }
    final model = CadModel.parse(file.bytes, fileName: file.name);
    final key = await _store(file);
    return key == null ? null : (key: key, model: model);
  }

  /// Each file picked becomes a part of its own.
  Future<void> _addCad() async {
    final files = await _pick('3D files', kOrderDrawingExtensions, many: true);
    if (files.isEmpty || !mounted) return;
    final wasEmpty = _draft.parts.isEmpty;
    _draft.uploadingCad = true;
    _draft.changed();
    for (final file in files) {
      final read = await _readCad(file);
      if (!mounted) return;
      if (read == null) continue;
      final part = CncPartDraft(
        cadKey: read.key,
        cadName: file.name,
        model: read.model,
      );
      part.partName.text = _stem(file.name);
      _draft.parts.add(part);
      _draft.changed();
    }
    if (wasEmpty) _draft.selected = 0;
    _draft.uploadingCad = false;
    _draft.changed();
  }

  /// The 3D file of a part that was started from its program.
  Future<void> _attachCad(CncPartDraft part) async {
    final files = await _pick('3D file', kOrderDrawingExtensions, many: false);
    if (files.isEmpty || !mounted) return;
    _draft.uploadingCad = true;
    _draft.changed();
    final read = await _readCad(files.first);
    if (!mounted) return;
    _draft.uploadingCad = false;
    if (read != null) {
      part.cadKey = read.key;
      part.cadName = files.first.name;
      part.model = read.model;
    }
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

  /// As far apart as the order's own fields beside these.
  static const double _apart = 28;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final parts = _parts();
        final pipeline = OrderPipelinePicker(
          service: widget.setup.pipelines,
          chosen: _draft.pipeline,
          onChosen: _draft.choosePipeline,
          skipped: _draft.skipStageIds,
          onSkipped: (ids) {
            _draft.skipStageIds = ids;
            _draft.changed();
          },
        );
        if (box.maxWidth < 760) {
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                parts,
                const SizedBox(height: _apart),
                pipeline,
              ],
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: SingleChildScrollView(child: parts)),
            const SizedBox(width: 40),
            Expanded(child: SingleChildScrollView(child: pipeline)),
          ],
        );
      },
    );
  }

  /// The order's parts by name, and under them the one chosen.
  Widget _parts() {
    final part = _draft.current;
    return Column(
      key: const ValueKey<String>('cnc_order_files'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (part != null) ...[_partsBar(part), const SizedBox(height: 18)],
        KeyedSubtree(
          key: ValueKey<String>('cnc_order_details_${identityHashCode(part)}'),
          child: _details(part),
        ),
      ],
    );
  }

  Widget _partsBar(CncPartDraft current) {
    Widget add(String key, String label, String tooltip, VoidCallback onAdd) =>
        Tooltip(
          message: tooltip,
          child: TextButton.icon(
            key: ValueKey<String>(key),
            onPressed: _draft.busy ? null : onAdd,
            // Low enough to share its line with a field's name.
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.add, size: 18),
            label: Text(label, style: const TextStyle(fontSize: 14)),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Parts · ${_draft.parts.length}',
                style: LabelledField.labelStyle(context),
              ),
            ),
            add(
              'cnc_order_add_program_part',
              'Program',
              'Add a part from its CNC program',
              _addProgramOnlyPart,
            ),
            add(
              'cnc_order_add_cad',
              '3D files',
              'Add parts from their 3D files',
              _addCad,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              // Two rows of names; more are scrolled to.
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 84),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (i, part) in _draft.parts.indexed)
                        _partTab(i, part, identical(part, current)),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey<String>('cnc_order_remove_part'),
              onPressed: _removeCurrent,
              tooltip: 'Remove ${current.label}',
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 20,
                color: SoftErpTheme.textSecondary,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// A part by its name, marked while it still needs something.
  Widget _partTab(int index, CncPartDraft part, bool chosen) {
    final missing = part.missing;
    return Tooltip(
      message: missing.isEmpty
          ? part.label
          : '${part.label} needs ${missing.join(' and ')}',
      child: Material(
        color: chosen ? SoftErpTheme.accentSurface : SoftErpTheme.cardSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: chosen ? SoftErpTheme.accent : SoftErpTheme.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('cnc_order_part_tab_$index'),
          onTap: () => _show(index),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    part.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: chosen ? FontWeight.w700 : FontWeight.w500,
                      color: chosen
                          ? SoftErpTheme.accentInk
                          : SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
                if (missing.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: SoftErpTheme.warningText,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// One part's fields. Before there is a part the same fields are drawn, and
  /// its file or its program is what brings one.
  Widget _details(CncPartDraft? part) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _cadField(part),
        const SizedBox(height: _apart),
        LabelledField(
          label: 'Part Name',
          child: TextFormField(
            key: const ValueKey<String>('cnc_order_part_name'),
            controller: part?.partName,
            enabled: part != null,
            decoration: labelledFieldDecoration(hintText: 'What to call it'),
            onChanged: (_) => _draft.changed(),
          ),
        ),
        const SizedBox(height: _apart),
        LabelledField(
          label: 'Number of Pieces',
          child: TextFormField(
            key: const ValueKey<String>('cnc_order_pieces'),
            controller: part?.pieces,
            enabled: part != null,
            keyboardType: TextInputType.number,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.digitsOnly,
            ],
            decoration: labelledFieldDecoration(hintText: 'How many'),
            onChanged: (_) => _draft.changed(),
            validator: (_) => part != null && part.piecesNow == null
                ? 'A whole number, 1 or more.'
                : null,
          ),
        ),
        const SizedBox(height: _apart),
        _programField(part),
      ],
    );
  }

  Widget _cadField(CncPartDraft? part) {
    final model = part?.model;
    final has = part != null && part.cadKey.isNotEmpty;
    final pick = _draft.busy
        ? null
        : part == null
        ? _addCad
        : () => _attachCad(part);
    final view = model == null
        ? null
        : () => unawaited(Cad3dViewer.open(context, model));
    return _FileField(
      label: 'Attached CAD File',
      icon: Icons.view_in_ar_outlined,
      name: has ? part.cadName : null,
      hint: _draft.uploadingCad ? 'Storing…' : 'STEP, Parasolid, STL…',
      tip: has
          ? ''
          : 'STEP, Parasolid, STL, OBJ, 3MF, IGES or DXF.'
                '${part == null ? ' Pick several at once: each is a part.' : ''}',
      onTap: has ? view : pick,
      actions: [
        if (has)
          _FileAction(
            key: const ValueKey<String>('cnc_order_view_cad'),
            label: 'View',
            onPressed: view,
          )
        else
          _FileAction(
            key: ValueKey<String>(
              part == null ? 'cnc_order_pick_cad' : 'cnc_order_attach_cad',
            ),
            label: 'Attach',
            onPressed: pick,
          ),
      ],
    );
  }

  Widget _programField(CncPartDraft? part) {
    final program = part?.program;
    final has = part != null && part.programKey.isNotEmpty && program != null;
    final pick = _draft.busy
        ? null
        : part == null
        ? _addProgramOnlyPart
        : _pickProgram;
    return _FileField(
      key: ValueKey<String>(has ? 'cnc_order_program' : 'cnc_order_no_program'),
      label: 'CNC Program',
      icon: Icons.code,
      name: has ? part.programName : null,
      hint: _draft.uploadingProgram ? 'Storing…' : '.nc or .tap file',
      warning: has && !program.endsProperly ? CncProgramSummary.noEnd : null,
      tip: has
          ? CncProgramSummary.factsOf(program)
          : 'The code the machine follows to cut this part, from the CAM '
                'software. It can be added later.',
      onTap: has ? null : pick,
      actions: [
        _FileAction(
          key: ValueKey<String>(
            has
                ? 'cnc_order_replace_program'
                : part == null
                ? 'cnc_order_program_only'
                : 'cnc_order_pick_program',
          ),
          label: has ? 'Replace' : 'Attach',
          onPressed: pick,
        ),
        if (has)
          IconButton(
            key: const ValueKey<String>('cnc_order_remove_program'),
            onPressed: _removeProgram,
            tooltip: 'Remove the program',
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: SoftErpTheme.textSecondary,
            ),
          ),
      ],
    );
  }
}

/// A file in a field like the others: its name, and what can be done with it
/// at the end.
class _FileField extends StatelessWidget {
  const _FileField({
    super.key,
    required this.label,
    required this.icon,
    required this.name,
    required this.hint,
    required this.tip,
    required this.onTap,
    required this.actions,
    this.warning,
  });

  final String label;
  final IconData icon;

  /// Null with no file, and [hint] is said instead.
  final String? name;
  final String hint;
  final String tip;
  final VoidCallback? onTap;
  final List<Widget> actions;

  /// Something wrong in the file, said when pointed at.
  final String? warning;

  @override
  Widget build(BuildContext context) {
    final name = this.name;
    final warning = this.warning;
    return LabelledField(
      label: label,
      child: Tooltip(
        message: warning == null ? tip : '$warning $tip',
        child: InkWell(
          onTap: onTap,
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(14),
          child: InputDecorator(
            isEmpty: name == null,
            decoration: labelledFieldDecoration(
              hintText: hint,
              suffix: Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
            ),
            child: name == null
                ? const SizedBox.shrink()
                : Row(
                    children: [
                      Icon(
                        warning == null ? icon : Icons.error_outline_rounded,
                        size: 18,
                        color: warning == null
                            ? SoftErpTheme.textSecondary
                            : SoftErpTheme.warningText,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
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

class _FileAction extends StatelessWidget {
  const _FileAction({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
    child: Text(
      label,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
  );
}
