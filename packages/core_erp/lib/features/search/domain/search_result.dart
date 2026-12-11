class SearchResult {
  const SearchResult({
    required this.type,
    required this.id,
    required this.label,
    required this.subLabel,
    this.metadata = const {},
  });

  final String type;
  final String id;
  final String label;
  final String subLabel;
  final Map<String, dynamic> metadata;

  /// The record's profile, as the server laid it out: label and value, in
  /// the order to show them.
  List<({String label, String value})> get profile => [
    for (final row in (metadata['profile'] as List? ?? const []))
      if (row is Map)
        (label: '${row['label'] ?? ''}', value: '${row['value'] ?? ''}'),
  ];

  String get photoUrl => '${metadata['photoUrl'] ?? ''}';

  static Iterable<Map> _maps(Object? list) =>
      (list is List ? list : const []).whereType<Map>();

  static String _text(Object? value) => value == null ? '' : '$value'.trim();

  /// The profile's fields under their headings. A field the record should
  /// have is kept with an empty value, so the profile can say it is missing.
  /// A hit that carries only [profile] gives those lines under "Details".
  List<({String group, String label, String value})> get details {
    final rows = _maps(metadata['details']).toList();
    if (rows.isEmpty) {
      return [
        for (final line in profile)
          (group: 'Details', label: line.label, value: line.value),
      ];
    }
    return [
      for (final row in rows)
        (
          group: _text(row['group']),
          label: _text(row['label']),
          value: _text(row['value']),
        ),
    ];
  }

  /// "Active", "Archived", "Under repair"…, with how to colour it:
  /// good, warn, bad or muted. Null when the hit says nothing.
  ({String label, String tone})? get status {
    final raw = metadata['status'];
    if (raw is! Map || _text(raw['label']).isEmpty) return null;
    return (label: _text(raw['label']), tone: _text(raw['tone']));
  }

  /// The people on the record: a company's contacts.
  List<({String name, String role, String phone, String email})> get people => [
    for (final row in _maps(metadata['people']))
      (
        name: _text(row['name']),
        role: _text(row['role']),
        phone: _text(row['phone']),
        email: _text(row['email']),
      ),
  ];

  /// Counts to show at the top: "Parts developed · 4".
  List<({String label, String value})> get stats => [
    for (final row in _maps(metadata['stats']))
      (label: _text(row['label']), value: _text(row['value'])),
  ];

  /// Other records tied to this one, by heading. [total] may be more than
  /// the rows carried.
  List<RelatedRecords> get related => [
    for (final list in _maps(metadata['related']))
      RelatedRecords(
        title: _text(list['title']),
        total: (list['total'] as num?)?.toInt() ?? 0,
        rows: [
          for (final row in _maps(list['rows']))
            RelatedRecord(
              type: _text(row['type']),
              id: _text(row['id']),
              label: _text(row['label']),
              subLabel: _text(row['sub']),
            ),
        ],
      ),
  ];

  factory SearchResult.fromJson(Map<String, dynamic> json) {
    return SearchResult(
      type: json['type'] as String? ?? 'item',
      id: json['id']?.toString() ?? '',
      label: json['label'] as String? ?? '',
      subLabel: json['subLabel'] as String? ?? '',
      metadata: json['metadata'] as Map<String, dynamic>? ?? {},
    );
  }
}

/// One record tied to the profile's: a part made on this die, a member of
/// this department.
class RelatedRecord {
  const RelatedRecord({
    required this.type,
    required this.id,
    required this.label,
    this.subLabel = '',
  });

  final String type;
  final String id;
  final String label;
  final String subLabel;
}

class RelatedRecords {
  const RelatedRecords({
    required this.title,
    required this.rows,
    this.total = 0,
  });

  final String title;
  final int total;
  final List<RelatedRecord> rows;
}
