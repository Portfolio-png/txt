import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../../core/widgets/soft_master_data.dart';
import '../../../../core/widgets/soft_primitives.dart';
import '../../domain/unit_definition.dart';
import '../../domain/unit_inputs.dart';
import '../providers/units_provider.dart';
import '../widgets/global_units_dialog.dart';

class UnitsScreen extends StatefulWidget {
  const UnitsScreen({super.key});

  /// Stays on the widget, not the state: the shell and shortcut handlers open
  /// the unit editor without a UnitsScreen mounted.
  static Future<UnitDefinition?> openEditor(
    BuildContext context, {
    UnitDefinition? unit,
    String initialName = '',
    String initialGroupName = '',
    int? initialConversionBaseUnitId,
  }) {
    return showErpFormDialog<UnitDefinition?>(
      context,
      maxWidth: 980,
      maxHeight: 860,
      child: _UnitEditorSheet(
        unit: unit,
        initialName: initialName,
        initialGroupName: initialGroupName,
        initialConversionBaseUnitId: initialConversionBaseUnitId,
      ),
    );
  }

  /// The unit editor for a host to embed rather than open as a dialog.
  static Widget editorPanel({
    required ValueChanged<UnitDefinition> onSaved,
    required VoidCallback onCancel,
  }) => _UnitEditorSheet(onSaved: onSaved, onCancel: onCancel);

  @override
  State<UnitsScreen> createState() => _UnitsScreenState();
}

class _UnitsScreenState extends State<UnitsScreen> {
  static const _prefsKey = 'units_grid_view';
  bool _isGridView = false;

  @override
  void initState() {
    super.initState();
    _restoreGridView();
  }

  Future<void> _restoreGridView() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _isGridView = prefs.getBool(_prefsKey) ?? false);
  }

  Future<void> _setGridView(bool value) async {
    setState(() => _isGridView = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsKey, value);
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<UnitsProvider>(
      builder: (context, units, _) {
        if (units.isLoading && units.units.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }

        return SoftMasterDataPage(
          title: 'Units',
          subtitleWidget: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => GlobalUnitsLibraryDialog.show(context),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.public,
                    color: SoftErpTheme.accentInk,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Global Units Library',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: SoftErpTheme.accentInk,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          action: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Always here, not only on an empty master: somebody who deleted
              // a unit months ago should get it back without retyping it, and
              // an offer that shows once and vanishes is one nobody can find.
              AppButton(
                key: const ValueKey<String>('units-load-starter'),
                label: 'Load standard units',
                icon: Icons.playlist_add_outlined,
                variant: AppButtonVariant.secondary,
                isLoading: units.isSaving,
                onPressed: () => _loadStarterUnits(context),
              ),
              const SizedBox(width: 12),
              AppButton(
                label: 'Add Unit',
                icon: Icons.add,
                isLoading: units.isSaving,
                onPressed: () => _openUnitEditor(context),
              ),
            ],
          ),
          toolbar: _UnitsToolbar(
            isGridView: _isGridView,
            onToggleView: () => _setGridView(!_isGridView),
          ),
          messages: [
            if (units.errorMessage != null)
              _UnitsMessageBanner(message: units.errorMessage!, isError: true),
          ],
          body: units.filteredUnits.isEmpty
              ? const AppEmptyState(
                  title: 'No units found',
                  message:
                      'Create a unit like Kilogram or Bundle to reuse it across inventory forms.',
                  icon: Icons.straighten_outlined,
                )
              : _isGridView
              ? _UnitsCardGrid(units: units.filteredUnits)
              : _UnitsTable(units: units.filteredUnits),
        );
      },
    );
  }

  /// Writes the standard units this workspace is missing, and says what it
  /// did — including when the answer is "nothing", which is what pressing it a
  /// second time should feel like.
  static Future<void> _loadStarterUnits(BuildContext context) async {
    final provider = context.read<UnitsProvider>();
    final added = await provider.seedStarterUnits();
    if (!context.mounted) return;
    if (provider.errorMessage != null) return;
    showAppToast(
      context,
      added == 0
          ? 'Nothing to add — you already have the standard units.'
          : 'Added $added unit${added == 1 ? '' : 's'}. Edit or remove any of '
                'them like any other.',
      kind: added == 0 ? AppToastKind.info : AppToastKind.success,
    );
  }

  static Future<UnitDefinition?> _openUnitEditor(
    BuildContext context, {
    UnitDefinition? unit,
    String initialName = '',
    String initialGroupName = '',
    int? initialConversionBaseUnitId,
  }) {
    return UnitsScreen.openEditor(
      context,
      unit: unit,
      initialName: initialName,
      initialGroupName: initialGroupName,
      initialConversionBaseUnitId: initialConversionBaseUnitId,
    );
  }
}

class _UnitsToolbar extends StatelessWidget {
  const _UnitsToolbar({required this.isGridView, required this.onToggleView});

  final bool isGridView;
  final VoidCallback onToggleView;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<UnitsProvider>();
    final isDesktop = MediaQuery.of(context).size.width >= 900;
    return SoftMasterToolbar(
      children: [
        if (!isDesktop)
          SoftMasterSearchField(
            width: 300,
            hintText: 'Search units or symbols',
            onChanged: provider.setSearchQuery,
          ),
        SoftViewToggleButton(isGridView: isGridView, onTap: onToggleView),
      ],
    );
  }
}

class _UnitsCardGrid extends StatelessWidget {
  const _UnitsCardGrid({required this.units});

  final List<UnitDefinition> units;

