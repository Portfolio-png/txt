import 'package:core_erp/core/navigation/app_navigation.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:core_erp/core/widgets/app_button.dart';
import 'package:core_erp/core/widgets/app_card.dart';
import 'package:core_erp/core/widgets/app_section_title.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Other ways to show CNC orders than the order book
/// (owner, 2026-12-12: "if there is more good ways to show this, then please
/// show me that in PM tab").
///
/// Sample orders only: nothing here reads or writes the real ones. It is for
/// choosing a layout, and the one chosen is then built on the real data.
class PMCncOrderLayoutsSection extends StatefulWidget {
  const PMCncOrderLayoutsSection({super.key});

  @override
  State<PMCncOrderLayoutsSection> createState() =>
      _PMCncOrderLayoutsSectionState();
}

class _SampleOrder {
  const _SampleOrder({
    required this.part,
    required this.client,
    required this.pieces,
    required this.made,
    required this.po,
    required this.poDate,
    required this.program,
    required this.tools,
    required this.machine,
  });

  final String part;
  final String client;
  final int pieces;
  final int made;
  final String po;
  final String poDate;

  /// Empty: the program is not written yet.
  final String program;
  final String tools;

  /// Empty: not placed on a machine yet.
  final String machine;

  int get left => pieces - made;
}

const List<String> _machines = <String>['VMC 1', 'VMC 2', 'CNC lathe'];

const List<_SampleOrder> _orders = <_SampleOrder>[
  _SampleOrder(
    part: 'Bracket, left',
    client: 'Precision Auto',
    pieces: 200,
    made: 120,
    po: 'PO-7781',
    poDate: '10 Dec 2026',
    program: 'bracket-l.nc',
    tools: 'T1, T4, T7',
    machine: 'VMC 1',
  ),
  _SampleOrder(
    part: 'Spindle flange',
    client: 'Kiran Hydraulics',
    pieces: 500,
    made: 0,
    po: 'KH/2291',
    poDate: '11 Dec 2026',
    program: 'flange.nc',
    tools: 'T2, T3',
    machine: 'CNC lathe',
  ),
  _SampleOrder(
    part: 'Valve body',
    client: 'Precision Auto',
    pieces: 60,
    made: 0,
    po: 'PO-7790',
    poDate: '12 Dec 2026',
    program: 'valve-body.tap',
    tools: 'T1, T5, T6, T9',
    machine: 'VMC 1',
  ),
  _SampleOrder(
    part: 'Motor mount',
    client: 'Arya Motors',
    pieces: 150,
    made: 150,
    po: 'AM-118',
    poDate: '8 Dec 2026',
    program: 'mount.nc',
    tools: 'T1, T2',
    machine: 'VMC 2',
  ),
  _SampleOrder(
    part: 'Cover plate',
    client: 'Arya Motors',
    pieces: 300,
    made: 0,
    po: 'AM-121',
    poDate: '12 Dec 2026',
    program: '',
    tools: '',
    machine: '',
  ),
];

class _PMCncOrderLayoutsSectionState extends State<PMCncOrderLayoutsSection> {
  String _layout = 'board';

  static const Map<String, (String, String)> _layouts =
      <String, (String, String)>{
        'board': ('Machine board', 'Each machine a column, its orders in line'),
        'ticket': ('Job tickets', 'One card per order, everything on it'),
        'load': ('Machine load', 'How much each machine has waiting'),
      };

