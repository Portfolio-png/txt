import 'dart:convert';

import 'package:core_erp/core/services/dropdown_hidden_values.dart';
import 'package:core_erp/core/widgets/pick_or_type_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

// A wrong entry in a dropdown can be taken out of its list (owner,
// 2026-12-02: "give a delete × in dropdown so that wrong entries can be
// deleted from the dropdown across app"): hidden for everyone; the records
// that carry it keep it.

class _Server extends http.BaseClient {
  _Server({this.status = 201});
  final int status;
  final List<Map<String, dynamic>> hidden = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method == 'POST') {
      hidden.add(jsonDecode((request as http.Request).body) as Map<String, dynamic>);
      return http.StreamedResponse(Stream.value(utf8.encode('{"success":true}')), status);
    }
    return http.StreamedResponse(Stream.value(utf8.encode('{"hidden":{}}')), 200);
  }
}

Future<TextEditingController> _mount(WidgetTester tester, {String current = ''}) async {
  final controller = TextEditingController(text: current);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 320,
            child: PickOrTypeField(
              fieldKey: const ValueKey<String>('machine-make-field'),
              controller: controller,
              label: 'Machine Made By',
              options: const ['Mayank', 'Mayankk', 'Bhurji'],
            ),
          ),
        ),
      ),
    ),
  );
  return controller;
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('machine-make-field')));
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() => DropdownHiddenValues.instance.debugSet({}));

  testWidgets('a hidden entry is not offered', (tester) async {
    DropdownHiddenValues.instance.debugSet({
      'machine-make-field': {'mayankk'},
    }, client: _Server());
    await _mount(tester);
    await _open(tester);
    expect(find.text('Mayank'), findsOneWidget);
    expect(find.text('Bhurji'), findsOneWidget);
    expect(find.text('Mayankk'), findsNothing);
  });

  testWidgets('× asks, then hides the entry for everyone and takes it off the list', (tester) async {
    final server = _Server();
    DropdownHiddenValues.instance.debugSet({}, client: server, baseUrl: 'http://x');
    await _mount(tester);
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('searchable_select_delete_Mayankk')));
    await tester.pumpAndSettle();
    expect(find.text('Remove “Mayankk” from this list?'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(server.hidden, [
      {'list': 'machine-make-field', 'value': 'Mayankk'},
    ]);
    expect(find.text('Mayankk'), findsNothing, reason: 'gone from the open list');
    expect(DropdownHiddenValues.instance.isHidden('machine-make-field', 'MAYANKK'), isTrue);
  });

  testWidgets('the record\'s own value cannot be hidden from it; the reason is shown', (tester) async {
    DropdownHiddenValues.instance.debugSet({}, client: _Server());
    await _mount(tester, current: 'Mayankk');
    await _open(tester);
    final own = tester.widget<IconButton>(find.byKey(const ValueKey('searchable_select_delete_Mayankk')));
    expect(own.onPressed, isNull);
    expect(own.tooltip, 'This record has it — change it first');
  });

  testWidgets('someone who cannot change settings is told so; nothing is hidden', (tester) async {
    DropdownHiddenValues.instance.debugSet({}, client: _Server(status: 403), baseUrl: 'http://x');
    await _mount(tester);
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('searchable_select_delete_Mayank')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pump();
    expect(find.textContaining('Only someone who can change settings'), findsOneWidget);
    expect(find.text('Mayank'), findsWidgets, reason: 'still offered');
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('not signed in: no ×', (tester) async {
    DropdownHiddenValues.instance.debugSet({});
    await _mount(tester);
    await _open(tester);
    expect(find.byKey(const ValueKey('searchable_select_delete_Mayank')), findsNothing);
  });
}
