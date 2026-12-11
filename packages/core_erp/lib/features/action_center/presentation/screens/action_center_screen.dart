import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/navigation/app_navigation.dart';
import '../../../../core/services/config_service.dart';
import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/soft_master_data.dart';
import '../../../auth/domain/auth_user.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../departments/presentation/providers/departments_provider.dart';
import '../../../departments/presentation/screens/employee_editor_dialog.dart';
import '../../domain/action_center_models.dart';
import '../providers/action_center_provider.dart';

enum _AcView { notSaved, alerts, requests, issues, imports, trash }

/// Maps the table that owns a broken reference to the sidebar nav key of the
/// screen where the user can fix it (the "Resolve" action). Tables with no
/// dedicated editor screen are omitted (Resolve is hidden for them).
const Map<String, String> _ownerNavKeys = {
  'items': 'configurator_items',
  'groups': 'configurator_groups',
  'order_items': 'orders',
  'delivery_challans': 'delivery_challans',
  'inventory_movements': 'inventory',
};

const Map<String, String> _previewNavKeys = {
  'local_items': 'configurator_items',
  'local_item_sheet_properties': 'configurator_items',
  'local_groups': 'configurator_groups',
  'local_units': 'configurator_units',
  'local_clients': 'clients',
  'local_sub_contractors': 'clients',
  'local_vendors': 'vendors',
  'local_vendor_groups': 'vendors',
  'local_departments': 'departments',
  'local_employees': 'departments',
  'local_dies': 'dies',
  'local_machines': 'machines',
  'local_die_makers': 'die_makers',
  'local_process_stages': 'process_routes',
  'local_order_items': 'orders',
  'local_delivery_challans': 'delivery_challans',
  'local_inventory_sets': 'inventory',
  'local_materials': 'inventory',
  'local_freelancer_jobs': 'jobs',
  'local_pipeline_templates': 'production',
  'local_pipeline_runs': 'production',
};

/// [key] if this workspace shows that screen, otherwise null: a table with no
/// screen of its own, or one this workspace's type leaves out (doc 19). The
/// button that would go there is then not offered, instead of doing nothing.
String? _shownNavKey(String? key) =>
    key != null && ConfigService.instance.isNavKeyAllowed(key) ? key : null;

class ActionCenterScreen extends StatefulWidget {
  const ActionCenterScreen({super.key, this.notSaved});

  /// For tests: the refused saves, instead of the signed-in user's outbox.
  final NotSavedSource? notSaved;

  /// Which tab to open on next: `not_saved` from the sidebar's sync pill.
  static final ValueNotifier<String?> openTab = ValueNotifier<String?>(null);

  @override
  State<ActionCenterScreen> createState() => _ActionCenterScreenState();
}

class _ActionCenterScreenState extends State<ActionCenterScreen> {
  _AcView _view = _AcView.alerts;
  List<OutboxEntry> _notSaved = const <OutboxEntry>[];
  Set<String> _staleIds = const <String>{};
  StreamSubscription<void>? _outboxChanges;

  NotSavedSource get _source => widget.notSaved ?? NotSavedSource.outbox;

