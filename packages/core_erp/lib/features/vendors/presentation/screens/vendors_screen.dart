import 'package:core_erp/core/widgets/form_card.dart';
import '../../../action_center/presentation/providers/import_problems_reporter.dart';
import 'package:core_erp/core/widgets/address_parts_fields.dart';
import 'package:core_erp/core/domain/address_parts.dart';
import 'package:core_erp/core/widgets/enter_chain_scope.dart';
import 'package:flutter/material.dart';
import 'package:core_erp/core/media/paper_image.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/services/generic_asset_service.dart';
import '../../../../core/widgets/export_preview_dialog.dart';

import '../../../../core/domain/delete_all.dart';
import '../../../../core/widgets/delete_all_flow.dart';
import '../../../../core/services/party_import_service.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/party_import_dialog.dart';
import '../../../auth/presentation/widgets/track_panel.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/widgets/soft_master_data.dart';
import '../../../../core/widgets/soft_primitives.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../die_makers/domain/die_maker.dart';
import '../../../die_makers/presentation/providers/die_makers_provider.dart';
import '../../../die_makers/presentation/screens/die_maker_editor.dart';
import '../../domain/vendor_definition.dart';
import '../../domain/vendor_group.dart';
import '../../domain/vendor_inputs.dart';
import '../providers/vendors_provider.dart';
import '../widgets/vendor_group_dialog.dart';

class VendorsScreen extends StatefulWidget {
  const VendorsScreen({super.key, this.suppliers = false});

  /// The Suppliers master (owner, 2026-12-23: "make a new masters called
  /// suppliers similar to vendors"; same companies, decided): the vendors
  /// ticked as raw material vendors, die makers left out. A supplier added
  /// here is a vendor with that tick on, so a company is kept once.
  final bool suppliers;

  /// Stays on the widget, not the state: the shell and shortcut handlers open
  /// the vendor editor without a VendorsScreen mounted. [asSupplier] words it
  /// as a supplier and ticks raw material on a new one.
  static Future<VendorDefinition?> openEditor(
    BuildContext context, {
    VendorDefinition? vendor,
    bool asSupplier = false,
  }) {
    return showErpFormDialog<VendorDefinition?>(
      context,
      // Wide and short, as the Machine dialog is (owner, 2026-12-01).
      maxWidth: 1180,
      maxHeight: 820,
      child: _VendorEditorSheet(vendor: vendor, asSupplier: asSupplier),
    );
  }

  /// The vendor editor for a host to embed rather than open as a dialog.
  static Widget editorPanel({
    required ValueChanged<VendorDefinition> onSaved,
    required VoidCallback onCancel,
    bool asSupplier = false,
  }) => _VendorEditorSheet(
    onSaved: onSaved,
    onCancel: onCancel,
    asSupplier: asSupplier,
  );

  @override
  State<VendorsScreen> createState() => _VendorsScreenState();
}

class _VendorsScreenState extends State<VendorsScreen> {
  static const _prefsKey = 'vendors_grid_view';
  bool _isGridView = false;

  /// The die makers, shown here as vendors (owner, 2026-12-02: "die made by
  /// from onboarding will be a vendor. so once that entry is made, show that
  /// entry as vendor in vendors tab"). Null for a host without the master.
  DieMakersProvider? _dieMakers;

