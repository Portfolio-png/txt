import 'package:flutter/material.dart';
import 'package:core_erp/core/media/paper_image.dart';
import 'package:provider/provider.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';

import '../../../../core/services/generic_asset_service.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../domain/department_definition.dart';
import '../../domain/employee_definition.dart';
import '../providers/departments_provider.dart';

class DepartmentEditorDialog extends StatelessWidget {
  const DepartmentEditorDialog({super.key, this.department});

  final DepartmentDefinition? department;

  static Future<void> open(
    BuildContext context, {
    DepartmentDefinition? department,
  }) {
    return showErpFormDialog(
      context,
      maxWidth: 640,
      maxHeight: 740,
      child: DepartmentEditorDialog(department: department),
    );
  }

  /// The department editor for a host to embed rather than open as a dialog.
  static Widget editorPanel({
    required ValueChanged<DepartmentDefinition> onSaved,
    required VoidCallback onCancel,
  }) => _DepartmentEditorSheet(onSaved: onSaved, onCancel: onCancel);

  @override
  Widget build(BuildContext context) {
    return _DepartmentEditorSheet(department: department);
  }
}

class _DepartmentEditorSheet extends StatefulWidget {
  const _DepartmentEditorSheet({this.department, this.onSaved, this.onCancel});

  final DepartmentDefinition? department;

  /// Set when embedded: replaces closing with the created department.
  final ValueChanged<DepartmentDefinition>? onSaved;

  /// Set when embedded: replaces closing.
  final VoidCallback? onCancel;

  @override
  State<_DepartmentEditorSheet> createState() => _DepartmentEditorSheetState();
}

class _DepartmentEditorSheetState extends State<_DepartmentEditorSheet> {
  final _nameController = TextEditingController();
  final _descController = TextEditingController();
  final _photoController = TextEditingController();
  final _employeeSearchController = TextEditingController();
  final Set<int> _selectedEmployeeIds = <int>{};
  late final Set<int> _initialEmployeeIds;
  String _employeeQuery = '';

