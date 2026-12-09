import 'dart:convert';

import 'package:barcode_widget/barcode_widget.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:core_erp/core/media/paper_image.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:provider/provider.dart';

import '../../../../core/services/generic_asset_service.dart';
import '../../../../core/services/photo_requests.dart';
import '../../../../core/widgets/enter_chain_scope.dart';
import '../../../../core/widgets/address_parts_fields.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/widgets/soft_primitives.dart';
import '../../domain/employee_definition.dart';
import '../providers/departments_provider.dart';
import 'employee_account_panel.dart';

class EmployeeEditorDialog extends StatelessWidget {
  const EmployeeEditorDialog({
    super.key,
    this.departmentId,
    this.employee,
    this.openAccount = false,
  });

  final int? departmentId;
  final EmployeeDefinition? employee;

  /// Open straight on the Account & Access pane (used when deep-linking from
  /// the read-only profile view). Only honoured for a saved in-house person.
  final bool openAccount;

  static Future<void> open(
    BuildContext context, {
    int? departmentId,
    EmployeeDefinition? employee,
    bool openAccount = false,
  }) {
    return showErpFormDialog(
      context,
      maxWidth: 960,
      maxHeight: 900,
      child: EmployeeEditorDialog(
        departmentId: departmentId,
        employee: employee,
        openAccount: openAccount,
      ),
    );
  }

  /// The employee editor for a host to embed rather than open as a dialog.
  /// A person needs a department, so a picker sits above the form.
  static Widget editorPanel({
    required ValueChanged<EmployeeDefinition> onSaved,
    required VoidCallback onCancel,
  }) => _EmbeddedEmployeeEditor(onSaved: onSaved, onCancel: onCancel);

  @override
  Widget build(BuildContext context) {
    return _EmployeeEditorSheet(
      departmentId: departmentId,
      employee: employee,
      openAccount: openAccount,
    );
  }
}

class _EmbeddedEmployeeEditor extends StatefulWidget {
  const _EmbeddedEmployeeEditor({
    required this.onSaved,
    required this.onCancel,
  });

  final ValueChanged<EmployeeDefinition> onSaved;
  final VoidCallback onCancel;

  @override
  State<_EmbeddedEmployeeEditor> createState() =>
      _EmbeddedEmployeeEditorState();
}

class _EmbeddedEmployeeEditorState extends State<_EmbeddedEmployeeEditor> {
  int? _departmentId;

  @override
  void initState() {
    super.initState();
    final provider = context.read<DepartmentsProvider>();
    if (provider.departments.isEmpty) {
      Future<void>.microtask(provider.load);
    }
  }

  @override
  Widget build(BuildContext context) {
    final departments = context.watch<DepartmentsProvider>().departments;
    if (departments.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Add a department first — every person belongs to one.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
          ),
        ),
      );
    }
    final departmentId =
        departments.any((department) => department.id == _departmentId)
        ? _departmentId!
        : departments.first.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: DropdownButtonFormField<int>(
            initialValue: departmentId,
            decoration: const InputDecoration(labelText: 'Department'),
            style: TextStyle(fontSize: 15, color: SoftErpTheme.textPrimary),
            items: [
              for (final department in departments)
                DropdownMenuItem(
                  value: department.id,
                  child: Text(department.name),
                ),
            ],
            onChanged: (value) => setState(() => _departmentId = value),
          ),
        ),
        Expanded(
          child: _EmployeeEditorSheet(
            departmentId: departmentId,
            onSaved: widget.onSaved,
            onCancel: widget.onCancel,
          ),
        ),
      ],
    );
  }
}

class _EmployeeEditorSheet extends StatefulWidget {
  const _EmployeeEditorSheet({
    this.departmentId,
    this.employee,
    this.openAccount = false,
    this.onSaved,
    this.onCancel,
  });

  final int? departmentId;
  final EmployeeDefinition? employee;
  final bool openAccount;

  /// Set when embedded: replaces closing with the saved person.
  final ValueChanged<EmployeeDefinition>? onSaved;

  /// Set when embedded: replaces closing.
  final VoidCallback? onCancel;

  @override
  State<_EmployeeEditorSheet> createState() => _EmployeeEditorSheetState();
}

class _EmployeeEditorSheetState extends State<_EmployeeEditorSheet> {
  final _nameController = TextEditingController();
  final _roleController = TextEditingController();
  final _phoneController = TextEditingController();
  final _aadharNumberController = TextEditingController();
  final _panNumberController = TextEditingController();
  final _addressController = TextEditingController();
  // The address in its parts, as forms ask for it (owner, 2026-12-01).
  final _address = AddressPartsControllers();

  /// Enter through the fields (Enter keeps, Enter again goes on); past the
  /// last, one more Enter saves (owner, 2026-12-01: the same Enter as the
  /// machine dialog).
  final GlobalKey<EnterChainScopeState> _chainKey = GlobalKey();
  bool _enterSaves = false;

