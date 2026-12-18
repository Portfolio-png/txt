import 'package:flutter/material.dart';

import '../widgets/pm_hero.dart';
import '../widgets/pm_cnc_order_layouts_section.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/features/marketplace/presentation/marketplace_section.dart';
import '../widgets/pm_segmented_control_section.dart';
import '../widgets/pm_sandbox_section.dart';
import '../widgets/pm_ux_exploration.dart';
import '../widgets/pm_database_section.dart';
import '../widgets/pm_button_library.dart';
import '../widgets/pm_barcode_section.dart';
import '../widgets/pm_entity_color_section.dart';
import '../widgets/pm_pipeline_ux_exploration.dart';
import '../widgets/pm_node_configurator_section.dart';
import '../widgets/pm_item_expression_section.dart';
import '../widgets/pm_group_item_cascade_section.dart';
import 'pm_item_master_detail_screen.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/widgets/app_button.dart';

class PMScreen extends StatefulWidget {
  const PMScreen({super.key});

  @override
  State<PMScreen> createState() => _PMScreenState();
}

class _PMScreenState extends State<PMScreen> {
  final _sandboxNameController = TextEditingController(text: 'Paper Cone');
  final _sandboxPropertyController = TextEditingController();
  String _selectedSegment = 'group';
  String _selectedSegmentSoft = 'group';
  String _uxFamily = 'context';
  String _uxMethod = 'workspace';
  String _sandboxType = 'Primary';
  bool _sandboxAddSubGroup = true;
  bool _sandboxAddItem = false;
  bool _sandboxAddProperties = true;
  String? _sandboxSubGroup = 'Cone';
  String? _sandboxItem;
  final List<String> _sandboxProperties = <String>['GSM', 'Width'];
  String _sandboxLayout = 'workspace';

  @override
  void initState() {
    super.initState();
    _sandboxNameController.addListener(_refreshSandbox);
    _sandboxPropertyController.addListener(_refreshSandbox);
  }

