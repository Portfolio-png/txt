import 'dart:async';
import 'package:flutter/material.dart';
import 'package:core_erp/core/widgets/app_button.dart';
import 'package:core_erp/core/widgets/app_toast.dart';
import 'package:core_erp/core/widgets/erp_form_dialog.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/widgets/searchable_select.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/domain/item_inputs.dart';
import 'package:core_erp/features/items/domain/part_name.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/process_routes/domain/part_route.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/units/domain/unit_definition.dart';
import 'package:core_erp/features/units/domain/unit_inputs.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:provider/provider.dart';

import '../../production_pipelines/data/repositories/pipeline_run_repository.dart';
import '../../production_pipelines/domain/material_flow.dart';
import '../../production_pipelines/domain/pipeline_item_endpoint.dart';
import '../../production_pipelines/domain/pipeline_template.dart';
import '../../production_pipelines/domain/process_node.dart';
import '../domain/default_floor_context.dart';
import '../providers/pipeline_editor_provider.dart';
import '../providers/production_provider.dart';
import 'package:core_erp/features/orders/domain/order_entry.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';

import 'live_production_monitor_screen.dart';
import 'pipeline_builder_screen.dart';
import '../widgets/order_picker_dialog.dart';

enum PipelinesScreenMode { manage, production }

class PipelinesScreen extends StatefulWidget {
  const PipelinesScreen({
    super.key,
    this.factoryId = defaultProductionFactoryId,
    this.shopFloorId = defaultProductionShopFloorId,
    this.mode = PipelinesScreenMode.manage,
  });

  final String factoryId;
  final String shopFloorId;
  final PipelinesScreenMode mode;

