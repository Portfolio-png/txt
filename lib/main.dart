import 'package:flutter/material.dart';

import 'app/bundled_server_gate.dart';
import 'core/services/bundled_server.dart';
import 'package:flutter/foundation.dart';
import 'package:core_erp/core/sync/die_raw_plan_local_store.dart';
import 'package:core_erp/core/services/dropdown_hidden_values.dart';
import 'package:core_erp/core/services/config_service.dart';
import 'package:core_erp/core/services/quit_guard.dart';
import 'package:core_erp/core/app_flow_hooks.dart';
import 'package:provider/provider.dart';
import 'package:core_erp/core/navigation/app_navigation.dart';
import 'package:core_erp/core/theme/paper_theme_mode.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';
import 'package:http/http.dart' as http;

import 'package:core_erp/core/network/authenticated_http_client.dart';
import 'package:core_erp/core/network/sitting_scope.dart';
import 'package:core_erp/core/network/conditional_cache_client.dart';
import 'dart:async';
import 'dart:io';

import 'package:core_erp/core/database/local_database_helper.dart';
import 'package:core_erp/core/database/pii_vault.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:core_erp/core/sync/replica_reader.dart';
import 'package:core_erp/core/sync/replica_sync_service.dart';
import 'package:core_erp/core/sync/outbox_session.dart';
import 'package:core_erp/core/sync/sync_health.dart';
import 'package:core_erp/core/sync/workspace_namespace.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:core_erp/core/sync/replica_session.dart';
import 'package:core_erp/core/workspace/workspace_store.dart';
import 'package:core_erp/features/items/data/repositories/local_first_item_repository.dart';
import 'package:core_erp/features/clients/data/repositories/local_first_client_repository.dart';
import 'package:core_erp/features/clients/data/repositories/local_first_sub_contractor_repository.dart';
import 'package:core_erp/features/departments/data/repositories/local_first_departments_repository.dart';
import 'package:core_erp/features/groups/data/repositories/local_first_group_repository.dart';
import 'package:core_erp/features/units/data/repositories/local_first_unit_repository.dart';
import 'package:core_erp/features/vendors/data/repositories/local_first_vendor_repository.dart';
import 'features/dies/data/local_first_die_repository.dart';
import 'features/machines/data/local_first_machine_repository.dart';
import 'package:core_erp/features/delivery_challans/data/local_first_challan_repository.dart';
import 'package:core_erp/features/inventory/data/repositories/local_first_inventory_repository.dart';
import 'package:core_erp/features/orders/data/repositories/local_first_order_repository.dart';
import 'package:core_erp/features/quotes/data/quote_repository.dart';
import 'package:core_erp/features/quotes/presentation/providers/quotes_provider.dart';
import 'package:core_erp/features/work_orders/data/pipeline_alerts.dart';
import 'package:core_erp/features/work_orders/data/work_order_repository.dart';
import 'package:core_erp/features/work_orders/presentation/providers/work_orders_provider.dart';
import 'package:core_erp/app/preferences/preferences_provider.dart';
import 'app/shell/app_shell.dart';
import 'app/shell/navigation_provider.dart';
import 'package:core_erp/features/auth/presentation/providers/auth_provider.dart';
import 'package:core_erp/features/auth/presentation/screens/login_screen.dart';
import 'package:core_erp/features/clients/presentation/providers/clients_provider.dart';
import 'package:core_erp/features/clients/presentation/providers/sub_contractors_provider.dart';
import 'package:core_erp/features/die_makers/data/die_maker_repository.dart';
import 'package:core_erp/features/die_makers/data/local_first_die_maker_repository.dart';
import 'package:core_erp/features/die_makers/presentation/providers/die_makers_provider.dart';
import 'package:core_erp/features/items/data/sheet_property_repository.dart';
import 'package:core_erp/features/raw_materials/data/rivet_repository.dart';
import 'package:core_erp/features/raw_materials/data/spring_repository.dart';
import 'package:core_erp/features/items/presentation/providers/sheet_properties_provider.dart';
import 'package:core_erp/features/groups/data/repositories/api_group_repository.dart';
import 'package:core_erp/features/groups/data/repositories/group_repository.dart';
import 'package:core_erp/features/groups/presentation/providers/groups_provider.dart';
import 'package:core_erp/features/inventory/data/repositories/api_inventory_repository.dart';
import 'package:core_erp/features/inventory/data/repositories/inventory_repository.dart';
import 'package:core_erp/features/inventory/presentation/providers/inventory_provider.dart';
import 'package:core_erp/features/action_center/data/action_center_repository.dart';
import 'package:core_erp/features/action_center/presentation/providers/action_center_provider.dart';
import 'features/jobs/data/jobs_repository.dart';
import 'features/jobs/data/local_first_jobs_repository.dart';
import 'features/jobs/presentation/providers/jobs_provider.dart';
import 'features/jobs/presentation/screens/freelancer_portal_screen.dart';
import 'package:core_erp/features/clients/data/repositories/api_client_repository.dart';
import 'package:core_erp/features/clients/data/repositories/api_sub_contractor_repository.dart';
import 'package:core_erp/features/clients/data/repositories/client_repository.dart';
import 'package:core_erp/features/clients/data/repositories/sub_contractor_repository.dart';
import 'package:core_erp/features/delivery_challans/data/api_delivery_challan_repository.dart';
import 'package:core_erp/features/delivery_challans/data/delivery_challan_repository.dart';
import 'package:core_erp/features/delivery_challans/presentation/providers/challan_editor_command_provider.dart';
import 'package:core_erp/features/inventory/presentation/providers/inventory_create_command_provider.dart';
import 'package:core_erp/core/widgets/app_toast.dart';
import 'package:core_erp/features/delivery_challans/presentation/providers/delivery_challan_provider.dart';
import 'package:core_erp/features/items/data/repositories/api_item_repository.dart';
import 'package:core_erp/features/items/data/repositories/item_repository.dart';
import 'package:core_erp/core/services/generic_asset_service.dart';
import 'package:core_erp/core/services/company_documents.dart';
import 'package:core_erp/core/services/entity_photos.dart';
import 'package:core_erp/core/services/photo_requests.dart';
import 'package:core_erp/core/services/user_preferences_service.dart';
import 'package:core_erp/features/items/data/services/item_link_options_service.dart';
import 'package:core_erp/core/devtools/mark_tool.dart';
import 'package:core_erp/features/links/data/entity_link_service.dart';
import 'package:core_erp/features/variations/data/variation_tree_service.dart';
import 'package:core_erp/features/process_routes/data/local_process_route_store.dart';
import 'package:core_erp/features/process_routes/data/process_route_service.dart';
import 'package:core_erp/features/units/data/unit_family_service.dart';
import 'package:core_erp/features/items/presentation/providers/item_form_sections_provider.dart';
import 'package:core_erp/features/items/presentation/providers/items_provider.dart';
import 'package:core_erp/features/orders/data/repositories/api_order_repository.dart';
import 'package:core_erp/features/orders/data/repositories/order_repository.dart';
import 'package:core_erp/features/orders/presentation/providers/orders_provider.dart';
import 'features/production_pipelines/data/repositories/sqlite_pipeline_run_repository.dart';
import 'features/production/data/repositories/production_repository.dart';
import 'features/production/data/repositories/sqlite_production_repository.dart';
import 'features/production_pipelines/data/repositories/local_first_pipeline_run_repository.dart';
import 'features/production_pipelines/data/repositories/pipeline_run_repository.dart';
import 'package:core_erp/features/units/data/repositories/api_unit_repository.dart';
import 'package:core_erp/features/units/data/repositories/unit_repository.dart';
import 'package:core_erp/features/materials/data/material_repository.dart';
import 'package:core_erp/features/materials/presentation/providers/materials_provider.dart';
import 'package:core_erp/features/units/presentation/providers/units_provider.dart';
import 'package:core_erp/features/vendors/data/repositories/api_vendor_repository.dart';
import 'package:core_erp/features/vendors/data/repositories/vendor_repository.dart';
import 'package:core_erp/features/vendors/presentation/providers/vendors_provider.dart';
import 'package:core_erp/features/departments/data/repositories/departments_repository.dart';
import 'package:core_erp/features/departments/presentation/providers/departments_provider.dart';
import 'features/machines/data/machine_repository.dart';
import 'features/machines/data/api_machine_repository.dart';
import 'features/machines/presentation/providers/machine_provider.dart';
import 'features/dies/data/die_repository.dart';
import 'features/dies/data/api_die_repository.dart';
import 'features/dies/presentation/providers/die_provider.dart';
import 'features/machines/presentation/providers/telemetry_provider.dart';
import 'features/production/providers/production_provider.dart';
import 'features/production/providers/production_run_provider.dart';
import 'features/production/providers/batch_flow_provider.dart';
import 'features/production_pipelines/domain/node_run_status.dart';
import 'package:core_erp/features/search/data/repositories/search_repository.dart';
import 'package:core_erp/features/search/data/repositories/api_search_repository.dart';
import 'package:core_erp/features/search/data/repositories/local_first_search_repository.dart';
import 'package:core_erp/features/search/presentation/providers/search_provider.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'core/services/auto_updater_service.dart';
import 'core/services/phone_alerts.dart';
import 'app/manager_phone_host.dart';
import 'app/owner_phone_host.dart';
import 'package:core_erp/features/owner_phone/owner_phone_shell.dart';
import 'package:core_erp/features/manager_phone/manager_phone_shell.dart';
import 'package:core_erp/features/phone_sign_in/phone_sign_in_screen.dart';
import 'core/services/mac_updates.dart';
import 'core/services/diagnostics_log.dart';
import 'package:core_erp/core/services/app_performance.dart';
import 'package:core_erp/core/services/socket_service.dart';

