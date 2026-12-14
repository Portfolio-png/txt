import '../../../production_pipelines/domain/pen_paper_baseline.dart';
import '../../domain/developed_for.dart';
import '../../domain/item_definition.dart';
import '../../domain/item_inputs.dart';

ItemVariationNodeKind _nodeKindFromJson(String value) {
  return value == 'value'
      ? ItemVariationNodeKind.value
      : ItemVariationNodeKind.property;
}

String _nodeKindToJson(ItemVariationNodeKind kind) {
  return kind == ItemVariationNodeKind.value ? 'value' : 'property';
}

class ItemVariationNodeDto {
  const ItemVariationNodeDto({
    required this.id,
    required this.itemId,
    required this.parentNodeId,
    required this.kind,
    required this.name,
    required this.code,
    required this.displayName,
    required this.position,
    required this.isArchived,
    required this.createdAt,
    required this.updatedAt,
    required this.children,
    this.inputType = 'Text',
    this.nameJoin = '',
    this.numericMin,
    this.numericMax,
    this.materialTypeId,
  });

  final int id;
  final int itemId;
  final int? parentNodeId;
  final ItemVariationNodeKind kind;
  final String name;
  final String code;
  final String displayName;
  final int position;
  final bool isArchived;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<ItemVariationNodeDto> children;
  final String inputType;
  final String nameJoin;
  final double? numericMin;
  final double? numericMax;
  final int? materialTypeId;

  factory ItemVariationNodeDto.fromJson(Map<String, dynamic> json) {
    return ItemVariationNodeDto(
      id: json['id'] as int,
      itemId: json['itemId'] as int? ?? 0,
      parentNodeId: json['parentNodeId'] as int?,
      kind: _nodeKindFromJson(json['kind'] as String? ?? 'property'),
      name: json['name'] as String? ?? '',
      code: json['code'] as String? ?? '',
      displayName: json['displayName'] as String? ?? '',
      position: json['position'] as int? ?? 0,
      isArchived: json['isArchived'] as bool? ?? false,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      updatedAt:
          DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.now(),
      children: (json['children'] as List<dynamic>? ?? const [])
          .map(
            (item) =>
                ItemVariationNodeDto.fromJson(item as Map<String, dynamic>),
          )
          .toList(growable: false),
      inputType: json['inputType'] as String? ?? 'Text',
      nameJoin: json['nameJoin'] as String? ?? '',
      numericMin: (json['numericMin'] as num?)?.toDouble(),
      numericMax: (json['numericMax'] as num?)?.toDouble(),
      materialTypeId: (json['materialTypeId'] as num?)?.toInt(),
    );
  }

  ItemVariationNodeDefinition toDomain() {
    return ItemVariationNodeDefinition(
      id: id,
      itemId: itemId,
      parentNodeId: parentNodeId,
      kind: kind,
      name: name,
      code: code,
      displayName: displayName,
      position: position,
      isArchived: isArchived,
      createdAt: createdAt,
      updatedAt: updatedAt,
      children: children
          .map((entry) => entry.toDomain())
          .toList(growable: false),
      inputType: inputType,
      nameJoin: nameJoin,
      numericMin: numericMin,
      numericMax: numericMax,
      materialTypeId: materialTypeId,
    );
  }
}

/// A stored instant on a linked die, or null. Never defaulted to now(): a
/// fabricated timestamp is printed as though someone had entered it.
DateTime? _dieInstant(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  return DateTime.tryParse(raw);
}

