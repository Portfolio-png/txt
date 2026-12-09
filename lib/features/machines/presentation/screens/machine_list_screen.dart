import 'dart:async';
import 'package:core_erp/core/widgets/length_unit_field.dart'
    show formatLengthFromNanometres;
import 'package:core_erp/core/widgets/force_capacity_field.dart'
    show formatCapacityFromKgf;
import 'package:barcode_widget/barcode_widget.dart';
import 'package:flutter/material.dart';
import 'package:core_erp/core/media/paper_image.dart';
import 'package:core_erp/core/widgets/app_toast.dart';
import 'package:core_erp/core/widgets/confirm_dialog.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/widgets/material_barcode_toolkit.dart';
import 'package:core_erp/core/widgets/app_button.dart';
import 'package:core_erp/core/widgets/app_empty_state.dart';
import 'package:core_erp/core/widgets/soft_master_data.dart';
import 'package:core_erp/core/widgets/soft_primitives.dart';
import 'package:core_erp/core/navigation/app_navigation.dart';
import 'package:core_erp/features/groups/presentation/screens/groups_screen.dart';
import '../../domain/machine.dart';
import '../../domain/machine_status_view.dart';
import '../../../production_pipelines/data/repositories/pipeline_run_repository.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/items/domain/item_definition.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import '../providers/machine_provider.dart';
import 'machine_form_screen.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';

class MachinesScreen extends StatefulWidget {
  const MachinesScreen({super.key, this.initialTab = 0});

  final int initialTab;

  /// Returns the machine that was saved, so a caller that opened this to fill
  /// a gap can carry on with it rather than guessing.
  /// On the Add Machine button: where the machine folder opens from.
  static final GlobalKey addMachineButtonKey = GlobalKey(
    debugLabel: 'add-machine-button',
  );

  static Future<Machine?> openMachineEditor(
    BuildContext context, {
    Machine? machine,
  }) {
    // The folder comes out of the Add Machine button, and goes back to it.
    final box = addMachineButtonKey.currentContext?.findRenderObject();
    final origin = box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    MachinesProvider? machines;
    try {
      machines = context.read<MachinesProvider>();
    } catch (_) {
      // Opened from somewhere without the machines list: nothing to refresh.
    }
    // Photos added in the dialog go straight to the photo store, not through
    // a save: read the machines again as it closes so the cards show them.
    return showMachineFormDialog(
      context,
      machine: machine,
      origin: origin,
    ).whenComplete(() {
      // After the folder has finished closing: a refresh rebuilds the whole
      // grid, and doing it during the close animation made it stutter.
      if (machines != null) {
        Future<void>.delayed(
          const Duration(milliseconds: 650),
          () => unawaited(machines!.refresh()),
        );
      }
    });
  }

  @override
  State<MachinesScreen> createState() => _MachinesScreenState();
}

class _MachinesScreenState extends State<MachinesScreen> {
  bool _isGridView = false;
  double _cardScale = 1.0;