const _isDemoMode = bool.fromEnvironment(
  'PAPER_DEMO_MODE',
  defaultValue: false,
);
const _localApiBaseUrl = 'http://localhost:18080';
const _configuredApiBaseUrl = String.fromEnvironment('PAPER_API_BASE_URL');

const _autoLoginEnabled = bool.fromEnvironment(
  'PAPER_AUTO_LOGIN',
  defaultValue: true,
);
const _autoLoginEmail = String.fromEnvironment(
  'PAPER_AUTO_LOGIN_EMAIL',
  defaultValue: 'super@paper.local',
);
const _autoLoginPassword = String.fromEnvironment(
  'PAPER_AUTO_LOGIN_PASSWORD',
  defaultValue: 'Paper@12345',
);

// The PAPER_THEME dart-define (developer builds) is read here, so every entry
// point honours it, the e2e harness included. Otherwise main() restores the
// saved choice (Settings › Appearance), or follows the computer. Doc 17.
const _themeOverride = String.fromEnvironment('PAPER_THEME');
final PaperThemeMode _appThemeMode = PaperThemeMode(
  initial: PaperThemeMode.parse(_themeOverride),
)..observePlatform();

/// One response cache for the whole app, shared by every repository.
///
/// Top-level so the client factory and the sign-in hook reach the same
/// instance: a validator learned by one screen is then reused by the next, and
/// the whole thing can be pointed at the right user in one place.
/// Keeps the replica current for the signed-in user.
///
/// Top-level beside the response cache, and for the same reason: a replica
/// belongs to a person, not to a launch, and the repository factory and the
/// sign-in hook live in different widgets.
ReplicaSyncService? get _replicaSync => ReplicaSession.instance.service;

/// Opens this user's replica and starts following the changelog — the shared
/// [ReplicaSession], which the phone runs too.
///
/// Failure is survivable on purpose. The local-first repository asks whether
/// the replica is hydrated before trusting it, so a replica that never opened
/// means the app behaves exactly as it did before Tier 3 — slower, and working.
///
/// On top of the tables every workspace keeps, it holds the ones this
/// workspace's type adds (doc 19) — and only those: a table another type uses
/// is never asked for or refilled here.
Future<void> startReplicaSync({
  required http.Client client,
  required String namespace,
}) => ReplicaSession.instance.start(
  client: client,
  baseUrl: _apiBaseUrl,
  namespace: namespace,
  extraTables: WorkspaceStore.instance.profile.replicaTables,
);

final ConditionalCacheClient _httpCache = ConditionalCacheClient(
  inner: http.Client(),
);

final _apiBaseUrl = _resolveApiBaseUrl();

String _resolveApiBaseUrl() {
  final configured = _configuredApiBaseUrl.trim();
  if (configured.isNotEmpty) {
    return configured.replaceFirst(RegExp(r'/$'), '');
  }
  if (kIsWeb && (Uri.base.scheme == 'http' || Uri.base.scheme == 'https')) {
    return Uri.base.origin.replaceFirst(RegExp(r'/$'), '');
  }
  return _localApiBaseUrl;
}

