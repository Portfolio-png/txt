import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../units/domain/mass.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/journal_pipeline.dart';
import '../../../process_routes/domain/pipeline_graph.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'conveyor_belt.dart';
import 'job_pipeline.dart';
import 'node_report_panel.dart';
import 'pipeline_across.dart';
import 'pipeline_journal.dart';

/// One order on its pipeline, as version 1 follows it (doc 22, "Version 1";
/// the owner's Figma, "2 · One order on the pipeline"): the line of nodes
/// with what each is now — done, now, time up, still to come — the option
/// a node was done with stuck under it and the others gone, and what
/// happened, by whom, at the right.
///
/// An order whose pipeline is not one straight line, or that has none, is
/// shown as it always was ([JobPipelineView]).
/// A stage of an order picked to report on: where its pieces are (the
/// option taken, for a stage with options) and how it is named.
class JournalNodeAt {
  const JournalNodeAt({
    required this.nodeKey,
    required this.stageName,
    this.option = '',
    this.idle = '',
    this.next = '',
    this.previous = '',
  });

  /// The step its done pieces go on to, "Milling"; empty when not known.
  final String next;

  /// The step its pieces come from, "Turning"; empty for the first.
  final String previous;

  /// Why nothing can be reported on it yet ("No pieces here yet"); empty
  /// when its pieces are there or have been.
  final String idle;

  final String nodeKey;

  /// "Turning".
  final String stageName;

  /// The option taken at it, "Traub"; empty for a stage with none.
  final String option;
}

/// How an order's line is laid out on a phone (owner's sketch, 2026-12-27;
/// Figma Mumbai 23–26).
enum JournalLayout {
  /// The drawn line of node cards, top to bottom (the desktop).
  line,

  /// The manager's phone: the nodes down the left as stations of a conveyor
  /// seen from above (owner, 2026-12-28), with their names, and a panel
  /// beside them that points at the node picked ([JobJournal.railPanel]).
  rail,

  /// The owner's phone: the nodes across in circles, a card for the node
  /// picked (the one that is now, at first) and what happened under it.
  across,

  /// An order's card on either phone (Figma Mumbai, "Mini · on the phone's
  /// order card"): the conveyor small and left to right, a crate before a
  /// step pieces wait at, an empty spot where it ends. Nothing to tap.
  mini,
}

/// What the manager's panel shows for the node [at]. A report said Done
/// moves its pieces on by itself: the server does it with the report.
typedef JournalRailPanel = Widget Function(JournalNodeAt at);

class JobJournal extends StatefulWidget {
  const JobJournal({
    super.key,
    required this.job,
    this.compact = false,
    this.onReport,
    this.reporting,
    this.readOnly = false,
    this.onNote,
    this.layout = JournalLayout.line,
    this.railPanel,
    this.railPanelHeight = 740,
  });

  /// How tall the panel beside the rail is at least: the manager's report
  /// form needs 740; the owner's read of a step less.
  final double railPanelHeight;

  final WorkOrderRecord job;

  final JournalLayout layout;

  /// In [JournalLayout.rail]: the panel beside a node its pieces reached
  /// (the manager's report). The node's card is shown when null.
  final JournalRailPanel? railPanel;

  /// Shown, never changed: no picks, no Mark done. The owner's phone
  /// (skill cnc-owner-manager §0.5) makes no entries.
  final bool readOnly;

  /// A note is added on a stage its pieces reached; each such stage gets
  /// "Add a note" under it. No button when null.
  final ValueChanged<JournalNodeAt>? onNote;

  /// In the short row: a stage its pieces reached is clicked (or Enter on
  /// it), to report on it. Stages cannot be clicked when null.
  final ValueChanged<JournalNodeAt>? onReport;

  /// The stage whose report is open, drawn with a ring.
  final String? reporting;

  /// One short row of capsules, one per node, coloured by where the order
  /// is, with the node's action under it and the last thing that happened:
  /// what an order's Parts tab shows for each part. Reached by Tab and Enter,
  /// where the drawn line is not.
  final bool compact;

  /// Narrower than this (a phone), what happened goes under the line, not
  /// beside it: 340 for what happened plus a node card with room around it.
  static const double besideWidth = 720;

  @override
  State<JobJournal> createState() => _JobJournalState();
}

/// What one node of an order is now.
class _NodeNow {
  const _NodeNow({
    required this.look,
    required this.sub,
    this.subIcon,
    this.picked,
    this.bubbleLook = JournalBubbleLook.picked,
    this.bubbleTime = '',
    this.choices = false,
    this.finish,
    this.finishWhy,
    this.at,
  });

  /// Where its pieces are or were, to report on; null when none reached it.
  final String? at;

  final JournalLook look;
  final String sub;
  final IconData? subIcon;

  /// The option it was done with, or is being done with.
  final JournalOption? picked;
  final JournalBubbleLook bubbleLook;
  final String bubbleTime;

  /// Its options are to be picked from now.
  final bool choices;

  /// Marks it done; null when it cannot be now ([finishWhy] says why).
  final VoidCallback? finish;
  final String? finishWhy;
}

/// The graphs read, per service (a test's service has its own).
final Expando<Map<String, Future<PipelineGraph?>>> _graphs =
    Expando<Map<String, Future<PipelineGraph?>>>('pipeline graphs');

class _JobJournalState extends State<JobJournal> {
  List<JournalStep>? _steps;
  bool _loading = true;
  List<WorkOrderLog> _log = const <WorkOrderLog>[];
  bool _busy = false;

  /// The node picked on the rail or across; the one that is now when null.
  String? _chosen;

  WorkOrderRecord get _job => widget.job;

  @override
  void initState() {
    super.initState();
    _loadGraph();
    if (widget.layout != JournalLayout.mini) _loadLog();
  }

  @override
  void didUpdateWidget(covariant JobJournal old) {
    super.didUpdateWidget(old);
    if (old.job.id != _job.id ||
        old.job.pipelineVersion != _job.pipelineVersion ||
        old.job.pipelineId != _job.pipelineId) {
      _loadGraph();
    }
    if (!identical(old.job, _job) && widget.layout != JournalLayout.mini) {
      _loadLog();
    }
  }