  static TextStyle get _body =>
      TextStyle(fontSize: 14.5, height: 1.35, color: SoftErpTheme.textPrimary);
  static TextStyle get _soft =>
      TextStyle(fontSize: 14, height: 1.35, color: SoftErpTheme.textSecondary);

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppSectionTitle(
            title: 'CNC orders: other ways to show them',
            subtitle:
                'Sample orders. Orders are made with New Order on the Orders '
                'screen.',
            trailing: AppButton(
              key: const ValueKey<String>('pm_cnc_open_intake'),
              label: 'Open Orders',
              icon: Icons.open_in_new,
              onPressed: () =>
                  context.read<AppNavigation>().select('orders'),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final entry in _layouts.entries)
                ChoiceChip(
                  key: ValueKey<String>('pm_cnc_layout_${entry.key}'),
                  label: Text(
                    entry.value.$1,
                    style: const TextStyle(fontSize: 14),
                  ),
                  selected: _layout == entry.key,
                  onSelected: (_) => setState(() => _layout = entry.key),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(_layouts[_layout]!.$2, style: _soft),
          const SizedBox(height: 16),
          switch (_layout) {
            'ticket' => _tickets(),
            'load' => _loadBars(),
            _ => _board(),
          },
        ],
      ),
    );
  }

  // --- machine board ------------------------------------------------------

  Widget _board() {
    final lanes = <String>['', ..._machines];
    return SingleChildScrollView(
      key: const ValueKey<String>('pm_cnc_board'),
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final lane in lanes)
            Container(
              width: 270,
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: SoftErpTheme.cardSurfaceAlt,
                borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
                border: Border.all(color: SoftErpTheme.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    lane.isEmpty ? 'Not placed yet' : lane,
                    style: _body.copyWith(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(_laneNote(lane), style: _soft),
                  const SizedBox(height: 10),
                  for (final order in _orders.where((o) => o.machine == lane))
                    _boardCard(order),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _laneNote(String lane) {
    final waiting = _orders
        .where((o) => o.machine == lane && o.left > 0)
        .toList();
    if (waiting.isEmpty) return lane.isEmpty ? 'Nothing waiting' : 'Free';
    final pieces = waiting.fold<int>(0, (sum, o) => sum + o.left);
    return '${waiting.length} ${waiting.length == 1 ? 'job' : 'jobs'} · '
        '$pieces pieces to make';
  }

  Widget _boardCard(_SampleOrder order) {
    final done = order.left == 0;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            order.part,
            style: _body.copyWith(fontSize: 15.5, fontWeight: FontWeight.w700),
          ),
          Text('${order.client} · ${order.po}', style: _soft),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: order.made / order.pieces,
              minHeight: 6,
              backgroundColor: SoftErpTheme.border,
              color: done ? SoftErpTheme.successText : SoftErpTheme.accent,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            done
                ? 'All ${order.pieces} made'
                : '${order.made} of ${order.pieces} made',
            style: _soft,
          ),
        ],
      ),
    );
  }

  // --- job tickets --------------------------------------------------------

  Widget _tickets() {
    return Wrap(
      key: const ValueKey<String>('pm_cnc_tickets'),
      spacing: 12,
      runSpacing: 12,
      children: [for (final order in _orders) _ticket(order)],
    );
  }

  Widget _ticketRow(String label, String value, {bool warn = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 84, child: Text(label, style: _soft)),
          Expanded(
            child: Text(
              value,
              style: _body.copyWith(
                fontWeight: FontWeight.w600,
                color: warn ? SoftErpTheme.warningText : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _ticket(_SampleOrder order) {
    return Container(
      width: 330,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: SoftErpTheme.accentSurface,
                  borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
                ),
                child: Icon(
                  Icons.view_in_ar_outlined,
                  color: SoftErpTheme.accentInk,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      order.part,
                      style: _body.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(order.client, style: _soft),
                  ],
                ),
              ),
              Text(
                '${order.pieces}',
                style: _body.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 4),
              Text('pcs', style: _soft),
            ],
          ),
          const SizedBox(height: 10),
          _ticketRow('PO', '${order.po} · ${order.poDate}'),
          _ticketRow(
            'Program',
            order.program.isEmpty
                ? 'Not written yet'
                : '${order.program} · ${order.tools}',
            warn: order.program.isEmpty,
          ),
          _ticketRow(
            'Machine',
            order.machine.isEmpty ? 'Not placed yet' : order.machine,
            warn: order.machine.isEmpty,
          ),
          _ticketRow('Made', '${order.made} of ${order.pieces}'),
        ],
      ),
    );
  }

  // --- machine load -------------------------------------------------------

  Widget _loadBars() {
    final most = _machines
        .map(
          (m) => _orders
              .where((o) => o.machine == m)
              .fold<int>(0, (sum, o) => sum + o.left),
        )
        .fold<int>(1, (a, b) => a > b ? a : b);
    return Column(
      key: const ValueKey<String>('pm_cnc_load'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final machine in _machines)
          () {
            final waiting = _orders
                .where((o) => o.machine == machine && o.left > 0)
                .toList();
            final pieces = waiting.fold<int>(0, (sum, o) => sum + o.left);
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Row(
                children: [
                  SizedBox(
                    width: 120,
                    child: Text(
                      machine,
                      style: _body.copyWith(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: SizedBox(
                            height: 22,
                            child: Row(
                              children: [
                                for (var i = 0; i < waiting.length; i += 1)
                                  Expanded(
                                    flex: waiting[i].left,
                                    child: Tooltip(
                                      message:
                                          '${waiting[i].part} · '
                                          '${waiting[i].left} pieces to make',
                                      child: Container(
                                        margin: const EdgeInsets.only(right: 2),
                                        color: i.isEven
                                            ? SoftErpTheme.accent
                                            : SoftErpTheme.accentDark,
                                      ),
                                    ),
                                  ),
                                if (most - pieces > 0)
                                  Expanded(
                                    flex: most - pieces,
                                    child: ColoredBox(
                                      color: SoftErpTheme.border,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          waiting.isEmpty
                              ? 'Free'
                              : '$pieces pieces to make · '
                                    '${waiting.map((o) => o.part).join(', ')}',
                          style: _soft,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }(),
        Text(
          'Not placed yet: '
          '${_orders.where((o) => o.machine.isEmpty).map((o) => '${o.part} (${o.pieces} pcs)').join(', ')}',
          style: _soft,
        ),
      ],
    );
  }
}