/// Where the employee ID-number key is kept (PiiVault, doc 18). The login
/// Keychain, not the "data protection" one the plugin defaults to: that one
/// needs a keychain-access-groups entitlement this app does not carry, and
/// without it every read fails (-34018). integration_test/keychain_test.dart
/// checks it in the real, sandboxed app.
const FlutterSecureStorage paperSecureStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(usesDataProtectionKeychain: false),
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PiiVault.instance.configureKeyStore(
    read: (key) => paperSecureStorage.read(key: key),
    write: (key, value) => paperSecureStorage.write(key: key, value: value),
  );
  // Every quit asks first (and only once at a time) — see QuitGuard.
  QuitGuard.install();
  // Android only: the notification a tap opened the app from, and the
  // background check for late steps (doc 22 S4).
  await PhoneAlerts.setUp();

  // Read before the first frame: every list row checks it, and a row built
  // before the setting loaded would allocate an animation controller it will
  // never use.
  await AppPerformance.load();

  // The saved Light/Dark/System choice, before the first frame so the app
  // never opens in the wrong colours. PAPER_THEME (developer builds) wins.
  await _appThemeMode.restore(override: _themeOverride);

  const clientId = String.fromEnvironment('CLIENT_ID', defaultValue: 'default');
  await ConfigService.instance.init(
    _resolveApiBaseUrl(),
    clientId,
    isDemoMode: _isDemoMode,
  );
  // What kind of factory this server is for (doc 19), as it last said, so
  // the first screen is already the right one. Every sign-in says again.
  if (!_isDemoMode) {
    await WorkspaceStore.instance.open(_resolveApiBaseUrl());
  }

  // What runs where, for the log and for Sentry: "paper@1.0.123+123".
  String version = 'unknown';
  try {
    final info = await PackageInfo.fromPlatform();
    version = '${info.version}+${info.buildNumber}';
  } catch (_) {}
  await DiagnosticsLog.instance.start(version: version);
  // The pipeline builder writes keys it has no action for here, so a key
  // that does nothing on a client's Windows PC can be read from paper.log.
  AppFlowHooks.diagnostic ??= DiagnosticsLog.instance.write;

  await SentryFlutter.init(
    (options) {
      // The paper-desktop project (2026-11-25). Every client build until now
      // was made with this empty, so Sentry was off and a client's crashes and
      // hangs went nowhere. A DSN is a public client key, so it ships in the
      // app; PAPER_SENTRY_DSN still overrides it. Debug runs (a developer's
      // `flutter run`) send nothing.
      const fromBuild = String.fromEnvironment('PAPER_SENTRY_DSN');
      options.dsn = !kReleaseMode && !kProfileMode
          ? ''
          : (fromBuild.isNotEmpty ? fromBuild : _sentryDsn);
      options.release = 'paper@$version';
      options.environment = clientId;
      // A UI thread blocked 2 s or more is reported as an App Hang (macOS and
      // iOS) — the "hangs his PC" case.
      options.enableAppHangTracking = true;
      options.appHangTimeoutInterval = const Duration(seconds: 2);
      // Replay records the screen: not on a desktop, where it is unsupported
      // and was already cut back for the CPU it cost.
      options.experimental.replay.sessionSampleRate = 0;
      options.experimental.replay.onErrorSampleRate = 0;
      options.tracesSampleRate = 0.05;
      options.sendDefaultPii = false;
      // print/debugPrint become breadcrumbs; none may carry a login token.
      options.beforeBreadcrumb = (crumb, hint) {
        if (crumb == null) return null;
        final message = crumb.message ?? '';
        if (message.contains('Bearer ') || message.startsWith('DC API')) {
          return crumb.copyWith(message: _scrubToken(message));
        }
        return crumb;
      };
      // The local log rides along with every report, so one Sentry issue shows
      // the memory and stalls that led up to it.
      final logPath = DiagnosticsLog.instance.path;
      if (logPath != null) {
        options.addEventProcessor(_LogAttachmentProcessor(logPath));
      }
    },
    appRunner: () {
      _logUncaughtErrors();
      // `--dart-define=PAPER_SENTRY_SELFTEST=true` sends one message at start,
      // to prove a build reaches Sentry before it goes to a client.
      if (const bool.fromEnvironment('PAPER_SENTRY_SELFTEST')) {
        unawaited(
          Sentry.captureMessage('Sentry self-test from paper@$version'),
        );
        DiagnosticsLog.instance.write('SELFTEST', 'sent to Sentry');
      }
      // The Windows demo starts its own server first (doc 19); every other
      // build goes straight in.
      runApp(
        BundledServer.wanted
            ? BundledServerGate(baseUrl: _apiBaseUrl, child: const MyApp())
            : const MyApp(),
      );
      // New Mac builds from this server (Sparkle). Release builds only: a
      // developer's `flutter run` never replaces itself.
      if (kReleaseMode && !_isDemoMode) {
        unawaited(MacUpdates.instance.start(_apiBaseUrl));
      }
    },
  );
}

/// The paper-desktop project's client key.
const String _sentryDsn =
    'https://0c485235dd3c51a389ed174ecf33f727@o4512486360023040.ingest.de.sentry.io/4512488768340048';

String _scrubToken(String text) =>
    text.replaceAll(RegExp(r'Bearer [A-Za-z0-9._\-]+'), 'Bearer <hidden>');

/// Every uncaught error also goes into the local log, then on to whatever
/// was handling it (Sentry's handlers are installed by now).
void _logUncaughtErrors() {
  final previousFlutter = FlutterError.onError;
  FlutterError.onError = (details) {
    DiagnosticsLog.instance.error(
      details.exception,
      details.stack,
      where: details.library ?? 'flutter',
    );
    previousFlutter?.call(details);
  };
  final dispatcher = PlatformDispatcher.instance;
  final previousPlatform = dispatcher.onError;
  dispatcher.onError = (error, stack) {
    DiagnosticsLog.instance.error(error, stack, where: 'platform');
    return previousPlatform?.call(error, stack) ?? false;
  };
}

/// Attaches the tail of the local log to each event going to Sentry.
class _LogAttachmentProcessor implements EventProcessor {
  _LogAttachmentProcessor(this.path);

  final String path;

  @override
  SentryEvent? apply(SentryEvent event, Hint hint) {
    try {
      final file = File(path);
      if (file.existsSync()) {
        final bytes = file.readAsBytesSync();
        // The last 256 KB: what led up to it, not the whole history.
        final tail = bytes.length > 262144
            ? bytes.sublist(bytes.length - 262144)
            : bytes;
        hint.attachments.add(
          SentryAttachment.fromUint8List(
            tail,
            'paper.log',
            contentType: 'text/plain',
          ),
        );
      }
    } catch (_) {}
    return event;
  }
}

class _RealtimeSocketConnector extends StatefulWidget {
  const _RealtimeSocketConnector({required this.child});

  final Widget child;

  @override
  State<_RealtimeSocketConnector> createState() =>
      _RealtimeSocketConnectorState();
}

