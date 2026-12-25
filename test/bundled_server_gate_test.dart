import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper/app/bundled_server_gate.dart';

void main() {
  testWidgets(
    'without the server folder beside the app it says to unzip the whole '
    'folder, and never shows the app',
    (tester) async {
      await tester.pumpWidget(
        const BundledServerGate(
          baseUrl: 'http://127.0.0.1:18080',
          child: Text('the app', textDirection: TextDirection.ltr),
        ),
      );
      expect(find.text('Starting Linesight…'), findsOneWidget);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(find.text('Linesight could not start'), findsOneWidget);
      expect(
        find.textContaining('Unzip the whole LinesightDemo folder first'),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('the app'), findsNothing);
    },
  );
}
