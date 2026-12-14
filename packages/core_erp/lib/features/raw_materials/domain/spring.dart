/// A spring — the second raw-material form (Docs/architecture/13-raw-material-forms.md).
///
/// The owner, 2026-11-25: a spring is of a KIND — Double Hook (an extension
/// spring, the first drawing), Conical (the second picture), Iron Connector —
/// and of a TYPE ("5 A Steel" — typed, or picked from the types the springs
/// already have; + adds one). Any other spring is Other (2026-12-07): told by
/// its photo, its type and its code, with no sizes; of its wire only a typed
/// Wire Thickness.
/// Each kind has its own sizes. Everything measured tells two springs apart;
/// the NAME is arranged by the user from blocks joined by a space, X, + or -:
///
///   Double Hook Spring 114 X 6           (the default)
///   Double Hook Spring 114 X 6 - 22 SWG  (Wire Gauge added)
///
/// [springName] builds it the way the backend does, for the live preview.
library;

import '../../../core/widgets/length_unit_field.dart';
import '../../items/domain/swg_gauge_table.dart';
import 'rivet.dart' show RivetVendorPrice;

/// The system key of the default Springs group (backend system-groups.js).
const String springsGroupSystemKey = 'raw_materials.springs';

enum SpringKind {
  doubleHook('Double Hook'),
  conical('Conical'),
  ironConnector('Iron Connector'),
  other('Other');

  const SpringKind(this.label);

  final String label;

  static SpringKind fromLabel(String? label) {
    for (final kind in values) {
      if (kind.label.toLowerCase() == (label ?? '').trim().toLowerCase()) {
        return kind;
      }
    }
    return SpringKind.doubleHook;
  }
}

/// The types offered as one tap: the ones the shop's springs already have,
/// each once (as the backend names them), A→Z. No fixed list — a new one is
/// added with the form's + (owner, 2026-12-07).
List<String> springTypesIn(Iterable<SpringDefinition> springs) {
  final byKey = <String, String>{};
  for (final spring in springs) {
    if (spring.isArchived) continue;
    final type = springTitleCase(spring.springType);
    if (type.isNotEmpty) byKey.putIfAbsent(type.toLowerCase(), () => type);
  }
  return byKey.values.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// A spring's sizes. [count] ones are how many coils; the rest millimetres.
enum SpringSize {
  coilLength('coilLength', 'Coil Length', required: true),
  coilNumber('coilNumber', 'Coil Number', required: true, count: true),
  coilOd('coilOd', 'Coil OD'),
  coilId('coilId', 'Coil ID'),
  freeLength('freeLength', 'Free Length', required: true),
  totalCoils('totalCoils', 'Total Coils', required: true, count: true),
  smallOd('smallOd', 'Small OD'),
  largeOd('largeOd', 'Large OD'),
  wireDiameter('wireDiameter', 'Wire Diameter');

  const SpringSize(
    this.key,
    this.label, {
    this.required = false,
    this.count = false,
  });

  final String key;
  final String label;
  final bool required;
  final bool count;
}

/// The sizes a kind has, in the order the form asks for them.
List<SpringSize> springSizesFor(SpringKind kind) => switch (kind) {
  SpringKind.other => const <SpringSize>[],
  SpringKind.conical => const <SpringSize>[
    SpringSize.freeLength,
    SpringSize.totalCoils,
    SpringSize.smallOd,
    SpringSize.largeOd,
    SpringSize.wireDiameter,
  ],
  _ => const <SpringSize>[
    SpringSize.coilLength,
    SpringSize.coilNumber,
    SpringSize.coilOd,
    SpringSize.coilId,
  ],
};

/// Whether a kind's wire is given as a gauge (the extension kinds) — a
/// conical spring's is its Wire Diameter.
bool springHasGauge(SpringKind kind) =>
    kind != SpringKind.conical && kind != SpringKind.other;

/// Whether a kind has a gauge and grade: an Other spring is told by its photo,
/// and of its wire only its thickness is given ([springHasThickness]).
bool springHasWire(SpringKind kind) => kind != SpringKind.other;

/// An Other spring: drawn by its photo, named by its type and code.
bool springByPhoto(SpringKind kind) => kind == SpringKind.other;

/// Whether a kind's wire is given as a typed thickness ("22 SWG", "0.8 mm"):
/// an Other spring's (owner, 2026-12-07).
bool springHasThickness(SpringKind kind) => kind == SpringKind.other;

/// How two blocks of a name are joined.
enum NameSeparator {
  space(' ', ' ', 'Space'),
  times('x', ' X ', 'X'),
  plus('+', ' + ', '+'),
  minus('-', ' - ', '-'),
  slash('/', ' / ', '/');

  const NameSeparator(this.wire, this.text, this.label);

  /// What is stored and sent.
  final String wire;

  /// What it puts between the blocks.
  final String text;
  final String label;

  static NameSeparator fromWire(String? wire) {
    for (final sep in values) {
      if (sep.wire == (wire ?? '').toLowerCase()) return sep;
    }
    return NameSeparator.space;
  }
}

/// One block of a name, and what joins it to the block before.
class NameToken {
  const NameToken(this.block, [this.sep = NameSeparator.space]);

  final String block;
  final NameSeparator sep;

  NameToken withSep(NameSeparator next) => NameToken(block, next);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'block': block,
    'sep': sep.wire,
  };

  static NameToken fromJson(Map<String, dynamic> json) => NameToken(
    json['block']?.toString() ?? '',
    NameSeparator.fromWire(json['sep']?.toString()),
  );

  @override
  bool operator ==(Object other) =>
      other is NameToken && other.block == block && other.sep == sep;

  @override
  int get hashCode => Object.hash(block, sep);
}