  static Future<PipelineTemplate?> openCreateDialog(
    BuildContext context, {
    String factoryId = defaultProductionFactoryId,
    String shopFloorId = defaultProductionShopFloorId,
  }) async {
    final futures = <Future<void>>[];
    try {
      futures.add(context.read<ItemsProvider>().initialize());
    } catch (_) {}
    try {
      futures.add(context.read<UnitsProvider>().initialize());
    } catch (_) {}
    try {
      futures.add(context.read<GroupsProvider>().initialize());
    } catch (_) {}
    await Future.wait(futures);

    // `initialize()` returns immediately once it has run before, so a provider
    // that ended up empty stays empty. If there is nothing to pick, insist on
    // a real fetch rather than opening a picker that can only say "No item
    // masters found".
    try {
      final itemsProvider = context.read<ItemsProvider>();
      if (itemsProvider.items.isEmpty) {
        await itemsProvider.refresh();
      }
    } catch (_) {}

    if (!context.mounted) {
      return null;
    }
    final nameCtrl = TextEditingController(text: 'New Pipeline');
    final descCtrl = TextEditingController();
    final items = _activeItemsFromContext(context);
    final units = _activeUnitsFromContext(context);
    final rawMaterialItems = items.where((item) {
      try {
        final groups = context.read<GroupsProvider>();
        final group = groups.findById(item.groupId);
        return group?.name.toLowerCase().contains('raw material') ?? false;
      } catch (_) {
        return false;
      }
    }).toList();
    int? inputItemId = rawMaterialItems.isNotEmpty ? rawMaterialItems.first.id : null;
    int? outputItemId = items.isNotEmpty ? items.last.id : null;

    final formKey = GlobalKey<FormState>();
    // Seeds only. The live lists are watched inside the builder below, so a
    // snapshot taken before the masters finished loading cannot leave this
    // dialog permanently empty — which is what "No item masters found" on a
    // populated database was.
    final seedItems = items;
    final seedUnits = units;

    final result = await showErpFormDialog<PipelineTemplate>(
      context,
      maxWidth: 520,
      maxHeight: 620,
      child: StatefulBuilder(
          builder: (context, setDialogState) {
            final watchedItems = _watchActiveItemsFromContext(context);
            final watchedUnits = _watchActiveUnitsFromContext(context);
            final currentItems = watchedItems.isNotEmpty
                ? watchedItems
                : seedItems;
            final currentUnits = watchedUnits.isNotEmpty
                ? watchedUnits
                : seedUnits;

            void submit() {
              if (formKey.currentState?.validate() == true) {
                final name = nameCtrl.text.trim();
                final desc = descCtrl.text.trim();
                final inputItem = _itemById(currentItems, inputItemId);
                final outputItem = _itemById(currentItems, outputItemId);
                if (inputItem == null || outputItem == null) {
                  return;
                }
                final inputEndpoint = _endpointForItem(inputItem, currentUnits);
                final outputEndpoint = _endpointForItem(
                  outputItem,
                  currentUnits,
                );
                final input = inputEndpoint.itemName;
                final output = outputEndpoint.itemName;
                final now = DateTime.now().microsecondsSinceEpoch;
                final id = 'tpl-$now';

                // Input and Output are pipeline endpoints, not stages. The
                // single predefined stage between them takes its input from
                // the pipeline input and its output from the pipeline output.
                final inputNode = ProcessNode(
                  id: 'node-input-$now',
                  name: 'Input',
                  processType: 'Input',
                  stageIndex: 0,
                  laneIndex: 0,
                  inputs: [input],
                  outputs: [input],
                  machine: 'Input',
                  dieId: '',
                  durationHours: 0.25,
                  status: 'Ready',
                  isIntermediate: false,
                  inputItem: inputEndpoint,
                  outputItem: inputEndpoint,
                );

                final intermediateNode = ProcessNode(
                  id: 'node-action-${now + 1}',
                  name: 'Stage 1',
                  processType: 'Action',
                  stageIndex: 1,
                  laneIndex: 0,
                  inputs: [input],
                  outputs: [output],
                  machine: '',
                  dieId: '',
                  durationHours: 1.0,
                  status: 'Queued',
                  isIntermediate: true,
                  inputItem: inputEndpoint,
                  outputItem: outputEndpoint,
                );

                final outputNode = ProcessNode(
                  id: 'node-output-${now + 2}',
                  name: 'Output',
                  processType: 'Output',
                  stageIndex: 2,
                  laneIndex: 0,
                  inputs: [output],
                  outputs: [output],
                  machine: 'Output',
                  dieId: '',
                  durationHours: 0.25,
                  status: 'Queued',
                  isIntermediate: false,
                  inputItem: outputEndpoint,
                  outputItem: outputEndpoint,
                );

                final flow1 = MaterialFlow(
                  id: 'flow-$now-1',
                  fromNodeId: inputNode.id,
                  toNodeId: intermediateNode.id,
                  materialName: input,
                );

                final flow2 = MaterialFlow(
                  id: 'flow-$now-2',
                  fromNodeId: intermediateNode.id,
                  toNodeId: outputNode.id,
                  materialName: output,
                );

                Navigator.pop(
                  context,
                  PipelineTemplate(
                    id: id,
                    factoryId: factoryId,
                    shopFloorId: shopFloorId,
                    name: name,
                    description: desc,
                    stageLabels: const ['Input', 'Stage 1', 'Output'],
                    laneLabels: const ['Main'],
                    nodes: [inputNode, intermediateNode, outputNode],
                    flows: [flow1, flow2],
                    inputMaterial: input,
                    outputMaterial: output,
                  ),
                );
              }
            }

            return ErpFormScaffold(
              title: 'Create New Pipeline',
              subtitle:
                  'Define the input and output materials for this production route.',
              body: Form(
                      key: formKey,
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextFormField(
                            controller: nameCtrl,
                            autofocus: true,
                            textInputAction: TextInputAction.next,
                            decoration: _softInputDecoration(
                              label: 'Pipeline Name',
                            ),
                            validator: (value) =>
                                value == null || value.trim().isEmpty
                                ? 'Name is required'
                                : null,
                            onFieldSubmitted: (_) => submit(),
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            controller: descCtrl,
                            textInputAction: TextInputAction.next,
                            decoration: _softInputDecoration(
                              label: 'Description (Optional)',
                            ),
                            minLines: 2,
                            maxLines: 3,
                          ),
                          const SizedBox(height: 12),
                          _PipelineItemSelectField(
                            tapTargetKey: const ValueKey(
                              'create-pipeline-input-item-field',
                            ),
                            label: 'Input Material',
                            dialogTitle: 'Input Material',
                            selectedItemId: inputItemId,
                            // Raw-material items first, but never *only* them.
                            // This used to filter to groups named "raw
                            // material" and silently showed nothing when none
                            // existed — including the item just created from
                            // this very field, which is never filed under one.
                            items: _rawMaterialsFirst(context, currentItems),
                            units: currentUnits,
                            onChanged: (item) {
                              setDialogState(() {
                                inputItemId = item.id;
                                if (outputItemId == null ||
                                    outputItemId == items.firstOrNull?.id ||
                                    outputItemId == inputItemId) {
                                  final idx = currentItems.indexWhere(
                                    (i) => i.id == item.id,
                                  );
                                  if (idx != -1 &&
                                      idx + 1 < currentItems.length) {
                                    outputItemId = currentItems[idx + 1].id;
                                  } else {
                                    outputItemId = item.id;
                                  }
                                }
                              });
                            },
                            onCreated: (item) {
                              // The lists refresh themselves; only the choice
                              // needs recording.
                              setDialogState(() => inputItemId = item.id);
                            },
                            validator: (value) => value == null
                                ? 'Input material is required'
                                : null,
                          ),
                          const SizedBox(height: 12),
                          _PipelineItemSelectField(
                            tapTargetKey: const ValueKey(
                              'create-pipeline-output-item-field',
                            ),
                            label: 'Output Material',
                            dialogTitle: 'Output Material',
                            selectedItemId: outputItemId,
                            items: currentItems,
                            units: currentUnits,
                            onChanged: (item) {
                              setDialogState(() {
                                outputItemId = item.id;
                              });
                            },
                            onCreated: (item) {
                              setDialogState(() {
                                outputItemId = item.id;
                              });
                            },
                            validator: (value) => value == null
                                ? 'Output material is required'
                                : null,
                          ),
                        ],
                      ),
                    ),
              footer: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  AppButton(
                    label: 'Cancel',
                    variant: AppButtonVariant.secondary,
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: 12),
                  AppButton(label: 'Create', onPressed: submit),
                ],
              ),
            );
          },
      ),
    );

    // Delay controller disposal to allow the dialog pop animation to finish completely
    Future.delayed(const Duration(milliseconds: 500), () {
      nameCtrl.dispose();
      descCtrl.dispose();
    });

    return result;
  }

  @override
  State<PipelinesScreen> createState() => _PipelinesScreenState();
}

