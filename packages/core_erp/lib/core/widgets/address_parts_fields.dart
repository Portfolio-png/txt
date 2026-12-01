import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/address_parts.dart';
import 'form_card.dart';
import 'pick_or_type_field.dart';

/// The six boxes behind an [AddressParts], for a form to own and dispose.
class AddressPartsControllers {
  AddressPartsControllers([AddressParts initial = AddressParts.empty]) {
    load(initial);
  }

  final line1 = TextEditingController();
  final line2 = TextEditingController();
  final city = TextEditingController();
  final district = TextEditingController();
  final state = TextEditingController();
  final pincode = TextEditingController();

  List<TextEditingController> get all => [
    line1,
    line2,
    city,
    district,
    state,
    pincode,
  ];

  /// Fills the boxes from [parts]; a record saved before there were parts
  /// opens with its one-line [legacy] address in the first box.
  void load(AddressParts parts, {String legacy = ''}) {
    final old = parts.isEmpty && legacy.trim().isNotEmpty;
    line1.text = old ? legacy.trim() : parts.line1;
    line2.text = parts.line2;
    city.text = parts.city;
    district.text = parts.district;
    state.text = parts.state;
    pincode.text = parts.pincode;
  }

  AddressParts get value => AddressParts(
    line1: line1.text.trim(),
    line2: line2.text.trim(),
    city: city.text.trim(),
    district: district.text.trim(),
    state: state.text.trim(),
    pincode: pincode.text.trim(),
  );

  void addListener(VoidCallback listener) {
    for (final c in all) {
      c.addListener(listener);
    }
  }

  void dispose() {
    for (final c in all) {
      c.dispose();
    }
  }

  /// The boxes' keys, in Enter order, for an EnterChainScope.
  static List<String> chainKeys(String keyPrefix) => [
    for (final part in const [
      'line1',
      'line2',
      'city',
      'district',
      'state',
      'pincode',
    ])
      '$keyPrefix-address-$part',
  ];
}

/// An address as forms ask for it: House / Flat No., Building · Street, Area /
/// Locality · City / Town / Village · District · State (a list of India's,
/// or typed) · PIN Code (six digits). [perRow] to a row. Each box is keyed
/// '<keyPrefix>-address-<part>'.
class AddressPartsFields extends StatelessWidget {
  const AddressPartsFields({
    super.key,
    required this.controllers,
    required this.keyPrefix,
    this.perRow = 3,
    this.enabled = true,
    this.decoration,
  });

  final AddressPartsControllers controllers;
  final String keyPrefix;
  final int perRow;
  final bool enabled;

  /// The host form's box look, by label; the compact one when left out.
  final InputDecoration Function(String label)? decoration;

  Key _key(String part) => ValueKey<String>('$keyPrefix-address-$part');

  Widget _box(
    String part,
    String label,
    TextEditingController controller, {
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    String? hint,
  }) {
    final look = decoration;
    if (look == null) {
      return FormBox(
        fieldKey: _key(part),
        controller: controller,
        label: label,
        keyboardType: keyboardType,
        inputFormatters: inputFormatters,
        hint: hint,
        enabled: enabled,
        textCapitalization: keyboardType == null
            ? TextCapitalization.words
            : TextCapitalization.none,
      );
    }
    return TextFormField(
      key: _key(part),
      controller: controller,
      enabled: enabled,
      keyboardType: keyboardType ?? TextInputType.text,
      inputFormatters: inputFormatters,
      textCapitalization: keyboardType == null
          ? TextCapitalization.words
          : TextCapitalization.none,
      decoration: look(label).copyWith(hintText: hint),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = controllers;
    return FormFieldGrid(
      perRow: perRow,
      fields: [
        _box('line1', 'House / Flat No., Building', c.line1),
        _box('line2', 'Street, Area / Locality', c.line2),
        _box('city', 'City / Town / Village', c.city),
        _box('district', 'District', c.district),
        PickOrTypeField(
          fieldKey: _key('state'),
          controller: c.state,
          label: 'State',
          options: kIndianStates,
          enabled: enabled,
          decoration: decoration?.call('State') ??
              const InputDecoration(isDense: true),
        ),
        _box(
          'pincode',
          'PIN Code',
          c.pincode,
          hint: '6 digits',
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(6),
          ],
        ),
      ],
    );
  }
}
