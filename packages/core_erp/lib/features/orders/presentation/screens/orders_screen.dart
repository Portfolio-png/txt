import 'package:core_erp/core/utils/quantity_shorthand.dart';
import '../widgets/order_insights_view.dart';
import '../widgets/set_order_dialogs.dart';
import '../../../work_orders/domain/work_order_models.dart';
import '../../../work_orders/presentation/providers/work_orders_provider.dart';
import '../../../work_orders/presentation/widgets/cnc_job_dialogs.dart';
import '../../../work_orders/presentation/widgets/cnc_order_part_panel.dart';
import '../../../work_orders/presentation/widgets/cnc_order_parts_view.dart';
import '../../../inventory/domain/inventory_set_definition.dart';
import '../../../inventory/presentation/providers/inventory_provider.dart';
import 'package:flutter/material.dart';
import 'package:barcode_widget/barcode_widget.dart';
import 'package:core_erp/core/widgets/material_barcode_toolkit.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/services/feature_flags.dart';
import 'package:core_erp/core/sync/outbox_session.dart';
import 'package:core_erp/core/sync/po_upload_step.dart';
import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'dart:math' as math;

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/autofill_restore.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/page_container.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../../core/widgets/soft_primitives.dart';
import 'package:collection/collection.dart';
import 'package:core_erp/core/navigation/app_navigation.dart';
import '../../../clients/presentation/widgets/sub_contractors_sheet.dart';
import '../../../clients/domain/client_definition.dart';
import '../../../clients/presentation/providers/clients_provider.dart';
import '../../../clients/presentation/screens/clients_screen.dart';
import '../../../../core/widgets/export_preview_dialog.dart';
import '../../../delivery_challans/presentation/providers/delivery_challan_provider.dart';
import '../../../delivery_challans/presentation/screens/delivery_challan_screen.dart';
import 'package:core_erp/widgets/variation_path_selector_dialog.dart';
import '../../../groups/presentation/group_picker_field.dart';
import '../../../groups/presentation/providers/groups_provider.dart';
import '../../../items/domain/item_definition.dart';
import '../../../items/domain/variation_code.dart';
import '../../../items/presentation/screens/items_screen.dart';

import '../../../items/domain/item_master_data.dart';
import '../../../items/presentation/providers/items_provider.dart';
import '../../../units/domain/unit_definition.dart';
import '../../../units/domain/unit_inputs.dart';
import '../../../units/presentation/providers/units_provider.dart';
import '../../data/po_document_cache.dart';
import '../../domain/order_entry.dart';
import '../../domain/order_trace.dart';
import '../../domain/order_inputs.dart';
import '../../domain/po_document.dart';
import '../../data/models/order_api_models.dart';
import '../providers/orders_provider.dart';
import '../widgets/order_report_dialog.dart';
import '../../../items/presentation/utils/naming_format_helper.dart';

enum OrderSortColumn {
  orderDate,
  partyItem,
  poNumber,
  qty,
  startDate,
  endDate,
  status,
}

Map<ShortcutActivator, VoidCallback> _submitShortcutBindings(
  VoidCallback onSubmit,
) {
  return <ShortcutActivator, VoidCallback>{
    const SingleActivator(LogicalKeyboardKey.enter, control: true): onSubmit,
    const SingleActivator(LogicalKeyboardKey.enter, meta: true): onSubmit,
  };
}

String _formatFileSize(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

class OrdersScreen extends StatefulWidget {
  const OrdersScreen({
    super.key,
    this.onGoToProduction,
    this.getProductionStatus,
    this.onShowPipeline,
    this.getProductionRuns,
    this.onNewOrder,
  });

  /// What "New Order" opens in place of the order editor, for a workspace
  /// that takes orders in its own way (a CNC shop's order from a file).
  /// Null: the order editor.
  final Future<void> Function(BuildContext context)? onNewOrder;

  final Future<List<dynamic>> Function(String orderNo)? getProductionRuns;

  final Future<void> Function(
    BuildContext context,
    OrderGroup orderGroup, [
    OrderEntry? preselectedItem,
  ])?
  onGoToProduction;
  final Future<({Set<int> assignedItemIds, int activeTimelineIndex})> Function(
    OrderGroup orderGroup,
  )?
  getProductionStatus;
  final void Function(
    BuildContext context,
    OrderGroup orderGroup,
    OrderEntry item,
  )?
  onShowPipeline;

  /// The order form. With [fromFile], the order's part is the customer's
  /// files — 3D files, the CNC program, pieces and machine — in place of
  /// order lines picked from the items master.
  static Future<void> openEditor(
    BuildContext context, [
    OrderGroup? initialOrderGroup,
    CncOrderSetup? fromFile,
  ]) {
    return showErpFormDialog<void>(
      context,
      maxWidth: 1499,
      maxHeight: 873,
      child: _OrderEditorSheet(
        initialOrderGroup: initialOrderGroup,
        fromFile: initialOrderGroup == null ? fromFile : null,
      ),
      desktopInsetPadding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 20,
      ),
    );
  }

  /// Opens the read-only order **details** modal for a given order number, from
  /// anywhere with an [OrdersProvider] in scope (e.g. an inventory card's origin
  /// link). Shows the same modal (incl. the Trace tab) `_openLifecycleEditor`
  /// uses, with production callbacks omitted.
  static Future<void> openOrderDetailsByNo(
    BuildContext context,
    String orderNo,
  ) async {
    final provider = context.read<OrdersProvider>();
    if (provider.orders.isEmpty) {
      await provider.initialize();
    }
    if (!context.mounted) return;
    final group = provider.findGroupByOrderNo(orderNo);
    if (group == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Order $orderNo not found.')));
      return;
    }
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Order details',
      barrierColor: const Color(0x7D100D1F),
      pageBuilder: (ctx, animation, secondaryAnimation) {
        return SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: LayoutBuilder(
                builder: (ctx, constraints) {
                  return SizedBox(
                    width: math.min(1440, constraints.maxWidth),
                    height: math.min(
                      _orderDetailsHeight(ctx, group),
                      constraints.maxHeight,
                    ),
                    child: _OrderDetailsModal(
                      orderGroup: group,
                      onEditItem: (_) {},
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
      transitionDuration: const Duration(milliseconds: 220),
      transitionBuilder: (ctx, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
        );
        return ScaleTransition(
          scale: Tween<double>(begin: 0.98, end: 1).animate(curved),
          child: FadeTransition(opacity: curved, child: child),
        );
      },
    );
  }

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends State<OrdersScreen> {
  /// Order book slides left, insights comes in from the right.
  bool _showInsights = false;

  static const double _contentHorizontalPadding = 0;
  final Set<int> _selectedOrderIds = <int>{};
  int? _partyFilterClientId;
  int? _itemFilterId;
  OrderStatus? _statusFilter;
  OrderSortColumn? _sortColumn;
  bool _sortAscending = true;
  String _orderSearchQuery = '';
  String _clientSearchQuery = '';
  String _poSearchQuery = '';

  @override
  Widget build(BuildContext context) {
    final ordersProvider = context.watch<OrdersProvider>();
    final orders = ordersProvider.orders;
    final visibleGroups = _applyFilters(ordersProvider.filteredOrderGroups);
    final summary = _OrderSummary.fromOrders(orders);

    _selectedOrderIds.removeWhere(
      (id) => !orders.any((order) => order.id == id),
    );

    return FocusableActionDetector(
      autofocus: true,
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.keyP, control: true): PrintIntent(),
        SingleActivator(LogicalKeyboardKey.keyP, meta: true): PrintIntent(),
      },
      actions: {
        PrintIntent: CallbackAction<PrintIntent>(
          onInvoke: (intent) {
            final data = visibleGroups
                .map(
                  (group) => {
                    'order_no': group.orderNo,
                    'client': group.clientName,
                    'po_number': group.poNumber,
                    'created_at': group.createdAt
                        .toIso8601String()
                        .split('T')
                        .first,
                    'status': group.overallStatus.name,
                    'items_count': group.items.length,
                  },
                )
                .toList();
            ExportPreviewDialog.show(context, title: 'Order Book', data: data);
            return null;
          },
        ),
      },
      child: PageContainer(
        // The order book slides out to the left as insights comes in from the
        // right, so the two read as one workspace rather than a navigation.
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            return Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeInOutCubic,
                  left: _showInsights ? -width : 0,
                  top: 0,
                  bottom: 0,
                  width: width,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(0, 8, 0, 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _OrdersHeader(
                                onPrimaryCreate: () {
                                  _handlePrimaryCreate();
                                },
                                onOpenInsights: () {
                                  setState(() => _showInsights = true);
                                  // Insights is the only consumer of the fulfilment
                                  // rollup, so it is fetched on open rather than with
                                  // the order book.
                                  context
                                      .read<OrdersProvider>()
                                      .loadFulfilment();
                                },
                              ),
                              const SizedBox(height: 18),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: _contentHorizontalPadding,
                                ),
                                child: _OrdersSummaryRow(
                                  summary: summary,
                                  activeStatus: _statusFilter,
                                  onStatusSelected: (value) {
                                    setState(() {
                                      _statusFilter = value;
                                    });
                                  },
                                ),
                              ),
                              const SizedBox(height: 16),
                              Expanded(
                                child: _OrdersTableCard(
                                  orders: visibleGroups,
                                  hasAnyOrders: orders.isNotEmpty,
                                  hasActiveFilters:
                                      _partyFilterClientId != null ||
                                      _itemFilterId != null ||
                                      _statusFilter != null ||
                                      _orderSearchQuery.trim().isNotEmpty ||
                                      _clientSearchQuery.trim().isNotEmpty ||
                                      _poSearchQuery.trim().isNotEmpty ||
                                      ordersProvider.searchQuery
                                          .trim()
                                          .isNotEmpty,
                                  selectedOrderIds: _selectedOrderIds,
                                  orderSearchQuery: _orderSearchQuery,
                                  clientSearchQuery: _clientSearchQuery,
                                  poSearchQuery: _poSearchQuery,
                                  sortColumn: _sortColumn,
                                  sortAscending: _sortAscending,
                                  onToggleSelection: (orderId, selected) {
                                    setState(() {
                                      if (selected) {
                                        _selectedOrderIds.add(orderId);
                                      } else {
                                        _selectedOrderIds.remove(orderId);
                                      }
                                    });
                                  },
                                  onRowTap: (orderGroup) =>
                                      _openLifecycleEditor(context, orderGroup),
                                  onCreateOrder: _handlePrimaryCreate,
                                  onGoToProduction: widget.onGoToProduction,
                                  onSortChange: (column, ascending) {
                                    setState(() {
                                      _sortColumn = column;
                                      _sortAscending = ascending;
                                    });
                                  },
                                  onOrderSearch: (query) =>
                                      setState(() => _orderSearchQuery = query),
                                  onClientSearch: (query) => setState(
                                    () => _clientSearchQuery = query,
                                  ),
                                  onPoSearch: (query) =>
                                      setState(() => _poSearchQuery = query),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeInOutCubic,
                  left: _showInsights ? 0 : width,
                  top: 0,
                  bottom: 0,
                  width: width,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      _contentHorizontalPadding,
                      12,
                      _contentHorizontalPadding,
                      0,
                    ),
                    // Parked off to the right while closed, but still built —
                    // and its loading spinner spun forever, because the
                    // fulfilment it waits for is only fetched on open. That
                    // burned a frame per tick on the Orders page and kept
                    // every pumpAndSettle in the orders tests from settling.
                    child: TickerMode(
                      enabled: _showInsights,
                      child: OrderInsightsView(
                        orders: _insightOrders(context),
                        items: context.watch<ItemsProvider>().items,
                        fulfilment: context.watch<OrdersProvider>().fulfilment,
                        fulfilmentLoaded: context
                            .watch<OrdersProvider>()
                            .fulfilmentLoaded,
                        onOpenChallan: _openChallanFromCheckpoint,
                        onBack: () => setState(() => _showInsights = false),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Flattens the order book's currently-visible groups into the individual
  /// order lines the insight cards are drawn from — the same filtered set the
  /// book is showing, so the two views never disagree.
  /// Opens a delivery challan from a checkpoint on the insights bar.
  ///
  /// Deliberately a modal over the insights screen rather than a jump to the
  /// challans tab: dismissing it returns you to exactly the order you were
  /// looking at, with the filter and scroll position intact. That is the same
  /// choice the inventory screen makes when it opens a challan from a stock
  /// movement, and it means Esc and the dialog's own close button are the
  /// whole of the "back" story — there is no navigation history to unwind.
  Future<void> _openChallanFromCheckpoint(int challanId) async {
    if (challanId <= 0) return;
    final provider = context.read<DeliveryChallanProvider>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    final challan = await provider.loadChallan(challanId);
    if (!mounted) return;
    if (challan == null) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('That challan could not be opened.')),
      );
      return;
    }
    await ChallanScreen.openPrintPreview(context, challan);
  }

  List<OrderEntry> _insightOrders(BuildContext context) {
    final provider = context.watch<OrdersProvider>();
    return <OrderEntry>[
      for (final group in _applyFilters(provider.filteredOrderGroups))
        ...group.items,
    ];
  }

  List<OrderGroup> _applyFilters(List<OrderGroup> groups) {
    final filtered = groups
        .where((group) {
          if (_partyFilterClientId != null &&
              group.clientId != _partyFilterClientId) {
            return false;
          }
          if (_orderSearchQuery.trim().isNotEmpty) {
            final query = _orderSearchQuery.trim().toLowerCase();
            if (!group.orderNo.toLowerCase().contains(query)) {
              return false;
            }
          }
          if (_clientSearchQuery.trim().isNotEmpty) {
            final query = _clientSearchQuery.trim().toLowerCase();
            if (!group.clientName.toLowerCase().contains(query)) {
              return false;
            }
          }
          if (_poSearchQuery.trim().isNotEmpty) {
            final query = _poSearchQuery.trim().toLowerCase();
            if (!group.poNumber.toLowerCase().contains(query)) {
              return false;
            }
          }
          if (_itemFilterId != null &&
              !group.items.any((i) => i.itemId == _itemFilterId)) {
            return false;
          }
          if (_statusFilter != null && group.overallStatus != _statusFilter) {
            return false;
          }
          return true;
        })
        .toList(growable: false);

    filtered.sort((a, b) {
      if (_sortColumn != null) {
        int cmp = 0;
        switch (_sortColumn!) {
          case OrderSortColumn.orderDate:
            cmp = a.createdAt.compareTo(b.createdAt);
            break;
          case OrderSortColumn.partyItem:
            cmp = a.clientName.compareTo(b.clientName);
            break;
          case OrderSortColumn.poNumber:
            cmp = a.poNumber.compareTo(b.poNumber);
            break;
          case OrderSortColumn.qty:
            final aQty = a.items.fold<int>(0, (sum, i) => sum + i.quantity);
            final bQty = b.items.fold<int>(0, (sum, i) => sum + i.quantity);
            cmp = aQty.compareTo(bQty);
            break;
          case OrderSortColumn.startDate:
            final aStart = a.items
                .map((i) => i.startDate)
                .whereType<DateTime>()
                .fold<DateTime?>(
                  null,
                  (min, d) => min == null || d.isBefore(min) ? d : min,
                );
            final bStart = b.items
                .map((i) => i.startDate)
                .whereType<DateTime>()
                .fold<DateTime?>(
                  null,
                  (min, d) => min == null || d.isBefore(min) ? d : min,
                );
            if (aStart == null && bStart == null) {
              cmp = 0;
            } else if (aStart == null) {
              cmp = 1;
            } else if (bStart == null) {
              cmp = -1;
            } else {
              cmp = aStart.compareTo(bStart);
            }
            break;
          case OrderSortColumn.endDate:
            final aEnd = a.items
                .map((i) => i.endDate)
                .whereType<DateTime>()
                .fold<DateTime?>(
                  null,
                  (max, d) => max == null || d.isAfter(max) ? d : max,
                );
            final bEnd = b.items
                .map((i) => i.endDate)
                .whereType<DateTime>()
                .fold<DateTime?>(
                  null,
                  (max, d) => max == null || d.isAfter(max) ? d : max,
                );
            if (aEnd == null && bEnd == null) {
              cmp = 0;
            } else if (aEnd == null) {
              cmp = 1;
            } else if (bEnd == null) {
              cmp = -1;
            } else {
              cmp = aEnd.compareTo(bEnd);
            }
            break;
          case OrderSortColumn.status:
            cmp = _statusPriorityWeight(
              a.overallStatus,
            ).compareTo(_statusPriorityWeight(b.overallStatus));
            break;
        }
        if (cmp != 0) {
          return _sortAscending ? cmp : -cmp;
        }
      }
      final aUrgency = a.items.isEmpty
          ? _OrderUrgency.none
          : a.items
                .map(_resolveOrderUrgency)
                .reduce(
                  (u1, u2) => _urgencyWeight(u1) > _urgencyWeight(u2) ? u1 : u2,
                );
      final bUrgency = b.items.isEmpty
          ? _OrderUrgency.none
          : b.items
                .map(_resolveOrderUrgency)
                .reduce(
                  (u1, u2) => _urgencyWeight(u1) > _urgencyWeight(u2) ? u1 : u2,
                );

      final urgencyCompare = _urgencyWeight(
        bUrgency,
      ).compareTo(_urgencyWeight(aUrgency));
      if (urgencyCompare != 0) {
        return urgencyCompare;
      }
      final statusCompare = _statusPriorityWeight(
        b.overallStatus,
      ).compareTo(_statusPriorityWeight(a.overallStatus));
      if (statusCompare != 0) {
        return statusCompare;
      }
      return b.createdAt.compareTo(a.createdAt);
    });
    return filtered;
  }

  Future<void> _handlePrimaryCreate() async {
    final own = widget.onNewOrder;
    if (own != null) {
      await own(context);
      return;
    }
    await OrdersScreen.openEditor(context);
  }

  Future<void> _openLifecycleEditor(
    BuildContext context,
    OrderGroup orderGroup,
  ) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Order details',
      barrierColor: const Color(0x7D100D1F),
      pageBuilder: (context, animation, secondaryAnimation) {
        return SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return SizedBox(
                    width: math.min(1440, constraints.maxWidth),
                    height: math.min(
                      _orderDetailsHeight(context, orderGroup),
                      constraints.maxHeight,
                    ),
                    child: _OrderDetailsModal(
                      orderGroup: orderGroup,
                      onGoToProduction: widget.onGoToProduction,
                      getProductionStatus: widget.getProductionStatus,
                      getProductionRuns: widget.getProductionRuns,
                      onShowPipeline: widget.onShowPipeline,
                      onEditItem: (item) {
                        Navigator.of(context).pop();
                        Future<void>.microtask(() {
                          if (!mounted) {
                            return;
                          }
                          showDialog<void>(
                            context: this.context,
                            builder: (context) => Dialog(
                              insetPadding: const EdgeInsets.all(32),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 520,
                                ),
                                child: _OrderLifecycleEditorSheet(order: item),
                              ),
                            ),
                          );
                        });
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
      transitionDuration: const Duration(milliseconds: 220),
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
        );
        return ScaleTransition(
          scale: Tween<double>(begin: 0.98, end: 1).animate(curved),
          child: FadeTransition(opacity: curved, child: child),
        );
      },
    );
  }
}

class _OrdersHeader extends StatelessWidget {
  const _OrdersHeader({
    required this.onPrimaryCreate,
    required this.onOpenInsights,
  });

  final VoidCallback onPrimaryCreate;
  final VoidCallback onOpenInsights;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final button = _OrdersPrimaryButton(
          key: const Key('orders-new-order-button'),
          label: 'New Order',
          onPressed: onPrimaryCreate,
        );
        final title = Padding(
          padding: const EdgeInsets.only(left: 0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Order Book',
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: SoftErpTheme.textPrimary,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(width: 10),
              IconButton(
                key: const ValueKey<String>('orders-insights-button'),
                tooltip: 'Order insights',
                onPressed: onOpenInsights,
                icon: const Icon(Icons.insights_rounded, size: 20),
                style: IconButton.styleFrom(
                  backgroundColor: SoftErpTheme.accentSoft,
                  foregroundColor: SoftErpTheme.accentInk,
                  side: BorderSide(
                    color: SoftErpTheme.accent.withValues(alpha: 0.25),
                  ),
                  minimumSize: const Size(36, 36),
                ),
              ),
            ],
          ),
        );
        final filtersButton = Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          decoration: BoxDecoration(
            color: SoftErpTheme.cardSurface,
            border: Border.all(color: SoftErpTheme.accentDark.withAlpha(50)),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.filter_list_rounded,
                size: 18,
                color: SoftErpTheme.accentDarkInk,
              ),
              SizedBox(width: 8),
              Text(
                'Filters',
                style: TextStyle(
                  fontSize: 14,
                  fontFamily: 'Segoe UI',
                  fontWeight: FontWeight.w600,
                  color: SoftErpTheme.accentDarkInk,
                ),
              ),
            ],
          ),
        );
        final actions = Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            filtersButton,
            if (ConfigService.instance.allowOrdersCreation) ...[
              const SizedBox(width: 12),
              button,
            ],
          ],
        );

        final content =
            !constraints.hasBoundedWidth || constraints.maxWidth < 980
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [title, const SizedBox(height: 16), actions],
              )
            : constraints.maxWidth < 1320
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  title,
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: actions,
                    ),
                  ),
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  title,
                  const SizedBox(width: 14),
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: actions,
                      ),
                    ),
                  ),
                ],
              );

        return content;
      },
    );
  }
}

class _OrdersPrimaryButton extends StatelessWidget {
  const _OrdersPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          colors: [SoftErpTheme.adapt(const Color(0xFF6A66F2)), SoftErpTheme.adapt(const Color(0xFF5C6BF2))],
        ),
        boxShadow: SoftErpTheme.subtleShadow,
      ),
      child: SizedBox(
        height: 52,
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            elevation: 0,
            backgroundColor: Colors.transparent,
            foregroundColor: Colors.white,
            shadowColor: Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 24),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.add_rounded, size: 18),
              const SizedBox(width: 10),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ignore: unused_element
class _OrdersControlRow extends StatelessWidget {
  const _OrdersControlRow({
    required this.partyFilterClientId,
    required this.itemFilterId,
    required this.statusFilter,
    required this.clients,
    required this.items,
    required this.selectedCount,
    required this.onPartySelected,
    required this.onItemSelected,
    required this.onStatusSelected,
    required this.onClearSelection,
  });

  final int? partyFilterClientId;
  final int? itemFilterId;
  final OrderStatus? statusFilter;
  final List<ClientDefinition> clients;
  final List<ItemDefinition> items;
  final int selectedCount;
  final ValueChanged<int?> onPartySelected;
  final ValueChanged<int?> onItemSelected;
  final ValueChanged<OrderStatus?> onStatusSelected;
  final VoidCallback onClearSelection;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final filters = [
          _FilterChipButton<int?>(
            label: 'Party',
            valueLabel:
                clients
                        .where((client) => client.id == partyFilterClientId)
                        .firstOrNull
                        ?.alias
                        .trim()
                        .isNotEmpty ==
                    true
                ? clients
                      .where((client) => client.id == partyFilterClientId)
                      .first
                      .alias
                : 'All',
            isFirst: true,
            values: [
              const _MenuValue<int?>(value: null, label: 'All'),
              ...clients.map(
                (client) => _MenuValue<int?>(
                  value: client.id,
                  label: client.alias.isEmpty ? client.name : client.alias,
                ),
              ),
            ],
            onSelected: onPartySelected,
          ),
          _FilterChipButton<int?>(
            label: 'Item',
            valueLabel:
                items
                    .where((item) => item.id == itemFilterId)
                    .firstOrNull
                    ?.name ??
                'Anytime',
            values: [
              const _MenuValue<int?>(value: null, label: 'Anytime'),
              ...items.map(
                (item) => _MenuValue<int?>(value: item.id, label: item.name),
              ),
            ],
            onSelected: onItemSelected,
          ),
          _FilterChipButton<OrderStatus?>(
            label: 'Status',
            valueLabel: statusFilter?.label ?? 'All',
            isLast: true,
            values: [
              const _MenuValue<OrderStatus?>(value: null, label: 'All'),
              ...OrderStatus.values.map(
                (status) => _MenuValue<OrderStatus?>(
                  value: status,
                  label: status.label,
                ),
              ),
            ],
            onSelected: onStatusSelected,
          ),
        ];

        final trailingActions = <Widget>[
          if (selectedCount > 0) ...[
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                '$selectedCount Selected',
                style: TextStyle(
                  color: SoftErpTheme.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            InkWell(
              onTap: onClearSelection,
              borderRadius: BorderRadius.circular(15),
              child: Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: SoftErpTheme.cardSurfaceAlt,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: SoftErpTheme.border),
                ),
                child: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
          ],
          const _ActionChip(
            label: 'Newest',
            icon: Icons.keyboard_arrow_down_rounded,
          ),
          const _ActionChip(label: 'Filters', icon: Icons.filter_list_rounded),
        ];
        final trailing = Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var index = 0; index < trailingActions.length; index++) ...[
              if (index > 0) const SizedBox(width: 10),
              trailingActions[index],
            ],
          ],
        );

        final strip = constraints.maxWidth < 1040
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(spacing: 10, runSpacing: 10, children: filters),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: trailing,
                    ),
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(
                    child: Wrap(spacing: 10, runSpacing: 10, children: filters),
                  ),
                  const SizedBox(width: 14),
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: trailing,
                      ),
                    ),
                  ),
                ],
              );

        return SoftSurface(
          radius: 24,
          color: SoftErpTheme.sectionSurface,
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          elevated: true,
          child: strip,
        );
      },
    );
  }
}

class _FilterChipButton<T> extends StatelessWidget {
  const _FilterChipButton({
    required this.label,
    required this.valueLabel,
    required this.values,
    required this.onSelected,
    this.isFirst = false,
    this.isLast = false,
  });

