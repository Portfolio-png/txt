import 'dart:async';

import '../../domain/order_fulfilment.dart';
import 'package:flutter/material.dart';

import '../../domain/order_entry.dart';
import '../../domain/order_history.dart';
import '../../domain/order_inputs.dart';
import '../../domain/order_production_report.dart';
import '../../domain/order_trace.dart';
import '../../domain/po_document.dart';
import '../../data/repositories/order_repository.dart';

import '../../data/models/order_api_models.dart';

import '../../../../core/services/socket_service.dart';
import '../../../../core/sync/pending_overlay.dart';

class OrdersProvider extends ChangeNotifier {
  OrdersProvider({required OrderRepository repository})
    : _repository = repository;

  final OrderRepository _repository;

  List<OrderEntry> _orders = const <OrderEntry>[];
  String _searchQuery = '';
  bool _isLoading = false;
  bool _isSaving = false;
  String? _errorMessage;
  String? _lastCreateOutcomeMessage;
  bool _lastCreateWasMerged = false;
  bool _initialized = false;

  Future<OrderProductionReport> loadProductionReport(String orderNo) =>
      _repository.getProductionReport(orderNo);

  Future<List<OrderReturn>> loadOrderReturns(String orderNo) =>
      _repository.getOrderReturns(orderNo);

  Future<OrderReturn> logOrderReturn(CreateOrderReturnInput input) =>
      _repository.createOrderReturn(input);

  Future<OrderTrace> loadOrderTrace(String orderNo) =>
      _repository.getOrderTrace(orderNo);

  List<OrderEntry> get orders => List<OrderEntry>.unmodifiable(_orders);

  /// Just this client's orders, fetched rather than filtered.
  ///
  /// The client screen and challan order-selection used to scan a resident copy
  /// of every order in the workspace to find the handful belonging to one
  /// client. Asking the server for them narrows a 93-row answer to nine, and
  /// keeps working when the workspace has five thousand.
  Future<List<OrderEntry>> ordersForClient(int clientId) =>
      _repository.getOrders(clientId: clientId);

  /// The orders still worth putting on a machine.
  ///
  /// What the production order picker actually wants — on real data this is 21
  /// rows of 93, and 1.9 KB instead of 5.9 KB.
  Future<List<OrderEntry>> openOrders() => _repository.getOrders(
    statuses: const <String>['inProgress', 'notStarted', 'draft'],
  );

  /// Specific orders by id, for resolving a selection without holding the whole
  /// list to look them up in.
  Future<List<OrderEntry>> ordersByIds(List<int> ids) =>
      ids.isEmpty ? Future<List<OrderEntry>>.value(const <OrderEntry>[])
                  : _repository.getOrders(ids: ids);
  String get searchQuery => _searchQuery;
  bool get isLoading => _isLoading;
  bool get isSaving => _isSaving;
  String? get errorMessage => _errorMessage;
  String? get lastCreateOutcomeMessage => _lastCreateOutcomeMessage;
  bool get lastCreateWasMerged => _lastCreateWasMerged;

  List<OrderEntry> get filteredOrders {
    final query = _normalize(_searchQuery);
    final source = List<OrderEntry>.from(_orders)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (query.isEmpty) {
      return source;
    }
    return source
        .where(
          (order) =>
              _normalize(order.orderNo).contains(query) ||
              _normalize(order.clientName).contains(query) ||
              _normalize(order.poNumber).contains(query) ||
              _normalize(order.clientCode).contains(query) ||
              _normalize(order.itemName).contains(query) ||
              _normalize(order.variationPathLabel).contains(query) ||
              _normalize(order.status.name).contains(query) ||
              order.quantity.toString().contains(query),
        )
        .toList(growable: false);
  }

  /// Ordered / delivered / produced per line, keyed by order-item id. Empty
  /// until [loadFulfilment] runs — the insights view asks for it, the order
  /// book does not need it.
  Map<int, OrderFulfilment> _fulfilment = const <int, OrderFulfilment>{};
  Map<int, OrderFulfilment> get fulfilment => _fulfilment;

  bool _isLoadingFulfilment = false;
  bool get isLoadingFulfilment => _isLoadingFulfilment;