  Future<void> _loadGraph() async {
    final id = _job.pipelineId;
    final version = _job.pipelineVersion;
    if (id == null || version == null) {
      setState(() {
        _steps = null;
        _loading = false;
      });
      return;
    }
    setState(() => _loading = true);
    // A published version never changes: each is read once per service,
    // so a list of order cards does not ask for the same one again.
    final service = context.read<ProcessRouteService>();
    final cache = _graphs[service] ??= <String, Future<PipelineGraph?>>{};
    final key = '$id@$version';
    final asked = cache[key] ??= service
        .pipelineGraph(id, version: '$version')
        .then<PipelineGraph?>((graph) => graph, onError: (_) => null);
    final graph = await asked;
    if (graph == null) cache.remove(key);
    if (!mounted) return;
    setState(() {
      _steps = graph == null ? null : JournalPipeline.read(graph);
      _loading = false;
    });
  }

  Future<void> _loadLog() async {
    final read = await context.read<WorkOrdersProvider>().fetchWithLog(_job.id);
    if (!mounted || read == null) return;
    setState(() => _log = read.logs);
  }

  Future<void> _act(
    Future<WorkOrderRecord?> Function(WorkOrdersProvider) to,
  ) async {
    if (_busy) return;
    final jobs = context.read<WorkOrdersProvider>();
    setState(() => _busy = true);
    final after = await to(jobs);
    if (!mounted) return;
    setState(() => _busy = false);
    if (after == null) {
      showAppToast(
        context,
        jobs.errorMessage ?? 'That was not saved.',
        kind: AppToastKind.error,
      );
    }
  }

  // -- times ----------------------------------------------------------------

  static DateTime? _at(String? stamp) =>
      DateTime.tryParse(stamp ?? '')?.toLocal();

  String _day(DateTime at) =>
      MaterialLocalizations.of(context).formatShortMonthDay(at);

  String _clock(DateTime at) =>
      TimeOfDay.fromDateTime(at).format(context).toLowerCase();

  /// "till 4:30 pm" today, "till 24 Dec" on another day.
  String _till(DateTime at) {
    final now = DateTime.now();
    final today =
        at.year == now.year && at.month == now.month && at.day == now.day;
    return 'till ${today ? _clock(at) : _day(at)}';
  }

  // -- where the pieces are -------------------------------------------------

  /// When pieces last came to [key], kept as lots.
  DateTime? _cameAt(JobLots lots, String key) {
    for (final move in lots.moves) {
      if (move.to == key && !move.takesBack && move.standing > 0) {
        return _at(move.occurredAt);
      }
    }
    return null;
  }

  /// When pieces last left [key], kept as lots.
  DateTime? _leftAt(JobLots lots, String key) {
    for (final move in lots.moves) {
      if (move.from == key && !move.takesBack && move.standing > 0) {
        return _at(move.occurredAt);
      }
    }
    return null;
  }

  bool _visited(JobLots lots, String key) =>
      lots.visits.any((visit) => visit.nodeKey == key && visit.came > 0);

  /// A node being done now: time up once its time is over.
  (JournalLook, String) _running(DateTime? since, int? seconds) {
    if (since != null && seconds != null) {
      final due = since.add(Duration(seconds: seconds));
      if (DateTime.now().isAfter(due)) return (JournalLook.timeUp, 'Time up');
    }
    return (JournalLook.now, 'Now');
  }

  /// Pieces that have gone through [key] on every pass, done.
  int _passed(JobLots lots, String key) => lots.visits
      .where((visit) => visit.nodeKey == key)
      .fold(0, (sum, visit) => sum + visit.done);

  /// A step some pieces have gone through while more are still to come.
  _NodeNow _partly(JobLots lots, String key, {JournalOption? picked}) =>
      _NodeNow(
        look: JournalLook.waiting,
        sub: '${_passed(lots, key)} done · more to come',
        picked: picked,
        at: key,
      );

  _NodeNow _onLots(JobLots lots, JournalStep step, {bool moreToCome = false}) {
    final closed = _job.isClosed;
    VoidCallback? finishOf(String key) {
      final free = lots.freeAt(key);
      if (closed || free <= 0) return null;
      return () => _act(
        (jobs) =>
            jobs.moveLots(_job.id, FinishPieces(nodeKey: key, pieces: free)),
      );
    }

    if (!step.hasOptions) {
      if (lots.piecesAll(step.key) > 0) {
        final (look, sub) = _running(
          _cameAt(lots, step.key),
          step.notifyAfterS,
        );
        return _NodeNow(
          look: look,
          sub: sub,
          finish: finishOf(step.key),
          finishWhy: 'Its pieces are on a machine',
          at: step.key,
        );
      }
      if (_visited(lots, step.key)) {
        if (moreToCome) return _partly(lots, step.key);
        final left = _leftAt(lots, step.key);
        return _NodeNow(
          look: JournalLook.done,
          sub: left == null ? 'Done' : 'Done · ${_day(left)}',
          at: step.key,
        );
      }
      return _waiting(step);
    }

    if (lots.piecesAll(step.key) > 0) {
      return const _NodeNow(
        look: JournalLook.now,
        sub: 'Pick one',
        choices: true,
      );
    }
    final picked = step.options
        .where((option) => _visited(lots, option.key))
        .firstOrNull;
    if (picked == null) return _waiting(step);
    if (lots.piecesAll(picked.key) > 0) {
      final since = _cameAt(lots, picked.key);
      final (look, sub) = _running(since, picked.notifyAfterS);
      final due = since == null || picked.notifyAfterS == null
          ? null
          : since.add(Duration(seconds: picked.notifyAfterS!));
      return _NodeNow(
        look: look,
        sub: sub,
        picked: picked,
        bubbleLook: look == JournalLook.timeUp
            ? JournalBubbleLook.timeUp
            : JournalBubbleLook.now,
        bubbleTime: look == JournalLook.timeUp
            ? 'time up'
            : due == null
            ? ''
            : _till(due),
        finish: finishOf(picked.key),
        finishWhy: 'Its pieces are on a machine',
        at: picked.key,
      );
    }
    if (moreToCome) return _partly(lots, picked.key, picked: picked);
    final left = _leftAt(lots, picked.key);
    return _NodeNow(
      look: JournalLook.done,
      sub: left == null ? 'Done' : 'Done · ${_day(left)}',
      picked: picked,
      bubbleTime: left == null ? '' : _day(left),
      at: picked.key,
    );
  }

