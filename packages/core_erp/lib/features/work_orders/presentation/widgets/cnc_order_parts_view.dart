import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:mime/mime.dart';
import 'package:provider/provider.dart';

import '../../../../core/media/cad_3d_viewer.dart';
import '../../../../core/media/cad_model.dart';
import '../../../../core/media/cnc_program.dart';
import '../../../../core/navigation/app_navigation.dart';
import '../../../../core/services/config_service.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../items/presentation/providers/items_provider.dart';
import '../../../quotes/presentation/providers/quotes_provider.dart';
import '../../../units/domain/mass.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_file_widgets.dart';
import 'cnc_job_dialogs.dart';
import 'cnc_order_part_panel.dart';
import 'job_journal.dart';
import 'job_pipeline.dart';
import 'node_report_panel.dart';
import 'order_side_panel.dart';
import 'order_files.dart';

/// An order's parts as the order details show them (owner, 2026-12-12:
/// "make opening an existing order show its files and programs"): each part's
/// 3D file big, the others beside it, and the part's program, pieces and
/// machine. A program can be attached or replaced here until the part is
/// dispatched.
class CncOrderPartsView extends StatefulWidget {
  const CncOrderPartsView({
    super.key,
    required this.orderItemIds,
    this.fetchFile,
    this.uploadFile,
    this.pickFiles,
  });

  /// The order's lines; a part is the job made for one of them.
  final Set<int> orderItemIds;

  /// Where files are read from and stored; the quotes store when null.
  final OrderFileFetch? fetchFile;
  final OrderFileUpload? uploadFile;

  /// The file dialog; the system's own when null.
  final OrderFilePicker? pickFiles;

  /// The parts of the order whose lines are [orderItemIds], first made
  /// first. Empty where this app keeps no jobs (the challans-only app).
  static List<WorkOrderRecord> partsOf(
    BuildContext context,
    Set<int> orderItemIds, {
    bool listen = false,
  }) {
    final WorkOrdersProvider provider;
    try {
      provider = Provider.of<WorkOrdersProvider>(context, listen: listen);
    } on ProviderNotFoundException {
      return const <WorkOrderRecord>[];
    }
    return _partsIn(provider.workOrders, orderItemIds);
  }

  static List<WorkOrderRecord> _partsIn(
    List<WorkOrderRecord> all,
    Set<int> orderItemIds,
  ) {
    final parts = all
        .where((w) => orderItemIds.contains(w.orderItemId))
        .toList();
    parts.sort((a, b) => a.id.compareTo(b.id));
    return parts;
  }

  /// Goes to Production on the order [orderNo] alone, where its parts are
  /// handed out to machines; closes the order's window if it was opened from
  /// there.
  static void openInProduction(BuildContext context, String orderNo) {
    final navigation = context.read<AppNavigation>();
    context.read<WorkOrdersProvider>().openOnOrder(orderNo);
    if (ModalRoute.of(context) is PopupRoute) Navigator.of(context).pop();
    navigation.select('work_orders');
  }

  /// Loads the jobs once if none are held yet, so an order opened before
  /// the job list was fetched still finds its parts.
  static void loadIfEmpty(BuildContext context) {
    final WorkOrdersProvider provider;
    try {
      provider = Provider.of<WorkOrdersProvider>(context, listen: false);
    } on ProviderNotFoundException {
      return;
    }
    if (provider.workOrders.isEmpty && !provider.isLoading) {
      unawaited(provider.loadWorkOrders());
    }
  }

  @override
  State<CncOrderPartsView> createState() => _CncOrderPartsViewState();
}

class _CncOrderPartsViewState extends State<CncOrderPartsView> {
  int? _selectedId;
  bool _showCode = false;
  bool _attaching = false;

  /// What each stored file read as; null while it has not been read.
  final Map<String, CadModel> _models = <String, CadModel>{};
  final Map<String, CncProgram> _programs = <String, CncProgram>{};
  final Set<String> _loading = <String>{};
  final Set<String> _failed = <String>{};

  /// Items saved from here, by id: what they were named, until the master
  /// has been read again.
  final Map<int, String> _savedHere = <int, String>{};