  /// Whether the rollup has ever come back. Until it has, callers must not read
  /// an empty [fulfilment] as "nothing is in production" — it means "not asked
  /// yet", which is a different thing entirely.
  bool _fulfilmentLoaded = false;
  bool get fulfilmentLoaded => _fulfilmentLoaded;

  Future<void> loadFulfilment() async {
    if (_isLoadingFulfilment) return;
    _isLoadingFulfilment = true;
    notifyListeners();
    try {
      final rows = await _repository.getFulfilment();
      _fulfilment = {for (final row in rows) row.orderItemId: row};
      _fulfilmentLoaded = true;
    } catch (_) {
      // Keep the last good rollup: a dropped request is not evidence that
      // production stopped, and blanking the map silently reclassifies every
      // card as having no pipeline.
    } finally {
      _isLoadingFulfilment = false;
      notifyListeners();
    }
  }

  List<OrderGroup> get filteredOrderGroups {
    final filtered = filteredOrders;
    final map = <String, OrderGroup>{};
    for (final order in filtered) {
      if (map.containsKey(order.orderNo)) {
        map[order.orderNo]!.items.add(order);
      } else {
        map[order.orderNo] = OrderGroup(
          orderNo: order.orderNo,
          clientId: order.clientId,
          clientName: order.clientName,
          poNumber: order.poNumber,
          createdAt: order.createdAt,
          items: [order],
        );
      }
    }
    return map.values.toList();
  }

  /// Builds the [OrderGroup] for a given order number from all loaded orders
  /// (unfiltered) — used to open an order's detail modal from another feature
  /// (e.g. an inventory card's origin link). Returns null if not loaded.
  OrderGroup? findGroupByOrderNo(String orderNo) {
    final key = orderNo.trim();
    if (key.isEmpty) return null;
    final items = _orders.where((o) => o.orderNo == key).toList();
    if (items.isEmpty) return null;
    final first = items.first;
    return OrderGroup(
      orderNo: first.orderNo,
      clientId: first.clientId,
      clientName: first.clientName,
      poNumber: first.poNumber,
      createdAt: first.createdAt,
      items: items,
    );
  }

  int? _lineToOpen;

  /// Orders is about to be opened from a part in Production: it starts with
  /// the window of the order that line [orderItemId] is in.
  void openOnLine(int orderItemId) => _lineToOpen = orderItemId;

  /// The line Orders was opened on, once; null when it was not.
  int? takeLineToOpen() {
    final line = _lineToOpen;
    _lineToOpen = null;
    return line;
  }

  void setSearchQuery(String value) {
    _searchQuery = value;
    notifyListeners();
  }

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    SocketService.instance.on('orders_changed', _handleOrdersChanged);
    _renumbered = PendingOverlay.instance.renumbered.listen((ids) {
      if (_disposed) return;
      if (_orders.any((o) => o.id == ids.$1)) {
        refresh();
      }
    });

