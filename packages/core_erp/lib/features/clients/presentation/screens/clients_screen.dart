import 'package:core_erp/core/widgets/form_card.dart';
import '../../../action_center/presentation/providers/import_problems_reporter.dart';
import 'package:core_erp/core/widgets/address_parts_fields.dart';
import 'package:core_erp/core/domain/address_parts.dart';
import 'package:core_erp/core/widgets/enter_chain_scope.dart';
import 'package:flutter/material.dart';
import 'package:core_erp/core/media/paper_image.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';

import '../../../../core/domain/delete_all.dart';
import '../../../../core/widgets/delete_all_flow.dart';
import '../../../../core/services/party_import_service.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/party_import_dialog.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../auth/presentation/widgets/track_panel.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/widgets/soft_master_data.dart';
import '../../../../core/widgets/soft_primitives.dart';
import '../../domain/client_definition.dart';
import '../../domain/client_inputs.dart';
import '../../domain/sub_contractor_definition.dart';
import '../../domain/sub_contractor_inputs.dart';
import '../providers/clients_provider.dart';
import '../../../orders/presentation/providers/orders_provider.dart';
import 'package:core_erp/features/orders/domain/order_entry.dart';
import '../../../items/presentation/providers/items_provider.dart';
import '../../../../core/services/generic_asset_service.dart';
import '../../../../core/widgets/export_preview_dialog.dart';
import '../../../../core/services/company_documents.dart';
import '../../../../core/services/entity_photos.dart';
import '../../../../core/widgets/company_documents_box.dart';
import '../widgets/company_view_dialog.dart';
import '../widgets/designation_field.dart';
import '../widgets/sub_contractors_sheet.dart';
import '../providers/sub_contractors_provider.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

class ClientsScreen extends StatefulWidget {
  const ClientsScreen({super.key});

  /// Stays on the widget, not the state: the shell and shortcut handlers open
  /// the client editor without a ClientsScreen mounted.
  static Future<ClientDefinition?> openEditor(
    BuildContext context, {
    ClientDefinition? client,
    String? initialName,
  }) {
    return showErpFormDialog<ClientDefinition?>(
      context,
      // Wide and short, as the Machine dialog is (owner, 2026-12-01).
      maxWidth: 1180,
      maxHeight: 820,
      child: _ClientEditorSheet(client: client, initialName: initialName),
    );
  }

  /// The client editor for a host to embed rather than open as a dialog.
  static Widget editorPanel({
    required ValueChanged<ClientDefinition> onSaved,
    required VoidCallback onCancel,
  }) => _ClientEditorSheet(onSaved: onSaved, onCancel: onCancel);

  /// The sub-contractor editor, for a picker elsewhere that needs a
  /// contractor created on the spot — the item editor's "For: Contractor"
  /// does, and a part cannot wait for someone to visit this screen.
  static Future<SubContractorDefinition?> openSubContractorEditor(
    BuildContext context, {
    SubContractorDefinition? subContractor,
    int? initialClientId,
    String? initialName,
  }) {
    return showErpFormDialog<SubContractorDefinition?>(
      context,
      maxWidth: 600,
      maxHeight: 760,
      child: _SubContractorEditorSheet(
        subContractor: subContractor,
        initialClientId: initialClientId,
        initialName: initialName,
      ),
    );
  }

  /// The sub-contractor editor for embedding; same contract as [editorPanel].
  static Widget subContractorEditorPanel({
    required ValueChanged<SubContractorDefinition> onSaved,
    required VoidCallback onCancel,
  }) => _SubContractorEditorSheet(onSaved: onSaved, onCancel: onCancel);

  @override
  State<ClientsScreen> createState() => _ClientsScreenState();
}

