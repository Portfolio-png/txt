import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/enter_chain_scope.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'order_files.dart';
import 'order_pipeline_picker.dart';
import 'pipeline_writer.dart';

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

/// What the order form needs to take an order in from a customer's files:
/// where its files are kept, and the pipelines it can go through.
class CncOrderSetup {
  const CncOrderSetup({
    required this.uploadFile,
    required this.pipelines,
    this.machines = _none,
    this.pickFiles,
  });

  static List<OrderMachine> _none() => const <OrderMachine>[];

  /// The machines a stage can be given, as they are when it is asked.
  final List<OrderMachine> Function() machines;

  /// Where the pipelines an order can go through are read and changed.
  final ProcessRouteService pipelines;
  final OrderFileUpload uploadFile;

  /// The file dialog; the system's own when null.
  final OrderFilePicker? pickFiles;
}

/// One part of the order being written: what to call it and how many, and the
/// 3D file it was started from when there is one (owner, 2026-12-14: "it
/// doesn't matter if the CAD is attached or not"). Its pieces are handed out
/// to machines in Production, once the order is saved. The program is a file
/// of the order, not of the part (2026-12-15: "for now, let's not attach
/// program to the 3D file").
class CncPartDraft {
  CncPartDraft({this.file}) {
    if (file case final file?) partName.text = _stem(file.name);
  }

  OrderFile? file;
  final TextEditingController partName = TextEditingController();
  final TextEditingController pieces = TextEditingController();

  /// The pieces typed, when they are a whole number of 1 or more.
  int? get piecesNow {
    final text = pieces.text.trim();
    if (!RegExp(r'^\d+$').hasMatch(text)) return null;
    final n = int.tryParse(text);
    return n == null || n < 1 ? null : n;
  }

  /// Nothing has been said of it yet.
  bool get isBlank =>
      file == null &&
      partName.text.trim().isEmpty &&
      pieces.text.trim().isEmpty;

  /// It is called after its file when its name is rubbed out.
  bool get needsName => partName.text.trim().isEmpty && file == null;

  /// What the part is called on screen.
  String get label {
    final typed = partName.text.trim();
    if (typed.isNotEmpty) return typed;
    return file == null ? 'New part' : _stem(file!.name);
  }

  List<String> get missing => <String>[
    if (needsName) 'the part name',
    if (piecesNow == null) 'the number of pieces',
  ];

  WorkOrderIntakePart toIntake() => WorkOrderIntakePart(
    quantity: piecesNow ?? 0,
    partName: partName.text,
    cadFileKey: file?.key ?? '',
    cadFileName: file?.name ?? '',
  );

  void dispose() {
    partName.dispose();
    pieces.dispose();
  }
}

String _stem(String name) => name.replaceFirst(RegExp(r'\.[^.]+$'), '');

/// The files and parts of a CNC order. Held by the order form, which reads it
/// when the order is saved: each part becomes its own order line and its own
/// job.
class CncOrderDraft extends ChangeNotifier {
  /// The customer's files, as they came.
  final List<OrderFile> files = <OrderFile>[];

  /// None until a 3D file is added or the parts are asked for.
  final List<CncPartDraft> parts = <CncPartDraft>[];

  /// Files on their way to being stored.
  int storing = 0;

  /// Keeps [file]; a 3D one is a part of its own (owner: several files are
  /// "different parts"), and takes the place of a part nothing is said of.
  void addFile(OrderFile file) {
    files.add(file);
    if (file.kind == OrderFileKind.model) {
      final blank = parts.indexWhere((part) => part.isBlank);
      if (blank >= 0) {
        parts.removeAt(blank).dispose();
        parts.insert(blank, CncPartDraft(file: file));
      } else {
        parts.add(CncPartDraft(file: file));
      }
    }
    notifyListeners();
  }

  /// Gives [file] the name [typed]; answers why it could not, or null. The
  /// part started from it is called the same, unless it was named by hand.
  String? renameFile(OrderFile file, String typed) {
    final name = file.renamed(typed);
    if (_stem(name).isEmpty) return 'A file needs a name.';
    final taken = files.any(
      (f) =>
          !identical(f, file) &&
          f.sectionId == file.sectionId &&
          f.name.toLowerCase() == name.toLowerCase(),
    );
    if (taken) return '$name is in that folder already.';
    for (final part in parts) {
      if (identical(part.file, file) &&
          part.partName.text.trim() == _stem(file.name)) {
        part.partName.text = _stem(name);
      }
    }
    file.name = name;
    notifyListeners();
    return null;
  }

  /// Takes [file] off. The part started from it goes too, unless its pieces
  /// have been typed: it is then a part without a file.
  void removeFile(OrderFile file) {
    files.remove(file);
    final part = parts.where((p) => identical(p.file, file)).firstOrNull;
    if (part != null && part.pieces.text.trim().isEmpty) {
      parts.remove(part);
      part.dispose();
      startParts();
    } else if (part != null) {
      if (part.partName.text.trim().isEmpty) part.partName.text = part.label;
      part.file = null;
    }
    notifyListeners();
  }

