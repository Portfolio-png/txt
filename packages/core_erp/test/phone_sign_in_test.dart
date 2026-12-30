import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/phone_sign_in/phone_sign_in_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records what was asked, instead of asking a server.
class _Auth extends AuthProvider {
  _Auth() : super(baseUrl: '');

  final pins = <String>[];
  final logins = <String>[];
  bool answer = true;
  String? said;

  @override
  String? get errorMessage => said;

  @override
  Future<bool> loginWithPin({required String pin}) async {
    pins.add(pin);
    if (!answer) said = 'That staff code is not right.';
    notifyListeners();
    return answer;
  }

  @override
  Future<bool> login({required String email, required String password}) async {
    logins.add('$email:$password');
    return true;
  }
}

Future<_Auth> _show(
  WidgetTester tester, {
  PhoneSignInWay? way,
  bool cards = true,
}) async {
  tester.view.physicalSize = const Size(412, 892);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final auth = _Auth();
  await tester.pumpWidget(
    ChangeNotifierProvider<AuthProvider>.value(
      value: auth,
      child: MaterialApp(
        home: PhoneSignInScreen(initialWay: way, showTestCards: cards),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return auth;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Linesight on top; Owner signs in with email and password', (
    tester,
  ) async {
    final auth = await _show(tester);
    expect(find.text('Linesight'), findsOneWidget);
    expect(find.text('Paper ERP'), findsNothing);
    await tester.enterText(
      find.byKey(const Key('phone_sign_in_email')),
      'super@paper.local',
    );
    await tester.enterText(
      find.byKey(const Key('phone_sign_in_password')),
      'Paper@12345',
    );
    await tester.tap(find.byKey(const Key('phone_sign_in_submit')));
    await tester.pumpAndSettle();
    expect(auth.logins, ['super@paper.local:Paper@12345']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PhoneSignInScreen.lastWayKey), 'owner');
  });

  testWidgets(
    'Manager: the staff code goes at the fourth digit; ⌫ takes one back',
    (tester) async {
      final auth = await _show(tester);
      await tester.tap(find.byKey(const Key('phone_sign_in_way_manager')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('phone_sign_in_email')), findsNothing);
      for (final key in ['1', '5', '9', 'back', '0']) {
        await tester.tap(find.byKey(Key('phone_sign_in_key_$key')));
        await tester.pump();
      }
      expect(auth.pins, isEmpty);
      await tester.tap(find.byKey(const Key('phone_sign_in_key_3')));
      await tester.pumpAndSettle();
      expect(auth.pins, ['1503']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(PhoneSignInScreen.lastWayKey), 'manager');
    },
  );

  testWidgets('a wrong code is said, and the boxes empty for another try', (
    tester,
  ) async {
    final auth = await _show(tester, way: PhoneSignInWay.manager);
    auth.answer = false;
    for (final key in ['1', '2', '3', '4']) {
      await tester.tap(find.byKey(Key('phone_sign_in_key_$key')));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('That staff code is not right.'), findsOneWidget);
    auth.answer = true;
    for (final key in ['5', '6', '7', '8']) {
      await tester.tap(find.byKey(Key('phone_sign_in_key_$key')));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(auth.pins, ['1234', '5678']);
  });

  testWidgets('opens on the way used last time', (tester) async {
    SharedPreferences.setMockInitialValues({
      PhoneSignInScreen.lastWayKey: 'manager',
    });
    await _show(tester);
    expect(find.byKey(const Key('phone_sign_in_key_1')), findsOneWidget);
  });

  testWidgets('test cards sign in as the owner or the manager in one tap', (
    tester,
  ) async {
    final auth = await _show(tester);
    await tester.tap(find.byKey(const Key('phone_sign_in_test_manager')));
    await tester.pumpAndSettle();
    expect(auth.logins, ['anil@paper.local:Manager@12345']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PhoneSignInScreen.lastWayKey), 'manager');
    await tester.tap(find.byKey(const Key('phone_sign_in_test_owner')));
    await tester.pumpAndSettle();
    expect(auth.logins.last, 'super@paper.local:Paper@12345');
  });

  testWidgets('no test cards where they are turned off (a release build)', (
    tester,
  ) async {
    await _show(tester, cards: false);
    expect(find.byKey(const Key('phone_sign_in_test_owner')), findsNothing);
    expect(find.byKey(const Key('phone_sign_in_test_manager')), findsNothing);
  });
}