class _ClientsScreenState extends State<ClientsScreen> {
  static const _prefsKey = 'clients_grid_view';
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
    return Consumer<ClientsProvider>(
      builder: (context, clients, _) {
        if (clients.isLoading && clients.clients.isEmpty) {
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
                final data = clients.filteredClients
                    .map(
                      (c) => {
                        'id': c.id,
                        'name': c.name,
                        'alias': c.alias,
                        'gst_number': c.gstNumber,
                        'address': c.address,
                        'status': 'Active',
                      },
                    )
                    .toList();
                ExportPreviewDialog.show(context, title: 'Clients', data: data);
                return null;
              },
            ),
          },
          child: SoftMasterDataPage(
            title: 'Clients',
            subtitle:
                'Manage client master data for sales flows, billing details, and downstream transaction forms.',
            action: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Sub-contractors have their own shape; the template covers
                // clients only.
                if (clients.viewType != ClientMasterView.subContractors) ...[
                  // Drawn disabled, not hidden, when there is nothing to delete.
                  AppButton(
                    key: const ValueKey<String>('clients-delete-all'),
                    label: 'Delete all',
                    icon: Icons.delete_sweep_outlined,
                    variant: AppButtonVariant.secondary,
                    onPressed: clients.clients.isEmpty || clients.isSaving
                        ? null
                        : () => runDeleteAllFlow(
                            context,
                            plural: 'clients',
                            count: clients.clients.length,
                            phrase: kDeleteAllClientsPhrase,
                            deleteAll: clients.deleteAll,
                            errorMessage: () => clients.errorMessage,
                          ),
                  ),
                  const SizedBox(width: 10),
                  AppButton(
                    label: 'Import from Excel',
                    icon: Icons.table_view_outlined,
                    variant: AppButtonVariant.secondary,
                    onPressed: () => _openImport(context),
                  ),
                  const SizedBox(width: 10),
                ],
                AppButton(
                  label: clients.viewType == ClientMasterView.subContractors
                      ? 'Add Sub-contractor'
                      : 'Add Client',
                  icon: Icons.add,
                  isLoading: clients.isSaving,
                  onPressed: () {
                    if (clients.viewType == ClientMasterView.subContractors) {
                      _openSubContractorEditor(context);
                    } else {
                      _openClientEditor(context);
                    }
                  },
                ),
              ],
            ),
            toolbar: _ClientsToolbar(
              isGridView: _isGridView,
              onToggleView: () => _setGridView(!_isGridView),
            ),
            messages: [
              if (clients.errorMessage != null)
                _ClientsMessageBanner(
                  message: clients.errorMessage!,
                  isError: true,
                ),
            ],
            body: clients.viewType == ClientMasterView.subContractors
                ? _AllSubContractorsTable(searchQuery: clients.searchQuery)
                : clients.filteredClients.isEmpty
                ? const AppEmptyState(
                    title: 'No clients found',
                    message:
                        'Add your first client to keep names, GST numbers, and addresses consistent across the system.',
                    icon: Icons.groups_outlined,
                  )
                : _isGridView
                ? _ClientsCardGrid(clients: clients.filteredClients)
                : _ClientsTable(clients: clients.filteredClients),
          ),
        );
      },
    );
  }

  /// Bulk-create clients from the Excel template. Rows go through the same
  /// provider call as the form, so validation and permissions are identical.
  static Future<void> _openImport(BuildContext context) async {
    final provider = context.read<ClientsProvider>();
    await PartyImportDialog.open(
      context,
      kind: PartyKind.client,
      onProblems: importProblemsReporter(context, kind: 'clients'),
      existingNames: provider.clients
          .map((client) => client.name)
          .toList(growable: false),
      onImportRow: (values) async {
        final created = await provider.createClient(
          CreateClientInput(
            name: values['name'] ?? '',
            alias: values['alias'] ?? '',
            gstNumber: values['gstNumber'] ?? '',
            address: values['address'] ?? '',
            addressParts: importedAddressParts(values),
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

  static Future<ClientDefinition?> _openClientEditor(
    BuildContext context, {
    ClientDefinition? client,
  }) {
    return ClientsScreen.openEditor(context, client: client);
  }

  static Future<SubContractorDefinition?> _openSubContractorEditor(
    BuildContext context,
  ) {
    return showErpFormDialog<SubContractorDefinition?>(
      context,
      maxWidth: 600,
      maxHeight: 760,
      child: const _SubContractorEditorSheet(),
    );
  }
}

class _ClientsToolbar extends StatelessWidget {
  const _ClientsToolbar({required this.isGridView, required this.onToggleView});

  final bool isGridView;
  final VoidCallback onToggleView;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ClientsProvider>();
    final isDesktop = MediaQuery.of(context).size.width >= 900;
    return SoftMasterToolbar(
      children: [
        if (!isDesktop)
          SoftMasterSearchField(
            hintText: 'Search clients, people, phone, GST, or address',
            onChanged: provider.setSearchQuery,
          ),
        SoftSegmentedFilter<ClientMasterView>(
          selected: provider.viewType,
          onChanged: (view) {
            provider.setViewType(view);
            if (view == ClientMasterView.subContractors) {
              context.read<SubContractorsProvider>().loadAll();
            }
          },
          options: const [
            SoftSegmentOption<ClientMasterView>(
              value: ClientMasterView.clients,
              label: 'Clients',
            ),
            SoftSegmentOption<ClientMasterView>(
              value: ClientMasterView.subContractors,
              label: 'Sub-contractors',
            ),
          ],
        ),
        // Without this, archiving a client makes it vanish with no way to
        // find it again: the provider's default filter is `active`.
        if (provider.viewType == ClientMasterView.clients)
          SoftSegmentedFilter<ClientStatusFilter>(
            selected: provider.statusFilter,
            onChanged: provider.setStatusFilter,
            options: const [
              SoftSegmentOption<ClientStatusFilter>(
                value: ClientStatusFilter.active,
                label: 'Active',
              ),
              SoftSegmentOption<ClientStatusFilter>(
                value: ClientStatusFilter.archived,
                label: 'Archived',
              ),
              SoftSegmentOption<ClientStatusFilter>(
                value: ClientStatusFilter.all,
                label: 'All',
              ),
            ],
          ),
        // Cards apply to the client list; the sub-contractor view is its own
        // table and keeps the toggle out of the way.
        if (provider.viewType == ClientMasterView.clients)
          SoftViewToggleButton(isGridView: isGridView, onTap: onToggleView),
      ],
    );
  }
}

class _ClientsCardGrid extends StatelessWidget {
  const _ClientsCardGrid({required this.clients});

  final List<ClientDefinition> clients;

  @override
  Widget build(BuildContext context) {
    return SoftEntityCardGrid(
      itemCount: clients.length,
      itemBuilder: (context, index) {
        final client = clients[index];
        return SoftEntityCard(
          title: client.name,
          subtitle: client.alias,
          photoUrl: client.photoUrl.isNotEmpty
              ? client.photoUrl
              : client.logoUrl,
          fallbackIcon: Icons.groups_outlined,
          // What the company is — its people, contractors and documents —
          // with Edit in the view's footer.
          onTap: () => CompanyView.openClient(context, client.id),
          details: [
            SoftEntityDetail(
              icon: Icons.badge_outlined,
              label: 'GST',
              value: client.gstNumber,
            ),
            SoftEntityDetail(
              icon: Icons.place_outlined,
              label: 'Address',
              value: client.address,
            ),
          ],
        );
      },
    );
  }
}

class _ClientsTable extends StatelessWidget {
  const _ClientsTable({required this.clients});

  final List<ClientDefinition> clients;

  @override
  Widget build(BuildContext context) {
    return SoftMasterTable(
      minWidth: 1080,
      columns: const [
        SoftTableColumn('Name', flex: 2),
        SoftTableColumn('Alias', flex: 2),
        SoftTableColumn('GST No.', flex: 2),
        SoftTableColumn('Address', flex: 3),
        SoftTableColumn('Status', flex: 1),
        SoftTableColumn('Actions', flex: 2),
      ],
      itemCount: clients.length,
      rowBuilder: (context, index) => _ClientRow(client: clients[index]),
    );
  }
}

class _AllSubContractorsTable extends StatelessWidget {
  const _AllSubContractorsTable({required this.searchQuery});

  /// Passed in (rather than read from the provider) so this subtree rebuilds
  /// when the search text changes — a const, param-less widget would not.
  final String searchQuery;

  @override
  Widget build(BuildContext context) {
    final subContractors = context
        .watch<SubContractorsProvider>()
        .filteredSubContractors(searchQuery);

    return SoftMasterTable(
      minWidth: 900,
      columns: const [
        SoftTableColumn('Name', flex: 2),
        SoftTableColumn('Client', flex: 2),
        SoftTableColumn('Phone', flex: 2),
        SoftTableColumn('Email', flex: 2),
      ],
      itemCount: subContractors.length,
      rowBuilder: (context, index) {
        final sub = subContractors[index];
        return SoftMasterRow(
          key: ValueKey<String>('sub_contractor_row_${sub.id}'),
          onTap: () => CompanyView.openContractor(context, sub.id),
          children: [
            Expanded(
              flex: 2,
              child: SoftInlineText(sub.name, weight: FontWeight.w700),
            ),
            Expanded(flex: 2, child: SoftInlineText(sub.clientName ?? '—')),
            Expanded(
              flex: 2,
              child: SoftInlineText(sub.phone.isEmpty ? '—' : sub.phone),
            ),
            Expanded(
              flex: 2,
              child: SoftInlineText(sub.email.isEmpty ? '—' : sub.email),
            ),
          ],
        );
      },
    );
  }
}

class _ClientRow extends StatelessWidget {
  const _ClientRow({required this.client});

  final ClientDefinition client;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ClientsProvider>();
    return SoftMasterRow(
      children: [
        Expanded(
          flex: 2,
          child: SoftInlineText(client.name, weight: FontWeight.w700),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(client.alias.isEmpty ? '—' : client.alias),
        ),
        Expanded(
          flex: 2,
          child: SoftInlineText(
            client.gstNumber.isEmpty ? '—' : client.gstNumber,
          ),
        ),
        Expanded(
          flex: 3,
          child: SoftInlineText(
            client.address.isEmpty ? '—' : client.address,
            maxLines: 2,
          ),
        ),
        Expanded(
          flex: 1,
          // The client's own status — this read "Active" for every row, so
          // the Archived filter listed archived clients as active.
          child: client.isArchived
              ? SoftStatusPill(
                  label: 'Archived',
                  background: SoftErpTheme.adaptFill(const Color(0xFFF1F5F9)),
                  textColor: SoftErpTheme.adaptInk(const Color(0xFF475569)),
                  borderColor: SoftErpTheme.adapt(const Color(0xFFCBD5E1)),
                )
              : SoftStatusPill(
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
                label: 'Purchases',
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (context) => _ClientPurchasesSheet(client: client),
                  );
                },
              ),
              SoftActionLink(
                label: 'Portal Access',
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (context) => _PortalSettingsSheet(client: client),
                  );
                },
              ),
              SoftActionLink(
                key: ValueKey<String>('client_view_${client.id}'),
                label: 'View',
                onTap: () => CompanyView.openClient(context, client.id),
              ),
              SoftActionLink(
                label: 'Edit',
                onTap: () => ClientsScreen.openEditor(context, client: client),
              ),
              SoftActionLink(
                label: 'Sub-contractors',
                onTap: () => SubContractorsSheet.show(context, client),
              ),
              // Archive before Delete, because it is the reversible one and
              // the one people usually mean. A refusal lands in the banner
              // above the list, which already renders provider.errorMessage.
              SoftActionLink(
                key: ValueKey<String>('client_archive_${client.id}'),
                label: client.isArchived ? 'Restore' : 'Archive',
                onTap: provider.isSaving
                    ? null
                    : () async {
                        if (client.isArchived) {
                          final ok = await provider.restoreClient(client.id);
                          if (ok && context.mounted) {
                            showAppToast(
                              context,
                              '"${client.name}" is back in use.',
                              kind: AppToastKind.success,
                            );
                          }
                          return;
                        }
                        final confirmed = await showConfirmDialog(
                          context,
                          title: 'Archive client?',
                          message:
                              'Take "${client.name}" out of use? Nothing is '
                              'deleted — it moves to Archived, and Restore '
                              'brings it back.',
                        );
                        if (!confirmed) return;
                        final ok = await provider.archiveClient(client.id);
                        if (ok && context.mounted) {
                          showAppToast(
                            context,
                            '"${client.name}" archived.',
                            kind: AppToastKind.success,
                          );
                        }
                      },
              ),
              SoftActionLink(
                label: 'Delete',
                onTap: provider.isSaving
                    ? null
                    : () async {
                        final ok = await showConfirmDialog(
                          context,
                          title: 'Delete client?',
                          message:
                              'Permanently delete "${client.name}"? You can restore it later from the Action Center.',
                        );
                        if (ok) provider.deleteClient(client.id);
                      },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ClientEditorSheet extends StatefulWidget {
  const _ClientEditorSheet({
    this.client,
    this.initialName,
    this.onSaved,
    this.onCancel,
  });

  final ClientDefinition? client;
  final String? initialName;

  /// Set when embedded: replaces popping with the saved client.
  final ValueChanged<ClientDefinition>? onSaved;

  /// Set when embedded: replaces closing.
  final VoidCallback? onCancel;

  @override
  State<_ClientEditorSheet> createState() => _ClientEditorSheetState();
}

class _ClientEditorSheetState extends State<_ClientEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _aliasController;
  late final TextEditingController _gstController;
  late final TextEditingController _addressController;
  late final TextEditingController _logoUrlController;
  late final TextEditingController _photoUrlController;
  late final TextEditingController _contactNameController;
  late final TextEditingController _designationController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;

  bool _isSaving = false;

  String? _localError;

  /// Picked while creating; uploaded once the client exists.
  List<HeldCompanyDocument> _heldDocuments = const [];

  /// Enter through the fields (Enter keeps, Enter again goes on); past the
  /// last, one more Enter saves.
  final GlobalKey<EnterChainScopeState> _chainKey = GlobalKey();
  bool _enterSaves = false;

  /// The address in its parts (owner, 2026-12-01: "do that address
  /// dissection across app").
  final AddressPartsControllers _addressParts = AddressPartsControllers();

  static final List<String> _chainFields = [
    'client-name-field',
    'client-alias-field',
    'client-gst-field',
    ...AddressPartsControllers.chainKeys('client'),
    'client-contact-name-field',
    'client-designation-field',
    'client-phone-field',
    'client-email-field',
  ];

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: widget.client?.name ?? widget.initialName ?? '',
    );
    _aliasController = TextEditingController(text: widget.client?.alias ?? '');
    _gstController = TextEditingController(
      text: widget.client?.gstNumber ?? '',
    );
    _addressController = TextEditingController(
      text: widget.client?.address ?? '',
    );
    _addressParts.load(
      widget.client?.addressParts ?? AddressParts.empty,
      legacy: widget.client?.address ?? '',
    );
    _logoUrlController = TextEditingController(
      text: widget.client?.logoUrl ?? '',
    );
    _photoUrlController = TextEditingController(
      text: widget.client?.photoUrl ?? '',
    );
    _contactNameController = TextEditingController(
      text: widget.client?.contactName ?? '',
    );
    _designationController = TextEditingController(
      text: widget.client?.designation ?? '',
    );
    _phoneController = TextEditingController(text: widget.client?.phone ?? '');
    _emailController = TextEditingController(text: widget.client?.email ?? '');
    // The cursor starts in the first field, as the Machine dialog's does.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _chainKey.currentState?.focusFirst(),
    );
    _nameController.addListener(_handleChange);
    _aliasController.addListener(_handleChange);
    _gstController.addListener(_handleChange);
    _logoUrlController.addListener(_handleChange);
    _photoUrlController.addListener(_handleChange);
  }

  void _handleChange() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _nameController.removeListener(_handleChange);
    _aliasController.removeListener(_handleChange);
    _gstController.removeListener(_handleChange);
    _logoUrlController.removeListener(_handleChange);
    _photoUrlController.removeListener(_handleChange);
    _nameController.dispose();
    _aliasController.dispose();
    _gstController.dispose();
    _addressController.dispose();
    _addressParts.dispose();
    _logoUrlController.dispose();
    _photoUrlController.dispose();
    _contactNameController.dispose();
    _designationController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ClientsProvider>();
    final title = widget.client == null ? 'Client' : 'Edit Client';
    final banner =
        _localError ??
        (provider.isSaving == false ? provider.errorMessage : null);
    final name = _nameController.text.trim();
    // Horizontal and compact, as the Machine dialog is (owner, 2026-12-01:
    // "keep it horizontal with minimal space the way machine is efficient"):
    // cards of fields three to a row, photos in a column on the right as
    // tall as the cards, no helper lines, Enter through every field.
    final profile = FormCard(
      keyPrefix: 'client-section',
      title: 'Client Profile',
      caption: 'Who they are, for orders and billing',
      icon: Icons.business_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FormFieldGrid(
            fields: [
              FormBox(
                fieldKey: const ValueKey<String>('client-name-field'),
                controller: _nameController,
                label: 'Name',
                required: true,
                textCapitalization: TextCapitalization.words,
              ),
              FormBox(
                fieldKey: const ValueKey<String>('client-alias-field'),
                controller: _aliasController,
                label: 'Alias',
              ),
              FormBox(
                fieldKey: const ValueKey<String>('client-gst-field'),
                controller: _gstController,
                label: 'GST No.',
                textCapitalization: TextCapitalization.characters,
              ),
            ],
          ),
          _ClientWarningText(
            warning: provider
                .checkDuplicate(
                  name: _nameController.text,
                  gstNumber: _gstController.text,
                  address: _addressParts.value.oneLine,
                  excludeId: widget.client?.id,
                )
                .warning,
          ),
        ],
      ),
    );
    final address = FormCard(
      keyPrefix: 'client-section',
      title: 'Address',
      caption: 'Billing or main office',
      icon: Icons.place_rounded,
      child: AddressPartsFields(
        controllers: _addressParts,
        keyPrefix: 'client',
      ),
    );
    final contact = FormCard(
      keyPrefix: 'client-section',
      title: 'Contact',
      caption: 'The one person you deal with there',
      icon: Icons.person_rounded,
      child: FormFieldGrid(
        fields: [
          FormBox(
            fieldKey: const ValueKey<String>('client-contact-name-field'),
            controller: _contactNameController,
            label: 'Contact Name',
            textCapitalization: TextCapitalization.words,
          ),
          DesignationField(
            key: const ValueKey<String>('client-designation-field'),
            controller: _designationController,
            compact: true,
          ),
          FormBox(
            fieldKey: const ValueKey<String>('client-phone-field'),
            controller: _phoneController,
            label: 'Contact No.',
            keyboardType: TextInputType.phone,
          ),
          FormBox(
            fieldKey: const ValueKey<String>('client-email-field'),
            controller: _emailController,
            label: 'Email ID',
            keyboardType: TextInputType.emailAddress,
          ),
        ],
      ),
    );
    final documents = FormCard(
      keyPrefix: 'client-section',
      title: 'Documents',
      caption:
          'GST certificate, agreements, drawings — any file or phone photo',
      icon: Icons.description_rounded,
      child: CompanyDocumentsBox(
        owner: PhotoOwner.client,
        id: widget.client?.id.toString(),
        held: _heldDocuments,
        onHeldChanged: widget.client == null
            ? (next) => setState(() => _heldDocuments = next)
            : null,
        note: name.isEmpty ? null : 'for $name',
      ),
    );
    final photos = FormCard(
      keyPrefix: 'client-section',
      title: 'Photos',
      caption: 'Logo and contact photo',
      icon: Icons.photo_camera_rounded,
      fill: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _ClientImagePickerField(
              controller: _logoUrlController,
              label: 'Logo',
              queued: true,
              hintText: 'Paste logo image URL…',
              placeholderIcon: Icons.business_rounded,
              compact: true,
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _ClientImagePickerField(
              controller: _photoUrlController,
              label: 'Client Photo',
              queued: true,
              hintText: 'Paste contact photo URL…',
              placeholderIcon: Icons.person_rounded,
              compact: true,
            ),
          ),
        ],
      ),
    );
    return Form(
      key: _formKey,
      child: ErpFormScaffold(
        title: title,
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
              _submit(context);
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
              FormColumns(
                main: [profile, address, contact, documents],
                side: photos,
              ),
              if (widget.client != null) ...[
                const SizedBox(height: 12),
                FormCard(
                  keyPrefix: 'client-section',
                  title: 'Track',
                  icon: Icons.history_rounded,
                  child: TrackPanel.entity(
                    entityType: 'clients',
                    entityId: '${widget.client!.id}',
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
                key: ValueKey<String>('client-enter-saves'),
                style: TextStyle(fontSize: 14, color: FormCardColors.quiet),
              ),
            AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.secondary,
              onPressed:
                  widget.onCancel ?? () => Navigator.of(context).maybePop(),
            ),

            AppButton(
              label: widget.client == null ? 'Create Client' : 'Save Changes',
              isLoading: _isSaving || provider.isSaving,
              onPressed: () => _submit(context),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submit(BuildContext context) async {
    if (_isSaving) return;
    if (!_formKey.currentState!.validate()) {
      return;
    }

    final provider = context.read<ClientsProvider>();
    final duplicate = provider.checkDuplicate(
      name: _nameController.text,
      gstNumber: _gstController.text,
      address: _addressParts.value.oneLine,
      excludeId: widget.client?.id,
    );
    if (duplicate.blockingDuplicate) {
      setState(() {
        _localError = switch (duplicate.warning) {
          ClientDuplicateWarning.nameOnly =>
            'A client with the same name already exists.',
          ClientDuplicateWarning.gstOnly =>
            'A client with the same GST number at the same address already exists.',
          ClientDuplicateWarning.nameAndGst =>
            'A client with the same name and GST number already exists.',
          ClientDuplicateWarning.none => null,
        };
      });
      return;
    }

    setState(() {
      _localError = null;
      _isSaving = true;
    });

    try {
      final normalizedGst = ClientsProvider.normalizeGstNumber(
        _gstController.text,
      );
      final result = widget.client == null
          ? await provider.createClient(
              CreateClientInput(
                name: _nameController.text.trim(),
                alias: _aliasController.text.trim(),
                gstNumber: normalizedGst,
                address: _addressParts.value.oneLine,
                addressParts: _addressParts.value,
                logoUrl: _logoUrlController.text.trim(),
                photoUrl: _photoUrlController.text.trim(),
                contactName: _contactNameController.text.trim(),
                designation: _designationController.text.trim(),
                phone: _phoneController.text.trim(),
                email: _emailController.text.trim(),
              ),
            )
          : await provider.updateClient(
              UpdateClientInput(
                id: widget.client!.id,
                name: _nameController.text.trim(),
                alias: _aliasController.text.trim(),
                gstNumber: normalizedGst,
                address: _addressParts.value.oneLine,
                addressParts: _addressParts.value,
                logoUrl: _logoUrlController.text.trim(),
                photoUrl: _photoUrlController.text.trim(),
                contactName: _contactNameController.text.trim(),
                designation: _designationController.text.trim(),
                phone: _phoneController.text.trim(),
                email: _emailController.text.trim(),
              ),
            );

      if (context.mounted && result != null && provider.errorMessage == null) {
        final documentsFailed = await _uploadHeldDocuments(
          context,
          PhotoOwner.client,
          result.id,
          _heldDocuments,
        );
        if (!context.mounted) return;
        showAppToast(
          context,
          documentsFailed ??
              (widget.client == null ? 'Client created' : 'Client saved'),
          kind: documentsFailed == null
              ? AppToastKind.success
              : AppToastKind.warning,
        );
        final onSaved = widget.onSaved;
        if (onSaved != null) {
          onSaved(result);
        } else {
          Navigator.of(context).pop(result);
        }
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }
}

class _SubContractorEditorSheet extends StatefulWidget {
  const _SubContractorEditorSheet({
    this.subContractor,
    this.initialClientId,
    this.initialName,
    this.onSaved,
    this.onCancel,
  });

  final SubContractorDefinition? subContractor;
  final int? initialClientId;

  /// What was typed into the picker that opened this. Saves retyping the name
  /// someone has already written once.
  final String? initialName;

  /// Set when embedded: replaces popping with the saved sub-contractor.
  final ValueChanged<SubContractorDefinition>? onSaved;

  /// Set when embedded: replaces closing.
  final VoidCallback? onCancel;

  @override
  State<_SubContractorEditorSheet> createState() =>
      _SubContractorEditorSheetState();
}

class _SubContractorEditorSheetState extends State<_SubContractorEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _designationController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _notesController;
  late final TextEditingController _gstController;
  late final TextEditingController _addressController;

  /// The address in its parts (2026-12-01).
  final AddressPartsControllers _addressParts = AddressPartsControllers();
  late final TextEditingController _photoUrlController;

  int? _selectedClientId;
  bool _isSaving = false;
  String? _localError;

  /// Picked while creating; uploaded once the sub-contractor exists.
  List<HeldCompanyDocument> _heldDocuments = const [];

  @override
  void initState() {
    super.initState();
    _selectedClientId =
        widget.subContractor?.clientId ?? widget.initialClientId;
    _nameController = TextEditingController(
      text: widget.subContractor?.name ?? widget.initialName ?? '',
    );
    _designationController = TextEditingController(
      text: widget.subContractor?.designation ?? '',
    );
    _phoneController = TextEditingController(
      text: widget.subContractor?.phone ?? '',
    );
    _emailController = TextEditingController(
      text: widget.subContractor?.email ?? '',
    );
    _notesController = TextEditingController(
      text: widget.subContractor?.notes ?? '',
    );
    _gstController = TextEditingController(
      text: widget.subContractor?.gstNumber ?? '',
    );
    _addressController = TextEditingController(
      text: widget.subContractor?.address ?? '',
    );
    _photoUrlController = TextEditingController(
      text: widget.subContractor?.photoUrl ?? '',
    );

    _nameController.addListener(_handleChange);
    _gstController.addListener(_handleChange);
    _addressController.addListener(_handleChange);
    _addressParts.load(
      widget.subContractor?.addressParts ?? AddressParts.empty,
      legacy: widget.subContractor?.address ?? '',
    );
    _addressParts.addListener(_handleChange);
    _photoUrlController.addListener(_handleChange);
  }

  void _handleChange() {
    setState(() {});
  }

  @override
  void dispose() {
    _nameController.removeListener(_handleChange);
    _gstController.removeListener(_handleChange);
    _addressController.removeListener(_handleChange);
    _photoUrlController.removeListener(_handleChange);
    _nameController.dispose();
    _designationController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _notesController.dispose();
    _gstController.dispose();
    _addressController.dispose();
    _addressParts.dispose();
    _photoUrlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clientsProvider = context.watch<ClientsProvider>();
    final subProvider = context.watch<SubContractorsProvider>();
    final title = widget.subContractor == null
        ? 'Add Sub-contractor'
        : 'Edit Sub-contractor';
    final banner =
        _localError ??
        (subProvider.isLoading == false ? subProvider.error : null);

    return Form(
      key: _formKey,
      child: ErpFormScaffold(
        title: title,
        onClose: widget.onCancel,
        subtitle: 'Capture sub-contractor details for tracking assignments.',
        errorBanner: banner == null
            ? null
            : ErpFormMessageBanner(message: banner, isError: true),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ErpDialogSectionCard(
              title: 'Details',
              subtitle: 'Assign to a client and enter basic info.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DropdownButtonFormField<int>(
                    value: _selectedClientId,
                    decoration: const InputDecoration(
                      labelText: 'Client',
                      border: OutlineInputBorder(),
                    ),
                    items: clientsProvider.clients.map((c) {
                      return DropdownMenuItem(value: c.id, child: Text(c.name));
                    }).toList(),
                    // Fixed once saved: the update has no client to send,
                    // and every part routed through this contractor derives
                    // its client from it — so a change here was silently
                    // dropped. Drawn locked rather than looking editable.
                    onChanged: widget.subContractor != null
                        ? null
                        : (val) => setState(() => _selectedClientId = val),
                    disabledHint: widget.subContractor == null
                        ? null
                        : Text(
                            clientsProvider.clients
                                    .where((c) => c.id == _selectedClientId)
                                    .firstOrNull
                                    ?.name ??
                                'Client',
                          ),
                    validator: (val) =>
                        val == null ? 'Client is required' : null,
                  ),
                  const SizedBox(height: 12),
                  _ClientTextField(
                    controller: _nameController,
                    label: 'Name',
                    helper: 'Required. Sub-contractor name',
                  ),
                  const SizedBox(height: 12),
                  DesignationField(controller: _designationController),
                  const SizedBox(height: 12),
                  _ClientTextField(
                    controller: _phoneController,
                    label: 'Phone',
                    helper: 'Optional contact number',
                    required: false,
                  ),
                  const SizedBox(height: 12),
                  _ClientTextField(
                    controller: _emailController,
                    label: 'Email',
                    helper: 'Optional contact email',
                    required: false,
                    textCapitalization: TextCapitalization.none,
                  ),
                  const SizedBox(height: 12),
                  _ClientTextField(
                    controller: _notesController,
                    label: 'Notes',
                    helper: 'Optional internal notes',
                    required: false,
                    maxLines: 3,
                  ),
                  const SizedBox(height: 12),
                  _ClientTextField(
                    controller: _gstController,
                    label: 'GST No.',
                    helper: 'Optional. Must stay unique when provided',
                    required: false,
                    textCapitalization: TextCapitalization.characters,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            ErpDialogSectionCard(
              title: 'Photos',
              subtitle:
                  'Optional contact photo for quick visual identification.',
              child: Column(
                children: [
                  _ClientImagePickerField(
                    controller: _photoUrlController,
                    label: 'Sub-contractor Photo',
                    hintText: 'Paste contact photo URL…',
                    placeholderIcon: Icons.person_rounded,
                    queued: true,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            ErpDialogSectionCard(
              title: 'Documents',
              subtitle:
                  'Any file from this PC, or a photo taken on your phone — '
                  'each under a name you give it.',
              child: CompanyDocumentsBox(
                owner: PhotoOwner.subContractor,
                id: widget.subContractor?.id.toString(),
                held: _heldDocuments,
                onHeldChanged: widget.subContractor == null
                    ? (next) => setState(() => _heldDocuments = next)
                    : null,
                note: _nameController.text.trim().isEmpty
                    ? null
                    : 'for ${_nameController.text.trim()}',
              ),
            ),
            const SizedBox(height: 16),
            ErpDialogSectionCard(
              title: 'Address & Preview',
              subtitle: 'Keep the address close to the final record preview.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // As forms ask for it (owner, 2026-12-01).
                  AddressPartsFields(
                    controllers: _addressParts,
                    keyPrefix: 'sub-contractor',
                    perRow: 2,
                  ),
                  const SizedBox(height: 16),
                  _ClientPreviewCard(
                    name: _nameController.text.trim(),
                    alias: '', // Sub-contractors don't have aliases currently
                    gstNumber: ClientsProvider.normalizeGstNumber(
                      _gstController.text,
                    ),
                    address: _addressParts.value.oneLine,
                  ),
                ],
              ),
            ),
          ],
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: 12,
          runSpacing: 12,
          children: [
            AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.secondary,
              onPressed: widget.onCancel ?? () => Navigator.pop(context),
            ),
            AppButton(
              label: widget.subContractor == null
                  ? 'Create Sub-contractor'
                  : 'Save Changes',
              isLoading: _isSaving || subProvider.isLoading,
              onPressed: () => _submit(context),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submit(BuildContext context) async {
    if (_isSaving) return;
    if (!_formKey.currentState!.validate() || _selectedClientId == null) return;

    setState(() {
      _localError = null;
      _isSaving = true;
    });

    try {
      final subProvider = context.read<SubContractorsProvider>();
      SubContractorDefinition? result;
      if (widget.subContractor == null) {
        result = await subProvider.create(
          _selectedClientId!,
          CreateSubContractorInput(
            name: _nameController.text.trim(),
            designation: _designationController.text.trim(),
            phone: _phoneController.text.trim(),
            email: _emailController.text.trim(),
            notes: _notesController.text.trim(),
            gstNumber: ClientsProvider.normalizeGstNumber(_gstController.text),
            address: _addressParts.value.oneLine,
            addressParts: _addressParts.value,
            photoUrl: _photoUrlController.text.trim(),
          ),
        );
      } else {
        // This branch was a literal `null` with a note saying it was not
        // implemented, so Save Changes silently did nothing and reported
        // success. Every field the form owns is sent, which is also what keeps
        // the route's preserve-on-absence rule honest.
        await subProvider.update(
          widget.subContractor!.id,
          UpdateSubContractorInput(
            name: _nameController.text.trim(),
            designation: _designationController.text.trim(),
            phone: _phoneController.text.trim(),
            email: _emailController.text.trim(),
            notes: _notesController.text.trim(),
            gstNumber: ClientsProvider.normalizeGstNumber(_gstController.text),
            address: _addressParts.value.oneLine,
            addressParts: _addressParts.value,
            photoUrl: _photoUrlController.text.trim(),
          ),
        );
        result =
            subProvider.allSubContractors
                .where((entry) => entry.id == widget.subContractor!.id)
                .firstOrNull ??
            subProvider
                .forClient(widget.subContractor!.clientId)
                .where((entry) => entry.id == widget.subContractor!.id)
                .firstOrNull;
      }

      if (context.mounted && result != null && subProvider.error == null) {
        final documentsFailed = await _uploadHeldDocuments(
          context,
          PhotoOwner.subContractor,
          result.id,
          _heldDocuments,
        );
        if (!context.mounted) return;
        showAppToast(
          context,
          documentsFailed ?? 'Sub-contractor saved',
          kind: documentsFailed == null
              ? AppToastKind.success
              : AppToastKind.warning,
        );
        final onSaved = widget.onSaved;
        if (onSaved != null) {
          onSaved(result);
        } else {
          Navigator.of(context).pop(result);
        }
      }
    } catch (e) {
      if (mounted) setState(() => _localError = e.toString());
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }
}

/// Uploads the documents picked before the company existed. Answers what to
/// tell the user when some did not make it — the company itself is saved, so
/// the editor still closes — or null when all landed.
Future<String?> _uploadHeldDocuments(
  BuildContext context,
  String owner,
  int id,
  List<HeldCompanyDocument> held,
) async {
  if (held.isEmpty) return null;
  CompanyDocumentsProvider? documents;
  try {
    documents = Provider.of<CompanyDocumentsProvider>(context, listen: false);
  } on ProviderNotFoundException {
    documents = null;
  }
  if (documents == null) return 'Saved — documents are not set up in this app.';
  final failures = await documents.uploadHeld(owner, '$id', held);
  if (failures.isEmpty) return null;
  return 'Saved, but ${failures.length} of ${held.length} documents did not '
      'upload — ${failures.first}. Add them again from the company.';
}

class _ClientTextField extends StatelessWidget {
  const _ClientTextField({
    required this.controller,
    required this.label,
    required this.helper,
    this.maxLines = 1,
    this.required = true,
    this.textCapitalization = TextCapitalization.words,
  });

  final TextEditingController controller;
  final String label;
  final String helper;
  final int maxLines;
  final bool required;
  final TextCapitalization textCapitalization;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      textCapitalization: textCapitalization,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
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
      ),
      validator: (value) {
        final trimmed = (value ?? '').trim();
        if (required && trimmed.isEmpty) {
          return 'Required';
        }
        if (label == 'GST No.' && trimmed.isNotEmpty && trimmed.length != 15) {
          return 'GST number must be 15 characters';
        }
        return null;
      },
    );
  }
}

class _ClientPreviewCard extends StatelessWidget {
  const _ClientPreviewCard({
    required this.name,
    required this.alias,
    required this.gstNumber,
    required this.address,
  });

  final String name;
  final String alias;
  final String gstNumber;
  final String address;

  @override
  Widget build(BuildContext context) {
    final previewName = name.isEmpty ? 'Client Name' : name;
    final previewAlias = alias.isEmpty ? 'No alias' : alias;
    final previewGst = gstNumber.isEmpty ? 'GST not provided' : gstNumber;
    final previewAddress = address.isEmpty ? 'Address not provided' : address;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Preview',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: SoftErpTheme.adapt(const Color(0xFF6B7280)),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            previewName,
            style: Theme.of(
              context,
            ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text('Alias: $previewAlias'),
          const SizedBox(height: 4),
          Text('GST: $previewGst'),
          const SizedBox(height: 4),
          Text(
            previewAddress,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SoftErpTheme.adapt(const Color(0xFF475569)),
            ),
          ),
        ],
      ),
    );
  }
}

class _ClientWarningText extends StatelessWidget {
  const _ClientWarningText({required this.warning});

  final ClientDuplicateWarning warning;

  @override
  Widget build(BuildContext context) {
    final message = switch (warning) {
      ClientDuplicateWarning.none => null,
      ClientDuplicateWarning.nameOnly =>
        'A client with this name already exists.',
      ClientDuplicateWarning.gstOnly =>
        'A client with this GST number at this address already exists.',
      ClientDuplicateWarning.nameAndGst =>
        'A client with this exact identity already exists.',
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

class _ClientPurchasesSheet extends StatefulWidget {
  const _ClientPurchasesSheet({required this.client});

  final ClientDefinition client;

  @override
  State<_ClientPurchasesSheet> createState() => _ClientPurchasesSheetState();
}

class _ClientPurchasesSheetState extends State<_ClientPurchasesSheet> {
  // Asked for rather than filtered out of a resident copy of every order in the
  // workspace. On real data that is nine rows instead of ninety-three, and it
  // keeps working when the workspace has five thousand.
  late final Future<List<OrderEntry>> _purchases = context
      .read<OrdersProvider>()
      .ordersForClient(widget.client.id);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<OrderEntry>>(
      future: _purchases,
      builder: (context, snapshot) {
        final purchases = List<OrderEntry>.from(
          snapshot.data ?? const <OrderEntry>[],
        )..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        return _buildSheet(context, purchases, snapshot.connectionState);
      },
    );
  }

  Widget _buildSheet(
    BuildContext context,
    List<OrderEntry> purchases,
    ConnectionState state,
  ) {
    final client = widget.client;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
        top: 64,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(24),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Purchases: ${client.name}',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: purchases.isEmpty
                  ? const Center(child: Text('No past purchases found.'))
                  : ListView.separated(
                      padding: const EdgeInsets.all(24),
                      itemCount: purchases.length,
                      separatorBuilder: (context, index) => const Divider(),
                      itemBuilder: (context, index) {
                        final order = purchases[index];
                        return ListTile(
                          title: Text(order.itemName),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(order.variationPathLabel),
                              Text(
                                'Order No: ${order.orderNo} • Qty: ${order.quantity} ${order.unitSymbol}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: SoftErpTheme.adaptInk(
                                    const Color(0xFF64748B),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          isThreeLine: true,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClientsMessageBanner extends StatelessWidget {
  const _ClientsMessageBanner({required this.message, required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    return ErpFormMessageBanner(message: message, isError: isError);
  }
}

class _ClientImagePickerField extends StatefulWidget {
  const _ClientImagePickerField({
    required this.controller,
    required this.label,
    required this.hintText,
    required this.placeholderIcon,
    this.compact = false,
    this.queued = false,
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
  /// a record still saved straight to the server.
  final bool queued;

  @override
  State<_ClientImagePickerField> createState() =>
      _ClientImagePickerFieldState();
}

class _ClientImagePickerFieldState extends State<_ClientImagePickerField> {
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
              content: Text('Picture saved on this computer — it goes to the server with the save.'),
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
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: SoftErpTheme.adaptInk(const Color(0xFF475569)),
          ),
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
                  color: SoftErpTheme.adapt(const Color(0xFFDDE1F0)),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: url.isNotEmpty
                  ? PaperImage(
                      url: url,
                      fit: BoxFit.cover,
                      errorBuilder: (ctx, err, e) => Icon(
                        widget.placeholderIcon,
                        size: 36,
                        color: SoftErpTheme.adaptInk(const Color(0xFFCBD5E1)),
                      ),
                    )
                  : Icon(
                      widget.placeholderIcon,
                      size: 36,
                      color: SoftErpTheme.adaptInk(const Color(0xFFCBD5E1)),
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

class _PortalSettingsSheet extends StatefulWidget {
  const _PortalSettingsSheet({required this.client});
  final ClientDefinition client;
  @override
  State<_PortalSettingsSheet> createState() => _PortalSettingsSheetState();
}

class _PortalSettingsSheetState extends State<_PortalSettingsSheet> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = true;
  bool _isSaving = false;
  Set<int> _selectedItemIds = {};

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    try {
      // Read before the first await: the sheet can be closed while the items
      // load, and the context is not to be used after that.
      final clients = context.read<ClientsProvider>();
      await context.read<ItemsProvider>().initialize();
      if (!mounted) return;
      final itemIds = await clients.getPortalCatalog(widget.client.id);
      if (mounted) {
        setState(() {
          _selectedItemIds = itemIds.toSet();
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _save() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();
    if (email.isEmpty || password.isEmpty) {
      showAppToast(
        context,
        'Email and password required',
        kind: AppToastKind.error,
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final clientsProvider = context.read<ClientsProvider>();
      await clientsProvider.updatePortalCredentials(
        widget.client.id,
        email,
        password,
      );
      await clientsProvider.updatePortalCatalog(
        widget.client.id,
        _selectedItemIds.toList(),
      );
      if (mounted) {
        showAppToast(
          context,
          'Portal settings saved',
          kind: AppToastKind.success,
        );
        Navigator.of(context).maybePop();
      }
    } catch (e) {
      if (mounted) {
        showAppToast(
          context,
          'Error saving settings: $e',
          kind: AppToastKind.error,
        );
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    final itemsProvider = context.watch<ItemsProvider>();
    final activeItems = itemsProvider.items
        .where((i) => !i.isArchived)
        .toList();

    return ErpFormScaffold(
      title: 'Portal Access',
      subtitle: widget.client.name,
      onClose: () => Navigator.of(context).maybePop(),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Portal Login Credentials',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          _ClientTextField(
            controller: _emailController,
            label: 'Email',
            helper: 'Client will use this to login to B2B portal',
          ),
          const SizedBox(height: 12),
          _ClientTextField(
            controller: _passwordController,
            label: 'New Password',
            helper: 'Set a new password for this client',
          ),
          const SizedBox(height: 24),
          const Text(
            'Custom Catalog Items',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          Text(
            'Select which items this client is allowed to see and order.',
            style: TextStyle(
              color: SoftErpTheme.adaptInk(Colors.grey),
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            height: 300,
            decoration: BoxDecoration(
              border: Border.all(
                color: SoftErpTheme.adaptFill(Colors.grey.shade300),
              ),
              borderRadius: BorderRadius.circular(8),
            ),
            child: ListView.builder(
              itemCount: activeItems.length,
              itemBuilder: (context, index) {
                final item = activeItems[index];
                return CheckboxListTile(
                  title: Text(item.displayName),
                  subtitle: Text('Qty Available: ${item.quantity}'),
                  value: _selectedItemIds.contains(item.id),
                  onChanged: (val) {
                    setState(() {
                      if (val == true) {
                        _selectedItemIds.add(item.id);
                      } else {
                        _selectedItemIds.remove(item.id);
                      }
                    });
                  },
                );
              },
            ),
          ),
        ],
      ),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.secondary,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 12),
          AppButton(
            label: 'Save Settings',
            isLoading: _isSaving,
            onPressed: _save,
          ),
        ],
      ),
    );
  }
}