/// The blocks a kind's name can be made of (the backend's blocksFor).
List<String> springNameBlocks(SpringKind kind) => springByPhoto(kind)
    ? const <String>['springType', 'spring', 'code', 'wireThickness']
    : <String>[
        'kind',
        'spring',
        'springType',
        for (final size in springSizesFor(kind)) size.key,
        if (springHasGauge(kind)) 'wireGauge',
        'wireGrade',
      ];

/// What a block is called in the naming-format editor.
String springBlockLabel(String block) => switch (block) {
  'kind' => 'Kind',
  'spring' => '"Spring"',
  'springType' => 'Type',
  'wireGauge' => 'Wire Gauge',
  'wireGrade' => 'Wire Grade',
  'wireThickness' => 'Wire Thickness',
  'code' => 'Code',
  _ =>
    SpringSize.values.where((s) => s.key == block).firstOrNull?.label ?? block,
};

/// "Double Hook Spring 114 X 6", "Conical Spring 20 X 5".
List<NameToken> defaultSpringNameFormat(SpringKind kind) {
  if (springByPhoto(kind)) {
    // "5 A Steel Spring - SP12"
    return const <NameToken>[
      NameToken('springType'),
      NameToken('spring'),
      NameToken('code', NameSeparator.minus),
    ];
  }
  final conical = kind == SpringKind.conical;
  return <NameToken>[
    const NameToken('kind'),
    const NameToken('spring'),
    NameToken(conical ? 'freeLength' : 'coilLength'),
    NameToken(conical ? 'totalCoils' : 'coilNumber', NameSeparator.times),
  ];
}

class SpringDefinition {
  const SpringDefinition({
    required this.itemId,
    required this.name,
    required this.code,
    required this.kind,
    required this.springType,
    required this.sizes,
    this.sizeUnits = const <SpringSize, String>{},
    this.sizeNanometres = const <SpringSize, int>{},
    required this.wireGauge,
    required this.wireGrade,
    required this.nameFormat,
    required this.vendors,
    this.wireThickness = '',
    this.isArchived = false,
  });

  /// The item's id: a spring is an item.
  final int itemId;
  final String name;
  final String code;
  final SpringKind kind;
  final String springType;

  /// Each size as typed: measurement ("114", "50") or a count ("6").
  final Map<SpringSize, String> sizes;
  final Map<SpringSize, String> sizeUnits;
  final Map<SpringSize, int> sizeNanometres;

  String unitOf(SpringSize size) => sizeUnits[size] ?? 'mm';

  String sizeDisplay(SpringSize size) {
    final raw = (sizes[size] ?? '').trim();
    if (raw.isEmpty) return '';
    if (size.count) return raw;
    return '$raw ${unitOf(size)}';
  }

  String sizeMm(SpringSize size) {
    final nm = sizeNanometres[size];
    if (nm != null && nm > 0) return formatLengthFromNanometres(nm, 'mm');
    return (sizes[size] ?? '').trim();
  }

  /// As the vendor writes it ("22 SWG") — kept verbatim.
  final String wireGauge;
  final String wireGrade;

  /// An Other spring's wire, as typed ("22 SWG", "0.8 mm").
  final String wireThickness;
  final List<NameToken> nameFormat;
  final List<RivetVendorPrice> vendors;
  final bool isArchived;

