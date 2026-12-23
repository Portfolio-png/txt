import 'package:core_erp/core/app_flow_hooks.dart';
import 'package:core_erp/features/process_routes/domain/journal_pipeline.dart';
import 'package:core_erp/features/process_routes/domain/pipeline_graph.dart';
import 'package:core_erp/features/work_orders/presentation/widgets/pipeline_journal.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Keyboard-only pipeline building (doc 22, "Keyboard only"), run as the
/// client's Windows PC and as the owner's Mac.

const _day = 24 * 3600;
const _hour = 3600;

PipelineGraph _pipeline() => const PipelineGraph(
  pipelineId: 5,
  name: 'Our pipeline',
  nodes: [
    PipelineGraphNode(key: 'start', kind: PipelineNodeKind.start),
    PipelineGraphNode(
      key: 'k1',
      kind: PipelineNodeKind.decision,
      name: 'Material',
      decided: PipelineDecided.floor,
    ),
    PipelineGraphNode(
      key: 'k2',
      kind: PipelineNodeKind.operation,
      name: 'Self procured',
      notifyAfterS: 2 * _day,
    ),
    PipelineGraphNode(
      key: 'k3',
      kind: PipelineNodeKind.operation,
      name: 'Client procured',
      notifyAfterS: 2 * _day,
    ),
    PipelineGraphNode(key: 'k4', kind: PipelineNodeKind.merge),
    PipelineGraphNode(
      key: 'k5',
      kind: PipelineNodeKind.operation,
      name: 'Pre-processing',
      notifyAfterS: _day,
    ),
    PipelineGraphNode(
      key: 'k6',
      kind: PipelineNodeKind.decision,
      name: 'Turning',
      decided: PipelineDecided.floor,
    ),
    PipelineGraphNode(
      key: 'k7',
      kind: PipelineNodeKind.operation,
      name: 'CNC Lathe-1',
      notifyAfterS: 4 * _hour,
    ),
    PipelineGraphNode(
      key: 'k8',
      kind: PipelineNodeKind.operation,
      name: 'Traub',
      notifyAfterS: 6 * _hour,
    ),
    PipelineGraphNode(key: 'k9', kind: PipelineNodeKind.merge),
    PipelineGraphNode(key: 'end', kind: PipelineNodeKind.end),
  ],
  lines: [
    PipelineLine(from: 'start', to: 'k1'),
    PipelineLine(from: 'k1', to: 'k2', label: 'Self procured'),
    PipelineLine(from: 'k1', to: 'k3', label: 'Client procured'),
    PipelineLine(from: 'k2', to: 'k4'),
    PipelineLine(from: 'k3', to: 'k4'),
    PipelineLine(from: 'k4', to: 'k5'),
    PipelineLine(from: 'k5', to: 'k6'),
    PipelineLine(from: 'k6', to: 'k7', label: 'CNC Lathe-1'),
    PipelineLine(from: 'k6', to: 'k8', label: 'Traub'),
    PipelineLine(from: 'k7', to: 'k9'),
    PipelineLine(from: 'k8', to: 'k9'),
    PipelineLine(from: 'k9', to: 'end'),
  ],
);

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// The key data each system sends, so every key is tried as the client's
/// Windows PC sends it and as the owner's Mac does.
String get _system =>
    defaultTargetPlatform == TargetPlatform.windows ? 'windows' : 'macos';

final _systems = TargetPlatformVariant(<TargetPlatform>{
  TargetPlatform.macOS,
  TargetPlatform.windows,
});

/// The builder on [start], kept as the page keeps it; [graph] reads it.
class _Host {
  _Host(this.graph);

  PipelineGraph graph;
  String? selected;
  int edits = 0;
  List<JournalStep> get steps => JournalPipeline.read(graph)!;
}

