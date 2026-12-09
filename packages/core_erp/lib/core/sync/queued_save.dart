import 'outbox.dart';

/// One save of one record, finished on this computer and sent by the queue
/// (Docs/architecture/18-local-first-writes.md) — what each repository's
/// create or upsert does instead of waiting for the server.
///
/// The record shows at once as [row] (the replica's own payload shape) under
/// its id — a temporary negative one while new — and later writes that name
/// it carry `{ref:}` through [ref], so a chain made offline (a group, then a
/// part in it, then a die on the part) goes out in order and lands joined.
class QueuedSave {
  QueuedSave(this.engine);

  final OutboxSyncEngine engine;

  /// [id] as a request carries it: a server id as it is; a record still
  /// waiting for its number as `{ref:}`, filled in when sent; the server's
  /// id once it has one. Text ids (`'-7'`) are read as numbers. Null stays
  /// null.
  Future<Object?> ref(Object? id) async {
    if (id == null) return null;
    final n = id is int ? id : int.tryParse('$id'.trim());
    if (n == null || n >= 0) return id;
    return engine.bodyId(n);
  }

  /// [ids] through [ref].
  Future<List<Object?>> refs(Iterable<Object?> ids) async => [
    for (final id in ids) await ref(id),
  ];

  /// The key the queue and the replica know [id] by: the server's id once it
  /// has numbered a record made here, else [id] itself.
  Future<int?> keyOf(Object? id) async {
    if (id == null) return null;
    final n = id is int ? id : int.tryParse('$id'.trim());
    if (n == null) return null;
    final known = await ref(n);
    return known is int ? known : n;
  }

  /// Records [method] [endpoint] with [body] and shows [row] for the record
  /// of [table] keyed [id] — or, with [id] null, a new record numbered by the
  /// queue. Returns the row shown, its id set (in [idAsText] form when the
  /// record's payload carries its id as text), and the write's temporary id
  /// — the id a record this write CREATES goes by until the server numbers
  /// it, also when that record lives inside [row] (a person in a company).
  ///
  /// [answerIsRecord]: whether the server answers with this record (an item
  /// save answers with the item; a person added to a company answers with
  /// the person, not the company).
  Future<({Map<String, dynamic> row, int tempId})> save({
    required String table,
    required String operationType,
    required String method,
    required String endpoint,
    required Map<String, dynamic> body,
    required Map<String, dynamic> Function(int tempId) row,
    required String label,
    Object? id,
    bool idAsText = false,
    bool answerIsRecord = true,
  }) async {
    final known = await keyOf(id);
    late Map<String, dynamic> shown;
    if (known != null &&
        known < 0 &&
        OutboxSyncEngine.isFullReplaceOperation(operationType)) {
      final amended = await engine.amendUnsentCreate(
        tempId: known,
        body: body,
        preview: (tempId) {
          shown = <String, dynamic>{
            ...row(tempId),
            'id': idAsText ? '$known' : known,
          };
          return OutboxPreview.upsert(
            table: table,
            key: known,
            row: shown,
            label: label,
            answerIsRecord: answerIsRecord,
          );
        },
      );
      if (amended != null) {
        return (row: shown, tempId: amended.tempId);
      }
    }
    final entry = await engine.record(
      operationType: operationType,
      method: method,
      endpoint: endpoint,
      body: body,
      preview: (tempId) {
        final key = known ?? tempId;
        shown = <String, dynamic>{
          ...row(tempId),
          'id': idAsText ? '$key' : key,
        };
        return OutboxPreview.upsert(
          table: table,
          key: key,
          row: shown,
          label: label,
          answerIsRecord: answerIsRecord,
        );
      },
    );
    return (row: shown, tempId: entry.tempId);
  }
}
