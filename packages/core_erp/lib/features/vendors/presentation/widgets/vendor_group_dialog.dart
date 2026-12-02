import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/widgets/form_card.dart';
import '../../domain/vendor_definition.dart';
import '../../domain/vendor_group.dart';
import '../providers/vendors_provider.dart';

/// Make or change a vendor group (owner, 2026-12-02): its name, and which
/// vendors are in it — "a list option to add vendors available or ungrouped
/// to new group with +, X".
///
///   ┌ Name ──────────────────────┐
///   ┌ In this group ─┐ ┌ Available ─────────┐
///   │ Alpha Steel  × │ │ 🔍 search           │
///   │ Beta Boxes   × │ │ Gamma Paints      + │
///   └────────────────┘ │ Delta  (in Tools) + │
///                      └─────────────────────┘
///
/// Nothing is written until Save: then the group is made or renamed and holds
/// exactly the left list. A vendor added from another group leaves that
/// group.
class VendorGroupDialog extends StatefulWidget {
  const VendorGroupDialog({super.key, this.group});

  final VendorGroup? group;

  /// Returns true when something was saved.
  static Future<bool> open(BuildContext context, {VendorGroup? group}) async {
    final saved = await showErpFormDialog<bool>(
      context,
      maxWidth: 960,
      maxHeight: 720,
      child: ChangeNotifierProvider<VendorsProvider>.value(
        value: context.read<VendorsProvider>(),
        child: VendorGroupDialog(group: group),
      ),
    );
    return saved == true;
  }

  @override
  State<VendorGroupDialog> createState() => _VendorGroupDialogState();
}

class _VendorGroupDialogState extends State<VendorGroupDialog> {
  late final TextEditingController _name;
  final TextEditingController _search = TextEditingController();
  late final Set<int> _members;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.group?.name ?? '');
    final groupId = widget.group?.id;
    _members = {
      if (groupId != null)
        for (final v in context.read<VendorsProvider>().vendors)
          if (v.vendorGroupId == groupId) v.id,
    };
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await context.read<VendorsProvider>().saveGroup(
      id: widget.group?.id,
      name: _name.text,
      vendorIds: _members.toList(),
    );
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _saving = false;
        _error = error;
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<VendorsProvider>();
    final all = [
      for (final v in provider.vendors)
        if (!v.isArchived) v,
    ];
    final inGroup = [for (final v in all) if (_members.contains(v.id)) v];
    final query = _search.text.trim().toLowerCase();
    final available = [
      for (final v in all)
        if (!_members.contains(v.id) &&
            (query.isEmpty ||
                v.name.toLowerCase().contains(query) ||
                v.alias.toLowerCase().contains(query)))
          v,
    ];
    // Ungrouped first, as that is where a new group's vendors come from.
    available.sort((a, b) {
      final ag = a.vendorGroupId == null ? 0 : 1;
      final bg = b.vendorGroupId == null ? 0 : 1;
      if (ag != bg) return ag - bg;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    return ErpFormScaffold(
      title: widget.group == null ? 'New Vendor Group' : 'Edit Vendor Group',
      onClose: () => Navigator.of(context).maybePop(),
      errorBanner: _error == null
          ? null
          : ErpFormMessageBanner(message: _error!, isError: true),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FormCard(
            keyPrefix: 'vendor-group-section',
            title: 'Group',
            caption: 'What this group is called',
            icon: Icons.folder_rounded,
            child: FormFieldGrid(
              fields: [
                FormBox(
                  fieldKey: const ValueKey<String>('vendor-group-name-field'),
                  controller: _name,
                  label: 'Group name',
                  required: true,
                  textCapitalization: TextCapitalization.words,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 380,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: FormCard(
                    keyPrefix: 'vendor-group-section',
                    title: 'In this group',
                    caption: '${inGroup.length} vendor${inGroup.length == 1 ? '' : 's'}',
                    icon: Icons.check_circle_rounded,
                    fill: true,
                    child: inGroup.isEmpty
                        ? const _Hint('Nothing yet — add vendors with + on the right.')
                        : ListView(
                            key: const ValueKey<String>('vendor-group-members'),
                            children: [
                              for (final v in inGroup)
                                _VendorLine(
                                  key: ValueKey<String>('vendor-group-member-${v.id}'),
                                  vendor: v,
                                  icon: Icons.close_rounded,
                                  tooltip: 'Take out of this group',
                                  onTap: _saving
                                      ? null
                                      : () => setState(() => _members.remove(v.id)),
                                ),
                            ],
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FormCard(
                    keyPrefix: 'vendor-group-section',
                    title: 'Available',
                    caption: 'Ungrouped first, then vendors in other groups',
                    icon: Icons.add_circle_outline_rounded,
                    fill: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          key: const ValueKey<String>('vendor-group-search'),
                          controller: _search,
                          decoration: const InputDecoration(
                            isDense: true,
                            prefixIcon: Icon(Icons.search_rounded, size: 20),
                            hintText: 'Search vendors',
                          ),
                        ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: available.isEmpty
                              ? _Hint(
                                  all.isEmpty
                                      ? 'No vendors yet.'
                                      : query.isEmpty
                                      ? 'Every vendor is in this group.'
                                      : 'No vendor matches "${_search.text.trim()}".',
                                )
                              : ListView(
                                  key: const ValueKey<String>('vendor-group-available'),
                                  children: [
                                    for (final v in available)
                                      _VendorLine(
                                        key: ValueKey<String>('vendor-group-add-${v.id}'),
                                        vendor: v,
                                        note: v.vendorGroupId == null
                                            ? null
                                            : 'in ${provider.groupById(v.vendorGroupId)?.name ?? 'another group'}',
                                        icon: Icons.add_rounded,
                                        tooltip: v.vendorGroupId == null
                                            ? 'Add to this group'
                                            : 'Move to this group',
                                        onTap: _saving
                                            ? null
                                            : () => setState(() => _members.add(v.id)),
                                      ),
                                  ],
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      footer: Wrap(
        alignment: WrapAlignment.end,
        spacing: 12,
        children: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.secondary,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          AppButton(
            key: const ValueKey<String>('vendor-group-save'),
            label: widget.group == null ? 'Create Group' : 'Save Group',
            icon: Icons.save_outlined,
            isLoading: _saving,
            onPressed: _save,
          ),
        ],
      ),
    );
  }
}

class _VendorLine extends StatelessWidget {
  const _VendorLine({
    super.key,
    required this.vendor,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.note,
  });

  final VendorDefinition vendor;
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final String? note;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        vendor.displayLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: SoftErpTheme.textPrimary,
                        ),
                      ),
                      if (note != null)
                        Text(
                          note!,
                          style: const TextStyle(
                            fontSize: 13,
                            color: SoftErpTheme.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: tooltip,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(icon, size: 20, color: SoftErpTheme.accent),
                  onPressed: onTap,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
      ),
    ),
  );
}
