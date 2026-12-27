import 'dart:async';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../units/domain/mass.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_job_dialogs.dart';
import 'cnc_order_part_panel.dart';

/// "1 pc", "10 pcs".
String _piecesSaid(int n) => n == 1 ? '1 pc' : piecesLabel(n);

/// A report on a stage said in one line: "Still working · 6 pcs · 29 kg".
String nodeReportLine(Map<String, dynamic> payload) {
  final pieces = (payload['pieces'] as num?)?.toInt() ?? 0;
  final weight = (payload['weightMg'] as num?)?.toInt();
  return [
    payload['state'] == 'done' ? 'Done' : 'Still working',
    _piecesSaid(pieces),
    if (weight != null) kilogramsText(weight),
  ].join(' · ');
}

/// The report on one stage of a part, beside the order's details (owner,
/// 2026-12-23; Figma Mumbai screen 2b): the same report the manager sends
/// from the phone, for when the manager is away. How the stage stands, its
/// pieces and weight, a note and a photo, and the reports already on it.
class NodeReportPanel extends StatefulWidget {
  const NodeReportPanel({
    super.key,
    required this.jobId,
    required this.nodeKey,
    required this.stageName,
    required this.subtitle,
    this.option = '',
    this.idle = '',
    required this.onClose,
    required this.upload,
    this.pickFiles,
    this.fetch,
    this.narrow = false,
    this.source = NodeReportSource.desktop,
    this.onSent,
  });

  /// After a report is stored: how the stage was said to stand and how many
  /// pieces. The manager's phone moves pieces said done on to the next node.
  final Future<void> Function(NodeReportState state, int pieces)? onSent;

  final int jobId;

  /// The manager's phone (owner's sketch, 2026-12-27; Figma Mumbai 23): the
  /// panel beside the node that is now, about 250 wide. Titled "Update",
  /// pieces above weight, no close button and no frame of its own.
  final bool narrow;

  /// Where the report is sent from: the phone for the manager's app.
  final NodeReportSource source;

  /// The stage the pieces are at: the option taken, for a stage with
  /// options.
  final String nodeKey;

  /// "Turning", as in "Report on Turning" and "Turning is".
  final String stageName;

  /// The option taken at it, "Traub"; empty for a stage with none.
  final String option;

  /// Why nothing can be reported on it yet; empty when its pieces are
  /// there or have been.
  final String idle;

  /// The order, part and client.
  final String subtitle;
  final VoidCallback onClose;

  /// Where the photo is stored.
  final OrderFileUpload upload;

  /// The file dialog; the system's own when null.
  final OrderFilePicker? pickFiles;

  /// Reads a stored photo back; none are shown when null.
  final OrderFileFetch? fetch;

  @override
  State<NodeReportPanel> createState() => _NodeReportPanelState();
}

class _NodeReportPanelState extends State<NodeReportPanel> {
  NodeReportState _state = NodeReportState.working;
  final _pieces = TextEditingController();
  final _weight = TextEditingController();
  final _note = TextEditingController();
  PickedOrderFile? _photo;
  bool _sending = false;
  String? _piecesError;
  String? _weightError;
  List<WorkOrderLog> _log = const <WorkOrderLog>[];
  String _requestKey = '';
  int? _lastHere;
  final Map<String, Future<Uint8List?>> _photos = {};