  @override
  Widget build(BuildContext context) {
    return SoftEntityCardGrid(
      itemCount: units.length,
      itemBuilder: (context, index) {
        final unit = units[index];
        final conversion = unit.conversionBaseUnitName == null
            ? ''
            : '1 ${unit.symbol} = ${unit.conversionFactor} '
                  '${unit.conversionBaseUnitName}';
        return SoftEntityCard(
          // Units have no photo, so the initials tile carries the symbol —
          // which is the thing you actually scan a unit list for.
          title: unit.name,
          subtitle: unit.symbol,
          fallbackIcon: Icons.straighten_outlined,
          onTap: () => UnitsScreen.openEditor(context, unit: unit),
          details: [
            SoftEntityDetail(
              icon: Icons.category_outlined,
              label: 'Family',
              value: unit.unitGroupName ?? '',
            ),
            SoftEntityDetail(
              icon: Icons.swap_horiz_rounded,
              label: 'Conversion',
              value: conversion,
            ),
            SoftEntityDetail(
              icon: Icons.notes_outlined,
              label: 'Notes',
              value: unit.notes,
            ),
          ],
        );
      },
    );
  }
}

class _UnitsTable extends StatefulWidget {
  const _UnitsTable({required this.units});

  final List<UnitDefinition> units;

  @override
  State<_UnitsTable> createState() => _UnitsTableState();
}

class _UnitsTableState extends State<_UnitsTable> {
  final Set<String> _collapsedFamilies = {};

