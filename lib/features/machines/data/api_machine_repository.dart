import 'package:core_erp/core/domain/address_parts.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:core_erp/core/services/config_service.dart';
import '../domain/machine.dart';
import '../domain/machine_capability.dart';
import 'machine_repository.dart';

class ApiMachineRepository implements MachineRepository {
  ApiMachineRepository({
    http.Client? client,
    this.baseUrl = 'http://localhost:8080',
    this.useMockResponses = true,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  static final List<Machine> _mockMachines = [
    Machine(
      id: 'm1',
      name: 'Amada CNC Press Brake',
      assetId: 'MAC-1001',
      primaryPhotoUrl:
          'https://images.unsplash.com/photo-1565439390237-db561c2ba24e?auto=format&fit=crop&q=80',
      groupId: null,
      makeModel: 'Amada HDS-8025NT',
      serialNumber: 'AMD-909283',
      location: 'Press Shop A',
      installationDate: DateTime(2022, 5, 10),
      status: MachineStatus.active,
      reportOutputPerHour: 450,
      setupMinutes: 20,
      laborCount: 1,
      powerKw: 7.5,
      customProperties: const [
        CustomProperty(key: 'Tonnage', value: '80T'),
        CustomProperty(key: 'Bed Length', value: '2500mm'),
      ],
      createdAt: DateTime.now().subtract(const Duration(days: 300)),
      updatedAt: DateTime.now().subtract(const Duration(days: 2)),
    ),
    Machine(
      id: 'm2',
      name: 'Haas VF-2SS CNC Mill',
      assetId: 'MAC-1002',
      primaryPhotoUrl:
          'https://images.unsplash.com/photo-1610484557978-56961cf3d623?auto=format&fit=crop&q=80',
      groupId: null,
      makeModel: 'Haas VF-2SS',
      serialNumber: 'HSS-10020',
      location: 'CNC Line 2',
      installationDate: DateTime(2023, 1, 15),
      status: MachineStatus.maintenance,
      reportOutputPerHour: 120,
      setupMinutes: 35,
      laborCount: 1,
      powerKw: 11,
      customProperties: const [
        CustomProperty(key: 'Spindle Speed', value: '12000 RPM'),
        CustomProperty(key: 'Axis', value: '3-Axis'),
      ],
      createdAt: DateTime.now().subtract(const Duration(days: 150)),
      updatedAt: DateTime.now().subtract(const Duration(days: 5)),
    ),
  ];

  @override
  Future<void> init() async {}

  @override
  Future<List<Machine>> fetchMachines() async {
    if (useMockResponses) {
      await Future.delayed(const Duration(milliseconds: 300));
      return List.unmodifiable(_mockMachines);
    }

    final uri = Uri.parse('$baseUrl/api/machines');
    final response = await _client.get(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw Exception(
        payload['error'] as String? ?? 'Failed to fetch machines',
      );
    }

    final list = payload['machines'] as List<dynamic>? ?? [];
    return list
        .map((item) => _machineFromJson(item as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<MachineQueueItem>> fetchMachineQueue(String machineId) async {
    if (useMockResponses) return const [];
    final uri = Uri.parse('$baseUrl/api/machines/$machineId/queue');
    final response = await _client.get(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw Exception(
        payload['error'] as String? ?? 'Failed to fetch machine queue',
      );
    }
    final list = payload['queue'] as List<dynamic>? ?? [];
    return list
        .map((e) => MachineQueueItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<Machine> getMachine(String id) async {
    if (useMockResponses) {
      await Future.delayed(const Duration(milliseconds: 150));
      return _mockMachines.firstWhere((m) => m.id == id);
    }

    final uri = Uri.parse('$baseUrl/api/machines/$id');
    final response = await _client.get(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw Exception(payload['error'] as String? ?? 'Failed to get machine');
    }

    return _machineFromJson(payload['machine'] as Map<String, dynamic>);
  }

  @override
  Future<Machine> saveMachine(Machine machine) async {
    if (useMockResponses) {
      await Future.delayed(const Duration(milliseconds: 300));
      final isNew = machine.id.isEmpty || machine.id.startsWith('temp_');
      final newMachine = isNew
          ? machine.copyWith(
              id: DateTime.now().millisecondsSinceEpoch.toString(),
              createdAt: DateTime.now(),
              updatedAt: DateTime.now(),
            )
          : machine.copyWith(updatedAt: DateTime.now());
      if (isNew) {
        _mockMachines.insert(0, newMachine);
      } else {
        final index = _mockMachines.indexWhere((m) => m.id == machine.id);
        if (index >= 0) {
          _mockMachines[index] = newMachine;
        }
      }
      return newMachine;
    }

    final uri = Uri.parse('$baseUrl/api/machines');
    final body = jsonEncode(_machineToJson(machine));
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: body,
    );
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      // The code and the suggestion are carried, not flattened into a string:
      // a taken machine number needs a different answer from a dead network,
      // and the server already offered the next free one.
      throw MachineSaveException(
        payload['error'] as String? ?? 'Failed to save machine',
        code: payload['code'] as String?,
        suggestedAssetId: payload['suggestedAssetId'] as String?,
      );
    }

    return _machineFromJson(payload['machine'] as Map<String, dynamic>);
  }

  @override
  Future<void> deleteMachine(String id) async {
    if (useMockResponses) {
      await Future.delayed(const Duration(milliseconds: 200));
      _mockMachines.removeWhere((m) => m.id == id);
      return;
    }

    final uri = Uri.parse('$baseUrl/api/machines/$id');
    final response = await _client.delete(uri);
    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw Exception(
        payload['error'] as String? ?? 'Failed to delete machine',
      );
    }
  }

  @override
  Future<MachineAssetUploadIntent?> createAssetUploadIntent(
    MachineAssetUploadIntentInput input,
  ) async {
    if (useMockResponses) {
      await Future.delayed(const Duration(milliseconds: 300));
      return MachineAssetUploadIntent(
        alreadyUploaded: true,
        photoUrl:
            'https://images.unsplash.com/photo-1590494165264-1ebe3602eb80?auto=format&fit=crop&q=80',
        upload: null,
      );
    }

    final uri = Uri.parse(
      '$baseUrl/api/machines/${input.machineId}/assets/upload-intent',
    );
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'fileName': input.fileName,
        'contentType': input.contentType,
        'sizeBytes': input.sizeBytes,
        'sha256': input.sha256,
        'isPrimary': input.isPrimary,
      }),
    );

    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw Exception(
        payload['error'] as String? ?? 'Failed to create upload intent',
      );
    }

    final data = payload['intent'] as Map<String, dynamic>;
    final alreadyUploaded = data['alreadyUploaded'] as bool? ?? false;

    MachineAssetUploadTarget? uploadTarget;
    if (data['upload'] != null) {
      final uploadMap = data['upload'] as Map<String, dynamic>;
      final headersMap = uploadMap['headers'] as Map<String, dynamic>? ?? {};
      uploadTarget = MachineAssetUploadTarget(
        uploadSessionId: uploadMap['uploadSessionId'] as String? ?? '',
        objectKey: uploadMap['objectKey'] as String? ?? '',
        uploadUrl: Uri.parse(uploadMap['uploadUrl'] as String? ?? ''),
        headers: headersMap.map((k, v) => MapEntry(k, v.toString())),
        expiresAt: uploadMap['expiresAt'] != null
            ? DateTime.tryParse(uploadMap['expiresAt'] as String)
            : null,
      );
    }

    String? finalUrl;
    if (alreadyUploaded && data['asset'] != null) {
      final assetMap = data['asset'] as Map<String, dynamic>;
      // The link that does not expire: this URL is saved on the record.
      finalUrl =
          assetMap['viewUrl'] as String? ?? assetMap['readUrl'] as String?;
    }

    return MachineAssetUploadIntent(
      alreadyUploaded: alreadyUploaded,
      photoUrl: finalUrl,
      upload: uploadTarget,
    );
  }

