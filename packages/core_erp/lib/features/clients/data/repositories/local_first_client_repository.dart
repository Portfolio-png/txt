import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/domain/delete_all.dart';
import '../../../../core/sync/outbox.dart';
import '../../../../core/sync/outbox_session.dart';
import '../../../../core/sync/queued_save.dart';
import '../../../../core/sync/replica_reader.dart';
import '../../domain/party_contact.dart';
import '../../domain/client_definition.dart';
import '../../domain/client_inputs.dart';
import '../models/client_api_models.dart';
import 'api_client_repository.dart' show ClientApiException;
import 'client_repository.dart';

/// Serves the clients list from the local replica, everything else from the
/// network — the pattern of LocalFirstItemRepository.
///
/// The row is the server's own list payload, parsed by the same `fromJson` the
/// network path uses. The replica answers only once hydrated, only when it has
/// rows, and only when it is not known to be behind on this table (a live change
/// it has not applied, or a write this client just made) — see
/// ReplicaFreshness. Otherwise the network answers, as it always did.
class LocalFirstClientRepository implements ClientRepository, DeletesAll {
  LocalFirstClientRepository({
    required ClientRepository remote,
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

  final ClientRepository _remote;
  final ReplicaReader _reader;
  final OutboxSyncEngine? Function() _outbox;
  final DateTime Function() _clock;

  static const String _table = 'local_clients';

  @override
  Future<void> init() => _remote.init();

  // The server's order: `is_archived ASC, LOWER(name) ASC`. Archived clients
  // are listed, not filtered; the flag lives in the payload only.
  @override
  Future<List<ClientDefinition>> getClients() async {
    final local = await _reader.readAll<ClientDefinition>(
      'local_clients',
      orderBy:
          "json_extract(raw_payload_json, '\$.isArchived') ASC, LOWER(name) ASC",
      fromJson: (json) => ClientDto.fromJson(json).toDomain(),
    );
    return local ?? _remote.getClients();
  }

  @override
  Future<ClientDefinition?> getClient(int id) async {
    final local = await _reader.readOne<ClientDefinition>(
      'local_clients',
      keyColumn: 'id',
      key: id,
      fromJson: (json) => ClientDto.fromJson(json).toDomain(),
    );
    return local ?? _remote.getClient(id);
  }

  /// Saved on this computer, sent by the queue (doc 18) — a company typed on
  /// the item sheet is there at once, and the part's deal can name it before
  /// the server has it. The same-name refusal is made here and now, from the
  /// copy; the server still checks everything when the save arrives.
  @override
  Future<ClientDefinition> createClient(CreateClientInput input) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.createClient(input));
    final name = input.name.trim();
    final known = await _reader.readAll<ClientDefinition>(
      _table,
      orderBy: 'id',
      fromJson: (json) => ClientDto.fromJson(json).toDomain(),
    );
    if (known != null &&
        known.any((c) => _same(c.name, name))) {
      throw const ClientApiException(
        'A client with the same name already exists.',
      );
    }
    final body = CreateClientRequest.fromInput(input).toJson();
    final stamp = _clock().toUtc().toIso8601String();
    final saved = await QueuedSave(engine).save(
      table: _table,
      operationType: 'clients.create',
      method: 'POST',
      endpoint: '/api/clients',
      body: body,
      row: (_) => <String, dynamic>{
        ...body,
        'name': name,
        'isArchived': false,
        'usageCount': 0,
        'contacts': const <Object>[],
        'createdAt': stamp,
        'updatedAt': stamp,
      },
      label: 'Company $name',
    );
    return ClientDto.fromJson(saved.row).toDomain();
  }

  static bool _same(String a, String b) =>
      a.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ') ==
      b.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  @override
  Future<ClientDefinition> updateClient(UpdateClientInput input) =>
      _wrote(_remote.updateClient(input));

  @override
  Future<ClientDefinition> archiveClient(int id) =>
      _wrote(_remote.archiveClient(id));

  @override
  Future<ClientDefinition> restoreClient(int id) =>
      _wrote(_remote.restoreClient(id));

  @override
  Future<void> deleteClient(int id) => _wrote(_remote.deleteClient(id));

