import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/work_orders/presentation/screens/order_pipelines_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// The Pipelines master (owner, 2026-12-15): what New Order offers, made and
/// changed in the page itself.
Future<ProcessRouteService> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final service = ProcessRouteService(baseUrl: '', useMockResponses: true);
  await tester.pumpWidget(
    Provider<ProcessRouteService>.value(
      value: service,
      child: const MaterialApp(home: Scaffold(body: OrderPipelinesScreen())),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

Future<void> _stage(WidgetTester tester, String name) async {
  await tester.enterText(_key('pipeline_new_stage'), name);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, String key) async {
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the first one is open, and a change to it is saved', (
    tester,
  ) async {
    final service = await _open(tester);
    final first = (await service.pipelines()).first;
    expect(
      tester.widget<TextField>(_key('pipeline_name')).controller!.text,
      first.name,
    );
    expect(_key('pipeline_cancel'), findsNothing);

    await _stage(tester, 'Anodising');
    expect(find.text('Not saved'), findsOneWidget);
    await _press(tester, 'pipeline_save');
    final kept = (await service.pipelines()).firstWhere(
      (one) => one.id == first.id,
    );
    expect(kept.stages.last.name, 'Anodising');
    expect(kept.stages.length, first.stages.length + 1);
    expect(find.text('Not saved'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a new one is made in the page and can be deleted again', (
    tester,
  ) async {
    final service = await _open(tester);
    final before = (await service.pipelines()).length;

    // Ctrl+N says this.
    OrderPipelinesScreen.newAsked.value += 1;
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    await tester.enterText(_key('pipeline_name'), 'Plates');
    await _stage(tester, 'Milling');

    // Looking at another one loses nothing.
    final other = (await service.pipelines()).first.name;
    await _press(tester, 'pipelines_row_$other');
    await _press(tester, 'pipelines_row_New pipeline');
    expect(find.text('Plates'), findsOneWidget);
    expect(find.text('Milling'), findsOneWidget);

    await _press(tester, 'pipeline_save');
    expect((await service.pipelines()).length, before + 1);
    expect(_key('pipelines_row_Plates'), findsOneWidget);
    expect(_key('pipelines_row_New pipeline'), findsNothing);

    await _press(tester, 'pipeline_delete');
    expect((await service.pipelines()).length, before + 1, reason: 'asks');
    await _press(tester, 'pipeline_delete');
    expect((await service.pipelines()).length, before);
    expect(_key('pipelines_row_Plates'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('the star moves, also under one that is being changed', (
    tester,
  ) async {
    final service = await _open(tester);
    final standard = (await service.pipelines()).firstWhere(
      (one) => one.isDefault,
    );
    await _press(tester, 'pipelines_row_${standard.name}');
    await _stage(tester, 'Anodising');

    await _press(tester, 'pipelines_new');
    await tester.enterText(_key('pipeline_name'), 'Plates');
    await _stage(tester, 'Milling');
    await _press(tester, 'pipeline_default');
    await _press(tester, 'pipeline_save');

    await _press(tester, 'pipelines_row_${standard.name}');
    expect(find.text('Anodising'), findsOneWidget);
    await _press(tester, 'pipeline_save');
    final after = await service.pipelines();
    expect(after.where((one) => one.isDefault).single.name, 'Plates');
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('the star on a row in the list makes that one the default', (
    tester,
  ) async {
    final service = await _open(tester);
    final standard = (await service.pipelines()).firstWhere(
      (one) => one.isDefault,
    );
    await _press(tester, 'pipelines_new');
    await tester.enterText(_key('pipeline_name'), 'Plates');
    await _stage(tester, 'Milling');
    await _press(tester, 'pipeline_save');

    // The default's own star cannot be pressed: there is always one.
    expect(
      tester
          .widget<IconButton>(_key('pipelines_default_${standard.name}'))
          .onPressed,
      isNull,
    );
    await _press(tester, 'pipelines_default_Plates');
    final after = await service.pipelines();
    expect(after.where((one) => one.isDefault).single.name, 'Plates');
    expect(
      after.firstWhere((one) => one.name == 'Plates').stages.map((s) => s.name),
      ['Milling'],
    );
    expect(
      tester
          .widget<IconButton>(_key('pipelines_default_Plates'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(_key('pipelines_default_${standard.name}'))
          .onPressed,
      isNotNull,
    );
    expect(find.text('New orders now use Plates.'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });
}
