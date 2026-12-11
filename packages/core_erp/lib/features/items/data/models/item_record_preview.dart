import '../../../clients/domain/party_contact.dart';
import '../../../production_pipelines/domain/pen_paper_baseline.dart';
import '../../domain/developed_for.dart';
import '../../domain/item_inputs.dart';

/// A part's full record as it will be once the server has a save, built on
/// this computer from the record it already holds
/// (Docs/architecture/18-local-first-writes.md).
///
/// The shape is the replica's own — what `GET /api/items/:id` answers, raw
/// plans and routes included — so the same `ItemDto.fromJson` reads it, and
/// the next save starts from it exactly as it would from the server's copy.
///
/// Only what a save carries changes; everything else (usage count, raw
/// plans, routes, the server's names for linked records) is kept from
/// [base]. What only the server can know — the name of a die linked for the
/// first time, say — is taken from the copy of that record when there is
/// one, and fills in by itself when the server's answer arrives.
class ItemRecordPreview {
  const ItemRecordPreview._();

  /// A new part, numbered [tempId] until the server numbers it.
  static Map<String, dynamic> created({
    required int tempId,
    required CreateItemInput input,
    required DateTime now,
    Map<String, Map<String, dynamic>> dies = const {},
    Map<String, Map<String, dynamic>> machines = const {},
  }) {
    final stamp = now.toUtc().toIso8601String();
    final base = <String, dynamic>{
      'id': tempId,
      'shortCode': '',
      'quantity': 0,
      'isArchived': false,
      'usageCount': 0,
      'createdAt': stamp,
      'propertySchema': const <Object>[],
      'combinationGroupIds': const <Object>[],
      'machines': const <Object>[],
      'dies': const <Object>[],
      'deals': const <Object>[],
      'attachments': const <Object>[],
      'unitConversions': const <Object>[],
      // Present, so this copy counts as whole: the part opens and saves again
      // from it before the server has it.
      'dieRawPlans': const <Object>[],
      'routes': const <Object>[],
    };
    return _apply(
      base,
      id: tempId,
      name: input.name,
      alias: input.alias,
      displayName: input.displayName,
      groupId: input.groupId,
      unitId: input.unitId,
      unitConversions: input.unitConversions,
      namingFormat: input.namingFormat,
      variationTree: input.variationTree,
      defaultPipelineId: input.defaultPipelineId,
      baseItemId: input.baseItemId,
      photoUrl: input.photoUrl,
      cadFileKey: input.cadFileKey,
      cadFileName: input.cadFileName,
      attachments: input.attachments,
      machineIds: input.machineIds,
      dieIds: input.dieIds,
      developedFor: input.developedFor,
      deals: input.deals,
      availableForPurchase: input.availableForPurchase,
      blankWidthMm: input.blankWidthMm,
      blankHeightMm: input.blankHeightMm,
      penPaperBaseline: input.penPaperBaseline,
      partNo: input.partNo,
      partNoSuffix: input.partNoSuffix,
      partCode: input.partCode,
      identitySpecified: true,
      stamp: stamp,
      dies: dies,
      machines: machines,
    );
  }

  /// [base] — the part's full record — with [input] saved over it.
  static Map<String, dynamic> updated({
    required Map<String, dynamic> base,
    required int id,
    required UpdateItemInput input,
    required DateTime now,
    Map<String, Map<String, dynamic>> dies = const {},
    Map<String, Map<String, dynamic>> machines = const {},
  }) => _apply(
    base,
    id: id,
    name: input.name,
    alias: input.alias,
    displayName: input.displayName,
    groupId: input.groupId,
    unitId: input.unitId,
    unitConversions: input.unitConversions,
    namingFormat: input.namingFormat,
    variationTree: input.variationTree,
    defaultPipelineId: input.defaultPipelineId,
    baseItemId: input.baseItemId,
    photoUrl: input.photoUrl,
    cadFileKey: input.cadFileKey,
    cadFileName: input.cadFileName,
    attachments: input.attachments,
    machineIds: input.machineIds,
    dieIds: input.dieIds,
    developedFor: input.developedFor,
    deals: input.deals,
    availableForPurchase: input.availableForPurchase,
    blankWidthMm: input.blankWidthMm,
    blankHeightMm: input.blankHeightMm,
    penPaperBaseline: input.penPaperBaseline,
    partNo: input.partNo,
    partNoSuffix: input.partNoSuffix,
    partCode: input.partCode,
    identitySpecified: input.partIdentitySpecified,
    stamp: now.toUtc().toIso8601String(),
    dies: dies,
    machines: machines,
  );

