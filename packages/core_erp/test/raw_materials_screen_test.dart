import 'package:core_erp/features/raw_materials/data/rivet_repository.dart';
import 'package:core_erp/features/raw_materials/data/spring_repository.dart';
import 'package:core_erp/features/raw_materials/domain/rivet.dart';
import 'package:core_erp/features/raw_materials/domain/spring.dart';
import 'package:core_erp/features/raw_materials/presentation/raw_materials_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Rivets and Springs as masters of their own (owner, 2026-12-02): a list and
// a card view of each, the Add button opening the same forms the group
// windows do.

class _Rivets implements RivetRepository {
  _Rivets(this.rivets);
  final List<RivetDefinition> rivets;
  @override
  Future<List<RivetDefinition>> list() async => rivets;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Springs implements SpringRepository {
  _Springs(this.springs);
  final List<SpringDefinition> springs;
  @override
  Future<List<SpringDefinition>> list() async => springs;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _copper = RivetDefinition(
  itemId: 5,
  name: 'Copper F 3 x 1.5 x 1 x 4',
  code: 'CR3',
  rivetType: 'Copper',
  headType: RivetHeadType.flat,
  dimensions: {
    RivetDimension.headOd: const RivetLength(mm: '3', nm: 3000000),
    RivetDimension.headDia: const RivetLength(mm: '1.5', nm: 1500000),
    RivetDimension.shankDia: const RivetLength(mm: '1', nm: 1000000),
    RivetDimension.shankLength: const RivetLength(mm: '4', nm: 4000000),
    RivetDimension.silverLayer: null,
  },
  vendors: const [RivetVendorPrice(vendorId: 1, price: '0.5', basis: RivetPriceBasis.piece)],
);

final _hook = SpringDefinition(
  itemId: 9,
  name: 'Double Hook 20 x 8',
  code: 'DH20',
  kind: SpringKind.doubleHook,
  springType: 'Tension',
  sizes: const {SpringSize.coilLength: '20', SpringSize.coilNumber: '8'},
  wireGauge: '22',
  wireGrade: '',
  nameFormat: const [],
  vendors: const [],
);

Future<void> _mount(WidgetTester tester, RawMaterialKind kind) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(1500, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<RivetRepository>.value(value: _Rivets([_copper])),
        Provider<SpringRepository>.value(value: _Springs([_hook])),
      ],
      child: MaterialApp(home: Scaffold(body: RawMaterialsScreen(kind: kind))),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Rivets: a row per rivet with its sizes; Add Rivet opens the rivet form', (tester) async {
    await _mount(tester, RawMaterialKind.rivets);
    expect(find.byKey(const ValueKey('rivet-row-5')), findsOneWidget);
    expect(find.textContaining('Head Outer Diameter 3 mm'), findsOneWidget);
    expect(find.text('1 vendor'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('rivets-add')));
    await tester.pumpAndSettle();
    expect(find.text('Head Outer Diameter'), findsWidgets, reason: 'the rivet form is open');
  });

  testWidgets('Springs: a row per spring; card view shows cards', (tester) async {
    await _mount(tester, RawMaterialKind.springs);
    expect(find.byKey(const ValueKey('spring-row-9')), findsOneWidget);
    expect(find.textContaining('Double Hook'), findsWidgets);
    expect(find.text('No vendor'), findsOneWidget);
    await tester.tap(find.text('Card View'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('spring-card-9')), findsOneWidget);
    expect(find.byKey(const ValueKey('spring-row-9')), findsNothing);
  });
}