  static TextStyle get _soft =>
      TextStyle(fontSize: 14, height: 1.35, color: SoftErpTheme.textSecondary);
  static TextStyle get _label => TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
    color: SoftErpTheme.textSecondary,
  );

  /// The window this view sits in, which can open a panel beside itself.
  OrderSidePanelController? _host;
  Object? _reportId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _host = OrderSidePanelHost.of(context);
  }

  @override
  void dispose() {
    // A report open for a part of this view goes with it (another tab).
    final host = _host;
    final id = _reportId;
    if (host != null && id != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => host.close(id));
    }
    super.dispose();
  }

  static String _reportKey(int partId, String nodeKey) =>
      'report-$partId-$nodeKey';

  /// Opens the report on a stage of [part] beside the order's window
  /// (owner, 2026-12-23): the same report the manager sends from the phone.
  void _report(WorkOrderRecord part, JournalNodeAt at) {
    final host = _host;
    if (host == null) return;
    final id = _reportKey(part.id, at.nodeKey);
    final upload =
        widget.uploadFile ?? context.read<QuotesProvider>().uploadCadFile;
    final own = widget.fetchFile;
    final quotes = own == null ? context.read<QuotesProvider>() : null;
    Future<Uint8List?> fetch(String key) => own != null
        ? own(key)
        : quotes!.fetchCadBytes(objectKey: key);
    setState(() {
      _selectedId = part.id;
      _showCode = false;
      _reportId = id;
    });
    host.open(
      id,
      (_) => NodeReportPanel(
        jobId: part.id,
        nodeKey: at.nodeKey,
        stageName: at.stageName,
        option: at.option,
        idle: at.idle,
        subtitle: [
          part.orderNo,
          part.itemName,
          part.clientName,
        ].where((one) => one.isNotEmpty).join(' · '),
        onClose: () => host.close(id),
        upload: upload,
        pickFiles: widget.pickFiles,
        fetch: fetch,
      ),
    );
  }

  Future<Uint8List?> _fetch(String key) {
    final own = widget.fetchFile;
    if (own != null) return own(key);
    return context.read<QuotesProvider>().fetchCadBytes(objectKey: key);
  }

  /// Reads a stored file once; a failure can be tried again.
  void _ensure(String key, {required String name, required bool program}) {
    if (key.isEmpty ||
        _loading.contains(key) ||
        _failed.contains(key) ||
        _models.containsKey(key) ||
        _programs.containsKey(key)) {
      return;
    }
    _loading.add(key);
    unawaited(() async {
      Uint8List? bytes;
      try {
        bytes = await _fetch(key);
      } catch (_) {
        bytes = null;
      }
      if (!mounted) return;
      setState(() {
        _loading.remove(key);
        if (bytes == null || bytes.isEmpty) {
          _failed.add(key);
        } else if (program) {
          _programs[key] = CncProgram.parse(bytes, fileName: name);
        } else {
          _models[key] = CadModel.parse(bytes, fileName: name);
        }
      });
    }());
  }

  void _retry(String key, {required String name, required bool program}) {
    setState(() => _failed.remove(key));
    _ensure(key, name: name, program: program);
  }

  // --- the 3D file, given later -------------------------------------------

  /// A part that came without a 3D file is given one (owner, 2026-12-15: "if
  /// the 3D files come after or another way, another time").
  Future<void> _uploadModel(WorkOrderRecord part) async {
    final extensions = OrderFileKind.modelExtensions;
    final List<PickedOrderFile> files;
    final custom = widget.pickFiles;
    if (custom != null) {
      files = await custom('3D file', extensions, many: false);
    } else {
      final f = await openFile(
        acceptedTypeGroups: <XTypeGroup>[
          XTypeGroup(label: '3D file', extensions: extensions),
        ],
      );
      files = f == null
          ? const <PickedOrderFile>[]
          : <PickedOrderFile>[
              PickedOrderFile(name: f.name, bytes: await f.readAsBytes()),
            ];
    }
    if (files.isEmpty || !mounted) return;
    final file = files.first;
    setState(() => _attaching = true);
    final jobs = context.read<WorkOrdersProvider>();
    String? key;
    try {
      final upload =
          widget.uploadFile ?? context.read<QuotesProvider>().uploadCadFile;
      key = await upload(
        bytes: file.bytes,
        fileName: file.name,
        contentType: lookupMimeType(file.name) ?? 'application/octet-stream',
      );
    } catch (_) {
      key = null;
    }
    if (!mounted) return;
    if (key == null) {
      setState(() => _attaching = false);
      showAppToast(
        context,
        '${file.name} was not stored: the server could not be reached. '
        'Try again.',
        kind: AppToastKind.error,
      );
      return;
    }
    final saved = await jobs.updateDetails(
      part.id,
      cadFileKey: key,
      cadFileName: file.name,
    );
    if (!mounted) return;
    setState(() {
      _attaching = false;
      if (saved != null) {
        _models[key!] = CadModel.parse(file.bytes, fileName: file.name);
      }
    });
    showAppToast(
      context,
      saved == null
          ? 'The 3D file was not given: ${jobs.errorMessage}'
          : '${file.name} is the 3D file of ${part.itemName}.',
      kind: saved == null ? AppToastKind.error : AppToastKind.success,
    );
  }

  // --- the program, attached later ----------------------------------------

  Future<void> _attachProgram(WorkOrderRecord part) async {
    final List<PickedOrderFile> files;
    final custom = widget.pickFiles;
    if (custom != null) {
      files = await custom('CNC program', CncProgram.extensions, many: false);
    } else {
      final f = await openFile(
        acceptedTypeGroups: <XTypeGroup>[
          XTypeGroup(label: 'CNC program', extensions: CncProgram.extensions),
        ],
      );
      files = f == null
          ? const <PickedOrderFile>[]
          : <PickedOrderFile>[
              PickedOrderFile(name: f.name, bytes: await f.readAsBytes()),
            ];
    }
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
    setState(() => _attaching = true);
    final jobs = context.read<WorkOrdersProvider>();
    String? key;
    try {
      final upload =
          widget.uploadFile ?? context.read<QuotesProvider>().uploadCadFile;
      key = await upload(
        bytes: file.bytes,
        fileName: file.name,
        contentType: lookupMimeType(file.name) ?? 'text/plain',
      );
    } catch (_) {
      key = null;
    }
    if (!mounted) return;
    if (key == null) {
      setState(() => _attaching = false);
      showAppToast(
        context,
        '${file.name} was not stored: the server could not be reached. '
        'Try again.',
        kind: AppToastKind.error,
      );
      return;
    }
    final saved = await jobs.updateDetails(
      part.id,
      programFileKey: key,
      programFileName: file.name,
    );
    if (!mounted) return;
    setState(() {
      _attaching = false;
      if (saved != null) _programs[key!] = program;
    });
    showAppToast(
      context,
      saved == null
          ? 'The program was not attached: ${jobs.errorMessage}'
          : '${file.name} is the program for ${part.itemName}.',
      kind: saved == null ? AppToastKind.error : AppToastKind.success,
    );
  }

  // --- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final jobs = context.watch<WorkOrdersProvider>();
    final parts = CncOrderPartsView._partsIn(
      jobs.workOrders,
      widget.orderItemIds,
    );
    if (parts.isEmpty) {
      return Center(
        child: Text('This order has no parts being made.', style: _soft),
      );
    }
    final part = parts.firstWhere(
      (p) => p.id == _selectedId,
      orElse: () => parts.first,
    );
    for (final p in parts) {
      _ensure(p.cadFileKey, name: p.cadFileName, program: false);
    }
    _ensure(part.programFileKey, name: part.programFileName, program: true);
    final others = parts.where((p) => p.id != part.id).toList();
    final files = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 3, child: _big(part)),
        if (others.isNotEmpty) ...[
          const SizedBox(width: 12),
          SizedBox(
            width: 140,
            child: LayoutBuilder(
              builder: (context, box) {
                final tile = ((box.maxHeight - 3 * 10) / 4).clamp(110.0, 190.0);
                return ListView.separated(
                  itemCount: others.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, i) {
                    final p = others[i];
                    return SizedBox(
                      height: tile,
                      child: CncPartThumb(
                        key: ValueKey<String>('order_part_thumb_${p.id}'),
                        viewKey: ValueKey<String>(
                          'order_part_view_${p.cadFileKey}',
                        ),
                        model: _models[p.cadFileKey],
                        title: p.itemName,
                        note: [
                          piecesLabel(p.targetQty),
                          p.programFileKey.isEmpty
                              ? 'no program'
                              : p.currentStage?.fullName ?? 'has a program',
                        ].join(' · '),
                        noteWarns: p.programFileKey.isEmpty,
                        onTap: () => setState(() {
                          _selectedId = p.id;
                          _showCode = false;
                        }),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
        const SizedBox(width: 24),
        Expanded(
          flex: 2,
          child: SingleChildScrollView(child: _facts(part, parts)),
        ),
      ],
    );
    return Column(
      key: const ValueKey<String>('order_parts_view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          [
            others.isEmpty ? 'PIPELINE' : 'PIPELINES',
            if (others.isEmpty && part.pipelineName.isNotEmpty)
              part.pipelineName,
            if (others.isNotEmpty) part.itemName,
          ].join(' · '),
          style: _label,
        ),
        const SizedBox(height: 8),
        // Version 1 (doc 22): every part on one short row of coloured
        // capsules, its action under it, reached by Tab and Enter; the part
        // picked here is the one whose files are shown below.
        if (ConfigService.instance.pipelineJournal)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 380),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final p in parts)
                    _partLine(
                      p,
                      selected: p.id == part.id,
                      many: parts.length > 1,
                    ),
                ],
              ),
            ),
          )
        else
          JobPipelineView(job: part),
        Divider(height: 28, color: SoftErpTheme.border),
        Expanded(child: files),
      ],
    );
  }

  /// One part of the order on its short row of capsules; tapping it (or
  /// Enter on it) shows its files below.
  Widget _partLine(
    WorkOrderRecord p, {
    required bool selected,
    required bool many,
  }) {
    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          p.itemName,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: SoftErpTheme.textPrimary,
          ),
        ),
        Text(
          [
            piecesLabel(p.targetQty),
            if (p.woNo.isNotEmpty) p.woNo,
            if (p.scrapQty > 0) '${formatIndianNumber(p.scrapQty)} scrapped',
          ].join(' · '),
          style: _soft,
        ),
      ],
    );
    final open = OrderSidePanelHost.openIdOf(context);
    final mine = 'report-${p.id}-';
    final line = JobJournal(
      key: ValueKey<String>('order_part_journal_${p.id}'),
      job: p,
      compact: true,
      onReport: _host == null ? null : (at) => _report(p, at),
      reporting: open is String && open.startsWith(mine)
          ? open.substring(mine.length)
          : null,
    );
    final edge = selected && many ? SoftErpTheme.accent : SoftErpTheme.border;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: SoftErpTheme.cardSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: edge, width: selected && many ? 2 : 1),
        ),
        child: InkWell(
          key: ValueKey<String>('order_part_line_${p.id}'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() {
            _selectedId = p.id;
            _showCode = false;
          }),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: LayoutBuilder(
              builder: (context, box) => box.maxWidth < 560
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [name, const SizedBox(height: 10), line],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 190, child: name),
                        Expanded(child: line),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _big(WorkOrderRecord part) {
    final key = part.cadFileKey;
    return LayoutBuilder(
      builder: (context, box) {
        final drawing = (box.maxHeight - 150).clamp(140.0, 4000.0);
        final Widget body;
        if (key.isEmpty) {
          final locked = part.isClosed;
          final button = OutlinedButton.icon(
            key: const ValueKey<String>('order_part_upload_cad'),
            onPressed: locked || _attaching ? null : () => _uploadModel(part),
            icon: const Icon(CupertinoIcons.cloud_upload, size: 20),
            label: Text(
              _attaching ? 'Storing…' : 'Upload 3D file',
              style: const TextStyle(fontSize: 15),
            ),
          );
          body = _box(
            drawing + 100,
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  part.programFileKey.isEmpty
                      ? 'This part came without a 3D file.'
                      : 'No 3D file for this part: it is cut from its '
                            'program alone.',
                  textAlign: TextAlign.center,
                  style: _soft,
                ),
                const SizedBox(height: 14),
                locked
                    ? Tooltip(
                        message:
                            'A ${part.status.label.toLowerCase()} job keeps '
                            'its files',
                        child: button,
                      )
                    : button,
              ],
            ),
          );
        } else if (_models[key] case final model?) {
          body = Cad3dViewer(
            key: ValueKey<String>('order_part_main_$key'),
            model: model,
            height: drawing,
          );
        } else if (_failed.contains(key)) {
          body = _box(
            drawing + 100,
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${part.cadFileName} could not be read: the server could '
                  'not be reached.',
                  textAlign: TextAlign.center,
                  style: _soft,
                ),
                const SizedBox(height: 8),
                TextButton(
                  key: const ValueKey<String>('order_part_retry_cad'),
                  onPressed: () =>
                      _retry(key, name: part.cadFileName, program: false),
                  child: const Text(
                    'Try again',
                    style: TextStyle(fontSize: 14),
                  ),
                ),
              ],
            ),
          );
        } else {
          body = _box(
            drawing + 100,
            const CircularProgressIndicator(strokeWidth: 2),
          );
        }
        return SingleChildScrollView(child: body);
      },
    );
  }

  Widget _box(double height, Widget child) => SizedBox(
    height: height,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Center(
        child: Padding(padding: const EdgeInsets.all(20), child: child),
      ),
    ),
  );

  Widget _fact(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 110, child: Text(label, style: _soft)),
        Expanded(
          child: Text(
            value,
            style: TextStyle(fontSize: 15, color: SoftErpTheme.textPrimary),
          ),
        ),
      ],
    ),
  );

  Widget _facts(WorkOrderRecord part, List<WorkOrderRecord> parts) {
    final count = parts.length;
    final inAll = parts.fold<int>(0, (sum, one) => sum + one.scrapMg);
    final locked =
        part.status == WorkOrderStatus.dispatched ||
        part.status == WorkOrderStatus.cancelled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(count == 1 ? 'THE PART' : 'PARTS · $count', style: _label),
        const SizedBox(height: 6),
        _name(part),
        const SizedBox(height: 10),
        _fact(
          'Pieces',
          '${formatIndianNumber(part.completedQty)} of '
              '${formatIndianNumber(part.targetQty)} made',
        ),
        if (inAll > 0 || part.scrapQty > 0)
          _fact(
            'Scrap',
            [
              if (part.scrapQty > 0)
                '${formatIndianNumber(part.scrapQty)} pcs',
              if (part.scrapMg > 0) kilogramsText(part.scrapMg),
              if (count > 1 && inAll > 0)
                '${kilogramsText(inAll)} in the whole order',
            ].join(' · '),
          ),
        _fact('Job', '${part.woNo} · ${part.status.label}'),
        if (part.cadFileName.isNotEmpty) _fact('3D file', part.cadFileName),
        const SizedBox(height: 16),
        Text('MACHINES', style: _label),
        const SizedBox(height: 8),
        _machines(part),
        const SizedBox(height: 16),
        Text('CNC PROGRAM', style: _label),
        const SizedBox(height: 8),
        _program(part, locked),
      ],
    );
  }

  /// Who is making the part, and what nobody has been given yet.
  Widget _machines(WorkOrderRecord part) {
    final left = part.isClosed ? 0 : part.leftToHandOut;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final m in part.machines)
          _fact(
            m.machineName,
            [
              '${formatIndianNumber(m.completedQty)} of '
                  '${formatIndianNumber(m.quantity)} made',
              if (part.scrapMgOn(m.machineId) case final mg when mg > 0)
                '${kilogramsText(mg)} scrap',
            ].join(' · '),
          ),
        if (left > 0 || part.machines.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              left == 0
                  ? 'Not given to a machine.'
                  : part.machines.isEmpty
                  ? 'Not handed out yet.'
                  : '${piecesLabel(left)} not handed out yet.',
              style: _soft,
            ),
          ),
        OutlinedButton.icon(
          key: const ValueKey<String>('order_part_hand_out'),
          onPressed: () =>
              CncOrderPartsView.openInProduction(context, part.orderNo),
          icon: const Icon(Icons.precision_manufacturing_outlined, size: 20),
          label: Text(
            left > 0 ? 'Hand out to machines' : 'Open in Production',
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15),
          ),
        ),
      ],
    );
  }

  /// The part's name, and beside it the way into the Items master — or where
  /// it is there already. An order never needs it: it is kept just in case.
  Widget _name(WorkOrderRecord part) {
    final saved = _savedAs(part);
    final name = Text(
      part.itemName,
      style: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        color: SoftErpTheme.textPrimary,
      ),
    );
    if (saved != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          name,
          const SizedBox(height: 4),
          Row(
            key: const ValueKey<String>('order_part_saved_item'),
            children: [
              Icon(
                Icons.check_circle_outline_rounded,
                size: 18,
                color: SoftErpTheme.successText,
              ),
              const SizedBox(width: 6),
              Expanded(child: Text('Saved in Items as $saved', style: _soft)),
            ],
          ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Padding(padding: const EdgeInsets.only(top: 6), child: name),
        ),
        const SizedBox(width: 10),
        Tooltip(
          message:
              'Keep this part in the Items master. The order does not need it.',
          child: OutlinedButton.icon(
            key: const ValueKey<String>('order_part_save_as_item'),
            onPressed: () => _saveAsItem(part),
            icon: const Icon(Icons.bookmark_add_outlined, size: 20),
            label: const Text('Save as item', style: TextStyle(fontSize: 15)),
          ),
        ),
      ],
    );
  }

  /// The name the part has in the Items master, or null when it is not in it.
  String? _savedAs(WorkOrderRecord part) {
    final here = _savedHere[part.itemId];
    if (here != null) return here;
    final ItemsProvider items;
    try {
      items = Provider.of<ItemsProvider>(context);
    } on ProviderNotFoundException {
      return null;
    }
    for (final item in items.items) {
      if (item.id != part.itemId) continue;
      if (item.orderOnly) return null;
      return item.displayName.isEmpty ? item.name : item.displayName;
    }
    return null;
  }

  Future<void> _saveAsItem(WorkOrderRecord part) async {
    final saved = await showSaveAsItemDialog(context, part: part);
    if (saved == null || !mounted) return;
    setState(() => _savedHere[part.itemId] = saved.itemName);
    showAppToast(
      context,
      saved.alreadySaved
          ? 'It was already in Items as ${saved.itemName}.'
          : '${saved.itemName} is saved in Items.',
      kind: AppToastKind.success,
    );
    try {
      unawaited(Provider.of<ItemsProvider>(context, listen: false).refresh());
    } on ProviderNotFoundException {
      // An app without the Items master has nothing to read again.
    }
  }

  Widget _program(WorkOrderRecord part, bool locked) {
    final key = part.programFileKey;
    final lockedWhy =
        'A ${part.status.label.toLowerCase()} job keeps its '
        'program.';
    Widget attach(String label, Key buttonKey) {
      final button = OutlinedButton.icon(
        key: buttonKey,
        onPressed: locked || _attaching ? null : () => _attachProgram(part),
        icon: const Icon(Icons.code, size: 20),
        label: Text(
          _attaching ? 'Storing…' : label,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 15),
        ),
      );
      return locked ? Tooltip(message: lockedWhy, child: button) : button;
    }

    if (key.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('No program attached to this part yet.', style: _soft),
          const SizedBox(height: 10),
          attach(
            'Attach the program',
            const ValueKey<String>('order_part_attach_program'),
          ),
          if (locked) ...[
            const SizedBox(height: 6),
            Text(lockedWhy, style: _soft),
          ],
        ],
      );
    }
    final program = _programs[key];
    if (program == null) {
      if (_failed.contains(key)) {
        return Row(
          children: [
            Expanded(
              child: Text(
                '${part.programFileName} could not be read.',
                style: _soft,
              ),
            ),
            TextButton(
              key: const ValueKey<String>('order_part_retry_program'),
              onPressed: () =>
                  _retry(key, name: part.programFileName, program: true),
              child: const Text('Try again', style: TextStyle(fontSize: 14)),
            ),
          ],
        );
      }
      return Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 10),
          Text('Reading ${part.programFileName}…', style: _soft),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CncProgramSummary(
          key: const ValueKey<String>('order_part_program'),
          fileName: part.programFileName,
          program: program,
          actions: <Widget>[
            TextButton(
              key: const ValueKey<String>('order_part_show_code'),
              onPressed: () => setState(() => _showCode = !_showCode),
              child: Text(
                _showCode ? 'Hide code' : 'Show code',
                style: const TextStyle(fontSize: 14),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: attach(
            'Replace the program',
            const ValueKey<String>('order_part_replace_program'),
          ),
        ),
        if (_showCode) ...[
          const SizedBox(height: 10),
          SizedBox(
            key: const ValueKey<String>('order_part_listing'),
            height: 280,
            child: CncProgramListing(program: program),
          ),
        ],
      ],
    );
  }
}