class _RealtimeSocketConnectorState extends State<_RealtimeSocketConnector>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SocketService.instance.on('unauthorized', _handleUnauthorized);
    // A super admin changing the workspace type reaches this computer live;
    // after the stream was down it is asked for again.
    if (!_isDemoMode) {
      WorkspaceStore.instance.follow(
        SocketService.instance,
        refresh: () async {
          if (!mounted) return;
          await context.read<AuthProvider>().refreshWorkspaceType();
        },
      );
    }
  }

  @override
  void dispose() {
    WorkspaceStore.instance.unfollow();
    SocketService.instance.off('unauthorized', _handleUnauthorized);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _handleUnauthorized(dynamic _) {
    if (mounted) {
      final auth = context.read<AuthProvider>();
      if (auth.isAuthenticated && !_isDemoMode) {
        auth.logout();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    DiagnosticsLog.instance.write('LIFE', state.name);
    if (state == AppLifecycleState.resumed) {
      SocketService.instance.requestResync();
    }
  }

  /// Who Sentry and the local log last heard is signed in.
  int? _reportedUserId;

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    SocketService.instance.init(_apiBaseUrl, token: auth.token);
    // Reports say whose machine they came from: the account's id and role,
    // never a name or email.
    final user = auth.user;
    if (user?.id != _reportedUserId) {
      _reportedUserId = user?.id;
      DiagnosticsLog.instance.write(
        'USER',
        user == null
            ? 'signed out'
            : 'signed in id=${user.id} role=${user.role}',
      );
      Sentry.configureScope(
        (scope) => scope.setUser(
          user == null
              ? null
              : SentryUser(id: '${user.id}', data: {'role': user.role}),
        ),
      );
    }
    return widget.child;
  }
}

class MyApp extends StatelessWidget {
  const MyApp({
    super.key,
    this.authProvider,
    this.inventoryRepository,
    this.groupRepository,
    this.unitRepository,
    this.clientRepository,
    this.deliveryChallanRepository,
    this.vendorRepository,
    this.itemRepository,
    this.orderRepository,
    this.pipelineRunRepository,
    this.machineRepository,
    this.dieRepository,
    this.departmentsRepository,
    this.demoModeOverride,
    this.themeMode,
  });

  final AuthProvider? authProvider;
  final InventoryRepository? inventoryRepository;
  final GroupRepository? groupRepository;
  final UnitRepository? unitRepository;
  final ClientRepository? clientRepository;
  final DeliveryChallanRepository? deliveryChallanRepository;
  final VendorRepository? vendorRepository;
  final ItemRepository? itemRepository;
  final OrderRepository? orderRepository;
  final PipelineRunRepository? pipelineRunRepository;
  final MachineRepository? machineRepository;
  final DieRepository? dieRepository;
  final DepartmentsRepository? departmentsRepository;
  final bool? demoModeOverride;
  final PaperThemeMode? themeMode;

  bool get _effectiveDemoMode => demoModeOverride ?? _isDemoMode;

  /// The app theme from the live palette: rebuilt whenever [PaperThemeMode]
  /// swaps it, so Material's own widgets turn dark with ours.
  static ThemeData _paperTheme(Brightness brightness) {
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: ColorScheme.fromSeed(
        seedColor: SoftErpTheme.accent,
        brightness: brightness,
      ),
      scaffoldBackgroundColor: SoftErpTheme.canvas,
      fontFamily: 'Segoe UI',
      textTheme: const TextTheme(
        titleLarge: TextStyle(fontSize: 22, fontWeight: FontWeight.w500),
        bodyLarge: TextStyle(fontSize: 16),
        bodyMedium: TextStyle(fontSize: 14),
        bodySmall: TextStyle(fontSize: 12),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: SoftErpTheme.inputFill,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          borderSide: BorderSide(color: SoftErpTheme.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          borderSide: BorderSide(color: SoftErpTheme.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          borderSide: BorderSide(color: SoftErpTheme.accent, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          borderSide: BorderSide(color: SoftErpTheme.dangerBg),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          borderSide: BorderSide(color: SoftErpTheme.dangerText, width: 1.5),
        ),
        labelStyle: TextStyle(
          color: SoftErpTheme.textSecondary,
          fontWeight: FontWeight.w500,
          fontSize: 14,
        ),
        hintStyle: TextStyle(color: SoftErpTheme.textSecondary, fontSize: 14),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: SoftErpTheme.cardSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: SoftErpTheme.border),
        ),
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w800,
          color: SoftErpTheme.textPrimary,
          fontFamily: 'Segoe UI',
        ),
        contentTextStyle: TextStyle(
          fontSize: 14,
          color: SoftErpTheme.textSecondary,
          fontFamily: 'Segoe UI',
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 1,
          shadowColor: const Color(0x146A74B8),
          backgroundColor: SoftErpTheme.accent,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
            side: BorderSide(color: SoftErpTheme.accentDark),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            fontFamily: 'Segoe UI',
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: SoftErpTheme.accentInk,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          ),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            fontFamily: 'Segoe UI',
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: SoftErpTheme.textPrimary,
          side: BorderSide(color: SoftErpTheme.border),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            fontFamily: 'Segoe UI',
          ),
        ),
      ),
      // Without this a FilledButton fell back to Material 3's pill at 40 high,
      // so a dialog's confirm never matched the buttons beside it.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(SoftErpTheme.radiusControl),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            fontFamily: 'Segoe UI',
          ),
        ),
      ),
    );
    return base.copyWith(
      textTheme: base.textTheme.apply(
        bodyColor: SoftErpTheme.textPrimary,
        displayColor: SoftErpTheme.textPrimary,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mode = themeMode ?? _appThemeMode;
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<PaperThemeMode>.value(value: mode),
        if (authProvider != null)
          ChangeNotifierProvider<AuthProvider>.value(value: authProvider!)
        else
          ChangeNotifierProvider<AuthProvider>(
            create: (_) {
              final provider = AuthProvider(
                baseUrl: _apiBaseUrl,
                demoMode: _effectiveDemoMode,
                // The sign-in answer says the workspace type; applied before
                // anyone is shown as signed in, so the shell is built once,
                // in the right layout.
                onWorkspace: _effectiveDemoMode
                    ? null
                    : WorkspaceStore.instance.apply,
              )..initialize();
              if (_autoLoginEnabled && !_effectiveDemoMode) {
                provider.login(
                  email: _autoLoginEmail,
                  password: _autoLoginPassword,
                );
              }
              return provider;
            },
          ),
        Provider<InventoryRepository>(
          create: (context) =>
              inventoryRepository ??
              _buildInventoryRepository(context.read<AuthProvider>()),
        ),
        Provider<MaterialRepository>(
          create: (context) =>
              _buildMaterialRepository(context.read<AuthProvider>()),
        ),
        Provider<UnitRepository>(
          create: (context) =>
              unitRepository ??
              _buildUnitRepository(context.read<AuthProvider>()),
        ),
        Provider<GroupRepository>(
          create: (context) =>
              groupRepository ??
              _buildGroupRepository(context.read<AuthProvider>()),
        ),
        Provider<ClientRepository>(
          create: (context) =>
              clientRepository ??
              _buildClientRepository(context.read<AuthProvider>()),
        ),
        Provider<SubContractorRepository>(
          create: (context) =>
              _buildSubContractorRepository(context.read<AuthProvider>()),
        ),
        Provider<VendorRepository>(
          create: (context) =>
              vendorRepository ??
              _buildVendorRepository(context.read<AuthProvider>()),
        ),
        Provider<ItemRepository>(
          create: (context) =>
              itemRepository ??
              _buildItemRepository(context.read<AuthProvider>()),
        ),
        Provider<OrderRepository>(
          create: (context) =>
              orderRepository ??
              _buildOrderRepository(context.read<AuthProvider>()),
        ),
        Provider<QuoteRepository>(
          create: (context) =>
              _buildQuoteRepository(context.read<AuthProvider>()),
        ),
        Provider<WorkOrderRepository>(
          create: (context) =>
              _buildWorkOrderRepository(context.read<AuthProvider>()),
        ),
        Provider<ChallanRepository>(
          create: (context) =>
              deliveryChallanRepository ??
              _buildDeliveryChallanRepository(context.read<AuthProvider>()),
        ),
        Provider<PipelineRunRepository>(
          create: (context) =>
              pipelineRunRepository ??
              _buildPipelineRunRepository(context.read<AuthProvider>()),
        ),
        Provider<SearchRepository>(
          create: (context) =>
              _buildSearchRepository(context.read<AuthProvider>()),
        ),
        // What the Sync Health pane reads (core_erp features/sync_health).
        Provider<SyncHealthProbe>(
          create: (context) => SyncHealthProbe(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            appVersion: () async {
              final info = await PackageInfo.fromPlatform();
              return '${info.version}+${info.buildNumber}';
            },
            localCursor: ReplicaSession.instance.cursor,
            lastSyncedAt: () => ReplicaSession.instance.lastSyncedAt.value,
            lastRebuild: ReplicaSession.instance.lastRebuild,
            pendingTables: ReplicaSession.instance.pendingTables,
            outbox: () => OutboxSession.instance.engine,
          ),
        ),
        Provider<ProductionRepository>(
          create: (_) => SqliteProductionRepository(),
        ),
        Provider<JobsRepository>(
          create: (context) => _buildJobsRepository(context.read<AuthProvider>()),
        ),
        Provider<MachineRepository>(
          create: (context) =>
              machineRepository ??
              _buildMachineRepository(context.read<AuthProvider>()),
        ),
        Provider<DieRepository>(
          create: (context) =>
              dieRepository ??
              _buildDieRepository(context.read<AuthProvider>()),
        ),
        Provider<DepartmentsRepository>(
          create: (context) =>
              departmentsRepository ??
              _buildDepartmentsRepository(context.read<AuthProvider>()),
        ),
        Provider<ActionCenterRepository>(
          create: (context) => ActionCenterRepository(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            useMockResponses: _effectiveDemoMode,
          ),
        ),
        ChangeNotifierProvider(create: (_) => PreferencesProvider()),
        ChangeNotifierProvider(create: (_) => NavigationProvider()),
        Provider<AppNavigation>(
          create: (context) =>
              AppNavigationWrapper(context.read<NavigationProvider>()),
        ),
        ChangeNotifierProvider(create: (_) => ChallanEditorCommandProvider()),
        ChangeNotifierProvider(create: (_) => InventoryCreateCommandProvider()),
        ChangeNotifierProxyProvider<OrderRepository, OrdersProvider>(
          create: (context) =>
              OrdersProvider(repository: context.read<OrderRepository>()),
          update: (context, repository, previous) =>
              previous ?? OrdersProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<QuoteRepository, QuotesProvider>(
          create: (context) =>
              QuotesProvider(repository: context.read<QuoteRepository>()),
          update: (context, repository, previous) =>
              previous ?? QuotesProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<WorkOrderRepository, WorkOrdersProvider>(
          create: (context) =>
              WorkOrdersProvider(repository: context.read<WorkOrderRepository>()),
          update: (context, repository, previous) =>
              previous ?? WorkOrdersProvider(repository: repository),
        ),
        // Pieces waiting too long at a step (doc 22 S3): made, and read, only
        // when the bell is shown to a super admin.
        ChangeNotifierProvider<PipelineAlertsProvider>(
          create: (context) => PipelineAlertsProvider(
            service: PipelineAlertsService(
              client: _authClient(context.read<AuthProvider>()),
              baseUrl: _apiBaseUrl,
              useMockResponses: _effectiveDemoMode,
            ),
            socket: SocketService.instance,
          ),
        ),
        ChangeNotifierProxyProvider<InventoryRepository, InventoryProvider>(
          create: (context) => InventoryProvider(
            repository: context.read<InventoryRepository>(),
          ),
          update: (context, repository, previous) =>
              previous ?? InventoryProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<MaterialRepository, MaterialsProvider>(
          create: (context) =>
              MaterialsProvider(repository: context.read<MaterialRepository>()),
          update: (context, repository, previous) =>
              previous ?? MaterialsProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<UnitRepository, UnitsProvider>(
          create: (context) =>
              UnitsProvider(repository: context.read<UnitRepository>()),
          update: (context, repository, previous) =>
              previous ?? UnitsProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<GroupRepository, GroupsProvider>(
          create: (context) =>
              GroupsProvider(repository: context.read<GroupRepository>()),
          update: (context, repository, previous) =>
              previous ?? GroupsProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<ClientRepository, ClientsProvider>(
          create: (context) =>
              ClientsProvider(repository: context.read<ClientRepository>()),
          update: (context, repository, previous) =>
              previous ?? ClientsProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<
          SubContractorRepository,
          SubContractorsProvider
        >(
          create: (context) => SubContractorsProvider(
            repository: context.read<SubContractorRepository>(),
          ),
          update: (context, repository, previous) =>
              previous ?? SubContractorsProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<VendorRepository, VendorsProvider>(
          create: (context) =>
              VendorsProvider(repository: context.read<VendorRepository>()),
          update: (context, repository, previous) =>
              previous ?? VendorsProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<ItemRepository, ItemsProvider>(
          create: (context) =>
              ItemsProvider(repository: context.read<ItemRepository>()),
          update: (context, repository, previous) =>
              previous ?? ItemsProvider(repository: repository),
        ),
        Provider<ItemLinkOptionsService>(
          create: (context) => ItemLinkOptionsService(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            useMockResponses: _effectiveDemoMode,
          ),
        ),
        // A master's variation tree (/api/variations): the die editor's
        // Variations section, and whatever master grows one next.
        Provider<VariationTreeService>(
          create: (context) => VariationTreeService(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            useMockResponses: _effectiveDemoMode,
          ),
        ),
        // A part's process route (/api/items/:id/routes) and the factory's
        // stage master. Separate from the pipeline designer: a route is a flat
        // ordered list of stages belonging to a part, a pipeline is a node
        // graph for a production run.
        Provider<ProcessRouteService>(
          create: (context) {
            final store = LocalProcessRouteStore(
              replica: () async => LocalDatabaseHelper.instance.database,
              isHydrated: () => _replicaSync?.isHydrated ?? false,
            );
            return ProcessRouteService(
              client: _authClient(context.read<AuthProvider>()),
              baseUrl: _apiBaseUrl,
              useMockResponses: _effectiveDemoMode,
              // A part's route opens from this computer's copy (doc 18).
              localRoutes: (partId) async {
                final items = context.read<ItemRepository>();
                return items is LocalFirstItemRepository
                    ? items.localRoutes(partId)
                    : null;
              },
              // ...and is saved there, sent by the queue.
              recordRoutes: (partId, path, body, routes) async {
                final items = context.read<ItemRepository>();
                return items is LocalFirstItemRepository &&
                    await items.recordRoutes(partId, path, body, routes);
              },
              localStages: store.stages,
              recordStageCreate: store.createStage,
              recordStageRetire: store.retireStage,
              localStandingRoutes: store.standingRoutes,
            );
          },
        ),
        // The units master read as FAMILIES with integer ladders
        // (/api/units/families). Nothing in Dart could build a populated
        // UnitFamily before this, so anything needing to know a gross is 144
        // had to write 144 down — the thing invariant I2 exists to stop.
        Provider<UnitFamilyService>(
          create: (context) => UnitFamilyService(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            useMockResponses: _effectiveDemoMode,
          ),
        ),
        // The link graph between masters (/api/links): what the creation
        // window's columns read, and what records a link from one of them.
        Provider<EntityLinkService>(
          create: (context) => EntityLinkService(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            useMockResponses: _effectiveDemoMode,
          ),
        ),
        // Upload intents hit /api/upload/generic, which is behind auth like
        // every other endpoint — the file pickers must not build their own
        // unauthenticated client.
        Provider<GenericAssetService>(
          create: (context) => GenericAssetService(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            useMockResponses: _effectiveDemoMode,
          ),
        ),
        // Photos of parts, dies, machines, companies and people, kept as
        // object keys and signed when shown — the item sheet's thumbnails.
        ChangeNotifierProvider<EntityPhotosProvider>(
          create: (context) => EntityPhotosProvider(
            repository: EntityPhotoRepository(
              baseUrl: _apiBaseUrl,
              client: _authClient(context.read<AuthProvider>()),
              useMockResponses: _effectiveDemoMode,
            ),
          ),
        ),
        // A client's or contractor's documents — named files of any kind,
        // kept beside its photos in the same store.
        ChangeNotifierProvider<CompanyDocumentsProvider>(
          create: (context) => CompanyDocumentsProvider(
            repository: CompanyDocumentRepository(
              baseUrl: _apiBaseUrl,
              client: _authClient(context.read<AuthProvider>()),
              useMockResponses: _effectiveDemoMode,
            ),
          ),
        ),
        // Photos sent to this person's phone from a photo slot. Read again on
        // sign-in, so a slot whose job is still on the phone says so after a
        // restart; kept current after that by photo_requests_changed.
        ChangeNotifierProxyProvider<AuthProvider, PhotoRequestsProvider>(
          create: (context) => PhotoRequestsProvider(
            repository: PhotoRequestRepository(
              baseUrl: _apiBaseUrl,
              client: _authClient(context.read<AuthProvider>()),
              useMockResponses: _effectiveDemoMode,
            ),
          ),
          update: (context, auth, previous) {
            if (auth.isAuthenticated) unawaited(previous!.refresh());
            return previous!;
          },
        ),
        ChangeNotifierProvider<ItemFormSectionsProvider>(
          create: (context) => ItemFormSectionsProvider(
            service: UserPreferencesService(
              client: _authClient(context.read<AuthProvider>()),
              baseUrl: _apiBaseUrl,
              useMockResponses: _effectiveDemoMode,
            ),
          ),
        ),
        ChangeNotifierProxyProvider<ChallanRepository, ChallanProvider>(
          create: (context) =>
              ChallanProvider(repository: context.read<ChallanRepository>()),
          update: (context, repository, previous) =>
              previous ?? ChallanProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<MachineRepository, MachinesProvider>(
          create: (context) =>
              MachinesProvider(repository: context.read<MachineRepository>()),
          update: (context, repository, previous) =>
              previous ?? MachinesProvider(repository: repository),
        ),
        // The die maker master, behind a die's "made by". Registered above the
        // Navigator so the die sheet on a pushed route can read it.
        Provider<DieMakerRepository>(
          create: (context) {
            final remote = ApiDieMakerRepository(
              client: _authClient(context.read<AuthProvider>()),
              baseUrl: _apiBaseUrl,
              useMockResponses: _effectiveDemoMode,
            );
            if (_effectiveDemoMode) return remote;
            return LocalFirstDieMakerRepository(
              remote: remote,
              replica: () async => LocalDatabaseHelper.instance.database,
              isHydrated: () => _replicaSync?.isHydrated ?? false,
            );
          },
        ),
        ChangeNotifierProxyProvider<DieMakerRepository, DieMakersProvider>(
          create: (context) =>
              DieMakersProvider(repository: context.read<DieMakerRepository>()),
          update: (context, repository, previous) =>
              previous ?? DieMakersProvider(repository: repository),
        ),
        // The item sheet's own property columns (061), shared by every
        // window; above the Navigator so the pushed sheet can read them.
        Provider<SheetPropertyRepository>(
          create: (context) {
            final remote = ApiSheetPropertyRepository(
              client: _authClient(context.read<AuthProvider>()),
              baseUrl: _apiBaseUrl,
              useMockResponses: _effectiveDemoMode,
            );
            if (_effectiveDemoMode) return remote;
            // From this computer's copy, saved here and queued (doc 18).
            return LocalFirstSheetPropertyRepository(
              remote: remote,
              reader: ReplicaReader(
                replica: () async => LocalDatabaseHelper.instance.database,
                isHydrated: () => _replicaSync?.isHydrated ?? false,
              ),
            );
          },
        ),
        // Raw Materials › Rivets: the rivet form's server calls.
        Provider<RivetRepository>(
          create: (context) => ApiRivetRepository(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            useMockResponses: _effectiveDemoMode,
          ),
        ),
        // Raw Materials › Springs: the spring form's.
        Provider<SpringRepository>(
          create: (context) => ApiSpringRepository(
            client: _authClient(context.read<AuthProvider>()),
            baseUrl: _apiBaseUrl,
            useMockResponses: _effectiveDemoMode,
          ),
        ),
        ChangeNotifierProxyProvider<
          SheetPropertyRepository,
          SheetPropertiesProvider
        >(
          create: (context) => SheetPropertiesProvider(
            repository: context.read<SheetPropertyRepository>(),
          ),
          update: (context, repository, previous) =>
              previous ?? SheetPropertiesProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<DieRepository, DiesProvider>(
          create: (context) =>
              DiesProvider(repository: context.read<DieRepository>()),
          update: (context, repository, previous) =>
              previous ?? DiesProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<
          ActionCenterRepository,
          ActionCenterProvider
        >(
          create: (context) => ActionCenterProvider(
            repository: context.read<ActionCenterRepository>(),
          ),
          update: (context, repository, previous) =>
              previous ?? ActionCenterProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<DepartmentsRepository, DepartmentsProvider>(
          create: (context) => DepartmentsProvider(
            repository: context.read<DepartmentsRepository>(),
            replicaChanges: ReplicaSession.instance.changedTables,
          ),
          update: (context, repository, previous) =>
              previous ??
              DepartmentsProvider(
                repository: repository,
                replicaChanges: ReplicaSession.instance.changedTables,
              ),
        ),
        ChangeNotifierProxyProvider<SearchRepository, SearchProvider>(
          create: (context) =>
              SearchProvider(repository: context.read<SearchRepository>()),
          update: (context, repository, previous) =>
              previous ?? SearchProvider(repository: repository),
        ),
        ChangeNotifierProxyProvider<JobsRepository, JobsProvider>(
          create: (context) =>
              JobsProvider(repository: context.read<JobsRepository>()),
          update: (_, repository, previous) =>
              previous ?? JobsProvider(repository: repository),
        ),
        ChangeNotifierProvider(create: (_) => TelemetryProvider()),
        ChangeNotifierProvider(create: (_) => ProductionProvider.seeded()),
        ChangeNotifierProvider(create: (_) => BatchFlowProvider()),
        ChangeNotifierProxyProvider<
          PipelineRunRepository,
          ProductionRunProvider
        >(
          create: (context) => ProductionRunProvider(),
          update: (context, repo, previous) {
            return previous ??
                ProductionRunProvider(
                  bufferCommitter: (commit) async {
                    if (commit.stageId.isEmpty) return;

                    NodeRunStatus nodeStatus;
                    switch (commit.state) {
                      case ProductionState.running:
                      case ProductionState.paused:
                        nodeStatus = NodeRunStatus.active;
                        break;
                      case ProductionState.completed:
                        nodeStatus = NodeRunStatus.done;
                        break;
                      default:
                        nodeStatus = NodeRunStatus.pending;
                    }

                    await repo.updateNodeStatus(
                      runId: commit.runId,
                      nodeId: commit.stageId,
                      status: nodeStatus,
                      batchQuantity: commit.goodYield,
                    );
                  },
                );
          },
        ),
      ],
      child: _RealtimeSocketConnector(
        child: ListenableBuilder(
          listenable: mode,
          builder: (context, _) => MaterialApp(
            navigatorKey: appNavigatorKey,
            title: 'Paper',
            debugShowCheckedModeBanner: false,
            theme: _paperTheme(mode.brightness),
            builder: (context, child) {
              final app = child ?? const SizedBox();
              // Debug only: the tool reads the element behind a pointer out of
              // RenderObject.debugCreator, which a release build does not fill
              // in. Gated here rather than inside, so release does not even
              // carry the widget.
              if (!kDebugMode) return app;
              // The sink posts to the backend, which owns the file: this app is
              // sandboxed on macOS and cannot write anywhere findable itself.
              return MarkTool(
                sink: MarkSink(
                  baseUrl: _apiBaseUrl,
                  client: _authClient(context.read<AuthProvider>()),
                ),
                child: app,
              );
            },
            onGenerateRoute: (settings) {
              if (settings.name != null &&
                  settings.name!.startsWith('/freelancer-portal')) {
                final uri = Uri.parse(settings.name!);
                final token = uri.queryParameters['token'] ?? '';
                return MaterialPageRoute(
                  settings: settings,
                  builder: (_) => FreelancerPortalScreen(
                    token: token,
                    apiBaseUrl: _apiBaseUrl,
                  ),
                );
              }
              return null;
            },
            home: _AuthGate(isDemoMode: _effectiveDemoMode),
          ),
        ),
      ),
    );
  }

  AuthenticatedHttpClient _authClient(AuthProvider auth) {
    return AuthenticatedHttpClient(
      tokenResolver: () => auth.token,
      onUnauthorized: () {
        if (auth.isAuthenticated && !_effectiveDemoMode) {
          auth.logout();
        }
      },
      // One line that covers every write in the app. This factory is called
      // about twenty-five times — once per repository — so resolving the
      // sitting here is what saves threading it through all of them.
      sittingResolver: () => SittingScope.current,
      // Conditional requests, so unchanged data costs a header instead of a
      // payload. The server has issued ETags on its high-volume reads all
      // along; nothing was sending them back.
      inner: _httpCache,
    );
  }

  InventoryRepository _buildInventoryRepository(AuthProvider auth) {
    final remote = ApiInventoryRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // The largest of the four requests InventoryProvider re-issues on every
    // challan write anywhere in the workspace.
    return LocalFirstInventoryRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      outbox: () => OutboxSession.instance.engine,
    );
  }

  MaterialRepository _buildMaterialRepository(AuthProvider auth) {
    return MaterialRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
  }

  UnitRepository _buildUnitRepository(AuthProvider auth) {
    final remote = ApiUnitRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // Replicated already; now read from the replica too (stage 2e step 6).
    return LocalFirstUnitRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
    );
  }

  GroupRepository _buildGroupRepository(AuthProvider auth) {
    final remote = ApiGroupRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // Replicated already; now read from the replica too (stage 2e step 6).
    return LocalFirstGroupRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
    );
  }

  ClientRepository _buildClientRepository(AuthProvider auth) {
    final remote = ApiClientRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // Replicated already; now read from the replica too (stage 2e step 6).
    return LocalFirstClientRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
    );
  }

  SubContractorRepository _buildSubContractorRepository(
    AuthProvider authProvider,
  ) {
    final remote = ApiSubContractorRepository(
      client: _authClient(authProvider),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    return LocalFirstSubContractorRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
    );
  }

  VendorRepository _buildVendorRepository(AuthProvider auth) {
    final remote = ApiVendorRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // Replicated already; now read from the replica too (stage 2e step 6).
    return LocalFirstVendorRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      fromJson: remote.vendorFromJson,
    );
  }

  ItemRepository _buildItemRepository(AuthProvider auth) {
    final remote = ApiItemRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    // Demo mode serves canned responses with no server behind them, so there is
    // nothing to replicate and nothing to sync from.
    if (_effectiveDemoMode) return remote;

    // Reads come off the local replica; everything else still goes over the
    // wire. A decorator rather than a replacement, so removing this line puts
    // the app back exactly as it was.
    return LocalFirstItemRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
    );
  }

  OrderRepository _buildOrderRepository(AuthProvider auth) {
    final remote = ApiOrderRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // Only the unfiltered list is answered locally; a narrowed request goes to
    // the server, whose search runs across eight columns and must not be
    // reimplemented here.
    return LocalFirstOrderRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      outbox: () => OutboxSession.instance.engine,
    );
  }

  QuoteRepository _buildQuoteRepository(AuthProvider auth) {
    final remote = ApiQuoteRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    return LocalFirstQuoteRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      outbox: () => OutboxSession.instance.engine,
    );
  }

  WorkOrderRepository _buildWorkOrderRepository(AuthProvider auth) {
    final remote = ApiWorkOrderRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    return LocalFirstWorkOrderRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      outbox: () => OutboxSession.instance.engine,
    );
  }

  ChallanRepository _buildDeliveryChallanRepository(AuthProvider auth) {
    final remote = ApiChallanRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // The list only. The replica holds the summary shape — no nested lines —
    // so detail always goes to the server.
    return LocalFirstChallanRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      // Challans made without a connection are kept and sent later.
      outbox: () => OutboxSession.instance.engine,
      // Offline, "mine only" is answered from the copy (B53).
      currentUserId: () => auth.user?.id,
    );
  }

  JobsRepository _buildJobsRepository(AuthProvider auth) {
    final remote = JobsRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
    );
    if (_effectiveDemoMode) return remote;
    return LocalFirstJobsRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      outbox: () => OutboxSession.instance.engine,
    );
  }

  PipelineRunRepository _buildPipelineRunRepository(AuthProvider auth) {
    if (_effectiveDemoMode) {
      return SqlitePipelineRunRepository();
    }
    final remote = ApiPipelineRunRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
    );
    return LocalFirstPipelineRunRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      outbox: () => OutboxSession.instance.engine,
    );
  }

  MachineRepository _buildMachineRepository(AuthProvider auth) {
    final remote = ApiMachineRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // Replicated already; now read from the replica too (stage 2e step 6).
    return LocalFirstMachineRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      fromJson: remote.machineFromJson,
      toJson: remote.machineToJson,
    );
  }

  DieRepository _buildDieRepository(AuthProvider auth) {
    final remote = ApiDieRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      useMockResponses: _effectiveDemoMode,
    );
    if (_effectiveDemoMode) return remote;
    // Replicated already; now read from the replica too (stage 2e step 6).
    return LocalFirstDieRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
      fromJson: remote.dieFromJson,
      toJson: remote.dieToJson,
    );
  }

  DepartmentsRepository _buildDepartmentsRepository(AuthProvider auth) {
    if (_effectiveDemoMode) {
      return DepartmentsRepository(
        client: _authClient(auth),
        baseUrl: _apiBaseUrl,
        useMockResponses: true,
      );
    }
    // The departments list off the replica; employees are not replicated and
    // still come from the server.
    return LocalFirstDepartmentsRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
    );
  }

  SearchRepository _buildSearchRepository(AuthProvider auth) {
    final remote = ApiSearchRepository(
      client: _authClient(auth),
      baseUrl: _apiBaseUrl,
    );
    if (_effectiveDemoMode) return remote;
    // The lookup answers from this computer's copy: with no connection, and
    // for records saved here that the server does not have yet.
    return LocalFirstSearchRepository(
      remote: remote,
      replica: () async => LocalDatabaseHelper.instance.database,
      isHydrated: () => _replicaSync?.isHydrated ?? false,
    );
  }
}

