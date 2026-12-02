import '../../domain/group_cover.dart';
import '../../domain/group_definition.dart';
import '../../domain/group_inputs.dart';
import '../../../items/domain/item_form_sections.dart';

class GroupDto {
  const GroupDto({
    required this.id,
    required this.name,
    this.groupType = 'item',
    this.groupStructure = 'hierarchical',
    this.description = '',
    required this.parentGroupId,
    this.unitId,
    this.itemFormSections,
    required this.isArchived,
    this.systemKey,
    required this.usageCount,
    required this.createdAt,
    required this.updatedAt,
    this.coverItems = const <GroupCoverItem>[],
    this.itemCount = 0,
    this.machineCount = 0,
    this.coverBasis = GroupCoverBasis.empty,
  });

  final int id;
  final String name;
  final String groupType;
  final String groupStructure;
  final String description;
  final int? parentGroupId;
  final int? unitId;
  final ItemFormSections? itemFormSections;
  final bool isArchived;
  final String? systemKey;
  final int usageCount;
  final List<GroupCoverItem> coverItems;
  final int itemCount;
  final int machineCount;
  final GroupCoverBasis coverBasis;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory GroupDto.fromJson(Map<String, dynamic> json) {
    return GroupDto(
      id: json['id'] as int,
      name: json['name'] as String? ?? '',
      groupType: json['groupType'] as String? ?? 'item',
      groupStructure: json['groupStructure'] as String? ?? 'hierarchical',
      description: json['description'] as String? ?? '',
      parentGroupId: json['parentGroupId'] as int?,
      unitId: json['unitId'] as int?,
      itemFormSections: json['itemFormSections'] is Map<String, dynamic>
          ? ItemFormSections.fromJson(
              json['itemFormSections'] as Map<String, dynamic>,
            )
          : null,
      isArchived: json['isArchived'] as bool? ?? false,
      systemKey: json['systemKey'] as String?,
      usageCount: json['usageCount'] as int? ?? 0,
      coverItems: (json['coverItems'] as List<dynamic>? ?? const <dynamic>[])
          .whereType<Map>()
          .map((row) => GroupCoverItem.fromJson(row.cast<String, dynamic>()))
          .toList(growable: false),
      coverBasis: GroupCoverBasis.parse(json['coverBasis']?.toString()),
      itemCount: (json['itemCount'] as num?)?.toInt() ?? 0,
      machineCount: (json['machineCount'] as num?)?.toInt() ?? 0,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      updatedAt:
          DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }

  GroupDefinition toDomain() {
    return GroupDefinition(
      id: id,
      name: name,
      groupType: groupType,
      groupStructure: groupStructure,
      description: description,
      parentGroupId: parentGroupId,
      unitId: unitId,
      itemFormSections: itemFormSections,
      isArchived: isArchived,
      systemKey: systemKey,
      usageCount: usageCount,
      coverItems: coverItems,
      coverBasis: coverBasis,
      itemCount: itemCount,
      machineCount: machineCount,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

class GroupResponse {
  const GroupResponse({required this.success, this.group, this.error});

  final bool success;
  final GroupDto? group;
  final String? error;

  factory GroupResponse.fromJson(Map<String, dynamic> json) {
    return GroupResponse(
      success: json['success'] as bool? ?? false,
      group: json['group'] == null
          ? null
          : GroupDto.fromJson(json['group'] as Map<String, dynamic>),
      error: json['error'] as String?,
    );
  }
}

class GroupsListResponse {
  const GroupsListResponse({required this.success, required this.groups});

  final bool success;
  final List<GroupDto> groups;

  factory GroupsListResponse.fromJson(Map<String, dynamic> json) {
    return GroupsListResponse(
      success: json['success'] as bool? ?? false,
      groups: (json['groups'] as List<dynamic>? ?? const [])
          .map((item) => GroupDto.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
    );
  }
}

class CreateGroupRequest {
  const CreateGroupRequest({
    required this.name,
    this.groupType = 'item',
    this.groupStructure = 'hierarchical',
    this.description = '',
    required this.parentGroupId,
    this.unitId,
    this.itemFormSections,
  });

  final String name;
  final String groupType;
  final String groupStructure;
  final String description;
  final int? parentGroupId;
  final int? unitId;
  final ItemFormSections? itemFormSections;

  factory CreateGroupRequest.fromInput(CreateGroupInput input) {
    return CreateGroupRequest(
      name: input.name,
      groupType: input.groupType,
      groupStructure: input.groupStructure,
      description: input.description,
      parentGroupId: input.parentGroupId,
      unitId: input.unitId,
      itemFormSections: input.itemFormSections,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'groupType': groupType,
      'groupStructure': groupStructure,
      'description': description,
      'parentGroupId': parentGroupId,
      'unitId': unitId,
      // Omitted, not sent as null. The server reads an explicit null as "clear
      // the override", so emitting the key unconditionally made every update
      // that didn't carry sections wipe the group's stored layout.
      if (itemFormSections != null)
        'itemFormSections': itemFormSections!.toJson(),
    };
  }
}

class UpdateGroupRequest {
  const UpdateGroupRequest({
    required this.name,
    this.groupType = 'item',
    this.groupStructure = 'hierarchical',
    this.description = '',
    required this.parentGroupId,
    this.unitId,
    this.itemFormSections,
  });

  final String name;
  final String groupType;
  final String groupStructure;
  final String description;
  final int? parentGroupId;
  final int? unitId;
  final ItemFormSections? itemFormSections;

  factory UpdateGroupRequest.fromInput(UpdateGroupInput input) {
    return UpdateGroupRequest(
      name: input.name,
      groupType: input.groupType,
      groupStructure: input.groupStructure,
      description: input.description,
      parentGroupId: input.parentGroupId,
      unitId: input.unitId,
      itemFormSections: input.itemFormSections,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'groupType': groupType,
      'groupStructure': groupStructure,
      'description': description,
      'parentGroupId': parentGroupId,
      'unitId': unitId,
      // Omitted, not sent as null. The server reads an explicit null as "clear
      // the override", so emitting the key unconditionally made every update
      // that didn't carry sections wipe the group's stored layout.
      if (itemFormSections != null)
        'itemFormSections': itemFormSections!.toJson(),
    };
  }
}

/// Response for `POST /api/groups/:groupId/items` (bulk membership assignment).
class AssignGroupItemsResponse {
  const AssignGroupItemsResponse({
    required this.success,
    required this.assignedCount,
    this.skippedCount = 0,
    this.missingCount = 0,
    this.error,
  });

  final bool success;
  final int assignedCount;
  final int skippedCount;
  final int missingCount;
  final String? error;

  factory AssignGroupItemsResponse.fromJson(Map<String, dynamic> json) {
    return AssignGroupItemsResponse(
      success: json['success'] as bool? ?? false,
      assignedCount: json['assignedCount'] as int? ?? 0,
      skippedCount: json['skippedCount'] as int? ?? 0,
      missingCount: json['missingCount'] as int? ?? 0,
      error: json['error'] as String?,
    );
  }
}
