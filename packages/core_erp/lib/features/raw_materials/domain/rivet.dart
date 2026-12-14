/// A rivet — the first raw-material form (Docs/architecture/13-raw-material-forms.md).
///
/// A rivet is an ordinary item in the default Rivets group; what makes it a
/// rivet is its spec. Its name is built from the spec and a naming format the
/// user arranges (owner, 2026-12-07, "like we have in springs") — the backend
/// builds the stored one, [rivetName] the same thing for the live preview.
/// Until it is arranged, the name every rivet always had:
///
///   Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (0.25)
library;

import '../../../core/widgets/length_unit_field.dart';
import 'spring.dart' show NameSeparator, NameToken;

/// The system key of the default Rivets group (backend system-groups.js).
const String rivetsGroupSystemKey = 'raw_materials.rivets';

/// The three kinds of rivet the shop uses — the backend accepts these and
/// nothing else (owner, 2026-11-25).
const List<String> rivetTypes = <String>['Bimetal', 'Copper', 'Aluminium'];

/// Only a bimetal rivet has a silver layer: it is the silver on the copper.
/// Required there; on Copper and Aluminium it stays blank and out of the name.
bool rivetHasSilverLayer(String rivetType) =>
    rivetType.trim().toLowerCase() == 'bimetal';

enum RivetHeadType {
  flat('F', 'Flat'),
  round('R', 'Round');

  const RivetHeadType(this.code, this.label);

  /// What is stored and sent: F or R.
  final String code;
  final String label;

  static RivetHeadType? fromCode(String? code) {
    for (final type in values) {
      if (type.code == code?.toUpperCase()) return type;
    }
    return null;
  }
}

/// The dimensions, in the order the form asks for them. Head Length — how
/// tall the head is — is a flat head's only, and may be blank (rivets saved
/// before it have none).
enum RivetDimension {
  headOd('headOd', 'Head Outer Diameter', required: true),
  headDia('headDia', 'Head Inner Diameter', required: true),
  headLength('headLength', 'Head Length', required: false),
  shankDia('shankDia', 'Shank Diameter', required: true),
  shankLength('shankLength', 'Shank Length', required: true),
  silverLayer('silverLayer', 'Silver Layer', required: false);

  const RivetDimension(this.key, this.label, {required this.required});

  final String key;
  final String label;

  /// Silver Layer and Head Length may be blank.
  final bool required;
}

/// Only a flat head has a Head Length.
bool rivetHasHeadLength(RivetHeadType? headType) =>
    headType == RivetHeadType.flat;

/// The blocks a rivet's name can be made of (the backend's NAME_BLOCKS).
const List<String> rivetNameBlocks = <String>[
  'rivetType',
  'rivet',
  'headOd',
  'headDia',
  'headLength',
  'shankDia',
  'shankLength',
  'headType',
  'silverLayer',
];

/// What a block is called in the naming-format editor.
String rivetBlockLabel(String block) => switch (block) {
  'rivetType' => 'Rivet Type',
  'rivet' => '"Rivet"',
  'headType' => 'Head Type',
  _ =>
    RivetDimension.values.where((d) => d.key == block).firstOrNull?.label ??
        block,
};

/// The name every rivet had before names could be arranged:
/// "Bimetal Rivet 3.5 X 1.3 / 2.0 X 2.0 Flat (0.25)".
const List<NameToken> defaultRivetNameFormat = <NameToken>[
  NameToken('rivetType'),
  NameToken('rivet'),
  NameToken('headOd'),
  NameToken('headDia', NameSeparator.times),
  NameToken('shankDia', NameSeparator.slash),
  NameToken('shankLength', NameSeparator.times),
  NameToken('headType'),
  NameToken('silverLayer'),
];

/// How a vendor's price is quoted.
enum RivetPriceBasis {
  piece('piece', 'per piece'),
  hundred('hundred', 'per 100 pcs'),
  thousand('thousand', 'per 1000 pcs'),
  kg('kg', 'per kg');

  const RivetPriceBasis(this.key, this.label);

  final String key;
  final String label;

