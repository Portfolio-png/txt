import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../data/pipeline_alerts.dart';

/// The bell in the top bar (doc 22 S3): how many alerts are open, and pressed,
/// the alerts under it: which order, which step, how long the pieces have
/// waited and the steps still to come. An alert pressed opens its order; ×
/// puts it away. Reads [PipelineAlertsProvider] and starts it.
class PipelineAlertsBell extends StatefulWidget {
  const PipelineAlertsBell({super.key, required this.onOpen});

  /// Opens the order an alert is about.
  final void Function(BuildContext context, PipelineAlert alert) onOpen;

  @override
  State<PipelineAlertsBell> createState() => _PipelineAlertsBellState();
}

class _PipelineAlertsBellState extends State<PipelineAlertsBell> {
  final MenuController _menu = MenuController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<PipelineAlertsProvider>().start();
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<PipelineAlertsProvider>();
    final alerts = provider.alerts;
    final late = alerts.any((one) => one.kind == PipelineAlertKind.late);
    final waiting = alerts.any((one) => one.kind == PipelineAlertKind.soon);
    final badge = late
        ? SoftErpTheme.dangerText
        : waiting
        ? SoftErpTheme.warningText
        : SoftErpTheme.successText;
    return MenuAnchor(
      controller: _menu,
      alignmentOffset: const Offset(-380, 6),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(SoftErpTheme.cardSurface),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        side: WidgetStatePropertyAll(BorderSide(color: SoftErpTheme.border)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: SoftErpTheme.border),
          ),
        ),
      ),
      menuChildren: [_panel(context, provider)],
      builder: (context, menu, _) => Tooltip(
        message: alerts.isEmpty
            ? 'Alerts: none open'
            : 'Alerts: ${alerts.length} open',
        child: IconButton(
          key: const ValueKey<String>('alerts_bell'),
          onPressed: () {
            if (menu.isOpen) {
              menu.close();
            } else {
              menu.open();
              provider.refresh();
            }
          },
          style: IconButton.styleFrom(
            foregroundColor: SoftErpTheme.textSecondary,
          ),
          icon: Badge(
            key: const ValueKey<String>('alerts_badge'),
            isLabelVisible: alerts.isNotEmpty,
            backgroundColor: badge,
            textColor: Colors.white,
            label: Text(
              '${alerts.length}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
            child: Icon(
              alerts.isEmpty
                  ? Icons.notifications_none_rounded
                  : Icons.notifications_active_rounded,
              size: 22,
              color: alerts.isEmpty ? null : badge,
            ),
          ),
        ),
      ),
    );
  }

  Widget _panel(BuildContext context, PipelineAlertsProvider provider) {
    final alerts = provider.alerts;
    return SizedBox(
      key: const ValueKey<String>('alerts_panel'),
      width: 460,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 540),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
              child: Text(
                'Alerts',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: SoftErpTheme.textPrimary,
                ),
              ),
            ),
            if (provider.failed != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                child: Text(
                  provider.failed!,
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.dangerText,
                  ),
                ),
              ),
            if (alerts.isEmpty)
              Padding(
                key: const ValueKey<String>('alerts_none'),
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
                child: Text(
                  'Nothing is waiting too long.',
                  style: TextStyle(
                    fontSize: 15,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              )
            else
              // A menu measures what it holds first, which a ListView
              // cannot answer: a plain scrolling column can.
              Flexible(
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < alerts.length; i++) ...[
                        if (i > 0) const SizedBox(height: 6),
                        _row(context, provider, alerts[i]),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    PipelineAlertsProvider provider,
    PipelineAlert alert,
  ) {
    final late = alert.kind == PipelineAlertKind.late;
    final done = alert.kind == PipelineAlertKind.done;
    final ink = done
        ? SoftErpTheme.successText
        : late
        ? SoftErpTheme.dangerText
        : SoftErpTheme.warningText;
    final fill = done
        ? SoftErpTheme.successBg
        : late
        ? SoftErpTheme.dangerBg
        : SoftErpTheme.warningBg;
    final now = DateTime.now();
    final waited = pipelineWaited(now.difference(alert.waitingSince));
    final step = [
      alert.stepName,
      if (alert.machineNames.isNotEmpty) 'on ${alert.machineNames}',
    ].join(' ');
    final when = done
        ? _doneSaid(alert.message)
        : late
        ? 'waiting $waited'
        : 'waiting $waited, due in ${pipelineWaited(alert.dueAt.difference(now))}';
    return Material(
      color: SoftErpTheme.sectionSurface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: ValueKey<String>('alerts_row_${alert.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          _menu.close();
          widget.onOpen(context, alert);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: fill,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            alert.kind.label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: ink,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            '${alert.order} · ${alert.itemName}',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: SoftErpTheme.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: step,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: SoftErpTheme.textPrimary,
                            ),
                          ),
                          TextSpan(text: ', $when'),
                        ],
                      ),
                      style: TextStyle(
                        fontSize: 14,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    _NextSteps(alert.nextSteps),
                  ],
                ),
              ),
              IconButton(
                key: ValueKey<String>('alerts_dismiss_${alert.id}'),
                tooltip: 'Put away',
                onPressed: () => provider.dismiss(alert),
                icon: Icon(
                  Icons.close_rounded,
                  size: 19,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Next: Machine the parts → Inspect → Pack and ship", the arrows drawn as
/// icons as the step list draws them (not every font has "→").
class _NextSteps extends StatelessWidget {
  const _NextSteps(this.steps);

  final String steps;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary);
    final names = steps.split(' → ');
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          const TextSpan(text: 'Next: '),
          for (var i = 0; i < names.length; i++) ...[
            if (i > 0)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Icon(
                    Icons.arrow_forward_rounded,
                    size: 15,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ),
            TextSpan(text: names[i]),
          ],
        ],
      ),
    );
  }
}

/// "done by Ramesh" out of a done alert's message, or "done".
String _doneSaid(String message) =>
    RegExp(r': (done(?: by [^.]+)?)\.').firstMatch(message)?.group(1) ?? 'done';