  Future<void> _loadNotSaved() async {
    final entries = await _source.refused();
    final stale = <String>{};
    final checker = _source.isSuperseded;
    if (checker != null) {
      for (final entry in entries) {
        if (OutboxSyncEngine.isFullReplaceOperation(entry.operationType) &&
            await checker(entry)) {
          stale.add(entry.id);
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _notSaved = entries;
      _staleIds = stale;
      // Nothing refused any more: leave the empty tab for the usual one.
      if (entries.isEmpty && _view == _AcView.notSaved) _view = _AcView.alerts;
    });
  }

  void _onOpenTab() {
    if (ActionCenterScreen.openTab.value == 'not_saved') {
      ActionCenterScreen.openTab.value = null;
      setState(() => _view = _AcView.notSaved);
    }
  }

  @override
  void dispose() {
    _outboxChanges?.cancel();
    ActionCenterScreen.openTab.removeListener(_onOpenTab);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (ActionCenterScreen.openTab.value == 'not_saved') {
      ActionCenterScreen.openTab.value = null;
      _view = _AcView.notSaved;
    }
    ActionCenterScreen.openTab.addListener(_onOpenTab);
    _outboxChanges = _source.changes.listen((_) => _loadNotSaved());
    _loadNotSaved();
    // Refresh every time the screen opens so data is never stale across sessions.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<ActionCenterProvider>().refresh();
      // Pending delete requests live on AuthProvider; pull just that queue.
      context.read<AuthProvider>().refreshDeleteRequests();
      context.read<DepartmentsProvider>().load();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Consumer3<ActionCenterProvider, AuthProvider, DepartmentsProvider>(
      builder: (context, provider, auth, departments, _) {
        final canReview = auth.can('delete_requests.review');
        // Non-reviewers never see the Requests segment; keep them on a valid tab.
        if (!canReview && _view == _AcView.requests) {
          _view = _AcView.alerts;
        }
        final alerts = employeeMasterAlerts(departments.employees);
        return SoftMasterDataPage(
          title: 'Action Center',
          subtitle:
              'Complete missing employee master details, review pending delete requests, see rows an import could not save, recover deleted records, and resolve broken references.',
          action: AppButton(
            label: 'Refresh',
            icon: Icons.refresh,
            isLoading: provider.isLoading || departments.isLoading,
            onPressed: () {
              provider.refresh();
              auth.refreshDeleteRequests();
              departments.load();
            },
          ),
          toolbar: SoftMasterToolbar(
            children: [
              SoftSegmentedFilter<_AcView>(
                selected: _view,
                onChanged: (value) => setState(() => _view = value),
                options: [
                  // Only while something was refused: the one list a person
                  // must act on.
                  if (_notSaved.isNotEmpty || _view == _AcView.notSaved)
                    SoftSegmentOption(
                      value: _AcView.notSaved,
                      label: 'Not saved',
                      count: _notSaved.length,
                    ),
                  SoftSegmentOption(
                    value: _AcView.alerts,
                    label: 'Alerts',
                    count: alerts.length,
                  ),
                  if (canReview)
                    SoftSegmentOption(
                      value: _AcView.requests,
                      label: 'Delete Requests',
                      count: auth.deleteRequests.length,
                    ),
                  SoftSegmentOption(
                    value: _AcView.issues,
                    label: 'Issues',
                    count: provider.issues.length,
                  ),
                  SoftSegmentOption(
                    value: _AcView.imports,
                    label: 'Import Problems',
                    count: provider.importProblems.length,
                  ),
                  SoftSegmentOption(
                    value: _AcView.trash,
                    label: 'Trash Bin',
                    count: provider.trash.length,
                  ),
                ],
              ),
              if (_view == _AcView.issues && provider.issues.isNotEmpty)
                _CountPill(
                  errors: provider.errorCount,
                  warnings: provider.warningCount,
                ),
              if (_view == _AcView.imports)
                AppButton(
                  key: const ValueKey<String>('import-problems-dismiss-all'),
                  label: 'Dismiss all',
                  icon: Icons.done_all_rounded,
                  variant: AppButtonVariant.secondary,
                  // Drawn, not hidden: disabled while there is nothing to
                  // dismiss or the user may not delete here.
                  onPressed:
                      provider.importProblems.isEmpty ||
                          !auth.can('action_center.delete')
                      ? null
                      : () => provider.dismissImportProblems(),
                ),
            ],
          ),
          messages: [
            if (provider.errorMessage != null)
              _Banner(message: provider.errorMessage!),
            if (auth.errorMessage != null && _view == _AcView.requests)
              _Banner(message: auth.errorMessage!),
          ],
          body: _buildBody(context, provider, auth, departments, alerts),
        );
      },
    );
  }

  Widget _buildBody(
    BuildContext context,
    ActionCenterProvider provider,
    AuthProvider auth,
    DepartmentsProvider departments,
    List<EmployeeMasterAlert> alerts,
  ) {
    if (provider.isLoading && !provider.hasLoaded && _view != _AcView.alerts) {
      return const Center(child: CircularProgressIndicator());
    }
    switch (_view) {
      case _AcView.notSaved:
        return _buildNotSaved();
      case _AcView.alerts:
        return _buildAlerts(context, departments, alerts);
      case _AcView.requests:
        return _buildRequests(context, auth);
      case _AcView.issues:
        return _buildIssues(context, provider);
      case _AcView.imports:
        return _buildImportProblems(
          provider,
          canDismiss: auth.can('action_center.delete'),
        );
      case _AcView.trash:
        return _buildTrash(context, provider);
    }
  }

  Widget _buildAlerts(
    BuildContext context,
    DepartmentsProvider departments,
    List<EmployeeMasterAlert> alerts,
  ) {
    if (departments.isLoading && departments.employees.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (alerts.isEmpty) {
      return const AppEmptyState(
        icon: Icons.verified_user_outlined,
        title: 'All employee records are complete',
        message:
            'Every employee in WorkForce has their login and required details filled in.',
      );
    }
    final deptNames = <int, String>{
      for (final d in departments.departments) d.id: d.name,
    };
    return ListView.separated(
      itemCount: alerts.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final alert = alerts[index];
        final emp = alert.employee;
        final deptName = emp.departmentId == null
            ? 'Unassigned'
            : (deptNames[emp.departmentId] ??
                  'Department #${emp.departmentId}');
        return _EmployeeAlertCard(
          alert: alert,
          departmentLabel: deptName,
          onTap: () => EmployeeEditorDialog.open(
            context,
            departmentId: emp.departmentId,
            employee: emp,
            openAccount: alert.onlyMissingLogin,
          ),
        );
      },
    );
  }

  Widget _buildRequests(BuildContext context, AuthProvider auth) {
    final requests = auth.deleteRequests;
    if (requests.isEmpty) {
      return const AppEmptyState(
        icon: Icons.task_alt_outlined,
        title: 'No pending delete requests',
        message:
            'When someone requests a deletion that needs approval, it '
            'shows up here for review.',
      );
    }
    return ListView.separated(
      itemCount: requests.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final request = requests[index];
        return _DeleteRequestCard(
          request: request,
          onApprove: () => _review(context, auth, request, approve: true),
          onReject: () => _review(context, auth, request, approve: false),
        );
      },
    );
  }

