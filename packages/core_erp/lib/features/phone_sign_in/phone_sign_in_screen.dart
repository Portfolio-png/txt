import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/theme/soft_erp_theme.dart';
import '../auth/presentation/providers/auth_provider.dart';

/// Who is signing in on a CNC phone or tablet (owner, 2026-12-28; skill
/// cnc-owner-manager; Figma Mumbai 32–33).
enum PhoneSignInWay { owner, manager }

/// The sign-in on a CNC phone or tablet: Linesight at the top, then Owner |
/// Manager. The owner signs in with email and password; the manager with a
/// 4-digit staff code on a big number pad, sent at the fourth digit.
///
/// The account still decides which app opens: the switch only picks how to
/// sign in. The phone opens on the way used last time.
class PhoneSignInScreen extends StatefulWidget {
  const PhoneSignInScreen({
    super.key,
    this.initialWay,
    this.showTestCards = kDebugMode,
  });

  /// Where it opens; the way used last time when null.
  final PhoneSignInWay? initialWay;

  /// One-tap sign-in as the test owner and the test manager (owner,
  /// 2026-12-28: "auto login cards for testing … while there is tablet").
  /// Debug builds only: a release build never shows them.
  final bool showTestCards;

  /// The accounts on the CNC test server (/tmp/cnc-test.db).
  static const List<
    ({PhoneSignInWay way, String name, String email, String password})
  >
  testAccounts = [
    (
      way: PhoneSignInWay.owner,
      name: 'Owner',
      email: 'super@paper.local',
      password: 'Paper@12345',
    ),
    (
      way: PhoneSignInWay.manager,
      name: 'Manager · Anil',
      email: 'anil@paper.local',
      password: 'Manager@12345',
    ),
  ];

  static const String lastWayKey = 'phone_sign_in.way';

  @override
  State<PhoneSignInScreen> createState() => _PhoneSignInScreenState();
}

class _PhoneSignInScreenState extends State<PhoneSignInScreen> {
  static const int _codeLength = 4;

  late PhoneSignInWay _way = widget.initialWay ?? PhoneSignInWay.owner;
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  String _code = '';
  bool _hidePassword = true;

  @override
  void initState() {
    super.initState();
    if (widget.initialWay == null) _restoreWay();
  }

