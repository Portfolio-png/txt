import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../domain/group_definition.dart';
import '../../domain/group_overview.dart';
import '../../domain/group_inputs.dart';
import '../models/group_api_models.dart';
import 'group_repository.dart';

class ApiGroupRepository implements GroupRepository {
  ApiGroupRepository({
    http.Client? client,
    this.baseUrl = 'http://localhost:8080',
    this.useMockResponses = true,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  static final List<GroupDefinition> _mockGroups = <GroupDefinition>[];
  static int _mockNextId = 1;
  static bool _mockSeeded = false;

  static void debugResetMockStore() {
    _mockGroups.clear();
    _mockNextId = 1;
    _mockSeeded = false;
  }

  @override
  Future<void> init() async {
    if (useMockResponses) {
      _seedMockStoreIfNeeded();
    }
  }

  @override
  Future<GroupOverview> getGroupOverview(int groupId) async {
    if (useMockResponses) {
      final group = _mockGroups.firstWhere(
        (candidate) => candidate.id == groupId,
        orElse: () => _mockGroups.first,
      );
      return GroupOverview(group: group);
    }

    final uri = Uri.parse('$baseUrl/api/groups/$groupId/overview');
    final response = await _client.get(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GroupApiException(
        payload['error'] as String? ?? 'Failed to open the group.',
      );
    }
    final overview =
        (payload['overview'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    final group = GroupDto.fromJson(
      (overview['group'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{},
    ).toDomain();
    return GroupOverview.fromJson(overview, group);
  }

  @override
  Future<List<GroupDefinition>> getGroups({bool withCovers = false}) async {
    if (useMockResponses) {
      _seedMockStoreIfNeeded();
      return List<GroupDefinition>.from(_mockGroups);
    }

    final uri = Uri.parse(
      '$baseUrl/api/groups${withCovers ? '?withCovers=1' : ''}',
    );
    final response = await _client.get(uri);
    final payload = _decodeJsonObject(response.body);
    final parsed = GroupsListResponse.fromJson(payload);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        !parsed.success) {
      throw GroupApiException(
        payload['error'] as String? ?? 'Failed to fetch groups.',
      );
    }
    return parsed.groups
        .map((group) => group.toDomain())
        .toList(growable: false);
  }

  @override
  Future<GroupDefinition> createGroup(CreateGroupInput input) async {
    if (useMockResponses) {
      _seedMockStoreIfNeeded();
      _validateCreateOrUpdate(
        name: input.name,
        parentGroupId: input.parentGroupId,
      );
      final now = DateTime.now();
      final group = GroupDefinition(
        id: _mockNextId++,
        name: input.name.trim(),
        groupType: input.groupType,
        groupStructure: input.groupStructure,
        description: input.description,
        parentGroupId: input.parentGroupId,
        unitId: input.unitId,
        isArchived: false,
        usageCount: 0,
        createdAt: now,
        updatedAt: now,
      );
      _mockGroups.add(group);
      return group;
    }

    final uri = Uri.parse('$baseUrl/api/groups');
    final request = CreateGroupRequest.fromInput(input);
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(request.toJson()),
    );
    final payload = _decodeJsonObject(response.body);
    final parsed = GroupResponse.fromJson(payload);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        !parsed.success ||
        parsed.group == null) {
      throw GroupApiException(parsed.error ?? 'Failed to create group.');
    }
    return parsed.group!.toDomain();
  }

  @override
  Future<GroupDefinition> updateGroup(UpdateGroupInput input) async {
    if (useMockResponses) {
      _seedMockStoreIfNeeded();
      final index = _mockGroups.indexWhere((group) => group.id == input.id);
      if (index == -1) {
        throw GroupApiException('Group not found.');
      }
      final current = _mockGroups[index];
      _validateCreateOrUpdate(
        id: input.id,
        name: input.name,
        parentGroupId: input.parentGroupId,
      );
      final updated = GroupDefinition(
        id: current.id,
        name: input.name.trim(),
        groupType: input.groupType,
        groupStructure: input.groupStructure,
        description: input.description,
        parentGroupId: input.parentGroupId,
        unitId: input.unitId,
        isArchived: current.isArchived,
        usageCount: current.usageCount,
        createdAt: current.createdAt,
        updatedAt: DateTime.now(),
      );
      _mockGroups[index] = updated;
      return updated;
    }

    final uri = Uri.parse('$baseUrl/api/groups/${input.id}');
    final request = UpdateGroupRequest.fromInput(input);
    final response = await _client.patch(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(request.toJson()),
    );
    final payload = _decodeJsonObject(response.body);
    final parsed = GroupResponse.fromJson(payload);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        !parsed.success ||
        parsed.group == null) {
      throw GroupApiException(parsed.error ?? 'Failed to update group.');
    }
    return parsed.group!.toDomain();
  }

  @override
  Future<void> deleteGroup(int id) async {
    if (useMockResponses) {
      _seedMockStoreIfNeeded();
      final index = _mockGroups.indexWhere((group) => group.id == id);
      if (index == -1) {
        throw GroupApiException('Group not found.');
      }
      if (_mockGroups.any((group) => group.parentGroupId == id)) {
        throw GroupApiException(
          'This group has child groups. Reassign or delete them first.',
        );
      }
      _mockGroups.removeAt(index);
      return;
    }

    final uri = Uri.parse('$baseUrl/api/groups/$id');
    final response = await _client.delete(uri);
    final payload = _decodeJsonObject(response.body);
    final success = payload['success'] == true;
    if (response.statusCode < 200 || response.statusCode >= 300 || !success) {
      throw GroupApiException(
        payload['error']?.toString() ?? 'Failed to delete group.',
      );
    }
  }

  @override
  Future<GroupDefinition> archiveGroup(int id) =>
      _setArchived(id, archived: true);

  @override
  Future<GroupDefinition> restoreGroup(int id) =>
      _setArchived(id, archived: false);

  /// Both directions of the same switch. The server owns the rules — what is
  /// still in the group on the way out, and whether the parent is archived on
  /// the way back — and its sentence is passed through verbatim, because it
  /// names what to fix and a generic "failed" does not.
  Future<GroupDefinition> _setArchived(int id, {required bool archived}) async {
    if (useMockResponses) {
      _seedMockStoreIfNeeded();
      final index = _mockGroups.indexWhere((group) => group.id == id);
      if (index == -1) {
        throw GroupApiException('Group not found.');
      }
      if (archived &&
          _mockGroups.any(
            (group) => group.parentGroupId == id && !group.isArchived,
          )) {
        throw GroupApiException(
          'This group has active child groups. Reassign or archive them first.',
        );
      }
      final current = _mockGroups[index];
      final updated = GroupDefinition(
        id: current.id,
        name: current.name,
        groupType: current.groupType,
        groupStructure: current.groupStructure,
        description: current.description,
        parentGroupId: current.parentGroupId,
        unitId: current.unitId,
        itemFormSections: current.itemFormSections,
        isArchived: archived,
        usageCount: current.usageCount,
        itemCount: current.itemCount,
        machineCount: current.machineCount,
        coverItems: current.coverItems,
        coverBasis: current.coverBasis,
        createdAt: current.createdAt,
        updatedAt: DateTime.now(),
      );
      _mockGroups[index] = updated;
      return updated;
    }

    final uri = Uri.parse(
      '$baseUrl/api/groups/$id/${archived ? 'archive' : 'unarchive'}',
    );
    final response = await _client.patch(uri);
    final payload = _decodeJsonObject(response.body);
    final parsed = GroupResponse.fromJson(payload);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        !parsed.success ||
        parsed.group == null) {
      throw GroupApiException(
        parsed.error ??
            (archived
                ? 'Failed to archive group.'
                : 'Failed to restore group.'),
      );
    }
    return parsed.group!.toDomain();
  }

  @override
  Future<int> assignItemsToGroup(int groupId, List<int> itemIds) async {
    final uniqueIds = itemIds.toSet().toList(growable: false);
    if (uniqueIds.isEmpty) {
      return 0;
    }
    if (useMockResponses) {
      // Mock store has no membership index; treat all as newly assigned.
      return uniqueIds.length;
    }

    final uri = Uri.parse('$baseUrl/api/groups/$groupId/items');
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'itemIds': uniqueIds}),
    );
    final payload = _decodeJsonObject(response.body);
    final parsed = AssignGroupItemsResponse.fromJson(payload);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        !parsed.success) {
      throw GroupApiException(
        parsed.error ?? 'Failed to assign items to the group.',
      );
    }
    return parsed.assignedCount;
  }

  void _validateCreateOrUpdate({
    int? id,
    required String name,
    required int? parentGroupId,
  }) {
    final normalizedName = _normalize(name);
    if (normalizedName.isEmpty) {
      throw GroupApiException('Group name is required.');
    }
    if (id != null && parentGroupId == id) {
      throw GroupApiException('A group cannot be its own parent.');
    }
    if (parentGroupId != null) {
      final parent = _mockGroups
          .where((group) => group.id == parentGroupId)
          .firstOrNull;
      if (parent == null || parent.isArchived) {
        throw GroupApiException('Selected parent group is not available.');
      }
      if (id != null &&
          _isDescendant(candidateParentId: parentGroupId, groupId: id)) {
        throw GroupApiException(
          'A group cannot move under its own descendant.',
        );
      }
    }
    final duplicate = _mockGroups.any(
      (group) =>
          group.id != id &&
          group.parentGroupId == parentGroupId &&
          _normalize(group.name) == normalizedName,
    );
    if (duplicate) {
      throw GroupApiException(
        'A group with the same name already exists here.',
      );
    }
  }

  bool _isDescendant({required int candidateParentId, required int groupId}) {
    var currentId = candidateParentId;
    while (true) {
      if (currentId == groupId) {
        return true;
      }
      final current = _mockGroups
          .where((group) => group.id == currentId)
          .firstOrNull;
      final nextId = current?.parentGroupId;
      if (nextId == null) {
        return false;
      }
      currentId = nextId;
    }
  }

  void _seedMockStoreIfNeeded() {
    if (_mockSeeded) {
      return;
    }
    _mockSeeded = true;
    final now = DateTime.now();
    _mockGroups
      ..clear()
      ..addAll([
        GroupDefinition(
          id: _mockNextId++,
          name: 'Chemicals',
          parentGroupId: null,
          unitId: 1,
          isArchived: false,
          usageCount: 3,
          createdAt: now,
          updatedAt: now,
        ),
        GroupDefinition(
          id: _mockNextId++,
          name: 'Adhesives',
          parentGroupId: 1,
          unitId: 1,
          isArchived: false,
          usageCount: 2,
          createdAt: now,
          updatedAt: now,
        ),
        GroupDefinition(
          id: _mockNextId++,
          name: 'Solvents',
          parentGroupId: 1,
          unitId: 1,
          isArchived: false,
          usageCount: 1,
          createdAt: now,
          updatedAt: now,
        ),
        GroupDefinition(
          id: _mockNextId++,
          name: 'Inks',
          parentGroupId: 1,
          unitId: 1,
          isArchived: false,
          usageCount: 1,
          createdAt: now,
          updatedAt: now,
        ),
        GroupDefinition(
          id: _mockNextId++,
          name: 'Legacy Group',
          parentGroupId: null,
          unitId: 1,
          isArchived: true,
          usageCount: 0,
          createdAt: now,
          updatedAt: now,
        ),
      ]);
  }

  Map<String, dynamic> _decodeJsonObject(String body) {
    if (body.isEmpty) {
      return const {'success': false, 'error': 'Empty response from server.'};
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return {
        'success': false,
        'error': 'Unexpected response format from server.',
      };
    } on FormatException {
      return {
        'success': false,
        'error': body.trim().isEmpty
            ? 'Unexpected response from server.'
            : body.trim(),
      };
    }
  }

  static String _normalize(String value) {
    return value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  }
}

class GroupApiException implements Exception {
  const GroupApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
