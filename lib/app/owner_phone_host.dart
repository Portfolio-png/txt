import 'dart:async';

import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/owner_phone/owner_phone_shell.dart';
import 'package:core_erp/features/work_orders/data/pipeline_alerts.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/services/phone_alerts.dart';

/// The owner's phone app (skill cnc-owner-manager §0.5) with what only the
/// app around it can do: the phone's notifications (a tapped one opens its
/// order) and signing out.
class OwnerPhoneHost extends StatelessWidget {
  const OwnerPhoneHost({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    return OwnerPhoneShell(
      pendingOrder: PhoneAlerts.pendingOrder,
      userName: auth.user?.name ?? '',
      onStarted: () {
        // A phone keeps telling the owner with the app closed (doc 22 S4).
        final service = context.read<PipelineAlertsProvider>().service;
        unawaited(
          PhoneAlerts.enable(newKey: service.newPhoneKey, baseUrl: service.root),
        );
      },
      onSignOut: () => unawaited(auth.logoutRemote()),
    );
  }
}