class ItemDto {
  const ItemDto({
    required this.id,
    required this.name,
    required this.alias,
    required this.shortCode,
    this.partNo,
    this.partNoSuffix,
    this.partCode = '',
    required this.displayName,
    required this.quantity,
    required this.groupId,
    required this.unitId,
    required this.unitConversions,
    required this.namingFormat,
    required this.isArchived,
    required this.usageCount,
    required this.createdAt,
    required this.updatedAt,
    this.defaultPipelineId,
    this.defaultPipelineName,
    required this.variationTree,
    required this.propertySchema,
    this.baseItemId,
    this.photoUrl = '',
    this.cadFileKey = '',
    this.cadFileName = '',
    this.attachments = const <ItemAttachmentDefinition>[],
    this.developedForClientId,
    this.developedForClientName = '',
    this.developedFor = DevelopedFor.empty,
    this.deals = const [],
    this.sectionTree,
    this.machines = const <ItemMachineLink>[],
    this.dies = const <ItemDieLink>[],
    this.combinationGroupIds = const <int>[],
    this.availableForPurchase = false,
    this.orderOnly = false,
    this.blankWidthMm = 0,
    this.blankHeightMm = 0,
    this.penPaperBaseline,
  });

  final int id;
  final String name;
  final String alias;
  final String shortCode;
  final int? partNo;
  final String? partNoSuffix;
  final String partCode;
  final String displayName;
  final double quantity;
  final int groupId;
  final int unitId;
  final List<ItemUnitConversionDto> unitConversions;
  final List<String> namingFormat;
  final bool isArchived;
  final int usageCount;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? defaultPipelineId;
  final String? defaultPipelineName;
  final List<ItemVariationNodeDto> variationTree;
  final List<ItemPropertySchemaEntryDto> propertySchema;
  final int? baseItemId;
  final String photoUrl;
  final String cadFileKey;
  final String cadFileName;
  final List<ItemAttachmentDefinition> attachments;
  final List<ItemMachineLink> machines;
  final List<ItemDieLink> dies;
  final int? developedForClientId;
  final String developedForClientName;
  final DevelopedFor developedFor;
  final List<DevelopedFor> deals;
  final Map<String, String>? sectionTree;
  final List<int> combinationGroupIds;
  final bool availableForPurchase;
  final bool orderOnly;

  /// The blank size this part is cut as, in millimetres.
  final double blankWidthMm;
  final double blankHeightMm;
  final PenPaperBaseline? penPaperBaseline;

