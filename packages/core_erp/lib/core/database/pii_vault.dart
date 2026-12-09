import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// A sealed value this Mac cannot open: sealed under a key it no longer has
/// (another Mac, a Keychain reset, the Keychain unavailable this run), or
/// damaged. NEVER read as empty: an empty Aadhar number sent to the server
/// replaces the real one.
class PiiUnreadable implements Exception {
  const PiiUnreadable(this.reason);
  final String reason;
  @override
  String toString() => 'PiiUnreadable: $reason';
}

/// Encrypts sensitive employee PII (Aadhar, PAN, bank details, UAN, ESIC) before
/// persisting to local SQLite (`local_employees` and `client_outbox`), and
/// decrypts in memory on read / HTTP dispatch.
///
/// Uses an OS-keystore-backed 256-bit key (wired at app launch via
/// [configureKeyStore]) with HMAC-SHA256 CTR stream encryption + HMAC-SHA256
/// integrity tag (`enc:v1:<iv>:<mac>:<cipher>`).
class PiiVault {
  PiiVault._();

  static final PiiVault instance = PiiVault._();

  static const String _prefix = 'enc:v1:';
  static const String _storageKey = 'paper_employee_pii_key_v1';

  static const Set<String> sensitiveEmployeeKeys = <String>{
    'aadharNumber',
    'aadhar_number',
    'panNumber',
    'pan_number',
    'uanNumber',
    'uan_number',
    'esicNumber',
    'esic_number',
    'bankAccountHolder',
    'bank_account_holder',
    'bankName',
    'bank_name',
    'bankAccountNumber',
    'bank_account_number',
    'bankIfsc',
    'bank_ifsc',
    'bankBranch',
    'bank_branch',
  };

  Future<String?> Function(String key)? _readKey;
  Future<void> Function(String key, String value)? _writeKey;
  Uint8List? _key;
  Future<Uint8List?>? _loading;

  /// The key store failed this run; not asked again until [configureKeyStore]
  /// or [clearMemory]. Nothing is sealed meanwhile: plain text, as before the
  /// vault, rather than a key that dies with the app and takes every value
  /// sealed under it along.
  bool _storeFailed = false;

  /// Whether values are being sealed now (a key is loaded).
  bool get sealing => _key != null;

  /// Which key seals now, without revealing it — kept beside sealed copies
  /// (the replica) so a copy sealed under another key is thrown away and
  /// taken again from the server instead of read as nothing. `none` when
  /// nothing is sealed.
  String get keyId {
    final key = _key;
    if (key == null) return 'none';
    return Hmac(sha256, key)
        .convert(utf8.encode('paper-key-id'))
        .bytes
        .take(8)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }
  final Random _random = Random.secure();

