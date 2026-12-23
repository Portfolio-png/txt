import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';

/// Opens and closes the panel beside an order's details window.
abstract class OrderSidePanelController {
  /// Shows [builder]'s panel beside the window, for [id]; another panel
  /// open is replaced.
  void open(Object id, WidgetBuilder builder);

  /// Closes the panel, if it is still the one for [id] when given.
  void close([Object? id]);
}

/// The order's details window and the panel that opens beside it (owner,
/// 2026-12-23: "shift this dialog to the left and show a little panel"):
/// while a panel is open the window gives up room on its right for it, and
/// the two stay centred together. Where there is no room beside it (a
/// phone), the panel lies over the window's right side.
///
/// The window keeps its place in the tree whether a panel is open or not,
/// so its tab and scroll are kept.
class OrderSidePanelHost extends StatefulWidget {
  const OrderSidePanelHost({
    super.key,
    required this.maxWidth,
    required this.height,
    required this.child,
    this.width = 1440,
  });

  /// The room the window and panel have together.
  final double maxWidth;
  final double height;

  /// The window's width with no panel open.
  final double width;
  final Widget child;

  static const double panelWidth = 416;
  static const double gap = 16;

  /// Narrowest the window gets for a panel to open beside it.
  static const double narrowest = 900;

  /// The controller of the window around [context]; null outside one.
  static OrderSidePanelController? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_OrderSidePanelScope>()
      ?.controller;

  /// What the open panel is for; null when none is open.
  static Object? openIdOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_OrderSidePanelScope>()
      ?.openId;

  @override
  State<OrderSidePanelHost> createState() => _OrderSidePanelHostState();
}

class _OrderSidePanelHostState extends State<OrderSidePanelHost>
    implements OrderSidePanelController {
  Object? _id;
  WidgetBuilder? _builder;

  @override
  void open(Object id, WidgetBuilder builder) {
    setState(() {
      _id = id;
      _builder = builder;
    });
  }

  @override
  void close([Object? id]) {
    if (!mounted || _builder == null) return;
    if (id != null && id != _id) return;
    setState(() {
      _id = null;
      _builder = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    const panelWidth = OrderSidePanelHost.panelWidth;
    const gap = OrderSidePanelHost.gap;
    final builder = _builder;
    final beside =
        widget.maxWidth >= OrderSidePanelHost.narrowest + gap + panelWidth;
    final windowWidth = builder != null && beside
        ? math.min(widget.width, widget.maxWidth - gap - panelWidth)
        : math.min(widget.width, widget.maxWidth);
    final panel = builder == null
        ? null
        : SizedBox(
            key: const ValueKey<String>('order_side_panel'),
            width: math.min(panelWidth, widget.maxWidth),
            height: widget.height,
            child: Material(
              color: Colors.transparent,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: SoftErpTheme.cardSurface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: SoftErpTheme.border),
                  boxShadow: SoftErpTheme.raisedShadow,
                ),
                child: KeyedSubtree(
                  key: ValueKey<Object?>(_id),
                  child: Builder(builder: builder),
                ),
              ),
            ),
          );
    return _OrderSidePanelScope(
      controller: this,
      openId: _id,
      child: Stack(
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: windowWidth,
                height: widget.height,
                child: widget.child,
              ),
              if (panel != null && beside) ...[
                const SizedBox(width: gap),
                panel,
              ],
            ],
          ),
          if (panel != null && !beside)
            Positioned(top: 0, right: 0, bottom: 0, child: panel),
        ],
      ),
    );
  }
}

class _OrderSidePanelScope extends InheritedWidget {
  const _OrderSidePanelScope({
    required this.controller,
    required this.openId,
    required super.child,
  });

  final OrderSidePanelController controller;
  final Object? openId;

  @override
  bool updateShouldNotify(_OrderSidePanelScope old) => old.openId != openId;
}
