import 'package:core_erp/features/storage/storage_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const int gb = 1024 * 1024 * 1024;

class FakeStorage implements StorageService {
  FakeStorage(this.status);

  StorageStatus status;
  final List<Map<String, Object?>> saved = [];
  final List<String?> asked = [];
  String? recovered;

  @override
  Future<StorageStatus> load({String? dir}) async {
    asked.add(dir);
    if (dir == null) return status;
    return StorageStatus(
      available: true,
      configured: status.configured,
      dir: status.dir,
      suggestedDir: status.suggestedDir,
      limitBytes: status.limitBytes,
      usedBytes: status.usedBytes,
      diskDir: dir,
      diskTotalBytes: 500 * gb,
      diskFreeBytes: 300 * gb,
      keyReady: status.keyReady,
      version: status.version,
    );
  }

  @override
  Future<(StorageStatus, String?)> save({
    required String dir,
    required int limitBytes,
    required int expectedVersion,
  }) async {
    saved.add({'dir': dir, 'limitBytes': limitBytes, 'v': expectedVersion});
    final first = !status.configured;
    status = StorageStatus(
      available: true,
      configured: true,
      dir: dir,
      limitBytes: limitBytes,
      usedBytes: status.usedBytes,
      diskTotalBytes: status.diskTotalBytes,
      diskFreeBytes: status.diskFreeBytes,
      keyReady: true,
      version: status.version + 1,
    );
    return (status, first ? 'ABCD-EFGH-1234' : null);
  }

  @override
  Future<StorageStatus> recover(String code) async {
    recovered = code;
    status = StorageStatus(
      available: true,
      configured: true,
      dir: status.dir,
      limitBytes: status.limitBytes,
      diskTotalBytes: status.diskTotalBytes,
      diskFreeBytes: status.diskFreeBytes,
      keyReady: true,
      version: status.version + 1,
    );
    return status;
  }
}

Future<void> pump(WidgetTester tester, StoragePane pane) async {
  tester.view.physicalSize = const Size(1000, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: pane)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('first set up: disk shown, at least 2 GB, folder chosen, code shown once', (
    tester,
  ) async {
    final fake = FakeStorage(
      const StorageStatus(
        available: true,
        suggestedDir: '/srv/uploads',
        usedBytes: 0,
        diskTotalBytes: 256 * gb,
        diskFreeBytes: 100 * gb,
      ),
    );
    await pump(
      tester,
      StoragePane(service: fake, pickFolder: (_) async => r'D:\Linesight'),
    );

    expect(find.text('100 GB free of 256 GB'), findsOneWidget);
    expect(find.text('2 GB'), findsOneWidget);
    final slider = tester.widget<Slider>(find.byKey(const ValueKey('storage_limit_slider')));
    expect(slider.min, 2);
    expect(slider.max, 100);

    await tester.tap(find.byKey(const ValueKey('storage_choose_dir')));
    await tester.pumpAndSettle();
    expect(fake.asked.last, r'D:\Linesight');
    expect(find.text('300 GB free of 500 GB'), findsOneWidget);

    // Drag the slider to the far end: 300 GB.
    await tester.drag(find.byKey(const ValueKey('storage_limit_slider')), const Offset(2000, 0));
    await tester.pumpAndSettle();
    expect(find.text('300 GB'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('storage_save')));
    await tester.pumpAndSettle();
    expect(fake.saved.single, {'dir': r'D:\Linesight', 'limitBytes': 300 * gb, 'v': 0});
    expect(find.byKey(const ValueKey('storage_recovery_code')), findsOneWidget);
    expect(find.text('ABCD-EFGH-1234'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('storage_code_done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('storage_recovery_code')), findsNothing);
    // Nothing changed since: Save waits.
    final save = tester.widget<FilledButton>(find.byKey(const ValueKey('storage_save')));
    expect(save.onPressed, isNull);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a disk with less than 2 GB free cannot be set up', (tester) async {
    final fake = FakeStorage(
      const StorageStatus(
        available: true,
        suggestedDir: '/srv/uploads',
        diskTotalBytes: 64 * gb,
        diskFreeBytes: 1 * gb,
      ),
    );
    await pump(tester, StoragePane(service: fake));
    final save = tester.widget<FilledButton>(find.byKey(const ValueKey('storage_save')));
    expect(save.onPressed, isNull);
    final slider = tester.widget<Slider>(find.byKey(const ValueKey('storage_limit_slider')));
    expect(slider.onChanged, isNull);
  });

  testWidgets('locked files are unlocked with the recovery code', (tester) async {
    final fake = FakeStorage(
      const StorageStatus(
        available: true,
        configured: true,
        dir: '/data',
        limitBytes: 10 * gb,
        usedBytes: 3 * gb,
        diskTotalBytes: 256 * gb,
        diskFreeBytes: 100 * gb,
        keyReady: false,
        version: 2,
      ),
    );
    await pump(tester, StoragePane(service: fake));
    expect(find.text('Stored files are locked'), findsOneWidget);
    expect(find.text('3.0 GB of 10.0 GB used'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('storage_recovery_input')), 'CODE');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('storage_unlock')));
    await tester.pumpAndSettle();
    expect(fake.recovered, 'CODE');
    expect(find.text('Stored files are locked'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a cloud server says so', (tester) async {
    await pump(
      tester,
      StoragePane(service: FakeStorage(const StorageStatus(available: false))),
    );
    expect(find.text('This server keeps its files in the cloud.'), findsOneWidget);
    expect(find.byKey(const ValueKey('storage_save')), findsNothing);
  });

  test('sizes read in GB and MB', () {
    expect(formatStorageBytes(2 * gb), '2.0 GB');
    expect(formatStorageBytes(256 * gb), '256 GB');
    expect(formatStorageBytes(800 * 1024 * 1024), '800 MB');
  });
}
