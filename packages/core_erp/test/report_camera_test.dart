import 'dart:convert';
import 'dart:typed_data';

import 'package:core_erp/features/work_orders/presentation/widgets/cnc_order_part_panel.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/report_camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A real one-pixel PNG, so a photo shows without a decoding error.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

/// The camera in a test: every shot is the one-pixel PNG.
class _Lens implements ReportCaptureSource {
  _Lens({this.fails});

  final String? fails;
  int shots = 0;
  bool closed = false;

  @override
  Future<String?> open() async => fails;

  @override
  Widget preview(BuildContext context) => const ColoredBox(
    key: ValueKey<String>('test_preview'),
    color: Colors.grey,
  );

  @override
  Future<Uint8List?> take() async {
    shots += 1;
    return _png;
  }

  @override
  Future<({double min, double max})?> zoomRange() async => (min: 1.0, max: 4.0);

  @override
  Future<void> setZoom(double level) async {}

  @override
  Future<void> close() async => closed = true;
}

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// Opens the camera from a button and answers what it gave back.
Future<List<List<PickedOrderFile>>> _open(
  WidgetTester tester,
  _Lens lens, {
  ReportFolderPicker? folder,
}) async {
  tester.view.physicalSize = const Size(412, 892);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final got = <List<PickedOrderFile>>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              key: const ValueKey<String>('open'),
              onPressed: () async => got.add(
                await ReportCameraScreen.open(
                  context,
                  title: 'SO-1042 · Flange shaft · Turning',
                  source: lens,
                  pickFromFolder: folder,
                ),
              ),
              child: const Text('Add photo'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(_key('open'));
  await tester.pumpAndSettle();
  return got;
}

bool _on(WidgetTester tester, String key) =>
    tester
        .widget<Opacity>(
          find.descendant(of: _key(key), matching: find.byType(Opacity)).first,
        )
        .opacity ==
    1;

void main() {
  testWidgets('the camera opens first; › keeps a shot and takes the next; '
      'Add goes back with every photo, in order', (tester) async {
    final lens = _Lens();
    final got = await _open(tester, lens);
    expect(_key('test_preview'), findsOneWidget);
    expect(find.text('SO-1042 · Flange shaft · Turning'), findsOneWidget);
    // Nothing taken yet: › and Add are drawn dimmed and do nothing.
    expect(_on(tester, 'report_camera_next'), isFalse);
    expect(_on(tester, 'report_camera_add'), isFalse);
    expect(_key('report_camera_zoom_2'), findsOneWidget);

    await tester.tap(_key('report_camera_shutter'));
    await tester.pumpAndSettle();
    expect(_key('report_camera_shot'), findsOneWidget);
    expect(find.text('Add 1'), findsOneWidget);
    // Retake throws away only this shot.
    await tester.tap(_key('report_camera_retake'));
    await tester.pumpAndSettle();
    expect(_key('report_camera_shot'), findsNothing);
    expect(find.text('Add'), findsOneWidget);

    for (var i = 0; i < 2; i++) {
      await tester.tap(_key('report_camera_shutter'));
      await tester.pumpAndSettle();
      await tester.tap(_key('report_camera_next'));
      await tester.pumpAndSettle();
    }
    expect(_key('report_camera_kept'), findsOneWidget);
    expect(find.text('Add 2'), findsOneWidget);
    await tester.tap(_key('report_camera_shutter'));
    await tester.pumpAndSettle();
    expect(find.text('Add 3'), findsOneWidget);
    await tester.tap(_key('report_camera_add'));
    await tester.pumpAndSettle();

    expect(got.single.length, 3);
    expect(got.single.map((f) => f.name).toSet().length, 3);
    expect(lens.shots, 4);
    expect(lens.closed, isTrue);
  });

  testWidgets('the folder adds photos already on the device; back keeps '
      'what was kept', (tester) async {
    final lens = _Lens();
    final got = await _open(
      tester,
      lens,
      folder: () async => [
        PickedOrderFile(name: 'bench.jpg', bytes: _png),
        PickedOrderFile(name: 'gauge.jpg', bytes: _png),
      ],
    );
    await tester.tap(_key('report_camera_shutter'));
    await tester.pumpAndSettle();
    // A shot on screen is kept before the folder's: it was taken first.
    await tester.tap(_key('report_camera_folder'));
    await tester.pumpAndSettle();
    expect(find.text('Add 3'), findsOneWidget);

    final back = tester.state<NavigatorState>(find.byType(Navigator).first);
    await back.maybePop();
    await tester.pumpAndSettle();
    expect(got.single.map((f) => f.name).skip(1).toList(), [
      'bench.jpg',
      'gauge.jpg',
    ]);
  });

  testWidgets('with the camera off, the folder still works', (tester) async {
    final lens = _Lens(fails: 'Camera access is off for this app.');
    final got = await _open(
      tester,
      lens,
      folder: () async => [PickedOrderFile(name: 'bench.jpg', bytes: _png)],
    );
    expect(find.text('Camera access is off for this app.'), findsOneWidget);
    await tester.tap(_key('report_camera_shutter'));
    await tester.pumpAndSettle();
    expect(lens.shots, 0);
    await tester.tap(_key('report_camera_folder'));
    await tester.pumpAndSettle();
    await tester.tap(_key('report_camera_add'));
    await tester.pumpAndSettle();
    expect(got.single.single.name, 'bench.jpg');
  });
}