  /// From here on there is always a part to fill in.
  void startParts() {
    if (parts.isEmpty) parts.add(CncPartDraft());
    notifyListeners();
  }

  /// Another part, written by hand; the one still blank when there is one.
  CncPartDraft addPart() {
    final blank = parts.where((part) => part.isBlank).firstOrNull;
    final part = blank ?? CncPartDraft();
    if (blank == null) parts.add(part);
    notifyListeners();
    return part;
  }

  void removePart(CncPartDraft part) {
    if (parts.length < 2 || !parts.remove(part)) return;
    part.dispose();
    notifyListeners();
  }

  /// What every part of the order goes through; null until the pipelines
  /// are read, and the server then uses the default one.
  StagePipeline? pipeline;

  /// The stages of [pipeline] this order does without.
  Set<int> skipStageIds = const <int>{};

  /// The machine and the bench given to a stage, by its id. Kept when it is
  /// left out or another pipeline is chosen, so it has them again if it comes
  /// back; [stagePlaces] is what the order is saved with.
  final Map<int, StagePlace> places = <int, StagePlace>{};

  void place(int stageId, StagePlace at) {
    at.isEmpty ? places.remove(stageId) : places[stageId] = at;
    notifyListeners();
  }

  Map<int, StagePlace> get stagePlaces => {
    for (final s in pipeline?.stages ?? const <PipelineStage>[])
      if (!skipStageIds.contains(s.stageId)) s.stageId: ?places[s.stageId],
  };

  /// The earlier order [pipeline] is the copy of, or null when it is one of
  /// the pipelines.
  OrderPipeline? likeOrder;

  /// The pipeline being made or changed in the form, or null. [pipeline]
  /// stays what it was until this one is kept.
  PipelineDraft? get writing => _writing;
  PipelineDraft? _writing;
  bool _gone = false;

  /// Starts a new pipeline, or a change to [before].
  void write(StagePipeline? before, {String name = ''}) {
    _writing?.dispose();
    _writing = PipelineDraft(before: before, name: name)..addListener(changed);
    notifyListeners();
  }

  /// Puts it away, unsaved.
  void stopWriting() {
    _writing?.dispose();
    _writing = null;
    notifyListeners();
  }

  /// Keeps the pipeline being written, if there is one, and gives it to this
  /// order. False when it was not kept: [writing] then says why.
  Future<bool> keepWritten(ProcessRouteService pipelines) async {
    final writing = _writing;
    if (writing == null) return true;
    final saved = await writing.save(pipelines);
    // Two can wait for one save; the first has put it away.
    if (_gone || !identical(writing, _writing)) return saved != null;
    if (saved == null) return false;
    stopWriting();
    choosePipeline(saved);
    return true;
  }

  /// Goes through the stages [order] does, less what it leaves out.
  void chooseOrder(OrderPipeline order) {
    likeOrder = order;
    pipeline = order.pipeline;
    skipStageIds = order.skipped;
    notifyListeners();
  }

  /// Another pipeline is gone through whole, and so is one chosen after an
  /// earlier order's. The same one, changed, keeps what was left out of it.
  void choosePipeline(StagePipeline one) {
    final ids = {for (final s in one.stages) s.stageId};
    final still = likeOrder == null && pipeline?.id == one.id
        ? skipStageIds.intersection(ids)
        : const <int>{};
    skipStageIds = still.length == ids.length ? const <int>{} : still;
    pipeline = one;
    likeOrder = null;
    notifyListeners();
  }

  bool get busy => storing > 0;

  /// What is missing before the order can be saved, in words, naming the
  /// part when there are several.
  List<String> get missing => <String>[
    if (parts.isEmpty) 'a part',
    for (final part in parts)
      for (final what in part.missing)
        parts.length == 1 ? what : '${part.label}: $what',
    ...?_writing?.missing,
  ];

  List<WorkOrderIntakePart> get intakeParts =>
      parts.map((p) => p.toIntake()).toList(growable: false);

  void changed() => notifyListeners();

  @override
  void dispose() {
    _gone = true;
    _writing?.dispose();
    for (final part in parts) {
      part.dispose();
    }
    super.dispose();
  }
}

/// The last column of the order form: the order's parts, each its name and how
/// many, and the pipeline they go through.
class CncOrderPartPanel extends StatefulWidget {
  const CncOrderPartPanel({
    super.key,
    required this.setup,
    required this.draft,
    required this.onEnd,
    this.onHoldChanged,
  });

  final CncOrderSetup setup;
  final CncOrderDraft draft;

  /// Enter was pressed past the last part's pieces.
  final VoidCallback onEnd;
  final ValueChanged<bool>? onHoldChanged;

