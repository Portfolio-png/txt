import 'dart:async';

import 'package:flutter/material.dart';

import '../sync/upload_progress.dart';
import '../theme/soft_erp_theme.dart';

/// A thin bar on a file while it goes to the server (owner, 2026-12-16: "a
/// miniature loading bar that shows the file is being uploaded"): an empty
/// track while it waits here, filling as it goes, full and green for a
/// moment once it is there, then gone. Red when it was refused. Nothing for
/// a file that was already on the server.
class UploadBar extends StatefulWidget {
  const UploadBar({
    super.key,
    required this.fileKey,
    this.storing = false,
    this.showPercent = false,
    this.progress,
  });

  /// What the file is kept under: a queued file's `paper-file-key:<id>`.
  final String fileKey;

  /// Still being read and queued here: the bar runs without a number.
  final bool storing;

  /// The percentage beside the bar, where there is room for it.
  final bool showPercent;

  /// [UploadProgress.instance] when null.
  final UploadProgress? progress;

  /// How long a full bar stays once the file is there.
  static const Duration linger = Duration(milliseconds: 1400);

  @override
  State<UploadBar> createState() => _UploadBarState();
}

class _UploadBarState extends State<UploadBar> {
  UploadProgress get _progress => widget.progress ?? UploadProgress.instance;

  /// It reached the server while this was shown, and has lingered.
  bool _gone = false;
  Timer? _linger;

  @override
  void initState() {
    super.initState();
    _progress.addListener(_heard);
    // Already there before this was drawn: nothing to show.
    _gone = _progress.ofKey(widget.fileKey)?.phase == UploadPhase.stored;
  }

  @override
  void didUpdateWidget(covariant UploadBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fileKey != widget.fileKey ||
        !identical(oldWidget.progress, widget.progress)) {
      (oldWidget.progress ?? UploadProgress.instance).removeListener(_heard);
      _progress.addListener(_heard);
      _linger?.cancel();
      _gone = _progress.ofKey(widget.fileKey)?.phase == UploadPhase.stored;
    }
  }

  @override
  void dispose() {
    _progress.removeListener(_heard);
    _linger?.cancel();
    super.dispose();
  }

  void _heard() {
    if (!mounted) return;
    final state = _progress.ofKey(widget.fileKey);
    if (state?.phase == UploadPhase.stored && !_gone && _linger == null) {
      _linger = Timer(UploadBar.linger, () {
        if (mounted) setState(() => _gone = true);
      });
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.storing ? null : _progress.ofKey(widget.fileKey);
    if (!widget.storing && (state == null || _gone)) {
      return const SizedBox.shrink();
    }
    final phase = state?.phase;
    final colour = switch (phase) {
      UploadPhase.stored => SoftErpTheme.adapt(const Color(0xFF16A34A)),
      UploadPhase.refused => SoftErpTheme.adapt(const Color(0xFFDC2626)),
      _ => SoftErpTheme.accentDarkInk,
    };
    final said = switch (phase) {
      null => 'Getting it ready',
      UploadPhase.waiting => 'Waiting to upload',
      UploadPhase.sending => 'Uploading · ${state!.percent}%',
      UploadPhase.stored => 'Uploaded',
      UploadPhase.refused => state!.why ?? 'Not uploaded',
    };
    final bar = ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: LinearProgressIndicator(
        key: ValueKey<String>('upload_bar_${widget.fileKey}'),
        minHeight: 4,
        value: phase == UploadPhase.refused ? 1 : state?.fraction,
        color: colour,
        backgroundColor: SoftErpTheme.border,
      ),
    );
    return Tooltip(
      message: said,
      child: widget.showPercent && phase == UploadPhase.sending
          ? Row(
              children: [
                Expanded(child: bar),
                const SizedBox(width: 8),
                Text(
                  '${state!.percent}%',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              ],
            )
          : bar,
    );
  }
}

/// [UploadBar] under a file's name, with the percentage, and the room above
/// it only while there is a bar.
class UploadBarSlot extends StatelessWidget {
  const UploadBarSlot({super.key, required this.fileKey, this.storing = false});

  final String fileKey;
  final bool storing;

  @override
  Widget build(BuildContext context) {
    if (!storing && UploadProgress.entryOfKey(fileKey) == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: UploadBar(fileKey: fileKey, storing: storing, showPercent: true),
    );
  }
}
