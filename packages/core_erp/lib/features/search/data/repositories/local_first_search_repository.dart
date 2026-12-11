import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/sync/replica_reader.dart';
import '../../domain/search_result.dart';
import '../../domain/universal_barcode_entity.dart';
import '../local_lookup_search.dart';
import 'search_repository.dart';

/// "Search everything" from this computer's copy first
/// (Docs/architecture/18-local-first-writes.md): the lookup answers with no
/// connection, at once, and finds a record saved here that has not reached
/// the server yet — a search that found nothing for a client just typed in
/// would look like the client was lost (owner, 2026-12-11: "make it offline
/// too, if the data hasn't synced then search would scare my client").
///
/// A master whose copy cannot answer (not downloaded yet, or just written
/// to) is asked of the server instead; if the server cannot be reached
/// either, what the copy did find is still shown. Everything else goes to
/// the server as before.
class LocalFirstSearchRepository implements SearchRepository {
  LocalFirstSearchRepository({
    required SearchRepository remote,
    required Future<Database?> Function() replica,
    required bool Function() isHydrated,
    ReplicaReader? reader,
  }) : _remote = remote,
       _reader =
           reader ?? ReplicaReader(replica: replica, isHydrated: isHydrated);

  final SearchRepository _remote;
  final ReplicaReader _reader;

  /// The local table behind each kind.
  static const Map<String, String> tables = <String, String>{
    'client': 'local_clients',
    'vendor': 'local_vendors',
    'department': 'local_departments',
    'employee': 'local_employees',
    'machine': 'local_machines',
    'die': 'local_dies',
    'item': 'local_items',
  };

  @override
  Future<List<SearchResult>> searchEverything(String query) async {
    if (query.trim().isEmpty) return const <SearchResult>[];
    final lists = <String, List<Map<String, dynamic>>>{};
    for (final entry in tables.entries) {
      try {
        final rows = await _reader.readAll<Map<String, dynamic>>(
          entry.value,
          orderBy: 'id',
          fromJson: (json) => json,
        );
        if (rows != null) lists[entry.key] = rows;
      } catch (_) {
        // This copy could not be read: the server is asked for its kind.
      }
    }
    final local = LocalLookupSearch.search(query, lists);
    final missing = {
      for (final kind in tables.keys)
        if (!lists.containsKey(kind)) kind,
    };
    if (missing.isEmpty) return local;
    try {
      final remote = await _remote.searchEverything(query);
      final merged = <SearchResult>[
        ...local,
        for (final hit in remote)
          if (missing.contains(hit.type)) hit,
      ];
      int place(SearchResult hit) {
        final at = LocalLookupSearch.kinds.indexOf(hit.type);
        return at < 0 ? LocalLookupSearch.kinds.length : at;
      }

      // Stable by kind: each kind keeps the order its source gave.
      final ordered = <SearchResult>[
        for (var kind = 0; kind <= LocalLookupSearch.kinds.length; kind += 1)
          for (final hit in merged)
            if (place(hit) == kind) hit,
      ];
      return ordered;
    } catch (_) {
      // No connection and nothing on this computer at all: say so, rather
      // than "nothing found" for a record that may well exist.
      if (lists.isEmpty) rethrow;
      return local;
    }
  }

  @override
  Future<List<SearchResult>> search(String query) => _remote.search(query);

  @override
  Future<Map<String, dynamic>?> lookupBarcode(String code) =>
      _remote.lookupBarcode(code);

  @override
  Future<UniversalBarcodeEntity> scanBarcode(String code) =>
      _remote.scanBarcode(code);

  @override
  Future<List<String>> getSearchHistory() => _remote.getSearchHistory();

  @override
  Future<void> logSearchQuery(String query) => _remote.logSearchQuery(query);

  @override
  Future<void> logSearchClick(String query, SearchResult result) =>
      _remote.logSearchClick(query, result);
}
