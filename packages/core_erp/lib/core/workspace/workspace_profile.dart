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
    this.itemFormSettings = true,
    this.storageSettings = false,
    this.mastersOrder = const <String>[],
    this.marketplace = false,
    this.stepAlerts = false,
    this.pipelineJournal = false,
    this.ownerPhoneApp = false,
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
    'configurator_pipelines',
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

  /// Settings has Item Creation, which sections the item form asks for. A
  /// workspace whose parts come from its orders does without it (owner,
  /// 2026-12-16: "remove item creation tab from the settings").
  final bool itemFormSettings;

  /// Settings has Storage: the folder and disk limit of a server that keeps
  /// its files on the PC it runs on (doc 20). The CNC install is local
  /// (owner, 2026-12-16).
  final bool storageSettings;

  /// The order Masters is listed in, by destination; one not named comes after
  /// them in its usual place. Empty: the usual order. A person who rearranged
  /// their own sidebar keeps that.
  final List<String> mastersOrder;

  /// The PM tab is the Marketplace: features shown as cards, each turned on
  /// or off where it is used (owner, 2026-12-16: "treat PM as a
  /// marketplace").
  final bool marketplace;

  /// A super admin is told when pieces wait at a pipeline step past the
  /// time set on it: the bell in the top bar and a notification (doc 22 S3).
  final bool stepAlerts;

  /// Pipelines are built and followed as version 1 shows them (doc 22,
  /// "Version 1"): one straight line of nodes, each a name and a time, some
  /// with options as bubbles under them. A pipeline that is not one line
  /// still opens the way it always did.
  final bool pipelineJournal;

  /// On a phone, the owner (a super admin) gets his own app: Today,
  /// Production, Alerts and This week as bottom tabs, a note on a node, and
  /// no entries (owner, 2026-12-26; skill cnc-owner-manager §0.5). Everyone
  /// else, and every wide screen, gets the usual shell.
  final bool ownerPhoneApp;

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

  /// A CNC job shop: a customer sends a drawing, an order is made from it, a
  /// few pieces are cut on a handful of machines and handed over. Stock,
  /// pipelines, dies and the sheet-metal masters stay out of the way.
  ///
  /// Quotes is not shown (owner, 2026-12-14: "remove quotes tab"): work starts
  /// at the order. Its screen and its records are kept; naming `'quotes'` in
  /// [optInNavKeys] and [replicaTables] brings them back.
  ///
  /// Stock keeping stays ON underneath (see [modules]); only its screen goes.
  static const WorkspaceProfile cnc = WorkspaceProfile(
    mode: 'cnc',
    label: 'CNC job shop',
    summary:
        'Orders from a customer\'s file, a few pieces cut on a fixed set of '
        'machines, handed over. Stock and dies are hidden.',
    landingKey: 'orders',
    optInNavKeys: <String>{'work_orders', 'configurator_pipelines'},
    // Owner, 2026-12-15: "pipeline be the first tab … below a pipeline add
    // machine, then workforce", clients, vendors, items, units.
    mastersOrder: <String>[
      'configurator_pipelines',
      'configurator_machines',
      'configurator_employees',
      'configurator_clients',
      'configurator_vendors',
      'configurator_suppliers',
      'configurator_items',
      'configurator_units',
    ],
    ordersFromFile: true,
    itemFormSettings: false,
    storageSettings: true,
    marketplace: true,
    stepAlerts: true,
    pipelineJournal: true,
    ownerPhoneApp: true,
    replicaTables: <String>{'work_orders'},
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
