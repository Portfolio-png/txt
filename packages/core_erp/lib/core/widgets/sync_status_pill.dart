import 'dart:async';

import 'package:flutter/material.dart';

import '../services/socket_service.dart';
import '../sync/outbox.dart';
import '../sync/outbox_session.dart';
import '../theme/soft_erp_theme.dart';

/// How this computer's saves stand with the server, in one line
/// (Docs/architecture/18-local-first-writes.md): *All saved* · *Saving 3…* ·
/// *Offline — 5 waiting* · *2 not saved*.
///
/// Every Save finishes on this computer; this is where a person sees that the
/// queue is getting them to the server, and where a refusal shows.
class SyncStatusPill extends StatefulWidget {
  const SyncStatusPill({
    super.key,
    this.compact = false,
    this.onOpenRefused,
    this.onOpenDetails,
    this.counts,
    this.live,
  });

  /// Icon only (a collapsed sidebar).
  final bool compact;

  /// Tapped while something was refused: open the Action Center's list.
  final VoidCallback? onOpenRefused;

  /// Tapped otherwise: open Sync Health.
  final VoidCallback? onOpenDetails;

  /// For tests: what the queue holds, instead of the signed-in user's outbox.
  final Future<SyncCounts> Function()? counts;

  /// For tests: whether the server is reachable.
  final ValueNotifier<bool>? live;

  @override
  State<SyncStatusPill> createState() => _SyncStatusPillState();
}

/// What the queue holds: writes still to send, and writes the server refused.
class SyncCounts {
  const SyncCounts({this.waiting = 0, this.refused = 0});
  final int waiting;
  final int refused;

  static Future<SyncCounts> ofOutbox() async {
    final store = OutboxSession.instance.engine?.store;
    if (store == null) return const SyncCounts();
    final entries = await store.unsettled();
    return SyncCounts(
      waiting: entries.where((e) => e.status != OutboxStatus.conflict).length,
      refused: entries.where((e) => e.status == OutboxStatus.conflict).length,
    );
  }
}

class _SyncStatusPillState extends State<SyncStatusPill> {
  SyncCounts _counts = const SyncCounts();
  StreamSubscription<void>? _changes;

  ValueNotifier<bool> get _live =>
      widget.live ?? SocketService.instance.streamLive;

  @override
  void initState() {
    super.initState();
    _changes = OutboxSession.instance.changes.listen((_) => _reload());
    _live.addListener(_onLive);
    _reload();
  }

  @override
  void didUpdateWidget(covariant SyncStatusPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.live != widget.live) {
      (oldWidget.live ?? SocketService.instance.streamLive).removeListener(
        _onLive,
      );
      _live.addListener(_onLive);
    }
    if (oldWidget.counts != widget.counts) _reload();
  }

  @override
  void dispose() {
    _changes?.cancel();
    _live.removeListener(_onLive);
    super.dispose();
  }

  void _onLive() {
    if (mounted) setState(() {});
  }

  Future<void> _reload() async {
    final counts = await (widget.counts ?? SyncCounts.ofOutbox)();
    if (!mounted) return;
    setState(() => _counts = counts);
  }

  @override
  Widget build(BuildContext context) {
    final live = _live.value;
    final (
      IconData icon,
      String text,
      Color ink,
      Color fill,
    ) = switch (_counts) {
      SyncCounts(refused: > 0) => (
        Icons.error_outline_rounded,
        '${_counts.refused} not saved',
        SoftErpTheme.dangerText,
        SoftErpTheme.dangerBg,
      ),
      SyncCounts(waiting: > 0) when !live => (
        Icons.cloud_off_rounded,
        'Offline — ${_counts.waiting} waiting',
        SoftErpTheme.warningText,
        SoftErpTheme.warningBg,
      ),
      SyncCounts(waiting: > 0) => (
        Icons.cloud_upload_outlined,
        'Saving ${_counts.waiting}…',
        SoftErpTheme.infoText,
        SoftErpTheme.infoBg,
      ),
      _ when !live => (
        Icons.cloud_off_rounded,
        'Offline — all saved here',
        SoftErpTheme.textSecondary,
        SoftErpTheme.cardSurfaceAlt,
      ),
      _ => (
        Icons.cloud_done_outlined,
        'All saved',
        SoftErpTheme.successText,
        SoftErpTheme.successBg,
      ),
    };
    final onTap = _counts.refused > 0
        ? widget.onOpenRefused
        : widget.onOpenDetails;
    final tooltip = _counts.refused > 0
        ? 'The server refused ${_counts.refused} save(s). Open the Action Center to fix or discard them.'
        : _counts.waiting > 0
        ? 'Saved on this computer. Being sent to the server in the background.'
        : 'Everything saved here has reached the server.';
    final body = widget.compact
        ? Icon(icon, size: 22, color: ink)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: ink),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  text,
                  key: const ValueKey<String>('sync-status-text'),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: ink,
                  ),
                ),
              ),
            ],
          );
    return Tooltip(
      message: tooltip,
      child: Material(
        color: fill,
        borderRadius: BorderRadius.circular(30),
        child: InkWell(
          key: const ValueKey<String>('sync-status-pill'),
          borderRadius: BorderRadius.circular(30),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 10 : 14,
              vertical: 9,
            ),
            child: body,
          ),
        ),
      ),
    );
  }
}