class _PipelinesScreenState extends State<PipelinesScreen> {
  bool _isLoading = true;
  List<PipelineTemplate> _templates = [];

  /// Routes saved for parts on the item sheet: each is that part's pipeline
  /// (owner, 2026-12-01: "routes saved for items in wizard is pipeline, so
  /// show them in pipelines, by item names").
  List<PartRoute> _itemRoutes = [];
  PipelineTemplate? _editingTemplate;
  PipelineTemplateStatus _filterStatus = PipelineTemplateStatus.active;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _initializeItemMasterData();
      }
    });
    _loadTemplates();
  }

  @override
  void didUpdateWidget(covariant PipelinesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shopFloorId != widget.shopFloorId) {
      _editingTemplate = null;
      _loadTemplates();
    }
  }

  Future<void> _initializeItemMasterData() async {
    final futures = <Future<void>>[];
    try {
      futures.add(context.read<ItemsProvider>().initialize());
    } catch (_) {}
    try {
      futures.add(context.read<UnitsProvider>().initialize());
    } catch (_) {}
    await Future.wait(futures);
  }

  Future<void> _loadTemplates() async {
    setState(() => _isLoading = true);
    try {
      final repo = context.read<PipelineRunRepository>();
      final allTemplates = await repo.getTemplates();
      final floorTemplates = allTemplates
          .where(_belongsToActiveFloor)
          .toList(growable: false);
      if (!mounted) return;
      setState(() => _templates = floorTemplates);
      // The item routes come in after: the floor's own pipelines are not held
      // behind the spinner while every part's route is read.
      unawaited(_loadItemRoutes());
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadItemRoutes() async {
    ProcessRouteService? service;
    try {
      service = context.read<ProcessRouteService>();
    } catch (_) {
      return; // Nothing serves routes here (a test, a demo shell).
    }
    try {
      final routes = await service.standingRoutes();
      if (mounted) setState(() => _itemRoutes = routes);
    } catch (_) {
      // The floor pipelines still show; the item routes come next load.
    }
  }

  /// An item route's name by the item's own name, as the Items list says it
  /// ("1 No. MS patti"); the server's pipeline name if the item is not
  /// loaded here.
  String _itemRouteName(PartRoute route, Map<int, ItemDefinition> byId) {
    final item = byId[route.partId];
    if (item != null) {
      final name = partListName(item);
      if (name.isNotEmpty) return name;
    }
    return route.name.trim().isEmpty ? 'Item #${route.partId}' : route.title;
  }

  Future<void> _createNew() async {
    final result = await PipelinesScreen.openCreateDialog(
      context,
      factoryId: widget.factoryId,
      shopFloorId: widget.shopFloorId,
    );
    if (result != null && mounted) {
      setState(() {
        _editingTemplate = result;
      });
    }
  }

  Future<void> _duplicateTemplate(PipelineTemplate template) async {
    setState(() => _isLoading = true);
    try {
      final repo = context.read<PipelineRunRepository>();
      final now = DateTime.now().microsecondsSinceEpoch;

      final duplicate = template.copyWith(
        id: 'tpl-$now',
        name: '${template.name} (Copy)',
        status: PipelineTemplateStatus.draft,
      );

      await repo.createTemplate(duplicate);
      await _loadTemplates();
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _edit(PipelineTemplate template) {
    setState(() => _editingTemplate = template);
  }

  Future<void> _deleteTemplate(PipelineTemplate template) async {
    final confirmed = await showErpFormDialog<bool>(
      context,
      maxWidth: 460,
      maxHeight: 300,
      child: _DeleteTemplateConfirm(template: template),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final repo = context.read<PipelineRunRepository>();
      await repo.deleteTemplate(template.id);
      await _loadTemplates();
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _run(PipelineTemplate template) async {
    final order = await showDialog<OrderEntry?>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<OrdersProvider>(),
        child: const OrderPickerDialog(),
      ),
    );

    if (!mounted) return;

    context.read<ProductionProvider>().loadTemplate(
      template,
      orderId: order?.id,
      orderNo: order?.orderNo,
      clientName: order?.clientName,
    );

    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const LiveProductionMonitorScreen()),
    );
  }

  Future<void> _closeEditorAndReload() async {
    setState(() => _editingTemplate = null);
    await _loadTemplates();
  }

  @override
  Widget build(BuildContext context) {
    final isManageMode = widget.mode == PipelinesScreenMode.manage;
    final editingTemplate = _editingTemplate;
    if (isManageMode && editingTemplate != null) {
      return ChangeNotifierProvider(
        create: (_) => PipelineEditorProvider(template: editingTemplate),
        child: PipelineBuilderScreen(
          factoryId: widget.factoryId,
          shopFloorId: widget.shopFloorId,
          onBack: _closeEditorAndReload,
        ),
      );
    }

    final visibleTemplates = isManageMode
        ? _templates.where((t) => t.status == _filterStatus).toList()
        : _templates
              .where((t) => t.status != PipelineTemplateStatus.archived)
              .toList();
    // One lookup for every route's item, not a scan of the items per route.
    Map<int, ItemDefinition> itemsById = const {};
    if (_itemRoutes.isNotEmpty) {
      try {
        itemsById = {
          for (final item in context.read<ItemsProvider>().items) item.id: item,
        };
      } catch (_) {}
    }
    // Item routes under Active and Drafts as their own status says; retired
    // ones are not sent. Named by the item, sorted by that name.
    final routeStatus = switch (_filterStatus) {
      PipelineTemplateStatus.active => RouteStatus.active,
      PipelineTemplateStatus.draft => RouteStatus.draft,
      _ => null,
    };
    final visibleRoutes = [
      for (final route in _itemRoutes)
        if (isManageMode && route.status == routeStatus)
          (route: route, name: _itemRouteName(route, itemsById)),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    return _PipelineLibraryShell(
      title: isManageMode ? 'Floor Pipelines' : 'Production',
      subtitle: isManageMode
          ? 'Build and run production routes on the unified floor map.'
          : 'Select a saved pipeline to start production.',
      actionLabel: isManageMode ? 'New Pipeline' : null,
      onAction: isManageMode ? _createNew : null,
      child: Column(
        children: [
          if (isManageMode)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: SegmentedButton<PipelineTemplateStatus>(
                segments: const [
                  ButtonSegment(
                    value: PipelineTemplateStatus.active,
                    label: Text('Active'),
                  ),
                  ButtonSegment(
                    value: PipelineTemplateStatus.draft,
                    label: Text('Drafts'),
                  ),
                  ButtonSegment(
                    value: PipelineTemplateStatus.archived,
                    label: Text('Archived'),
                  ),
                ],
                selected: {_filterStatus},
                onSelectionChanged: (Set<PipelineTemplateStatus> newSelection) {
                  setState(() => _filterStatus = newSelection.first);
                },
              ),
            ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: _isLoading
                  ? const _PipelineLoading(label: 'Loading pipelines')
                  : visibleTemplates.isEmpty && visibleRoutes.isEmpty
                  ? _PipelineEmptyState(
                      title: isManageMode
                          ? 'No pipelines found'
                          : 'No saved pipelines',
                      message: isManageMode
                          ? 'No pipelines match the current status filter.'
                          : 'Create and edit pipeline routes from Masters > Pipelines. They will appear here when saved.',
                      actionLabel: isManageMode ? 'Create Pipeline' : null,
                      onAction: isManageMode ? _createNew : null,
                    )
                  : _PipelineTemplateList(
                      itemRoutes: visibleRoutes,
                      templates: visibleTemplates,
                      showManagementActions: isManageMode,
                      onEdit: isManageMode ? _edit : null,
                      onRun: _run,
                      onDuplicate: isManageMode ? _duplicateTemplate : null,
                      onDelete: isManageMode ? _deleteTemplate : null,
                    ),
            ),
          ),
        ],
      ),
    );
  }

  bool _belongsToActiveFloor(PipelineTemplate template) {
    if (widget.shopFloorId == defaultProductionShopFloorId) {
      return true;
    }
    if (template.shopFloorId == widget.shopFloorId) {
      return true;
    }
    return belongsToDefaultFloor(template.shopFloorId);
  }
}