  /// Photo slots sent to the phone and not back yet: the slot's document
  /// title (null = the employee's photo) → the box its link goes into.
  final Map<String?, TextEditingController> _onPhone = {};
  PhotoRequestsProvider? _requests;
  final _aadharPhotoUrlController = TextEditingController();
  final _panPhotoUrlController = TextEditingController();
  final _employeePhotoUrlController = TextEditingController();
  final _barcodeIdController = TextEditingController();
  final _emailController = TextEditingController();
  String _employmentType = 'in-house';
  String _dateOfBirth = '';
  int? _departmentId;

  // Owner, 2026-12-02: joining date, PF (UAN) and ESIC numbers, the bank
  // account for transfers, and a freelancer's temporary address (the one
  // above is the permanent one).
  String _joiningDate = '';

  /// Beside the joining date (owner, 2026-12-07).
  String _leavingDate = '';
  final _uanController = TextEditingController();
  final _esicController = TextEditingController();
  final _bankHolderController = TextEditingController();
  final _bankNameController = TextEditingController();
  final _bankAccountController = TextEditingController();
  final _bankIfscController = TextEditingController();
  final _bankBranchController = TextEditingController();
  final _tempAddress = AddressPartsControllers();

  static const _bankKeys = [
    'employee-bank-holder-field',
    'employee-bank-name-field',
    'employee-bank-account-field',
    'employee-bank-ifsc-field',
    'employee-bank-branch-field',
  ];

  EmployeeExtras get _extras => EmployeeExtras(
    joiningDate: _joiningDate,
    leavingDate: _leavingDate,
    uanNumber: _uanController.text.trim(),
    esicNumber: _esicController.text.trim(),
    bankAccountHolder: _bankHolderController.text.trim(),
    bankName: _bankNameController.text.trim(),
    bankAccountNumber: _bankAccountController.text.trim(),
    bankIfsc: _bankIfscController.text.trim().toUpperCase(),
    bankBranch: _bankBranchController.text.trim(),
    // Only a freelancer has one; for anyone else it is sent empty.
    temporaryAddressParts: _employmentType == 'freelancer'
        ? _tempAddress.value
        : EmployeeAddress.empty,
  );

  static const _supportedEmploymentTypes = <String, String>{
    'in-house': 'In-house (Full-time)',
    'contract': 'Contract',
    'part_time': 'Part-time',
    'freelancer': 'Freelancer / Job Worker',
  };

  static String _normalizeEmploymentType(String? type) {
    final t = (type ?? '').trim().toLowerCase().replaceAll('-', '_');
    if (t == 'full_time' ||
        t == 'in_house' ||
        t == 'inhouse' ||
        t == 'permanent' ||
        t == 'regular') {
      return 'in-house';
    }
    if (t == 'freelancer' ||
        t == 'job_work' ||
        t == 'contractor' ||
        t == 'freelance') {
      return 'freelancer';
    }
    if (t == 'contract') {
      return 'contract';
    }
    if (t == 'part_time' || t == 'parttime') {
      return 'part_time';
    }
    return 'in-house';
  }

  // Two-pane editor: 0 = basic details, 1 = account & access. The profile
  // avatar in the header slide-swaps between them (saving details on the way).
  int _pane = 0;
  // The persisted employee id. Non-null once saved (or when editing an
  // existing record) so the second save updates instead of creating a dupe,
  // and so the account pane can look the person up.
  int? _savedEmployeeId;

