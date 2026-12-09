import '../../../../core/domain/delete_all.dart';
import '../../../../core/domain/address_parts.dart';
import '../../../../core/domain/party_search.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:flutter/material.dart';

import '../../data/repositories/client_repository.dart';
import '../../domain/client_definition.dart';
import '../../domain/party_contact.dart';
import '../../data/models/client_api_models.dart';
import '../../domain/client_inputs.dart';
import '../../../../core/services/socket_service.dart';

enum ClientStatusFilter { active, archived, all }

enum ClientMasterView { clients, subContractors }

enum ClientDuplicateWarning { none, nameOnly, gstOnly, nameAndGst }

class ClientDuplicateCheck {
  const ClientDuplicateCheck({
    required this.blockingDuplicate,
    required this.warning,
  });

  final bool blockingDuplicate;
  final ClientDuplicateWarning warning;
}

class ClientsProvider extends ChangeNotifier {
  ClientsProvider({required ClientRepository repository})
    : _repository = repository;

  final ClientRepository _repository;

  List<ClientDefinition> _clients = const [];
  bool _isLoading = false;
  bool _isSaving = false;
  String? _errorMessage;
  String _searchQuery = '';
  ClientStatusFilter _statusFilter = ClientStatusFilter.active;
  ClientMasterView _viewType = ClientMasterView.clients;
  bool _initialized = false;

  List<ClientDefinition> get clients => _clients;
  bool get isLoading => _isLoading;
  bool get isSaving => _isSaving;
  String? get errorMessage => _errorMessage;
  String get searchQuery => _searchQuery;
  ClientStatusFilter get statusFilter => _statusFilter;
  ClientMasterView get viewType => _viewType;

  List<ClientDefinition> get filteredClients {
    final query = _normalize(_searchQuery);
    return _clients
        .where((client) {
          final matchesStatus = switch (_statusFilter) {
            ClientStatusFilter.active => !client.isArchived,
            ClientStatusFilter.archived => client.isArchived,
            ClientStatusFilter.all => true,
          };
          if (!matchesStatus) {
            return false;
          }
          if (query.isEmpty) {
            return true;
          }
          return clientMatchesSearch(client, query);
        })
        .toList(growable: false);
  }

  void _sortClients() {
    _clients.sort((a, b) {
      if (a.isArchived != b.isArchived) {
        return a.isArchived ? 1 : -1;
      }
      final nameCompare = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      if (nameCompare != 0) {
        return nameCompare;
      }
      return a.alias.toLowerCase().compareTo(b.alias.toLowerCase());
    });
  }

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;

    SocketService.instance.on('client_added', (data) async {
      if (data != null && data is Map<String, dynamic> && data['id'] != null) {
        try {
          final id = data['id'] as int;
          final newClient = await _repository.getClient(id);
          if (newClient != null) {
            // Dedupe: the creator already refreshed the list, so this rail echo
            // must replace-if-present (not blindly append) to avoid a duplicate.
            final exists = _clients.any((c) => c.id == newClient.id);
            _clients = exists
                ? _clients
                      .map((c) => c.id == newClient.id ? newClient : c)
                      .toList(growable: false)
                : [..._clients, newClient];
            _sortClients();
            notifyListeners();
          } else {
            refresh();
          }
        } catch (_) {
          refresh();
        }
      } else {
        refresh();
      }
    });

    SocketService.instance.on('client_updated', (data) async {
      if (data != null && data is Map<String, dynamic> && data['id'] != null) {
        try {
          final id = data['id'] as int;
          final updatedClient = await _repository.getClient(id);
          if (updatedClient != null) {
            _clients = _clients
                .map((c) => c.id == updatedClient.id ? updatedClient : c)
                .toList(growable: false);
            _sortClients();
            notifyListeners();
          } else {
            refresh();
          }
        } catch (_) {
          refresh();
        }
      } else {
        refresh();
      }
    });

    SocketService.instance.on('client_deleted', (data) {
      if (data != null && data is Map<String, dynamic> && data['id'] != null) {
        final id = data['id'] as int;
        _clients = _clients.where((c) => c.id != id).toList();
        notifyListeners();
      } else {
        refresh();
      }
    });