class _PipelineItemSelectField extends StatelessWidget {
  const _PipelineItemSelectField({
    required this.tapTargetKey,
    required this.label,
    required this.dialogTitle,
    required this.selectedItemId,
    required this.items,
    required this.units,
    required this.onChanged,
    required this.onCreated,
    required this.validator,
  });

  final Key tapTargetKey;
  final String label;
  final String dialogTitle;
  final int? selectedItemId;
  final List<ItemDefinition> items;
  final List<UnitDefinition> units;
  final ValueChanged<ItemDefinition> onChanged;
  final ValueChanged<ItemDefinition> onCreated;
  final FormFieldValidator<int> validator;

  @override
  Widget build(BuildContext context) {
    final hasSelection = items.any((item) => item.id == selectedItemId);
    final options = items
        .map(
          (item) => SearchableSelectOption<int>(
            value: item.id,
            label: _materialOptionLabel(item, units),
            searchText: _materialOptionSearchText(item, units),
          ),
        )
        .toList(growable: false);

    return SearchableSelectField<int>(
      tapTargetKey: tapTargetKey,
      value: hasSelection ? selectedItemId : null,
      decoration: _softInputDecoration(
        label: label,
        helper: 'Search item masters or create a new item.',
      ),
      dialogTitle: dialogTitle,
      searchHintText: 'Search item master',
      emptyText: 'No item masters found',
      options: options,
      canCreateOption: (query, allOptions) {
        final normalized = query.trim().toLowerCase();
        return normalized.isNotEmpty &&
            items.every(
              (item) => _itemName(item).trim().toLowerCase() != normalized,
            );
      },
      onCreateOption: (query) async {
        final created = await showErpFormDialog<ItemDefinition>(
          context,
          maxWidth: 460,
          maxHeight: 420,
          child: _QuickItemCreateDialog(initialName: query, units: units),
        );
        if (!context.mounted || created == null) {
          return null;
        }
        try {
          await context.read<ItemsProvider>().refresh();
        } catch (_) {}
        if (!context.mounted) {
          return null;
        }
        onCreated(created);
        final refreshedUnits = _activeUnitsFromContext(context);
        return SearchableSelectOption<int>(
          value: created.id,
          label: _materialOptionLabel(created, refreshedUnits),
          searchText: _materialOptionSearchText(created, refreshedUnits),
        );
      },
      createOptionLabelBuilder: (query) => 'Create item "$query"',
      onChanged: (value) {
        final item = _itemById(items, value);
        if (item != null) {
          onChanged(item);
        }
      },
      validator: validator,
    );
  }
}