  Future<void> _review(
    BuildContext context,
    AuthProvider auth,
    DeleteRequest request, {
    required bool approve,
  }) async {
    final note = await _promptReviewNote(context, approve: approve);
    if (note == null) return; // cancelled
    if (!context.mounted) return;
    final ok = await auth.reviewDeleteRequest(
      request.id,
      approve: approve,
      reviewedNote: note,
    );
    if (!context.mounted) return;
    showGlobalToast(
      ok
          ? (approve
                ? 'Approved deletion of ${request.entityLabel}.'
                : 'Rejected deletion of ${request.entityLabel}.')
          : (auth.errorMessage ?? 'Could not update the request.'),
      kind: ok ? AppToastKind.success : AppToastKind.error,
    );
  }

  Future<String?> _promptReviewNote(
    BuildContext context, {
    required bool approve,
  }) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(approve ? 'Approve deletion' : 'Reject deletion'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Note (optional)',
              hintText: 'Optional note kept on the request for tracking.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text.trim()),
              child: Text(approve ? 'Approve' : 'Reject'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildIssues(BuildContext context, ActionCenterProvider provider) {
    if (provider.issues.isEmpty) {
      return const AppEmptyState(
        icon: Icons.verified_outlined,
        title: 'No broken references',
        message: 'Every record points to something that still exists.',
      );
    }
    return ListView.separated(
      itemCount: provider.issues.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final issue = provider.issues[index];
        return _IssueCard(
          issue: issue,
          restoring: provider.isRestoring(issue.brokenTable, issue.brokenId),
          onRevert: () => _revert(context, provider, issue),
          onResolve: _shownNavKey(_ownerNavKeys[issue.ownerTable]) != null
              ? () => _resolve(context, issue)
              : null,
        );
      },
    );
  }

  Widget _buildNotSaved() {
    if (_notSaved.isEmpty) {
      return const AppEmptyState(
        icon: Icons.cloud_done_outlined,
        title: 'Every save reached the server',
        message:
            'When the server refuses something saved on this computer, it '
            'shows here with the reason, to send again or discard.',
      );
    }
    return ListView.separated(
      itemCount: _notSaved.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final entry = _notSaved[index];
        final isStale = _staleIds.contains(entry.id);
        final fixNavKey = _shownNavKey(_previewNavKeys[entry.previewTable]);
        return _NotSavedCard(
          entry: entry,
          isStale: isStale,
          onFix:
              fixNavKey == null
                  ? null
                  : () => context.read<AppNavigation>().select(fixNavKey),
          onSendAgain: isStale ? null : () => _sendAgain(entry),
          onDiscard: () => _discard(context, entry),
        );
      },
    );
  }

