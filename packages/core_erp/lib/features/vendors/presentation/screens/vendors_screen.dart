import 'package:core_erp/core/widgets/form_card.dart';
import 'package:core_erp/core/widgets/address_parts_fields.dart';
import 'package:core_erp/core/domain/address_parts.dart';
import 'package:core_erp/core/widgets/enter_chain_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/services/generic_asset_service.dart';
import '../../../../core/widgets/export_preview_dialog.dart';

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
import '../../domain/vendor_definition.dart';
import '../../domain/vendor_inputs.dart';
import '../providers/vendors_provider.dart';

class VendorsScreen extends StatefulWidget {
  const VendorsScreen({super.key});

  /// Stays on the widget, not the state: the shell and shortcut handlers open
  /// the vendor editor without a VendorsScreen mounted.
  static Future<VendorDefinition?> openEditor(
    BuildContext context, {
    VendorDefinition? vendor,
  }) {
    return showErpFormDialog<VendorDefinition?>(
      context,
      // Wide and short, as the Machine dialog is (owner, 2026-12-01).
      maxWidth: 1180,
      maxHeight: 820,
      child: _VendorEditorSheet(vendor: vendor),
    );
  }

  /// The vendor editor for a host to embed rather than open as a dialog.
  static Widget editorPanel({
    required ValueChanged<VendorDefinition> onSaved,
    required VoidCallback onCancel,
  }) => _VendorEditorSheet(onSaved: onSaved, onCancel: onCancel);

  @override
  State<VendorsScreen> createState() => _VendorsScreenState();
}

class _VendorsScreenState extends State<VendorsScreen> {
  static const _prefsKey = 'vendors_grid_view';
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
    return Consumer<VendorsProvider>(
      builder: (context, vendors, _) {
        if (vendors.isLoading && vendors.vendors.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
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
                final data = vendors.filteredVendors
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
                ExportPreviewDialog.show(context, title: 'Vendors', data: data);
                return null;
              },
            ),
          },
          child: SoftMasterDataPage(
            title: 'Vendors',
            subtitle:
                'Manage inbound supplier records used by reception challans and purchasing references.',
            action: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppButton(
                  label: 'Import from Excel',
                  icon: Icons.table_view_outlined,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => _openImport(context),
                ),
                const SizedBox(width: 10),
                AppButton(
                  label: 'Add Vendor',
                  icon: Icons.add,
                  isLoading: vendors.isSaving,
                  onPressed: () => _openEditor(context),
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
            body: vendors.filteredVendors.isEmpty
                ? const AppEmptyState(
                    title: 'No vendors found',
                    message:
                        'Add your first vendor so reception challans can point to a real inbound source.',
                    icon: Icons.local_shipping_outlined,
                  )
                : _isGridView
                ? _VendorsCardGrid(vendors: vendors.filteredVendors)
                : _VendorsTable(vendors: vendors.filteredVendors),
          ),
        );
      },
    );
  }

  static Future<VendorDefinition?> _openEditor(
    BuildContext context, {
    VendorDefinition? vendor,
  }) => VendorsScreen.openEditor(context, vendor: vendor);

  /// Bulk-create vendors from the Excel template. Rows go through the same
  /// provider call as the form, so validation and permissions are identical.
  static Future<void> _openImport(BuildContext context) async {
    final provider = context.read<VendorsProvider>();
    await PartyImportDialog.open(
      context,
      kind: PartyKind.vendor,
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
            contactName: values['contactName'] ?? '',
            phone: values['phone'] ?? '',
            email: values['email'] ?? '',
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
            hintText: 'Search vendor, contact, GST, or address',
            onChanged: provider.setSearchQuery,
          ),
        SoftViewToggleButton(isGridView: isGridView, onTap: onToggleView),
      ],
    );
  }
}

class _VendorsCardGrid extends StatelessWidget {
  const _VendorsCardGrid({required this.vendors});