InputDecoration _softInputDecoration({required String label, String? helper}) {
  return InputDecoration(
    labelText: label,
    helperText: helper,
    filled: true,
    fillColor: SoftErpTheme.cardSurfaceAlt,
    labelStyle: TextStyle(
      color: SoftErpTheme.textSecondary,
      fontWeight: FontWeight.w700,
    ),
    helperStyle: TextStyle(
      color: SoftErpTheme.textSecondary,
      fontWeight: FontWeight.w600,
    ),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: SoftErpTheme.border),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: SoftErpTheme.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: SoftErpTheme.accent, width: 1.4),
    ),
  );
}

/// Live variants of the readers below. A dialog that stays open while the
/// masters load must watch them, or it shows whatever was there when it opened
/// — forever.
List<ItemDefinition> _watchActiveItemsFromContext(BuildContext context) {
  try {
    return context
        .watch<ItemsProvider>()
        .items
        .where((item) => !item.isArchived)
        .toList(growable: false);
  } catch (_) {
    return const [];
  }
}

List<UnitDefinition> _watchActiveUnitsFromContext(BuildContext context) {
  try {
    return context.watch<UnitsProvider>().activeUnits;
  } catch (_) {
    return const [];
  }
}

List<ItemDefinition> _activeItemsFromContext(BuildContext context) {
  try {
    return context
        .read<ItemsProvider>()
        .items
        .where((item) => !item.isArchived)
        .toList(growable: false);
  } catch (_) {
    return const [];
  }
}

/// Items an input material could be, ordered so raw materials lead.
///
/// An ordering rather than a filter: a filter here could hide every item on a
/// populated database, which is exactly what it did.
List<ItemDefinition> _rawMaterialsFirst(
  BuildContext context,
  List<ItemDefinition> items,
) {
  bool isRaw(ItemDefinition item) {
    try {
      final group = context.read<GroupsProvider>().findById(item.groupId);
      return group?.name.toLowerCase().contains('raw material') ?? false;
    } catch (_) {
      return false;
    }
  }

  final raw = <ItemDefinition>[];
  final rest = <ItemDefinition>[];
  for (final item in items) {
    (isRaw(item) ? raw : rest).add(item);
  }
  return <ItemDefinition>[...raw, ...rest];
}

List<UnitDefinition> _activeUnitsFromContext(BuildContext context) {
  try {
    return context.read<UnitsProvider>().activeUnits;
  } catch (_) {
    return const [];
  }
}

ItemDefinition? _itemById(List<ItemDefinition> items, int? id) {
  if (id == null) {
    return null;
  }
  for (final item in items) {
    if (item.id == id) {
      return item;
    }
  }
  return null;
}

String _itemName(ItemDefinition item) {
  final displayName = item.displayName.trim();
  return displayName.isNotEmpty ? displayName : item.name;
}

String _materialOptionLabel(ItemDefinition item, List<UnitDefinition> units) {
  return '${_itemName(item)} (${_unitLabel(item.unitId, units)})';
}

String _materialOptionSearchText(
  ItemDefinition item,
  List<UnitDefinition> units,
) {
  return [
    item.name,
    item.displayName,
    item.alias,
    _unitLabel(item.unitId, units),
  ].where((part) => part.trim().isNotEmpty).join(' ');
}

String _unitLabel(int unitId, List<UnitDefinition> units) {
  for (final unit in units) {
    if (unit.id == unitId) {
      final symbol = unit.symbol.trim();
      if (symbol.isNotEmpty) {
        return symbol;
      }
      return unit.name;
    }
  }
  return 'Unit #$unitId';
}

PipelineItemEndpoint _endpointForItem(
  ItemDefinition item,
  List<UnitDefinition> units,
) {
  UnitDefinition? unit;
  for (final candidate in units) {
    if (candidate.id == item.unitId) {
      unit = candidate;
      break;
    }
  }
  return PipelineItemEndpoint(
    itemId: item.id,
    itemName: _itemName(item),
    unitId: item.unitId,
    unitName: unit?.name ?? '',
    unitSymbol: unit?.symbol ?? '',
  );
}

class _PipelineTemplateList extends StatelessWidget {
  const _PipelineTemplateList({
    this.itemRoutes = const [],
    required this.templates,
    required this.showManagementActions,
    required this.onEdit,
    required this.onRun,
    required this.onDuplicate,
    required this.onDelete,
  });