  @override
  void initState() {
    super.initState();
    final dept = widget.department;
    if (dept != null) {
      _nameController.text = dept.name;
      _descController.text = dept.description;
      _photoController.text = dept.photoUrl;
    }
    final provider = context.read<DepartmentsProvider>();
    if (dept != null) {
      for (final emp in provider.employees) {
        if (emp.departmentId == dept.id) {
          _selectedEmployeeIds.add(emp.id);
        }
      }
    }
    _initialEmployeeIds = Set<int>.of(_selectedEmployeeIds);
    _employeeSearchController.addListener(() {
      if (!mounted) return;
      setState(() {
        _employeeQuery = _employeeSearchController.text.trim().toLowerCase();
      });
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descController.dispose();
    _photoController.dispose();
    _employeeSearchController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;

    final provider = context.read<DepartmentsProvider>();
    final creating = widget.department == null;
    final success = creating
        ? await provider.createDepartment(
            name,
            _descController.text,
            _photoController.text,
          )
        : await provider.updateDepartment(
            widget.department!.id,
            name,
            _descController.text,
            _photoController.text,
          );

    if (!success || !mounted) return;
    final savedDept = creating
        ? provider.lastCreatedDepartment
        : widget.department!;
    if (savedDept != null) {
      // Assign selected existing employees in-place (never duplicate rows).
      for (final empId in _selectedEmployeeIds) {
        final emp = provider.employeeById(empId);
        if (emp != null && emp.departmentId != savedDept.id) {
          final ok = await provider.assignEmployeeDepartment(
            empId,
            savedDept.id,
          );
          if (!ok || !mounted) return;
        }
      }
      // On edit, any member unchecked from this department becomes unassigned
      // rather than being deleted or duplicated.
      if (!creating) {
        for (final empId in _initialEmployeeIds) {
          if (!_selectedEmployeeIds.contains(empId)) {
            final ok = await provider.assignEmployeeDepartment(empId, null);
            if (!ok || !mounted) return;
          }
        }
      } else if (widget.onSaved == null) {
        provider.selectDepartment(savedDept);
      }
    }
    if (!mounted) return;
    final onSaved = widget.onSaved;
    if (onSaved == null) {
      Navigator.of(context).pop();
    } else if (savedDept != null) {
      onSaved(savedDept);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DepartmentsProvider>();
    return ErpFormScaffold(
      title: widget.department == null ? 'New Department' : 'Edit Department',
      onClose: widget.onCancel,
      subtitle: 'Group employees under a department for easier management.',
      errorBanner: provider.errorMessage == null
          ? null
          : ErpFormMessageBanner(message: provider.errorMessage!),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ErpDialogSectionCard(
            title: 'Details',
            child: Column(
              children: [
                _Field(controller: _nameController, label: 'Department Name'),
                const SizedBox(height: 14),
                _Field(
                  controller: _descController,
                  label: 'Description',
                  maxLines: 2,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _DepartmentEmployeesPicker(
            department: widget.department,
            searchController: _employeeSearchController,
            query: _employeeQuery,
            selectedIds: _selectedEmployeeIds,
            onToggle: (id) {
              setState(() {
                if (_selectedEmployeeIds.contains(id)) {
                  _selectedEmployeeIds.remove(id);
                } else {
                  _selectedEmployeeIds.add(id);
                }
              });
            },
          ),
          const SizedBox(height: 16),
          ErpDialogSectionCard(
            title: 'Photo',
            child: _DepartmentImagePickerField(controller: _photoController),
          ),
        ],
      ),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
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
            onPressed: _save,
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

class _DepartmentEmployeesPicker extends StatelessWidget {
  const _DepartmentEmployeesPicker({
    required this.department,
    required this.searchController,
    required this.query,
    required this.selectedIds,
    required this.onToggle,
  });

  final DepartmentDefinition? department;
  final TextEditingController searchController;
  final String query;
  final Set<int> selectedIds;
  final ValueChanged<int> onToggle;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DepartmentsProvider>();
    final deptNames = <int, String>{
      for (final d in provider.departments) d.id: d.name,
    };

    // Deduplicate by employee id just in case, and sort unassigned / selected
    // first so people added regardless of department are right on top.
    final seenIds = <int>{};
    final all = <EmployeeDefinition>[];
    for (final emp in provider.employees) {
      if (seenIds.add(emp.id)) all.add(emp);
    }
    all.sort((a, b) {
      final aSel = selectedIds.contains(a.id) ? 0 : 1;
      final bSel = selectedIds.contains(b.id) ? 0 : 1;
      if (aSel != bSel) return aSel.compareTo(bSel);
      final aUnassigned = a.departmentId == null ? 0 : 1;
      final bUnassigned = b.departmentId == null ? 0 : 1;
      if (aUnassigned != bUnassigned) return aUnassigned.compareTo(bUnassigned);
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    final matches = query.isEmpty
        ? all
        : all
              .where(
                (e) =>
                    e.name.toLowerCase().contains(query) ||
                    e.role.toLowerCase().contains(query) ||
                    e.phone.toLowerCase().contains(query) ||
                    e.barcodeId.toLowerCase().contains(query),
              )
              .toList(growable: false);

    final selectedEmployees = all
        .where((e) => selectedIds.contains(e.id))
        .toList(growable: false);

    return ErpDialogSectionCard(
      title: 'Employees (${selectedIds.length} selected)',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Add existing employees on the go — moves them into this department without creating duplicates.',
            style: TextStyle(
              color: SoftErpTheme.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey<String>('dept-employee-search'),
            controller: searchController,
            decoration: _decoration(
              'Search existing employees',
              suffix: query.isEmpty
                  ? const Icon(Icons.search, size: 18)
                  : IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: searchController.clear,
                    ),
            ),
          ),
          if (selectedEmployees.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final emp in selectedEmployees)
                  InputChip(
                    key: ValueKey<String>('dept-selected-emp-${emp.id}'),
                    label: Text(emp.name),
                    onDeleted: () => onToggle(emp.id),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          if (all.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'No existing employees yet. You can add employees first or after creating this department.',
                style: TextStyle(
                  color: SoftErpTheme.textSecondary,
                  fontSize: 13,
                ),
              ),
            )
          else if (matches.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'No employees match that search.',
                style: TextStyle(
                  color: SoftErpTheme.textSecondary,
                  fontSize: 13,
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: matches.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final emp = matches[index];
                  final checked = selectedIds.contains(emp.id);
                  final currentDeptName = emp.departmentId == null
                      ? 'Unassigned'
                      : (department != null && emp.departmentId == department!.id
                            ? 'In this department'
                            : 'Currently in ${deptNames[emp.departmentId] ?? 'another department'}');
                  final subtitle = [
                    if (emp.role.trim().isNotEmpty) emp.role.trim(),
                    currentDeptName,
                  ].join(' • ');
                  return CheckboxListTile(
                    key: ValueKey<String>('dept-emp-option-${emp.id}'),
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    controlAffinity: ListTileControlAffinity.leading,
                    value: checked,
                    onChanged: (_) => onToggle(emp.id),
                    title: Text(
                      emp.name,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.label,
    this.maxLines = 1,
  });

  final TextEditingController controller;
  final String label;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      maxLines: maxLines,
      decoration: _decoration(label),
    );
  }
}

class _DepartmentImagePickerField extends StatefulWidget {
  const _DepartmentImagePickerField({required this.controller});

  final TextEditingController controller;

  @override
  State<_DepartmentImagePickerField> createState() =>
      _DepartmentImagePickerFieldState();
}

class _DepartmentImagePickerFieldState
    extends State<_DepartmentImagePickerField> {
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
    if (file == null || !mounted) return;

    setState(() => _isUploading = true);
    final service = GenericAssetService.resolve(context);

    try {
      final bytes = await file.readAsBytes();
      final digest = sha256.convert(bytes).toString();
      final contentType =
          file.mimeType ??
          lookupMimeType(file.name, headerBytes: bytes.take(24).toList()) ??
          _contentTypeFromExtension(file.name);

      // Departments save by the queue: the picture goes with the save.
      final local = await service.queueUpload(
        bytes: bytes,
        fileName: file.name,
        contentType: contentType,
        label: 'Department picture',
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
          throw Exception('Upload failed with status ${response.statusCode}.');
        }
      }

      if (intent.readUrl == null) throw Exception('No read URL from intent.');

      widget.controller.text = intent.readUrl!;
      showAppSnack(
        const SnackBar(content: Text('Image uploaded successfully.')),
      );
    } catch (e) {
      showAppSnack(SnackBar(content: Text('Upload failed: $e')));
    } finally {
      if (mounted) setState(() => _isUploading = false);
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
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: SoftErpTheme.adaptFill(const Color(0xFFF1F5F9)),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
          ),
          clipBehavior: Clip.antiAlias,
          child: url.isNotEmpty
              ? PaperImage(
                  url: url,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) =>
                      Icon(Icons.image, color: SoftErpTheme.textMuted),
                )
              : Icon(Icons.image, color: SoftErpTheme.textMuted),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: TextField(
            controller: widget.controller,
            decoration: _decoration(
              'Photo URL',
              suffix: url.isNotEmpty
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
    );
  }
}
