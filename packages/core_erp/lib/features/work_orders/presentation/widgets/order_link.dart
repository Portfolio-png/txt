import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/navigation/app_navigation.dart';
import '../../../orders/presentation/providers/orders_provider.dart';
import '../../domain/work_order_models.dart';

/// From a part in Production to the order it came from, with the order's
/// window open (owner, 2026-12-14: "give that order button so I can go back
/// to the order … to and fro"). The way back is the order's own button to
/// Production.
class OrderLink extends StatelessWidget {
  const OrderLink({super.key, required this.part, this.outlined = false});

  final WorkOrderRecord part;

  /// Drawn as the outlined buttons it stands among.
  final bool outlined;

  void _open(BuildContext context) {
    // By its line: an order's number can be changed after its parts were
    // given theirs.
    context.read<OrdersProvider>().openOnLine(part.orderItemId);
    context.read<AppNavigation>().select('orders');
  }

  @override
  Widget build(BuildContext context) {
    const label = Text('Order', style: TextStyle(fontSize: 14));
    const icon = Icon(Icons.receipt_long_outlined, size: 18);
    return Tooltip(
      message: part.orderNo.isEmpty ? 'Open its order' : 'Open ${part.orderNo}',
      child: outlined
          ? OutlinedButton.icon(
              onPressed: () => _open(context),
              icon: icon,
              label: label,
            )
          : TextButton.icon(
              onPressed: () => _open(context),
              icon: icon,
              label: label,
            ),
    );
  }
}