    await refresh();
  }

  // Named rather than an inline closure so [dispose] can take it off again:
  // `off(event, callback)` matches by identity, and `(data) => refresh()` is a
  // different object every time it is written.
  void _handleOrdersChanged(dynamic _) => refresh();

  /// This provider had no `dispose`, so an `orders_changed` push after
  /// teardown reached `refresh()` and called `notifyListeners()` on a disposed
  /// notifier. The same omission as `GroupsProvider`'s; the other five
  /// socket-listening providers already did this.
  @override
  void dispose() {
    SocketService.instance.off('orders_changed', _handleOrdersChanged);
    _renumbered?.cancel();
    _disposed = true;
    super.dispose();
  }

  StreamSubscription<(int, int)>? _renumbered;
  bool _disposed = false;

  Future<void> refresh() async {
    // A push can arrive between `dispose` and the handler coming off, and an
    // in-flight refresh can outlive the provider that started it.
    if (_disposed) return;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repository.init();
      _orders = await _repository.getOrders();
    } catch (error) {
      _errorMessage = error.toString();
    } finally {
      _isLoading = false;
      if (!_disposed) notifyListeners();
    }
    if (_disposed) return;
    // Anything that moves the order book can also move production: starting a
    // run, issuing a challan, completing a stage. Once insights has been opened
    // its figures must track those, not stay frozen at first load.
    if (_fulfilmentLoaded) {
      await loadFulfilment();
    }
  }

  Future<OrderEntry?> createOrder(CreateOrderInput input) async {
    final existing = _matchingOrderForInput(input);
    _lastCreateOutcomeMessage = null;
    _lastCreateWasMerged = false;
    return _save(
      () => _repository.createOrder(input),
      onSuccess: (saved) {
        if (existing != null && existing.id == saved.id) {
          _lastCreateWasMerged = true;
          _lastCreateOutcomeMessage =
              '${input.quantity} added to existing order (was ${existing.quantity}, now ${saved.quantity}).';
          return;
        }
        _lastCreateWasMerged = false;
        _lastCreateOutcomeMessage = null;
      },
    );
  }

  Future<OrderEntry?> updateOrder(int orderId, CreateOrderInput input) async {
    return _save(() => _repository.updateOrder(orderId, input));
  }

  Future<List<OrderDeletionSummary>?> deleteOrder(
    int orderId, {
    String? wipBarcode,
    double? wipQty,
  }) async {
    if (_isSaving) return null;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final summary = await _repository.deleteOrder(
        orderId,
        wipBarcode: wipBarcode,
        wipQty: wipQty,
      );
      await refresh();
      return summary;
    } catch (error) {
      _errorMessage = error.toString();
      notifyListeners();
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  Future<OrderEntry?> updateOrderLifecycle(
    UpdateOrderLifecycleInput input,
  ) async {
    return _save(() => _repository.updateOrderLifecycle(input));
  }

  Future<PoUploadIntent> createPoUploadIntent(PoUploadIntentInput input) async {
    return _repository.createPoUploadIntent(input);
  }

  Future<PoDocumentEntry> completePoUpload(CompletePoUploadInput input) async {
    return _repository.completePoUpload(input);
  }

  Future<List<PoDocumentEntry>> getPoDocuments(int orderId) {
    return _repository.getPoDocuments(orderId);
  }

  Future<List<OrderActivityEntry>> getOrderActivity(int orderId) {
    return _repository.getOrderActivity(orderId);
  }

  Future<List<OrderStatusHistoryEntry>> getOrderStatusHistory(int orderId) {
    return _repository.getOrderStatusHistory(orderId);
  }

  Future<void> linkPoDocuments(int orderId, List<int> documentIds) {
    return _repository.linkPoDocuments(orderId, documentIds);
  }

  Future<Uri> createPoDocumentReadUrl(int documentId) {
    return _repository.createPoDocumentReadUrl(documentId);
  }

  Future<OrderEntry?> _save(
    Future<OrderEntry> Function() action, {
    void Function(OrderEntry saved)? onSuccess,
  }) async {
    if (_isSaving) return null;
    _isSaving = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final saved = await action();
      onSuccess?.call(saved);
      await refresh();
      return _orders.where((order) => order.id == saved.id).firstOrNull ??
          saved;
    } catch (error) {
      _lastCreateOutcomeMessage = null;
      _lastCreateWasMerged = false;
      _errorMessage = error.toString();
      notifyListeners();
      return null;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  static String _normalize(String value) {
    return value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  }

  OrderEntry? _matchingOrderForInput(CreateOrderInput input) {
    return _orders.where((order) {
      return _normalize(order.orderNo) == _normalize(input.orderNo) &&
          order.clientId == input.clientId &&
          order.itemId == input.itemId &&
          order.variationLeafNodeId == input.variationLeafNodeId &&
          _normalize(order.poNumber) == _normalize(input.poNumber) &&
          _sameMoment(order.startDate, input.startDate) &&
          _sameMoment(order.endDate, input.endDate);
    }).firstOrNull;
  }

  bool _sameMoment(DateTime? left, DateTime? right) {
    if (left == null || right == null) {
      return left == right;
    }
    return left.toUtc().millisecondsSinceEpoch ==
        right.toUtc().millisecondsSinceEpoch;
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
