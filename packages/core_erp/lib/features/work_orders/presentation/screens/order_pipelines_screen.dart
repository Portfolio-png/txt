import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/screen_keys.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/soft_master_data.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/stage_pipeline.dart';
import '../../domain/work_order_models.dart';
import '../widgets/pipeline_builder.dart';
import '../widgets/pipeline_journal.dart' show PipelineKeyPlaces, isTypingIn;
import '../widgets/pipeline_node.dart' show pipelineRefusal, tidyPipelineName;

/// The pipelines an order can go through, as a master (owner, 2026-12-15:
/// "give pipeline tab in masters"): all of them at the left, and the one
/// chosen at the right, drawn in the builder (doc 21, 2026-12-19): the shop
/// draws its own process, splits and decisions included, as versions.
class OrderPipelinesScreen extends StatefulWidget {
  const OrderPipelinesScreen({super.key, this.machines = _none});

  /// The machines a stage can be done with, as they are when it is asked.
  final List<OrderMachine> Function() machines;

  static List<OrderMachine> _none() => const <OrderMachine>[];

  /// Ctrl+N: told to the screen that is open, which starts a new one.
  static final ValueNotifier<int> newAsked = ValueNotifier<int>(0);

  @override
  State<OrderPipelinesScreen> createState() => _OrderPipelinesScreenState();
}

class _OrderPipelinesScreenState extends State<OrderPipelinesScreen> {
  /// The pipeline being made.
  static const int _new = 0;

  /// Null until they are read.
  List<StagePipeline>? _pipelines;
  bool _failed = false;
  int? _chosen;

  /// Delete was pressed once; the next press does it.
  bool _sure = false;
  bool _deleting = false;

  /// A new one is being named; Make Pipeline makes it as a draft to draw.
  bool _making = false;
  final TextEditingController _newName = TextEditingController();
  String? _newError;
  bool _savingNew = false;

  /// The chosen one's name, changed on its own.
  final TextEditingController _name = TextEditingController();
  String? _nameError;
  bool _renaming = false;

  final FocusNode _nameFocus = FocusNode(debugLabel: 'pipeline_name');

  /// The list of pipelines, when it holds the keys (doc 22, "Keyboard
  /// path"): ↑ ↓ choose, → or Enter go onto its nodes, ← or Esc back to the
  /// sidebar, + makes a new one.
  final FocusNode _listKeys = FocusNode(debugLabel: 'pipelines_list');

  /// The three places the keys go: the list, the name, the nodes.
  final PipelineKeyPlaces _places = PipelineKeyPlaces();

  /// Opened by a click or Ctrl+Tab: the list takes the keys once it is
  /// read. Opened by Tab on the sidebar: the sidebar keeps them.
  bool _arriving = true;

  ProcessRouteService get _service => context.read<ProcessRouteService>();

  @override
  void initState() {
    super.initState();
    OrderPipelinesScreen.newAsked.addListener(_startNew);
    _name.addListener(_changed);
    _newName.addListener(_changed);
    _listKeys.addListener(_changed);
    _places
      ..toList = _toList
      ..toName = _toName;
    ScreenKeys.enter = _enterFromSidebar;
    HardwareKeyboard.instance.addHandler(_jump);
    _arriving = !ScreenKeys.walkedJustNow;
    unawaited(_load());
  }

  @override
  void dispose() {
    OrderPipelinesScreen.newAsked.removeListener(_startNew);
    HardwareKeyboard.instance.removeHandler(_jump);
    if (ScreenKeys.enter == _enterFromSidebar) ScreenKeys.enter = null;
    _newName.dispose();
    _name.dispose();
    _nameFocus.dispose();
    _listKeys.removeListener(_changed);
    _listKeys.dispose();
    super.dispose();
  }

  // -- the keys ---------------------------------------------------------------

  void _toList() {
    _places.stopWaiting();
    _listKeys.requestFocus();
  }

  /// The open pipeline's name box, when one is open.
  void _toName() {
    _places.stopWaiting();
    if (_chosen == _new && _making || _pipeline != null) {
      _nameFocus.requestFocus();
    }
  }