  final List<({PartRoute route, String name})> itemRoutes;
  final List<PipelineTemplate> templates;
  final bool showManagementActions;
  final ValueChanged<PipelineTemplate>? onEdit;
  final ValueChanged<PipelineTemplate> onRun;
  final ValueChanged<PipelineTemplate>? onDuplicate;
  final ValueChanged<PipelineTemplate>? onDelete;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const _PipelineListHeader(),
        const SizedBox(height: 12),
        Expanded(
          child: ListView.separated(
            padding: EdgeInsets.zero,
            itemCount: itemRoutes.length + templates.length,
            separatorBuilder: (context, index) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              // The items' own pipelines first, then the floor's.
              if (index < itemRoutes.length) {
                final entry = itemRoutes[index];
                return _ItemRouteCard(route: entry.route, name: entry.name);
              }
              final template = templates[index - itemRoutes.length];
              return _PipelineTemplateCard(
                template: template,
                showManagementActions: showManagementActions,
                onEdit: onEdit == null ? null : () => onEdit!(template),
                onRun: () => onRun(template),
                onDuplicate: onDuplicate == null
                    ? null
                    : () => onDuplicate!(template),
                onDelete: onDelete == null ? null : () => onDelete!(template),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _PipelineListHeader extends StatelessWidget {
  const _PipelineListHeader();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFE9EEF9)).withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(22),
      ),
      child: const Row(
        children: [
          _PipelineHeaderCell(label: 'Pipeline', flex: 4),
          _PipelineHeaderCell(label: 'Material Flow', flex: 3),
          _PipelineHeaderCell(label: 'Stages', flex: 1),
          _PipelineHeaderCell(label: 'Nodes', flex: 1),
          _PipelineHeaderCell(label: 'Flows', flex: 1),
          _PipelineHeaderCell(label: 'Status', flex: 1),
          _PipelineHeaderCell(label: 'Actions', flex: 2),
        ],
      ),
    );
  }
}

class _PipelineHeaderCell extends StatelessWidget {
  const _PipelineHeaderCell({required this.label, required this.flex});

  final String label;
  final int flex;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: flex,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
          fontSize: 12,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }
}

class _PipelineTemplateCard extends StatelessWidget {
  const _PipelineTemplateCard({
    required this.template,
    required this.showManagementActions,
    required this.onEdit,
    required this.onRun,
    required this.onDuplicate,
    required this.onDelete,
  });

  final PipelineTemplate template;
  final bool showManagementActions;
  final VoidCallback? onEdit;
  final VoidCallback onRun;
  final VoidCallback? onDuplicate;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final nodeCount = template.nodes.length;
    final flowCount = template.flows.length;
    // Input and Output endpoints are not stages; only the process nodes
    // between them count.
    final stageCount = template.nodes
        .where((n) => n.processType != 'Input' && n.processType != 'Output')
        .length;
    final hasRunnableRoute = nodeCount > 0;
    final routeText = [
      template.inputMaterial.trim().isEmpty
          ? 'Input material'
          : template.inputMaterial,
      template.outputMaterial.trim().isEmpty
          ? 'Output material'
          : template.outputMaterial,
    ].join(' -> ');

