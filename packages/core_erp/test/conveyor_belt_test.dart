import 'package:core_erp/features/work_orders/presentation/widgets/conveyor_belt.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_across.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'over 100 pcs: 100 squares, each the order ÷ 100; a part square is faint',
    () {
      final box = BoxSquares.of(120, 10000);
      expect(box.count, 100);
      expect(box.full, 1);
      expect(box.part, closeTo(0.2, 1e-9));
      expect(box.hasPart, isTrue);
      expect(BoxSquares.eachSaid(10000), '1 square = 100 pcs');
      expect(BoxSquares.eachSaid(250), '1 square = 2.5 pcs');
    },
  );

  test('up to 100 pcs: one square a piece', () {
    final box = BoxSquares.of(7, 10);
    expect(box.count, 10);
    expect(box.full, 7);
    expect(box.hasPart, isFalse);
    expect(BoxSquares.eachSaid(10), '1 square = 1 pc');
  });

  test('never more than the box: done above the order, or no order size', () {
    expect(BoxSquares.of(12000, 10000).full, 100);
    expect(BoxSquares.of(12000, 10000).hasPart, isFalse);
    final none = BoxSquares.of(5, 0);
    expect(none.count, 100);
    expect(none.full, 0);
  });

  testWidgets('every station look paints', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (final look in PipelineDotLook.values)
                ConveyorStation(
                  look: look,
                  done: 120,
                  total: 10000,
                  roundTop: look == PipelineDotLook.done,
                ),
              const SizedBox(
                width: 300,
                child: OpenBoxView(done: 120, total: 10000),
              ),
            ],
          ),
        ),
      ),
    );
    expect(
      find.byType(ConveyorStation),
      findsNWidgets(PipelineDotLook.values.length),
    );
    expect(tester.takeException(), isNull);
  });
}
