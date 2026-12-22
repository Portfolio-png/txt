import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/quantity_shorthand.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';

/// A count of pieces as it is read: "5,67,890 pcs".
String piecesLabel(int count) => '${formatIndianNumber(count)} pcs';

/// The pieces typed in [text] — "250", "1,200", "1k" — or null when that is
/// not a whole number of them.
int? piecesTyped(String text) {
  final n = parseQuantityShorthand(text);
  return n is int && n >= 0 ? n : null;
}

/// Asks how many pieces of [part] go to a machine, and gives them to it.
///
/// [machineId] is the machine they were dropped on; without one the dialog
/// asks for it. With [change] it sets how many that machine holds in all, to
/// give it more or take some back. Answers the part as it is afterwards, or
/// null when nothing was changed. On a job kept as lots, [nodeKey] is the
/// stage whose waiting pieces are handed out (doc 21 P4).
Future<WorkOrderRecord?> showHandOutDialog(
  BuildContext context, {
  required WorkOrderRecord part,
  required List<OrderMachine> machines,
  int? machineId,
  bool change = false,
  String? nodeKey,
}) {
  final jobs = context.read<WorkOrdersProvider>();
  return showDialog<WorkOrderRecord>(
    context: context,
    builder: (_) => _HandOutDialog(
      jobs: jobs,
      part: part,
      machines: machines,
      machineId: machineId,
      change: change,
      nodeKey: nodeKey,
    ),
  );
}

/// Asks how many good and rejected pieces were made, and records them. Asks
/// which machine made them when the part is shared and [machineId] is not
/// given.
Future<WorkOrderRecord?> showLogPiecesDialog(
  BuildContext context, {
  required WorkOrderRecord part,
  int? machineId,
  String? nodeKey,
}) {
  final jobs = context.read<WorkOrdersProvider>();
  return showDialog<WorkOrderRecord>(
    context: context,
    builder: (_) => _LogPiecesDialog(
      jobs: jobs,
      part: part,
      machineId: machineId,
      nodeKey: nodeKey,
    ),
  );
}

/// Asks what to call [part] in the Items master, and saves it there.
Future<SavedItem?> showSaveAsItemDialog(
  BuildContext context, {
  required WorkOrderRecord part,
}) {
  final jobs = context.read<WorkOrdersProvider>();
  return showDialog<SavedItem>(
    context: context,
    builder: (_) => _SaveAsItemDialog(jobs: jobs, part: part),
  );
}

TextStyle get _soft =>
    TextStyle(fontSize: 14, height: 1.4, color: SoftErpTheme.textSecondary);
TextStyle get _label => TextStyle(
  fontSize: 14,
  fontWeight: FontWeight.w600,
  color: SoftErpTheme.textPrimary,
);

/// The frame the three questions share: a title, what is asked, what went
/// wrong if it did, and the two buttons.
class _Ask extends StatelessWidget {
  const _Ask({
    required this.title,
    required this.children,
    required this.actionKey,
    required this.action,
    required this.onAction,
    required this.saving,
    this.error,
  });

  final String title;
  final List<Widget> children;
  final Key actionKey;
  final String action;

  /// Null while the answer is not one that can be saved.
  final VoidCallback? onAction;
  final bool saving;
  final String? error;

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: SoftErpTheme.cardSurface,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    title: Text(
      title,
      style: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        color: SoftErpTheme.textPrimary,
      ),
    ),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...children,
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(
                error!,
                key: const ValueKey<String>('cnc_ask_error'),
                style: TextStyle(
                  fontSize: 14,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: SoftErpTheme.dangerText,
                ),
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: saving ? null : () => Navigator.of(context).pop(),
        child: const Text('Cancel', style: TextStyle(fontSize: 15)),
      ),
      FilledButton(
        key: actionKey,
        onPressed: saving ? null : onAction,
        child: Text(
          saving ? 'Saving…' : action,
          style: const TextStyle(fontSize: 15),
        ),
      ),
    ],
  );
}

class _HandOutDialog extends StatefulWidget {
  const _HandOutDialog({
    required this.jobs,
    required this.part,
    required this.machines,
    required this.machineId,
    required this.change,
    this.nodeKey,
  });

  final WorkOrdersProvider jobs;
  final WorkOrderRecord part;
  final List<OrderMachine> machines;
  final int? machineId;
  final bool change;
  final String? nodeKey;

  @override
  State<_HandOutDialog> createState() => _HandOutDialogState();
}

class _HandOutDialogState extends State<_HandOutDialog> {
  late final TextEditingController _pieces;
  final FocusNode _piecesFocus = FocusNode();
  int? _machineId;
  bool _saving = false;
  String? _error;

  WorkOrderRecord get _part => widget.part;

