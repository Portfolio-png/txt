import '../../../core/domain/address_parts.dart';

class CreateSubContractorInput {
  final String name;
  final String designation;
  final String phone;
  final String email;
  final String notes;
  final String gstNumber;
  final String address;
  final String photoUrl;

  /// The address in its parts; null sends none.
  final AddressParts? addressParts;

  const CreateSubContractorInput({
    required this.name,
    this.designation = '',
    this.phone = '',
    this.email = '',
    this.notes = '',
    this.gstNumber = '',
    this.address = '',
    this.photoUrl = '',
    this.addressParts,
  });

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'designation': designation,
      'phone': phone,
      'email': email,
      'notes': notes,
      'gstNumber': gstNumber,
      'address': address,
      'photoUrl': photoUrl,
      if (addressParts != null) 'addressParts': addressParts!.toJson(),
    };
  }
}

class UpdateSubContractorInput {
  final String? name;
  final String? designation;
  final String? phone;
  final String? email;
  final String? notes;
  final String? gstNumber;
  final String? address;
  final String? photoUrl;

  /// The address in its parts; null sends none (the server keeps them).
  final AddressParts? addressParts;

  const UpdateSubContractorInput({
    this.name,
    this.designation,
    this.phone,
    this.email,
    this.notes,
    this.gstNumber,
    this.address,
    this.photoUrl,
    this.addressParts,
  });

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{};
    if (name != null) map['name'] = name;
    if (designation != null) map['designation'] = designation;
    if (phone != null) map['phone'] = phone;
    if (email != null) map['email'] = email;
    if (notes != null) map['notes'] = notes;
    if (gstNumber != null) map['gstNumber'] = gstNumber;
    if (address != null) map['address'] = address;
    if (photoUrl != null) map['photoUrl'] = photoUrl;
    if (addressParts != null) map['addressParts'] = addressParts!.toJson();
    return map;
  }
}