  final List<VendorDefinition> vendors;

  @override
  Widget build(BuildContext context) {
    return SoftEntityCardGrid(
      itemCount: vendors.length,
      itemBuilder: (context, index) {
        final vendor = vendors[index];
        return SoftEntityCard(
          title: vendor.name,
          subtitle: vendor.alias.trim().isEmpty
              ? vendor.contactName
              : vendor.alias,
          photoUrl: vendor.photoUrl.isNotEmpty
              ? vendor.photoUrl
              : vendor.logoUrl,
          fallbackIcon: Icons.local_shipping_outlined,
          onTap: () => VendorsScreen.openEditor(context, vendor: vendor),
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
      },
    );
  }
}

class _VendorsTable extends StatelessWidget {
  const _VendorsTable({required this.vendors});

  final List<VendorDefinition> vendors;

  @override
  Widget build(BuildContext context) {
    return SoftMasterTable(
      minWidth: 1320,
      columns: const [
        SoftTableColumn('Vendor', flex: 2),
        SoftTableColumn('Contact', flex: 2),
        SoftTableColumn('GST / Phone', flex: 2),
        SoftTableColumn('Email', flex: 2),
        SoftTableColumn('Address', flex: 3),
        SoftTableColumn('Status', flex: 1),
        SoftTableColumn('Actions', flex: 2),
      ],
      itemCount: vendors.length,
      rowBuilder: (context, index) => _VendorRow(vendor: vendors[index]),
    );
  }
}

class _VendorRow extends StatelessWidget {
  const _VendorRow({required this.vendor});

  final VendorDefinition vendor;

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
            background: const Color(0xFFECFDF5),
            textColor: const Color(0xFF0F766E),
            borderColor: const Color(0xFFBFEAD8),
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
                onTap: () => VendorsScreen.openEditor(context, vendor: vendor),
              ),
              SoftActionLink(
                label: 'Delete',
                onTap: provider.isSaving
                    ? null
                    : () async {
                        final ok = await showConfirmDialog(
                          context,
                          title: 'Delete vendor?',
                          message:
                              'Permanently delete "${vendor.name}"? You can restore it later from the Action Center.',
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
  const _VendorEditorSheet({this.vendor, this.onSaved, this.onCancel});

  final VendorDefinition? vendor;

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
    _rawMaterial = vendor?.suppliesRawMaterial ?? false;
    _outsourcing = vendor?.doesOutsourcing ?? false;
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
                label: 'Vendor name',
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
              const Text(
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
      child: AddressPartsFields(controllers: _addressParts, keyPrefix: 'vendor'),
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
        title: widget.vendor == null ? 'Vendor' : 'Edit Vendor',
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
              const Text(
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
              label: widget.vendor == null ? 'Create Vendor' : 'Save Changes',
              icon: Icons.save_outlined,
              isLoading: _isSaving || provider.isSaving,
              onPressed: _save,
            ),
          ],
        ),
      ),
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
      excludeId: widget.vendor?.id,
    );
    if (duplicate.blockingDuplicate) {
      setState(() {
        _localError =
            'A vendor with the same name or GST number already exists.';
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
        'A vendor with this GST number already exists.',
      VendorDuplicateWarning.nameAndGst =>
        'A vendor with this exact identity already exists.',
    };
    if (message == null) {
      return const SizedBox.shrink();
    }
    return Text(
      message,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: const Color(0xFFB91C1C),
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
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              clipBehavior: Clip.antiAlias,
              child: url.isNotEmpty
                  ? Image.network(
                      url,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => Icon(
                        widget.placeholderIcon,
                        color: const Color(0xFF94A3B8),
                        size: 32,
                      ),
                    )
                  : Icon(
                      widget.placeholderIcon,
                      color: const Color(0xFF94A3B8),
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
                  fillColor: const Color(0xFFF9FAFB),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: Color(0xFFD7DBE7)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: Color(0xFFD7DBE7)),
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
