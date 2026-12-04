import 'dart:async';

import '../../../../core/widgets/length_unit_field.dart' show unitPickerWidth;
import 'package:flutter/material.dart';

import '../../../../core/widgets/pick_or_type_field.dart';

import '../../../../sheet/sheet_engine.dart';
import '../../../../sheet/sheet_style.dart';
import '../../../../sheet/widgets/sheet_step.dart';
import '../../../../sheet/widgets/coloured_tabs.dart';
import 'package:provider/provider.dart';

import '../../../../core/app_flow_hooks.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/services/entity_photos.dart';
import '../../../../core/widgets/mini_photo.dart';
import '../../../../sheet/widgets/sheet_save_button.dart';
import '../../../../sheet/widgets/tucked_save_row.dart';
import '../../../../core/widgets/force_capacity_field.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../../core/widgets/fit_to_text.dart';
import '../../../groups/domain/group_inputs.dart';
import '../../../groups/presentation/group_picker_field.dart';
import '../../../groups/presentation/providers/groups_provider.dart';
import '../../../machines/domain/machine_no.dart';
import '../../domain/item_definition.dart';
import 'part_photo_gallery.dart';

/// The "Machine in Plant" sheet, beside the part that runs on it.
///
/// | Machine Type | Machine Make | D O M | Feeder | Running Hrs | Stroke/Min |
/// | Capacity | Machine No | Die Type |
///
/// **A part runs on as many machines as it needs** — a press and a punching
/// machine, or two presses of different tonnage. They are listed above the
/// sheet, and tapping one loads it in to be corrected, exactly as the Die
/// section works. The sheet is one form with two jobs and its heading says
/// which.
///
/// A machine entered here is a **row in the machines master**: it shows up on
/// the Machines screen, can be found by its number, and can be linked to
/// another part later. Taking it off a part **unlinks** it — a press is a
/// press, and not running this part is not being scrapped.
///
/// The write goes through [AppFlowHooks.createMachineFromSheet] because
/// `Machine` lives in the app, not in this package. Linking is this package's
/// job, since `ItemsProvider` is here, and the two steps stay separate so a
/// link that fails cannot lose a machine that was already made.
class PartMachineSection extends StatefulWidget {
  const PartMachineSection({
    super.key,
    this.lineKey,
    required this.part,
    required this.partCode,
    required this.partLabel,
    required this.busy,
    required this.staged,
    required this.onStage,
    required this.onUnstage,
    required this.onMachinesChanged,
    this.framed = true,
    this.onHeading,
    this.dieType = '',
    this.onDirtyChanged,
    this.flow,
  });

  /// The keyboard's order of the screen's steps; the machine form is one.
  final SheetFlow? flow;

  /// The machine form's step id.
  static const Object step = 'machine';

  /// Told when the sheet starts or stops holding a machine that is typed but
  /// not held or saved — so the host can warn before leaving with it.
  final ValueChanged<bool>? onDirtyChanged;

  /// Whether the section draws its own card. Off where a host already frames
  /// it — the item sheet's section card — so it is not a card inside a card.
  final bool framed;

  /// Where the host shows the section's heading — the item sheet's title
  /// bar, as a chip like the part's own code: [label] muted, [value] (a
  /// code; null while there is none yet) bold. "New machine for part code:
  /// SADP48", "Editing machine: D-12". Set, the section stops drawing it
  /// itself and reports it here whenever it changes.
  final ValueChanged<({String label, String? value})>? onHeading;

  /// The die form's type ("Cutting", or one typed in), filled into Die Type:
  /// the die this machine runs is the one just described above it. Only
  /// fills an empty Die Type, or one still holding what was filled before —
  /// never a word somebody typed there themselves.
  final String dieType;

  /// The sheet line this is typed for. A different line is a different part
  /// — saved or not — so what was typed for the last one is cleared.
  final Object? lineKey;

  /// The part the sheet is about, or null while it is still being typed.
  ///
  /// Null no longer means "wait": it means everything Add does is HELD until
  /// the part is made.
  final ItemDefinition? part;

  /// The code the part has, or the one being suggested as its name is typed.
  /// Only used for the heading here — a machine's number comes from its type.
  final String partCode;
  final String partLabel;

  final bool busy;

  /// Machines held for a part that does not exist yet, newest last.
  final List<MachineSheetDraft> staged;

  /// Holds one. The wizard owns the list, because the create path flushes it
  /// and the close path warns about it.
  final ValueChanged<MachineSheetDraft> onStage;
  final ValueChanged<int> onUnstage;

  /// Replaces the machines on the part. Returns null on success, or what went
  /// wrong — a machine that was just made exists either way.
  final Future<String?> Function(List<String> machineIds) onMachinesChanged;

  @override
  State<PartMachineSection> createState() => _PartMachineSectionState();
}

class _PartMachineSectionState extends State<PartMachineSection> {
  final TextEditingController _noController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _makeController = TextEditingController();
  final TextEditingController _yearController = TextEditingController();
  final TextEditingController _feederController = TextEditingController();
  final TextEditingController _hoursController = TextEditingController();
  final TextEditingController _strokesController = TextEditingController();
  final TextEditingController _capacityController = TextEditingController();
  final TextEditingController _feedTypeController = TextEditingController();

  int? _groupId;
  String _capacityUnit = 'Ton';
  CapacityKind _capacityKind = CapacityKind.unknown;

  /// The machine being corrected, or null when the sheet is for a new one.
  String? _editingMachineId;

  /// The HELD machine being corrected, by position, or null.
  int? _editingStagedIndex;

  /// Set once the number is typed over, after which it stops re-deriving — the
  /// same pin the part code and the die code have.
  bool _noPinned = false;

  MachineSheetSuggestions _suggestions = const MachineSheetSuggestions();

  bool _saving = false;
  String? _error;
  String? _notice;
  String? _capacityError;

  /// A machine that was created and could not be linked. Kept so a retry links
  /// it instead of making a second one.
  String? _unlinkedMachineId;

  /// A machine already in the Machines master, picked from Machine No. to
  /// attach (owner, 2026-11-27): its fields are shown to decide by, read
  /// only, and Save attaches it as it is — the sheet never rewrites the
  /// master's record. Null while a new machine is being typed.
  String? _pickedId;

