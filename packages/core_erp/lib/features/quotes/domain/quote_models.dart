import 'package:flutter/foundation.dart';

enum QuoteStatus {
  draft('draft', 'Draft'),
  sent('sent', 'Sent'),
  approved('approved', 'Approved'),
  converted('converted', 'Converted'),
  cancelled('cancelled', 'Cancelled');

  const QuoteStatus(this.apiValue, this.label);

  final String apiValue;
  final String label;

  static QuoteStatus fromApi(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    return QuoteStatus.values.firstWhere(
      (s) => s.apiValue == normalized,
      orElse: () => QuoteStatus.draft,
    );
  }
}

@immutable
class QuoteMachineOption {
  const QuoteMachineOption({required this.id, required this.name});

  final int id;
  final String name;
}

@immutable
class QuoteRouteStep {
  const QuoteRouteStep({
    required this.seq,
    required this.stageName,
    this.machineId,
    this.machineName = '',
    this.estimatedMinutes = 0,
    this.notes = '',
  });

  final int seq;
  final String stageName;
  final int? machineId;
  final String machineName;
  final double estimatedMinutes;
  final String notes;

  factory QuoteRouteStep.fromJson(Map<String, dynamic> json, {int fallbackSeq = 1}) {
    final rawMachineId = json['machineId'] ?? json['machine_id'];
    return QuoteRouteStep(
      seq: _parseInt(json['seq']) ?? fallbackSeq,
      stageName: '${json['stageName'] ?? json['stage_name'] ?? ''}'.trim(),
      machineId: rawMachineId == null ? null : _parseInt(rawMachineId),
      machineName: '${json['machineName'] ?? json['machine_name'] ?? ''}'.trim(),
      estimatedMinutes: _parseDouble(
        json['estimatedMinutes'] ?? json['estimated_minutes'],
      ),
      notes: '${json['notes'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'seq': seq,
    'stageName': stageName,
    'machineId': machineId,
    'machineName': machineName,
    'estimatedMinutes': estimatedMinutes,
    'notes': notes,
  };
}

@immutable
class QuoteLine {
  const QuoteLine({
    this.id = 0,
    this.quoteId = 0,
    this.seq = 1,
    required this.title,
    this.cadFileKey = '',
    this.cadFileName = '',
    this.cadFormat = '',
    this.cadBounds = const <String, dynamic>{},
    this.materialName = '',
    this.machineId,
    this.machineName = '',
    this.routeSteps = const <QuoteRouteStep>[],
    this.estimatedMinutes = 0,
    this.quantity = 1,
    this.unitPrice = 0,
    this.setupFee = 0,
    this.lineTotal = 0,
    this.itemId,
    this.orderItemId,
    this.notes = '',
  });

  final int id;
  final int quoteId;
  final int seq;
  final String title;
  final String cadFileKey;
  final String cadFileName;
  final String cadFormat;
  final Map<String, dynamic> cadBounds;
  final String materialName;
  final int? machineId;
  final String machineName;
  final List<QuoteRouteStep> routeSteps;
  final double estimatedMinutes;
  final int quantity;
  final double unitPrice;
  final double setupFee;
  final double lineTotal;
  final int? itemId;
  final int? orderItemId;
  final String notes;

  double get computedTotal => (quantity * unitPrice) + setupFee;

  String get boundsLabel {
    final x = cadBounds['xMm'];
    final y = cadBounds['yMm'];
    final z = cadBounds['zMm'];
    if (x is num && y is num) {
      if (z is num && z > 0.01) {
        return '${x.toStringAsFixed(1)} × ${y.toStringAsFixed(1)} × ${z.toStringAsFixed(1)} mm';
      }
      return '${x.toStringAsFixed(1)} × ${y.toStringAsFixed(1)} mm';
    }
    return '';
  }

