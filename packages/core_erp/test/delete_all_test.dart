import 'package:core_erp/core/domain/delete_all.dart';
import 'package:core_erp/core/widgets/delete_all_flow.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Delete all asks for the phrase, sends it, and says what stayed',
    (tester) async {
      String? sent;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => runDeleteAllFlow(
                  context,
                  plural: 'vendors',
                  count: 3,
                  phrase: kDeleteAllVendorsPhrase,
                  deleteAll: (confirm) async {
                    sent = confirm;
                    return const DeleteAllResult(
                      deleted: 2,
                      kept: [
                        DeleteAllKept(
                          name: 'Shree Steel',
                          reason: 'named on 4 challans',
                        ),
                      ],
                    );
                  },
                  errorMessage: () => null,
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Delete all 3 vendors?'), findsOneWidget);

      final button = find.byKey(const ValueKey<String>('typed-confirm-button'));
      expect(
        tester.widget<FilledButton>(button).onPressed,
        isNull,
        reason: 'nothing typed',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('typed-confirm-field')),
        'delete all',
      );
      await tester.pump();
      expect(
        tester.widget<FilledButton>(button).onPressed,
        isNull,
        reason: 'not the phrase',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('typed-confirm-field')),
        kDeleteAllVendorsPhrase,
      );
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(sent, kDeleteAllVendorsPhrase);
      expect(find.text('Deleted 2; kept 1'), findsOneWidget);
      expect(find.textContaining('named on 4 challans'), findsOneWidget);
    },
  );

  testWidgets('Cancel deletes nothing', (tester) async {
    var called = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => runDeleteAllFlow(
                context,
                plural: 'clients',
                count: 1,
                phrase: kDeleteAllClientsPhrase,
                deleteAll: (_) async {
                  called = true;
                  return const DeleteAllResult(deleted: 1);
                },
                errorMessage: () => null,
              ),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(called, isFalse);
  });
}
