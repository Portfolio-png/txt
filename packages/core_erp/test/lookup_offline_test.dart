import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/features/search/data/local_lookup_search.dart';
import 'package:core_erp/features/search/data/repositories/local_first_search_repository.dart';
import 'package:core_erp/features/search/data/repositories/search_repository.dart';
import 'package:core_erp/features/search/domain/search_result.dart';
import 'package:flutter_test/flutter_test.dart';

// The lookup answers from this computer's copy (owner, 2026-12-11: "make it
// offline too, if the data hasn't synced then search would scare my client").

/// A copy of the masters: a table left out cannot answer (null), as a copy
/// not downloaded yet cannot.
class _Copy extends ReplicaReader {
  _Copy(this.tables) : super(replica: () async => null, isHydrated: () => true);

  final Map<String, List<Map<String, dynamic>>> tables;

  @override
  Future<List<T>?> readAll<T>(
    String table, {
    required String orderBy,
    required T? Function(Map<String, dynamic>) fromJson,
    String? where,
    List<Object?>? whereArgs,
    String keyColumn = 'id',
    bool includeNew = true,
    int Function(T a, T b)? overlaySort,
  }) async {
    final rows = tables[table];
    if (rows == null) return null;
    return [for (final row in rows) ?fromJson(row)];
  }
}

class _Server implements SearchRepository {
  _Server({this.down = false, this.answer = const []});

  final bool down;
  final List<SearchResult> answer;
  int asked = 0;

