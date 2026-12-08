import '../../../core/domain/address_parts.dart';

export '../../../core/domain/address_parts.dart';

/// The login/profile account connected to an in-house employee (unified People).
class EmployeeLogin {
  final int userId;
  final String email;
  final String role;
  final bool isActive;

  /// Always empty from a current server: PINs are stored as a keyed hash and
  /// never sent back (backend kernel/pin-hash.js). Kept for older servers.
  final String loginCode;

  /// Whether the account has a 4-digit staff login PIN.
  final bool hasLoginCode;

  const EmployeeLogin({
    required this.userId,
    this.email = '',
    this.role = '',
    this.isActive = true,
    this.loginCode = '',
    this.hasLoginCode = false,
  });

  factory EmployeeLogin.fromJson(Map<String, dynamic> json) {
    return EmployeeLogin(
      userId: json['userId'] as int,
      email: json['email'] as String? ?? '',
      role: json['role'] as String? ?? '',
      isActive: json['isActive'] as bool? ?? true,
      loginCode: json['loginCode'] as String? ?? '',
      hasLoginCode: json['hasLoginCode'] as bool? ?? ((json['loginCode'] as String? ?? '').isNotEmpty),
    );
  }
}

/// An employee's address in its parts — the app-wide [AddressParts].
typedef EmployeeAddress = AddressParts;

/// Bank account for transfers, PF (UAN) and ESIC numbers, the joining date,
/// and for a freelancer the temporary address beside the permanent one
/// (owner, 2026-12-02). One value so the long employee save signatures stay
/// as they are.
class EmployeeExtras {
  const EmployeeExtras({
    this.joiningDate = '',
    this.leavingDate = '',
    this.uanNumber = '',
    this.esicNumber = '',
    this.bankAccountHolder = '',
    this.bankName = '',
    this.bankAccountNumber = '',
    this.bankIfsc = '',
    this.bankBranch = '',
    this.temporaryAddress = '',
    this.temporaryAddressParts = AddressParts.empty,
  });

  static const EmployeeExtras none = EmployeeExtras();

  /// YYYY-MM-DD, or empty.
  final String joiningDate;

  /// When they left, YYYY-MM-DD, or empty (owner, 2026-12-07). Never before
  /// [joiningDate] — the server refuses it.
  final String leavingDate;
  final String uanNumber;
  final String esicNumber;
  final String bankAccountHolder;
  final String bankName;
  final String bankAccountNumber;
  final String bankIfsc;
  final String bankBranch;

  /// A freelancer's temporary address; the record's `address` is permanent.
  final String temporaryAddress;
  final AddressParts temporaryAddressParts;

  bool get hasBank =>
      bankAccountHolder.isNotEmpty ||
      bankName.isNotEmpty ||
      bankAccountNumber.isNotEmpty ||
      bankIfsc.isNotEmpty ||
      bankBranch.isNotEmpty;

  factory EmployeeExtras.fromJson(Map<String, dynamic> json) => EmployeeExtras(
    joiningDate: json['joiningDate'] as String? ?? '',
    leavingDate: json['leavingDate'] as String? ?? '',
    uanNumber: json['uanNumber'] as String? ?? '',
    esicNumber: json['esicNumber'] as String? ?? '',
    bankAccountHolder: json['bankAccountHolder'] as String? ?? '',
    bankName: json['bankName'] as String? ?? '',
    bankAccountNumber: json['bankAccountNumber'] as String? ?? '',
    bankIfsc: json['bankIfsc'] as String? ?? '',
    bankBranch: json['bankBranch'] as String? ?? '',
    temporaryAddress: json['temporaryAddress'] as String? ?? '',
    temporaryAddressParts: json['temporaryAddressParts'] is Map<String, dynamic>
        ? AddressParts.fromJson(json['temporaryAddressParts'] as Map<String, dynamic>)
        : AddressParts.empty,
  );

  /// What a save sends. The temporary address goes as its parts.
  Map<String, dynamic> toJson() => {
    'joiningDate': joiningDate,
    'leavingDate': leavingDate,
    'uanNumber': uanNumber,
    'esicNumber': esicNumber,
    'bankAccountHolder': bankAccountHolder,
    'bankName': bankName,
    'bankAccountNumber': bankAccountNumber,
    'bankIfsc': bankIfsc,
    'bankBranch': bankBranch,
    'temporaryAddressParts': temporaryAddressParts.toJson(),
  };

  EmployeeExtras withTemporaryLine() => EmployeeExtras(
    joiningDate: joiningDate,
    leavingDate: leavingDate,
    uanNumber: uanNumber,
    esicNumber: esicNumber,
    bankAccountHolder: bankAccountHolder,
    bankName: bankName,
    bankAccountNumber: bankAccountNumber,
    bankIfsc: bankIfsc,
    bankBranch: bankBranch,
    temporaryAddress: temporaryAddressParts.oneLine,
    temporaryAddressParts: temporaryAddressParts,
  );
}

const Object _unset = Object();

class EmployeeDefinition {
  final int id;
  final int? departmentId;
  final String name;
  final String role;
  final String phone;
  final String aadharNumber;
  final String aadharPhotoUrl;
  final String panNumber;
  final String panPhotoUrl;
  final String address;

  /// [address] in its parts; empty for one saved before there were parts.
  final EmployeeAddress addressParts;
  final String employeePhotoUrl;
  final String employmentType;
  final String status;
  final String barcodeId;
  final String email;
  final String dateOfBirth;