  /// The stage handed out at, on a job kept as lots.
  String? get _node => widget.nodeKey;
  String get _stageName =>
      _node == null ? '' : (_part.stageAt(_node!)?.name ?? '');
  HeldPieces? _holding(int? machineId) => _node == null
      ? _part.heldBy(machineId)
      : machineId == null
      ? null
      : _part.heldAt(machineId, _node!);
  HeldPieces? get _held => _holding(_machineId);
  int get _left =>
      _node == null ? _part.leftToHandOut : (_part.lots?.freeAt(_node!) ?? 0);

  /// What can be typed: how many more when handing out, how many in all when
  /// changing what a machine holds.
  int get _most => widget.change ? (_held?.quantity ?? 0) + _left : _left;
  int get _least => widget.change
      ? (_held?.completedQty ?? 0) + (_node == null ? 0 : _held?.scrapQty ?? 0)
      : 1;

  String get _machineName {
    final held = _held;
    if (held != null && held.machineName.isNotEmpty) return held.machineName;
    for (final m in widget.machines) {
      if (m.id == _machineId) return m.name;
    }
    return '';
  }

  @override
  void initState() {
    super.initState();
    final able = widget.machines.where((m) => m.takesWork).toList();
    // The one machine there is needs no asking.
    _machineId = widget.machineId ?? (able.length == 1 ? able.single.id : null);
    final start = widget.change ? _held?.quantity ?? 0 : _left;
    _pieces = TextEditingController(text: '$start');
    _selectAll();
  }

  @override
  void dispose() {
    _pieces.dispose();
    _piecesFocus.dispose();
    super.dispose();
  }

  void _selectAll() => _pieces.selection = TextSelection(
    baseOffset: 0,
    extentOffset: _pieces.text.length,
  );

  void _set(int pieces) {
    setState(() {
      _pieces.text = '$pieces';
      _error = null;
    });
    _selectAll();
    _piecesFocus.requestFocus();
  }

  /// Why the number typed cannot be given, or null when it can.
  String? get _wrong {
    final n = piecesTyped(_pieces.text);
    if (n == null) return 'Type a whole number of pieces.';
    if (n > _most) {
      return widget.change
          ? 'At most ${piecesLabel(_most)}: the rest are on other machines '
                'or made.'
          : 'Only ${piecesLabel(_most)} are left to hand out.';
    }
    if (n < _least) {
      return widget.change
          ? '$_machineName has already made ${piecesLabel(_least)}, so it '
                'cannot hold fewer.'
          : 'Give at least 1 piece.';
    }
    return null;
  }

  Future<void> _save() async {
    final id = _machineId;
    final n = piecesTyped(_pieces.text);
    if (_saving || id == null || n == null || _wrong != null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final after = await widget.jobs.setMachinePieces(
      _part.id,
      machineId: id,
      machineName: _machineName,
      quantity: widget.change ? n : (_held?.quantity ?? 0) + n,
      nodeKey: _node,
    );
    if (!mounted) return;
    if (after == null) {
      setState(() {
        _saving = false;
        _error = widget.jobs.errorMessage ?? 'The pieces were not handed out.';
      });
      return;
    }
    Navigator.of(context).pop(after);
  }

  @override
  Widget build(BuildContext context) {
    final n = piecesTyped(_pieces.text);
    final wrong = _wrong;
    final ready = _machineId != null && wrong == null;
    final held = _held;
    final half = _left ~/ 2;
    final at = _stageName.isEmpty ? '' : ' · $_stageName';
    return _Ask(
      title: widget.change
          ? '${_part.itemName} on $_machineName$at'
          : 'Hand out ${_part.itemName}$at',
      error: _error,
      saving: _saving,
      actionKey: const ValueKey<String>('hand_out_save'),
      action: widget.change
          ? (n == 0 ? 'Take it back' : 'Save')
          : ready
          ? 'Give ${formatIndianNumber(n!)} to $_machineName'
          : 'Hand out',
      onAction: ready ? _save : null,
      children: [
        Text(
          widget.change
              ? 'Made ${piecesLabel(held?.completedQty ?? 0)} so far. '
                    '${piecesLabel(_left)} more are left to hand out.'
              : [
                  if (_part.orderNo.isNotEmpty) _part.orderNo,
                  if (_part.clientName.isNotEmpty) _part.clientName,
                  if (_node != null)
                    '${piecesLabel(_left)} waiting at $_stageName'
                  else
                    '${piecesLabel(_left)} of '
                        '${formatIndianNumber(_part.targetQty)} left to hand out',
                ].join(' · '),
          style: _soft,
        ),
        if (widget.machineId == null && !widget.change) ...[
          const SizedBox(height: 16),
          Text('Machine', style: _label),
          const SizedBox(height: 8),
          if (widget.machines.isEmpty)
            Text(
              'No machines yet. Add them in Masters → Machines.',
              style: _soft,
            ),
          for (final m in widget.machines) _machineTile(m),
        ],
        const SizedBox(height: 16),
        Text(
          widget.change ? 'Pieces on $_machineName' : 'How many pieces',
          style: _label,
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey<String>('hand_out_pieces'),
          controller: _pieces,
          focusNode: _piecesFocus,
          autofocus: true,
          keyboardType: TextInputType.number,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            suffixText: 'pcs',
            errorText: wrong,
            errorMaxLines: 3,
            errorStyle: const TextStyle(fontSize: 14),
          ),
          onChanged: (_) => setState(() => _error = null),
          onSubmitted: (_) => _save(),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: widget.change
              ? [
                  if (_left > 0)
                    _quick(
                      'All that is left: ${formatIndianNumber(_most)}',
                      _most,
                    ),
                  if ((held?.completedQty ?? 0) < (held?.quantity ?? 0))
                    _quick(
                      (held?.completedQty ?? 0) == 0
                          ? 'Take all back'
                          : 'Take back what is not made',
                      held?.completedQty ?? 0,
                    ),
                ]
              : [
                  _quick('All ${formatIndianNumber(_left)}', _left),
                  if (half >= 1)
                    _quick('Half ${formatIndianNumber(half)}', half),
                ],
        ),
        if (!widget.change && held != null) ...[
          const SizedBox(height: 12),
          Text(
            '$_machineName already holds ${piecesLabel(held.quantity)} of '
            'this part; these are added to them.',
            style: _soft,
          ),
        ],
        if (_part.programFileKey.isEmpty && !widget.change) ...[
          const SizedBox(height: 12),
          Text(
            'No CNC program is attached to this part yet. It can be added '
            'on the order.',
            style: TextStyle(
              fontSize: 14,
              height: 1.35,
              color: SoftErpTheme.warningText,
            ),
          ),
        ],
      ],
    );
  }