  @override
  void dispose() {
    _sandboxNameController.removeListener(_refreshSandbox);
    _sandboxPropertyController.removeListener(_refreshSandbox);
    _sandboxNameController.dispose();
    _sandboxPropertyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Where the workspace has one, this tab is the Marketplace and nothing
    // else (owner, 2026-12-16: "remove everything we had for paper … this
    // custom buttons and all this … from the front end for now"). The
    // playground below stays for the other workspaces.
    if (ConfigService.instance.marketplace) {
      return Scaffold(
        backgroundColor: SoftErpTheme.adaptFill(const Color(0xFFF4F5F9)),
        body: const SingleChildScrollView(
          padding: EdgeInsets.all(28),
          child: MarketplaceSection(),
        ),
      );
    }
    return Scaffold(
      backgroundColor: SoftErpTheme.adaptFill(const Color(0xFFF4F5F9)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const PMHero(),
            const SizedBox(height: 24),
            // Only where the workspace has Order Intake (doc 19): other ways
            // to show its orders, on sample data.
            if (ConfigService.instance.ordersFromFile) ...[
              const PMCncOrderLayoutsSection(),
              const SizedBox(height: 24),
            ],
            _buildItemMasterNavBanner(context),
            const SizedBox(height: 24),
            const PMGroupItemCascadeSection(),
            const SizedBox(height: 24),
            const PMNodeConfiguratorSection(),
            const SizedBox(height: 24),
            const PMItemExpressionSection(),
            const SizedBox(height: 24),
            FigmaSegmentSection(
              selectedValue: _selectedSegment,
              onChanged: (value) {
                setState(() {
                  _selectedSegment = value;
                });
              },
            ),
            const SizedBox(height: 24),
            FigmaSoftSegmentSection(
              selectedValue: _selectedSegmentSoft,
              onChanged: (value) {
                setState(() {
                  _selectedSegmentSoft = value;
                });
              },
            ),
            const SizedBox(height: 24),
            PMInventorySandboxSection(
              nameController: _sandboxNameController,
              propertyController: _sandboxPropertyController,
              groupType: _sandboxType,
              addSubGroup: _sandboxAddSubGroup,
              addItem: _sandboxAddItem,
              addProperties: _sandboxAddProperties,
              selectedSubGroup: _sandboxSubGroup,
              selectedItem: _sandboxItem,
              properties: _sandboxProperties,
              layout: _sandboxLayout,
              onLayoutChanged: (value) {
                setState(() {
                  _sandboxLayout = value;
                });
              },
              onGroupTypeChanged: (value) {
                setState(() {
                  _sandboxType = value;
                });
              },
              onAddSubGroupChanged: (value) {
                setState(() {
                  _sandboxAddSubGroup = value;
                  if (!value) {
                    _sandboxSubGroup = null;
                  } else {
                    _sandboxSubGroup ??= 'Cone';
                  }
                });
              },
              onAddItemChanged: (value) {
                setState(() {
                  _sandboxAddItem = value;
                  if (!value) {
                    _sandboxItem = null;
                  } else {
                    _sandboxItem ??= 'Funnel Small';
                  }
                });
              },
              onAddPropertiesChanged: (value) {
                setState(() {
                  _sandboxAddProperties = value;
                  if (!value) {
                    _sandboxPropertyController.clear();
                  }
                });
              },
              onSubGroupChanged: (value) {
                setState(() {
                  _sandboxSubGroup = value;
                });
              },
              onItemChanged: (value) {
                setState(() {
                  _sandboxItem = value;
                });
              },
              onQuickAddItem: _quickAddSandboxItem,
              onAddProperty: _addSandboxProperty,
              onRemoveProperty: (property) {
                setState(() {
                  _sandboxProperties.remove(property);
                });
              },
              onReset: _resetSandbox,
            ),
            const SizedBox(height: 24),
            PMInventoryUxExplorationSection(
              selectedFamily: _uxFamily,
              selectedMethod: _uxMethod,
              onFamilyChanged: (value) {
                setState(() {
                  _uxFamily = value;
                  _uxMethod = switch (value) {
                    'context' => 'workspace',
                    'guided' => 'stepper',
                    'fast' => 'sheet',
                    _ => 'workspace',
                  };
                });
              },
              onMethodChanged: (value) {
                setState(() {
                  _uxMethod = value;
                });
              },
            ),
            const SizedBox(height: 24),
            const PMPipelineUxExplorationSection(),
            const SizedBox(height: 24),
            const PMDatabaseIdeasSection(),
            const SizedBox(height: 24),
            const PMButtonLibrary(),
            const SizedBox(height: 24),
            const PMBarcodeSection(),
            const SizedBox(height: 24),
            const PMEntityColorSection(),
          ],
        ),
      ),
    );
  }

  void _refreshSandbox() {
    if (mounted) {
      setState(() {});
    }
  }

  void _addSandboxProperty() {
    final value = _sandboxPropertyController.text.trim();
    if (value.isEmpty || _sandboxProperties.contains(value)) {
      return;
    }

    setState(() {
      _sandboxProperties.add(value);
      _sandboxPropertyController.clear();
      _sandboxAddProperties = true;
    });
  }

  void _resetSandbox() {
    setState(() {
      _sandboxNameController.text = 'Paper Cone';
      _sandboxPropertyController.clear();
      _sandboxType = 'Primary';
      _sandboxAddSubGroup = true;
      _sandboxAddItem = false;
      _sandboxAddProperties = true;
      _sandboxSubGroup = 'Cone';
      _sandboxItem = null;
      _sandboxProperties
        ..clear()
        ..addAll(['GSM', 'Width']);
      _sandboxLayout = 'workspace';
    });
  }

  void _quickAddSandboxItem() {
    setState(() {
      _sandboxAddItem = true;
      _sandboxItem = 'New Inline Item';
    });
  }

  Widget _buildItemMasterNavBanner(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE5E7EB))),
        boxShadow: const [
          BoxShadow(
            color: Color(0x08000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: SoftErpTheme.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.table_chart_rounded, color: SoftErpTheme.accentInk, size: 24),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Item Master 1: Alloy, Form, Thickness & Process Tooling Lab',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: SoftErpTheme.textPrimary),
                ),
                SizedBox(height: 3),
                Text(
                  'View complete spreadsheet fidelity tables for Item Details (SADPB2248), Item Alloy & Die yields, 3+ Process Dies (+ Add), and 3+ Machine Master tables (+ Add).',
                  style: TextStyle(fontSize: 12, color: SoftErpTheme.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          AppButton(
            key: const ValueKey('open_item_master_detail_screen_btn'),
            label: 'Open Item Master 1 Screen ➔',
            icon: Icons.open_in_new_rounded,
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const PMItemMasterDetailScreen(),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
