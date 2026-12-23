import 'dart:convert';

import 'package:core_erp/features/work_orders/data/pipeline_alerts.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_alerts_bell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// The server's alerts, as the doc 22 S3 test leaves them.
Map<String, dynamic> _alert(
  int id, {
  String kind = 'late',
  String step = 'Check material',
  int pieces = 12,
  Duration waited = const Duration(days: 2),
}) {
  final since = DateTime.now().toUtc().subtract(waited);
  return {
    'id': id,
    'workOrderId': 7,
    'woNo': 'WO-2026-0007',
    'orderNo': 'SO-1042',
    'itemName': 'Bracket',
    'nodeKey': 's1',
    'pass': 0,
    'kind': kind,
    'waitingSince': since.toIso8601String(),
    'dueAt': since.add(const Duration(days: 2)).toIso8601String(),
    'raisedAt': DateTime.now().toUtc().toIso8601String(),
    'pieces': pieces,
    'stepName': step,
    'machineNames': '',
    'nextSteps': 'Machine the parts → Inspect → Pack and ship',
    'message': kind == 'done'
        ? 'SO-1042 · Bracket — $step: done by Ramesh. Next: Machine the parts → Inspect → Pack and ship'
        : 'SO-1042 · Bracket — $step: time up, waiting 2 days. Next: Machine the parts → Inspect → Pack and ship',
  };
}

class _Server {
  List<Map<String, dynamic>> open = <Map<String, dynamic>>[];
  final List<String> asked = <String>[];

  http.Client get client => MockClient((request) async {
    asked.add('${request.method} ${request.url.path}');
    if (request.method == 'GET' &&
        request.url.path == '/api/work-orders/alerts') {
      return http.Response.bytes(
        utf8.encode(jsonEncode({'success': true, 'alerts': open})),
        200,
      );
    }
    final dismissed = RegExp(
      r'^/api/work-orders/alerts/(\d+)/dismiss$',
    ).firstMatch(request.url.path);
    if (request.method == 'POST' && dismissed != null) {
      open.removeWhere((one) => one['id'] == int.parse(dismissed.group(1)!));
      return http.Response(
        jsonEncode({'success': true, 'dismissed': true}),
        200,
      );
    }
    if (request.method == 'POST' &&
        request.url.path == '/api/work-orders/alerts/devices') {
      final label = (jsonDecode(request.body) as Map)['label'];
      return http.Response(
        jsonEncode({'success': true, 'deviceId': 4, 'key': 'pak_for_$label'}),
        200,
      );
    }
    return http.Response(jsonEncode({'error': 'Not found'}), 404);
  });
}

void main() {
  test('alerts are read; one raised after the first read is told once, '
      'oldest first', () async {
    final server = _Server()..open = [_alert(1)];
    final alerts = PipelineAlertsProvider(
      service: PipelineAlertsService(
        client: server.client,
        baseUrl: 'http://paper.test',
      ),
    );
    addTearDown(alerts.dispose);
    final told = <int>[];
    alerts.onNew = (alert) => told.add(alert.id);

    await alerts.refresh();
    expect(alerts.failed, isNull);
    expect(alerts.alerts.single.order, 'SO-1042');
    expect(alerts.alerts.single.kind, PipelineAlertKind.late);
    expect(told, isEmpty, reason: 'open before the app was: the bell has them');

    server.open = [_alert(3, kind: 'soon'), _alert(2), _alert(1)];
    await alerts.refresh();
    expect(told, [2, 3]);
    await alerts.refresh();
    expect(told, [2, 3], reason: 'once');

    await alerts.dismiss(alerts.alerts.first);
    expect(alerts.alerts.map((one) => one.id), [2, 1]);
    expect(server.asked, contains('POST /api/work-orders/alerts/3/dismiss'));
  });

  test('a phone asks for its own alerts key', () async {
    final server = _Server();
    final service = PipelineAlertsService(
      client: server.client,
      baseUrl: 'http://paper.test/',
    );
    expect(await service.newPhoneKey(), 'pak_for_Android phone');
    expect(service.root, 'http://paper.test');
    expect(server.asked, ['POST /api/work-orders/alerts/devices']);
    final refused = PipelineAlertsService(
      client: MockClient(
        (_) async =>
            http.Response(jsonEncode({'error': 'Only super admins.'}), 403),
      ),
      baseUrl: 'http://paper.test',
    );
    expect(refused.newPhoneKey(), throwsA(isA<StateError>()));
  });

  test('how long is said as the server says it', () {
    expect(pipelineWaited(const Duration(days: 2)), '2 days');
    expect(
      pipelineWaited(const Duration(days: 1, hours: 4, minutes: 3)),
      '1 day 4 hours',
    );
    expect(pipelineWaited(const Duration(hours: 5, minutes: 30)), '5 hours');
    expect(pipelineWaited(const Duration(minutes: 40)), '40 minutes');
    expect(pipelineWaited(const Duration(seconds: 5)), '1 minute');
  });

  testWidgets('the bell counts the open alerts; pressed, it lists them; one '
      'pressed opens its order, × puts it away', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final server = _Server()
      ..open = [
        _alert(
          2,
          kind: 'soon',
          step: 'Inspect (rework 1)',
          pieces: 2,
          waited: const Duration(hours: 20),
        ),
        _alert(1),
        _alert(3, kind: 'done', step: 'Pre-processing'),
      ];
    final alerts = PipelineAlertsProvider(
      service: PipelineAlertsService(
        client: server.client,
        baseUrl: 'http://paper.test',
      ),
    );
    final opened = <String>[];
    await tester.pumpWidget(
      ChangeNotifierProvider<PipelineAlertsProvider>.value(
        value: alerts,
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: PipelineAlertsBell(
                onOpen: (_, alert) =>
                    opened.add('${alert.order} ${alert.nodeKey}'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _key('alerts_badge'), matching: find.text('3')),
      findsOneWidget,
    );

    await tester.tap(_key('alerts_bell'));
    await tester.pumpAndSettle();
    expect(_key('alerts_panel'), findsOneWidget);
    expect(find.text('Late'), findsOneWidget);
    expect(find.text('Soon'), findsOneWidget);
    // Version 1 (doc 22): a node done is told too, with who did it; no
    // pieces are counted.
    expect(find.text('Done'), findsOneWidget);
    expect(
      find.textContaining('Pre-processing, done by Ramesh', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('SO-1042 · Bracket'), findsNWidgets(3));
    expect(
      find.textContaining('Next: Machine the parts', findRichText: true),
      findsNWidgets(3),
    );
    expect(
      find.textContaining(
        'waiting 20 hours, due in 1 day 3 hours',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Check material, waiting 2 days', findRichText: true),
      findsOneWidget,
    );

    await tester.tap(_key('alerts_dismiss_2'));
    await tester.pumpAndSettle();
    expect(find.text('SO-1042 · Bracket'), findsNWidgets(2));
    expect(
      find.descendant(of: _key('alerts_badge'), matching: find.text('2')),
      findsOneWidget,
    );

    await tester.tap(_key('alerts_row_1'));
    await tester.pumpAndSettle();
    expect(opened, ['SO-1042 s1']);
    expect(_key('alerts_panel'), findsNothing);

    // Nothing open: the bell says so.
    server.open = [];
    await tester.tap(_key('alerts_bell'));
    await tester.pumpAndSettle();
    expect(_key('alerts_none'), findsOneWidget);
    expect(
      find.descendant(of: _key('alerts_badge'), matching: find.text('0')),
      findsNothing,
    );
    alerts.dispose();
  });
}