  Future<void> _sendAgain(OutboxEntry entry) async {
    try {
      await _source.sendAgain(entry.id);
    } on StaleOutboxRetryException catch (error) {
      if (!mounted) return;
      showAppToast(context, error.toString(), kind: AppToastKind.error);
      await _loadNotSaved();
    }
  }

  Future<void> _discard(BuildContext context, OutboxEntry entry) async {
    final label = _NotSavedCard.labelOf(entry);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Discard this save?'),
        content: Text(
          '$label was saved on this computer but the server refused it. '
          'Discarding throws away what was typed; it cannot be brought back.',
          style: const TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep'),
          ),
          TextButton(
            key: const ValueKey<String>('not-saved-discard-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (ok == true) await _source.discard(entry.id);
  }

  Widget _buildImportProblems(
    ActionCenterProvider provider, {
    required bool canDismiss,
  }) {
    final problems = provider.importProblems;
    if (problems.isEmpty) {
      return const AppEmptyState(
        icon: Icons.upload_file_outlined,
        title: 'No import problems',
        message:
            'When a client or vendor import cannot save a row, the rest still '
            'go in and that row shows up here with the reason.',
      );
    }
    return ListView.separated(
      itemCount: problems.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final problem = problems[index];
        return _ImportProblemCard(
          problem: problem,
          onDismiss: canDismiss
              ? () => provider.dismissImportProblems(id: problem.id)
              : null,
        );
      },
    );
  }

  Widget _buildTrash(BuildContext context, ActionCenterProvider provider) {
    if (provider.trash.isEmpty) {
      return const AppEmptyState(
        icon: Icons.delete_outline,
        title: 'Trash is empty',
        message: 'Deleted records will appear here and can be restored.',
      );
    }
    return ListView.separated(
      itemCount: provider.trash.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final record = provider.trash[index];
        return _TrashCard(
          record: record,
          restoring: provider.isRestoring(record.tableName, record.recordId),
          onRestore: () => _restore(
            context,
            provider,
            record.tableName,
            record.recordId,
            record.label,
          ),
        );
      },
    );
  }

  Future<void> _revert(
    BuildContext context,
    ActionCenterProvider provider,
    ActionCenterIssue issue,
  ) async {
    final ok = await provider.restore(issue.brokenTable, issue.brokenId);
    if (!context.mounted) return;
    showGlobalToast(
      ok
          ? 'Restored ${issue.brokenLabel}.'
          : (provider.errorMessage ?? 'Could not restore the record.'),
      kind: ok ? AppToastKind.success : AppToastKind.error,
    );
  }

  Future<void> _restore(
    BuildContext context,
    ActionCenterProvider provider,
    String tableName,
    int recordId,
    String label,
  ) async {
    final ok = await provider.restore(tableName, recordId);
    if (!context.mounted) return;
    showGlobalToast(
      ok
          ? 'Restored $label.'
          : (provider.errorMessage ?? 'Could not restore the record.'),
      kind: ok ? AppToastKind.success : AppToastKind.error,
    );
  }

  void _resolve(BuildContext context, ActionCenterIssue issue) {
    final navKey = _ownerNavKeys[issue.ownerTable];
    if (navKey == null) return;
    context.read<AppNavigation>().select(navKey);
  }
}

class _IssueCard extends StatelessWidget {
  const _IssueCard({
    required this.issue,
    required this.restoring,
    required this.onRevert,
    this.onResolve,
  });

  final ActionCenterIssue issue;
  final bool restoring;
  final VoidCallback onRevert;
  final VoidCallback? onResolve;

  @override
  Widget build(BuildContext context) {
    final color = issue.isError
        ? SoftErpTheme.adapt(const Color(0xFFD64545))
        : SoftErpTheme.adapt(const Color(0xFFB8860B));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        children: [
          Icon(
            issue.isError ? Icons.error_outline : Icons.warning_amber_rounded,
            color: color,
            size: 22,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SoftInlineText(issue.ownerLabel, weight: FontWeight.w700),
                const SizedBox(height: 3),
                Text(
                  'References a missing ${issue.brokenLabel} (via ${issue.brokenField})',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (onResolve != null) ...[
            SoftActionLink(label: 'Resolve', onTap: onResolve),
            const SizedBox(width: 8),
          ],
          restoring
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                )
              : SoftActionLink(label: 'Revert', onTap: onRevert),
        ],
      ),
    );
  }
}

