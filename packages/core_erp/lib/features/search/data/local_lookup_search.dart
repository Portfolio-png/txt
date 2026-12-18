import '../domain/search_result.dart';

/// How many related records a profile carries per heading.
const int _relatedCap = 12;

/// "Search everything" answered from this computer's own copy of the masters
/// — the same matching and the same profile lines the server gives
/// (backend/modules/search/routes.js; keep the two alike), so the lookup
/// finds a record with no connection, and one saved here that the server
/// does not have yet.
///
/// A hit from here also carries the fuller profile the lookup draws — fields
/// under headings (a missing one kept, to be shown as missing), the company's
/// people, a status, and the records tied to this one (a client's parts, a
/// die's parts, a department's people). Those ties need the other masters'
/// copies, so only this side gives them; a hit from the server draws its
/// plain lines.
///
/// Each list is the records as the server sends them (their JSON). A kind
/// left out of [lists] is not searched: its copy could not answer.
class LocalLookupSearch {
  const LocalLookupSearch._();

  /// The kinds, in the order their hits are listed.
  static const List<String> kinds = <String>[
    'client',
    'vendor',
    'department',
    'employee',
    'machine',
    'die',
    'item',
  ];

  static List<SearchResult> search(
    String query,
    Map<String, List<Map<String, dynamic>>> lists, {
    int perKind = 8,
  }) {
    final tokens = query
        .trim()
        .split(RegExp(r'\s+'))
        .map(_squash)
        .where((token) => token.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return const <SearchResult>[];
    final departments = lists['department'] ?? const [];
    final employees = lists['employee'] ?? const [];
    String departmentOf(Map<String, dynamic> employee) {
      final id = '${employee['departmentId'] ?? ''}';
      if (id.isEmpty) return '';
      for (final department in departments) {
        if ('${department['id']}' == id) return _s(department['name']);
      }
      return '';
    }

    final out = <SearchResult>[];
    for (final kind in kinds) {
      final rows = lists[kind];
      if (rows == null) continue;
      final hits = <({Map<String, dynamic> row, String label, int rank})>[];
      for (final row in rows) {
        final hay = _hay(kind, row, departmentOf).map(_squash).join(' ');
        if (!tokens.every(hay.contains)) continue;
        final label = _label(kind, row);
        hits.add((
          row: row,
          label: label,
          // Names that start with what was typed come first.
          rank: _squash(label).startsWith(tokens.first) ? 0 : 1,
        ));
      }
      hits.sort((a, b) {
        final byRank = a.rank.compareTo(b.rank);
        return byRank != 0
            ? byRank
            : a.label.toLowerCase().compareTo(b.label.toLowerCase());
      });
      for (final hit in hits.take(perKind)) {
        final row = hit.row;
        final lines = <List<String>>[
          for (final line in _profile(kind, row, departmentOf, employees))
            if (line[1].trim().isNotEmpty) line,
        ];
        out.add(
          SearchResult(
            type: kind,
            id: '${row['id'] ?? ''}',
            label: hit.label.isEmpty ? '$kind ${row['id']}' : hit.label,
            subLabel: _sub(kind, row, departmentOf),
            metadata: <String, dynamic>{
              'photoUrl': _photo(kind, row),
              'profile': [
                for (final line in lines) {'label': line[0], 'value': line[1]},
              ],
              ..._rich(kind, row, departmentOf, lists),
              if (kind == 'item') 'baseItemId': '${row['id'] ?? ''}',
            },
          ),
        );
      }
    }
    return out;
  }

  static String _s(Object? value) => value == null ? '' : '$value'.trim();

  /// Letters and digits only: "98 220-11" finds 9822011, and case is ignored.
  static String _squash(Object? text) => _s(
    text,
  ).toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

  static Map<String, dynamic> _parts(Map<String, dynamic> row) {
    final parts = row['addressParts'];
    return parts is Map ? parts.cast<String, dynamic>() : const {};
  }

  static List<Map<String, dynamic>> _contacts(Map<String, dynamic> row) => [
    for (final contact in (row['contacts'] as List? ?? const []))
      if (contact is Map) contact.cast<String, dynamic>(),
  ];

  static String _address(Map<String, dynamic> row) {
    final p = _parts(row);
    final typed = [
      p['line1'],
      p['line2'],
      p['city'],
      p['district'],
      p['state'],
      p['pincode'],
    ].map(_s).where((part) => part.isNotEmpty).join(', ');
    return typed.isNotEmpty ? typed : _s(row['address']);
  }

  static String _join(Iterable<Object?> parts) =>
      parts.map(_s).where((part) => part.isNotEmpty).join(' • ');

  static String _label(String kind, Map<String, dynamic> row) => switch (kind) {
    'die' =>
      _s(row['toolCode']).isNotEmpty ? _s(row['toolCode']) : _s(row['name']),
    'item' =>
      _s(row['displayName']).isNotEmpty
          ? _s(row['displayName'])
          : _s(row['name']),
    _ => _s(row['name']),
  };

  static String _photo(String kind, Map<String, dynamic> row) {
    switch (kind) {
      case 'client' || 'vendor':
        return _s(row['logoUrl']).isNotEmpty
            ? _s(row['logoUrl'])
            : _s(row['photoUrl']);
      case 'department':
        return _s(row['photoUrl']);
      case 'employee':
        return _s(row['employeePhotoUrl']);
      case 'machine':
        return _s(row['primaryPhotoUrl']);
      case 'die':
        final photos = row['photoUrls'];
        return photos is List && photos.isNotEmpty ? _s(photos.first) : '';
      default:
        return '';
    }
  }

  static List<Object?> _hay(
    String kind,
    Map<String, dynamic> r,
    String Function(Map<String, dynamic>) departmentOf,
  ) => switch (kind) {
    'client' => [
      r['name'],
      r['alias'],
      r['gstNumber'],
      r['phone'],
      r['email'],
      r['address'],
      r['contactName'],
      ..._parts(r).values,
      for (final c in _contacts(r)) ...[
        c['name'],
        c['phone'],
        c['email'],
        c['designation'],
      ],
    ],
    'vendor' => [
      r['name'],
      r['alias'],
      r['gstNumber'],
      r['phone'],
      r['email'],
      r['address'],
      r['contactName'],
      ..._parts(r).values,
    ],
    'department' => [r['name'], r['description']],
    'employee' => [
      r['name'],
      r['role'],
      r['phone'],
      r['email'],
      r['barcodeId'],
      departmentOf(r),
    ],
    'machine' => [
      r['name'],
      r['assetId'],
      r['barcode'],
      r['machineMake'],
      r['feederMake'],
      r['status'],
    ],
    'die' => [
      r['toolCode'],
      // Codes it had before (doc 20): typed, they still find it.
      ..._list(r['formerCodes']),
      r['name'],
      r['dieType'],
      r['dieTypeLabel'],
      r['madeBy'],
      r['storeArea'],
      r['rackNo'],
      r['status'],
    ],
    _ => [
      r['name'],
      r['displayName'],
      r['alias'],
      r['partCode'],
      ..._list(r['formerCodes']),
    ],
  };

  static List<Object?> _list(Object? value) =>
      value is List ? value : const <Object?>[];

  static String _sub(
    String kind,
    Map<String, dynamic> r,
    String Function(Map<String, dynamic>) departmentOf,
  ) {
    switch (kind) {
      case 'client':
        final phone = _s(r['phone']).isNotEmpty
            ? _s(r['phone'])
            : _contacts(r)
                  .map((c) => _s(c['phone']))
                  .firstWhere((p) => p.isNotEmpty, orElse: () => '');
        return _join([r['alias'], phone, _parts(r)['city']]);
      case 'vendor':
        return _join([r['alias'], r['phone'], _parts(r)['city']]);
      case 'department':
        return _s(r['description']).isEmpty
            ? 'Department'
            : _s(r['description']);
      case 'employee':
        return _join([r['role'], departmentOf(r), r['phone']]);
      case 'machine':
        return _join([r['assetId'], r['machineMake'], r['status']]);
      case 'die':
        return _join([
          _s(r['dieTypeLabel']).isNotEmpty ? r['dieTypeLabel'] : r['dieType'],
          _s(r['madeBy']).isEmpty ? '' : 'by ${_s(r['madeBy'])}',
          _s(r['rackNo']).isEmpty ? '' : 'rack ${_s(r['rackNo'])}',
        ]);
      default:
        return 'Part #${r['id']}';
    }
  }

  static List<List<String>> _profile(
    String kind,
    Map<String, dynamic> r,
    String Function(Map<String, dynamic>) departmentOf,
    List<Map<String, dynamic>> employees,
  ) {
    List<String> line(String label, Object? value) => [label, _s(value)];
    final archived = r['isArchived'] == true;
    switch (kind) {
      case 'client':
        return [
          line('Alias', r['alias']),
          line('GST', r['gstNumber']),
          line('Phone', r['phone']),
          line('Email', r['email']),
          line('Address', _address(r)),
          for (final c in _contacts(r))
            if (c['isArchived'] != true)
              line(
                _s(c['designation']).isEmpty
                    ? 'Contact'
                    : 'Contact (${_s(c['designation'])})',
                _join([c['name'], c['phone'], c['email']]),
              ),
          line('Status', archived ? 'Archived' : 'Active'),
        ];
      case 'vendor':
        return [
          line('Alias', r['alias']),
          line('GST', r['gstNumber']),
          line('Contact', r['contactName']),
          line('Phone', r['phone']),
          line('Email', r['email']),
          line('Address', _address(r)),
          line(
            'Supplies',
            [
              if (r['suppliesRawMaterial'] == true) 'Raw material',
              if (r['doesOutsourcing'] == true) 'Outsourced work',
            ].join(', '),
          ),
          line('Status', archived ? 'Archived' : 'Active'),
        ];
      case 'department':
        final people = [
          for (final e in employees)
            if ('${e['departmentId'] ?? ''}' == '${r['id']}') e,
        ];
        return [
          line('About', r['description']),
          line('People', people.isEmpty ? 'None yet' : '${people.length}'),
          for (final e in people.take(12))
            line(_s(e['role']).isEmpty ? 'Member' : _s(e['role']), e['name']),
        ];
      case 'employee':
        final works = _s(r['employmentType']);
        return [
          line('Role', r['role']),
          line('Department', departmentOf(r)),
          line('Phone', r['phone']),
          line('Email', r['email']),
          line('Works', works == 'in-house' ? 'In house' : works),
          line('Barcode', r['barcodeId']),
          line('Status', r['status']),
        ];
      case 'machine':
        return [
          line('Asset ID', r['assetId']),
          line('Barcode', r['barcode']),
          line('Make', r['machineMake']),
          line(
            'Made',
            _s(r['manufacturedOn']).isNotEmpty
                ? r['manufacturedOn']
                : r['manufacturedYear'],
          ),
          line('Feeder make', r['feederMake']),
          line('Status', r['status']),
        ];
      case 'die':
        return [
          line('Die code', r['toolCode']),
          line('Made for', r['name']),
          line(
            'Type',
            _s(r['dieTypeLabel']).isNotEmpty ? r['dieTypeLabel'] : r['dieType'],
          ),
          line('Made by', r['madeBy']),
          line('No. of sets', r['noOfSet']),
          line('Cavities', r['numberOfCavities']),
          line('Store area', r['storeArea']),
          line('Rack', r['rackNo']),
          line('Status', r['status']),
        ];
      default:
        return const [];
    }
  }

  static int? _int(Object? value) =>
      value is num ? value.toInt() : int.tryParse(_s(value));

  static Iterable<Map> _mapsIn(Object? list) =>
      (list is List ? list : const []).whereType<Map>();

  /// The clients a part was developed for, the dies it is made on, the
  /// machines it runs on.
  static Set<int> _clientsOf(Map<String, dynamic> item) {
    final developedFor = item['developedFor'];
    return {
      ?_int(item['developedForClientId']),
      if (developedFor is Map) ?_int(developedFor['clientId']),
      for (final deal in _mapsIn(item['deals'])) ?_int(deal['clientId']),
    };
  }

  static Set<int> _idsIn(Object? list, String otherKey) => {
    for (final row in _mapsIn(list)) ?_int(row['id'] ?? row[otherKey]),
  };

  static ({String label, String tone}) _status(
    String kind,
    Map<String, dynamic> r,
  ) {
    if (r['isArchived'] == true) return (label: 'Archived', tone: 'muted');
    final raw = _s(r['status']);
    if (raw.isEmpty) {
      return kind == 'client' || kind == 'vendor' || kind == 'department'
          ? (label: 'Active', tone: 'good')
          : (label: '', tone: '');
    }
    final low = raw.toLowerCase();
    final label = raw[0].toUpperCase() + raw.substring(1).replaceAll('_', ' ');
    final tone =
        RegExp(r'inactive|archiv|retired|left|scrap|broken|down').hasMatch(low)
        ? 'bad'
        : RegExp(r'repair|maint|stall|hold|idle|leave').hasMatch(low)
        ? 'warn'
        : RegExp(r'active|running|available|in.?use|ok|ready').hasMatch(low)
        ? 'good'
        : 'muted';
    return (label: label, tone: tone);
  }

  /// The fuller profile: see the class comment.
  static Map<String, dynamic> _rich(
    String kind,
    Map<String, dynamic> r,
    String Function(Map<String, dynamic>) departmentOf,
    Map<String, List<Map<String, dynamic>>> lists,
  ) {
    if (kind == 'item') return const {};
    final id = _int(r['id']);
    final details = <Map<String, String>>[];
    // [keep]: a field every record of this kind should have; shown as
    // missing when empty. The others are left out when empty.
    void field(String group, String label, Object? value, {bool keep = false}) {
      final text = _s(value);
      if (text.isEmpty && !keep) return;
      details.add({'group': group, 'label': label, 'value': text});
    }

    final people = <Map<String, String>>[];
    final related = <Map<String, dynamic>>[];
    final stats = <Map<String, String>>[];

    void relate(
      String title,
      String stat,
      String type,
      Iterable<Map<String, dynamic>>? rows,
      String Function(Map<String, dynamic>) sub,
    ) {
      // No copy of that master on this computer: say nothing, not "none".
      if (rows == null) return;
      final all = rows.where((row) => row['isArchived'] != true).toList()
        ..sort(
          (a, b) => _label(
            type,
            a,
          ).toLowerCase().compareTo(_label(type, b).toLowerCase()),
        );
      stats.add({'label': stat, 'value': '${all.length}'});
      related.add({
        'title': title,
        'total': all.length,
        'rows': [
          for (final row in all.take(_relatedCap))
            {
              'type': type,
              'id': '${row['id'] ?? ''}',
              'label': _label(type, row),
              'sub': sub(row),
            },
        ],
      });
    }

    String partSub(Map<String, dynamic> item) => _s(item['partCode']);
    final items = lists['item'];
    final employees = lists['employee'];

    switch (kind) {
      case 'client' || 'vendor':
        if (kind == 'vendor') {
          field('Contact', 'Contact person', r['contactName']);
        }
        field('Contact', 'Phone', r['phone'], keep: true);
        field('Contact', 'Email', r['email'], keep: true);
        field('Business', 'GST', r['gstNumber'], keep: true);
        field('Business', 'Alias', r['alias']);
        if (kind == 'vendor') {
          field(
            'Business',
            'Supplies',
            [
              if (r['suppliesRawMaterial'] == true) 'Raw material',
              if (r['doesOutsourcing'] == true) 'Outsourced work',
            ].join(', '),
          );
        }
        field('Address', 'Address', _address(r), keep: true);
        for (final c in _contacts(r)) {
          if (c['isArchived'] == true || _s(c['name']).isEmpty) continue;
          people.add({
            'name': _s(c['name']),
            'role': _s(c['designation']),
            'phone': _s(c['phone']),
            'email': _s(c['email']),
          });
        }
        if (kind == 'client') {
          stats.add({'label': 'People', 'value': '${people.length}'});
          relate(
            'Parts developed for this client',
            'Parts developed',
            'item',
            items?.where((item) => id != null && _clientsOf(item).contains(id)),
            partSub,
          );
        }
      case 'department':
        field('About', 'About', r['description'], keep: true);
        relate(
          'People in this department',
          'People',
          'employee',
          employees?.where((e) => '${e['departmentId'] ?? ''}' == '${r['id']}'),
          (e) => _join([e['role'], e['phone']]),
        );
      case 'employee':
        final works = _s(r['employmentType']);
        field('Work', 'Role', r['role'], keep: true);
        field('Work', 'Department', departmentOf(r), keep: true);
        field('Work', 'Works', works == 'in-house' ? 'In house' : works);
        field('Contact', 'Phone', r['phone'], keep: true);
        field('Contact', 'Email', r['email']);
        field('Identity', 'Barcode', r['barcodeId']);
        final departmentId = '${r['departmentId'] ?? ''}';
        if (departmentId.isNotEmpty && lists['department'] != null) {
          final mates = employees?.where(
            (e) =>
                '${e['departmentId'] ?? ''}' == departmentId &&
                '${e['id']}' != '${r['id']}',
          );
          relate(
            'Works with',
            'In the same department',
            'employee',
            mates,
            (e) => _join([e['role'], e['phone']]),
          );
        }
      case 'machine':
        field('Identity', 'Asset ID', r['assetId'], keep: true);
        field('Identity', 'Barcode', r['barcode']);
        field('Make', 'Make', r['machineMake'], keep: true);
        field(
          'Make',
          'Made',
          _s(r['manufacturedOn']).isNotEmpty
              ? r['manufacturedOn']
              : r['manufacturedYear'],
        );
        field('Make', 'Feeder make', r['feederMake']);
        relate(
          'Parts run on this machine',
          'Parts',
          'item',
          items?.where(
            (item) =>
                id != null &&
                _idsIn(item['machines'], 'machineId').contains(id),
          ),
          partSub,
        );
      case 'die':
        field('Identity', 'Die code', r['toolCode'], keep: true);
        field('Identity', 'Made for', r['name']);
        field(
          'Identity',
          'Type',
          _s(r['dieTypeLabel']).isNotEmpty ? r['dieTypeLabel'] : r['dieType'],
          keep: true,
        );
        field('Making', 'Made by', r['madeBy'], keep: true);
        field('Making', 'No. of sets', r['noOfSet']);
        field('Making', 'Cavities', r['numberOfCavities']);
        field('Storage', 'Store area', r['storeArea'], keep: true);
        field('Storage', 'Rack', r['rackNo'], keep: true);
        relate(
          'Parts made on this die',
          'Parts',
          'item',
          items?.where(
            (item) => id != null && _idsIn(item['dies'], 'dieId').contains(id),
          ),
          partSub,
        );
    }
    final status = _status(kind, r);
    return <String, dynamic>{
      'details': details,
      if (status.label.isNotEmpty)
        'status': {'label': status.label, 'tone': status.tone},
      'people': people,
      'stats': stats,
      'related': related,
    };
  }
}
