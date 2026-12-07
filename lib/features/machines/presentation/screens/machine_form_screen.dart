import 'dart:math' as math;
import '../widgets/machine_folder_route.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'package:core_erp/core/widgets/length_unit_field.dart'
    show formatLengthFromNanometres, parseLengthToNanometres;
import 'package:core_erp/core/widgets/min_max_length_field.dart';
import 'package:core_erp/core/widgets/pick_or_type_field.dart';
import 'package:core_erp/core/widgets/enter_chain_scope.dart';
import 'package:core_erp/core/widgets/address_parts_fields.dart';
import 'package:core_erp/core/domain/address_parts.dart';
import 'package:core_erp/core/widgets/mini_photo.dart';
import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/utils/dropdown_intents.dart';
import 'package:core_erp/features/items/presentation/widgets/part_photo_gallery.dart';
import 'package:core_erp/features/machines/domain/machine_no.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:core_erp/core/widgets/app_button.dart';
import 'package:core_erp/core/widgets/app_toast.dart';
import 'package:core_erp/core/widgets/force_capacity_field.dart';
import 'package:core_erp/core/widgets/erp_form_dialog.dart';
import 'package:core_erp/core/widgets/searchable_select.dart';
import 'package:core_erp/sheet/sheet_engine.dart';
import 'package:core_erp/features/groups/presentation/screens/groups_screen.dart';
import '../../domain/machine.dart';
import '../../domain/machine_group_order.dart';
import '../../domain/machine_capability.dart';
import '../providers/machine_provider.dart';
import '../widgets/arrangeable_field_grid.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';

class _MutableCapability {
  _MutableCapability({
    this.id,
    this.processType = '',
    this.inputMaterialBarcode = '',
    this.inputMaterialName = '',
    this.inputUnitId,
    this.outputMaterialBarcode = '',
    this.outputMaterialName = '',
    this.outputUnitId,
    this.dieId,
    this.dieName,
    this.expectedYieldRatio,
    this.conversionFactor,
    this.durationPerUnit,
  });

  String? id;
  String processType;
  String inputMaterialBarcode;
  String inputMaterialName;
  int? inputUnitId;
  String outputMaterialBarcode;
  String outputMaterialName;
  int? outputUnitId;
  String? dieId;
  String? dieName;
  double? expectedYieldRatio;
  double? conversionFactor;
  double? durationPerUnit;
}

class _MutableProperty {
  _MutableProperty({
    this.key = '',
    this.value = '',
    this.type = CustomPropertyType.text,
    this.unitId,
    List<String>? options,
  }) : options = options ?? [];
  String key;
  String value;
  CustomPropertyType type;
  int? unitId;
  List<String> options;
}

/// Opens the machine form as paper in a folder that grows out of [origin]
/// (the Add Machine button) and shrinks back onto it. On a narrow screen it
/// is the usual bottom sheet.
Future<Machine?> showMachineFormDialog(
  BuildContext context, {
  Machine? machine,
  Rect? origin,
}) {
  if (MediaQuery.sizeOf(context).width < 900) {
    return showErpFormDialog<Machine?>(
      context,
      maxWidth: 1380,
      maxHeight: 900,
      child: MachineEditorSheet(machine: machine),
    );
  }
  return showMachineFolder<Machine?>(
    context,
    origin: origin,
    child: MachineEditorSheet(machine: machine),
  );
}

class MachineEditorSheet extends StatefulWidget {
  const MachineEditorSheet({
    super.key,
    this.machine,
    this.onSaved,
    this.onCancel,
  });

  final Machine? machine;

  /// Set when a host embeds the editor instead of opening it as a route: gets
  /// the saved machine in place of `Navigator.pop`.
  final ValueChanged<Machine>? onSaved;

  /// Set alongside [onSaved]; replaces closing the route on Cancel / close.
  final VoidCallback? onCancel;

  @override
  State<MachineEditorSheet> createState() => _MachineEditorSheetState();
}

