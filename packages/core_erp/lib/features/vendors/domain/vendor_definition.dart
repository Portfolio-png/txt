import '../../../core/domain/address_parts.dart';
class VendorDefinition {
  const VendorDefinition({
    required this.id,
    required this.name,
    required this.alias,
    required this.gstNumber,
    required this.address,
    this.addressParts = AddressParts.empty,
    required this.contactName,
    required this.phone,
    required this.email,
    required this.isArchived,
    required this.usageCount,
    required this.createdAt,
    required this.updatedAt,
    this.logoUrl = '',
    this.photoUrl = '',
    this.suppliesRawMaterial = false,
    this.doesOutsourcing = false,
    this.vendorGroupId,
  });

  /// The vendor group it is filed under, or null for none.
  final int? vendorGroupId;

  /// What the vendor is for — ticks on the vendor form, either or both.
  final bool suppliesRawMaterial;
  final bool doesOutsourcing;

  final int id;
  final String name;
  final String alias;
  final String gstNumber;
  final String address;

  /// [address] in its parts; empty for one saved before them.
  final AddressParts addressParts;
  final String contactName;
  final String phone;
  final String email;
  final bool isArchived;
  final int usageCount;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String logoUrl;
  final String photoUrl;

  factory VendorDefinition.fromJson(Map<String, dynamic> json) {
    return VendorDefinition(
      id: json['id'] as int? ?? 0,
      name: json['name'] as String? ?? '',
      alias: json['alias'] as String? ?? '',
      gstNumber:
          json['gstNumber'] as String? ?? json['gst_number'] as String? ?? '',
      address: json['address'] as String? ?? '',
      addressParts: AddressParts.ofRecord(json),
      contactName:
          json['contactName'] as String? ??
          json['contact_name'] as String? ??
          '',
      phone: json['phone'] as String? ?? '',
      email: json['email'] as String? ?? '',
      logoUrl: json['logoUrl'] as String? ?? json['logo_url'] as String? ?? '',
      photoUrl:
          json['photoUrl'] as String? ?? json['photo_url'] as String? ?? '',
      isArchived: json['isArchived'] as bool? ?? json['is_archived'] == 1,
      suppliesRawMaterial: json['suppliesRawMaterial'] as bool? ??
          json['supplies_raw_material'] == 1,
      doesOutsourcing:
          json['doesOutsourcing'] as bool? ?? json['does_outsourcing'] == 1,
      vendorGroupId: groupIdOf(json),
      usageCount:
          json['usageCount'] as int? ?? json['usage_count'] as int? ?? 0,
      createdAt:
          DateTime.tryParse(
            json['createdAt'] as String? ?? json['created_at'] as String? ?? '',
          ) ??
          DateTime.now(),
      updatedAt:
          DateTime.tryParse(
            json['updatedAt'] as String? ?? json['updated_at'] as String? ?? '',
          ) ??
          DateTime.now(),
    );
  }

  static int? groupIdOf(Map<String, dynamic> json) {
    final raw = json.containsKey('vendorGroupId')
        ? json['vendorGroupId']
        : json['vendor_group_id'];
    return raw is num ? raw.toInt() : null;
  }

  String get displayLabel {
    if (alias.trim().isEmpty) {
      return name;
    }
    return '$name / $alias';
  }
}
