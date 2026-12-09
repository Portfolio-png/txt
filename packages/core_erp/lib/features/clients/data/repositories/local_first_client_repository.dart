import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../../../core/domain/address_parts.dart';
import '../../../../core/domain/delete_all.dart';
import '../../../../core/sync/generic_upload_step.dart';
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
    await _refuseDuplicate(
      name: name,
      gstNumber: input.gstNumber,
      address: input.addressParts?.oneLine ?? input.address,
    );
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

  static String _gst(String value) =>
      value.toUpperCase().replaceAll(RegExp(r'\s+'), '');

  /// The server's rule (clients/service findClientDuplicate), made here and
  /// now from the copy: the same name is refused; the same GST number only
  /// at the same address (one company, many addresses). The server still
  /// checks when the save arrives.
  Future<void> _refuseDuplicate({
    required String name,
    required String gstNumber,
    required String address,
    int? excludeId,
  }) async {
    final known = await _reader.readAll<ClientDefinition>(
      _table,
      orderBy: 'id',
      fromJson: (json) => ClientDto.fromJson(json).toDomain(),
    );
    if (known == null) return;
    final gst = _gst(gstNumber);
    final where = normalizeAddressForMatch(address);
    for (final c in known) {
      if (excludeId != null && c.id == excludeId) continue;
      if (_same(c.name, name)) {
        throw const ClientApiException(
          'A client with the same name already exists.',
        );
      }
      if (gst.isNotEmpty &&
          _gst(c.gstNumber) == gst &&
          normalizeAddressForMatch(c.address) == where) {
        throw const ClientApiException(
          'A client with the same GST number at the same address already exists.',
        );
      }
    }
  }

  /// Saved on this computer, sent by the queue (doc 18): the editor closes
  /// at once and the list shows the change; a refusal comes back red in the
  /// Action Center's Not saved tab.
  @override
  Future<ClientDefinition> updateClient(UpdateClientInput input) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(input.id);
    if (engine == null || stored == null) {
      GenericUploadStep.refuseWaitingFiles([input.logoUrl, input.photoUrl]);
      return _wrote(_remote.updateClient(input));
    }
    final name = input.name.trim();
    await _refuseDuplicate(
      name: name,
      gstNumber: input.gstNumber,
      address: input.addressParts?.oneLine ?? input.address,
      excludeId: input.id,
    );
    final body = UpdateClientRequest.fromInput(input).toJson();
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: _table,
      operationType: 'clients.update',
      method: 'PATCH',
      endpoint: '/api/clients/${await q.ref(input.id)}',
      body: body,
      id: input.id,
      row: (_) => <String, dynamic>{
        ...stored,
        ...body,
        'name': name,
        'updatedAt': _clock().toUtc().toIso8601String(),
      },
      label: 'Company $name',
    );
    return ClientDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<ClientDefinition> archiveClient(int id) => _setArchived(id, true);

  @override
  Future<ClientDefinition> restoreClient(int id) => _setArchived(id, false);

  /// The server may still refuse an archive (something names the company,
  /// `client_in_use`): that comes back red, the company shown as it was.
  Future<ClientDefinition> _setArchived(int id, bool archived) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(id);
    if (engine == null || stored == null) {
      return _wrote(
        archived ? _remote.archiveClient(id) : _remote.restoreClient(id),
      );
    }
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: _table,
      operationType: archived ? 'clients.archive' : 'clients.restore',
      method: 'PATCH',
      endpoint:
          '/api/clients/${await q.ref(id)}/${archived ? 'archive' : 'unarchive'}',
      body: const <String, dynamic>{},
      id: id,
      row: (_) => <String, dynamic>{
        ...stored,
        'isArchived': archived,
        'updatedAt': _clock().toUtc().toIso8601String(),
      },
      label: '${archived ? 'Archived' : 'Restored'} ${stored['name'] ?? 'company'}',
    );
    return ClientDto.fromJson(saved.row).toDomain();
  }

  @override
  Future<void> deleteClient(int id) async {
    final engine = _outbox();
    if (engine == null) return _wrote(_remote.deleteClient(id));
    final stored = await _stored(id);
    final key = await QueuedSave(engine).keyOf(id) ?? id;
    await engine.record(
      operationType: 'clients.delete',
      method: 'DELETE',
      endpoint: '/api/clients/${await engine.pathId(id)}',
      body: null,
      preview: (_) => OutboxPreview.delete(
        table: _table,
        key: key,
        label: 'Removed ${stored?['name'] ?? 'company'}',
      ),
    );
  }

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
    evenIfBehind: true,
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

  /// Archived (or back) on this computer, sent by the queue. The first
  /// active person stays the company's main contact, as the server keeps it.
  @override
  Future<PartyContact> archiveContact(
    int clientId,
    int contactId, {
    bool archived = true,
  }) async {
    final engine = _outbox();
    final stored = engine == null ? null : await _stored(clientId);
    if (engine == null ||
        stored == null ||
        _personIn(stored, contactId) == null) {
      return _wrote(
        _remote.archiveContact(clientId, contactId, archived: archived),
      );
    }
    final q = QueuedSave(engine);
    final saved = await q.save(
      table: _table,
      operationType: 'clients.contacts.archive',
      method: 'PATCH',
      endpoint:
          '/api/clients/${await q.ref(clientId)}/contacts/${await q.ref(contactId)}/archive',
      body: <String, dynamic>{'isArchived': archived},
      id: clientId,
      row: (_) => _withArchived(stored, contactId, archived),
      label:
          '${archived ? 'Archived' : 'Restored'} ${_personIn(stored, contactId)!.name}',
      answerIsRecord: false,
    );
    return _personIn(saved.row, contactId)!;
  }

  static Map<String, dynamic> _withArchived(
    Map<String, dynamic> stored,
    int contactId,
    bool archived,
  ) {
    final people = <Map<String, dynamic>>[
      for (final row in (stored['contacts'] as List<dynamic>? ?? const []))
        if (row is Map) row.cast<String, dynamic>().map(MapEntry.new),
    ];
    var wasPrimary = false;
    for (final p in people) {
      if ('${p['id']}' != '$contactId') continue;
      wasPrimary = p['isPrimary'] == true;
      p['isArchived'] = archived;
      if (archived) p['isPrimary'] = false;
    }
    // Archiving the first call hands it to the longest-standing person still
    // on file (lowest id), as the server does (parties/contacts update).
    if (archived && wasPrimary) {
      final next = people
          .where((p) => p['isArchived'] != true && p['id'] is int && (p['id'] as int) > 0)
          .toList()
        ..sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
      if (next.isNotEmpty) next.first['isPrimary'] = true;
    }
    Map<String, dynamic>? primary;
    for (final p in people) {
      if (p['isArchived'] != true && p['isPrimary'] == true) primary = p;
    }
    return <String, dynamic>{
      ...stored,
      'contacts': people,
      'contactName': primary?['name'] ?? '',
      'designation': primary?['designation'] ?? '',
      'phone': primary?['phone'] ?? '',
      'email': primary?['email'] ?? '',
    };
  }

  /// A write just went to the server: until the replica has applied it, reads
  /// of what it touched go to the network.
  Future<T> _wrote<T>(Future<T> write) => write.whenComplete(() {
    for (final table in const <String>['local_clients']) {
      _reader.wrote(table);
    }
  });
}