  Future<void> _restoreWay() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final kept = prefs.getString(PhoneSignInScreen.lastWayKey);
      final way = PhoneSignInWay.values.where((w) => w.name == kept);
      if (!mounted || way.isEmpty) return;
      setState(() => _way = way.first);
    } catch (_) {
      // Nothing kept: Owner.
    }
  }

  Future<void> _keepWay() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(PhoneSignInScreen.lastWayKey, _way.name);
    } catch (_) {}
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _pick(PhoneSignInWay way) {
    if (way == _way) return;
    setState(() {
      _way = way;
      _code = '';
    });
  }

  Future<void> _signInOwner() async {
    final auth = context.read<AuthProvider>();
    if (auth.isLoading) return;
    if (_email.text.trim().isEmpty || _password.text.isEmpty) return;
    await _keepWay();
    await auth.login(email: _email.text.trim(), password: _password.text);
  }

  Future<void> _press(String key) async {
    final auth = context.read<AuthProvider>();
    if (auth.isLoading) return;
    HapticFeedback.selectionClick();
    if (key == 'back') {
      if (_code.isEmpty) return;
      setState(() => _code = _code.substring(0, _code.length - 1));
      return;
    }
    if (_code.length >= _codeLength) return;
    setState(() => _code += key);
    if (_code.length < _codeLength) return;
    await _keepWay();
    final ok = await auth.loginWithPin(pin: _code);
    if (!ok && mounted) setState(() => _code = '');
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final error = auth.errorMessage;
    return Scaffold(
      backgroundColor: SoftErpTheme.canvas,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
              children: [
                Text(
                  'Linesight',
                  key: const Key('phone_sign_in_title'),
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 32),
                if (widget.showTestCards) ...[
                  _testCards(auth),
                  const SizedBox(height: 24),
                ],
                _WaySwitch(way: _way, onPick: _pick),
                const SizedBox(height: 28),
                if (_way == PhoneSignInWay.owner)
                  ..._ownerFields(auth)
                else
                  ..._managerPad(auth),
                if (error != null && error.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(
                    error,
                    key: const Key('phone_sign_in_error'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      color: SoftErpTheme.dangerText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _signInAs(
    ({PhoneSignInWay way, String name, String email, String password}) one,
  ) async {
    final auth = context.read<AuthProvider>();
    if (auth.isLoading) return;
    setState(() => _way = one.way);
    await _keepWay();
    await auth.login(email: one.email, password: one.password);
  }

  Widget _testCards(AuthProvider auth) {
    return Row(
      children: [
        for (final (i, one) in PhoneSignInScreen.testAccounts.indexed) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(
            child: Material(
              color: SoftErpTheme.cardSurface,
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                key: Key('phone_sign_in_test_${one.way.name}'),
                borderRadius: BorderRadius.circular(14),
                onTap: auth.isLoading ? null : () => _signInAs(one),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: SoftErpTheme.accent.withValues(alpha: 0.5),
                      style: BorderStyle.solid,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        one.way == PhoneSignInWay.owner
                            ? Icons.person
                            : Icons.build,
                        size: 22,
                        color: SoftErpTheme.accent,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              one.name,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: SoftErpTheme.textPrimary,
                              ),
                            ),
                            Text(
                              'Test · sign in',
                              style: TextStyle(
                                fontSize: 13,
                                color: SoftErpTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _ownerFields(AuthProvider auth) {
    return [
      _label('Email'),
      TextField(
        key: const Key('phone_sign_in_email'),
        controller: _email,
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        textInputAction: TextInputAction.next,
        style: const TextStyle(fontSize: 16),
        decoration: _box(),
        onSubmitted: (_) => _passwordFocus.requestFocus(),
      ),
      const SizedBox(height: 16),
      _label('Password'),
      TextField(
        key: const Key('phone_sign_in_password'),
        controller: _password,
        focusNode: _passwordFocus,
        obscureText: _hidePassword,
        textInputAction: TextInputAction.go,
        style: const TextStyle(fontSize: 16),
        decoration: _box().copyWith(
          suffixIcon: IconButton(
            tooltip: _hidePassword ? 'Show password' : 'Hide password',
            icon: Icon(
              _hidePassword
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
            ),
            onPressed: () => setState(() => _hidePassword = !_hidePassword),
          ),
        ),
        onSubmitted: (_) => _signInOwner(),
      ),
      const SizedBox(height: 24),
      SizedBox(
        height: 54,
        child: FilledButton(
          key: const Key('phone_sign_in_submit'),
          style: FilledButton.styleFrom(
            backgroundColor: SoftErpTheme.accent,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          onPressed: auth.isLoading ? null : _signInOwner,
          child: auth.isLoading
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  'Sign in',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
        ),
      ),
    ];
  }

  List<Widget> _managerPad(AuthProvider auth) {
    return [
      _label('Staff code'),
      Row(
        key: const Key('phone_sign_in_code'),
        children: [
          for (var i = 0; i < _codeLength; i++) ...[
            if (i > 0) const SizedBox(width: 12),
            Expanded(
              child: Container(
                height: 64,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: SoftErpTheme.cardSurface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: i == _code.length
                        ? SoftErpTheme.accent
                        : SoftErpTheme.border,
                    width: i == _code.length ? 2 : 1,
                  ),
                ),
                child: Text(
                  i < _code.length ? '•' : '',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      const SizedBox(height: 28),
      for (final row in const [
        ['1', '2', '3'],
        ['4', '5', '6'],
        ['7', '8', '9'],
        ['', '0', 'back'],
      ]) ...[
        Row(
          children: [
            for (var i = 0; i < row.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: _key(row[i], auth.isLoading)),
            ],
          ],
        ),
        const SizedBox(height: 10),
      ],
      if (auth.isLoading)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Center(child: CircularProgressIndicator()),
        ),
    ];
  }

  Widget _key(String key, bool busy) {
    if (key.isEmpty) return const SizedBox(height: 64);
    final back = key == 'back';
    return SizedBox(
      height: 64,
      child: Material(
        color: back ? Colors.transparent : SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: Key('phone_sign_in_key_$key'),
          borderRadius: BorderRadius.circular(16),
          onTap: busy ? null : () => _press(key),
          child: Center(
            child: back
                ? Icon(
                    Icons.backspace_outlined,
                    size: 26,
                    semanticLabel: 'Delete',
                    color: SoftErpTheme.textSecondary,
                  )
                : Text(
                    key,
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w600,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: SoftErpTheme.textSecondary,
      ),
    ),
  );

  InputDecoration _box() => InputDecoration(
    filled: true,
    fillColor: SoftErpTheme.cardSurface,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: SoftErpTheme.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: SoftErpTheme.accent, width: 2),
    ),
  );
}

class _WaySwitch extends StatelessWidget {
  const _WaySwitch({required this.way, required this.onPick});

  final PhoneSignInWay way;
  final ValueChanged<PhoneSignInWay> onPick;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFE1E4EC)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          for (final (one, label, icon) in const [
            (PhoneSignInWay.owner, 'Owner', Icons.person),
            (PhoneSignInWay.manager, 'Manager', Icons.build),
          ])
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: one == way
                      ? SoftErpTheme.cardSurface
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: one == way
                      ? const [
                          BoxShadow(
                            color: Color(0x14000000),
                            blurRadius: 3,
                            offset: Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    key: Key('phone_sign_in_way_${one.name}'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => onPick(one),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            icon,
                            size: 20,
                            color: one == way
                                ? SoftErpTheme.accent
                                : SoftErpTheme.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: one == way
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: one == way
                                  ? SoftErpTheme.accent
                                  : SoftErpTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
