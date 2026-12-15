/// Weights that are always read in kilograms, whatever the master's ladder
/// offers: scrap is weighed and sold by the kilogram, so 250 kg is never
/// "2.5 qtl". Carried here so they read and parse with no connection too; a
/// kilogram is a million milligrams in every workspace
/// (backend/modules/units/service.js).
library;

import 'quantity.dart';
import 'unit_family.dart';
import 'units.dart';

const Unit _milligram = Unit(
  id: 0,
  familyId: 0,
  code: 'mg',
  label: 'Milligram',
  symbol: 'mg',
  isBase: true,
  onLadder: false,
);
const Unit _kilogram = Unit(
  id: 0,
  familyId: 0,
  code: 'kg',
  label: 'Kilogram',
  symbol: 'kg',
  factorToBase: 1000000,
  // Down to the milligram, so nothing shown is rounded.
  maxDecimals: 6,
);
const UnitFamily _mass = UnitFamily(
  id: 0,
  code: 'mass',
  name: 'Mass',
  dimension: 'mass',
  units: [_milligram, _kilogram],
);

/// [mg] milligrams as read: "18.4 kg".
String kilogramsText(int mg) =>
    Units.format(Quantity(mg, _mass), display: QtyDisplay.pinned(_kilogram));

/// The milligrams in [text] kilograms — "18.4", "1,250" — or null when that
/// is not a weight above zero.
int? kilogramsTyped(String text) {
  try {
    final mg = Units.parse(text, _kilogram, _mass).base;
    return mg > 0 ? mg : null;
  } on UnitParseError {
    return null;
  }
}
