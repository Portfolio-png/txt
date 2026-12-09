import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:paper/main.dart' show paperSecureStorage;

// The employee ID-number key lives in the Mac's Keychain (PiiVault, doc 18).
// This runs inside the real, sandboxed app — the only place the Keychain's
// rules apply — and checks the key survives a write and a read with the
// options the app uses, and reports how the default options fare.

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<String> roundTrip(FlutterSecureStorage storage, String key) async {
    try {
      await storage.write(key: key, value: 'kept');
      final back = await storage.read(key: key);
      await storage.delete(key: key);
      return back == 'kept' ? 'ok' : 'read back $back';
    } catch (error) {
      return 'failed: $error';
    }
  }

  testWidgets('the app keeps a key in the Keychain and reads it back', (
    tester,
  ) async {
    final asDefault = await roundTrip(
      const FlutterSecureStorage(),
      'paper_e2e_keychain_default',
    );
    // ignore: avoid_print
    print('KEYCHAIN default options: $asDefault');
    final asApp = await roundTrip(paperSecureStorage, 'paper_e2e_keychain_app');
    // ignore: avoid_print
    print('KEYCHAIN app options: $asApp');
    expect(asApp, 'ok');
  });
}
