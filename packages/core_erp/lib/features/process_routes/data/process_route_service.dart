import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:http/http.dart' as http;

import '../domain/part_route.dart';
import '../domain/process_stage.dart';
import '../domain/stage_pipeline.dart';

class ProcessRouteException implements Exception {
  ProcessRouteException(this.message, {this.code = ''});

  final String message;

  /// The server's machine-readable reason (`route_stage_repeated`,
  /// `route_seq_gap`, …). Kept so a view can mark the offending control
  /// instead of only printing a sentence.
  final String code;

  @override
  String toString() => message;
}

/// The save was refused because the part's route is already active, and an
/// active route is never edited in place.
///
/// Carries the route to version, because "declare a new version" is only a
/// reasonable thing to ask of someone who can see which one.
class RouteActiveException extends ProcessRouteException {
  RouteActiveException(
    super.message, {
    required this.routeId,
    required this.version,
  }) : super(code: 'route_active');

  final int routeId;
  final int version;
}

/// The client for process routing.
///
/// Mirrors `VariationTreeService`, including its mock mode, because the two
/// features have the same shape: a structure on a master, fixed once declared,
/// changed by versioning rather than editing.
class ProcessRouteService {
  ProcessRouteService({
    http.Client? client,
    required this.baseUrl,
    this.useMockResponses = false,
    this.localRoutes,
    this.recordRoutes,
    this.localStages,
    this.recordStageCreate,
    this.recordStageRetire,
    this.localStandingRoutes,
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String baseUrl;
  final bool useMockResponses;

  /// A part's routes from this computer's copy (its full record in the
  /// replica, Docs/architecture/18-local-first-writes.md); null when the copy
  /// does not hold the part whole. Absent: every read goes to the server.
  final Future<List<Map<String, dynamic>>?> Function(int partId)? localRoutes;

  /// Queues a route write for [partId] on this computer —
  /// `POST /api/items/:id/<path>` with [body] — and shows [routes] (the part's
  /// routes as they will be) until the server has it. False when it cannot
  /// (no queue, or the copy does not hold the part whole): the save then goes
  /// to the server and waits, as before. Doc 18.
  final Future<bool> Function(
    int partId,
    String path,
    Map<String, dynamic> body,
    List<Map<String, dynamic>> routes,
  )?
  recordRoutes;

  /// The stage master from this computer's copy; null when not ready.
  final Future<List<ProcessStage>?> Function({bool includeInactive})?
  localStages;

  /// Queues a new stage in the local outbox; null falls back to HTTP.
  final Future<ProcessStage?> Function(String name)? recordStageCreate;

  /// Queues retiring a stage in the local outbox; false falls back to HTTP.
  final Future<bool> Function(int id)? recordStageRetire;

  /// Standing routes from the local replica; null falls back to HTTP.
  final Future<List<PartRoute>?> Function()? localStandingRoutes;

  /// Demo builds keep routes in memory, so the ribbon works with no backend.
  final Map<int, List<PartRoute>> _mock = {};
  int _mockSeq = 1;

  static const List<ProcessStage> _mockStages = [
    ProcessStage(id: 1, code: 'die', name: 'Die', position: 1),
    ProcessStage(id: 2, code: 'shearing', name: 'Shearing', position: 2),
    ProcessStage(id: 3, code: 'cutting', name: 'Cutting', position: 3),
    ProcessStage(id: 4, code: 'riveting', name: 'Riveting', position: 4),
    ProcessStage(id: 5, code: 'assembly', name: 'Assembly', position: 5),
    ProcessStage(id: 7, code: 'packing', name: 'Packing', position: 6),
    ProcessStage(id: 6, code: 'barcode', name: 'Barcode', position: 7),
    ProcessStage(id: 8, code: 'billing', name: 'Billing', position: 8),
    ProcessStage(id: 9, code: 'delivery', name: 'Delivery', position: 9),
  ];

  /// The demo master, which grows when someone adds a stage.
  late final List<ProcessStage> _mockStageList = [..._mockStages];

  Future<List<ProcessStage>> stages({bool includeInactive = false}) async {
    if (useMockResponses) return List.unmodifiable(_mockStageList);
    final local = await localStages?.call(includeInactive: includeInactive);
    if (local != null) return local;
    final payload = await _get(
      '/api/process-stages${includeInactive ? '?includeInactive=true' : ''}',
    );
    return [
      for (final entry in (payload['stages'] as List?) ?? const [])
        if (entry is Map<String, dynamic>) ?ProcessStage.fromJson(entry),
    ];
  }

  /// Adds a stage to the factory's master by name alone, and answers it.
  ///
  /// A name already in the master (in any case) answers THAT stage — the
  /// server says 409 `stage_exists` and hands it back — so typing a stage that
  /// somebody already made never makes a second one.
  Future<ProcessStage> createStage(String name) async {
    final clean = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) {
      throw ProcessRouteException(
        'A stage needs a name.',
        code: 'stage_name_required',
      );
    }
    if (clean.length > 60) {
      throw ProcessRouteException(
        'Keep a stage name under 60 characters.',
        code: 'stage_name_long',
      );
    }
    if (useMockResponses) {
      for (final stage in _mockStageList) {
        if (stage.name.toLowerCase() == clean.toLowerCase()) return stage;
      }
      final made = ProcessStage(
        id:
            _mockStageList.fold<int>(0, (max, s) => s.id > max ? s.id : max) +
            1,
        code: clean.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-'),
        name: clean,
        position:
            _mockStageList.fold<int>(
              0,
              (max, s) => s.position > max ? s.position : max,
            ) +
            1,
      );
      _mockStageList.add(made);
      return made;
    }
    final queued = await recordStageCreate?.call(clean);
    if (queued != null) return queued;
    final payload = await _post('/api/process-stages', {'name': clean});
    final raw = payload['stage'];
    final stage = raw is Map<String, dynamic>
        ? ProcessStage.fromJson(raw)
        : null;
    if (stage == null) {
      throw ProcessRouteException('The server did not send the stage back.');
    }
    return stage;
  }

  /// Deletes a stage from the master. The server retires it, so routes
  /// already versioned keep reading its name, and refuses (409
  /// `stage_in_use`) while a draft or active route stands on it.
  Future<void> retireStage(int id) async {
    if (useMockResponses) {
      _mockStageList.removeWhere((stage) => stage.id == id);
      return;
    }
    if (await recordStageRetire?.call(id) == true) return;
    await _delete('/api/process-stages/$id');
  }

  // --- the pipelines an order can go through ------------------------------
  //
  // Read and changed on the server, like the order they are chosen for
  // (taking an order in needs the server too).

  /// The pipelines an order can be given, the default first.
  Future<List<StagePipeline>> pipelines() async {
    if (useMockResponses) return List.unmodifiable(_mockPipelines);
    final payload = await _get('/api/process-stages/pipelines');
    return [
      for (final entry in (payload['pipelines'] as List?) ?? const [])
        if (entry is Map<String, dynamic>) StagePipeline.fromJson(entry),
    ];
  }

  /// Makes a pipeline, or with [id] changes that one. [stages] are names, in
  /// order: one the factory has is that stage, a new one is added to it.
  /// [uses] says what a stage is done with, by its name.
  Future<StagePipeline> savePipeline({
    int? id,
    required String name,
    required List<String> stages,
    Map<String, List<StageUse>> uses = const <String, List<StageUse>>{},
    bool isDefault = false,
  }) async {
    if (useMockResponses) {
      return _mockSavePipeline(id, name, stages, isDefault, uses);
    }
    final body = <String, dynamic>{
      'name': name,
      // A stage with nothing under it is its name alone, as a server from
      // before stage uses takes it.
      'stages': [
        for (final stage in stages)
          if (uses[stage] case final under? when under.isNotEmpty)
            <String, dynamic>{
              'name': stage,
              'uses': [for (final use in under) use.toJson()],
            }
          else
            stage,
      ],
      'isDefault': isDefault,
    };
    final payload = id == null
        ? await _post('/api/process-stages/pipelines', body)
        : await _put('/api/process-stages/pipelines/$id', body);
    final raw = payload['pipeline'];
    if (raw is! Map<String, dynamic>) {
      throw ProcessRouteException('The server did not send the pipeline back.');
    }
    return StagePipeline.fromJson(raw);
  }

  /// Makes [id] the pipeline new orders use; the one that was stops being
  /// it. Its name and stages are not touched.
  Future<StagePipeline> makeDefaultPipeline(int id) async {
    if (useMockResponses) {
      final one = _mockPipelines.firstWhere((each) => each.id == id);
      return _mockSavePipeline(
        id,
        one.name,
        [for (final stage in one.stages) stage.name],
        true,
        {for (final stage in one.stages) stage.name: stage.uses},
      );
    }
    final payload = await _put(
      '/api/process-stages/pipelines/$id/default',
      const <String, dynamic>{},
    );
    final raw = payload['pipeline'];
    if (raw is! Map<String, dynamic>) {
      throw ProcessRouteException('The server did not send the pipeline back.');
    }
    return StagePipeline.fromJson(raw);
  }

  /// Takes a pipeline off the list. Orders that went through it keep their
  /// stages. The default one is refused.
  Future<void> retirePipeline(int id) async {
    if (useMockResponses) {
      _mockPipelines.removeWhere((one) => one.id == id);
      return;
    }
    await _delete('/api/process-stages/pipelines/$id');
  }

  late final List<StagePipeline> _mockPipelines = [
    StagePipeline(
      id: 1,
      name: 'Standard',
      isDefault: true,
      stages: _mockStagesNamed(const [
        'Material processing',
        'Pre-processing',
        'Turning',
        'Milling',
        'Drilling',
        'Polishing',
        'Post-processing',
      ]),
    ),
  ];

  static List<PipelineStage> _mockStagesNamed(
    List<String> names, [
    Map<String, List<StageUse>> uses = const <String, List<StageUse>>{},
  ]) => [
    for (var i = 0; i < names.length; i += 1)
      PipelineStage(
        seq: i + 1,
        stageId: 100 + names[i].toLowerCase().hashCode % 100000,
        code: names[i].toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-'),
        name: names[i],
        uses: List.unmodifiable(uses[names[i]] ?? const <StageUse>[]),
      ),
  ];

  StagePipeline _mockSavePipeline(
    int? id,
    String name,
    List<String> stages,
    bool isDefault, [
    Map<String, List<StageUse>> uses = const <String, List<StageUse>>{},
  ]) {
    final before = _mockPipelines.where((one) => one.id == id).firstOrNull;
    final saved = StagePipeline(
      id:
          id ??
          _mockPipelines.fold<int>(0, (max, one) => one.id > max ? one.id : max) +
              1,
      name: name.trim(),
      isDefault: isDefault || (before?.isDefault ?? false),
      stages: _mockStagesNamed(stages, uses),
    );
    final others = [
      for (final one in _mockPipelines)
        if (one.id != saved.id)
          saved.isDefault && one.isDefault
              ? StagePipeline(id: one.id, name: one.name, stages: one.stages)
              : one,
    ];
    _mockPipelines
      ..clear()
      ..addAll([saved, ...others]);
    return saved;
  }

  /// Every version of a part's route, active first then newest.
  /// [routesFor] from this computer's copy, no server asked; null when the
  /// copy cannot say (then ask [routesFor]).
  Future<List<PartRoute>?> localRoutesFor(int partId) async {
    if (useMockResponses) return _mock[partId] ?? const [];
    final rows = await localRoutes?.call(partId);
    if (rows == null) return null;
    return _readRoutes(<String, dynamic>{'routes': rows});
  }

  Future<List<PartRoute>> routesFor(int partId) async {
    if (useMockResponses) return _mock[partId] ?? const [];
    if (partId < 0) {
      final local = await localRoutesFor(partId);
      if (local != null) return local;
    }
    try {
      final payload = await _get('/api/items/$partId/routes');
      return _readRoutes(payload);
    } on ProcessRouteException {
      final local = await localRoutesFor(partId);
      if (local != null) return local;
      rethrow;
    }
  }

  /// Every part's standing route — its active one, or its newest draft where
  /// nothing is active yet — with steps, in one read. The server leaves the
  /// name to the caller, which holds the items.
  Future<List<PartRoute>> standingRoutes() async {
    if (useMockResponses) {
      return [
        for (final routes in _mock.values)
          ...routes.where((r) => r.status != RouteStatus.retired).take(1),
      ];
    }
    final local = await localStandingRoutes?.call();
    if (local != null) return local;
    final payload = await _get('/api/process-stages/network');
    return _readRoutes(payload);
  }

  /// The one route a shop floor cares about, or null if the part has none.
  Future<PartRoute?> activeRoute(int partId) async {
    final local = await localRoutesFor(partId);
    final routes = local ?? await routesFor(partId);
    for (final route in routes) {
      if (route.isActive) return route;
    }
    return null;
  }

  /// Save a route. `status` is 'active' for a real route and 'draft' for a
  /// planner's work in progress.
  ///
  /// Throws [RouteActiveException] rather than silently versioning: replacing
  /// a live route is a decision somebody makes, not a side effect of saving.
  Future<List<PartRoute>> save(
    int partId,
    List<RouteStep> steps, {
    String status = 'active',
    String note = '',
  }) async {
    if (useMockResponses) {
      return _mockSave(partId, steps, status: status, note: note);
    }
    final body = <String, dynamic>{
      'steps': [for (final step in steps) step.toJson()],
      'status': status,
      if (note.trim().isNotEmpty) 'note': note.trim(),
    };
    final queued = await _queued(
      partId,
      'routes',
      body,
      (current) => savedOver(current, partId, steps, status: status, note: note),
    );
    if (queued != null) return queued;
    final payload = await _post('/api/items/$partId/routes', body);
    return _readRoutes(payload);
  }

  /// Declare a new version. The previous active route is retired, not edited
  /// and not deleted, so jobs that already ran keep their history.
  Future<List<PartRoute>> declareVersion(
    int partId,
    List<RouteStep> steps, {
    String note = '',
  }) async {
    if (useMockResponses) {
      final existing = [..._mock[partId] ?? const <PartRoute>[]];
      _mock[partId] = [
        for (final route in existing)
          if (route.isActive)
            PartRoute(
              id: route.id,
              partId: route.partId,
              version: route.version,
              status: RouteStatus.retired,
              note: route.note,
              steps: route.steps,
            )
          else
            route,
      ];
      return _mockSave(partId, steps, status: 'active', note: note);
    }
    final body = <String, dynamic>{
      'steps': [for (final step in steps) step.toJson()],
      if (note.trim().isNotEmpty) 'note': note.trim(),
    };
    final queued = await _queued(
      partId,
      'routes/versions',
      body,
      (current) => versionedOver(current, partId, steps, note: note),
    );
    if (queued != null) return queued;
    final payload = await _post('/api/items/$partId/routes/versions', body);
    return _readRoutes(payload);
  }

  /// The write queued on this computer and the routes it leaves, or null to
  /// ask the server. [apply] throws [RouteActiveException] as the server
  /// would, so the person decides about the version here and now.
  Future<List<PartRoute>?> _queued(
    int partId,
    String path,
    Map<String, dynamic> body,
    List<PartRoute> Function(List<PartRoute> current) apply,
  ) async {
    final record = recordRoutes;
    if (record == null) return null;
    final current = await localRoutesFor(partId);
    if (current == null) return null;
    final next = apply(current);
    final queued = await record(partId, path, body, [
      for (final route in next) routeRow(route),
    ]);
    return queued ? next : null;
  }

  /// What a save leaves, by the server's rule (process_routes/service.js
  /// saveRoute): refused while a route is active and this one would be too;
  /// the newest draft takes the steps when there is one; else a new version.
  @visibleForTesting
  static List<PartRoute> savedOver(
    List<PartRoute> current,
    int partId,
    List<RouteStep> steps, {
    required String status,
    required String note,
  }) {
    final live = current.where((r) => r.isActive).firstOrNull;
    if (live != null && status == 'active') {
      throw RouteActiveException(
        'This part already has an active route. Declare a new version to change it.',
        routeId: live.id,
        version: live.version,
      );
    }
    final drafts = current.where((r) => r.status == RouteStatus.draft).toList()
      ..sort((a, b) => b.version.compareTo(a.version));
    final draft = drafts.firstOrNull;
    final saved = PartRoute(
      id: draft?.id ?? _newRouteId(current),
      partId: partId,
      version: draft?.version ?? _nextVersion(current),
      status: RouteStatus.parse(status),
      name: draft?.name ?? '',
      note: note.trim(),
      steps: _numbered(steps, current),
    );
    return _ordered([
      for (final route in current)
        if (route.id != draft?.id) route,
      saved,
    ]);
  }

  /// What declaring a version leaves (service.js declareVersion): the active
  /// route retired, never edited, and the new one active.
  @visibleForTesting
  static List<PartRoute> versionedOver(
    List<PartRoute> current,
    int partId,
    List<RouteStep> steps, {
    required String note,
  }) => _ordered([
    for (final route in current)
      route.isActive
          ? PartRoute(
              id: route.id,
              partId: route.partId,
              version: route.version,
              status: RouteStatus.retired,
              name: route.name,
              note: route.note,
              steps: route.steps,
            )
          : route,
    PartRoute(
      id: _newRouteId(current),
      partId: partId,
      version: _nextVersion(current),
      status: RouteStatus.active,
      name: current.where((r) => r.isActive).firstOrNull?.name ?? '',
      note: note.trim(),
      steps: _numbered(steps, current),
    ),
  ]);

  /// A route as the part's full record carries it.
  @visibleForTesting
  static Map<String, dynamic> routeRow(PartRoute route) => <String, dynamic>{
    'id': route.id,
    'partId': route.partId,
    'version': route.version,
    'status': route.status.wire,
    'name': route.name,
    'note': route.note,
    'steps': [
      for (final step in route.steps)
        <String, dynamic>{
          'seq': step.seq,
          'stageId': step.stageId,
          'stageCode': step.stageCode,
          'stageName': step.stageName,
          'notes': step.notes,
          'machineId': step.machineId,
          'dieId': step.dieId,
        },
    ],
  };

  static int _nextVersion(List<PartRoute> current) =>
      current.fold<int>(0, (max, r) => r.version > max ? r.version : max) + 1;

  /// Below every id here: a route numbered on this computer until the
  /// server's answer reaches the replica.
  static int _newRouteId(List<PartRoute> current) =>
      current.fold<int>(0, (min, r) => r.id < min ? r.id : min) - 1;

  /// Numbered from list order, as the server numbers them, with the stage's
  /// name from any route that already uses it.
  static List<RouteStep> _numbered(
    List<RouteStep> steps,
    List<PartRoute> current,
  ) {
    final known = <int, RouteStep>{
      for (final route in current)
        for (final step in route.steps) step.stageId: step,
    };
    return [
      for (var i = 0; i < steps.length; i += 1)
        RouteStep(
          stageId: steps[i].stageId,
          seq: i + 1,
          stageCode: steps[i].stageCode.isNotEmpty
              ? steps[i].stageCode
              : known[steps[i].stageId]?.stageCode ?? '',
          stageName: steps[i].stageName.isNotEmpty
              ? steps[i].stageName
              : known[steps[i].stageId]?.stageName ?? '',
          notes: steps[i].notes,
          machineId: steps[i].machineId,
          dieId: steps[i].dieId,
        ),
    ];
  }

  /// Active first, then newest — the order the server lists them in.
  static List<PartRoute> _ordered(List<PartRoute> routes) {
    int rank(PartRoute r) => switch (r.status) {
      RouteStatus.active => 0,
      RouteStatus.draft => 1,
      RouteStatus.retired => 2,
    };
    return routes..sort((a, b) {
      final byStatus = rank(a).compareTo(rank(b));
      return byStatus != 0 ? byStatus : b.version.compareTo(a.version);
    });
  }

  List<PartRoute> _readRoutes(Map<String, dynamic> payload) => [
    for (final entry in (payload['routes'] as List?) ?? const [])
      if (entry is Map<String, dynamic>) ?PartRoute.fromJson(entry),
  ];

  List<PartRoute> _mockSave(
    int partId,
    List<RouteStep> steps, {
    required String status,
    required String note,
  }) {
    final existing = [..._mock[partId] ?? const <PartRoute>[]];
    if (status == 'active' && existing.any((r) => r.isActive)) {
      final live = existing.firstWhere((r) => r.isActive);
      throw RouteActiveException(
        'This part already has an active route. Declare a new version to change it.',
        routeId: live.id,
        version: live.version,
      );
    }
    final version =
        existing.fold<int>(0, (max, r) => r.version > max ? r.version : max) +
        1;
    existing.add(
      PartRoute(
        id: _mockSeq++,
        partId: partId,
        version: version,
        status: RouteStatus.parse(status),
        note: note,
        steps: [
          for (var i = 0; i < steps.length; i += 1)
            RouteStep(
              stageId: steps[i].stageId,
              seq: i + 1,
              stageCode:
                  _mockStageList
                      .where((s) => s.id == steps[i].stageId)
                      .map((s) => s.code)
                      .firstOrNull ??
                  '',
              stageName:
                  _mockStageList
                      .where((s) => s.id == steps[i].stageId)
                      .map((s) => s.name)
                      .firstOrNull ??
                  '',
              notes: steps[i].notes,
              machineId: steps[i].machineId,
              dieId: steps[i].dieId,
            ),
        ],
      ),
    );
    existing.sort((a, b) {
      int rank(PartRoute r) => switch (r.status) {
        RouteStatus.active => 0,
        RouteStatus.draft => 1,
        RouteStatus.retired => 2,
      };
      final byStatus = rank(a).compareTo(rank(b));
      return byStatus != 0 ? byStatus : b.version.compareTo(a.version);
    });
    _mock[partId] = existing;
    return existing;
  }

  Future<Map<String, dynamic>> _get(String path) =>
      _request(() => _client.get(Uri.parse('$baseUrl$path')));

  Future<Map<String, dynamic>> _delete(String path) =>
      _request(() => _client.delete(Uri.parse('$baseUrl$path')));

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) =>
      _send('POST', path, body);

