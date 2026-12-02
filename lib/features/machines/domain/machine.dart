import 'package:core_erp/core/domain/address_parts.dart';
import 'machine_capability.dart';

enum MachineStatus { active, maintenance, decommissioned }

enum CustomPropertyType { text, numeric, dropdown }

class CustomProperty {
  const CustomProperty({
    required this.key,
    required this.value,
    this.type = CustomPropertyType.text,
    this.unitId,
    this.options = const [],
  });

  final String key;
  final String value;
  final CustomPropertyType type;
  final int? unitId;
  final List<String> options;

  CustomProperty copyWith({
    String? key,
    String? value,
    CustomPropertyType? type,
    int? unitId,
    List<String>? options,
  }) {
    return CustomProperty(
      key: key ?? this.key,
      value: value ?? this.value,
      type: type ?? this.type,
      unitId: unitId ?? this.unitId,
      options: options ?? this.options,
    );
  }
}

const Object _absent = Object();

class Machine {
  const Machine({
    required this.id,
    required this.name,
    required this.assetId,
    this.barcode = '',
    required this.primaryPhotoUrl,
    required this.groupId,
    required this.makeModel,
    required this.serialNumber,
    this.location,
    this.installationDate,
    required this.status,
    this.reportOutputPerHour,
    this.setupMinutes,
    this.laborCount,
    this.powerKw,
    this.machineMake = '',
    this.manufacturedYear,
    this.manufacturedOn,
    this.feederMake = '',
    this.runningHours,
    this.strokesPerMinute,
    this.capacityKind = '',
    this.capacityKgf,
    this.dieFeedType = '',
    this.machineWeight = '',
    this.machineContact = '',
    this.machineContactPhone = '',
    this.machineContactEmail = '',
    this.machineContactAddress = '',
    this.machineContactAddressParts = AddressParts.empty,
    this.feederSize = FeederSize.none,
    this.compressorType = '',
    this.compressorStages = '',
    this.compressorLubrication = '',
    this.compressorDrive = '',
    this.workingPressure = '',
    this.maxPressure = '',
    this.airDelivery = '',
    this.tankCapacity = '',
    this.noiseLevel = '',
    this.machineContactPhones,
    this.machineContactEmails,
    this.machineContactAddresses,
    this.machineRpm = '',
    this.motorHp = '',
    this.motorMake = '',
    this.motorMadeOn,
    this.motorPhase = '',
    this.motorRpm = '',
    this.pulleySize = '',
    this.reportNotes = '',
    this.customProperties = const [],
    this.capabilities = const [],
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String assetId;

  /// Unique system-generated scan code for the machine (falls back to [assetId]
  /// server-side when unset).
  final String barcode;
  final String primaryPhotoUrl;
  final int? groupId;
  final String makeModel;
  final String serialNumber;
  final String? location;
  final DateTime? installationDate;
  final MachineStatus status;
  final double? reportOutputPerHour;
  final double? setupMinutes;
  final double? laborCount;
  final double? powerKw;
  // --- the machine sheet (migrations/049) ------------------------------------

  /// Who built it. Its own column rather than [makeModel], which the editor
  /// treats as legacy and blanks on every save.
  final String machineMake;

  /// The year it was built — a year, not a date, because that is all anyone
  /// records. Distinct from [installationDate], which is when it arrived here.
  final int? manufacturedYear;

  /// D.O.M. as a date ('YYYY-MM-DD'), when it was picked on a calendar.
  final String? manufacturedOn;

  /// The make of the feeder attached to it. NOT the pipeline sense of the
  /// word, which is an upstream node in a graph.
  final String feederMake;

  /// The latest meter reading, and the rated strokes per minute.
  final int? runningHours;
  final int? strokesPerMinute;

  /// `''` | `rated` | `free_hand`. Stored rather than inferred: a bench with
  /// no rated tonnage is a fact, and a blank is the absence of one.
  final String capacityKind;

  /// An integer count of kilograms-force, per the units contract.
  final int? capacityKgf;

  /// What tooling it takes — Manual, Semi Prog, Progressive. NOT a die's own
  /// type, which is Cutting or Bending.
  final String dieFeedType;

  // Weight and motor (owner, 2026-11-30): each a dropdown of what was typed
  // before, kept as typed.
  /// Machine weight, as typed — "1500".
  final String machineWeight;

  /// Who to call about the machine — a name or a number, as typed (owner,
  /// 2026-12-01: in Machine Profile).
  final String machineContact;

  /// The contact's number, email and address — filled in the drop-down under
  /// Machine Contact (owner, 2026-12-01).
  final String machineContactPhone;
  final String machineContactEmail;
  final String machineContactAddress;

  /// [machineContactAddress] in its parts (2026-12-01).
  final AddressParts machineContactAddressParts;

  /// A feeder's capacity: the size of strip it takes (owner, 2026-12-02).
  /// Empty for a machine whose capacity is a force ([capacityKgf]).
  final FeederSize feederSize;

  /// A compressor's spec sheet (owner, 2026-12-02), the columns makers'
  /// catalogues list; kept as typed, each label carrying its unit.
  final String compressorType; // Compressor type
  final String compressorStages; // Stages
  final String compressorLubrication; // Lubrication
  final String compressorDrive; // Drive
  final String workingPressure; // Working pressure, bar
  final String maxPressure; // Maximum pressure, bar
  final String airDelivery; // Free air delivery, CFM
  final String tankCapacity; // Tank, litres
  final String noiseLevel; // Noise, dB

  /// Every number, email and address the contact has (owner, 2026-12-02:
  /// "there can be multiple"), the single ones above first. Null says nothing
  /// — not sent, so a save that never showed them (the item sheet) cannot
  /// clear them.
  final List<String>? machineContactPhones;
  final List<String>? machineContactEmails;
  final List<AddressParts>? machineContactAddresses;

  /// The contact's numbers, with the single one when no list was read.
  List<String> get contactPhones =>
      machineContactPhones ??
      [if (machineContactPhone.trim().isNotEmpty) machineContactPhone.trim()];
  List<String> get contactEmails =>
      machineContactEmails ??
      [if (machineContactEmail.trim().isNotEmpty) machineContactEmail.trim()];
  List<AddressParts> get contactAddresses =>
      machineContactAddresses ??
      [if (!machineContactAddressParts.isEmpty) machineContactAddressParts];

  /// The machine's own revolutions per minute, as typed — not the motor's.
  final String machineRpm;

  /// Motor horse power, as typed.
  final String motorHp;

  /// Who made the motor.
  final String motorMake;

  /// When the motor was made ('YYYY-MM-DD'), or null — its own date, not
  /// the machine's.
  final String? motorMadeOn;

  /// Motor phase — "3 phase".
  final String motorPhase;

  /// Motor revolutions per minute, as typed.
  final String motorRpm;

  /// Pulley size, as typed.
  final String pulleySize;

  final String reportNotes;
  final List<CustomProperty> customProperties;
  final List<MachineCapability> capabilities;
  final DateTime createdAt;
  final DateTime updatedAt;

  Machine copyWith({
    String? id,
    String? name,
    String? assetId,
    String? barcode,
    String? primaryPhotoUrl,
    int? groupId,
    String? makeModel,
    String? serialNumber,
    Object? location = _absent,
    DateTime? installationDate,
    MachineStatus? status,
    Object? reportOutputPerHour = _absent,
    Object? setupMinutes = _absent,
    Object? laborCount = _absent,
    Object? powerKw = _absent,
    String? machineMake,
    Object? manufacturedYear = _absent,
    Object? manufacturedOn = _absent,
    String? feederMake,
    Object? runningHours = _absent,
    Object? strokesPerMinute = _absent,
    String? capacityKind,
    Object? capacityKgf = _absent,
    String? dieFeedType,
    String? machineWeight,
    String? machineContact,
    String? machineContactPhone,
    String? machineContactEmail,
    String? machineContactAddress,
    AddressParts? machineContactAddressParts,
    FeederSize? feederSize,
    String? compressorType,
    String? compressorStages,
    String? compressorLubrication,
    String? compressorDrive,
    String? workingPressure,
    String? maxPressure,
    String? airDelivery,
    String? tankCapacity,
    String? noiseLevel,
    List<String>? machineContactPhones,
    List<String>? machineContactEmails,
    List<AddressParts>? machineContactAddresses,
    String? machineRpm,
    String? motorHp,
    String? motorMake,
    Object? motorMadeOn = _absent,
    String? motorPhase,
    String? motorRpm,
    String? pulleySize,
    String? reportNotes,
    List<CustomProperty>? customProperties,
    List<MachineCapability>? capabilities,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Machine(
      id: id ?? this.id,
      name: name ?? this.name,
      assetId: assetId ?? this.assetId,
      barcode: barcode ?? this.barcode,
      primaryPhotoUrl: primaryPhotoUrl ?? this.primaryPhotoUrl,
      groupId: groupId ?? this.groupId,
      makeModel: makeModel ?? this.makeModel,
      serialNumber: serialNumber ?? this.serialNumber,
      location: location == _absent ? this.location : location as String?,
      installationDate: installationDate ?? this.installationDate,
      status: status ?? this.status,
      reportOutputPerHour: reportOutputPerHour == _absent
          ? this.reportOutputPerHour
          : reportOutputPerHour as double?,
      setupMinutes: setupMinutes == _absent
          ? this.setupMinutes
          : setupMinutes as double?,
      laborCount: laborCount == _absent
          ? this.laborCount
          : laborCount as double?,
      powerKw: powerKw == _absent ? this.powerKw : powerKw as double?,
      machineMake: machineMake ?? this.machineMake,
      manufacturedYear: manufacturedYear == _absent
          ? this.manufacturedYear
          : manufacturedYear as int?,
      manufacturedOn: manufacturedOn == _absent
          ? this.manufacturedOn
          : manufacturedOn as String?,
      feederMake: feederMake ?? this.feederMake,
      runningHours: runningHours == _absent
          ? this.runningHours
          : runningHours as int?,
      strokesPerMinute: strokesPerMinute == _absent
          ? this.strokesPerMinute
          : strokesPerMinute as int?,
      capacityKind: capacityKind ?? this.capacityKind,
      capacityKgf: capacityKgf == _absent
          ? this.capacityKgf
          : capacityKgf as int?,
      dieFeedType: dieFeedType ?? this.dieFeedType,
      machineWeight: machineWeight ?? this.machineWeight,
      machineContact: machineContact ?? this.machineContact,
      machineContactPhone: machineContactPhone ?? this.machineContactPhone,
      machineContactEmail: machineContactEmail ?? this.machineContactEmail,
      machineContactAddress:
          machineContactAddress ?? this.machineContactAddress,
      machineContactAddressParts:
          machineContactAddressParts ?? this.machineContactAddressParts,
      feederSize: feederSize ?? this.feederSize,
      compressorType: compressorType ?? this.compressorType,
      compressorStages: compressorStages ?? this.compressorStages,
      compressorLubrication: compressorLubrication ?? this.compressorLubrication,
      compressorDrive: compressorDrive ?? this.compressorDrive,
      workingPressure: workingPressure ?? this.workingPressure,
      maxPressure: maxPressure ?? this.maxPressure,
      airDelivery: airDelivery ?? this.airDelivery,
      tankCapacity: tankCapacity ?? this.tankCapacity,
      noiseLevel: noiseLevel ?? this.noiseLevel,
      machineContactPhones: machineContactPhones ?? this.machineContactPhones,
      machineContactEmails: machineContactEmails ?? this.machineContactEmails,
      machineContactAddresses:
          machineContactAddresses ?? this.machineContactAddresses,
      machineRpm: machineRpm ?? this.machineRpm,
      motorHp: motorHp ?? this.motorHp,
      motorMake: motorMake ?? this.motorMake,
      motorMadeOn: motorMadeOn == _absent
          ? this.motorMadeOn
          : motorMadeOn as String?,
      motorPhase: motorPhase ?? this.motorPhase,
      motorRpm: motorRpm ?? this.motorRpm,
      pulleySize: pulleySize ?? this.pulleySize,
      reportNotes: reportNotes ?? this.reportNotes,
      customProperties: customProperties ?? this.customProperties,
      capabilities: capabilities ?? this.capabilities,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// One pending production run in a machine's queue (machine queue popup).
class MachineQueueItem {
  const MachineQueueItem({
    required this.runId,
    required this.runName,
    this.createdBy,
    this.clientName = '',
    this.orderNo = '',
    this.weightKg = 0,
    this.status = '',
  });

  final String runId;
  final String runName;
  final String? createdBy;
  final String clientName;
  final String orderNo;
  final double weightKg;
  final String status;

  factory MachineQueueItem.fromJson(Map<String, dynamic> json) {
    return MachineQueueItem(
      runId: '${json['runId'] ?? ''}',
      runName: '${json['runName'] ?? ''}',
      createdBy: json['createdBy'] as String?,
      clientName: (json['clientName'] as String?) ?? '',
      orderNo: (json['orderNo'] as String?) ?? '',
      weightKg: (json['weightKg'] as num?)?.toDouble() ?? 0,
      status: (json['status'] as String?) ?? '',
    );
  }
}

class MachineAssetUploadIntentInput {
  const MachineAssetUploadIntentInput({
    required this.machineId,
    required this.fileName,
    required this.contentType,
    required this.sizeBytes,
    required this.sha256,
    this.isPrimary = true,
  });

  final String machineId;
  final String fileName;
  final String contentType;
  final int sizeBytes;
  final String sha256;
  final bool isPrimary;
}

class MachineAssetUploadIntent {
  const MachineAssetUploadIntent({
    required this.alreadyUploaded,
    this.photoUrl,
    this.upload,
  });

  final bool alreadyUploaded;
  final String? photoUrl; // the final url if already uploaded
  final MachineAssetUploadTarget? upload;
}

class MachineAssetUploadTarget {
  const MachineAssetUploadTarget({
    required this.uploadSessionId,
    required this.objectKey,
    required this.uploadUrl,
    required this.headers,
    this.expiresAt,
  });

  final String uploadSessionId;
  final String objectKey;
  final Uri uploadUrl;
  final Map<String, String> headers;
  final DateTime? expiresAt;
}

class CompleteMachineAssetUploadInput {
  const CompleteMachineAssetUploadInput({
    required this.uploadSessionId,
    required this.objectKey,
    required this.machineId,
  });

  final String uploadSessionId;
  final String objectKey;
  final String machineId;
}

/// A refused machine save, with what the server said about it.
///
/// `machine_asset_id_duplicate` is the one worth keying off: asset ids are
/// unique across the whole plant while the number series is per type, so a
/// suggestion can collide with a machine of another type or one numbered by
/// hand years ago. The server offers the next free number rather than refusing
/// flatly.
class MachineSaveException implements Exception {
  const MachineSaveException(this.message, {this.code, this.suggestedAssetId});

  final String message;
  final String? code;
  final String? suggestedAssetId;

  @override
  String toString() => message;
}

/// A feeder's capacity (owner, 2026-12-02): the strip it takes, a length and
/// a breadth, each from a minimum to a maximum. Lengths are whole nanometres
/// with the unit they were typed in (the units contract); null where not
/// given.
class FeederSize {
  const FeederSize({
    this.lengthMinNm,
    this.lengthMaxNm,
    this.breadthMinNm,
    this.breadthMaxNm,
    this.unit = 'mm',
  });

  static const FeederSize none = FeederSize();

  final int? lengthMinNm;
  final int? lengthMaxNm;
  final int? breadthMinNm;
  final int? breadthMaxNm;
  final String unit;

  bool get isEmpty =>
      lengthMinNm == null &&
      lengthMaxNm == null &&
      breadthMinNm == null &&
      breadthMaxNm == null;

  factory FeederSize.fromJson(Map<String, dynamic> json) {
    int? nm(String key) => (json[key] as num?)?.toInt();
    return FeederSize(
      lengthMinNm: nm('feedLengthMinNm'),
      lengthMaxNm: nm('feedLengthMaxNm'),
      breadthMinNm: nm('feedBreadthMinNm'),
      breadthMaxNm: nm('feedBreadthMaxNm'),
      unit: (json['feedUnit'] as String?) ?? 'mm',
    );
  }

  Map<String, dynamic> toJson() => {
    'feedLengthMinNm': lengthMinNm,
    'feedLengthMaxNm': lengthMaxNm,
    'feedBreadthMinNm': breadthMinNm,
    'feedBreadthMaxNm': breadthMaxNm,
    'feedUnit': unit,
  };
}
