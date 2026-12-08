/// An address the way a form asks for it (owner, 2026-12-01: "do that address
/// dissection across app, wherever user had to add address"): house and
/// building, street and area, city, district, state and the six-digit PIN
/// code. The server keeps the parts and writes the record's one-line address
/// from them (backend kernel/address-parts.js), so every screen that shows the
/// one line goes on showing it.
class AddressParts {
  const AddressParts({
    this.line1 = '',
    this.line2 = '',
    this.city = '',
    this.district = '',
    this.state = '',
    this.pincode = '',
  });

  static const empty = AddressParts();

  /// The parts a server sent, or [empty] for a record from before them.
  static AddressParts fromJsonOrEmpty(Object? json) =>
      json is Map<String, dynamic> ? AddressParts.fromJson(json) : empty;

  /// A record's parts: its [key] object from the API, or — a replica row
  /// read straight from the table — its `<prefix>line1`… columns.
  static AddressParts ofRecord(
    Map<String, dynamic> json, {
    String key = 'addressParts',
    String prefix = 'address_',
  }) {
    final nested = json[key];
    if (nested is Map<String, dynamic>) return AddressParts.fromJson(nested);
    String col(String part) => json['$prefix$part'] as String? ?? '';
    return AddressParts(
      line1: col('line1'),
      line2: col('line2'),
      city: col('city'),
      district: col('district'),
      state: col('state'),
      pincode: col('pincode'),
    );
  }

  factory AddressParts.fromJson(Map<String, dynamic> json) => AddressParts(
    line1: json['line1'] as String? ?? '',
    line2: json['line2'] as String? ?? '',
    city: json['city'] as String? ?? '',
    district: json['district'] as String? ?? '',
    state: json['state'] as String? ?? '',
    pincode: json['pincode'] as String? ?? '',
  );

  final String line1;
  final String line2;
  final String city;
  final String district;
  final String state;
  final String pincode;

  bool get isEmpty =>
      [line1, line2, city, district, state, pincode].every((p) => p.isEmpty);

  Map<String, dynamic> toJson() => {
    'line1': line1,
    'line2': line2,
    'city': city,
    'district': district,
    'state': state,
    'pincode': pincode,
  };

  /// "12 Shanti Niwas, MG Road, Pune, Pune, Maharashtra - 411001", as the
  /// server writes it; empty parts left out.
  String get oneLine {
    final head = [
      line1,
      line2,
      city,
      district,
      state,
    ].where((p) => p.isNotEmpty).join(', ');
    if (pincode.isEmpty) return head;
    return head.isEmpty ? pincode : '$head - $pincode';
  }

  @override
  bool operator ==(Object other) =>
      other is AddressParts &&
      other.line1 == line1 &&
      other.line2 == line2 &&
      other.city == city &&
      other.district == district &&
      other.state == state &&
      other.pincode == pincode;

  @override
  int get hashCode => Object.hash(line1, line2, city, district, state, pincode);
}

/// India's states and union territories, for an address's State box (typed
/// too, for anything else).
const List<String> kIndianStates = [
  'Andhra Pradesh', 'Arunachal Pradesh', 'Assam', 'Bihar', 'Chhattisgarh',
  'Goa', 'Gujarat', 'Haryana', 'Himachal Pradesh', 'Jharkhand', 'Karnataka',
  'Kerala', 'Madhya Pradesh', 'Maharashtra', 'Manipur', 'Meghalaya',
  'Mizoram', 'Nagaland', 'Odisha', 'Punjab', 'Rajasthan', 'Sikkim',
  'Tamil Nadu', 'Telangana', 'Tripura', 'Uttar Pradesh', 'Uttarakhand',
  'West Bengal', 'Andaman and Nicobar Islands', 'Chandigarh',
  'Dadra and Nagar Haveli and Daman and Diu', 'Delhi', 'Jammu and Kashmir',
  'Ladakh', 'Lakshadweep', 'Puducherry',
];

/// An address reduced for comparing two parties: lower case, letters and
/// digits only, so "Plot 4, MIDC" and "plot 4 midc" match. The server's
/// party-kit normalizeAddressForMatch does the same; keep them in step.
String normalizeAddressForMatch(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