  QuoteLine copyWith({
    int? id,
    int? quoteId,
    int? seq,
    String? title,
    String? cadFileKey,
    String? cadFileName,
    String? cadFormat,
    Map<String, dynamic>? cadBounds,
    String? materialName,
    int? machineId,
    bool clearMachineId = false,
    String? machineName,
    List<QuoteRouteStep>? routeSteps,
    double? estimatedMinutes,
    int? quantity,
    double? unitPrice,
    double? setupFee,
    double? lineTotal,
    int? itemId,
    int? orderItemId,
    String? notes,
  }) => QuoteLine(
    id: id ?? this.id,
    quoteId: quoteId ?? this.quoteId,
    seq: seq ?? this.seq,
    title: title ?? this.title,
    cadFileKey: cadFileKey ?? this.cadFileKey,
    cadFileName: cadFileName ?? this.cadFileName,
    cadFormat: cadFormat ?? this.cadFormat,
    cadBounds: cadBounds ?? this.cadBounds,
    materialName: materialName ?? this.materialName,
    machineId: clearMachineId ? null : (machineId ?? this.machineId),
    machineName: machineName ?? this.machineName,
    routeSteps: routeSteps ?? this.routeSteps,
    estimatedMinutes: estimatedMinutes ?? this.estimatedMinutes,
    quantity: quantity ?? this.quantity,
    unitPrice: unitPrice ?? this.unitPrice,
    setupFee: setupFee ?? this.setupFee,
    lineTotal: lineTotal ?? this.lineTotal,
    itemId: itemId ?? this.itemId,
    orderItemId: orderItemId ?? this.orderItemId,
    notes: notes ?? this.notes,
  );

  factory QuoteLine.fromJson(Map<String, dynamic> json) {
    final rawSteps = json['routeSteps'];
    final steps = rawSteps is List
        ? rawSteps
            .whereType<Map>()
            .toList()
            .asMap()
            .entries
            .map(
              (e) => QuoteRouteStep.fromJson(
                e.value.cast<String, dynamic>(),
                fallbackSeq: e.key + 1,
              ),
            )
            .toList(growable: false)
        : const <QuoteRouteStep>[];
    final qty = (_parseInt(json['quantity']) ?? 1).clamp(1, 10000000);
    final unitPrice = _parseDouble(json['unitPrice']);
    final setupFee = _parseDouble(json['setupFee']);
    final total = json['lineTotal'] != null
        ? _parseDouble(json['lineTotal'])
        : (qty * unitPrice + setupFee);
    final rawBounds = json['cadBounds'];
    return QuoteLine(
      id: _parseInt(json['id']) ?? 0,
      quoteId: _parseInt(json['quoteId']) ?? 0,
      seq: _parseInt(json['seq']) ?? 1,
      title: '${json['title'] ?? ''}',
      cadFileKey: '${json['cadFileKey'] ?? ''}',
      cadFileName: '${json['cadFileName'] ?? ''}',
      cadFormat: '${json['cadFormat'] ?? ''}',
      cadBounds: rawBounds is Map
          ? rawBounds.map((k, v) => MapEntry('$k', v))
          : const <String, dynamic>{},
      materialName: '${json['materialName'] ?? ''}',
      machineId: _parseInt(json['machineId']),
      machineName: '${json['machineName'] ?? ''}',
      routeSteps: steps,
      estimatedMinutes: _parseDouble(json['estimatedMinutes']),
      quantity: qty,
      unitPrice: unitPrice,
      setupFee: setupFee,
      lineTotal: total,
      itemId: _parseInt(json['itemId']),
      orderItemId: _parseInt(json['orderItemId']),
      notes: '${json['notes'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson({Object? machineIdRef}) => <String, dynamic>{
    'seq': seq,
    'title': title.trim(),
    'cadFileKey': cadFileKey.trim(),
    'cadFileName': cadFileName.trim(),
    'cadFormat': cadFormat.trim(),
    'cadBounds': cadBounds,
    'materialName': materialName.trim(),
    'machineId': machineIdRef ?? machineId,
    'machineName': machineName.trim(),
    'routeSteps': routeSteps.map((s) => s.toJson()).toList(growable: false),
    'estimatedMinutes': estimatedMinutes,
    'quantity': quantity,
    'unitPrice': unitPrice,
    'setupFee': setupFee,
    'lineTotal': computedTotal,
    'notes': notes,
  };
}

@immutable
class QuoteRecord {
  const QuoteRecord({
    required this.id,
    required this.quoteNo,
    required this.clientId,
    required this.clientName,
    required this.status,
    this.validUntil,
    this.currency = 'INR',
    this.notes = '',
    this.convertedOrderNo,
    this.convertedAt,
    required this.totalAmount,
    required this.lineCount,
    this.lines = const <QuoteLine>[],
    this.createdBy,
    this.createdAt = '',
    this.updatedAt = '',
  });

