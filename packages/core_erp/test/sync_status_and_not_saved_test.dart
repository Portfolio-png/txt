import 'dart:async';

import 'package:core_erp/core/sync/outbox.dart';
import 'package:core_erp/core/widgets/sync_status_pill.dart';
import 'package:core_erp/features/action_center/data/action_center_repository.dart';
import 'package:core_erp/features/action_center/presentation/providers/action_center_provider.dart';
import 'package:core_erp/features/action_center/presentation/screens/action_center_screen.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// Docs/architecture/18-local-first-writes.md: every Save finishes on the Mac;
// the sidebar says how the queue stands, and a refusal is acted on in the
// Action Center.

class _Auth extends AuthProvider {
  _Auth() : super(baseUrl: 'http://localhost:0', demoMode: true);

  @override
  bool can(String permission) => true;

  @override
  Future<void> refreshDeleteRequests() async {}
}

OutboxEntry _refused(String id, String label, String error) => OutboxEntry(
  id: id,
  seq: 7,
  operationType: 'clients.create',
  method: 'POST',
  endpoint: '/api/clients',
  payloadJson: '{}',
  status: OutboxStatus.conflict,
  createdAt: DateTime.utc(2026, 12, 8, 10, 30),
  previewJson: '{"op":"upsert","label":"$label","row":{}}',
  lastError: error,
);

void main() {
  Future<String> pillText(
    WidgetTester tester,
    SyncCounts counts, {
    bool live = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SyncStatusPill(
              counts: () async => counts,
              live: ValueNotifier<bool>(live),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester
        .widget<Text>(find.byKey(const ValueKey('sync-status-text')))
        .data!;
  }

  testWidgets('the pill says how the queue stands', (tester) async {
    expect(await pillText(tester, const SyncCounts()), 'All saved');
    expect(await pillText(tester, const SyncCounts(waiting: 3)), 'Saving 3…');
    expect(
      await pillText(tester, const SyncCounts(waiting: 5), live: false),
      'Offline — 5 waiting',
    );
    expect(
      await pillText(tester, const SyncCounts(), live: false),
      'Offline — all saved here',
    );
    expect(
      await pillText(tester, const SyncCounts(waiting: 2, refused: 1)),
      '1 not saved',
      reason: 'a refusal outranks everything',
    );
  });

  testWidgets('Not saved: the reason, Send again, Discard after asking', (
    tester,
  ) async {
    final changes = StreamController<void>.broadcast();
    addTearDown(changes.close);
    var refused = <OutboxEntry>[
      _refused(
        'e1',
        'Client Acme',
        'A client with the same name already exists.',
      ),
    ];
    final sentAgain = <String>[];
    final source = NotSavedSource(
      refused: () async => refused,
      sendAgain: (id) async => sentAgain.add(id),
      discard: (id) async {
        refused = [];
        changes.add(null);
      },
      changes: changes.stream,
    );
    final departments = DepartmentsProvider(
      repository: DepartmentsRepository(useMockResponses: true),
      followServer: false,
    );
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    ActionCenterScreen.openTab.value = 'not_saved';
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ActionCenterProvider>.value(
            value: ActionCenterProvider(
              repository: ActionCenterRepository(baseUrl: 'http://localhost:0'),
            ),
          ),
          ChangeNotifierProvider<AuthProvider>.value(value: _Auth()),
          ChangeNotifierProvider<DepartmentsProvider>.value(value: departments),
        ],
        child: MaterialApp(
          home: Scaffold(body: ActionCenterScreen(notSaved: source)),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1200)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Not saved'), findsOneWidget);
    expect(find.text('Client Acme'), findsOneWidget);
    expect(
      find.text('A client with the same name already exists.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Send again'));
    await tester.pumpAndSettle();
    expect(sentAgain, ['e1']);

    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Discard this save?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('not-saved-discard-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Client Acme'), findsNothing);
    expect(find.text('Not saved'), findsNothing, reason: 'tab goes when empty');
  });
}