  /// Bank, UAN, ESIC, joining date, temporary address (2026-12-02).
  final EmployeeExtras extras;
  final int? userId;
  final EmployeeLogin? login;
  final bool isArchived;
  final String createdAt;
  final String updatedAt;

  bool get isInHouse =>
      employmentType != 'freelancer' &&
      employmentType != 'job_work' &&
      employmentType != 'contractor';
  bool get hasLogin => login != null;

  const EmployeeDefinition({
    required this.id,
    this.departmentId,
    required this.name,
    this.role = '',
    this.phone = '',
    this.aadharNumber = '',
    this.aadharPhotoUrl = '',
    this.panNumber = '',
    this.panPhotoUrl = '',
    this.address = '',
    this.addressParts = EmployeeAddress.empty,
    this.employeePhotoUrl = '',
    this.employmentType = 'in-house',
    this.status = 'active',
    this.barcodeId = '',
    this.email = '',
    this.dateOfBirth = '',
    this.extras = EmployeeExtras.none,
    this.userId,
    this.login,
    this.isArchived = false,
    required this.createdAt,
    required this.updatedAt,
  });

  factory EmployeeDefinition.fromJson(Map<String, dynamic> json) {
    return EmployeeDefinition(
      id: json['id'] as int,
      departmentId: json['departmentId'] as int?,
      name: json['name'] as String? ?? '',
      role: json['role'] as String? ?? '',
      phone: json['phone'] as String? ?? '',
      aadharNumber: json['aadharNumber'] as String? ?? '',
      aadharPhotoUrl: json['aadharPhotoUrl'] as String? ?? '',
      panNumber: json['panNumber'] as String? ?? '',
      panPhotoUrl: json['panPhotoUrl'] as String? ?? '',
      address: json['address'] as String? ?? '',
      addressParts: json['addressParts'] is Map<String, dynamic>
          ? EmployeeAddress.fromJson(
              json['addressParts'] as Map<String, dynamic>,
            )
          : EmployeeAddress.empty,
      employeePhotoUrl: json['employeePhotoUrl'] as String? ?? '',
      employmentType: json['employmentType'] as String? ?? 'in-house',
      status: json['status'] as String? ?? 'active',
      barcodeId: json['barcodeId'] as String? ?? '',
      email: json['email'] as String? ?? '',
      dateOfBirth: json['dateOfBirth'] as String? ?? '',
      extras: EmployeeExtras.fromJson(json),
      userId: json['userId'] as int?,
      login: json['login'] is Map<String, dynamic>
          ? EmployeeLogin.fromJson(json['login'] as Map<String, dynamic>)
          : null,
      isArchived: json['isArchived'] as bool? ?? false,
      createdAt: json['createdAt'] as String? ?? '',
      updatedAt: json['updatedAt'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'departmentId': departmentId,
      'name': name,
      'role': role,
      'phone': phone,
      'aadharNumber': aadharNumber,
      'aadharPhotoUrl': aadharPhotoUrl,
      'panNumber': panNumber,
      'panPhotoUrl': panPhotoUrl,
      'address': address,
      'addressParts': addressParts.toJson(),
      'employeePhotoUrl': employeePhotoUrl,
      'employmentType': employmentType,
      'status': status,
      'barcodeId': barcodeId,
      'email': email,
      'dateOfBirth': dateOfBirth,
      ...extras.toJson(),
      'temporaryAddress': extras.temporaryAddress,
      'isArchived': isArchived,
      'createdAt': createdAt,
      'updatedAt': updatedAt,
    };
  }

  EmployeeDefinition copyWith({
    int? id,
    Object? departmentId = _unset,
    String? name,
    String? role,
    String? phone,
    String? aadharNumber,
    String? aadharPhotoUrl,
    String? panNumber,
    String? panPhotoUrl,
    String? address,
    EmployeeAddress? addressParts,
    String? employeePhotoUrl,
    String? employmentType,
    String? status,
    String? barcodeId,
    String? email,
    String? dateOfBirth,
    EmployeeExtras? extras,
    int? userId,
    EmployeeLogin? login,
    bool? isArchived,
    String? createdAt,
    String? updatedAt,
  }) {
    return EmployeeDefinition(
      id: id ?? this.id,
      departmentId: identical(departmentId, _unset)
          ? this.departmentId
          : departmentId as int?,
      name: name ?? this.name,
      role: role ?? this.role,
      phone: phone ?? this.phone,
      aadharNumber: aadharNumber ?? this.aadharNumber,
      aadharPhotoUrl: aadharPhotoUrl ?? this.aadharPhotoUrl,
      panNumber: panNumber ?? this.panNumber,
      panPhotoUrl: panPhotoUrl ?? this.panPhotoUrl,
      address: address ?? this.address,
      addressParts: addressParts ?? this.addressParts,
      employeePhotoUrl: employeePhotoUrl ?? this.employeePhotoUrl,
      employmentType: employmentType ?? this.employmentType,
      status: status ?? this.status,
      barcodeId: barcodeId ?? this.barcodeId,
      email: email ?? this.email,
      dateOfBirth: dateOfBirth ?? this.dateOfBirth,
      extras: extras ?? this.extras,
      userId: userId ?? this.userId,
      login: login ?? this.login,
      isArchived: isArchived ?? this.isArchived,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