class _AuthGate extends StatefulWidget {
  final bool isDemoMode;
  const _AuthGate({super.key, this.isDemoMode = false});

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  String? _lastRefreshToken;

  /// The workspace-type tables the replica was last started with.
  Set<String> _replicaExtras = const <String>{};

  @override
  void initState() {
    super.initState();
    WorkspaceStore.instance.addListener(_onWorkspaceChanged);
  }

  @override
  void dispose() {
    WorkspaceStore.instance.removeListener(_onWorkspaceChanged);
    super.dispose();
  }

  /// The workspace type changed while signed in. If the new type keeps other
  /// tables, the replica starts over on the same copy: it begins holding
  /// those and fills them alone, and leaves every other table and the cursor
  /// as they are.
  void _onWorkspaceChanged() {
    if (!mounted || widget.isDemoMode || _lastRefreshToken == null) return;
    final extras = WorkspaceStore.instance.profile.replicaTables;
    if (setEquals(extras, _replicaExtras)) return;
    _replicaExtras = extras;
    final auth = context.read<AuthProvider>();
    final identity = auth.user;
    unawaited(
      startReplicaSync(
        client: AuthenticatedHttpClient(
          tokenResolver: () => auth.token,
          inner: _httpCache,
        ),
        namespace: workspaceNamespace(
          baseUrl: _apiBaseUrl,
          user: '${identity?.id ?? identity?.email ?? 'anonymous'}',
        ),
      ),
    );
  }

