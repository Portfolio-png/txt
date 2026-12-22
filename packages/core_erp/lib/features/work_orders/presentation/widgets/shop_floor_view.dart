import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../units/domain/mass.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_job_dialogs.dart';
import 'order_link.dart';
import 'scrap_dialog.dart';

/// Where orders meet machines (owner, 2026-12-13: "that order is handed out
/// to machines in production … assign order with custom pcs to machines in
/// shop floor").
///
/// Left, every part with pieces nobody has been given yet, under its order.
/// Right, the machines. A part is dragged onto a machine — or handed out with
/// its button — and the dialog asks how many pieces, so one part can be
/// shared between machines. A machine shows what it holds and how far it is.
///
/// A job whose pipeline splits or decides on the floor is kept as lots (doc
/// 21 P4): each of its stages with pieces waiting is its own card, handed out
/// on its own, and what a machine makes there moves on to the next node.
class ShopFloorView extends StatelessWidget {
  const ShopFloorView({
    super.key,
    required this.parts,
    required this.machines,
    this.scrapMg = const <int, int>{},
  });

  /// The jobs to show: open ones, already narrowed by search or order.
  final List<WorkOrderRecord> parts;
  final List<OrderMachine> machines;

  /// All the scrap each machine has made, by its id, in milligrams: of every
  /// job, also those not shown here.
  final Map<int, int> scrapMg;

  static TextStyle get soft =>
      TextStyle(fontSize: 14, height: 1.35, color: SoftErpTheme.textSecondary);

  @override
  Widget build(BuildContext context) {
    final open = parts.where((p) => !p.isClosed).toList();
    final waiting = [for (final p in open) ..._cardsOf(p)];
    return LayoutBuilder(
      builder: (context, box) {
        final left = _HandOutList(cards: waiting, machines: machines);
        final right = _Floor(parts: open, machines: machines, scrapMg: scrapMg);
        if (box.maxWidth < 820) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 2, child: left),
              const SizedBox(height: 14),
              Expanded(flex: 3, child: right),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: (box.maxWidth * 0.32).clamp(320.0, 420.0),
              child: left,
            ),
            const SizedBox(width: 16),
            Expanded(child: right),
          ],
        );
      },
    );
  }
}

/// One card in "to hand out": a part with pieces no machine has, or, on a
/// job kept as lots, one stage of it with pieces waiting (owner, 2026-12-19:
/// "hand out per stage").
typedef _ToHandOut = ({WorkOrderRecord part, JobStage? stage, int left});

List<_ToHandOut> _cardsOf(WorkOrderRecord part) => part.keptAsLots
    ? [
        for (final one in part.handOutStages)
          (part: part, stage: one.stage, left: one.free),
      ]
    : [
        if (part.leftToHandOut > 0)
          (part: part, stage: null, left: part.leftToHandOut),
      ];

/// What a card's widgets are keyed by: the part, and its stage when it has one.
String _cardKey(_ToHandOut card) => card.stage == null
    ? '${card.part.id}'
    : '${card.part.id}_${card.stage!.nodeKey}';

/// Opens the pieces dialog and says what was done.
Future<void> _handOut(
  BuildContext context,
  _ToHandOut card,
  List<OrderMachine> machines, {
  int? machineId,
}) async {
  final part = card.part;
  final node = card.stage?.nodeKey;
  final after = await showHandOutDialog(
    context,
    part: part,
    machines: machines,
    machineId: machineId,
    nodeKey: node,
  );
  if (after == null) return;
  final left = node == null
      ? after.leftToHandOut
      : (after.lots?.freeAt(node) ?? 0);
  final at = card.stage == null ? '' : ' at ${card.stage!.name}';
  // Not by context: a part wholly handed out has left the list by now.
  showGlobalToast(
    '${piecesLabel(card.left - left)} of ${part.itemName}$at handed out. '
    '${left == 0 ? 'None left.' : '${formatIndianNumber(left)} left.'}',
    kind: AppToastKind.success,
  );
}

class _HandOutList extends StatelessWidget {
  const _HandOutList({required this.cards, required this.machines});

  final List<_ToHandOut> cards;
  final List<OrderMachine> machines;

