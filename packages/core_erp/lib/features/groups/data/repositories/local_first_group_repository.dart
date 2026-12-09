import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../../../core/sync/same_record.dart';
import '../../domain/group_definition.dart';
import '../../domain/group_inputs.dart';
import '../../domain/group_overview.dart';
import '../models/group_api_models.dart';
import 'api_group_repository.dart' show GroupApiException;
import 'group_repository.dart';

/// Serves the groups list from the local replica and queues all group writes
/// through [OutboxSyncEngine] (Docs/architecture/18-local-first-writes.md).
///
/// The row is the server's own list payload, parsed by the same `fromJson` the
/// network path uses. Without a queue (tests, demo, or before sign-in), or when
/// the target record is not in the copy yet, writes fall back to [_remote].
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

  static const String _table = 'local_groups';
  static const String _itemsTable = 'local_items';

  @override
  Future<void> init() => _remote.init();

  // The replica holds the list without covers, so only that variant is local.
  // The server's order: `is_archived ASC, LOWER(name) ASC`.
  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async {
    final local = await _reader.readAll<GroupDefinition>(
      _table,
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
  Future<GroupOverview> getGroupOverview(int groupId) async {
    if (groupId >= 0) {
      try {
        return await _remote.getGroupOverview(groupId);
      } catch (_) {
        final local = await _localOverview(groupId);
        if (local != null) return local;
        rethrow;
      }
    }
    final local = await _localOverview(groupId);
    if (local != null) return local;
    return _remote.getGroupOverview(groupId);
  }

  Future<GroupOverview?> _localOverview(int groupId) async {
    final groups = await _knownGroups();
    if (groups == null) return null;
    GroupDefinition? target;
    for (final g in groups) {
      if (g.id == groupId) {
        target = g;
        break;
      }
    }
    if (target == null) return null;
    final byId = <int, GroupDefinition>{for (final g in groups) g.id: g};
    final lineage = <GroupChild>[];
    final seen = <int>{};
    GroupDefinition? cur = target;
    while (cur != null && seen.add(cur.id)) {
      lineage.insert(
        0,
        GroupChild(
          groupId: cur.id,
          name: cur.name,
          structure: cur.groupStructure,
          itemCount: cur.itemCount,
        ),
      );
      cur = cur.parentGroupId == null ? null : byId[cur.parentGroupId];
    }
    final children = [
      for (final g in groups)
        if (g.parentGroupId == groupId && !g.isArchived)
          GroupChild(
            groupId: g.id,
            name: g.name,
            structure: g.groupStructure,
            itemCount: g.itemCount,
          ),
    ];
    final itemsRows =
        await _reader.readAll<Map<String, dynamic>>(
          _itemsTable,
          orderBy: 'id',
          fromJson: (json) => json,
        ) ??
        const <Map<String, dynamic>>[];
    final isCombo = target.groupStructure == 'combination';
    final overviewItems = <GroupOverviewItem>[];
    for (final row in itemsRows) {
      if (row['isArchived'] == true) continue;
      final comboIds = [
        for (final v in (row['combinationGroupIds'] as List<dynamic>? ?? const []))
          if (v is num) v.toInt(),
      ];
      final matches = isCombo
          ? comboIds.contains(groupId)
          : row['groupId'] == groupId;
      if (!matches) continue;
      overviewItems.add(
        GroupOverviewItem(
          itemId: (row['id'] as num?)?.toInt() ?? 0,
          name: '${row['displayName'] ?? row['name'] ?? ''}'.trim(),
          photoUrl: '${row['photoUrl'] ?? ''}',
          unitName: '${row['unitName'] ?? ''}',
          isVariant: row['baseItemId'] != null,
          baseItemId: (row['baseItemId'] as num?)?.toInt(),
        ),
      );
    }
    return GroupOverview(
      group: target,
      items: overviewItems,
      children: children,
      lineage: lineage,
      summary: GroupSummary(
        itemCount: overviewItems.length,
        variantCount: overviewItems.where((i) => i.isVariant).length,
        withPhotoCount: overviewItems.where((i) => i.hasPhoto).length,
      ),
      itemSource: isCombo ? GroupItemSource.curated : GroupItemSource.owned,
    );
  }

  @override
  Future<GroupDefinition> createGroup(CreateGroupInput input) async {
    // Saved on this computer, sent by the queue (doc 18): a Group and a Type
    // typed on the item sheet, and the part filed under them, all go in one
    // Save with the line down.
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.createGroup(input));
    _refuseWhatTheServerRefuses(
      name: input.name,
      unitId: input.unitId,
      groupType: input.groupType,
      groupStructure: input.groupStructure,
    );
    final q = QueuedSave(engine);
    final body = CreateGroupRequest.fromInput(input).toJson();
    body['parentGroupId'] = await q.ref(body['parentGroupId']);
    body['unitId'] = await q.ref(body['unitId']);
    final parent = input.parentGroupId ?? await _primaryFor(input);
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _table,
      operationType: 'groups.create',
      method: 'POST',
      endpoint: '/api/groups',
      body: body,
      row: (_) => <String, dynamic>{
        ...body,
        'name': input.name.trim(),
        'parentGroupId': parent,
        'unitId': input.unitId,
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

  /// The server refuses these every time (backend/modules/items/save.js
  /// saveGroup). Queued, one used to hold every save behind it on a 500
  /// (Q1, L31); here it is refused before it is saved.
  static void _refuseWhatTheServerRefuses({
    required String name,
    required int? unitId,
    required String groupType,
    required String groupStructure,
  }) {
    if (name.trim().isEmpty) {
      throw const GroupApiException('name is required.');
    }
    final structure = groupStructure.toLowerCase();
    final needsUnit = structure != 'combination' &&
        structure != 'component' &&
        groupType != 'machine';
    // The server reads 0 as none too (`unitId ? Number(unitId) : null`).
    if (needsUnit && (unitId == null || unitId == 0)) {
      throw const GroupApiException('Pick a unit for this group.');
    }
  }

  /// Whether [other] is the group [self] names. A group made here goes by its
  /// temp id until the server numbers it, and by the server's id after; a
  /// screen may still hold either (Q3). Without this a group saved twice met
  /// itself as "the same name already exists here".
  Future<bool> _same(QueuedSave q, int other, int self) =>
      q.sameRecord(other, self);

  /// Where the server files a new top-level group (modules/items/save.js):
  /// under "Primary Group" of its kind — except a combination, or a group
  /// that is itself one of the defaults.
  Future<int?> _primaryFor(CreateGroupInput input) => _primaryForFields(
    name: input.name,
    groupType: input.groupType,
    groupStructure: input.groupStructure,
  );

  Future<int?> _primaryForFields({
    required String name,
    required String groupType,
    required String groupStructure,
    int? excludeId,
  }) async {
    const own = {'Primary Group', 'Raw material', 'Raw Materials', 'Scrap'};
    if (groupStructure == 'combination' || own.contains(name.trim())) {
      return null;
    }
    final all = await getGroups();
    for (final group in all) {
      if (group.id == excludeId) continue;
      if (group.parentGroupId == null &&
          group.name == 'Primary Group' &&
          group.groupType == groupType) {
        return group.id;
      }
    }
    return null;
  }

  static String _norm(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  Future<Map<String, dynamic>?> _stored(int id) => _reader.readOne(
    _table,
    keyColumn: 'id',
    key: id,
    fromJson: (json) => json,
    evenIfBehind: true,
  );

  Future<List<GroupDefinition>?> _knownGroups() =>
      _reader.readAll<GroupDefinition>(
        _table,
        orderBy: 'id',
        fromJson: (json) => GroupDto.fromJson(json).toDomain(),
      );

  bool _wouldCreateCycle(
    List<GroupDefinition> known,
    int groupId,
    int? parentId,
  ) {
    if (parentId == null) return false;
    final byId = <int, int?>{for (final g in known) g.id: g.parentGroupId};
    var current = parentId;
    final seen = <int>{};
    while (seen.add(current)) {
      if (current == groupId) return true;
      final next = byId[current];
      if (next == null) return false;
      current = next;
    }
    return true;
  }

  Future<int> _activeItemCount(int groupId, Map<String, dynamic> stored) async {
    final items = await _reader.readAll<Map<String, dynamic>>(
      _itemsTable,
      orderBy: 'id',
      fromJson: (json) => json,
    );
    if (items != null) {
      final engine = _outbox();
      final q = engine == null ? null : QueuedSave(engine);
      var count = 0;
      for (final row in items) {
        final gid = row['groupId'];
        if (row['isArchived'] == true || gid is! int) continue;
        if (gid == groupId || (q != null && await _same(q, gid, groupId))) {
          count++;
        }
      }
      return count;
    }
    return (stored['itemCount'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<GroupDefinition> updateGroup(UpdateGroupInput input) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(input.id);
    if (engine == null || stored == null) {
      return _wrote(_remote.updateGroup(input));
    }
    final name = input.name.trim();
    _refuseWhatTheServerRefuses(
      name: name,
      unitId: input.unitId,
      groupType: input.groupType,
      groupStructure: input.groupStructure,
    );
    final q = QueuedSave(engine);
    final systemKey = stored['systemKey'] as String?;
    final parent =
        input.parentGroupId ??
        (systemKey != null
            ? stored['parentGroupId'] as int?
            : await _primaryForFields(
                name: name,
                groupType: input.groupType,
                groupStructure: input.groupStructure,
                excludeId: input.id,
              ));
    if (parent != null && await _same(q, parent, input.id)) {
      throw const GroupApiException('A group cannot be its own parent.');
    }
    if (systemKey != null) {
      final sameName = _norm('${stored['name'] ?? ''}') == _norm(name);
      final sameParent = stored['parentGroupId'] == parent;
      final sameType = '${stored['groupType'] ?? 'item'}' == input.groupType;
      final sameStructure =
          '${stored['groupStructure'] ?? 'hierarchical'}' ==
          input.groupStructure;
      if (!sameName || !sameParent || !sameType || !sameStructure) {
        throw GroupApiException(
          '"${stored['name']}" is a default group and cannot be renamed or moved.',
        );
      }
    }
    final known = await _knownGroups();
    if (known != null) {
      if (_wouldCreateCycle(known, await q.keyOf(input.id) ?? input.id,
          parent == null ? null : await q.keyOf(parent) ?? parent)) {
        throw const GroupApiException(
          'A group cannot move under its own descendant.',
        );
      }
      final parentKey = parent == null ? null : await q.keyOf(parent) ?? parent;
      for (final g in known) {
        if (await _same(q, g.id, input.id)) continue;
        final gParent = g.parentGroupId == null
            ? null
            : await q.keyOf(g.parentGroupId) ?? g.parentGroupId;
        if (gParent == parentKey && _norm(g.name) == _norm(name)) {
          throw const GroupApiException(
            'A group with the same name already exists here.',
          );
        }
      }
    }
    final currentUnitId = stored['unitId'] as int?;
    if (currentUnitId != input.unitId &&
        await _activeItemCount(input.id, stored) > 0) {
      throw const GroupApiException(
        "This group's unit cannot be changed while it has items — existing "
        'quantities are recorded in the current unit.',
      );
    }

    final body = UpdateGroupRequest.fromInput(input).toJson();
    body['parentGroupId'] = await q.ref(body['parentGroupId']);
    body['unitId'] = await q.ref(body['unitId']);
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _table,
      operationType: 'groups.update',
      method: 'PATCH',
      endpoint: '/api/groups/${await q.ref(input.id)}',
      body: body,
      id: input.id,
      row: (_) => <String, dynamic>{
        ...stored,
        ...body,
        'name': name,
        'parentGroupId': parent,
        'unitId': input.unitId,
        'updatedAt': stamp,
      },
      label: 'Group $name',
    );
    return GroupDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<void> deleteGroup(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.deleteGroup(id));
    final stored = await _stored(id);
    if (stored != null && stored['systemKey'] != null) {
      throw GroupApiException(
        '"${stored['name']}" is a default group and cannot be deleted.',
      );
    }
    final q = QueuedSave(engine);
    final key = await q.keyOf(id) ?? id;
    final also = <OutboxPreview>[];
    final known = await _knownGroups();
    if (known != null) {
      final groupIds = <int>{id, key};
      var added = true;
      while (added) {
        added = false;
        for (final g in known) {
          if (g.parentGroupId != null &&
              groupIds.contains(g.parentGroupId) &&
              groupIds.add(g.id)) {
            also.add(
              OutboxPreview.delete(
                table: _table,
                key: await q.keyOf(g.id) ?? g.id,
                label: 'Removed ${g.name}',
              ),
            );
            added = true;
          }
        }
      }
      final items = await _reader.readAll<Map<String, dynamic>>(
        _itemsTable,
        orderBy: 'id',
        fromJson: (json) => json,
      );
      if (items != null) {
        for (final item in items) {
          final gid = item['groupId'] as int?;
          final itemId = item['id'];
          if (gid != null && groupIds.contains(gid) && itemId != null) {
            also.add(
              OutboxPreview.delete(
                table: _itemsTable,
                key: await q.keyOf(itemId) ?? itemId,
                label: 'Removed ${item['name'] ?? 'item'}',
              ),
            );
          }
        }
      }
    }
    await engine.record(
      operationType: 'groups.delete',
      method: 'DELETE',
      endpoint: '/api/groups/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: key,
        label: 'Removed ${stored?['name'] ?? 'group'}',
        also: also,
      ),
    );
  }

  @override
  Future<GroupDefinition> archiveGroup(int id) => _setArchived(id, true);

  @override
  Future<GroupDefinition> restoreGroup(int id) => _setArchived(id, false);

  Future<GroupDefinition> _setArchived(int id, bool archived) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(id);
    if (engine == null || stored == null) {
      return _wrote(
        archived ? _remote.archiveGroup(id) : _remote.restoreGroup(id),
      );
    }
    final name = '${stored['name'] ?? 'group'}';
    if (archived) {
      if (stored['systemKey'] != null) {
        throw GroupApiException(
          '"$name" is a default group and cannot be archived.',
        );
      }
      final known = await _knownGroups();
      final q = QueuedSave(engine);
      var childCount = 0;
      for (final g in known ?? const <GroupDefinition>[]) {
        final p = g.parentGroupId;
        if (p != null && !g.isArchived && await _same(q, p, id)) childCount++;
      }
      final itemCount = await _activeItemCount(id, stored);
      final blockers = <String>[
        if (childCount > 0)
          '$childCount active child group${childCount == 1 ? '' : 's'}',
        if (itemCount > 0)
          '$itemCount active item${itemCount == 1 ? '' : 's'}',
      ];
      if (blockers.isNotEmpty) {
        throw GroupApiException(
          '"$name" still holds ${blockers.join(' and ')}. Move or archive them first.',
        );
      }
    } else {
      final parentId = stored['parentGroupId'] as int?;
      if (parentId != null) {
        final parent = await _stored(parentId);
        if (parent != null && parent['isArchived'] == true) {
          throw GroupApiException(
            '"$name" sits under "${parent['name']}", which is archived. Restore that one first.',
          );
        }
      }
    }

    final q = QueuedSave(engine);
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await q.save(
      table: _table,
      operationType: archived ? 'groups.archive' : 'groups.restore',
      method: 'PATCH',
      endpoint:
          '/api/groups/${await q.ref(id)}/${archived ? 'archive' : 'unarchive'}',
      body: const <String, dynamic>{},
      id: id,
      row: (_) => <String, dynamic>{
        ...stored,
        'isArchived': archived,
        'updatedAt': stamp,
      },
      label: '${archived ? 'Archived' : 'Restored'} $name',
    );
    return GroupDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<int> assignItemsToGroup(int groupId, List<int> itemIds) async {
    final uniqueIds = itemIds.toSet().toList(growable: false);
    if (uniqueIds.isEmpty) return 0;
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(groupId);
    if (engine == null || stored == null) {
      return _wrote(_remote.assignItemsToGroup(groupId, uniqueIds));
    }
    if ('${stored['groupStructure'] ?? 'hierarchical'}' != 'combination') {
      throw const GroupApiException(
        'Items can only be bulk-assigned to combination groups.',
      );
    }
    final q = QueuedSave(engine);
    final groupKey = await q.keyOf(groupId) ?? groupId;
    final stamp = _clock().toUtc().toIso8601String();
    final also = <OutboxPreview>[];
    var assignedCount = 0;
    for (final itemId in uniqueIds) {
      final item = await _reader.readOne<Map<String, dynamic>>(
        _itemsTable,
        keyColumn: 'id',
        key: itemId,
        fromJson: (json) => json,
        evenIfBehind: true,
      );
      if (item == null) continue;
      final itemKey = await q.keyOf(itemId) ?? itemId;
      final existingIds = <int>[
        for (final v in (item['combinationGroupIds'] as List<dynamic>? ?? const []))
          if (v is num) v.toInt(),
      ];
      if (!existingIds.contains(groupKey)) {
        assignedCount += 1;
        final nextItem = <String, dynamic>{
          ...item,
          'combinationGroupIds': <int>[...existingIds, groupKey],
          'updatedAt': stamp,
        };
        also.add(
          OutboxPreview.upsert(
            table: _itemsTable,
            key: itemKey,
            row: nextItem,
            label: 'Item ${item['name'] ?? itemId}',
            answerIsRecord: false,
          ),
        );
      }
    }
    await engine.record(
      operationType: 'groups.assignItems',
      method: 'POST',
      endpoint: '/api/groups/${await q.ref(groupId)}/items',
      body: <String, dynamic>{'itemIds': await q.refs(uniqueIds)},
      preview: (_) => OutboxPreview.upsert(
        table: _table,
        key: groupKey,
        row: <String, dynamic>{...stored, 'updatedAt': stamp},
        label: 'Assigned items to ${stored['name'] ?? 'group'}',
        answerIsRecord: false,
        also: also,
      ),
    );
    return assignedCount;
  }

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network.
  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    for (final table in const <String>[_table, _itemsTable]) {
      _reader.wrote(table);
    }
  });
}