  static RivetPriceBasis fromKey(String? key) {
    for (final basis in values) {
      if (basis.key == key) return basis;
    }
    return RivetPriceBasis.piece;
  }
}

/// A length value as typed (in [unit]) and the exact nanometres it is.
class RivetLength {
  const RivetLength({
    required this.mm,
    required this.nm,
    this.text = '',
    this.unit = 'mm',
  });

  /// Millimetres representation (used by drawings and legacy mm callers).
  final String mm;
  final int nm;
  final String text;
  final String unit;

  String get typedText => text.isNotEmpty ? text : mm;
  String get display => typedText.isEmpty ? '' : '$typedText $unit';

  static RivetLength? fromJson(Object? json) {
    if (json is! Map) return null;
    final mm = json['mm']?.toString() ?? '';
    final text = json['text']?.toString() ?? '';
    final unit = (json['unit']?.toString() ?? 'mm').trim();
    return RivetLength(
      mm: mm,
      text: text,
      unit: unit.isEmpty ? 'mm' : unit,
      nm: (json['nm'] as num?)?.toInt() ?? 0,
    );
  }
}

class RivetVendorPrice {
  const RivetVendorPrice({
    required this.vendorId,
    required this.price,
    required this.basis,
    this.vendorName,
  });

  final int vendorId;
  final String? vendorName;

  /// Rupees as text, exact ("0.035", "32.50").
  final String price;
  final RivetPriceBasis basis;

  factory RivetVendorPrice.fromJson(Map<String, dynamic> json) {
    return RivetVendorPrice(
      vendorId: (json['vendorId'] as num).toInt(),
      vendorName: json['vendorName'] as String?,
      price: json['price']?.toString() ?? '',
      basis: RivetPriceBasis.fromKey(json['basis'] as String?),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'vendorId': vendorId,
    'price': price,
    'basis': basis.key,
  };
}

class RivetDefinition {
  const RivetDefinition({
    required this.itemId,
    required this.name,
    required this.code,
    required this.rivetType,
    required this.headType,
    required this.dimensions,
    required this.vendors,
    this.nameFormat = defaultRivetNameFormat,
    this.isArchived = false,
  });

  /// The item's id: a rivet is an item.
  final int itemId;
  final String name;
  final String code;
  final String rivetType;
  final RivetHeadType headType;
  final Map<RivetDimension, RivetLength?> dimensions;
  final List<RivetVendorPrice> vendors;
  final List<NameToken> nameFormat;
  final bool isArchived;