  @override
  void initState() {
    super.initState();
    _loadSettings();
    // The parts say which machines run something: a machine none is assigned
    // to shows STALLED. Loaded here, as the Dies screen loads them for names.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        context.read<ItemsProvider>().initialize();
      } catch (_) {
        // No parts here (a test, a host without them): nothing is stalled.
      }
      unawaited(_checkPipelines());
    });
  }

  /// The machines the pipelines use — named on a step, or through their
  /// group — from the pipeline templates and the parts' routes (what the
  /// Pipelines screen lists). Null until known: nothing is stalled before.
  PipelineMachines? _inPipelines;

  Future<void> _checkPipelines() async {
    PipelineRunRepository? templates;
    ProcessRouteService? routes;
    try {
      templates = context.read<PipelineRunRepository>();
    } catch (_) {}
    try {
      routes = context.read<ProcessRouteService>();
    } catch (_) {}
    if (templates == null && routes == null) return;
    final ids = <String>{};
    final groupIds = <int>{};
    var answered = false;
    try {
      if (templates != null) {
        for (final template in await templates.getTemplates()) {
          for (final node in template.nodes) {
            if (node.machine.trim().isNotEmpty) ids.add(node.machine.trim());
            if (node.machineGroupId case final group?) groupIds.add(group);
          }
        }
        answered = true;
      }
    } catch (_) {}
    try {
      if (routes != null) {
        for (final route in await routes.standingRoutes()) {
          for (final step in route.steps) {
            if (step.machineId case final id?) ids.add('$id');
          }
        }
        answered = true;
      }
    } catch (_) {}
    if (mounted && answered) {
      setState(() => _inPipelines = PipelineMachines(ids: ids, groupIds: groupIds));
    }
  }

  List<ItemDefinition>? _countedItems;
  Map<String, int> _counted = const {};

  /// How many parts each machine is assigned to, by machine id — null while
  /// the parts are not loaded, so nothing is called stalled on a guess. Built
  /// once per parts list, not once per row.
  Map<String, int>? _partsByMachine(BuildContext context) {
    ItemsProvider? items;
    try {
      items = context.watch<ItemsProvider>();
    } catch (_) {
      return null;
    }
    if (!items.isInitialized || (items.isLoading && items.items.isEmpty)) {
      return null;
    }
    final list = items.items;
    if (!identical(list, _countedItems)) {
      final counts = <String, int>{};
      for (final item in list) {
        for (final link in item.machines) {
          counts[link.id] = (counts[link.id] ?? 0) + 1;
        }
      }
      _countedItems = list;
      _counted = counts;
    }
    return _counted;
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _isGridView = prefs.getBool('machines_grid_view') ?? false;
        _cardScale = prefs.getDouble('machines_card_scale') ?? 1.0;
      });
    }
  }

  Future<void> _saveGridView(bool val) async {
    setState(() => _isGridView = val);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('machines_grid_view', val);
  }

  Future<void> _saveCardScale(double val) async {
    setState(() => _cardScale = val);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('machines_card_scale', val);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.initialTab == 1) {
      return const GroupsScreen(mode: 'machines');
    }

    return Consumer2<MachinesProvider, GroupsProvider>(
      builder: (context, provider, groupsProvider, _) {
        if (provider.isLoading && provider.machines.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }

        // Build group name lookup map for search
        final groupNames = <int, String>{
          for (final g in groupsProvider.groups) g.id: g.name,
        };
        final machines = provider.filteredMachinesWithGroups(groupNames);
        final parts = _partsByMachine(context);

        return SoftMasterDataPage(
          title: 'Machines',
          subtitle: 'Manage machine masters, properties, and groupings.',
          action: AppButton(
            key: MachinesScreen.addMachineButtonKey,
            label: 'Add Machine',
            icon: Icons.add,
            onPressed: () => MachinesScreen.openMachineEditor(context),
          ),
          toolbar: _MachinesToolbar(
            isGridView: _isGridView,
            cardScale: _cardScale,
            onToggleView: () => _saveGridView(!_isGridView),
            onCardScaleChanged: _saveCardScale,
          ),
          body: machines.isEmpty
              ? const AppEmptyState(
                  title: 'No machines found',
                  message:
                      'Add your first machine to track equipment on the shop floor.',
                  icon: Icons.precision_manufacturing_outlined,
                )
              : _isGridView
              ? _MachinesGrid(
                  machines: machines,
                  scale: _cardScale,
                  parts: parts,
                  inPipelines: _inPipelines,
                )
              : _MachinesTable(
                  machines: machines,
                  parts: parts,
                  inPipelines: _inPipelines,
                ),
        );
      },
    );
  }
}

class _MachinesToolbar extends StatelessWidget {
  const _MachinesToolbar({
    required this.isGridView,
    required this.cardScale,
    required this.onToggleView,
    required this.onCardScaleChanged,
  });

  final bool isGridView;
  final double cardScale;
  final VoidCallback onToggleView;
  final ValueChanged<double> onCardScaleChanged;

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width >= 900;

    final tabSegment = SoftSegmentedFilter<String>(
      selected: 'machines',
      onChanged: (value) {
        if (value == 'groups') {
          try {
            context.read<AppNavigation>().select('configurator_machine_groups');
          } catch (_) {}
        }
      },
      options: const [
        SoftSegmentOption<String>(value: 'machines', label: 'Machines Catalog'),
        SoftSegmentOption<String>(value: 'groups', label: 'Machine Groups'),
      ],
    );

    return SoftMasterToolbar(
      children: [
        tabSegment,
        if (isDesktop)
          Container(
            width: 1,
            height: 28,
            color: SoftErpTheme.border,
            margin: const EdgeInsets.symmetric(horizontal: 4),
          ),
        SoftViewToggleButton(isGridView: isGridView, onTap: onToggleView),
        if (isGridView)
          _CardScaleControl(scale: cardScale, onChanged: onCardScaleChanged),
      ],
    );
  }
}

class _CardScaleControl extends StatelessWidget {
  const _CardScaleControl({required this.scale, required this.onChanged});

  final double scale;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: SizedBox(
        width: 160,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.photo_size_select_large_rounded,
              size: 18,
              color: SoftErpTheme.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: SoftErpTheme.adapt(const Color(0xFF2563EB)),
                  thumbColor: SoftErpTheme.adapt(const Color(0xFF2563EB)),
                  overlayColor: SoftErpTheme.adaptFill(const Color(0xFF2563EB)).withValues(alpha: 0.18),
                  inactiveTrackColor: SoftErpTheme.adapt(const Color(0xFFE2E8F0)),
                  trackHeight: 2.5,
                ),
                child: Slider.adaptive(
                  value: scale,
                  min: 0.5,
                  max: 2.0,
                  onChanged: onChanged,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Grid ──────────────────────────────────────────────────────────────────────

class _MachinesGrid extends StatelessWidget {
  const _MachinesGrid({
    required this.machines,
    required this.scale,
    this.parts,
    this.inPipelines,
  });

  /// The machines the pipelines use; null until known.
  final PipelineMachines? inPipelines;

  final List<Machine> machines;
  final double scale;

  /// Parts per machine id; null while the parts are not loaded.
  final Map<String, int>? parts;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final cardWidth = 260.0 * scale;
        final cardHeight = 290.0 * scale;
        final spacing = constraints.maxWidth >= 1200 ? 18.0 : 14.0;

        return GridView.builder(
          padding: const EdgeInsets.only(bottom: 12),
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: cardWidth,
            crossAxisSpacing: spacing,
            mainAxisSpacing: spacing,
            childAspectRatio: cardWidth / cardHeight,
          ),
          itemCount: machines.length,
          itemBuilder: (context, index) =>
              _MachineCard(
                machine: machines[index],
                scale: scale,
                partsAssigned: parts == null ? null : (parts![machines[index].id] ?? 0),
                inPipeline: inPipelines?.uses(machines[index]),
              ),
        );
      },
    );
  }
}