  Future<Map<String, dynamic>> _put(String path, Map<String, dynamic> body) =>
      _send('PUT', path, body);

  Future<Map<String, dynamic>> _send(
    String method,
    String path,
    Map<String, dynamic> body,
  ) {
    final uri = Uri.parse('$baseUrl$path');
    return _request(() {
      final request = http.Request(method, uri)
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode(body);
      return _client.send(request).then(http.Response.fromStream);
    });
  }

  Future<Map<String, dynamic>> _request(
    Future<http.Response> Function() send,
  ) async {
    late final http.Response response;
    try {
      response = await send();
    } catch (error) {
      throw ProcessRouteException('Could not reach the server. ($error)');
    }
    Map<String, dynamic>? payload;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) payload = decoded;
    } catch (_) {
      // No readable body — handled as a plain failure below.
    }
    final message = (payload?['error'] as String?)?.trim();
    final code = (payload?['code'] as String?)?.trim() ?? '';

    if (response.statusCode == 409 && code == 'route_active') {
      throw RouteActiveException(
        message?.isNotEmpty == true
            ? message!
            : 'This part already has an active route.',
        routeId: (payload?['routeId'] as num?)?.toInt() ?? 0,
        version: (payload?['version'] as num?)?.toInt() ?? 0,
      );
    }
    // Not a failure: the stage the caller wanted already exists, and the body
    // carries it.
    if (response.statusCode == 409 &&
        code == 'stage_exists' &&
        payload?['stage'] is Map<String, dynamic>) {
      return payload!;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ProcessRouteException(
        message?.isNotEmpty == true
            ? message!
            : 'The server refused that (${response.statusCode}).',
        code: code,
      );
    }
    if (payload == null || payload['success'] != true) {
      throw ProcessRouteException(
        message?.isNotEmpty == true
            ? message!
            : 'The server sent an answer we could not read.',
        code: code,
      );
    }
    return payload;
  }
}