  /// [base] with the part's nesting replaced.
  static Map<String, dynamic> withSectionTree(
    Map<String, dynamic> base,
    Map<String, String> tree,
    DateTime now,
  ) => <String, dynamic>{
    ...base,
    'sectionTree': Map<String, String>.of(tree),
    'updatedAt': now.toUtc().toIso8601String(),
  };

  /// [base] with one die's raw plan replaced (or added).
  static Map<String, dynamic> withDieRawPlan(
    Map<String, dynamic> base,
    int itemId,
    int dieId,
    PenPaperBaseline baseline,
    DateTime now,
  ) {
    final stamp = now.toUtc().toIso8601String();
    final plans = <Object>[];
    Object? createdAt;
    for (final row in (base['dieRawPlans'] as List<dynamic>? ?? const [])) {
      if (row is Map && row['dieId'] is num && (row['dieId'] as num) == dieId) {
        createdAt = row['createdAt'];
        continue;
      }
      plans.add(row as Object);
    }
    plans.add(<String, dynamic>{
      'itemId': itemId,
      'dieId': dieId,
      'baseline': baseline.toJson(),
      'createdAt': createdAt ?? stamp,
      'updatedAt': stamp,
    });
    return <String, dynamic>{...base, 'dieRawPlans': plans};
  }

  static Map<String, dynamic> _apply(
    Map<String, dynamic> base, {
    required int id,
    required String name,
    required String alias,
    required String displayName,
    required int groupId,
    required int unitId,
    required List<ItemUnitConversionInput> unitConversions,
    required List<String> namingFormat,
    required List<ItemVariationNodeInput> variationTree,
    required String? defaultPipelineId,
    required int? baseItemId,
    required String photoUrl,
    required String cadFileKey,
    required String cadFileName,
    required List<ItemAttachmentInput> attachments,
    required List<String> machineIds,
    required List<String> dieIds,
    required DevelopedFor? developedFor,
    required List<DevelopedFor>? deals,
    required bool availableForPurchase,
    required double blankWidthMm,
    required double blankHeightMm,
    required PenPaperBaseline? penPaperBaseline,
    required int? partNo,
    required String? partNoSuffix,
    required String? partCode,
    required bool identitySpecified,
    required String stamp,
    required Map<String, Map<String, dynamic>> dies,
    required Map<String, Map<String, dynamic>> machines,
  }) {
    final row = Map<String, dynamic>.of(base);
    final baseDeveloped = base['developedFor'] is Map
        ? (base['developedFor'] as Map).cast<String, dynamic>()
        : null;
    final baseDeals = <Map<String, dynamic>>[
      for (final deal in (base['deals'] as List<dynamic>? ?? const []))
        if (deal is Map) deal.cast<String, dynamic>(),
    ];
    var nextNode = _lowestNodeId(base['variationTree']);
    row
      ..['id'] = id
      ..['name'] = name
      ..['alias'] = alias
      ..['displayName'] = displayName
      ..['groupId'] = groupId
      ..['unitId'] = unitId
      ..['unitConversions'] = [
        for (final c in unitConversions)
          <String, dynamic>{
            ..._byKey(base['unitConversions'], 'unitId', c.unitId) ?? const {},
            'unitId': c.unitId,
            'factorToPrimary': c.factorToPrimary,
          },
      ]
      ..['namingFormat'] = List<String>.of(namingFormat)
      ..['variationTree'] = [
        for (final node in variationTree)
          _node(node, id, null, stamp, () => nextNode -= 1),
      ]
      ..['defaultPipelineId'] = defaultPipelineId
      ..['photoUrl'] = photoUrl
      ..['cadFileKey'] = cadFileKey
      ..['cadFileName'] = cadFileName
      ..['attachments'] = [
        for (final a in attachments)
          <String, dynamic>{
            ..._byKey(base['attachments'], 'objectKey', a.objectKey) ??
                const {},
            'label': a.label,
            'objectKey': a.objectKey,
            'fileName': a.fileName,
          },
      ]
      ..['machines'] = _links(base['machines'], machineIds, machines)
      ..['dies'] = _links(base['dies'], dieIds, dies)
      ..['availableForPurchase'] = availableForPurchase
      ..['blankWidthMm'] = blankWidthMm
      ..['blankHeightMm'] = blankHeightMm
      ..['updatedAt'] = stamp;
    if (baseItemId != null) row['baseItemId'] = baseItemId;
    // The server keeps what is stored when a save says nothing about these.
    if (penPaperBaseline != null) {
      row['penPaperBaseline'] = penPaperBaseline.toJson();
    }
    final hadNo = row['partNo'];
    if (identitySpecified || partNo != null) row['partNo'] = partNo;
    // As the server does it: letters said are kept; not said, they go when
    // the number changes or is cleared.
    if (identitySpecified || partNoSuffix != null) {
      row['partNoSuffix'] = partNoSuffix ?? '';
    } else if (partNo != null && partNo != hadNo) {
      row['partNoSuffix'] = '';
    }
    if (row['partNo'] == null) row['partNoSuffix'] = '';
    if (identitySpecified || partCode != null) row['partCode'] = partCode ?? '';
    if (developedFor != null) {
      final full = _developed(developedFor, baseDeveloped);
      row['developedFor'] = full;
      row['developedForClientId'] = developedFor.clientId;
      row['developedForClientName'] = full['clientName'];
    }
    if (deals != null) {
      row['deals'] = [
        for (final deal in deals)
          _developed(
            deal,
            baseDeals.where((d) => d['clientId'] == deal.clientId).firstOrNull,
          ),
      ];
    }
    return row;
  }