  /// Connects the host platform's secure keystore (macOS Keychain / Android
  /// Keystore) so the symmetric key never rests in plaintext prefs or SQLite.
  void configureKeyStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
  }) {
    _readKey = read;
    _writeKey = write;
    _key = null;
    _loading = null;
    _storeFailed = false;
  }

  /// For tests: use a fixed 32-byte key in memory (or null to clear).
  @visibleForTesting
  void useTestKey(Uint8List? key) {
    _readKey = null;
    _writeKey = null;
    _loading = null;
    _storeFailed = false;
    _key = key == null ? null : Uint8List.fromList(key);
  }

  /// Drops the in-memory key (called on sign-out so unlocked credentials do not
  /// remain cached in heap across user switches).
  void clearMemory() {
    _key = null;
    _loading = null;
    _storeFailed = false;
  }

  /// Loads the key from the key store, making one the first time, and
  /// returns it — or null when there is no key store or it failed, in which
  /// case nothing is sealed this run.
  ///
  /// A key is only ever used once the key store holds it: a key made here and
  /// not stored would be gone at the next launch, and everything sealed under
  /// it with it (an unsent person in the queue, sent as blanks).
  Future<Uint8List?> ensureKey() async {
    final existing = _key;
    if (existing != null) return existing;
    if (_storeFailed) return null;
    return _loading ??= _loadOrCreateKey().whenComplete(() => _loading = null);
  }

  Future<Uint8List?> _loadOrCreateKey() async {
    final read = _readKey;
    final write = _writeKey;
    if (read == null || write == null) return null;
    try {
      final raw = await read(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = base64Decode(raw);
        if (decoded.length == 32) return _key = Uint8List.fromList(decoded);
        throw StateError('the stored key is ${decoded.length} bytes, not 32');
      }
      final created = _randomBytes(32);
      await write(_storageKey, base64Encode(created));
      // Read back: a key store that takes a write and then cannot give it
      // back (an entitlement missing) must not be trusted with the key.
      if (await read(_storageKey) != base64Encode(created)) {
        throw StateError('the key store did not give the new key back');
      }
      return _key = created;
    } catch (error) {
      _storeFailed = true;
      debugPrint('Key store unavailable — employee ID numbers are kept '
          'unsealed this run: $error');
      return null;
    }
  }

  Uint8List _randomBytes(int length) =>
      Uint8List.fromList([for (var i = 0; i < length; i++) _random.nextInt(256)]);

  /// [plaintext] sealed under the loaded key — or as it is when no key is
  /// loaded (see [ensureKey]): never under a key nobody keeps.
  String sealStringSync(String plaintext) {
    if (plaintext.isEmpty || plaintext.startsWith(_prefix)) return plaintext;
    final key = _key;
    if (key == null) return plaintext;
    final iv = _randomBytes(16);
    final encKey = _subKey(key, 'enc');
    final macKey = _subKey(key, 'mac');
    final plainBytes = utf8.encode(plaintext);
    final stream = _keystream(encKey, iv, plainBytes.length);
    final cipher = Uint8List(plainBytes.length);
    for (var i = 0; i < plainBytes.length; i++) {
      cipher[i] = plainBytes[i] ^ stream[i];
    }
    final mac = _computeMac(macKey, iv, cipher);
    return '$_prefix${base64UrlEncode(iv)}:${base64UrlEncode(mac)}:${base64UrlEncode(cipher)}';
  }

  /// [value] opened. Throws [PiiUnreadable] when it cannot be — never an
  /// empty string in its place.
  String unsealStringSync(String value) {
    if (!value.startsWith(_prefix)) return value;
    final key = _key;
    if (key == null) {
      throw const PiiUnreadable('no key is loaded on this Mac');
    }
    final rest = value.substring(_prefix.length);
    final parts = rest.split(':');
    if (parts.length != 3) throw const PiiUnreadable('damaged');
    try {
      final iv = Uint8List.fromList(base64Url.decode(parts[0]));
      final mac = Uint8List.fromList(base64Url.decode(parts[1]));
      final cipher = Uint8List.fromList(base64Url.decode(parts[2]));
      final macKey = _subKey(key, 'mac');
      final expected = _computeMac(macKey, iv, cipher);
      if (!_constantTimeEquals(mac, expected)) {
        throw const PiiUnreadable('sealed under another key');
      }
      final encKey = _subKey(key, 'enc');
      final stream = _keystream(encKey, iv, cipher.length);
      final plain = Uint8List(cipher.length);
      for (var i = 0; i < cipher.length; i++) {
        plain[i] = cipher[i] ^ stream[i];
      }
      return utf8.decode(plain);
    } on PiiUnreadable {
      rethrow;
    } catch (error) {
      throw PiiUnreadable('damaged: $error');
    }
  }

  /// Seals sensitive employee fields inside [payload] synchronously.
  Map<String, dynamic> sealEmployeePayloadSync(Map<String, dynamic> payload) =>
      _transformEmployeeMap(payload, sealStringSync);

  /// Unseals sensitive employee fields inside [payload] synchronously.
  Map<String, dynamic> unsealEmployeePayloadSync(Map<String, dynamic> payload) =>
      _transformEmployeeMap(payload, unsealStringSync);

  /// Async helper ensuring the keystore key is loaded before sealing.
  Future<Map<String, dynamic>> sealEmployeePayload(
    Map<String, dynamic> payload,
  ) async {
    await ensureKey();
    return sealEmployeePayloadSync(payload);
  }

  /// Async helper ensuring the keystore key is loaded before unsealing.
  Future<Map<String, dynamic>> unsealEmployeePayload(
    Map<String, dynamic> payload,
  ) async {
    await ensureKey();
    return unsealEmployeePayloadSync(payload);
  }

  static bool isSealedValue(String value) => value.startsWith(_prefix);

  /// Unseals any `enc:v1:...` string values anywhere inside a JSON structure
  /// (used right before sending sealed outbox payloads over HTTP).
  Object? unsealAnySync(Object? value) {
    if (value is String) {
      return value.startsWith(_prefix) ? unsealStringSync(value) : value;
    }
    if (value is List) {
      return [for (final item in value) unsealAnySync(item)];
    }
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          '${entry.key}': unsealAnySync(entry.value),
      };
    }
    return value;
  }

  Map<String, dynamic> _transformEmployeeMap(
    Map<String, dynamic> map,
    String Function(String) fn,
  ) {
    final out = Map<String, dynamic>.of(map);
    for (final key in sensitiveEmployeeKeys) {
      final value = out[key];
      if (value is String && value.isNotEmpty) {
        out[key] = fn(value);
      }
    }
    final extras = out['extras'];
    if (extras is Map) {
      out['extras'] = _transformEmployeeMap(
        extras.cast<String, dynamic>(),
        fn,
      );
    }
    return out;
  }

  static List<int> _subKey(Uint8List master, String purpose) =>
      Hmac(sha256, master).convert(utf8.encode(purpose)).bytes;

  static Uint8List _keystream(List<int> key, Uint8List iv, int length) {
    final out = Uint8List(length);
    var offset = 0;
    var counter = 0;
    final hmac = Hmac(sha256, key);
    while (offset < length) {
      final blockInput = <int>[
        ...iv,
        (counter >> 24) & 0xff,
        (counter >> 16) & 0xff,
        (counter >> 8) & 0xff,
        counter & 0xff,
      ];
      final digest = hmac.convert(blockInput).bytes;
      final take = min(digest.length, length - offset);
      out.setRange(offset, offset + take, digest);
      offset += take;
      counter += 1;
    }
    return out;
  }

  static Uint8List _computeMac(
    List<int> macKey,
    Uint8List iv,
    Uint8List cipher,
  ) => Uint8List.fromList(Hmac(sha256, macKey).convert([...iv, ...cipher]).bytes);

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