/// Where the Not saved tab reads refused saves and acts on them: the
/// signed-in user's outbox, or a stand-in in tests.
class NotSavedSource {
  const NotSavedSource({
    required this.refused,
    required this.sendAgain,
    required this.discard,
    required this.changes,
    this.isSuperseded,
  });

  final Future<List<OutboxEntry>> Function() refused;
  final Future<void> Function(String id) sendAgain;
  final Future<void> Function(String id) discard;
  final Stream<void> changes;
  final Future<bool> Function(OutboxEntry entry)? isSuperseded;

  static final NotSavedSource outbox = NotSavedSource(
    refused: () async {
      final store = OutboxSession.instance.engine?.store;
      if (store == null) return const <OutboxEntry>[];
      return [
        for (final e in await store.unsettled())
          if (e.status == OutboxStatus.conflict) e,
      ];
    },
    sendAgain: (id) async => OutboxSession.instance.engine?.retry(id),
    discard: (id) async => OutboxSession.instance.engine?.discard(id),
    changes: OutboxSession.instance.changes,
    isSuperseded: (entry) async {
      final store = OutboxSession.instance.engine?.store;
      if (store == null) return false;
      return (await store.newerSaveFor(entry)) != null;
    },
  );
}

class _NotSavedCard extends StatelessWidget {
  const _NotSavedCard({
    required this.entry,
    this.isStale = false,
    this.onFix,
    this.onSendAgain,
    required this.onDiscard,
  });

  final OutboxEntry entry;
  final bool isStale;
  final VoidCallback? onFix;
  final VoidCallback? onSendAgain;
  final VoidCallback onDiscard;

  /// What the save was, in words: its preview's label, else its kind.
  static String labelOf(OutboxEntry entry) {
    final label = entry.preview?['label'];
    if (label is String && label.trim().isNotEmpty) return label.trim();
    return entry.operationType.replaceAll(RegExp(r'[._]'), ' ');
  }

  @override
  Widget build(BuildContext context) {
    final at = entry.createdAt.toLocal();
    final when =
        '${at.day}/${at.month}/${at.year} '
        '${at.hour.toString().padLeft(2, '0')}:'
        '${at.minute.toString().padLeft(2, '0')}';
    return Container(
      key: ValueKey<String>('not-saved-${entry.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: SoftErpTheme.dangerText.withValues(alpha: 0.5),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline_rounded,
            color: SoftErpTheme.dangerText,
            size: 22,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SoftInlineText(labelOf(entry), weight: FontWeight.w700),
                const SizedBox(height: 3),
                Text(
                  entry.lastError ?? 'The server refused this.',
                  style: TextStyle(
                    color: SoftErpTheme.dangerText,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  isStale
                      ? 'Superseded by a newer save — sending this old copy could overwrite newer edits.'
                      : 'Saved on this computer $when',
                  style: TextStyle(
                    color:
                        isStale
                            ? SoftErpTheme.adaptInk(const Color(0xFF92400E))
                            : SoftErpTheme.textSecondary,
                    fontSize: 14,
                    fontWeight: isStale ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (onFix != null) ...[
            SoftActionLink(label: 'Fix', onTap: onFix),
            const SizedBox(width: 8),
          ],
          if (!isStale && onSendAgain != null) ...[
            SoftActionLink(label: 'Send again', onTap: onSendAgain),
            const SizedBox(width: 8),
          ],
          SoftActionLink(label: 'Discard', onTap: onDiscard),
        ],
      ),
    );
  }
}

class _ImportProblemCard extends StatelessWidget {
  const _ImportProblemCard({required this.problem, this.onDismiss});

  final ImportProblem problem;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final when = problem.createdAt;
    final whenText = when == null
        ? ''
        : ' · ${when.day}/${when.month}/${when.year} '
              '${when.hour.toString().padLeft(2, '0')}:'
              '${when.minute.toString().padLeft(2, '0')}';
    final title = problem.partyName.isEmpty
        ? 'Row ${problem.rowNumber ?? '?'}'
        : problem.partyName;
    return Container(
      key: ValueKey<String>('import-problem-${problem.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        children: [
          Icon(
            Icons.upload_file_outlined,
            color: SoftErpTheme.adapt(const Color(0xFFB8860B)),
            size: 22,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SoftInlineText(title, weight: FontWeight.w700),
                const SizedBox(height: 3),
                Text(
                  problem.error,
                  style: TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${problem.kindLabel} import'
                  '${problem.fileName.isEmpty ? '' : ' · ${problem.fileName}'}'
                  '${problem.rowNumber == null ? '' : ' · row ${problem.rowNumber}'}'
                  '$whenText',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SoftActionLink(label: 'Dismiss', onTap: onDismiss),
        ],
      ),
    );
  }
}

class _TrashCard extends StatelessWidget {
  const _TrashCard({
    required this.record,
    required this.restoring,
    required this.onRestore,
  });

  final TrashedRecord record;
  final bool restoring;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        children: [
          Icon(
            Icons.restore_from_trash_outlined,
            color: SoftErpTheme.textSecondary,
            size: 22,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SoftInlineText(record.label, weight: FontWeight.w700),
                const SizedBox(height: 3),
                Text(
                  '${record.tableName} · deleted by ${record.deletedBy}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          restoring
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                )
              : SoftActionLink(label: 'Restore', onTap: onRestore),
        ],
      ),
    );
  }
}

