import 'dart:async';

import '../../../../core/domain/delete_all.dart';
import '../../../../core/domain/address_parts.dart';
import '../../../../core/domain/party_search.dart';
import '../../../../core/sync/pending_overlay.dart';
import 'package:flutter/material.dart';

import '../../data/repositories/vendor_repository.dart';
import '../../domain/vendor_definition.dart';
import '../../domain/vendor_group.dart';
import '../../domain/vendor_inputs.dart';
import '../../../../core/services/socket_service.dart';

enum VendorDuplicateWarning { none, nameOnly, gstOnly, nameAndGst }

class VendorDuplicateCheck {
  const VendorDuplicateCheck({
    required this.blockingDuplicate,
    required this.warning,
  });

  final bool blockingDuplicate;
  final VendorDuplicateWarning warning;
}

class VendorsProvider extends ChangeNotifier {
  VendorsProvider({
    required VendorRepository repository,
    VendorGroupRepository? groupRepository,
  }) : _repository = repository,
       _groupRepository =
           groupRepository ??
           (repository is VendorGroupRepository
               ? repository as VendorGroupRepository
               : null) {
    _renumbered = PendingOverlay.instance.renumbered.listen((ids) {
      if (_vendors.any((v) => v.id == ids.$1)) unawaited(refresh());
      if (_groups.any((g) => g.id == ids.$1)) unawaited(refreshGroups());
    });
  }

  StreamSubscription<(int, int)>? _renumbered;
  final VendorRepository _repository;
  final VendorGroupRepository? _groupRepository;

  List<VendorGroup> _groups = const [];

  /// The vendor groups, by name. Empty for a host without them.
  List<VendorGroup> get groups => _groups;

  /// Whether vendor groups can be made here.
  bool get supportsGroups => _groupRepository != null;

  VendorGroup? groupById(int? id) {
    if (id == null) return null;
    for (final group in _groups) {
      if (group.id == id) return group;
    }
    return null;
  }

  Future<void> refreshGroups() async {
    final repo = _groupRepository;
    if (repo == null) return;
    try {
      final groups = await repo.getVendorGroups();
      groups.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      _groups = groups;
    } catch (error) {
      _errorMessage = error.toString();
    }
    notifyListeners();
  }

  /// Makes a group and returns it, or null with [errorMessage] set. A name
  /// already taken answers with the group that holds it.
  Future<VendorGroup?> createGroup(String name) async {
    final repo = _groupRepository;
    if (repo == null) return null;
    final existing = _groupNamed(name);
    if (existing != null) return existing;
    _errorMessage = null;
    try {
      final made = await repo.createVendorGroup(name.trim());
      await refreshGroups();
      return groupById(made.id) ?? made;
    } on VendorGroupException catch (error) {
      if (error.isDuplicate) {
        await refreshGroups();
        final holder = _groupNamed(name);
        if (holder != null) return holder;
      }
      _errorMessage = error.message;
      notifyListeners();
      return null;
    } catch (error) {
      _errorMessage = error.toString();
      notifyListeners();
      return null;
    }
  }

  /// Answers the error, or null when renamed.
  Future<String?> renameGroup(int id, String name) async {
    final repo = _groupRepository;
    if (repo == null) return 'Vendor groups are not available here.';
    try {
      await repo.renameVendorGroup(id, name.trim());
      await refreshGroups();
      return null;
    } catch (error) {
      return error.toString();
    }
  }

  /// Saves the group dialog: a new group (when [id] is null) or a rename, then
  /// exactly [vendorIds] in it. Answers the error, or null when saved.
  Future<String?> saveGroup({
    int? id,
    required String name,
    required List<int> vendorIds,
  }) async {
    final repo = _groupRepository;
    if (repo == null) return 'Vendor groups are not available here.';
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'A vendor group needs a name.';
    try {
      var groupId = id;
      if (groupId == null) {
        groupId = (await repo.createVendorGroup(trimmed)).id;
      } else if (groupById(groupId)?.name != trimmed) {
        await repo.renameVendorGroup(groupId, trimmed);
      }
      await repo.setVendorGroupMembers(groupId, vendorIds);
      await Future.wait([refreshGroups(), refresh()]);
      return null;
    } catch (error) {
      await refreshGroups();
      return error.toString();
    }
  }

  /// Answers the error, or null when deleted. Its vendors stay, in no group.
  Future<String?> deleteGroup(int id) async {
    final repo = _groupRepository;
    if (repo == null) return 'Vendor groups are not available here.';
    try {
      await repo.deleteVendorGroup(id);
      await refreshGroups();
      await refresh();
      return null;
    } catch (error) {
      return error.toString();
    }
  }