  factory SpringDefinition.fromJson(Map<String, dynamic> json) {
    final kind = SpringKind.fromLabel(
      json['kind'] as String? ?? json['coilHook'] as String?,
    );
    final sizes = <SpringSize, String>{};
    final sizeUnits = <SpringSize, String>{};
    final sizeNanometres = <SpringSize, int>{};
    for (final size in SpringSize.values) {
      final raw = json[size.key];
      if (raw is Map) {
        final unit = (raw['unit']?.toString() ?? 'mm').trim();
        final text = (raw['text']?.toString() ?? raw['mm']?.toString() ?? '').trim();
        final nm = (raw['nm'] as num?)?.toInt();
        if (text.isNotEmpty) {
          sizes[size] = text;
          if (!size.count) {
            sizeUnits[size] = unit.isEmpty ? 'mm' : unit;
            if (nm != null) sizeNanometres[size] = nm;
          }
        }
      } else if (raw is num) {
        sizes[size] = raw.toInt().toString();
      }
    }
    final format = (json['nameFormat'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map>()
        .map((t) => NameToken.fromJson(t.cast<String, dynamic>()))
        .toList(growable: false);
    return SpringDefinition(
      itemId: (json['itemId'] as num).toInt(),
      name: json['name'] as String? ?? '',
      code: json['code'] as String? ?? '',
      kind: kind,
      springType: json['springType'] as String? ?? '',
      sizes: sizes,
      sizeUnits: sizeUnits,
      sizeNanometres: sizeNanometres,
      wireGauge: json['wireGauge'] as String? ?? '',
      wireGrade: json['wireGrade'] as String? ?? '',
      wireThickness: json['wireThickness'] as String? ?? '',
      nameFormat: format.isEmpty ? defaultSpringNameFormat(kind) : format,
      vendors: (json['vendors'] as List<dynamic>? ?? const <dynamic>[])
          .whereType<Map>()
          .map((row) => RivetVendorPrice.fromJson(row.cast<String, dynamic>()))
          .toList(growable: false),
      isArchived: json['isArchived'] as bool? ?? false,
    );
  }

  /// "6 coils" — whichever count the kind has.
  String? get coilCount =>
      sizes[SpringSize.coilNumber] ?? sizes[SpringSize.totalCoils];
}

/// What the spring form sends.
class SpringInput {
  const SpringInput({
    required this.kind,
    required this.springType,
    required this.sizes,
    this.sizeUnits = const <SpringSize, String>{},
    required this.wireGauge,
    required this.wireGrade,
    required this.code,
    required this.nameFormat,
    required this.vendors,
    this.wireThickness = '',
  });

  final SpringKind kind;
  final String springType;
  final Map<SpringSize, String> sizes;
  final Map<SpringSize, String> sizeUnits;
  final String wireGauge;
  final String wireGrade;
  final String wireThickness;
  final String code;
  final List<NameToken> nameFormat;
  final List<RivetVendorPrice> vendors;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': kind.label,
    'springType': springType.trim(),
    // Only the kind's own sizes: another kind's left-overs are not sent.
    for (final size in springSizesFor(kind))
      size.key: _encodeSize(
        (sizes[size] ?? '').trim(),
        size.count ? 'mm' : (sizeUnits[size] ?? 'mm'),
      ),
    if (springHasGauge(kind)) 'wireGauge': wireGauge.trim(),
    if (springHasWire(kind)) 'wireGrade': wireGrade.trim(),
    if (springHasThickness(kind)) 'wireThickness': wireThickness.trim(),
    'code': code.trim(),
    'nameFormat': nameFormat.map((t) => t.toJson()).toList(growable: false),
    'vendors': vendors.map((v) => v.toJson()).toList(growable: false),
  };

  static Object _encodeSize(String typed, String unit) {
    if (typed.isEmpty || unit == 'mm') return typed;
    return <String, dynamic>{'text': typed, 'unit': unit};
  }
}

/// How many coils: a positive number above 0 (integers or decimals like 6.5).
bool isValidCoilNumber(String text) {
  final trimmed = text.trim();
  final value = double.tryParse(trimmed);
  return value != null &&
      value > 0 &&
      RegExp(r'^\d{1,4}(\.\d{1,4})?$').hasMatch(trimmed);
}

/// The inner size must be under the outer, when both are given.
bool coilIdUnderOd(
  String od,
  String id, {
  String odUnit = 'mm',
  String idUnit = 'mm',
}) {
  final odRes = parseLengthToNanometres(od, odUnit);
  final idRes = parseLengthToNanometres(id, idUnit);
  if (odRes.nanometres == null || idRes.nanometres == null) return true;
  if (odRes.nanometres! <= 0 || idRes.nanometres! <= 0) return true;
  return idRes.nanometres! < odRes.nanometres!;
}

/// Parses a wire gauge string (e.g. "22 SWG", "22", "0.8 mm", "28 thou") into
/// physical nanometres, or null when it cannot be resolved.
int? parseWireGaugeNanometres(String raw) {
  final text = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (text.isEmpty) return null;

  final swgMatch = RegExp(
    r'^(\d+)\s*(?:swg|ga|gauge|g)?$',
    caseSensitive: false,
  ).firstMatch(text);
  if (swgMatch != null) {
    final gauge = int.tryParse(swgMatch.group(1)!);
    final entry = gauge == null ? null : swgEntryForGauge(gauge);
    if (entry != null) return (entry.mm * 1000000).round();
  }

  final lenMatch = RegExp(
    r'^([0-9]+(?:\.[0-9]+)?)\s*(mm|cm|m|µm|um|in|inch|inches|thou|mil)$',
    caseSensitive: false,
  ).firstMatch(text);
  if (lenMatch != null) {
    final rawUnit = lenMatch.group(2)!.toLowerCase();
    final unit = switch (rawUnit) {
      'inch' || 'inches' => 'in',
      'um' => 'µm',
      'mil' => 'thou',
      _ => rawUnit,
    };
    return parseLengthToNanometres(lenMatch.group(1)!, unit).nanometres;
  }

  return null;
}

/// Calculates Coil ID in nanometres as `Coil OD - 2 * Wire Gauge`, or null if
/// either input cannot be parsed or the result would not be positive.
int? calculateCoilIdNanometres({
  required String odText,
  required String odUnit,
  required String gaugeText,
}) {
  final odNm = parseLengthToNanometres(odText, odUnit).nanometres;
  final gaugeNm = parseWireGaugeNanometres(gaugeText);
  if (odNm == null || gaugeNm == null) return null;
  final idNm = odNm - 2 * gaugeNm;
  return idNm > 0 ? idNm : null;
}

/// "double  hook" → "Double Hook", as the backend stores text it names by.
String springTitleCase(String text) => text
    .trim()
    .replaceAll(RegExp(r'\s+'), ' ')
    .toLowerCase()
    .split(' ')
    .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join(' ');

String _normalizeMm(String text) {
  final match = RegExp(r'^(\d+)(\.\d*)?$').firstMatch(text.trim());
  if (match == null) return text.trim();
  final whole = int.tryParse(match.group(1)!) ?? 0;
  return '$whole${match.group(2) ?? ''}';
}

/// The spring's name from its blocks and format — the backend's springName.
/// A block with nothing in it is left out with its separator; a required size
/// not typed yet shows as … so the preview reads while it is filled.
String springName({
  required SpringKind kind,
  required String springType,
  required Map<SpringSize, String> sizes,
  Map<SpringSize, String> sizeUnits = const <SpringSize, String>{},
  required String wireGauge,
  required String wireGrade,
  required List<NameToken> format,
  String code = '',
  String wireThickness = '',
}) {
  String text(String block) {
    switch (block) {
      case 'kind':
        return kind.label;
      case 'spring':
        return 'Spring';
      case 'springType':
        return springType.trim().isEmpty ? '' : springTitleCase(springType);
      case 'wireGauge':
        return wireGauge.trim();
      case 'wireGrade':
        return wireGrade.trim();
      case 'wireThickness':
        return wireThickness.trim().replaceAll(RegExp(r'\s+'), ' ');
      case 'code':
        return code.trim();
    }
    final size = SpringSize.values.where((s) => s.key == block).firstOrNull;
    if (size == null) return '';
    final typed = (sizes[size] ?? '').trim();
    if (typed.isEmpty) return size.required ? '…' : '';
    if (size.count) return _normalizeMm(typed);
    final normalized = _normalizeMm(typed);
    final unit = sizeUnits[size] ?? 'mm';
    return unit == 'mm' ? normalized : '$normalized $unit';
  }

  var name = '';
  for (final token in format) {
    final words = text(token.block);
    if (words.isEmpty) continue;
    name = name.isEmpty ? words : '$name${token.sep.text}$words';
  }
  return name.isEmpty ? '${kind.label} Spring' : name;
}
