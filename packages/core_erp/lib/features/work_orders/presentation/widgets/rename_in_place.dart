import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';

/// A name that is changed where it stands (owner, 2026-12-15: "I can rename
/// then and there"): a click on it makes it a field. Enter or a click
/// elsewhere keeps what was typed, Esc leaves it as it was.
class RenameInPlace extends StatefulWidget {
  const RenameInPlace({
    super.key,
    required this.text,
    required this.style,
    required this.onRename,
    this.shown,
    this.textAlign = TextAlign.start,
    this.maxLength = 120,
  });

  /// What is changed.
  final String text;

  /// What is read while it is not being changed, when that says more: a
  /// file's name with its extension.
  final String? shown;
  final TextStyle style;
  final TextAlign textAlign;
  final int maxLength;

  /// Gives it the name typed; answers why it could not, or null when done.
  final Future<String?> Function(String typed) onRename;

  @override
  State<RenameInPlace> createState() => _RenameInPlaceState();
}

class _RenameInPlaceState extends State<RenameInPlace> {
  final TextEditingController _typed = TextEditingController();
  late final FocusNode _focus = FocusNode(debugLabel: 'rename')
    ..addListener(_left);
  bool _writing = false;
  bool _busy = false;

  @override
  void dispose() {
    _focus
      ..removeListener(_left)
      ..dispose();
    _typed.dispose();
    super.dispose();
  }

  void _left() {
    if (!_focus.hasFocus) _keep(leaving: true);
  }

  void _start() {
    _typed.value = TextEditingValue(
      text: widget.text,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.text.length),
    );
    setState(() => _writing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _stop() {
    if (mounted) setState(() => _writing = false);
  }

  Future<void> _keep({bool leaving = false}) async {
    if (!_writing || _busy) return;
    final typed = _typed.text.trim();
    if (typed.isEmpty || typed == widget.text) return _stop();
    _busy = true;
    final why = await widget.onRename(typed);
    _busy = false;
    if (!mounted) return;
    if (why == null) return _stop();
    showAppToast(context, why, kind: AppToastKind.error);
    leaving ? _stop() : _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    if (!_writing) {
      return Tooltip(
        message: '${widget.shown ?? widget.text}\nClick to rename',
        waitDuration: const Duration(milliseconds: 500),
        child: InkWell(
          onTap: _start,
          canRequestFocus: false,
          mouseCursor: SystemMouseCursors.text,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Text(
              widget.shown ?? widget.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: widget.textAlign,
              style: widget.style,
            ),
          ),
        ),
      );
    }
    OutlineInputBorder line(double width) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: BorderSide(color: SoftErpTheme.accent, width: width),
    );
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _stop},
      child: TextField(
        key: const ValueKey<String>('rename_field'),
        controller: _typed,
        focusNode: _focus,
        style: widget.style,
        textAlign: widget.textAlign,
        inputFormatters: [LengthLimitingTextInputFormatter(widget.maxLength)],
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: SoftErpTheme.cardSurface,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 4,
            vertical: 2,
          ),
          enabledBorder: line(1),
          focusedBorder: line(1.5),
        ),
        onEditingComplete: () {},
        onSubmitted: (_) => _keep(),
      ),
    );
  }
}