  @override
  void initState() {
    super.initState();
    _restoreGridView();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        _dieMakers = Provider.of<DieMakersProvider>(context, listen: false);
      } on ProviderNotFoundException {
        _dieMakers = null;
      }
      _dieMakers?.ensureLoaded();
    });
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
    final suppliers = widget.suppliers;
    return Consumer<VendorsProvider>(
      builder: (context, vendors, _) {
        if (vendors.isLoading && vendors.vendors.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
        final shown = suppliers
            ? [
                for (final v in vendors.filteredVendors)
                  if (v.suppliesRawMaterial) v,
              ]
            : vendors.filteredVendors;
        return FocusableActionDetector(
          autofocus: true,
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.keyP, control: true):
                PrintIntent(),
            SingleActivator(LogicalKeyboardKey.keyP, meta: true): PrintIntent(),
          },
          actions: {
            PrintIntent: CallbackAction<PrintIntent>(
              onInvoke: (intent) {
                final data = shown
                    .map(
                      (v) => {
                        'id': v.id,
                        'name': v.name,
                        'alias': v.alias,
                        'gst_number': v.gstNumber,
                        'address': v.address,
                        'contact_name': v.contactName,
                        'phone': v.phone,
                        'email': v.email,
                        'status': 'Active',
                      },
                    )
                    .toList();
                ExportPreviewDialog.show(
                  context,
                  title: suppliers ? 'Suppliers' : 'Vendors',
                  data: data,
                );
                return null;
              },
            ),
          },
          child: SoftMasterDataPage(
            title: suppliers ? 'Suppliers' : 'Vendors',
            subtitle: suppliers
                ? 'The vendors who supply raw material'
                : 'Manage inbound supplier records used by reception challans and purchasing references.',
            action: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Drawn disabled, not hidden, when there is nothing to delete.
                // Not on Suppliers: it deletes every vendor.
                if (!suppliers)
                  AppButton(
                    key: const ValueKey<String>('vendors-delete-all'),
                    label: 'Delete all',
                    icon: Icons.delete_sweep_outlined,
                    variant: AppButtonVariant.secondary,
                    onPressed: vendors.vendors.isEmpty || vendors.isSaving
                        ? null
                        : () => runDeleteAllFlow(
                            context,
                            plural: 'vendors',
                            count: vendors.vendors.length,
                            phrase: kDeleteAllVendorsPhrase,
                            deleteAll: vendors.deleteAll,
                            errorMessage: () => vendors.errorMessage,
                          ),
                  ),
                if (!suppliers) const SizedBox(width: 10),
                AppButton(
                  label: 'Import from Excel',
                  icon: Icons.table_view_outlined,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => _openImport(context, asSupplier: suppliers),
                ),
                if (vendors.supportsGroups) ...[
                  const SizedBox(width: 10),
                  AppButton(
                    key: const ValueKey<String>('vendors-new-group'),
                    label: 'New Group',
                    icon: Icons.create_new_folder_outlined,
                    variant: AppButtonVariant.secondary,
                    onPressed: () => VendorGroupDialog.open(context),
                  ),
                ],
                const SizedBox(width: 10),
                AppButton(
                  key: ValueKey<String>(
                    suppliers ? 'suppliers-add' : 'vendors-add',
                  ),
                  label: suppliers ? 'Add Supplier' : 'Add Vendor',
                  icon: Icons.add,
                  isLoading: vendors.isSaving,
                  onPressed: () =>
                      VendorsScreen.openEditor(context, asSupplier: suppliers),
                ),
              ],
            ),
            toolbar: _VendorsToolbar(
              isGridView: _isGridView,
              onToggleView: () => _setGridView(!_isGridView),
            ),
            messages: [
              if (vendors.errorMessage != null)
                _MessageBanner(message: vendors.errorMessage!, isError: true),
            ],
            // Die makers are vendors, not material suppliers.
            body: _dieMakers == null || suppliers
                ? _sections(vendors, shown, const [])
                : ChangeNotifierProvider<DieMakersProvider>.value(
                    value: _dieMakers!,
                    child: Consumer<DieMakersProvider>(
                      builder: (context, makers, _) =>
                          _sections(vendors, shown, makers.dieMakers),
                    ),
                  ),
          ),
        );
      },
    );
  }

  Widget _sections(
    VendorsProvider vendors,
    List<VendorDefinition> shown,
    List<DieMaker> dieMakers,
  ) {
    final query = vendors.searchQuery.trim().toLowerCase();
    final makers = [
      for (final m in dieMakers)
        if (!m.isArchived &&
            (query.isEmpty || m.searchText.toLowerCase().contains(query)))
          m,
    ];
    if (shown.isEmpty && makers.isEmpty && widget.suppliers) {
      return const AppEmptyState(
        title: 'No suppliers found',
        message: 'Add a supplier, or tick Raw material vendor on a vendor.',
        icon: Icons.inventory_2_outlined,
      );
    }
    if (shown.isEmpty && makers.isEmpty) {
      return const AppEmptyState(
        title: 'No vendors found',
        message:
            'Add your first vendor so reception challans can point to a real inbound source.',
        icon: Icons.local_shipping_outlined,
      );
    }
    return _VendorSections(
      vendors: shown,
      groups: vendors.groups,
      dieMakers: makers,
      isGridView: _isGridView,
      suppliers: widget.suppliers,
    );
  }

  /// Bulk-create vendors from the Excel template. Rows go through the same
  /// provider call as the form, so validation and permissions are identical.
  static Future<void> _openImport(
    BuildContext context, {
    bool asSupplier = false,
  }) async {
    final provider = context.read<VendorsProvider>();
    await PartyImportDialog.open(
      context,
      kind: PartyKind.vendor,
      onProblems: importProblemsReporter(context, kind: 'vendors'),
      existingNames: provider.vendors
          .map((vendor) => vendor.name)
          .toList(growable: false),
      onImportRow: (values) async {
        final created = await provider.createVendor(
          CreateVendorInput(
            name: values['name'] ?? '',
            alias: values['alias'] ?? '',
            gstNumber: values['gstNumber'] ?? '',
            address: values['address'] ?? '',
            addressParts: importedAddressParts(values),
            contactName: values['contactName'] ?? '',
            phone: values['phone'] ?? '',
            email: values['email'] ?? '',
            suppliesRawMaterial: asSupplier,
          ),
        );
        return created == null
            ? (provider.errorMessage ?? 'Could not be saved.')
            : null;
      },
    );
  }
}

class _VendorsToolbar extends StatelessWidget {
  const _VendorsToolbar({required this.isGridView, required this.onToggleView});

  final bool isGridView;
  final VoidCallback onToggleView;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<VendorsProvider>();
    final isDesktop = MediaQuery.of(context).size.width >= 900;
    return SoftMasterToolbar(
      children: [
        if (!isDesktop)
          SoftMasterSearchField(
            hintText: 'Search vendors, contact, phone, GST, or address',
            onChanged: provider.setSearchQuery,
          ),
        SoftViewToggleButton(isGridView: isGridView, onTap: onToggleView),
      ],
    );
  }
}

/// The Vendors page as the Units page is: a band per group, foldable, with
/// the rows (or cards) under it. Two bands are derived, not groups: DIE
/// MAKERS (the die_makers master) and RAW MATERIAL (vendors ticked as such
/// that are in no group). Then the shop's own groups, then UNGROUPED.
class _VendorSections extends StatefulWidget {
  const _VendorSections({
    required this.vendors,
    required this.groups,
    required this.dieMakers,
    required this.isGridView,
    this.suppliers = false,
  });

