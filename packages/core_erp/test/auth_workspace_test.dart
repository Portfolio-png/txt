import 'dart:convert';

import 'package:core_erp/features/auth/data/auth_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Sign-in carries the database's workspace profile (doc 19): the app is told
/// before the answer is handed back, so the layout is settled before anyone
/// is shown as signed in. Workspace mode is read-only from the client.

const Map<String, dynamic> _user = <String, dynamic>{
  'id': 7,
  'name': 'Owner',
  'email': 'owner@example.test',
  'role': 'super_admin',
  'permissions': <String>[],
  'isActive': true,
};

void main() {
  late List<Map<String, dynamic>> heard;
  late List<http.Request> requests;
  Map<String, dynamic>? workspace;

  MockClient server() => MockClient((request) async {
    requests.add(request);
    final path = request.url.path;
    if (path == '/api/auth/login') {
      return http.Response(
        jsonEncode(<String, dynamic>{
          'success': true,
          'user': _user,
          'token': 't1',
          'workspace': ?workspace,
        }),
        200,
      );
    }
    if (path == '/api/auth/me') {
      return http.Response(
        jsonEncode(<String, dynamic>{
          'success': true,
          'user': _user,
          'workspace': ?workspace,
        }),
        200,
      );
    }
    if (path == '/api/workspace' && request.method == 'GET') {
      return http.Response(
        jsonEncode(<String, dynamic>{'success': true, 'workspace': workspace}),
        200,
      );
    }
    return http.Response('{}', 404);
  });

  AuthApi api() => AuthApi(
    baseUrl: 'http://srv',
    client: server(),
    onWorkspace: heard.add,
  );

  setUp(() {
    heard = <Map<String, dynamic>>[];
    requests = <http.Request>[];
    workspace = <String, dynamic>{
      'mode': 'cnc',
      'dbId': 'db_abc123',
      'flags': <String, dynamic>{},
      'version': 2,
    };
  });

  test(
    'a password sign-in, a PIN sign-in and a session check each carry the workspace',
    () async {
      final a = api();
      await a.login(email: 'owner@example.test', password: 'x');
      await a.loginWithPin(pin: '1234');
      await a.me();
      expect(heard.map((w) => w['mode']), <String>['cnc', 'cnc', 'cnc']);
      expect(heard.map((w) => w['dbId']), <String>['db_abc123', 'db_abc123', 'db_abc123']);
      expect(heard.first['version'], 2);
    },
  );

  test(
    'a server from before workspace types says nothing, and sign-in still works',
    () async {
      workspace = null;
      final a = api();
      final signedIn = await a.login(email: 'owner@example.test', password: 'x');
      expect(signedIn.token, 't1');
      expect(signedIn.user.id, 7);
      expect(heard, isEmpty);
    },
  );

  test('nobody listening is fine', () async {
    final a = AuthApi(baseUrl: 'http://srv', client: server());
    expect(
      (await a.login(email: 'owner@example.test', password: 'x')).token,
      't1',
    );
  });

  test('asking again reads what the database is set to', () async {
    final a = api()..token = 't1';
    await a.fetchWorkspace();
    expect(heard.single['mode'], 'cnc');
    expect(heard.single['dbId'], 'db_abc123');
    expect(requests.single.headers['Authorization'], 'Bearer t1');
  });
}