class _DeleteRequestCard extends StatelessWidget {
  const _DeleteRequestCard({
    required this.request,
    required this.onApprove,
    required this.onReject,
  });

  final DeleteRequest request;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final requester = request.requestedByName.trim().isEmpty
        ? 'Someone'
        : request.requestedByName.trim();
    final parts = <String>[
      'Requested by $requester',
      if (request.entityType.trim().isNotEmpty) request.entityType.trim(),
      if (request.reason.trim().isNotEmpty) request.reason.trim(),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        children: [
          Icon(
            Icons.delete_forever_outlined,
            color: SoftErpTheme.adaptInk(const Color(0xFFD64545)),
            size: 22,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SoftInlineText(request.entityLabel, weight: FontWeight.w700),
                const SizedBox(height: 3),
                Text(
                  parts.join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SoftActionLink(label: 'Reject', onTap: onReject),
          const SizedBox(width: 8),
          SoftActionLink(label: 'Approve', onTap: onApprove),
        ],
      ),
    );
  }
}

class _CountPill extends StatelessWidget {
  const _CountPill({required this.errors, required this.warnings});

  final int errors;
  final int warnings;

  @override
  Widget build(BuildContext context) {
    return Text(
      '$errors error${errors == 1 ? '' : 's'} · $warnings warning${warnings == 1 ? '' : 's'}',
      style: TextStyle(
        color: SoftErpTheme.textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFDECEC)),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFF3C0C0))),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline,
            color: SoftErpTheme.adaptInk(const Color(0xFFD64545)),
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: SoftErpTheme.adaptInk(const Color(0xFF8A2E2E)),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmployeeAlertCard extends StatelessWidget {
  const _EmployeeAlertCard({
    required this.alert,
    required this.departmentLabel,
    required this.onTap,
  });

  final EmployeeMasterAlert alert;
  final String departmentLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final emp = alert.employee;
    return Container(
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: alert.missingLogin
              ? SoftErpTheme.warningBorder
              : SoftErpTheme.border,
        ),
        boxShadow: SoftErpTheme.raisedShadow,
      ),
      child: InkWell(
        key: ValueKey<String>('action-center-employee-alert-${emp.id}'),
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: SoftErpTheme.accentSoft,
                child: Text(
                  emp.name.isNotEmpty ? emp.name[0].toUpperCase() : '?',
                  style: TextStyle(
                    color: SoftErpTheme.accentDarkInk,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            emp.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: SoftErpTheme.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: SoftErpTheme.cardSurfaceAlt,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            departmentLabel,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: SoftErpTheme.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final field in alert.missingFields)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: field == 'Login'
                                  ? SoftErpTheme.adapt(const Color(0xFFFEF3C7))
                                  : SoftErpTheme.cardSurfaceAlt,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: field == 'Login'
                                    ? SoftErpTheme.adapt(
                                        const Color(0xFFF59E0B),
                                      )
                                    : SoftErpTheme.border,
                              ),
                            ),
                            child: Text(
                              'Missing $field',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: field == 'Login'
                                    ? SoftErpTheme.adaptInk(
                                        const Color(0xFF92400E),
                                      )
                                    : SoftErpTheme.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              AppButton(
                label: alert.onlyMissingLogin ? 'Create Login' : 'Complete',
                icon: alert.onlyMissingLogin
                    ? Icons.manage_accounts_outlined
                    : Icons.edit_outlined,
                variant: AppButtonVariant.secondary,
                dense: true,
                onPressed: onTap,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