Future<_Host> _open(
  WidgetTester tester,
  PipelineGraph start, {
  bool editable = true,
  VoidCallback? onStartEdit,
}) async {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final host = _Host(start);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => PipelineJournalBuilder(
            graph: host.graph,
            steps: host.steps,
            editable: editable,
            selected: host.selected,
            onChange: (next) => setState(() {
              host.graph = next;
              host.edits++;
            }),
            onSelect: (key) => setState(() => host.selected = key),
            latest: () => host.graph,
            onStartEdit: onStartEdit,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return host;
}

Future<void> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  String? character,
}) async {
  await tester.sendKeyDownEvent(key, platform: _system, character: character);
  await tester.sendKeyUpEvent(key, platform: _system);
  await tester.pumpAndSettle();
}

/// The box that has the cursor.
Finder get _typing => find.byWidgetPredicate(
  (widget) => widget is EditableText && widget.focusNode.hasFocus,
);

String _typingId(WidgetTester tester) {
  final field = tester.widget<EditableText>(_typing);
  return field.controller.text;
}

/// Types [text] over what the box holds and presses Enter, the way a key
/// pressed Enter reaches a text box: as its submit.
Future<void> _type(WidgetTester tester, String text) async {
  expect(_typing, findsOneWidget, reason: 'no box has the cursor for "$text"');
  await tester.enterText(_typing, text);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
}