  _NodeNow _onStages(JournalStep step, List<JobStage> going) {
    final stage = going.where((one) => one.nodeKey == step.key).firstOrNull;
    if (stage == null) return _waiting(step);
    if (stage.isSkipped) {
      return const _NodeNow(look: JournalLook.waiting, sub: 'Left out');
    }
    if (stage.isCurrent) {
      final (look, sub) = _running(_at(stage.startedAt), step.notifyAfterS);
      return _NodeNow(
        look: look,
        sub: sub,
        finish: _job.isClosed
            ? null
            : () => _act((jobs) => jobs.moveToStage(_job.id, stage.seq + 1)),
        at: step.key,
      );
    }
    if (stage.isDone) {
      final done = _at(stage.completedAt);
      return _NodeNow(
        look: JournalLook.done,
        sub: done == null ? 'Done' : 'Done · ${_day(done)}',
        at: step.key,
      );
    }
    return _waiting(step);
  }

  _NodeNow _waiting(JournalStep step) => _NodeNow(
    look: JournalLook.waiting,
    sub: step.hasOptions ? 'Pick one' : journalTime(step.notifyAfterS),
    subIcon: step.hasOptions || step.notifyAfterS == null
        ? null
        : Icons.schedule_rounded,
  );

  // -- drawing ---------------------------------------------------------------

