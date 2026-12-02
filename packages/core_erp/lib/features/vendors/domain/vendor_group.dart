/// A name the shop files vendors under (owner, 2026-12-02: "give a way to make
/// vendor group. vendor group will have name"). A vendor is in one or none.
///
/// Die makers and raw-material vendors are not groups: the Vendors screen
/// derives those two sections from what a record is, so they cannot be
/// renamed or deleted.
class VendorGroup {
  const VendorGroup({
    required this.id,
    required this.name,
    this.vendorCount = 0,
  });

  final int id;
  final String name;
  final int vendorCount;

  factory VendorGroup.fromJson(Map<String, dynamic> json) => VendorGroup(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String? ?? '',
    vendorCount: (json['vendorCount'] as num?)?.toInt() ?? 0,
  );
}

/// A group save the server refused.
class VendorGroupException implements Exception {
  const VendorGroupException(this.message, {this.code});

  final String message;
  final String? code;

  bool get isDuplicate => code == 'vendor_group_exists';

  @override
  String toString() => message;
}