  @override
  Widget build(BuildContext context) {
    // Group units by family (unitGroupName)
    final Map<String, List<UnitDefinition>> grouped = {};
    for (final unit in widget.units) {
      final key = unit.unitGroupName ?? 'Ungrouped';
      grouped.putIfAbsent(key, () => []).add(unit);
    }

    return ListView.builder(
      itemCount: grouped.length,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemBuilder: (context, index) {
        final familyName = grouped.keys.elementAt(index);
        final familyUnits = grouped[familyName]!;
        final isCollapsed = _collapsedFamilies.contains(familyName);

        return Padding(
          padding: const EdgeInsets.only(bottom: 24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Interactive Group Header Band
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () {
                    setState(() {
                      if (isCollapsed) {
                        _collapsedFamilies.remove(familyName);
                      } else {
                        _collapsedFamilies.add(familyName);
                      }
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: SoftErpTheme.accentSurface.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          isCollapsed
                              ? Icons.folder_rounded
                              : Icons.folder_open_rounded,
                          size: 18,
                          color: SoftErpTheme.accentInk,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          familyName,
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: SoftErpTheme.textPrimary,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: SoftErpTheme.cardSurface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
                          ),
                          child: Text(
                            '${familyUnits.length} unit${familyUnits.length == 1 ? '' : 's'}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: SoftErpTheme.textSecondary,
                            ),
                          ),
                        ),
                        const Spacer(),
                        Icon(
                          isCollapsed
                              ? Icons.keyboard_arrow_down_rounded
                              : Icons.keyboard_arrow_up_rounded,
                          size: 20,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeInOut,
                alignment: Alignment.topCenter,
                child: isCollapsed
                    ? const SizedBox(width: double.infinity, height: 0)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 12),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              const minWidth = 1120.0;
                              final width = constraints.maxWidth < minWidth
                                  ? minWidth
                                  : constraints.maxWidth;
                              return SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                physics: constraints.maxWidth < minWidth
                                    ? const ClampingScrollPhysics()
                                    : const NeverScrollableScrollPhysics(),
                                child: SizedBox(
                                  width: width,
                                  child: Column(
                                    children: [
                                      const SoftMasterHeaderStrip(
                                        columns: [
                                          SoftTableColumn('Name', flex: 3),
                                          SoftTableColumn('Symbol', flex: 2),
                                          SoftTableColumn('Group', flex: 2),
                                          SoftTableColumn(
                                            'Conversion',
                                            flex: 1,
                                          ),
                                          SoftTableColumn('Used In', flex: 1),
                                          SoftTableColumn('Status', flex: 1),
                                          SoftTableColumn('Actions', flex: 2),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      for (
                                        int idx = 0;
                                        idx < familyUnits.length;
                                        idx++
                                      ) ...[
                                        _UnitRow(unit: familyUnits[idx]),
                                        if (idx < familyUnits.length - 1)
                                          const SizedBox(height: 10),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _UnitRow extends StatelessWidget {
  const _UnitRow({required this.unit});

  final UnitDefinition unit;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<UnitsProvider>();
    return SoftMasterRow(
      children: [
        Expanded(
          flex: 3,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SoftInlineText(unit.name, weight: FontWeight.w700),
              if (unit.notes.isNotEmpty) ...[
                const SizedBox(height: 4),
                SoftInlineText(unit.notes, color: SoftErpTheme.textSecondary),
              ],
            ],
          ),
        ),
        Expanded(flex: 2, child: SoftInlineText(unit.symbol)),
        Expanded(
          flex: 2,
          child: SoftInlineText(
            unit.unitGroupName ?? 'Individual',
            color: unit.isGrouped
                ? SoftErpTheme.textPrimary
                : SoftErpTheme.textSecondary,
            weight: unit.isGrouped ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        Expanded(
          flex: 1,
          child: SoftInlineText(
            unit.isGrouped
                ? (unit.isBaseUnit ? 'Base' : '${unit.conversionFactor}x')
                : '-',
          ),
        ),
        Expanded(flex: 1, child: SoftInlineText('${unit.usageCount}')),
        Expanded(
          flex: 1,
          child: SoftStatusPill(
            label: 'Active',
            background: SoftErpTheme.adaptFill(const Color(0xFFECFDF5)),
            textColor: SoftErpTheme.adaptInk(const Color(0xFF0F766E)),
            borderColor: SoftErpTheme.adapt(const Color(0xFFBFEAD8)),
          ),
        ),
        Expanded(
          flex: 2,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SoftActionLink(
                label: unit.isUsed ? 'View' : 'Edit',
                onTap: () => UnitsScreen.openEditor(context, unit: unit),
              ),
              SoftActionLink(
                label: 'Delete',
                onTap: provider.isSaving
                    ? null
                    : () {
                        provider.deleteUnit(unit.id);
                      },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _UnitEditorSheet extends StatefulWidget {
  const _UnitEditorSheet({
    this.unit,
    this.initialName = '',
    this.initialGroupName = '',
    this.initialConversionBaseUnitId,
    this.onSaved,
    this.onCancel,
  });

  final UnitDefinition? unit;
  final String initialName;
  final String initialGroupName;
  final int? initialConversionBaseUnitId;

  /// Set when embedded: replaces popping with the saved unit.
  final ValueChanged<UnitDefinition>? onSaved;

  /// Set when embedded: replaces closing.
  final VoidCallback? onCancel;

  @override
  State<_UnitEditorSheet> createState() => _UnitEditorSheetState();
}

class _UnitEditorSheetState extends State<_UnitEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _symbolController;
  late final TextEditingController _notesController;
  late final TextEditingController _groupController;
  late final TextEditingController _conversionController;
  String? _localError;
  int? _selectedExistingFamilyUnitId;
  late bool _convertsToAnotherUnit;
  late final TextEditingController _baseUnitNameController;
  late final TextEditingController _baseUnitSymbolController;
  bool _createNewBaseUnit = false;

  bool get _isDetailsLocked => false;
  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: widget.unit?.name ?? widget.initialName,
    );
    _symbolController = TextEditingController(text: widget.unit?.symbol ?? '');
    _notesController = TextEditingController(text: widget.unit?.notes ?? '');
    _groupController = TextEditingController(
      text: widget.unit?.unitGroupName ?? widget.initialGroupName,
    );
    _conversionController = TextEditingController(
      text: widget.unit?.conversionFactor.toString() ?? '1',
    );
    _selectedExistingFamilyUnitId =
        widget.unit?.conversionBaseUnitId ?? widget.initialConversionBaseUnitId;
    _baseUnitNameController = TextEditingController();
    _baseUnitSymbolController = TextEditingController();
    _nameController.addListener(_handleChange);
    _symbolController.addListener(_handleChange);
    _groupController.addListener(_handleChange);
    _conversionController.addListener(_handleChange);
    _baseUnitNameController.addListener(_handleChange);
    _baseUnitSymbolController.addListener(_handleChange);
    _convertsToAnotherUnit = _selectedExistingFamilyUnitId != null;
  }

  void _handleChange() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _nameController.removeListener(_handleChange);
    _symbolController.removeListener(_handleChange);
    _groupController.removeListener(_handleChange);
    _conversionController.removeListener(_handleChange);
    _baseUnitNameController.removeListener(_handleChange);
    _baseUnitSymbolController.removeListener(_handleChange);
    _nameController.dispose();
    _symbolController.dispose();
    _notesController.dispose();
    _groupController.dispose();
    _conversionController.dispose();
    _baseUnitNameController.dispose();
    _baseUnitSymbolController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<UnitsProvider>();
    final isNarrow = MediaQuery.of(context).size.width < 900;
    final isCreateMode = widget.unit == null;
    final groupName = _resolvedGroupName(provider);
    final baseUnit = _resolvedBaseUnit(provider, groupName);
    final existingFamilyBaseUnits =
        provider.activeUnits
            .where(
              (unit) =>
                  unit.conversionBaseUnitId == null &&
                  (widget.unit == null || unit.id != widget.unit!.id),
            )
            .toList(growable: false)
          ..sort(
            (a, b) => _existingFamilyLabel(
              a,
            ).toLowerCase().compareTo(_existingFamilyLabel(b).toLowerCase()),
          );
    final requiresConversion =
        _convertsToAnotherUnit && (baseUnit != null || _createNewBaseUnit);
    final title = widget.unit == null
        ? 'Create Unit'
        : _isDetailsLocked
        ? 'Update Unit Group'
        : 'Edit Unit';

    final basicsCard = isCreateMode
        ? Column(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 3,
                    child: _UnitTextField(
                      controller: _nameController,
                      label: 'Unit name',
                      readOnly: false,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    flex: 2,
                    child: _UnitTextField(
                      controller: _symbolController,
                      label: 'Symbol',
                      readOnly: false,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _WarningText(
                warning: provider
                    .checkDuplicate(
                      name: _nameController.text,
                      symbol: _symbolController.text,
                      excludeId: widget.unit?.id,
                    )
                    .warning,
              ),
            ],
          )
        : _EditorSectionCard(
            icon: Icons.edit_note_rounded,
            title: 'Unit basics',
            subtitle:
                'Give the unit a clear label and symbol your team will recognize at a glance.',
            child: Column(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: _UnitTextField(
                        controller: _nameController,
                        label: 'Unit name',
                        helper: 'Shown in pickers and configurator lists',
                        readOnly: _isDetailsLocked,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      flex: 2,
                      child: _UnitTextField(
                        controller: _symbolController,
                        label: 'Symbol',
                        helper: 'Shown beside quantities',
                        readOnly: _isDetailsLocked,
                      ),
                    ),
                  ],
                ),
                if (!_isDetailsLocked) ...[
                  const SizedBox(height: 14),
                  _UnitTextField(
                    controller: _notesController,
                    label: 'Notes',
                    helper: 'Optional context for operators',
                    readOnly: _isDetailsLocked,
                    maxLines: 3,
                    required: false,
                  ),
                  const SizedBox(height: 14),
                  _WarningText(
                    warning: provider
                        .checkDuplicate(
                          name: _nameController.text,
                          symbol: _symbolController.text,
                          excludeId: widget.unit?.id,
                        )
                        .warning,
                  ),
                ],
              ],
            ),
          );

    final usageContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _UnitGroupingSection(
          convertsToAnotherUnit: _convertsToAnotherUnit,
          onConvertsChanged: (val) {
            setState(() {
              _convertsToAnotherUnit = val;
              if (!val) {
                _conversionController.text = '1';
              }
            });
          },
          controller: _groupController,
          suggestions: provider.availableGroupNames,
          existingFamilyBaseUnits: existingFamilyBaseUnits,
          selectedExistingFamilyUnitId:
              _selectedExistingFamilyUnitId ?? baseUnit?.id,
          onExistingFamilySelected: (unit) {
            setState(() {
              _selectedExistingFamilyUnitId = unit?.id;
              if (unit != null) {
                _groupController.text =
                    (unit.unitGroupName ?? '').trim().isEmpty
                    ? unit.name
                    : unit.unitGroupName!.trim();
              }
            });
          },
          currentUnitName: _nameController.text.trim(),
          onCreateNewBaseUnit: () {
            setState(() {
              _createNewBaseUnit = true;
            });
          },
          createNewBaseUnit: _createNewBaseUnit,
        ),
        if (_convertsToAnotherUnit && _createNewBaseUnit) ...[
          const SizedBox(height: 12),
          Text(
            'Define the base unit for this family:',
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: SoftErpTheme.adapt(const Color(0xFF64748B)),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: _UnitTextField(
                  controller: _baseUnitNameController,
                  label: 'Base name (e.g. gram)',
                  readOnly: false,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _UnitTextField(
                  controller: _baseUnitSymbolController,
                  label: 'Symbol (e.g. g)',
                  readOnly: false,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _UnitGroupField(
            controller: _groupController,
            readOnly: false,
            suggestions: provider.availableGroupNames,
            label: 'Family name (Optional)',
            helper: isCreateMode
                ? ''
                : 'A simple family name like "Length" or "Weight".',
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () {
                setState(() {
                  _createNewBaseUnit = false;
                });
              },
              icon: const Icon(Icons.close_rounded, size: 18),
              label: const Text('Cancel creating base unit'),
              style: TextButton.styleFrom(
                foregroundColor: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
              ),
            ),
          ),
        ],
        if (_convertsToAnotherUnit) ...[
          const SizedBox(height: 16),
          _ConversionField(
            controller: _conversionController,
            readOnly: !requiresConversion,
            helper:
                '1 ${_symbolController.text.trim().isEmpty ? 'unit' : _symbolController.text.trim()} = this many ${_createNewBaseUnit ? (_baseUnitSymbolController.text.trim().isEmpty ? 'base' : _baseUnitSymbolController.text.trim()) : (baseUnit?.symbol ?? '')}.',
          ),
          if (!isCreateMode) ...[
            const SizedBox(height: 10),
            Text(
              'Units in the same family can be used interchangeably anywhere that family is allowed.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: SoftErpTheme.adapt(const Color(0xFF475569)),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ],
    );

    final usageCard = isCreateMode
        ? usageContent
        : _EditorSectionCard(
            icon: Icons.account_tree_outlined,
            title: 'Usage and family',
            subtitle:
                'Decide whether this unit stays independent or belongs to a group with shared compatibility.',
            child: usageContent,
          );

    final familyUnitsCard = _EditorSectionCard(
      icon: Icons.account_tree_outlined,
      title: 'Family units',
      subtitle: 'Units connected to this family. You can add more units here.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...[
            ...provider.activeUnits.where((u) {
              final uGroup = (u.unitGroupName ?? '').trim();
              final matchesGroup = uGroup.isNotEmpty && uGroup == groupName;
              final isBaseMatch = u.isBaseUnit && u.name == groupName;
              final isActualBase = baseUnit != null && u.id == baseUnit.id;
              return matchesGroup || isBaseMatch || isActualBase;
            }).toList()..sort((a, b) {
              if (a.isBaseUnit) return -1;
              if (b.isBaseUnit) return 1;
              return a.conversionFactor.compareTo(b.conversionFactor);
            }),
          ].map(
            (u) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Text(
                    u.displayLabel,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                      color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    u.isBaseUnit
                        ? 'Base unit'
                        : '${u.conversionFactor}x of base',
                    style: TextStyle(
                      fontSize: 13,
                      color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          AppButton(
            label: 'Add unit to this family',
            variant: AppButtonVariant.secondary,
            onPressed: () async {
              final newUnit = await UnitsScreen.openEditor(
                context,
                initialGroupName: groupName,
                initialConversionBaseUnitId: baseUnit?.id ?? widget.unit?.id,
              );
              if (newUnit != null && mounted) {
                setState(() {});
              }
            },
          ),
        ],
      ),
    );

    final previewCard = _EditorSectionCard(
      icon: Icons.visibility_outlined,
      title: 'Live preview',
      subtitle:
          'A quick glance at how this unit will read inside forms and records.',
      child: _PreviewCard(
        name: _nameController.text.trim(),
        symbol: _symbolController.text.trim(),
        groupName: groupName,
        conversionText: (!_convertsToAnotherUnit && groupName.isEmpty)
            ? null
            : ((!_convertsToAnotherUnit && groupName.isNotEmpty) ||
                      baseUnit == null
                  ? 'Base unit (1x)'
                  : '${_conversionController.text.trim().isEmpty ? '1' : _conversionController.text.trim()}x of ${baseUnit.symbol}'),
      ),
    );

    return Material(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(isNarrow ? 28 : 32),
      child: SafeArea(
        top: false,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: EdgeInsets.fromLTRB(
                    28,
                    24,
                    20,
                    isCreateMode ? 18 : 24,
                  ),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFE6EAF4))),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!isCreateMode) ...[
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(18),
                            gradient: LinearGradient(
                              colors: [SoftErpTheme.adapt(const Color(0xFF6C63FF)), SoftErpTheme.adapt(const Color(0xFF8B5CF6))],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x336C63FF),
                                blurRadius: 20,
                                offset: Offset(0, 10),
                              ),
                            ],
                          ),
                          child: const Icon(
                            Icons.straighten_rounded,
                            color: Colors.white,
                            size: 26,
                          ),
                        ),
                        const SizedBox(width: 16),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!isCreateMode) ...[
                              _DialogEyebrow(
                                icon: Icons.tune_rounded,
                                label: _isDetailsLocked
                                    ? 'Used unit'
                                    : 'Reusable unit',
                              ),
                              const SizedBox(height: 12),
                            ],
                            Text(
                              title,
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: SoftErpTheme.adapt(const Color(0xFF1E293B)),
                                    fontSize: isCreateMode ? 18 : null,
                                  ),
                            ),
                            if (!isCreateMode) ...[
                              const SizedBox(height: 8),
                              Text(
                                _isDetailsLocked
                                    ? 'This unit is already used in materials. Core details stay locked, but you can still reorganize its family and compatibility.'
                                    : 'Shape how this unit appears in forms, where it belongs, and how it converts inside a broader unit family.',
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(
                                      color: SoftErpTheme.adapt(const Color(0xFF667085)),
                                      height: 1.45,
                                    ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      IconButton(
                        onPressed:
                            widget.onCancel ??
                            () => Navigator.of(context).maybePop(),
                        style: IconButton.styleFrom(
                          backgroundColor: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
                          foregroundColor: SoftErpTheme.adaptInk(const Color(0xFF334155)),
                          side: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD9E2F2))),
                        ),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_localError != null) ...[
                        _UnitsMessageBanner(
                          message: _localError!,
                          isError: true,
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (provider.errorMessage != null &&
                          provider.isSaving == false) ...[
                        _UnitsMessageBanner(
                          message: provider.errorMessage!,
                          isError: true,
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (isNarrow)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            basicsCard,
                            const SizedBox(height: 18),
                            usageCard,
                            if (!isCreateMode && groupName.isNotEmpty) ...[
                              const SizedBox(height: 18),
                              familyUnitsCard,
                            ],
                            if (!isCreateMode) ...[
                              const SizedBox(height: 18),
                              previewCard,
                            ],
                          ],
                        )
                      else
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  basicsCard,
                                  if (!isCreateMode) ...[
                                    const SizedBox(height: 18),
                                    previewCard,
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 24),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  usageCard,
                                  if (!isCreateMode &&
                                      groupName.isNotEmpty) ...[
                                    const SizedBox(height: 18),
                                    familyUnitsCard,
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(28, 18, 28, 28),
                  decoration: BoxDecoration(
                    color: SoftErpTheme.adaptFill(const Color(0xFFFCFCFF)),
                    border: Border(top: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFE7EAF3)))),
                  ),
                  child: Wrap(
                    alignment: isCreateMode
                        ? WrapAlignment.end
                        : WrapAlignment.spaceBetween,
                    runAlignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      if (!isCreateMode)
                        Text(
                          _isDetailsLocked
                              ? 'Core details are locked because this unit is already in use.'
                              : 'Changes apply anywhere this unit is available.',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: SoftErpTheme.adapt(const Color(0xFF64748B)),
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          if (widget.unit != null)
                            AppButton(
                              label: 'Delete',
                              variant: AppButtonVariant.secondary,
                              isLoading: provider.isSaving,
                              onPressed: () async {
                                await provider.deleteUnit(widget.unit!.id);
                                if (!context.mounted ||
                                    provider.errorMessage != null) {
                                  return;
                                }
                                Navigator.of(context).pop(null);
                              },
                            ),
                          AppButton(
                            label: widget.unit == null
                                ? 'Create Unit'
                                : _isDetailsLocked
                                ? 'Update Group'
                                : 'Save Changes',
                            isLoading: provider.isSaving,
                            onPressed: () => _submit(context),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _submit(BuildContext context) async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    final provider = context.read<UnitsProvider>();
    final groupName = _resolvedGroupName(provider);
    final baseUnit = _resolvedBaseUnit(provider, groupName);
    final conversionFactor =
        double.tryParse(_conversionController.text.trim()) ?? 0;

    if (_convertsToAnotherUnit && _createNewBaseUnit) {
      if (_baseUnitNameController.text.trim().isEmpty ||
          _baseUnitSymbolController.text.trim().isEmpty) {
        setState(() {
          _localError = 'Base unit name and symbol are required.';
        });
        return;
      }
      if (conversionFactor <= 0) {
        setState(() {
          _localError = 'Enter a conversion factor greater than 0.';
        });
        return;
      }
      final dupBase = provider.checkDuplicate(
        name: _baseUnitNameController.text,
        symbol: _baseUnitSymbolController.text,
      );
      if (dupBase.blockingDuplicate) {
        setState(() {
          _localError =
              'A base unit with the same name and symbol already exists.';
        });
        return;
      }
    } else if (_convertsToAnotherUnit &&
        !_createNewBaseUnit &&
        baseUnit != null &&
        conversionFactor <= 0) {
      setState(() {
        _localError = 'Enter a conversion factor greater than 0.';
      });
      return;
    }

    if (!_isDetailsLocked) {
      final duplicate = provider.checkDuplicate(
        name: _nameController.text,
        symbol: _symbolController.text,
        excludeId: widget.unit?.id,
      );
      if (duplicate.blockingDuplicate) {
        setState(() {
          _localError = 'A unit with the same name and symbol already exists.';
        });
        return;
      }
    }

    setState(() {
      _localError = null;
    });

    if (widget.unit == null && _convertsToAnotherUnit && _createNewBaseUnit) {
      final baseResult = await provider.createUnit(
        CreateUnitInput(
          name: _baseUnitNameController.text.trim(),
          symbol: _baseUnitSymbolController.text.trim(),
          notes: '',
          unitGroupName: groupName,
          conversionFactor: 1,
        ),
      );
      if (baseResult == null || provider.errorMessage != null) return;
    }

    final result = widget.unit == null
        ? await provider.createUnit(
            CreateUnitInput(
              name: _nameController.text.trim(),
              symbol: _symbolController.text.trim(),
              notes: _notesController.text.trim(),
              unitGroupName: groupName,
              conversionFactor: !_convertsToAnotherUnit ? 1 : conversionFactor,
            ),
          )
        : await provider.updateUnit(
            UpdateUnitInput(
              id: widget.unit!.id,
              name: _nameController.text.trim(),
              symbol: _symbolController.text.trim(),
              notes: _notesController.text.trim(),
              unitGroupName: groupName,
              conversionFactor: !_convertsToAnotherUnit ? 1 : conversionFactor,
            ),
          );

    if (context.mounted && result != null && provider.errorMessage == null) {
      showAppToast(
        context,
        widget.unit == null ? 'Unit created' : 'Unit saved',
        kind: AppToastKind.success,
      );
      final onSaved = widget.onSaved;
      if (onSaved != null) {
        onSaved(result);
      } else {
        Navigator.of(context).pop(result);
      }
    }
  }

  UnitDefinition? _resolvedBaseUnit(UnitsProvider provider, String groupName) {
    if (!_convertsToAnotherUnit || _createNewBaseUnit) {
      return null;
    }
    final selectedBaseUnitId = _selectedExistingFamilyUnitId;
    if (selectedBaseUnitId != null) {
      final baseUnit = provider.findById(selectedBaseUnitId);
      if (baseUnit != null) {
        return baseUnit;
      }
    }
    final initialBaseUnitId = widget.initialConversionBaseUnitId;
    if (widget.unit == null && initialBaseUnitId != null) {
      final baseUnit = provider.findById(initialBaseUnitId);
      if (baseUnit != null) {
        return baseUnit;
      }
    }
    return provider.findBaseUnitForGroupName(
      groupName,
      excludeId: widget.unit?.id,
    );
  }

  String _resolvedGroupName([UnitsProvider? provider]) {
    if (!_convertsToAnotherUnit) {
      return _groupController.text.trim();
    }
    if (_convertsToAnotherUnit && _createNewBaseUnit) {
      return _groupController.text.trim();
    }

    final selectedBaseUnitId = _selectedExistingFamilyUnitId;
    if (provider != null && selectedBaseUnitId != null) {
      final baseUnit = provider.findById(selectedBaseUnitId);
      if (baseUnit != null) {
        final unitGroupName = (baseUnit.unitGroupName ?? '').trim();
        return unitGroupName.isNotEmpty ? unitGroupName : baseUnit.name;
      }
    }
    final initialBaseUnitId = widget.initialConversionBaseUnitId;
    if (provider != null && widget.unit == null && initialBaseUnitId != null) {
      final baseUnit = provider.findById(initialBaseUnitId);
      if (baseUnit != null) {
        final unitGroupName = (baseUnit.unitGroupName ?? '').trim();
        return unitGroupName.isNotEmpty ? unitGroupName : baseUnit.name;
      }
    }
    return '';
  }

  String _existingFamilyLabel(UnitDefinition unit) {
    final familyName = (unit.unitGroupName ?? '').trim();
    if (familyName.isNotEmpty) {
      return '$familyName · Base ${unit.displayLabel}';
    }
    return '${unit.name} · Standalone base ${unit.symbol}';
  }
}

class _UnitTextField extends StatelessWidget {
  const _UnitTextField({
    required this.controller,
    required this.label,
    this.helper = '',
    required this.readOnly,
    this.maxLines = 1,
    this.required = true,
  });

  final TextEditingController controller;
  final String label;
  final String helper;
  final bool readOnly;
  final int maxLines;
  final bool required;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      readOnly: readOnly,
      maxLines: maxLines,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper.isNotEmpty ? helper : null,
        filled: true,
        fillColor: readOnly ? SoftErpTheme.adaptFill(const Color(0xFFF3F4F6)) : SoftErpTheme.adaptFill(const Color(0xFFF9FAFB)),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 18,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFF6C63FF)), width: 1.4),
        ),
      ),
      validator: (value) {
        if (!required) {
          return null;
        }
        if ((value ?? '').trim().isEmpty) {
          return 'Required';
        }
        return null;
      },
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({
    required this.name,
    required this.symbol,
    required this.groupName,
    required this.conversionText,
  });

  final String name;
  final String symbol;
  final String groupName;
  final String? conversionText;

  @override
  Widget build(BuildContext context) {
    final previewName = name.isEmpty ? 'Unit name' : name;
    final previewSymbol = symbol.isEmpty ? 'sym' : symbol;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [SoftErpTheme.adapt(const Color(0xFFF8FAFF)), SoftErpTheme.adapt(const Color(0xFFF7F7FF))],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: SoftErpTheme.adaptFill(Colors.white).withValues(alpha: 0.82),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFDCE3F1))),
                ),
                child: Text(
                  'Preview',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: SoftErpTheme.adapt(const Color(0xFF5B5BD6)),
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const Spacer(),
              Icon(
                Icons.visibility_outlined,
                color: SoftErpTheme.textMuted,
                size: 18,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: SoftErpTheme.adaptFill(Colors.white).withValues(alpha: 0.82),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '12 $previewSymbol',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    color: SoftErpTheme.adapt(const Color(0xFF1E293B)),
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '$previewName ($previewSymbol)',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: SoftErpTheme.adapt(const Color(0xFF475569)),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _PreviewMetaPill(
                label: groupName.isEmpty ? 'Mode' : 'Family',
                value: groupName.isEmpty ? 'Individual' : groupName,
              ),
              if (conversionText != null)
                _PreviewMetaPill(label: 'Conversion', value: conversionText!),
            ],
          ),
        ],
      ),
    );
  }
}