class _MachineCard extends StatefulWidget {
  const _MachineCard({
    required this.machine,
    this.scale = 1.0,
    this.partsAssigned,
    this.inPipeline,
  });

  /// Whether a pipeline uses this machine; null until known.
  final bool? inPipeline;
  final Machine machine;

  /// Parts this machine is assigned to; null while the parts are not loaded.
  final int? partsAssigned;

  /// The card's size on the slider (0.5–2): the bigger, the more of the
  /// machine's values it shows (owner, 2026-11-30).
  final double scale;

  @override
  State<_MachineCard> createState() => _MachineCardState();
}

class _MachineCardState extends State<_MachineCard> {
  bool _hovered = false;

  Machine get machine => widget.machine;

  void _duplicate(BuildContext context) {
    final cloned = duplicateOfMachine(machine);
    MachinesScreen.openMachineEditor(context, machine: cloned);
  }

  void _edit(BuildContext context) =>
      MachinesScreen.openMachineEditor(context, machine: machine);

  void _delete(BuildContext context) =>
      confirmAndDeleteMachine(context, machine);

  @override
  Widget build(BuildContext context) {
    final groups = context.watch<GroupsProvider>();
    final groupName = machine.groupId != null
        ? (groups.findById(machine.groupId!)?.name ?? 'Unknown Group')
        : 'No Group';

    final statusView = machineStatusView(
      machine,
      partsAssigned: widget.partsAssigned,
      inPipeline: widget.inPipeline,
    );
    // Same rule the barcode chip uses to decide whether it renders at all.
    final hasBarcodeRow =
        (machine.barcode.isNotEmpty ? machine.barcode : machine.assetId)
            .isNotEmpty;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyD, control: true): () =>
              _duplicate(context),
        },
        child: Focus(
          child: GestureDetector(
            onTap: () => _edit(context),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              decoration: BoxDecoration(
                color: SoftErpTheme.cardSurface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _hovered
                      ? SoftErpTheme.accent.withValues(alpha: 0.5)
                      : SoftErpTheme.adapt(const Color(0xFFE6E8F0)),
                  width: _hovered ? 1.5 : 1.0,
                ),
                boxShadow: _hovered
                    ? [
                        BoxShadow(
                          color: SoftErpTheme.accent.withValues(alpha: 0.08),
                          blurRadius: 18,
                          offset: const Offset(0, 6),
                        ),
                      ]
                    : [
                        const BoxShadow(
                          color: Color(0x10000000),
                          blurRadius: 8,
                          offset: Offset(0, 3),
                        ),
                      ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Photo area
                        Expanded(
                          flex: 3,
                          child: machine.primaryPhotoUrl.isNotEmpty
                              ? PaperImage(
                                  url: machine.primaryPhotoUrl,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) =>
                                      _buildPlaceholder(),
                                )
                              : _buildPlaceholder(),
                        ),
                        // Footer
                        Container(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                          color: SoftErpTheme.adaptFill(const Color(0xFFF8F8FC)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                machine.name,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: SoftErpTheme.textPrimary,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                machine.makeModel.isNotEmpty
                                    ? machine.makeModel
                                    : groupName,
                                style: TextStyle(
                                  color: SoftErpTheme.textSecondary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              // Its values, as many as the card's size holds.
                              if (_MachineFacts.tierFor(widget.scale) > 0) ...[
                                const SizedBox(height: 8),
                                _MachineFacts(
                                  machine: machine,
                                  groupName: groupName,
                                  tier: _MachineFacts.tierFor(widget.scale),
                                ),
                              ],
                              const SizedBox(height: 8),
                              if (machine.capabilities.isNotEmpty) ...[
                                Row(
                                  children: [
                                    Icon(
                                      Icons.settings_suggest_outlined,
                                      size: 12,
                                      color: SoftErpTheme.textSecondary,
                                    ),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        '${machine.capabilities.first.processType} · ${machine.capabilities.first.inputMaterialName} → ${machine.capabilities.first.outputMaterialName}',
                                        style: TextStyle(
                                          color: SoftErpTheme.textSecondary,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w500,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                              ],
                              Row(
                                children: [
                                  // Shrinks on the smallest cards rather than
                                  // spilling past the edge (it did at 0.5×).
                                  Flexible(
                                    // The pill fits itself: the hours as a
                                    // span of time when they do not fit.
                                    child: MachineStatusPill(view: statusView),
                                  ),
                                  const Spacer(),
                                  _MachineQueueBattery(
                                    machineId: machine.id,
                                    machineName: machine.name,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              // The barcode chip is narrow, so the menu rides
                              // the end of its row rather than taking one of
                              // its own. A machine with no barcode has no row
                              // to ride, and gets the image corner instead.
                              Row(
                                children: [
                                  Expanded(
                                    child: _MachineBarcodeChip(
                                      machine: machine,
                                    ),
                                  ),
                                  if (hasBarcodeRow)
                                    _HoverReveal(
                                      visible: _hovered,
                                      child: _CardMoreButton(
                                        onEdit: () => _edit(context),
                                        onDuplicate: () => _duplicate(context),
                                        onDelete: () => _delete(context),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (!hasBarcodeRow)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: _HoverReveal(
                          visible: _hovered,
                          child: _CardMoreButton(
                            onEdit: () => _edit(context),
                            onDuplicate: () => _duplicate(context),
                            onDelete: () => _delete(context),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPlaceholder() {
    return Container(
      color: SoftErpTheme.adaptFill(const Color(0xFFF3F4F6)),
      child: Center(
        child: Icon(
          Icons.precision_manufacturing_outlined,
          color: SoftErpTheme.adaptInk(const Color(0xFF9CA3AF)),
          size: 48,
        ),
      ),
    );
  }
}

/// The status colours (owner, 2026-12-02): green ACTIVE, camel yellow
/// STALLED, orange MAINTENANCE, red DECOMMISSIONED — background, text,
/// border.
(Color, Color, Color) _statusColors(ShownMachineStatus status) {
  return switch (status) {
    ShownMachineStatus.active => (
      SoftErpTheme.adapt(const Color(0xFFE7F6EC)),
      SoftErpTheme.adapt(const Color(0xFF15803D)),
      SoftErpTheme.adapt(const Color(0xFFB7E2C4)),
    ),
    ShownMachineStatus.stalled => (
      SoftErpTheme.adapt(const Color(0xFFF6ECDA)),
      SoftErpTheme.adapt(const Color(0xFF8B6A3E)),
      SoftErpTheme.adapt(const Color(0xFFE3CFA9)),
    ),
    ShownMachineStatus.maintenance => (
      SoftErpTheme.adapt(const Color(0xFFFFEDDF)),
      SoftErpTheme.adapt(const Color(0xFFC2410C)),
      SoftErpTheme.adapt(const Color(0xFFFDCBA4)),
    ),
    ShownMachineStatus.decommissioned => (
      SoftErpTheme.adapt(const Color(0xFFFDE8E8)),
      SoftErpTheme.adapt(const Color(0xFFB91C1C)),
      SoftErpTheme.adapt(const Color(0xFFF8C4C4)),
    ),
  };
}

/// A machine's status as a coloured pill, with its total running hours when
/// they are known ("ACTIVE · 48,200 h"); the hover says why — a stalled
/// machine, that no part is assigned to it. Too narrow for the hours, it
/// writes them as a span of time instead ("ACTIVE · 5Y6M3D", owner,
/// 2026-12-02); too narrow even for that, it shrinks.
class MachineStatusPill extends StatelessWidget {
  const MachineStatusPill({super.key, required this.view, this.showHours = true});

  final MachineStatusView view;
  final bool showHours;

  /// SoftStatusPill's own text and the room around it (padding 11 a side,
  /// a 1-pixel border).
  static const TextStyle _text = TextStyle(fontSize: 12, fontWeight: FontWeight.w700);
  static const double _chrome = 11 * 2 + 2;

  static double _width(BuildContext context, String label) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: _text),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width + _chrome;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final colors = _statusColors(view.status);
    final hours = showHours ? view.totalHours : null;
    String join(String? time) =>
        [view.label, ?time].where((part) => part.isNotEmpty).join(' · ');
    final full = join(hours == null ? null : formatHours(hours));
    final compact = join(hours == null ? null : compactRunningTime(hours));
    final reason = hours == null
        ? view.reason
        : '${view.reason}\n${formatHours(hours)} ≈ ${compactRunningTime(hours)} '
              '(years of 365 days, months of 30).';
    // Nothing to write (stalled, no hours): the colour alone, as a dot.
    if (full.isEmpty) {
      return Tooltip(
        message: reason,
        child: Container(
          key: const ValueKey<String>('machine-status-pill'),
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            color: colors.$1,
            shape: BoxShape.circle,
            border: Border.all(color: colors.$2, width: 2),
          ),
        ),
      );
    }
    return Tooltip(
      message: reason,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final room = constraints.maxWidth;
          final label = !room.isFinite || _width(context, full) <= room
              ? full
              : compact;
          final pill = SoftStatusPill(
            key: const ValueKey<String>('machine-status-pill'),
            label: label,
            background: colors.$1,
            textColor: colors.$2,
            borderColor: colors.$3,
          );
          // Narrower still: the short form, shrunk to fit.
          return room.isFinite && _width(context, label) > room
              ? FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: pill,
                )
              : pill;
        },
      ),
    );
  }
}

/// Three-dot more button shown on card hover.
/// Compact scannable barcode chip on the machine card. Tapping enlarges it so an
/// operator can scan the machine to load its queue or log a process.
/// Fades a card affordance in on hover while always reserving its space, so
/// nothing shifts as the pointer moves in and out.
class _HoverReveal extends StatelessWidget {
  const _HoverReveal({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 150),
      opacity: visible ? 1.0 : 0.0,
      child: IgnorePointer(ignoring: !visible, child: child),
    );
  }
}

class _MachineBarcodeChip extends StatelessWidget {
  const _MachineBarcodeChip({required this.machine});

  final Machine machine;

  String get _code =>
      machine.barcode.isNotEmpty ? machine.barcode : machine.assetId;

  void _showEnlarged(BuildContext context) {
    if (_code.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(32),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                machine.name,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _code,
                style: TextStyle(
                  color: SoftErpTheme.textSecondary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 16),
              InlineBarcodePreview(value: _code),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_code.isEmpty) return const SizedBox.shrink();
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => _showEnlarged(context),
      child: Tooltip(
        message: 'Machine barcode — tap to enlarge / scan',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Narrower than 88 on the smallest cards, rather than past
            // their edge.
            Flexible(
              flex: 3,
              child: SizedBox(
                height: 24,
                width: 88,
                child: BarcodeWidget(
                  barcode: Barcode.code128(),
                  data: _code,
                  drawText: false,
                  color: SoftErpTheme.barcodeInk,
                  backgroundColor: SoftErpTheme.barcodeBackground,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                _code,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  letterSpacing: 0.4,
                  color: SoftErpTheme.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Battery-level indicator of a machine's pending run queue. Empty = idle, low
/// (amber) = 1-2 queued, full (red) = 3+ queued (bottleneck). Tap opens the
/// queue list. Loads its count lazily on first build.
class _MachineQueueBattery extends StatefulWidget {
  const _MachineQueueBattery({
    required this.machineId,
    required this.machineName,
  });

  final String machineId;
  final String machineName;

  @override
  State<_MachineQueueBattery> createState() => _MachineQueueBatteryState();
}

class _MachineQueueBatteryState extends State<_MachineQueueBattery> {
  List<MachineQueueItem>? _queue;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final q = await context.read<MachinesProvider>().fetchMachineQueue(
        widget.machineId,
      );
      if (mounted)
        setState(() {
          _queue = q;
          _loading = false;
        });
    } catch (_) {
      if (mounted)
        setState(() {
          _queue = const [];
          _loading = false;
        });
    }
  }

  int get _count => _queue?.length ?? 0;

  (IconData, Color) get _battery {
    if (_count >= 3) return (Icons.battery_full, SoftErpTheme.adaptInk(Colors.red.shade600));
    if (_count >= 1) return (Icons.battery_3_bar, SoftErpTheme.adaptInk(Colors.orange.shade700));
    return (Icons.battery_0_bar, SoftErpTheme.textSecondary);
  }

  /// What this machine is actually carrying, rather than a generic sentence:
  /// the queue depth and the runs making it up, so hovering answers "why is
  /// this one red" without opening the dialog.
  TextSpan _queueTooltip() {
    const heading = TextStyle(
      color: Colors.white,
      fontSize: 12.5,
      fontWeight: FontWeight.w800,
      height: 1.4,
    );
    final body = TextStyle(
      color: SoftErpTheme.adaptInk(const Color(0xFFE2E8F0)),
      fontSize: 11.5,
      height: 1.5,
    );
    final muted = TextStyle(
      color: SoftErpTheme.textMuted,
      fontSize: 11,
      fontStyle: FontStyle.italic,
      height: 1.5,
    );

    if (_count == 0) {
      return TextSpan(
        children: [
          TextSpan(text: '${widget.machineName}\n', style: heading),
          TextSpan(text: 'Idle — nothing queued.', style: body),
        ],
      );
    }

    final queue = _queue ?? const <MachineQueueItem>[];
    final shown = queue.take(4).toList(growable: false);
    final overflow = queue.length - shown.length;
    return TextSpan(
      children: [
        TextSpan(text: '${widget.machineName}\n', style: heading),
        TextSpan(
          text:
              '$_count run${_count == 1 ? '' : 's'} queued'
              '${_count >= 3 ? ' · bottleneck' : ''}\n',
          style: body.copyWith(fontWeight: FontWeight.w700),
        ),
        for (final run in shown)
          TextSpan(text: '• ${_runLine(run)}\n', style: body),
        if (overflow > 0) TextSpan(text: '+$overflow more\n', style: muted),
        TextSpan(text: 'Tap to inspect pending batches.', style: muted),
      ],
    );
  }

  String _runLine(MachineQueueItem run) {
    final parts = <String>[
      if (run.orderNo.trim().isNotEmpty) run.orderNo.trim(),
      if (run.runName.trim().isNotEmpty) run.runName.trim(),
      if (run.clientName.trim().isNotEmpty) run.clientName.trim(),
    ];
    final label = parts.isEmpty ? run.runId : parts.join(' · ');
    if (run.weightKg > 0) {
      final kg = run.weightKg == run.weightKg.roundToDouble()
          ? run.weightKg.toStringAsFixed(0)
          : run.weightKg.toStringAsFixed(2);
      return '$label · ${kg}kg';
    }
    return label;
  }

  void _openQueue() {
    showDialog<void>(
      context: context,
      builder: (_) => _MachineQueueDialog(
        machineName: widget.machineName,
        queue: _queue ?? const [],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SizedBox(
        width: 18,
        height: 18,
        child: Padding(
          padding: EdgeInsets.all(2),
          child: CircularProgressIndicator(strokeWidth: 1.5),
        ),
      );
    }
    final (icon, color) = _battery;
    return Tooltip(
      richMessage: _queueTooltip(),
      waitDuration: const Duration(milliseconds: 250),
      margin: const EdgeInsets.symmetric(horizontal: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: _openQueue,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 2),
            Text(
              '$_count',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 12,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MachineQueueDialog extends StatelessWidget {
  const _MachineQueueDialog({required this.machineName, required this.queue});

  final String machineName;
  final List<MachineQueueItem> queue;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 520),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$machineName · Queue',
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${queue.length} pending run${queue.length == 1 ? '' : 's'}',
                style: TextStyle(
                  color: SoftErpTheme.textSecondary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 16),
              if (queue.isEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    'No pending runs.',
                    style: TextStyle(color: SoftErpTheme.textSecondary),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: queue.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (_, i) => _queueRow(queue[i]),
                  ),
                ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Close'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _queueRow(MachineQueueItem q) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF8F8FC)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE8ECF5))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            q.runName,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              if (q.orderNo.isNotEmpty) _meta('Order', q.orderNo),
              if (q.clientName.isNotEmpty) _meta('Client', q.clientName),
              _meta(
                'Created by',
                (q.createdBy ?? '').isEmpty ? '—' : q.createdBy!,
              ),
              if (q.weightKg > 0)
                _meta(
                  'Weight',
                  '${q.weightKg.toStringAsFixed(q.weightKg == q.weightKg.roundToDouble() ? 0 : 2)} kg',
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _meta(String k, String v) {
    return RichText(
      text: TextSpan(
        style: TextStyle(fontSize: 12, color: SoftErpTheme.textPrimary),
        children: [
          TextSpan(
            text: '$k: ',
            style: TextStyle(
              color: SoftErpTheme.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
          TextSpan(
            text: v,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _CardMoreButton extends StatelessWidget {
  const _CardMoreButton({
    required this.onEdit,
    required this.onDuplicate,
    required this.onDelete,
  });

  final VoidCallback onEdit;
  final VoidCallback onDuplicate;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_CardAction>(
      onSelected: (action) {
        switch (action) {
          case _CardAction.edit:
            onEdit();
          case _CardAction.duplicate:
            onDuplicate();
          case _CardAction.delete:
            onDelete();
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: _CardAction.edit,
          child: _MenuEntry(icon: Icons.edit_outlined, label: 'Edit'),
        ),
        const PopupMenuItem(
          value: _CardAction.duplicate,
          child: _MenuEntry(
            icon: Icons.copy_outlined,
            label: 'Duplicate',
            hint: 'Ctrl+D',
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _CardAction.delete,
          child: _MenuEntry(
            icon: Icons.delete_outline,
            label: 'Delete',
            destructive: true,
          ),
        ),
      ],
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      elevation: 4,
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
          boxShadow: const [
            BoxShadow(
              color: Color(0x14000000),
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Icon(
          Icons.more_horiz_rounded,
          size: 16,
          color: SoftErpTheme.textPrimary,
        ),
      ),
    );
  }
}

enum _CardAction { edit, duplicate, delete }

class _MenuEntry extends StatelessWidget {
  const _MenuEntry({
    required this.icon,
    required this.label,
    this.hint,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final String? hint;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final color = destructive
        ? SoftErpTheme.adapt(const Color(0xFFDC2626))
        : SoftErpTheme.textPrimary;
    return Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
        if (hint != null)
          Text(
            hint!,
            style: TextStyle(
              fontSize: 11,
              color: SoftErpTheme.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
      ],
    );
  }
}

// ─── Table ─────────────────────────────────────────────────────────────────────

class _MachinesTable extends StatelessWidget {
  const _MachinesTable({required this.machines, this.parts, this.inPipelines});

  /// The machines the pipelines use; null until known.
  final PipelineMachines? inPipelines;
  final List<Machine> machines;

  /// Parts per machine id; null while the parts are not loaded.
  final Map<String, int>? parts;

  @override
  Widget build(BuildContext context) {
    // Capacity, SPM, running hours and pulley in place of group and
    // capabilities (owner, 2026-12-02).
    return SoftMasterTable(
      minWidth: 1200,
      columns: const [
        SoftTableColumn('Photo', flex: 1),
        SoftTableColumn('Name & Model', flex: 3),
        SoftTableColumn('Capacity', flex: 2),
        SoftTableColumn('SPM', flex: 1),
        SoftTableColumn('Running Hrs', flex: 2),
        SoftTableColumn('Pulley Size', flex: 2),
        SoftTableColumn('Status', flex: 3),
        SoftTableColumn('Actions', flex: 2),
      ],
      itemCount: machines.length,
      rowBuilder: (context, index) => _MachineRow(
        machine: machines[index],
        partsAssigned: parts == null ? null : (parts![machines[index].id] ?? 0),
        inPipeline: inPipelines?.uses(machines[index]),
      ),
    );
  }
}

class _MachineRow extends StatelessWidget {
  const _MachineRow({required this.machine, this.partsAssigned, this.inPipeline});
  final Machine machine;
  final int? partsAssigned;
  final bool? inPipeline;

  static String _or(String text) => text.trim().isEmpty ? '—' : text.trim();

  @override
  Widget build(BuildContext context) {
    final perDay = machine.runningHours;

    return SoftMasterRow(
      children: [
        Expanded(
          flex: 1,
          child: machine.primaryPhotoUrl.isNotEmpty
              ? Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.centerLeft,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: PaperImage(
                      url: machine.primaryPhotoUrl,
                      width: 48,
                      height: 48,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _buildThumb(),
                    ),
                  ),
                )
              : Container(
                  alignment: Alignment.centerLeft,
                  child: _buildThumb(),
                ),
        ),
        Expanded(
          flex: 3,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SoftInlineText(machine.name, weight: FontWeight.w700),
              if (machine.makeModel.isNotEmpty) ...[
                const SizedBox(height: 4),
                SoftInlineText(
                  machine.makeModel,
                  color: SoftErpTheme.adaptInk(const Color(0xFF6B7280)),
                  weight: FontWeight.w500,
                ),
              ],
            ],
          ),
        ),
        Expanded(flex: 2, child: SoftInlineText(_or(machineCapacityText(machine)))),
        Expanded(
          flex: 1,
          child: SoftInlineText(_or('${machine.strokesPerMinute ?? ''}')),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(
            perDay == null || perDay <= 0 ? '—' : '$perDay h/day',
          ),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(_or(pulleyInInches(machine.pulleySize))),
        ),
        Expanded(
          flex: 3,
          child: Align(
            alignment: Alignment.centerLeft,
            child: MachineStatusPill(
              view: machineStatusView(
                machine,
                partsAssigned: partsAssigned,
                inPipeline: inPipeline,
              ),
            ),
          ),
        ),
        Expanded(
          flex: 2,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SoftActionLink(
                label: 'Duplicate',
                onTap: () {
                  final cloned = duplicateOfMachine(machine);
                  MachinesScreen.openMachineEditor(context, machine: cloned);
                },
              ),
              SoftActionLink(
                label: 'Edit',
                onTap: () =>
                    MachinesScreen.openMachineEditor(context, machine: machine),
              ),
              SoftActionLink(
                label: 'Delete',
                onTap: () => confirmAndDeleteMachine(context, machine),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildThumb() {
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF3F4F6)),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE5E7EB))),
      ),
      child: Icon(
        Icons.precision_manufacturing_outlined,
        color: SoftErpTheme.adaptInk(const Color(0xFF9CA3AF)),
        size: 24,
      ),
    );
  }
}

/// A machine's capacity as the screen writes it: "60 Ton", "Free hand", a
/// feeder's "L 100–300 · B 20–150 mm", or ''.
String machineCapacityText(Machine machine) {
  final size = machine.feederSize;
  if (!size.isEmpty) {
    final unit = size.unit.isEmpty ? 'mm' : size.unit;
    String span(int? min, int? max) {
      final lo = formatLengthFromNanometres(min, unit);
      final hi = formatLengthFromNanometres(max, unit);
      if (lo.isEmpty && hi.isEmpty) return '';
      if (lo.isEmpty) return 'up to $hi';
      if (hi.isEmpty) return 'from $lo';
      return lo == hi ? lo : '$lo–$hi';
    }

    final length = span(size.lengthMinNm, size.lengthMaxNm);
    final breadth = span(size.breadthMinNm, size.breadthMaxNm);
    return [
      if (length.isNotEmpty) 'L $length',
      if (breadth.isNotEmpty) 'B $breadth',
    ].join(' · ') + ' $unit';
  }
  // A compressor: what it delivers, at what pressure, into what tank.
  final compressor = [
    if (machine.airDelivery.trim().isNotEmpty) '${machine.airDelivery.trim()} CFM',
    if (machine.workingPressure.trim().isNotEmpty)
      '${machine.workingPressure.trim()} bar',
    if (machine.tankCapacity.trim().isNotEmpty) '${machine.tankCapacity.trim()} L',
  ];
  if (compressor.isNotEmpty) return compressor.join(' · ');
  if (machine.capacityKind == 'free_hand') return 'Free hand';
  final kgf = machine.capacityKgf;
  if (kgf == null || kgf <= 0) return '';
  return '${formatCapacityFromKgf(kgf, 'Ton')} Ton';
}

/// A copy to open in the editor as a new machine: every field carried, with
/// the identity cleared. Built by hand before, it dropped the machine sheet
/// (make, year, feeder, hours, strokes, capacity, die feed) and capabilities.
Machine duplicateOfMachine(Machine machine) {
  final now = DateTime.now();
  return machine.copyWith(
    id: '',
    name: '${machine.name} (Copy)',
    assetId: '',
    barcode: '',
    serialNumber: '',
    createdAt: now,
    updatedAt: now,
  );
}

/// Deletes [machine] after asking, and says so if it did not go. It was one
/// click, permanent, and off every part — with any refusal shown nowhere.
Future<void> confirmAndDeleteMachine(
  BuildContext context,
  Machine machine,
) async {
  final label = machine.assetId.trim().isEmpty ? machine.name : machine.assetId;
  final ok = await showConfirmDialog(
    context,
    title: 'Delete $label?',
    message: 'It comes off every part that uses it. This cannot be undone.',
  );
  if (!ok || !context.mounted) return;
  final provider = context.read<MachinesProvider>();
  await provider.deleteMachine(machine.id);
  if (!context.mounted) return;
  final error = provider.errorMessage;
  showAppToast(
    context,
    error ?? 'Deleted $label.',
    kind: error == null ? AppToastKind.success : AppToastKind.error,
  );
}

/// A machine's values on its card, label over value, in the dialog's three
/// groups. How many depends on the card's size: the biggest shows them all
/// (owner, 2026-11-30) — Machine: made by, manufacturing date (group and
/// name are the card's own lines); Properties: capacity, code, RPM, stroke /
/// min, running hrs; Motor: horse power, made by, pulley size. A value not
/// given shows "—", so what is missing is seen.
class _MachineFacts extends StatelessWidget {
  const _MachineFacts({
    required this.machine,
    required this.groupName,
    required this.tier,
  });

  final Machine machine;
  final String groupName;

  /// 1: made by and capacity; 2: Machine and Properties; 3: all three.
  final int tier;

  /// The tier for a card [scale] on the 0.5–2 slider: none below 1×.
  static int tierFor(double scale) {
    if (scale >= 1.6) return 3;
    if (scale >= 1.2) return 2;
    if (scale >= 1.0) return 1;
    return 0;
  }

  String _date() {
    final day = DateTime.tryParse(machine.manufacturedOn ?? '');
    if (day != null) {
      return '${day.day.toString().padLeft(2, '0')}/'
          '${day.month.toString().padLeft(2, '0')}/${day.year}';
    }
    return machine.manufacturedYear?.toString() ?? '';
  }

  String _capacity() => machineCapacityText(machine);

  Widget _pair(String label, String value) {
    final shown = value.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: SoftErpTheme.textSecondary,
          ),
        ),
        Text(
          shown.isEmpty ? '—' : shown,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: shown.isEmpty
                ? SoftErpTheme.textMuted
                : SoftErpTheme.textPrimary,
          ),
        ),
      ],
    );
  }

  /// Pairs [perRow] to a row.
  Widget _rows(List<Widget> pairs, int perRow) {
    final rows = <Widget>[];
    for (var i = 0; i < pairs.length; i += perRow) {
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var j = 0; j < perRow; j += 1) ...[
              if (j > 0) const SizedBox(width: 10),
              Expanded(
                child: i + j < pairs.length
                    ? pairs[i + j]
                    : const SizedBox.shrink(),
              ),
            ],
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, row) in rows.indexed) ...[
          if (i > 0) const SizedBox(height: 4),
          row,
        ],
      ],
    );
  }

  Widget _section(String title, List<Widget> pairs, int perRow) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
          color: SoftErpTheme.accentInk,
        ),
      ),
      const SizedBox(height: 2),
      _rows(pairs, perRow),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final madeBy = _pair('Made by', machine.machineMake);
    final capacity = _pair('Capacity', _capacity());
    if (tier == 1) {
      return KeyedSubtree(
        key: const ValueKey<String>('machine-card-facts-1'),
        child: _rows([madeBy, capacity], 2),
      );
    }
    // Three to a row: two to a row Properties alone ran three rows, past
    // the foot of a 1.2× card.
    const perRow = 3;
    final machinePairs = [madeBy, _pair('Manufactured', _date())];
    final propertyPairs = [
      capacity,
      _pair('Code', machine.assetId),
      _pair('RPM', machine.machineRpm),
      _pair('Stroke / Min', '${machine.strokesPerMinute ?? ''}'),
      _pair('Running Hrs', '${machine.runningHours ?? ''}'),
    ];
    final motorPairs = [
      _pair('Horse Power', machine.motorHp),
      _pair('Made by', machine.motorMake),
      _pair('Pulley Size', pulleyInInches(machine.pulleySize)),
    ];
    return Column(
      key: ValueKey<String>('machine-card-facts-$tier'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _section('Machine', machinePairs, perRow),
        const SizedBox(height: 6),
        _section('Properties', propertyPairs, perRow),
        if (tier >= 3) ...[
          const SizedBox(height: 6),
          _section('Motor', motorPairs, perRow),
        ],
      ],
    );
  }
}

/// A pulley size with its unit: typed as a bare number in the dialog's
/// "Pulley Size (inch)", it reads "12 in" on the card; anything typed with
/// its own words is shown as typed.
String pulleyInInches(String typed) {
  final text = typed.trim();
  if (text.isEmpty) return text;
  return RegExp(r'^\d+(\.\d+)?$').hasMatch(text) ? '$text in' : text;
}
