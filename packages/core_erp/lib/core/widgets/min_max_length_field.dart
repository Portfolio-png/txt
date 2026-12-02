import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/soft_erp_theme.dart';

/// A measurement from a minimum to a maximum in one box (owner, 2026-12-02:
/// "these length and breadth fields have min and max … can we split the field
/// so that it saves space? min | ____ | ____ | max"):
///
///   ┌ Length ───────────────────────────────┐
///   │ min  100     │     300  max        mm │
///   └───────────────────────────────────────┘
///
/// The unit sits inside the box, as the raw-material length field has it. The
/// two halves are ordinary text boxes keyed [minKey] and [maxKey], so a form's
/// Enter route (EnterChainScope) can step min → max → on.
class MinMaxLengthField extends StatefulWidget {
  const MinMaxLengthField({
    super.key,
    required this.label,
    required this.minController,
    required this.maxController,
    required this.minKey,
    required this.maxKey,
    this.unit = 'mm',
    this.errorText,
    this.enabled = true,
    this.onChanged,
  });

  final String label;
  final TextEditingController minController;
  final TextEditingController maxController;
  final Key minKey;
  final Key maxKey;
  final String unit;

  /// What is wrong with what was typed, under the box.
  final String? errorText;
  final bool enabled;
  final VoidCallback? onChanged;

  @override
  State<MinMaxLengthField> createState() => _MinMaxLengthFieldState();
}

class _MinMaxLengthFieldState extends State<MinMaxLengthField> {
  bool _focused = false;

  static const TextStyle _value = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w700,
    color: SoftErpTheme.textPrimary,
  );
  static const TextStyle _end = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    color: SoftErpTheme.textSecondary,
  );

  Widget _half(Key key, TextEditingController controller, {required bool right}) {
    return TextField(
      key: key,
      controller: controller,
      enabled: widget.enabled,
      textAlign: right ? TextAlign.right : TextAlign.left,
      style: _value,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
      onChanged: (_) => widget.onChanged?.call(),
      decoration: const InputDecoration.collapsed(hintText: '—', hintStyle: _end),
    );
  }

  @override
  Widget build(BuildContext context) {
    final empty =
        widget.minController.text.isEmpty && widget.maxController.text.isEmpty;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: InputDecorator(
        isFocused: _focused,
        isEmpty: empty && !_focused,
        decoration: InputDecoration(
          labelText: widget.label,
          isDense: true,
          errorText: widget.errorText,
          // Always floated: "min" and "max" are inside, so the label stays on
          // the border rather than sitting over them.
          floatingLabelBehavior: FloatingLabelBehavior.always,
          enabled: widget.enabled,
          contentPadding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
        ),
        child: Row(
          children: [
            const Text('min', style: _end),
            const SizedBox(width: 8),
            Expanded(child: _half(widget.minKey, widget.minController, right: false)),
            Container(
              width: 1,
              height: 20,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              color: SoftErpTheme.border,
            ),
            Expanded(child: _half(widget.maxKey, widget.maxController, right: true)),
            const SizedBox(width: 8),
            const Text('max', style: _end),
            const SizedBox(width: 10),
            Text(
              widget.unit,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                color: SoftErpTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
