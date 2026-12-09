import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/domain/address_parts.dart';
import '../../../../core/domain/delete_all.dart';
import '../../../../core/sync/generic_upload_step.dart';
import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../domain/vendor_definition.dart';
import '../../domain/vendor_group.dart';
import '../../domain/vendor_inputs.dart';
import 'api_vendor_repository.dart';
import 'vendor_repository.dart';

/// Serves the vendors list from the local replica, everything else from the
/// network — the pattern of LocalFirstItemRepository.
///
/// The row is the server's own list payload, parsed by the same `fromJson` the
/// network path uses. The replica answers only once hydrated, only when it has
/// rows, and only when it is not known to be behind on this table (a live change
/// it has not applied, or a write this client just made) — see
/// ReplicaFreshness. Otherwise the network answers, as it always did.
class LocalFirstVendorRepository
    implements VendorRepository, VendorGroupRepository, DeletesAll {
  LocalFirstVendorRepository({
    required VendorRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    required VendorDefinition Function(Map<String, dynamic>) fromJson,
    OutboxSyncEngine? Function()? outbox,
    ReplicaReader? reader,
    DateTime Function()? clock,
  }) : _remote = remote,
       _reader =
           reader ?? ReplicaReader(replica: replica, isHydrated: isHydrated),
       _fromJson = fromJson,
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final VendorRepository _remote;
  final ReplicaReader _reader;
  final VendorDefinition Function(Map<String, dynamic>) _fromJson;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  static const String _table = 'local_vendors';

  @override
  Future<void> init() => _remote.init();

  // The server's order: `is_archived ASC, LOWER(name) ASC, id ASC`.
  @override
  Future<List<VendorDefinition>> getVendors() async {
    final local = await _reader.readAll<VendorDefinition>(
      'local_vendors',
      orderBy:
          "json_extract(raw_payload_json, '\$.isArchived') ASC, LOWER(name) ASC, id ASC",
      fromJson: _fromJson,
    );
    return local ?? _remote.getVendors();
  }

  @override
  Future<VendorDefinition?> getVendor(int id) async {
    final local = await _reader.readOne<VendorDefinition>(
      'local_vendors',
      keyColumn: 'id',
      key: id,
      fromJson: _fromJson,
    );
    return local ?? _remote.getVendor(id);
  }

  static bool _same(String a, String b) =>
      a.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ') ==
      b.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static String _gst(String value) =>
      value.toUpperCase().replaceAll(RegExp(r'\s+'), '');

  /// The server's rule (vendors/service findVendorDuplicate), made here and
  /// now from the copy: the same name is refused; the same GST number only
  /// at the same address. The server still checks when the save arrives.
  Future<void> _refuseDuplicate({
    required String name,
    required String gstNumber,
    required String address,
    int? excludeId,
  }) async {
    final known = await _reader.readAll<VendorDefinition>(
      _table,
      orderBy: 'id',
      fromJson: _fromJson,
    );
    if (known == null) return;
    final gst = _gst(gstNumber);
    final where = normalizeAddressForMatch(address);
    for (final v in known) {
      if (excludeId != null && v.id == excludeId) continue;
      if (_same(v.name, name)) {
        throw const VendorApiException(
          'A vendor with the same name already exists.',
        );
      }
      if (gst.isNotEmpty &&
          _gst(v.gstNumber) == gst &&
          normalizeAddressForMatch(v.address) == where) {
        throw const VendorApiException(
          'A vendor with the same GST number at the same address already exists.',
        );
      }
    }
  }

  /// Saved on this computer, sent by the queue (doc 18): the editor closes
  /// at once and the list shows the vendor; a refusal comes back red in the
  /// Action Center's Not saved tab.
  @override
  Future<VendorDefinition> createVendor(CreateVendorInput input) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.createVendor(input));
    final name = input.name.trim();
    await _refuseDuplicate(
      name: name,
      gstNumber: input.gstNumber,
      address: input.addressParts?.oneLine ?? input.address,
    );
    final body = ApiVendorRepository.createBody(input);
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await QueuedSave(engine).save(
      table: _table,
      operationType: 'vendors.create',
      method: 'POST',
      endpoint: '/api/vendors',
      body: body,
      row: (_) => <String, dynamic>{
        ...body,
        'name': name,
        'address': input.addressParts?.oneLine ?? input.address,
        'vendorGroupId': input.vendorGroupId,
        'isArchived': false,
        'usageCount': 0,
        'createdAt': stamp,
        'updatedAt': stamp,
      },
      label: 'Vendor $name',
    );
    return _fromJson(saved.row);
  }

  @override
  Future<VendorDefinition> updateVendor(UpdateVendorInput input) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(input.id);
    if (engine == null || stored == null) {
      GenericUploadStep.refuseWaitingFiles([input.logoUrl, input.photoUrl]);
      return _wrote(_remote.updateVendor(input));
    }
    final name = input.name.trim();
    await _refuseDuplicate(
      name: name,
      gstNumber: input.gstNumber,
      address: input.addressParts?.oneLine ?? input.address,
      excludeId: input.id,
    );
    final body = ApiVendorRepository.updateBody(input);
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: _table,
      operationType: 'vendors.update',
      method: 'PATCH',
      endpoint: '/api/vendors/${await q.ref(input.id)}',
      body: body,
      id: input.id,
      row: (_) => <String, dynamic>{
        ...stored,
        ...body,
        'name': name,
        'address': input.addressParts?.oneLine ?? input.address,
        'updatedAt': _clock().toUtc().toIso8601String(),
      },
      label: 'Vendor $name',
    );
    return _fromJson(saved.row);
  }

  @override
  Future<void> deleteVendor(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.deleteVendor(id));
    final stored = await _stored(id);
    final key = await QueuedSave(engine).keyOf(id) ?? id;
    await engine.record(
      operationType: 'vendors.delete',
      method: 'DELETE',
      endpoint: '/api/vendors/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: key,
        label: 'Removed ${stored?['name'] ?? 'vendor'}',
      ),
    );
  }

  /// The vendor's row as this computer holds it, queued saves included.
  Future<Map<String, dynamic>?> _stored(int id) => _reader.readOne(
    _table,
    keyColumn: 'id',
    key: id,
    fromJson: (json) => json,
    evenIfBehind: true,
  );

  @override
  Future<DeleteAllResult> deleteAll(String confirm) {
    final remote = _remote;
    if (remote is! DeletesAll) {
      throw UnsupportedError('This vendor store cannot delete all.');
    }
    return _wrote((remote as DeletesAll).deleteAll(confirm));
  }

  // Groups are small and not replicated: always the network.
  VendorGroupRepository? get _groups => _remote is VendorGroupRepository
      ? _remote as VendorGroupRepository
      : null;

  @override
  Future<List<VendorGroup>> getVendorGroups() async =>
      await _groups?.getVendorGroups() ?? const <VendorGroup>[];

  @override
  Future<VendorGroup> createVendorGroup(String name) =>
      _groups!.createVendorGroup(name);

  @override
  Future<VendorGroup> renameVendorGroup(int id, String name) =>
      _groups!.renameVendorGroup(id, name);

  @override
  Future<void> setVendorGroupMembers(int id, List<int> vendorIds) async {
    // Groups go straight to the server: a vendor saved here and not numbered
    // yet cannot be named in one.
    final engine = _outbox();
    final ids = <int>[
      for (final v in vendorIds)
        engine == null ? v : (await QueuedSave(engine).keyOf(v) ?? v),
    ];
    if (ids.any((v) => v < 0)) {
      throw const VendorApiException(
        'A vendor saved on this computer is still on its way to the server — '
        'put it in the group once it has arrived.',
      );
    }
    return _wrote(_groups!.setVendorGroupMembers(id, ids));
  }

  /// Its vendors change too, so the vendors list reads from the network until
  /// the replica has them.
  @override
  Future<void> deleteVendorGroup(int id) =>
      _wrote(_groups!.deleteVendorGroup(id));

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network.
  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    for (final table in const <String>['local_vendors']) {
      _reader.wrote(table);
    }
  });
}
