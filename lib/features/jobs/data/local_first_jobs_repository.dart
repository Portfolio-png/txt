import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/sync/outbox_session.dart';
import 'package:core_erp/core/sync/pending_overlay.dart';
import 'package:core_erp/core/sync/queued_save.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/freelancer_job.dart';
import 'jobs_repository.dart';

/// Serves the freelancer jobs board from the local replica and queues job &
/// batch writes via [OutboxSyncEngine.record]
/// (Docs/architecture/18-local-first-writes.md, Phase 4).
class LocalFirstJobsRepository implements JobsRepository {
  LocalFirstJobsRepository({
    required JobsRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    PendingOverlay? overlay,
    DateTime Function()? clock,
  }) : _remote = remote,
       _reader = ReplicaReader(
         replica: replica,
         isHydrated: isHydrated,
         overlay: overlay ?? PendingOverlay.instance,
       ),
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final JobsRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  static const String _jobsTable = 'local_freelancer_jobs';
  static const String _batchesTable = 'local_freelancer_job_batches';
  static const String _tasksTable = 'local_freelancer_job_tasks';

  @override
  String get baseUrl => _remote.baseUrl;

  @override
  Future<JobsData> getJobsData() async {
    final results = await Future.wait([
      _reader.readAll<FreelancerJobBatch>(
        _batchesTable,
        orderBy: 'id ASC',
        fromJson: FreelancerJobBatch.fromJson,
      ),
      _reader.readAll<FreelancerJob>(
        _jobsTable,
        orderBy: 'id ASC',
        fromJson: FreelancerJob.fromJson,
      ),
      _reader.readAll<FreelancerJobTask>(
        _tasksTable,
        orderBy: 'id ASC',
        fromJson: FreelancerJobTask.fromJson,
      ),
    ]);
    final batches = results[0] as List<FreelancerJobBatch>?;
    final jobs = results[1] as List<FreelancerJob>?;
    final tasks = results[2] as List<FreelancerJobTask>?;
    if (batches != null || jobs != null || tasks != null) {
      return JobsData(
        batches: batches ?? const <FreelancerJobBatch>[],
        jobs: jobs ?? const <FreelancerJob>[],
        tasks: tasks ?? const <FreelancerJobTask>[],
      );
    }
    return _remote.getJobsData();
  }

  @override
  Future<FreelancerJob> createJob(int itemId, int quantity) async {
    final engine = _outbox();
    if (engine == null) {
      return _wrote(_remote.createJob(itemId, quantity));
    }
    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _jobsTable,
      operationType: 'jobs.create',
      method: 'POST',
      endpoint: '/api/freelancer-jobs',
      body: <String, dynamic>{
        'item_id': await q.ref(itemId),
        'quantity': quantity,
      },
      row: (tempId) => <String, dynamic>{
        'id': tempId,
        'batch_id': null,
        'item_id': itemId,
        'quantity': quantity,
        'status': 'pending',
        'payout_balance': 0.0,
        'created_at': stamp,
        'updated_at': stamp,
        'rejected_quantity': 0.0,
        'rejection_note': '',
      },
      label: 'Create job ($quantity pcs)',
    );
    return FreelancerJob.fromJson(saved.row);
  }

  @override
  Future<FreelancerJobBatch> createBatch(
    int freelancerId,
    List<int> jobIds,
  ) async {
    final engine = _outbox();
    if (engine == null) {
      return _wrote(_remote.createBatch(freelancerId, jobIds));
    }
    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final batchNo = 'Pending (${_clock().millisecondsSinceEpoch})';
    final existingJobs = <int, Map<String, dynamic>>{};
    for (final rawJobId in jobIds) {
      final jobKey = await q.keyOf(rawJobId) ?? rawJobId;
      final row = await _reader.readOne<Map<String, dynamic>>(
        _jobsTable,
        keyColumn: 'id',
        key: jobKey,
        fromJson: (json) => json,
        evenIfBehind: true,
      );
      if (row != null) existingJobs[jobKey] = row;
    }

    late Map<String, dynamic> shown;
    await engine.record(
      operationType: 'jobs.batches.create',
      method: 'POST',
      endpoint: '/api/freelancer-jobs/batches',
      body: <String, dynamic>{
        'freelancer_id': await q.ref(freelancerId),
        'job_ids': await q.refs(jobIds),
      },
      preview: (tempId) {
        shown = <String, dynamic>{
          'id': tempId,
          'freelancer_id': freelancerId,
          'batch_number': batchNo,
          'status': 'assigned',
          'created_at': stamp,
          'updated_at': stamp,
        };
        return OutboxPreview.upsert(
          table: _batchesTable,
          key: tempId,
          row: shown,
          label: 'Assign ${jobIds.length} job(s)',
          also: <OutboxPreview>[
            for (final entry in existingJobs.entries)
              OutboxPreview.upsert(
                table: _jobsTable,
                key: entry.key,
                row: <String, dynamic>{
                  ...entry.value,
                  'batch_id': tempId,
                  'updated_at': stamp,
                },
                label: 'Assign job ${entry.key}',
              ),
          ],
        );
      },
    );
    return FreelancerJobBatch.fromJson(shown);
  }

  @override
  Future<FreelancerJob> updateJobStatus(int id, String status) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.updateJobStatus(id, status));
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final stored = await _reader.readOne<Map<String, dynamic>>(
      _jobsTable,
      keyColumn: 'id',
      key: key,
      fromJson: (json) => json,
      evenIfBehind: true,
    );
    if (stored == null) return _wrote(_remote.updateJobStatus(id, status));
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _jobsTable,
      operationType: 'jobs.update',
      method: 'PUT',
      endpoint: '/api/freelancer-jobs/${await engine.pathId(id)}',
      body: <String, dynamic>{'status': status},
      id: key,
      row: (_) => <String, dynamic>{
        ...stored,
        'status': status,
        'updated_at': stamp,
      },
      label: 'Mark job $status',
    );
    return FreelancerJob.fromJson(saved.row);
  }

  @override
  Future<void> deleteJob(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.deleteJob(id));
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    await engine.record(
      operationType: 'jobs.delete',
      method: 'DELETE',
      endpoint: '/api/freelancer-jobs/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _jobsTable,
        key: key,
        label: 'Delete job #$id',
      ),
    );
  }

  /// Card tokens are signed with a server-only secret.
  @override
  Future<String> portalToken(String barcodeId) => _remote.portalToken(barcodeId);

  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    _reader.wrote(_batchesTable);
    _reader.wrote(_jobsTable);
    _reader.wrote(_tasksTable);
  });
}