class _MachineEditorSheetState extends State<MachineEditorSheet> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _nameController;
  late final TextEditingController _assetIdController;
  late final TextEditingController _photoUrlController;
  late final TextEditingController _reportOutputPerHourController;
  late final TextEditingController _setupMinutesController;
  late final TextEditingController _laborCountController;
  late final TextEditingController _powerKwController;
  late final TextEditingController _reportNotesController;

  // The machine sheet (migrations/049).
  late final TextEditingController _machineMakeController;
  late final TextEditingController _manufacturedYearController;
  late final TextEditingController _feederMakeController;
  late final TextEditingController _runningHoursController;
  late final TextEditingController _strokesPerMinuteController;
  late final TextEditingController _capacityController;

  /// A feeder's capacity (owner, 2026-12-02): the strip it takes, a length
  /// and a breadth, each from a minimum to a maximum, in mm.
  late final TextEditingController _feedLengthMin;
  late final TextEditingController _feedLengthMax;
  late final TextEditingController _feedBreadthMin;
  late final TextEditingController _feedBreadthMax;
  late final TextEditingController _dieFeedTypeController;

  // Weight and motor (owner, 2026-11-30), kept as typed.
  late final TextEditingController _weightController;
  /// The contact: its name and every number, email and address.
  final ContactDraft _contact = ContactDraft();
  /// The contact's address in its parts (owner, 2026-12-01: across the app).
  late final TextEditingController _machineRpmController;
  late final TextEditingController _motorHpController;
  late final TextEditingController _motorMakeController;
  late final TextEditingController _motorPhaseController;
  late final TextEditingController _motorRpmController;
  late final TextEditingController _pulleyController;

  /// Manufacturing date, picked on a calendar: 'YYYY-MM-DD'.
  String? _builtOn;
  String? _motorBuiltOn;

  /// The machine code was picked or typed, so a group change leaves it.
  bool _codePinned = false;

  /// Saved here already (Save & add photos): later saves update it.
  Machine? _saved;

  /// The Enter route has passed the last field: Enter now creates.
  bool _enterSaves = false;

  /// The fields' handles are out, for rearranging (the button before ×).
  bool _arranging = false;

  /// The folder's tab, when the form is in a folder.
  MachineFolderTab? _folderTab;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_folderTab != null) return;
    _folderTab = MachineFolderTab.maybeOf(context);
    final tab = _folderTab;
    if (tab == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) tab.show(_tabContent);
    });
  }

  void _toggleArranging() {
    setState(() => _arranging = !_arranging);
    _folderTab?.refresh();
  }

  /// The handles' button: the drag icon, a yellow ✓ while they are out.
  Widget _arrangeButton({bool onFolder = false}) {
    return IconButton(
      key: const ValueKey<String>('machine-arrange-toggle'),
      tooltip: _arranging ? 'Done rearranging' : 'Rearrange fields',
      onPressed: _toggleArranging,
      visualDensity: onFolder ? VisualDensity.compact : null,
      style: IconButton.styleFrom(
        backgroundColor: _arranging
            ? (onFolder ? _ink : _yellow)
            : (onFolder ? Colors.transparent : SoftErpTheme.adapt(const Color(0xFFF8FAFC))),
        foregroundColor: _arranging && onFolder
            ? _yellow
            : (onFolder || _arranging ? _ink : SoftErpTheme.adaptInk(const Color(0xFF334155))),
        side: onFolder
            ? BorderSide.none
            : BorderSide(color: _arranging ? _yellow : SoftErpTheme.adapt(const Color(0xFFD9E2F2))),
      ),
      icon: Icon(
        _arranging ? Icons.check_rounded : Icons.drag_indicator_rounded,
        size: onFolder ? 20 : null,
      ),
    );
  }

  /// The folder's tab: the title, then the handles' button and ×.
  Widget _tabContent(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 18, right: 22),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _isNew ? 'Machine' : 'Edit Machine',
              key: const ValueKey<String>('machine-folder-title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                color: _ink,
              ),
            ),
          ),
          _arrangeButton(onFolder: true),
          IconButton(
            tooltip: 'Close',
            visualDensity: VisualDensity.compact,
            onPressed:
                widget.onCancel ?? () => Navigator.of(this.context).maybePop(),
            icon: Icon(Icons.close_rounded, size: 20, color: _ink),
          ),
        ],
      ),
    );
  }

  final GlobalKey<EnterChainScopeState> _chainKey =
      GlobalKey<EnterChainScopeState>();

  String _capacityUnit = 'Ton';
  CapacityKind _capacityKind = CapacityKind.unknown;
  String? _capacityError;

  int? _groupId;
  MachineStatus _status = MachineStatus.active;

  // Custom properties as a list of mutable objects for editing
  final List<_MutableProperty> _customProperties = [];

  // Capabilities as a list of mutable objects for editing
  final List<_MutableCapability> _capabilities = [];

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.machine?.name ?? '');
    _assetIdController = TextEditingController(
      text: widget.machine?.assetId ?? '',
    );
    _photoUrlController = TextEditingController(
      text: widget.machine?.primaryPhotoUrl ?? '',
    );
    _reportOutputPerHourController = TextEditingController(
      text: _formatOptionalNumber(widget.machine?.reportOutputPerHour),
    );
    _setupMinutesController = TextEditingController(
      text: _formatOptionalNumber(widget.machine?.setupMinutes),
    );
    _laborCountController = TextEditingController(
      text: _formatOptionalNumber(widget.machine?.laborCount),
    );
    _powerKwController = TextEditingController(
      text: _formatOptionalNumber(widget.machine?.powerKw),
    );
    _machineMakeController = TextEditingController(
      text: widget.machine?.machineMake ?? '',
    );
    _manufacturedYearController = TextEditingController(
      text: widget.machine?.manufacturedYear?.toString() ?? '',
    );
    _feederMakeController = TextEditingController(
      text: widget.machine?.feederMake ?? '',
    );
    _runningHoursController = TextEditingController(
      text: widget.machine?.runningHours?.toString() ?? '',
    );
    _strokesPerMinuteController = TextEditingController(
      text: widget.machine?.strokesPerMinute?.toString() ?? '',
    );
    _capacityKind = CapacityKind.fromWire(widget.machine?.capacityKind);
    final size = widget.machine?.feederSize ?? FeederSize.none;
    TextEditingController mm(int? nm) =>
        TextEditingController(text: formatLengthFromNanometres(nm, 'mm'));
    _feedLengthMin = mm(size.lengthMinNm);
    _feedLengthMax = mm(size.lengthMaxNm);
    _feedBreadthMin = mm(size.breadthMinNm);
    _feedBreadthMax = mm(size.breadthMaxNm);
    _capacityController = TextEditingController(
      text: formatCapacityFromKgf(widget.machine?.capacityKgf, _capacityUnit),
    );
    _dieFeedTypeController = TextEditingController(
      text: widget.machine?.dieFeedType ?? '',
    );
    _reportNotesController = TextEditingController(
      text: widget.machine?.reportNotes ?? '',
    );
    final m = widget.machine;
    _weightController = TextEditingController(text: m?.machineWeight ?? '');
    _contact.load(m);
    _machineRpmController = TextEditingController(text: m?.machineRpm ?? '');
    _motorHpController = TextEditingController(text: m?.motorHp ?? '');
    _motorMakeController = TextEditingController(text: m?.motorMake ?? '');
    _motorPhaseController = TextEditingController(text: m?.motorPhase ?? '');
    _motorRpmController = TextEditingController(text: m?.motorRpm ?? '');
    _pulleyController = TextEditingController(text: m?.pulleySize ?? '');
    _builtOn = m?.manufacturedOn;
    _motorBuiltOn = m?.motorMadeOn;
    _codePinned = (m?.assetId ?? '').trim().isNotEmpty;
    // Opened: the cursor in the first field, Group, for the Enter route.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _chainKey.currentState?.focusFirst();
    });

    _groupId = widget.machine?.groupId;

    if (widget.machine != null) {
      _status = widget.machine!.status;

      // Convert legacy fields to custom fields dynamically to preserve data
      if (widget.machine!.makeModel.trim().isNotEmpty) {
        _customProperties.add(
          _MutableProperty(
            key: 'Make/Model',
            value: widget.machine!.makeModel.trim(),
          ),
        );
      }
      if (widget.machine!.serialNumber.trim().isNotEmpty) {
        _customProperties.add(
          _MutableProperty(
            key: 'Serial Number',
            value: widget.machine!.serialNumber.trim(),
          ),
        );
      }
      if (widget.machine!.location != null &&
          widget.machine!.location!.trim().isNotEmpty) {
        _customProperties.add(
          _MutableProperty(
            key: 'Location',
            value: widget.machine!.location!.trim(),
          ),
        );
      }
      if (widget.machine!.installationDate != null) {
        final d = widget.machine!.installationDate!;
        final dateStr =
            '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
        _customProperties.add(
          _MutableProperty(key: 'Installation Date', value: dateStr),
        );
      }

      for (var prop in widget.machine!.customProperties) {
        _customProperties.add(
          _MutableProperty(
            key: prop.key,
            value: prop.value,
            type: prop.type,
            unitId: prop.unitId,
            options: List.from(prop.options),
          ),
        );
      }

      for (var cap in widget.machine!.capabilities) {
        _capabilities.add(
          _MutableCapability(
            id: cap.id,
            processType: cap.processType,
            inputMaterialBarcode: cap.inputMaterialBarcode,
            inputMaterialName: cap.inputMaterialName,
            inputUnitId: cap.inputUnitId,
            outputMaterialBarcode: cap.outputMaterialBarcode,
            outputMaterialName: cap.outputMaterialName,
            outputUnitId: cap.outputUnitId,
            dieId: cap.dieId,
            dieName: cap.dieName,
            expectedYieldRatio: cap.expectedYieldRatio,
            conversionFactor: cap.conversionFactor,
            durationPerUnit: cap.durationPerUnit,
          ),
        );
      }
    }

    _photoUrlController.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _assetIdController.dispose();
    _photoUrlController.dispose();
    _reportOutputPerHourController.dispose();
    _setupMinutesController.dispose();
    _laborCountController.dispose();
    _powerKwController.dispose();
    _reportNotesController.dispose();
    _machineMakeController.dispose();
    _manufacturedYearController.dispose();
    _feederMakeController.dispose();
    _runningHoursController.dispose();
    _strokesPerMinuteController.dispose();
    _capacityController.dispose();
    for (final controller in _compressor.values) {
      controller.dispose();
    }
    _feedLengthMin.dispose();
    _feedLengthMax.dispose();
    _feedBreadthMin.dispose();
    _feedBreadthMax.dispose();
    _dieFeedTypeController.dispose();
    _weightController.dispose();
    _contact.dispose();
    _machineRpmController.dispose();
    _motorHpController.dispose();
    _motorMakeController.dispose();
    _motorPhaseController.dispose();
    _motorRpmController.dispose();
    _pulleyController.dispose();
    super.dispose();
  }

  String _formatOptionalNumber(double? value) {
    if (value == null) return '';
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value.toString();
  }

  double? _optionalDouble(TextEditingController controller) {
    final value = controller.text.trim().replaceAll(',', '');
    if (value.isEmpty) return null;
    return double.tryParse(value);
  }

  /// A whole number, or null. Empty is not zero — a meter nobody has read and
  /// a meter reading zero are different answers.
  int? _optionalInt(TextEditingController controller) =>
      SheetEngine.parseWhole(controller.text);

  /// The first number field holding something that is not a number, or a
  /// capacity that did not parse. Either used to go out as null and replace
  /// what was stored — "35.0005" Ton made a rated press "capacity unknown".
  String? _numberProblem() {
    final whole = <String, TextEditingController>{
      'Year of manufacture': _manufacturedYearController,
      'Running hours': _runningHoursController,
      'Strokes per minute': _strokesPerMinuteController,
    };
    for (final entry in whole.entries) {
      final text = entry.value.text.trim();
      if (text.isNotEmpty && SheetEngine.parseWhole(text) == null) {
        return '${entry.key} takes a whole number.';
      }
    }
    final decimals = <String, TextEditingController>{
      'Output per hour': _reportOutputPerHourController,
      'Setup minutes': _setupMinutesController,
      'Labour count': _laborCountController,
      'Power (kW)': _powerKwController,
    };
    for (final entry in decimals.entries) {
      if (entry.value.text.trim().isNotEmpty &&
          _optionalDouble(entry.value) == null) {
        return '${entry.key} takes a number.';
      }
    }
    if (_isFeeder) {
      final problem =
          _feederSizeProblem('Length', _feedLengthMin, _feedLengthMax) ??
          _feederSizeProblem('Breadth', _feedBreadthMin, _feedBreadthMax);
      if (problem != null) return problem;
    } else if (_capacityError != null) {
      return 'Capacity: $_capacityError';
    }
    return null;
  }

  /// What is wrong with a feeder's min / max pair, or null.
  String? _feederSizeProblem(
    String noun,
    TextEditingController min,
    TextEditingController max,
  ) {
    final lo = parseLengthToNanometres(min.text, 'mm');
    final hi = parseLengthToNanometres(max.text, 'mm');
    if (lo.isFailure) return '$noun min: ${lo.error}';
    if (hi.isFailure) return '$noun max: ${hi.error}';
    if (lo.nanometres != null &&
        hi.nanometres != null &&
        lo.nanometres! > hi.nanometres!) {
      return '$noun: the minimum is more than the maximum';
    }
    return null;
  }

  /// The feeder's size as typed; empty for a machine that is not a feeder.
  FeederSize get _feederSize {
    if (!_isFeeder) return FeederSize.none;
    int? nm(TextEditingController c) =>
        parseLengthToNanometres(c.text, 'mm').nanometres;
    return FeederSize(
      lengthMinNm: nm(_feedLengthMin),
      lengthMaxNm: nm(_feedLengthMax),
      breadthMinNm: nm(_feedBreadthMin),
      breadthMaxNm: nm(_feedBreadthMax),
    );
  }

  /// A compressor's spec sheet (owner, 2026-12-02: "fetch from online stores
  /// details added for compressors"): the columns makers' catalogues list,
  /// with the answers they offer. [id, label, the answers to offer first].
  static const List<(String, String, List<String>)> _compressorFields = [
    ('compressorType', 'Compressor Type',
        ['Reciprocating', 'Screw', 'Rotary vane', 'Scroll']),
    ('compressorStages', 'Stages', ['Single stage', 'Two stage']),
    ('compressorLubrication', 'Lubrication', ['Oil-lubricated', 'Oil-free']),
    ('compressorDrive', 'Drive', ['Belt', 'Direct']),
    ('workingPressure', 'Working Pressure (bar)', []),
    ('maxPressure', 'Max Pressure (bar)', []),
    ('airDelivery', 'Air Delivery FAD (CFM)', []),
    ('tankCapacity', 'Tank (litres)', []),
    ('noiseLevel', 'Noise (dB)', []),
  ];

  /// The boxes for [_compressorFields], by id.
  late final Map<String, TextEditingController> _compressor = {
    for (final (id, _, _) in _compressorFields)
      id: TextEditingController(text: _compressorValue(widget.machine, id)),
  };

  static String _compressorValue(Machine? m, String id) => switch (id) {
    'compressorType' => m?.compressorType,
    'compressorStages' => m?.compressorStages,
    'compressorLubrication' => m?.compressorLubrication,
    'compressorDrive' => m?.compressorDrive,
    'workingPressure' => m?.workingPressure,
    'maxPressure' => m?.maxPressure,
    'airDelivery' => m?.airDelivery,
    'tankCapacity' => m?.tankCapacity,
    'noiseLevel' => m?.noiseLevel,
    _ => null,
  } ?? '';

  String _compressorText(String id) => _compressor[id]!.text.trim();

  /// Whether the group picked is the default Compressors group: its machines
  /// carry a compressor's spec sheet in place of capacity, RPM and strokes.
  bool get _isCompressor =>
      _groupId != null &&
      (context.read<GroupsProvider>().findById(_groupId)?.isCompressors ??
          false);

  /// Whether the group picked is the default Feeders group: its capacity is a
  /// strip's size in mm, not a force; it has no motor, RPM or strokes.
  bool get _isFeeder =>
      _groupId != null &&
      (context.read<GroupsProvider>().findById(_groupId)?.isFeeders ?? false);

  /// True while a save is in flight, so a second click does not post twice.
  bool _isSaving = false;

  /// The machine being edited: the one opened, or the one this dialog has
  /// just made (Save & add photos).
  Machine? get _current => _saved ?? widget.machine;

  bool get _isNew => (_current?.id ?? '').trim().isEmpty;

  /// What machines already carry in [read], newest first, each once — every
  /// field is a dropdown of the answers given before (owner, 2026-11-30).
  List<String> _used(String Function(Machine m) read) {
    final machines = [...context.read<MachinesProvider>().machines]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final seen = <String>{};
    return [
      for (final m in machines)
        if (read(m).trim() case final v
            when v.isNotEmpty && seen.add(v.toLowerCase()))
          v,
    ];
  }

  /// The contacts other machines already have, newest first, each name once —
  /// one person often looks after several machines (owner, 2026-12-02: "there
  /// can be same contact for many machines, so name will be a dropdown").
  List<MachineContact> _knownContacts() {
    final machines = [...context.read<MachinesProvider>().machines]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final seen = <String>{};
    return [
      for (final m in machines)
        if (m.id != _current?.id &&
            m.machineContact.trim().isNotEmpty &&
            seen.add(m.machineContact.trim().toLowerCase()))
          MachineContact(
            name: m.machineContact.trim(),
            phones: m.contactPhones,
            emails: m.contactEmails,
            addresses: m.contactAddresses,
            addressLine: m.machineContactAddress,
          ),
    ];
  }

  /// The next free machine code for the group picked: "PP-3".
  String _suggestedCode() {
    final groups = context.read<GroupsProvider>();
    final group = _groupId == null ? null : groups.findById(_groupId);
    if (group == null) return '';
    final machines = context.read<MachinesProvider>().machines;
    final base = buildMachineNo(
      typeName: group.name,
      nextNumber: machines.where((m) => m.groupId == _groupId).length + 1,
    );
    if (base.isEmpty) return '';
    return nextFreeMachineNo(base, [
      for (final m in machines)
        if (m.id != _current?.id) m.assetId,
    ]);
  }

  /// One dropdown field: what was used before, or a new value typed.
  Widget _pick(
    String id,
    String label,
    TextEditingController controller,
    List<String> options, {
    VoidCallback? onChanged,
  }) {
    return PickOrTypeField(
      fieldKey: ValueKey<String>('machine-$id-field'),
      controller: controller,
      label: label,
      options: options,
      decoration: const InputDecoration(isDense: true),
      onChanged: () {
        onChanged?.call();
        setState(() {});
      },
    );
  }

  /// Every field in Enter order: the three cards' cells, as drawn.
  static const List<String> _cards = [
    'machine_dialog.identity',
    'machine_dialog.properties',
    'machine_dialog.motor',
  ];

  List<String> _chainKeys() => [
    for (final (card, ids) in [
      (_cards[0], ['group', 'name', 'make', 'dom', 'weight', 'contact']),
      if (_isFeeder)
        (_cards[1], ['length', 'breadth', 'code', 'status', 'hours'])
      else if (_isCompressor)
        (_cards[1], [
          for (final (id, _, _) in _compressorFields) id,
          'code',
          'status',
          'hours',
        ])
      else
        (_cards[1], ['capacity', 'code', 'status', 'rpm', 'strokes', 'hours']),
      // A feeder has no motor card.
      if (!_isFeeder)
        (_cards[2], ['hp', 'motorMake', 'motorDom', 'phase', 'rpm', 'pulley']),
    ])
      for (final id in ids)
        // A min / max box is two stops: its min, then its max.
        ...switch (id) {
          'length' when _isFeeder => [
            'machine-feed-length-min',
            'machine-feed-length-max',
          ],
          'breadth' when _isFeeder => [
            'machine-feed-breadth-min',
            'machine-feed-breadth-max',
          ],
          _ => ['arrange_${card}_$id'],
        },
  ];

  @override
  Widget build(BuildContext context) {
    // Just "Machine" (owner, 2026-11-30); a saved one says it is an edit.
    final title = _isNew ? 'Machine' : 'Edit Machine';
    final isLoading = context.watch<MachinesProvider>().isLoading;
    // Recently used first, not the default Feeders by the alphabet.
    final groups = machineGroupsByRecentUse(
      context.watch<GroupsProvider>().machineGroups.where((g) => !g.isArchived),
      context.read<MachinesProvider>().machines,
    );

    final identity = _MachineSection(
      title: 'Machine Profile',
      caption: 'Who it is, who built it, when',
      icon: Icons.precision_manufacturing_rounded,
      child: ArrangeableFieldGrid(
        storeKey: _cards[0],
        perRow: 3,
        showHandles: _arranging,
        fields: [
          ArrangeableField(
            id: 'group',
            label: 'Group',
            child: SearchableSelectField<int>(
              tapTargetKey: const ValueKey<String>('machine-group-field'),
              value: _groupId,
              decoration: const InputDecoration(
                labelText: 'Group',
                isDense: true,
              ),
              dialogTitle: 'Machine Group',
              searchHintText: 'Search machine groups',
              options: [
                for (final g in groups)
                  SearchableSelectOption<int>(value: g.id, label: g.name),
              ],
              onChanged: (val) => setState(() {
                _groupId = val;
                // The code follows the group until it is picked or typed.
                if (!_codePinned) _assetIdController.text = _suggestedCode();
              }),
              validator: (val) => val == null ? 'Required' : null,
              onCreateOption: (query) async {
                final created = await GroupsScreen.openEditor(
                  context,
                  groupType: 'machine',
                  initialName: query,
                );
                if (!context.mounted || created == null) return null;
                await context.read<GroupsProvider>().refresh();
                return SearchableSelectOption<int>(
                  value: created.id,
                  label: created.name,
                );
              },
              createOptionLabelBuilder: (query) => 'Create group "$query"',
            ),
          ),
          ArrangeableField(
            id: 'name',
            label: 'Name',
            child: _pick('name', 'Name', _nameController, _used((m) => m.name)),
          ),
          ArrangeableField(
            id: 'make',
            label: 'Machine Made By',
            child: _pick(
              'make',
              'Machine Made By',
              _machineMakeController,
              _used((m) => m.machineMake),
            ),
          ),
          ArrangeableField(
            id: 'dom',
            label: 'Manufacturing Date',
            child: _DateField(
              fieldKey: const ValueKey<String>('machine-dom-field'),
              label: 'Manufacturing Date',
              value: _builtOn,
              fallbackYear: widget.machine?.manufacturedYear,
              onPicked: (day) => setState(() {
                _builtOn = day;
                _manufacturedYearController.text = day == null
                    ? ''
                    : day.substring(0, 4);
              }),
            ),
          ),
          ArrangeableField(
            id: 'weight',
            label: 'Machine Weight',
            child: _pick(
              'weight',
              'Machine Weight (kg)',
              _weightController,
              _used((m) => m.machineWeight),
            ),
          ),
          // Who to call about it (owner, 2026-12-01): a button that drops
          // down the contact's name, number, email and address.
          ArrangeableField(
            id: 'contact',
            label: 'Machine Contact',
            child: _ContactButton(
              fieldKey: const ValueKey<String>('machine-contact-field'),
              draft: _contact,
              contacts: _knownContacts(),
              onChanged: () => setState(() {}),
            ),
          ),
        ],
      ),
    );

    final properties = _MachineSection(
      title: 'Machine Properties',
      caption: 'What it can press, and how fast',
      icon: Icons.tune_rounded,
      child: ArrangeableFieldGrid(
        storeKey: _cards[1],
        perRow: 3,
        showHandles: _arranging,
        fields: [
          // A feeder's capacity is the strip it takes: length and breadth,
          // each min to max (owner, 2026-12-02). Anything else's is a force.
          if (_isFeeder) ...[
            ArrangeableField(
              id: 'length',
              label: 'Length',
              child: MinMaxLengthField(
                key: const ValueKey<String>('machine-feed-length-field'),
                label: 'Length',
                minController: _feedLengthMin,
                maxController: _feedLengthMax,
                minKey: const ValueKey<String>('machine-feed-length-min'),
                maxKey: const ValueKey<String>('machine-feed-length-max'),
                errorText: _feederSizeProblem(
                  'Length',
                  _feedLengthMin,
                  _feedLengthMax,
                ),
                onChanged: () => setState(() {}),
              ),
            ),
            ArrangeableField(
              id: 'breadth',
              label: 'Breadth',
              child: MinMaxLengthField(
                key: const ValueKey<String>('machine-feed-breadth-field'),
                label: 'Breadth',
                minController: _feedBreadthMin,
                maxController: _feedBreadthMax,
                minKey: const ValueKey<String>('machine-feed-breadth-min'),
                maxKey: const ValueKey<String>('machine-feed-breadth-max'),
                errorText: _feederSizeProblem(
                  'Breadth',
                  _feedBreadthMin,
                  _feedBreadthMax,
                ),
                onChanged: () => setState(() {}),
              ),
            ),
          ] else if (_isCompressor) ...[
            // A compressor's spec sheet in place of capacity, RPM and
            // strokes; each a dropdown of the catalogue's answers and what
            // other machines have, or typed.
            for (final (id, label, offered) in _compressorFields)
              ArrangeableField(
                id: id,
                label: label,
                child: _pick(
                  id,
                  label,
                  _compressor[id]!,
                  {
                    ...offered,
                    ..._used((m) => _compressorValue(m, id)),
                  }.toList(),
                ),
              ),
          ] else
            ArrangeableField(
              id: 'capacity',
              label: 'Capacity',
              child: ForceCapacityField(
                fieldKey: const ValueKey<String>('machine-capacity-field'),
                controller: _capacityController,
                unitSymbol: _capacityUnit,
                kind: _capacityKind,
                errorText: _capacityError,
                compactFreeHand: true,
                suggestions: [
                  for (final m in context.read<MachinesProvider>().machines)
                    if ((m.capacityKgf ?? 0) > 0)
                      formatCapacityFromKgf(m.capacityKgf, _capacityUnit),
                ].toSet().toList(),
                onUnitChanged: (symbol) => setState(() {
                  _capacityUnit = symbol;
                  _capacityError = null;
                }),
                onKindChanged: (kind) => setState(() {
                  _capacityKind = kind;
                  _capacityError = null;
                }),
                onChanged: () {
                  final parsed = parseCapacityToKgf(
                    _capacityController.text,
                    _capacityUnit,
                  );
                  if (parsed.error != _capacityError) {
                    setState(() => _capacityError = parsed.error);
                  }
                },
              ),
            ),
          ArrangeableField(
            id: 'code',
            label: 'Machine Code',
            child: _pick(
              'code',
              'Machine Code',
              _assetIdController,
              [if (_suggestedCode() case final next when next.isNotEmpty) next],
              onChanged: () => _codePinned = true,
            ),
          ),
          ArrangeableField(
            id: 'status',
            label: 'Status',
            child: SearchableSelectField<MachineStatus>(
              tapTargetKey: const ValueKey<String>('machine-status-field'),
              value: _status,
              decoration: const InputDecoration(
                labelText: 'Status',
                isDense: true,
              ),
              dialogTitle: 'Status',
              options: [
                for (final s in MachineStatus.values)
                  SearchableSelectOption(value: s, label: s.name.toUpperCase()),
              ],
              onChanged: (val) {
                if (val != null) setState(() => _status = val);
              },
            ),
          ),
          // The machine's own RPM (owner, 2026-11-30) — the motor's is in
          // the Motor card. A feeder or a compressor has neither RPM nor
          // strokes.
          if (!_isFeeder && !_isCompressor)
            ArrangeableField(
              id: 'rpm',
              label: 'RPM',
              child: _pick(
                'machine-rpm',
                'RPM',
                _machineRpmController,
                _used((m) => m.machineRpm),
              ),
            ),
          if (!_isFeeder && !_isCompressor)
            ArrangeableField(
              id: 'strokes',
              label: 'Stroke / Min',
              child: _pick(
                'strokes',
                'Stroke / Min',
                _strokesPerMinuteController,
                _used((m) => '${m.strokesPerMinute ?? ''}'),
              ),
            ),
          ArrangeableField(
            id: 'hours',
            label: 'Running Hrs',
            child: _pick(
              'hours',
              'Running Hrs',
              _runningHoursController,
              _used((m) => '${m.runningHours ?? ''}'),
            ),
          ),
        ],
      ),
    );

    final motor = _MachineSection(
      title: 'Motor',
      caption: 'What drives it',
      icon: Icons.electric_bolt_rounded,
      child: ArrangeableFieldGrid(
        storeKey: _cards[2],
        perRow: 3,
        showHandles: _arranging,
        fields: [
          ArrangeableField(
            id: 'hp',
            label: 'Horse Power',
            child: _pick(
              'hp',
              'Horse Power (HP)',
              _motorHpController,
              _used((m) => m.motorHp),
            ),
          ),
          ArrangeableField(
            id: 'motorMake',
            label: 'Motor Made By',
            child: _pick(
              'motor-make',
              'Motor Made By',
              _motorMakeController,
              _used((m) => m.motorMake),
            ),
          ),
          // The motor's own date (owner, 2026-12-01: "add motor
          // manufacturing date") — picked as the machine's is.
          ArrangeableField(
            id: 'motorDom',
            label: 'Motor Manufacturing Date',
            child: _DateField(
              fieldKey: const ValueKey<String>('machine-motor-dom-field'),
              label: 'Motor Manufacturing Date',
              value: _motorBuiltOn,
              onPicked: (day) => setState(() => _motorBuiltOn = day),
            ),
          ),
          ArrangeableField(
            id: 'phase',
            label: 'Phase',
            child: _pick('phase', 'Phase', _motorPhaseController, [
              ..._used((m) => m.motorPhase),
              for (final p in const ['Single phase', '3 phase'])
                if (!_used(
                  (m) => m.motorPhase,
                ).any((u) => u.toLowerCase() == p.toLowerCase()))
                  p,
            ]),
          ),
          ArrangeableField(
            id: 'rpm',
            label: 'RPM',
            child: _pick(
              'rpm',
              'RPM',
              _motorRpmController,
              _used((m) => m.motorRpm),
            ),
          ),
          ArrangeableField(
            id: 'pulley',
            label: 'Pulley Size',
            // In inches (owner, 2026-12-01), as the weight is in kg.
            child: _pick(
              'pulley',
              'Pulley Size (inch)',
              _pulleyController,
              _used((m) => m.pulleySize),
            ),
          ),
        ],
      ),
    );

    return Form(
      key: _formKey,
      child: ErpFormScaffold(
        onClose: widget.onCancel,
        // In a folder the title, the handles' button and × are in its tab.
        showHeader: _folderTab == null,
        headerActions: _arrangeButton(),
        title: title,
        // One screen, no scroll: three cards of five, three to a row, and
        // the photos beside them.
        body: EnterChainScope(
          key: _chainKey,
          fieldKeys: _chainKeys,
          inReadingOrder: true,
          onEnd: () {
            if (_enterSaves) {
              _submit();
              return;
            }
            setState(() => _enterSaves = true);
            _chainKey.currentState?.hold();
          },
          onHoldChanged: (holding) {
            if (!holding && _enterSaves) setState(() => _enterSaves = false);
          },
          // The photos card runs the full height of the three cards beside
          // it (owner, 2026-12-01: "elongate the photo box to match the sum
          // of height of those three cards"). The cards set the height; the
          // photos card is laid over the right of it, so no intrinsic pass.
          child: Stack(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 7,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        identity,
                        const SizedBox(height: 12),
                        properties,
                        // A feeder has no motor (owner, 2026-12-02).
                        if (!_isFeeder) ...[const SizedBox(height: 12), motor],
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  const Spacer(flex: 3),
                ],
              ),
              Positioned.fill(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Spacer(flex: 7),
                    const SizedBox(width: 16),
                    Expanded(flex: 3, child: _photosCard()),
                  ],
                ),
              ),
            ],
          ),
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 12,
          children: [
            if (_enterSaves)
              Text(
                _isNew
                    ? 'Press Enter to create the machine'
                    : 'Press Enter to save the machine',
                key: const ValueKey<String>('machine-enter-saves'),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: SoftErpTheme.accentInk,
                ),
              ),
            AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.secondary,
              onPressed:
                  widget.onCancel ?? () => Navigator.of(context).maybePop(),
            ),
            AppButton(
              key: const ValueKey<String>('machine-dialog-save'),
              label: _isNew ? 'Create Machine' : 'Save Changes',
              isLoading: isLoading || _isSaving,
              onPressed: _submit,
            ),
          ],
        ),
      ),
    );
  }

  /// Photos, from this computer or the phone — the gallery a machine has on
  /// the item sheet (up to five; an empty slot takes a file here or a shot on
  /// the phone). A new machine is saved first, so they have somewhere to go.
  Widget _photosCard() {
    final current = _current;
    final id = _isNew ? null : current!.id;
    final name = (current?.assetId ?? '').trim().isNotEmpty
        ? current!.assetId.trim()
        : (_assetIdController.text.trim().isEmpty
              ? 'this machine'
              : _assetIdController.text.trim());
    return _MachineSection(
      title: 'Photos',
      caption: 'From this computer or your phone',
      icon: Icons.photo_camera_rounded,
      fill: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (MiniPhoto.isAvailable(context))
            Expanded(
              child: LayoutBuilder(
                // As big as the card's room allows: it is square.
                // The whole box, the whole photo inside it (owner, 2026-12-01:
                // "adjust full photo inside that vertical box").
                builder: (context, box) => Center(
                  child: MiniPhoto(
                    key: ValueKey<String>(
                      'machine_dialog_photos_${id ?? 'new'}',
                    ),
                    owner: PhotoOwner.machine,
                    id: id,
                    size: math.max(48.0, box.maxWidth),
                    height: math.max(48.0, box.maxHeight),
                    fit: BoxFit.contain,
                    label: 'Machine photos',
                    what: 'machine photo',
                    fallbackUrl: current?.primaryPhotoUrl,
                    disabledReason:
                        'Save the machine first — then add photos from this '
                        'computer or the phone',
                    onOpen: id == null
                        ? null
                        : () => showMachinePhotoGallery(
                            context,
                            machineId: id,
                            machineName: name,
                          ),
                  ),
                ),
              ),
            ),
          if (id == null) ...[
            const SizedBox(height: 12),
            AppButton(
              key: const ValueKey<String>('machine-save-add-photos'),
              label: 'Save & add photos',
              icon: Icons.add_a_photo_outlined,
              variant: AppButtonVariant.secondary,
              dense: true,
              isLoading: _isSaving,
              onPressed: () => _submit(stayOpen: true),
            ),
          ],
        ],
      ),
    );
  }

  /// The name typed, or — left empty — the machine code.
  String _savedName() {
    final typed = _nameController.text.trim();
    return typed.isNotEmpty ? typed : _assetIdController.text.trim();
  }

  void _submit({bool stayOpen = false}) async {
    if (_isSaving) return;
    if (!_formKey.currentState!.validate()) return;
    if (_assetIdController.text.trim().isEmpty) {
      showAppToast(
        context,
        'A machine needs its Machine Code.',
        kind: AppToastKind.error,
      );
      return;
    }
    final problem = _numberProblem();
    if (problem != null) {
      showAppToast(context, problem, kind: AppToastKind.error);
      return;
    }
    setState(() => _isSaving = true);
    try {
      await _save(stayOpen: stayOpen);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _save({bool stayOpen = false}) async {
    // Construct Custom Properties list
    final customPropsList = <CustomProperty>[];
    for (var prop in _customProperties) {
      if (prop.key.trim().isNotEmpty) {
        customPropsList.add(
          CustomProperty(
            key: prop.key.trim(),
            value: prop.value.trim(),
            type: prop.type,
            unitId: prop.unitId,
            options: prop.options,
          ),
        );
      }
    }

    final capabilitiesList = <MachineCapability>[];
    for (var cap in _capabilities) {
      if (cap.processType.trim().isNotEmpty &&
          cap.inputUnitId != null &&
          cap.outputUnitId != null) {
        capabilitiesList.add(
          MachineCapability(
            id: cap.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
            processType: cap.processType.trim(),
            inputMaterialBarcode: cap.inputMaterialBarcode.trim(),
            inputMaterialName: cap.inputMaterialName.trim(),
            inputUnitId: cap.inputUnitId!,
            inputUnitLabel:
                context
                    .read<UnitsProvider>()
                    .findById(cap.inputUnitId)
                    ?.symbol ??
                '',
            outputMaterialBarcode: cap.outputMaterialBarcode.trim(),
            outputMaterialName: cap.outputMaterialName.trim(),
            outputUnitId: cap.outputUnitId!,
            outputUnitLabel:
                context
                    .read<UnitsProvider>()
                    .findById(cap.outputUnitId)
                    ?.symbol ??
                '',
            dieId: cap.dieId?.trim().isEmpty ?? true ? null : cap.dieId?.trim(),
            dieName: cap.dieName?.trim().isEmpty ?? true
                ? null
                : cap.dieName?.trim(),
            expectedYieldRatio: cap.expectedYieldRatio,
            conversionFactor: cap.conversionFactor,
            durationPerUnit: cap.durationPerUnit,
          ),
        );
      }
    }

    // If we're creating a new machine, use the ID we might have generated during image upload
    // If _photoUrlController has text and we generated an ID, let's just use a timestamp if we didn't store it.
    // Wait, the id generation should be consistent.
    final id = _current?.id ?? '';

    final newMachine = Machine(
      id: id,
      // A machine already named keeps its name; a new one, or a copy, is
      // named by its Asset ID (there is no name field to type it in).
      name: _savedName(),
      assetId: _assetIdController.text.trim(),
      primaryPhotoUrl: _photoUrlController.text.trim(),
      groupId: _groupId,
      makeModel: '',
      serialNumber: '',
      location: null,
      installationDate: null,
      status: _status,
      reportOutputPerHour: _optionalDouble(_reportOutputPerHourController),
      setupMinutes: _optionalDouble(_setupMinutesController),
      laborCount: _optionalDouble(_laborCountController),
      powerKw: _optionalDouble(_powerKwController),
      reportNotes: _reportNotesController.text.trim(),
      machineMake: _machineMakeController.text.trim(),
      manufacturedYear: _optionalInt(_manufacturedYearController),
      feederMake: _feederMakeController.text.trim(),
      runningHours: _optionalInt(_runningHoursController),
      strokesPerMinute: _optionalInt(_strokesPerMinuteController),
      // A feeder's capacity is its width; anything else's a force. Only
      // the one that applies is kept, so a group changed does not leave the
      // other behind.
      capacityKind: _isFeeder
          ? ''
          : _capacityKind == CapacityKind.freeHand
          ? CapacityKind.freeHand.wire
          : (parseCapacityToKgf(_capacityController.text, _capacityUnit).kgf ==
                    null
                ? ''
                : CapacityKind.rated.wire),
      capacityKgf: _isFeeder || _capacityKind == CapacityKind.freeHand
          ? null
          : parseCapacityToKgf(_capacityController.text, _capacityUnit).kgf,
      feederSize: _feederSize,
      // A compressor's spec sheet — kept whatever the group, like the
      // motor's, so a machine moved between groups loses nothing.
      compressorType: _compressorText('compressorType'),
      compressorStages: _compressorText('compressorStages'),
      compressorLubrication: _compressorText('compressorLubrication'),
      compressorDrive: _compressorText('compressorDrive'),
      workingPressure: _compressorText('workingPressure'),
      maxPressure: _compressorText('maxPressure'),
      airDelivery: _compressorText('airDelivery'),
      tankCapacity: _compressorText('tankCapacity'),
      noiseLevel: _compressorText('noiseLevel'),
      dieFeedType: _dieFeedTypeController.text.trim(),
      manufacturedOn: _builtOn,
      machineWeight: _weightController.text.trim(),
      machineContact: _contact.name.text.trim(),
      // The first of each is the single field everything older reads; the
      // lists carry them all (2026-12-02).
      machineContactPhone: _contact.phoneValues.firstOrNull ?? '',
      machineContactEmail: _contact.emailValues.firstOrNull ?? '',
      machineContactAddress:
          _contact.addressValues.firstOrNull?.oneLine ?? '',
      machineContactAddressParts:
          _contact.addressValues.firstOrNull ?? AddressParts.empty,
      machineContactPhones: _contact.phoneValues,
      machineContactEmails: _contact.emailValues,
      machineContactAddresses: _contact.addressValues,
      machineRpm: _machineRpmController.text.trim(),
      motorHp: _motorHpController.text.trim(),
      motorMake: _motorMakeController.text.trim(),
      motorMadeOn: _motorBuiltOn,
      motorPhase: _motorPhaseController.text.trim(),
      motorRpm: _motorRpmController.text.trim(),
      pulleySize: _pulleyController.text.trim(),
      customProperties: customPropsList,
      capabilities: capabilitiesList,
      createdAt: widget.machine?.createdAt ?? DateTime.now(),
      updatedAt: DateTime.now(),
    );

    Machine? savedMachine;
    if (id.trim().isEmpty) {
      savedMachine = await context.read<MachinesProvider>().createMachine(
        newMachine,
      );
    } else {
      savedMachine = await context.read<MachinesProvider>().updateMachine(
        newMachine,
      );
    }

    if (savedMachine == null && mounted) {
      final error =
          context.read<MachinesProvider>().errorMessage ??
          'Failed to save machine';
      showAppSnack(SnackBar(content: Text(error), backgroundColor: SoftErpTheme.adaptFill(Colors.red)));
      return;
    }

    if (mounted && stayOpen) {
      // Saved so its photos have somewhere to go: the dialog stays, now on
      // that machine, and its gallery opens.
      setState(() => _saved = savedMachine);
      showAppToast(
        context,
        'Machine created — add its photos',
        kind: AppToastKind.success,
      );
      await showMachinePhotoGallery(
        context,
        machineId: savedMachine!.id,
        machineName: savedMachine.assetId,
      );
      return;
    }

    if (mounted) {
      showAppToast(
        context,
        id.trim().isEmpty ? 'Machine created' : 'Machine saved',
        kind: AppToastKind.success,
      );
      final onSaved = widget.onSaved;
      if (onSaved != null) {
        onSaved(savedMachine!);
      } else {
        Navigator.of(context).pop(savedMachine);
      }
    }
  }
}

/// Manufacturing Date: a calendar, opened by a click or by Enter. On the
/// Enter route an Enter straight after the pick goes on to the next field,
/// as a dropdown's does.
class _DateField extends StatefulWidget {
  const _DateField({
    required this.fieldKey,
    required this.label,
    required this.value,
    required this.onPicked,
    this.fallbackYear,
  });

  final Key fieldKey;
  final String label;

  /// 'YYYY-MM-DD', or null.
  final String? value;

  /// A year kept from before dates were (shown when there is no date).
  final int? fallbackYear;
  final ValueChanged<String?> onPicked;

  @override
  State<_DateField> createState() => _DateFieldState();
}

class _DateFieldState extends State<_DateField> {
  final FocusNode _focus = FocusNode(debugLabel: 'machine-date');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final now = DateTime.now();
    final current = DateTime.tryParse(widget.value ?? '');
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(1950),
      lastDate: DateTime(now.year + 1, 12, 31),
      helpText: widget.label,
    );
    if (!mounted) return;
    _focus.requestFocus();
    if (picked == null) return;
    widget.onPicked(
      '${picked.year.toString().padLeft(4, '0')}-'
      '${picked.month.toString().padLeft(2, '0')}-'
      '${picked.day.toString().padLeft(2, '0')}',
    );
  }

  String get _shown {
    final day = DateTime.tryParse(widget.value ?? '');
    if (day != null) {
      return '${day.day.toString().padLeft(2, '0')}/'
          '${day.month.toString().padLeft(2, '0')}/${day.year}';
    }
    return widget.fallbackYear?.toString() ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return Focus(
      key: widget.fieldKey,
      focusNode: _focus,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent || !EnterTwice.isEnter(event)) {
          return KeyEventResult.ignored;
        }
        // Enter straight after the one that picked: on, as Tab.
        if (EnterTwice.isSecond(event) &&
            Actions.maybeFind<TabOutIntent>(node.context!) != null) {
          tabOutFrom(_focus, back: false);
          return KeyEventResult.handled;
        }
        unawaited(_open());
        return KeyEventResult.handled;
      },
      child: Builder(
        builder: (context) => InkWell(
          onTap: () {
            _focus.requestFocus();
            unawaited(_open());
          },
          child: InputDecorator(
            isFocused: Focus.of(context).hasFocus,
            decoration: InputDecoration(
              labelText: widget.label,
              isDense: true,
              suffixIcon: const Icon(Icons.calendar_month_outlined, size: 20),
            ),
            child: Text(
              shown.isEmpty ? 'Pick a date' : shown,
              style: TextStyle(
                fontSize: 15,
                color: shown.isEmpty
                    ? SoftErpTheme.textSecondary
                    : SoftErpTheme.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Machine Contact as a button (owner, 2026-12-01: "when clicked it will drop
/// down with fields to fill — address, email, number"). The button shows who
/// it is; the drop-down under it holds the name and every number, email and
/// address the contact has (2026-12-02: "there can be multiple").
/// Enter opens it, Enter goes down its fields, and Enter on the last closes
/// it and moves on; Escape or a click outside closes it, keeping what was
/// typed.
class _ContactButton extends StatefulWidget {
  const _ContactButton({
    required this.fieldKey,
    required this.draft,
    required this.onChanged,
    this.contacts = const <MachineContact>[],
  });

  final Key fieldKey;
  final ContactDraft draft;
  final VoidCallback onChanged;

  /// Contacts other machines already have, for the Name list.
  final List<MachineContact> contacts;

  @override
  State<_ContactButton> createState() => _ContactButtonState();
}

/// A machine's contact as another machine already has it.
class MachineContact {
  const MachineContact({
    required this.name,
    this.phones = const <String>[],
    this.emails = const <String>[],
    this.addresses = const <AddressParts>[],
    this.addressLine = '',
  });

  final String name;
  final List<String> phones;
  final List<String> emails;
  final List<AddressParts> addresses;

  /// The one-line address a machine saved before there were parts.
  final String addressLine;
}

/// The contact being edited: a name, and one box or more for each of its
/// numbers, emails and addresses. Owned by the dialog, edited in the
/// drop-down; there is always at least one box of each, so the first keeps
/// the keys it always had.
class ContactDraft extends ChangeNotifier {
  ContactDraft();

  final TextEditingController name = TextEditingController();
  final List<TextEditingController> phones = [TextEditingController()];
  final List<TextEditingController> emails = [TextEditingController()];
  final List<AddressPartsControllers> addresses = [AddressPartsControllers()];

  void load(Machine? m) {
    name.text = m?.machineContact ?? '';
    _fill(
      phones: m?.contactPhones ?? const [],
      emails: m?.contactEmails ?? const [],
      addresses: m?.contactAddresses ?? const [],
      legacyAddress: m?.machineContactAddress ?? '',
    );
  }

  /// A known contact picked by name: its numbers, emails and addresses.
  void fillFrom(MachineContact c) => _fill(
    phones: c.phones,
    emails: c.emails,
    addresses: c.addresses,
    legacyAddress: c.addressLine,
  );

  void _fill({
    required List<String> phones,
    required List<String> emails,
    required List<AddressParts> addresses,
    required String legacyAddress,
  }) {
    _resize(this.phones, phones.isEmpty ? 1 : phones.length, TextEditingController.new);
    _resize(this.emails, emails.isEmpty ? 1 : emails.length, TextEditingController.new);
    _resizeAddresses(addresses.isEmpty ? 1 : addresses.length);
    for (var i = 0; i < this.phones.length; i += 1) {
      this.phones[i].text = i < phones.length ? phones[i] : '';
    }
    for (var i = 0; i < this.emails.length; i += 1) {
      this.emails[i].text = i < emails.length ? emails[i] : '';
    }
    for (var i = 0; i < this.addresses.length; i += 1) {
      this.addresses[i].load(
        i < addresses.length ? addresses[i] : AddressParts.empty,
        // A one-line address from before the parts opens in the first box.
        legacy: i == 0 && addresses.isEmpty ? legacyAddress : '',
      );
    }
    notifyListeners();
  }

  static void _resize(
    List<TextEditingController> list,
    int length,
    TextEditingController Function() make,
  ) {
    while (list.length > length) {
      list.removeLast().dispose();
    }
    while (list.length < length) {
      list.add(make());
    }
  }

  void _resizeAddresses(int length) {
    while (addresses.length > length) {
      addresses.removeLast().dispose();
    }
    while (addresses.length < length) {
      addresses.add(AddressPartsControllers());
    }
  }

  void addPhone() {
    phones.add(TextEditingController());
    notifyListeners();
  }

  void addEmail() {
    emails.add(TextEditingController());
    notifyListeners();
  }

  void addAddress() {
    addresses.add(AddressPartsControllers());
    notifyListeners();
  }

  void removePhone(int i) {
    if (phones.length > 1) phones.removeAt(i).dispose();
    notifyListeners();
  }

  void removeEmail(int i) {
    if (emails.length > 1) emails.removeAt(i).dispose();
    notifyListeners();
  }

  void removeAddress(int i) {
    if (addresses.length > 1) addresses.removeAt(i).dispose();
    notifyListeners();
  }

  List<String> get phoneValues => [
    for (final c in phones)
      if (c.text.trim().isNotEmpty) c.text.trim(),
  ];

  List<String> get emailValues => [
    for (final c in emails)
      if (c.text.trim().isNotEmpty) c.text.trim(),
  ];

  List<AddressParts> get addressValues => [
    for (final a in addresses)
      if (!a.value.isEmpty) a.value,
  ];

  bool get hasBadEmail =>
      emailValues.any((e) => !_emailShape.hasMatch(e));

  /// The keys of a phone, email or address box: the first keeps the one it
  /// always had.
  static String phoneKey(int i) =>
      i == 0 ? 'machine-contact-phone' : 'machine-contact-phone-$i';
  static String emailKey(int i) =>
      i == 0 ? 'machine-contact-email' : 'machine-contact-email-$i';
  static String addressPrefix(int i) =>
      i == 0 ? 'machine-contact' : 'machine-contact-$i';

  @override
  void dispose() {
    name.dispose();
    for (final c in [...phones, ...emails]) {
      c.dispose();
    }
    for (final a in addresses) {
      a.dispose();
    }
    super.dispose();
  }
}

/// An email's shape, as the server checks it.
final RegExp _emailShape = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

class _ContactButtonState extends State<_ContactButton> {
  final FocusNode _focus = FocusNode(debugLabel: 'machine-contact');
  bool _open = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _show() async {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final at = box.localToGlobal(Offset.zero) & box.size;
    setState(() => _open = true);
    final moveOn = await showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close contact',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (context, _, _) => _ContactDropDown(
        anchor: at,
        draft: widget.draft,
        contacts: widget.contacts,
      ),
      transitionBuilder: (context, animation, _, child) {
        final eased = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
        );
        return FadeTransition(
          opacity: eased,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, -0.02),
              end: Offset.zero,
            ).animate(eased),
            child: child,
          ),
        );
      },
    );
    if (!mounted) return;
    setState(() => _open = false);
    widget.onChanged();
    _focus.requestFocus();
    if (moveOn == true) tabOutFrom(_focus, back: false);
  }

  String get _shown {
    final name = widget.draft.name.text.trim();
    final phones = widget.draft.phoneValues;
    return [
      name,
      if (phones.isNotEmpty) phones.first,
      if (phones.length > 1) '+${phones.length - 1}',
    ].where((p) => p.isNotEmpty).join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final badEmail = widget.draft.hasBadEmail;
    return Focus(
      key: widget.fieldKey,
      focusNode: _focus,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent || !EnterTwice.isEnter(event)) {
          return KeyEventResult.ignored;
        }
        if (EnterTwice.isSecond(event) &&
            Actions.maybeFind<TabOutIntent>(node.context!) != null) {
          tabOutFrom(_focus, back: false);
          return KeyEventResult.handled;
        }
        unawaited(_show());
        return KeyEventResult.handled;
      },
      child: Builder(
        builder: (context) => InkWell(
          onTap: () {
            _focus.requestFocus();
            unawaited(_show());
          },
          child: InputDecorator(
            isFocused: _open || Focus.of(context).hasFocus,
            decoration: InputDecoration(
              labelText: 'Machine Contact',
              isDense: true,
              errorText: badEmail ? 'Check the email' : null,
              suffixIcon: AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: const Duration(milliseconds: 180),
                child: const Icon(Icons.expand_more_rounded, size: 22),
              ),
            ),
            child: Text(
              shown.isEmpty ? 'Add contact' : shown,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                color: shown.isEmpty
                    ? SoftErpTheme.textSecondary
                    : SoftErpTheme.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The drop-down under Machine Contact: the name, then every number, email
/// and address with "+ Add", and Done. Pops true when Enter left the last box
/// (the Enter route goes on), else null.
class _ContactDropDown extends StatefulWidget {
  const _ContactDropDown({
    required this.anchor,
    required this.draft,
    this.contacts = const <MachineContact>[],
  });

  final Rect anchor;
  final ContactDraft draft;
  final List<MachineContact> contacts;

  @override
  State<_ContactDropDown> createState() => _ContactDropDownState();
}

class _ContactDropDownState extends State<_ContactDropDown> {
  /// Enter through the boxes as everywhere else (Enter keeps, Enter again
  /// goes on); past the last PIN code the drop-down closes and the dialog's
  /// own Enter route goes on.
  final GlobalKey<EnterChainScopeState> _chain = GlobalKey();

  ContactDraft get _draft => widget.draft;

  List<String> _keys() => [
    'machine-contact-name',
    for (var i = 0; i < _draft.phones.length; i += 1) ContactDraft.phoneKey(i),
    for (var i = 0; i < _draft.emails.length; i += 1) ContactDraft.emailKey(i),
    for (var i = 0; i < _draft.addresses.length; i += 1)
      ...AddressPartsControllers.chainKeys(ContactDraft.addressPrefix(i)),
  ];

  @override
  void initState() {
    super.initState();
    _draft.addListener(_redraw);
    // The cursor in Name as the drop-down opens — a list, so it is put there
    // rather than autofocused.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _chain.currentState?.focusFirst();
    });
  }

  @override
  void dispose() {
    _draft.removeListener(_redraw);
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  /// Name picked or typed: a contact another machine has fills in the rest —
  /// the same person, the same numbers, emails and addresses.
  void _named() {
    final typed = _draft.name.text.trim().toLowerCase();
    final known = widget.contacts
        .where((c) => c.name.toLowerCase() == typed)
        .firstOrNull;
    if (known != null) _draft.fillFrom(known);
    setState(() {});
  }

  /// A new box, with the cursor in it.
  void _added(String key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final field = find(key);
      field?.requestFocus();
    });
  }

  /// The text box under [key], if drawn.
  FocusNode? find(String key) {
    FocusNode? node;
    void walk(Element e) {
      if (node != null) return;
      final w = e.widget;
      if (w.key == ValueKey<String>(key)) {
        void inner(Element x) {
          if (node != null) return;
          if (x.widget is EditableText) {
            node = (x.widget as EditableText).focusNode;
            return;
          }
          x.visitChildren(inner);
        }

        inner(e);
        return;
      }
      e.visitChildren(walk);
    }

    (context as Element).visitChildren(walk);
    return node;
  }

  Widget _box(
    String key,
    String label,
    IconData icon,
    TextEditingController controller, {
    TextInputType? keyboard,
    String? error,
    VoidCallback? onRemove,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              key: ValueKey<String>(key),
              controller: controller,
              keyboardType: keyboard,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontSize: 15),
              decoration: InputDecoration(
                labelText: label,
                isDense: true,
                errorText: error,
                prefixIcon: Icon(icon, size: 20),
              ),
            ),
          ),
          if (onRemove != null)
            // A click's, not a stop on the Enter route.
            ExcludeFocus(
              child: IconButton(
                key: ValueKey<String>('$key-remove'),
                tooltip: 'Remove',
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: onRemove,
              ),
            ),
        ],
      ),
    );
  }

  Widget _add(String key, String label, VoidCallback onPressed) {
    return Align(
      alignment: Alignment.centerLeft,
      child: ExcludeFocus(
        child: TextButton.icon(
          key: ValueKey<String>(key),
          onPressed: onPressed,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(label, style: const TextStyle(fontSize: 14)),
        ),
      ),
    );
  }

  static TextStyle get _heading => TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: _quiet,
  );

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final width = math.min(
      screen.width - 24,
      math.max(widget.anchor.width, 520.0),
    );
    final left = math.min(widget.anchor.left, screen.width - width - 12);
    // Below the button when there is room; above it when there is more.
    final roomBelow = screen.height - widget.anchor.bottom - 18;
    final roomAbove = widget.anchor.top - 18;
    final below = roomBelow >= 420 || roomBelow >= roomAbove;
    final maxHeight = math.max(240.0, below ? roomBelow : roomAbove);
    final draft = _draft;
    final card = Material(
      key: const ValueKey<String>('machine-contact-dropdown'),
      color: SoftErpTheme.cardSurface,
      elevation: 10,
      shadowColor: const Color(0x33000000),
      borderRadius: BorderRadius.circular(16),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: EnterChainScope(
            key: _chain,
            fieldKeys: _keys,
            onEnd: () => Navigator.of(context).pop(true),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // A list of the contacts other machines have; a new name is
                // typed.
                PickOrTypeField(
                  fieldKey: const ValueKey<String>('machine-contact-name'),
                  controller: draft.name,
                  label: 'Name',
                  options: [for (final c in widget.contacts) c.name],
                  decoration: const InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.person_outline_rounded, size: 20),
                  ),
                  onChanged: _named,
                ),
                const SizedBox(height: 12),
                Text('Numbers', style: _heading),
                const SizedBox(height: 6),
                for (var i = 0; i < draft.phones.length; i += 1)
                  _box(
                    ContactDraft.phoneKey(i),
                    i == 0 ? 'Number' : 'Number ${i + 1}',
                    Icons.call_outlined,
                    draft.phones[i],
                    keyboard: TextInputType.phone,
                    onRemove: draft.phones.length > 1
                        ? () => draft.removePhone(i)
                        : null,
                  ),
                _add('machine-contact-add-phone', 'Add number', () {
                  draft.addPhone();
                  _added(ContactDraft.phoneKey(draft.phones.length - 1));
                }),
                const SizedBox(height: 4),
                Text('Emails', style: _heading),
                const SizedBox(height: 6),
                for (var i = 0; i < draft.emails.length; i += 1)
                  _box(
                    ContactDraft.emailKey(i),
                    i == 0 ? 'Email' : 'Email ${i + 1}',
                    Icons.mail_outline_rounded,
                    draft.emails[i],
                    keyboard: TextInputType.emailAddress,
                    error: draft.emails[i].text.trim().isNotEmpty &&
                            !_emailShape.hasMatch(draft.emails[i].text.trim())
                        ? 'Not an email address'
                        : null,
                    onRemove: draft.emails.length > 1
                        ? () => draft.removeEmail(i)
                        : null,
                  ),
                _add('machine-contact-add-email', 'Add email', () {
                  draft.addEmail();
                  _added(ContactDraft.emailKey(draft.emails.length - 1));
                }),
                for (var i = 0; i < draft.addresses.length; i += 1) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          draft.addresses.length == 1
                              ? 'Address'
                              : 'Address ${i + 1}',
                          style: _heading,
                        ),
                      ),
                      if (draft.addresses.length > 1)
                        ExcludeFocus(
                          child: TextButton(
                            key: ValueKey<String>(
                              '${ContactDraft.addressPrefix(i)}-address-remove',
                            ),
                            onPressed: () => draft.removeAddress(i),
                            child: const Text('Remove'),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // As forms ask for it (owner, 2026-12-01).
                  AddressPartsFields(
                    key: ObjectKey(draft.addresses[i]),
                    controllers: draft.addresses[i],
                    keyPrefix: ContactDraft.addressPrefix(i),
                    perRow: 2,
                  ),
                ],
                _add('machine-contact-add-address', 'Add address', () {
                  draft.addAddress();
                  _added(
                    '${ContactDraft.addressPrefix(draft.addresses.length - 1)}'
                    '-address-line1',
                  );
                }),
                Align(
                  alignment: Alignment.centerRight,
                  child: AppButton(
                    key: const ValueKey<String>('machine-contact-done'),
                    label: 'Done',
                    dense: true,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Stack(
      children: [
        Positioned(
          left: math.max(12.0, left),
          top: below ? widget.anchor.bottom + 6 : null,
          bottom: below ? null : screen.height - widget.anchor.top + 6,
          width: width,
          child: card,
        ),
      ],
    );
  }
}

/// The dialog's cards in an industrial-yellow-on-Apple look (owner,
/// 2026-11-30: "colors of CAT company like that yellow and something from
/// Apple's design"): plain white with large soft corners and a barely-there
/// shadow, no borders; a near-black title with a quiet grey caption; the one
/// note of colour a small black-on-yellow badge for the icon. Colour only —
/// no mark or name of anyone's.
Color get _yellow => SoftErpTheme.adapt(const Color(0xFFFFCD11));
Color get _ink => SoftErpTheme.adaptInk(const Color(0xFF1D1D1F));
Color get _quiet => SoftErpTheme.adapt(const Color(0xFF86868B));

class _MachineSection extends StatefulWidget {
  const _MachineSection({
    required this.title,
    required this.caption,
    required this.icon,
    required this.child,
    this.fill = false,
  });

  final String title;
  final String caption;
  final IconData icon;
  final Widget child;

  /// Takes the height it is given (the photos card, as tall as the three
  /// cards beside it) instead of its content's.
  final bool fill;

  @override
  State<_MachineSection> createState() => _MachineSectionState();
}

class _MachineSectionState extends State<_MachineSection> {
  /// The caption is there only under the pointer (owner, 2026-11-30: "keep
  /// the subtext on mouse hover only") — calm until asked.
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final caption = widget.caption;
    final icon = widget.icon;
    final child = widget.child;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        key: ValueKey<String>('machine-section-$title'),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0A000000),
              blurRadius: 2,
              offset: Offset(0, 1),
            ),
            BoxShadow(
              color: Color(0x0F000000),
              blurRadius: 24,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: _yellow,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 17, color: _ink),
                ),
                const SizedBox(width: 10),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: _ink,
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  // Kept in its place, only faded: nothing moves on hover.
                  child: AnimatedOpacity(
                    key: ValueKey<String>('machine-section-caption-$title'),
                    opacity: _hovered ? 1 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: Text(
                      caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.1,
                        color: _quiet,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (widget.fill) Expanded(child: child) else child,
          ],
        ),
      ),
    );
  }
}