  /// Who the part was made for, with the names the server would send back:
  /// what the save carries, the names kept from the stored block when it is
  /// the same company.
  static Map<String, dynamic> _developed(
    DevelopedFor d,
    Map<String, dynamic>? stored,
  ) {
    final same = stored != null && stored['clientId'] == d.clientId;
    String keep(String typed, String key) =>
        typed.isNotEmpty ? typed : (same ? '${stored[key] ?? ''}' : '');
    return <String, dynamic>{
      if (same) ...stored,
      'kind': d.kind.wire,
      'clientId': d.clientId,
      if (d.contactIds != null) 'contactIds': d.contactIds,
      if (d.contacts.isNotEmpty || !same)
        'contacts': [for (final c in d.contacts) _contact(c)],
      'clientName': keep(d.clientName, 'clientName'),
      'subContractorId': d.subContractorId,
      'subContractorName': keep(d.subContractorName, 'subContractorName'),
      'companyName': keep(d.companyName, 'companyName'),
      'contactName': keep(d.contactName, 'contactName'),
      'designation': keep(d.designation, 'designation'),
      'phone': keep(d.phone, 'phone'),
      'email': keep(d.email, 'email'),
      'at': d.at?.toUtc().toIso8601String(),
      'quotationAmount': d.quotationAmount,
      'costAmount': d.costAmount,
    };
  }

  static Map<String, dynamic> _contact(PartyContact c) => <String, dynamic>{
    'id': c.id,
    'partyType': c.partyType,
    'partyId': c.partyId,
    ...c.toJson(),
    'isPrimary': c.isPrimary,
    'isArchived': c.isArchived,
  };

  /// The linked dies or machines in the order saved: the stored link when
  /// it was linked already, the copy of the record when it is new here,
  /// else just its id until the server answers.
  static List<Map<String, dynamic>> _links(
    Object? stored,
    List<String> ids,
    Map<String, Map<String, dynamic>> records,
  ) => [
    for (final id in ids)
      _byKey(stored, 'id', id) ?? records[id] ?? <String, dynamic>{'id': id},
  ];

  static Map<String, dynamic> _node(
    ItemVariationNodeInput node,
    int itemId,
    int? parentId,
    String stamp,
    int Function() nextTempId,
  ) {
    // A node the server has not numbered gets its own negative id here, so
    // screens keyed by node id tell new ones apart. The request sends any id
    // below 1 as new (ItemVariationNodeRequest.toJson).
    final id = (node.id != null && node.id != 0) ? node.id! : nextTempId();
    return <String, dynamic>{
      'id': id,
      'itemId': itemId,
      'parentNodeId': parentId ?? node.parentNodeId,
      'kind': node.kind.name,
      'name': node.name,
      'code': node.code,
      'displayName': node.displayName,
      'inputType': node.inputType,
      'nameJoin': node.nameJoin,
      'numericMin': node.numericMin,
      'numericMax': node.numericMax,
      'materialTypeId': node.materialTypeId,
      'isArchived': false,
      'createdAt': stamp,
      'updatedAt': stamp,
      'children': [
        for (final child in node.children)
          _node(child, itemId, id, stamp, nextTempId),
      ],
    };
  }

  static int _lowestNodeId(Object? tree) {
    var lowest = 0;
    void walk(Object? nodes) {
      for (final node in (nodes as List<dynamic>? ?? const [])) {
        if (node is! Map) continue;
        final id = node['id'];
        if (id is int && id < lowest) lowest = id;
        walk(node['children']);
      }
    }

    walk(tree);
    return lowest;
  }

  static Map<String, dynamic>? _byKey(Object? rows, String key, Object value) {
    for (final row in (rows as List<dynamic>? ?? const [])) {
      if (row is Map && '${row[key]}' == '$value') {
        return row.cast<String, dynamic>();
      }
    }
    return null;
  }
}