  final List<VendorDefinition> vendors;
  final List<VendorGroup> groups;
  final List<DieMaker> dieMakers;
  final bool isGridView;

  /// On Suppliers: every row is one, so the band of those in no group is
  /// SUPPLIERS, a group none of them is in is left out, and Delete says the
  /// company goes from Vendors too.
  final bool suppliers;

  @override
  State<_VendorSections> createState() => _VendorSectionsState();
}

class _VendorSectionsState extends State<_VendorSections> {
  final Set<String> _collapsed = {};

  @override
  Widget build(BuildContext context) {
    final sections = <_Section>[];
    if (widget.dieMakers.isNotEmpty) {
      sections.add(
        _Section(
          key: 'die-makers',
          title: 'Die makers',
          count: widget.dieMakers.length,
          rows: [for (final m in widget.dieMakers) _DieMakerRow(maker: m)],
          cards: [for (final m in widget.dieMakers) _dieMakerCard(context, m)],
        ),
      );
    }
    final raw = [
      for (final v in widget.vendors)
        if (v.vendorGroupId == null && v.suppliesRawMaterial) v,
    ];
    if (raw.isNotEmpty) {
      sections.add(
        _vendorSection(
          'raw-material',
          widget.suppliers ? 'Suppliers' : 'Raw material vendors',
          raw,
        ),
      );
    }
    for (final group in widget.groups) {
      final members = [
        for (final v in widget.vendors)
          if (v.vendorGroupId == group.id) v,
      ];
      if (widget.suppliers && members.isEmpty) continue;
      sections.add(
        _vendorSection('group-${group.id}', group.name, members, group: group),
      );
    }
    final rest = [
      for (final v in widget.vendors)
        if (v.vendorGroupId == null && !v.suppliesRawMaterial) v,
    ];
    if (rest.isNotEmpty || (sections.isEmpty && !widget.suppliers)) {
      sections.add(_vendorSection('ungrouped', 'Ungrouped', rest));
    }

    return ListView(
      children: [
        for (final section in sections)
          _SectionBand(
            section: section,
            collapsed: _collapsed.contains(section.key),
            isGridView: widget.isGridView,
            onToggle: () => setState(() {
              if (!_collapsed.remove(section.key)) _collapsed.add(section.key);
            }),
          ),
      ],
    );
  }

  _Section _vendorSection(
    String key,
    String title,
    List<VendorDefinition> members, {
    VendorGroup? group,
  }) => _Section(
    key: key,
    title: title,
    count: members.length,
    group: group,
    rows: [
      for (final v in members)
        _VendorRow(vendor: v, supplier: widget.suppliers),
    ],
    cards: [for (final v in members) _vendorCard(context, v)],
  );

  Widget _vendorCard(BuildContext context, VendorDefinition vendor) =>
      SoftEntityCard(
        title: vendor.name,
        subtitle: vendor.alias.trim().isEmpty
            ? vendor.contactName
            : vendor.alias,
        photoUrl: vendor.photoUrl.isNotEmpty ? vendor.photoUrl : vendor.logoUrl,
        fallbackIcon: Icons.local_shipping_outlined,
        onTap: () => VendorsScreen.openEditor(
          context,
          vendor: vendor,
          asSupplier: widget.suppliers,
        ),
        details: [
          SoftEntityDetail(
            icon: Icons.badge_outlined,
            label: 'GST',
            value: vendor.gstNumber,
          ),
          SoftEntityDetail(
            icon: Icons.person_outline,
            label: 'Contact',
            value: vendor.contactName,
          ),
          SoftEntityDetail(
            icon: Icons.call_outlined,
            label: 'Phone',
            value: vendor.phone,
          ),
          SoftEntityDetail(
            icon: Icons.mail_outline,
            label: 'Email',
            value: vendor.email,
          ),
          SoftEntityDetail(
            icon: Icons.place_outlined,
            label: 'Address',
            value: vendor.address,
          ),
        ],
      );

  static Widget _dieMakerCard(BuildContext context, DieMaker maker) =>
      SoftEntityCard(
        title: maker.name,
        subtitle: maker.alias.trim().isEmpty ? maker.contactName : maker.alias,
        photoUrl: maker.photoUrl.isNotEmpty ? maker.photoUrl : maker.logoUrl,
        fallbackIcon: Icons.handyman_outlined,
        onTap: () => DieMakerEditor.open(context, dieMaker: maker),
        details: [
          SoftEntityDetail(
            icon: Icons.badge_outlined,
            label: 'GST',
            value: maker.gstNumber,
          ),
          SoftEntityDetail(
            icon: Icons.person_outline,
            label: 'Contact',
            value: maker.contactName,
          ),
          SoftEntityDetail(
            icon: Icons.call_outlined,
            label: 'Phone',
            value: maker.phone,
          ),
          SoftEntityDetail(
            icon: Icons.mail_outline,
            label: 'Email',
            value: maker.email,
          ),
          SoftEntityDetail(
            icon: Icons.place_outlined,
            label: 'Address',
            value: maker.address,
          ),
        ],
      );
}

class _Section {
  const _Section({
    required this.key,
    required this.title,
    required this.count,
    required this.rows,
    required this.cards,
    this.group,
  });

  final String key;
  final String title;
  final int count;
  final List<Widget> rows;
  final List<Widget> cards;

