/// The code a part is known by on a drawing: `SADP-1234` is a Dolly patti in
/// Switch Action — one letter per word of the group, then the set, then the
/// part name, then a dash and the part's own record number, which the server
/// gives on save (Docs/architecture/20-part-and-die-codes.md). The builders
/// below that end in a Part No make the OLD shape (`SADP48`), still read by
/// the server as "not told" when an old Mac sends it.
///
/// **The backend is authoritative.** `backend/modules/items/part-identity.js`
/// holds the same rule, and it is the one that runs for every other way a part
/// can be created. This copy exists so a field can fill in as someone types,
/// and the two are kept honest by one shared fixture table, asserted in
/// `part_code_test.dart` here and in `item-part-identity.test.js` there.
library;

/// Long enough to read a part off a drawing, short enough to print beside a
/// barcode.
const int kMaxPartCodeLetters = 12;

/// One letter per word, taken only where the word *starts* with an ASCII
/// letter. "2mm Washer" is a washer, not an M-something, so the leading number
/// loses its word; "M8 Bolt" keeps both, because M8 is how that part is named.
///
/// The character is tested before it is upper-cased, deliberately: Node's
/// `toUpperCase` is locale-sensitive where Dart's is not, and the two sides
/// have to agree on what counts as a letter.
String partCodeInitials(String? value) {
  final words = (value ?? '').split(RegExp(r'[^A-Za-z0-9]+'));
  final buffer = StringBuffer();
  for (final word in words) {
    if (word.isEmpty) continue;
    final first = word[0];
    if (!RegExp(r'[A-Za-z]').hasMatch(first)) continue;
    buffer.write(first.toUpperCase());
  }
  return buffer.toString();
}

/// A Part No as it is typed: a whole number above zero, then up to three
/// letters — 7, 48, 7B. The number stays a number (so "the next one" and the
/// order of versions still count); the letters sit beside it, upper-cased.
/// Null for anything else. Twin of the check in backend/modules/items/save.js.
({int no, String suffix})? parsePartNo(String? text) {
  final match = RegExp(
    r'^(\d+)([A-Za-z]{0,3})$',
  ).firstMatch((text ?? '').replaceAll(RegExp(r'[,\s]'), ''));
  if (match == null) return null;
  final no = int.tryParse(match.group(1)!);
  if (no == null || no < 1) return null;
  return (no: no, suffix: match.group(2)!.toUpperCase());
}

/// The code for a part, or `''` when there is nothing to build one from.
///
/// A missing segment is simply absent — null and `''` mean the same thing, and
/// neither leaves a gap. With no letters anywhere the answer is `''`, never the
/// bare number: a code that is only digits cannot be told from the part number
/// and tells a reader nothing.
String buildPartCode({
  String? groupName,
  String? setName,
  String? itemName,
  int? partNo,
  String partNoSuffix = '',
}) {
  final letters =
      partCodeInitials(groupName) +
      partCodeInitials(setName) +
      partCodeInitials(itemName);
  final capped = letters.length <= kMaxPartCodeLetters
      ? letters
      : letters.substring(0, kMaxPartCodeLetters);
  if (capped.isEmpty) return '';
  return '$capped${partNo == null ? '' : '$partNo$partNoSuffix'}';
}

/// The code for a *variant* of a part — "the brass 22-gauge forty-eighth Dolly
/// patti in Switch Action", written `SADPB2248`.
///
/// The trunk is [buildPartCode]'s trunk, unchanged, so a variant of SADP48
/// reads as one. The value codes go between the letters and the number, in the
/// order the variation properties are declared — that order is the caller's,
/// because it is the item's naming format, which this function cannot see.
///
/// `valueCodes` are what the shop typed into the variation editor's `Code`
/// field, with [variationValueCode] as the fallback for values nobody coded.
/// The 12-letter cap applies to the TRUNK only: clipping a value code would
/// make two variants share one code, and the unique index would then refuse
/// the second with no way to tell why.
String buildVariantPartCode({
  String? groupName,
  String? setName,
  String? itemName,
  List<String> valueCodes = const [],
  int? partNo,
  String partNoSuffix = '',
}) {
  final letters =
      partCodeInitials(groupName) +
      partCodeInitials(setName) +
      partCodeInitials(itemName);
  final capped = letters.length <= kMaxPartCodeLetters
      ? letters
      : letters.substring(0, kMaxPartCodeLetters);
  if (capped.isEmpty) return '';
  final values = valueCodes
      .map(
        (code) => code.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '').toUpperCase(),
      )
      .where((code) => code.isNotEmpty)
      .join();
  return '$capped$values${partNo == null ? '' : '$partNo$partNoSuffix'}';
}