  @override
  Future<String?> completeAssetUpload(
    CompleteMachineAssetUploadInput input,
  ) async {
    if (useMockResponses) {
      await Future.delayed(const Duration(milliseconds: 300));
      return 'https://images.unsplash.com/photo-1590494165264-1ebe3602eb80?auto=format&fit=crop&q=80';
    }

    final uri = Uri.parse(
      '$baseUrl/api/machines/${input.machineId}/assets/upload-complete',
    );
    final response = await _client.post(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'uploadSessionId': input.uploadSessionId,
        'objectKey': input.objectKey,
      }),
    );

    final payload = _decodeJsonObject(response.body);
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        payload['success'] != true) {
      throw Exception(
        payload['error'] as String? ?? 'Failed to complete upload',
      );
    }

    final asset = payload['asset'] as Map<String, dynamic>?;
    return asset?['viewUrl'] as String? ?? asset?['readUrl'] as String?;
  }

  Map<String, dynamic> _decodeJsonObject(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Unexpected response shape.');
    }
    return decoded;
  }

  MachineStatus _parseStatus(String statusStr) {
    switch (statusStr) {
      case 'maintenance':
        return MachineStatus.maintenance;
      case 'decommissioned':
        return MachineStatus.decommissioned;
      case 'active':
      default:
        return MachineStatus.active;
    }
  }

  String _statusToString(MachineStatus status) {
    switch (status) {
      case MachineStatus.maintenance:
        return 'maintenance';
      case MachineStatus.decommissioned:
        return 'decommissioned';
      case MachineStatus.active:
        return 'active';
    }
  }

  CustomPropertyType _parsePropertyType(String typeStr) {
    if (typeStr == 'numeric') {
      return CustomPropertyType.numeric;
    }
    if (typeStr == 'dropdown') {
      return CustomPropertyType.dropdown;
    }
    return CustomPropertyType.text;
  }

  String _propertyTypeToString(CustomPropertyType type) {
    if (type == CustomPropertyType.numeric) {
      return 'numeric';
    }
    if (type == CustomPropertyType.dropdown) {
      return 'dropdown';
    }
    return 'text';
  }

  CustomProperty _propertyFromJson(Map<String, dynamic> json) {
    return CustomProperty(
      key: json['key'] as String? ?? '',
      value: json['value'] as String? ?? '',
      type: _parsePropertyType(json['type'] as String? ?? 'text'),
      unitId: json['unitId'] as int?,
      options:
          (json['options'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
    );
  }

  Map<String, dynamic> _propertyToJson(CustomProperty prop) {
    return {
      'key': prop.key,
      'value': prop.value,
      'type': _propertyTypeToString(prop.type),
      'unitId': prop.unitId,
      'options': prop.options,
    };
  }

  double? _doubleFromJson(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  /// One row of the list (or the record endpoint) as the app holds it. Public
  /// so the local-first decorator parses a replica row exactly as this does.
  Machine machineFromJson(Map<String, dynamic> json) => _machineFromJson(json);

  /// What a save sends — and, laid over the stored row, what a save queued
  /// on this computer shows until the server has it (doc 18).
  Map<String, dynamic> machineToJson(Machine machine) =>
      _machineToJson(machine);

  Machine _machineFromJson(Map<String, dynamic> json) {
    return Machine(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      assetId: json['assetId'] as String? ?? '',
      barcode: json['barcode'] as String? ?? '',
      primaryPhotoUrl: json['primaryPhotoUrl'] as String? ?? '',
      groupId: json['groupId'] as int?,
      makeModel: json['makeModel'] as String? ?? '',
      serialNumber: json['serialNumber'] as String? ?? '',
      location: json['location'] as String?,
      installationDate: json['installationDate'] != null
          ? DateTime.tryParse(json['installationDate'] as String)
          : null,
      status: _parseStatus(json['status'] as String? ?? ''),
      reportOutputPerHour: _doubleFromJson(json['reportOutputPerHour']),
      setupMinutes: _doubleFromJson(json['setupMinutes']),
      laborCount: _doubleFromJson(json['laborCount']),
      powerKw: _doubleFromJson(json['powerKw']),
      // The machine sheet (migrations/049). Read back in full so the editor
      // can correct what the wizard wrote — and so a save from the editor
      // cannot blank it by leaving it out.
      machineMake: json['machineMake'] as String? ?? '',
      manufacturedYear: json['manufacturedYear'] as int?,
      manufacturedOn: json['manufacturedOn'] as String?,
      feederMake: json['feederMake'] as String? ?? '',
      runningHours: json['runningHours'] as int?,
      strokesPerMinute: json['strokesPerMinute'] as int?,
      capacityKind: json['capacityKind'] as String? ?? '',
      capacityKgf: json['capacityKgf'] as int?,
      dieFeedType: json['dieFeedType'] as String? ?? '',
      machineWeight: json['machineWeight'] as String? ?? '',
      machineContact: json['machineContact'] as String? ?? '',
      machineContactPhone: json['machineContactPhone'] as String? ?? '',
      machineContactEmail: json['machineContactEmail'] as String? ?? '',
      machineContactAddress: json['machineContactAddress'] as String? ?? '',
      machineContactAddressParts: AddressParts.ofRecord(
        json,
        key: 'machineContactAddressParts',
        prefix: 'machine_contact_address_',
      ),
      feederSize: FeederSize.fromJson(json),
      compressorType: json['compressorType'] as String? ?? '',
      compressorStages: json['compressorStages'] as String? ?? '',
      compressorLubrication: json['compressorLubrication'] as String? ?? '',
      compressorDrive: json['compressorDrive'] as String? ?? '',
      workingPressure: json['workingPressure'] as String? ?? '',
      maxPressure: json['maxPressure'] as String? ?? '',
      airDelivery: json['airDelivery'] as String? ?? '',
      tankCapacity: json['tankCapacity'] as String? ?? '',
      noiseLevel: json['noiseLevel'] as String? ?? '',
      // Lists from a server that has them (2026-12-02); null from an older
      // one, and the single fields stand in.
      machineContactPhones: (json['machineContactPhones'] as List?)
          ?.map((v) => '$v')
          .toList(),
      machineContactEmails: (json['machineContactEmails'] as List?)
          ?.map((v) => '$v')
          .toList(),
      machineContactAddresses: (json['machineContactAddresses'] as List?)
          ?.whereType<Map>()
          .map((v) => AddressParts.fromJsonOrEmpty(Map<String, dynamic>.from(v)))
          .toList(),
      machineRpm: json['machineRpm'] as String? ?? '',
      motorHp: json['motorHp'] as String? ?? '',
      motorMake: json['motorMake'] as String? ?? '',
      motorMadeOn: json['motorMadeOn'] as String?,
      motorPhase: json['motorPhase'] as String? ?? '',
      motorRpm: json['motorRpm'] as String? ?? '',
      pulleySize: json['pulleySize'] as String? ?? '',
      reportNotes: json['reportNotes'] as String? ?? '',
      customProperties: ConfigService.instance.disableMachineCustomFields
          ? const []
          : (json['customProperties'] as List<dynamic>? ?? [])
                .map((p) => _propertyFromJson(p as Map<String, dynamic>))
                .toList(),
      capabilities: (json['capabilities'] as List<dynamic>? ?? [])
          .map((c) => MachineCapability.fromJson(c as Map<String, dynamic>))
          .toList(),
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'] as String) ?? DateTime.now()
          : DateTime.now(),
      updatedAt: json['updatedAt'] != null
          ? DateTime.tryParse(json['updatedAt'] as String) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  Map<String, dynamic> _machineToJson(Machine m) {
    return {
      // A new one has no id yet: '' was sent, and the save's contract (an
      // integer or nothing, since 2026-11-19) refused every new one.
      'id': int.tryParse(m.id.trim()),
      'name': m.name,
      'assetId': m.assetId,
      'barcode': m.barcode,
      // Not sent: the main photo's link is the photo store's (uploads and
      // the gallery set it). A form's copy is from when it opened, and sent
      // back it would hide a photo added since. Absent keeps it.
      'groupId': m.groupId,
      'makeModel': m.makeModel,
      'serialNumber': m.serialNumber,
      'location': m.location,
      'installationDate': m.installationDate?.toIso8601String(),
      'status': _statusToString(m.status),
      'reportOutputPerHour': m.reportOutputPerHour,
      'setupMinutes': m.setupMinutes,
      'laborCount': m.laborCount,
      'powerKw': m.powerKw,
      'machineMake': m.machineMake,
      'manufacturedYear': m.manufacturedYear,
      if (m.manufacturedOn != null) 'manufacturedOn': m.manufacturedOn,
      'feederMake': m.feederMake,
      'runningHours': m.runningHours,
      'strokesPerMinute': m.strokesPerMinute,
      'capacityKind': m.capacityKind,
      'capacityKgf': m.capacityKgf,
      'dieFeedType': m.dieFeedType,
      'machineWeight': m.machineWeight,
      'machineContact': m.machineContact,
      'machineContactPhone': m.machineContactPhone,
      'machineContactEmail': m.machineContactEmail,
      'machineContactAddress': m.machineContactAddress,
      // Not sent empty over a one-line address from before the parts: that
      // would write the line away (the server rebuilds it from the parts).
      if (!(m.machineContactAddressParts.isEmpty &&
          m.machineContactAddress.trim().isNotEmpty))
        'machineContactAddressParts': m.machineContactAddressParts.toJson(),
      // A feeder's size; null clears a part (every save starts from the
      // machine, so what it has is sent back).
      ...m.feederSize.toJson(),
      // A compressor's spec sheet, as typed.
      'compressorType': m.compressorType,
      'compressorStages': m.compressorStages,
      'compressorLubrication': m.compressorLubrication,
      'compressorDrive': m.compressorDrive,
      'workingPressure': m.workingPressure,
      'maxPressure': m.maxPressure,
      'airDelivery': m.airDelivery,
      'tankCapacity': m.tankCapacity,
      'noiseLevel': m.noiseLevel,
      // The whole lists, only when the editor showed them (null says
      // nothing; [] clears).
      if (m.machineContactPhones != null)
        'machineContactPhones': m.machineContactPhones,
      if (m.machineContactEmails != null)
        'machineContactEmails': m.machineContactEmails,
      if (m.machineContactAddresses != null)
        'machineContactAddresses': [
          for (final a in m.machineContactAddresses!) a.toJson(),
        ],
      'machineRpm': m.machineRpm,
      'motorHp': m.motorHp,
      'motorMake': m.motorMake,
      // Always sent: null clears it (every save starts from the machine).
      'motorMadeOn': m.motorMadeOn,
      'motorPhase': m.motorPhase,
      'motorRpm': m.motorRpm,
      'pulleySize': m.pulleySize,
      'reportNotes': m.reportNotes,
      'customProperties': ConfigService.instance.disableMachineCustomFields
          ? const []
          : m.customProperties.map(_propertyToJson).toList(),
      'capabilities': m.capabilities.map((c) => c.toJson()).toList(),
      'createdAt': m.createdAt.toIso8601String(),
      'updatedAt': m.updatedAt.toIso8601String(),
    };
  }
}
