import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/services/socket_service.dart';
import '../../../../core/sync/pending_overlay.dart';
import '../../data/delivery_challan_repository.dart';
import 'package:core_erp/app/reports/domain/reconciliation_report.dart';
import '../../domain/challan_template.dart';
import '../../domain/delivery_challan.dart';
import '../../domain/models/cancel_challan_options.dart';

class ChallanProvider extends ChangeNotifier {
  ChallanProvider({required ChallanRepository repository})
    : _repository = repository;

  final ChallanRepository _repository;

  List<DeliveryChallan> _challans = const <DeliveryChallan>[];
  CompanyProfile? _companyProfile;
  String _searchQuery = '';
  ChallanType? _typeFilter;
  DeliveryChallanStatus? _statusFilter;
  int? _orderFilterId;
  int? _itemFilterId;
  String _itemFilterLabel = '';
  bool _isLoading = false;
  bool _isSaving = false;
  String? _errorMessage;
  bool _initialized = false;
  bool _disposed = false;
  StreamSubscription<(int, int)>? _renumbered;

  List<DeliveryChallan> get challans =>
      List<DeliveryChallan>.unmodifiable(_challans);
  CompanyProfile? get companyProfile => _companyProfile;
  String get searchQuery => _searchQuery;
  ChallanType? get typeFilter => _typeFilter;
  DeliveryChallanStatus? get statusFilter => _statusFilter;
  int? get orderFilterId => _orderFilterId;

  /// Active item filter (e.g. set when navigating from the inventory screen).
  int? get itemFilterId => _itemFilterId;