  @override
  Future<DeleteAllResult> deleteAll(String confirm) {
    final remote = _remote;
    if (remote is! DeletesAll) {
      throw UnsupportedError('This client store cannot delete all.');
    }
    return _wrote((remote as DeletesAll).deleteAll(confirm));
  }

  // A client's people ride inside its payload, so changing one changes the
  // row: saved on this computer as the company's row with the person in it
  // (doc 18), the person numbered by the queue until the server numbers them.
  @override
  Future<PartyContact> addContact(int clientId, PartyContact contact) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(clientId);
    if (engine == null || stored == null) {
      return _wrote(_remote.addContact(clientId, contact));
    }
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: _table,
      operationType: 'clients.contacts.add',
      method: 'POST',
      endpoint: '/api/clients/${await q.ref(clientId)}/contacts',
      body: contact.toJson(),
      id: clientId,
      row: (tempId) => _withPerson(stored, clientId, contact, tempId, true),
      label: 'Person ${contact.name.trim()}',
      // The server answers with the person, not the company.
      answerIsRecord: false,
    );
    return _personIn(saved.row, saved.tempId) ??
        contact.copyWith(id: saved.tempId, partyId: clientId);
  }

  @override
  Future<PartyContact> updateContact(int clientId, PartyContact contact) async {
    final id = contact.id;
    final engine = _outbox();
    final stored = engine == null || id == null
        ? null
        : await _stored(clientId);
    if (engine == null || id == null || stored == null) {
      return _wrote(_remote.updateContact(clientId, contact));
    }
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: _table,
      operationType: 'clients.contacts.update',
      method: 'PATCH',
      endpoint:
          '/api/clients/${await q.ref(clientId)}/contacts/${await q.ref(id)}',
      body: contact.toJson(),
      id: clientId,
      row: (_) => _withPerson(stored, clientId, contact, id, false),
      label: 'Person ${contact.name.trim()}',
      answerIsRecord: false,
    );
    return _personIn(saved.row, id) ?? contact;
  }

  /// The company's row as this computer holds it, queued saves included.
  Future<Map<String, dynamic>?> _stored(int clientId) => _reader.readOne(
    _table,
    keyColumn: 'id',
    key: clientId,
    fromJson: (json) => json,
  );

  /// [stored] with [contact] in it as [id] — added, or in place of the one
  /// with that id. The first active person is the company's main contact,
  /// mirrored onto its own fields, as the server does (migration 056).
  static Map<String, dynamic> _withPerson(
    Map<String, dynamic> stored,
    int clientId,
    PartyContact contact,
    int id,
    bool adding,
  ) {
    final people = <Map<String, dynamic>>[
      for (final row in (stored['contacts'] as List<dynamic>? ?? const []))
        if (row is Map) row.cast<String, dynamic>(),
    ];
    final at = people.indexWhere((p) => '${p['id']}' == '$id');
    final before = at >= 0 ? people[at] : null;
    final primary =
        before?['isPrimary'] == true ||
        (adding &&
            !people.any(
              (p) => p['isArchived'] != true && p['isPrimary'] == true,
            ));
    final person = <String, dynamic>{
      ...?before,
      ...contact.toJson(),
      'name': contact.name.trim(),
      'id': id,
      'partyType': 'client',
      'partyId': clientId,
      'isPrimary': primary,
      'isArchived': before?['isArchived'] == true,
    };
    if (at >= 0) {
      people[at] = person;
    } else {
      people.add(person);
    }
    return <String, dynamic>{
      ...stored,
      'contacts': people,
      if (primary) ...{
        'contactName': person['name'],
        'designation': person['designation'],
        'phone': person['phone'],
        'email': person['email'],
      },
    };
  }

  static PartyContact? _personIn(Map<String, dynamic> row, int id) {
    for (final p in (row['contacts'] as List<dynamic>? ?? const [])) {
      if (p is Map && '${p['id']}' == '$id') {
        return PartyContact.fromJson(p.cast<String, dynamic>());
      }
    }
    return null;
  }

  @override
  Future<PartyContact> archiveContact(
    int clientId,
    int contactId, {
    bool archived = true,
  }) => _wrote(_remote.archiveContact(clientId, contactId, archived: archived));

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network.
  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    for (final table in const <String>['local_clients']) {
      _reader.wrote(table);
    }
  });
}
