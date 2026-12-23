// The keyboard path through the Pipelines screen (doc 22, "Keyboard path"):
// sidebar → list → name / nodes and back, with plain keys first and
// Ctrl+Shift+1/2/3 to jump. Every key is pressed as macOS and as Windows.

import 'package:core_erp/core/screen_keys.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/workspace/workspace_profile.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/domain/work_order_models.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/features/work_orders/presentation/screens/order_pipelines_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Benches extends Fake implements WorkOrderRepository {
  @override
  Future<List<OrderBench>> benches() async => const <OrderBench>[];
}

final _systems = TargetPlatformVariant(<TargetPlatform>{
  TargetPlatform.macOS,
  TargetPlatform.windows,
});

String get _system =>
    defaultTargetPlatform == TargetPlatform.windows ? 'windows' : 'macos';

/// Who holds the keys now, by its debug label.
String? get _keysAt => FocusManager.instance.primaryFocus?.debugLabel;

/// The screen beside a stand-in for the shell's sidebar, which hands the keys
/// over the way the real one does: → or Enter asks the screen to take them.
Future<(ProcessRouteService, FocusNode)> _open(
  WidgetTester tester, {
  bool walked = false,
}) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sidebar = FocusNode(debugLabel: 'sidebar_configurator_pipelines');
  addTearDown(sidebar.dispose);
  ScreenKeys.backToSidebar = sidebar.requestFocus;
  final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
  final jobs = WorkOrdersProvider(repository: _Benches());
  addTearDown(jobs.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<ProcessRouteService>.value(value: service),
        ChangeNotifierProvider<WorkOrdersProvider>.value(value: jobs),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Focus(
                focusNode: sidebar,
                autofocus: true,
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent) return KeyEventResult.ignored;
                  final key = event.logicalKey;
                  if (key == LogicalKeyboardKey.arrowRight ||
                      key == LogicalKeyboardKey.enter) {
                    return ScreenKeys.enter?.call() ?? false
                        ? KeyEventResult.handled
                        : KeyEventResult.ignored;
                  }
                  return KeyEventResult.ignored;
                },
                child: const SizedBox(width: 200, height: 400),
              ),
              Expanded(
                child: Builder(
                  builder: (context) {
                    // Tab on the sidebar opened it: the walk goes on.
                    if (walked) ScreenKeys.walked();
                    return const OrderPipelinesScreen();
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (service, sidebar);
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key, platform: _system);
  await tester.pumpAndSettle();
}

Future<void> _jump(WidgetTester tester, LogicalKeyboardKey digit) async {
  await tester.sendKeyDownEvent(
    LogicalKeyboardKey.controlLeft,
    platform: _system,
  );
  await tester.sendKeyDownEvent(
    LogicalKeyboardKey.shiftLeft,
    platform: _system,
  );
  await tester.sendKeyEvent(digit, platform: _system);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft, platform: _system);
  await tester.sendKeyUpEvent(
    LogicalKeyboardKey.controlLeft,
    platform: _system,
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    ScreenKeys.reset();
    ConfigService.instance.applyWorkspace(WorkspaceProfile.cnc);
  });
  tearDown(() {
    ConfigService.instance.applyWorkspace(null);
    ScreenKeys.reset();
  });

  testWidgets('opened by a click, the list has the keys; → the nodes, ↑ on '
      'the first the name, Enter keeps a new name and goes back to the nodes, '
      '← the list, ← again the sidebar', (tester) async {
    final (service, _) = await _open(tester);
    expect(_keysAt, 'pipelines_list');

    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_keysAt, 'journal_line');

    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(_keysAt, 'pipeline_name');
    await tester.enterText(
      find.byKey(const ValueKey<String>('pipeline_name')),
      'Bracket line',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((await service.pipelines()).first.name, 'Bracket line');
    expect(_keysAt, 'journal_line');

    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_keysAt, 'pipelines_list');
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(_keysAt, 'sidebar_configurator_pipelines');
  }, variant: _systems);

  testWidgets('opened by Tab on the sidebar, the sidebar keeps the keys until '
      '→; Esc in the name puts the old name back', (tester) async {
    final (service, _) = await _open(tester, walked: true);
    expect(_keysAt, 'sidebar_configurator_pipelines');

    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_keysAt, 'pipelines_list');
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_keysAt, 'journal_line');

    await _press(tester, LogicalKeyboardKey.arrowUp);
    await tester.enterText(
      find.byKey(const ValueKey<String>('pipeline_name')),
      'Not this',
    );
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_keysAt, 'journal_line');
    expect((await service.pipelines()).first.name, 'Standard');
    expect(find.text('Not this'), findsNothing);

    // The first node is open: Esc closes it, the next Esc goes out.
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_keysAt, 'journal_line');
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_keysAt, 'pipelines_list');
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_keysAt, 'sidebar_configurator_pipelines');
  }, variant: _systems);

  testWidgets('Ctrl+Shift+1, 2 and 3 go to the list, the name and the nodes, '
      'from the sidebar too', (tester) async {
    await _open(tester, walked: true);
    expect(_keysAt, 'sidebar_configurator_pipelines');

    await _jump(tester, LogicalKeyboardKey.digit3);
    expect(_keysAt, 'journal_line');
    await _jump(tester, LogicalKeyboardKey.digit2);
    expect(_keysAt, 'pipeline_name');
    await _jump(tester, LogicalKeyboardKey.digit1);
    expect(_keysAt, 'pipelines_list');
  }, variant: _systems);

  testWidgets('+ in the list names a new pipeline: Enter makes it and puts the '
      'keys on its nodes; Esc puts a new one away', (tester) async {
    final (service, _) = await _open(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd, platform: _system);
    await tester.pumpAndSettle();
    expect(_keysAt, 'pipeline_name');
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_keysAt, 'pipelines_list');
    expect(find.text('Not made yet'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd, platform: _system);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('pipeline_name')),
      'Shaft line',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      (await service.pipelines()).map((one) => one.name),
      contains('Shaft line'),
    );
    expect(_keysAt, 'journal_line');

    expect(
      find.byKey(const ValueKey<String>('journal_line_has_keys')),
      findsOneWidget,
    );
  }, variant: _systems);

  testWidgets('↓ ↑ in the list choose the pipeline shown, and the keys stay '
      'on the list', (tester) async {
    await _open(tester);
    String shown() => tester
        .widget<TextField>(find.byKey(const ValueKey<String>('pipeline_name')))
        .controller!
        .text;
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd, platform: _system);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('pipeline_name')),
      'Shaft line',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(shown(), 'Shaft line');

    await _jump(tester, LogicalKeyboardKey.digit1);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(_keysAt, 'pipelines_list');
    expect(shown(), 'Standard');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_keysAt, 'pipelines_list');
    expect(shown(), 'Shaft line');
    // Past the end it stays at the last.
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(shown(), 'Shaft line');
  }, variant: _systems);
}