  /// Human-readable label for the item filter chip ("ABC-123"); falls back to
  /// the raw id (prefixed with #) when no label was provided.
  String get itemFilterLabel => _itemFilterLabel.trim().isNotEmpty
      ? _itemFilterLabel.trim()
      : (_itemFilterId == null ? '' : '#$_itemFilterId');
  bool get isLoading => _isLoading;
  bool get isSaving => _isSaving;
  String? get errorMessage => _errorMessage;
  String? get warningMessage => _repository.lastWarningMessage;
  ChallanRepository get repository => _repository;

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    SocketService.instance.on('challan_updated', _handleChallanEvent);
    SocketService.instance.on('challan_generated_ok', _handleChallanEvent);
    SocketService.instance.on('realtime:reconnected', _handleReconnect);
    _renumbered = PendingOverlay.instance.renumbered.listen((ids) {
      if (_disposed) return;
      final index = _challans.indexWhere((c) => c.id == ids.$1);
      if (index != -1) {
        refresh(silent: true);
      }
    });
    await refresh();
  }

  void _handleChallanEvent(dynamic data) async {
    if (data == null) return;
    // The id can arrive as an int (INSERT → result.lastID), a String (UPDATE →
    // req.params.id), or nested in a custom-event payload. Coerce defensively so
    // a stray String doesn't throw and silently swallow the refresh.
    final dynamic rawId = data is Map ? data['id'] : data;
    int? id;
    if (rawId is int) {
      id = rawId;
    } else if (rawId is num) {
      id = rawId.toInt();
    } else if (rawId is String) {
      id = int.tryParse(rawId.trim());
    }

    if (id != null) {
      try {
        final updatedChallan = await _repository.getChallan(id);
        final index = _challans.indexWhere((c) => c.id == id);
        if (index >= 0) {
          _challans[index] = updatedChallan;
        } else {
          _challans.insert(0, updatedChallan);
        }
        notifyListeners();
      } catch (e) {
        _logError(e);
      }
    } else {
      refresh();
    }
  }

  void _handleReconnect(dynamic _) {
    // The SSE dropped and came back (commonly the desktop app backgrounding);
    // events during the gap may have been missed, so resync the whole list.
    // Silent so the list updates in place instead of flashing a spinner on
    // every foreground.
    refresh(silent: true);
  }

  @override
  void dispose() {
    _disposed = true;
    _renumbered?.cancel();
    SocketService.instance.off('challan_updated');
    SocketService.instance.off('challan_generated_ok');
    SocketService.instance.off('realtime:reconnected', _handleReconnect);
    super.dispose();
  }

  /// Reloads the company profile and challan list. When [silent] is true the
  /// loading spinner is not shown and transient errors are swallowed — used for
  /// background resyncs (e.g. on SSE reconnect) so the list updates in place
  /// instead of blanking to a spinner every time the app returns to foreground.
  Future<void> refresh({bool silent = false}) async {
    if (!silent) {
      _isLoading = true;
      _errorMessage = null;
      notifyListeners();
    }
    try {
      await _repository.init();
      final results = await Future.wait([
        _repository.getCompanyProfile(),
        _repository.getChallans(
          type: _typeFilter,
          status: _statusFilter,
          search: _searchQuery,
          orderId: _orderFilterId,
          itemId: _itemFilterId,
        ),
      ]);
      _companyProfile = results[0] as CompanyProfile;
      _challans = results[1] as List<DeliveryChallan>;
    } catch (error) {
      _logError(error);
      if (!silent) _errorMessage = error.toString();
    } finally {
      if (!silent) _isLoading = false;
      notifyListeners();
    }
  }

  Future<DeliveryChallan?> loadChallan(int id) async {
    try {
      return _repository.getChallan(id);
    } catch (error) {
      _logError(error);
      _errorMessage = error.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> setSearchQuery(String value) async {
    _searchQuery = value;
    await refresh();
  }

  Future<void> setTypeFilter(ChallanType? value) async {
    _typeFilter = value;
    await refresh();
  }

  Future<void> setStatusFilter(DeliveryChallanStatus? value) async {
    _statusFilter = value;
    await refresh();
  }

  Future<void> setOrderFilter(int? value) async {
    _orderFilterId = value;
    await refresh();
  }

  /// Sets (or clears) the item filter. [label] is shown on the filter chip.
  Future<void> setItemFilter(int? itemId, {String label = ''}) async {
    _itemFilterId = itemId;
    _itemFilterLabel = itemId == null ? '' : label;
    await refresh();
  }

  /// Applies the filters carried over when navigating from the inventory
  /// screen: an item filter (with display label) and an optional type. Updates
  /// state without firing a refresh per setter, then loads once.
  Future<void> applyInventoryFilter({
    required int itemId,
    String label = '',
    ChallanType? type,
  }) async {
    _itemFilterId = itemId;
    _itemFilterLabel = label;
    _typeFilter = type;
    await refresh();
  }

  Future<List<DeliveryChallan>> getOrderChallans(int orderId) {
    return _repository.getOrderChallans(orderId);
  }

  Future<CompanyProfile?> saveCompanyProfile(CompanyProfile profile) async {
    return _save(() async {
      final saved = await _repository.updateCompanyProfile(profile);
      _companyProfile = saved;
      return saved;
    });
  }

  Future<DeliveryChallan?> createChallan(
    DeliveryChallanDraftInput input,
  ) async {
    return _saveChallan(() => _repository.createChallan(input));
  }

  Future<DeliveryChallan?> updateChallan(
    int id,
    DeliveryChallanDraftInput input,
  ) async {
    return _saveChallan(() => _repository.updateChallan(id, input));
  }

  Future<DeliveryChallan?> issueChallan(int id) async {
    return _saveChallan(() => _repository.issueChallan(id));
  }

  /// Settles an internal-use challan across the five reconciliation buckets and
  /// reverts the quantities into inventory. On success the challan list is
  /// refreshed; on failure [errorMessage] is set and null is returned.
  Future<DeliveryChallan?> reconcileChallan(
    int id,
    ChallanReconcileInput input,
  ) async {
    return _saveChallan(() => _repository.reconcileChallan(id, input));
  }

  Future<DeliveryChallan?> cancelChallan(int id, {String? actionType}) async {
    return _saveChallan(
      () => _repository.cancelChallan(id, actionType: actionType),
    );
  }

  Future<CancelChallanOptions?> getCancelOptions(int id) async {
    try {
      _isLoading = true;
      _errorMessage = null;
      notifyListeners();
      final options = await _repository.getCancelOptions(id);
      _isLoading = false;
      notifyListeners();
      return options;
    } catch (e) {
      _isLoading = false;
      _errorMessage = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> deleteChallan(int id) async {
    await _save(() async {
      await _repository.deleteChallan(id);
      await refresh();
    });
  }

  Future<void> recordPrint(int id) => _repository.recordPrint(id);

  /// Persists the piece/sheet barcodes generated on the wizard's Done step.
  /// Returns the refreshed challan, or null on failure (message in [errorMessage]).
  Future<DeliveryChallan?> savePieceBarcodes(
    int challanId,
    List<Map<String, dynamic>> barcodes,
  ) async {
    return _saveChallan(
      () => _repository.savePieceBarcodes(challanId, barcodes),
    );
  }

  Future<DeliveryChallan?> updateChallanReportGroups(
    int id,
    List<String> reportGroupCodes,
  ) async {
    final saved = await _save(
      () => _repository.updateChallanReportGroups(id, reportGroupCodes),
    );
    if (saved != null) {
      await refresh();
    }
    return saved;
  }

  Future<InvoiceHeader?> updateInvoiceStatus(int id, String status) async {
    return _save(() => _repository.updateInvoiceStatus(id, status));
  }

  Future<InvoiceHeader?> updateInvoice(int id, InvoiceDraftInput input) async {
    return _save(() => _repository.updateInvoice(id, input));
  }

  Future<void> deleteInvoice(int id) async {
    await _save(() async {
      await _repository.deleteInvoice(id);
    });
  }

  Future<List<CompletedProductionRun>> loadCompletedProductionRuns({
    String search = '',
    int limit = 25,
  }) async {
    try {
      return await _repository.getCompletedProductionRuns(
        search: search,
        limit: limit,
      );
    } catch (error) {
      _logError(error);
      _errorMessage = error.toString();
      notifyListeners();
      return const <CompletedProductionRun>[];
    }
  }

  Future<List<ChallanTemplate>> loadTemplates({
    ChallanTemplatePartyType? partyType,
    int? partyId,
    ChallanType? challanType,
    bool activeOnly = false,
  }) async {
    try {
      return await _repository.getTemplates(
        partyType: partyType,
        partyId: partyId,
        challanType: challanType,
        activeOnly: activeOnly,
      );
    } catch (error) {
      _logError(error);
      _errorMessage = error.toString();
      notifyListeners();
      return const <ChallanTemplate>[];
    }
  }

  Future<List<ChallanTemplateScan>> loadTemplateScans({int limit = 24}) async {
    try {
      return await _repository.getTemplateScans(limit: limit);
    } catch (error) {
      _logError(error);
      _errorMessage = error.toString();
      notifyListeners();
      return const <ChallanTemplateScan>[];
    }
  }

  Future<ChallanTemplate?> saveTemplate({
    int? id,
    required ChallanTemplateInput input,
  }) async {
    return _save(() async {
      if (id == null || id <= 0) {
        return _repository.createTemplate(input);
      }
      return _repository.updateTemplate(id, input);
    });
  }

  Future<void> deleteTemplate(int id) async {
    await _save(() async {
      await _repository.deleteTemplate(id);
      return null;
    });
  }

  Future<ChallanTemplateUploadTarget?> createTemplateUploadIntent(
    ChallanTemplateUploadIntentInput input,
  ) async {
    return _save(() => _repository.createTemplateUploadIntent(input));
  }

  Future<ChallanTemplateBackground?> completeTemplateUpload({
    required String uploadSessionId,
    required String objectKey,
  }) async {
    return _save(
      () => _repository.completeTemplateUpload(
        uploadSessionId: uploadSessionId,
        objectKey: objectKey,
      ),
    );
  }

  Future<ChallanTemplateUploadTarget?> createTemplateStampUploadIntent(
    ChallanTemplateUploadIntentInput input,
  ) async {
    return _save(() => _repository.createTemplateStampUploadIntent(input));
  }

  Future<ChallanTemplateBackground?> completeTemplateStampUpload({
    required String uploadSessionId,
    required String objectKey,
  }) async {
    return _save(
      () => _repository.completeTemplateStampUpload(
        uploadSessionId: uploadSessionId,
        objectKey: objectKey,
      ),
    );
  }

  Future<DeliveryChallan?> _saveChallan(
    Future<DeliveryChallan> Function() action,
  ) async {
    final saved = await _save(action);
    if (saved != null) {
      await refresh();
    }
    return saved;
  }

  Future<T?> _save<T>(Future<T> Function() action) async {
    if (_isSaving) return null;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      return await action();
    } catch (error) {
      _logError(error);
      _errorMessage = error.toString();
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  void clearError() {
    if (_errorMessage != null) {
      _errorMessage = null;
      notifyListeners();
    }
  }

  void _logError(Object error) {
    if (error is ChallanApiException &&
        error.debugMessage != null &&
        error.debugMessage!.isNotEmpty) {
      debugPrint(
        '[DeliveryChallan API] ${error.debugMessage}',
        wrapWidth: 2048,
      );
    }
  }
}

typedef DeliveryChallanProvider = ChallanProvider;