    final sortedNodes = template.nodes.toList()
      ..sort((a, b) => a.stageIndex.compareTo(b.stageIndex));
    final miniFlow = sortedNodes.map((n) => n.processType).join(' ➔ ');
    final canRun =
        hasRunnableRoute &&
        (!showManagementActions ||
            template.status == PipelineTemplateStatus.active);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: showManagementActions ? onEdit : (canRun ? onRun : null),
        borderRadius: BorderRadius.circular(24),
        child: Container(
          constraints: const BoxConstraints(minHeight: 86),
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
          decoration: BoxDecoration(
            color: SoftErpTheme.adaptFill(Colors.white).withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE5EAF4))),
            boxShadow: const [
              BoxShadow(
                color: Color(0x0C000000),
                blurRadius: 18,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                flex: 4,
                child: Row(
                  children: [
                    SizedBox(
                      width: 112,
                      height: 54,
                      child: CustomPaint(
                        painter: _PipelineCardPainter(
                          nodeCount: nodeCount,
                          flowCount: flowCount,
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            template.name.trim().isEmpty
                                ? 'Unnamed pipeline'
                                : template.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            template.description.trim().isEmpty
                                ? 'Production route for the unified floor map'
                                : template.description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              _PipelineCardCell(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      routeText,
                      style: TextStyle(
                        color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (miniFlow.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        miniFlow,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: SoftErpTheme.textMuted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              _PipelineMetricCell(value: '$stageCount'),
              _PipelineMetricCell(value: '$nodeCount'),
              _PipelineMetricCell(value: '$flowCount'),
              _PipelineCardCell(
                flex: 1,
                child: _PipelineStatusBadge(
                  label: template.status.name.toUpperCase(),
                  active: template.status == PipelineTemplateStatus.active,
                ),
              ),
              Expanded(
                flex: 2,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (showManagementActions) ...[
                      if (onDelete != null)
                        IconButton(
                          icon: Icon(
                            Icons.delete_outline,
                            size: 20,
                            color: SoftErpTheme.dangerText,
                          ),
                          onPressed: onDelete,
                          tooltip: 'Delete Pipeline',
                        ),
                      IconButton(
                        icon: Icon(
                          Icons.copy,
                          size: 20,
                          color: SoftErpTheme.textSecondary,
                        ),
                        onPressed: onDuplicate,
                        tooltip: 'Duplicate Pipeline',
                      ),
                      IconButton(
                        icon: Icon(
                          Icons.edit_rounded,
                          size: 20,
                          color: SoftErpTheme.textSecondary,
                        ),
                        onPressed: onEdit,
                        tooltip: 'Edit pipeline',
                      ),
                      const SizedBox(width: 4),
                    ],
                    AppButton(
                      label: 'Run',
                      icon: Icons.play_arrow_rounded,
                      onPressed: canRun ? onRun : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An item's route as a pipeline row: the item's name, its stages in order,
/// how many, and its status. Authored on the item sheet's Routing, so it is
/// read here, not edited or run.
class _ItemRouteCard extends StatelessWidget {
  const _ItemRouteCard({required this.route, required this.name});

  final PartRoute route;
  final String name;

  @override
  Widget build(BuildContext context) {
    final steps = [...route.steps]..sort((a, b) => a.seq.compareTo(b.seq));
    final chain = [
      for (final step in steps)
        step.stageName.trim().isEmpty
            ? 'Stage ${step.stageId}'
            : step.stageName,
    ].join(' ➔ ');
    return Container(
      key: ValueKey<String>('item-route-${route.partId}'),
      constraints: const BoxConstraints(minHeight: 86),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(Colors.white).withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE5EAF4))),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0C000000),
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: SoftErpTheme.adaptFill(const Color(0xFFEFF6FF)),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    Icons.route_rounded,
                    color: SoftErpTheme.adaptInk(const Color(0xFF1D4ED8)),
                    size: 22,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'Item route · version ${route.version}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _PipelineCardCell(
            flex: 3,
            child: Text(
              chain.isEmpty ? 'No stages yet' : chain,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: SoftErpTheme.adaptInk(const Color(0xFF475569)),
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          _PipelineMetricCell(value: '${steps.length}'),
          const _PipelineMetricCell(value: '—'),
          const _PipelineMetricCell(value: '—'),
          _PipelineCardCell(
            flex: 1,
            child: _PipelineStatusBadge(
              label: route.status.name.toUpperCase(),
              active: route.isActive,
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerRight,
              child: Tooltip(
                message: 'Edit it in the item sheet, under Routing',
                child: Text(
                  'From the item sheet',
                  style: TextStyle(
                    color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PipelineCardCell extends StatelessWidget {
  const _PipelineCardCell({required this.flex, required this.child});
  final int flex;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: flex,
      child: Align(alignment: Alignment.centerLeft, child: child),
    );
  }
}

class _PipelineMetricCell extends StatelessWidget {
  const _PipelineMetricCell({required this.value});

  final String value;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: 1,
      child: Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
          fontSize: 14,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }
}

class _PipelineStatusBadge extends StatelessWidget {
  const _PipelineStatusBadge({required this.label, required this.active});

  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: active ? SoftErpTheme.adaptFill(const Color(0xFFEFF6FF)) : SoftErpTheme.adapt(const Color(0xFFF1F5F9)),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: active ? SoftErpTheme.adapt(const Color(0xFFBFDBFE)) : SoftErpTheme.adapt(const Color(0xFFE2E8F0)),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: active ? SoftErpTheme.adaptInk(const Color(0xFF1D4ED8)) : SoftErpTheme.adaptInk(const Color(0xFF64748B)),
          fontSize: 11,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }
}

class _PipelineCardPainter extends CustomPainter {
  const _PipelineCardPainter({
    required this.nodeCount,
    required this.flowCount,
  });

  final int nodeCount;
  final int flowCount;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = SoftErpTheme.adapt(const Color(0xFFE2E8F0)).withValues(alpha: 0.34)
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 32) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (var y = 0.0; y < size.height; y += 32) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final routePaint = Paint()
      ..color = SoftErpTheme.adapt(const Color(0xFF3B82F6)).withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final route = Path()
      ..moveTo(size.width * 0.12, size.height * 0.42)
      ..cubicTo(
        size.width * 0.30,
        size.height * 0.18,
        size.width * 0.44,
        size.height * 0.72,
        size.width * 0.62,
        size.height * 0.48,
      )
      ..quadraticBezierTo(
        size.width * 0.78,
        size.height * 0.30,
        size.width * 0.92,
        size.height * 0.54,
      );
    canvas.drawPath(route, routePaint);

    final nodePaint = Paint()
      ..color = nodeCount > 0
          ? SoftErpTheme.adapt(const Color(0xFF3B82F6))
          : SoftErpTheme.adapt(const Color(0xFFCBD5E1));
    final ringPaint = Paint()
      ..color = SoftErpTheme.cardSurface
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final point in [
      Offset(size.width * 0.12, size.height * 0.42),
      Offset(size.width * 0.38, size.height * 0.48),
      Offset(size.width * 0.62, size.height * 0.48),
      Offset(size.width * 0.92, size.height * 0.54),
    ]) {
      canvas.drawCircle(point, 5, nodePaint);
      canvas.drawCircle(point, 5, ringPaint);
    }

    if (flowCount == 0) {
      final draftPaint = Paint()
        ..color = SoftErpTheme.adapt(const Color(0xFFF4B860)).withValues(alpha: 0.26)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(
        Offset(size.width * 0.72, size.height * 0.30),
        16,
        draftPaint,
      );
      canvas.drawCircle(
        Offset(size.width * 0.72, size.height * 0.30),
        5,
        Paint()..color = SoftErpTheme.adapt(const Color(0xFFD78D18)),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PipelineCardPainter oldDelegate) {
    return oldDelegate.nodeCount != nodeCount ||
        oldDelegate.flowCount != flowCount;
  }
}

class _PipelineLibraryShell extends StatelessWidget {
  const _PipelineLibraryShell({
    required this.title,
    required this.subtitle,
    required this.child,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (actionLabel != null && onAction != null)
                AppButton(
                  label: actionLabel!,
                  icon: Icons.add_rounded,
                  onPressed: onAction,
                ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _PipelineEmptyState extends StatelessWidget {
  const _PipelineEmptyState({
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 460,
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: SoftErpTheme.adaptFill(Colors.white).withValues(alpha: 0.82),
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.account_tree_rounded,
              color: SoftErpTheme.adaptInk(const Color(0xFF3B82F6)),
              size: 38,
            ),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 18),
              AppButton(label: actionLabel!, onPressed: onAction),
            ],
          ],
        ),
      ),
    );
  }
}

class _PipelineLoading extends StatelessWidget {
  const _PipelineLoading({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(height: 12),
          Text(
            label,
            style: TextStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickItemCreateDialog extends StatefulWidget {
  const _QuickItemCreateDialog({
    required this.initialName,
    required this.units,
  });

  final String initialName;
  final List<UnitDefinition> units;

  @override
  State<_QuickItemCreateDialog> createState() => _QuickItemCreateDialogState();
}

class _QuickItemCreateDialogState extends State<_QuickItemCreateDialog> {
  late final TextEditingController _nameController;
  int? _selectedUnitId;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName);
    _selectedUnitId =
        widget.units.where((u) => u.symbol == 'Pcs').firstOrNull?.id ??
        widget.units.firstOrNull?.id;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _nameController.text.trim();
    if (name.isEmpty || _selectedUnitId == null) return;

    setState(() => _isLoading = true);

    try {
      final itemsProvider = context.read<ItemsProvider>();
      int groupId = 0;
      try {
        final groups = context.read<GroupsProvider>().groups;
        if (groups.isNotEmpty) {
          groupId = groups.first.id;
        }
      } catch (_) {}

      final input = CreateItemInput(
        name: name,
        displayName: name,
        groupId: groupId,
        unitId: _selectedUnitId!,
      );

      final created = await itemsProvider.createItem(input);
      if (mounted) {
        Navigator.pop(context, created);
      }
    } catch (e) {
      if (mounted) {
        showAppSnack(SnackBar(content: Text('Failed to create item: $e')));
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ErpFormScaffold(
      title: 'Quick Create Item',
      subtitle: 'Add a new item master without leaving the pipeline form.',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(labelText: 'Item Name'),
            autofocus: true,
            onSubmitted: (_) => _create(),
          ),
          const SizedBox(height: 16),
          SearchableSelectField<int>(
            value: _selectedUnitId,
            decoration: const InputDecoration(labelText: 'Primary Unit'),
            dialogTitle: 'Select Primary Unit',
            searchHintText: 'Search units',
            options: context
                .watch<UnitsProvider>()
                .activeUnits
                .map((u) {
                  return SearchableSelectOption<int>(
                    value: u.id,
                    label: '${u.displayLabel} (${u.symbol})',
                    searchText: '${u.displayLabel} ${u.symbol}',
                  );
                })
                .toList(growable: false),
            canCreateOption: (query, _) => query.trim().isNotEmpty,
            onCreateOption: (query) async {
              final symbol = query.trim();
              final created = await context.read<UnitsProvider>().createUnit(
                CreateUnitInput(name: symbol, symbol: symbol),
              );
              if (created == null) return null;
              return SearchableSelectOption<int>(
                value: created.id,
                label: '${created.displayLabel} (${created.symbol})',
                searchText: '${created.displayLabel} ${created.symbol}',
              );
            },
            onChanged: (val) {
              if (val != null) setState(() => _selectedUnitId = val);
            },
          ),
        ],
      ),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.secondary,
            onPressed: () => Navigator.pop(context),
          ),
          const SizedBox(width: 12),
          AppButton(
            label: 'Create',
            isLoading: _isLoading,
            onPressed: _isLoading ? null : _create,
          ),
        ],
      ),
    );
  }
}

class _DeleteTemplateConfirm extends StatelessWidget {
  const _DeleteTemplateConfirm({required this.template});
  final PipelineTemplate template;

  @override
  Widget build(BuildContext context) {
    final name = template.name.trim().isEmpty ? 'this pipeline' : template.name;
    return ErpFormScaffold(
      title: 'Delete Pipeline',
      subtitle: 'This permanently removes the pipeline and cannot be undone.',
      bodyScrollable: false,
      body: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          'Delete "$name"?',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: SoftErpTheme.textPrimary,
          ),
        ),
      ),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          const SizedBox(width: 12),
          SizedBox(
            height: 44,
            child: ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: SoftErpTheme.adaptFill(const Color(0xFFEF4444)),
                foregroundColor: Colors.white,
                elevation: 1.5,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 20),
              ),
              child: const Text('Delete',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            ),
          ),
        ],
      ),
    );
  }
}
