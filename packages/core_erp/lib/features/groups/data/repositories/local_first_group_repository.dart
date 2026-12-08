import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../domain/group_definition.dart';
import '../../domain/group_inputs.dart';
import '../../domain/group_overview.dart';
import '../models/group_api_models.dart';
import 'group_repository.dart';

/// Serves the groups list from the local replica, everything else from the
/// network — the pattern of LocalFirstItemRepository.
///
/// The row is the server's own list payload, parsed by the same `fromJson` the
/// network path uses. The replica answers only once hydrated, only when it has
/// rows, and only when it is not known to be behind on this table (a live change
/// it has not applied, or a write this client just made) — see
/// ReplicaFreshness. Otherwise the network answers, as it always did.
class LocalFirstGroupRepository implements GroupRepository {
  LocalFirstGroupRepository({
    required GroupRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    OutboxSyncEngine? Function()? outbox,
    ReplicaReader? reader,
    DateTime Function()? clock,
  }) : _remote = remote,
       _reader =
           reader ?? ReplicaReader(replica: replica, isHydrated: isHydrated),
       _outbox = outbox ?? (() => OutboxSession.instance.engine),
       _clock = clock ?? DateTime.now;

  final GroupRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  @override
  Future<void> init() => _remote.init();

  // The replica holds the list without covers, so only that variant is local.
  // The server's order: `is_archived ASC, LOWER(name) ASC`.
  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async {
    final local = await _reader.readAll<GroupDefinition>(
      'local_groups',
      orderBy: 'is_archived ASC, LOWER(name) ASC',
      fromJson: (json) => GroupDto.fromJson(json).toDomain(),
    );
    if (!withCovers) return local ?? _remote.getGroups();
    // Covers come from the server only. A group saved here and not sent yet
    // joins its list; with the line down the copy answers, without covers,
    // rather than an error over a group just made (doc 18).
    try {
      final remote = await _remote.getGroups(withCovers: true);
      final known = {for (final g in remote) g.id};
      return [
        ...remote,
        for (final g in local ?? const <GroupDefinition>[])
          if (g.id < 0 && !known.contains(g.id)) g,
      ];
    } catch (_) {
      if (local != null) return local;
      rethrow;
    }
  }

  @override
  Future<GroupOverview> getGroupOverview(int groupId) => _remote.getGroupOverview(groupId);

  @override
  Future<GroupDefinition> createGroup(CreateGroupInput input) async {
    // Saved on this computer, sent by the queue (doc 18): a Group and a Type
    // typed on the item sheet, and the part filed under them, all go in one
    // Save with the line down.
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.createGroup(input));
    final q = QueuedSave(engine);
    final body = CreateGroupRequest.fromInput(input).toJson();
    body['parentGroupId'] = await q.ref(body['parentGroupId']);
    final parent = input.parentGroupId ?? await _primaryFor(input);
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: 'local_groups',
      operationType: 'groups.create',
      method: 'POST',
      endpoint: '/api/groups',
      body: body,
      row: (_) => <String, dynamic>{
        ...body,
        'name': input.name.trim(),
        'parentGroupId': parent,
        'isArchived': false,
        'usageCount': 0,
        'itemCount': 0,
        'machineCount': 0,
        'createdAt': stamp,
        'updatedAt': stamp,
      },
      label: 'Group ${input.name.trim()}',
    );
    return GroupDto.fromJson(saved.row).toDomain();
  }

  /// Where the server files a new top-level group (modules/items/save.js):
  /// under "Primary Group" of its kind — except a combination, or a group
  /// that is itself one of the defaults.
  Future<int?> _primaryFor(CreateGroupInput input) async {
    const own = {'Primary Group', 'Raw material', 'Raw Materials', 'Scrap'};
    if (input.groupStructure == 'combination' || own.contains(input.name.trim())) {
      return null;
    }
    final all = await getGroups();
    for (final group in all) {
      if (group.parentGroupId == null &&
          group.name == 'Primary Group' &&
          group.groupType == input.groupType) {
        return group.id;
      }
    }
    return null;
  }

  @override
  Future<GroupDefinition> updateGroup(UpdateGroupInput input) => _wrote(_remote.updateGroup(input));

  @override
  Future<void> deleteGroup(int id) => _wrote(_remote.deleteGroup(id));

  @override
  Future<GroupDefinition> archiveGroup(int id) => _wrote(_remote.archiveGroup(id));

  @override
  Future<GroupDefinition> restoreGroup(int id) => _wrote(_remote.restoreGroup(id));

  // Moves items between groups: the items' rows change as well as the counts.
  @override
  Future<int> assignItemsToGroup(int groupId, List<int> itemIds) =>
      _wrote(_remote.assignItemsToGroup(groupId, itemIds));

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network.
  Future<T> _wrote<T>(Future<T> write) =>
      write.whenComplete(() {
        for (final table in const <String>['local_groups', 'local_items']) {
          _reader.wrote(table);
        }
      });
}
