import 'dart:io';

import 'package:core_erp/core/sync/die_raw_plan_local_store.dart';
import 'package:core_erp/features/production_pipelines/domain/pen_paper_baseline.dart';
import 'package:flutter_test/flutter_test.dart';

// Owner, 2026-12-04: "keep the recent a months data on client's computer".

void main() {
  late Directory dir;
  late DateTime now;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('paper-die-plans-');
    now = DateTime(2026, 12, 4, 17, 58);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  DieRawPlanLocalStore store([String? namespace = 'srv__21']) =>
      DieRawPlanLocalStore(directory: dir, clock: () => now)
        ..namespace = namespace;

  PenPaperBaseline plan(String grade) =>
      PenPaperBaseline.blank().copyWith(materialGrade: grade, formChosen: true);

  test('kept on disk: another launch reads what was saved', () async {
    final first = store();
    await first.putAll(298, {48: plan('2nd')});
    await first.settled;

    final next = await store().read(298);
    expect(next, isNotNull);
    expect(next!.plans[48]!.materialGrade, '2nd');
    expect(next.at, now);
  });

  test('a save adds that die to what is kept, the others stay', () async {
    final s = store();
    await s.putAll(300, {49: plan('1st')});
    await s.putOne(300, 52, plan('2nd'));
    final read = await s.read(300);
    expect(read!.plans.keys, {49, 52});
    expect(read.plans[52]!.materialGrade, '2nd');
  });

  test('a month after it was last read or saved, it is gone', () async {
    final s = store();
    await s.putAll(298, {48: plan('2nd')});
    await s.settled;
    now = now.add(const Duration(days: 29));
    expect(await store().read(298), isNotNull, reason: 'within the month');
    now = now.add(const Duration(days: 2));
    expect(await store().read(298), isNull, reason: 'older than a month');
  });

  test('one workspace never reads another\'s', () async {
    final a = store('srv__21');
    await a.putAll(298, {48: plan('2nd')});
    await a.settled;
    expect(await store('other__21').read(298), isNull);
  });

  test('off until a workspace is set', () async {
    final off = store(null);
    await off.putAll(298, {48: plan('2nd')});
    expect(await off.read(298), isNull);
    expect(Directory('${dir.path}/die_raw_plans').existsSync(), isFalse);
  });

  test('a damaged file is a miss, and is written over', () async {
    Directory('${dir.path}/die_raw_plans').createSync();
    File('${dir.path}/die_raw_plans/srv__21.json').writeAsStringSync('{oops');
    final s = store();
    expect(await s.read(298), isNull);
    await s.putAll(298, {48: plan('2nd')});
    await s.settled;
    expect((await store().read(298))!.plans[48]!.materialGrade, '2nd');
  });
}
