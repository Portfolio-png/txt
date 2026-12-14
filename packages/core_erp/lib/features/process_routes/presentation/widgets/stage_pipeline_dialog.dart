import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../../data/process_route_service.dart';
import '../../domain/stage_pipeline.dart';

/// Makes a pipeline, or changes [pipeline]: its name, its stages in order,
/// and whether new orders use it.
///
/// Answers true when the list of pipelines changed, with the one saved in
/// [onSaved].
Future<bool> showStagePipelineDialog(
  BuildContext context, {
  required ProcessRouteService service,
  StagePipeline? pipeline,
  required ValueChanged<StagePipeline> onSaved,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _StagePipelineDialog(
        service: service,
        pipeline: pipeline,
        onSaved: onSaved,
      ),
    ) ??
    false;

class _StagePipelineDialog extends StatefulWidget {
  const _StagePipelineDialog({
    required this.service,
    required this.pipeline,
    required this.onSaved,
  });

  final ProcessRouteService service;
  final StagePipeline? pipeline;
  final ValueChanged<StagePipeline> onSaved;

  @override
  State<_StagePipelineDialog> createState() => _StagePipelineDialogState();
}

class _StagePipelineDialogState extends State<_StagePipelineDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.pipeline?.name ?? '',
  );
  final TextEditingController _newStage = TextEditingController();
  final FocusNode _newStageFocus = FocusNode();
  final ScrollController _scroll = ScrollController();
  late final List<String> _stages = [
    for (final stage in widget.pipeline?.stages ?? const <PipelineStage>[])
      stage.name,
  ];
  late bool _isDefault = widget.pipeline?.isDefault ?? false;
  bool _saving = false;
  String? _error;

  bool get _wasDefault => widget.pipeline?.isDefault ?? false;

  static TextStyle get _soft =>
      TextStyle(fontSize: 14, height: 1.35, color: SoftErpTheme.textSecondary);

  @override
  void dispose() {
    _name.dispose();
    _newStage.dispose();
    _newStageFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _add() {
    final name = _newStage.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) return;
    if (_stages.any((s) => s.toLowerCase() == name.toLowerCase())) {
      setState(() => _error = '$name is already a stage of this pipeline.');
      return;
    }
    setState(() {
      _stages.add(name);
      _error = null;
    });
    _newStage.clear();
    _newStageFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  /// What stops a save, in words; null when nothing does.
  String? get _missing {
    if (_name.text.trim().isEmpty) return 'Give the pipeline a name.';
    if (_stages.isEmpty) return 'Add at least one stage.';
    return null;
  }

  Future<void> _run(Future<void> Function() work) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await work();
      if (mounted) Navigator.of(context).pop(true);
    } on ProcessRouteException catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error.message.startsWith('Could not reach')
            ? 'The server could not be reached, so nothing was saved. Try '
                  'again.'
            : error.message;
      });
    }
  }

  Future<void> _save() => _run(() async {
    // A stage typed and not yet added was meant to be one.
    final typed = _newStage.text.trim();
    final saved = await widget.service.savePipeline(
      id: widget.pipeline?.id,
      name: _name.text.trim(),
      stages: [..._stages, if (typed.isNotEmpty) typed],
      isDefault: _isDefault,
    );
    widget.onSaved(saved);
  });

  Future<void> _delete() async {
    final pipeline = widget.pipeline!;
    final sure = await showConfirmDialog(
      context,
      title: 'Delete ${pipeline.name}?',
      message:
          'New orders can no longer be given it. Orders already going through '
          'it keep their stages.',
    );
    if (!sure || !mounted) return;
    await _run(() => widget.service.retirePipeline(pipeline.id));
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.pipeline != null;
    final missing = _missing;
    return AlertDialog(
      backgroundColor: SoftErpTheme.cardSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(
        editing ? 'Change ${widget.pipeline!.name}' : 'New pipeline',
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: SoftErpTheme.textPrimary,
        ),
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey<String>('pipeline_name'),
              controller: _name,
              autofocus: !editing,
              style: const TextStyle(fontSize: 15),
              decoration: const InputDecoration(
                labelText: 'What to call it',
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() => _error = null),
            ),
            const SizedBox(height: 14),
            Text(
              editing
                  ? 'Drag a stage to move it. Orders already running keep the '
                        'stages they were given.'
                  : 'The stages an order goes through, in order. Drag one to '
                        'move it.',
              style: _soft,
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ReorderableListView.builder(
                key: const ValueKey<String>('pipeline_stages'),
                scrollController: _scroll,
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                itemCount: _stages.length,
                onReorder: (from, to) => setState(() {
                  _stages.insert(
                    to > from ? to - 1 : to,
                    _stages.removeAt(from),
                  );
                }),
                itemBuilder: (context, i) => _row(i),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('pipeline_new_stage'),
                    controller: _newStage,
                    focusNode: _newStageFocus,
                    style: const TextStyle(fontSize: 15),
                    decoration: const InputDecoration(
                      labelText: 'Add a stage',
                      hintText: 'Anodising',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  key: const ValueKey<String>('pipeline_add_stage'),
                  onPressed: _add,
                  child: const Text('Add', style: TextStyle(fontSize: 15)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              key: const ValueKey<String>('pipeline_default'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _isDefault,
              onChanged: _wasDefault
                  ? null
                  : (on) => setState(() => _isDefault = on ?? false),
              title: const Text(
                'New orders use this one',
                style: TextStyle(fontSize: 15),
              ),
              subtitle: _wasDefault
                  ? Text(
                      'To change that, tick it on another pipeline.',
                      style: _soft,
                    )
                  : null,
            ),
            if (_error ?? missing case final String said) ...[
              const SizedBox(height: 4),
              Text(
                said,
                key: const ValueKey<String>('pipeline_error'),
                style: _error == null
                    ? _soft
                    : TextStyle(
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
      actions: [
        if (editing)
          Tooltip(
            message: _wasDefault
                ? 'New orders use this one. Make another the one they use '
                      'first.'
                : '',
            child: TextButton(
              key: const ValueKey<String>('pipeline_delete'),
              onPressed: _saving || _wasDefault ? null : _delete,
              child: const Text('Delete', style: TextStyle(fontSize: 15)),
            ),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel', style: TextStyle(fontSize: 15)),
        ),
        FilledButton(
          key: const ValueKey<String>('pipeline_save'),
          onPressed: _saving || missing != null ? null : _save,
          child: Text(
            _saving ? 'Saving…' : 'Save',
            style: const TextStyle(fontSize: 15),
          ),
        ),
      ],
    );
  }

  Widget _row(int i) => Padding(
    key: ValueKey<String>('pipeline_stage_${_stages[i]}'),
    padding: const EdgeInsets.only(bottom: 6),
    child: Material(
      color: SoftErpTheme.sectionSurface,
      borderRadius: BorderRadius.circular(10),
      child: Row(
        children: [
          ReorderableDragStartListener(
            index: i,
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Icon(
                  Icons.drag_indicator_rounded,
                  size: 20,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
          ),
          SizedBox(width: 26, child: Text('${i + 1}', style: _soft)),
          Expanded(
            child: Text(
              _stages[i],
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.textPrimary,
              ),
            ),
          ),
          IconButton(
            key: ValueKey<String>('pipeline_remove_${_stages[i]}'),
            onPressed: () => setState(() {
              _stages.removeAt(i);
              _error = null;
            }),
            icon: const Icon(Icons.close_rounded, size: 20),
          ),
        ],
      ),
    ),
  );
}