  final int id;
  final String quoteNo;
  final int clientId;
  final String clientName;
  final QuoteStatus status;
  final String? validUntil;
  final String currency;
  final String notes;
  final String? convertedOrderNo;
  final String? convertedAt;
  final double totalAmount;
  final int lineCount;
  final List<QuoteLine> lines;
  final int? createdBy;
  final String createdAt;
  final String updatedAt;

  bool get isConverted => status == QuoteStatus.converted;

  factory QuoteRecord.fromJson(Map<String, dynamic> json) {
    final rawLines = json['lines'];
    final lines = rawLines is List
        ? rawLines
            .whereType<Map>()
            .map((e) => QuoteLine.fromJson(e.cast<String, dynamic>()))
            .toList(growable: false)
        : const <QuoteLine>[];
    final computedTotal = lines.fold<double>(0, (s, l) => s + l.lineTotal);
    return QuoteRecord(
      id: _parseInt(json['id']) ?? 0,
      quoteNo: '${json['quoteNo'] ?? json['quote_no'] ?? ''}',
      clientId: _parseInt(json['clientId'] ?? json['client_id']) ?? 0,
      clientName: '${json['clientName'] ?? json['client_name'] ?? ''}',
      status: QuoteStatus.fromApi(json['status'] as String?),
      validUntil: json['validUntil'] as String?,
      currency: '${json['currency'] ?? 'INR'}',
      notes: '${json['notes'] ?? ''}',
      convertedOrderNo: json['convertedOrderNo'] as String?,
      convertedAt: json['convertedAt'] as String?,
      totalAmount: json['totalAmount'] != null
          ? _parseDouble(json['totalAmount'])
          : computedTotal,
      lineCount: _parseInt(json['lineCount']) ?? lines.length,
      lines: lines,
      createdBy: _parseInt(json['createdBy']),
      createdAt: '${json['createdAt'] ?? json['created_at'] ?? ''}',
      updatedAt: '${json['updatedAt'] ?? json['updated_at'] ?? ''}',
    );
  }
}

@immutable
class QuoteSaveInput {
  const QuoteSaveInput({
    required this.clientId,
    required this.clientName,
    this.status,
    this.validUntil,
    this.currency = 'INR',
    this.notes = '',
    required this.lines,
  });

  final int clientId;
  final String clientName;
  final QuoteStatus? status;
  final String? validUntil;
  final String currency;
  final String notes;
  final List<QuoteLine> lines;

  double get totalAmount =>
      lines.fold<double>(0, (sum, l) => sum + l.computedTotal);
}

@immutable
class QuoteConvertResult {
  const QuoteConvertResult({
    required this.quote,
    required this.orderNos,
    required this.alreadyConverted,
  });

  final QuoteRecord quote;
  final List<String> orderNos;
  final bool alreadyConverted;
}

int? _parseInt(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String && raw.trim().isNotEmpty) return int.tryParse(raw.trim());
  return null;
}

double _parseDouble(Object? raw) {
  if (raw is num) return raw.toDouble();
  if (raw is String && raw.trim().isNotEmpty) {
    return double.tryParse(raw.trim()) ?? 0;
  }
  return 0;
}