  /// → or Enter on the sidebar's Pipelines: into the list.
  bool _enterFromSidebar() {
    if (!mounted) return false;
    final first = _pipelines?.firstOrNull?.id;
    if (_chosen == null && first != null) _choose(first);
    _toList();
    return true;
  }

  /// Once the list is read: it takes the keys, unless the sidebar is being
  /// walked or something is being typed.
  void _arrive() {
    if (!mounted || !_arriving) return;
    _arriving = false;
    if (isTypingIn(FocusManager.instance.primaryFocus)) return;
    _toList();
  }

  /// Ctrl+Shift+1 the list, 2 the name, 3 the nodes, from anywhere while the
  /// screen is open (the sidebar too). Control on the Mac as well: ⌘⇧3 is
  /// its screenshot. Matched by the key's place, since Shift+1 types "!".
  bool _jump(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return false;
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed ||
        !keyboard.isShiftPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    final place = _placeOf(event);
    if (place == null) return false;
    // A dialog over the screen keeps its keys.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    switch (place) {
      case 1:
        _toList();
      case 2:
        _toName();
      default:
        _places.toNodes();
    }
    return true;
  }

  static int? _placeOf(KeyEvent event) {
    const physical = <PhysicalKeyboardKey>[
      PhysicalKeyboardKey.digit1,
      PhysicalKeyboardKey.digit2,
      PhysicalKeyboardKey.digit3,
    ];
    const logical = <LogicalKeyboardKey>[
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
    ];
    for (var i = 0; i < 3; i++) {
      if (event.physicalKey == physical[i] || event.logicalKey == logical[i]) {
        return i + 1;
      }
    }
    return null;
  }

  static bool _isEnter(KeyEvent event) =>
      event.logicalKey == LogicalKeyboardKey.enter ||
      event.logicalKey == LogicalKeyboardKey.numpadEnter;

  KeyEventResult _onListKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final ids = <int>[
      for (final one in _pipelines ?? const <StagePipeline>[]) one.id,
      if (_making) _new,
    ];
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      if (ids.isNotEmpty) {
        final at = ids.indexOf(_chosen ?? -1);
        final by = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
        _choose(ids[at < 0 ? 0 : (at + by).clamp(0, ids.length - 1)]);
      }
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowRight || _isEnter(event)) {
      if (_chosen == _new && _making) {
        _toName();
      } else if (_pipeline == null && ids.isNotEmpty) {
        _choose(ids.first);
      } else {
        _places.toNodes();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.escape) {
      final back = ScreenKeys.backToSidebar;
      if (back == null) return KeyEventResult.ignored;
      back();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.numpadAdd ||
        event.character == '+' ||
        event.character == '=') {
      _startNew();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The name box's own keys: Esc puts the name back (a new one is put
  /// away) and leaves, ↓ is Enter. Nothing while a word is being composed.
  Widget _nameKeys(Widget field, {required bool making}) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, event) {
      if (event is KeyUpEvent) return KeyEventResult.ignored;
      final typing = making ? _newName : _name;
      if (typing.value.composing.isValid) return KeyEventResult.ignored;
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.escape) {
        if (making) {
          setState(_putAwayNew);
          _toList();
        } else {
          setState(() {
            _name.text = _pipeline?.name ?? '';
            _nameError = null;
          });
          _places.toNodes();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown && !making) {
        unawaited(_nameDone());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: field,
  );

  /// Enter in the name: a changed name is kept, then onto the nodes; a
  /// refused one keeps the cursor, its reason under it.
  Future<void> _nameDone() async {
    final pipeline = _pipeline;
    if (pipeline == null) return;
    final typed = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (typed.isEmpty) return;
    if (typed != pipeline.name) {
      await _rename(pipeline);
      if (!mounted || _nameError != null) return;
    }
    _places.toNodes();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  StagePipeline? get _pipeline =>
      _pipelines?.where((one) => one.id == _chosen).firstOrNull;

  Future<void> _load() async {
    try {
      final read = await _service.pipelines();
      if (!mounted) return;
      final was = _pipeline;
      setState(() {
        _pipelines = read;
        _failed = false;
        if (_chosen != _new && !read.any((one) => one.id == _chosen)) {
          _chosen = read.firstOrNull?.id;
        }
        _followName(was);
      });
      if (_arriving) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _arrive());
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  /// The name field shows the chosen one's name, unless it was being changed.
  void _followName(StagePipeline? was) {
    final now = _pipeline;
    if (now == null) return;
    if (was?.id != now.id || _name.text.trim() == (was?.name ?? '')) {
      _name.text = now.name;
      _nameError = null;
    }
  }

  void _choose(int id) => setState(() {
    final was = _pipeline;
    _chosen = id;
    _sure = false;
    if (was?.id != id) {
      _name.text = _pipeline?.name ?? '';
      _nameError = null;
    }
  });

  void _startNew() {
    if (!_making) {
      _making = true;
      _newName.clear();
      _newError = null;
    }
    _choose(_new);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nameFocus.requestFocus();
    });
  }

  void _putAwayNew() {
    _making = false;
    if (_chosen == _new) _choose(_pipelines?.firstOrNull?.id ?? _new);
  }

  /// Makes the new pipeline as a draft, Start then End, and opens it in the
  /// builder.
  Future<void> _saveNew() async {
    setState(() {
      _savingNew = true;
      _newError = null;
    });
    try {
      final made = await _service.createDrawnPipeline(
        tidyPipelineName(_newName.text),
      );
      if (!mounted) return;
      _making = false;
      _chosen = made.pipelineId;
      await _load();
      if (!mounted) return;
      setState(() {
        _chosen = made.pipelineId;
        _name.text = made.name;
        _nameError = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _places.toNodes();
      });
    } catch (error) {
      if (mounted) setState(() => _newError = pipelineRefusal(error));
    } finally {
      if (mounted) setState(() => _savingNew = false);
    }
  }

  /// [saved] as the server kept it: drawn at once, then all read again.
  void _saved(StagePipeline saved) {
    final was = _pipeline;
    setState(() {
      final all = [...?_pipelines];
      final at = all.indexWhere((one) => one.id == saved.id);
      if (at < 0) {
        all.add(saved);
      } else {
        all[at] = saved;
      }
      _pipelines = all;
      _chosen = saved.id;
      _followName(was);
    });
    unawaited(_load());
  }

  /// Renames it, and only that: no version is made.
  Future<void> _rename(StagePipeline pipeline) async {
    setState(() {
      _renaming = true;
      _nameError = null;
    });
    StagePipeline? saved;
    try {
      saved = await _service.renameStagePipeline(
        pipeline.id,
        tidyPipelineName(_name.text),
      );
    } catch (error) {
      _nameError = pipelineRefusal(error);
    }
    if (!mounted) return;
    setState(() => _renaming = false);
    if (saved == null) return;
    _name.text = saved.name;
    _saved(saved);
  }

  /// The pipeline being made the default, while the server is asked.
  int? _defaulting;

  /// Makes [id] the one New Order starts with, straight from the list.
  Future<void> _makeDefault(int id) async {
    setState(() => _defaulting = id);
    try {
      final made = await _service.makeDefaultPipeline(id);
      await _load();
      if (mounted) {
        showAppToast(
          context,
          'New orders now use ${made.name}.',
          kind: AppToastKind.success,
        );
      }
    } catch (error) {
      if (mounted) {
        showAppToast(context, '$error', kind: AppToastKind.error);
      }
    } finally {
      if (mounted) setState(() => _defaulting = null);
    }
  }

  Future<void> _delete(StagePipeline pipeline) async {
    if (!_sure) return setState(() => _sure = true);
    setState(() => _deleting = true);
    try {
      await _service.retirePipeline(pipeline.id);
      if (!mounted) return;
      _sure = false;
      await _load();
    } catch (error) {
      if (mounted) {
        showAppToast(
          context,
          error is ProcessRouteException ? error.message : '$error',
          kind: AppToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) => SoftMasterDataPage(
    title: 'Pipelines',
    action: AppButton(
      key: const ValueKey<String>('pipelines_new'),
      label: 'New Pipeline',
      icon: Icons.add,
      onPressed: _startNew,
    ),
    toolbar: const SizedBox.shrink(),
    // Ctrl+S / ⌘S from the list or the name; the builder answers its own.
    body: CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            _places.publish?.call(),
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () =>
            _places.publish?.call(),
      },
      child: _body(),
    ),
  );

  Widget _body() {
    final all = _pipelines;
    if (all == null) {
      return Center(
        child: _failed
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'The server could not be reached.',
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                  TextButton(
                    key: const ValueKey<String>('pipelines_retry'),
                    onPressed: _load,
                    child: const Text(
                      'Try again',
                      style: TextStyle(fontSize: 14),
                    ),
                  ),
                ],
              )
            : const CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final pipeline = _pipeline;
    final Widget? open = _chosen == _new && _making
        ? KeyedSubtree(
            key: const ValueKey<String>('new'),
            child: _writingNew(),
          )
        : pipeline != null
        ? KeyedSubtree(key: ValueKey<int>(pipeline.id), child: _kept(pipeline))
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 280,
            child: Focus(
              focusNode: _listKeys,
              onKeyEvent: _onListKey,
              child: DecoratedBox(
                // Where the keys are: the list outlined while it holds them.
                position: DecorationPosition.foreground,
                decoration: _listKeys.hasFocus
                    ? BoxDecoration(
                        border: Border.all(
                          color: SoftErpTheme.accent,
                          width: 2,
                        ),
                        borderRadius: BorderRadius.circular(16),
                      )
                    : const BoxDecoration(),
                child: Material(
              type: MaterialType.transparency,
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  for (final one in all)
                    _row(
                      id: one.id,
                      name: one.name,
                      said: _said(one),
                      isDefault: one.isDefault,
                    ),
                  if (_making)
                    _row(id: _new, name: 'New pipeline', said: 'Not made yet'),
                ],
              ),
            ),
              ),
            ),
          ),
          VerticalDivider(width: 1, color: SoftErpTheme.border),
          Expanded(
            child: open == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
                    child: open,
                  ),
          ),
        ],
      ),
    );
  }

  /// What the list says of [one]: its published version and stages, and
  /// whether a draft is being drawn.
  String _said(StagePipeline one) {
    final stages = one.stages.length == 1
        ? '1 stage'
        : '${one.stages.length} stages';
    final published = switch (one.version) {
      null => 'Not published',
      final v when one.shape == 'list' => 'v$v · $stages',
      // Its pieces are divided on the floor (doc 21 P4).
      final v when one.lots => 'v$v · splits or decides',
      // Its ways are chosen as the order is taken (doc 21 P3).
      final v when one.forOrders => 'v$v · ways chosen with the order',
      final v => 'v$v · splits or decides',
    };
    return one.hasDraft ? '$published · draft open' : published;
  }

  Widget _row({
    required int id,
    required String name,
    required String said,
    bool isDefault = false,
  }) {
    final chosen = id == _chosen;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: chosen ? SoftErpTheme.accentSurface : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: ValueKey<String>('pipelines_row_$name'),
          onTap: () {
            _choose(id);
            _toList();
          },
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: SoftErpTheme.textPrimary,
                        ),
                      ),
                      Text(
                        said,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (id != _new)
                  _defaulting == id
                      ? const Padding(
                          padding: EdgeInsets.all(10),
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : IconButton(
                          key: ValueKey<String>('pipelines_default_$name'),
                          tooltip: isDefault
                              ? 'Default: new orders use this one'
                              : 'Make default',
                          onPressed: isDefault || _defaulting != null
                              ? null
                              : () => _makeDefault(id),
                          icon: Icon(
                            isDefault
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            size: 22,
                            color: isDefault
                                ? SoftErpTheme.accentInk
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

  /// A pipeline being named. Make Pipeline makes it as a draft, Start then
  /// End, drawn in the builder.
  Widget _writingNew() {
    final why = _newName.text.trim().isEmpty ? 'Add a name' : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SizedBox(
              width: 520,
              child: LabelledField(
                label: 'Pipeline Name',
                child: _nameKeys(making: true, TextField(
                  key: const ValueKey<String>('pipeline_name'),
                  controller: _newName,
                  focusNode: _nameFocus,
                  enabled: !_savingNew,
                  style: const TextStyle(fontSize: 16),
                  decoration: labelledFieldDecoration(
                    hintText: 'What to call it',
                    errorText: _newError,
                  ).copyWith(errorStyle: const TextStyle(fontSize: 14)),
                  onEditingComplete: () {},
                  // Read when Enter comes, not from the last drawing.
                  onSubmitted: (_) {
                    if (_newName.text.trim().isNotEmpty && !_savingNew) {
                      _saveNew();
                    }
                  },
                )),
              ),
            ),
            const SizedBox(width: 10),
            AppButton(
              key: const ValueKey<String>('pipeline_cancel'),
              label: 'Cancel',
              variant: AppButtonVariant.secondary,
              onPressed: _savingNew ? null : () => setState(_putAwayNew),
            ),
            const SizedBox(width: 10),
            Tooltip(
              message: why ?? '',
              child: AppButton(
                key: const ValueKey<String>('pipeline_save'),
                label: 'Make Pipeline',
                isLoading: _savingNew,
                onPressed: _savingNew || why != null ? null : _saveNew,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// A kept pipeline: its name with its own Save, and its drawing in the
  /// builder.
  Widget _kept(StagePipeline pipeline) {
    final typed = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final renamed = typed != pipeline.name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 564),
              child: SizedBox(
                width: 564,
                child: LabelledField(
                  label: 'Pipeline Name',
                  child: _nameKeys(making: false, TextField(
                    key: const ValueKey<String>('pipeline_name'),
                    controller: _name,
                    focusNode: _nameFocus,
                    enabled: !_renaming,
                    style: const TextStyle(fontSize: 16),
                    decoration: labelledFieldDecoration(
                      hintText: 'What to call it',
                      errorText: _nameError,
                    ).copyWith(errorStyle: const TextStyle(fontSize: 14)),
                    onEditingComplete: () {},
                    onSubmitted: (_) => unawaited(_nameDone()),
                  )),
                ),
              ),
            ),
            if (renamed) ...[
              const SizedBox(width: 10),
              AppButton(
                key: const ValueKey<String>('pipeline_rename_cancel'),
                label: 'Cancel',
                variant: AppButtonVariant.secondary,
                onPressed: _renaming
                    ? null
                    : () => setState(() {
                        _name.text = pipeline.name;
                        _nameError = null;
                      }),
              ),
              const SizedBox(width: 10),
              Tooltip(
                message: typed.isEmpty ? 'Give the pipeline a name' : '',
                child: AppButton(
                  key: const ValueKey<String>('pipeline_rename_save'),
                  label: 'Save Name',
                  isLoading: _renaming,
                  onPressed: _renaming || typed.isEmpty
                      ? null
                      : () => _rename(pipeline),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
        Expanded(
          child: PipelineBuilder(
            key: ValueKey<int>(pipeline.id),
            pipeline: pipeline,
            onChanged: () => unawaited(_load()),
            machines: widget.machines,
            places: _places,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Tooltip(
              message: pipeline.isDefault
                  ? 'New orders use this one. Make another the one they use '
                        'first'
                  : 'Orders already going through it keep their stages',
              child: AppButton(
                key: const ValueKey<String>('pipeline_delete'),
                label: _sure ? 'Delete it?' : 'Delete Pipeline',
                variant: AppButtonVariant.secondary,
                isLoading: _deleting,
                onPressed: _deleting || pipeline.isDefault
                    ? null
                    : () => _delete(pipeline),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
