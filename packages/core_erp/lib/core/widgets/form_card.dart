import 'package:flutter/material.dart';
import 'package:core_erp/core/media/paper_image.dart';
import 'package:flutter/services.dart';

import '../theme/soft_erp_theme.dart';

/// The horizontal, compact creation dialog the Machine master has, for any
/// master (owner, 2026-12-01: "the way we have the horizontal creation modal
/// for machine master, do that for clients, vendor — keep it horizontal with
/// minimal space"): white cards with a small badge and a title, their
/// caption only under the pointer, fields three to a row, and a column on the
/// right (photos) as tall as the cards beside it.
///
/// The badge is the app's own accent, not the machine dialog's yellow (owner,
/// 2026-12-01: "don't add that yellow color for client or vendor").
abstract final class FormCardColors {
  static Color get ink => SoftErpTheme.adaptInk(const Color(0xFF1D1D1F));
  static Color get quiet => SoftErpTheme.adapt(const Color(0xFF86868B));
}

/// One card: badge, title, a caption shown on hover, then [child].
class FormCard extends StatefulWidget {
  const FormCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.caption = '',
    this.fill = false,
    this.keyPrefix = 'form-card',
  });

  final String title;
  final IconData icon;
  final Widget child;

  /// Shown only under the pointer — calm until asked.
  final String caption;

  /// Takes the height it is given (a side column as tall as the cards beside
  /// it) instead of its content's.
  final bool fill;

  /// The card is keyed '<keyPrefix>-<title>', its caption
  /// '<keyPrefix>-caption-<title>'.
  final String keyPrefix;

  @override
  State<FormCard> createState() => _FormCardState();
}

class _FormCardState extends State<FormCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        key: ValueKey<String>('${widget.keyPrefix}-$title'),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0A000000),
              blurRadius: 2,
              offset: Offset(0, 1),
            ),
            BoxShadow(
              color: Color(0x0F000000),
              blurRadius: 24,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: SoftErpTheme.accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    widget.icon,
                    size: 17,
                    color: SoftErpTheme.accentInk,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: FormCardColors.ink,
                  ),
                ),
                const SizedBox(width: 10),
                if (widget.caption.isNotEmpty)
                  Flexible(
                    // Kept in its place, only faded: nothing moves on hover.
                    child: AnimatedOpacity(
                      key: ValueKey<String>(
                        '${widget.keyPrefix}-caption-$title',
                      ),
                      opacity: _hovered ? 1 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Text(
                        widget.caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          letterSpacing: -0.1,
                          color: FormCardColors.quiet,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (widget.fill) Expanded(child: widget.child) else widget.child,
          ],
        ),
      ),
    );
  }
}

/// A field that takes a whole row of a [FormFieldGrid] (an address).
class FormGridWide extends StatelessWidget {
  const FormGridWide({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// Fields [perRow] to a row; a [FormGridWide] takes a row of its own. A short
/// last row keeps its cells the width of the others.
class FormFieldGrid extends StatelessWidget {
  const FormFieldGrid({super.key, required this.fields, this.perRow = 3});

  final List<Widget> fields;
  final int perRow;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    var run = <Widget>[];
    void flush() {
      if (run.isEmpty) return;
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < perRow; i += 1) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(child: i < run.length ? run[i] : const SizedBox()),
            ],
          ],
        ),
      );
      run = [];
    }

    for (final field in fields) {
      if (field is FormGridWide) {
        flush();
        rows.add(field);
        continue;
      }
      run.add(field);
      if (run.length == perRow) flush();
    }
    flush();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, row) in rows.indexed) ...[
          if (i > 0) const SizedBox(height: 12),
          row,
        ],
      ],
    );
  }
}

/// The cards on the left ([main], 7 parts) and [side] on the right (3 parts),
/// [side] exactly as tall as [main]. [main] sets the height and [side] is laid
/// over the right of it — no intrinsic-height pass, which the dropdowns in
/// these forms do not survive.
class FormColumns extends StatelessWidget {
  const FormColumns({
    super.key,
    required this.main,
    required this.side,
    this.gap = 16,
  });

  final List<Widget> main;
  final Widget side;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 7,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, card) in main.indexed) ...[
                    if (i > 0) const SizedBox(height: 12),
                    card,
                  ],
                ],
              ),
            ),
            SizedBox(width: gap),
            const Spacer(flex: 3),
          ],
        ),
        Positioned.fill(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(flex: 7),
              SizedBox(width: gap),
              Expanded(flex: 3, child: side),
            ],
          ),
        ),
      ],
    );
  }
}

/// The compact text box these dialogs use: a dense label, no helper line
/// (the dialog is one screen, so every line counts), Required when asked.
class FormBox extends StatelessWidget {
  const FormBox({
    super.key,
    required this.fieldKey,
    required this.controller,
    required this.label,
    this.required = false,
    this.maxLines = 1,
    this.keyboardType,
    this.textCapitalization = TextCapitalization.none,
    this.validator,
    this.inputFormatters,
    this.hint,
    this.enabled = true,
  });

  final List<TextInputFormatter>? inputFormatters;
  final String? hint;
  final bool enabled;

  final Key fieldKey;
  final TextEditingController controller;
  final String label;
  final bool required;
  final int maxLines;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;
  final String? Function(String value)? validator;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      key: fieldKey,
      controller: controller,
      enabled: enabled,
      inputFormatters: inputFormatters,
      minLines: 1,
      maxLines: maxLines,
      // Wraps when long, but Enter still goes on: it does not start a line.
      keyboardType: keyboardType ?? TextInputType.text,
      textCapitalization: textCapitalization,
      style: const TextStyle(fontSize: 15),
      decoration: InputDecoration(
        labelText: required ? '$label *' : label,
        hintText: hint,
        isDense: true,
      ),
      validator: (value) {
        final text = (value ?? '').trim();
        if (required && text.isEmpty) return 'Required';
        return validator?.call(text);
      },
    );
  }
}

/// A photo slot for a side column: its label, then the picture as big as the
/// room allows — click it to upload — and Remove once there is one.
class FormPhotoTile extends StatelessWidget {
  const FormPhotoTile({
    super.key,
    required this.label,
    required this.url,
    required this.placeholderIcon,
    required this.isUploading,
    required this.onUpload,
    required this.onClear,
  });

  final String label;
  final String url;
  final IconData placeholderIcon;
  final bool isUploading;
  final VoidCallback onUpload;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final placeholder = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(placeholderIcon, size: 36, color: SoftErpTheme.adaptInk(const Color(0xFFCBD5E1))),
        const SizedBox(height: 6),
        Text(
          'Click to upload',
          style: TextStyle(fontSize: 13, color: FormCardColors.quiet),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: FormCardColors.ink,
                ),
              ),
            ),
            if (url.isNotEmpty)
              TextButton(
                onPressed: onClear,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(fontSize: 13),
                ),
                child: const Text('Remove'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Expanded(
          child: Material(
            color: SoftErpTheme.adaptFill(const Color(0xFFF5F5F7)),
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: isUploading ? null : onUpload,
              child: isUploading
                  ? const Center(child: CircularProgressIndicator())
                  : url.isEmpty
                  ? placeholder
                  : PaperImage(
                      url: url,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => placeholder,
                    ),
            ),
          ),
        ),
      ],
    );
  }
}