/// The variant code for a part that already HAS a code — `SADP48` plus
/// `['B', '22']` becomes `SADPB2248`.
///
/// Preferred over [buildVariantPartCode] when spawning variants of a saved
/// part, because the trunk then comes from the part's own stamped code rather
/// than being re-derived. Re-deriving needs the group and set names, and a
/// part's set is a reverse lookup (`GET /api/items/:id/sets`) that the editor
/// may not have loaded — so re-deriving could silently produce a DIFFERENT
/// trunk from the one the part is actually known by.
///
/// Returns `''` when the base has no code: a variant of an unnamed part cannot
/// be named either, and inventing a trunk here would give the variant a code
/// its parent does not share.
String variantCodeFromPartCode(
  String? basePartCode, {
  List<String> valueCodes = const [],
}) {
  final base = (basePartCode ?? '').trim().toUpperCase();
  if (base.isEmpty) return '';
  final values = valueCodes
      .map(
        (code) => code.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '').toUpperCase(),
      )
      .where((code) => code.isNotEmpty)
      .join();
  if (values.isEmpty) return base;
  // The number is the trailing digit run, and it stays last so a variant code
  // reads the same way round as the part code it came from.
  // With its letters: the 7B of SADP7B.
  final match = RegExp(r'^(.*?)(\d+[A-Z]{0,3}|)$').firstMatch(base)!;
  final trunk = match.group(1)!;
  final number = match.group(2)!;
  if (trunk.isEmpty) return base;
  return '$trunk$values$number';
}

/// What a part with no letters is called: PART-1234. Twin of
/// `NO_PART_LETTERS` in `backend/modules/items/part-identity.js`.
const String kNoPartLetters = 'PART';

/// The letters a part's code starts with: the group, the set, the name, then
/// one code per property — `SADPB22`.
///
/// A part's code is these letters, a dash and the part's own record number
/// (`SADPB22-1234`), given by the server when the part is saved and kept for
/// good (owner, 2026-12-18; Docs/architecture/20-part-and-die-codes.md). The
/// Part No is not in it. Twin of `partCodeLetters` in part-identity.js.
String partCodeLetters({
  String? groupName,
  String? setName,
  String? itemName,
  List<String> valueCodes = const [],
}) => buildVariantPartCode(
  groupName: groupName,
  setName: setName,
  itemName: itemName,
  valueCodes: valueCodes,
);

/// What a part shows until the server gives it its code: `SADP-…`. Sending it
/// back is "not told" — the server gives the real one. '' with no letters, so
/// an untouched row shows nothing rather than `PART-…`.
String partCodePreview(String letters) {
  final text = letters.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '');
  return text.isEmpty ? '' : '$text-…';
}

/// The letters a given code starts with: `SADPB22-1234` → `SADPB22`. A code
/// typed with no dash is all letters.
String partCodeLettersOf(String? code) {
  final text = (code ?? '').trim().toUpperCase();
  final dash = text.lastIndexOf('-');
  return dash > 0 ? text.substring(0, dash) : text;
}

/// Whether [code] is only a preview, with no number of its own yet.
bool isPartCodePreview(String code) {
  final text = code.trim();
  return text.endsWith('…') || text.endsWith('...');
}

/// A code derived from a variation value's name, for values nobody has coded.
///
/// The same rule as `generatedCodeForText` in `variation_code.dart`, which is
/// where it has always lived for display badges; this is the part-identity
/// spelling of it so a variant code can be built from one import. Both are
/// mirrored by `valueCodeFor` in `part-identity.js`.
///
/// "Brass" derives `BRAS`, not `B`. `B` is a decision somebody makes in the
/// Code field; `BRAS` is the guess made when nobody did. "Mild Steel" derives
/// `MS` on its own, because two words become their initials.
String variationValueCode(String? value) {
  final words = RegExp(
    r'[A-Za-z0-9]+',
  ).allMatches(value ?? '').map((match) => match.group(0)!).toList();
  if (words.isEmpty) return (value ?? '').trim();
  if (words.length == 1) {
    final word = words.single.toUpperCase();
    return word.length <= 4 ? word : word.substring(0, 4);
  }
  return words
      .map((word) => RegExp(r'^\d+$').hasMatch(word) ? word : word[0])
      .join()
      .toUpperCase();
}