  Widget _quick(String label, int pieces) => OutlinedButton(
    onPressed: _saving ? null : () => _set(pieces),
    child: Text(label, style: const TextStyle(fontSize: 14)),
  );

  Widget _machineTile(OrderMachine m) {
    final chosen = m.id == _machineId;
    final holds = _holding(m.id)?.quantity;
    final note = [
      if (!m.takesWork) m.statusLabel else if (m.kind.isNotEmpty) m.kind,
      if (holds != null) 'holds ${piecesLabel(holds)}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: chosen
            ? SoftErpTheme.accent.withValues(alpha: 0.10)
            : SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: ValueKey<String>('hand_out_machine_${m.id}'),
          borderRadius: BorderRadius.circular(10),
          onTap: m.takesWork && !_saving
              ? () => setState(() {
                  _machineId = m.id;
                  _error = null;
                })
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
                  color: !m.takesWork
                      ? SoftErpTheme.border
                      : chosen
                      ? SoftErpTheme.accent
                      : SoftErpTheme.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    m.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: m.takesWork
                          ? SoftErpTheme.textPrimary
                          : SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
                if (note.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text(
                      note,
                      textAlign: TextAlign.right,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        color: m.takesWork
                            ? SoftErpTheme.textSecondary
                            : SoftErpTheme.warningText,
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

class _LogPiecesDialog extends StatefulWidget {
  const _LogPiecesDialog({
    required this.jobs,
    required this.part,
    required this.machineId,
    this.nodeKey,
  });

  final WorkOrdersProvider jobs;
  final WorkOrderRecord part;
  final int? machineId;

  /// The stage the machine holds pieces at, on a job kept as lots.
  final String? nodeKey;

  @override
  State<_LogPiecesDialog> createState() => _LogPiecesDialogState();
}

class _LogPiecesDialogState extends State<_LogPiecesDialog> {
  final TextEditingController _good = TextEditingController();
  final TextEditingController _scrap = TextEditingController(text: '0');
  final TextEditingController _note = TextEditingController();
  int? _machineId;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final held = widget.part.machines;
    _machineId =
        widget.machineId ?? (held.length == 1 ? held.single.machineId : null);
  }

  @override
  void dispose() {
    _good.dispose();
    _scrap.dispose();
    _note.dispose();
    super.dispose();
  }

  bool get _asksMachine =>
      widget.machineId == null && widget.part.machines.length > 1;

  int? _count(TextEditingController from) =>
      from.text.trim().isEmpty ? 0 : piecesTyped(from.text);

  bool get _ready {
    final good = _count(_good);
    final scrap = _count(_scrap);
    return good != null &&
        scrap != null &&
        good + scrap > 0 &&
        (!_asksMachine || _machineId != null);
  }

  Future<void> _save() async {
    if (_saving || !_ready) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final after = await widget.jobs.recordProgress(
      widget.part.id,
      machineId: _machineId,
      completedDelta: _count(_good),
      scrapDelta: _count(_scrap),
      note: _note.text,
      nodeKey: widget.nodeKey,
    );
    if (!mounted) return;
    if (after == null) {
      setState(() {
        _saving = false;
        _error = widget.jobs.errorMessage ?? 'The pieces were not recorded.';
      });
      return;
    }
    Navigator.of(context).pop(after);
  }

  @override
  Widget build(BuildContext context) {
    final part = widget.part;
    final node = widget.nodeKey;
    final id = _machineId;
    final held = node != null && id != null
        ? part.heldAt(id, node)
        : part.heldBy(_machineId);
    Widget field(String label, TextEditingController to, String key) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: _label),
        const SizedBox(height: 8),
        TextField(
          key: ValueKey<String>(key),
          controller: to,
          autofocus: key == 'log_good',
          keyboardType: TextInputType.number,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            suffixText: 'pcs',
            errorText: _count(to) == null ? 'A whole number.' : null,
            errorStyle: const TextStyle(fontSize: 14),
          ),
          onChanged: (_) => setState(() => _error = null),
          onSubmitted: (_) => _save(),
        ),
      ],
    );
    return _Ask(
      title: held == null
          ? 'Pieces made of ${part.itemName}'
          : 'Pieces made on ${held.machineName}',
      error: _error,
      saving: _saving,
      actionKey: const ValueKey<String>('log_save'),
      action: 'Record',
      onAction: _ready ? _save : null,
      children: [
        Text(
          held == null
              ? '${formatIndianNumber(part.completedQty)} of '
                    '${piecesLabel(part.targetQty)} made so far.'
              : '${part.itemName}: ${formatIndianNumber(held.completedQty)} '
                    'of ${piecesLabel(held.quantity)} made so far.',
          style: _soft,
        ),
        if (_asksMachine) ...[
          const SizedBox(height: 16),
          Text('Which machine made them?', style: _label),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final one in part.machines)
                ChoiceChip(
                  key: ValueKey<String>('log_machine_${one.machineId}'),
                  label: Text(
                    one.machineName,
                    style: const TextStyle(fontSize: 14),
                  ),
                  selected: _machineId == one.machineId,
                  onSelected: (_) => setState(() => _machineId = one.machineId),
                ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: field('Good', _good, 'log_good')),
            const SizedBox(width: 12),
            Expanded(child: field('Rejected', _scrap, 'log_scrap')),
          ],
        ),
        const SizedBox(height: 16),
        Text('Note', style: _label),
        const SizedBox(height: 8),
        TextField(
          controller: _note,
          style: const TextStyle(fontSize: 15),
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'Operator or shift, if it helps',
          ),
          onSubmitted: (_) => _save(),
        ),
      ],
    );
  }
}

