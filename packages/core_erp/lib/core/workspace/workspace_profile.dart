/// What one type of workspace shows, opens on and keeps a copy of.
///
/// One build of the app serves more than one kind of factory (doc 19). Which
/// kind a server is for is a setting on that server; this is what the app
/// does with the answer. A screen never asks "is this the CNC workspace?" —
/// it asks the profile a question about itself (is this destination shown,
/// which screen opens first), so a third kind of factory is one more entry
/// in [presets] and no screen changes.
class WorkspaceProfile {
  const WorkspaceProfile({
    required this.mode,
    required this.label,
    required this.summary,
    this.landingKey = 'inventory',
    this.hiddenNavKeys = const <String>{},
    this.optInNavKeys = const <String>{},
    this.modules = const <String, bool>{},
    this.replicaTables = const <String>{},
    this.ordersFromFile = false,
  });

  /// The name the server stores: `manufacturing`, `cnc`.
  final String mode;

  /// What Settings calls it.
  final String label;

  /// One sentence on who it is for, shown under [label].
  final String summary;

  /// The screen a signed-in person lands on.
  final String landingKey;

  /// Destinations this workspace does not show and cannot be sent to: sidebar
  /// tiles, tab shortcuts, Action Center links and screen-to-screen jumps all
  /// go through the one gate that reads this.
  final Set<String> hiddenNavKeys;

  /// Opt-in destinations (such as `'quotes'`) that only appear when the
  /// workspace explicitly declares them, leaving pre-existing workspaces like
  /// Manufacturing completely untouched.
  final Set<String> optInNavKeys;

  /// Every opt-in destination known across workspace profiles.
  static const Set<String> allOptInNavKeys = <String>{
    'quotes',
    'work_orders',
  };

  /// Module switches this type sets over the built-in ones. Empty: the
  /// built-in ones stand.
  ///
  /// Hiding a screen is [hiddenNavKeys]. This is for a module being OFF, which
  /// the server acts on too: with stock keeping off it drops the order link
  /// from every challan line. So a type that only wants Inventory out of
  /// sight hides the screen and leaves the module on.
  final Map<String, bool> modules;

  /// Tables this workspace keeps a local copy of on top of the ones every
  /// workspace keeps (server names). A table listed for one type is never
  /// asked for, created or refilled by an app in another.
  final Set<String> replicaTables;

  /// Whether an order here starts from a customer's file — its 3D model and
  /// the machine's program — with no part made in a master first. "New
  /// Order" then opens that in place of the order editor.
  final bool ordersFromFile;

  bool hides(String navKey) => hiddenNavKeys.contains(navKey);

  /// Sheet-metal and general manufacturing: every screen, as the app was
  /// before workspace types existed. Nothing hidden, nothing overridden, no
  /// extra tables — so applying it changes nothing, by construction.
  static const WorkspaceProfile manufacturing = WorkspaceProfile(
    mode: 'manufacturing',
    label: 'Manufacturing',
    summary:
        'Items with variations, dies, machines, pipelines and stock. '
        'Every screen is shown.',
  );

  /// A CNC job shop: a customer sends a drawing, the owner quotes, cuts a few
  /// pieces on one of a handful of machines and hands them over. Stock,
  /// pipelines, dies and the sheet-metal masters stay out of the way.
  ///
  /// Stock keeping stays ON underneath (see [modules]); only its screen goes.
  static const WorkspaceProfile cnc = WorkspaceProfile(
    mode: 'cnc',
    label: 'CNC job shop',
    summary:
        'Quote from a customer\'s file, cut a few pieces on a fixed set of '
        'machines, hand them over. Stock, pipelines and dies are hidden.',
    landingKey: 'quotes',
    optInNavKeys: <String>{'quotes', 'work_orders'},
    ordersFromFile: true,
    replicaTables: <String>{'quotes', 'work_orders'},
    hiddenNavKeys: <String>{
      'inventory',
      'inventory_scan',
      'production',
      'production_pipelines',
      'telemetry',
      'insights',
      'jobs',
      'configurator_dies',
      'configurator_sets',
      'configurator_rivets',
      'configurator_springs',
    },
  );

  /// Every type this build knows, in the order Settings lists them.
  static const List<WorkspaceProfile> presets = <WorkspaceProfile>[
    manufacturing,
    cnc,
  ];

  /// Whether this build knows [mode]. A server set to a type added after this
  /// build answers one it does not.
  static bool knows(String? mode) =>
      presets.any((profile) => profile.mode == mode);

  /// The profile for [mode]. One this build does not know draws as
  /// [manufacturing]: every screen shown is the safe reading of a type nobody
  /// here can interpret, and Settings says the app needs updating.
  static WorkspaceProfile forMode(String? mode) {
    for (final profile in presets) {
      if (profile.mode == mode) return profile;
    }
    return manufacturing;
  }
}

/// What a database says its workspace is set to: the answer of
/// `GET /api/workspace`, and the `workspace` field of a sign-in.
class WorkspaceSetting {
  const WorkspaceSetting({
    required this.mode,
    this.dbId,
    this.version = 0,
    this.updatedAt,
  });

  final String mode;

  /// Identity of the specific SQLite database answering from the server.
  /// Included so two databases served behind the same server/host never mix
  /// cached workspace profiles on the client.
  final String? dbId;

  /// Counts provisioning changes on the database. 0: default/unset.
  final int version;

  final String? updatedAt;

  /// Null when [json] is not a workspace answer at all.
  static WorkspaceSetting? tryParse(Object? json) {
    if (json is! Map) return null;
    final mode = json['mode'];
    if (mode is! String || mode.trim().isEmpty) return null;
    final rawDbId = json['dbId'];
    final dbId = rawDbId is String && rawDbId.trim().isNotEmpty
        ? rawDbId.trim()
        : null;
    final version = json['version'];
    final updatedAt = json['updatedAt'];
    return WorkspaceSetting(
      mode: mode.trim(),
      dbId: dbId,
      version: version is num ? version.toInt() : 0,
      updatedAt: updatedAt is String ? updatedAt : null,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'mode': mode,
    if (dbId != null) 'dbId': dbId,
    'version': version,
    'updatedAt': updatedAt,
  };

  @override
  bool operator ==(Object other) =>
      other is WorkspaceSetting &&
      other.mode == mode &&
      other.dbId == dbId &&
      other.version == version &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(mode, dbId, version, updatedAt);
}
