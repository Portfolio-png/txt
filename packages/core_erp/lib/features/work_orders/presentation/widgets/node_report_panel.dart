import 'dart:async';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../units/domain/mass.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_job_dialogs.dart';
import 'cnc_order_part_panel.dart';
import 'report_camera.dart';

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
/// pieces and weight, a note and photos, and the reports already on it.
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
    this.takePhotos,
    this.next = '',
    this.previous = '',
    this.onNote,
  });

  /// The step done pieces go on to, "Milling": the send button says it.
  final String next;

  /// The step its pieces come from, "Turning": "From Turning" over Take.
  final String previous;

  /// The owner's phone (skill cnc-owner-manager §0.5): the same panel to
  /// read, the step's pieces and days and what was reported, with "Add a
  /// note" in place of the report. He never reports pieces.
  final VoidCallback? onNote;

  /// Takes photos for the report, in place of the camera or the file picker
  /// (tests). Answers the photos kept, in order.
  final Future<List<PickedOrderFile>> Function(String title)? takePhotos;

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

  /// Scrap at this step (owner, 2026-12-30: there is scrap at every stage):
  /// pieces that came out bad, and the scrap's weight, side by side.
  final _scrapPieces = TextEditingController(text: '0');
  final _scrapWeight = TextEditingController();
  String? _scrapPiecesError;
  String? _scrapWeightError;

  /// Scrap kept at this step so far: pieces and milligrams.
  (int, int) _scrapNow = (0, 0);

  /// The stages this node stands for: kg scrap is kept against a stage.
  Set<int?> _stageIdsHere = const <int?>{};
  final List<PickedOrderFile> _photos = <PickedOrderFile>[];
  bool _sending = false;
  String? _piecesError;
  String? _weightError;
  List<WorkOrderLog> _log = const <WorkOrderLog>[];
  String _requestKey = '';
  int? _lastHere;

  /// On a job kept as lots (every CNC order, owner 2026-12-28): taking the
  /// pieces waiting before this stage, not saying what is done.
  bool _taking = false;
  int? _lastWaiting;
  final _takeCount = TextEditingController();
  final Map<String, Future<Uint8List?>> _fetched = {};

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
    _takeCount.dispose();
    _weight.dispose();
    _scrapPieces.dispose();
    _scrapWeight.dispose();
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
              log.payload['nodeKey'] == widget.nodeKey ||
          _isScrapHere(log))
        log,
  ];

  /// Scrap thrown out at this node: its pieces, or kg kept on its stage.
  bool _isScrapHere(WorkOrderLog log) => switch (log.eventType) {
    'pieces_scrapped' => log.payload['from'] == widget.nodeKey,
    'scrap_logged' || 'scrap_cancelled' => _stageIdsHere.contains(
      (log.payload['stageId'] as num?)?.toInt(),
    ),
    _ => false,
  };

  static bool _isScrap(WorkOrderLog log) =>
      log.eventType == 'pieces_scrapped' ||
      log.eventType == 'scrap_logged' ||
      log.eventType == 'scrap_cancelled';

  static String _scrapEntryLine(WorkOrderLog log) => switch (log.eventType) {
    'pieces_scrapped' =>
      '${formatIndianNumber((log.payload['pieces'] as num?)?.toInt() ?? 0)} '
          'scrapped',
    'scrap_cancelled' =>
      '${kilogramsText((log.payload['weightMg'] as num?)?.toInt() ?? 0)} '
          'scrap taken back',
    _ =>
      '${kilogramsText((log.payload['weightMg'] as num?)?.toInt() ?? 0)} '
          'scrap',
  };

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

  /// What the camera says the photos are for: "SO-1042 · Flange shaft ·
  /// Turning".
  String get _cameraTitle => [
    ...widget.subtitle.split(' · ').where((one) => one.isNotEmpty).take(2),
    widget.stageName,
  ].join(' · ');

  /// Adds photos to the report: the camera first on a phone or tablet
  /// (owner, 2026-12-28), the file picker on the PC. Several at once.
  Future<void> _addPhotos() async {
    const extensions = <String>['jpg', 'jpeg', 'png', 'heic', 'webp'];
    final List<PickedOrderFile> files;
    final take = widget.takePhotos;
    final custom = widget.pickFiles;
    if (take != null) {
      files = await take(_cameraTitle);
    } else if (custom != null) {
      files = await custom('Photo', extensions, many: true);
    } else if (reportCameraHere) {
      files = await ReportCameraScreen.open(context, title: _cameraTitle);
    } else {
      final picked = await openFiles(
        acceptedTypeGroups: const <XTypeGroup>[
          XTypeGroup(label: 'Photo', extensions: extensions),
        ],
      );
      files = [
        for (final f in picked)
          PickedOrderFile(name: f.name, bytes: await f.readAsBytes()),
      ];
    }
    if (files.isEmpty || !mounted) return;
    setState(() => _photos.addAll(files));
  }

  Future<void> _send(int here, int pass, {bool lots = false}) async {
    if (_sending) return;
    final pieces = int.tryParse(_pieces.text.trim());
    // Kept as lots: pieces done now go on; none said is a report only.
    final state = lots
        ? ((pieces ?? 0) > 0 ? NodeReportState.done : NodeReportState.working)
        : _state;
    final done = state == NodeReportState.done;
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
    // Scrap: only on a part kept as lots (every CNC order).
    final scrapPieces = lots ? int.tryParse(_scrapPieces.text.trim()) ?? 0 : 0;
    final scrapText = lots ? _scrapWeight.text.trim() : '';
    final scrapMg = scrapText.isEmpty ? null : kilogramsTyped(scrapText);
    String? scrapPiecesError;
    if (scrapPieces < 0) {
      scrapPiecesError = 'A whole number';
    } else if (scrapPieces > here - (done ? (pieces ?? 0) : 0)) {
      final left = math.max(0, here - (done ? (pieces ?? 0) : 0));
      scrapPiecesError = done ? '$left left after those done' : '$left here';
    }
    final scrapWeightError = scrapText.isNotEmpty && scrapMg == null
        ? 'Kilograms, above 0'
        : null;
    setState(() {
      _piecesError = piecesError;
      _weightError = weightError;
      _scrapPiecesError = scrapPiecesError;
      _scrapWeightError = scrapWeightError;
    });
    if (piecesError != null ||
        weightError != null ||
        scrapPiecesError != null ||
        scrapWeightError != null) {
      return;
    }
    // Only scrap said: no empty report beside it.
    final reportToo =
        done ||
        weightMg != null ||
        _note.text.trim().isNotEmpty ||
        _photos.isNotEmpty ||
        (scrapPieces == 0 && scrapMg == null);

    setState(() => _sending = true);
    final jobs = context.read<WorkOrdersProvider>();
    final photoKeys = <String>[];
    for (final photo in _photos) {
      try {
        photoKeys.add(
          await widget.upload(
            bytes: photo.bytes,
            fileName: photo.name,
            contentType: lookupMimeType(photo.name) ?? 'image/jpeg',
          ),
        );
      } catch (error) {
        if (!mounted) return;
        setState(() => _sending = false);
        // The server's own reason when it gave one (signed out, not allowed,
        // too big); "could not be reached" only when nothing answered.
        final text = error.toString();
        final unreachable =
            error is TimeoutException ||
            RegExp(
              r'SocketException|ClientException|Connection (refused|reset)',
            ).hasMatch(text);
        final said = text.replaceFirst(RegExp(r'^\w*Exception:\s*'), '').trim();
        showAppToast(
          context,
          said.isEmpty || unreachable
              ? 'The photos were not stored: the server could not be reached. '
                    'Try again.'
              : 'The photos were not stored: $said',
          kind: AppToastKind.error,
        );
        return;
      }
    }
    WorkOrderRecord? after;
    if (reportToo) {
      after = await jobs.moveLots(
        widget.jobId,
        ReportNode(
          nodeKey: widget.nodeKey,
          state: state,
          pieces: pieces!,
          weightMg: weightMg,
          note: _note.text.trim(),
          photoKeys: photoKeys,
          pass: pass,
          requestKey: _requestKey,
          source: widget.source,
        ),
      );
    }
    // Scrapped pieces leave the part here; the scrap's weight is kept on
    // the stage it came from.
    if ((!reportToo || after != null) && scrapPieces > 0) {
      after = await jobs.moveLots(
        widget.jobId,
        ScrapPieces(nodeKey: widget.nodeKey, pieces: scrapPieces, pass: pass),
      );
    }
    if ((!reportToo || after != null) &&
        (scrapPieces == 0 || after != null) &&
        scrapMg != null) {
      final job = _job(jobs.workOrders);
      after = await jobs.addScrap(
        widget.jobId,
        weightMg: scrapMg,
        stage: job?.stages
            .where((one) => one.nodeKey == widget.nodeKey)
            .firstOrNull,
      );
    }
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
    setState(() {
      _sending = false;
      _photos.clear();
      _note.clear();
      _weight.clear();
      _scrapPieces.text = '0';
      _scrapWeight.clear();
      _state = NodeReportState.working;
      _lastHere = null;
      _newRequest();
    });
    showAppToast(
      context,
      [
        if (done && lots)
          '${_piecesSaid(pieces!)} sent on'
              '${widget.next.isEmpty ? '' : ' to ${widget.next}'}'
        else if (reportToo)
          'Report sent',
        if (scrapPieces > 0) '${_piecesSaid(scrapPieces)} scrapped',
        if (scrapMg != null) '${kilogramsText(scrapMg)} scrap kept',
      ].join(' · '),
      kind: AppToastKind.success,
    );
    await _loadLog();
  }

  /// Takes pieces waiting before this stage; the rest keep waiting.
  Future<void> _sendTake(int waiting, int pass) async {
    if (_sending) return;
    final n = int.tryParse(_takeCount.text.trim()) ?? 0;
    final error = n < 1
        ? 'How many are taken'
        : n > waiting
        ? '$waiting waiting'
        : null;
    setState(() => _piecesError = error);
    if (error != null) return;
    setState(() => _sending = true);
    final jobs = context.read<WorkOrdersProvider>();
    final after = await jobs.moveLots(
      widget.jobId,
      TakePieces(
        nodeKey: widget.nodeKey,
        pieces: n,
        pass: pass,
        requestKey: _requestKey,
      ),
    );
    if (!mounted) return;
    setState(() => _sending = false);
    if (after == null) {
      showAppToast(
        context,
        jobs.errorMessage ?? 'The pieces were not taken.',
        kind: AppToastKind.error,
      );
      return;
    }
    setState(() {
      _taking = false;
      _lastWaiting = null;
      _lastHere = null;
      _newRequest();
    });
    showAppToast(
      context,
      '${_piecesSaid(n)} taken at ${widget.stageName}',
      kind: AppToastKind.success,
    );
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
    final waiting = lots?.waitingAt(widget.nodeKey, pass) ?? 0;
    final taken = lots == null
        ? 0
        : math.max(0, lots.piecesAt(widget.nodeKey, pass) - waiting);
    final doneHere = lots?.visitAt(widget.nodeKey, pass)?.done ?? 0;
    // Scrap at this step: pieces on every pass, and the weight kept on its
    // stage.
    final scrapHere = lots == null
        ? 0
        : lots.scrapped
              .where((one) => one.nodeKey == widget.nodeKey)
              .fold(0, (sum, one) => sum + one.pieces);
    final stageIds = {
      for (final one in job?.stages ?? const <JobStage>[])
        if (one.nodeKey == widget.nodeKey) one.stageId,
    };
    final scrapMgHere = ScrapEntry.totalMg(
      (job?.scrap ?? const <ScrapEntry>[]).where(
        (one) => stageIds.contains(one.stageId),
      ),
    );
    _scrapNow = (scrapHere, scrapMgHere);
    _stageIdsHere = stageIds;
    // Every piece that came has gone on: its days, not a form.
    final finished =
        lots != null && came > 0 && lots.piecesAt(widget.nodeKey, pass) == 0;
    final canReport =
        job != null && !job.isClosed && here > 0 && widget.onNote == null;
    if (_lastHere != here) {
      _lastHere = here;
      // Kept as lots, pieces done now are said; none at first.
      _pieces.text = lots != null ? '0' : '$here';
    }
    if (_lastWaiting != waiting) {
      _lastWaiting = waiting;
      _takeCount.text = '$waiting';
      _taking = waiting > 0 && taken == 0;
    }
    if (waiting == 0) _taking = false;
    final saidPieces = int.tryParse(_pieces.text.trim()) ?? 0;
    final saidScrap = int.tryParse(_scrapPieces.text.trim()) ?? 0;
    final takeN = int.tryParse(_takeCount.text.trim()) ?? 0;
    final sendLabel = _sending
        ? 'Sending…'
        : lots == null
        ? 'Send report'
        : _taking
        ? 'Take $takeN'
        : saidPieces > 0
        ? 'Send $saidPieces ${widget.next.isEmpty ? 'on' : 'to ${widget.next}'}'
              '${saidScrap > 0 ? ', scrap $saidScrap' : ''}'
        : saidScrap > 0
        ? 'Scrap $saidScrap'
        : 'Send report';
    // Figma Mumbai, "Pieces at many steps": the step's name on top, and
    // under it where its pieces stand.
    final narrowSub = finished
        ? 'Done · ${formatIndianNumber(doneHere)} of ${formatIndianNumber(came)}'
        : _taking && widget.previous.isNotEmpty
        ? 'From ${widget.previous}'
        : widget.option.isNotEmpty
        ? 'On ${widget.option}'
        : '';
    void send() => _taking
        ? _sendTake(waiting, pass)
        : _send(here, pass, lots: lots != null);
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
          const SingleActivator(LogicalKeyboardKey.enter, control: true): send,
          const SingleActivator(LogicalKeyboardKey.enter, meta: true): send,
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
                              ? widget.stageName
                              : 'Report on ${widget.stageName}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: SoftErpTheme.textPrimary,
                          ),
                        ),
                        if (!widget.narrow || narrowSub.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            key: const ValueKey<String>('node_report_sub'),
                            widget.narrow
                                ? narrowSub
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
                    if (lots != null && !finished)
                      _counts(came, doneHere, taken, waiting)
                    else if (scrapHere > 0 || scrapMgHere > 0)
                      _scrapLine(scrapHere, scrapMgHere),
                    if (finished || widget.onNote != null) ...[
                      if (lots != null) ..._days(lots, pass),
                    ] else ...[
                      _form(
                        canReport,
                        why,
                        came,
                        cameWeight,
                        lots: lots != null,
                        waiting: waiting,
                        here: here,
                      ),
                      if (lots != null) ..._days(lots, pass),
                    ],
                    ..._history(),
                  ],
                ),
              ),
            ),
            if (widget.onNote != null)
              Padding(
                padding: widget.narrow
                    ? const EdgeInsets.fromLTRB(14, 0, 14, 14)
                    : const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: SizedBox(
                  height: widget.narrow ? 48 : 52,
                  child: OutlinedButton.icon(
                    key: const ValueKey<String>('node_report_add_note'),
                    onPressed: job == null || job.isClosed
                        ? null
                        : widget.onNote,
                    icon: const Icon(Icons.sticky_note_2_outlined),
                    label: const Text(
                      'Add a note',
                      style: TextStyle(fontSize: 16),
                    ),
                  ),
                ),
              )
            else if (!finished)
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
                      onPressed: canReport && !_sending ? send : null,
                      child: Text(
                        sendLabel,
                        textAlign: TextAlign.center,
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

  Widget _form(
    bool canReport,
    String why,
    int came,
    int? cameWeight, {
    bool lots = false,
    int waiting = 0,
    int here = 0,
  }) {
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
          if (lots) ...[
            if (waiting > 0) ...[
              SegmentedButton<bool>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                segments: const [
                  ButtonSegment<bool>(
                    value: true,
                    label: Text(
                      'Take',
                      key: ValueKey<String>('node_report_take_mode'),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(fontSize: 15),
                    ),
                  ),
                  ButtonSegment<bool>(
                    value: false,
                    label: Text(
                      'Done',
                      key: ValueKey<String>('node_report_done_mode'),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(fontSize: 15),
                    ),
                  ),
                ],
                selected: {_taking},
                onSelectionChanged: canReport
                    ? (picked) => setState(() {
                        _taking = picked.first;
                        _piecesError = null;
                      })
                    : null,
              ),
              const SizedBox(height: 18),
            ],
            if (_taking) ...[
              Text('Take', style: _label),
              const SizedBox(height: 8),
              _stepper(
                const ValueKey<String>('node_report_take'),
                _takeCount,
                canReport,
                waiting,
                field,
              ),
            ],
          ] else ...[
            Text('${widget.stageName} is', style: _label),
            const SizedBox(height: 8),
            SegmentedButton<NodeReportState>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              segments: [
                for (final state in NodeReportState.values)
                  ButtonSegment<NodeReportState>(
                    value: state,
                    label: Text(
                      widget.narrow && state == NodeReportState.working
                          ? 'Working'
                          : state.label,
                      key: ValueKey<String>('node_report_state_${state.wire}'),
                      maxLines: 1,
                      softWrap: false,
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
          ],
          if (!(lots && _taking)) ...[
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
                      Text(lots ? 'Done now' : 'Pieces', style: _label),
                      const SizedBox(height: 8),
                      TextField(
                        key: const ValueKey<String>('node_report_pieces'),
                        controller: _pieces,
                        enabled: canReport,
                        autofocus: canReport && !widget.narrow,
                        textAlign: TextAlign.center,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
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
            if (lots) ...[
              const SizedBox(height: 18),
              Text('Scrap here', style: _label),
              const SizedBox(height: 8),
              Flex(
                direction: narrow ? Axis.vertical : Axis.horizontal,
                crossAxisAlignment: narrow
                    ? CrossAxisAlignment.stretch
                    : CrossAxisAlignment.start,
                children: [
                  _cell(narrow, _scrapStepper(canReport, here, field)),
                  SizedBox(width: narrow ? 0 : 12, height: narrow ? 10 : 0),
                  _cell(
                    narrow,
                    TextField(
                      key: const ValueKey<String>('node_report_scrap_weight'),
                      controller: _scrapWeight,
                      enabled: canReport,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      style: const TextStyle(fontSize: 16),
                      onChanged: (_) => setState(() {}),
                      decoration: field.copyWith(
                        errorText: _scrapWeightError,
                        hintText: 'Weight',
                        suffixIcon: const Padding(
                          padding: EdgeInsets.only(right: 14),
                          child: Text('kg', style: TextStyle(fontSize: 15)),
                        ),
                        suffixIconConstraints: const BoxConstraints(),
                      ),
                    ),
                  ),
                ],
              ),
            ],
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
            Text(_photos.length > 1 ? 'Photos' : 'Photo', style: _label),
            const SizedBox(height: 8),
            _photoRow(canReport),
          ],
        ],
      ),
    );
    if (canReport) return form;
    return Tooltip(message: why, child: form);
  }

  /// "Scrap 3 · 1.2 kg".
  static String _scrapSaid(int pieces, int mg) => [
    pieces > 0 ? 'Scrap ${formatIndianNumber(pieces)}' : 'Scrap',
    if (mg > 0) kilogramsText(mg),
  ].join(pieces > 0 ? ' · ' : ' ');

  /// The scrap of a step whose pieces have all gone on.
  Widget _scrapLine(int pieces, int mg) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Container(
        key: const ValueKey<String>('node_report_count_scrap'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: SoftErpTheme.sectionSurface,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          _scrapSaid(pieces, mg),
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: SoftErpTheme.textSecondary,
          ),
        ),
      ),
    ),
  );

  /// Pieces scrapped here: − and + either side, "pcs" after the count.
  Widget _scrapStepper(bool open, int here, InputDecoration field) {
    final n = int.tryParse(_scrapPieces.text.trim()) ?? 0;
    return TextField(
      key: const ValueKey<String>('node_report_scrap_pieces'),
      controller: _scrapPieces,
      enabled: open,
      textAlign: TextAlign.center,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      style: const TextStyle(fontSize: 16),
      onChanged: (_) => setState(() {}),
      decoration: field.copyWith(
        errorText: _scrapPiecesError,
        suffixText: 'pcs',
        prefixIcon: IconButton(
          key: const ValueKey<String>('node_report_scrap_less'),
          tooltip: 'One less',
          onPressed: open && n > 0
              ? () => setState(() => _scrapPieces.text = '${n - 1}')
              : null,
          icon: const Icon(Icons.remove_rounded),
        ),
        suffixIcon: IconButton(
          key: const ValueKey<String>('node_report_scrap_more'),
          tooltip: 'One more',
          onPressed: open && n < here
              ? () => setState(() => _scrapPieces.text = '${n + 1}')
              : null,
          icon: const Icon(Icons.add_rounded),
        ),
      ),
    );
  }

  /// A count with − and + either side, at most [most].
  Widget _stepper(
    Key key,
    TextEditingController count,
    bool open,
    int most,
    InputDecoration field,
  ) {
    final n = int.tryParse(count.text.trim()) ?? 0;
    return TextField(
      key: key,
      controller: count,
      enabled: open,
      textAlign: TextAlign.center,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      style: const TextStyle(fontSize: 16),
      onChanged: (_) => setState(() {}),
      decoration: field.copyWith(
        errorText: _piecesError,
        prefixIcon: IconButton(
          tooltip: 'One less',
          onPressed: open && n > 1
              ? () => setState(() => count.text = '${n - 1}')
              : null,
          icon: const Icon(Icons.remove_rounded),
        ),
        suffixIcon: IconButton(
          tooltip: 'One more',
          onPressed: open && n < most
              ? () => setState(() => count.text = '${n + 1}')
              : null,
          icon: const Icon(Icons.add_rounded),
        ),
      ),
    );
  }

  /// What came, what is done, taken and waiting at this stage.
  Widget _counts(int came, int done, int taken, int waiting) {
    Widget chip(String key, String text, Color ink, Color fill) => Container(
      key: ValueKey<String>('node_report_count_$key'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: ink),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          if (_taking) ...[
            chip(
              'waiting',
              'Waiting ${formatIndianNumber(waiting)}',
              SoftErpTheme.warningText,
              SoftErpTheme.warningBg,
            ),
            chip(
              'taken',
              'Taken ${formatIndianNumber(taken)}',
              SoftErpTheme.accent,
              SoftErpTheme.accentSurface,
            ),
            chip(
              'done',
              'Done ${formatIndianNumber(done)}',
              SoftErpTheme.textSecondary,
              SoftErpTheme.sectionSurface,
            ),
          ] else ...[
            chip(
              'came',
              'Came ${formatIndianNumber(came)}',
              SoftErpTheme.textSecondary,
              SoftErpTheme.sectionSurface,
            ),
            chip(
              'done',
              'Done ${formatIndianNumber(done)}',
              SoftErpTheme.successText,
              SoftErpTheme.successBg,
            ),
            if (taken > 0)
              chip(
                'here',
                'Here ${formatIndianNumber(taken)}',
                SoftErpTheme.accent,
                SoftErpTheme.accentSurface,
              ),
            if (waiting > 0)
              chip(
                'waiting',
                'Waiting ${formatIndianNumber(waiting)}',
                SoftErpTheme.warningText,
                SoftErpTheme.warningBg,
              ),
          ],
          if (_scrapNow.$1 > 0 || _scrapNow.$2 > 0)
            chip(
              'scrap',
              _scrapSaid(_scrapNow.$1, _scrapNow.$2),
              SoftErpTheme.textSecondary,
              SoftErpTheme.sectionSurface,
            ),
        ],
      ),
    );
  }

  /// The days of this stage (owner, 2026-12-28): each day's pieces as
  /// squares, then who did how many on which date. Not a graph.
  List<Widget> _days(JobLots lots, int pass) {
    final mine = [
      for (final one in lots.finished)
        if (one.nodeKey == widget.nodeKey && one.pass == pass) one,
    ];
    if (mine.isEmpty) return const <Widget>[];
    final days = <DateTime, int>{};
    final said = <(DateTime, String), int>{};
    for (final one in mine) {
      final at = DateTime.tryParse(one.occurredAt)?.toLocal();
      if (at == null) continue;
      final day = DateTime(at.year, at.month, at.day);
      days[day] = (days[day] ?? 0) + one.pieces;
      said[(day, one.by)] = (said[(day, one.by)] ?? 0) + one.pieces;
    }
    if (days.isEmpty) return const <Widget>[];
    final most = days.values.fold(0, math.max);
    // One square a piece; a day over 100 pieces is 100 squares at most.
    final each = most <= 100 ? 1 : (most / 100).ceil();
    final date = MaterialLocalizations.of(context);
    final order = days.keys.toList()..sort();
    return [
      const SizedBox(height: 18),
      Text(
        each == 1 ? '1 square = 1 pc' : '1 square = $each pcs',
        key: const ValueKey<String>('node_report_days_scale'),
        style: _label,
      ),
      const SizedBox(height: 10),
      for (final day in order) ...[
        Text(
          '${date.formatShortMonthDay(day)} · ${_piecesSaid(days[day]!)}',
          key: ValueKey<String>('node_report_day_${day.month}_${day.day}'),
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 3,
          runSpacing: 3,
          children: [
            for (var i = 0; i < (days[day]! / each).ceil(); i++)
              Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: SoftErpTheme.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
      ],
      Divider(color: SoftErpTheme.border, height: 18),
      for (final day in order)
        for (final entry in said.entries.where((e) => e.key.$1 == day))
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              [
                '${formatIndianNumber(entry.value)} done on '
                    '${date.formatShortMonthDay(day)}',
                if (entry.key.$2.isNotEmpty) entry.key.$2,
              ].join(' · '),
              style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
            ),
          ),
    ];
  }

  /// One of pieces and weight: side by side on the desktop, one above the
  /// other on the phone.
  static Widget _cell(bool narrow, Widget child) =>
      narrow ? child : Expanded(child: child);

  /// The photos on the report so far, each with × to take it off, and the
  /// tile that adds more.
  Widget _photoRow(bool canReport) {
    final open = canReport && !_sending;
    final size = _photos.isEmpty ? 88.0 : 64.0;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < _photos.length; i++)
          SizedBox(
            key: ValueKey<String>('node_report_photo_$i'),
            width: size,
            height: size,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.memory(_photos[i].bytes, fit: BoxFit.cover),
                  ),
                ),
                if (open)
                  Positioned(
                    top: -6,
                    right: -6,
                    child: Tooltip(
                      message: 'Take this photo off',
                      child: Material(
                        color: SoftErpTheme.textPrimary,
                        shape: const CircleBorder(),
                        child: InkWell(
                          key: ValueKey<String>('node_report_photo_off_$i'),
                          customBorder: const CircleBorder(),
                          onTap: () => setState(() => _photos.removeAt(i)),
                          child: Padding(
                            padding: const EdgeInsets.all(3),
                            child: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: SoftErpTheme.cardSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey<String>('node_report_photo'),
            borderRadius: BorderRadius.circular(12),
            onTap: open ? _addPhotos : null,
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: SoftErpTheme.accentSurface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: SoftErpTheme.accent.withAlpha(120)),
              ),
              child: _photos.isEmpty
                  ? Column(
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
                    )
                  : Icon(Icons.add_rounded, color: SoftErpTheme.accent),
            ),
          ),
        ),
      ],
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
    final isScrap = _isScrap(log);
    final note = isScrap
        ? ''
        : '${payload[isNote ? 'text' : 'note'] ?? ''}'.trim();
    final listed = payload['photoKeys'];
    final photoKeys = <String>[
      if (listed is List)
        for (final one in listed)
          if ('$one'.trim().isNotEmpty) '$one'.trim(),
    ];
    final single = '${payload['photoKey'] ?? ''}'.trim();
    if (photoKeys.isEmpty && single.isNotEmpty) photoKeys.add(single);
    final from = payload['source'] == 'phone' ? 'phone' : 'desktop';
    final fetch = widget.fetch;
    return Padding(
      key: ValueKey<String>('node_report_entry_${log.id}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isScrap
                ? Icons.delete_outline_rounded
                : isNote
                ? Icons.sticky_note_2_outlined
                : payload['state'] == 'done'
                ? Icons.check_circle_outline_rounded
                : Icons.history_rounded,
            size: 20,
            color: isScrap
                ? SoftErpTheme.textSecondary
                : isNote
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
                  isScrap
                      ? _scrapEntryLine(log)
                      : isNote
                      ? 'Note'
                      : nodeReportLine(payload),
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
                    if (!isNote && !isScrap) from,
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
                if (photoKeys.isNotEmpty && fetch != null) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final photoKey in photoKeys)
                        FutureBuilder<Uint8List?>(
                          future: _fetched.putIfAbsent(photoKey, () async {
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
                                width: photoKeys.length == 1 ? 120 : 72,
                                height: photoKeys.length == 1 ? 90 : 72,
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