  @override
  State<CncOrderPartPanel> createState() => CncOrderPartPanelState();
}

class CncOrderPartPanelState extends State<CncOrderPartPanel> {
  CncOrderDraft get _draft => widget.draft;
  final GlobalKey<EnterChainScopeState> _chain = GlobalKey();

  /// What earlier orders went through, to choose again.
  List<OrderPipeline> _earlier = const <OrderPipeline>[];

  @override
  void initState() {
    super.initState();
    _draft.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final jobs = context.read<WorkOrdersProvider>();
      if (!jobs.hasLoaded && !jobs.isLoading) unawaited(jobs.loadWorkOrders());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _earlier = OrderPipeline.of(context.watch<WorkOrdersProvider>().workOrders);
  }

  @override
  void dispose() {
    _draft.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The next Enter is [CncOrderPartPanel.onEnd] again.
  void hold() => _chain.currentState?.hold();

  /// The cursor where the first part still needs something.
  void focusMissing() {
    for (final (i, part) in _draft.parts.indexed) {
      if (part.missing.isEmpty) continue;
      _focus(part.needsName ? 'cnc_order_part_name_$i' : 'cnc_order_pieces_$i');
      return;
    }
  }

  void _focus(String key) {
    EditableText? field;
    void walk(Element element) {
      if (field != null) return;
      final at = element.widget.key;
      if (at is ValueKey<String> && at.value == key) {
        void inner(Element e) {
          if (field != null) return;
          if (e.widget case final EditableText found) {
            field = found;
            return;
          }
          e.visitChildren(inner);
        }

        element.visitChildren(inner);
        return;
      }
      element.visitChildren(walk);
    }

    context.visitChildElements(walk);
    field?.focusNode.requestFocus();
  }

  void _add() {
    final part = _draft.addPart();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus('cnc_order_part_name_${_draft.parts.indexOf(part)}');
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LabelledField(
            label: 'Parts · ${_draft.parts.length}',
            actions: [
              FieldNameButton(
                key: const ValueKey<String>('cnc_order_add_part'),
                label: 'Part',
                icon: CupertinoIcons.add,
                tooltip: 'Add a part without a 3D file',
                onPressed: _add,
              ),
            ],
            child: const SizedBox.shrink(),
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * 0.46),
            child: EnterChainScope(
              key: _chain,
              fieldKeys: () => [
                for (var i = 0; i < _draft.parts.length; i += 1) ...[
                  'cnc_order_part_name_$i',
                  'cnc_order_pieces_$i',
                ],
              ],
              onEnd: widget.onEnd,
              onHoldChanged: widget.onHoldChanged,
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    _titles(),
                    for (final (i, part) in _draft.parts.indexed)
                      KeyedSubtree(key: ObjectKey(part), child: _part(i, part)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 22),
          Expanded(
            child: OrderPipelinePicker(
              service: widget.setup.pipelines,
              draft: _draft,
              machines: widget.setup.machines,
              earlier: _earlier,
            ),
          ),
        ],
      ),
    );
  }

  static const double _piecesWidth = 140;

  Widget _titles() => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      children: [
        Expanded(
          child: Text('Part Name', style: LabelledField.labelStyle(context)),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: _piecesWidth,
          child: Text(
            'Number of Pieces',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: LabelledField.labelStyle(context),
          ),
        ),
        const SizedBox(width: 40),
      ],
    ),
  );

  Widget _part(int i, CncPartDraft part) {
    final file = part.file;
    final alone = _draft.parts.length < 2;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextFormField(
              key: ValueKey<String>('cnc_order_part_name_$i'),
              controller: part.partName,
              style: const TextStyle(fontSize: 16),
              decoration: labelledFieldDecoration(
                hintText: 'What to call it',
                suffix: file == null
                    ? null
                    : Tooltip(
                        message: file.name,
                        child: Icon(
                          file.kind.icon,
                          size: 20,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
              ),
              onEditingComplete: () {},
              onChanged: (_) => _draft.changed(),
              validator: (_) => part.needsName ? 'What is this part?' : null,
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: _piecesWidth,
            child: TextFormField(
              key: ValueKey<String>('cnc_order_pieces_$i'),
              controller: part.pieces,
              style: const TextStyle(fontSize: 16),
              keyboardType: TextInputType.number,
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.digitsOnly,
              ],
              decoration: labelledFieldDecoration(hintText: 'How many'),
              onEditingComplete: () {},
              onChanged: (_) => _draft.changed(),
              validator: (_) => part.piecesNow == null ? '1 or more' : null,
            ),
          ),
          SizedBox(
            width: 40,
            height: 46,
            child: ExcludeFocus(
              child: IconButton(
                key: ValueKey<String>('cnc_order_remove_part_$i'),
                onPressed: alone ? null : () => _draft.removePart(part),
                tooltip: alone
                    ? 'An order has one part at least'
                    : 'Remove ${part.label}',
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
