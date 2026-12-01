import '../../../core/domain/address_parts.dart';
class SubContractorDefinition {
  final int id;
  final int clientId;
  final String name;

  /// What they are at their firm — Proprietor, Director, and so on. Free text
  /// with a suggestion list in the form, because the sketch this came from
  /// ends its own list with "Others".
  final String designation;
  final String phone;
  final String email;
  final String notes;
  final String gstNumber;
  final String address;

  /// [address] in its parts; empty for one saved before them.
  final AddressParts addressParts;
  final String photoUrl;
  final String? clientName;
  final DateTime createdAt;
  final DateTime updatedAt;

  const SubContractorDefinition({
    required this.id,
    required this.clientId,
    required this.name,
    this.designation = '',
    this.phone = '',
    this.email = '',
    this.notes = '',
    this.gstNumber = '',
    this.address = '',
    this.addressParts = AddressParts.empty,
    this.photoUrl = '',
    this.clientName,
    required this.createdAt,
    required this.updatedAt,
  });

  factory SubContractorDefinition.fromJson(Map<String, dynamic> json) {
    return SubContractorDefinition(
      id: json['id'] as int? ?? 0,
      clientId: json['clientId'] as int? ?? 0,
      name: json['name'] as String? ?? '',
      designation: json['designation'] as String? ?? '',
      phone: json['phone'] as String? ?? '',
      email: json['email'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
      gstNumber: json['gstNumber'] as String? ?? '',
      address: json['address'] as String? ?? '',
      addressParts: AddressParts.ofRecord(json),
      photoUrl: json['photoUrl'] as String? ?? '',
      clientName: json['clientName'] as String?,
      createdAt: json['createdAt'] != null
          ? DateTime.parse(json['createdAt'] as String)
          : DateTime.now(),
      updatedAt: json['updatedAt'] != null
          ? DateTime.parse(json['updatedAt'] as String)
          : DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'clientId': clientId,
      'name': name,
      'designation': designation,
      'phone': phone,
      'email': email,
      'notes': notes,
      'gstNumber': gstNumber,
      'address': address,
      'addressParts': addressParts.toJson(),
      'photoUrl': photoUrl,
      'clientName': clientName,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  SubContractorDefinition copyWith({
    int? id,
    int? clientId,
    String? name,
    String? designation,
    String? phone,
    String? email,
    String? notes,
    String? gstNumber,
    String? address,
    AddressParts? addressParts,
    String? photoUrl,
    String? clientName,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return SubContractorDefinition(
      id: id ?? this.id,
      clientId: clientId ?? this.clientId,
      name: name ?? this.name,
      designation: designation ?? this.designation,
      phone: phone ?? this.phone,
      email: email ?? this.email,
      notes: notes ?? this.notes,
      gstNumber: gstNumber ?? this.gstNumber,
      address: address ?? this.address,
      addressParts: addressParts ?? this.addressParts,
      photoUrl: photoUrl ?? this.photoUrl,
      clientName: clientName ?? this.clientName,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