  @override
  Future<List<SearchResult>> searchEverything(String query) async {
    asked += 1;
    if (down) throw Exception('no connection');
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _all = <String, List<Map<String, dynamic>>>{
  'local_clients': [
    {
      'id': 1,
      'name': 'Zenlook Fans',
      'alias': 'ZLF',
      'gstNumber': '27ZENLK1234F1Z5',
      'phone': '98220 11223',
      'addressParts': {'city': 'Pune'},
      'contacts': [
        {'name': 'Asha', 'designation': 'Purchase', 'phone': '9000000001'},
      ],
    },
    // Saved on this computer, not on the server yet: a temporary id.
    {'id': -7, 'name': 'Zenlook New Client'},
  ],
  'local_vendors': [
    {'id': 2, 'name': 'Zenlook Steel', 'contactName': 'Meera'},
  ],
  'local_departments': [
    {'id': 3, 'name': 'Zenlook Press Shop', 'description': 'Presses'},
  ],
  'local_employees': [
    {
      'id': 4,
      'name': 'Zenlook Ramesh',
      'role': 'Operator',
      'departmentId': 3,
      'aadharNumber': '1234 5678 9012',
      'panNumber': 'ABCDE1234F',
    },
  ],
  'local_machines': [
    {'id': '5', 'name': 'Zenlook Press 40T', 'assetId': 'ZL-M-1'},
  ],
  'local_dies': [
    {'id': '6', 'toolCode': 'ZENLOOK-CD-1', 'rackNo': 'R7', 'noOfSet': 2},
  ],
  'local_items': [
    {'id': 7, 'name': 'Zenlook Patti', 'displayName': 'Zenlook Patti'},
  ],
};

String? _line(SearchResult hit, String label) {
  for (final line in hit.profile) {
    if (line.label == label) return line.value;
  }
  return null;
}

void main() {
  group('the fuller profile', richProfileTests);
  test(
    'with no connection, every master is still found, with its profile',
    () async {
      final server = _Server(down: true);
      final repo = LocalFirstSearchRepository(
        remote: server,
        replica: () async => null,
        isHydrated: () => true,
        reader: _Copy(_all),
      );
      final hits = await repo.searchEverything('zenlook');
      expect(
        server.asked,
        0,
        reason: 'the copy answered; the server is not asked',
      );
      expect(hits.map((hit) => hit.type).toSet(), {
        'client',
        'vendor',
        'department',
        'employee',
        'machine',
        'die',
        'item',
      });
      final byLabel = {for (final hit in hits) hit.label: hit};
      expect(
        byLabel.containsKey('Zenlook New Client'),
        isTrue,
        reason: 'saved here, not synced yet: found all the same',
      );
      expect(_line(byLabel['Zenlook Fans']!, 'GST'), '27ZENLK1234F1Z5');
      expect(
        _line(byLabel['Zenlook Fans']!, 'Contact (Purchase)'),
        'Asha • 9000000001',
      );
      expect(_line(byLabel['Zenlook Press Shop']!, 'People'), '1');
      expect(
        _line(byLabel['Zenlook Ramesh']!, 'Department'),
        'Zenlook Press Shop',
      );
      expect(_line(byLabel['ZENLOOK-CD-1']!, 'No. of sets'), '2');
      // Never an ID number.
      final whole = hits.map((hit) => '${hit.metadata}').join();
      expect(whole.contains('1234 5678 9012'), isFalse);
      expect(whole.contains('ABCDE1234F'), isFalse);
    },
  );

  test(
    'a phone is found however it was typed, and every word has to match',
    () {
      final lists = {
        'client': _all['local_clients']!,
        'vendor': _all['local_vendors']!,
      };
      expect(
        LocalLookupSearch.search('9822011223', lists).single.label,
        'Zenlook Fans',
      );
      expect(
        LocalLookupSearch.search('zenlook meera', lists).single.type,
        'vendor',
      );
      expect(LocalLookupSearch.search('zenlook nobody', lists), isEmpty);
      expect(LocalLookupSearch.search('   ', lists), isEmpty);
    },
  );

  test('a master whose copy cannot answer is asked of the server', () async {
    const fromServer = SearchResult(
      type: 'die',
      id: '6',
      label: 'ZENLOOK-CD-1',
      subLabel: '',
    );
    final server = _Server(
      answer: const [
        fromServer,
        // The server's client hit is not used: the copy answered for clients.
        SearchResult(type: 'client', id: '1', label: 'STALE', subLabel: ''),
      ],
    );
    final copy = Map.of(_all)..remove('local_dies');
    final repo = LocalFirstSearchRepository(
      remote: server,
      replica: () async => null,
      isHydrated: () => true,
      reader: _Copy(copy),
    );
    final hits = await repo.searchEverything('zenlook');
    expect(server.asked, 1);
    expect(hits.where((hit) => hit.type == 'die').single.label, 'ZENLOOK-CD-1');
    expect(hits.any((hit) => hit.label == 'STALE'), isFalse);
  });

  test(
    'offline with part of the copy: what is here is shown, not an error',
    () async {
      final copy = Map.of(_all)..remove('local_dies');
      final repo = LocalFirstSearchRepository(
        remote: _Server(down: true),
        replica: () async => null,
        isHydrated: () => true,
        reader: _Copy(copy),
      );
      final hits = await repo.searchEverything('zenlook');
      expect(hits.any((hit) => hit.type == 'client'), isTrue);
      expect(hits.any((hit) => hit.type == 'die'), isFalse);
    },
  );

  test(
    'offline with no copy at all: it says so instead of "nothing found"',
    () async {
      final repo = LocalFirstSearchRepository(
        remote: _Server(down: true),
        replica: () async => null,
        isHydrated: () => true,
        reader: _Copy(const {}),
      );
      await expectLater(repo.searchEverything('zenlook'), throwsException);
    },
  );
}

// The fuller profile, built from this computer's copy alone.
void richProfileTests() {
  Map<String, List<Map<String, dynamic>>> lists() => {
    'client': [
      {
        'id': 5,
        'name': 'Alakh Brass',
        'gstNumber': '24ABCDE1234F1Z5',
        'addressParts': {'city': 'Jamnagar'},
        'contacts': [
          {'name': 'Hiren Patel', 'designation': 'Purchase', 'phone': '98980'},
          {'name': 'Old One', 'isArchived': true},
        ],
      },
    ],
    'department': [
      {'id': 1, 'name': 'Press Shop'},
    ],
    'employee': [
      {'id': 2, 'name': 'Ramesh', 'role': 'Operator', 'departmentId': 1},
      {'id': 3, 'name': 'Suresh', 'role': 'Helper', 'departmentId': 1},
    ],
    'die': [
      {'id': 7, 'toolCode': 'CD-48', 'status': 'under_repair'},
    ],
    'item': [
      {
        'id': 40,
        'name': 'Clip',
        'partCode': 'SADP48',
        'developedFor': {'clientId': 5},
        'dies': [
          {'id': 7},
        ],
      },
      {
        'id': 41,
        'name': 'Bracket',
        'deals': [
          {'clientId': 5},
        ],
      },
      {'id': 42, 'name': 'Gone', 'developedForClientId': 5, 'isArchived': true},
      {'id': 43, 'name': 'Other', 'developedForClientId': 9},
    ],
  };

  test('a client: missing fields kept, people, and the parts made for it', () {
    final hit = LocalLookupSearch.search('alakh', lists()).single;
    final byLabel = {for (final d in hit.details) d.label: d};
    expect(byLabel['GST']!.value, '24ABCDE1234F1Z5');
    expect(byLabel['GST']!.group, 'Business');
    expect(byLabel['Phone']!.value, '', reason: 'kept, to be shown as missing');
    expect(byLabel.containsKey('Alias'), isFalse);
    expect(hit.status, (label: 'Active', tone: 'good'));
    expect(hit.people.single.name, 'Hiren Patel');
    expect(hit.people.single.role, 'Purchase');
    final parts = hit.related.single;
    expect(parts.title, 'Parts developed for this client');
    expect(parts.total, 2);
    expect(parts.rows.map((r) => r.label), ['Bracket', 'Clip']);
    expect(parts.rows.last.subLabel, 'SADP48');
    expect(hit.stats.map((s) => '${s.label} ${s.value}'), [
      'People 1',
      'Parts developed 2',
    ]);
  });

  test('a die lists its parts; a department its people; status is toned', () {
    final die = LocalLookupSearch.search('cd48', lists()).single;
    expect(die.status, (label: 'Under repair', tone: 'warn'));
    expect(die.related.single.rows.single.label, 'Clip');
    final department = LocalLookupSearch.search(
      'press',
      lists(),
    ).firstWhere((hit) => hit.type == 'department');
    expect(department.related.single.rows.map((r) => r.label), [
      'Ramesh',
      'Suresh',
    ]);
  });

  test('with no copy of the parts, a client says nothing about parts', () {
    final hit = LocalLookupSearch.search(
      'alakh',
      lists()..remove('item'),
    ).single;
    expect(hit.related, isEmpty);
    expect(hit.stats.map((s) => s.label), ['People']);
  });
}