  @override
  Widget build(BuildContext context) {
    // Each order once, newest first as the jobs come; its parts in the order
    // they were added, a part's stages in pipeline order.
    final parts = cards;
    final orders = <String, List<_ToHandOut>>{};
    for (final p in cards) {
      (orders[p.part.orderNo] ??= <_ToHandOut>[]).add(p);
    }
    for (final of in orders.values) {
      of.sort((a, b) {
        final byPart = a.part.id.compareTo(b.part.id);
        return byPart != 0
            ? byPart
            : (a.stage?.seq ?? 0).compareTo(b.stage?.seq ?? 0);
      });
    }
    return Container(
      key: const ValueKey<String>('floor_to_hand_out'),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Text(
              parts.isEmpty ? 'To hand out' : 'To hand out · ${parts.length}',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: SoftErpTheme.textPrimary,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Text(
              parts.isEmpty
                  ? 'Every piece ordered is with a machine or made.'
                  : 'Drag a part onto a machine, then say how many pieces.',
              style: ShopFloorView.soft,
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              children: [
                for (final MapEntry(key: no, value: of) in orders.entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 6, 0, 2),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            [
                              if (no.isNotEmpty) no,
                              if (of.first.part.clientName.isNotEmpty)
                                of.first.part.clientName,
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: SoftErpTheme.textSecondary,
                            ),
                          ),
                        ),
                        OrderLink(
                          key: ValueKey<String>(
                            'floor_waiting_order_${of.first.part.id}',
                          ),
                          part: of.first.part,
                        ),
                      ],
                    ),
                  ),
                  for (final p in of)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _PartTile(card: p, machines: machines),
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

class _PartTile extends StatelessWidget {
  const _PartTile({required this.card, required this.machines});

  final _ToHandOut card;
  final List<OrderMachine> machines;

  @override
  Widget build(BuildContext context) {
    final part = card.part;
    final stage = card.stage;
    final left = card.left;
    final key = _cardKey(card);
    final tile = Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        children: [
          Icon(
            Icons.drag_indicator_rounded,
            size: 22,
            color: SoftErpTheme.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  part.itemName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                if (stage != null)
                  Text(
                    '${piecesLabel(left)} waiting at ${stage.fullName}',
                    key: ValueKey<String>('floor_waiting_at_$key'),
                    style: ShopFloorView.soft,
                  )
                else ...[
                  Text(
                    left == part.targetQty
                        ? piecesLabel(left)
                        : '${formatIndianNumber(left)} of '
                              '${piecesLabel(part.targetQty)} left',
                    style: ShopFloorView.soft,
                  ),
                  if (part.currentStage case final stage?)
                    Text('At ${stage.fullName}', style: ShopFloorView.soft),
                ],
                if (part.programFileKey.isEmpty)
                  Text(
                    'No program yet',
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.warningText,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: ValueKey<String>('floor_hand_out_$key'),
            onPressed: () => _handOut(context, card, machines),
            child: const Text('Hand out', style: TextStyle(fontSize: 14)),
          ),
        ],
      ),
    );
    return Draggable<_ToHandOut>(
      key: ValueKey<String>('floor_part_$key'),
      data: card,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _DragChip(card: card),
      childWhenDragging: Opacity(opacity: 0.4, child: tile),
      child: MouseRegion(cursor: SystemMouseCursors.grab, child: tile),
    );
  }
}

/// What follows the pointer while a part is dragged.
class _DragChip extends StatelessWidget {
  const _DragChip({required this.card});

  final _ToHandOut card;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: const Offset(10, 10),
    child: Material(
      color: SoftErpTheme.cardSurface,
      elevation: 8,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 300),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: SoftErpTheme.accent, width: 1.5),
        ),
        child: Text(
          [
            card.part.itemName,
            if (card.stage != null) card.stage!.name,
            piecesLabel(card.left),
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.textPrimary,
          ),
        ),
      ),
    ),
  );
}

/// One machine's share of one part.
typedef _Load = ({WorkOrderRecord part, HeldPieces held});

class _Floor extends StatelessWidget {
  const _Floor({
    required this.parts,
    required this.machines,
    required this.scrapMg,
  });

  final Map<int, int> scrapMg;
  final List<WorkOrderRecord> parts;
  final List<OrderMachine> machines;