  Widget _node(JournalStep step, _NodeNow now) {
    final card = JournalCard(
      key: ValueKey<String>('job_journal_node_${step.key}'),
      name: step.name,
      icon: journalIcon(step),
      sub: now.sub,
      subIcon: now.subIcon,
      subAccent: now.choices,
      look: now.look,
      bottomRoom: now.picked == null ? 0 : 14,
    );
    final picked = now.picked;
    final Widget drawn = picked == null
        ? card
        : Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.bottomCenter,
            children: [
              Padding(padding: const EdgeInsets.only(bottom: 18), child: card),
              JournalBubble(
                key: ValueKey<String>('job_journal_picked_${picked.key}'),
                name: picked.name,
                time: now.bubbleTime,
                look: now.bubbleLook,
              ),
            ],
          );
    final readOnly = widget.readOnly;
    final actions = <Widget>[
      if (now.choices)
        for (final (i, option) in step.options.indexed)
          JournalBubble(
            key: ValueKey<String>('job_journal_pick_${option.key}'),
            name: option.name,
            time: journalTime(option.notifyAfterS),
            onTap: readOnly || _busy || _job.isClosed
                ? null
                : () => _pick(step, i),
          ),
      if (now.look == JournalLook.now || now.look == JournalLook.timeUp)
        if (!now.choices && !readOnly)
          Tooltip(
            message: now.finish == null ? (now.finishWhy ?? '') : '',
            child: FilledButton.icon(
              key: ValueKey<String>('job_journal_done_${step.key}'),
              onPressed: _busy ? null : now.finish,
              icon: const Icon(Icons.check_rounded, size: 18),
              label: Text(
                'Mark ${step.name} done',
                style: const TextStyle(fontSize: 15),
              ),
            ),
          ),
    ];
    final said = readOnly ? _saidOn(step, now) : null;
    final onNote = widget.onNote;
    final notes = _notesOn(step, now);
    return Column(
      children: [
        drawn,
        if (said != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              said,
              key: ValueKey<String>('job_journal_said_${step.key}'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: SoftErpTheme.textSecondary,
              ),
            ),
          ),
        if (notes > 0 || (onNote != null && now.at != null))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (notes > 0)
                  Container(
                    key: ValueKey<String>('job_journal_notes_${step.key}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: SoftErpTheme.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      notes == 1 ? '1 note' : '$notes notes',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.accentInk,
                      ),
                    ),
                  ),
                if (onNote != null && now.at != null)
                  OutlinedButton.icon(
                    key: ValueKey<String>('job_journal_note_${step.key}'),
                    onPressed: () => onNote(
                      JournalNodeAt(
                        nodeKey: now.at!,
                        stageName: step.name,
                        option: now.picked?.name ?? '',
                      ),
                    ),
                    icon: const Icon(Icons.sticky_note_2_outlined, size: 18),
                    label: const Text(
                      'Add a note',
                      style: TextStyle(fontSize: 15),
                    ),
                  ),
              ],
            ),
          ),
        if (actions.isNotEmpty) ...[
          if (now.choices)
            JournalBubbles(bubbles: actions)
          else
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(spacing: 8, runSpacing: 8, children: actions),
            ),
        ] else if (step.hasOptions && now.picked == null)
          Opacity(
            opacity: 0.6,
            child: JournalBubbles(
              bubbles: [
                for (final option in step.options)
                  JournalBubble(
                    name: option.name,
                    time: journalTime(option.notifyAfterS),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// The keys [step] is told by in what happened: itself and its options.
  /// The scrap at [step] (owner, 2026-12-30: there is scrap at every
  /// stage): "3 scrap · 1.2 kg", or null when none.
  String? _scrapAt(JournalStep step) {
    final keys = _keysOf(step);
    final pieces = (_job.lots?.scrapped ?? const <LotPlace>[])
        .where((one) => keys.contains(one.nodeKey))
        .fold(0, (sum, one) => sum + one.pieces);
    final stageIds = {
      for (final one in _job.stages)
        if (keys.contains(one.nodeKey)) one.stageId,
    };
    final mg = ScrapEntry.totalMg(
      _job.scrap.where((one) => stageIds.contains(one.stageId)),
    );
    if (pieces <= 0 && mg <= 0) return null;
    return [
      if (pieces > 0) '${formatIndianNumber(pieces)} scrap' else 'scrap',
      if (mg > 0) kilogramsText(mg),
    ].join(pieces > 0 ? ' · ' : ' ');
  }

  Set<String> _keysOf(JournalStep step) => {
    step.key,
    for (final option in step.options) option.key,
  };

  /// Who last reported on [step] and when, with what they said of it:
  /// "Done by Anil · 23 Dec, 10:20 am · 10 pcs · 52 kg". Null when no one
  /// has.
  String? _saidOn(JournalStep step, _NodeNow now) {
    final keys = _keysOf(step);
    for (final log in _log) {
      if (log.eventType != 'node_reported') continue;
      if (!keys.contains('${log.payload['nodeKey']}')) continue;
      final at = _at('${log.payload['occurredAt'] ?? log.createdAt}');
      final line = nodeReportLine(log.payload);
      final by = log.actorName.isEmpty ? '' : ' by ${log.actorName}';
      final head = line.split(' · ');
      return [
        '${head.first}$by',
        if (at != null) '${_day(at)}, ${_clock(at)}',
        ...head.skip(1),
      ].join(' · ');
    }
    return null;
  }

  /// How many notes the owner left on [step].
  int _notesOn(JournalStep step, _NodeNow now) {
    final keys = _keysOf(step);
    return _log
        .where(
          (log) =>
              log.eventType == 'node_noted' &&
              keys.contains('${log.payload['nodeKey']}'),
        )
        .length;
  }

  /// Every piece waiting at [step] goes the way of its option [i].
  void _pick(JournalStep step, int i) {
    final lots = _job.lots;
    if (lots == null) return;
    final pieces = lots.piecesAt(step.key);
    _act(
      (jobs) => jobs.moveLots(
        _job.id,
        DividePieces(
          nodeKey: step.key,
          ways: [
            for (var n = 0; n < step.options.length; n += 1)
              n == i ? pieces : 0,
          ],
        ),
      ),
    );
  }

  /// A node's name for what happened: an option said with its node.
  Map<String, String> _titles(List<JournalStep> steps) => {
    for (final step in steps) ...{
      step.key: step.name,
      for (final option in step.options)
        option.key: JournalPipeline.optionTitle(step, option),
    },
  };

  /// What [log] says, drawn as a title, a line, its icon and colour; null
  /// for what is not shown.
  (String, String, IconData, Color)? _eventOf(
    WorkOrderLog log,
    Map<String, String> titles,
    Map<int, String> stageNodes,
  ) {
    final by = log.actorName.isEmpty ? '' : ' by ${log.actorName}';
    final payload = log.payload;
    return switch (log.eventType) {
      'created' => (
        'Order came in',
        [
          _job.clientName,
          _job.itemName,
        ].where((one) => one.isNotEmpty).join(' · '),
        Icons.bolt_rounded,
        SoftErpTheme.textSecondary,
      ),
      'pieces_finished' => (
        titles['${payload['from']}'] ?? log.note,
        'Done$by',
        Icons.check_rounded,
        SoftErpTheme.successText,
      ),
      'lot_decided' => (
        titles['${payload['from']}'] ?? log.note,
        '${_wayTaken(payload)} picked$by',
        Icons.call_split_rounded,
        SoftErpTheme.accent,
      ),
      'stage_entered' => (
        titles[stageNodes[(payload['seq'] as num?)?.toInt()]] ?? log.note,
        'Started$by',
        Icons.schedule_rounded,
        SoftErpTheme.accent,
      ),
      'stage_exited' => (
        titles[stageNodes[(payload['seq'] as num?)?.toInt()]] ?? log.note,
        'Left$by',
        Icons.check_rounded,
        SoftErpTheme.successText,
      ),
      'node_reported' => (
        titles['${payload['nodeKey']}'] ?? log.note,
        '${nodeReportLine(payload)}$by'
            '${payload['source'] == 'phone' ? ' (phone)' : ''}',
        payload['state'] == 'done'
            ? Icons.check_circle_outline_rounded
            : Icons.edit_note_rounded,
        payload['state'] == 'done'
            ? SoftErpTheme.successText
            : SoftErpTheme.accent,
      ),
      'node_noted' => (
        titles['${payload['nodeKey']}'] ?? log.note,
        'Note$by: ${payload['text'] ?? ''}',
        Icons.sticky_note_2_outlined,
        SoftErpTheme.accent,
      ),
      'move_taken_back' => (
        titles['${payload['to']}'] ?? log.note,
        'Taken back$by',
        Icons.undo_rounded,
        SoftErpTheme.warningText,
      ),
      // Scrap at every step (owner, 2026-12-30): the pieces thrown out, and
      // the kg weighed, each said where it happened.
      'pieces_scrapped' => (
        titles['${payload['from']}'] ?? log.note,
        '${formatIndianNumber((payload['pieces'] as num?)?.toInt() ?? 0)} '
            'scrapped$by',
        Icons.delete_outline_rounded,
        SoftErpTheme.textSecondary,
      ),
      'scrap_logged' || 'scrap_cancelled' => (
        titles[_nodeOfStage(payload['stageId'])] ??
            (log.note.isEmpty ? 'Scrap' : log.note),
        '${kilogramsText((payload['weightMg'] as num?)?.toInt() ?? 0)} scrap'
            '${log.eventType == 'scrap_cancelled' ? ' taken back' : ''}$by',
        log.eventType == 'scrap_cancelled'
            ? Icons.undo_rounded
            : Icons.delete_outline_rounded,
        SoftErpTheme.textSecondary,
      ),
      _ => null,
    };
  }

  /// The node a stage id stands for on this order's pipeline, or null.
  String? _nodeOfStage(Object? stageId) {
    final id = stageId is num ? stageId.toInt() : int.tryParse('$stageId');
    if (id == null) return null;
    for (final stage in _job.stages) {
      if (stage.stageId == id) return stage.nodeKey;
    }
    return null;
  }

  Widget _happened(List<JournalStep> steps) {
    final titles = _titles(steps);
    final stageNodes = {
      for (final stage in _job.stages) stage.seq: stage.nodeKey,
    };
    final rows = <Widget>[];
    for (final log in _log) {
      final row = _eventOf(log, titles, stageNodes);
      if (row == null) continue;
      final (title, what, icon, ink) = row;
      final at = _at(log.createdAt);
      rows.add(
        Padding(
          key: ValueKey<String>('job_journal_log_${log.id}'),
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: SoftErpTheme.sectionSurface,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 18, color: ink),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                    if (what.isNotEmpty)
                      Text(what, style: TextStyle(fontSize: 14, color: ink)),
                    if (at != null)
                      Text(
                        '${_day(at)} · ${_clock(at)}',
                        style: TextStyle(
                          fontSize: 13,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      key: const ValueKey<String>('job_journal_happened'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'What happened',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Nothing yet',
                style: TextStyle(
                  fontSize: 14,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            )
          else
            for (final (i, row) in rows.indexed) ...[
              if (i > 0) Divider(height: 1, color: SoftErpTheme.border),
              row,
            ],
        ],
      ),
    );
  }

  static String _wayTaken(Map<String, dynamic> payload) {
    final ways = payload['ways'];
    if (ways is! List) return 'One';
    for (final way in ways) {
      if (way is Map && ((way['pieces'] as num?) ?? 0) > 0) {
        return '${way['way'] ?? 'One'}';
      }
    }
    return 'One';
  }

  // -- one short row (an order's Parts tab) ----------------------------------

  /// The last thing that happened, said in one line.
  String? _lastSaid(List<JournalStep> steps) {
    final titles = _titles(steps);
    final stageNodes = {
      for (final stage in _job.stages) stage.seq: stage.nodeKey,
    };
    for (final log in _log) {
      final row = _eventOf(log, titles, stageNodes);
      if (row == null) continue;
      final (title, what, _, _) = row;
      final at = _at(log.createdAt);
      return [
        if (log.eventType == 'created' || what.isEmpty)
          title
        else
          '$title: $what',
        if (at != null) '${_day(at)}, ${_clock(at)}',
      ].join(' · ');
    }
    return null;
  }

  Widget _compact(
    List<JournalStep> steps,
    List<_NodeNow> nows,
    bool allDone,
  ) {
    final capsules = <Widget>[];
    for (final (i, step) in steps.indexed) {
      final now = nows[i];
      final look = now.choices
          ? JobLineLook.pick
          : switch (now.look) {
              JournalLook.done => JobLineLook.done,
              JournalLook.now => JobLineLook.now,
              JournalLook.timeUp => JobLineLook.timeUp,
              _ => JobLineLook.waiting,
            };
      final detail = <String>[
        if (now.picked != null) now.picked!.name,
        if (look == JobLineLook.pick) 'Pick one',
        if (look == JobLineLook.timeUp) 'Time up',
        if (look == JobLineLook.now && now.bubbleTime.isNotEmpty)
          now.bubbleTime,
        if (look == JobLineLook.waiting && now.sub.isNotEmpty) now.sub,
      ].join(' · ');
      if (capsules.isNotEmpty) capsules.add(const JobLineArrow());
      // Every stage opens its report; one with nothing there yet shows it
      // drawn disabled, with the reason.
      final at = now.at ?? step.key;
      final idle = now.at != null
          ? ''
          : now.choices
          ? 'Pick where its pieces go first'
          : 'No pieces here yet';
      final capsule = JobLineCapsule(
        key: ValueKey<String>('job_line_node_${step.key}'),
        name: step.name,
        detail: detail,
        look: look,
        selected: at == widget.reporting,
      );
      final report = widget.onReport;
      capsules.add(
        report == null
            ? capsule
            : Tooltip(
                message: 'Report on ${step.name}',
                child: InkWell(
                  key: ValueKey<String>('job_line_open_${step.key}'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: () => report(
                    JournalNodeAt(
                      nodeKey: at,
                      stageName: step.name,
                      option: now.picked?.name ?? '',
                      idle: idle,
                    ),
                  ),
                  child: capsule,
                ),
              ),
      );
    }
    capsules
      ..add(const JobLineArrow())
      ..add(
        JobLineCapsule(
          key: ValueKey<String>('job_line_end_${_job.id}'),
          name: 'Done',
          detail: '',
          look: allDone ? JobLineLook.done : JobLineLook.waiting,
        ),
      );

    final actions = <Widget>[];
    for (final (i, step) in steps.indexed) {
      final now = nows[i];
      if (now.choices) {
        for (final (n, option) in step.options.indexed) {
          final time = journalTime(option.notifyAfterS);
          actions.add(
            OutlinedButton(
              key: ValueKey<String>('job_journal_pick_${option.key}'),
              onPressed: _busy || _job.isClosed ? null : () => _pick(step, n),
              child: Text(
                time.isEmpty ? option.name : '${option.name} · $time',
                style: const TextStyle(fontSize: 15),
              ),
            ),
          );
        }
      } else if (now.look == JournalLook.now ||
          now.look == JournalLook.timeUp) {
        actions.add(
          Tooltip(
            message: now.finish == null ? (now.finishWhy ?? '') : '',
            child: FilledButton.icon(
              key: ValueKey<String>('job_journal_done_${step.key}'),
              style: FilledButton.styleFrom(
                backgroundColor: SoftErpTheme.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: _busy ? null : now.finish,
              icon: const Icon(Icons.check_rounded, size: 18),
              label: Text(
                'Mark ${step.name} done',
                style: const TextStyle(fontSize: 15),
              ),
            ),
          ),
        );
      }
    }
    final last = _lastSaid(steps);
    final said = last == null
        ? null
        : Text(
            last,
            key: ValueKey<String>('job_line_last_${_job.id}'),
            style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
          );
    return Column(
      key: ValueKey<String>('job_line_${_job.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: capsules,
        ),
        if (actions.isNotEmpty || said != null) const SizedBox(height: 10),
        if (actions.isNotEmpty || said != null)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [...actions, ?said],
          ),
      ],
    );
  }

  // -- the phone: dots down the side, or circles across ----------------------

  static PipelineDotLook _dotOf(_NodeNow now) {
    if (now.look == JournalLook.timeUp) return PipelineDotLook.timeUp;
    if (now.choices) return PipelineDotLook.pick;
    return switch (now.look) {
      JournalLook.done => PipelineDotLook.done,
      JournalLook.now => PipelineDotLook.now,
      _ => PipelineDotLook.waiting,
    };
  }

  /// The node that is now (or to pick at); -1 when none is.
  static int _nowIndex(List<_NodeNow> nows) {
    for (final (i, now) in nows.indexed) {
      if (now.look == JournalLook.now || now.look == JournalLook.timeUp) {
        return i;
      }
    }
    return -1;
  }

  /// The node picked, or the one that is now; -1 when none.
  int _chosenIndex(List<JournalStep> steps, List<_NodeNow> nows) {
    final chosen = _chosen;
    if (chosen != null) {
      final i = steps.indexWhere((step) => step.key == chosen);
      if (i >= 0) return i;
    }
    return _nowIndex(nows);
  }

  /// A node can be picked once its pieces reached it, or it waits for a
  /// pick.
  static bool _canChoose(_NodeNow now) => now.at != null || now.choices;

  /// What a node is, said under its name: "Now · Traub · till 4:30 pm".
  String _statusOf(JournalStep step, _NodeNow now, {bool option = true}) {
    if (now.choices) return 'Pick one';
    if (now.look == JournalLook.waiting) {
      if (step.hasOptions) {
        return step.options.map((option) => option.name).join(' / ');
      }
      return now.sub;
    }
    return [
      now.sub,
      if (option && now.picked != null) now.picked!.name,
      if (now.look == JournalLook.now && now.bubbleTime.isNotEmpty)
        now.bubbleTime,
    ].join(' · ');
  }

  static const double _railRow = 76;

  /// The manager's Update panel shows its photo button above Send report.
  static const double _railWidth = 172;

  /// The conveyor's width down the rail.
  static const double _railBelt = 40;

  /// A crate on the belt before a step: pieces done at the step before,
  /// waiting to be taken (owner, 2026-12-28).
  static const double _railCrateRow = 52;

  /// Pieces waiting before [steps]\[i] to be taken; none before the first.
  int _waitingBefore(List<JournalStep> steps, List<_NodeNow> nows, int i) {
    final lots = _job.lots;
    if (lots == null || i == 0) return 0;
    return lots.waitingAt(nows[i].at ?? steps[i].key);
  }

  /// Of the pieces at [step], those taken there: not waiting before it.
  int _takenAt(JournalStep step, _NodeNow now) {
    final lots = _job.lots;
    if (lots == null) return 0;
    final key = now.at ?? step.key;
    return math.max(0, lots.piecesAt(key) - lots.waitingAt(key));
  }

  Widget _railCrate(JournalStep step, int waiting) {
    final drawn = SizedBox(
      height: _railCrateRow,
      child: Row(
        children: [
          ConveyorStation(
            key: ValueKey<String>('job_rail_crate_${step.key}'),
            look: PipelineDotLook.waiting,
            crate: true,
            width: _railBelt,
            height: _railCrateRow,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${formatIndianNumber(waiting)} waiting',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.warningText,
              ),
            ),
          ),
        ],
      ),
    );
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => setState(() => _chosen = step.key),
      child: drawn,
    );
  }

  /// What a node is, said short beside its dot: "Done · Client procured",
  /// "Now · Traub", "2 days".
  String _railStatusOf(JournalStep step, _NodeNow now) {
    final picked = now.picked?.name;
    return switch (now.look) {
      _ when now.choices => 'Pick one',
      JournalLook.done => picked == null ? 'Done' : 'Done · $picked',
      JournalLook.now => picked == null ? 'Now' : 'Now · $picked',
      JournalLook.timeUp => picked == null ? 'Time up' : 'Time up · $picked',
      _ => _statusOf(step, now),
    };
  }

  Widget _railNode(
    int i,
    JournalStep step,
    _NodeNow now,
    List<PipelineDotLook> looks,
    bool chosen,
  ) {
    final look = looks[i];
    final boxed =
        look == PipelineDotLook.now ||
        look == PipelineDotLook.timeUp ||
        look == PipelineDotLook.pick;
    final strong = chosen || boxed;
    final done = boxed ? _doneAt(step, now) : 0;
    final taken = boxed && !now.choices ? _takenAt(step, now) : 0;
    final drawn = SizedBox(
      height: _railRow,
      child: Row(
        children: [
          // The line is a conveyor seen from above (owner, 2026-12-28): a
          // receipt on each node done, the order as an open box on the one
          // that is now, its white squares the pieces done there.
          ConveyorStation(
            key: ValueKey<String>('job_rail_station_${step.key}'),
            look: look,
            done: done,
            total: _job.targetQty,
            width: _railBelt,
            height: _railRow,
            roundTop: i == 0,
            roundBottom: i == looks.length - 1,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  // A name breaks between words, never at its hyphen.
                  step.name.replaceAll('-', '\u2011'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.2,
                    fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                    color: look == PipelineDotLook.waiting
                        ? SoftErpTheme.textSecondary
                        : SoftErpTheme.textPrimary,
                  ),
                ),
                Text(
                  [
                    _railStatusOf(step, now),
                    if (boxed && done > 0)
                      '${formatIndianNumber(done)} done'
                    else if (taken > 0 && _job.lots != null)
                      '${formatIndianNumber(taken)} taken',
                    ?_scrapAt(step),
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: pipelineInkOf(look)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return KeyedSubtree(
      key: ValueKey<String>('job_rail_node_${step.key}'),
      child: _canChoose(now)
          ? InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => _chosen = step.key),
              child: drawn,
            )
          : drawn,
    );
  }

  /// "Pick one: Material" with a big button for each of its options.
  Widget _pickPanel(JournalStep step) {
    return Column(
      key: ValueKey<String>('job_rail_pick_${step.key}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Pick one: ${step.name}',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.textPrimary,
          ),
        ),
        const SizedBox(height: 14),
        for (final (i, option) in step.options.indexed) ...[
          if (i > 0) const SizedBox(height: 10),
          OutlinedButton(
            key: ValueKey<String>('job_journal_pick_${option.key}'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            onPressed: _busy || _job.isClosed || widget.readOnly
                ? null
                : () => _pick(step, i),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    option.name,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (journalTime(option.notifyAfterS).isNotEmpty)
                    Text(
                      journalTime(option.notifyAfterS),
                      style: TextStyle(
                        fontSize: 14,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// A short word in the panel: "Every node is done".
  Widget _panelWord(String text, {IconData? icon}) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (icon != null) ...[
        Icon(icon, size: 32, color: SoftErpTheme.successText),
        const SizedBox(height: 8),
      ],
      Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 16, color: SoftErpTheme.textSecondary),
      ),
    ],
  );

  /// The conveyor small and left to right, for an order's card: each step a
  /// station, a crate before one pieces wait at, then an empty end spot.
  Widget _mini(List<JournalStep> steps, List<_NodeNow> nows) {
    final looks = [for (final now in nows) _dotOf(now)];
    final cells = <Widget Function(double size, bool first, bool last)>[];
    for (final (i, step) in steps.indexed) {
      final waiting = _waitingBefore(steps, nows, i);
      if (waiting > 0) {
        cells.add(
          (size, first, last) => ConveyorStation(
            key: ValueKey<String>('job_mini_crate_${_job.id}_${step.key}'),
            look: PipelineDotLook.waiting,
            crate: true,
            across: true,
            width: size,
            height: size,
            roundTop: first,
            roundBottom: last,
          ),
        );
      }
      final look = looks[i];
      final boxed =
          look == PipelineDotLook.now ||
          look == PipelineDotLook.timeUp ||
          look == PipelineDotLook.pick;
      final done = boxed ? _doneAt(step, nows[i]) : 0;
      cells.add(
        (size, first, last) => ConveyorStation(
          key: ValueKey<String>('job_mini_${_job.id}_${step.key}'),
          look: look,
          done: done,
          total: _job.targetQty,
          across: true,
          width: size,
          height: size,
          roundTop: first,
          roundBottom: last,
        ),
      );
    }
    return LayoutBuilder(
      key: ValueKey<String>('job_mini_${_job.id}'),
      builder: (context, box) {
        const gap = 8.0;
        final size = math.min(
          48.0,
          (box.maxWidth - gap) / (cells.length + 1),
        );
        return SizedBox(
          height: size,
          child: Row(
            children: [
              for (final (i, cell) in cells.indexed)
                cell(size, i == 0, i == cells.length - 1),
              const SizedBox(width: gap),
              ConveyorEndSpot(size: size),
            ],
          ),
        );
      },
    );
  }

  Widget _rail(List<JournalStep> steps, List<_NodeNow> nows, bool allDone) {
    final looks = [for (final now in nows) _dotOf(now)];
    final chosen = _chosenIndex(steps, nows);
    // Each node's row, a crate row before a node pieces wait at.
    final rows = <Widget>[];
    final tops = <double>[];
    var y = 0.0;
    for (final (i, step) in steps.indexed) {
      final waiting = _waitingBefore(steps, nows, i);
      if (waiting > 0) {
        rows.add(_railCrate(step, waiting));
        y += _railCrateRow;
      }
      tops.add(y);
      rows.add(_railNode(i, step, nows[i], looks, i == chosen));
      y += _railRow;
    }
    final railHeight = y;
    final rail = Column(children: rows);

    Widget panel;
    var tall = false;
    if (chosen < 0) {
      panel = allDone
          ? _panelWord('Every node is done', icon: Icons.check_circle_rounded)
          : _panelWord('Nothing has started yet');
    } else {
      final step = steps[chosen];
      final now = nows[chosen];
      final at = now.at;
      final build = widget.railPanel;
      if (now.choices) {
        panel = _pickPanel(step);
      } else if (at != null && build != null) {
        tall = true;
        panel = build(
          JournalNodeAt(
            nodeKey: at,
            stageName: step.name,
            option: now.picked?.name ?? '',
            next: chosen + 1 < steps.length ? steps[chosen + 1].name : '',
            previous: chosen > 0 ? steps[chosen - 1].name : '',
          ),
        );
      } else {
        panel = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [_nodeSay(step, now)],
        );
      }
    }

    // The panel's tail points at the dot of the node picked.
    final tailTop = chosen < 0
        ? 24.0
        : tops[chosen] + _railRow / 2 - _RailTail.height / 2;
    final boxed = Container(
      key: ValueKey<String>('job_rail_panel_${_job.id}'),
      constraints: BoxConstraints(minHeight: railHeight),
      padding: EdgeInsets.all(tall ? 0 : 16),
      alignment: tall ? null : Alignment.center,
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: tall
          ? SizedBox(
              height: railHeight < widget.railPanelHeight
                  ? widget.railPanelHeight
                  : railHeight,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: panel,
              ),
            )
          : panel,
    );
    return Column(
      key: ValueKey<String>('job_rail_${_job.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: _railWidth, child: rail),
            Expanded(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: _RailTail.width - 1),
                    child: boxed,
                  ),
                  Positioned(
                    left: 0,
                    top: tailTop,
                    child: const _RailTail(),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _happenedCard(steps),
      ],
    );
  }

  /// Pieces done at [step]: those that left it done, or what the last
  /// report on it said while it was still working, whichever is more. All of
  /// the part once it is done, on a part that goes one stage at a time. A
  /// stage with options is worked at the option taken: pieces leaving the
  /// stage itself only went the way picked, they are not done.
  int _doneAt(JournalStep step, _NodeNow now) {
    final keys = _keysOf(step);
    final worked = step.hasOptions
        ? {for (final option in step.options) option.key}
        : {step.key};
    final lots = _job.lots;
    var left = 0;
    if (lots != null) {
      for (final visit in lots.visits) {
        if (visit.pass == 0 && worked.contains(visit.nodeKey)) {
          left += visit.done;
        }
      }
    } else if (now.look == JournalLook.done) {
      left = _job.targetQty;
    }
    var said = 0;
    for (final log in _log) {
      if (log.eventType != 'node_reported') continue;
      if (!keys.contains('${log.payload['nodeKey']}')) continue;
      if (log.payload['state'] == 'working') {
        said = (log.payload['pieces'] as num?)?.toInt() ?? 0;
      }
      break;
    }
    return math.min(math.max(left, said), math.max(_job.targetQty, 0));
  }

  Widget _happenedCard(List<JournalStep> steps) => DecoratedBox(
    decoration: BoxDecoration(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: SoftErpTheme.border),
    ),
    child: _happened(steps),
  );

  /// A node as the owner reads it: its name and option, how it stands, who
  /// last reported on it and its notes.
  Widget _nodeSay(JournalStep step, _NodeNow now) {
    final look = _dotOf(now);
    final said = _saidOn(step, now);
    final notes = _notesOn(step, now);
    final word = switch (look) {
      PipelineDotLook.done => 'Done',
      PipelineDotLook.now => 'Now',
      PipelineDotLook.timeUp => 'Time up',
      PipelineDotLook.pick => 'Pick one',
      PipelineDotLook.waiting => 'Still to come',
    };
    final status = _statusOf(step, now, option: false);
    final line = status.startsWith(word) || look == PipelineDotLook.pick
        ? status
        : [word, status].where((one) => one.isNotEmpty).join(' · ');
    return Column(
      key: ValueKey<String>('job_node_say_${step.key}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          now.picked == null
              ? step.name
              : '${step.name} · on ${now.picked!.name}',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            PipelineDot(look: look, size: 14),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                line,
                style: TextStyle(fontSize: 15, color: pipelineInkOf(look)),
              ),
            ),
          ],
        ),
        if (look == PipelineDotLook.pick ||
            (look == PipelineDotLook.waiting && step.hasOptions)) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final option in step.options)
                JournalBubble(
                  name: option.name,
                  time: journalTime(option.notifyAfterS),
                ),
            ],
          ),
        ],
        if (said != null) ...[
          const SizedBox(height: 10),
          Text(
            said,
            key: ValueKey<String>('job_journal_said_${step.key}'),
            style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
          ),
        ],
        if (notes > 0) ...[
          const SizedBox(height: 10),
          Container(
            key: ValueKey<String>('job_journal_notes_${step.key}'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: SoftErpTheme.accentSoft,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              notes == 1 ? '1 note' : '$notes notes',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.accentInk,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _across(List<JournalStep> steps, List<_NodeNow> nows, bool allDone) {
    final looks = [for (final now in nows) _dotOf(now)];
    final nowAt = _nowIndex(nows);
    final chosen = _chosenIndex(steps, nows);
    final shown = chosen >= 0 ? chosen : (allDone ? steps.length - 1 : 0);
    final head = allDone
        ? 'Every node is done'
        : nowAt < 0
        ? 'Not started'
        : nows[nowAt].choices
        ? 'Pick one: ${steps[nowAt].name}'
        : looks[nowAt] == PipelineDotLook.timeUp
        ? '${steps[nowAt].name} time up'
        : '${steps[nowAt].name} now';
    final card = BoxDecoration(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: SoftErpTheme.border),
    );
    return Column(
      key: ValueKey<String>('job_across_${_job.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: card,
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      head,
                      key: ValueKey<String>('job_journal_now_${_job.id}'),
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: allDone
                            ? SoftErpTheme.successText
                            : nowAt < 0
                            ? SoftErpTheme.textSecondary
                            : pipelineInkOf(looks[nowAt]),
                      ),
                    ),
                  ),
                  Text(
                    allDone
                        ? '${steps.length} of ${steps.length}'
                        : nowAt < 0
                        ? '0 of ${steps.length}'
                        : '${nowAt + 1} of ${steps.length}',
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              PipelineAcross(
                dot: 26,
                nodes: [
                  for (final (i, step) in steps.indexed)
                    PipelineAcrossNode(
                      key: step.key,
                      name: step.name,
                      look: looks[i],
                    ),
                ],
                selected: shown,
                onTap: (i) => setState(() => _chosen = steps[i].key),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          key: ValueKey<String>('job_across_node_${steps[shown].key}'),
          decoration: card,
          padding: const EdgeInsets.all(16),
          child: _nodeSay(steps[shown], nows[shown]),
        ),
        const SizedBox(height: 12),
        _happenedCard(steps),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.layout == JournalLayout.mini &&
        (_loading || _steps == null || _job.stages.isEmpty)) {
      return const SizedBox(height: 44);
    }
    if (_loading) {
      return const SizedBox(
        height: 80,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final steps = _steps;
    if (steps == null || _job.stages.isEmpty) return JobPipelineView(job: _job);
    final lots = _job.lots;
    final going = _job.stages;
    // A step is done only once every piece of the order has left it (owner,
    // 2026-12-29): while pieces still wait at a step before it, more are to
    // come, however many have gone through.
    final nows = <_NodeNow>[];
    var before = 0;
    for (final step in steps) {
      if (lots == null) {
        nows.add(_onStages(step, going));
        continue;
      }
      nows.add(_onLots(lots, step, moreToCome: before > 0));
      before += lots.piecesAll(step.key);
      for (final option in step.options) {
        before += lots.piecesAll(option.key);
      }
    }
    final current = [
      for (final (i, now) in nows.indexed)
        if (now.look == JournalLook.now || now.look == JournalLook.timeUp)
          now.picked == null
              ? steps[i].name
              : '${steps[i].name} on ${now.picked!.name}',
    ];
    final allDone =
        nows.isNotEmpty && nows.every((now) => now.look == JournalLook.done);
    if (widget.compact) return _compact(steps, nows, allDone);
    if (widget.layout == JournalLayout.rail) {
      return _rail(steps, nows, allDone);
    }
    if (widget.layout == JournalLayout.across) {
      return _across(steps, nows, allDone);
    }
    if (widget.layout == JournalLayout.mini) return _mini(steps, nows);
    final came = _at(_job.createdAt);
    final green = SoftErpTheme.successText;
    final line = Padding(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      child: Column(
        children: [
          Center(
            child: Column(
              children: [
                JournalEnd(
                  icon: Icons.bolt_rounded,
                  label: came == null
                      ? 'Order came in'
                      : 'Order came in · ${_day(came)}',
                  reached: true,
                ),
                for (final (i, step) in steps.indexed) ...[
                  JournalStretch(
                    height: 34,
                    colour: nows[i].look == JournalLook.waiting ? null : green,
                  ),
                  _node(step, nows[i]),
                ],
                JournalStretch(height: 34, colour: allDone ? green : null),
                JournalEnd(
                  icon: Icons.check_rounded,
                  label: 'Done',
                  reached: allDone,
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Column(
      key: ValueKey<String>('job_journal_${_job.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (current.isNotEmpty || allDone)
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              key: ValueKey<String>('job_journal_now_${_job.id}'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: allDone
                    ? SoftErpTheme.successBg
                    : SoftErpTheme.accentSoft,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                allDone ? 'Every node is done' : 'Now: ${current.join(', ')}',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: allDone ? green : SoftErpTheme.accentInk,
                ),
              ),
            ),
          ),
        LayoutBuilder(
          builder: (context, box) {
            final happened = ColoredBox(
              color: SoftErpTheme.cardSurface,
              child: _happened(steps),
            );
            final frame = BoxDecoration(
              color: SoftErpTheme.canvas,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: SoftErpTheme.border),
            );
            // A phone: what happened goes under the line, so the line keeps
            // the whole width instead of a strip beside a 340 column.
            if (box.maxWidth < JobJournal.besideWidth) {
              return DecoratedBox(
                key: const ValueKey<String>('job_journal_stacked'),
                decoration: frame,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      line,
                      Divider(height: 1, color: SoftErpTheme.border),
                      happened,
                    ],
                  ),
                ),
              );
            }
            // As tall as its line or what happened, whichever is longer: the
            // page around it scrolls.
            return IntrinsicHeight(
              child: DecoratedBox(
                decoration: frame,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: line),
                      VerticalDivider(width: 1, color: SoftErpTheme.border),
                      SizedBox(width: 340, child: happened),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// The point of the manager's panel, at the node it is about.
class _RailTail extends StatelessWidget {
  const _RailTail();

  static const double width = 12;
  static const double height = 22;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(width, height),
    painter: _RailTailPainter(
      fill: SoftErpTheme.cardSurface,
      edge: SoftErpTheme.border,
    ),
  );
}

class _RailTailPainter extends CustomPainter {
  const _RailTailPainter({required this.fill, required this.edge});

  final Color fill;
  final Color edge;

  @override
  void paint(Canvas canvas, Size size) {
    final point = Path()
      ..moveTo(size.width, 0)
      ..lineTo(0, size.height / 2)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(point, Paint()..color = fill);
    final sides = Path()
      ..moveTo(size.width, 0)
      ..lineTo(0, size.height / 2)
      ..lineTo(size.width, size.height);
    canvas.drawPath(
      sides,
      Paint()
        ..color = edge
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_RailTailPainter old) =>
      old.fill != fill || old.edge != edge;
}