class _SaveAsItemDialog extends StatefulWidget {
  const _SaveAsItemDialog({required this.jobs, required this.part});

  final WorkOrdersProvider jobs;
  final WorkOrderRecord part;

  @override
  State<_SaveAsItemDialog> createState() => _SaveAsItemDialogState();
}

class _SaveAsItemDialogState extends State<_SaveAsItemDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.part.itemName,
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || _name.text.trim().isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final saved = await widget.jobs.saveAsItem(
      widget.part.id,
      name: _name.text,
    );
    if (!mounted) return;
    if (saved == null) {
      setState(() {
        _saving = false;
        _error = widget.jobs.errorMessage ?? 'The part was not saved.';
      });
      return;
    }
    Navigator.of(context).pop(saved);
  }

  @override
  Widget build(BuildContext context) {
    final part = widget.part;
    final kept = [
      if (part.cadFileName.isNotEmpty) 'its 3D file',
      if (part.programFileName.isNotEmpty) 'its CNC program',
    ].join(' and ');
    return _Ask(
      title: 'Save as item',
      error: _error,
      saving: _saving,
      actionKey: const ValueKey<String>('save_as_item_confirm'),
      action: 'Save item',
      onAction: _name.text.trim().isEmpty ? null : _save,
      children: [
        Text(
          'Puts this part in Masters → Items'
          '${kept.isEmpty ? '' : ', with $kept'}. The order stays as it is.',
          style: _soft,
        ),
        const SizedBox(height: 16),
        Text('Item name', style: _label),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey<String>('save_as_item_name'),
          controller: _name,
          autofocus: true,
          style: const TextStyle(fontSize: 16),
          decoration: const InputDecoration(border: OutlineInputBorder()),
          onChanged: (_) => setState(() => _error = null),
          onSubmitted: (_) => _save(),
        ),
      ],
    );
  }
}