  @override
  void initState() {
    super.initState();
    // The cursor starts in the first field, as the Machine dialog's does.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pane == 0) _chainKey.currentState?.focusFirst();
    });
    final emp = widget.employee;
    _departmentId = emp?.departmentId ?? widget.departmentId;
    if (emp != null) {
      _savedEmployeeId = emp.id;
      if (widget.openAccount && emp.isInHouse) {
        _pane = 1;
      }
      _nameController.text = emp.name;
      _roleController.text = emp.role;
      _phoneController.text = emp.phone;
      _aadharNumberController.text = emp.aadharNumber;
      _panNumberController.text = emp.panNumber;
      _addressController.text = emp.address;
      _address.load(emp.addressParts, legacy: emp.address);
      _joiningDate = emp.extras.joiningDate;
      _leavingDate = emp.extras.leavingDate;
      _uanController.text = emp.extras.uanNumber;
      _esicController.text = emp.extras.esicNumber;
      _bankHolderController.text = emp.extras.bankAccountHolder;
      _bankNameController.text = emp.extras.bankName;
      _bankAccountController.text = emp.extras.bankAccountNumber;
      _bankIfscController.text = emp.extras.bankIfsc;
      _bankBranchController.text = emp.extras.bankBranch;
      _tempAddress.load(
        emp.extras.temporaryAddressParts,
        legacy: emp.extras.temporaryAddress,
      );
      _aadharPhotoUrlController.text = emp.aadharPhotoUrl;
      _panPhotoUrlController.text = emp.panPhotoUrl;
      _employeePhotoUrlController.text = emp.employeePhotoUrl;
      _barcodeIdController.text = emp.barcodeId;
      _emailController.text = emp.email;
      _dateOfBirth = emp.dateOfBirth;
      _employmentType = _normalizeEmploymentType(emp.employmentType);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _roleController.dispose();
    _phoneController.dispose();
    _aadharNumberController.dispose();
    _panNumberController.dispose();
    _addressController.dispose();
    _address.dispose();
    _tempAddress.dispose();
    for (final c in [
      _uanController,
      _esicController,
      _bankHolderController,
      _bankNameController,
      _bankAccountController,
      _bankIfscController,
      _bankBranchController,
    ]) {
      c.dispose();
    }
    _requests?.removeListener(_phoneJobsChanged);
    _aadharPhotoUrlController.dispose();
    _panPhotoUrlController.dispose();
    _employeePhotoUrlController.dispose();
    _barcodeIdController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  String _generateBarcode() =>
      'FR-${DateTime.now().millisecondsSinceEpoch.toString().substring(5)}';

  /// The DDMM code (day+month of DOB) previewed next to the date field.
  String? get _ddmmPreview {
    final m = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})',
    ).firstMatch(_dateOfBirth.trim());
    return m == null ? null : '${m.group(3)}${m.group(2)}';
  }

  Future<void> _pickJoiningDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(_joiningDate) ?? now,
      firstDate: DateTime(1980),
      lastDate: DateTime(now.year + 1, 12, 31),
      helpText: 'Select joining date',
    );
    if (picked != null) {
      setState(() {
        _joiningDate =
            '${picked.year.toString().padLeft(4, '0')}-'
            '${picked.month.toString().padLeft(2, '0')}-'
            '${picked.day.toString().padLeft(2, '0')}';
      });
    }
  }

  /// The leaving date: never before the joining date, so the picker starts
  /// there.
  Future<void> _pickLeavingDate() async {
    final now = DateTime.now();
    final joined = DateTime.tryParse(_joiningDate);
    final first = joined ?? DateTime(1980);
    final last = DateTime(now.year + 1, 12, 31);
    var initial = DateTime.tryParse(_leavingDate) ?? now;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      helpText: 'Select leaving date',
    );
    if (picked != null) {
      setState(() {
        _leavingDate =
            '${picked.year.toString().padLeft(4, '0')}-'
            '${picked.month.toString().padLeft(2, '0')}-'
            '${picked.day.toString().padLeft(2, '0')}';
      });
    }
  }

  /// A date shown in a box that opens the picker.
  Widget _dateBox({
    required Key key,
    required String label,
    required String value,
    required VoidCallback onTap,
    Widget? trailing,
  }) => InkWell(
    key: key,
    onTap: onTap,
    child: InputDecorator(
      decoration: _decoration(label),
      child: Row(
        children: [
          Expanded(
            child: Text(
              value.isEmpty ? 'Not set' : value,
              style: TextStyle(
                color: value.isEmpty
                    ? SoftErpTheme.textSecondary
                    : SoftErpTheme.textPrimary,
                fontSize: 14,
              ),
            ),
          ),
          ?trailing,
          Icon(
            Icons.calendar_today_outlined,
            size: 16,
            color: SoftErpTheme.textSecondary,
          ),
        ],
      ),
    ),
  );

  Future<void> _pickDateOfBirth() async {
    final now = DateTime.now();
    DateTime initial = DateTime(now.year - 25, now.month, now.day);
    final parsed = DateTime.tryParse(_dateOfBirth);
    if (parsed != null) initial = parsed;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1940),
      lastDate: now,
      helpText: 'Select date of birth',
    );
    if (picked != null) {
      setState(() {
        _dateOfBirth =
            '${picked.year.toString().padLeft(4, '0')}-'
            '${picked.month.toString().padLeft(2, '0')}-'
            '${picked.day.toString().padLeft(2, '0')}';
      });
    }
  }

  Widget _addressGrid() => AddressPartsFields(
    controllers: _address,
    keyPrefix: 'employee',
    perRow: 2,
    decoration: _decoration,
  );

  EmployeeAddress get _addressParts => _address.value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_requests != null) return;
    try {
      _requests = Provider.of<PhotoRequestsProvider>(context, listen: false)
        ..addListener(_phoneJobsChanged);
    } catch (_) {
      // No phone queue in this app: the slots say so.
    }
  }

  /// A slot on the phone is done when its job leaves the queue: read the
  /// employee again and put the new link in its box.
  Future<void> _phoneJobsChanged() async {
    final requests = _requests;
    final id = _savedEmployeeId;
    if (requests == null || id == null || _onPhone.isEmpty) return;
    final done = [
      for (final title in _onPhone.keys)
        if (requests.pendingFor('employee', '$id', documentTitle: title) ==
            null)
          title,
    ];
    if (done.isEmpty) return;
    final departments = context.read<DepartmentsProvider>();
    await departments.load();
    if (!mounted) return;
    final fresh = departments.employeeById(id);
    setState(() {
      for (final title in done) {
        final box = _onPhone.remove(title)!;
        if (fresh == null) continue;
        final url = switch (title) {
          'Aadhar Card' => fresh.aadharPhotoUrl,
          'PAN Card' => fresh.panPhotoUrl,
          _ => fresh.employeePhotoUrl,
        };
        if (url.isNotEmpty) box.text = url;
      }
    });
  }

  /// Sends one photo slot to the signed-in person's phone. A new employee is
  /// saved first: the phone files the shot on a record.
  Future<void> _takeOnPhone(
    String? documentTitle,
    TextEditingController box,
  ) async {
    final requests = _requests;
    if (requests == null) {
      showAppSnack(
        const SnackBar(content: Text('Phone photos are not set up here.')),
      );
      return;
    }
    if (_savedEmployeeId == null) {
      if (_nameController.text.trim().isEmpty) {
        showAppSnack(
          const SnackBar(
            content: Text(
              'Give the employee a name first — the phone needs '
              'someone to file the photo on.',
            ),
          ),
        );
        return;
      }
      if (!await _persist(close: false) || _savedEmployeeId == null) return;
    }
    final name = _nameController.text.trim();
    final error = await requests.ask(
      'employee',
      '$_savedEmployeeId',
      context: 'for $name',
      documentTitle: documentTitle,
    );
    if (!mounted) return;
    if (error != null) {
      showAppSnack(SnackBar(content: Text(error)));
      return;
    }
    setState(() => _onPhone[documentTitle] = box);
    showAppSnack(
      SnackBar(
        content: Text(
          'Sent to your phone — take ${documentTitle ?? 'the photo'} there.',
        ),
      ),
    );
  }

  Future<void> _cancelPhone(String? documentTitle) async {
    final requests = _requests;
    final id = _savedEmployeeId;
    if (requests == null || id == null) return;
    final job = requests.pendingFor(
      'employee',
      '$id',
      documentTitle: documentTitle,
    );
    setState(() => _onPhone.remove(documentTitle));
    if (job != null) await requests.withdraw(job);
  }

  Widget _photoSlot(
    String label,
    IconData icon,
    TextEditingController box, {
    String? documentTitle,
  }) => _EmployeeImagePickerField(
    key: ValueKey<String>('employee-photo-slot-${documentTitle ?? 'photo'}'),
    controller: box,
    label: label,
    placeholderIcon: icon,
    onPhone: _onPhone.containsKey(documentTitle),
    onTakeOnPhone: () => _takeOnPhone(documentTitle, box),
    onCancelPhone: () => _cancelPhone(documentTitle),
  );

  /// Every box in Enter order, as drawn.
  List<String> _chainKeys() => [
    'employee-name-field',
    'employee-role-field',
    'employee-phone-field',
    'employee-email-field',
    ...AddressPartsControllers.chainKeys('employee'),
    if (_employmentType == 'freelancer')
      ...AddressPartsControllers.chainKeys('employee-temp'),
    'employee-aadhar-field',
    'employee-pan-field',
    'employee-uan-field',
    'employee-esic-field',
    ..._bankKeys,
    if (_employmentType == 'freelancer') 'employee-barcode-field',
  ];

  Future<bool> _persist({required bool close}) async {
    final name = _nameController.text.trim();
    if (name.isEmpty) return false;

    final provider = context.read<DepartmentsProvider>();
    final existingId = _savedEmployeeId;
    final bool success;
    if (existingId == null) {
      success = await provider.createEmployee(
        _departmentId,
        name,
        _roleController.text.trim(),
        _phoneController.text.trim(),
        _aadharNumberController.text.trim(),
        _aadharPhotoUrlController.text.trim(),
        _panNumberController.text.trim(),
        _panPhotoUrlController.text.trim(),
        _addressParts.oneLine,
        _employeePhotoUrlController.text.trim(),
        _employmentType,
        _barcodeIdController.text.trim(),
        email: _emailController.text.trim(),
        dateOfBirth: _dateOfBirth,
        addressParts: _addressParts,
        extras: _extras,
      );
      if (success) _savedEmployeeId = provider.lastUpsertedEmployee?.id;
    } else {
      success = await provider.updateEmployee(
        existingId,
        _departmentId,
        name,
        _roleController.text.trim(),
        _phoneController.text.trim(),
        _aadharNumberController.text.trim(),
        _aadharPhotoUrlController.text.trim(),
        _panNumberController.text.trim(),
        _panPhotoUrlController.text.trim(),
        _addressParts.oneLine,
        _employeePhotoUrlController.text.trim(),
        _employmentType,
        _barcodeIdController.text.trim(),
        email: _emailController.text.trim(),
        dateOfBirth: _dateOfBirth,
        addressParts: _addressParts,
        extras: _extras,
      );
    }

    if (success && close && mounted) {
      _close();
    }
    return success;
  }

  /// Closes the editor, or when embedded hands the saved person to the host.
  void _close() {
    final onSaved = widget.onSaved;
    if (onSaved == null) {
      Navigator.of(context).maybePop();
      return;
    }
    final saved = context.read<DepartmentsProvider>().lastUpsertedEmployee;
    if (saved != null) {
      onSaved(saved);
    } else {
      widget.onCancel?.call();
    }
  }

  /// The profile avatar's tap. On the details pane, persist first (so the
  /// account pane has a saved person + id), then slide to Account; on the
  /// account pane, slide back to details.
  Future<void> _togglePane() async {
    if (_pane == 1) {
      setState(() => _pane = 0);
      return;
    }
    if (_nameController.text.trim().isEmpty) {
      showGlobalToast(
        'Enter the person\'s name first.',
        kind: AppToastKind.error,
      );
      return;
    }
    final ok = await _persist(close: false);
    if (!ok || !mounted) return;
    setState(() => _pane = 1);
  }

  Widget _buildAvatarToggle() {
    final url = _employeePhotoUrlController.text.trim();
    final onAccount = _pane == 1;
    return Tooltip(
      message: onAccount ? 'Back to details' : 'Open account & access',
      child: InkWell(
        onTap: _togglePane,
        borderRadius: BorderRadius.circular(30),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: SoftErpTheme.accentSoft,
                border: Border.all(color: SoftErpTheme.borderStrong, width: 2),
              ),
              clipBehavior: Clip.antiAlias,
              child: url.isEmpty
                  ? Icon(Icons.person, color: SoftErpTheme.accentDarkInk, size: 27)
                  : PaperImage(
                      url: url,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Icon(
                        Icons.person,
                        color: SoftErpTheme.accentDarkInk,
                        size: 27,
                      ),
                    ),
            ),
            Positioned(
              right: -3,
              bottom: -3,
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: SoftErpTheme.accent,
                  border: Border.all(color: SoftErpTheme.cardSurface, width: 2),
                ),
                child: Icon(
                  onAccount
                      ? Icons.arrow_back_rounded
                      : Icons.manage_accounts_outlined,
                  color: Colors.white,
                  size: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _accountBody() {
    final id = _savedEmployeeId;
    if (id == null) return const SizedBox.shrink();
    return EmployeeAccountPanel(employeeId: id);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DepartmentsProvider>();
    final isFreelancer = _employmentType == 'freelancer';
    final creating = _savedEmployeeId == null;
    final name = _nameController.text.trim();

    return ErpFormScaffold(
      onClose: widget.onCancel,
      leading: _buildAvatarToggle(),
      title: _pane == 1
          ? 'Account & Access'
          : (creating ? 'New Employee' : 'Edit Employee'),
      subtitle: _pane == 1
          ? 'Manage ${name.isEmpty ? 'this person' : name}\'s login, access, and security.'
          : 'Capture the person\'s details and documents. Tap the photo to manage their login.',
      errorBanner: provider.errorMessage == null
          ? null
          : ErpFormMessageBanner(message: provider.errorMessage!),
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          final slide = Tween<Offset>(
            begin: const Offset(0.10, 0),
            end: Offset.zero,
          ).animate(animation);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(position: slide, child: child),
          );
        },
        child: _pane == 1
            ? KeyedSubtree(
                key: const ValueKey('account'),
                child: _accountBody(),
              )
            : EnterChainScope(
                key: _chainKey,
                fieldKeys: _chainKeys,
                inReadingOrder: true,
                onEnd: () {
                  if (_enterSaves) {
                    _persist(close: true);
                    return;
                  }
                  setState(() => _enterSaves = true);
                  _chainKey.currentState?.hold();
                },
                onHoldChanged: (holding) {
                  if (!holding && _enterSaves) {
                    setState(() => _enterSaves = false);
                  }
                },
                child: Row(
                  key: const ValueKey('details'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ErpDialogSectionCard(
                            title: 'Details',
                            child: Column(
                              children: [
                                _Field(
                                  fieldKey: const ValueKey<String>(
                                    'employee-name-field',
                                  ),
                                  controller: _nameController,
                                  label: 'Employee Name',
                                ),
                                const SizedBox(height: 14),
                                DropdownButtonFormField<int?>(
                                  key: const ValueKey<String>(
                                    'employee-department-field',
                                  ),
                                  isExpanded: true,
                                  initialValue:
                                      provider.departments.any(
                                        (d) => d.id == _departmentId,
                                      )
                                      ? _departmentId
                                      : null,
                                  decoration: _decoration(
                                    'Department (optional)',
                                  ),
                                  items: [
                                    const DropdownMenuItem<int?>(
                                      value: null,
                                      child: Text('No department (Unassigned)'),
                                    ),
                                    for (final dept in provider.departments)
                                      DropdownMenuItem<int?>(
                                        value: dept.id,
                                        child: Text(dept.name),
                                      ),
                                  ],
                                  onChanged: (value) =>
                                      setState(() => _departmentId = value),
                                ),
                                const SizedBox(height: 14),
                                Row(
                                  children: [
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-role-field',
                                        ),
                                        controller: _roleController,
                                        label: 'Role / Position',
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-phone-field',
                                        ),
                                        controller: _phoneController,
                                        label: 'Phone',
                                        keyboardType: TextInputType.phone,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                _Field(
                                  fieldKey: const ValueKey<String>(
                                    'employee-email-field',
                                  ),
                                  controller: _emailController,
                                  label: 'Email (for login/profile)',
                                  keyboardType: TextInputType.emailAddress,
                                ),
                                const SizedBox(height: 14),
                                InkWell(
                                  onTap: _pickDateOfBirth,
                                  child: InputDecorator(
                                    decoration: _decoration(
                                      'Date of Birth (sets staff login code)',
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            _dateOfBirth.isEmpty
                                                ? 'Not set'
                                                : _dateOfBirth,
                                            style: TextStyle(
                                              color: _dateOfBirth.isEmpty
                                                  ? SoftErpTheme.textSecondary
                                                  : SoftErpTheme.textPrimary,
                                              fontSize: 14,
                                            ),
                                          ),
                                        ),
                                        if (_ddmmPreview != null)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              right: 8,
                                            ),
                                            child: Text(
                                              'code ${_ddmmPreview!}',
                                              style: TextStyle(
                                                color:
                                                    SoftErpTheme.textSecondary,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        Icon(
                                          Icons.calendar_today_outlined,
                                          size: 16,
                                          color: SoftErpTheme.textSecondary,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          // The address as forms ask for it (owner,
                          // 2026-12-01): house and building, street and
                          // area, city, district, state, PIN code.
                          ErpDialogSectionCard(
                            title: isFreelancer
                                ? 'Permanent Address'
                                : 'Address',
                            child: _addressGrid(),
                          ),
                          if (isFreelancer) ...[
                            const SizedBox(height: 16),
                            // A freelancer has two (owner, 2026-12-02).
                            ErpDialogSectionCard(
                              key: const ValueKey<String>(
                                'employee-temp-address-card',
                              ),
                              title: 'Temporary Address',
                              child: AddressPartsFields(
                                controllers: _tempAddress,
                                keyPrefix: 'employee-temp',
                                perRow: 2,
                                decoration: _decoration,
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          ErpDialogSectionCard(
                            title: 'Identity Numbers',
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-aadhar-field',
                                        ),
                                        controller: _aadharNumberController,
                                        label: 'Aadhar Number',
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-pan-field',
                                        ),
                                        controller: _panNumberController,
                                        label: 'PAN Number',
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                Row(
                                  children: [
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-uan-field',
                                        ),
                                        controller: _uanController,
                                        label: 'PF (UAN) Number',
                                        keyboardType: TextInputType.number,
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-esic-field',
                                        ),
                                        controller: _esicController,
                                        label: 'E.S.I.C. Number',
                                        keyboardType: TextInputType.number,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          ErpDialogSectionCard(
                            title: 'Bank Account (for transfers)',
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-bank-holder-field',
                                        ),
                                        controller: _bankHolderController,
                                        label: 'Account holder name',
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-bank-name-field',
                                        ),
                                        controller: _bankNameController,
                                        label: 'Bank',
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                Row(
                                  children: [
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-bank-account-field',
                                        ),
                                        controller: _bankAccountController,
                                        label: 'Account number',
                                        keyboardType: TextInputType.number,
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-bank-ifsc-field',
                                        ),
                                        controller: _bankIfscController,
                                        label: 'IFSC',
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: _Field(
                                        fieldKey: const ValueKey<String>(
                                          'employee-bank-branch-field',
                                        ),
                                        controller: _bankBranchController,
                                        label: 'Branch',
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          ErpDialogSectionCard(
                            title: 'Engagement',
                            child: Column(
                              children: [
                                // Joining and leaving on one row (owner,
                                // 2026-12-07).
                                Row(
                                  children: [
                                    Expanded(
                                      child: _dateBox(
                                        key: const ValueKey<String>(
                                          'employee-joining-date',
                                        ),
                                        label: 'Joining Date',
                                        value: _joiningDate,
                                        onTap: _pickJoiningDate,
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: _dateBox(
                                        key: const ValueKey<String>(
                                          'employee-leaving-date',
                                        ),
                                        label: 'Leaving Date',
                                        value: _leavingDate,
                                        onTap: _pickLeavingDate,
                                        trailing: _leavingDate.isEmpty
                                            ? null
                                            // Small, so the box stays as tall
                                            // as Joining Date's.
                                            : Tooltip(
                                                message: 'Clear leaving date',
                                                child: InkWell(
                                                  key: const ValueKey<String>(
                                                    'employee-leaving-date-clear',
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(12),
                                                  onTap: () => setState(
                                                    () => _leavingDate = '',
                                                  ),
                                                  child: const Padding(
                                                    padding: EdgeInsets.symmetric(horizontal: 2),
                                                    child: Icon(
                                                      Icons.close_rounded,
                                                      size: 18,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 14),
                                DropdownButtonFormField<String>(
                                  value:
                                      _supportedEmploymentTypes.containsKey(
                                        _employmentType,
                                      )
                                      ? _employmentType
                                      : 'in-house',
                                  isExpanded: true,
                                  icon: Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    color: SoftErpTheme.textSecondary,
                                  ),
                                  dropdownColor: SoftErpTheme.cardSurface,
                                  borderRadius: BorderRadius.circular(8),
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: SoftErpTheme.textPrimary,
                                  ),
                                  decoration: _decoration('Employment Type'),
                                  items: _supportedEmploymentTypes.entries
                                      .map(
                                        (e) => DropdownMenuItem<String>(
                                          value: e.key,
                                          child: Text(e.value),
                                        ),
                                      )
                                      .toList(growable: false),
                                  onChanged: (val) {
                                    if (val == null) return;
                                    setState(() {
                                      _employmentType = val;
                                      if (val == 'freelancer' &&
                                          _barcodeIdController.text.isEmpty) {
                                        _barcodeIdController.text =
                                            _generateBarcode();
                                      }
                                    });
                                  },
                                ),
                                if (isFreelancer) ...[
                                  const SizedBox(height: 14),
                                  _Field(
                                    fieldKey: const ValueKey<String>(
                                      'employee-barcode-field',
                                    ),
                                    controller: _barcodeIdController,
                                    label: 'Freelancer Barcode ID',
                                    suffix: IconButton(
                                      icon: const Icon(Icons.refresh),
                                      tooltip: 'Regenerate',
                                      onPressed: () => setState(
                                        () => _barcodeIdController.text =
                                            _generateBarcode(),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: EdgeInsets.only(top: 2),
                                        child: Icon(
                                          Icons.info_outline_rounded,
                                          size: 16,
                                          color: SoftErpTheme.textSecondary,
                                        ),
                                      ),
                                      const SizedBox(width: 7),
                                      Expanded(
                                        child: Text(
                                          'This code identifies the freelancer at job hand-off and internal scan points.',
                                          style: TextStyle(
                                            color: SoftErpTheme.textSecondary,
                                            fontSize: 12,
                                            height: 1.4,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      AppButton(
                                        label: 'Preview ID card',
                                        icon: Icons.badge_outlined,
                                        variant: AppButtonVariant.secondary,
                                        onPressed:
                                            _barcodeIdController.text
                                                .trim()
                                                .isEmpty
                                            ? null
                                            : _showIdCard,
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 24),
                    SizedBox(
                      width: 320,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ErpDialogSectionCard(
                            title: 'Photos & Documents',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _photoSlot(
                                  'Employee Photo',
                                  Icons.person,
                                  _employeePhotoUrlController,
                                ),
                                const SizedBox(height: 16),
                                const Divider(),
                                const SizedBox(height: 16),
                                _photoSlot(
                                  'Aadhar Card',
                                  Icons.credit_card,
                                  _aadharPhotoUrlController,
                                  documentTitle: 'Aadhar Card',
                                ),
                                const SizedBox(height: 16),
                                const Divider(),
                                const SizedBox(height: 16),
                                _photoSlot(
                                  'PAN Card',
                                  Icons.credit_card_outlined,
                                  _panPhotoUrlController,
                                  documentTitle: 'PAN Card',
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
      ),
      footer: _pane == 1
          ? Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                AppButton(
                  label: 'Back to details',
                  icon: Icons.arrow_back_rounded,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => setState(() => _pane = 0),
                ),
                AppButton(label: 'Done', onPressed: _close),
              ],
            )
          : Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_enterSaves) ...[
                  Text(
                    'Enter again saves',
                    key: ValueKey<String>('employee-enter-saves'),
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.secondary,
                  onPressed:
                      widget.onCancel ?? () => Navigator.of(context).maybePop(),
                ),
                const SizedBox(width: 12),
                AppButton(
                  label: 'Save',
                  isLoading: provider.isSaving,
                  onPressed: () => _persist(close: true),
                ),
              ],
            ),
    );
  }

  void _showIdCard() {
    final barcodeId = _barcodeIdController.text.trim();
    if (barcodeId.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Freelancer ID card'),
        content: Container(
          width: 390,
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [SoftErpTheme.adapt(const Color(0xFFFDFCFF)), SoftErpTheme.adapt(const Color(0xFFF2F0FF))],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            border: Border.all(color: SoftErpTheme.borderStrong),
            borderRadius: BorderRadius.circular(22),
            boxShadow: SoftErpTheme.subtleShadow,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      gradient: SoftErpTheme.accentGradient,
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: const Icon(
                      Icons.handyman_rounded,
                      color: Colors.white,
                      size: 21,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'PAPER ERP',
                          style: TextStyle(
                            color: SoftErpTheme.accentDarkInk,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.1,
                          ),
                        ),
                        Text(
                          'Freelancer identification',
                          style: TextStyle(
                            color: SoftErpTheme.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SoftStatusPill(
                    label: 'ACTIVE',
                    background: SoftErpTheme.successBg,
                    textColor: SoftErpTheme.successText,
                    borderColor: SoftErpTheme.successBg,
                  ),
                ],
              ),
              const SizedBox(height: 22),
              Text(
                _nameController.text.trim().isNotEmpty
                    ? _nameController.text.trim()
                    : 'Freelancer name',
                style: TextStyle(
                  color: SoftErpTheme.textPrimary,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (_roleController.text.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  _roleController.text.trim(),
                  style: TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                decoration: BoxDecoration(
                  color: SoftErpTheme.cardSurface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: SoftErpTheme.border),
                ),
                child: BarcodeWidget(
                  barcode: Barcode.code128(),
                  data: barcodeId,
                  width: double.infinity,
                  height: 76,
                  drawText: true,
                  style: TextStyle(
                    color: SoftErpTheme.barcodeInk,
                    backgroundColor: SoftErpTheme.barcodeBackground,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(dialogContext);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Freelancer ID card sent to printer.'),
                ),
              );
            },
            icon: const Icon(Icons.print_outlined, size: 18),
            label: const Text('Print card'),
          ),
        ],
      ),
    );
  }
}

InputDecoration _decoration(String label, {Widget? suffix}) {
  return InputDecoration(
    labelText: label,
    filled: true,
    fillColor: SoftErpTheme.adaptFill(const Color(0xFFF9FAFB)),
    suffixIcon: suffix,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD7DBE7))),
    ),
  );
}

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.label,
    this.fieldKey,
    this.keyboardType,
    this.suffix,
  });

  final Key? fieldKey;
  final TextEditingController controller;
  final String label;
  final TextInputType? keyboardType;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: fieldKey,
      controller: controller,
      keyboardType: keyboardType,
      decoration: _decoration(label, suffix: suffix),
    );
  }
}

class _EmployeeImagePickerField extends StatefulWidget {
  const _EmployeeImagePickerField({
    super.key,
    required this.controller,
    required this.label,
    required this.placeholderIcon,
    required this.onTakeOnPhone,
    required this.onCancelPhone,
    this.onPhone = false,
  });

  final TextEditingController controller;
  final String label;
  final IconData placeholderIcon;

  /// Two ways in (owner, 2026-12-01: "give those two options of take from
  /// phone or upload from pc"): this sends the slot to the phone.
  final VoidCallback onTakeOnPhone;
  final VoidCallback onCancelPhone;

  /// Sent to the phone and not back yet.
  final bool onPhone;

  @override
  State<_EmployeeImagePickerField> createState() =>
      _EmployeeImagePickerFieldState();
}

class _EmployeeImagePickerFieldState extends State<_EmployeeImagePickerField> {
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

  Future<void> _deleteOldS3Object(String url) async {
    if (url.isEmpty || !url.contains('amazonaws.com')) return;
    final baseUrl = const String.fromEnvironment(
      'PAPER_API_BASE_URL',
      defaultValue: 'http://localhost:8080',
    );
    try {
      await http.post(
        Uri.parse('\$baseUrl/api/delete-s3-object'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'url': url}),
      );
    } catch (e) {
      // Best effort deletion.
      debugPrint('Failed to delete old S3 object: \$e');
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

      // People save by the queue: the picture goes with the save.
      final local = await service.queueUpload(
        bytes: bytes,
        fileName: file.name,
        contentType: contentType,
        label: widget.label,
      );
      if (local != null) {
        widget.controller.text = local;
        if (mounted) {
          showAppSnack(
            const SnackBar(
              content: Text('Picture saved on this computer — it goes to the server with the save.'),
            ),
          );
        }
        return;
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

      // Delete the old one if it existed and is different
      final oldUrl = widget.controller.text.trim();
      if (oldUrl.isNotEmpty && oldUrl != intent.readUrl) {
        await _deleteOldS3Object(oldUrl);
      }

      widget.controller.text = intent.readUrl!;
      if (mounted) {
        showAppSnack(
          const SnackBar(content: Text('Image uploaded successfully.')),
        );
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(SnackBar(content: Text('Image upload failed: $error')));
      }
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
    final url = widget.controller.text.trim();
    final slot = widget.key is ValueKey<String>
        ? (widget.key! as ValueKey<String>).value
        : widget.label;
    final ways = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppButton(
          key: ValueKey<String>('$slot-phone'),
          label: url.isEmpty ? 'Take on phone' : 'Retake on phone',
          icon: Icons.phone_iphone_rounded,
          variant: AppButtonVariant.secondary,
          dense: true,
          onPressed: _isUploading ? null : widget.onTakeOnPhone,
        ),
        const SizedBox(width: 8),
        AppButton(
          key: ValueKey<String>('$slot-pc'),
          label: url.isEmpty ? 'Upload from PC' : 'Reupload',
          icon: Icons.upload_file,
          variant: url.isEmpty
              ? AppButtonVariant.secondary
              : AppButtonVariant.primary,
          dense: true,
          isLoading: _isUploading,
          onPressed: _pickAndUploadImage,
        ),
      ],
    );
    final waiting = Column(
      key: ValueKey<String>('$slot-waiting'),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.phone_iphone_rounded, color: SoftErpTheme.accentInk, size: 24),
        const SizedBox(height: 4),
        const Text(
          'Waiting for your phone…',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        TextButton(
          onPressed: widget.onCancelPhone,
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: const Text('Take it back', style: TextStyle(fontSize: 14)),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              widget.label,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            if (url.isNotEmpty && !widget.onPhone)
              TextButton.icon(
                onPressed: () async {
                  await _deleteOldS3Object(url);
                  widget.controller.clear();
                },
                icon: const Icon(Icons.delete_outline, size: 16),
                label: const Text('Remove'),
                style: TextButton.styleFrom(
                  foregroundColor: SoftErpTheme.adaptInk(Colors.red.shade600),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 0,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          height: 120,
          decoration: BoxDecoration(
            color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
          ),
          clipBehavior: Clip.antiAlias,
          child: widget.onPhone
              ? waiting
              : url.isNotEmpty
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    PaperImage(
                      url: url,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => Icon(
                        widget.placeholderIcon,
                        color: SoftErpTheme.textMuted,
                        size: 48,
                      ),
                    ),
                    Positioned(right: 8, bottom: 8, child: ways),
                  ],
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      widget.placeholderIcon,
                      color: SoftErpTheme.textMuted,
                      size: 30,
                    ),
                    const SizedBox(height: 10),
                    FittedBox(child: ways),
                  ],
                ),
        ),
      ],
    );
  }
}