  /// Set for one of the shop's own groups: it can be edited and deleted.
  final VendorGroup? group;
}

class _SectionBand extends StatelessWidget {
  const _SectionBand({
    required this.section,
    required this.collapsed,
    required this.isGridView,
    required this.onToggle,
  });

  final _Section section;
  final bool collapsed;
  final bool isGridView;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final group = section.group;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: ValueKey<String>('vendor-section-${section.key}'),
              onTap: onToggle,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: SoftErpTheme.accentSurface.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      collapsed
                          ? Icons.folder_rounded
                          : Icons.folder_open_rounded,
                      size: 18,
                      color: SoftErpTheme.accentInk,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      section.title,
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
                        border: Border.all(
                          color: SoftErpTheme.adapt(const Color(0xFFE2E8F0)),
                        ),
                      ),
                      child: Text(
                        '${section.count} vendor${section.count == 1 ? '' : 's'}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (group != null) ...[
                      IconButton(
                        key: ValueKey<String>('vendor-group-edit-${group.id}'),
                        tooltip: 'Edit group',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        onPressed: () =>
                            VendorGroupDialog.open(context, group: group),
                      ),
                      IconButton(
                        key: ValueKey<String>(
                          'vendor-group-delete-${group.id}',
                        ),
                        tooltip: 'Delete group (its vendors stay)',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                        ),
                        onPressed: () async {
                          final ok = await showConfirmDialog(
                            context,
                            title: 'Delete group "${group.name}"?',
                            message:
                                'The ${section.count} vendor${section.count == 1 ? '' : 's'} in it stay, ungrouped.',
                          );
                          if (!ok || !context.mounted) return;
                          final error = await context
                              .read<VendorsProvider>()
                              .deleteGroup(group.id);
                          if (error != null)
                            showGlobalToast(error, kind: AppToastKind.error);
                        },
                      ),
                    ],
                    Icon(
                      collapsed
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
            child: collapsed
                ? const SizedBox(width: double.infinity, height: 0)
                : Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: section.rows.isEmpty
                        ? Padding(
                            padding: EdgeInsets.symmetric(horizontal: 14),
                            child: Text(
                              'No vendors in this group yet — edit it to add some.',
                              style: TextStyle(
                                fontSize: 14,
                                color: SoftErpTheme.textSecondary,
                              ),
                            ),
                          )
                        : isGridView
                        ? Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              for (final card in section.cards)
                                SizedBox(width: 260, height: 252, child: card),
                            ],
                          )
                        : _rowsTable(section.rows),
                  ),
          ),
        ],
      ),
    );
  }

  static Widget _rowsTable(List<Widget> rows) => LayoutBuilder(
    builder: (context, constraints) {
      const minWidth = 1320.0;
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
              const SoftMasterHeaderStrip(columns: _vendorColumns),
              const SizedBox(height: 10),
              for (var i = 0; i < rows.length; i += 1) ...[
                rows[i],
                if (i < rows.length - 1) const SizedBox(height: 10),
              ],
            ],
          ),
        ),
      );
    },
  );
}

const _vendorColumns = [
  SoftTableColumn('Vendor', flex: 2),
  SoftTableColumn('Contact', flex: 2),
  SoftTableColumn('GST / Phone', flex: 2),
  SoftTableColumn('Email', flex: 2),
  SoftTableColumn('Address', flex: 3),
  SoftTableColumn('Status', flex: 1),
  SoftTableColumn('Actions', flex: 2),
];

/// A die maker on the Vendors page: the same columns, opened in its own
/// editor, since it is a die_makers record and not a vendors one.
class _DieMakerRow extends StatelessWidget {
  const _DieMakerRow({required this.maker});

  final DieMaker maker;

