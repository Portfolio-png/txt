import 'package:flutter/material.dart';

import '../theme/soft_erp_theme.dart';

/// A form's field with its name above it: how New Order says Client Name,
/// and everything else it asks.
class LabelledField extends StatelessWidget {
  const LabelledField({
    super.key,
    required this.label,
    required this.child,
    this.actions = const <Widget>[],
  });

  final String label;
  final Widget child;

  /// [FieldNameButton]s at the end of the name's line.
  final List<Widget> actions;

  static TextStyle? labelStyle(BuildContext context) => Theme.of(context)
      .textTheme
      .bodySmall
      ?.copyWith(fontSize: 14, color: SoftErpTheme.textSecondary);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (actions.isEmpty)
          Text(label, style: labelStyle(context))
        else
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: labelStyle(context),
                ),
              ),
              ...actions,
            ],
          ),
        const SizedBox(height: 4),
        child,
      ],
    );
  }
}

/// A small button that shares its line with a field's name.
class FieldNameButton extends StatelessWidget {
  const FieldNameButton({
    super.key,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.icon = Icons.add,
  });

  final String label;
  final String tooltip;

  /// Null draws it disabled; [tooltip] then says why.
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 24),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon, size: 18),
      label: Text(label, style: const TextStyle(fontSize: 14)),
    ),
  );
}

/// The box a [LabelledField] holds: soft, rounded, its hint inside it.
/// [suffix] is drawn at its end in place of [suffixIcon].
InputDecoration labelledFieldDecoration({
  String? hintText,
  String? errorText,
  String? helperText,
  IconData? suffixIcon,
  VoidCallback? onSuffixTap,
  Widget? suffix,
}) {
  OutlineInputBorder border(Color color) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: BorderSide(color: color),
  );
  return InputDecoration(
    hintText: hintText,
    helperText: helperText,
    helperStyle: TextStyle(
      color: SoftErpTheme.accentDeeper,
      fontSize: 11,
      fontWeight: FontWeight.w700,
    ),
    hintStyle: TextStyle(color: SoftErpTheme.textSecondary, fontSize: 14),
    errorText: errorText,
    filled: true,
    fillColor: SoftErpTheme.cardSurfaceAlt,
    isDense: true,
    suffixIcon:
        suffix ??
        (suffixIcon == null
            ? null
            : ExcludeFocus(
                child: IconButton(
                  onPressed: onSuffixTap,
                  splashRadius: 18,
                  icon: Icon(
                    suffixIcon,
                    size: 18,
                    color: SoftErpTheme.textSecondary,
                  ),
                ),
              )),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    border: border(SoftErpTheme.border),
    enabledBorder: border(SoftErpTheme.border),
    disabledBorder: border(SoftErpTheme.border),
    focusedBorder: border(SoftErpTheme.accent),
  );
}