class _ConversionField extends StatelessWidget {
  const _ConversionField({
    required this.controller,
    required this.readOnly,
    required this.helper,
  });

  final TextEditingController controller;
  final bool readOnly;
  final String helper;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      readOnly: readOnly,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: 'Conversion to group base',
        helperText: helper,
        filled: true,
        fillColor: readOnly ? SoftErpTheme.adaptFill(const Color(0xFFF3F4F6)) : SoftErpTheme.adaptFill(const Color(0xFFF9FAFB)),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 18,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFF6C63FF)), width: 1.4),
        ),
      ),
      validator: (value) {
        if (readOnly) {
          return null;
        }
        final parsed = double.tryParse((value ?? '').trim());
        if (parsed == null || parsed <= 0) {
          return 'Enter a number greater than 0';
        }
        return null;
      },
    );
  }
}

class _UnitGroupField extends StatelessWidget {
  const _UnitGroupField({
    required this.controller,
    required this.readOnly,
    required this.suggestions,
    this.label = 'Unit group',
    this.helper =
        'Optional. Type an existing group or a new one. Clear the field to make this unit individual.',
  });

  final TextEditingController controller;
  final bool readOnly;
  final List<String> suggestions;
  final String label;
  final String helper;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextFormField(
          controller: controller,
          readOnly: readOnly,
          decoration: InputDecoration(
            labelText: label,
            helperText: helper.isNotEmpty ? helper : null,
            filled: true,
            fillColor: SoftErpTheme.adaptFill(const Color(0xFFF9FAFB)),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 18,
              vertical: 18,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(
                color: SoftErpTheme.adapt(const Color(0xFF6C63FF)),
                width: 1.4,
              ),
            ),
          ),
        ),
        if (suggestions.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: suggestions
                .where((name) => name != controller.text.trim())
                .take(6)
                .map(
                  (name) => InkWell(
                    onTap: () => controller.text = name,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: SoftErpTheme.adaptFill(const Color(0xFFF3F4F6)),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE5E7EB))),
                      ),
                      child: Text(
                        name,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ],
    );
  }
}