  static TextStyle get _label => TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: SoftErpTheme.textSecondary,
  );

  @override
  void initState() {
    super.initState();
    _newRequest();
    unawaited(_loadLog());
  }

  @override
  void dispose() {
    _pieces.dispose();
    _weight.dispose();
    _note.dispose();
    super.dispose();
  }

  void _newRequest() => _requestKey =
      'report-${widget.jobId}-${widget.nodeKey}-'
      '${DateTime.now().microsecondsSinceEpoch}';

  Future<void> _loadLog() async {
    final read = await context.read<WorkOrdersProvider>().fetchWithLog(
      widget.jobId,
    );
    if (!mounted || read == null) return;
    setState(() => _log = read.logs);
  }

  WorkOrderRecord? _job(List<WorkOrderRecord> all) {
    for (final job in all) {
      if (job.id == widget.jobId) return job;
    }
    return null;
  }

  /// The reports already sent on this stage, and the owner's notes on it
  /// (skill cnc-owner-manager §0.5), newest first.
  List<WorkOrderLog> get _reports => [
    for (final log in _log)
      if ((log.eventType == 'node_reported' || log.eventType == 'node_noted') &&
          log.payload['nodeKey'] == widget.nodeKey)
        log,
  ];

  /// The weight the pieces had when they came: the last report that said a
  /// stage before this one was done.
  int? get _cameWeight {
    for (final log in _log) {
      if (log.eventType != 'node_reported') continue;
      final payload = log.payload;
      if (payload['nodeKey'] == widget.nodeKey) continue;
      if (payload['state'] != 'done') continue;
      return (payload['weightMg'] as num?)?.toInt();
    }
    return null;
  }

  Future<void> _pickPhoto() async {
    const extensions = <String>['jpg', 'jpeg', 'png', 'heic', 'webp'];
    final List<PickedOrderFile> files;
    final custom = widget.pickFiles;
    if (custom != null) {
      files = await custom('Photo', extensions, many: false);
    } else {
      final f = await openFile(
        acceptedTypeGroups: const <XTypeGroup>[
          XTypeGroup(label: 'Photo', extensions: extensions),
        ],
      );
      files = f == null
          ? const <PickedOrderFile>[]
          : <PickedOrderFile>[
              PickedOrderFile(name: f.name, bytes: await f.readAsBytes()),
            ];
    }
    if (files.isEmpty || !mounted) return;
    setState(() => _photo = files.first);
  }

  Future<void> _send(int here, int pass) async {
    if (_sending) return;
    final pieces = int.tryParse(_pieces.text.trim());
    final done = _state == NodeReportState.done;
    String? piecesError;
    if (pieces == null || pieces < 0) {
      piecesError = 'A whole number';
    } else if (done && pieces < 1) {
      piecesError = 'How many are done';
    } else if (done && pieces > here) {
      piecesError = '$here here';
    }
    final weightText = _weight.text.trim();
    final weightMg = weightText.isEmpty ? null : kilogramsTyped(weightText);
    final weightError = weightText.isNotEmpty && weightMg == null
        ? 'Kilograms, above 0'
        : null;
    setState(() {
      _piecesError = piecesError;
      _weightError = weightError;
    });
    if (piecesError != null || weightError != null) return;

    setState(() => _sending = true);
    final jobs = context.read<WorkOrdersProvider>();
    var photoKey = '';
    final photo = _photo;
    if (photo != null) {
      try {
        photoKey = await widget.upload(
          bytes: photo.bytes,
          fileName: photo.name,
          contentType: lookupMimeType(photo.name) ?? 'image/jpeg',
        );
      } catch (_) {
        if (!mounted) return;
        setState(() => _sending = false);
        showAppToast(
          context,
          'The photo was not stored: the server could not be reached. '
          'Try again.',
          kind: AppToastKind.error,
        );
        return;
      }
    }
    final after = await jobs.moveLots(
      widget.jobId,
      ReportNode(
        nodeKey: widget.nodeKey,
        state: _state,
        pieces: pieces!,
        weightMg: weightMg,
        note: _note.text.trim(),
        photoKey: photoKey,
        pass: pass,
        requestKey: _requestKey,
        source: widget.source,
      ),
    );
    if (!mounted) return;
    if (after == null) {
      setState(() => _sending = false);
      showAppToast(
        context,
        jobs.errorMessage ?? 'The report was not sent.',
        kind: AppToastKind.error,
      );
      return;
    }
    final said = _state;
    setState(() {
      _sending = false;
      _photo = null;
      _note.clear();
      _weight.clear();
      _state = NodeReportState.working;
      _newRequest();
    });
    showAppToast(context, 'Report sent', kind: AppToastKind.success);
    final sent = widget.onSent;
    if (sent != null) await sent(said, pieces);
    if (!mounted) return;
    await _loadLog();
  }

  String _when(String stamp) {
    final at = DateTime.tryParse(stamp)?.toLocal();
    if (at == null) return '';
    final now = DateTime.now();
    final clock = TimeOfDay.fromDateTime(at).format(context).toLowerCase();
    final today =
        at.year == now.year && at.month == now.month && at.day == now.day;
    if (today) return clock;
    return '${MaterialLocalizations.of(context).formatShortMonthDay(at)}, '
        '$clock';
  }

  @override
  Widget build(BuildContext context) {
    final job = _job(context.watch<WorkOrdersProvider>().workOrders);
    final lots = job?.lots;
    final passes = lots?.passesAt(widget.nodeKey) ?? const <int>[];
    final pass = passes.isEmpty ? 0 : passes.first;
    // A part that goes one stage at a time has all its pieces at the
    // stage it is at.
    final stage = lots == null
        ? job?.stages.where((one) => one.nodeKey == widget.nodeKey).firstOrNull
        : null;
    final whole = job == null ? 0 : math.max(0, job.targetQty - job.scrapQty);
    final here = lots != null
        ? lots.freeAt(widget.nodeKey, pass)
        : stage != null && stage.isCurrent
        ? whole
        : 0;
    final came = lots == null
        ? (stage != null && stage.isCurrent ? whole : 0)
        : lots.visits
              .where((v) => v.nodeKey == widget.nodeKey && v.pass == pass)
              .fold(0, (sum, v) => sum + v.came);
    final canReport = job != null && !job.isClosed && here > 0;
    if (_lastHere != here) {
      _lastHere = here;
      _pieces.text = '$here';
    }
    final why = job == null
        ? 'This part is not loaded'
        : job.isClosed
        ? 'This part is closed'
        : widget.idle.isNotEmpty
        ? widget.idle
        : stage != null && !stage.isDone
        ? 'No pieces here yet'
        : 'Its pieces have moved on';
    final cameWeight = _cameWeight;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
        if (canReport) ...{
          const SingleActivator(LogicalKeyboardKey.enter, control: true): () =>
              _send(here, pass),
          const SingleActivator(LogicalKeyboardKey.enter, meta: true): () =>
              _send(here, pass),
        },
      },
      child: FocusScope(
        // On the phone the keyboard waits for a tap.
        autofocus: !widget.narrow,
        child: Column(
          key: ValueKey<String>('node_report_${widget.nodeKey}'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: widget.narrow
                  ? const EdgeInsets.fromLTRB(14, 14, 14, 4)
                  : const EdgeInsets.fromLTRB(20, 18, 10, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.narrow
                              ? 'Update'
                              : 'Report on ${widget.stageName}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: SoftErpTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.narrow
                              ? [
                                  widget.stageName,
                                  if (widget.option.isNotEmpty)
                                    'on ${widget.option}',
                                ].join(' · ')
                              : [
                                  widget.option,
                                  widget.subtitle,
                                ].where((one) => one.isNotEmpty).join(' · '),
                          maxLines: widget.narrow ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: SoftErpTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!widget.narrow)
                    IconButton(
                      key: const ValueKey<String>('node_report_close'),
                      tooltip: 'Close (Esc)',
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close_rounded),
                    ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: widget.narrow
                    ? const EdgeInsets.fromLTRB(14, 8, 14, 12)
                    : const EdgeInsets.fromLTRB(20, 10, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _form(canReport, why, came, cameWeight),
                    ..._history(),
                  ],
                ),
              ),
            ),
            Padding(
              padding: widget.narrow
                  ? const EdgeInsets.fromLTRB(14, 0, 14, 14)
                  : const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Tooltip(
                message: canReport ? 'Ctrl+Enter' : why,
                child: SizedBox(
                  height: widget.narrow ? 48 : 52,
                  child: FilledButton(
                    key: const ValueKey<String>('node_report_send'),
                    style: FilledButton.styleFrom(
                      backgroundColor: SoftErpTheme.accent,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: canReport && !_sending
                        ? () => _send(here, pass)
                        : null,
                    child: Text(
                      _sending ? 'Sending…' : 'Send report',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _form(bool canReport, String why, int came, int? cameWeight) {
    final field = InputDecoration(
      isDense: true,
      filled: true,
      fillColor: SoftErpTheme.sectionSurface,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: SoftErpTheme.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: SoftErpTheme.border),
      ),
    );
    final pieces = int.tryParse(_pieces.text.trim()) ?? 0;
    final narrow = widget.narrow;
    final form = Container(
      padding: narrow ? EdgeInsets.zero : const EdgeInsets.all(18),
      decoration: narrow
          ? null
          : BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: SoftErpTheme.border),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${widget.stageName} is', style: _label),
          const SizedBox(height: 8),
          SegmentedButton<NodeReportState>(
            showSelectedIcon: false,
            segments: [
              for (final state in NodeReportState.values)
                ButtonSegment<NodeReportState>(
                  value: state,
                  label: Text(
                    widget.narrow && state == NodeReportState.working
                        ? 'Working'
                        : state.label,
                    key: ValueKey<String>('node_report_state_${state.wire}'),
                    style: const TextStyle(fontSize: 15),
                  ),
                ),
            ],
            selected: {_state},
            onSelectionChanged: canReport
                ? (picked) => setState(() => _state = picked.first)
                : null,
          ),
          const SizedBox(height: 18),
          Flex(
            direction: narrow ? Axis.vertical : Axis.horizontal,
            crossAxisAlignment: narrow
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.start,
            children: [
              _cell(
                narrow,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Pieces', style: _label),
                    const SizedBox(height: 8),
                    TextField(
                      key: const ValueKey<String>('node_report_pieces'),
                      controller: _pieces,
                      enabled: canReport,
                      autofocus: canReport && !widget.narrow,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: const TextStyle(fontSize: 16),
                      onChanged: (_) => setState(() {}),
                      decoration: field.copyWith(
                        errorText: _piecesError,
                        prefixIcon: IconButton(
                          key: const ValueKey<String>('node_report_less'),
                          tooltip: 'One less',
                          onPressed: canReport && pieces > 0
                              ? () => setState(
                                  () => _pieces.text = '${pieces - 1}',
                                )
                              : null,
                          icon: const Icon(Icons.remove_rounded),
                        ),
                        suffixIcon: IconButton(
                          key: const ValueKey<String>('node_report_more'),
                          tooltip: 'One more',
                          onPressed: canReport
                              ? () => setState(
                                  () => _pieces.text = '${pieces + 1}',
                                )
                              : null,
                          icon: const Icon(Icons.add_rounded),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: narrow ? 0 : 12, height: narrow ? 14 : 0),
              _cell(
                narrow,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Weight', style: _label),
                    const SizedBox(height: 8),
                    TextField(
                      key: const ValueKey<String>('node_report_weight'),
                      controller: _weight,
                      enabled: canReport,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      style: const TextStyle(fontSize: 16),
                      decoration: field.copyWith(
                        errorText: _weightError,
                        // Always shown, not only once typed in.
                        suffixIcon: const Padding(
                          padding: EdgeInsets.only(right: 14),
                          child: Text('kg', style: TextStyle(fontSize: 15)),
                        ),
                        suffixIconConstraints: const BoxConstraints(),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (came > 0) ...[
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                key: const ValueKey<String>('node_report_came'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: SoftErpTheme.sectionSurface,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  [
                    'Came in',
                    _piecesSaid(came),
                    if (cameWeight != null) kilogramsText(cameWeight),
                  ].join(' · '),
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Text('Note', style: _label),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey<String>('node_report_note'),
            controller: _note,
            enabled: canReport,
            minLines: 3,
            maxLines: 5,
            maxLength: 2000,
            style: const TextStyle(fontSize: 15),
            decoration: field.copyWith(counterText: ''),
          ),
          const SizedBox(height: 14),
          Text('Photo', style: _label),
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerLeft, child: _photoTile(canReport)),
        ],
      ),
    );
    if (canReport) return form;
    return Tooltip(message: why, child: form);
  }

  /// One of pieces and weight: side by side on the desktop, one above the
  /// other on the phone.
  static Widget _cell(bool narrow, Widget child) =>
      narrow ? child : Expanded(child: child);

  Widget _photoTile(bool canReport) {
    final photo = _photo;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const ValueKey<String>('node_report_photo'),
        borderRadius: BorderRadius.circular(14),
        onTap: canReport && !_sending ? _pickPhoto : null,
        child: Container(
          width: 88,
          height: 88,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: SoftErpTheme.accentSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: SoftErpTheme.accent.withAlpha(120)),
          ),
          child: photo != null
              ? Image.memory(photo.bytes, fit: BoxFit.cover)
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.photo_camera_outlined,
                      color: SoftErpTheme.accent,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Add',
                      style: TextStyle(
                        fontSize: 14,
                        color: SoftErpTheme.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  List<Widget> _history() {
    final reports = _reports;
    if (reports.isEmpty) return const <Widget>[];
    return [
      const SizedBox(height: 22),
      Text('On this node', style: _label),
      const SizedBox(height: 8),
      for (final log in reports) _entry(log),
    ];
  }

  Widget _entry(WorkOrderLog log) {
    final payload = log.payload;
    final isNote = log.eventType == 'node_noted';
    final note = '${payload[isNote ? 'text' : 'note'] ?? ''}'.trim();
    final photoKey = '${payload['photoKey'] ?? ''}'.trim();
    final from = payload['source'] == 'phone' ? 'phone' : 'desktop';
    final fetch = widget.fetch;
    return Padding(
      key: ValueKey<String>('node_report_entry_${log.id}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isNote
                ? Icons.sticky_note_2_outlined
                : payload['state'] == 'done'
                ? Icons.check_circle_outline_rounded
                : Icons.history_rounded,
            size: 20,
            color: isNote
                ? SoftErpTheme.accent
                : payload['state'] == 'done'
                ? SoftErpTheme.successText
                : SoftErpTheme.textSecondary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isNote ? 'Note' : nodeReportLine(payload),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (log.actorName.isNotEmpty) log.actorName,
                    if (!isNote) from,
                    _when('${payload['occurredAt'] ?? log.createdAt}'),
                  ].where((one) => one.isNotEmpty).join(' · '),
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
                if (note.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    note,
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ],
                if (photoKey.isNotEmpty && fetch != null) ...[
                  const SizedBox(height: 6),
                  FutureBuilder<Uint8List?>(
                    future: _photos.putIfAbsent(photoKey, () async {
                      try {
                        return await fetch(photoKey);
                      } catch (_) {
                        return null;
                      }
                    }),
                    builder: (context, snapshot) {
                      final bytes = snapshot.data;
                      return ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox(
                          width: 120,
                          height: 90,
                          child: bytes == null || bytes.isEmpty
                              ? ColoredBox(
                                  color: SoftErpTheme.sectionSurface,
                                  child: Icon(
                                    Icons.photo_outlined,
                                    color: SoftErpTheme.textMuted,
                                  ),
                                )
                              : Image.memory(bytes, fit: BoxFit.cover),
                        ),
                      );
                    },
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