  @override
  Widget build(BuildContext context) {
    final loads = <int, List<_Load>>{};
    for (final p in parts) {
      for (final held in p.machines) {
        (loads[held.machineId] ??= <_Load>[]).add((part: p, held: held));
      }
    }
    // Running first, then what waits, then what is made.
    int rank(_Load l) => l.held.isRunning
        ? 0
        : l.held.isDone
        ? 2
        : 1;
    for (final of in loads.values) {
      of.sort((a, b) {
        final byState = rank(a).compareTo(rank(b));
        return byState != 0 ? byState : a.part.id.compareTo(b.part.id);
      });
    }
    // A machine taken out of use still shows while it holds pieces, so they
    // can be taken back from it.
    final known = {for (final m in machines) m.id};
    final all = <OrderMachine>[
      ...machines,
      for (final MapEntry(key: id, value: of) in loads.entries)
        if (!known.contains(id))
          OrderMachine(
            id: id,
            name: of.first.held.machineName,
            statusLabel: 'Not in use',
            takesWork: false,
          ),
    ];
    if (all.isEmpty) {
      return Center(
        child: Text(
          'No machines yet. Add them in Masters → Machines, then hand parts '
          'out to them here.',
          textAlign: TextAlign.center,
          style: ShopFloorView.soft,
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 14.0;
        final across = ((box.maxWidth + gap) / (340 + gap)).floor().clamp(1, 4);
        final width = (box.maxWidth - gap * (across - 1)) / across;
        // Columns, not rows: cards differ in height, and a row of them would
        // leave holes under the short ones.
        final columns = List.generate(across, (_) => <Widget>[]);
        for (var i = 0; i < all.length; i += 1) {
          columns[i % across].add(
            Padding(
              padding: const EdgeInsets.only(bottom: gap),
              child: _MachineCard(
                machine: all[i],
                machines: machines,
                loads: loads[all[i].id] ?? const <_Load>[],
                scrapMg: scrapMg[all[i].id] ?? 0,
              ),
            ),
          );
        }
        return SingleChildScrollView(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < across; i += 1) ...[
                if (i > 0) const SizedBox(width: gap),
                SizedBox(
                  width: width,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: columns[i],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _MachineCard extends StatelessWidget {
  const _MachineCard({
    required this.machine,
    required this.machines,
    required this.loads,
    required this.scrapMg,
  });

  final int scrapMg;
  final OrderMachine machine;
  final List<OrderMachine> machines;
  final List<_Load> loads;

  @override
  Widget build(BuildContext context) {
    final running = loads.any((l) => l.held.isRunning);
    final toMake = loads.fold<int>(0, (sum, l) => sum + l.held.remainingQty);
    final (String state, Color ink) = !machine.takesWork
        ? (machine.statusLabel, SoftErpTheme.warningText)
        : running
        ? ('Running', SoftErpTheme.successText)
        : toMake > 0
        ? ('Not started', SoftErpTheme.textSecondary)
        : ('Free', SoftErpTheme.infoText);
    return DragTarget<_ToHandOut>(
      onWillAcceptWithDetails: (_) => machine.takesWork,
      onAcceptWithDetails: (drop) =>
          _handOut(context, drop.data, machines, machineId: machine.id),
      builder: (context, over, refused) {
        final here = over.isNotEmpty;
        return Container(
          key: ValueKey<String>('floor_machine_${machine.id}'),
          decoration: BoxDecoration(
            color: here
                ? SoftErpTheme.accent.withValues(alpha: 0.08)
                : SoftErpTheme.cardSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: here
                  ? SoftErpTheme.accent
                  : refused.isNotEmpty
                  ? SoftErpTheme.warningBorder
                  : SoftErpTheme.border,
              width: here ? 2 : 1,
            ),
          ),
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.precision_manufacturing_outlined,
                    size: 22,
                    color: SoftErpTheme.textSecondary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      machine.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Text(
                      state,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: ink,
                      ),
                    ),
                  ),
                ],
              ),
              if (scrapMg > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 32, top: 2),
                  child: Tooltip(
                    message: 'All the scrap weighed from this machine',
                    child: Text(
                      'Scrap ${kilogramsText(scrapMg)}',
                      key: ValueKey<String>('floor_scrap_${machine.id}'),
                      style: ShopFloorView.soft,
                    ),
                  ),
                ),
              if (loads.isEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 22,
                  ),
                  decoration: BoxDecoration(
                    color: SoftErpTheme.sectionSurface,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    machine.takesWork
                        ? 'Drop a part here'
                        : '${machine.statusLabel}: it cannot be given parts.',
                    textAlign: TextAlign.center,
                    style: ShopFloorView.soft,
                  ),
                ),
              ],
              for (final load in loads) ...[
                const SizedBox(height: 10),
                _LoadTile(load: load, machine: machine, machines: machines),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// A part on a machine: how far it is, and what can be done about it.
class _LoadTile extends StatelessWidget {
  const _LoadTile({
    required this.load,
    required this.machine,
    required this.machines,
  });

  final _Load load;
  final OrderMachine machine;
  final List<OrderMachine> machines;

  Future<void> _write(
    BuildContext context,
    Future<WorkOrderRecord?> Function(WorkOrdersProvider jobs) write,
  ) async {
    final jobs = context.read<WorkOrdersProvider>();
    final after = await write(jobs);
    if (after == null && context.mounted) {
      showAppToast(
        context,
        jobs.errorMessage ?? 'That was not saved.',
        kind: AppToastKind.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final part = load.part;
    final held = load.held;
    // A job kept as lots: the stage the machine holds its pieces at.
    final node = held.nodeKey.isEmpty ? null : held.nodeKey;
    final stage = node == null ? null : part.stageAt(node);
    final id = node == null
        ? '${part.id}_${held.machineId}'
        : '${part.id}_${held.machineId}_$node';
    final saving = context.select<WorkOrdersProvider, bool>((p) => p.isSaving);
    final paused = held.status == WorkOrderStatus.paused;
    final scrapMg = part.scrapMgOn(held.machineId);
    final addScrap = TextButton(
      key: ValueKey<String>('floor_add_scrap_$id'),
      onPressed: saving
          ? null
          : () => showScrapDialog(
              context,
              machines: machines,
              part: part,
              machineId: held.machineId,
            ),
      child: const Text('Add scrap', style: TextStyle(fontSize: 14)),
    );
    return Container(
      key: ValueKey<String>('floor_load_$id'),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 8),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      part.itemName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                    Text(
                      [
                        if (part.orderNo.isNotEmpty) part.orderNo,
                        if (part.clientName.isNotEmpty) part.clientName,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ShopFloorView.soft,
                    ),
                    if (stage != null)
                      Text(
                        'At ${stage.fullName}',
                        key: ValueKey<String>('floor_load_stage_$id'),
                        style: ShopFloorView.soft,
                      ),
                  ],
                ),
              ),
              OrderLink(key: ValueKey<String>('floor_order_$id'), part: part),
              IconButton(
                key: ValueKey<String>('floor_change_$id'),
                tooltip: 'Change the pieces, or take them back',
                onPressed: saving
                    ? null
                    : () => showHandOutDialog(
                        context,
                        part: part,
                        machines: machines,
                        machineId: held.machineId,
                        change: true,
                        nodeKey: node,
                      ),
                icon: const Icon(Icons.tune_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: held.progressRatio,
                minHeight: 8,
                backgroundColor: SoftErpTheme.border,
                valueColor: AlwaysStoppedAnimation<Color>(
                  held.isDone
                      ? SoftErpTheme.successText
                      : paused
                      ? SoftErpTheme.warningText
                      : SoftErpTheme.accent,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            [
              '${formatIndianNumber(held.completedQty)} of '
                  '${piecesLabel(held.quantity)} made',
              if (held.scrapQty > 0)
                '${formatIndianNumber(held.scrapQty)} rejected',
              if (scrapMg > 0) '${kilogramsText(scrapMg)} scrap',
              if (held.isDone) 'Done' else if (paused) 'Paused',
            ].join(' · '),
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          if (!held.isDone) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              children: [
                TextButton.icon(
                  key: ValueKey<String>('floor_run_$id'),
                  onPressed: saving || !machine.takesWork
                      ? null
                      : () => _write(
                          context,
                          (jobs) => jobs.recordProgress(
                            part.id,
                            machineId: held.machineId,
                            status: held.isRunning
                                ? WorkOrderStatus.paused
                                : WorkOrderStatus.inProgress,
                            nodeKey: node,
                          ),
                        ),
                  icon: Icon(
                    held.isRunning
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: 20,
                  ),
                  label: Text(
                    held.isRunning
                        ? 'Pause'
                        : paused
                        ? 'Resume'
                        : 'Start',
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
                TextButton(
                  key: ValueKey<String>('floor_one_$id'),
                  onPressed: saving
                      ? null
                      : () => _write(
                          context,
                          (jobs) => jobs.recordProgress(
                            part.id,
                            machineId: held.machineId,
                            completedDelta: 1,
                            nodeKey: node,
                          ),
                        ),
                  child: const Text('+1 made', style: TextStyle(fontSize: 14)),
                ),
                TextButton(
                  key: ValueKey<String>('floor_log_$id'),
                  onPressed: saving
                      ? null
                      : () => showLogPiecesDialog(
                          context,
                          part: part,
                          machineId: held.machineId,
                          nodeKey: node,
                        ),
                  child: const Text(
                    'Record pieces',
                    style: TextStyle(fontSize: 14),
                  ),
                ),
                addScrap,
              ],
            ),
          ] else
            Align(alignment: Alignment.centerLeft, child: addScrap),
        ],
      ),
    );
  }
}