class _UnitGroupingSection extends StatelessWidget {
  const _UnitGroupingSection({
    required this.convertsToAnotherUnit,
    required this.onConvertsChanged,
    required this.controller,
    required this.suggestions,
    required this.existingFamilyBaseUnits,
    required this.selectedExistingFamilyUnitId,
    required this.onExistingFamilySelected,
    required this.currentUnitName,
    required this.onCreateNewBaseUnit,
    required this.createNewBaseUnit,
  });

  final bool convertsToAnotherUnit;
  final ValueChanged<bool> onConvertsChanged;
  final TextEditingController controller;
  final List<String> suggestions;
  final List<UnitDefinition> existingFamilyBaseUnits;
  final int? selectedExistingFamilyUnitId;
  final ValueChanged<UnitDefinition?> onExistingFamilySelected;
  final String currentUnitName;
  final VoidCallback onCreateNewBaseUnit;
  final bool createNewBaseUnit;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Unit type',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: SoftErpTheme.adapt(const Color(0xFF374151)),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _ModeChip(
                label: 'Base unit',
                icon: Icons.looks_one_outlined,
                selected: !convertsToAnotherUnit,
                onTap: () => onConvertsChanged(false),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _ModeChip(
                label: 'Converts',
                icon: Icons.merge_type_rounded,
                selected: convertsToAnotherUnit,
                onTap: () => onConvertsChanged(true),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (!convertsToAnotherUnit) ...[
          _UnitGroupField(
            controller: controller,
            readOnly: false,
            suggestions: suggestions,
            label: 'Family name (Optional)',
            helper: '',
          ),
        ] else ...[
          if (!createNewBaseUnit) ...[
            SearchableSelectField<int>(
              tapTargetKey: const ValueKey<String>(
                'unit-existing-family-field',
              ),
              value:
                  existingFamilyBaseUnits.any(
                    (unit) => unit.id == selectedExistingFamilyUnitId,
                  )
                  ? selectedExistingFamilyUnitId
                  : null,
              decoration: _unitFamilySelectDecoration(
                label: 'Target Base Unit',
                helper: '',
              ),
              dialogTitle: 'Target Base Unit',
              searchHintText: 'Search unit family',
              emptyText: 'No unit families found',
              options: existingFamilyBaseUnits
                  .map(
                    (unit) => SearchableSelectOption<int>(
                      value: unit.id,
                      label: _existingFamilyOptionLabel(unit),
                      searchText:
                          '${unit.name} ${unit.symbol} ${unit.unitGroupName ?? ''}',
                    ),
                  )
                  .toList(growable: false),
              onChanged: (value) {
                final selected = existingFamilyBaseUnits
                    .where((unit) => unit.id == value)
                    .firstOrNull;
                onExistingFamilySelected(selected);
              },
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: onCreateNewBaseUnit,
                icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                label: const Text('Create a new base unit'),
                style: TextButton.styleFrom(
                  foregroundColor: SoftErpTheme.adaptInk(const Color(0xFF6C63FF)),
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }

  InputDecoration _unitFamilySelectDecoration({
    required String label,
    required String helper,
  }) {
    return InputDecoration(
      labelText: label,
      helperText: helper.isNotEmpty ? helper : null,
      filled: true,
      fillColor: SoftErpTheme.adaptFill(const Color(0xFFF9FAFB)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFF6C63FF)), width: 1.4),
      ),
    );
  }

  String _existingFamilyOptionLabel(UnitDefinition unit) {
    final familyName = (unit.unitGroupName ?? '').trim();
    if (familyName.isNotEmpty) {
      return '$familyName · Base ${unit.displayLabel}';
    }
    return '${unit.name} · Standalone base ${unit.symbol}';
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? SoftErpTheme.adaptFill(const Color(0xFFEEF2FF)) : SoftErpTheme.adapt(const Color(0xFFF8FAFC)),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? SoftErpTheme.adapt(const Color(0xFF6C63FF)) : SoftErpTheme.adapt(const Color(0xFFD7DBE7)),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 18,
              color: selected
                  ? SoftErpTheme.adaptInk(const Color(0xFF5145E5))
                  : SoftErpTheme.adaptInk(const Color(0xFF64748B)),
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: selected
                    ? SoftErpTheme.adapt(const Color(0xFF4338CA))
                    : SoftErpTheme.adapt(const Color(0xFF0F172A)),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EditorSectionCard extends StatelessWidget {
  const _EditorSectionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFBFCFF)),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE5EAF5))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: SoftErpTheme.adaptFill(const Color(0xFFEEF2FF)),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: SoftErpTheme.adaptInk(const Color(0xFF5145E5)), size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: SoftErpTheme.adapt(const Color(0xFF1E293B)),
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: SoftErpTheme.adapt(const Color(0xFF667085)),
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          child,
        ],
      ),
    );
  }
}

