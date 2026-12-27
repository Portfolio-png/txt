import 'dart:async';

import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/manager_phone/manager_phone_shell.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// The manager's phone app (skill cnc-owner-manager §5) with what only the
/// app around it can do: who is signed in, and signing out. The manager gets
/// no alerts (only the owner does).
class ManagerPhoneHost extends StatelessWidget {
  const ManagerPhoneHost({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    return ManagerPhoneShell(
      userName: auth.user?.name ?? '',
      onSignOut: () => unawaited(auth.logoutRemote()),
    );
  }
}