void main() {
  test('a time reads the way a calculator user types it', () {
    int? read(String typed) {
      final got = readJournalTime(typed);
      expect(got.ok, isTrue, reason: typed);
      return got.seconds;
    }

    expect(read('2'), 2 * _day);
    expect(read('1.5'), 36 * _hour);
    expect(read('4h'), 4 * _hour);
    expect(read('4H'), 4 * _hour);
    expect(read('30m'), 30 * 60);
    expect(read('1w'), 7 * _day);
    expect(read('1 day 4 hours'), 28 * _hour);
    expect(read('२'), 2 * _day);
    expect(read('४ h'), 4 * _hour);
    expect(read(''), isNull);
    for (final seconds in [2 * _day, 4 * _hour, 90 * 60, 30 * 60, 7 * _day]) {
      expect(read(journalTime(seconds)), seconds, reason: '$seconds');
    }
    for (final wrong in ['abc', '0', '2x', 'h', '-1', '1000']) {
      expect(readJournalTime(wrong).ok, isFalse, reason: wrong);
    }
  });

  testWidgets('a whole pipeline is typed with the keyboard alone', (
    tester,
  ) async {
    final host = await _open(tester, JournalPipeline.write(_pipeline(), []));
    expect(host.steps, isEmpty);

    // Enter on an empty line makes the first node, its name chosen.
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_typingId(tester), 'New node');
    await _type(tester, 'Material');
    // Name → time; + in the time box gives it variants.
    expect(_typingId(tester), '1 day');
    await _press(tester, LogicalKeyboardKey.equal, character: '+');
    expect(_typingId(tester), 'Variant 1');
    await _type(tester, 'Self procured');
    await _type(tester, '2');
    await _type(tester, 'Client procured');
    await _type(tester, '2');
    // After the last box: a new node under this one.
    await _type(tester, 'Pre-processing');
    await _type(tester, '1');
    await _type(tester, 'Turning');
    await _press(tester, LogicalKeyboardKey.numpadAdd, character: '+');
    await _type(tester, 'Lathe-1');
    await _type(tester, '4h');
    await _type(tester, 'Traub');
    await _type(tester, '6h');
    // A node made by that last Enter and not named goes again on Esc.
    expect(host.steps.length, 4);
    await _press(tester, LogicalKeyboardKey.escape);

    final steps = host.steps;
    expect(
      [for (final s in steps) s.name],
      ['Material', 'Pre-processing', 'Turning'],
    );
    expect(
      [for (final o in steps[0].options) (o.name, o.notifyAfterS)],
      [('Self procured', 2 * _day), ('Client procured', 2 * _day)],
    );
    expect(steps[1].notifyAfterS, _day);
    expect(steps[1].hasOptions, isFalse);
    expect(
      [for (final o in steps[2].options) (o.name, o.notifyAfterS)],
      [('Lathe-1', 4 * _hour), ('Traub', 6 * _hour)],
    );
    expect(checkPipelineGraph(host.graph.nodes, host.graph.lines), isEmpty);
    // Back on the line: the arrows move again.
    expect(_typing, findsNothing);
    expect(host.selected, steps[2].key);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(host.selected, steps[1].key);
  }, variant: _systems);

  testWidgets('on the line: arrows go node to node, a key starts the name, '
      'Esc puts it back, Backspace asks before it deletes', (tester) async {
    final host = await _open(tester, _pipeline());
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(host.selected, 'k1');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(host.selected, 'k5');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(host.selected, 'k6', reason: 'the last node stays chosen');
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(host.selected, 'k5');

    // A letter typed on a node starts its name with that letter.
    await _press(tester, LogicalKeyboardKey.keyX, character: 'X');
    expect(_typingId(tester), 'X');
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_typing, findsNothing);
    expect(host.steps[1].name, 'Pre-processing');
    expect(host.edits, 0);

    // ↓ in a box keeps what was typed and goes to the node's next box, as
    // in a form; past its last box, back on the line with the node still
    // open; the next ↓ is the next node.
    await _press(tester, LogicalKeyboardKey.enter);
    await tester.enterText(_typing, 'Facing');
    await tester.pumpAndSettle();
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(host.steps[1].name, 'Facing');
    expect(_typingId(tester), '1 day', reason: 'its time box');
    expect(host.selected, 'k5');
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(_typingId(tester), 'Facing', reason: '↑ is its name box again');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_typing, findsNothing);
    expect(host.selected, 'k5');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(host.selected, 'k6');

    // Backspace asks; Esc keeps; − asks too, and Enter deletes.
    await _press(tester, LogicalKeyboardKey.backspace);
    expect(_key('journal_delete_ask'), findsOneWidget);
    expect(find.text('Delete Turning?'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(_key('journal_delete_ask'), findsNothing);
    expect(host.steps.length, 3);
    await _press(tester, LogicalKeyboardKey.numpadSubtract, character: '-');
    // Windows sends the numpad's Enter with Enter's own key code.
    await _press(
      tester,
      defaultTargetPlatform == TargetPlatform.windows
          ? LogicalKeyboardKey.enter
          : LogicalKeyboardKey.numpadEnter,
    );
    expect([for (final s in host.steps) s.name], ['Material', 'Facing']);
    expect(host.selected, 'k5', reason: 'the node above is chosen next');

    // + on a node gives it variants and puts the cursor in the first.
    await _press(tester, LogicalKeyboardKey.numpadAdd, character: '+');
    expect(host.steps[1].options.length, 2);
    expect(_typingId(tester), 'Variant 1');
  }, variant: _systems);

  testWidgets(
    'a time that cannot be read keeps the cursor and is not kept',
    (tester) async {
      final host = await _open(tester, _pipeline());
      await _press(tester, LogicalKeyboardKey.arrowDown);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      await _press(tester, LogicalKeyboardKey.enter);
      await _type(tester, 'Pre-processing');
      expect(_typingId(tester), '1 day');
      await _type(tester, 'soon');
      expect(_typingId(tester), 'soon', reason: 'the cursor stays');
      expect(host.steps[1].notifyAfterS, _day);
      await _type(tester, '३');
      expect(host.steps[1].notifyAfterS, 3 * _day);
    },
    variant: _systems,
  );

  testWidgets('combinations are left to the app; a shown version starts its '
      'next draft on Enter', (tester) async {
    var started = 0;
    final host = await _open(
      tester,
      _pipeline(),
      editable: false,
      onStartEdit: () => started++,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(host.selected, isNull);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(host.selected, 'k1', reason: 'a shown version can be looked at');
    await _press(tester, LogicalKeyboardKey.backspace);
    expect(_key('journal_delete_ask'), findsNothing);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(started, 1);
  }, variant: _systems);

  testWidgets('a key the line has nothing for is written to the log once', (
    tester,
  ) async {
    final lines = <String>[];
    AppFlowHooks.diagnostic = (level, line) => lines.add('$level $line');
    addTearDown(() => AppFlowHooks.diagnostic = null);
    await _open(tester, _pipeline());
    await _press(tester, LogicalKeyboardKey.f5);
    await _press(tester, LogicalKeyboardKey.f5);
    expect(lines.length, 1);
    expect(
      lines.single,
      startsWith('KEYS pipeline builder: no action for key'),
    );
  }, variant: _systems);

  // Found on the owner's Mac: clicking Pipelines in the sidebar leaves the
  // keys on that sidebar item, so the line never got them.
  testWidgets('opened from a sidebar item that holds the keys, the line '
      'takes them; a box being typed in keeps them', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sidebar = FocusNode(debugLabel: 'sidebar_tile_pipelines');
    final search = FocusNode(debugLabel: 'top_search');
    final typed = TextEditingController();
    addTearDown(sidebar.dispose);
    addTearDown(search.dispose);
    addTearDown(typed.dispose);
    var graph = _pipeline();
    String? selected;
    var open = false;
    late StateSetter outer;
    Widget page() => MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            outer = setState;
            return Row(
              children: [
                SizedBox(
                  width: 200,
                  child: Column(
                    children: [
                      Focus(focusNode: sidebar, child: const Text('Pipelines')),
                      TextField(controller: typed, focusNode: search),
                    ],
                  ),
                ),
                Expanded(
                  child: open
                      ? PipelineJournalBuilder(
                          graph: graph,
                          steps: JournalPipeline.read(graph)!,
                          editable: true,
                          selected: selected,
                          onChange: (next) => setState(() => graph = next),
                          onSelect: (key) => setState(() => selected = key),
                          latest: () => graph,
                        )
                      : const SizedBox(),
                ),
              ],
            );
          },
        ),
      ),
    );
    await tester.pumpWidget(page());
    sidebar.requestFocus();
    await tester.pumpAndSettle();
    outer(() => open = true);
    await tester.pumpAndSettle();
    expect(sidebar.hasFocus, isFalse);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(selected, 'k1');

    // Typing in a box elsewhere when the builder opens: it is left alone.
    outer(() {
      open = false;
      selected = null;
    });
    await tester.pumpAndSettle();
    search.requestFocus();
    await tester.pumpAndSettle();
    outer(() => open = true);
    await tester.pumpAndSettle();
    expect(search.hasFocus, isTrue);

    // A click on the line gives it the keys.
    await tester.tapAt(
      tester.getTopLeft(find.byType(PipelineJournalBuilder)) +
          const Offset(30, 300),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(search.hasFocus, isFalse);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(selected, 'k1');
  }, variant: _systems);

  testWidgets('in a node with variants ↓ walks its boxes: its name, each '
      'variant\'s name and time, then back on the line', (tester) async {
    final host = await _open(tester, _pipeline());
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(host.selected, 'k1');
    await _press(tester, LogicalKeyboardKey.enter);
    final walked = <String>[_typingId(tester)];
    for (var i = 0; i < 4; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
      walked.add(_typingId(tester));
    }
    expect(walked, [
      'Material',
      'Self procured',
      '2 days',
      'Client procured',
      '2 days',
    ]);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_typing, findsNothing);
    expect(host.selected, 'k1', reason: 'still open, on the line');
    // ↑ from the top box is back on the line too, the node still open.
    await _press(tester, LogicalKeyboardKey.enter);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(_typing, findsNothing);
    expect(host.selected, 'k1');
    expect(host.edits, 0, reason: 'walking changes nothing');
  }, variant: _systems);
}