  void _refreshAfterAuthentication(String token) {
    if (_lastRefreshToken == token) {
      return;
    }
    _lastRefreshToken = token;
    // Point the response cache at this user's own copies before anything is
    // fetched. Namespaced rather than cleared, because a launch begins with a
    // sign-in and clearing here would empty the cache at exactly the moment it
    // is worth having.
    final auth = context.read<AuthProvider>();
    final identity = auth.user;
    // This server's and this user's: a user id alone is shared by every server.
    final namespace = workspaceNamespace(
      baseUrl: _apiBaseUrl,
      user: '${identity?.id ?? identity?.email ?? 'anonymous'}',
    );
    _httpCache.namespace = namespace;
    // Raw material per die, kept here a month so a slow open still shows it.
    DieRawPlanLocalStore.instance.namespace = widget.isDemoMode
        ? null
        : namespace;
    // Opened before the providers load, so a warm replica answers their first
    // read instead of the network.
    if (!widget.isDemoMode) {
      // Writes made without the server, kept until it is back.
      unawaited(
        OutboxSession.instance.start(
          client: AuthenticatedHttpClient(
            tokenResolver: () => auth.token,
            inner: _httpCache,
          ),
          baseUrl: _apiBaseUrl,
          namespace: namespace,
        ),
      );
    }
    _replicaExtras = WorkspaceStore.instance.profile.replicaTables;
    final replica = widget.isDemoMode
        ? Future<void>.value()
        : startReplicaSync(
            client: AuthenticatedHttpClient(
              tokenResolver: () => auth.token,
              inner: _httpCache,
            ),
            namespace: namespace,
          );
    // Wrong entries taken out of dropdown lists (×), for every computer.
    if (!widget.isDemoMode) {
      DropdownHiddenValues.instance.attach(
        client: AuthenticatedHttpClient(tokenResolver: () => auth.token),
        baseUrl: _apiBaseUrl,
      );
    }
    // The Windows update feed is behind the login, so it is asked now (the
    // Mac's is public and asked at launch — MacUpdates).
    unawaited(
      AutoUpdaterService.instance.checkWithServer(
        _apiBaseUrl,
        AuthenticatedHttpClient(tokenResolver: () => auth.token),
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // The first load waits for the replica to catch up — a few seconds at
      // most — so it reads a current copy rather than the network (the copy
      // does not count as current mid-replay), and an offline launch reads the
      // copy instead of failing with it right there.
      await replica.timeout(const Duration(seconds: 3), onTimeout: () {});
      if (!mounted) {
        return;
      }
      await Future.wait<void>([
        context.read<OrdersProvider>().initialize(),
        if (WorkspaceStore.instance.profile.optInNavKeys.contains('quotes'))
          context.read<QuotesProvider>().loadQuotes(),
        if (WorkspaceStore.instance.profile.optInNavKeys.contains('work_orders'))
          context.read<WorkOrdersProvider>().loadWorkOrders(),
        context.read<InventoryProvider>().initialize(),
        context.read<UnitsProvider>().initialize(),
        context.read<GroupsProvider>().initialize(),
        context.read<ClientsProvider>().initialize(),
        context.read<VendorsProvider>().initialize(),
        context.read<ItemsProvider>().initialize(),
        context.read<ChallanProvider>().initialize(),
        context.read<MachinesProvider>().initialize(),
        context.read<DiesProvider>().initialize(),
        context.read<DepartmentsProvider>().load(),
        context.read<JobsProvider>().fetchJobsData(),
        context.read<ActionCenterProvider>().refresh(),
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final authenticated = auth.isAuthenticated;
    final token = auth.token;
    if (authenticated && token != null && token.isNotEmpty) {
      _refreshAfterAuthentication(token);
    } else if (!authenticated) {
      _lastRefreshToken = null;
    }
    if (!authenticated) {
      // A CNC phone or tablet signs in as Owner or Manager (Figma Mumbai
      // 32–33); the workspace is the one this app last signed in to.
      return ListenableBuilder(
        listenable: WorkspaceStore.instance,
        builder: (context, _) {
          final handheld = !kIsWeb &&
              (defaultTargetPlatform == TargetPlatform.android ||
                  defaultTargetPlatform == TargetPlatform.iOS);
          final phone = WorkspaceStore.instance.profile.ownerPhoneApp &&
              (handheld || OwnerPhoneShell.isPhone(MediaQuery.sizeOf(context)));
          // The phone apps are light, as drawn (owner, 2026-12-30).
          return phone
              ? const PaperLightOnly(child: PhoneSignInScreen())
              : const LoginScreen();
        },
      );
    }
    // The owner's own phone app (skill cnc-owner-manager §0.5): a super
    // admin on a phone, tablet or phone-sized window, where the workspace
    // says so. Anyone else there gets the manager's app (§5). A wide
    // window, and every manufacturing server, gets the usual shell.
    return ListenableBuilder(
      listenable: WorkspaceStore.instance,
      builder: (context, _) {
        final phoneApps = WorkspaceStore.instance.profile.ownerPhoneApp;
        final size = MediaQuery.sizeOf(context);
        // An Android or iOS phone or tablet never makes entries (the PC
        // does), so it gets the phone apps whatever its size.
        final handheld = !kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS);
        if (OwnerPhoneShell.wanted(
          ownerPhoneApp: phoneApps,
          superAdmin: auth.isSuperAdmin,
          size: size,
          handheld: handheld,
        )) {
          return const PaperLightOnly(child: OwnerPhoneHost());
        }
        if (ManagerPhoneShell.wanted(
          ownerPhoneApp: phoneApps,
          superAdmin: auth.isSuperAdmin,
          size: size,
          handheld: handheld,
        )) {
          return const PaperLightOnly(child: ManagerPhoneHost());
        }
        return const AppShell();
      },
    );
  }
}