  /// That type's machines in the master that this part does not have yet.
  List<MachineSheetDraft> get _masterOfType {
    if (_groupId == null) return const [];
    final onPart = {for (final m in _machines) m.id};
    final held = {
      for (final d in widget.staged) d.assetId.trim().toUpperCase(),
    };
    return [
      for (final m in _suggestions.machines)
        if (m.groupId == _groupId &&
            !onPart.contains(m.machineId) &&
            !held.contains(m.assetId.trim().toUpperCase()))
          m,
    ];
  }

  /// Machine No. typed or picked: one the master has is that machine,
  /// loaded to decide on; anything else is a new machine, typed as usual.
  void _onNumberChanged() {
    final typed = _noController.text.trim().toUpperCase();
    final match = _masterOfType
        .where((m) => m.assetId.trim().toUpperCase() == typed)
        .firstOrNull;
    setState(() {
      _noPinned = true;
      if (match != null) {
        _pickMachine(match);
      } else if (_pickedId != null) {
        _unpick();
      }
    });
  }

  void _pickMachine(MachineSheetDraft machine) {
    _pickedId = machine.machineId;
    _error = null;
    _capacityError = null;
    _noController.text = machine.assetId;
    _nameController.text = machine.name;
    _makeController.text = machine.machineMake;
    _yearController.text = machine.manufacturedYear?.toString() ?? '';
    _builtOn = machine.manufacturedOn;
    _feederController.text = machine.feederMake;
    _hoursController.text = machine.runningHours?.toString() ?? '';
    _strokesController.text = machine.strokesPerMinute?.toString() ?? '';
    _capacityKind = CapacityKind.fromWire(machine.capacityKind);
    _capacityController.text = formatCapacityFromKgf(
      machine.capacityKgf,
      _capacityUnit,
    );
    _feedTypeController.text = machine.dieFeedType;
    _notice =
        'Machine ${machine.assetId} is in the Machines master — Attach it to '
        'this part, or type another number for a new machine.';
  }

  /// Back to a new machine: what was loaded from the picked one goes.
  void _unpick() {
    _pickedId = null;
    _notice = null;
    _nameController.clear();
    _makeController.clear();
    _yearController.clear();
    _builtOn = null;
    _feederController.clear();
    _hoursController.clear();
    _strokesController.clear();
    _capacityController.clear();
    _capacityKind = CapacityKind.unknown;
    _feedTypeController.clear();
  }

  /// What was last filled into Die Type from the die form.
  String _filledDieType = '';

  /// Fills Die Type from [PartMachineSection.dieType]; see there.
  void _fillDieType() {
    final wanted = widget.dieType.trim();
    if (wanted.isEmpty) return;
    final now = _feedTypeController.text.trim();
    if (now.isNotEmpty && now != _filledDieType) return;
    // Filling is not typing: a clean form stays clean, so it is not taken
    // for unsaved work.
    final wasClean = _clean == null || _snapshot() == _clean;
    _feedTypeController.text = wanted;
    _filledDieType = wanted;
    if (wasClean) _clean = _snapshot();
  }

  /// The form as it stood when last cleared — what "typed since" means for
  /// the keyboard's save prompt. The number counts only once typed over.
  String? _clean;

  /// D.O.M. as picked on the calendar ('YYYY-MM-DD'); its year also goes in
  /// [_yearController], which the machine's year is saved from.
  String? _builtOn;

  String _snapshot() => [
    '$_builtOn',
    _noPinned ? _noController.text : '',
    _nameController.text,
    _makeController.text,
    _yearController.text,
    _feederController.text,
    _hoursController.text,
    _strokesController.text,
    _capacityController.text,
    _feedTypeController.text,
    '$_groupId',
    _capacityUnit,
    _capacityKind.wire,
  ].join('|');

  /// Anything typed or picked since the form was last cleared, or a machine
  /// open for correcting.
  bool get _hasTyped =>
      _unlinkedMachineId != null || _snapshot() != (_clean ??= _snapshot());

  /// Everything off the form, the repeating fields too — the prompt's
  /// Discard.
  void _clearAll() {
    _resetSheet();
    _makeController.clear();
    _feederController.clear();
    _feedTypeController.clear();
    _groupId = null;
    _capacityUnit = 'Ton';
    _rederiveNo();
    _clean = _snapshot();
    _fillDieType();
  }

  /// What the host was last told.
  bool _reportedDirty = false;

  /// A machine typed and not held or saved: a measured field filled, or one
  /// open for correcting, or one made and not yet linked. What repeats down
  /// the sheet (type, maker, dates…) stays after each save on purpose, so it
  /// alone is not unsaved work.
  bool get isDirty {
    if (_unlinkedMachineId != null || _pickedId != null) return true;
    // Open for correcting (its tab chosen): unsaved only once changed.
    // Opening a tab is looking at it, and counted as work it held the sheet
    // open on leaving.
    if (_editingMachineId != null || _editingStagedIndex != null) {
      return _snapshot() != (_clean ??= _snapshot());
    }
    return _nameController.text.trim().isNotEmpty ||
        _yearController.text.trim().isNotEmpty ||
        _hoursController.text.trim().isNotEmpty ||
        _strokesController.text.trim().isNotEmpty ||
        _capacityController.text.trim().isNotEmpty;
  }