  factory RivetDefinition.fromJson(Map<String, dynamic> json) {
    final format = (json['nameFormat'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map>()
        .map((t) => NameToken.fromJson(t.cast<String, dynamic>()))
        .toList(growable: false);
    return RivetDefinition(
      itemId: (json['itemId'] as num).toInt(),
      name: json['name'] as String? ?? '',
      code: json['code'] as String? ?? '',
      rivetType: json['rivetType'] as String? ?? '',
      headType:
          RivetHeadType.fromCode(json['headType'] as String?) ??
          RivetHeadType.flat,
      dimensions: <RivetDimension, RivetLength?>{
        for (final dim in RivetDimension.values)
          dim: RivetLength.fromJson(json[dim.key]),
      },
      vendors: (json['vendors'] as List<dynamic>? ?? const <dynamic>[])
          .whereType<Map>()
          .map((row) => RivetVendorPrice.fromJson(row.cast<String, dynamic>()))
          .toList(growable: false),
      nameFormat: format.isEmpty ? defaultRivetNameFormat : format,
      isArchived: json['isArchived'] as bool? ?? false,
    );
  }
}

/// What the form sends: the spec as typed, the code, and the whole vendor list.
class RivetInput {
  const RivetInput({
    required this.rivetType,
    required this.headType,
    required this.dimensions,
    this.dimensionUnits = const <RivetDimension, String>{},
    required this.code,
    required this.vendors,
    this.nameFormat = defaultRivetNameFormat,
  });

  final String rivetType;
  final RivetHeadType headType;

  /// Measurement as typed; blank is "not given".
  final Map<RivetDimension, String> dimensions;
  final Map<RivetDimension, String> dimensionUnits;
  final String code;
  final List<RivetVendorPrice> vendors;
  final List<NameToken> nameFormat;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'rivetType': rivetType.trim(),
    'headType': headType.code,
    for (final dim in RivetDimension.values)
      // A round head has no Head Length: a left-over is not sent.
      dim.key: dim == RivetDimension.headLength && !rivetHasHeadLength(headType)
          ? ''
          : _encodeLength(
              (dimensions[dim] ?? '').trim(),
              dimensionUnits[dim] ?? 'mm',
            ),
    'code': code.trim(),
    'nameFormat': nameFormat.map((t) => t.toJson()).toList(growable: false),
    'vendors': vendors.map((v) => v.toJson()).toList(growable: false),
  };

  static Object _encodeLength(String typed, String unit) {
    if (typed.isEmpty || unit == 'mm') return typed;
    return <String, dynamic>{'text': typed, 'unit': unit};
  }
}

String? validateLengthText(String text, String unit) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  if (unit == 'mm') {
    return isValidMillimetres(trimmed) ? null : 'A number of mm, like 2.0';
  }
  final parsed = parseLengthToNanometres(trimmed, unit);
  if (parsed.isFailure) return parsed.error;
  if ((parsed.nanometres ?? 0) <= 0) return 'Must be more than 0';
  return null;
}

/// A millimetre value the backend will take: digits, an optional point and
/// up to six decimals, more than zero.
bool isValidMillimetres(String text) {
  final match = RegExp(r'^(\d{1,4})(?:\.(\d{1,6}))?$').firstMatch(text.trim());
  if (match == null) return false;
  return RegExp(r'[1-9]').hasMatch(text);
}

/// A price the backend will take: rupees with up to six decimals.
bool isValidPrice(String text) => RegExp(
  r'^\d{1,9}(?:\.\d{1,6})?$',
).hasMatch(text.trim().replaceFirst('₹', '').trim());

/// "02.0" → "2.0", as the backend stores it.
String _normalizeMm(String text) {
  final match = RegExp(r'^(\d+)(\.\d*)?$').firstMatch(text.trim());
  if (match == null) return text.trim();
  final whole = int.tryParse(match.group(1)!) ?? 0;
  return '$whole${match.group(2) ?? ''}';
}

/// The rivet's name from its blocks and format — the backend's rivetName.
/// A block with nothing in it is left out with its separator. With
/// [placeholders], a required value not typed yet shows as … so the preview
/// reads while it is filled.
String rivetName({
  required String rivetType,
  required RivetHeadType? headType,
  required Map<RivetDimension, String> dimensions,
  Map<RivetDimension, String> dimensionUnits = const <RivetDimension, String>{},
  List<NameToken> format = defaultRivetNameFormat,
  bool placeholders = true,
}) {
  final missing = placeholders ? '…' : '';
  String text(String block) {
    switch (block) {
      case 'rivetType':
        return rivetType.trim().isEmpty ? missing : rivetType.trim();
      case 'rivet':
        return 'Rivet';
      case 'headType':
        return headType?.label ?? missing;
    }
    final dim = RivetDimension.values.where((d) => d.key == block).firstOrNull;
    if (dim == null) return '';
    if (dim == RivetDimension.headLength && !rivetHasHeadLength(headType)) {
      return '';
    }
    final typed = (dimensions[dim] ?? '').trim();
    if (typed.isEmpty) return dim.required ? missing : '';
    final normalized = _normalizeMm(typed);
    final unit = dimensionUnits[dim] ?? 'mm';
    final display = unit == 'mm' ? normalized : '$normalized $unit';
    // The silver layer reads in brackets: "Flat (0.25)" or "Flat (10 thou)".
    return dim == RivetDimension.silverLayer ? '($display)' : display;
  }

  var name = '';
  for (final token in format) {
    final words = text(token.block);
    if (words.isEmpty) continue;
    name = name.isEmpty ? words : '$name${token.sep.text}$words';
  }
  return name.isEmpty ? '${rivetType.trim()} Rivet'.trim() : name;
}