  @override
  Widget build(BuildContext context) {
    final gstPhone = [
      if (maker.gstNumber.isNotEmpty) maker.gstNumber,
      if (maker.phone.isNotEmpty) maker.phone,
    ];
    return SoftMasterRow(
      key: ValueKey<String>('vendor-die-maker-${maker.id}'),
      children: [
        Expanded(
          flex: 2,
          child: SoftInlineText(maker.displayLabel, weight: FontWeight.w700),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(
            maker.contactName.isEmpty ? '—' : maker.contactName,
          ),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(gstPhone.isEmpty ? '—' : gstPhone.join(' • ')),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(maker.email.isEmpty ? '—' : maker.email),
        ),
        Expanded(
          flex: 3,
          child: SoftInlineText(
            maker.address.isEmpty ? '—' : maker.address,
            maxLines: 2,
          ),
        ),
        Expanded(
          flex: 1,
          child: SoftStatusPill(
            label: 'Die maker',
            background: SoftErpTheme.infoBg,
            textColor: SoftErpTheme.infoText,
            borderColor: SoftErpTheme.borderStrong,
          ),
        ),
        Expanded(
          flex: 2,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SoftActionLink(
                label: 'Edit',
                onTap: () => DieMakerEditor.open(context, dieMaker: maker),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _VendorRow extends StatelessWidget {
  const _VendorRow({required this.vendor, this.supplier = false});

  final VendorDefinition vendor;

  /// Shown on Suppliers.
  final bool supplier;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<VendorsProvider>();
    return SoftMasterRow(
      children: [
        Expanded(
          flex: 2,
          child: SoftInlineText(vendor.displayLabel, weight: FontWeight.w700),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(
            vendor.contactName.isEmpty ? '—' : vendor.contactName,
          ),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(
            [
                  if (vendor.gstNumber.isNotEmpty) vendor.gstNumber,
                  if (vendor.phone.isNotEmpty) vendor.phone,
                ].isEmpty
                ? '—'
                : [
                    if (vendor.gstNumber.isNotEmpty) vendor.gstNumber,
                    if (vendor.phone.isNotEmpty) vendor.phone,
                  ].join(' • '),
          ),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(vendor.email.isEmpty ? '—' : vendor.email),
        ),
        Expanded(
          flex: 3,
          child: SoftInlineText(
            vendor.address.isEmpty ? '—' : vendor.address,
            maxLines: 2,
          ),
        ),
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
                label: 'Edit',
                onTap: () => VendorsScreen.openEditor(
                  context,
                  vendor: vendor,
                  asSupplier: supplier,
                ),
              ),
              SoftActionLink(
                label: 'Delete',
                onTap: provider.isSaving
                    ? null
                    : () async {
                        final ok = await showConfirmDialog(
                          context,
                          title: supplier
                              ? 'Delete supplier?'
                              : 'Delete vendor?',
                          message: supplier
                              ? 'Permanently delete "${vendor.name}"? It goes from Vendors too. You can restore it later from the Action Center.'
                              : 'Permanently delete "${vendor.name}"? You can restore it later from the Action Center.',
                        );
                        if (ok) provider.deleteVendor(vendor.id);
                      },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _VendorEditorSheet extends StatefulWidget {
  const _VendorEditorSheet({
    this.vendor,
    this.onSaved,
    this.onCancel,
    this.asSupplier = false,
  });

  final VendorDefinition? vendor;

  /// Opened from Suppliers: worded as a supplier; a new one is ticked as a
  /// raw material vendor.
  final bool asSupplier;

  /// Set when embedded: replaces popping with the saved vendor.
  final ValueChanged<VendorDefinition>? onSaved;

  /// Set when embedded: replaces closing.
  final VoidCallback? onCancel;

  @override
  State<_VendorEditorSheet> createState() => _VendorEditorSheetState();
}

class _VendorEditorSheetState extends State<_VendorEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _aliasController;
  late final TextEditingController _gstController;
  late final TextEditingController _addressController;
  late final TextEditingController _contactController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _logoUrlController;
  late final TextEditingController _photoUrlController;
  bool _isSaving = false;
  String? _localError;

  /// What the vendor is for (user, 2026-11-24): either, both, or — for a
  /// vendor from before the ticks — neither until someone says.
  late bool _rawMaterial;
  late bool _outsourcing;

  /// The vendor group it is filed under (2026-12-02); null for none.
  int? _groupId;

  /// Enter through the fields (Enter keeps, Enter again goes on); past the
  /// last, one more Enter saves.
  final GlobalKey<EnterChainScopeState> _chainKey = GlobalKey();
  bool _enterSaves = false;

  /// The address in its parts (owner, 2026-12-01: "do that address
  /// dissection across app").
  final AddressPartsControllers _addressParts = AddressPartsControllers();

  static final List<String> _chainFields = [
    'vendor-name-field',
    'vendor-alias-field',
    'vendor-gst-field',
    ...AddressPartsControllers.chainKeys('vendor'),
    'vendor-contact-field',
    'vendor-phone-field',
    'vendor-email-field',
  ];

  @override
  void initState() {
    super.initState();
    final vendor = widget.vendor;
    // The cursor starts in the first field, as the Machine dialog's does.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _chainKey.currentState?.focusFirst(),
    );
    _rawMaterial = vendor?.suppliesRawMaterial ?? widget.asSupplier;
    _outsourcing = vendor?.doesOutsourcing ?? false;
    _groupId = vendor?.vendorGroupId;
    _nameController = TextEditingController(text: vendor?.name ?? '');
    _aliasController = TextEditingController(text: vendor?.alias ?? '');
    _gstController = TextEditingController(text: vendor?.gstNumber ?? '');
    _addressController = TextEditingController(text: vendor?.address ?? '');
    _addressParts.load(
      vendor?.addressParts ?? AddressParts.empty,
      legacy: vendor?.address ?? '',
    );
    _contactController = TextEditingController(text: vendor?.contactName ?? '');
    _phoneController = TextEditingController(text: vendor?.phone ?? '');
    _emailController = TextEditingController(text: vendor?.email ?? '');
    _logoUrlController = TextEditingController(text: vendor?.logoUrl ?? '');
    _photoUrlController = TextEditingController(text: vendor?.photoUrl ?? '');
    for (final controller in [
      _nameController,
      _aliasController,
      _gstController,
      _addressController,
      _contactController,
      _phoneController,
      _emailController,
      _logoUrlController,
      _photoUrlController,
    ]) {
      controller.addListener(_handleChange);
    }
  }

  void _handleChange() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    for (final controller in [
      _nameController,
      _aliasController,
      _gstController,
      _addressController,
      _contactController,
      _phoneController,
      _emailController,
    ]) {
      controller.removeListener(_handleChange);
    }
    _nameController.dispose();
    _aliasController.dispose();
    _gstController.dispose();
    _addressController.dispose();
    _addressParts.dispose();
    _contactController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _logoUrlController.dispose();
    _photoUrlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<VendorsProvider>();
    final duplicate = provider.checkDuplicate(
      name: _nameController.text,
      gstNumber: _gstController.text,
      address: _addressParts.value.oneLine,
      excludeId: widget.vendor?.id,
    );
    final banner =
        _localError ??
        (provider.isSaving == false ? provider.errorMessage : null);
    // Horizontal and compact, as the Machine dialog is (owner, 2026-12-01:
    // "keep it horizontal with minimal space the way machine is efficient").
    final profile = FormCard(
      keyPrefix: 'vendor-section',
      title: 'Vendor Profile',
      caption: 'Who they are, and what they supply',
      icon: Icons.storefront_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FormFieldGrid(
            fields: [
              FormBox(
                fieldKey: const ValueKey<String>('vendor-name-field'),
                controller: _nameController,
                label: widget.asSupplier ? 'Supplier name' : 'Vendor name',
                required: true,
                textCapitalization: TextCapitalization.words,
              ),
              FormBox(
                fieldKey: const ValueKey<String>('vendor-alias-field'),
                controller: _aliasController,
                label: 'Alias',
              ),
              FormBox(
                fieldKey: const ValueKey<String>('vendor-gst-field'),
                controller: _gstController,
                label: 'GST number',
                textCapitalization: TextCapitalization.characters,
              ),
            ],
          ),
          const SizedBox(height: 4),
          // What the vendor is for (2026-11-24): one or both.
          Wrap(
            spacing: 24,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Supplies',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: FormCardColors.quiet,
                ),
              ),
              _kindTick(
                key: const ValueKey<String>('vendor_supplies_raw_material'),
                label: 'Raw material vendor',
                value: _rawMaterial,
                onChanged: (v) => setState(() => _rawMaterial = v),
              ),
              _kindTick(
                key: const ValueKey<String>('vendor_does_outsourcing'),
                label: 'Outsourcing vendor',
                value: _outsourcing,
                onChanged: (v) => setState(() => _outsourcing = v),
              ),
              // On the same line as the ticks: another row would push the
              // Contact card under the Save button on a 768-tall laptop.
              if (provider.supportsGroups)
                SizedBox(width: 280, child: _groupField(provider)),
            ],
          ),
          _VendorWarningText(warning: duplicate.warning),
        ],
      ),
    );
    final address = FormCard(
      keyPrefix: 'vendor-section',
      title: 'Address',
      caption: 'Billing or dispatch',
      icon: Icons.place_rounded,
      child: AddressPartsFields(
        controllers: _addressParts,
        keyPrefix: 'vendor',
      ),
    );
    final contact = FormCard(
      keyPrefix: 'vendor-section',
      title: 'Contact',
      caption: 'Who to call, for reception and purchasing',
      icon: Icons.person_rounded,
      child: FormFieldGrid(
        fields: [
          FormBox(
            fieldKey: const ValueKey<String>('vendor-contact-field'),
            controller: _contactController,
            label: 'Contact name',
            textCapitalization: TextCapitalization.words,
          ),
          FormBox(
            fieldKey: const ValueKey<String>('vendor-phone-field'),
            controller: _phoneController,
            label: 'Phone',
            keyboardType: TextInputType.phone,
          ),
          FormBox(
            fieldKey: const ValueKey<String>('vendor-email-field'),
            controller: _emailController,
            label: 'Email',
            keyboardType: TextInputType.emailAddress,
          ),
        ],
      ),
    );
    final photos = FormCard(
      keyPrefix: 'vendor-section',
      title: 'Photos',
      caption: 'Logo and contact photo',
      icon: Icons.photo_camera_rounded,
      fill: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _VendorImagePickerField(
              controller: _logoUrlController,
              label: 'Logo',
              hintText: 'Paste logo image URL…',
              placeholderIcon: Icons.storefront_outlined,
              compact: true,
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _VendorImagePickerField(
              controller: _photoUrlController,
              label: 'Vendor Photo',
              hintText: 'Paste contact photo URL…',
              placeholderIcon: Icons.person_outline,
              compact: true,
            ),
          ),
        ],
      ),
    );
    return Form(
      key: _formKey,
      child: ErpFormScaffold(
        title: widget.asSupplier
            ? (widget.vendor == null ? 'Supplier' : 'Edit Supplier')
            : (widget.vendor == null ? 'Vendor' : 'Edit Vendor'),
        onClose: widget.onCancel,
        errorBanner: banner == null
            ? null
            : ErpFormMessageBanner(message: banner, isError: true),
        body: EnterChainScope(
          key: _chainKey,
          fieldKeys: () => _chainFields,
          inReadingOrder: true,
          onEnd: () {
            if (_enterSaves) {
              _save();
              return;
            }
            setState(() => _enterSaves = true);
            _chainKey.currentState?.hold();
          },
          onHoldChanged: (holding) {
            if (!holding && _enterSaves) setState(() => _enterSaves = false);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FormColumns(main: [profile, address, contact], side: photos),
              if (widget.vendor != null) ...[
                const SizedBox(height: 12),
                FormCard(
                  keyPrefix: 'vendor-section',
                  title: 'Track',
                  icon: Icons.history_rounded,
                  child: TrackPanel.entity(
                    entityType: 'vendors',
                    entityId: '${widget.vendor!.id}',
                    showHeader: false,
                  ),
                ),
              ],
            ],
          ),
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_enterSaves)
              Text(
                'Enter again saves',
                key: ValueKey<String>('vendor-enter-saves'),
                style: TextStyle(fontSize: 14, color: FormCardColors.quiet),
              ),
            AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.secondary,
              onPressed:
                  widget.onCancel ?? () => Navigator.of(context).maybePop(),
            ),
            if (widget.vendor != null)
              AppButton(
                label: 'Delete',
                variant: AppButtonVariant.secondary,
                isLoading: provider.isSaving,
                onPressed: () async {
                  final ok = await showConfirmDialog(
                    context,
                    title: 'Delete vendor?',
                    message:
                        'Permanently delete this vendor? You can restore it later from the Action Center.',
                  );
                  if (!ok) return;
                  await provider.deleteVendor(widget.vendor!.id);
                  if (!context.mounted) return;
                  if (provider.errorMessage != null) {
                    showGlobalToast(
                      provider.errorMessage!,
                      kind: AppToastKind.error,
                    );
                    return;
                  }
                  Navigator.of(context).pop(null);
                },
              ),
            AppButton(
              label: widget.vendor != null
                  ? 'Save Changes'
                  : (widget.asSupplier ? 'Create Supplier' : 'Create Vendor'),
              icon: Icons.save_outlined,
              isLoading: _isSaving || provider.isSaving,
              onPressed: _save,
            ),
          ],
        ),
      ),
    );
  }

  /// Which group it is filed under. Typing a new name makes the group.
  Widget _groupField(VendorsProvider provider) {
    final groups = provider.groups;
    return SearchableSelectField<int>(
      key: const ValueKey<String>('vendor-group-field'),
      value: groups.any((g) => g.id == _groupId) ? _groupId : 0,
      fieldEnabled: !_isSaving,
      dialogTitle: 'Vendor group',
      searchHintText: 'Search or add a group',
      emptyText: 'No groups yet — type a name to make one',
      options: [
        // 0 = none: the select has no clear of its own.
        const SearchableSelectOption<int>(value: 0, label: 'None'),
        for (final g in groups)
          SearchableSelectOption<int>(value: g.id, label: g.name),
      ],
      decoration: InputDecoration(
        isDense: true,
        labelText: 'Group',
        hintText: 'None',
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
        ),
      ),
      canCreateOption: (query, options) =>
          query.trim().isNotEmpty &&
          !options.any(
            (o) => o.label.toLowerCase() == query.trim().toLowerCase(),
          ),
      createOptionLabelBuilder: (query) => 'New group "${query.trim()}"',
      onCreateOption: (query) async {
        final made = await provider.createGroup(query);
        if (made == null) return null;
        if (mounted) setState(() => _groupId = made.id);
        return SearchableSelectOption<int>(value: made.id, label: made.name);
      },
      onChanged: (id) => setState(() => _groupId = id == 0 ? null : id),
    );
  }

  /// A tick and its words, the words clickable too.
  Widget _kindTick({
    required Key key,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(6),
      onTap: _isSaving ? null : () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Checkbox(
              value: value,
              onChanged: _isSaving ? null : (v) => onChanged(v ?? false),
            ),
            Text(
              label,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    final provider = context.read<VendorsProvider>();
    final duplicate = provider.checkDuplicate(
      name: _nameController.text,
      gstNumber: _gstController.text,
      address: _addressParts.value.oneLine,
      excludeId: widget.vendor?.id,
    );
    if (duplicate.blockingDuplicate) {
      setState(() {
        _localError =
            'A vendor with the same name, or the same GST number at the same address, already exists.';
      });
      return;
    }
    setState(() {
      _localError = null;
      _isSaving = true;
    });

    try {
      final saved = widget.vendor == null
          ? await provider.createVendor(
              CreateVendorInput(
                name: _nameController.text,
                alias: _aliasController.text,
                gstNumber: _gstController.text,
                address: _addressParts.value.oneLine,
                addressParts: _addressParts.value,
                contactName: _contactController.text,
                phone: _phoneController.text,
                email: _emailController.text,
                logoUrl: _logoUrlController.text,
                photoUrl: _photoUrlController.text,
                suppliesRawMaterial: _rawMaterial,
                doesOutsourcing: _outsourcing,
                vendorGroupId: _groupId,
              ),
            )
          : await provider.updateVendor(
              UpdateVendorInput(
                id: widget.vendor!.id,
                name: _nameController.text,
                alias: _aliasController.text,
                gstNumber: _gstController.text,
                address: _addressParts.value.oneLine,
                addressParts: _addressParts.value,
                contactName: _contactController.text,
                phone: _phoneController.text,
                email: _emailController.text,
                logoUrl: _logoUrlController.text,
                photoUrl: _photoUrlController.text,
                suppliesRawMaterial: _rawMaterial,
                doesOutsourcing: _outsourcing,
                vendorGroupId: _groupId,
                sendsGroup: true,
              ),
            );
      if (saved != null && mounted && provider.errorMessage == null) {
        showAppToast(
          context,
          widget.vendor == null ? 'Vendor created' : 'Vendor saved',
          kind: AppToastKind.success,
        );
        final onSaved = widget.onSaved;
        if (onSaved != null) {
          onSaved(saved);
        } else {
          Navigator.of(context).pop(saved);
        }
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }
}

class _VendorWarningText extends StatelessWidget {
  const _VendorWarningText({required this.warning});

  final VendorDuplicateWarning warning;

  @override
  Widget build(BuildContext context) {
    final message = switch (warning) {
      VendorDuplicateWarning.none => null,
      VendorDuplicateWarning.nameOnly =>
        'A vendor with this name already exists.',
      VendorDuplicateWarning.gstOnly =>
        'A vendor with this GST number at this address already exists.',
      VendorDuplicateWarning.nameAndGst =>
        'A vendor with this exact identity already exists.',
    };
    if (message == null) {
      return const SizedBox.shrink();
    }
    return Text(
      message,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: SoftErpTheme.adapt(const Color(0xFFB91C1C)),
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _MessageBanner extends StatelessWidget {
  const _MessageBanner({required this.message, required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    return ErpFormMessageBanner(message: message, isError: isError);
  }
}

class _VendorImagePickerField extends StatefulWidget {
  const _VendorImagePickerField({
    required this.controller,
    required this.label,
    required this.hintText,
    required this.placeholderIcon,
    this.compact = false,
  });

  final TextEditingController controller;
  final String label;
  final String hintText;
  final IconData placeholderIcon;

  /// The side-column tile: the picture big, click to upload (the horizontal
  /// dialog, 2026-12-01). Off: preview, URL box and Upload in a row.
  final bool compact;

  /// The record's save goes by the queue, so the picture does too: saved on
  /// this computer at once and sent with the save (doc 18, Files). Off for
  /// a record still saved straight to the server. Vendors' saves all are.
  bool get queued => true;

  @override
  State<_VendorImagePickerField> createState() =>
      _VendorImagePickerFieldState();
}

class _VendorImagePickerFieldState extends State<_VendorImagePickerField> {
  bool _isUploading = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_rebuild);
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  String _contentTypeFromExtension(String fileName) {
    final ext = fileName.split('.').last.toLowerCase();
    switch (ext) {
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      default:
        return 'application/octet-stream';
    }
  }

  Future<void> _pickAndUploadImage() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Images',
          mimeTypes: ['image/png', 'image/jpeg', 'image/webp'],
          extensions: ['png', 'jpg', 'jpeg', 'webp'],
        ),
      ],
    );
    if (file == null || !mounted) {
      return;
    }

    setState(() => _isUploading = true);
    final service = GenericAssetService.resolve(context);

    try {
      final bytes = await file.readAsBytes();
      final digest = sha256.convert(bytes).toString();
      final contentType =
          file.mimeType ??
          lookupMimeType(file.name, headerBytes: bytes.take(24).toList()) ??
          _contentTypeFromExtension(file.name);

      if (widget.queued) {
        final local = await service.queueUpload(
          bytes: bytes,
          fileName: file.name,
          contentType: contentType,
          label: widget.label,
        );
        if (local != null) {
          widget.controller.text = local;
          showAppSnack(
            const SnackBar(
              content: Text(
                'Picture saved on this computer — it goes to the server with the save.',
              ),
            ),
          );
          return;
        }
      }

      final intent = await service.createUploadIntent(
        GenericAssetUploadIntentInput(
          fileName: file.name,
          contentType: contentType,
          sizeBytes: bytes.length,
          sha256: digest,
        ),
      );

      if (intent.uploadUrl.host != 'mock.local') {
        final response = await http.put(
          intent.uploadUrl,
          headers: intent.headers,
          body: bytes,
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw Exception(
            'Image upload failed with status ${response.statusCode}.',
          );
        }
      }

      if (intent.readUrl == null) {
        throw Exception('Failed to get read URL from intent.');
      }

      widget.controller.text = intent.readUrl!;
      showAppSnack(
        const SnackBar(content: Text('Image uploaded successfully.')),
      );
    } catch (error) {
      showAppSnack(SnackBar(content: Text('Image upload failed: $error')));
    } finally {
      if (mounted) {
        setState(() => _isUploading = false);
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_rebuild);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.compact) {
      return FormPhotoTile(
        label: widget.label,
        url: widget.controller.text.trim(),
        placeholderIcon: widget.placeholderIcon,
        isUploading: _isUploading,
        onUpload: _pickAndUploadImage,
        onClear: widget.controller.clear,
      );
    }
    final url = widget.controller.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.label,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Image preview
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: SoftErpTheme.adaptFill(const Color(0xFFF1F5F9)),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: SoftErpTheme.adapt(const Color(0xFFE2E8F0)),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: url.isNotEmpty
                  ? PaperImage(
                      url: url,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => Icon(
                        widget.placeholderIcon,
                        color: SoftErpTheme.textMuted,
                        size: 32,
                      ),
                    )
                  : Icon(
                      widget.placeholderIcon,
                      color: SoftErpTheme.textMuted,
                      size: 32,
                    ),
            ),
            const SizedBox(width: 12),
            // URL Input and Upload button
            Expanded(
              child: TextFormField(
                controller: widget.controller,
                decoration: InputDecoration(
                  hintText: widget.hintText,
                  helperText: 'Paste an image URL to preview',
                  filled: true,
                  fillColor: SoftErpTheme.adaptFill(const Color(0xFFF9FAFB)),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(
                      color: SoftErpTheme.adapt(const Color(0xFFD7DBE7)),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(
                      color: SoftErpTheme.adapt(const Color(0xFFD7DBE7)),
                    ),
                  ),
                  suffixIcon: url.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () => widget.controller.clear(),
                        )
                      : null,
                ),
              ),
            ),
            const SizedBox(width: 8),
            AppButton(
              label: 'Upload',
              icon: Icons.upload_file,
              variant: AppButtonVariant.secondary,
              isLoading: _isUploading,
              onPressed: _pickAndUploadImage,
            ),
          ],
        ),
      ],
    );
  }
}