  void _reportDirty() {
    final report = widget.onDirtyChanged;
    final dirty = isDirty;
    if (report == null || dirty == _reportedDirty) return;
    _reportedDirty = dirty;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) report(dirty);
    });
  }

  @override
  void initState() {
    super.initState();
    _nameController.addListener(_reportDirty);
    _yearController.addListener(_reportDirty);
    _hoursController.addListener(_reportDirty);
    _strokesController.addListener(_reportDirty);
    _capacityController.addListener(_reportDirty);
    _clean = _snapshot();
    _fillDieType();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadSuggestions());
  }

  @override
  void didUpdateWidget(PartMachineSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dieType != widget.dieType) _fillDieType();
    if (oldWidget.part?.id != widget.part?.id) {
      _corrected.clear();
      // The part being typed was just saved: what is typed here is for it, so
      // it stays. Only moving to another part clears the sheet.
      // (Same line only: from a new, unsaved line onto another part is not
      // that part being saved, and what was typed stayed for the wrong one.)
      if (oldWidget.part == null &&
          isDirty &&
          oldWidget.lineKey == widget.lineKey) {
        _rederiveNo();
        return;
      }
      _resetSheet();
      return;
    }
    // From one new line to another: both have no part yet, but they are not
    // the same part — and a held one being edited belonged to the other line.
    if (oldWidget.lineKey != widget.lineKey) {
      _resetSheet();
      return;
    }
    _forgetCaughtUp();
    if (oldWidget.staged.length != widget.staged.length) _rederiveNo();
    // The machines on the part changed under us. The suggested number counts
    // them, so it has to be recomputed: the second press cannot be offered the
    // first one's number.
    final before = oldWidget.part?.machines.map((m) => m.id).join(',');
    final now = widget.part?.machines.map((m) => m.id).join(',');
    if (before != now && _editingMachineId == null) _rederiveNo();
  }

  @override
  void dispose() {
    _noController.dispose();
    _nameController.dispose();
    _makeController.dispose();
    _yearController.dispose();
    _feederController.dispose();
    _hoursController.dispose();
    _strokesController.dispose();
    _capacityController.dispose();
    _feedTypeController.dispose();
    super.dispose();
  }

  Future<void> _loadSuggestions() async {
    final hook = AppFlowHooks.machineSheetSuggestions;
    if (hook == null || !mounted) return;
    final suggestions = await hook(context);
    if (!mounted) return;
    setState(() => _suggestions = suggestions);
  }

  List<ItemMachineLink> get _machines {
    final stored = widget.part?.machines ?? const <ItemMachineLink>[];
    if (_corrected.isEmpty) return stored;
    return [for (final m in stored) _corrected[m.id] ?? m];
  }

  /// Machines corrected here that the part's own read has not caught up
  /// with. The list is a snapshot: opening a machine again straight after
  /// correcting it loaded the old values, and saving wrote them back.
  final Map<String, ItemMachineLink> _corrected = {};

  void _rememberCorrection(String id, MachineSheetDraft sent) {
    final before = (widget.part?.machines ?? const <ItemMachineLink>[])
        .where((m) => m.id == id)
        .firstOrNull;
    final shaped = _linkFromDraft(sent);
    _corrected[id] = ItemMachineLink(
      id: id,
      name: shaped.name,
      assetId: shaped.assetId,
      photoUrl: before?.photoUrl,
      groupId: shaped.groupId,
      machineType: shaped.machineType,
      machineMake: shaped.machineMake,
      manufacturedYear: shaped.manufacturedYear,
      manufacturedOn: shaped.manufacturedOn,
      feederMake: shaped.feederMake,
      runningHours: shaped.runningHours,
      strokesPerMinute: shaped.strokesPerMinute,
      capacityKind: shaped.capacityKind,
      capacityKgf: shaped.capacityKgf,
      dieFeedType: shaped.dieFeedType,
    );
  }

  /// Drops corrections the part now reads back itself.
  void _forgetCaughtUp() {
    if (_corrected.isEmpty) return;
    final stored = {
      for (final m in widget.part?.machines ?? const <ItemMachineLink>[])
        m.id: m,
    };
    _corrected.removeWhere((id, mine) {
      final fresh = stored[id];
      return fresh == null ||
          (fresh.name == mine.name &&
              fresh.assetId == mine.assetId &&
              fresh.machineMake == mine.machineMake &&
              fresh.manufacturedYear == mine.manufacturedYear &&
              fresh.feederMake == mine.feederMake &&
              fresh.runningHours == mine.runningHours &&
              fresh.strokesPerMinute == mine.strokesPerMinute &&
              fresh.capacityKind == mine.capacityKind &&
              fresh.capacityKgf == mine.capacityKgf &&
              fresh.dieFeedType == mine.dieFeedType);
    });
  }

  /// Back to a blank sheet for the next machine.
  ///
  /// What repeats down a column of the physical sheet sticks — the type, the
  /// make, the feeder, the tooling. What is read off the machine in front of
  /// you does not.
  void _resetSheet() {
    _editingMachineId = null;
    _editingStagedIndex = null;
    _unlinkedMachineId = null;
    if (_pickedId != null) _unpick();
    _error = null;
    _notice = null;
    _capacityError = null;
    _noPinned = false;
    _nameController.clear();
    _yearController.clear();
    _builtOn = null;
    _hoursController.clear();
    _strokesController.clear();
    _capacityController.clear();
    _capacityKind = CapacityKind.unknown;
    _rederiveNo();
    _clean = _snapshot();
  }

  /// Loads a HELD machine back into the sheet. Add then replaces it rather
  /// than holding a second one.
  void _editStaged(int index) {
    final draft = widget.staged[index];
    setState(() {
      _editingMachineId = null;
      _editingStagedIndex = index;
      _unlinkedMachineId = null;
      _error = null;
      _notice = null;
      _capacityError = null;
      _noPinned = true;
      _noController.text = draft.assetId;
      _nameController.text = draft.name;
      _groupId = draft.groupId;
      _makeController.text = draft.machineMake;
      _yearController.text = draft.manufacturedYear?.toString() ?? '';
      _builtOn = draft.manufacturedOn;
      _feederController.text = draft.feederMake;
      _hoursController.text = draft.runningHours?.toString() ?? '';
      _strokesController.text = draft.strokesPerMinute?.toString() ?? '';
      _capacityKind = CapacityKind.fromWire(draft.capacityKind);
      _capacityController.text = formatCapacityFromKgf(
        draft.capacityKgf,
        _capacityUnit,
      );
      _feedTypeController.text = draft.dieFeedType;
      // Opened as stored: only a change to it is unsaved work.
      _clean = _snapshot();
    });
  }

  void _editMachine(ItemMachineLink machine) {
    setState(() {
      _pickedId = null;
      _editingStagedIndex = null;
      _editingMachineId = machine.id;
      _unlinkedMachineId = null;
      _error = null;
      _notice = null;
      _capacityError = null;
      // Pinned, because it is a number that exists: re-deriving it from the
      // type would quietly renumber a machine that is painted on the frame.
      _noPinned = true;
      _noController.text = machine.assetId;
      _nameController.text = machine.name;
      _groupId = machine.groupId;
      _makeController.text = machine.machineMake;
      _yearController.text = machine.manufacturedYear?.toString() ?? '';
      _builtOn = machine.manufacturedOn;
      _feederController.text = machine.feederMake;
      _hoursController.text = machine.runningHours?.toString() ?? '';
      _strokesController.text = machine.strokesPerMinute?.toString() ?? '';
      _capacityKind = CapacityKind.fromWire(machine.capacityKind);
      _capacityController.text = formatCapacityFromKgf(
        machine.capacityKgf,
        _capacityUnit,
      );
      _feedTypeController.text = machine.dieFeedType;
      // Opened as stored: only a change to it is unsaved work.
      _clean = _snapshot();
    });
  }

  /// The number a NEW machine of this type would take.
  ///
  /// Counts what the part already holds so a second press is not offered the
  /// first one's number before anything is sent. The server still has the last
  /// word — it is the only thing that can see every machine in the plant.
  String _suggestedNo() {
    final groups = context.read<GroupsProvider>();
    final group = _groupId == null ? null : groups.findById(_groupId);
    if (group == null) return '';
    // Held machines count too, or two presses waiting on the same part would
    // both be offered PP-1.
    final sameType = {
      for (final m in _suggestions.machines)
        if (m.groupId == _groupId) m.assetId.trim().toUpperCase(),
      for (final m in _machines)
        if (m.groupId == _groupId) m.assetId.trim().toUpperCase(),
      for (final m in widget.staged)
        if (m.groupId == _groupId) m.assetId.trim().toUpperCase(),
    }.length;
    final base = buildMachineNo(
      typeName: group.name,
      nextNumber: sameType + (_editingStagedIndex == null ? 1 : 0),
    );
    if (base.isEmpty) return '';
    return nextFreeMachineNo(base, <String>[
      // The whole master: a new machine is never offered a number one has.
      for (final machine in _suggestions.machines) machine.assetId,
      for (final machine in _machines)
        if (machine.id != _editingMachineId) machine.assetId,
      for (var i = 0; i < widget.staged.length; i += 1)
        if (i != _editingStagedIndex) widget.staged[i].assetId,
    ]);
  }

  void _rederiveNo() {
    if (_noPinned) return;
    _noController.text = _suggestedNo();
  }

  /// A year, hours or strokes field holding something that is not a whole
  /// number. Each used to parse to null and replace what was stored.
  String? get _numberProblem {
    final fields = <String, TextEditingController>{
      'Year of manufacture': _yearController,
      'Running hours': _hoursController,
      'Strokes per minute': _strokesController,
    };
    for (final entry in fields.entries) {
      final text = entry.value.text.trim();
      if (text.isNotEmpty && SheetEngine.parseWhole(text) == null) {
        return '${entry.key} takes a whole number.';
      }
    }
    return null;
  }

  /// What the sheet currently describes, or null with [_error] set.
  MachineSheetDraft? _draftFromSheet({String? machineId}) {
    if (_numberProblem != null) {
      setState(() => _error = _numberProblem);
      return null;
    }
    final capacity = parseCapacityToKgf(
      _capacityController.text,
      _capacityUnit,
    );
    if (capacity.isFailure) {
      setState(() => _capacityError = capacity.error);
      return null;
    }
    final assetId = _noController.text.trim().toUpperCase();
    if (_groupId == null || assetId.isEmpty) {
      setState(() => _error = 'Pick a type — the number is built from it.');
      return null;
    }
    // Free hand wins over a figure left in the box: the two would be two
    // answers to one question.
    final kind = _capacityKind == CapacityKind.freeHand
        ? CapacityKind.freeHand
        : (capacity.kgf == null ? CapacityKind.unknown : CapacityKind.rated);
    return MachineSheetDraft(
      machineId: machineId,
      assetId: assetId,
      name: _nameController.text.trim().isEmpty
          ? assetId
          : _nameController.text.trim(),
      groupId: _groupId,
      machineMake: _makeController.text.trim(),
      manufacturedYear: SheetEngine.parseWhole(_yearController.text),
      manufacturedOn: _builtOn,
      feederMake: _feederController.text.trim(),
      runningHours: SheetEngine.parseWhole(_hoursController.text),
      strokesPerMinute: SheetEngine.parseWhole(_strokesController.text),
      capacityKind: kind.wire,
      capacityKgf: kind == CapacityKind.rated ? capacity.kgf : null,
      dieFeedType: _feedTypeController.text.trim(),
    );
  }

  /// Holds the sheet for a part that does not exist yet.
  void _stageMachine() {
    // A machine picked from the master is held as that machine — attached,
    // not made again, when the part is.
    final draft = _draftFromSheet(machineId: _pickedId);
    if (draft == null) return;
    final replacing = _editingStagedIndex;
    setState(() {
      _error = null;
      if (replacing != null) widget.onUnstage(replacing);
      widget.onStage(draft);
      _resetSheet();
      _notice = 'Machine ${draft.assetId} will be saved with the part.';
    });
  }

  /// Saves, and says whether it landed: no error, and the form cleared.
  Future<bool> _saveMachineLanded() async {
    await _saveMachine();
    return mounted && _error == null && _capacityError == null && !_hasTyped;
  }

  /// The Save button: saves, then the keyboard goes on to the next entry as
  /// it does after the "Add this machine?" prompt.
  void _clickedSaveMachine() {
    final flow = widget.flow;
    if (flow == null) {
      unawaited(_saveMachine());
      return;
    }
    unawaited(flow.clickedSave(PartMachineSection.step, _saveMachineLanded));
  }

  Future<void> _saveMachine() async {
    final part = widget.part;
    final hook = AppFlowHooks.createMachineFromSheet;
    if (hook == null || _saving) return;
    // No part yet: hold it. Writing one would mean creating the part behind
    // the user's back.
    if (part == null) {
      _stageMachine();
      return;
    }

    if (_numberProblem != null) {
      setState(() => _error = _numberProblem);
      return;
    }
    final capacity = parseCapacityToKgf(
      _capacityController.text,
      _capacityUnit,
    );
    if (capacity.isFailure) {
      setState(() => _capacityError = capacity.error);
      return;
    }
    final assetId = _noController.text.trim().toUpperCase();
    if (_groupId == null || assetId.isEmpty) {
      setState(() => _error = 'Pick a type — the number is built from it.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
      _notice = null;
      _capacityError = null;
    });

    // A machine that exists and is not linked yet is retried as a LINK, never
    // as a second create.
    // A machine picked from the master, or one made and not linked yet, is
    // only attached — never made again.
    var machineId = _unlinkedMachineId ?? _pickedId;
    final editing = _editingMachineId;
    if (machineId == null) {
      // Free hand wins over a figure left in the box: the two would be two
      // answers to one question.
      final kind = _capacityKind == CapacityKind.freeHand
          ? CapacityKind.freeHand
          : (capacity.kgf == null ? CapacityKind.unknown : CapacityKind.rated);
      final sent = MachineSheetDraft(
        machineId: editing,
        assetId: assetId,
        name: _nameController.text.trim().isEmpty
            ? assetId
            : _nameController.text.trim(),
        groupId: _groupId,
        machineMake: _makeController.text.trim(),
        manufacturedYear: SheetEngine.parseWhole(_yearController.text),
        manufacturedOn: _builtOn,
        feederMake: _feederController.text.trim(),
        runningHours: SheetEngine.parseWhole(_hoursController.text),
        strokesPerMinute: SheetEngine.parseWhole(_strokesController.text),
        capacityKind: kind.wire,
        capacityKgf: kind == CapacityKind.rated ? capacity.kgf : null,
        dieFeedType: _feedTypeController.text.trim(),
      );
      final outcome = await hook(context, sent);
      if (!mounted) return;
      if (outcome.isCreated && editing != null)
        _rememberCorrection(editing, sent);
      if (!outcome.isCreated) {
        setState(() {
          _saving = false;
          _error = outcome.message ?? 'The machine could not be saved.';
          // Offer the free number rather than retrying the write, which is how
          // two machines get made when only the response was lost.
          final suggested = outcome.suggestedAssetId;
          if (suggested != null && suggested.isNotEmpty) {
            _noController.text = suggested;
            _noPinned = true;
          }
        });
        return;
      }
      machineId = outcome.record!.id;
    }

    if (editing == null) {
      final linkError = await widget.onMachinesChanged(<String>[
        ..._machines.map((m) => m.id),
        if (!_machines.any((m) => m.id == machineId)) machineId,
      ]);
      if (!mounted) return;
      if (linkError != null) {
        setState(() {
          _saving = false;
          _unlinkedMachineId = machineId;
          _error =
              'Machine $assetId was made, but it could not be attached to '
              'this part — $linkError. Try again and it will only attach it.';
        });
        return;
      }
    }

    setState(() {
      _saving = false;
      final wasEditing = editing != null;
      // Written, so no longer held — or it would draw as pending and be made
      // again for the next part created.
      final wasHeld = _editingStagedIndex;
      if (wasHeld != null) widget.onUnstage(wasHeld);
      _resetSheet();
      _notice = wasEditing
          ? 'Machine $assetId is saved.'
          : 'Machine $assetId is on this part.';
    });
    await _loadSuggestions();
  }

  Future<void> _unlink(ItemMachineLink machine) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
      _notice = null;
    });
    final error = await widget.onMachinesChanged(
      _machines.where((m) => m.id != machine.id).map((m) => m.id).toList(),
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (error != null) {
        _error = 'That machine is still on this part — $error.';
        return;
      }
      if (_editingMachineId == machine.id) _resetSheet();
      _notice =
          '${machine.assetId} is off this part. It is still in the machines '
          'master.';
    });
  }

  /// "for part HH1" — which part this row belongs to, on the phone.
  String? get _photoNote {
    final code = widget.partCode.trim();
    final label = code.isNotEmpty ? code : widget.partLabel.trim();
    return label.isEmpty ? null : 'for part $label';
  }

  @override
  Widget build(BuildContext context) {
    _reportDirty();
    final part = widget.part;
    // Open with no part: everything Add does is held until the part is made.
    final enabled = !widget.busy && !_saving;
    // A machine picked from the master is shown, not edited here.
    final fieldsOpen = enabled && _pickedId == null;
    final editing = _editingMachineId;
    final holding = part == null;

    return Container(
      padding: widget.framed ? const EdgeInsets.all(14) : EdgeInsets.zero,
      decoration: widget.framed
          ? BoxDecoration(
              color: SoftErpTheme.cardSurface,
              borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
              border: Border.all(color: SoftErpTheme.border),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.onHeading == null) ...[
            Text(
              _heading(editing),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: SoftErpTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
          ] else
            _reportHeading(_chipHeading(editing)),
          if (AppFlowHooks.createMachineFromSheet == null)
            const Text(
              'Machines cannot be added from here in this build.',
              style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
            )
          else ...[
            // One tab per machine — held ones, then the part's own — round
            // the one form that edits the open tab; + opens a blank machine.
            _machineTabs(
              enabled,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Each field as wide as what it holds, side by side, wrapping only
                  // when the row is full — a stack of page-wide bars for answers
                  // like "2011" and "60" was most of this card's height.
                  _formStep(
                    Wrap(
                      spacing: 10,
                      runSpacing: 12,
                      crossAxisAlignment: WrapCrossAlignment.start,
                      children: [
                        // Every field a dropdown of what this shop has used before,
                        // which also takes a new answer — the same makes, years and
                        // figures recur across its machines. No helper lines: the
                        // labels say enough.
                        SheetStyle.labelled(
                          label: 'Machine Type',
                          child: FitToText(
                            dropdown: true,
                            heading: 'Machine Type',
                            texts: [_typeNameFor(_groupId)],
                            minWidth: 120,
                            chrome: 84, // padding, the arrow (48), the border
                            child: GroupPickerField(
                              key: const ValueKey<String>(
                                'quick-entry-machine-type-field',
                              ),
                              value: _groupId,
                              groupType: 'machine',
                              scope: GroupPickerScope.all,
                              // A feeder is not what a part runs on: it is
                              // picked where a coil or roll is (2026-12-02).
                              excludeGroupId: context
                                  .watch<GroupsProvider>()
                                  .feedersGroupId,
                              fieldEnabled: enabled,
                              dialogTitle: 'Machine Type',
                              searchHintText:
                                  'Search or type a new machine type',
                              decoration: SheetStyle.field(),
                              onChanged: (id) => setState(() {
                                _groupId = id;
                                // Another type: another set of machines.
                                if (_pickedId != null) {
                                  _unpick();
                                  _noPinned = false;
                                }
                                _rederiveNo();
                              }),
                              // There are no machine types on a fresh system, so typing
                              // a new one is the only way the list ever fills.
                              canCreateOption: (query, _) =>
                                  query.trim().isNotEmpty,
                              createOptionLabelBuilder: (query) =>
                                  'Add type "$query"',
                              onCreateOption: (query) async {
                                final groups = context.read<GroupsProvider>();
                                final created = await groups.createGroup(
                                  CreateGroupInput(
                                    name: query.trim(),
                                    groupType: 'machine',
                                    groupStructure: 'hierarchical',
                                  ),
                                );
                                if (created == null) return null;
                                return SearchableSelectOption<int?>(
                                  value: created.id,
                                  label: created.name,
                                );
                              },
                            ),
                          ),
                        ),
                        // A dropdown of this type's machines in the Machines master
                        // (owner, 2026-11-27): pick one to attach — its fields fill
                        // in, read only, to decide by — or keep the free number
                        // offered (or type one) for a new machine, which Save
                        // makes in the master.
                        SheetStyle.labelled(
                          label: 'Machine No.',
                          child: FitToText(
                            dropdown: true,
                            controller: _noController,
                            heading: 'Machine No.',
                            minWidth: 120,
                            chrome: 84,
                            child: PickOrTypeField(
                              fieldKey: const ValueKey<String>(
                                'quick-entry-machine-no-field',
                              ),
                              controller: _noController,
                              label: 'Machine No.',
                              floatLabel: false,
                              options: [
                                for (final m in _masterOfType) m.assetId,
                              ],
                              enabled: enabled && _groupId != null,
                              decoration: SheetStyle.field(),
                              onChanged: _onNumberChanged,
                            ),
                          ),
                        ),
                        // No Name field (user, 2026-11-24): a machine is known by its
                        // number, which a new one is named after; one already named
                        // keeps its name (loaded into _nameController, sent back).
                        _pick(
                          slug: 'make',
                          label: 'Machine Make',
                          controller: _makeController,
                          options: _suggestions.makes,
                          enabled: fieldsOpen,
                        ),
                        // Picked on a calendar (user, 2026-11-24): Enter on it, or
                        // a click, opens one.
                        _domField(fieldsOpen),
                        // How hard the machine runs reads as one figure pair, so the
                        // two never wrap apart.
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _pick(
                              slug: 'hours',
                              label: 'Running Hrs',
                              controller: _hoursController,
                              options: _suggestions.runningHours,
                              enabled: fieldsOpen,
                              numeric: true,
                            ),
                            const SizedBox(width: 10),
                            _pick(
                              slug: 'strokes',
                              label: 'Stroke / Min',
                              controller: _strokesController,
                              options: _suggestions.strokesPerMinute,
                              enabled: fieldsOpen,
                              numeric: true,
                            ),
                          ],
                        ),
                        // A figure, a unit and a "free hand" tick: one compact block,
                        // beside Stroke / Min, as wide as the figure and its unit —
                        // and its tick's words under them. It was a fixed 340, which
                        // pushed it onto the next line.
                        SheetStyle.labelled(
                          label: 'Capacity',
                          child: FitToText(
                            dropdown: true,
                            controller: _capacityController,
                            texts: const ['00.0'],
                            // The figure's box: padding (24), its arrow (48), the
                            // border; then a gap and the unit picker.
                            chrome: 24 + 48 + 4 + 8 + unitPickerWidth,
                            // Its tick says "Free hand" (the rest in a tooltip), so the
                            // block fits beside Stroke / Min.
                            minWidth: 220,
                            maxWidth: 340,
                            child: ForceCapacityField(
                              fieldKey: const ValueKey<String>(
                                'quick-entry-machine-capacity-field',
                              ),
                              freeHandKey: const ValueKey<String>(
                                'quick-entry-machine-free-hand',
                              ),
                              controller: _capacityController,
                              floatLabel: false,
                              compactFreeHand: true,
                              unitSymbol: _capacityUnit,
                              kind: _capacityKind,
                              enabled: fieldsOpen,
                              errorText: _capacityError,
                              decoration: SheetStyle.field(),
                              // Figures used before, read in the unit picked here.
                              suggestions: [
                                for (final kgf in _suggestions.capacitiesKgf)
                                  formatCapacityFromKgf(kgf, _capacityUnit),
                              ],
                              onUnitChanged: (symbol) => setState(() {
                                _capacityUnit = symbol;
                                _capacityError = null;
                              }),
                              onKindChanged: (kind) => setState(() {
                                _capacityKind = kind;
                                _capacityError = null;
                              }),
                              onChanged: () =>
                                  setState(() => _capacityError = null),
                            ),
                          ),
                        ),
                        // No Feeder make on a machine (owner, 2026-11-27): it is
                        // recorded on the raw material, for a coil or roll —
                        // the feeder feeds the coil. A machine that has one
                        // keeps it (loaded, sent back unchanged).
                        SaveRowAnchorMark(
                          anchor: _lastFieldAnchor,
                          child: _pick(
                            slug: 'feed',
                            label: 'Die Type',
                            controller: _feedTypeController,
                            options: _suggestions.dieFeedTypes,
                            enabled: fieldsOpen,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: SoftErpTheme.warningText,
                      ),
                    ),
                  ],
                  if (_notice != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _notice!,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
              SheetStep.noTab(
                SheetSaveRow(
                  // Up on the last line of fields when there is room.
                  shrinkWrap: true,
                  // At the sheet's save column, under Save Part.
                  children: [
                    if (editing != null || _editingStagedIndex != null)
                      SheetActionButton(
                        buttonKey: const ValueKey<String>(
                          'quick-entry-machine-cancel',
                        ),
                        label: 'Cancel',
                        icon: Icons.close_rounded,
                        onPressed: enabled ? () => setState(_resetSheet) : null,
                      ),
                    const SizedBox(width: 8),
                    SheetSaveButton(
                      buttonKey: const ValueKey<String>(
                        'quick-entry-add-machine',
                      ),
                      // One label in every state (owner, 2026-11-25: "instead of
                      // Add machine … show Save Machine"); what the save does when
                      // there is no part yet, or when it links one on file, is
                      // in the tooltip.
                      label: _pickedId != null
                          ? 'Attach Machine'
                          : 'Save Machine',
                      tooltip: _pickedId != null
                          ? 'Attaches machine ${_noController.text.trim()} to '
                                'the part, as the Machines master has it'
                          : _unlinkedMachineId != null
                          ? 'Attaches this machine to the part'
                          : (holding &&
                                    editing == null &&
                                    _editingStagedIndex == null
                                ? 'Kept with the part: written when the part is saved'
                                : null),
                      isLoading: _saving,
                      onPressed: enabled ? _clickedSaveMachine : null,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  final PartTabColors _tabColors = PartTabColors(offset: 2);

  /// The last field and the photo, for the save row to go beside the one
  /// without landing on the other.
  final SaveRowAnchor _lastFieldAnchor = SaveRowAnchor();
  final SaveRowAnchor _photoAnchor = SaveRowAnchor();
  final Object _newTabKey = Object();

  /// The machines as tabs round [form]: held ones first, then the part's,
  /// then "New machine" while the form is blank.
  /// [actions] is the save row: under the photo column too, not beside
  /// it, so Save Machine ends at the sheet's save column with Save Company
  /// and Save Part (owner, 2026-11-25).
  Widget _machineTabs(bool enabled, Widget form, Widget actions) {
    final staged = widget.staged;
    final held =
        _editingStagedIndex != null && _editingStagedIndex! < staged.length
        ? _editingStagedIndex
        : null;
    final savedAt = _editingMachineId == null
        ? -1
        : _machines.indexWhere((m) => m.id == _editingMachineId);
    final blank = held == null && savedAt < 0;
    const busy = 'Busy — one moment';
    String titleOf(String number, String fallback) =>
        number.trim().isEmpty ? fallback : number.trim();
    final tabs = <TabSpec>[
      for (var i = 0; i < staged.length; i += 1)
        TabSpec(
          key: staged[i],
          title: titleOf(staged[i].assetId, 'Held machine ${i + 1}'),
          code: _typeNameFor(staged[i].groupId),
          closeWhy: enabled ? null : busy,
          closeTip: 'Drop this held machine — nothing was written for it',
          keyName: 'machine_tab_held_$i',
        ),
      for (final m in _machines)
        TabSpec(
          key: 'machine:${m.id}',
          title: titleOf(
            m.assetId,
            m.name.trim().isEmpty ? 'Machine ${m.id}' : m.name,
          ),
          code: m.machineType.trim(),
          saved: true,
          closeWhy: enabled ? null : busy,
          closeTip:
              'Take off this part — the machine stays in the machines master',
          keyName: 'machine_tab_${m.id}',
        ),
      if (blank)
        TabSpec(
          key: _newTabKey,
          title: 'New machine',
          closeWhy: staged.isEmpty && _machines.isEmpty
              ? 'The part has no other machine to show'
              : null,
          closeTip: 'Close the new machine without keeping it',
          keyName: 'machine_tab_new',
        ),
    ];
    final selected =
        held ?? (savedAt >= 0 ? staged.length + savedAt : tabs.length - 1);
    void open(int i) {
      if (i < staged.length) {
        _editStaged(i);
      } else if (i < staged.length + _machines.length) {
        _editMachine(_machines[i - staged.length]);
      }
    }

    return ColouredTabs(
      strip: TabList(
        tabs: tabs,
        selected: selected,
        onSelect: (i) {
          if (enabled) open(i);
        },
      ),
      colors: _tabColors,
      noun: 'machine',
      plural: 'machines',
      keyPrefix: 'machine',
      addWhy: !enabled
          ? busy
          : (blank ? 'The new machine is open below' : null),
      onAdd: () => setState(_resetSheet),
      onClose: (i) async {
        if (i < staged.length) {
          widget.onUnstage(i);
        } else if (i < staged.length + _machines.length) {
          await _unlink(_machines[i - staged.length]);
        } else {
          open(0);
        }
      },
      // The machine's photos in the column at the right, as the part's and
      // the die's are (user, 2026-11-24).
      child: Padding(
        padding: SheetSaveRow.framedPadding,
        child: TuckedSaveRow(
          anchor: _lastFieldAnchor,
          avoid: [_photoAnchor],
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: form),
              if (MiniPhoto.isAvailable(context)) ...[
                const SizedBox(width: 16),
                SaveRowAnchorMark(
                  anchor: _photoAnchor,
                  child: SheetStep.noTab(_machinePhotoTile()),
                ),
              ],
            ],
          ),
          actions: actions,
        ),
      ),
    );
  }

  /// D.O.M. as shown: the picked date, or the year a machine saved before
  /// dates were kept carries.
  String get _domText {
    final on = _builtOn;
    if (on != null && on.length >= 10) {
      return '${on.substring(8, 10)}/${on.substring(5, 7)}/${on.substring(0, 4)}';
    }
    return _yearController.text.trim();
  }

  Future<void> _pickDom() async {
    final now = DateTime.now();
    final year = SheetEngine.parseWhole(_yearController.text);
    final current = _builtOn == null ? null : DateTime.tryParse(_builtOn!);
    var initial = current ?? (year != null ? DateTime(year, 1, 1) : now);
    if (initial.isAfter(now)) initial = now;
    if (initial.isBefore(DateTime(1950))) initial = DateTime(1950);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1950),
      lastDate: now,
      helpText: 'Date of manufacture',
    );
    if (picked == null || !mounted) return;
    String two(int n) => n.toString().padLeft(2, '0');
    setState(() {
      _builtOn = '${picked.year}-${two(picked.month)}-${two(picked.day)}';
      _yearController.text = '${picked.year}';
    });
  }

  Widget _domField(bool enabled) {
    final shown = _domText;
    return SheetStyle.labelled(
      label: 'D.O.M.',
      child: FitToText(
        heading: 'D.O.M.',
        texts: [shown.isEmpty ? 'Pick a date' : shown],
        chrome: 30 + 48,
        minWidth: 150,
        maxWidth: 230,
        child: InkWell(
          key: const ValueKey<String>('quick-entry-machine-dom-field'),
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          onTap: enabled ? _pickDom : null,
          child: InputDecorator(
            isEmpty: false,
            decoration: SheetStyle.field(
              suffixIcon: enabled && (_builtOn != null || shown.isNotEmpty)
                  // A click's, not a Tab stop.
                  ? ExcludeFocus(
                      child: IconButton(
                        key: const ValueKey<String>(
                          'quick-entry-machine-dom-clear',
                        ),
                        tooltip: 'Clear D.O.M.',
                        onPressed: () => setState(() {
                          _builtOn = null;
                          _yearController.clear();
                        }),
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                    )
                  : const Icon(Icons.event_outlined, size: 18),
            ),
            child: Text(
              shown.isEmpty ? 'Pick a date' : shown,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: shown.isEmpty
                  ? SheetStyle.muted
                  : const TextStyle(fontSize: 14),
            ),
          ),
        ),
      ),
    );
  }

  /// The open machine's photos — up to five, in its own gallery. A machine
  /// not in the master yet (held, or new) has nowhere to keep them: drawn,
  /// with why.
  Widget _machinePhotoTile() {
    final id = _editingMachineId;
    final machine = id == null
        ? null
        : _machines.where((m) => m.id == id).firstOrNull;
    // A machine picked from the master shows its own photos too: they are
    // part of deciding whether it is the one.
    final picked = _pickedId;
    final shownId = machine?.id ?? picked;
    final name = machine == null
        ? (picked == null ? 'this machine' : _noController.text.trim())
        : (machine.assetId.trim().isNotEmpty
              ? machine.assetId.trim()
              : machine.name);
    return MiniPhoto(
      key: ValueKey<String>('machine_photos_${shownId ?? 'unsaved'}'),
      owner: PhotoOwner.machine,
      id: shownId,
      size: _kPhotoSize,
      label: 'Machine photos',
      what: 'machine photo',
      note: _photoNote,
      fallbackUrl: machine?.photoUrl,
      disabledReason: _editingStagedIndex != null
          ? 'Held for the part — save the part, then add this machine’s photos'
          : 'Save the machine, then add its photos',
      onOpen: shownId == null
          ? null
          : () => showMachinePhotoGallery(
              context,
              machineId: shownId,
              machineName: name,
            ),
    );
  }

  /// One pick-or-type field, as wide as its label and longest answer.
  /// The machine form as one keyboard step: Machine Type, Machine No., Name,
  /// Make, D.O.M., Running Hrs, Stroke / Min, Capacity, Feeder make, Die
  /// Type — then "Add this machine?".
  Widget _formStep(Widget fields) {
    Future<bool> save() => _saveMachineLanded();

    return SheetStep(
      flow: widget.flow,
      id: PartMachineSection.step,
      actions: SheetStepActions(
        title: () => 'Save this machine?',
        isDirty: () => _hasTyped,
        blockedReason: () {
          if (_groupId == null) return 'Pick the machine type first';
          if (_noController.text.trim().isEmpty)
            return 'Give it a machine number';
          return _numberProblem;
        },
        save: save,
        discard: () => setState(_clearAll),
        saveAndAddAnother: () async {
          if (await save()) widget.flow?.focusStep(PartMachineSection.step);
        },
      ),
      child: fields,
    );
  }

  Widget _pick({
    required String slug,
    required String label,
    required TextEditingController controller,
    required List<String> options,
    required bool enabled,
    bool numeric = false,
  }) {
    return SheetStyle.labelled(
      label: label,
      child: FitToText(
        dropdown: true,
        controller: controller,
        // As wide as what is in it (or its heading), not as its longest
        // suggestion: "4" under "No. Of Sets" was a 140 px box.
        heading: label,
        minWidth: numeric ? 80 : 120,
        chrome: 84, // padding, the arrow (48), the border
        child: PickOrTypeField(
          fieldKey: ValueKey<String>('quick-entry-machine-$slug-field'),
          controller: controller,
          label: label,
          floatLabel: false,
          options: options,
          enabled: enabled,
          searchKeyboardType: numeric ? TextInputType.number : null,
          decoration: SheetStyle.field(),
          onChanged: () => setState(() {}),
        ),
      ),
    );
  }

  ({String label, String? value})? _reportedHeading;

  /// Hands [heading] to [PartMachineSection.onHeading] once it has changed — after
  /// the frame, since the host's title bar is already built by then.
  Widget _reportHeading(({String label, String? value}) heading) {
    final report = widget.onHeading;
    if (report != null && heading != _reportedHeading) {
      _reportedHeading = heading;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) report(heading);
      });
    }
    return const SizedBox.shrink();
  }

  /// [_heading] for a title bar: the words, then the code they are about.
  ({String label, String? value}) _chipHeading(String? editing) {
    final partCode = widget.partCode.isEmpty ? null : widget.partCode;
    if (widget.part == null)
      return (label: 'Item part code: ', value: partCode);
    if (editing == null)
      return (label: 'New machine for part code: ', value: partCode);
    final no = _noController.text.trim();
    return no.isEmpty
        ? (label: 'Machine for part code: ', value: partCode)
        : (label: 'Editing machine: ', value: no);
  }

  String _heading(String? editing) {
    final label = widget.partCode.isNotEmpty
        ? widget.partCode
        : (widget.partLabel.isNotEmpty ? widget.partLabel : 'this part');
    if (widget.part == null) return 'Machines for $label — not saved yet';
    if (editing == null) return 'New machine for $label';
    final no = _noController.text.trim();
    return no.isEmpty ? 'Machine for $label' : 'Machine $no';
  }

  ItemMachineLink _linkFromDraft(MachineSheetDraft draft) =>
      heldMachineLink(draft, typeName: _typeNameFor(draft.groupId));

  String _typeNameFor(int? groupId) {
    if (groupId == null) return '';
    return context.read<GroupsProvider>().findById(groupId)?.name ?? '';
  }
}

/// The machine photo tile's side, in the column at the right of its form.
const double _kPhotoSize = 132;

/// A held draft, shaped like a linked machine so one row (or one summary line)
/// describes both. [typeName] is its machine group's name, which the draft
/// holds only as an id.
ItemMachineLink heldMachineLink(
  MachineSheetDraft draft, {
  String typeName = '',
}) => ItemMachineLink(
  id: '',
  name: draft.name,
  assetId: draft.assetId,
  groupId: draft.groupId,
  machineType: typeName,
  machineMake: draft.machineMake,
  manufacturedYear: draft.manufacturedYear,
  manufacturedOn: draft.manufacturedOn,
  feederMake: draft.feederMake,
  runningHours: draft.runningHours,
  strokesPerMinute: draft.strokesPerMinute,
  capacityKind: draft.capacityKind,
  capacityKgf: draft.capacityKgf,
  dieFeedType: draft.dieFeedType,
);