class _DialogEyebrow extends StatelessWidget {
  const _DialogEyebrow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(Colors.white).withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFD9E2F2))),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: SoftErpTheme.adaptInk(const Color(0xFF5145E5))),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: SoftErpTheme.adapt(const Color(0xFF4F46E5)),
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewMetaPill extends StatelessWidget {
  const _PreviewMetaPill({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(Colors.white).withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFDCE3F1))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: SoftErpTheme.adapt(const Color(0xFF64748B)),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: SoftErpTheme.adapt(const Color(0xFF1E293B)),
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _WarningText extends StatelessWidget {
  const _WarningText({required this.warning});

  final UnitDuplicateWarning warning;

  @override
  Widget build(BuildContext context) {
    final message = switch (warning) {
      UnitDuplicateWarning.none => null,
      UnitDuplicateWarning.nameOnly =>
        'A unit with the same name already exists. You can still save if the symbol is intentionally different.',
      UnitDuplicateWarning.symbolOnly =>
        'A unit with the same symbol already exists. You can still save if this reuse is intentional.',
      UnitDuplicateWarning.nameAndSymbol =>
        'A unit with this exact name and symbol already exists.',
    };
    if (message == null) {
      return const SizedBox.shrink();
    }
    return Text(
      message,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: warning == UnitDuplicateWarning.nameAndSymbol
            ? SoftErpTheme.adapt(const Color(0xFFB91C1C))
            : SoftErpTheme.adapt(const Color(0xFF92400E)),
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _UnitsMessageBanner extends StatelessWidget {
  const _UnitsMessageBanner({required this.message, required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: isError ? SoftErpTheme.adaptFill(const Color(0xFFFEF2F2)) : SoftErpTheme.adapt(const Color(0xFFECFDF5)),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isError ? SoftErpTheme.adapt(const Color(0xFFFECACA)) : SoftErpTheme.adapt(const Color(0xFFA7F3D0)),
        ),
      ),
      child: Text(
        message,
        style: TextStyle(
          color: isError ? SoftErpTheme.adaptInk(const Color(0xFFB91C1C)) : SoftErpTheme.adaptInk(const Color(0xFF047857)),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