  factory ItemDto.fromJson(Map<String, dynamic> json) {
    return ItemDto(
      id: json['id'] as int,
      name: json['name'] as String? ?? '',
      alias: json['alias'] as String? ?? '',
      shortCode:
          json['shortCode'] as String? ?? json['short_code'] as String? ?? '',
      // Absent on a payload from a server that does not stamp parts yet.
      partNo: (json['partNo'] as num?)?.toInt(),
      partNoSuffix: json['partNoSuffix'] as String?,
      partCode: json['partCode'] as String? ?? '',
      displayName: json['displayName'] as String? ?? '',
      quantity: (json['quantity'] as num? ?? 0).toDouble(),
      groupId: json['groupId'] as int? ?? 0,
      unitId: json['unitId'] as int? ?? 0,
      unitConversions: (json['unitConversions'] as List<dynamic>? ?? const [])
          .map(
            (item) =>
                ItemUnitConversionDto.fromJson(item as Map<String, dynamic>),
          )
          .toList(growable: false),
      namingFormat: (json['namingFormat'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(growable: false),
      isArchived: json['isArchived'] as bool? ?? false,
      usageCount: json['usageCount'] as int? ?? 0,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      updatedAt:
          DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.now(),
      defaultPipelineId: json['defaultPipelineId'] as String?,
      defaultPipelineName: json['defaultPipelineName'] as String?,
      variationTree: (json['variationTree'] as List<dynamic>? ?? const [])
          .map(
            (item) =>
                ItemVariationNodeDto.fromJson(item as Map<String, dynamic>),
          )
          .toList(growable: false),
      propertySchema: (json['propertySchema'] as List<dynamic>? ?? const [])
          .map(
            (item) => ItemPropertySchemaEntryDto.fromJson(
              item as Map<String, dynamic>,
            ),
          )
          .toList(growable: false),
      baseItemId: json['baseItemId'] as int?,
      photoUrl: json['photoUrl'] as String? ?? '',
      cadFileKey: json['cadFileKey'] as String? ?? '',
      cadFileName: json['cadFileName'] as String? ?? '',
      attachments: (json['attachments'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (entry) => ItemAttachmentDefinition(
              id: entry['id'] as int?,
              label: entry['label'] as String? ?? '',
              objectKey: entry['objectKey'] as String? ?? '',
              fileName: entry['fileName'] as String? ?? '',
            ),
          )
          .toList(growable: false),
      machines: (json['machines'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (entry) => ItemMachineLink(
              id: entry['id']?.toString() ?? '',
              name: entry['name'] as String? ?? '',
              assetId: entry['assetId'] as String? ?? '',
              // The server has always sent this and nothing read it, which is
              // why a linked machine showed no thumbnail anywhere.
              photoUrl: entry['photoUrl'] as String?,
              groupId: entry['groupId'] as int?,
              machineType: entry['machineType'] as String? ?? '',
              machineMake: entry['machineMake'] as String? ?? '',
              manufacturedYear: entry['manufacturedYear'] as int?,
              manufacturedOn: entry['manufacturedOn'] as String?,
              feederMake: entry['feederMake'] as String? ?? '',
              runningHours: entry['runningHours'] as int?,
              strokesPerMinute: entry['strokesPerMinute'] as int?,
              capacityKind: entry['capacityKind'] as String? ?? '',
              capacityKgf: entry['capacityKgf'] as int?,
              dieFeedType: entry['dieFeedType'] as String? ?? '',
            ),
          )
          .toList(growable: false),
      dies: (json['dies'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (entry) => ItemDieLink(
              id: entry['id']?.toString() ?? '',
              toolCode: entry['toolCode'] as String? ?? '',
              photoUrl: entry['photoUrl'] as String?,
              dieType: entry['dieType'] as String? ?? '',
              dieTypeLabel: entry['dieTypeLabel'] as String? ?? '',
              madeBy: entry['madeBy'] as String? ?? '',
              dieMakerId: (entry['dieMakerId'] as num?)?.toInt(),
              poAt: _dieInstant(entry['poAt']),
              dateInAt: _dieInstant(entry['dateInAt']),
              linerSizeNm: entry['linerSizeNm'] as int?,
              linerSizeUnit: entry['linerSizeUnit'] as String? ?? 'mm',
              noOfSet: entry['noOfSet'] as int?,
              numberOfCavities: entry['numberOfCavities'] as int?,
              storeArea: entry['storeArea'] as String? ?? '',
              rackNo: entry['rackNo'] as String? ?? '',
            ),
          )
          .toList(growable: false),
      deals: [
        for (final row in (json['deals'] as List? ?? const []))
          if (row is Map<String, dynamic>) DevelopedFor.fromJson(row),
      ],
      developedForClientId: json['developedForClientId'] as int?,
      developedForClientName: json['developedForClientName'] as String? ?? '',
      // Falls back to the pre-047 pair when the block is absent, which is what
      // a payload the local replica cached before this change looks like.
      developedFor: json['developedFor'] is Map<String, dynamic>
          ? DevelopedFor.fromJson(json['developedFor'] as Map<String, dynamic>)
          : DevelopedFor(
              kind: json['developedForClientId'] == null
                  ? DevelopedForKind.none
                  : DevelopedForKind.client,
              clientId: json['developedForClientId'] as int?,
              clientName: json['developedForClientName'] as String? ?? '',
              companyName: json['developedForClientName'] as String? ?? '',
            ),
      sectionTree: json['sectionTree'] is Map
          ? {
              for (final entry in (json['sectionTree'] as Map).entries)
                '${entry.key}': '${entry.value}',
            }
          : null,
      combinationGroupIds:
          (json['combinationGroupIds'] as List<dynamic>? ?? const [])
              .map((e) => e as int)
              .toList(growable: false),
      availableForPurchase: json['availableForPurchase'] as bool? ?? false,
      orderOnly: json['orderOnly'] as bool? ?? false,
      blankWidthMm: (json['blankWidthMm'] as num?)?.toDouble() ?? 0,
      blankHeightMm: (json['blankHeightMm'] as num?)?.toDouble() ?? 0,
      penPaperBaseline: json['penPaperBaseline'] is Map<String, dynamic>
          ? PenPaperBaseline.fromJson(
              json['penPaperBaseline'] as Map<String, dynamic>,
            )
          : null,
    );
  }

  ItemDefinition toDomain() {
    return ItemDefinition(
      id: id,
      name: name,
      alias: alias,
      shortCode: shortCode,
      partNo: partNo,
      partNoSuffix: partNoSuffix ?? '',
      partCode: partCode,
      displayName: displayName,
      quantity: quantity,
      groupId: groupId,
      unitId: unitId,
      unitConversions: unitConversions
          .map((entry) => entry.toDomain())
          .toList(growable: false),
      namingFormat: namingFormat,
      isArchived: isArchived,
      usageCount: usageCount,
      createdAt: createdAt,
      updatedAt: updatedAt,
      defaultPipelineId: defaultPipelineId,
      defaultPipelineName: defaultPipelineName,
      variationTree: variationTree
          .map((entry) => entry.toDomain())
          .toList(growable: false),
      propertySchema: propertySchema
          .map((entry) => entry.toDomain())
          .toList(growable: false),
      baseItemId: baseItemId,
      photoUrl: photoUrl,
      cadFileKey: cadFileKey,
      cadFileName: cadFileName,
      attachments: attachments,
      machines: machines,
      dies: dies,
      developedForClientId: developedForClientId,
      developedForClientName: developedForClientName,
      developedFor: developedFor,
      deals: deals,
      sectionTree: sectionTree,
      combinationGroupIds: combinationGroupIds,
      availableForPurchase: availableForPurchase,
      orderOnly: orderOnly,
      blankWidthMm: blankWidthMm,
      blankHeightMm: blankHeightMm,
      penPaperBaseline: penPaperBaseline,
    );
  }
}

class ItemPropertySchemaEntryDto {
  const ItemPropertySchemaEntryDto({
    required this.propertyKey,
    required this.displayName,
    required this.inputType,
    required this.mandatory,
    this.unitId,
    this.unitSymbol,
    this.unitLabel,
    this.sourceType,
    this.sourceGroupId,
    this.sourceGroupName,
    this.sourceItemIds = const [],
    this.sortOrder = 0,
  });

  final String propertyKey;
  final String displayName;
  final String inputType;
  final bool mandatory;
  final int? unitId;
  final String? unitSymbol;
  final String? unitLabel;
  final String? sourceType;
  final int? sourceGroupId;
  final String? sourceGroupName;
  final List<int> sourceItemIds;
  final int sortOrder;

  factory ItemPropertySchemaEntryDto.fromJson(Map<String, dynamic> json) {
    return ItemPropertySchemaEntryDto(
      propertyKey: json['propertyKey'] as String? ?? '',
      displayName: json['displayName'] as String? ?? '',
      inputType: json['inputType'] as String? ?? 'Text',
      mandatory: json['mandatory'] as bool? ?? false,
      unitId: (json['unitId'] as num?)?.toInt(),
      unitSymbol: json['unitSymbol'] as String?,
      unitLabel: json['unitLabel'] as String?,
      sourceType: json['sourceType'] as String?,
      sourceGroupId: (json['sourceGroupId'] as num?)?.toInt(),
      sourceGroupName: json['sourceGroupName'] as String?,
      sourceItemIds: (json['sourceItemIds'] as List<dynamic>? ?? const [])
          .map((entry) => (entry as num).toInt())
          .toList(growable: false),
      sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
    );
  }

  ItemPropertySchemaEntry toDomain() {
    return ItemPropertySchemaEntry(
      propertyKey: propertyKey,
      displayName: displayName,
      inputType: inputType,
      mandatory: mandatory,
      unitId: unitId,
      unitSymbol: unitSymbol,
      unitLabel: unitLabel,
      sourceType: sourceType ?? 'manual',
      sourceGroupId: sourceGroupId,
      sourceGroupName: sourceGroupName,
      sourceItemIds: sourceItemIds,
      sortOrder: sortOrder,
    );
  }
}

class ItemUnitConversionDto {
  const ItemUnitConversionDto({
    required this.unitId,
    required this.unitName,
    required this.unitSymbol,
    required this.factorToPrimary,
  });

  final int unitId;
  final String unitName;
  final String unitSymbol;
  final double factorToPrimary;

  factory ItemUnitConversionDto.fromJson(Map<String, dynamic> json) {
    return ItemUnitConversionDto(
      unitId: json['unitId'] as int? ?? 0,
      unitName: json['unitName'] as String? ?? '',
      unitSymbol: json['unitSymbol'] as String? ?? '',
      factorToPrimary: (json['factorToPrimary'] as num? ?? 1).toDouble(),
    );
  }

  ItemUnitConversionDefinition toDomain() {
    return ItemUnitConversionDefinition(
      unitId: unitId,
      unitName: unitName,
      unitSymbol: unitSymbol,
      factorToPrimary: factorToPrimary,
    );
  }
}

class ItemResponse {
  const ItemResponse({required this.success, this.item, this.error});

  final bool success;
  final ItemDto? item;
  final String? error;

  factory ItemResponse.fromJson(Map<String, dynamic> json) {
    return ItemResponse(
      success: json['success'] as bool? ?? false,
      item: json['item'] == null
          ? null
          : ItemDto.fromJson(json['item'] as Map<String, dynamic>),
      error: json['error'] as String?,
    );
  }
}

class ItemsListResponse {
  const ItemsListResponse({required this.success, required this.items});

  final bool success;
  final List<ItemDto> items;

  factory ItemsListResponse.fromJson(Map<String, dynamic> json) {
    return ItemsListResponse(
      success: json['success'] as bool? ?? false,
      items: (json['items'] as List<dynamic>? ?? const [])
          .map((item) => ItemDto.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
    );
  }
}

class ItemVariationNodeRequest {
  const ItemVariationNodeRequest({
    required this.id,
    required this.parentNodeId,
    required this.kind,
    required this.name,
    required this.code,
    required this.displayName,
    required this.inputType,
    required this.nameJoin,
    required this.children,
    this.numericMin,
    this.numericMax,
    this.materialTypeId,
  });

  final int? id;
  final int? parentNodeId;
  final ItemVariationNodeKind kind;
  final String name;
  final String code;
  final String displayName;
  final String inputType;
  final String nameJoin;
  final double? numericMin;
  final double? numericMax;
  final int? materialTypeId;
  final List<ItemVariationNodeRequest> children;

  factory ItemVariationNodeRequest.fromInput(ItemVariationNodeInput input) {
    return ItemVariationNodeRequest(
      id: input.id,
      parentNodeId: input.parentNodeId,
      kind: input.kind,
      name: input.name,
      code: input.code,
      displayName: input.displayName,
      inputType: input.inputType,
      nameJoin: input.nameJoin,
      numericMin: input.numericMin,
      numericMax: input.numericMax,
      materialTypeId: input.materialTypeId,
      children: input.children
          .map(ItemVariationNodeRequest.fromInput)
          .toList(growable: false),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      // Below 1 is a node numbered on this computer while its save waited in
      // the queue (item_record_preview.dart): new to the server, which
      // refuses ids under 1.
      'id': (id ?? 0) > 0 ? id : null,
      'parentNodeId': (parentNodeId ?? 0) > 0 ? parentNodeId : null,
      'kind': _nodeKindToJson(kind),
      'name': name,
      'code': code,
      'displayName': displayName,
      'inputType': inputType,
      'nameJoin': nameJoin,
      'numericMin': numericMin,
      'numericMax': numericMax,
      'materialTypeId': materialTypeId,
      'children': children
          .map((entry) => entry.toJson())
          .toList(growable: false),
    };
  }
}

class CreateItemRequest {
  const CreateItemRequest({
    required this.name,
    required this.alias,
    required this.displayName,
    required this.groupId,
    required this.unitId,
    required this.unitConversions,
    required this.namingFormat,
    required this.variationTree,
    this.defaultPipelineId,
    this.baseItemId,
    this.photoUrl = '',
    this.cadFileKey = '',
    this.cadFileName = '',
    this.attachments = const [],
    this.machineIds = const [],
    this.dieIds = const [],
    this.developedForClientId,
    this.developedFor,
    this.deals,
    this.availableForPurchase = false,
    this.blankWidthMm = 0,
    this.blankHeightMm = 0,
    this.penPaperBaseline,
    this.partNo,
    this.partNoSuffix,
    this.partCode,
  });

  final String name;
  final String alias;
  final String displayName;
  final int groupId;
  final int unitId;
  final List<ItemUnitConversionRequest> unitConversions;
  final List<String> namingFormat;
  final List<ItemVariationNodeRequest> variationTree;
  final String? defaultPipelineId;
  final int? baseItemId;
  final String photoUrl;
  final String cadFileKey;
  final String cadFileName;
  final List<ItemAttachmentInput> attachments;
  final List<String> machineIds;
  final List<String> dieIds;
  final int? developedForClientId;

  /// Who the part was developed for. Null says nothing, and the server keeps
  /// what is recorded; [DevelopedFor.empty] is how it is cleared.
  final DevelopedFor? developedFor;
  final List<DevelopedFor>? deals;
  final bool availableForPurchase;

  /// The blank size this part is cut as, in millimetres.
  final double blankWidthMm;
  final double blankHeightMm;
  final PenPaperBaseline? penPaperBaseline;

  /// Null means this save says nothing about the part's identity, and the
  /// server keeps what is stamped. See the omission in toJson below.
  final int? partNo;
  final String? partNoSuffix;
  final String? partCode;

  factory CreateItemRequest.fromInput(CreateItemInput input) {
    return CreateItemRequest(
      name: input.name,
      alias: input.alias,
      displayName: input.displayName,
      groupId: input.groupId,
      unitId: input.unitId,
      unitConversions: input.unitConversions
          .map(ItemUnitConversionRequest.fromInput)
          .toList(growable: false),
      namingFormat: input.namingFormat,
      variationTree: input.variationTree
          .map(ItemVariationNodeRequest.fromInput)
          .toList(growable: false),
      defaultPipelineId: input.defaultPipelineId,
      baseItemId: input.baseItemId,
      photoUrl: input.photoUrl,
      cadFileKey: input.cadFileKey,
      cadFileName: input.cadFileName,
      attachments: input.attachments,
      machineIds: input.machineIds,
      dieIds: input.dieIds,
      developedForClientId: input.developedForClientId,
      developedFor: input.developedFor,
      deals: input.deals,
      availableForPurchase: input.availableForPurchase,
      blankWidthMm: input.blankWidthMm,
      blankHeightMm: input.blankHeightMm,
      penPaperBaseline: input.penPaperBaseline,
      partNo: input.partNo,
      partNoSuffix: input.partNoSuffix,
      partCode: input.partCode,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'alias': alias,
      'displayName': displayName,
      'groupId': groupId,
      'unitId': unitId,
      'unitConversions': unitConversions
          .map((entry) => entry.toJson())
          .toList(growable: false),
      'namingFormat': namingFormat,
      'variationTree': variationTree
          .map((entry) => entry.toJson())
          .toList(growable: false),
      if (defaultPipelineId != null) 'defaultPipelineId': defaultPipelineId,
      if (baseItemId != null) 'baseItemId': baseItemId,
      'photoUrl': photoUrl,
      'cadFileKey': cadFileKey,
      'cadFileName': cadFileName,
      'attachments': attachments
          .map(
            (entry) => <String, dynamic>{
              'label': entry.label,
              'objectKey': entry.objectKey,
              'fileName': entry.fileName,
            },
          )
          .toList(growable: false),
      'machineIds': machineIds,
      'dieIds': dieIds,
      // Omitted when null, like everything else here that the server preserves
      // on absence. It used to be sent unconditionally, which meant any save
      // that did not mention a client cleared the one on the part — and now
      // that these columns also carry a kind, a contractor, a date and a
      // quotation, it would clear all of those with it. The block below is
      // what the editor actually sends.
      if (developedForClientId != null)
        'developedForClientId': developedForClientId,
      if (developedFor != null) 'developedFor': developedFor!.toJson(),
      if (deals != null)
        'deals': [for (final deal in deals!) deal.toDealJson()],
      'availableForPurchase': availableForPurchase,
      'blankWidthMm': blankWidthMm,
      'blankHeightMm': blankHeightMm,
      // Omitted rather than sent as null: the server preserves whatever is
      // already recorded when the key is absent, and clears it on an explicit
      // null. The editor only sends a baseline it actually has.
      if (penPaperBaseline != null)
        'penPaperBaseline': penPaperBaseline!.toJson(),
      // Same rule, and for the same reason as the baseline above: a save that
      // says nothing about the part's identity must leave what is stamped
      // alone. Sent unconditionally, these would wipe it on every preserving
      // write — which is what happened to photo_url once already.
      if (partNo != null) 'partNo': partNo,
      if (partNo != null && partNoSuffix != null) 'partNoSuffix': partNoSuffix,
      if (partCode != null) 'partCode': partCode,
    };
  }
}

class UpdateItemRequest {
  const UpdateItemRequest({
    required this.name,
    required this.alias,
    required this.displayName,
    required this.groupId,
    required this.unitId,
    required this.unitConversions,
    required this.namingFormat,
    required this.variationTree,
    this.defaultPipelineId,
    this.baseItemId,
    this.photoUrl = '',
    this.cadFileKey = '',
    this.cadFileName = '',
    this.attachments = const [],
    this.machineIds = const [],
    this.dieIds = const [],
    this.developedForClientId,
    this.developedFor,
    this.deals,
    this.availableForPurchase = false,
    this.blankWidthMm = 0,
    this.blankHeightMm = 0,
    this.penPaperBaseline,
    this.partNo,
    this.partNoSuffix,
    this.partCode,
    this.partIdentitySpecified = false,
  });

  final String name;
  final String alias;
  final String displayName;
  final int groupId;
  final int unitId;
  final List<ItemUnitConversionRequest> unitConversions;
  final List<String> namingFormat;
  final List<ItemVariationNodeRequest> variationTree;
  final String? defaultPipelineId;
  final int? baseItemId;
  final String photoUrl;
  final String cadFileKey;
  final String cadFileName;
  final List<ItemAttachmentInput> attachments;
  final List<String> machineIds;
  final List<String> dieIds;
  final int? developedForClientId;

  /// Who the part was developed for. Null says nothing, and the server keeps
  /// what is recorded; [DevelopedFor.empty] is how it is cleared.
  final DevelopedFor? developedFor;
  final List<DevelopedFor>? deals;
  final bool availableForPurchase;

  /// The blank size this part is cut as, in millimetres.
  final double blankWidthMm;
  final double blankHeightMm;
  final PenPaperBaseline? penPaperBaseline;

  /// Null means this save says nothing about the part's identity, and the
  /// server keeps what is stamped. See the omission in toJson below.
  final int? partNo;
  final String? partNoSuffix;
  final String? partCode;

  /// Send both keys whatever they hold, so a null number or an empty code
  /// clears what is stamped rather than preserving it.
  final bool partIdentitySpecified;

  factory UpdateItemRequest.fromInput(UpdateItemInput input) {
    return UpdateItemRequest(
      name: input.name,
      alias: input.alias,
      displayName: input.displayName,
      groupId: input.groupId,
      unitId: input.unitId,
      unitConversions: input.unitConversions
          .map(ItemUnitConversionRequest.fromInput)
          .toList(growable: false),
      namingFormat: input.namingFormat,
      variationTree: input.variationTree
          .map(ItemVariationNodeRequest.fromInput)
          .toList(growable: false),
      defaultPipelineId: input.defaultPipelineId,
      baseItemId: input.baseItemId,
      photoUrl: input.photoUrl,
      cadFileKey: input.cadFileKey,
      cadFileName: input.cadFileName,
      attachments: input.attachments,
      machineIds: input.machineIds,
      dieIds: input.dieIds,
      developedForClientId: input.developedForClientId,
      developedFor: input.developedFor,
      deals: input.deals,
      availableForPurchase: input.availableForPurchase,
      blankWidthMm: input.blankWidthMm,
      blankHeightMm: input.blankHeightMm,
      penPaperBaseline: input.penPaperBaseline,
      partNo: input.partNo,
      partNoSuffix: input.partNoSuffix,
      partCode: input.partCode,
      partIdentitySpecified: input.partIdentitySpecified,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'alias': alias,
      'displayName': displayName,
      'groupId': groupId,
      'unitId': unitId,
      'unitConversions': unitConversions
          .map((entry) => entry.toJson())
          .toList(growable: false),
      'namingFormat': namingFormat,
      'variationTree': variationTree
          .map((entry) => entry.toJson())
          .toList(growable: false),
      'defaultPipelineId': defaultPipelineId,
      if (baseItemId != null) 'baseItemId': baseItemId,
      'photoUrl': photoUrl,
      'cadFileKey': cadFileKey,
      'cadFileName': cadFileName,
      'attachments': attachments
          .map(
            (entry) => <String, dynamic>{
              'label': entry.label,
              'objectKey': entry.objectKey,
              'fileName': entry.fileName,
            },
          )
          .toList(growable: false),
      'machineIds': machineIds,
      'dieIds': dieIds,
      // Omitted when null, like everything else here that the server preserves
      // on absence. It used to be sent unconditionally, which meant any save
      // that did not mention a client cleared the one on the part — and now
      // that these columns also carry a kind, a contractor, a date and a
      // quotation, it would clear all of those with it. The block below is
      // what the editor actually sends.
      if (developedForClientId != null)
        'developedForClientId': developedForClientId,
      if (developedFor != null) 'developedFor': developedFor!.toJson(),
      if (deals != null)
        'deals': [for (final deal in deals!) deal.toDealJson()],
      'availableForPurchase': availableForPurchase,
      'blankWidthMm': blankWidthMm,
      'blankHeightMm': blankHeightMm,
      // Omitted rather than sent as null: the server preserves whatever is
      // already recorded when the key is absent, and clears it on an explicit
      // null. The editor only sends a baseline it actually has.
      if (penPaperBaseline != null)
        'penPaperBaseline': penPaperBaseline!.toJson(),
      // Same rule, and for the same reason as the baseline above: a save that
      // says nothing about the part's identity must leave what is stamped
      // alone. Sent unconditionally, these would wipe it on every preserving
      // write — which is what happened to photo_url once already.
      // Unconditional when the caller is speaking about identity: that is the
      // only way to say "clear it", since an absent key means preserve.
      if (partIdentitySpecified) ...{
        'partNo': partNo,
        'partNoSuffix': partNoSuffix ?? '',
        'partCode': partCode ?? '',
      } else ...{
        if (partNo != null) 'partNo': partNo,
        if (partNoSuffix != null) 'partNoSuffix': partNoSuffix,
        if (partCode != null) 'partCode': partCode,
      },
    };
  }
}

class ItemUnitConversionRequest {
  const ItemUnitConversionRequest({
    required this.unitId,
    required this.factorToPrimary,
  });

  final int unitId;
  final double factorToPrimary;

  factory ItemUnitConversionRequest.fromInput(ItemUnitConversionInput input) {
    return ItemUnitConversionRequest(
      unitId: input.unitId,
      factorToPrimary: input.factorToPrimary,
    );
  }

  Map<String, dynamic> toJson() {
    return {'unitId': unitId, 'factorToPrimary': factorToPrimary};
  }
}
