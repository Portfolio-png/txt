import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  static const _quickLoginPassword = 'Paper@12345';

  final _emailController = TextEditingController(text: 'super@paper.local');
  final _passwordController = TextEditingController();
  final _passwordFocusNode = FocusNode();
  final _codeController = TextEditingController();
  bool _staffCodeMode = false;
  final _formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _passwordFocusNode.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    final auth = context.read<AuthProvider>();
    if (_staffCodeMode) {
      await auth.loginWithPin(pin: _codeController.text.trim());
    } else {
      await auth.login(
        email: _emailController.text,
        password: _passwordController.text,
      );
    }
  }

  Future<void> _quickLoginWith(String email) async {
    _emailController.text = email;
    _passwordController.text = _quickLoginPassword;
    await _submit();
  }

  // The cloud account's password isn't known at build time, so just prefill
  // the email and let the user type the password.
  void _prefillEmail(String email) {
    _emailController.text = email;
    _passwordController.clear();
    _passwordFocusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    return Scaffold(
      backgroundColor: SoftErpTheme.adaptFill(const Color(0xFFF4F5F9)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: SoftErpTheme.cardSurface,
                  border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE0E4EC))),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Paper ERP',
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: SoftErpTheme.adapt(const Color(0xFF111827)),
                            ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Sign in with your admin or user account.',
                        style: TextStyle(color: SoftErpTheme.adaptInk(const Color(0xFF6B7280))),
                      ),
                      const SizedBox(height: 20),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment<bool>(
                            value: false,
                            label: Text('Email & password'),
                          ),
                          ButtonSegment<bool>(
                            value: true,
                            label: Text('Staff code'),
                          ),
                        ],
                        selected: {_staffCodeMode},
                        showSelectedIcon: false,
                        onSelectionChanged: (selection) {
                          setState(() => _staffCodeMode = selection.first);
                        },
                      ),
                      const SizedBox(height: 18),
                      if (_staffCodeMode)
                        TextFormField(
                          controller: _codeController,
                          decoration: const InputDecoration(
                            labelText: 'Staff code (4 digits)',
                            hintText:
                                'Day + month of your birthday · e.g. 1503',
                          ),
                          keyboardType: TextInputType.number,
                          maxLength: 4,
                          validator: (value) =>
                              value == null || value.trim().length != 4
                              ? 'Enter your 4-digit code.'
                              : null,
                          onFieldSubmitted: (_) => _submit(),
                        )
                      else ...[
                        TextFormField(
                          controller: _emailController,
                          decoration: const InputDecoration(labelText: 'Email'),
                          keyboardType: TextInputType.emailAddress,
                          validator: (value) =>
                              value == null || value.trim().isEmpty
                              ? 'Enter an email.'
                              : null,
                          onFieldSubmitted: (_) => _submit(),
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          controller: _passwordController,
                          focusNode: _passwordFocusNode,
                          decoration: const InputDecoration(
                            labelText: 'Password',
                          ),
                          obscureText: true,
                          validator: (value) => value == null || value.isEmpty
                              ? 'Enter your password.'
                              : null,
                          onFieldSubmitted: (_) => _submit(),
                        ),
                      ],
                      if (auth.errorMessage != null) ...[
                        const SizedBox(height: 14),
                        Text(
                          auth.errorMessage!,
                          style: TextStyle(color: SoftErpTheme.adaptInk(const Color(0xFFB42318))),
                        ),
                      ],
                      const SizedBox(height: 22),
                      FilledButton(
                        onPressed: auth.isLoading ? null : _submit,
                        child: auth.isLoading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('Sign in'),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Local dev default: super@paper.local / Paper@12345. Production uses the configured bootstrap account.',
                        style: TextStyle(
                          fontSize: 12,
                          color: SoftErpTheme.adaptInk(const Color(0xFF6B7280)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: SoftErpTheme.adaptFill(const Color(0xFFFCFCFD)),
                  border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE0E4EC))),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Quick Login',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: SoftErpTheme.adapt(const Color(0xFF111827)),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Select a credentials shortcut to log in immediately.',
                      style: TextStyle(fontSize: 13, color: SoftErpTheme.adaptInk(const Color(0xFF6B7280))),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            onTap: auth.isLoading
                                ? null
                                : () => _quickLoginWith('super@paper.local'),
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: SoftErpTheme.cardSurface,
                                border: Border.all(
                                  color: SoftErpTheme.adapt(const Color(0xFFE5E7EB)),
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.computer_rounded,
                                        size: 14,
                                        color: SoftErpTheme.adaptInk(Colors.blue),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Local Dev',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12,
                                          color: SoftErpTheme.adaptInk(Colors.blue.shade800),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'super@paper.local',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: SoftErpTheme.adaptInk(const Color(0xFF111827)),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Local Sandbox',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: SoftErpTheme.adaptInk(const Color(0xFF6B7280)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: InkWell(
                            onTap: auth.isLoading
                                ? null
                                : () => _prefillEmail('tangriine@gmail.com'),
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: SoftErpTheme.cardSurface,
                                border: Border.all(
                                  color: SoftErpTheme.adapt(const Color(0xFFE5E7EB)),
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.cloud_queue_rounded,
                                        size: 14,
                                        color: SoftErpTheme.adaptInk(Colors.teal),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Online Env',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12,
                                          color: SoftErpTheme.adaptInk(Colors.teal.shade800),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'tangriine@gmail.com',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: SoftErpTheme.adaptInk(const Color(0xFF111827)),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'AWS — enter password',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: SoftErpTheme.adaptInk(const Color(0xFF6B7280)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
