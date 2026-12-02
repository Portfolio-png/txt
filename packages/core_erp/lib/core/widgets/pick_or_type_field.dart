import 'package:flutter/material.dart';

import '../services/dropdown_hidden_values.dart';
import 'app_toast.dart';
import 'confirm_dialog.dart';
import 'searchable_select.dart';

/// A searchable dropdown over the values already used, that also takes a new
/// one — for a free-text answer that repeats ("Mayank", "Progressive", 110).
///
/// Backed by a [TextEditingController] so a form that reads and resets its
/// fields through controllers keeps doing so. The options are whatever the
/// caller has seen used before; a value typed here becomes one of them the
/// next time, because it is saved with the record it was typed for.
class PickOrTypeField extends StatelessWidget {
  const PickOrTypeField({
    super.key,
    this.fieldKey,
    required this.controller,
    required this.label,
    required this.options,
    this.enabled = true,
    this.onChanged,
    this.errorText,
    this.searchKeyboardType,
    this.decoration,
    this.floatLabel = true,
    this.listKey,
  });

  /// On the field itself, for finding it in a test.
  final Key? fieldKey;
  final TextEditingController controller;
  final String label;
  final List<String> options;
  final bool enabled;
  final VoidCallback? onChanged;
  final String? errorText;

  /// The keyboard for the search box — a number pad for a figure.
  final TextInputType? searchKeyboardType;

  /// The host's field look; [label] and [errorText] are laid over it.
  final InputDecoration? decoration;

  /// False when the host draws [label] above the box itself (the item sheet
  /// does): the box then carries no label of its own. [label] still titles
  /// the search dialog.
  final bool floatLabel;

  /// Which list this is, for hiding a wrong entry from it (× on a row). The
  /// field's own key by default ("machine-make-field"), else its label — so a
  /// machine's Name and a contact's Name are different lists.
  final String? listKey;

  String get _list {
    if (listKey != null) return listKey!;
    final key = fieldKey;
    if (key is ValueKey<String>) return key.value;
    return label.trim().toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    final hidden = DropdownHiddenValues.instance;
    return ListenableBuilder(
      listenable: hidden,
      builder: (context, _) => _build(context, hidden),
    );
  }

  /// × on a row: hides it from this list for everyone, after asking. The
  /// records that carry it keep it (owner, 2026-12-02: "give a delete × in
  /// dropdown so that wrong entries can be deleted from the dropdown").
  Future<bool> _hide(
    BuildContext context,
    DropdownHiddenValues hidden,
    SearchableSelectOption<String> option,
  ) async {
    final ok = await showConfirmDialog(
      context,
      title: 'Remove “${option.label}” from this list?',
      message:
          'It stops being offered here, on every computer. Records that '
          'already have it keep it.',
      confirmLabel: 'Remove',
    );
    if (!ok || !context.mounted) return false;
    final problem = await hidden.hide(_list, option.value);
    if (problem != null) {
      if (context.mounted) {
        showAppToast(context, problem, kind: AppToastKind.error);
      }
      return false;
    }
    return true;
  }

  Widget _build(BuildContext context, DropdownHiddenValues hidden) {
    final current = controller.text.trim();
    final list = _list;
    // The value on the form is always one of the choices, typed or not, so
    // the field shows it and the list marks it.
    final values = <String>[
      if (current.isNotEmpty) current,
      for (final option in options)
        if (option.trim().isNotEmpty &&
            option.trim().toLowerCase() != current.toLowerCase() &&
            // Taken out of the list (×), unless it is this record's own.
            !hidden.isHidden(list, option))
          option.trim(),
    ];
    bool known(String query) =>
        values.any((v) => v.toLowerCase() == query.trim().toLowerCase());

    return SearchableSelectField<String>(
      key: fieldKey,
      value: current.isEmpty ? null : current,
      fieldEnabled: enabled,
      dialogTitle: label,
      searchHintText: 'Search or type a new $label',
      keyboardType: searchKeyboardType,
      emptyText: 'Nothing used yet — type one',
      // × on each row takes a wrong entry out of the list.
      onDeleteOption: !enabled || !hidden.attached
          ? null
          : (option) => _hide(context, hidden, option),
      deleteBlockedReason: (option) =>
          option.value.toLowerCase() == current.toLowerCase()
          ? 'This record has it — change it first'
          : null,
      options: [
        for (final value in values)
          SearchableSelectOption<String>(value: value, label: value),
      ],
      canCreateOption: (query, _) =>
          query.trim().isNotEmpty && !known(query),
      createOptionLabelBuilder: (query) => 'Use "${query.trim()}"',
      onCreateOption: (query) async => SearchableSelectOption<String>(
        value: query.trim(),
        label: query.trim(),
      ),
      decoration: decoration?.copyWith(
            labelText: floatLabel ? label : null,
            errorText: errorText,
          ) ??
          InputDecoration(
            labelText: floatLabel ? label : null,
            errorText: errorText,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
      onChanged: (value) {
        final next = value ?? '';
        controller.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
        onChanged?.call();
      },
    );
  }
}