    await refresh();
  }

  @override
  void dispose() {
    SocketService.instance.off('client_added');
    SocketService.instance.off('client_updated');
    SocketService.instance.off('client_deleted');
    super.dispose();
  }

  Future<void> refresh() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repository.init();
      final clients = await _repository.getClients();
      clients.sort((a, b) {
        if (a.isArchived != b.isArchived) {
          return a.isArchived ? 1 : -1;
        }
        final nameCompare = a.name.toLowerCase().compareTo(
          b.name.toLowerCase(),
        );
        if (nameCompare != 0) {
          return nameCompare;
        }
        return a.alias.toLowerCase().compareTo(b.alias.toLowerCase());
      });
      _clients = clients;
    } catch (error) {
      _errorMessage = error.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void setSearchQuery(String value) {
    _searchQuery = value;
    notifyListeners();
  }

  void setStatusFilter(ClientStatusFilter filter) {
    if (_statusFilter == filter) return;
    _statusFilter = filter;
    notifyListeners();
  }

  void setViewType(ClientMasterView type) {
    if (_viewType == type) return;
    _viewType = type;
    notifyListeners();
  }

  ClientDuplicateCheck checkDuplicate({
    required String name,
    required String gstNumber,
    String address = '',
    int? excludeId,
  }) {
    final normalizedName = _normalize(name);
    final normalizedGst = _normalizeGstNumber(gstNumber);
    final normalizedAddress = normalizeAddressForMatch(address);
    var nameMatch = false;
    var gstMatch = false;

    for (final client in _clients) {
      if (excludeId != null && client.id == excludeId) {
        continue;
      }
      if (_normalize(client.name) == normalizedName) {
        nameMatch = true;
      }
      // One GST, many addresses: a company's branches share its GST number.
      // Only the same GST at the same address is the same party.
      if (normalizedGst.isNotEmpty &&
          _normalizeGstNumber(client.gstNumber) == normalizedGst &&
          normalizeAddressForMatch(client.address) == normalizedAddress) {
        gstMatch = true;
      }
    }

    if (nameMatch && gstMatch) {
      return const ClientDuplicateCheck(
        blockingDuplicate: true,
        warning: ClientDuplicateWarning.nameAndGst,
      );
    }
    if (nameMatch) {
      return const ClientDuplicateCheck(
        blockingDuplicate: true,
        warning: ClientDuplicateWarning.nameOnly,
      );
    }
    if (gstMatch) {
      return const ClientDuplicateCheck(
        blockingDuplicate: true,
        warning: ClientDuplicateWarning.gstOnly,
      );
    }
    return const ClientDuplicateCheck(
      blockingDuplicate: false,
      warning: ClientDuplicateWarning.none,
    );
  }

  Future<ClientDefinition?> createClient(CreateClientInput input) async {
    if (_isSaving) return null;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final created = await _repository.createClient(input);
      await refresh();
      return _clients.where((client) => client.id == created.id).firstOrNull ??
          created;
    } catch (error) {
      _errorMessage = error.toString();
      notifyListeners();
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Adds a person at [clientId], or null with [errorMessage] set.
  ///
  /// Refreshes afterwards so every picker reading this provider sees the new
  /// person without being told. A caller writing several people at once
  /// passes `refreshAfter: false` and calls [refresh] once at the end.
  Future<PartyContact?> addContact(
    int clientId,
    PartyContact contact, {
    bool refreshAfter = true,
  }) => _contactWrite(
    () => _repository.addContact(clientId, contact),
    refreshAfter,
  );

  /// Saves a change to a person already on file, or null with [errorMessage].
  Future<PartyContact?> updateContact(
    int clientId,
    PartyContact contact, {
    bool refreshAfter = true,
  }) => _contactWrite(
    () => _repository.updateContact(clientId, contact),
    refreshAfter,
  );

  /// Archives a person (never deletes), or null with [errorMessage].
  Future<PartyContact?> archiveContact(
    int clientId,
    int contactId, {
    bool archived = true,
    bool refreshAfter = true,
  }) => _contactWrite(
    () => _repository.archiveContact(clientId, contactId, archived: archived),
    refreshAfter,
  );

  Future<PartyContact?> _contactWrite(
    Future<PartyContact> Function() write,
    bool refreshAfter,
  ) async {
    _errorMessage = null;
    try {
      final saved = await write();
      if (refreshAfter) await refresh();
      return saved;
    } catch (error) {
      _errorMessage = error.toString();
      notifyListeners();
      return null;
    }
  }

  Future<ClientDefinition?> updateClient(UpdateClientInput input) async {
    if (_isSaving) return null;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final updated = await _repository.updateClient(input);
      await refresh();
      return _clients.where((client) => client.id == updated.id).firstOrNull ??
          updated;
    } catch (error) {
      _errorMessage = error.toString();
      notifyListeners();
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Takes a client out of use, or puts it back. Returns whether it worked, so
  /// the caller can leave the error on screen rather than guessing.
  ///
  /// The list is refreshed rather than patched in place because the default
  /// status filter is `active`: an archived client has to leave the view it was
  /// archived from, and a restored one has to reappear.
  Future<bool> archiveClient(int id) => _setArchived(id, true);

  Future<bool> restoreClient(int id) => _setArchived(id, false);

  Future<bool> _setArchived(int id, bool archived) async {
    if (_isSaving) return false;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      if (archived) {
        await _repository.archiveClient(id);
      } else {
        await _repository.restoreClient(id);
      }
      await refresh();
      return true;
    } catch (error) {
      _errorMessage = error.toString();
      notifyListeners();
      return false;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Every client to the trash, but those still named somewhere (owner,
  /// 2026-12-08). [confirm] is the typed phrase; the server checks it.
  /// Null when the server refused ([errorMessage] says why).
  Future<DeleteAllResult?> deleteAll(String confirm) async {
    final repo = _repository;
    if (repo is! DeletesAll) {
      _errorMessage = 'Delete all is not available here.';
      notifyListeners();
      return null;
    }
    if (_isSaving) return null;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final result = await (repo as DeletesAll).deleteAll(confirm);
      await refresh();
      return result;
    } catch (error) {
      _errorMessage = error.toString();
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<void> deleteClient(int id) async {
    if (_isSaving) return;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repository.deleteClient(id);
      await refresh();
    } catch (error) {
      _errorMessage = error.toString();
      notifyListeners();
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  static String normalizeGstNumber(String value) => _normalizeGstNumber(value);

  static String _normalize(String value) {
    return value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  }

  /// Whether [client] answers the search [query] (already normalised).
  ///
  /// People look a company up by whatever they remember: its name, a person
  /// there, a phone number, the town. So every person on the company is
  /// searched, not just the one mirrored onto the client row, and the typed
  /// address parts too. Phone numbers and GST match with their spaces and
  /// dashes ignored, so "98200 12345" finds "9820012345".
  @visibleForTesting
  static bool clientMatchesSearch(ClientDefinition client, String query) {
    if (query.isEmpty) return true;
    final texts = <String>[
      client.name,
      client.alias,
      client.gstNumber,
      client.address,
      client.addressParts.oneLine,
      client.contactName,
      client.designation,
      client.phone,
      client.email,
      for (final contact in client.contacts)
        if (!contact.isArchived) ...[
          contact.name,
          contact.designation,
          contact.phone,
          contact.email,
        ],
    ];
    return partySearchMatches(texts, query);
  }

  static String _normalizeGstNumber(String value) {
    return value.trim().replaceAll(RegExp(r'\s+'), '').toUpperCase();
  }

  Future<void> updatePortalCredentials(
    int clientId,
    String email,
    String password,
  ) async {
    try {
      final res = await http.post(
        Uri.parse(
          'http://localhost:3000/api/clients/${clientId}/portal-credentials',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email, 'password': password}),
      );
      if (res.statusCode != 200) {
        throw Exception('Failed to update credentials');
      }
    } catch (e) {
      rethrow;
    }
  }

  Future<List<int>> getPortalCatalog(int clientId) async {
    try {
      final res = await http.get(
        Uri.parse(
          'http://localhost:3000/api/clients/${clientId}/portal-catalog',
        ),
      );
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        return List<int>.from(data['itemIds'] ?? []);
      }
      return [];
    } catch (e) {
      return [];
    }
  }

  Future<void> updatePortalCatalog(int clientId, List<int> itemIds) async {
    try {
      final res = await http.post(
        Uri.parse(
          'http://localhost:3000/api/clients/${clientId}/portal-catalog',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'itemIds': itemIds}),
      );
      if (res.statusCode != 200) {
        throw Exception('Failed to update catalog');
      }
    } catch (e) {
      rethrow;
    }
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