  final String label;
  final String valueLabel;
  final List<_MenuValue<T>> values;
  final ValueChanged<T> onSelected;
  final bool isFirst;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(
      isFirst || isLast ? SoftErpTheme.radiusLg : SoftErpTheme.radiusMd,
    );
    return InkWell(
      borderRadius: radius,
      onTap: () async {
        final selected = await showSearchableSelectDialog<T>(
          context: context,
          title: label,
          searchHintText: 'Search $label',
          options: values
              .map(
                (entry) => SearchableSelectOption<T>(
                  value: entry.value,
                  label: entry.label,
                ),
              )
              .toList(growable: false),
        );
        if (selected != null) {
          onSelected(selected.value);
        }
      },
      child: Container(
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFD4DBEE))),
          borderRadius: radius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isFirst) ...[
              Icon(
                Icons.filter_alt_outlined,
                size: 15,
                color: SoftErpTheme.textSecondary,
              ),
              const SizedBox(width: 7),
            ],
            Text(
              '$label: ',
              style: TextStyle(
                color: SoftErpTheme.textSecondary,
                fontFamily: 'Segoe UI',
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              valueLabel,
              style: TextStyle(
                color: SoftErpTheme.textPrimary,
                fontFamily: 'Segoe UI',
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 16,
              color: SoftErpTheme.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionChip extends StatelessWidget {
  const _ActionChip({required this.label, required this.icon});

  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return SoftPill(
      label: label,
      leading: Icon(icon, size: 16, color: SoftErpTheme.textSecondary),
      background: SoftErpTheme.cardSurfaceAlt,
      borderColor: SoftErpTheme.border,
      foreground: SoftErpTheme.textPrimary,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
    );
  }
}

class _OrdersSummaryRow extends StatelessWidget {
  const _OrdersSummaryRow({
    required this.summary,
    required this.activeStatus,
    required this.onStatusSelected,
  });

  final _OrderSummary summary;
  final OrderStatus? activeStatus;
  final ValueChanged<OrderStatus?> onStatusSelected;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 90,
      child: Row(
        children: [
          Expanded(
            child: _SummaryCard(
              label: 'All',
              value: summary.total,
              isActive: activeStatus == null,
              onTap: () => onStatusSelected(null),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: _SummaryCard(
              label: 'Not Started',
              value: summary.notStarted,
              isActive: activeStatus == OrderStatus.notStarted,
              onTap: () => onStatusSelected(OrderStatus.notStarted),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: _SummaryCard(
              label: 'In Progress',
              value: summary.inProgress,
              isActive: activeStatus == OrderStatus.inProgress,
              onTap: () => onStatusSelected(OrderStatus.inProgress),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: _SummaryCard(
              label: 'Completed',
              value: summary.completed,
              isActive: activeStatus == OrderStatus.completed,
              onTap: () => onStatusSelected(OrderStatus.completed),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: _SummaryCard(
              label: 'Delayed',
              value: summary.delayed,
              isActive: activeStatus == OrderStatus.delayed,
              onTap: () => onStatusSelected(OrderStatus.delayed),
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryCard extends StatefulWidget {
  const _SummaryCard({
    required this.label,
    required this.value,
    required this.isActive,
    required this.onTap,
  });

  final String label;
  final int value;
  final bool isActive;
  final VoidCallback onTap;

  @override
  State<_SummaryCard> createState() => _SummaryCardState();
}

class _SummaryCardState extends State<_SummaryCard> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(22),
        child: SoftSurface(
          radius: 22,
          color: widget.isActive
              ? SoftErpTheme.adaptFill(const Color(0xFFF7F8FC))
              : (_isHovered
                    ? SoftErpTheme.cardSurface
                    : SoftErpTheme.cardSurface.withValues(alpha: 0.8)),
          strongBorder: widget.isActive,
          elevated: true,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  style: TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ),
              Text(
                '${widget.value}',
                style: TextStyle(
                  color: SoftErpTheme.textPrimary,
                  fontSize: 32,
                  fontFamily: 'Segoe UI',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OrdersTableCard extends StatelessWidget {
  const _OrdersTableCard({
    required this.orders,
    required this.hasAnyOrders,
    required this.hasActiveFilters,
    required this.selectedOrderIds,
    required this.orderSearchQuery,
    required this.clientSearchQuery,
    required this.poSearchQuery,
    required this.sortColumn,
    required this.sortAscending,
    required this.onToggleSelection,
    required this.onRowTap,
    required this.onCreateOrder,
    this.onGoToProduction,
    this.onSortChange,
    this.onOrderSearch,
    this.onClientSearch,
    this.onPoSearch,
  });

  final List<OrderGroup> orders;
  final bool hasAnyOrders;
  final bool hasActiveFilters;
  final Set<int> selectedOrderIds;
  final String orderSearchQuery;
  final String clientSearchQuery;
  final String poSearchQuery;
  final OrderSortColumn? sortColumn;
  final bool sortAscending;
  final void Function(int orderId, bool selected) onToggleSelection;
  final ValueChanged<OrderGroup> onRowTap;
  final VoidCallback onCreateOrder;
  final Future<void> Function(
    BuildContext context,
    OrderGroup orderGroup, [
    OrderEntry? preselectedItem,
  ])?
  onGoToProduction;
  final void Function(OrderSortColumn? column, bool ascending)? onSortChange;
  final ValueChanged<String>? onOrderSearch;
  final ValueChanged<String>? onClientSearch;
  final ValueChanged<String>? onPoSearch;

  @override
  Widget build(BuildContext context) {
    final hasUrgentOrders = orders.any((group) {
      final urgency = group.items.isEmpty
          ? _OrderUrgency.none
          : group.items
                .map(_resolveOrderUrgency)
                .reduce(
                  (a, b) => _urgencyWeight(a) > _urgencyWeight(b) ? a : b,
                );
      return urgency != _OrderUrgency.none;
    });
    if (orders.isEmpty) {
      final title = hasActiveFilters
          ? 'No orders in this state'
          : 'No orders found';
      final message = hasActiveFilters
          ? hasAnyOrders
                ? 'No matching orders for the current filters.'
                : 'Try another filter or create a new order.'
          : 'Create your first order to populate the order book.';

      return SoftSurface(
        radius: 28,
        color: Colors.transparent,
        elevated: false,
        showBorder: false,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 26),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.receipt_long_outlined,
                  size: 42,
                  color: SoftErpTheme.accentDarkInk,
                ),
                const SizedBox(height: 12),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 18),
                AppButton(
                  key: const ValueKey<String>('orders-empty-create-order'),
                  label: 'Create Order',
                  icon: Icons.add_rounded,
                  onPressed: onCreateOrder,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 16, 0, 0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final layout = _OrdersTableLayout.fromContainerWidth(
            constraints.maxWidth,
          );

          return Column(
            children: [
              if (!hasUrgentOrders) ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: SoftErpTheme.adaptFill(const Color(0xFFF1F8EF)),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFCFE2CC))),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.check_circle_outline_rounded,
                        size: 16,
                        color: SoftErpTheme.adaptInk(const Color(0xFF3E9152)),
                      ),
                      SizedBox(width: 8),
                      Text(
                        'No urgent orders — all on track',
                        style: TextStyle(
                          color: SoftErpTheme.adaptInk(const Color(0xFF3E9152)),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              _TableHeaderRow(
                layout: layout,
                orderSearchQuery: orderSearchQuery,
                clientSearchQuery: clientSearchQuery,
                poSearchQuery: poSearchQuery,
                sortColumn: sortColumn,
                sortAscending: sortAscending,
                onSortChange: onSortChange,
                onOrderSearch: onOrderSearch,
                onClientSearch: onClientSearch,
                onPoSearch: onPoSearch,
              ),
              const SizedBox(height: 10),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
                  itemCount: orders.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, index) {
                    final orderGroup = orders[index];
                    // Selected if ANY item in group is selected
                    final isSelected = orderGroup.items.any(
                      (item) => selectedOrderIds.contains(item.id),
                    );
                    return _OrderDataRow(
                      order: orderGroup,
                      layout: layout,
                      isSelected: isSelected,
                      onSelectionChanged: (selected) {
                        for (final item in orderGroup.items) {
                          onToggleSelection(item.id, selected);
                        }
                      },
                      onTap: () => onRowTap(orderGroup),
                      onGoToProduction: onGoToProduction,
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _TableHeaderRow extends StatelessWidget {
  const _TableHeaderRow({
    required this.layout,
    required this.orderSearchQuery,
    required this.clientSearchQuery,
    required this.poSearchQuery,
    required this.sortColumn,
    required this.sortAscending,
    this.onSortChange,
    this.onOrderSearch,
    this.onClientSearch,
    this.onPoSearch,
  });

  final _OrdersTableLayout layout;
  final String orderSearchQuery;
  final String clientSearchQuery;
  final String poSearchQuery;
  final OrderSortColumn? sortColumn;
  final bool sortAscending;
  final void Function(OrderSortColumn? column, bool ascending)? onSortChange;
  final ValueChanged<String>? onOrderSearch;
  final ValueChanged<String>? onClientSearch;
  final ValueChanged<String>? onPoSearch;

  void _showColumnFilterMenu(
    BuildContext cellContext, {
    required String title,
    required OrderSortColumn column,
    bool showSearch = false,
    String searchHint = 'Search...',
    String initialSearchQuery = '',
    ValueChanged<String>? onSearch,
  }) {
    final RenderBox renderBox = cellContext.findRenderObject() as RenderBox;
    final size = renderBox.size;
    final offset = renderBox.localToGlobal(Offset.zero);

    showDialog<void>(
      context: cellContext,
      barrierColor: Colors.transparent,
      builder: (ctx) => Stack(
        children: [
          Positioned(
            left: offset.dx,
            top: offset.dy + size.height + 8,
            child: Material(
              elevation: 8,
              borderRadius: BorderRadius.circular(16),
              color: SoftErpTheme.cardSurface,
              shadowColor: Colors.black26,
              child: _ColumnFilterPanel(
                title: title,
                showSearch: showSearch,
                searchHint: searchHint,
                initialSearchQuery: initialSearchQuery,
                initialSortAscending: sortColumn == column
                    ? sortAscending
                    : null,
                onSort: (ascending) {
                  if (ascending == null) {
                    onSortChange?.call(null, true);
                  } else {
                    onSortChange?.call(column, ascending);
                  }
                },
                onSearch: onSearch,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 46,
      padding: const EdgeInsets.only(
        left: _OrdersTableMetrics.leftPadding,
        right: _OrdersTableMetrics.rightPadding,
      ),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          const SizedBox(width: _OrdersTableMetrics.prioritySlotWidth),
          _HeaderCell(
            'Order / Date',
            width: layout.orderDateGroupWidth,
            onTap: (ctx) => _showColumnFilterMenu(
              ctx,
              title: 'Order / Date',
              column: OrderSortColumn.orderDate,
              showSearch: true,
              searchHint: 'Search Order No...',
              initialSearchQuery: orderSearchQuery,
              onSearch: onOrderSearch,
            ),
          ),
          _HeaderCell(
            'Party / Item',
            width: layout.partyItemGroupWidth,
            onTap: (ctx) => _showColumnFilterMenu(
              ctx,
              title: 'Party / Item',
              column: OrderSortColumn.partyItem,
              showSearch: true,
              searchHint: 'Search Client...',
              initialSearchQuery: clientSearchQuery,
              onSearch: onClientSearch,
            ),
          ),
          _HeaderCell(
            'PO no.',
            width: layout.poWidth,
            onTap: (ctx) => _showColumnFilterMenu(
              ctx,
              title: 'PO Number',
              column: OrderSortColumn.poNumber,
              showSearch: true,
              searchHint: 'Search PO No...',
              initialSearchQuery: poSearchQuery,
              onSearch: onPoSearch,
            ),
          ),
          _HeaderCell(
            'Qty',
            width: layout.quantityWidth,
            onTap: (ctx) => _showColumnFilterMenu(
              ctx,
              title: 'Quantity',
              column: OrderSortColumn.qty,
            ),
          ),
          _HeaderCell(
            'Start Date',
            width: layout.startDateWidth,
            onTap: (ctx) => _showColumnFilterMenu(
              ctx,
              title: 'Start Date',
              column: OrderSortColumn.startDate,
            ),
          ),
          _HeaderCell(
            'End Date',
            width: layout.endDateWidth,
            onTap: (ctx) => _showColumnFilterMenu(
              ctx,
              title: 'End Date',
              column: OrderSortColumn.endDate,
            ),
          ),
          _HeaderCell(
            'Status',
            width: layout.statusWidth,
            onTap: (ctx) => _showColumnFilterMenu(
              ctx,
              title: 'Status',
              column: OrderSortColumn.status,
            ),
          ),
          _HeaderCell(
            'Actions',
            width: layout.actionsWidth,
            showChevron: false,
          ),
        ],
      ),
    );
  }
}

class _HeaderCell extends StatelessWidget {
  const _HeaderCell(
    this.label, {
    required this.width,
    this.showChevron = true,
    this.onTap,
  });

  final String label;
  final double width;
  final bool showChevron;
  final void Function(BuildContext context)? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: SoftErpTheme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (showChevron) ...[
          const SizedBox(width: 4),
          Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 14,
            color: SoftErpTheme.textSecondary,
          ),
        ],
      ],
    );

    final cell = SizedBox(
      width: width,
      child: Align(alignment: Alignment.centerLeft, child: content),
    );

    if (onTap != null) {
      return Builder(
        builder: (ctx) => InkWell(
          onTap: () => onTap!(ctx),
          borderRadius: BorderRadius.circular(4),
          child: cell,
        ),
      );
    }

    return cell;
  }
}

class _ColumnFilterPanel extends StatefulWidget {
  const _ColumnFilterPanel({
    required this.title,
    this.showSearch = false,
    this.searchHint = 'Search...',
    this.initialSearchQuery = '',
    this.initialSortAscending,
    this.onSort,
    this.onSearch,
  });

  final String title;
  final bool showSearch;
  final String searchHint;
  final String initialSearchQuery;
  final bool? initialSortAscending;
  final ValueChanged<bool?>? onSort;
  final ValueChanged<String>? onSearch;

  @override
  State<_ColumnFilterPanel> createState() => _ColumnFilterPanelState();
}

class _ColumnFilterPanelState extends State<_ColumnFilterPanel> {
  late TextEditingController _searchController;
  bool? _sortAscending;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(text: widget.initialSearchQuery);
    _sortAscending = widget.initialSortAscending;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 300,
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.title,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          if (widget.showSearch) ...[
            const SizedBox(height: 16),
            TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: widget.searchHint,
                prefixIcon: const Icon(Icons.search, size: 18),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: SoftErpTheme.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: SoftErpTheme.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: SoftErpTheme.accentDark),
                ),
              ),
              onChanged: (val) {
                widget.onSearch?.call(val);
              },
            ),
          ],
          const SizedBox(height: 20),
          Text(
            'Sort',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Ascending (A-Z)'),
            trailing: _sortAscending == true
                ? Icon(Icons.check, color: SoftErpTheme.accentDarkInk)
                : null,
            onTap: () {
              setState(() => _sortAscending = true);
              widget.onSort?.call(true);
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Descending (Z-A)'),
            trailing: _sortAscending == false
                ? Icon(Icons.check, color: SoftErpTheme.accentDarkInk)
                : null,
            onTap: () {
              setState(() => _sortAscending = false);
              widget.onSort?.call(false);
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Default / None'),
            trailing: _sortAscending == null
                ? Icon(Icons.check, color: SoftErpTheme.accentDarkInk)
                : null,
            onTap: () {
              setState(() => _sortAscending = null);
              widget.onSort?.call(null);
            },
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderDataRow extends StatefulWidget {
  const _OrderDataRow({
    required this.order,
    required this.layout,
    required this.isSelected,
    required this.onSelectionChanged,
    required this.onTap,
    this.onGoToProduction,
  });

  final OrderGroup order;
  final _OrdersTableLayout layout;
  final bool isSelected;
  final ValueChanged<bool> onSelectionChanged;
  final VoidCallback onTap;
  final Future<void> Function(
    BuildContext context,
    OrderGroup orderGroup, [
    OrderEntry? preselectedItem,
  ])?
  onGoToProduction;

  @override
  State<_OrderDataRow> createState() => _OrderDataRowState();
}

class _OrderDataRowState extends State<_OrderDataRow> {
  bool _hovered = false;
  bool _updatingLifecycle = false;

  @override
  Widget build(BuildContext context) {
    final group = widget.order;
    final layout = widget.layout;
    final urgency = group.items.isEmpty
        ? _OrderUrgency.none
        : group.items
              .map(_resolveOrderUrgency)
              .reduce((a, b) => _urgencyWeight(a) > _urgencyWeight(b) ? a : b);
    final edgeTint = _rowEdgeTint(group.overallStatus, urgency);
    final markerColor = _priorityMarkerColor(urgency);
    final quickAction = group.items.isEmpty
        ? const _QuickRowAction(kind: _QuickRowActionKind.view, label: 'View')
        : _primaryQuickAction(group.items.first, urgency);
    final isCompleted = group.overallStatus == OrderStatus.completed;
    final baseColor = isCompleted
        ? SoftErpTheme.adapt(const Color(0xFFF9FBFF)).withValues(alpha: 0.8)
        : SoftErpTheme.cardSurface.withValues(alpha: 0.8);
    final hoverColor = isCompleted
        ? SoftErpTheme.cardSurface
        : SoftErpTheme.cardSurface;
    final selectedColor = isCompleted
        ? SoftErpTheme.adaptFill(const Color(0xFFF1F5FF))
        : SoftErpTheme.adaptFill(const Color(0xFFF2EFFF));

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Stack(
        children: [
          SoftRowCard(
            isSelected: widget.isSelected,
            onTap: widget.onTap,
            baseColor: baseColor,
            hoverColor: hoverColor,
            selectedColor: selectedColor,
            child: SizedBox(
              height: 86,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onLongPress: () =>
                    widget.onSelectionChanged(!widget.isSelected),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Container(
                          width: 150,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: [
                                edgeTint.withAlpha(0),
                                edgeTint.withAlpha(12),
                              ],
                            ),
                            borderRadius: const BorderRadius.horizontal(
                              right: Radius.circular(22),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(
                        left: _OrdersTableMetrics.leftPadding,
                        right: _OrdersTableMetrics.rightPadding,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: _OrdersTableMetrics.prioritySlotWidth,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Container(
                                width: 2.5,
                                height: 30,
                                decoration: BoxDecoration(
                                  color: markerColor,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ),
                          _GroupedDataCell(
                            width: layout.orderDateGroupWidth,
                            primary: group.orderNo,
                            secondary: _formatDate(group.createdAt),
                            primaryStyle: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 15.5,
                            ),
                            secondaryStyle: TextStyle(
                              color: SoftErpTheme.adaptInk(const Color(0xFF8892A8)),
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          _GroupedDataCell(
                            width: layout.partyItemGroupWidth,
                            primary: group.clientName,
                            secondary: group.items.length > 1
                                ? '${group.items.length} items'
                                : (group
                                              .items
                                              .first
                                              .variationPathLabel
                                              .isEmpty ||
                                          group
                                                  .items
                                                  .first
                                                  .variationPathLabel ==
                                              group.items.first.itemName
                                      ? group.items.first.itemName
                                      : (group.items.first.variationPathLabel
                                                .startsWith(
                                                  group.items.first.itemName,
                                                )
                                            ? group
                                                  .items
                                                  .first
                                                  .variationPathLabel
                                            : '${group.items.first.itemName} · ${group.items.first.variationPathLabel}')),
                            primaryStyle: const TextStyle(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          _DataCell(
                            group.poNumber.isEmpty ? '—' : group.poNumber,
                            width: layout.poWidth,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: SoftErpTheme.textSecondary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          _DataCell(
                            '${group.items.fold<int>(0, (sum, item) => sum + item.quantity)} ${group.items.isNotEmpty && group.items.first.unitSymbol.isNotEmpty ? group.items.first.unitSymbol : 'Units'}',
                            width: layout.quantityWidth,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                          _DataCell(
                            _formatDate(
                              group.items
                                  .map((i) => i.startDate)
                                  .whereType<DateTime>()
                                  .fold<DateTime?>(
                                    null,
                                    (min, date) =>
                                        min == null || date.isBefore(min)
                                        ? date
                                        : min,
                                  ),
                            ),
                            width: layout.startDateWidth,
                            style: TextStyle(
                              color: SoftErpTheme.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          _DueDateCell(
                            orderId: group.items.firstOrNull?.id ?? 0,
                            value: group.items
                                .map((i) => i.endDate)
                                .whereType<DateTime>()
                                .fold<DateTime?>(
                                  null,
                                  (max, date) =>
                                      max == null || date.isAfter(max)
                                      ? date
                                      : max,
                                ),
                            width: layout.endDateWidth,
                            urgency: urgency,
                          ),
                          SizedBox(
                            width: layout.statusWidth,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _StatusPill(status: group.overallStatus),
                            ),
                          ),
                          SizedBox(
                            width: layout.actionsWidth,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: _InlineRowActions(
                                hovered: _hovered,
                                busy: _updatingLifecycle,
                                quickAction: quickAction,
                                onQuickAction: () =>
                                    _performQuickAction(quickAction),
                                onView: widget.onTap,
                                onEdit: () =>
                                    OrdersScreen.openEditor(context, group),
                                onDelete: () => _handleDelete(context, group),
                                onChangeStatus: (status) =>
                                    _performCustomStatusChange(status),
                                onShowReport: () =>
                                    OrderReportDialog.show(context, group),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _performCustomStatusChange(OrderStatus targetStatus) async {
    if (_updatingLifecycle) return;
    setState(() => _updatingLifecycle = true);
    final group = widget.order;
    final now = DateTime.now();

    for (final order in group.items) {
      await context.read<OrdersProvider>().updateOrderLifecycle(
        UpdateOrderLifecycleInput(
          id: order.id,
          status: targetStatus,
          startDate: targetStatus == OrderStatus.inProgress
              ? (order.startDate ?? now)
              : order.startDate,
          endDate: targetStatus == OrderStatus.completed
              ? (order.endDate ?? now)
              : order.endDate,
        ),
      );
    }

    if (mounted) setState(() => _updatingLifecycle = false);
  }

  Future<void> _performQuickAction(_QuickRowAction action) async {
    if (action.kind == _QuickRowActionKind.view ||
        action.kind == _QuickRowActionKind.edit) {
      widget.onTap();
      return;
    }
    if (_updatingLifecycle) {
      return;
    }

    if (action.kind == _QuickRowActionKind.start &&
        widget.onGoToProduction != null) {
      await widget.onGoToProduction!(context, widget.order);
      return;
    }

    setState(() => _updatingLifecycle = true);
    final group = widget.order;
    final now = DateTime.now();

    // Group level action: apply to all items in group
    for (final order in group.items) {
      await context.read<OrdersProvider>().updateOrderLifecycle(
        UpdateOrderLifecycleInput(
          id: order.id,
          status: action.targetStatus ?? order.status,
          startDate: action.kind == _QuickRowActionKind.start
              ? (order.startDate ?? now)
              : order.startDate,
          endDate: action.kind == _QuickRowActionKind.complete
              ? (order.endDate ?? now)
              : order.endDate,
        ),
      );
    }

    if (!mounted) {
      return;
    }
    setState(() => _updatingLifecycle = false);
    showAppSnack(
      SnackBar(content: Text('${action.label} applied to ${group.orderNo}.')),
    );
  }

  Color _rowEdgeTint(OrderStatus status, _OrderUrgency urgency) {
    if (urgency == _OrderUrgency.overdue) {
      return const Color(0x22D35A5A);
    }
    return switch (status) {
      OrderStatus.draft => SoftErpTheme.draftRowEdgeTint,
      OrderStatus.notStarted => SoftErpTheme.notStartedRowEdgeTint,
      OrderStatus.inProgress => SoftErpTheme.inProgressRowEdgeTint,
      OrderStatus.completed => SoftErpTheme.completedRowEdgeTint,
      OrderStatus.delayed => SoftErpTheme.delayedRowEdgeTint,
    };
  }

  Color _priorityMarkerColor(_OrderUrgency urgency) {
    return switch (urgency) {
      _OrderUrgency.overdue => SoftErpTheme.adapt(const Color(0xFFD15D5D)),
      _OrderUrgency.nearDue => SoftErpTheme.adapt(const Color(0xFFD08A2A)),
      _OrderUrgency.none => SoftErpTheme.adapt(const Color(0xFFCAD2E8)),
    };
  }

  _QuickRowAction _primaryQuickAction(OrderEntry order, _OrderUrgency urgency) {
    if (order.status == OrderStatus.completed) {
      return const _QuickRowAction(
        kind: _QuickRowActionKind.view,
        label: 'View',
      );
    }
    if (order.status == OrderStatus.draft) {
      return const _QuickRowAction(
        kind: _QuickRowActionKind.edit,
        label: 'Edit',
      );
    }
    if (order.status == OrderStatus.inProgress) {
      return const _QuickRowAction(
        kind: _QuickRowActionKind.complete,
        label: 'Mark Complete',
        targetStatus: OrderStatus.completed,
      );
    }
    if (order.status == OrderStatus.notStarted ||
        order.status == OrderStatus.delayed ||
        urgency == _OrderUrgency.overdue) {
      return const _QuickRowAction(
        kind: _QuickRowActionKind.start,
        label: 'Start',
        targetStatus: OrderStatus.inProgress,
      );
    }
    return const _QuickRowAction(kind: _QuickRowActionKind.view, label: 'View');
  }

  String _formatDate(DateTime? value) {
    if (value == null) {
      return '—';
    }
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day-$month-${value.year}';
  }
}

Future<void> _handleDelete(BuildContext context, OrderGroup group) async {
  final hasWip =
      group.overallStatus != OrderStatus.notStarted &&
      group.overallStatus != OrderStatus.draft;

  if (hasWip) {
    final result = await showDialog<({String barcode, double qty})>(
      context: context,
      builder: (ctx) => const Dialog(child: _DissolutionDialog()),
    );
    if (result == null) return;

    if (context.mounted) {
      final summary = await context.read<OrdersProvider>().deleteOrder(
        group.items.first.id,
        wipBarcode: result.barcode,
        wipQty: result.qty,
      );
      if (summary != null && context.mounted) {
        _showDeletionSummary(context, summary, wasStarted: true);
      }
    }
  } else {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Order'),
        content: const Text(
          'Are you sure you want to delete this order? All allocated inputs will be returned to inventory.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: SoftErpTheme.adaptFill(Colors.red)),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true && context.mounted) {
      final summary = await context.read<OrdersProvider>().deleteOrder(
        group.items.first.id,
      );
      if (summary != null && context.mounted) {
        _showDeletionSummary(context, summary, wasStarted: false);
      }
    }
  }
}

void _showDeletionSummary(
  BuildContext context,
  List<OrderDeletionSummary> summary, {
  required bool wasStarted,
}) {
  showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Order Deleted & Inventory Recovered'),
      content: SizedBox(
        width: 450,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (summary.isEmpty)
              const Text(
                'No materials were recovered to inventory because no raw materials were consumed and no WIP was specified.',
              )
            else ...[
              const Text(
                'The following materials were recovered to inventory:',
              ),
              const SizedBox(height: 16),
              ...summary.map(
                (item) => Padding(
                  // ...
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        Icons.inventory_2_outlined,
                        size: 16,
                        color: SoftErpTheme.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: SmallBarcodePreview(value: item.barcode)),
                      Text(
                        '${item.qty} units',
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: SoftErpTheme.adaptFill(Colors.grey.shade100),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: SoftErpTheme.adaptFill(Colors.grey.shade300)),
                        ),
                        child: Text(
                          item.reason,
                          style: TextStyle(
                            fontSize: 10,
                            color: SoftErpTheme.adaptInk(Colors.grey),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

class _DissolutionDialog extends StatefulWidget {
  const _DissolutionDialog();
  @override
  State<_DissolutionDialog> createState() => _DissolutionDialogState();
}

class _DissolutionDialogState extends State<_DissolutionDialog> {
  final _qtyController = TextEditingController(text: '1');
  ItemDefinition? _selectedItem;

  @override
  Widget build(BuildContext context) {
    final itemsProvider = context.watch<ItemsProvider>();
    return Container(
      width: 450,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Order Dissolution',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          const Text(
            'This order has intermediate WIP. Please map the WIP to an inventory item to store it.',
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('WIP Item'),
              TextButton.icon(
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Create New Item'),
                onPressed: () async {
                  final created = await ItemsScreen.openEditor(context);
                  if (created != null) {
                    setState(() => _selectedItem = created);
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 4),
          DropdownButtonFormField<ItemDefinition>(
            value: _selectedItem,
            isExpanded: true,
            decoration: const InputDecoration(border: OutlineInputBorder()),
            items: itemsProvider.items
                .map((e) => DropdownMenuItem(value: e, child: Text(e.name)))
                .toList(),
            onChanged: (val) => setState(() => _selectedItem = val),
          ),
          const SizedBox(height: 16),
          const Text('WIP Quantity'),
          const SizedBox(height: 8),
          TextField(
            controller: _qtyController,
            decoration: const InputDecoration(border: OutlineInputBorder()),
          ),
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 12),
              ElevatedButton(
                onPressed: _selectedItem == null
                    ? null
                    : () {
                        final qty = double.tryParse(_qtyController.text) ?? 0;
                        Navigator.of(context).pop((
                          barcode: _selectedItem!.id.toString(),
                          qty: qty,
                        ));
                      },
                child: const Text('Dissolve'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _QuickRowActionKind { start, complete, view, edit }

class _QuickRowAction {
  const _QuickRowAction({
    required this.kind,
    required this.label,
    this.targetStatus,
  });

  final _QuickRowActionKind kind;
  final String label;
  final OrderStatus? targetStatus;
}

class _QuickHintButton extends StatelessWidget {
  const _QuickHintButton({
    required this.label,
    required this.onTap,
    this.emphasized = false,
    this.busy = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool emphasized;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: busy ? null : onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          constraints: const BoxConstraints(minHeight: 26),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: emphasized
                ? SoftErpTheme.adapt(const Color(0xFFEDF0FF))
                : SoftErpTheme.adapt(const Color(0xFFF6F7FC)),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: emphasized ? SoftErpTheme.adapt(const Color(0xFFC6CCF6)) : SoftErpTheme.border,
            ),
          ),
          child: busy
              ? SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: SoftErpTheme.accentDarkInk,
                  ),
                )
              : Text(
                  label,
                  style: TextStyle(
                    color: emphasized
                        ? SoftErpTheme.accentDarkInk
                        : SoftErpTheme.textSecondary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
        ),
      ),
    );
  }
}

class _InlineRowActions extends StatelessWidget {
  static void _dummyCallback() {}

  const _InlineRowActions({
    required this.hovered,
    required this.busy,
    required this.quickAction,
    required this.onQuickAction,
    required this.onView,
    required this.onEdit,
    required this.onDelete,
    required this.onChangeStatus,
    required this.onShowReport,
  });

  final bool hovered;
  final bool busy;
  final _QuickRowAction quickAction;
  final VoidCallback onQuickAction;
  final VoidCallback onView;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final ValueChanged<OrderStatus> onChangeStatus;
  final VoidCallback onShowReport;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final showQuick = hovered || busy;
        final maxWidth = constraints.maxWidth;
        final showBothQuick = showQuick && maxWidth >= 190;
        final showPrimaryOnly = showQuick && maxWidth >= 146 && !showBothQuick;

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showBothQuick || showPrimaryOnly)
              IgnorePointer(
                ignoring: !showQuick,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 160),
                  opacity: showQuick ? 1 : 0,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _QuickHintButton(
                        label: quickAction.label,
                        emphasized: true,
                        busy: busy,
                        onTap: onQuickAction,
                      ),
                      if (showBothQuick) ...[
                        const SizedBox(width: 6),
                        _QuickHintButton(label: 'View', onTap: onView),
                      ],
                      const SizedBox(width: 8),
                    ],
                  ),
                ),
              ),
            PopupMenuButton<String>(
              tooltip: 'More actions',
              offset: const Offset(0, 40),
              // The items were seven hand-built rows on default 48px tiles, so
              // icon gaps, label sizes and divider spacing all drifted. One
              // builder keeps every row on the same grid.
              constraints: const BoxConstraints(minWidth: 208, maxWidth: 240),
              padding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: SoftErpTheme.border),
              ),
              onSelected: (value) {
                if (value == 'view') onView();
                if (value == 'edit') onEdit();
                if (value == 'delete') onDelete();
                if (value == 'report') onShowReport();
                if (value == 'status_pending')
                  onChangeStatus(OrderStatus.notStarted);
                if (value == 'status_inprogress')
                  onChangeStatus(OrderStatus.inProgress);
                if (value == 'status_completed')
                  onChangeStatus(OrderStatus.completed);
              },
              itemBuilder: (context) => [
                if (ConfigService.instance.allowCustomOrderActions) ...[
                  _rowMenuItem(
                    value: 'status_pending',
                    icon: Icons.pending_actions_rounded,
                    label: 'Set Pending',
                  ),
                  _rowMenuItem(
                    value: 'status_inprogress',
                    icon: Icons.play_circle_outline_rounded,
                    label: 'Set In Progress',
                  ),
                  _rowMenuItem(
                    value: 'status_completed',
                    icon: Icons.check_circle_outline_rounded,
                    label: 'Set Completed',
                  ),
                  _rowMenuSeparator(),
                ],
                if (FeatureFlags.isEnabled(FeatureKeys.ordersShowReport))
                  _rowMenuItem(
                    value: 'report',
                    icon: Icons.receipt_long_outlined,
                    label: 'Show Report',
                  ),
                _rowMenuItem(
                  value: 'view',
                  icon: Icons.visibility_outlined,
                  label: 'View Details',
                ),
                _rowMenuItem(
                  value: 'edit',
                  icon: Icons.edit_outlined,
                  label: 'Edit Order',
                ),
                _rowMenuSeparator(),
                _rowMenuItem(
                  value: 'delete',
                  icon: Icons.delete_outline_rounded,
                  label: 'Delete Order',
                  isDestructive: true,
                ),
              ],
              child: const IgnorePointer(
                child: _RowActionButton(onTap: _dummyCallback),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// One row of the order actions menu. Fixed tile height, a fixed-width icon
/// column so every label starts on the same vertical line, and one type size —
/// the seven inline copies this replaced agreed on none of that.
PopupMenuItem<String> _rowMenuItem({
  required String value,
  required IconData icon,
  required String label,
  bool isDestructive = false,
}) {
  final tone = isDestructive
      ? SoftErpTheme.dangerText
      : SoftErpTheme.textPrimary;
  return PopupMenuItem<String>(
    value: value,
    height: 40,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    child: Row(
      children: [
        SizedBox(width: 22, child: Icon(icon, size: 17, color: tone)),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: tone,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}

/// A hairline between groups. PopupMenuDivider's default 16px height is what
/// opened those gaps between the status block and the rest.
PopupMenuEntry<String> _rowMenuSeparator() => const PopupMenuDivider(height: 9);

class _DataCell extends StatelessWidget {
  const _DataCell(
    this.text, {
    required this.width,
    this.style,
    this.overflow = TextOverflow.clip,
  });

  final String text;
  final double width;
  final TextStyle? style;
  final TextOverflow overflow;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.only(right: 16),
        child: Text(
          text,
          softWrap: false,
          maxLines: 1,
          overflow: overflow,
          style: TextStyle(
            color: SoftErpTheme.textPrimary,
            fontSize: 14,
          ).merge(style),
        ),
      ),
    );
  }
}

class _GroupedDataCell extends StatelessWidget {
  const _GroupedDataCell({
    required this.width,
    required this.primary,
    required this.secondary,
    this.primaryStyle,
    this.secondaryStyle,
  });

  final double width;
  final String primary;
  final String secondary;
  final TextStyle? primaryStyle;
  final TextStyle? secondaryStyle;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.only(right: 18),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              primary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: SoftErpTheme.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ).merge(primaryStyle),
            ),
            const SizedBox(height: 4),
            Text(
              secondary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: SoftErpTheme.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ).merge(secondaryStyle),
            ),
          ],
        ),
      ),
    );
  }
}

class _DueDateCell extends StatelessWidget {
  const _DueDateCell({
    required this.orderId,
    required this.value,
    required this.width,
    required this.urgency,
  });

  final int orderId;
  final DateTime? value;
  final double width;
  final _OrderUrgency urgency;

  @override
  Widget build(BuildContext context) {
    final urgencyColor = switch (urgency) {
      _OrderUrgency.none => SoftErpTheme.textSecondary,
      _OrderUrgency.nearDue => SoftErpTheme.adapt(const Color(0xFFB37310)),
      _OrderUrgency.overdue => SoftErpTheme.adapt(const Color(0xFFC76565)),
    };
    final keySuffix = switch (urgency) {
      _OrderUrgency.none => 'none',
      _OrderUrgency.nearDue => 'near',
      _OrderUrgency.overdue => 'overdue',
    };

    return SizedBox(
      width: width,
      child: Row(
        children: [
          if (urgency != _OrderUrgency.none)
            Container(
              key: ValueKey<String>('orders-row-urgency-$keySuffix-$orderId'),
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: urgencyColor,
                shape: BoxShape.circle,
              ),
            ),
          if (urgency != _OrderUrgency.none) const SizedBox(width: 7),
          Expanded(
            child: Text(
              _formatDate(value),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: urgency == _OrderUrgency.none
                    ? SoftErpTheme.textSecondary
                    : urgencyColor,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime? entry) {
    if (entry == null) {
      return '—';
    }
    final day = entry.day.toString().padLeft(2, '0');
    final month = entry.month.toString().padLeft(2, '0');
    return '$day-$month-${entry.year}';
  }
}

class _RowActionButton extends StatefulWidget {
  const _RowActionButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_RowActionButton> createState() => _RowActionButtonState();
}

class _RowActionButtonState extends State<_RowActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: _hovered
                ? SoftErpTheme.adapt(const Color(0xFFEAEFFF))
                : SoftErpTheme.cardSurfaceAlt,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: SoftErpTheme.border),
            boxShadow: _hovered
                ? const [
                    BoxShadow(
                      color: Color(0x12000000),
                      blurRadius: 10,
                      offset: Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Icon(
            Icons.more_horiz_rounded,
            size: 18,
            color: _hovered
                ? SoftErpTheme.accentDarkInk
                : SoftErpTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});

  final OrderStatus status;

  Color _colorFromHex(String hexColor) {
    hexColor = hexColor.toUpperCase().replaceAll("#", "");
    if (hexColor.length == 6) {
      hexColor = "FF" + hexColor;
    }
    return Color(int.parse(hexColor, radix: 16));
  }

  @override
  Widget build(BuildContext context) {
    final colors = ConfigService.instance.ordersStatusColors;

    // Default fallback schemes
    ({Color bg, Color border, Color text}) scheme;

    switch (status) {
      case OrderStatus.draft:
        scheme = (
          bg: SoftErpTheme.adaptFill(const Color(0xFFF1EEF8)),
          border: const Color(0x00FFFFFF),
          text: SoftErpTheme.adaptInk(const Color(0xFF6D5E8C)),
        );
        break;
      case OrderStatus.notStarted:
        final hex = colors['pending'] ?? "#FFA500";
        final c = _colorFromHex(hex);
        scheme = (
          bg: c.withValues(alpha: 0.15),
          border: const Color(0x00FFFFFF),
          // Configured on the server for a light page; lightened in dark.
          text: SoftErpTheme.adaptInk(c),
        );
        break;
      case OrderStatus.inProgress:
        final hex = colors['in_progress'] ?? "#1E90FF";
        final c = _colorFromHex(hex);
        scheme = (
          bg: c.withValues(alpha: 0.15),
          border: const Color(0x00FFFFFF),
          // Configured on the server for a light page; lightened in dark.
          text: SoftErpTheme.adaptInk(c),
        );
        break;
      case OrderStatus.completed:
        final hex = colors['completed'] ?? "#32CD32";
        final c = _colorFromHex(hex);
        scheme = (
          bg: c.withValues(alpha: 0.15),
          border: const Color(0x00FFFFFF),
          // Configured on the server for a light page; lightened in dark.
          text: SoftErpTheme.adaptInk(c),
        );
        break;
      case OrderStatus.delayed:
        scheme = (
          bg: SoftErpTheme.dangerBg,
          border: const Color(0x00FFFFFF),
          text: SoftErpTheme.dangerText,
        );
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
      decoration: BoxDecoration(
        color: scheme.bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: scheme.border, width: 0.5),
      ),
      child: Text(
        status.label,
        style: TextStyle(
          color: scheme.text,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _OrdersTableMetrics {
  static const double leftPadding = 34;
  static const double rightPadding = 20;
  static const double prioritySlotWidth = 14;
  static const double orderDateGroupWidth = 232;
  static const double partyItemGroupWidth = 352;
  static const double poWidth = 204;
  static const double quantityWidth = 146;
  static const double startDateWidth = 136;
  static const double endDateWidth = 136;
  static const double statusWidth = 140;
  static const double actionsWidth = 188;

  static const double totalWidth =
      leftPadding +
      rightPadding +
      prioritySlotWidth +
      orderDateGroupWidth +
      partyItemGroupWidth +
      poWidth +
      quantityWidth +
      startDateWidth +
      endDateWidth +
      statusWidth +
      actionsWidth;
}

class _OrdersTableLayout {
  const _OrdersTableLayout({
    required this.orderDateGroupWidth,
    required this.partyItemGroupWidth,
    required this.poWidth,
    required this.quantityWidth,
    required this.startDateWidth,
    required this.endDateWidth,
    required this.statusWidth,
    required this.actionsWidth,
  });

  final double orderDateGroupWidth;
  final double partyItemGroupWidth;
  final double poWidth;
  final double quantityWidth;
  final double startDateWidth;
  final double endDateWidth;
  final double statusWidth;
  final double actionsWidth;

  static _OrdersTableLayout fromContainerWidth(double containerWidth) {
    final contentWidth =
        (containerWidth -
                _OrdersTableMetrics.leftPadding -
                _OrdersTableMetrics.rightPadding -
                16)
            .clamp(0.0, double.infinity);
    final baseContentWidth =
        _OrdersTableMetrics.totalWidth -
        _OrdersTableMetrics.leftPadding -
        _OrdersTableMetrics.rightPadding;
    final scale = baseContentWidth == 0 ? 1.0 : contentWidth / baseContentWidth;

    return _OrdersTableLayout(
      orderDateGroupWidth: _OrdersTableMetrics.orderDateGroupWidth * scale,
      partyItemGroupWidth: _OrdersTableMetrics.partyItemGroupWidth * scale,
      poWidth: _OrdersTableMetrics.poWidth * scale,
      quantityWidth: _OrdersTableMetrics.quantityWidth * scale,
      startDateWidth: _OrdersTableMetrics.startDateWidth * scale,
      endDateWidth: _OrdersTableMetrics.endDateWidth * scale,
      statusWidth: _OrdersTableMetrics.statusWidth * scale,
      actionsWidth: _OrdersTableMetrics.actionsWidth * scale,
    );
  }
}

class _OrderEditorSheet extends StatefulWidget {
  const _OrderEditorSheet({this.initialOrderGroup, this.fromFile});

  final OrderGroup? initialOrderGroup;

  /// A new order whose part is the customer's files (CNC); null: lines
  /// picked from the items master.
  final CncOrderSetup? fromFile;

  @override
  State<_OrderEditorSheet> createState() => _OrderEditorSheetState();
}

class _OrderEditorSheetState extends State<_OrderEditorSheet> {
  /// Whether the next thing added to this order is a set rather than an item.
  /// Both end up as order lines — this only chooses how the next one is built.
  bool _setMode = false;

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _orderNoController;
  late final TextEditingController _poNumberController;
  late final TextEditingController _startDateController;
  late final TextEditingController _endDateController;

  int? _selectedClientId;
  int? _selectedSubContractorId;
  String? _selectedSubContractorName;
  late final List<_OrderLineDraft> _lines;
  bool _itemWiseCompletionDate = true;
  DateTime? _startDate;
  DateTime? _endDate;
  String? _orderCompletionError;
  bool _showUploadPanel = false;
  bool _renderUploadPanel = false;
  final PoDocumentCache _poCache = PoDocumentCache();
  final List<_PendingPoDocument> _poDocuments = <_PendingPoDocument>[];
  List<CachedPoFile> _recentPoFiles = const <CachedPoFile>[];
  bool _isUploadingPoDocuments = false;
  bool _isSaving = false;

  /// The parts of an order taken in from the customer's files.
  CncOrderDraft? _cncDraft;

  @override
  void initState() {
    super.initState();
    if (widget.fromFile != null) {
      _cncDraft = CncOrderDraft();
      // The order's completion date stands for every part.
      _itemWiseCompletionDate = false;
    }
    final group = widget.initialOrderGroup;
    _orderNoController = TextEditingController(text: group?.orderNo ?? '');
    _poNumberController = TextEditingController(text: group?.poNumber ?? '');
    _selectedClientId = group?.clientId;
    _selectedSubContractorId = group?.subContractorId;
    _startDate = group?.items.first.startDate ?? DateTime.now();
    _startDateController = TextEditingController(
      text: _formatDate(_startDate!),
    );
    _endDate = group?.items.first.endDate;
    _endDateController = TextEditingController(
      text: _endDate != null ? _formatDate(_endDate!) : '',
    );
    // Double-space restores the auto/obvious value the field opened with.
    attachDoubleSpaceRestore(_orderNoController);
    attachDoubleSpaceRestore(_endDateController);

    if (group != null && group.items.isNotEmpty) {
      _lines = group.items.map((item) {
        final draft = _OrderLineDraft(id: item.id);
        draft.selectedItemId = item.itemId;
        draft.selectedVariationValueNodeIds = item.variationPathNodeIds;
        draft.selectedVariationLeafId = item.variationLeafNodeId;
        draft.customVariationValues = item.customVariationValues.map(
          (k, v) => MapEntry(int.parse(k), v),
        );
        draft.selectedUnitId = item.unitId;
        draft.sourceSetId = item.sourceSetId;
        draft.sourceSetName = item.sourceSetName;
        draft.sourceSetMultiplier = item.sourceSetMultiplier;
        draft.quantityController.text = item.quantity.toString();
        draft.clientCodeController.text = item.clientCode;
        return draft;
      }).toList();
    } else {
      _lines = <_OrderLineDraft>[
        _OrderLineDraft(id: DateTime.now().microsecondsSinceEpoch),
      ];
    }
    _loadRecentPoFiles();
  }

  @override
  void dispose() {
    _orderNoController.dispose();
    _poNumberController.dispose();
    _startDateController.dispose();
    _endDateController.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    _cncDraft?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clients = context
        .watch<ClientsProvider>()
        .clients
        .where((client) => !client.isArchived)
        .toList(growable: false);
    final items = context
        .watch<ItemsProvider>()
        .items
        .where((item) => !item.isArchived)
        .toList(growable: false);
    final units = context.watch<UnitsProvider>().activeUnits;
    final ordersProvider = context.watch<OrdersProvider>();
    final fromFile = widget.fromFile;
    final canSubmit = fromFile != null
        ? clients.isNotEmpty
        : clients.isNotEmpty && items.isNotEmpty && units.isNotEmpty;
    final canUseFooterActions = canSubmit && !_isUploadingPoDocuments;

    return CallbackShortcuts(
      bindings: _submitShortcutBindings(() {
        if (canSubmit) {
          _submit(context, clients, items);
        } else {
          showGlobalToast(
            fromFile != null
                ? 'Add a client before creating an order.'
                : 'Add a client, an item, and a unit before creating an order.',
            kind: AppToastKind.warning,
          );
        }
      }),
      // The dialog opens with no field focused; without a focused descendant
      // CallbackShortcuts never sees Ctrl+Enter. This anchor holds focus so the
      // shortcut works immediately (skipTraversal keeps it out of Tab order).
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: Form(
            key: _formKey,
            child: ErpFormScaffold(
              title: 'Create New Order',
              bodyScrollable: false,
              bodyPadding: const EdgeInsets.fromLTRB(36, 18, 36, 22),
              errorBanner:
                  ordersProvider.errorMessage != null &&
                      !ordersProvider.isSaving
                  ? ErpFormMessageBanner(
                      message: ordersProvider.errorMessage!,
                      isError: true,
                    )
                  : null,
              headerActions: Builder(
                builder: (context) {
                  final compactActions =
                      MediaQuery.of(context).size.width < 1280;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _OrderHeaderActionButton(
                        icon: Icons.print_outlined,
                        label: 'Print',
                        compact: compactActions,
                        onTap: _handlePrintOrder,
                      ),
                      const SizedBox(width: 8),
                      _OrderHeaderActionButton(
                        icon: Icons.upload_file_outlined,
                        label: 'Upload PO',
                        compact: compactActions,
                        isActive: _showUploadPanel,
                        onTap: _toggleUploadPanel,
                      ),
                    ],
                  );
                },
              ),
              body: !canSubmit
                  ? _DependencyMessage(
                      hasClients: clients.isNotEmpty,
                      hasItems: fromFile != null || items.isNotEmpty,
                      hasUnits: fromFile != null || units.isNotEmpty,
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final isCompact = constraints.maxWidth < 720;
                        final detailsPanel = _buildOrderDetailsPanel(
                          context,
                          clients,
                        );
                        final itemsPanel = fromFile != null
                            ? _OrderEditorPanel(
                                child: SizedBox(
                                  height: isCompact ? 760 : null,
                                  child: CncOrderPartPanel(
                                    setup: fromFile,
                                    draft: _cncDraft!,
                                  ),
                                ),
                              )
                            : _buildOrderItemsPanel(
                                context,
                                items,
                                isCompact: isCompact,
                              );
                        final uploadPanel = _OrderUploadPanel(
                          onClose: _toggleUploadPanel,
                          onAddDocument: _handleAddDocument,
                          documents: _poDocuments,
                          recentFiles: _recentPoFiles,
                          onRemoveDocument: _removePoDocument,
                          onRetryDocument: _retryPoDocument,
                          onUseRecentFile: _addCachedPoFile,
                        );
                        final canShowUploadColumn =
                            _renderUploadPanel && constraints.maxWidth >= 980;
                        final showStackedUploadPanel =
                            _renderUploadPanel &&
                            !isCompact &&
                            !canShowUploadColumn;
                        if (isCompact) {
                          return SingleChildScrollView(
                            child: Column(
                              children: [
                                detailsPanel,
                                const SizedBox(height: 10),
                                itemsPanel,
                                if (_renderUploadPanel) ...[
                                  const SizedBox(height: 10),
                                  uploadPanel,
                                ],
                              ],
                            ),
                          );
                        }
                        if (showStackedUploadPanel) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(flex: 4, child: detailsPanel),
                                    const SizedBox(width: 14),
                                    Expanded(flex: 9, child: itemsPanel),
                                  ],
                                ),
                              ),
                              _AnimatedOrderStackedUploadSlot(
                                visible: _showUploadPanel,
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 14),
                                  child: uploadPanel,
                                ),
                              ),
                            ],
                          );
                        }
                        return _AnimatedOrderEditorColumns(
                          showUploadPanel: _showUploadPanel,
                          renderUploadPanel: _renderUploadPanel,
                          detailsPanel: detailsPanel,
                          itemsPanel: itemsPanel,
                          uploadPanel: uploadPanel,
                        );
                      },
                    ),
              footer: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  FocusTraversalOrder(
                    order: const NumericFocusOrder(9000),
                    child: _OrderEditorFooterButton(
                      label: 'Cancel',
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FocusTraversalOrder(
                    order: const NumericFocusOrder(9001),
                    child: _OrderEditorFooterButton(
                      key: const ValueKey<String>('orders-editor-save-draft'),
                      label: 'Save Draft',
                      isLoading: _isSaving,
                      onPressed: canUseFooterActions
                          ? () => _submit(
                              context,
                              clients,
                              items,
                              statusOverride: OrderStatus.draft,
                              successMessage: 'Draft saved successfully.',
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(width: 10),
                  FocusTraversalOrder(
                    order: const NumericFocusOrder(9002),
                    child: _OrderEditorFooterButton(
                      key: const ValueKey<String>('orders-editor-create-order'),
                      label: 'Save',
                      isPrimary: true,
                      isLoading: _isSaving,
                      onPressed: canUseFooterActions
                          ? () => _submit(context, clients, items)
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _toggleUploadPanel() {
    if (_showUploadPanel) {
      setState(() {
        _showUploadPanel = false;
      });
      Future<void>.delayed(const Duration(milliseconds: 860), () {
        if (!mounted || _showUploadPanel) {
          return;
        }
        setState(() {
          _renderUploadPanel = false;
        });
      });
      return;
    }
    setState(() {
      _renderUploadPanel = true;
      _showUploadPanel = true;
    });
  }

  void _handlePrintOrder() {
    showAppSnack(const SnackBar(content: Text('Print order coming soon')));
  }

  Future<void> _loadRecentPoFiles() async {
    final files = await _poCache.recentFiles();
    if (!mounted) {
      return;
    }
    setState(() {
      _recentPoFiles = files;
    });
  }

  Future<void> _handleAddDocument() async {
    try {
      final files = await openFiles(
        acceptedTypeGroups: const <XTypeGroup>[
          XTypeGroup(
            label: 'Purchase order documents',
            extensions: <String>['pdf', 'png', 'jpg', 'jpeg'],
            mimeTypes: <String>['application/pdf', 'image/png', 'image/jpeg'],
          ),
        ],
      );
      for (final file in files) {
        final cached = await _poCache.cachePickedFile(file);
        _addCachedPoFile(cached);
      }
      await _loadRecentPoFiles();
    } catch (error) {
      if (!mounted) {
        return;
      }
      showAppSnack(SnackBar(content: Text(error.toString())));
    }
  }

  void _addCachedPoFile(CachedPoFile file) {
    if (_poDocuments.any((document) => document.sha256 == file.sha256)) {
      showAppSnack(
        const SnackBar(content: Text('This PO is already selected.')),
      );
      return;
    }
    setState(() {
      _poDocuments.add(_PendingPoDocument.fromCachedFile(file));
      _renderUploadPanel = true;
      _showUploadPanel = true;
    });
  }

  void _removePoDocument(_PendingPoDocument document) {
    setState(() {
      _poDocuments.remove(document);
    });
  }

  Future<void> _retryPoDocument(_PendingPoDocument document) async {
    await _ensurePoDocumentsUploaded(only: document);
  }

  Future<List<int>?> _ensurePoDocumentsUploaded({
    _PendingPoDocument? only,
  }) async {
    final provider = context.read<OrdersProvider>();
    final targets = only == null ? _poDocuments : <_PendingPoDocument>[only];
    final ids = <int>[];
    setState(() {
      _isUploadingPoDocuments = true;
    });
    try {
      final engine = OutboxSession.instance.engine;
      for (final document in targets) {
        if (document.documentId != null) {
          ids.add(document.documentId!);
          continue;
        }
        setState(() {
          document.status = PoUploadStatus.uploading;
          document.errorMessage = null;
        });
        if (engine != null) {
          final bytes = await _poCache.readBytes(document.cachedFile);
          final queuedId = await PoUploadStep.queue(
            engine,
            bytes: Uint8List.fromList(bytes),
            fileName: document.fileName,
            contentType: document.contentType,
            fileSha256: document.sha256,
          );
          setState(() {
            document.status = PoUploadStatus.uploaded;
            document.documentId = queuedId;
            document.uploadedAt = DateTime.now();
          });
          ids.add(queuedId);
          continue;
        }
        final intent = await provider.createPoUploadIntent(
          PoUploadIntentInput(
            fileName: document.fileName,
            contentType: document.contentType,
            sizeBytes: document.sizeBytes,
            sha256: document.sha256,
          ),
        );
        PoDocumentEntry uploadedDocument;
        if (intent.document != null) {
          uploadedDocument = intent.document!;
        } else {
          final upload = intent.upload;
          if (upload == null) {
            throw Exception('Upload target was not returned.');
          }
          if (upload.uploadUrl.host != 'mock.local') {
            final bytes = await _poCache.readBytes(document.cachedFile);
            final response = await http.put(
              upload.uploadUrl,
              headers: upload.headers,
              body: bytes,
            );
            if (response.statusCode < 200 || response.statusCode >= 300) {
              throw Exception(
                'PO upload failed with status ${response.statusCode}.',
              );
            }
          }
          uploadedDocument = await provider.completePoUpload(
            CompletePoUploadInput(
              uploadSessionId: upload.uploadSessionId,
              objectKey: upload.objectKey,
            ),
          );
        }
        setState(() {
          document.status = PoUploadStatus.uploaded;
          document.documentId = uploadedDocument.id;
          document.uploadedAt = uploadedDocument.uploadedAt ?? DateTime.now();
        });
        ids.add(uploadedDocument.id);
      }
      return _poDocuments
          .map((document) => document.documentId)
          .whereType<int>()
          .toSet()
          .toList(growable: false);
    } catch (error) {
      setState(() {
        for (final document in targets.where(
          (document) => document.status == PoUploadStatus.uploading,
        )) {
          document.status = PoUploadStatus.failed;
          document.errorMessage = error.toString();
        }
      });
      if (!mounted) {
        return null;
      }
      showAppSnack(SnackBar(content: Text('PO upload failed: $error')));
      return null;
    } finally {
      if (mounted) {
        setState(() {
          _isUploadingPoDocuments = false;
        });
      }
    }
  }

  Widget _buildOrderDetailsPanel(
    BuildContext context,
    List<ClientDefinition> clients,
  ) {
    return _OrderEditorPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FocusTraversalOrder(
            order: const NumericFocusOrder(1),
            child: _OrderEditorField(
              label: 'Order Code',
              child: TextFormField(
                key: const ValueKey<String>('orders-editor-order-no-field'),
                controller: _orderNoController,
                decoration: _inputDecoration(
                  hintText: 'Leave empty to auto-generate',
                  suffixIcon: Icons.edit_outlined,
                ),
                textInputAction: TextInputAction.next,
              ),
            ),
          ),
          const SizedBox(height: 28),
          FocusTraversalOrder(
            order: const NumericFocusOrder(2),
            child: _OrderEditorField(
              label: 'Client Name',
              child: SearchableSelectField<int>(
                key: const ValueKey<String>('orders-editor-client-field'),
                tapTargetKey: const ValueKey<String>(
                  'orders-editor-client-field',
                ),
                value: _selectedClientId,
                decoration: _inputDecoration(hintText: 'Select'),
                dialogTitle: 'Client',
                searchHintText: 'Search client',
                options: clients
                    .map(
                      (client) => SearchableSelectOption<int>(
                        value: client.id,
                        label: client.displayLabel,
                      ),
                    )
                    .toList(growable: false),
                onCreateOption: (query) =>
                    _quickCreateClient(context, name: query),
                onChanged: (value) {
                  setState(() {
                    _selectedClientId = value;
                    for (final line in _lines) {
                      _tryAutoFillClientCode(line);
                    }
                  });
                },
                validator: (value) {
                  if (value == null) {
                    return 'Select a client.';
                  }
                  return null;
                },
              ),
            ),
          ),
          if (_selectedClientId != null)
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 20),
              child: GestureDetector(
                onTap: () async {
                  final clients = context.read<ClientsProvider>().clients;
                  final client = clients.firstWhere(
                    (c) => c.id == _selectedClientId,
                  );
                  final sub = await SubContractorsSheet.show(context, client);
                  if (sub != null) {
                    setState(() {
                      _selectedSubContractorId = sub.id;
                      _selectedSubContractorName = sub.name;
                    });
                  }
                },
                child: Text(
                  _selectedSubContractorId == null
                      ? '+ Add sub-contractor'
                      : _selectedSubContractorName != null
                      ? 'Sub-contractor: $_selectedSubContractorName (Tap to change)'
                      : '1 sub-contractor chosen (Tap to change)',
                  style: TextStyle(
                    color: SoftErpTheme.adaptInk(const Color(0xFF3B82F6)),
                    decoration: TextDecoration.underline,
                    fontSize: 14,
                  ),
                ),
              ),
            )
          else
            const SizedBox(height: 28),
          FocusTraversalOrder(
            order: const NumericFocusOrder(3),
            child: _OrderEditorField(
              label: 'Purchase Order No.',
              child: TextFormField(
                key: const ValueKey<String>('orders-editor-po-number-field'),
                controller: _poNumberController,
                decoration: _inputDecoration(hintText: 'PO-123'),
                textInputAction: TextInputAction.next,
              ),
            ),
          ),
          const SizedBox(height: 28),
          FocusTraversalOrder(
            order: const NumericFocusOrder(4),
            child: _DateField(
              key: const ValueKey<String>('orders-editor-start-date-field'),
              label: 'Start Date',
              controller: _startDateController,
              onTap: () => _pickDate(
                context,
                initial: _startDate ?? DateTime.now(),
                onSelected: (value) {
                  setState(() {
                    _startDate = value;
                    _startDateController.text = _formatDate(value);
                    _clearCompletionErrors();
                  });
                },
              ),
            ),
          ),
          const SizedBox(height: 28),
          FocusTraversalOrder(
            order: const NumericFocusOrder(6),
            child: _OrderEditorField(
              label: 'Order Completion Date',
              child: TextFormField(
                key: const ValueKey<String>('orders-editor-end-date-field'),
                controller: _endDateController,
                onFieldSubmitted: (_) => _normalizeOrderCompletionDate(),
                onTapOutside: (_) => _normalizeOrderCompletionDate(),
                readOnly: _itemWiseCompletionDate,
                enabled: !_itemWiseCompletionDate,
                decoration: _inputDecoration(
                  hintText: '25 - 05 - 2026',
                  errorText: _orderCompletionError,
                  suffixIcon: Icons.calendar_today_outlined,
                  onSuffixTap: _itemWiseCompletionDate
                      ? null
                      : () => _pickDate(
                          context,
                          initial: _endDate ?? _startDate ?? DateTime.now(),
                          onSelected: (value) {
                            setState(() {
                              _endDate = value;
                              _endDateController.text = _formatDate(value);
                              _orderCompletionError = null;
                              _syncLineCompletionDates(value);
                            });
                          },
                        ),
                ),
              ),
            ),
          ),
          if (widget.fromFile == null) ...[
          const SizedBox(height: 22),
          FocusTraversalOrder(
            order: const NumericFocusOrder(5),
            child: _ItemWiseCompletionToggle(
              value: _itemWiseCompletionDate,
              onChanged: (value) {
                setState(() {
                  _itemWiseCompletionDate = value ?? false;
                  if (_itemWiseCompletionDate) {
                    _orderCompletionError = null;
                    _recalculateOrderCompletionFromLines();
                  } else {
                    // BUG-07: Always clear per-line errors when switching to
                    // order-level date mode, even if no end date is set.
                    _clearCompletionErrors();
                    if (_endDate != null) {
                      _syncLineCompletionDates(_endDate);
                    }
                  }
                });
              },
            ),
          ),
          ],
        ],
      ),
    );
  }

  Widget _buildOrderItemsPanel(
    BuildContext context,
    List<ItemDefinition> items, {
    required bool isCompact,
  }) {
    return _OrderEditorPanel(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final hasBoundedHeight = constraints.maxHeight.isFinite;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _setMode ? 'Order Sets' : 'Order Items',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: SoftErpTheme.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  // Sets and items both end up as order lines; this only
                  // decides which way the next one is added.
                  _OrderModeToggle(
                    setMode: _setMode,
                    onChanged: (value) => setState(() => _setMode = value),
                  ),
                  const SizedBox(width: 10),
                  _OrderItemsCountBadge(count: _lines.length),
                ],
              ),
              const SizedBox(height: 10),
              if (!isCompact) ...[
                _OrderItemsHeader(showCompletionDate: _itemWiseCompletionDate),
                const SizedBox(height: 20),
              ],
              if (hasBoundedHeight && !isCompact)
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 12),
                    children: [
                      for (var index = 0; index < _lines.length; index++) ...[
                        _buildDesktopOrderItemSection(context, items, index),
                        if (index != _lines.length - 1)
                          const SizedBox(height: 14),
                      ],
                    ],
                  ),
                )
              else
                Column(
                  children: [
                    for (var index = 0; index < _lines.length; index++) ...[
                      if (isCompact)
                        _buildCompactOrderItemSection(context, items, index)
                      else
                        _buildDesktopOrderItemSection(context, items, index),
                      if (index != _lines.length - 1)
                        SizedBox(height: isCompact ? 18 : 14),
                    ],
                  ],
                ),
              const SizedBox(height: 10),
              FocusTraversalOrder(
                order: const NumericFocusOrder(8000),
                child: _AddOrderItemButton(
                  label: _setMode ? 'Add Set' : 'Add More Items',
                  icon: _setMode
                      ? Icons.inventory_2_outlined
                      : Icons.add_rounded,
                  onPressed: _setMode
                      ? () => _addLinesFromSet(context)
                      : _addLine,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCompactOrderItemSection(
    BuildContext context,
    List<ItemDefinition> items,
    int index,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _OrderEditorField(
          label: 'Item',
          child: _buildItemSelectForLine(items, index),
        ),
        const SizedBox(height: 10),
        _OrderEditorField(
          label: 'Client Code',
          child: _buildClientCodeFieldForLine(index),
        ),
        const SizedBox(height: 10),
        _OrderEditorField(
          label: 'Quantity',
          child: _buildQuantityFieldForLine(index),
        ),
        const SizedBox(height: 10),
        _OrderEditorField(
          label: 'Unit',
          child: _buildUnitFieldForLine(items, index),
        ),
        if (_itemWiseCompletionDate) ...[
          const SizedBox(height: 10),
          _OrderEditorField(
            label: 'Completion Date',
            child: _buildCompletionDateFieldForLine(context, index),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton.icon(
              onPressed: () => _showGlobalItemHistoryDialog(index),
              icon: const Icon(Icons.history_rounded, size: 18),
              label: const Text('History'),
              style: TextButton.styleFrom(foregroundColor: SoftErpTheme.accentInk),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () => _duplicateLine(index),
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Duplicate'),
              style: TextButton.styleFrom(
                foregroundColor: SoftErpTheme.textSecondary,
              ),
            ),
            if (index > 0) ...[
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: () => _removeLine(index),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Remove item'),
                style: TextButton.styleFrom(
                  foregroundColor: SoftErpTheme.dangerText,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildDesktopOrderItemSection(
    BuildContext context,
    List<ItemDefinition> items,
    int index,
  ) {
    // A row still asking for a set has nothing to put in the per-item columns:
    // the set decides its members' quantities and units, and the picker asks
    // for the multiplier. Show them inert rather than inviting input that the
    // expansion is about to overwrite.
    final awaitingSet = _setMode && _lines[index].selectedItemId == null;
    return _OrderItemsRow(
      itemField: _buildItemSelectForLine(items, index),
      clientCodeField: awaitingSet
          ? const _InertCell()
          : _buildClientCodeFieldForLine(index),
      quantityField: awaitingSet
          ? const _InertCell()
          : _buildQuantityFieldForLine(index),
      unitField: awaitingSet
          ? const _InertCell()
          : _buildUnitFieldForLine(items, index),
      completionDateField: _itemWiseCompletionDate
          ? _buildCompletionDateFieldForLine(context, index)
          : null,
      onHistory: () => _showGlobalItemHistoryDialog(index),
      onDuplicate: () => _duplicateLine(index),
      onDelete: index == 0 ? null : () => _removeLine(index),
    );
  }

  /// Tab-traversal order for a line field. Lines start after the details
  /// panel (orders 1-6) and each line owns a block of 10 slots.
  FocusOrder _lineFocusOrder(int index, int slot) =>
      NumericFocusOrder(10.0 + index * 10 + slot);

  /// Whether the group-scoped item picker (Enhancement 1) is active for this
  /// build. Behind the catalog/inventory enhancement flag so clients without it
  /// keep the original single-field item picker.
  bool get _groupScopedItemPickerEnabled =>
      FeatureFlags.isEnabled(FeatureKeys.catalogInventoryEnhancements);

  /// Items visible for [groupId]: those whose primary (hierarchical) group is
  /// the selected group or any of its descendants. `null` returns the full
  /// list. Designed to be extended for combination-group membership.
  List<ItemDefinition> _itemsForGroupFilter(
    List<ItemDefinition> items,
    int? groupId,
  ) {
    if (groupId == null) {
      return items;
    }
    final groupsProvider = context.read<GroupsProvider>();
    final allowedGroupIds = <int>{
      groupId,
      ...groupsProvider.descendantIdsOf(groupId),
    };
    return items
        .where(
          (item) =>
              allowedGroupIds.contains(item.groupId) ||
              item.combinationGroupIds.any(allowedGroupIds.contains),
        )
        .toList(growable: false);
  }

  Widget _buildItemSelectForLine(List<ItemDefinition> items, int index) {
    final line = _lines[index];
    // In Sets mode a row that has not been filled in yet asks for a set, not
    // for a group and an item. Leaving the item pickers up would offer the one
    // thing the mode says you are not doing. Once a set is chosen it expands
    // into ordinary item rows, which keep their own pickers.
    if (_setMode && line.selectedItemId == null) {
      return _buildSetSelectForLine(index);
    }
    final selectedItem = _selectedItemForLine(items, line.selectedItemId);
    final hasVariations =
        selectedItem != null && selectedItem.topLevelProperties.isNotEmpty;

    Widget child = _buildItemAutocompleteForLine(items, index);

    if (hasVariations) {
      final label = _variationSelectionLabel(
        selectedItem,
        line.selectedVariationValueNodeIds,
        line.customVariationValues,
      );
      final displayLabel = label.isEmpty ? 'Select properties' : label;

      child = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          child,
          const SizedBox(height: 6),
          InkWell(
            onTap: () async {
              await _openVariationPathSelectorForLine(
                context,
                items: items,
                lineIndex: index,
              );
            },
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
              child: Text(
                displayLabel,
                style: TextStyle(
                  color: SoftErpTheme.accentInk,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
        ],
      );
    }

    // Once a set is expanded its members are ordinary rows, so without this
    // nothing on the order says these lines were ever one thing. The badge is
    // the snapshot talking, not a live lookup — it shows the set as it read
    // when the order was placed.
    if (line.sourceSetName.isNotEmpty) {
      child = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          child,
          const SizedBox(height: 6),
          _SourceSetBadge(
            name: line.sourceSetName,
            multiplier: line.sourceSetMultiplier,
          ),
        ],
      );
    }

    if (!_groupScopedItemPickerEnabled) {
      return child;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildGroupFilterForLine(items, index),
        const SizedBox(height: 8),
        child,
      ],
    );
  }

  /// Stands in for the group + item pickers on an unfilled row in Sets mode.
  /// Tapping opens the same picker the "Add Set" button uses; the chosen set
  /// replaces this row rather than being appended after it, so the empty row
  /// does not linger under the items it produced.
  Widget _buildSetSelectForLine(int index) {
    final line = _lines[index];
    final fieldKey = ValueKey<String>('orders-editor-set-field-${line.id}');
    return InkWell(
      key: fieldKey,
      onTap: () => _addLinesFromSet(context, replaceLineIndex: index),
      borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
      child: IgnorePointer(
        child: InputDecorator(
          decoration: _inputDecoration(hintText: 'Select Set'),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Select Set',
                  style: TextStyle(
                    color: SoftErpTheme.textSecondary,
                    fontSize: 14,
                  ),
                ),
              ),
              Icon(
                Icons.expand_more_rounded,
                size: 20,
                color: SoftErpTheme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Group selector shown above the item autocomplete. Selecting a group
  /// narrows the item list; clearing it reverts to the full list. Both
  /// hierarchical and combination groups are selectable.
  Widget _buildGroupFilterForLine(List<ItemDefinition> items, int index) {
    final line = _lines[index];
    final fieldKey = ValueKey<String>('orders-editor-group-filter-${line.id}');
    // Filtering, so every kind of group is fair game — but drawn from the same
    // picker as everywhere else, which is what makes the nesting visible here
    // and the wording for a combination group the same as in the item editor.
    return GroupPickerField(
      key: fieldKey,
      tapTargetKey: fieldKey,
      value: line.groupFilterId,
      scope: GroupPickerScope.all,
      decoration: _inputDecoration(hintText: 'All groups'),
      dialogTitle: 'Filter by group',
      nullOptionLabel: 'All groups',
      onChanged: (raw) {
        final value = raw;
        setState(() {
          line.groupFilterId = value;
          // Drop the current item if it no longer belongs to the filtered set.
          if (value != null && line.selectedItemId != null) {
            final visible = _itemsForGroupFilter(items, value);
            final stillVisible = visible.any(
              (item) => item.id == line.selectedItemId,
            );
            if (!stillVisible) {
              line.selectedItemId = null;
              _syncVariationSelectionForLine(line, null);
            }
          }
        });
      },
    );
  }

  Widget _buildItemAutocompleteForLine(List<ItemDefinition> items, int index) {
    final line = _lines[index];
    final groupsProvider = context.watch<GroupsProvider>();
    final visibleItems = _groupScopedItemPickerEnabled
        ? _itemsForGroupFilter(items, line.groupFilterId)
        : items;
    final fieldKey = index == 0
        ? const ValueKey<String>('orders-editor-item-field')
        : ValueKey<String>('orders-editor-item-field-${line.id}');
    return FocusTraversalOrder(
      order: _lineFocusOrder(index, 0),
      child: SearchableSelectField<int>(
        key: fieldKey,
        tapTargetKey: fieldKey,
        value: line.selectedItemId,
        decoration: _inputDecoration(hintText: 'Select Item'),
        dialogTitle: 'Item',
        searchHintText: 'Search item',
        options: visibleItems
            .map((item) {
              final primaryGroup =
                  groupsProvider.findById(item.groupId)?.name ??
                  'No primary group';
              final fullVariationName = item.displayName.isNotEmpty
                  ? item.displayName
                  : item.name;
              return SearchableSelectOption<int>(
                value: item.id,
                label: fullVariationName,
                searchText: '$fullVariationName $primaryGroup',
              );
            })
            .toList(growable: false),
        onCreateOption: (query) =>
            _quickCreateItemForLine(context, lineIndex: index, name: query),
        createOptionLabelBuilder: (query) => 'Create item "$query"',
        onChanged: (value) async {
          setState(() {
            line.selectedItemId = value;
            final latestItems = context.read<ItemsProvider>().items;
            final item = _selectedItemForLine(latestItems, value);
            _syncVariationSelectionForLine(line, item);
          });

          final latestItems = context.read<ItemsProvider>().items;
          final item = _selectedItemForLine(latestItems, value);
          if (item != null && item.topLevelProperties.isNotEmpty && mounted) {
            await _openVariationPathSelectorForLine(
              context,
              items: latestItems,
              lineIndex: index,
            );
          }
        },
        validator: (value) {
          if (value == null) {
            return 'Select an item.';
          }
          return null;
        },
      ),
    );
  }

  Widget _buildUnitFieldForLine(List<ItemDefinition> items, int index) {
    final line = _lines[index];
    final unitsProvider = context.watch<UnitsProvider>();
    final selectedItem = _selectedItemForLine(items, line.selectedItemId);
    final primaryUnit = unitsProvider.findById(selectedItem?.unitId);
    final familyBaseId = primaryUnit?.conversionBaseUnitId ?? primaryUnit?.id;
    final includedUnits = unitsProvider.includedUnitsFor(familyBaseId, 'sales');

    final options = _unitOptionsForItem(
      selectedItem,
      unitsProvider.activeUnits,
    );
    final addableUnits = _addableUnitsForItem(selectedItem, includedUnits);
    final value = _effectiveUnitIdForLine(line, selectedItem, options);
    final fieldKey = index == 0
        ? const ValueKey<String>('orders-editor-unit-field')
        : ValueKey<String>('orders-editor-unit-field-${line.id}');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FocusTraversalOrder(
          order: _lineFocusOrder(index, 3),
          child: SearchableSelectField<int>(
            key: fieldKey,
            tapTargetKey: fieldKey,
            value: value,
            decoration: _inputDecoration(
              hintText: selectedItem == null
                  ? 'Select item first'
                  : 'Select unit',
            ),
            dialogTitle: 'Unit',
            searchHintText: 'Search unit',
            emptyText: 'No units found in Master Data matching search',
            fieldEnabled: selectedItem != null,
            options: options
                .map(
                  (unit) => SearchableSelectOption<int>(
                    value: unit.id,
                    label: unit.displayLabel,
                    searchText:
                        '${unit.name} ${unit.symbol} ${unit.unitGroupName ?? ''}',
                  ),
                )
                .toList(growable: false),
            canCreateOption: (query, allOptions) {
              if (selectedItem == null || query.trim().isEmpty) return false;
              return true;
            },
            createOptionLabelBuilder: (query) {
              final match = _bestUnitMatch(query, addableUnits);
              if (match == null) return 'Create new unit "$query"';
              return 'Add conversion for "${match.displayLabel}"';
            },
            onCreateOption: (query) => _quickAddUnitConversionForLine(
              context,
              items: items,
              lineIndex: index,
              query: query,
            ),
            onChanged: (value) {
              setState(() {
                line.selectedUnitId = value;
              });
            },
            validator: (_) {
              if (selectedItem == null) {
                return 'Choose an item first, then select its unit.';
              }
              if (value == null) {
                return 'Choose the unit for this order line.';
              }
              return null;
            },
          ),
        ),
        if (selectedItem != null && addableUnits.isNotEmpty) ...[
          const SizedBox(height: 4),
          TextButton.icon(
            key: index == 0
                ? const ValueKey<String>('orders-editor-add-unit-conversion')
                : ValueKey<String>(
                    'orders-editor-add-unit-conversion-${line.id}',
                  ),
            onPressed: () => _quickAddUnitConversionForLine(
              context,
              items: items,
              lineIndex: index,
            ),
            icon: const Icon(Icons.add_rounded, size: 14),
            label: const Text('Add conversion'),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 24),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: SoftErpTheme.accentDarkInk,
              textStyle: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildQuantityFieldForLine(int index) {
    final line = _lines[index];
    return FocusTraversalOrder(
      order: _lineFocusOrder(index, 2),
      // Rebuilds on every keystroke so the tooltip reads back what was typed.
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: line.quantityController,
        builder: (context, value, _) {
          final parsed = parseQuantityShorthand(value.text);
          return Tooltip(
            message: quantityFieldTooltip(value.text),
            waitDuration: const Duration(milliseconds: 350),
            child: TextFormField(
              key: index == 0
                  ? const ValueKey<String>('orders-editor-quantity-field')
                  : ValueKey<String>('orders-editor-quantity-field-${line.id}'),
              controller: line.quantityController,
              keyboardType: TextInputType.text,
              // digitsOnly used to sit here, which blocked the very letters the
              // shorthand is made of. Restricted to what a quantity can
              // contain instead: digits, a decimal point, grouping commas and
              // the k / L / cr suffixes.
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.,kKlLcCrR ]')),
              ],
              textInputAction: TextInputAction.next,
              decoration: _inputDecoration(
                hintText: '1',
                // The grouped read-back sits under the field as well as in the
                // tooltip: on a dense row of lines, hovering each one to check
                // a zero count is exactly the friction this removes.
                helperText: parsed == null ? null : formatIndianNumber(parsed),
              ),
              validator: (value) {
                final quantity = parseQuantityShorthand(value);
                if (quantity == null || quantity <= 0) {
                  return 'Enter whole qty';
                }
                if (quantity != quantity.roundToDouble()) {
                  return 'Whole numbers only';
                }
                return null;
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildClientCodeFieldForLine(int index) {
    final line = _lines[index];
    return FocusTraversalOrder(
      order: _lineFocusOrder(index, 1),
      child: TextFormField(
        key: index == 0
            ? const ValueKey<String>('orders-editor-client-code-field')
            : ValueKey<String>('orders-editor-client-code-field-${line.id}'),
        controller: line.clientCodeController,
        decoration: _inputDecoration(hintText: 'Client Code'),
        textInputAction: TextInputAction.next,
      ),
    );
  }

  Widget _buildCompletionDateFieldForLine(BuildContext context, int index) {
    final line = _lines[index];
    final fieldKey = index == 0
        ? const ValueKey<String>('orders-editor-completion-date-field')
        : ValueKey<String>('orders-editor-completion-date-field-${line.id}');
    return FocusTraversalOrder(
      order: _lineFocusOrder(index, 4),
      child: TextFormField(
        key: fieldKey,
        controller: line.completionDateController,
        enabled: _itemWiseCompletionDate,
        onFieldSubmitted: (_) => _normalizeCompletionDateLine(index),
        onTapOutside: (_) => _normalizeCompletionDateLine(index),
        decoration: _inputDecoration(
          hintText: '25 - 05 - 2026',
          errorText: line.completionDateError,
          suffixIcon: Icons.calendar_today_outlined,
          onSuffixTap: !_itemWiseCompletionDate
              ? null
              : () => _pickDate(
                  context,
                  initial:
                      line.completionDate ??
                      _endDate ??
                      _startDate ??
                      DateTime.now(),
                  onSelected: (value) {
                    setState(() {
                      line.completionDate = value;
                      line.completionDateController.text = _formatDate(value);
                      line.completionDateError = null;
                      if (_itemWiseCompletionDate) {
                        _recalculateOrderCompletionFromLines();
                      }
                    });
                  },
                ),
        ),
      ),
    );
  }

  Future<SearchableSelectOption<int>?> _quickCreateItemForLine(
    BuildContext context, {
    required int lineIndex,
    required String name,
  }) async {
    final created = await ItemsScreen.openEditor(
      context,
      initialName: name.trim(),
    );
    if (!mounted || created == null) {
      return null;
    }
    setState(() {
      _syncVariationSelectionForLine(_lines[lineIndex], created);
    });
    return SearchableSelectOption<int>(
      value: created.id,
      label: created.displayName,
    );
  }

  Future<SearchableSelectOption<int>?> _quickCreateClient(
    BuildContext context, {
    required String name,
  }) async {
    final created = await ClientsScreen.openEditor(
      context,
      initialName: name.trim(),
    );
    if (!mounted || created == null) {
      return null;
    }
    return SearchableSelectOption<int>(
      value: created.id,
      label: created.displayLabel,
    );
  }

  Future<SearchableSelectOption<int>?> _quickAddUnitConversionForLine(
    BuildContext context, {
    required List<ItemDefinition> items,
    required int lineIndex,
    String query = '',
  }) async {
    final line = _lines[lineIndex];
    final itemsProvider = context.read<ItemsProvider>();
    final item = _selectedItemForLine(items, line.selectedItemId);
    if (item == null) {
      showAppSnack(
        const SnackBar(
          content: Text('Choose the item first. Then add its unit conversion.'),
        ),
      );
      return null;
    }

    final unitsProvider = context.read<UnitsProvider>();
    final primaryUnit = unitsProvider.findById(item.unitId);
    final familyBaseId = primaryUnit?.conversionBaseUnitId ?? primaryUnit?.id;
    final includedUnits = unitsProvider.includedUnitsFor(familyBaseId, 'sales');
    var addableUnits = _addableUnitsForItem(item, includedUnits);
    if (addableUnits.isEmpty) {
      showAppSnack(
        SnackBar(
          content: Text(
            'All active units are already available for ${item.displayName}.',
          ),
        ),
      );
      return null;
    }

    final initialUnit = _bestUnitMatch(query, addableUnits);
    // One dialog either way: unknown units are created and linked to the
    // item in a single step instead of a create-then-convert dialog chain.
    final Widget dialog = initialUnit == null
        ? _OrderCreateUnitDialog(
            initialSymbol: query.trim(),
            item: item,
            primaryUnit: primaryUnit,
          )
        : _OrderUnitConversionDialog(
            item: item,
            primaryUnit: primaryUnit,
            candidateUnits: addableUnits,
            initialUnitId: initialUnit.id,
          );
    final result = await showDialog<_OrderUnitConversionResult>(
      context: context,
      builder: (dialogContext) => dialog,
    );
    if (!mounted || result == null) {
      return null;
    }

    final updated = await itemsProvider.addUnitConversion(
      itemId: item.id,
      unitId: result.unit.id,
      unitsPerPrimary: result.unitsPerPrimary,
    );
    if (!mounted) {
      return null;
    }
    if (updated == null) {
      showAppSnack(
        SnackBar(
          content: Text(
            itemsProvider.errorMessage ??
                'Could not add that conversion. Please check the item and try again.',
          ),
        ),
      );
      return null;
    }

    setState(() {
      line.selectedItemId = updated.id;
      line.selectedUnitId = result.unit.id;
      _syncVariationSelectionForLine(
        line,
        updated,
        valueNodeIds: line.selectedVariationValueNodeIds,
        leaf: _selectedLeafForLine(updated, line.selectedVariationLeafId),
      );
    });
    showAppSnack(
      SnackBar(
        content: Text(
          '${result.unit.displayLabel} is now available for ${updated.displayName}.',
        ),
      ),
    );
    return SearchableSelectOption<int>(
      value: result.unit.id,
      label: result.unit.displayLabel,
      searchText: '${result.unit.name} ${result.unit.symbol}',
    );
  }

  Future<void> _openItemVariationEditorForLine(
    BuildContext context, {
    required List<ItemDefinition> items,
    required int lineIndex,
  }) async {
    final line = _lines[lineIndex];
    final item = _selectedItemForLine(items, line.selectedItemId);
    if (item == null) {
      return;
    }
    final updated = await ItemsScreen.openEditor(context, item: item);
    if (!mounted || updated == null) {
      return;
    }
    setState(() {
      line.selectedItemId = updated.id;
      _syncVariationSelectionForLine(line, updated);
    });
  }

  Future<void> _openVariationPathSelectorForLine(
    BuildContext context, {
    required List<ItemDefinition> items,
    required int lineIndex,
  }) async {
    final line = _lines[lineIndex];
    final item = _selectedItemForLine(items, line.selectedItemId);
    if (item == null) {
      return;
    }
    final result = await showDialog<VariationPathSelectionResult>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 36),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
          child: VariationPathSelectorDialog(
            item: item,
            initialRootPropertyId: line.selectedRootPropertyId,
            initialValueNodeIds: line.selectedVariationValueNodeIds,
            initialCustomVariationValues: line.customVariationValues,
            onCreateValue:
                ({
                  required item,
                  required propertyNodeId,
                  required propertyLabel,
                  required valueName,
                }) {
                  return _appendVariationValue(
                    context,
                    item: item,
                    propertyNodeId: propertyNodeId,
                    propertyLabel: propertyLabel,
                    valueName: valueName,
                  );
                },
          ),
        ),
      ),
    );
    if (!mounted || result == null) {
      return;
    }
    setState(() {
      line.selectedItemId = result.item.id;
      _syncVariationSelectionForLine(
        line,
        result.item,
        valueNodeIds: result.valueNodeIds,
        customVariationValues: result.customVariationValues,
        leaf: result.leaf,
      );
    });
  }

  Future<QuickCreateVariationValueResult?> _appendVariationValue(
    BuildContext context, {
    required ItemDefinition item,
    required int propertyNodeId,
    required String propertyLabel,
    required String valueName,
  }) async {
    final itemsProvider = context.read<ItemsProvider>();
    final result = await itemsProvider.appendVariationValue(
      itemId: item.id,
      propertyNodeId: propertyNodeId,
      valueName: valueName,
    );
    if (!mounted) {
      return null;
    }
    if (result == null) {
      final message =
          itemsProvider.errorMessage ?? 'Unable to create variation.';
      showAppSnack(SnackBar(content: Text(message)));
      return null;
    }
    showAppSnack(
      SnackBar(
        content: Text('Variation "$valueName" added to $propertyLabel.'),
      ),
    );
    return result;
  }

  void _syncLineCompletionDates(DateTime? value) {
    _endDate = value;
    _endDateController.text = value == null ? '' : _formatDate(value);
    for (final line in _lines) {
      line.completionDate = value;
      line.completionDateController.text = value == null
          ? ''
          : _formatDate(value);
      line.completionDateError = null;
    }
  }

  void _addLine() {
    setState(() {
      final line = _OrderLineDraft(id: DateTime.now().microsecondsSinceEpoch);
      if (!_itemWiseCompletionDate && _endDate != null) {
        line.completionDate = _endDate;
        line.completionDateController.text = _formatDate(_endDate!);
      }
      _lines.add(line);
      if (_itemWiseCompletionDate) {
        _recalculateOrderCompletionFromLines();
      }
    });
  }

  /// Adds a saved set to the order, one line per member, each multiplied by
  /// how many sets were asked for.
  ///
  /// A set is expanded rather than referenced: set composition is freely
  /// editable and saved delete-then-reinsert, so an order pointing at a set id
  /// would silently change meaning when someone edited the set. Expanding
  /// snapshots what was agreed at order time, which is what a commitment
  /// means.
  /// Expands a set into order lines.
  ///
  /// [replaceLineIndex] swaps the set's members in where that row sits, used
  /// when the set was picked on an empty row. Omitted, the members are appended
  /// — the "Add Set" button's behaviour.
  Future<void> _addLinesFromSet(
    BuildContext context, {
    int? replaceLineIndex,
  }) async {
    // Everything the async body needs is resolved before the first await, so
    // no BuildContext crosses a gap.
    final inventory = context.read<InventoryProvider>();
    final itemsProvider = context.read<ItemsProvider>();
    final navigatorContext = context;
    await inventory.initialize();
    if (!mounted) return;
    if (inventory.sets.isEmpty) {
      showAppSnack(
        const SnackBar(
          content: Text('No sets exist yet. Create one from Inventory first.'),
        ),
      );
      return;
    }

    final choice = await showErpFormDialog<SetOrderChoice>(
      navigatorContext,
      maxWidth: 720,
      maxHeight: 640,
      child: SetOrderPickerDialog(sets: inventory.sets),
    );
    if (choice == null || !mounted) return;

    final items = itemsProvider.items;
    final requests = <SetLinePropertyRequest>[];
    final ready =
        <({InventorySetLineDefinition line, ItemDefinition item, int qty})>[];

    for (final line in choice.set.lines) {
      final item = items
          .where((candidate) => candidate.id == line.itemId)
          .firstOrNull;
      if (item == null) continue;
      final qty = line.quantity * choice.multiplier;
      if (_setLineNeedsProperties(item, line)) {
        requests.add(
          SetLinePropertyRequest(line: line, item: item, quantity: qty),
        );
      } else {
        ready.add((line: line, item: item, qty: qty));
      }
    }

    if (ready.isEmpty && requests.isEmpty) {
      showAppSnack(
        const SnackBar(
          content: Text('None of that set\'s items are still available.'),
        ),
      );
      return;
    }

    // Hierarchical members have to be answered before anything is added, so a
    // half-specified set never lands on the order.
    if (requests.isNotEmpty) {
      final confirmed = await showErpFormDialog<bool>(
        navigatorContext,
        maxWidth: 760,
        maxHeight: 620,
        child: SetLinePropertiesDialog(
          setName: choice.set.name,
          requests: requests,
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    final drafts = <_OrderLineDraft>[
      for (final entry in ready)
        _draftFromSetLine(
          entry.item,
          entry.line,
          entry.qty,
          null,
          setId: choice.set.id,
          setName: choice.set.name,
          multiplier: choice.multiplier,
        ),
      for (final request in requests)
        _draftFromSetLine(
          request.item,
          request.line,
          request.quantity,
          request.result,
          setId: choice.set.id,
          setName: choice.set.name,
          multiplier: choice.multiplier,
        ),
    ];

    setState(() {
      final replaceAt = replaceLineIndex;
      if (replaceAt != null && replaceAt >= 0 && replaceAt < _lines.length) {
        // Its controllers go with it, or they leak.
        _lines.removeAt(replaceAt).dispose();
        _lines.insertAll(replaceAt, drafts);
      } else {
        _lines.addAll(drafts);
      }
      if (_itemWiseCompletionDate) {
        _recalculateOrderCompletionFromLines();
      }
    });
  }

  /// True when a set member cannot be ordered from its stored leaf alone —
  /// it carries data-entry properties (Numeric or Gauge) whose values are
  /// typed per order and were never part of the set.
  bool _setLineNeedsProperties(
    ItemDefinition item,
    InventorySetLineDefinition line,
  ) {
    bool hasDataEntry(ItemVariationNodeDefinition node) {
      if (node.kind == ItemVariationNodeKind.property &&
          (node.inputType == 'Numeric' || node.inputType == 'Gauge')) {
        return true;
      }
      return node.activeChildren.any(hasDataEntry);
    }

    if (item.variationTree.any(hasDataEntry)) return true;
    // A leaf of 0 with an item that DOES have selectable leaves means the set
    // predates those properties.
    final hasLeaves = item.variationTree.any(
      (node) => node.leafValueNodes.isNotEmpty,
    );
    return line.variationLeafNodeId <= 0 && hasLeaves;
  }

  _OrderLineDraft _draftFromSetLine(
    ItemDefinition item,
    InventorySetLineDefinition line,
    int quantity,
    VariationPathSelectionResult? resolved, {
    required int? setId,
    required String setName,
    required int multiplier,
  }) {
    final draft = _OrderLineDraft(
      id: DateTime.now().microsecondsSinceEpoch + line.itemId,
    );
    draft.sourceSetId = setId;
    draft.sourceSetName = setName;
    draft.sourceSetMultiplier = multiplier;
    draft.selectedItemId = item.id;
    draft.selectedUnitId = item.unitId;
    draft.quantityController.text = quantity.toString();
    if (resolved != null) {
      draft.selectedRootPropertyId = resolved.rootPropertyId;
      draft.selectedVariationValueNodeIds = resolved.valueNodeIds;
      draft.selectedVariationLeafId = resolved.leaf?.id;
      draft.customVariationValues = resolved.customVariationValues;
    } else {
      draft.selectedVariationLeafId = line.variationLeafNodeId > 0
          ? line.variationLeafNodeId
          : null;
      draft.selectedVariationValueNodeIds = line.variationPathNodeIds;
    }
    if (!_itemWiseCompletionDate && _endDate != null) {
      draft.completionDate = _endDate;
      draft.completionDateController.text = _formatDate(_endDate!);
    }
    return draft;
  }

  void _duplicateLine(int index) {
    if (index < 0 || index >= _lines.length) return;

    final source = _lines[index];
    final newLine = _OrderLineDraft(id: DateTime.now().microsecondsSinceEpoch);

    newLine.selectedItemId = source.selectedItemId;
    newLine.selectedVariationLeafId = source.selectedVariationLeafId;
    newLine.selectedRootPropertyId = source.selectedRootPropertyId;
    newLine.selectedVariationValueNodeIds = List<int>.from(
      source.selectedVariationValueNodeIds,
    );
    newLine.selectedUnitId = source.selectedUnitId;
    newLine.sourceSetId = source.sourceSetId;
    newLine.sourceSetName = source.sourceSetName;
    newLine.sourceSetMultiplier = source.sourceSetMultiplier;
    newLine.clientCodeController.text = source.clientCodeController.text;
    newLine.quantityController.text = source.quantityController.text;
    newLine.completionDate = source.completionDate;
    newLine.completionDateController.text =
        source.completionDateController.text;

    setState(() {
      _lines.insert(index + 1, newLine);
      if (_itemWiseCompletionDate) {
        _recalculateOrderCompletionFromLines();
      }
    });
  }

  Future<void> _showGlobalItemHistoryDialog(int lineIndex) async {
    if (_selectedClientId == null) {
      if (mounted) {
        showAppSnack(
          const SnackBar(content: Text('Please select a client first.')),
        );
      }
      return;
    }

    final provider = context.read<OrdersProvider>();
    final pastOrders = provider.orders;
    final selectedClient = _selectedClient(
      context.read<ClientsProvider>().clients,
    );

    final uniqueVariations = <String, OrderEntry>{};
    for (final order in pastOrders) {
      if (_selectedClientId != null && order.clientId != _selectedClientId) {
        continue;
      }
      if (order.variationLeafNodeId > 0) {
        final key = '${order.itemId}-${order.variationLeafNodeId}';
        if (!uniqueVariations.containsKey(key)) {
          uniqueVariations[key] = order;
        }
      }
    }

    if (uniqueVariations.isEmpty) {
      if (mounted) {
        showAppSnack(
          const SnackBar(content: Text('No previous item history found.')),
        );
      }
      return;
    }

    final result = await showDialog<OrderEntry>(
      context: context,
      builder: (context) {
        return _GlobalItemHistoryDialog(
          history: uniqueVariations.values.toList(),
          clientName: selectedClient?.name,
        );
      },
    );

    if (result != null && mounted) {
      final line = _lines[lineIndex];
      setState(() {
        line.selectedItemId = result.itemId;
        line.selectedVariationLeafId = result.variationLeafNodeId;
        line.selectedVariationValueNodeIds = List<int>.from(
          result.variationPathNodeIds,
        );
        line.selectedUnitId = result.unitId;
      });
      _tryAutoFillClientCode(line);
    }
  }

  void _removeLine(int index) {
    if (index <= 0 || index >= _lines.length) {
      return;
    }
    setState(() {
      final line = _lines.removeAt(index);
      line.dispose();
      if (_itemWiseCompletionDate) {
        _recalculateOrderCompletionFromLines();
      }
    });
  }

  Future<void> _submit(
    BuildContext context,
    List<ClientDefinition> clients,
    List<ItemDefinition> items, {
    OrderStatus? statusOverride,
    String successMessage = 'Order created successfully.',
  }) async {
    if (_isSaving) return;
    if (widget.fromFile != null) {
      return _submitFromFile(
        context,
        clients,
        asDraft: statusOverride == OrderStatus.draft,
        successMessage: successMessage,
      );
    }

    if (!_formKey.currentState!.validate()) {
      showGlobalToast(
        'Please fix the highlighted fields before saving.',
        kind: AppToastKind.error,
      );
      return;
    }
    final completionInputsValid = _normalizeCompletionDateInputs();
    if (!completionInputsValid) {
      showGlobalToast(
        'Check the completion date(s) before saving.',
        kind: AppToastKind.error,
      );
      return;
    }

    setState(() {
      _isSaving = true;
    });

    try {
      final selectedClient = _selectedClient(clients);
      final isDraft = statusOverride == OrderStatus.draft;
      if (selectedClient == null) {
        showAppSnack(
          const SnackBar(content: Text('Select a client before saving.')),
        );
        return;
      }

      final String baseOrderNo = _orderNoController.text.trim().isNotEmpty
          ? _orderNoController.text.trim()
          : 'ORD-${DateTime.now().millisecondsSinceEpoch}';

      final orderLines = <CreateOrderInput>[];
      final activeUnits = context.read<UnitsProvider>().activeUnits;
      for (var index = 0; index < _lines.length; index++) {
        final line = _lines[index];
        final item = _selectedItemForLine(items, line.selectedItemId);
        final leaf = _selectedLeafForLine(item, line.selectedVariationLeafId);

        // BUG-14: Items that have top-level properties but no leaf variants yet
        // have a structurally incomplete variation tree — block ordering them.
        if (!isDraft &&
            item != null &&
            item.topLevelProperties.isNotEmpty &&
            item.leafVariationNodes.isEmpty) {
          setState(() {
            line.variationPathError =
                'This item has no orderable variants yet. Add leaf values in Masters → Items.';
          });
          showAppSnack(
            const SnackBar(
              content: Text(
                'One or more items have an incomplete variation tree. Add leaf variants before ordering.',
              ),
            ),
          );
          return;
        }

        // BUG-02: Drafts skip variation path completeness check — they're allowed
        // to be saved in an incomplete state.
        final requiresVariation =
            item?.topLevelProperties.isNotEmpty == true &&
            item?.leafVariationNodes.isNotEmpty == true;
        final isPathComplete = item == null
            ? false
            : (isDraft ||
                  !requiresVariation ||
                  _isVariationPathComplete(
                    item,
                    line.selectedVariationValueNodeIds,
                  ));
        if (item == null || !isPathComplete) {
          setState(() {
            line.variationPathError = item == null
                ? 'Select an item first.'
                : 'Select a complete variation path.';
          });
          showAppSnack(
            SnackBar(
              content: Text(
                index == 0
                    ? 'Complete the first order item path.'
                    : 'Each added item row needs an item and variation path.',
              ),
            ),
          );
          return;
        }

        final selectedUnit = _selectedUnitForLine(line, item, activeUnits);
        if (selectedUnit == null) {
          showAppSnack(
            SnackBar(
              content: Text(
                index == 0
                    ? 'Select a unit for the first order item.'
                    : 'Each added item row needs a unit.',
              ),
            ),
          );
          return;
        }

        final lineClientCode = line.clientCodeController.text.trim();

        orderLines.add(
          CreateOrderInput(
            orderNo: baseOrderNo,
            clientId: selectedClient.id,
            subContractorId: _selectedSubContractorId,
            clientName: selectedClient.name,
            poNumber: _poNumberController.text,
            clientCode: lineClientCode,
            itemId: item.id,
            itemName: item.displayName,
            variationLeafNodeId: leaf?.id ?? 0,
            variationPathLabel: line.selectedVariationValueNodeIds.isEmpty
                ? ''
                : _variationSelectionLabel(
                    item,
                    line.selectedVariationValueNodeIds,
                    line.customVariationValues,
                  ),
            variationPathNodeIds: line.selectedVariationValueNodeIds.isEmpty
                ? const <int>[]
                : _variationSelectionNodeIds(
                    item,
                    line.selectedVariationValueNodeIds,
                  ),
            customVariationValues: line.customVariationValues.map(
              (k, v) => MapEntry(k.toString(), v),
            ),
            quantity:
                (parseQuantityShorthand(
                  line.quantityController.text,
                )?.round() ??
                1),
            unitId: selectedUnit.id,
            unitName: selectedUnit.name,
            unitSymbol: selectedUnit.symbol,
            status: statusOverride ?? OrderStatus.notStarted,
            startDate: _startDate,
            endDate: _itemWiseCompletionDate
                ? line.completionDate ?? _endDate
                : _endDate,
            poDocumentIds: const <int>[],
            sourceSetId: line.sourceSetId,
            sourceSetName: line.sourceSetName,
            sourceSetMultiplier: line.sourceSetMultiplier,
          ),
        );
      }

      final poDocumentIds = _poDocuments.isEmpty
          ? const <int>[]
          : await _ensurePoDocumentsUploaded();
      if (!context.mounted || poDocumentIds == null) {
        return;
      }

      final orderLinesWithDocuments = orderLines
          .asMap()
          .entries
          .map((entry) {
            final isHeader = entry.key == 0;
            final input = entry.value;
            return CreateOrderInput(
              orderNo: input.orderNo,
              clientId: input.clientId,
              subContractorId: input.subContractorId,
              clientName: input.clientName,
              poNumber: input.poNumber,
              clientCode: input.clientCode,
              itemId: input.itemId,
              itemName: input.itemName,
              variationLeafNodeId: input.variationLeafNodeId,
              variationPathLabel: input.variationPathLabel,
              variationPathNodeIds: input.variationPathNodeIds,
              customVariationValues: input.customVariationValues,
              quantity: input.quantity,
              unitId: input.unitId,
              unitName: input.unitName,
              unitSymbol: input.unitSymbol,
              status: input.status,
              startDate: input.startDate,
              endDate: input.endDate,
              poDocumentIds: isHeader ? poDocumentIds : const <int>[],
              sourceSetId: input.sourceSetId,
              sourceSetName: input.sourceSetName,
              sourceSetMultiplier: input.sourceSetMultiplier,
            );
          })
          .toList(growable: false);

      OrderEntry? result;
      var mergedLineCount = 0;
      var createdLineCount = 0;
      var updatedLineCount = 0;
      String? singleLineOutcomeMessage;
      final ordersProvider = context.read<OrdersProvider>();

      for (var i = 0; i < orderLinesWithDocuments.length; i++) {
        final input = orderLinesWithDocuments[i];
        final line = _lines[i];
        final isExisting =
            widget.initialOrderGroup?.items.any((e) => e.id == line.id) ??
            false;

        if (isExisting) {
          result = await ordersProvider.updateOrder(line.id, input);
          updatedLineCount += 1;
        } else {
          result = await ordersProvider.createOrder(input);
          if (ordersProvider.lastCreateWasMerged) {
            mergedLineCount += 1;
          } else {
            createdLineCount += 1;
          }
        }

        if (!context.mounted) {
          return;
        }
        if (result == null) {
          break;
        }
        singleLineOutcomeMessage = ordersProvider.lastCreateOutcomeMessage;
      }

      if (widget.initialOrderGroup != null && result != null) {
        final currentLineIds = _lines.map((l) => l.id).toSet();
        for (final item in widget.initialOrderGroup!.items) {
          if (!currentLineIds.contains(item.id)) {
            final delSummary = await ordersProvider.deleteOrder(item.id);
            if (delSummary == null) {
              result = null; // stop on error
              break;
            }
          }
        }
      }

      if (!context.mounted) {
        return;
      }

      if (result != null) {
        final totalLines = orderLinesWithDocuments.length;
        String finalMessage = successMessage;
        if (widget.initialOrderGroup != null) {
          finalMessage = 'Order updated successfully.';
        } else {
          finalMessage = totalLines == 1
              ? (singleLineOutcomeMessage ?? successMessage)
              : mergedLineCount == 0
              ? successMessage
              : createdLineCount == 0
              ? '$mergedLineCount order line(s) merged into existing orders.'
              : '$createdLineCount order line(s) created, $mergedLineCount merged into existing orders.';
        }
        showAppToast(context, finalMessage, kind: AppToastKind.success);
        Navigator.of(context).pop();
        return;
      }

      final message =
          ordersProvider.errorMessage ??
          'Unable to create order. Please try again.';
      showAppToast(context, message, kind: AppToastKind.error);
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  /// Saves an order whose parts are the customer's files: one call makes,
  /// for each part, its own part record, order line and machine job (CNC).
  Future<void> _submitFromFile(
    BuildContext context,
    List<ClientDefinition> clients, {
    required bool asDraft,
    required String successMessage,
  }) async {
    final draft = _cncDraft!;
    if (!_formKey.currentState!.validate()) {
      showGlobalToast(
        'Please fix the highlighted fields before saving.',
        kind: AppToastKind.error,
      );
      return;
    }
    if (!_normalizeCompletionDateInputs()) {
      showGlobalToast(
        'Check the completion date before saving.',
        kind: AppToastKind.error,
      );
      return;
    }
    final client = _selectedClient(clients);
    if (client == null) {
      showGlobalToast(
        'Select a client before saving.',
        kind: AppToastKind.error,
      );
      return;
    }
    if (draft.busy) {
      showGlobalToast(
        'Wait for the files to finish storing.',
        kind: AppToastKind.warning,
      );
      return;
    }
    final missing = draft.missing;
    if (missing.isNotEmpty) {
      showGlobalToast(
        'Add ${missing.join(' and ')} first.',
        kind: AppToastKind.error,
      );
      return;
    }
    setState(() => _isSaving = true);
    try {
      final poDocumentIds = _poDocuments.isEmpty
          ? const <int>[]
          : await _ensurePoDocumentsUploaded();
      if (!context.mounted || poDocumentIds == null) return;
      String? day(DateTime? d) => d == null
          ? null
          : '${d.year.toString().padLeft(4, '0')}-'
                '${d.month.toString().padLeft(2, '0')}-'
                '${d.day.toString().padLeft(2, '0')}';
      final parts = draft.intakeParts;
      final workOrders = context.read<WorkOrdersProvider>();
      final made = await workOrders.intakeOrder(
        WorkOrderIntake(
          clientId: client.id,
          quantity: parts.first.quantity,
          poNumber: _poNumberController.text,
          orderNo: _orderNoController.text,
          draft: asDraft,
          startDate: day(_startDate),
          endDate: day(_endDate),
          poDocumentIds: poDocumentIds,
          parts: parts,
          pipeline: draft.pipeline,
          skipStageIds: draft.skipStageIds,
        ),
      );
      if (!context.mounted) return;
      if (made == null) {
        showAppToast(
          context,
          workOrders.errorMessage ??
              'Unable to create order. Please try again.',
          kind: AppToastKind.error,
        );
        return;
      }
      final what = asDraft ? 'draft saved' : 'order created';
      showAppToast(
        context,
        [
          parts.length == 1
              ? (made.machineName.isEmpty
                    ? '${made.orderNo}: $what, no machine yet.'
                    : '${made.orderNo}: $what, on ${made.machineName}.')
              : '${made.orderNo}: $what with ${parts.length} parts.',
          if (made.currentStage case final stage?) 'It is at ${stage.name}.',
        ].join(' '),
        kind: AppToastKind.success,
      );
      Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  bool _normalizeCompletionDateInputs() {
    var isValid = true;
    if (_itemWiseCompletionDate) {
      for (var index = 0; index < _lines.length; index++) {
        if (!_normalizeCompletionDateLine(index, recalculate: false)) {
          isValid = false;
        }
      }
      _recalculateOrderCompletionFromLines();
    } else {
      if (!_normalizeOrderCompletionDate()) {
        isValid = false;
      }
    }
    return isValid;
  }

  bool _normalizeOrderCompletionDate() {
    final result = _resolveCompletionDateInput(_endDateController.text);
    setState(() {
      _orderCompletionError = result.error;
      if (result.date != null || _endDateController.text.trim().isEmpty) {
        _endDate = result.date;
        _endDateController.text = result.formattedText;
        if (!_itemWiseCompletionDate) {
          _syncLineCompletionDates(result.date);
        }
      }
    });
    return result.error == null;
  }

  bool _normalizeCompletionDateLine(int index, {bool recalculate = true}) {
    if (!_itemWiseCompletionDate) {
      return true;
    }
    final line = _lines[index];
    final result = _resolveCompletionDateInput(
      line.completionDateController.text,
    );
    setState(() {
      line.completionDateError = result.error;
      if (result.date != null ||
          line.completionDateController.text.trim().isEmpty) {
        line.completionDate = result.date;
        line.completionDateController.text = result.formattedText;
        // BUG-06: Do NOT call _recalculateOrderCompletionFromLines redundantly.
        if (recalculate) {
          _recalculateOrderCompletionFromLines();
        }
      }
    });
    return result.error == null;
  }

  void _recalculateOrderCompletionFromLines() {
    final dates = _lines
        .map((line) => line.completionDate)
        .whereType<DateTime>()
        .toList(growable: false);
    if (dates.isEmpty) {
      _endDate = null;
      _endDateController.text = '';
      return;
    }
    final maxDate = dates.reduce(
      (current, next) => next.isAfter(current) ? next : current,
    );
    _endDate = maxDate;
    _endDateController.text = _formatDate(maxDate);
  }

  _CompletionDateResolution _resolveCompletionDateInput(String rawValue) {
    final trimmed = rawValue.trim();
    if (trimmed.isEmpty) {
      return const _CompletionDateResolution(date: null, formattedText: '');
    }
    final parsedDate = _tryParseFormattedDate(trimmed);
    if (parsedDate != null) {
      return _CompletionDateResolution(
        date: parsedDate,
        formattedText: _formatDate(parsedDate),
      );
    }
    final shortcutMatch = RegExp(
      r'^(\d+(?:\.\d+)?)\s*([dDmM])$',
    ).firstMatch(trimmed);
    if (shortcutMatch == null) {
      return const _CompletionDateResolution(
        error: 'Enter a valid date, 14d, or 1.5M.',
      );
    }
    if (_startDate == null) {
      return const _CompletionDateResolution(error: 'Select start date first.');
    }
    final amount = double.tryParse(shortcutMatch.group(1) ?? '');
    final unit = shortcutMatch.group(2);
    if (amount == null || amount <= 0 || unit == null) {
      return const _CompletionDateResolution(
        error: 'Enter a valid date, 14d, or 1.5M.',
      );
    }
    final dayMultiplier = unit.toLowerCase() == 'm' ? 30.0 : 1.0;
    final totalDays = (amount * dayMultiplier).round();
    final resolved = _startDate!.add(Duration(days: totalDays));
    return _CompletionDateResolution(
      date: resolved,
      formattedText: _formatDate(resolved),
    );
  }

  DateTime? _tryParseFormattedDate(String value) {
    final match = RegExp(
      r'^(\d{1,2})\s*[-/]\s*(\d{1,2})\s*[-/]\s*(\d{4})$',
    ).firstMatch(value);
    if (match == null) {
      return null;
    }
    final day = int.tryParse(match.group(1) ?? '');
    final month = int.tryParse(match.group(2) ?? '');
    final year = int.tryParse(match.group(3) ?? '');
    if (day == null || month == null || year == null) {
      return null;
    }
    final candidate = DateTime(year, month, day);
    if (candidate.year != year ||
        candidate.month != month ||
        candidate.day != day) {
      return null;
    }
    return candidate;
  }

  void _clearCompletionErrors() {
    _orderCompletionError = null;
    for (final line in _lines) {
      line.completionDateError = null;
    }
  }

  ItemDefinition? _selectedItemForLine(
    List<ItemDefinition> items,
    int? itemId,
  ) {
    for (final item in items) {
      if (item.id == itemId) {
        return item;
      }
    }
    return null;
  }

  List<UnitDefinition> _unitOptionsForItem(
    ItemDefinition? item,
    List<UnitDefinition> activeUnits,
  ) {
    if (item == null) {
      return const <UnitDefinition>[];
    }
    final allowedIds = <int>{
      item.unitId,
      ...item.unitConversions.map((conversion) => conversion.unitId),
    };
    final units = activeUnits
        .where((unit) => allowedIds.contains(unit.id))
        .toList(growable: false);
    units.sort((a, b) {
      if (a.id == item.unitId) return -1;
      if (b.id == item.unitId) return 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return units;
  }

  List<UnitDefinition> _addableUnitsForItem(
    ItemDefinition? item,
    List<UnitDefinition> activeUnits,
  ) {
    if (item == null) {
      return const <UnitDefinition>[];
    }
    final configuredIds = <int>{
      item.unitId,
      ...item.unitConversions.map((conversion) => conversion.unitId),
    };
    final units = activeUnits
        .where((unit) => !configuredIds.contains(unit.id))
        .toList(growable: false);
    units.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return units;
  }

  UnitDefinition? _bestUnitMatch(
    String query,
    List<UnitDefinition> candidates,
  ) {
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty || candidates.isEmpty) {
      return null;
    }
    var match = candidates
        .where(
          (unit) =>
              unit.name.toLowerCase() == normalized ||
              unit.symbol.toLowerCase() == normalized,
        )
        .firstOrNull;

    match ??= candidates
        .where(
          (unit) =>
              unit.name.toLowerCase().startsWith(normalized) ||
              unit.symbol.toLowerCase().startsWith(normalized),
        )
        .firstOrNull;

    return match;
  }

  int? _effectiveUnitIdForLine(
    _OrderLineDraft line,
    ItemDefinition? item,
    List<UnitDefinition> options,
  ) {
    if (options.isEmpty) {
      return null;
    }
    final selectedUnitId = line.selectedUnitId;
    if (selectedUnitId != null &&
        options.any((unit) => unit.id == selectedUnitId)) {
      return selectedUnitId;
    }
    if (item != null && options.any((unit) => unit.id == item.unitId)) {
      return item.unitId;
    }
    return options.first.id;
  }

  UnitDefinition? _selectedUnitForLine(
    _OrderLineDraft line,
    ItemDefinition item,
    List<UnitDefinition> activeUnits,
  ) {
    final options = _unitOptionsForItem(item, activeUnits);
    final unitId = _effectiveUnitIdForLine(line, item, options);
    return options.where((unit) => unit.id == unitId).firstOrNull;
  }

  ClientDefinition? _selectedClient(List<ClientDefinition> clients) {
    for (final client in clients) {
      if (client.id == _selectedClientId) {
        return client;
      }
    }
    return null;
  }

  ItemVariationNodeDefinition? _selectedLeafForLine(
    ItemDefinition? item,
    int? leafId,
  ) {
    if (item == null || leafId == null) {
      return null;
    }
    return item.leafVariationNodes
        .where((leaf) => leaf.id == leafId)
        .firstOrNull;
  }

  void _syncVariationSelectionForLine(
    _OrderLineDraft line,
    ItemDefinition? item, {
    List<int>? valueNodeIds,
    Map<int, String>? customVariationValues,
    ItemVariationNodeDefinition? leaf,
  }) {
    if (item == null) {
      line.selectedRootPropertyId = null;
      line.selectedVariationValueNodeIds = const <int>[];
      line.selectedVariationLeafId = null;
      line.selectedUnitId = null;
      line.variationPathError = null;
      line.customVariationValues = const <int, String>{};
      return;
    }
    final activeUnits = context.read<UnitsProvider>().activeUnits;
    final unitOptions = _unitOptionsForItem(item, activeUnits);
    final currentUnitId = line.selectedUnitId;
    if (currentUnitId == null ||
        !unitOptions.any((unit) => unit.id == currentUnitId)) {
      line.selectedUnitId = _effectiveUnitIdForLine(line, item, unitOptions);
    }

    if (valueNodeIds != null) {
      final selectedValues = List<int>.from(valueNodeIds);
      line.selectedVariationValueNodeIds = selectedValues;
      line.customVariationValues =
          customVariationValues ?? const <int, String>{};
      line.selectedVariationLeafId =
          leaf?.id ?? _selectedTerminalLeafForValues(item, selectedValues)?.id;
      line.variationPathError = null;
      _tryAutoFillClientCode(line);
      return;
    }

    // Auto-resolve: use the single leaf if there's only one
    final resolvedLeaf =
        leaf ?? _selectedLeafForLine(item, _defaultLeafIdForItem(item));
    final nextValueNodeIds = resolvedLeaf == null
        ? const <int>[]
        : _valueNodeIdsForLeaf(item, resolvedLeaf);
    final nextLeaf = _selectedTerminalLeafForValues(item, nextValueNodeIds);

    line.selectedRootPropertyId = null;
    line.selectedVariationValueNodeIds = nextValueNodeIds;
    line.customVariationValues = const <int, String>{};
    line.selectedVariationLeafId = nextLeaf?.id;
    line.variationPathError = null;
    _tryAutoFillClientCode(line);
  }

  void _tryAutoFillClientCode(_OrderLineDraft line) {
    if (_selectedClientId == null) return;
    if (line.selectedItemId == null || line.selectedVariationLeafId == null)
      return;
    if (line.clientCodeController.text.trim().isNotEmpty) return;

    final pastOrders = context.read<OrdersProvider>().orders;
    final match = pastOrders
        .where(
          (o) =>
              o.clientId == _selectedClientId &&
              o.itemId == line.selectedItemId &&
              o.variationLeafNodeId == line.selectedVariationLeafId &&
              o.clientCode.trim().isNotEmpty,
        )
        .firstOrNull;

    if (match != null) {
      line.clientCodeController.text = match.clientCode;
    }
  }

  ItemVariationNodeDefinition? _selectedTerminalLeafForValues(
    ItemDefinition item,
    List<int> valueNodeIds,
  ) {
    if (item.topLevelProperties.isEmpty || valueNodeIds.isEmpty) {
      return null;
    }
    final selectedValueIds = valueNodeIds.toSet();
    final terminalValues = <ItemVariationNodeDefinition>[];
    for (final root in item.topLevelProperties) {
      ItemVariationNodeDefinition currentProperty = root;
      while (true) {
        final selectedValue = currentProperty.activeChildren
            .where((node) => node.kind == ItemVariationNodeKind.value)
            .where((node) => selectedValueIds.contains(node.id))
            .firstOrNull;
        if (selectedValue == null) {
          break;
        }
        final nextProperty = selectedValue.activeChildren
            .where((node) => node.kind == ItemVariationNodeKind.property)
            .firstOrNull;
        if (nextProperty == null) {
          if (selectedValue.isLeafValue) {
            terminalValues.add(selectedValue);
          }
          break;
        }
        currentProperty = nextProperty;
      }
    }
    return terminalValues.isEmpty ? null : terminalValues.first;
  }

  bool _isVariationPathComplete(ItemDefinition item, List<int> valueNodeIds) {
    if (item.topLevelProperties.isEmpty) {
      return true;
    }
    if (valueNodeIds.isEmpty) {
      return false;
    }
    final selectedValueIds = valueNodeIds.toSet();

    bool isPathCompleteForProp(ItemVariationNodeDefinition prop) {
      final subProps = prop.activeChildren
          .where((node) => node.kind == ItemVariationNodeKind.property)
          .toList(growable: false);
      if (subProps.isNotEmpty) {
        for (final sp in subProps) {
          if (!isPathCompleteForProp(sp)) return false;
        }
        return true;
      }

      final selectedValue = prop.activeChildren
          .where((node) => node.kind == ItemVariationNodeKind.value)
          .where((node) => selectedValueIds.contains(node.id))
          .firstOrNull;

      if (selectedValue == null) {
        return selectedValueIds.contains(-prop.id);
      }

      final nextProps = selectedValue.activeChildren
          .where((node) => node.kind == ItemVariationNodeKind.property)
          .toList(growable: false);

      if (nextProps.isEmpty) {
        return selectedValue.isLeafValue;
      }

      for (final np in nextProps) {
        if (!isPathCompleteForProp(np)) return false;
      }
      return true;
    }

    for (final root in item.topLevelProperties) {
      if (!isPathCompleteForProp(root)) return false;
    }
    return true;
  }

  int? _defaultLeafIdForItem(ItemDefinition? item) {
    if (item == null) {
      return null;
    }
    final leaves = item.leafVariationNodes;
    if (leaves.length == 1) {
      return leaves.first.id;
    }
    return null;
  }

  List<int> _valueNodeIdsForLeaf(
    ItemDefinition item,
    ItemVariationNodeDefinition leaf,
  ) {
    return _pathNodesForLeaf(item, leaf)
        .where((node) => node.kind == ItemVariationNodeKind.value)
        .map((node) => node.id)
        .toList(growable: false);
  }

  List<int> _variationSelectionNodeIds(
    ItemDefinition item,
    List<int> valueNodeIds,
  ) {
    if (valueNodeIds.isEmpty) return const <int>[];
    final selectedValueIds = valueNodeIds.toSet();
    final nodeIds = <int>[];

    void extractIds(ItemVariationNodeDefinition prop) {
      final subProps = prop.activeChildren.where(
        (n) => n.kind == ItemVariationNodeKind.property,
      );
      if (subProps.isNotEmpty) {
        for (final sp in subProps) extractIds(sp);
        return;
      }
      final selectedValue = prop.activeChildren
          .where((n) => n.kind == ItemVariationNodeKind.value)
          .where((n) => selectedValueIds.contains(n.id))
          .firstOrNull;
      if (selectedValue == null) {
        final tempId = -prop.id;
        if (selectedValueIds.contains(tempId)) {
          nodeIds.add(tempId);
        }
        return;
      }
      nodeIds.add(selectedValue.id);
      final nextProps = selectedValue.activeChildren.where(
        (node) => node.kind == ItemVariationNodeKind.property,
      );
      for (final np in nextProps) extractIds(np);
    }

    for (final root in item.topLevelProperties) {
      extractIds(root);
    }
    return nodeIds;
  }

  String _variationSelectionLabel(
    ItemDefinition item,
    List<int> valueNodeIds, [
    Map<int, String> customVariationValues = const {},
  ]) {
    return _buildNamingFormatLabel(item, valueNodeIds, customVariationValues);
  }

  /// Builds a display label using the item's naming format order.
  /// Format tokens: 'name' = item base name, 'prop_N' = Nth top-level property's selected value.
  String _buildNamingFormatLabel(
    ItemDefinition item,
    List<int> valueNodeIds, [
    Map<int, String> customVariationValues = const {},
  ]) {
    return NamingFormatHelper.buildVariationSelectionLabel(
      item,
      valueNodeIds,
      customVariationValues,
    );
  }

  String _buildNamingFormatCodeLabel(
    ItemDefinition item,
    List<int> valueNodeIds,
  ) {
    final itemName = item.displayName.trim().isEmpty
        ? item.name
        : item.displayName;
    if (valueNodeIds.isEmpty) {
      return itemName;
    }

    final selectedValueIds = valueNodeIds.toSet();
    final propIdToValueCode = <int, String>{};
    for (final root in item.topLevelProperties) {
      ItemVariationNodeDefinition currentProperty = root;
      while (true) {
        final selectedValue = currentProperty.activeChildren
            .where((node) => node.kind == ItemVariationNodeKind.value)
            .where((node) => selectedValueIds.contains(node.id))
            .firstOrNull;
        if (selectedValue == null) {
          break;
        }
        propIdToValueCode[currentProperty.id] = nodeCodeOrGenerated(
          selectedValue,
        );
        final nextProp = selectedValue.activeChildren
            .where((node) => node.kind == ItemVariationNodeKind.property)
            .firstOrNull;
        if (nextProp == null) {
          break;
        }
        currentProperty = nextProp;
      }
    }

    final topProps = item.topLevelProperties;
    final parts = <String>[];
    if (item.namingFormat.isNotEmpty) {
      for (final token in item.namingFormat) {
        if (token == 'name') {
          parts.add(itemName);
        } else if (token.startsWith('prop_')) {
          final index = int.tryParse(token.substring(5));
          if (index != null && index >= 0 && index < topProps.length) {
            final value = propIdToValueCode[topProps[index].id];
            if (value != null && value.isNotEmpty) {
              parts.add(value);
            }
          }
        }
      }
    }
    if (parts.isEmpty) {
      parts.add(itemName);
      parts.addAll(propIdToValueCode.values.where((value) => value.isNotEmpty));
    }
    return parts.join(' ');
  }

  bool _fitsSingleLine(
    String text,
    TextStyle? style,
    double maxWidth,
    TextDirection direction,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: direction,
    )..layout(maxWidth: maxWidth);
    return !painter.didExceedMaxLines && painter.width <= maxWidth;
  }

  List<ItemVariationNodeDefinition> _pathNodesForLeaf(
    ItemDefinition item,
    ItemVariationNodeDefinition leaf,
  ) {
    final path = <ItemVariationNodeDefinition>[];

    void visit(
      ItemVariationNodeDefinition node,
      List<ItemVariationNodeDefinition> current,
    ) {
      final next = [...current, node];
      if (node.id == leaf.id) {
        path
          ..clear()
          ..addAll(next);
        return;
      }
      for (final child in node.children) {
        visit(child, next);
      }
    }

    for (final root in item.variationTree) {
      visit(root, const []);
    }
    return path;
  }

  InputDecoration _inputDecoration({
    String? hintText,
    String? errorText,
    String? helperText,
    IconData? suffixIcon,
    VoidCallback? onSuffixTap,
  }) {
    return labelledFieldDecoration(
      hintText: hintText,
      errorText: errorText,
      helperText: helperText,
      suffixIcon: suffixIcon,
      onSuffixTap: onSuffixTap,
    );
  }

  Future<void> _pickDate(
    BuildContext context, {
    required DateTime initial,
    required ValueChanged<DateTime> onSelected,
  }) async {
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      initialDate: initial,
    );
    if (picked != null) {
      onSelected(picked);
    }
  }

  String _formatDate(DateTime value) {
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day-$month-${value.year}';
  }
}

class _OrderLifecycleEditorSheet extends StatefulWidget {
  const _OrderLifecycleEditorSheet({required this.order});

  final OrderEntry order;

  @override
  State<_OrderLifecycleEditorSheet> createState() =>
      _OrderLifecycleEditorSheetState();
}

class _OrderLifecycleEditorSheetState
    extends State<_OrderLifecycleEditorSheet> {
  late OrderStatus _status;
  late final TextEditingController _startDateController;
  late final TextEditingController _endDateController;
  DateTime? _startDate;
  DateTime? _endDate;

  @override
  void initState() {
    super.initState();
    _status = widget.order.status;
    _startDate = widget.order.startDate;
    _endDate = widget.order.endDate;
    _startDateController = TextEditingController(
      text: _startDate == null ? '' : _formatDate(_startDate!),
    );
    _endDateController = TextEditingController(
      text: _endDate == null ? '' : _formatDate(_endDate!),
    );
  }

  @override
  void dispose() {
    _startDateController.dispose();
    _endDateController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: _submitShortcutBindings(() => _save(context)),
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: SoftErpTheme.border),
          boxShadow: SoftErpTheme.raisedShadow,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Update Order',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              '${widget.order.orderNo} • ${widget.order.clientName}',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SoftErpTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: SoftErpTheme.cardSurfaceAlt,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: SoftErpTheme.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Status',
                    style: TextStyle(
                      fontSize: 12,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        _status == OrderStatus.completed
                            ? Icons.check_circle_outline
                            : _status == OrderStatus.inProgress
                            ? Icons.sync
                            : Icons.schedule,
                        size: 16,
                        color: _status == OrderStatus.completed
                            ? SoftErpTheme.adaptInk(Colors.green)
                            : _status == OrderStatus.inProgress
                            ? SoftErpTheme.adaptInk(Colors.blue)
                            : SoftErpTheme.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _status.label,
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                      const Spacer(),
                      Text(
                        'Derived from pipeline',
                        style: TextStyle(
                          fontSize: 12,
                          color: SoftErpTheme.textSecondary,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: _DateField(
                    label: 'Start Date',
                    controller: _startDateController,
                    onTap: () => _pickDate(
                      context,
                      initial: _startDate ?? widget.order.createdAt,
                      onSelected: (value) {
                        setState(() {
                          _startDate = value;
                          _startDateController.text = _formatDate(value);
                        });
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _DateField(
                    label: 'End Date',
                    controller: _endDateController,
                    onTap: () => _pickDate(
                      context,
                      initial: _endDate ?? _startDate ?? widget.order.createdAt,
                      onSelected: (value) {
                        setState(() {
                          _endDate = value;
                          _endDateController.text = _formatDate(value);
                        });
                      },
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 12,
              runSpacing: 10,
              children: [
                AppButton(
                  label: 'Manage in Production',
                  variant: AppButtonVariant.primary,
                  onPressed: () {
                    Navigator.of(context).pop();
                    context.read<AppNavigation>().select('production');
                  },
                ),
                AppButton(
                  label: 'Close',
                  variant: AppButtonVariant.secondary,
                  onPressed: () => Navigator.of(context).pop(),
                ),
                AppButton(label: 'Save', onPressed: () => _save(context)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save(BuildContext context) async {
    final result = await context.read<OrdersProvider>().updateOrderLifecycle(
      UpdateOrderLifecycleInput(
        id: widget.order.id,
        status: _status,
        startDate: _startDate,
        endDate: _endDate,
      ),
    );
    if (!context.mounted) {
      return;
    }

    if (result != null) {
      showAppSnack(
        const SnackBar(content: Text('Order updated successfully.')),
      );
      Navigator.of(context).pop();
      return;
    }

    final message =
        context.read<OrdersProvider>().errorMessage ??
        'Unable to update order. Please try again.';
    showAppSnack(SnackBar(content: Text(message)));
  }

  Future<void> _pickDate(
    BuildContext context, {
    required DateTime initial,
    required ValueChanged<DateTime> onSelected,
  }) async {
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      initialDate: initial,
    );
    if (picked != null) {
      onSelected(picked);
    }
  }

  String _formatDate(DateTime value) {
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day-$month-${value.year}';
  }
}

class _OrderDetailsModal extends StatefulWidget {
  const _OrderDetailsModal({
    required this.orderGroup,
    required this.onEditItem,
    this.onGoToProduction,
    this.getProductionStatus,
    this.getProductionRuns,
    this.onShowPipeline,
  });

  final Future<List<dynamic>> Function(String orderNo)? getProductionRuns;

  final OrderGroup orderGroup;
  final ValueChanged<OrderEntry> onEditItem;
  final Future<void> Function(
    BuildContext context,
    OrderGroup orderGroup, [
    OrderEntry? preselectedItem,
  ])?
  onGoToProduction;
  final Future<({Set<int> assignedItemIds, int activeTimelineIndex})> Function(
    OrderGroup orderGroup,
  )?
  getProductionStatus;
  final void Function(
    BuildContext context,
    OrderGroup orderGroup,
    OrderEntry item,
  )?
  onShowPipeline;

  @override
  State<_OrderDetailsModal> createState() => _OrderDetailsModalState();
}

/// The order details window's height: taller when the order has parts
/// with 3D files, so the part shows big enough to inspect.
double _orderDetailsHeight(BuildContext context, OrderGroup group) {
  final ids = {for (final item in group.items) item.id};
  return CncOrderPartsView.partsOf(context, ids).isEmpty ? 620 : 860;
}

class _OrderDetailsModalState extends State<_OrderDetailsModal> {
  int _selectedTab = 0;
  // Set once someone picks a tab, so the parts tab opening by itself
  // (when an order taken in from files finds its parts) never overrides
  // a choice.
  bool _tabPicked = false;
  Set<int>? _assignedItemIds;
  int? _activeTimelineIndex;

  @override
  void initState() {
    super.initState();
    _fetchProductionStatus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) CncOrderPartsView.loadIfEmpty(context);
    });
  }

  Future<void> _fetchProductionStatus() async {
    if (widget.getProductionStatus != null) {
      try {
        final status = await widget.getProductionStatus!(widget.orderGroup);
        if (mounted) {
          setState(() {
            _assignedItemIds = status.assignedItemIds;
            _activeTimelineIndex = status.activeTimelineIndex;
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _assignedItemIds = {};
            _activeTimelineIndex = null;
          });
        }
      }
    } else {
      if (mounted) {
        setState(() {
          _assignedItemIds = {};
          _activeTimelineIndex = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final group = widget.orderGroup;
    // Timeline, Track, Insights and Trace were four tabs answering one
    // question — how far has this order got, and who moved it. Track now
    // carries the whole answer in one scroll.
    // An order taken in from the customer's files shows each part's 3D
    // file and CNC program on its own tab, opened first.
    final orderItemIds = {for (final item in group.items) item.id};
    final hasParts = CncOrderPartsView.partsOf(
      context,
      orderItemIds,
      listen: true,
    ).isNotEmpty;
    final tabs = ['Details', 'Track', if (hasParts) 'Parts & files'];
    if (hasParts && !_tabPicked) _selectedTab = 2;
    if (!hasParts && _selectedTab > 1) _selectedTab = 0;

    final selectedContent = switch (_selectedTab) {
      0 => _OrderDetailsContent(
        group: group,
        onEditItem: widget.onEditItem,
        assignedItemIds: _assignedItemIds,
        activeTimelineIndex: _activeTimelineIndex,
        onIssuePipeline: widget.onGoToProduction == null
            ? null
            : (item) async {
                await widget.onGoToProduction!(context, group, item);
                _fetchProductionStatus();
              },
        onShowPipeline: widget.onShowPipeline == null
            ? null
            : (item) => widget.onShowPipeline!(context, group, item),
      ),
      1 => _OrderTrackContent(
        orderNo: group.orderNo,
        orderId: group.items.first.id,
        orderItems: group.items,
        getProductionRuns: widget.getProductionRuns,
      ),
      2 => CncOrderPartsView(orderItemIds: orderItemIds),
      _ => const SizedBox.shrink(),
    };

    return Material(
      color: Colors.transparent,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: SoftErpTheme.border),
          boxShadow: SoftErpTheme.raisedShadow,
        ),
        child: Column(
          children: [
            SizedBox(
              width: double.infinity,
              height: 60,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Text(
                    'Order Details',
                    style: TextStyle(
                      color: SoftErpTheme.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Positioned(
                    right: 24,
                    child: Row(
                      children: [
                        const SizedBox(width: 8),
                        _OrderDetailActionButton(
                          label: 'Log Return',
                          onPressed: () => _logReturn(context, group),
                        ),
                        const SizedBox(width: 8),
                        _OrderDetailActionButton(
                          label: 'View Challans',
                          onPressed: () =>
                              _viewDeliveryChallans(context, group.items.first),
                        ),
                        const SizedBox(width: 8),
                        _OrderDetailActionButton(
                          label: 'Create Delivery Challan',
                          onPressed: () => _createDeliveryChallan(
                            context,
                            group.items.first,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
                child: Column(
                  children: [
                    _OrderTimelineStrip(
                      group: group,
                      activeIndexOverride: _activeTimelineIndex,
                    ),
                    const SizedBox(height: 12),
                    _OrderDetailsTabs(
                      tabs: tabs,
                      selectedIndex: _selectedTab,
                      onChanged: (index) {
                        setState(() {
                          _selectedTab = index;
                          _tabPicked = true;
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                    Expanded(child: selectedContent),
                  ],
                ),
              ),
            ),
            Container(
              height: 72,
              padding: const EdgeInsets.symmetric(horizontal: 24),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: SoftErpTheme.border)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SizedBox(
                    width: 144,
                    height: 44,
                    child: AppButton(
                      key: const ValueKey<String>(
                        'orders-details-footer-cancel',
                      ),
                      label: 'Close',
                      variant: AppButtonVariant.secondary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createDeliveryChallan(
    BuildContext context,
    OrderEntry order,
  ) async {
    await ChallanScreen.openEditorForOrder(context, order);
  }

  Future<void> _viewDeliveryChallans(
    BuildContext context,
    OrderEntry order,
  ) async {
    await context.read<DeliveryChallanProvider>().setOrderFilter(order.id);
    if (!context.mounted) {
      return;
    }
    Navigator.of(context).pop();
    context.read<AppNavigation>().select('delivery_challans');
  }

  Future<void> _logReturn(BuildContext context, OrderGroup group) async {
    final saved = await showDialog<OrderReturn>(
      context: context,
      builder: (_) => _LogReturnDialog(group: group),
    );
    if (saved != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Return ${saved.returnNo} logged.')),
      );
      // Refresh the Trace tab if it's showing.
      if (mounted) setState(() {});
    }
  }
}

class _OrderDetailsContent extends StatelessWidget {
  const _OrderDetailsContent({
    required this.group,
    required this.onEditItem,
    this.assignedItemIds,
    this.activeTimelineIndex,
    this.onIssuePipeline,
    this.onShowPipeline,
  });

  final OrderGroup group;
  final ValueChanged<OrderEntry> onEditItem;
  final Set<int>? assignedItemIds;
  final int? activeTimelineIndex;
  final ValueChanged<OrderEntry>? onIssuePipeline;
  final ValueChanged<OrderEntry>? onShowPipeline;

  @override
  Widget build(BuildContext context) {
    final earliestStart = group.items
        .map((i) => i.startDate)
        .whereType<DateTime>()
        .fold<DateTime?>(
          null,
          (min, date) => min == null || date.isBefore(min) ? date : min,
        );
    final latestEnd = group.items
        .map((i) => i.endDate)
        .whereType<DateTime>()
        .fold<DateTime?>(
          null,
          (max, date) => max == null || date.isAfter(max) ? date : max,
        );
    final detailRows = <({String label, String value})>[
      (label: 'Order Code', value: group.orderNo),
      (label: 'Client Name', value: _emptyFallback(group.clientName)),
      (label: 'Purchase order no.', value: _emptyFallback(group.poNumber)),
      (label: 'Start Date', value: _formatDate(earliestStart)),
      (label: 'Order completion date', value: _formatDate(latestEnd)),
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 340,
          child: _OrderDetailPanelCard(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ...detailRows.map(
                    (entry) => Padding(
                      padding: const EdgeInsets.only(bottom: 20),
                      child: _OrderDetailField(
                        label: entry.label,
                        value: entry.value,
                      ),
                    ),
                  ),
                  _OrderDetailField(
                    label: 'Status',
                    valueWidget: Align(
                      alignment: Alignment.centerLeft,
                      child: _StatusPill(status: group.overallStatus),
                    ),
                  ),
                  const SizedBox(height: 24),
                  _OrderPoDocumentsSection(orderId: group.items.first.id),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _OrderItemsDetailCard(
            group: group,
            onEditItem: onEditItem,
            assignedItemIds: assignedItemIds,
            onIssuePipeline: onIssuePipeline,
            onShowPipeline: onShowPipeline,
          ),
        ),
      ],
    );
  }

  static String _emptyFallback(String value) {
    return value.trim().isEmpty ? '—' : value;
  }

  static String _formatDate(DateTime? value) {
    if (value == null) {
      return '—';
    }
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day - $month - ${value.year}';
  }
}

class _OrderTimelineStrip extends StatelessWidget {
  const _OrderTimelineStrip({required this.group, this.activeIndexOverride});

  final OrderGroup group;
  final int? activeIndexOverride;

  @override
  Widget build(BuildContext context) {
    final steps = <({String label, int index})>[
      (label: 'Created', index: 0),
      (label: 'Draft / Setup', index: 1),
      (label: 'Ready to Begin', index: 2),
      (label: 'Active Work', index: 3),
      (label: 'Done', index: 4),
    ];
    final activeIndex =
        activeIndexOverride ?? _activeIndex(group.overallStatus);

    return Container(
      height: 96,
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFAF9FF)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Order Timeline :',
                style: TextStyle(
                  color: SoftErpTheme.adaptInk(const Color(0xFF565168)),
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (group.overallStatus == OrderStatus.delayed) ...[
                const SizedBox(width: 10),
                _SoftWarningBadge(label: 'Delayed'),
              ],
            ],
          ),
          const SizedBox(height: 16),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < steps.length; i++) ...[
                  _TimelineStep(
                    label: steps[i].label,
                    isComplete: steps[i].index < activeIndex,
                    isActive: steps[i].index == activeIndex,
                    isWarning:
                        group.overallStatus == OrderStatus.delayed &&
                        steps[i].index == activeIndex,
                  ),
                  if (i != steps.length - 1)
                    _TimelineConnector(isComplete: i < activeIndex),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  static int _activeIndex(OrderStatus status) {
    return switch (status) {
      OrderStatus.draft => 1,
      OrderStatus.notStarted => 2,
      OrderStatus.inProgress => 3,
      OrderStatus.completed => 4,
      OrderStatus.delayed => 3,
    };
  }
}

class _TimelineStep extends StatelessWidget {
  const _TimelineStep({
    required this.label,
    required this.isComplete,
    required this.isActive,
    required this.isWarning,
  });

  final String label;
  final bool isComplete;
  final bool isActive;
  final bool isWarning;

  @override
  Widget build(BuildContext context) {
    final color = isWarning
        ? SoftErpTheme.dangerText
        : isActive
        ? SoftErpTheme.accent
        : isComplete
        ? SoftErpTheme.adapt(const Color(0xFF48C7A4))
        : SoftErpTheme.adapt(const Color(0xFFD5D2DE));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 2),
            color: isComplete
                ? color
                : isActive || isWarning
                ? SoftErpTheme.cardSurface
                : SoftErpTheme.adaptFill(const Color(0xFFF7F7FA)),
          ),
          child: isComplete
              ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
              : Center(
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: isActive || isWarning ? color : Colors.transparent,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
        ),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            color: SoftErpTheme.adaptInk(const Color(0xFF565168)),
            fontSize: 14,
            fontWeight: isActive ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _TimelineConnector extends StatelessWidget {
  const _TimelineConnector({required this.isComplete});

  final bool isComplete;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 48,
      height: 2,
      margin: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: isComplete ? SoftErpTheme.adaptFill(const Color(0xFF48C7A4)) : SoftErpTheme.adapt(const Color(0xFFE2DFEA)),
        borderRadius: BorderRadius.circular(99),
      ),
    );
  }
}

class _OrderDetailsTabs extends StatelessWidget {
  const _OrderDetailsTabs({
    required this.tabs,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: SoftErpTheme.adaptFill(const Color(0xFFF7F6FB)),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SoftErpTheme.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < tabs.length; i++)
              Padding(
                padding: EdgeInsets.only(left: i == 0 ? 0 : 4),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => onChanged(i),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: selectedIndex == i
                          ? SoftErpTheme.accent
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      tabs[i],
                      style: TextStyle(
                        color: selectedIndex == i
                            ? Colors.white
                            : SoftErpTheme.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _OrderDetailPanelCard extends StatelessWidget {
  const _OrderDetailPanelCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      height: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFAF9FF)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: child,
    );
  }
}

class _OrderDetailField extends StatelessWidget {
  const _OrderDetailField({required this.label, this.value, this.valueWidget})
    : assert(value != null || valueWidget != null);

  final String label;
  final String? value;
  final Widget? valueWidget;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 155,
          child: Text(
            label,
            style: TextStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF888888)),
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child:
              valueWidget ??
              Text(
                value!,
                style: TextStyle(
                  color: SoftErpTheme.adaptInk(const Color(0xFF282828)),
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                ),
              ),
        ),
      ],
    );
  }
}

class _OrderItemsDetailCard extends StatelessWidget {
  const _OrderItemsDetailCard({
    required this.group,
    required this.onEditItem,
    this.assignedItemIds,
    this.onIssuePipeline,
    this.onShowPipeline,
  });

  final OrderGroup group;
  final ValueChanged<OrderEntry> onEditItem;
  final Set<int>? assignedItemIds;
  final ValueChanged<OrderEntry>? onIssuePipeline;
  final ValueChanged<OrderEntry>? onShowPipeline;

  @override
  Widget build(BuildContext context) {
    final jobs = CncOrderPartsView.partsOf(context, {
      for (final item in group.items) item.id,
    }, listen: true);
    return Container(
      height: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFCFBFF)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Orders Items',
            style: TextStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF565168)),
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          _OrderItemsGridRow(
            isHeader: true,
            cells: const ['Item', 'Quantity', 'Unit', 'End Date'],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: ListView.separated(
              itemCount: group.items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 4),
              itemBuilder: (context, index) {
                final item = group.items[index];
                final isAssigned = assignedItemIds?.contains(item.id) ?? false;
                // A part with a job is made on machines, not in a pipeline:
                // its button says which, and goes to Production.
                final job = jobs
                    .where((w) => w.orderItemId == item.id)
                    .firstOrNull;
                final prodWidget = job != null
                    ? TextButton(
                        key: ValueKey<String>('order_line_machines_${item.id}'),
                        onPressed: () => CncOrderPartsView.openInProduction(
                          context,
                          job.orderNo,
                        ),
                        child: Text(
                          job.machines.isEmpty
                              ? 'Hand out to machines'
                              : [
                                  job.machineName,
                                  if (job.leftToHandOut > 0)
                                    '${piecesLabel(job.leftToHandOut)} left',
                                ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 14),
                        ),
                      )
                    : TextButton(
                  onPressed: () {
                    if (isAssigned && onShowPipeline != null)
                      onShowPipeline!(item);
                    if (!isAssigned && onIssuePipeline != null)
                      onIssuePipeline!(item);
                  },
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                  ),
                  child: isAssigned
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: SoftErpTheme.adaptFill(const Color(0xFF48C7A4)),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Pipeline assigned',
                              style: TextStyle(
                                fontSize: 12,
                                color: SoftErpTheme.adaptInk(const Color(0xFF48C7A4)),
                              ),
                            ),
                          ],
                        )
                      : const Text(
                          'Assign pipeline',
                          style: TextStyle(fontSize: 12),
                        ),
                );

                return _OrderItemsGridRow(
                  cells: [
                    _itemLabel(item),
                    '${item.quantity}',
                    item.unitDisplayLabel,
                    _formatDate(item.endDate),
                  ],
                  productionWidget: prodWidget,
                  actionWidget: IconButton(
                    icon: Icon(
                      Icons.edit_outlined,
                      size: 20,
                      color: SoftErpTheme.accentInk,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => onEditItem(item),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static String _itemLabel(OrderEntry order) {
    final variation = order.variationPathLabel.trim();
    if (variation.isEmpty) {
      return order.itemName;
    }
    return '${order.itemName} · $variation';
  }

  static String _formatDate(DateTime? value) {
    if (value == null) {
      return '—';
    }
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day - $month - ${value.year}';
  }
}

class _OrderItemsGridRow extends StatelessWidget {
  const _OrderItemsGridRow({
    required this.cells,
    this.isHeader = false,
    this.actionWidget,
    this.productionWidget,
  });

  final List<String> cells;
  final bool isHeader;
  final Widget? actionWidget;
  final Widget? productionWidget;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        color: isHeader ? SoftErpTheme.adaptFill(const Color(0xFFF3EFFD)) : SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          for (var i = 0; i < cells.length; i++)
            Expanded(
              flex: i == 0 ? 2 : 1,
              child: Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Text(
                  cells[i],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: SoftErpTheme.adaptInk(const Color(0xFF565168)),
                    fontSize: 14,
                    fontWeight: isHeader ? FontWeight.w500 : FontWeight.w700,
                  ),
                ),
              ),
            ),
          Expanded(
            flex: 1,
            child: isHeader
                ? Text(
                    'Production',
                    style: TextStyle(
                      color: SoftErpTheme.adaptInk(const Color(0xFF565168)),
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                : (productionWidget ?? const SizedBox.shrink()),
          ),
          if (actionWidget != null || isHeader)
            Container(
              width: 32,
              alignment: Alignment.centerRight,
              child: actionWidget,
            ),
        ],
      ),
    );
  }
}

/// One thing that happened to this order: a status change, an activity entry,
/// a challan going out. Categories are gone — a status change and the challan
/// it triggered are the same kind of fact, so they sit in the same stream.
class _TrackEntry {
  const _TrackEntry({
    required this.icon,
    required this.title,
    required this.detail,
    required this.at,
    this.actor = '',
    this.tone,
  });

  final IconData icon;
  final String title;
  final String detail;
  final DateTime at;
  final String actor;
  final Color? tone;
}

/// Track: everything known about an order, flat, as cards.
///
/// Cards flow left to right and the whole thing scrolls sideways — no vertical
/// scroll, so the rows stay where you left them and nothing hides below a fold.
class _OrderTrackContent extends StatefulWidget {
  const _OrderTrackContent({
    required this.orderNo,
    required this.orderId,
    required this.orderItems,
    this.getProductionRuns,
  });

  final String orderNo;
  final int orderId;

  /// The order's lines. Each names the variant that was ordered, which is what
  /// the Master Data lookup keys on together with that variant's pipeline.
  final List<OrderEntry> orderItems;
  final Future<List<dynamic>> Function(String orderNo)? getProductionRuns;

  @override
  State<_OrderTrackContent> createState() => _OrderTrackContentState();
}

class _OrderTrackContentState extends State<_OrderTrackContent> {
  late Future<_TrackBoard> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  /// Every source the old tabs each loaded separately, merged and sorted once.
  Future<_TrackBoard> _load() async {
    final orders = context.read<OrdersProvider>();
    final challansProvider = context.read<DeliveryChallanProvider>();
    final entries = <_TrackEntry>[];

    Future<void> guard(Future<void> Function() body) async {
      try {
        await body();
      } catch (_) {
        // A source that is unavailable must not empty the whole board.
      }
    }

    await guard(() async {
      for (final row in await orders.getOrderStatusHistory(widget.orderId)) {
        entries.add(
          _TrackEntry(
            icon: Icons.flag_rounded,
            title: 'Status → ${_orderStatusLabelOf(row.newStatus)}',
            detail: row.previousStatus == null
                ? 'Set on creation'
                : 'From ${_orderStatusLabelOf(row.previousStatus!)}',
            at: row.changedAt,
            tone: SoftErpTheme.accent,
          ),
        );
      }
    });

    await guard(() async {
      for (final row in await orders.getOrderActivity(widget.orderId)) {
        entries.add(
          _TrackEntry(
            icon: Icons.bolt_rounded,
            title: _humanActivity(row.activityType),
            detail: row.source?.trim().isNotEmpty == true
                ? 'via ${row.source}'
                : 'Recorded on the order',
            at: row.createdAt,
            actor: row.actorName?.trim() ?? '',
          ),
        );
      }
    });

    await guard(() async {
      final summaries = await challansProvider.getOrderChallans(widget.orderId);
      for (final summary in summaries) {
        entries.add(
          _TrackEntry(
            icon: Icons.local_shipping_outlined,
            title: summary.challanNo,
            detail: 'Challan · ${summary.status.name}',
            at: summary.date,
            tone: SoftErpTheme.entityItem,
          ),
        );
      }
    });

    final runsLoader = widget.getProductionRuns;
    if (runsLoader != null) {
      await guard(() async {
        for (final run in await runsLoader(widget.orderNo)) {
          final map = run is Map<String, dynamic> ? run : const {};
          final started = DateTime.tryParse('${map['startedAt'] ?? ''}');
          entries.add(
            _TrackEntry(
              icon: Icons.precision_manufacturing_outlined,
              title: '${map['name'] ?? 'Production run'}',
              detail: 'Run · ${map['status'] ?? 'unknown'}',
              at: started ?? DateTime.now(),
              tone: SoftErpTheme.entityVariant,
            ),
          );
        }
      });
    }

    entries.sort((a, b) => b.at.compareTo(a.at));
    return _TrackBoard(masterData: await _loadMasterData(), entries: entries);
  }

  /// The Master Data behind the order: for each line, the baseline for that
  /// variant on its pipeline, and the pipeline's own roster to read it against.
  ///
  /// A pipeline holds one record per variant running through it, so "the
  /// pipeline's numbers" is a roster, not a figure — the value of showing it
  /// here is that the ordered variant can be read against its peers on the same
  /// pipeline, and that a line whose baseline was never measured says so before
  /// anyone plans against it.
  Future<List<_MasterDataInsight>> _loadMasterData() async {
    final items = context.read<ItemsProvider>();
    final cards = <_MasterDataInsight>[];
    final rosters = <String, PipelineMasterDataRoster>{};
    final seenLines = <int>{};

    for (final line in widget.orderItems) {
      if (!seenLines.add(line.itemId)) continue;
      final item = items.findById(line.itemId);
      final pipelineId = (item?.defaultPipelineId ?? '').trim();
      if (pipelineId.isEmpty) continue;
      final pipelineName = (item?.defaultPipelineName ?? '').trim().isEmpty
          ? pipelineId
          : item!.defaultPipelineName!;

      PipelineMasterDataRoster? roster = rosters[pipelineId];
      if (roster == null) {
        roster = await items.pipelineMasterData(pipelineId);
        if (roster == null) continue;
        rosters[pipelineId] = roster;
        cards.add(
          _MasterDataInsight.pipeline(
            title: pipelineName,
            variantCount: roster.count,
            measuredCount: roster.measuredCount,
            inheritedCount: roster.inheritedCount,
            blankCount: roster.blankCount,
            averageYield: roster.measuredYieldPercent,
          ),
        );
      }

      final resolution = await items.resolveMasterData(
        itemId: line.itemId,
        pipelineId: pipelineId,
      );
      if (resolution == null) continue;
      final record = roster.entries
          .where((entry) => entry.itemId == line.itemId)
          .firstOrNull;
      final label = line.variationPathLabel.trim().isEmpty
          ? line.itemName
          : '${line.itemName} · ${line.variationPathLabel}';
      cards.add(
        _MasterDataInsight.variant(
          title: label,
          pipelineName: pipelineName,
          resolution: resolution,
          inputKg: record?.inputKg ?? 0,
          outputKg: record?.outputKg ?? 0,
          inputQty: record?.inputQty ?? 0,
          outputQty: record?.outputQty ?? 0,
          yieldPercent: record?.yieldPercent ?? 0,
          peerYield: roster.measuredYieldPercent,
          peerCount: roster.measuredCount,
        ),
      );
    }
    return cards;
  }

  /// Stored statuses are OrderStatus names ('notStarted', 'inProgress'), so
  /// split them for reading rather than printing camelCase at the user.
  String _orderStatusLabelOf(String raw) {
    final spaced = raw
        .replaceAllMapped(RegExp(r'([a-z])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll('_', ' ')
        .trim();
    if (spaced.isEmpty) return 'Unknown';
    return spaced[0].toUpperCase() + spaced.substring(1).toLowerCase();
  }

  String _humanActivity(String raw) {
    final cleaned = raw.replaceAll('_', ' ').trim();
    if (cleaned.isEmpty) return 'Activity';
    return cleaned[0].toUpperCase() + cleaned.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_TrackBoard>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final board = snapshot.data ?? const _TrackBoard.empty();
        if (board.isEmpty) {
          return const _OrderDetailEmptyState(
            message: 'Nothing recorded on this order yet',
          );
        }
        // Master Data first: it is what the rest of the board is measured
        // against. Then the history. Cards flow down each column and then
        // across, so the sideways scroll is the only scroll and every card is
        // the same size.
        return GridView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisExtent: 250,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
          ),
          itemCount: board.masterData.length + board.entries.length,
          itemBuilder: (context, index) {
            if (index < board.masterData.length) {
              return _MasterDataInsightCard(insight: board.masterData[index]);
            }
            return _TrackEntryCard(
              entry: board.entries[index - board.masterData.length],
            );
          },
        );
      },
    );
  }
}

/// What the Track board shows: the Master Data behind the order, then its
/// history. Kept as one result so a single FutureBuilder covers both.
class _TrackBoard {
  const _TrackBoard({required this.masterData, required this.entries});

  const _TrackBoard.empty()
    : masterData = const <_MasterDataInsight>[],
      entries = const <_TrackEntry>[];

  final List<_MasterDataInsight> masterData;
  final List<_TrackEntry> entries;

  bool get isEmpty => masterData.isEmpty && entries.isEmpty;
}

/// One Master Data card: either a pipeline's roster in summary, or the variant
/// this order line selected, read against that roster.
class _MasterDataInsight {
  const _MasterDataInsight._({
    required this.isPipeline,
    required this.title,
    required this.subtitle,
    this.claim = '',
    this.matched = true,
    this.source = MasterDataSource.pair,
    this.inputKg = 0,
    this.outputKg = 0,
    this.inputQty = 0,
    this.outputQty = 0,
    this.yieldPercent = 0,
    this.peerYield = 0,
    this.peerCount = 0,
    this.variantCount = 0,
    this.measuredCount = 0,
    this.inheritedCount = 0,
    this.blankCount = 0,
  });

  factory _MasterDataInsight.pipeline({
    required String title,
    required int variantCount,
    required int measuredCount,
    required int inheritedCount,
    required int blankCount,
    required double averageYield,
  }) {
    return _MasterDataInsight._(
      isPipeline: true,
      title: title,
      subtitle: variantCount == 1
          ? '1 variant has Master Data on this pipeline'
          : '$variantCount variants have Master Data on this pipeline',
      variantCount: variantCount,
      measuredCount: measuredCount,
      inheritedCount: inheritedCount,
      blankCount: blankCount,
      yieldPercent: averageYield,
      peerCount: measuredCount,
    );
  }

  factory _MasterDataInsight.variant({
    required String title,
    required String pipelineName,
    required MasterDataResolution resolution,
    required double inputKg,
    required double outputKg,
    required double inputQty,
    required double outputQty,
    required double yieldPercent,
    required double peerYield,
    required int peerCount,
  }) {
    return _MasterDataInsight._(
      isPipeline: false,
      title: title,
      subtitle: 'On $pipelineName',
      claim: resolution.describe(pipelineName: pipelineName),
      matched: resolution.matched,
      source: resolution.source,
      inputKg: inputKg,
      outputKg: outputKg,
      inputQty: inputQty,
      outputQty: outputQty,
      yieldPercent: yieldPercent,
      peerYield: peerYield,
      peerCount: peerCount,
    );
  }

  final bool isPipeline;
  final String title;
  final String subtitle;

  /// Which resolution step answered, in words.
  final String claim;
  final bool matched;
  final MasterDataSource source;
  final double inputKg;
  final double outputKg;
  final double inputQty;
  final double outputQty;
  final double yieldPercent;

  /// The pipeline's average measured yield and how many records it averages —
  /// the peers this variant is read against.
  final double peerYield;
  final int peerCount;
  final int variantCount;
  final int measuredCount;
  final int inheritedCount;
  final int blankCount;

  /// Percentage points this variant sits above or below its measured peers.
  /// Null when there is nothing honest to compare against: no yield of its own,
  /// or no measured peer besides itself.
  double? get yieldDelta {
    if (isPipeline || yieldPercent <= 0 || peerYield <= 0) return null;
    if (peerCount <= 1) return null;
    return yieldPercent - peerYield;
  }
}

/// A Master Data card on the Track board. The pipeline card carries the roster
/// in summary; a variant card carries the ordered variant's own figures, the
/// step that produced them, and how it sits against its measured peers.
class _MasterDataInsightCard extends StatelessWidget {
  const _MasterDataInsightCard({required this.insight});

  final _MasterDataInsight insight;

  @override
  Widget build(BuildContext context) {
    final (Color tone, Color wash, IconData icon) = insight.isPipeline
        ? (
            SoftErpTheme.entityVariant,
            SoftErpTheme.entityVariantBg,
            Icons.account_tree_rounded,
          )
        : switch (insight.source) {
            MasterDataSource.pair => (
              SoftErpTheme.successText,
              SoftErpTheme.adapt(const Color(0xFFECFDF5)),
              Icons.verified_rounded,
            ),
            MasterDataSource.die ||
            MasterDataSource.item ||
            MasterDataSource.pipeline => (
              SoftErpTheme.accentDeeper,
              SoftErpTheme.accentSurface,
              Icons.call_merge_rounded,
            ),
            MasterDataSource.fresh => (
              SoftErpTheme.warningText,
              SoftErpTheme.adapt(const Color(0xFFFFFBEB)),
              Icons.fiber_new_rounded,
            ),
          };

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
      decoration: BoxDecoration(
        color: wash,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tone.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: tone),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  insight.isPipeline
                      ? 'PIPELINE MASTER DATA'
                      : 'ORDERED VARIANT',
                  style: TextStyle(
                    color: tone,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            insight.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: SoftErpTheme.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w800,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            insight.isPipeline ? insight.subtitle : insight.claim,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: insight.isPipeline ? SoftErpTheme.textSecondary : tone,
              fontSize: 11,
              height: 1.3,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          if (insight.isPipeline)
            _pipelineFigures(tone)
          else
            _variantFigures(tone),
        ],
      ),
    );
  }

  Widget _pipelineFigures(Color tone) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (insight.measuredCount > 0)
              _chip(
                '${insight.measuredCount} measured',
                SoftErpTheme.successText,
              ),
            if (insight.inheritedCount > 0)
              _chip(
                '${insight.inheritedCount} inherited',
                SoftErpTheme.accentDeeper,
              ),
            if (insight.blankCount > 0)
              _chip('${insight.blankCount} blank', SoftErpTheme.warningText),
          ],
        ),
        const SizedBox(height: 8),
        _figure(
          'Average yield',
          insight.measuredCount == 0
              ? 'Not measured yet'
              : '${insight.yieldPercent.toStringAsFixed(1)}%',
          tone,
        ),
        if (insight.measuredCount == 1)
          Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              'One measured record — not yet an average.',
              style: TextStyle(
                color: SoftErpTheme.textSecondary,
                fontSize: 10,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
  }

  Widget _variantFigures(Color tone) {
    final delta = insight.yieldDelta;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _figure(
                'In',
                insight.inputKg <= 0
                    ? '—'
                    : '${_kg(insight.inputKg)} kg'
                          '${insight.inputQty > 0 ? ' · ${_pcs(insight.inputQty)}' : ''}',
                SoftErpTheme.textPrimary,
              ),
            ),
            Expanded(
              child: _figure(
                'Out',
                insight.outputKg <= 0
                    ? '—'
                    : '${_kg(insight.outputKg)} kg'
                          '${insight.outputQty > 0 ? ' · ${_pcs(insight.outputQty)}' : ''}',
                SoftErpTheme.textPrimary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _figure(
                'Yield',
                insight.yieldPercent <= 0
                    ? '—'
                    : '${insight.yieldPercent.toStringAsFixed(1)}%',
                tone,
              ),
            ),
            if (delta != null)
              Expanded(
                child: _figure(
                  'vs ${insight.peerCount} peers',
                  '${delta >= 0 ? '+' : ''}${delta.toStringAsFixed(1)} pts',
                  delta >= 0
                      ? SoftErpTheme.successText
                      : SoftErpTheme.dangerText,
                ),
              ),
          ],
        ),
        if (!insight.matched)
          Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Nothing measured for this pair yet — record it before planning '
              'against it.',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: SoftErpTheme.warningText,
                fontSize: 10,
                height: 1.25,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
      ],
    );
  }

  static String _kg(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(2);

  static String _pcs(double value) =>
      '${value == value.roundToDouble() ? value.toStringAsFixed(0) : value.toStringAsFixed(1)} pcs';

  Widget _figure(String label, String value, Color tone) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: SoftErpTheme.textSecondary,
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 1),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: tone,
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }

  Widget _chip(String label, Color tone) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: tone.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: tone,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _TrackEntryCard extends StatelessWidget {
  const _TrackEntryCard({required this.entry});

  final _TrackEntry entry;

  @override
  Widget build(BuildContext context) {
    final tone = entry.tone ?? SoftErpTheme.textSecondary;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(entry.icon, size: 15, color: tone),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  entry.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            entry.detail,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: SoftErpTheme.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const Spacer(),
          Text(
            _formatTrackStamp(entry.at),
            style: TextStyle(
              color: SoftErpTheme.textSecondary,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (entry.actor.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              entry.actor,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: SoftErpTheme.textSecondary,
                fontSize: 10.5,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

String _formatTrackStamp(DateTime at) {
  String two(int value) => value.toString().padLeft(2, '0');
  final d = at.toLocal();
  return '${two(d.day)}-${two(d.month)}-${d.year} · ${two(d.hour)}:${two(d.minute)}';
}

class _OrderDetailEmptyState extends StatelessWidget {
  const _OrderDetailEmptyState({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return _OrderDetailPanelCard(
      child: Center(
        child: Text(
          message,
          style: TextStyle(
            color: SoftErpTheme.textSecondary,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _SoftWarningBadge extends StatelessWidget {
  const _SoftWarningBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: SoftErpTheme.dangerBg,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: SoftErpTheme.dangerText,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _OrderPoDocumentsSection extends StatelessWidget {
  const _OrderPoDocumentsSection({required this.orderId});

  final int orderId;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<PoDocumentEntry>>(
      future: context.read<OrdersProvider>().getPoDocuments(orderId),
      builder: (context, snapshot) {
        final documents = snapshot.data ?? const <PoDocumentEntry>[];
        return SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'PO Documents',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: SoftErpTheme.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              if (snapshot.connectionState == ConnectionState.waiting)
                const LinearProgressIndicator(minHeight: 2)
              else if (documents.isEmpty)
                Text(
                  'No PO documents attached.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: SoftErpTheme.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                )
              else
                ...documents.map(
                  (document) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _OrderPoDocumentTile(document: document),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _OrderPoDocumentTile extends StatelessWidget {
  const _OrderPoDocumentTile({required this.document});

  final PoDocumentEntry document;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: SoftErpTheme.inputFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        children: [
          Icon(
            document.contentType == 'application/pdf'
                ? Icons.picture_as_pdf_outlined
                : Icons.image_outlined,
            size: 20,
            color: SoftErpTheme.accentInk,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  document.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: SoftErpTheme.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_formatFileSize(document.sizeBytes)} • Uploaded ${_formatDocumentDate(document.uploadedAt)}',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: SoftErpTheme.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => _openDocument(context, document.id),
            child: const Text('Open'),
          ),
        ],
      ),
    );
  }

  Future<void> _openDocument(BuildContext context, int documentId) async {
    try {
      final url = await context.read<OrdersProvider>().createPoDocumentReadUrl(
        documentId,
      );
      final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
      if (!opened && context.mounted) {
        await Clipboard.setData(ClipboardData(text: url.toString()));
        if (!context.mounted) {
          return;
        }
        showAppSnack(
          const SnackBar(content: Text('Document URL copied to clipboard.')),
        );
      }
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      showAppSnack(
        SnackBar(content: Text('Unable to open PO document: $error')),
      );
    }
  }

  static String _formatDocumentDate(DateTime? value) {
    if (value == null) {
      return '—';
    }
    final day = value.day.toString().padLeft(2, '0');
    final month = value.month.toString().padLeft(2, '0');
    return '$day-$month-${value.year}';
  }
}

// ===================================================================== trace

const _kReturnReasons = <String, String>{
  'defect': 'Defect',
  'wrong_item': 'Wrong item',
  'damage_in_transit': 'Damage in transit',
  'other': 'Other',
};

/// The Trace tab: the backward QC lineage tree for an order — logged returns,
/// then each production run with its die+machine stages and the exact consumed
/// vendor sheets (resolved to their supplier).
class _OrderTraceContent extends StatefulWidget {
  const _OrderTraceContent({required this.orderNo});

  final String orderNo;

  @override
  State<_OrderTraceContent> createState() => _OrderTraceContentState();
}

class _OrderTraceContentState extends State<_OrderTraceContent> {
  late Future<OrderTrace> _future;

  @override
  void initState() {
    super.initState();
    _future = context.read<OrdersProvider>().loadOrderTrace(widget.orderNo);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<OrderTrace>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snap.hasError) {
          return Center(
            child: Text(
              'Failed to load trace: ${snap.error}',
              style: TextStyle(color: SoftErpTheme.textSecondary),
            ),
          );
        }
        final trace = snap.data!;
        if (trace.runs.isEmpty && trace.returns.isEmpty) {
          return Center(
            child: Text(
              'No production lineage recorded for this order yet.',
              style: TextStyle(color: SoftErpTheme.textSecondary),
            ),
          );
        }
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (trace.returns.isNotEmpty) ...[
                const _TraceSectionLabel('Returns / defects'),
                for (final r in trace.returns) _returnCard(r),
                const SizedBox(height: 12),
              ],
              const _TraceSectionLabel('Production lineage'),
              for (final run in trace.runs) _runCard(run),
            ],
          ),
        );
      },
    );
  }

  Widget _returnCard(OrderReturn r) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFDF2F2)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFF3C6C6))),
      ),
      child: Row(
        children: [
          Icon(
            Icons.assignment_late_outlined,
            size: 18,
            color: SoftErpTheme.adaptInk(const Color(0xFFC0392B)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${r.returnNo} · ${_kReturnReasons[r.reasonCode] ?? r.reasonCode}'
              '${r.defectDescription.isNotEmpty ? ' — ${r.defectDescription}' : ''}',
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12.5,
              ),
            ),
          ),
          Text(
            r.status,
            style: TextStyle(
              color: SoftErpTheme.textSecondary,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }

  Widget _runCard(OrderTraceRun run) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF8F8FC)),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.account_tree_outlined,
                size: 18,
                color: SoftErpTheme.accentInk,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  run.runName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
          if (run.stages.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in run.stages)
                  if (s.machineAssetId.isNotEmpty || s.dieToolCode.isNotEmpty)
                    _stageChip(s),
              ],
            ),
          ],
          if (run.sheets.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'Consumed vendor sheets',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: SoftErpTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            for (final sheet in run.sheets) _sheetRow(sheet),
          ] else ...[
            const SizedBox(height: 8),
            Text(
              'No per-sheet consumption captured for this run (SKU-level only).',
              style: TextStyle(fontSize: 11, color: SoftErpTheme.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _stageChip(OrderTraceStage s) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFEFF0FB)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        [
          if (s.name.isNotEmpty) s.name,
          if (s.machineAssetId.isNotEmpty) 'M:${s.machineAssetId}',
          if (s.dieToolCode.isNotEmpty) 'D:${s.dieToolCode}',
        ].join('  ·  '),
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: SoftErpTheme.adaptInk(const Color(0xFF3B3599)),
        ),
      ),
    );
  }

  Widget _sheetRow(OrderTraceSheet sheet) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (sheet.parentCode.isNotEmpty)
            SizedBox(
              width: 120,
              height: 30,
              child: BarcodeWidget(
                barcode: Barcode.code128(),
                data: sheet.parentCode,
                drawText: false,
                color: SoftErpTheme.barcodeInk,
                backgroundColor: SoftErpTheme.barcodeBackground,
              ),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sheet.parentCode,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  [
                    if (sheet.vendorName.isNotEmpty)
                      'Vendor: ${sheet.vendorName}',
                    if (sheet.weight > 0) '${sheet.weight} kg',
                    if (sheet.receptionChallanNo.isNotEmpty)
                      'RC ${sheet.receptionChallanNo}',
                    if (sheet.retro) 'SKU-level (legacy)',
                  ].join('  ·  '),
                  style: TextStyle(
                    fontSize: 11,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TraceSectionLabel extends StatelessWidget {
  const _TraceSectionLabel(this.label);
  final String label;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 4),
      child: Text(
        label.toUpperCase(),
        style: TextStyle(
          fontSize: 11,
          letterSpacing: 0.8,
          fontWeight: FontWeight.w800,
          color: SoftErpTheme.textSecondary,
        ),
      ),
    );
  }
}

/// Dialog to log a customer return / defect against an order line.
class _LogReturnDialog extends StatefulWidget {
  const _LogReturnDialog({required this.group});
  final OrderGroup group;

  @override
  State<_LogReturnDialog> createState() => _LogReturnDialogState();
}

class _LogReturnDialogState extends State<_LogReturnDialog> {
  OrderEntry? _item;
  String _reason = 'defect';
  final _qtyController = TextEditingController(text: '1');
  final _descController = TextEditingController();
  final _barcodeController = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _item = widget.group.items.isNotEmpty ? widget.group.items.first : null;
  }

  @override
  void dispose() {
    _qtyController.dispose();
    _descController.dispose();
    _barcodeController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await context.read<OrdersProvider>().logOrderReturn(
        CreateOrderReturnInput(
          orderNo: widget.group.orderNo,
          orderItemId: _item?.id,
          quantity: double.tryParse(_qtyController.text.trim()) ?? 0,
          reasonCode: _reason,
          defectDescription: _descController.text.trim(),
          returnedBarcode: _barcodeController.text.trim(),
        ),
      );
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      if (mounted)
        setState(() {
          _error = '$e';
          _busy = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Log return · ${widget.group.orderNo}',
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<OrderEntry>(
                initialValue: _item,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Order line',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final it in widget.group.items)
                    DropdownMenuItem(
                      value: it,
                      child: Text(
                        it.variationPathLabel.isNotEmpty
                            ? '${it.itemName} · ${it.variationPathLabel}'
                            : it.itemName,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) => setState(() => _item = v),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _qtyController,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Quantity',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _reason,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Reason',
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        for (final e in _kReturnReasons.entries)
                          DropdownMenuItem(value: e.key, child: Text(e.value)),
                      ],
                      onChanged: (v) => setState(() => _reason = v ?? 'defect'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _descController,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Defect description',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _barcodeController,
                decoration: const InputDecoration(
                  labelText: 'Returned finished-good barcode (optional)',
                  border: OutlineInputBorder(),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(
                    color: SoftErpTheme.adaptInk(const Color(0xFFC0392B)),
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Log return'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OrderDetailActionButton extends StatelessWidget {
  const _OrderDetailActionButton({
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          elevation: 1.5,
          backgroundColor: SoftErpTheme.accent,
          foregroundColor: Colors.white,
          shadowColor: const Color(0x14000000),
          padding: const EdgeInsets.symmetric(horizontal: 24),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

// ignore: unused_element
class _OrdersMessageBanner extends StatelessWidget {
  const _OrdersMessageBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFFF2EF)),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFF1B8AE))),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline_rounded,
            color: SoftErpTheme.adaptInk(const Color(0xFFC2410C)),
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: SoftErpTheme.adapt(const Color(0xFF9A3412)),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderLineDraft {
  _OrderLineDraft({required this.id})
    : quantityController = TextEditingController(text: '1'),
      clientCodeController = TextEditingController(),
      completionDateController = TextEditingController();

  final int id;

  /// Optional group used to narrow the item picker for this line. `null` means
  /// "all items" (the unfiltered list). Gated by the catalog/inventory
  /// enhancement flag; ignored entirely when the flag is off.
  int? groupFilterId;
  int? selectedItemId;
  int? selectedRootPropertyId;
  List<int> selectedVariationValueNodeIds = const <int>[];
  int? selectedVariationLeafId;
  Map<int, String> customVariationValues = const <int, String>{};
  int? selectedUnitId;

  /// Set this line was expanded from, snapshotted when it was added. Dead
  /// labels — editing the set later never reaches back into a placed order.
  int? sourceSetId;
  String sourceSetName = '';
  int sourceSetMultiplier = 0;

  DateTime? completionDate;
  String? completionDateError;
  String? variationPathError;
  final TextEditingController quantityController;
  final TextEditingController clientCodeController;
  final TextEditingController completionDateController;

  void dispose() {
    quantityController.dispose();
    clientCodeController.dispose();
    completionDateController.dispose();
  }
}

/// Marks an order line that came from a saved set.
///
/// Deliberately not a link: the set may have been edited or deleted since, and
/// the order records what was agreed that day, not what the set says now.
class _SourceSetBadge extends StatelessWidget {
  const _SourceSetBadge({required this.name, required this.multiplier});

  final String name;
  final int multiplier;

  @override
  Widget build(BuildContext context) {
    final label = multiplier > 1 ? '$name  ×$multiplier' : name;
    return Tooltip(
      message: 'Expanded from this set when the order was placed',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: SoftErpTheme.accentSoft,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: SoftErpTheme.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.widgets_outlined,
              size: 12,
              color: SoftErpTheme.accentDeeper,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: SoftErpTheme.accentDeeper,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OrderUnitConversionResult {
  const _OrderUnitConversionResult({
    required this.unit,
    required this.unitsPerPrimary,
  });

  final UnitDefinition unit;
  final double unitsPerPrimary;
}

class _OrderUnitConversionDialog extends StatefulWidget {
  const _OrderUnitConversionDialog({
    required this.item,
    required this.primaryUnit,
    required this.candidateUnits,
    this.initialUnitId,
  });

  final ItemDefinition item;
  final UnitDefinition? primaryUnit;
  final List<UnitDefinition> candidateUnits;
  final int? initialUnitId;

  @override
  State<_OrderUnitConversionDialog> createState() =>
      _OrderUnitConversionDialogState();
}

class _OrderUnitConversionDialogState
    extends State<_OrderUnitConversionDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _factorController;
  late int? _selectedUnitId;

  @override
  void initState() {
    super.initState();
    _selectedUnitId = widget.initialUnitId ?? widget.candidateUnits.first.id;
    _factorController = TextEditingController(text: '1');
  }

  @override
  void dispose() {
    _factorController.dispose();
    super.dispose();
  }

  UnitDefinition? get _selectedUnit => widget.candidateUnits
      .where((unit) => unit.id == _selectedUnitId)
      .firstOrNull;

  @override
  Widget build(BuildContext context) {
    final primaryLabel = widget.primaryUnit?.displayLabel ?? 'primary unit';
    final selectedUnit = _selectedUnit;
    final selectedLabel = selectedUnit?.displayLabel ?? 'selected unit';

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Add unit conversion',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: SoftErpTheme.textPrimary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                      tooltip: 'Close',
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'This only updates ${widget.item.displayName}. Future orders can use this unit directly.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: SoftErpTheme.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (widget.primaryUnit?.symbol == '-') ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: SoftErpTheme.adaptFill(const Color(0xFFFEF2F2)),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFFECACA))),
                    ),
                    child: Text(
                      'Warning: You are mapping a conversion to the system default Primary Unit (-). '
                      'The Primary Unit serves as an unquantified baseline placeholder. '
                      'Establishing fixed conversion ratios against it can severely impact inventory valuation, yield reporting, and downstream production accounting.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: SoftErpTheme.adapt(const Color(0xFFB91C1C)),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                SearchableSelectField<int>(
                  key: const ValueKey<String>(
                    'orders-unit-conversion-unit-field',
                  ),
                  tapTargetKey: const ValueKey<String>(
                    'orders-unit-conversion-unit-field',
                  ),
                  value: _selectedUnitId,
                  decoration: _unitDialogDecoration(
                    context,
                    hintText: 'Choose unit',
                  ),
                  dialogTitle: 'Unit to add',
                  searchHintText: 'Search units',
                  options: widget.candidateUnits
                      .map(
                        (unit) => SearchableSelectOption<int>(
                          value: unit.id,
                          label: unit.displayLabel,
                          searchText:
                              '${unit.name} ${unit.symbol} ${unit.unitGroupName ?? ''}',
                        ),
                      )
                      .toList(growable: false),
                  onChanged: (value) {
                    setState(() {
                      _selectedUnitId = value;
                    });
                  },
                  validator: (value) =>
                      value == null ? 'Choose the unit you want to add.' : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  key: const ValueKey<String>(
                    'orders-unit-conversion-factor-field',
                  ),
                  controller: _factorController,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  ],
                  onFieldSubmitted: (_) => _save(),
                  decoration: _unitDialogDecoration(
                    context,
                    hintText: 'Example: 0.25',
                    labelText:
                        '1 $primaryLabel equals how many $selectedLabel?',
                  ),
                  validator: (value) {
                    final parsed = double.tryParse((value ?? '').trim());
                    if (parsed == null || parsed <= 0) {
                      return 'Enter a number greater than zero.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: SoftErpTheme.accentSoft,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFDAD4FF))),
                  ),
                  child: Text(
                    'Example: if 1 Piece weighs 0.25 Kg, choose Kilogram and enter 0.25.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: SoftErpTheme.accentDarkInk,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    AppButton(
                      label: 'Cancel',
                      variant: AppButtonVariant.secondary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 10),
                    AppButton(
                      key: const ValueKey<String>(
                        'orders-unit-conversion-save',
                      ),
                      label: 'Add Conversion',
                      onPressed: _save,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _save() {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    final unit = _selectedUnit;
    final unitsPerPrimary = double.parse(_factorController.text.trim());
    if (unit == null) {
      return;
    }
    Navigator.of(context).pop(
      _OrderUnitConversionResult(unit: unit, unitsPerPrimary: unitsPerPrimary),
    );
  }
}

InputDecoration _unitDialogDecoration(
  BuildContext context, {
  required String hintText,
  String? labelText,
}) {
  return InputDecoration(
    labelText: labelText,
    hintText: hintText,
    filled: true,
    fillColor: SoftErpTheme.inputFill,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: SoftErpTheme.border),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: SoftErpTheme.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: SoftErpTheme.accent),
    ),
    labelStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
      color: SoftErpTheme.textSecondary,
      fontWeight: FontWeight.w600,
    ),
  );
}

class _PendingPoDocument {
  _PendingPoDocument({required this.cachedFile});

  factory _PendingPoDocument.fromCachedFile(CachedPoFile file) {
    return _PendingPoDocument(cachedFile: file);
  }

  final CachedPoFile cachedFile;
  PoUploadStatus status = PoUploadStatus.pending;
  int? documentId;
  DateTime? uploadedAt;
  String? errorMessage;

  String get fileName => cachedFile.fileName;
  String get contentType => cachedFile.contentType;
  int get sizeBytes => cachedFile.sizeBytes;
  String get sha256 => cachedFile.sha256;
}

class _CompletionDateResolution {
  const _CompletionDateResolution({
    this.date,
    this.formattedText = '',
    this.error,
  });

  final DateTime? date;
  final String formattedText;
  final String? error;
}

class _OrderEditorPanel extends StatelessWidget {
  const _OrderEditorPanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(32, 34, 32, 24),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFCFBFF)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: child,
    );
  }
}

class _OrderItemsCountBadge extends StatelessWidget {
  const _OrderItemsCountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: SoftErpTheme.accentSoft,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Text(
        '$count ${count == 1 ? 'item' : 'items'}',
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: SoftErpTheme.accentDarkInk,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _AnimatedOrderEditorColumns extends StatelessWidget {
  const _AnimatedOrderEditorColumns({
    required this.showUploadPanel,
    required this.renderUploadPanel,
    required this.detailsPanel,
    required this.itemsPanel,
    required this.uploadPanel,
  });

  final bool showUploadPanel;
  final bool renderUploadPanel;
  final Widget detailsPanel;
  final Widget itemsPanel;
  final Widget uploadPanel;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 704,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(
          begin: showUploadPanel ? 0 : 1,
          end: showUploadPanel ? 1 : 0,
        ),
        duration: const Duration(milliseconds: 820),
        curve: Curves.easeInOutCubicEmphasized,
        builder: (context, value, child) {
          return LayoutBuilder(
            builder: (context, constraints) {
              const gap = 14.0;
              final totalWidth = constraints.maxWidth;
              final closedContentWidth = math.max(0.0, totalWidth - gap);
              final openContentWidth = math.max(0.0, totalWidth - (gap * 2));

              final detailsClosed = closedContentWidth * 4 / 13;
              final itemsClosed = closedContentWidth * 9 / 13;
              final detailsOpen = openContentWidth * 3 / 12;
              final itemsOpen = openContentWidth * 6 / 12;
              final uploadOpen = openContentWidth * 3 / 12;

              double lerp(double start, double end) {
                return start + ((end - start) * value);
              }

              final detailsWidth = lerp(detailsClosed, detailsOpen);
              final itemsWidth = lerp(itemsClosed, itemsOpen);
              final uploadWidth = uploadOpen * value;
              final uploadGap = gap * value;

              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: detailsWidth, child: detailsPanel),
                  const SizedBox(width: gap),
                  SizedBox(width: itemsWidth, child: itemsPanel),
                  if (renderUploadPanel) ...[
                    SizedBox(width: uploadGap),
                    ClipRect(
                      child: SizedBox(
                        width: uploadWidth,
                        child: OverflowBox(
                          alignment: Alignment.centerRight,
                          minWidth: uploadOpen,
                          maxWidth: uploadOpen,
                          child: Transform(
                            transform: Matrix4.identity()
                              ..setEntry(3, 2, 0.001)
                              ..setEntry(0, 1, (1 - value) * -0.08)
                              ..setEntry(0, 3, (1 - value) * 74),
                            alignment: Alignment.centerRight,
                            child: SizedBox(
                              width: uploadOpen,
                              child: uploadPanel,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _AnimatedOrderStackedUploadSlot extends StatelessWidget {
  const _AnimatedOrderStackedUploadSlot({
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const targetHeight = 252.0;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: visible ? 0 : 1, end: visible ? 1 : 0),
      duration: const Duration(milliseconds: 820),
      curve: Curves.easeInOutCubicEmphasized,
      child: child,
      builder: (context, value, child) {
        return ClipRect(
          child: SizedBox(
            height: targetHeight * value,
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: targetHeight,
              maxHeight: targetHeight,
              child: Transform.translate(
                offset: Offset(0, (1 - value) * 18),
                child: SizedBox(height: targetHeight, child: child),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _OrderHeaderActionButton extends StatelessWidget {
  const _OrderHeaderActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isActive;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final foregroundColor = isActive
        ? SoftErpTheme.accentDarkInk
        : SoftErpTheme.textPrimary;
    final backgroundColor = isActive
        ? SoftErpTheme.adaptFill(const Color(0xFFF1EDFF))
        : SoftErpTheme.adaptFill(const Color(0xFFFDFDFF));
    final borderColor = isActive
        ? SoftErpTheme.adapt(const Color(0xFFD7CCFF))
        : SoftErpTheme.border;
    final child = compact
        ? Tooltip(
            message: label,
            child: Icon(icon, size: 18, color: foregroundColor),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: foregroundColor),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  color: foregroundColor,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 40,
          padding: EdgeInsets.symmetric(horizontal: compact ? 11 : 14),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor),
          ),
          child: Center(child: child),
        ),
      ),
    );
  }
}

class _OrderUploadPanel extends StatelessWidget {
  const _OrderUploadPanel({
    required this.onClose,
    required this.onAddDocument,
    required this.documents,
    required this.recentFiles,
    required this.onRemoveDocument,
    required this.onRetryDocument,
    required this.onUseRecentFile,
  });

  final VoidCallback onClose;
  final VoidCallback onAddDocument;
  final List<_PendingPoDocument> documents;
  final List<CachedPoFile> recentFiles;
  final ValueChanged<_PendingPoDocument> onRemoveDocument;
  final ValueChanged<_PendingPoDocument> onRetryDocument;
  final ValueChanged<CachedPoFile> onUseRecentFile;

  @override
  Widget build(BuildContext context) {
    return _OrderEditorPanel(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final hasBoundedHeight = constraints.maxHeight.isFinite;
          final content = documents.isEmpty
              ? _OrderUploadEmptyState(
                  recentFiles: recentFiles,
                  onUseRecentFile: onUseRecentFile,
                )
              : hasBoundedHeight
              ? ListView.separated(
                  itemCount: documents.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final document = documents[index];
                    return _PendingPoDocumentTile(
                      document: document,
                      onRemove: () => onRemoveDocument(document),
                      onRetry: () => onRetryDocument(document),
                    );
                  },
                )
              : Column(
                  children: documents
                      .map(
                        (document) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _PendingPoDocumentTile(
                            document: document,
                            onRemove: () => onRemoveDocument(document),
                            onRetry: () => onRetryDocument(document),
                          ),
                        ),
                      )
                      .toList(growable: false),
                );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'PO Documents',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: SoftErpTheme.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  IconButton(
                    onPressed: onClose,
                    icon: const Icon(Icons.close_rounded, size: 20),
                    color: SoftErpTheme.textSecondary,
                    tooltip: 'Close',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (hasBoundedHeight)
                Expanded(child: content)
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 180),
                  child: content,
                ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: onAddDocument,
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('Add PO Document'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(42),
                    foregroundColor: SoftErpTheme.textPrimary,
                    side: BorderSide(color: SoftErpTheme.borderStrong),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _OrderUploadEmptyState extends StatelessWidget {
  const _OrderUploadEmptyState({
    required this.recentFiles,
    required this.onUseRecentFile,
  });

  final List<CachedPoFile> recentFiles;
  final ValueChanged<CachedPoFile> onUseRecentFile;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 180),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.cloud_upload_outlined,
            size: 48,
            color: SoftErpTheme.textSecondary,
          ),
          const SizedBox(height: 12),
          Text(
            'No PO uploaded yet',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: SoftErpTheme.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Attach PDF or image purchase orders before saving.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: SoftErpTheme.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (recentFiles.isNotEmpty) ...[
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Recent PO files',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: SoftErpTheme.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 8),
            ...recentFiles
                .take(3)
                .map(
                  (file) => TextButton.icon(
                    onPressed: () => onUseRecentFile(file),
                    icon: const Icon(Icons.history_rounded, size: 16),
                    label: Text(
                      file.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

class _PendingPoDocumentTile extends StatelessWidget {
  const _PendingPoDocumentTile({
    required this.document,
    required this.onRemove,
    required this.onRetry,
  });

  final _PendingPoDocument document;
  final VoidCallback onRemove;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final statusColor = switch (document.status) {
      PoUploadStatus.pending => SoftErpTheme.textSecondary,
      PoUploadStatus.uploading => SoftErpTheme.accent,
      PoUploadStatus.uploaded => SoftErpTheme.adapt(const Color(0xFF15803D)),
      PoUploadStatus.failed => SoftErpTheme.adapt(const Color(0xFFB91C1C)),
    };
    final statusText = switch (document.status) {
      PoUploadStatus.pending => 'Pending',
      PoUploadStatus.uploading => 'Uploading',
      PoUploadStatus.uploaded => 'Uploaded',
      PoUploadStatus.failed => 'Failed',
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SoftErpTheme.inputFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        children: [
          Icon(
            document.contentType == 'application/pdf'
                ? Icons.picture_as_pdf_outlined
                : Icons.image_outlined,
            color: SoftErpTheme.accentInk,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  document.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: SoftErpTheme.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${_formatFileSize(document.sizeBytes)} • $statusText',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: statusColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (document.errorMessage != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    document.errorMessage!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: SoftErpTheme.adapt(const Color(0xFFB91C1C)),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (document.status == PoUploadStatus.failed)
            IconButton(
              onPressed: onRetry,
              tooltip: 'Retry upload',
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          IconButton(
            onPressed: document.status == PoUploadStatus.uploading
                ? null
                : onRemove,
            tooltip: 'Remove',
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
        ],
      ),
    );
  }
}

class _OrderItemsHeader extends StatelessWidget {
  const _OrderItemsHeader({required this.showCompletionDate});

  static const double _columnGap = 14;
  static const double _actionSlotWidth = 50;
  final bool showCompletionDate;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: SoftErpTheme.textPrimary,
      fontSize: 12,
      fontWeight: FontWeight.w700,
    );
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF3EFFD)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(flex: 28, child: Text('Item', style: style)),
          const SizedBox(width: _OrderItemsHeader._columnGap),
          Expanded(flex: 18, child: Text('Client Code', style: style)),
          const SizedBox(width: _OrderItemsHeader._columnGap),
          Expanded(flex: 12, child: Text('Qty', style: style)),
          const SizedBox(width: _OrderItemsHeader._columnGap),
          Expanded(flex: 18, child: Text('Unit', style: style)),
          if (showCompletionDate) ...[
            const SizedBox(width: _OrderItemsHeader._columnGap),
            Expanded(
              flex: 24,
              child: Text('Completion Date', style: style),
            ),
          ],
          const SizedBox(width: _OrderItemsHeader._actionSlotWidth),
        ],
      ),
    );
  }
}

/// Placeholder for a column that does not apply to this row yet.
class _InertCell extends StatelessWidget {
  const _InertCell();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Text(
        '—',
        style: TextStyle(color: SoftErpTheme.textSecondary, fontSize: 14),
      ),
    );
  }
}

class _OrderItemsRow extends StatelessWidget {
  const _OrderItemsRow({
    required this.itemField,
    required this.clientCodeField,
    required this.quantityField,
    required this.unitField,
    this.completionDateField,
    this.onHistory,
    this.onDuplicate,
    this.onDelete,
  });

  final Widget itemField;
  final Widget clientCodeField;
  final Widget quantityField;
  final Widget unitField;
  final Widget? completionDateField;
  final VoidCallback? onHistory;
  final VoidCallback? onDuplicate;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFF0EEF8))),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 28, child: itemField),
          const SizedBox(width: _OrderItemsHeader._columnGap),
          Expanded(flex: 18, child: clientCodeField),
          const SizedBox(width: _OrderItemsHeader._columnGap),
          Expanded(flex: 12, child: quantityField),
          const SizedBox(width: _OrderItemsHeader._columnGap),
          Expanded(flex: 18, child: unitField),
          if (completionDateField != null) ...[
            const SizedBox(width: _OrderItemsHeader._columnGap),
            Expanded(flex: 24, child: completionDateField!),
          ],
          const SizedBox(width: 12),
          SizedBox(
            width: 108,
            height: 52,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (onHistory != null)
                  Tooltip(
                    message: 'Fetch from history',
                    child: InkWell(
                      onTap: onHistory,
                      borderRadius: BorderRadius.circular(16),
                      child: SizedBox(
                        width: 32,
                        height: 32,
                        child: Icon(
                          Icons.history_rounded,
                          size: 18,
                          color: SoftErpTheme.accentInk,
                        ),
                      ),
                    ),
                  ),
                if (onDuplicate != null)
                  Tooltip(
                    message: 'Duplicate item',
                    child: InkWell(
                      onTap: onDuplicate,
                      borderRadius: BorderRadius.circular(16),
                      child: SizedBox(
                        width: 32,
                        height: 32,
                        child: Icon(
                          Icons.copy_rounded,
                          size: 18,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ),
                  ),
                Tooltip(
                  message: 'Remove item',
                  child: InkWell(
                    onTap: onDelete,
                    borderRadius: BorderRadius.circular(16),
                    child: SizedBox(
                      width: 32,
                      height: 32,
                      child: Icon(
                        Icons.delete_outline_rounded,
                        size: 18,
                        color: SoftErpTheme.adaptInk(const Color(0xFFEF4444)),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ItemWiseCompletionToggle extends StatefulWidget {
  const _ItemWiseCompletionToggle({
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool?> onChanged;

  @override
  State<_ItemWiseCompletionToggle> createState() =>
      _ItemWiseCompletionToggleState();
}

class _ItemWiseCompletionToggleState extends State<_ItemWiseCompletionToggle> {
  bool _focused = false;

  void _toggle() => widget.onChanged(!widget.value);

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (intent) {
            _toggle();
            return null;
          },
        ),
      },
      onShowFocusHighlight: (focused) {
        setState(() {
          _focused = focused;
        });
      },
      child: InkWell(
        onTap: _toggle,
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _focused ? SoftErpTheme.accent : Colors.transparent,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: ExcludeFocus(
                  child: Checkbox(
                    value: widget.value,
                    onChanged: widget.onChanged,
                    activeColor: SoftErpTheme.accent,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    side: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD4CEFA))),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Enable Item Wise Completion Date',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 11,
                    height: 1.25,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Items / Sets switch beside the order-lines heading.
class _OrderModeToggle extends StatelessWidget {
  const _OrderModeToggle({required this.setMode, required this.onChanged});

  final bool setMode;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget half(String label, IconData icon, bool value) {
      final active = setMode == value;
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => onChanged(value),
          borderRadius: BorderRadius.circular(999),
          child: Ink(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: active ? SoftErpTheme.accent : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: active ? Colors.white : SoftErpTheme.textSecondary,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    color: active ? Colors.white : SoftErpTheme.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey<String>('orders-editor-mode-toggle'),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurfaceAlt,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          half('Items', Icons.inventory_outlined, false),
          half('Sets', Icons.inventory_2_outlined, true),
        ],
      ),
    );
  }
}

class _AddOrderItemButton extends StatelessWidget {
  const _AddOrderItemButton({
    required this.onPressed,
    this.label = 'Add More Items',
    this.icon = Icons.add_rounded,
  });

  final VoidCallback onPressed;
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          foregroundColor: SoftErpTheme.accentInk,
          backgroundColor: SoftErpTheme.adaptFill(const Color(0xFFFDFCFF)),
          side: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD4CEFA))),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          alignment: Alignment.centerLeft,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

class _OrderEditorFooterButton extends StatelessWidget {
  const _OrderEditorFooterButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isPrimary = false,
    this.isLoading = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool isPrimary;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final width = switch (label) {
      'Save Draft' => 124.0,
      'Cancel' || 'Save' => 96.0,
      _ => 112.0,
    };
    return SizedBox(
      width: width,
      height: 44,
      child: FilledButton(
        onPressed: isLoading ? null : onPressed,
        style: FilledButton.styleFrom(
          elevation: 0,
          backgroundColor: isPrimary ? SoftErpTheme.accent : SoftErpTheme.cardSurface,
          disabledBackgroundColor: isPrimary
              ? SoftErpTheme.accent.withValues(alpha: 0.45)
              : SoftErpTheme.cardSurface,
          foregroundColor: isPrimary ? Colors.white : SoftErpTheme.textPrimary,
          disabledForegroundColor: isPrimary
              ? Colors.white70
              : SoftErpTheme.textSecondary,
          side: BorderSide(
            color: isPrimary ? SoftErpTheme.accent : SoftErpTheme.borderStrong,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
        child: isLoading
            ? SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    isPrimary ? Colors.white : SoftErpTheme.textSecondary,
                  ),
                ),
              )
            : Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
              ),
      ),
    );
  }
}

typedef _OrderEditorField = LabelledField;

class _DateField extends StatelessWidget {
  const _DateField({
    super.key,
    required this.label,
    required this.controller,
    required this.onTap,
  });

  final String label;
  final TextEditingController controller;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _OrderEditorField(
      label: label,
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.enter): onTap,
          const SingleActivator(LogicalKeyboardKey.numpadEnter): onTap,
          const SingleActivator(LogicalKeyboardKey.space): onTap,
        },
        child: TextFormField(
          key: key,
          controller: controller,
          readOnly: true,
          onTap: onTap,
          decoration: InputDecoration(
            hintText: 'Enter',
            hintStyle: TextStyle(
              color: SoftErpTheme.textSecondary,
              fontSize: 14,
            ),
            filled: true,
            fillColor: SoftErpTheme.cardSurfaceAlt,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 13,
            ),
            suffixIcon: Icon(
              Icons.calendar_today_outlined,
              size: 18,
              color: SoftErpTheme.textSecondary,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: SoftErpTheme.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: SoftErpTheme.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: SoftErpTheme.accent),
            ),
          ),
        ),
      ),
    );
  }
}

class _DependencyMessage extends StatelessWidget {
  const _DependencyMessage({
    required this.hasClients,
    required this.hasItems,
    required this.hasUnits,
  });

  final bool hasClients;
  final bool hasItems;
  final bool hasUnits;

  @override
  Widget build(BuildContext context) {
    final missing = <String>[
      if (!hasClients) 'at least one active client',
      if (!hasItems) 'at least one active item',
      if (!hasUnits) 'at least one active unit',
    ].join(' and ');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SoftErpTheme.warningBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE6CC9D))),
      ),
      child: Text(
        'Orders need $missing before a record can be created.',
        style: Theme.of(
          context,
        ).textTheme.bodyMedium?.copyWith(color: SoftErpTheme.warningText),
      ),
    );
  }
}

class _OrderSummary {
  const _OrderSummary({
    required this.total,
    required this.draft,
    required this.notStarted,
    required this.inProgress,
    required this.completed,
    required this.delayed,
  });

  final int total;
  final int draft;
  final int notStarted;
  final int inProgress;
  final int completed;
  final int delayed;

  factory _OrderSummary.fromOrders(List<OrderEntry> orders) {
    var draft = 0;
    var notStarted = 0;
    var inProgress = 0;
    var completed = 0;
    var delayed = 0;

    for (final order in orders) {
      switch (order.status) {
        case OrderStatus.draft:
          draft += 1;
        case OrderStatus.notStarted:
          notStarted += 1;
        case OrderStatus.inProgress:
          inProgress += 1;
        case OrderStatus.completed:
          completed += 1;
        case OrderStatus.delayed:
          delayed += 1;
      }
    }

    return _OrderSummary(
      total: orders.length,
      draft: draft,
      notStarted: notStarted,
      inProgress: inProgress,
      completed: completed,
      delayed: delayed,
    );
  }
}

class _MenuValue<T> {
  const _MenuValue({required this.value, required this.label});

  final T value;
  final String label;
}

extension on OrderStatus {
  String get label {
    return switch (this) {
      OrderStatus.draft => 'Draft',
      OrderStatus.notStarted => 'Not Started',
      OrderStatus.inProgress => 'In Progress',
      OrderStatus.completed => 'Completed',
      OrderStatus.delayed => 'Delayed',
    };
  }
}

class _GlobalItemHistoryDialog extends StatefulWidget {
  const _GlobalItemHistoryDialog({required this.history, this.clientName});

  final List<OrderEntry> history;
  final String? clientName;

  @override
  State<_GlobalItemHistoryDialog> createState() =>
      _GlobalItemHistoryDialogState();
}

class _GlobalItemHistoryDialogState extends State<_GlobalItemHistoryDialog> {
  String _searchQuery = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.history.where((e) {
      final query = _searchQuery.toLowerCase();
      return e.itemName.toLowerCase().contains(query) ||
          e.variationPathLabel.toLowerCase().contains(query);
    }).toList();

    return AlertDialog(
      title: Text(
        widget.clientName != null && widget.clientName!.isNotEmpty
            ? '${widget.clientName} Past Order'
            : 'Past Order',
      ),
      content: SizedBox(
        width: 600,
        height: 400,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                hintText: 'Search items or variations...',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (val) => setState(() => _searchQuery = val),
            ),
            const SizedBox(height: 16),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('No matches found.'))
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (context, index) => const Divider(),
                      itemBuilder: (context, index) {
                        final entry = filtered[index];
                        return ListTile(
                          title: Text(entry.itemName),
                          subtitle: Text(entry.variationPathLabel),
                          trailing: const Icon(
                            Icons.arrow_forward_ios_rounded,
                            size: 16,
                          ),
                          onTap: () => Navigator.pop(context, entry),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

_OrderUrgency _resolveOrderUrgency(OrderEntry entry) {
  if (entry.status == OrderStatus.completed || entry.endDate == null) {
    return _OrderUrgency.none;
  }
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final dueDate = DateTime(
    entry.endDate!.year,
    entry.endDate!.month,
    entry.endDate!.day,
  );
  if (dueDate.isBefore(today)) {
    return _OrderUrgency.overdue;
  }
  final nearDueDate = today.add(const Duration(days: 3));
  if (!dueDate.isAfter(nearDueDate)) {
    return _OrderUrgency.nearDue;
  }
  return _OrderUrgency.none;
}

int _urgencyWeight(_OrderUrgency urgency) {
  return switch (urgency) {
    _OrderUrgency.overdue => 3,
    _OrderUrgency.nearDue => 2,
    _OrderUrgency.none => 1,
  };
}

int _statusPriorityWeight(OrderStatus status) {
  // BUG-05: delayed orders are explicitly behind schedule and should surface
  // above unstarted/draft orders. Give them the same weight as inProgress.
  return switch (status) {
    OrderStatus.inProgress => 3,
    OrderStatus.delayed => 3,
    OrderStatus.notStarted => 2,
    OrderStatus.draft => 2,
    OrderStatus.completed => 0,
  };
}

enum _OrderUrgency { none, nearDue, overdue }

class _OrderCreateUnitDialog extends StatefulWidget {
  const _OrderCreateUnitDialog({
    required this.initialSymbol,
    required this.item,
    required this.primaryUnit,
  });

  final String initialSymbol;
  final ItemDefinition item;
  final UnitDefinition? primaryUnit;

  @override
  State<_OrderCreateUnitDialog> createState() => _OrderCreateUnitDialogState();
}

class _OrderCreateUnitDialogState extends State<_OrderCreateUnitDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _symbolController;
  late final TextEditingController _factorController;
  bool _isCreating = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialSymbol);
    _symbolController = TextEditingController(text: widget.initialSymbol);
    _factorController = TextEditingController(text: '1');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _symbolController.dispose();
    _factorController.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    setState(() => _isCreating = true);

    final provider = context.read<UnitsProvider>();
    final unitsPerPrimary = double.parse(_factorController.text.trim());

    try {
      final newUnit = await provider.createUnit(
        CreateUnitInput(
          name: _nameController.text.trim(),
          symbol: _symbolController.text.trim(),
        ),
      );
      if (!mounted) {
        return;
      }
      if (newUnit == null) {
        showAppSnack(
          SnackBar(
            content: Text(provider.errorMessage ?? 'Could not create unit.'),
          ),
        );
        return;
      }
      Navigator.of(context).pop(
        _OrderUnitConversionResult(
          unit: newUnit,
          unitsPerPrimary: unitsPerPrimary,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isCreating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final primaryLabel = widget.primaryUnit?.displayLabel ?? 'primary unit';
    final symbolLabel = _symbolController.text.trim().isEmpty
        ? 'new unit'
        : _symbolController.text.trim();

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 32),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Create new unit',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: SoftErpTheme.textPrimary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                      tooltip: 'Close',
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Created once in master data and made available for '
                  '${widget.item.displayName} right away.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: SoftErpTheme.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        key: const ValueKey<String>(
                          'orders-create-unit-name-field',
                        ),
                        controller: _nameController,
                        textInputAction: TextInputAction.next,
                        decoration: _unitDialogDecoration(
                          context,
                          labelText: 'Unit Name',
                          hintText: 'e.g. Kilograms',
                        ),
                        validator: (value) => (value?.trim().isEmpty ?? true)
                            ? 'Name is required'
                            : null,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        key: const ValueKey<String>(
                          'orders-create-unit-symbol-field',
                        ),
                        controller: _symbolController,
                        textInputAction: TextInputAction.next,
                        onChanged: (_) => setState(() {}),
                        decoration: _unitDialogDecoration(
                          context,
                          labelText: 'Symbol',
                          hintText: 'e.g. kgs',
                        ),
                        validator: (value) => (value?.trim().isEmpty ?? true)
                            ? 'Symbol is required'
                            : null,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                TextFormField(
                  key: const ValueKey<String>(
                    'orders-create-unit-factor-field',
                  ),
                  controller: _factorController,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  ],
                  onFieldSubmitted: (_) => _create(),
                  decoration: _unitDialogDecoration(
                    context,
                    hintText: 'Example: 0.25',
                    labelText: '1 $primaryLabel equals how many $symbolLabel?',
                  ),
                  validator: (value) {
                    final parsed = double.tryParse((value ?? '').trim());
                    if (parsed == null || parsed <= 0) {
                      return 'Enter a number greater than zero.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    AppButton(
                      label: 'Cancel',
                      variant: AppButtonVariant.secondary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 10),
                    AppButton(
                      key: const ValueKey<String>('orders-create-unit-save'),
                      label: 'Create & Use',
                      isLoading: _isCreating,
                      onPressed: _create,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