  VendorGroup? _groupNamed(String name) {
    final needle = _normalize(name);
    if (needle.isEmpty) return null;
    for (final group in _groups) {
      if (_normalize(group.name) == needle) return group;
    }
    return null;
  }

  List<VendorDefinition> _vendors = const [];
  bool _isLoading = false;
  bool _isSaving = false;
  String? _errorMessage;
  String _searchQuery = '';

  bool _initialized = false;

  List<VendorDefinition> get vendors => _vendors;
  bool get isLoading => _isLoading;
  bool get isSaving => _isSaving;
  String? get errorMessage => _errorMessage;
  String get searchQuery => _searchQuery;

  List<VendorDefinition> get filteredVendors {
    final query = _normalize(_searchQuery);
    return _vendors
        .where((vendor) {
          if (query.isEmpty) {
            return true;
          }
          return vendorMatchesSearch(vendor, query);
        })
        .toList(growable: false);
  }

  void _sortVendors() {
    _vendors.sort((a, b) {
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

    SocketService.instance.on('vendor_added', (_) => refresh());
    SocketService.instance.on('vendor_updated', (_) => refresh());
    SocketService.instance.on('vendor_deleted', (_) => refresh());

    await Future.wait([refresh(), refreshGroups()]);
  }

  @override
  void dispose() {
    _renumbered?.cancel();
    SocketService.instance.off('vendor_added');
    SocketService.instance.off('vendor_updated');
    SocketService.instance.off('vendor_deleted');
    super.dispose();
  }

  Future<void> refresh() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repository.init();
      final vendors = await _repository.getVendors();
      vendors.sort((a, b) {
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
      _vendors = vendors;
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

  VendorDefinition? findById(int? id) {
    if (id == null) {
      return null;
    }
    for (final vendor in _vendors) {
      if (vendor.id == id) {
        return vendor;
      }
    }
    return null;
  }

  VendorDuplicateCheck checkDuplicate({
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
    for (final vendor in _vendors) {
      if (excludeId != null && vendor.id == excludeId) {
        continue;
      }
      if (_normalize(vendor.name) == normalizedName) {
        nameMatch = true;
      }
      // Same GST at a different address is another branch, not a duplicate.
      if (normalizedGst.isNotEmpty &&
          _normalizeGstNumber(vendor.gstNumber) == normalizedGst &&
          normalizeAddressForMatch(vendor.address) == normalizedAddress) {
        gstMatch = true;
      }
    }
    if (nameMatch && gstMatch) {
      return const VendorDuplicateCheck(
        blockingDuplicate: true,
        warning: VendorDuplicateWarning.nameAndGst,
      );
    }
    if (nameMatch) {
      return const VendorDuplicateCheck(
        blockingDuplicate: true,
        warning: VendorDuplicateWarning.nameOnly,
      );
    }
    if (gstMatch) {
      return const VendorDuplicateCheck(
        blockingDuplicate: true,
        warning: VendorDuplicateWarning.gstOnly,
      );
    }
    return const VendorDuplicateCheck(
      blockingDuplicate: false,
      warning: VendorDuplicateWarning.none,
    );
  }

  Future<VendorDefinition?> createVendor(CreateVendorInput input) =>
      _saveVendor(() => _repository.createVendor(input));

  Future<VendorDefinition?> updateVendor(UpdateVendorInput input) =>
      _saveVendor(() => _repository.updateVendor(input));

  /// Every vendor to the trash, but those still named somewhere (owner,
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

  Future<void> deleteVendor(int id) async {
    if (_isSaving) return;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repository.deleteVendor(id);
      await refresh();
    } catch (error) {
      _errorMessage = error.toString();
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<VendorDefinition?> _saveVendor(
    Future<VendorDefinition> Function() action,
  ) async {
    if (_isSaving) return null;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final saved = await action();
      await refresh();
      return findById(saved.id) ?? saved;
    } catch (error) {
      _errorMessage = error.toString();
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  static String normalizeGstNumber(String value) => _normalizeGstNumber(value);

  /// Whether [vendor] answers the search [query]: name, alias, GST, the
  /// contact person, phone, email and the address, typed parts included.
  @visibleForTesting
  static bool vendorMatchesSearch(VendorDefinition vendor, String query) =>
      partySearchMatches([
        vendor.name,
        vendor.alias,
        vendor.gstNumber,
        vendor.contactName,
        vendor.phone,
        vendor.email,
        vendor.address,
        vendor.addressParts.oneLine,
      ], query);

  static String _normalize(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  static String _normalizeGstNumber(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), '').toUpperCase();
}