/// One value's contribution to a part code: **numbers whole, letters first**.
///
/// `Brass` → `B`, `Nickel` → `N`, `Mild Steel` → `MS`, and `22 Gauge` → `22G`.
///
/// The digits are kept whole deliberately. Taking strictly the first character
/// would turn both `22 Gauge` and `24 Gauge` into `2`, so the two parts a press
/// shop most needs to tell apart would share a code and the unique index would
/// refuse the second with nothing to explain why. Gauge is the distinction;
/// it cannot be the thing that gets dropped.
///
/// Distinct from [variationValueCode], which is the fallback for a value in a
/// VARIANT code and keeps a short single word whole (`Brass` → `BRAS`). This is
/// the properties rule for the sheet's own derived code, where every top-level
/// property contributes and four letters each would not fit on a drawing.
String partPropertyCode(String? value) {
  // Split on the digit/letter boundary too, not only on punctuation and
  // spaces. "22 Gauge" was already two words and came out 22G, but "22G"
  // typed without the space was ONE word, was not all digits, and so took its
  // first character — giving 2, exactly what this rule exists to prevent, and
  // colliding with 24G. A gauge cell takes typed values verbatim, so that
  // spelling is the normal one.
  final tokens = RegExp(
    r'\d+|[A-Za-z]+',
  ).allMatches(value ?? '').map((match) => match.group(0)!).toList();
  if (tokens.isEmpty) return '';
  return tokens
      .map((token) => RegExp(r'^\d+$').hasMatch(token) ? token : token[0])
      .join()
      .toUpperCase();
}

/// What the server says the next part in a scope should be called.
class PartIdentitySuggestion {
  const PartIdentitySuggestion({
    required this.partNo,
    required this.partCode,
    this.scope = '',
  });

  final int partNo;
  final String partCode;

  /// Which scope the number came from — 'set', 'group-unfiled' or
  /// 'pending-set'. Reported so a caller can say what the number counts.
  final String scope;

  factory PartIdentitySuggestion.fromJson(Map<String, dynamic> json) {
    return PartIdentitySuggestion(
      partNo: (json['partNo'] as num?)?.toInt() ?? 1,
      partCode: json['partCode'] as String? ?? '',
      scope: json['scope'] as String? ?? '',
    );
  }
}

/// One line of one set that holds this part.
///
/// A row per LINE rather than per set, because a set can hold the same item at
/// two variations and each is its own line with its own quantity.
class ItemSetMembership {
  const ItemSetMembership({
    required this.lineId,
    required this.setId,
    required this.setName,
    required this.quantity,
    required this.variationLeafNodeId,
    required this.variationPathLabel,
    required this.setLineCount,
    this.photoUrl = '',
    this.groupId,
    this.groupName,
  });

  final int lineId;
  final int setId;
  final String setName;
  final int quantity;
  final int variationLeafNodeId;
  final String variationPathLabel;

  /// The SET's line count — what says whether removing this line would empty
  /// the set, which the server refuses.
  final int setLineCount;

  /// Carried so a write back to this set keeps its picture: the server writes
  /// photo_url on every update, so a merge that omits it clears the photo.
  final String photoUrl;

  /// The group the set itself is filed under, which need not be the part's.
  final int? groupId;
  final String? groupName;

  bool get isOnlyLine => setLineCount <= 1;

  factory ItemSetMembership.fromJson(Map<String, dynamic> json) {
    return ItemSetMembership(
      lineId: (json['lineId'] as num?)?.toInt() ?? 0,
      setId: (json['setId'] as num?)?.toInt() ?? 0,
      setName: json['setName'] as String? ?? '',
      quantity: (json['quantity'] as num?)?.toInt() ?? 0,
      variationLeafNodeId: (json['variationLeafNodeId'] as num?)?.toInt() ?? 0,
      variationPathLabel: json['variationPathLabel'] as String? ?? '',
      setLineCount: (json['setLineCount'] as num?)?.toInt() ?? 0,
      photoUrl: json['photoUrl'] as String? ?? '',
      groupId: (json['groupId'] as num?)?.toInt(),
      groupName: json['groupName'] as String?,
    );
  }
}
