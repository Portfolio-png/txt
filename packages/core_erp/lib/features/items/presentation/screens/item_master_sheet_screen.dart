import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/media/file_cache.dart';
import '../../../../core/media/paper_image.dart';
import '../../../../core/network/sitting_scope.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/sync/die_raw_plan_local_store.dart';
import '../../../../core/sync/pending_overlay.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../../../../core/services/entity_photos.dart';
import '../../../../core/widgets/mini_photo.dart';
import '../../../../sheet/sheet.dart';
import '../../../../sheet/widgets/sheet_save_button.dart';
import '../../../clients/presentation/providers/clients_provider.dart';
import '../../../groups/presentation/providers/groups_provider.dart';
import '../../../materials/presentation/providers/materials_provider.dart';
import '../../../process_routes/data/process_route_service.dart';
import '../../../process_routes/domain/part_route.dart';
import '../../../process_routes/presentation/widgets/route_creation_panel.dart';
import '../../../production_pipelines/domain/pen_paper_baseline.dart';
import '../../../production_pipelines/domain/pipeline_stage_node.dart';
import '../../../production_pipelines/domain/sheet_part.dart';
import '../../../production_pipelines/presentation/widgets/master_data_dialog.dart';
import '../../data/item_sheet_binding.dart';
import '../../domain/sheet_property.dart';
import '../providers/sheet_properties_provider.dart';
import '../../domain/developed_for.dart';
import '../../domain/item_definition.dart';
import '../../domain/part_code.dart';
import '../../domain/part_name.dart';
import '../../domain/part_versions.dart';
import '../providers/items_provider.dart';
import '../widgets/margin_health_badge.dart';
import '../widgets/part_die_section.dart';
import '../widgets/part_machine_section.dart';
import '../widgets/deal_people_form.dart';
import '../widgets/item_report.dart';
import '../widgets/part_rows_form.dart';
import '../widgets/part_version_bar.dart';
import '../widgets/part_photo_gallery.dart';
import '../widgets/existing_part_conflict_dialog.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/app_flow_hooks.dart';
import '../../../../core/utils/stamp_format.dart';

/// The item master as a sheet — the real screen behind the PM prototype.
///
/// The prototype (`PMItemMasterDetailScreen`) is the UI reference and stays as
/// one: it holds its records in four in-memory lists, seeds five groups and
/// four companies nobody created, and its save toasted a hardcoded part code.
/// This screen is the same layout over the real masters, through
/// [ItemSheetBinding].
///
/// Four sections down one scroll, with a rail that jumps between them. The
/// Client section is only shown for a part developed for someone else
/// — but its draft is kept either way, so unticking the box and changing your
/// mind does not lose what was typed.
class ItemMasterSheetScreen extends StatefulWidget {
  const ItemMasterSheetScreen({
    super.key,
    this.initialItems = const [],
    this.title = 'New part',
    this.foldedOnOpen = defaultFoldedOnOpen,
  });

  /// The masters nested under the part open folded (user, 2026-11-23): their
  /// headings say what they hold, and Tab, the rail or a click opens one.
  static const Set<String> defaultFoldedOnOpen = {
    'client_vendor',
    'die_master',
    'machine_master',
    'routing',
  };

  /// The sections folded when the sheet opens.
  final Set<String> foldedOnOpen;

  /// Parts to open for editing. Empty means a new part.
  final List<ItemDefinition> initialItems;

  /// The last breadcrumb.
  final String title;

  /// Opens the sheet as a full-screen route.
  ///
  /// A route and not a dialog: Express was a dialog, and a dialog over the
  /// masters list meant the sheet could never be as wide as the sheet wants to
  /// be — it is a spreadsheet with a rail beside it, not a form.
  static Future<void> open(
    BuildContext context, {
    List<ItemDefinition> initialItems = const [],
    String title = 'New part',
  }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            ItemMasterSheetScreen(initialItems: initialItems, title: title),
      ),
    );
  }

  @override
  State<ItemMasterSheetScreen> createState() => _ItemMasterSheetScreenState();
}

class _ItemMasterSheetScreenState extends State<ItemMasterSheetScreen> {
  late final ItemMasterController _controller;
  late final ItemSheetBinding _binding;

  /// This window's sitting, so everything saved here is attributable to one
  /// opening of one screen. Begun in `initState` and ended on dispose by id,
  /// because disposal order is not guaranteed to reverse opening order.
  String? _sittingId;

  final ScrollController _scroll = ScrollController();
  final Map<String, GlobalKey> _sectionKeys = {
    'group_item': GlobalKey(),
    'client_vendor': GlobalKey(),
    'die_master': GlobalKey(),
    'machine_master': GlobalKey(),
    'routing': GlobalKey(),
  };

  bool _showRoutePanel = false;

  /// The route panel folded into its card (owner, 2026-11-25: "after
  /// minimising route or saving the route, there's no minimised version").
  /// The panel stays mounted, hidden, so stages laid out and not saved yet
  /// are still there when it is opened again.
  bool _routeMinimised = false;

  /// Sections folded shut. Folding one hides everything nested under it, the
  /// way a closed folder hides its subfolders.
  /// Starts as [ItemMasterSheetScreen.foldedOnOpen].
  late final Set<String> _collapsed = <String>{...widget.foldedOnOpen};

  /// How this part's sections are nested: section → parent. Data, not layout —
  /// saving it re-links the part's client, dies and machines (migration 057).
  static const Map<String, String> _defaultTree = {
    'client_vendor': 'group_item',
    'die_master': 'client_vendor',
    'machine_master': 'die_master',
  };
  Map<String, String> _parentOf = Map<String, String>.of(_defaultTree);

  /// What is stored, so a change can be seen and undone.
  Map<String, String> _savedTree = Map<String, String>.of(_defaultTree);
  int? _treeLoadedFor;
  bool _savingTree = false;

  /// The row whose own Save is running, so only its button spins.
  SheetDraft? _savingDraft;
  bool get _treeDirty => !mapEquals(_parentOf, _savedTree);

  /// The raw sheet & strips panel on the right: open (null = decide from the
  /// window width), and a counter that resets it on Cancel.
  bool? _rawPanelOpen;

  /// Raw material is typed into once a die is picked — there is no Edit
  /// (owner, 2026-12-04: "select a die first before adding raw material
  /// data"). With no die the panel shows what is on file, read only, under a
  /// banner saying to pick one.
  /// A die's raw material is typed only once its saved plan has been read:
  /// a panel opened before the read lands started empty and kept that empty
  /// copy (owner, 2026-12-04: Express edit on #298 did not show the plan
  /// saved for its die).
  ///
  /// A part still being typed has no saved plans to read: a die from the
  /// master held on its row is typed for straight away, and what is typed is
  /// held for that (row, die) until the part is saved.
  bool get _rawEditing {
    final dieId = _rawDieId;
    if (dieId == null) return false;
    if (_livePart != null) return _diePlans != null;
    return _heldExistingDieIds[_cursorRowKey]?.contains(dieId) ?? false;
  }

  /// The read of the part's die plans failed; why, for the panel's lock.
  String? _diePlansError;

  /// The editing raw sheet holds changes its own Save has not written.
  bool _rawDirty = false;

  /// The route panel, to save its stages from Save and close.
  final GlobalKey<RouteCreationPanelState> _routePanelKey =
      GlobalKey<RouteCreationPanelState>();

  /// Stages laid out on the route panel that its Save has not written.
  bool _routeDirty = false;

  /// A die, or a machine, typed into its sheet and not held or saved.
  bool _dieTyping = false;
  bool _machineTyping = false;

  /// Reads what the raw panel's Save would write now — held so an unsaved
  /// plan can still be written when the panel is about to lose it.
  PenPaperBaseline Function()? _rawDraft;
  int _rawEpoch = 0;

  /// A raw sheet save in flight, and the part the panel was last drawn for —
  /// so moving to another part does not carry edit mode across to it.
  bool _rawSaving = false;
  int? _rawPartId;

  /// The row the panel was last drawn for, while its part is not saved —
  /// two unsaved rows are two parts, each with its own raw material.
  Object? _rawRowKey;

  /// Which die's raw plan the panel shows — null for the part's own. Every
  /// die a part is made on has its own raw material data (owner,
  /// 2026-11-25); the ⋯ beside "Raw material" picks one.
  int? _rawDieId;

  /// The open part's raw plan per die, by die id; null until read.
  Map<int, PenPaperBaseline>? _diePlans;
  static const double _rawPanelWidth = 520;

  /// Raw material rolled up to its heading by its chevron. The right column
  /// holds one thing at a time: raw material open, or — rolled up — the
  /// part's photos under its heading. Open, the photos are big on the part's
  /// own line instead.
  bool _rawRolled = false;

  /// What the die and machine forms are on ("New die for SADP48", "Die
  /// D-12"), shown in their sections' title bars.
  ({String label, String? value})? _dieHeading;
  ({String label, String? value})? _machineHeading;

  /// The die form's type, last one picked or typed: the machine form's Die
  /// Type is filled with it. Kept when the die form clears after a save, so
  /// the machine typed next still reads it.
  String _dieType = '';

  /// Item Master's "Part code" chip: the die and machine chips start where
  /// it starts.
  final GlobalKey _partCodeChipKey = GlobalKey(debugLabel: 'part_code_chip');

  /// Each section's title text, so a chip lined up in its bar never sits on
  /// it.
  final Map<String, GlobalKey> _titleKeys = {};
  GlobalKey _titleKey(String section) => _titleKeys.putIfAbsent(
    section,
    () => GlobalKey(debugLabel: 'section_title_$section'),
  );

  /// Whether the part's photos are in the right column (raw material rolled
  /// up) rather than big on the part's line.
  bool get _photosInColumn => _photosOn && _rawPanelShown && _rawRolled;

  /// The raw panel's Next: Tab past a page's last field turns the page.
  bool Function()? _rawNextPage;

  /// The route's and raw material's places in the keyboard's way down the
  /// sheet: the route after the machines, raw material last of all.
  static const Object _routeStep = 'routing';
  static const Object _rawStep = 'raw_material';

  /// The part's authored route, which IS its pipeline — Author route is only
  /// the way a pipeline is drawn. Read for the raw sheet panel, so its stages
  /// and its "attached to" follow the route rather than the legacy
  /// `defaultPipelineId`, which a routed part never sets.
  PartRoute? _route;

  int? _routeForPartId;

  /// The left rail folded to an icon strip (remembered on this device).
  bool _railCollapsed = false;
  static const _railPrefKey = 'item_sheet.rail_collapsed';

  /// Dies and machines entered before their row's part exists, held per row
  /// and written onto THAT row's part once it does. One list for the screen
  /// put a die held on row 2 onto whichever part was open when something
  /// saved.
  final Map<Object, List<DieSheetDraft>> _heldDies = Map.identity();
  final Map<Object, List<MachineSheetDraft>> _heldMachines = Map.identity();

  /// Dies ALREADY in the master picked on a row before its part exists, by
  /// die id. Linked to that row's part once it does — the die is shared, the
  /// raw material typed for it on this row is this part's alone.
  final Map<Object, List<int>> _heldExistingDieIds = Map.identity();

  /// Whether [rowKey] holds dies or machines for a part not saved yet.
  bool _rowHolds(Object rowKey) =>
      (_heldDies[rowKey]?.isNotEmpty ?? false) ||
      (_heldMachines[rowKey]?.isNotEmpty ?? false) ||
      (_heldExistingDieIds[rowKey]?.isNotEmpty ?? false);

  /// Every die the parts on this computer are made on, once each, by code —
  /// what "Use a die already made" offers.
  List<ItemDieLink> get _masterDies {
    final byId = <String, ItemDieLink>{};
    for (final item in context.read<ItemsProvider>().items) {
      for (final die in item.dies) {
        if (int.tryParse(die.id.trim()) != null) byId[die.id] = die;
      }
    }
    return byId.values.toList()..sort(
      (a, b) => a.toolCode.toLowerCase().compareTo(b.toolCode.toLowerCase()),
    );
  }

  /// The cursor row's held dies from the master, as the master has them.
  List<ItemDieLink> get _stagedExistingDies {
    final ids = _heldExistingDieIds[_cursorRowKey];
    if (ids == null || ids.isEmpty) return const <ItemDieLink>[];
    final master = {
      for (final die in _masterDies) int.parse(die.id.trim()): die,
    };
    return [
      for (final id in ids)
        if (master[id] != null) master[id]!,
    ];
  }

  /// Who the raw material on screen belongs to: the saved part, or — until
  /// it is saved — its row.
  Object get _rawOwnerNow => _livePart?.id ?? _cursorRowKey;

  Object get _cursorRowKey => _controller.groupItemController.draft.rowKey;

  /// The cursor row's held dies and machines — what the sections show.
  List<DieSheetDraft> get _stagedDies =>
      _heldDies.putIfAbsent(_cursorRowKey, () => []);
  List<MachineSheetDraft> get _stagedMachines =>
      _heldMachines.putIfAbsent(_cursorRowKey, () => []);
  final Set<int> _madeHere = <int>{};

  static const _sections = [
    SheetSection(
      id: 'group_item',
      // The card's own heading: the rail, the card and the status bar used
      // to say "Group Item", "Item Master" and "Group Item".
      title: 'Item Master',
      subtitle: 'Identity, hierarchy & properties',
      icon: Icons.category_rounded,
    ),
    SheetSection(
      id: 'client_vendor',
      title: 'Developed For',
      subtitle: 'Party, contact & the development deal',
      icon: Icons.storefront_rounded,
    ),
    SheetSection(
      id: 'die_master',
      title: 'Die Process Master',
      subtitle: 'Press tooling & progressive dies',
      icon: Icons.precision_manufacturing_rounded,
    ),
    SheetSection(
      id: 'machine_master',
      title: 'Machines',
      subtitle: 'Shop floor machines & specs',
      icon: Icons.settings_suggest_rounded,
    ),
    SheetSection(
      id: 'routing',
      title: 'Routing',
      subtitle: 'The stages the part goes through',
      icon: Icons.route_rounded,
    ),
  ];

  /// The masters the pickers are built from. Watched, not read once.
  ItemsProvider? _items;
  GroupsProvider? _groups;
  MaterialsProvider? _materials;
  ClientsProvider? _clients;

  /// The sheet's saved property columns (061), shared by every window.
  SheetPropertiesProvider? _sheetProps;

  /// Keys of the stored columns last put on the sheet — so a column removed
  /// elsewhere is taken off, while Alloy and Thickness (not stored) never are.
  Set<String> _storedKeys = <String>{};

  bool _altPressed = false;
  bool _ctrlPressed = false;

  bool _handleGlobalKey(KeyEvent event) {
    if (!mounted) return false;
    final keyboard = HardwareKeyboard.instance;
    final alt = keyboard.isAltPressed;
    final ctrl = keyboard.isControlPressed || keyboard.isMetaPressed;

    if (_altPressed != alt || _ctrlPressed != ctrl) {
      setState(() {
        _altPressed = alt;
        _ctrlPressed = ctrl;
      });
    }

    if (event is KeyDownEvent && alt) {
      return _handleAltShortcut(event.logicalKey);
    }
    return false;
  }

  bool _handleAltShortcut(LogicalKeyboardKey key) {
    final sheet = _controller.groupItemController;
    final def = sheet.sheetDef;
    ColumnDef? col;

    if (key == LogicalKeyboardKey.keyG) {
      col = def.columns
          .where((c) => c.bindsTo == SheetBindsTo.group)
          .firstOrNull;
    } else if (key == LogicalKeyboardKey.keyT) {
      col = def.columns.where((c) => c.bindsTo == SheetBindsTo.set).firstOrNull;
    } else if (key == LogicalKeyboardKey.keyN) {
      col = def.columns
          .where((c) => c.bindsTo == SheetBindsTo.name)
          .firstOrNull;
    } else if (key == LogicalKeyboardKey.keyC) {
      col = def.columns
          .where((c) => c.bindsTo == SheetBindsTo.partCode)
          .firstOrNull;
    } else if (key == LogicalKeyboardKey.keyP) {
      col = def.columns
          .where((c) => c.bindsTo == SheetBindsTo.partNo)
          .firstOrNull;
    } else if (key == LogicalKeyboardKey.keyA) {
      col = def.columns
          .where((c) => c.label.toLowerCase().contains('alloy'))
          .firstOrNull;
    } else if (key == LogicalKeyboardKey.keyK) {
      col = def.columns
          .where((c) => c.label.toLowerCase().contains('thick'))
          .firstOrNull;
    } else if (key == LogicalKeyboardKey.keyR) {
      col = def.columns
          .where((c) => c.label.toLowerCase().contains('grade'))
          .firstOrNull;
    } else if (key == LogicalKeyboardKey.keyH) {
      col = def.columns
          .where((c) => c.label.toLowerCase().contains('hard'))
          .firstOrNull;
    }

    if (col != null) {
      sheet.focusCell(col.id, row: sheet.row);
      return true;
    }

    if (key == LogicalKeyboardKey.keyS) {
      _handleSave();
      return true;
    } else if (key == LogicalKeyboardKey.digit1) {
      sheet.addRow();
      final first = PartRowsForm.lineColumns(sheet.sheetDef).firstOrNull;
      if (first != null) sheet.focusCell(first.id, row: sheet.rowCount - 1);
      return true;
    } else if (key == LogicalKeyboardKey.keyD) {
      _addProperty();
      return true;
    } else if (key == LogicalKeyboardKey.keyM) {
      setState(() => _rawPanelOpen = !_rawPanelShown);
      return true;
    } else if (key == LogicalKeyboardKey.keyF) {
      unawaited(_startFresh());
      return true;
    } else if (key == LogicalKeyboardKey.keyE) {
      _setExternal(!_controller.isExternal);
      return true;
    }

    return false;
  }

  @override
  void initState() {
    super.initState();
    _diePlansChecked = context.read<ItemsProvider>().diePlansChanged.listen(
      _onDiePlansChecked,
    );
    _renumbered = PendingOverlay.instance.renumbered.listen(_onRenumbered);
    HardwareKeyboard.instance.addHandler(_handleGlobalKey);
    _sittingId = SittingScope.begin();

    _controller = ItemMasterController.live(binding: _buildBinding());
    _controller.addListener(_onControllerChanged);
    // A row holding dies or machines for its part is never dropped on the
    // controller's own say-so (picking an existing part's name on it).
    _controller.rowHoldsWork = _rowHolds;
    // A saved part's Alloy or Thickness changed makes it a different part:
    // asked, never saved over the old one silently.
    _controller.confirmIdentityChange = _askIdentityChange;
    // Quitting the app — Cmd+Q, or the window's close button, which the
    // window turns into a quit — asks the same question as Back.
    _exitListener = AppLifecycleListener(onExitRequested: _onExitRequested);
    // The keyboard starts on the first thing to fill in: the part line's
    // Group (or the first field of whatever step comes first).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _flow.focusFirst();
    });

    // Reference data is loaded again whenever the masters change, not once at
    // open. The screen can be opened before the providers have finished their
    // first fetch — and it was, in the running app: the Group picker opened
    // offering nothing at all, for a workspace with three groups in it. A
    // single post-frame load has no way to recover from that.
    //
    // This also keeps the running numbers and taken codes current after a
    // save, since `ItemsProvider` notifies on one.
    _items = context.read<ItemsProvider>()..addListener(_onMastersChanged);
    _groups = context.read<GroupsProvider>()..addListener(_onMastersChanged);

    // The Alloy column offers the materials master, and the master is lazy:
    // nothing in this screen or the app warm-up ever loaded it, so the picker
    // was empty on a cold launch and full only if the user had happened to
    // open Masters → Materials earlier in the same session. The listener is the
    // load-bearing half — `ensureLoaded` is a future, and reference data built
    // before it lands has to be rebuilt when it does.
    _materials = _maybeRead<MaterialsProvider>()
      ?..addListener(_onMastersChanged);

    // The Company dropdown is the clients master. Without this a company added
    // anywhere else — the Clients screen, another window — did not appear here
    // until the sheet was reopened.
    _clients = _maybeRead<ClientsProvider>()?..addListener(_onMastersChanged);
    _sheetProps = _maybeRead<SheetPropertiesProvider>()
      ?..addListener(_onSheetPropsChanged);

    // Saves elsewhere show up through the providers above. A die or machine
    // edited anywhere arrives as a change to every part that uses it
    // (migration 060), which ItemsProvider fetches fresh. This used to call
    // ItemsProvider.refresh() itself — a read of the local replica, which had
    // not applied the change yet, so it answered with the old die.

    // Commit whichever row the cursor leaves, however it left — a click, Tab
    // or Enter past the end, or Add row.
    // The property columns' hooks: a value typed in joins the column's list,
    // and removing, renaming or editing a stored column changes it for all.
    _controller.groupItemController
      ..onOptionAdded = _onOptionAdded
      ..removalFor = _optionRemovalFor
      ..confirmRemoveColumn = _confirmRemoveColumn
      ..onColumnRemoved = _onColumnRemoved
      ..onColumnRenamed = _onColumnRenamed
      ..canEditOptions = ((column) => _storedFor(column) != null)
      // Grade and Hardness are on every part sheet: their lists are edited,
      // the columns are not deleted (owner, 2026-11-27).
      ..keepColumnBecause = ((column) => _storedFor(column)?.isDefault == true
          ? '${column.label} is on every part sheet — it cannot be deleted'
          : null)
      ..onEditOptions = _editOptions
      ..onRowLeft = _onRowLeft;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      unawaited(_materials?.ensureLoaded());
      final clients = _clients;
      if (clients != null && clients.clients.isEmpty && !clients.isLoading) {
        unawaited(clients.refresh());
      }
      // The stored property columns go on before the pickers are built, so
      // their options are built with them.
      await _sheetProps?.ensureLoaded();
      if (!mounted) return;
      final props = _sheetProps;
      if (props != null && !props.isLoaded) {
        // Said, not swallowed: the columns stay off the sheet until a read
        // gets through, and nobody should think the sheet has none.
        _toast(
          'The sheet\'s property columns did not load: '
          '${props.errorMessage ?? 'no answer from the server'}',
          isError: true,
        );
      }
      _syncPropertyColumns();
      await _controller.loadReferenceData();
      if (!mounted) return;
      unawaited(_loadRailPreference());
      if (widget.initialItems.isNotEmpty) {
        _controller.loadItems(widget.initialItems);
      }
    });
  }

  bool _mastersReloadScheduled = false;

  void _onMastersChanged() {
    if (!mounted || _mastersReloadScheduled) return;
    // One save notifies three or four times, and each notification rebuilt
    // every option and re-validated every row. Collapsed to one per frame.
    _mastersReloadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mastersReloadScheduled = false;
      if (!mounted) return;
      // A saved part changed elsewhere: show it in the rows that are closed —
      // never in one somebody is typing in.
      final items = _items;
      if (items != null) _controller.refreshLockedRows(items.items);
      _controller.loadReferenceData();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  ItemSheetBinding _buildBinding() {
    _binding = ItemSheetBinding(
      items: context.read<ItemsProvider>(),
      groups: context.read<GroupsProvider>(),
      clients: _maybeRead<ClientsProvider>(),
      materials: _maybeRead<MaterialsProvider>(),
      itemSheet: SheetDef(
        id: 1,
        key: 'item',
        title: 'Item Master',
        columns: itemSheetColumns,
      ),
      // The controller's copy is the one a + adds properties to.
      liveItemSheet: () => _controller.groupItemController.sheetDef,
      sheetProperties: () => _sheetProps?.properties ?? const [],
      partySheet: SheetDef(
        id: 2,
        key: 'item_party',
        title: 'Developed For',
        columns: dealSheetColumns,
      ),
      // The deal is one record for the screen, and the binding reads it live
      // at each save rather than being handed a copy taken at build time —
      // which is what the old `partyDraft: null` here amounted to: the deal
      // was drawn, typed into, and never once saved.
      // The flat block is the FIRST company's (the server mirrors it); every
      // company goes in deals.
      dealDraft: () =>
          _controller.dealDraftsForSave()?.firstOrNull ??
          _controller.dealDraftForSave(),
      dealContactIds: () {
        final first = _controller.dealDraftsForSave()?.firstOrNull;
        return first == null
            ? _controller.dealContactIdsForSave()
            : _controller.dealContactIdsFor(first);
      },
      dealCleared: () => _controller.dealClearedForSave(),
      dealDrafts: () => _controller.dealDraftsForSave(),
      dealContactIdsFor: (deal) => _controller.dealContactIdsFor(deal),
      peopleSheet: SheetDef(
        id: 3,
        key: 'item_people',
        title: 'People',
        columns: peopleSheetColumns,
      ),
    );
    return _binding;
  }

  /// A provider the host may not have registered. The binding takes both as
  /// optional, so a missing materials master means an empty Alloy picker
  /// rather than a crash on open.
  T? _maybeRead<T>() {
    try {
      return Provider.of<T>(context, listen: false);
    } catch (_) {
      return null;
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    // Another part's tab, or a new part: its line is what comes next, so the
    // part section opens if the keyboard folded it on the way down.
    final row = _cursorRowKey;
    if (_shownRow != null && row != _shownRow) _collapsed.remove('group_item');
    _shownRow = row;
    setState(() {});
  }

  /// The part whose line was on screen at the last change.
  Object? _shownRow;

  /// The guard's question. Same group and name with another alloy or
  /// thickness is a different part, with its own part number; saving the
  /// change over the opened part rewrites its code and what its stock and
  /// orders refer to.
  Future<IdentityChangeChoice> _askIdentityChange(IdentityChange change) async {
    if (!mounted) return IdentityChangeChoice.cancel;
    final named = change.partCode.isEmpty
        ? change.partName
        : '${change.partName} (${change.partCode})';
    final choice = await showDialog<IdentityChangeChoice>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        key: const Key('identity_change_dialog'),
        title: Text(
          'Change $named?',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final cell in change.cells)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '${cell.label}: ${cell.from.isEmpty ? '—' : cell.from}  →  ${cell.to.isEmpty ? '—' : cell.to}',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              const Text(
                'A part with another property value is usually another part, with its own '
                'part number. Make a new part to keep this one as it is; change '
                'this part only to correct it — that rewrites its code, and what '
                'its stock and orders refer to.',
                style: TextStyle(fontSize: 14),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('identity_change_cancel'),
            onPressed: () =>
                Navigator.of(dialogContext).pop(IdentityChangeChoice.cancel),
            child: const Text('Cancel', style: TextStyle(fontSize: 14)),
          ),
          OutlinedButton(
            key: const Key('identity_change_this_part'),
            onPressed: () => Navigator.of(
              dialogContext,
            ).pop(IdentityChangeChoice.changeThisPart),
            child: const Text(
              'Change this part',
              style: TextStyle(fontSize: 14),
            ),
          ),
          FilledButton(
            key: const Key('identity_make_new_part'),
            onPressed: () => Navigator.of(
              dialogContext,
            ).pop(IdentityChangeChoice.makeNewPart),
            child: const Text(
              'Make a new part',
              style: TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
    return choice ?? IdentityChangeChoice.cancel;
  }

  @override
  void dispose() {
    _planRetry?.cancel();
    _diePlansChecked?.cancel();
    _renumbered?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleGlobalKey);
    _exitListener.dispose();
    _rawFocusNode.dispose();
    _controller.rowHoldsWork = null;
    _controller.confirmIdentityChange = null;
    _controller.groupItemController
      ..onRowLeft = null
      ..onOptionAdded = null
      ..removalFor = null
      ..confirmRemoveColumn = null
      ..onColumnRemoved = null
      ..onColumnRenamed = null
      ..canEditOptions = null
      ..onEditOptions = null;
    _sheetProps?.removeListener(_onSheetPropsChanged);
    _items?.removeListener(_onMastersChanged);
    _groups?.removeListener(_onMastersChanged);
    _materials?.removeListener(_onMastersChanged);
    _clients?.removeListener(_onMastersChanged);
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _scroll.dispose();
    final sitting = _sittingId;
    if (sitting != null) SittingScope.end(sitting);
    super.dispose();
  }

  /// Commits every row that is ready.
  ///
  /// Rows normally commit on their own as the cursor leaves them; this is the
  /// explicit pass, and the only way the row still under the cursor gets
  /// written without moving off it.
  Future<void> _handleSave() async {
    // Ctrl+S is not disabled the way the button is, and a second pass while
    // the first runs would count every busy row as "nothing to do".
    if (_controller.isSavingNow) {
      _toast('Still saving — one moment.');
      return;
    }
    final sheet = _controller.groupItemController;
    final row = sheet.row;
    final errors = sheet.errorsForRow(row);
    if (errors.isNotEmpty) {
      final handled = await _handleConflictIfAny(row);
      if (handled) return;
    }
    final written = await _controller.commitAllRows();
    if (!mounted) return;
    for (final id in _controller.savedItemIds) {
      _madeHere.add(id);
    }
    // Held dies and machines go with the part. Only leaving a row wrote them
    // before, so a part saved with Ctrl+S and closed lost them.
    await _flushStaged();
    if (!mounted) return;
    // The nesting rides along with a save once there is a part to save it on.
    if (_treeDirty && _livePart != null) await _saveTree();
    if (!mounted) return;
    _openRefusingSections();
    final message = _controller.statusBarMessage;
    // A part that did not save is an error even when another did: the list
    // under it says what to fill in.
    _toast(message, isError: written == 0 || message.contains('\n'));
  }

  /// A save refused over a cell in a folded section opens that section, so
  /// what has to be filled in is on screen and not behind a fold.
  void _openRefusingSections() {
    final dealRefuses =
        _controller.isExternal &&
        _controller.clientVendorController.errorCount > 0;
    if (dealRefuses && _collapsed.contains('client_vendor')) {
      setState(() => _collapsed.remove('client_vendor'));
    }
  }

  /// Commits [row] as the cursor leaves it.
  ///
  /// A row is written when it is complete and you move on, which is the whole
  /// of "catalogue at speed": fifty parts are fifty independent writes, and a
  /// refusal costs only the row it refused.
  Future<void> _commitOnLeave(int row) async {
    if (!_controller.savedRows.contains(row)) {
      final left = _controller.groupItemController.draftAt(row);
      final ok = await _controller.commitRow(row);
      if (!mounted) return;
      if (ok) {
        // The row just left, not the cursor's: that has moved on.
        final id = _committedPartId;
        if (id != null) _madeHere.add(id);
        await _flushStaged();
        // A nesting arranged before the part existed is saved with it now.
        if (mounted && _treeDirty) await _saveTree();
      } else {
        // The line keeps everything typed; what stopped it is said once.
        final at = _controller.groupItemController.indexOfDraft(left);
        final why = at < 0 ? null : _controller.rowError(at);
        if (why != null) _toast('Part ${at + 1}: $why', isError: true);
      }
    }
  }

  /// The part the last successful row save wrote, wherever its row is now.
  int? get _committedPartId {
    final at = _controller.lastCommittedRow;
    final sheet = _controller.groupItemController;
    if (at == null || at < 0 || at >= sheet.rowCount) return null;
    return sheet.draftAt(at).entityId;
  }

  ItemDefinition? _partById(int id) {
    for (final item in context.read<ItemsProvider>().items) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// Writes the dies and machines held on every row whose part now exists,
  /// each onto its own row's part. A row removed takes what it held with it.
  Future<void> _flushStaged() async {
    if (!AppFlowHooks.canCreateDieFromSheet &&
        !AppFlowHooks.canCreateMachineFromSheet) {
      return;
    }
    final sheet = _controller.groupItemController;
    final keys = {
      ..._heldDies.keys,
      ..._heldMachines.keys,
      ..._heldExistingDieIds.keys,
    }.toList();
    for (final key in keys) {
      if (!mounted) return;
      if (!_rowHolds(key)) continue;
      final at = sheet.indexOfRowKey(key);
      if (at < 0) {
        _heldDies.remove(key);
        _heldMachines.remove(key);
        _heldExistingDieIds.remove(key);
        _rawDrafts.removeWhere((owner, _) => identical(owner.$1, key));
        continue;
      }
      final id = sheet.draftAt(at).entityId;
      final part = id == null ? null : _partById(id);
      if (part == null) continue;
      await _flushHeldOnto(part, key);
    }
  }

  /// Two calls, because each list is a full replace on the item. Held records
  /// are created first and only then linked, so a create that succeeded but a
  /// link that failed leaves the record in its master rather than losing it.
  Future<void> _flushHeldOnto(ItemDefinition part, Object rowKey) async {
    final partName = part.displayName.trim().isEmpty
        ? part.name
        : part.displayName;
    // Raw material being typed for this row right now is held with the rest.
    _holdLiveRawOf(rowKey);
    final held = _heldDies[rowKey] ?? <DieSheetDraft>[];
    final dieIds = <String>[for (final d in part.dies) d.id];
    // Dies from the master picked on this row: linked, never made again.
    // Added to the part's own — the link is a full replace on THIS part only,
    // so the part the die was made for keeps its link and its raw material.
    final existing = List<int>.from(
      _heldExistingDieIds[rowKey] ?? const <int>[],
    );
    for (final id in existing) {
      if (!dieIds.contains('$id')) dieIds.add('$id');
    }
    final diesMade = <DieSheetDraft>[];
    for (final draft in List<DieSheetDraft>.from(held)) {
      if (!mounted) return;
      // Made on an earlier save whose link failed: link it, do not make it
      // a second time.
      var id = _madeDies[draft];
      if (id == null) {
        // With the saved part, so the die takes its letters (doc 20).
        final outcome = await AppFlowHooks.createDieFromSheet?.call(
          context,
          draft.withPart(partId: part.id, partCode: part.partCode),
        );
        id = outcome?.record?.id;
        if (id == null) {
          // Still held, so it is tried again on the next save — but say why it
          // did not go, or it just sits in the list looking pending forever.
          if (mounted) {
            _toast(
              '${draft.toolCode.trim().isEmpty ? 'A held die' : 'Die ${draft.toolCode}'} was not made: '
              '${outcome?.message ?? 'no reason given'}.',
              isError: true,
            );
          }
          continue;
        }
        _madeDies[draft] = id;
      }
      if (!dieIds.contains(id)) dieIds.add(id);
      diesMade.add(draft);
    }

    final heldMachines = _heldMachines[rowKey] ?? <MachineSheetDraft>[];
    final machineIds = <String>[for (final m in part.machines) m.id];
    final machinesMade = <MachineSheetDraft>[];
    for (final draft in List<MachineSheetDraft>.from(heldMachines)) {
      if (!mounted) return;
      var id = _madeMachines[draft];
      if (id == null) {
        final outcome = await AppFlowHooks.createMachineFromSheet?.call(
          context,
          draft,
        );
        id = outcome?.record?.id;
        if (id == null) {
          if (mounted) {
            _toast(
              'Machine ${draft.assetId} was not made: '
              '${outcome?.message ?? 'no reason given'}.',
              isError: true,
            );
          }
          continue;
        }
        _madeMachines[draft] = id;
      }
      if (!machineIds.contains(id)) machineIds.add(id);
      machinesMade.add(draft);
    }

    if (!mounted) return;
    // A held die leaves the list only once it is ON the part. It used to
    // leave as soon as it was made, so a failed link left a die in the master
    // that no part had, with nothing held to warn about and nothing said.
    if (diesMade.isNotEmpty || existing.isNotEmpty) {
      final error = await _setDiesOn(part.id, dieIds);
      if (!mounted) return;
      if (error == null) {
        setState(() {
          for (final draft in diesMade) {
            held.remove(draft);
            _madeDies.remove(draft);
          }
          _heldExistingDieIds[rowKey]?.removeWhere(existing.contains);
        });
        // What was typed for each of those dies on this row is this part's
        // raw material for it — written now that there is a part.
        await _flushHeldRawOnto(part, rowKey, existing);
        if (!mounted) return;
      } else if (diesMade.isEmpty) {
        _toast(
          '${existing.length == 1 ? 'The die picked from the master was' : '${existing.length} dies picked from the master were'} '
          'not attached to $partName — Save part again to attach '
          '${existing.length == 1 ? 'it' : 'them'}. ($error)',
          isError: true,
        );
      } else {
        _toast(
          '${diesMade.length == 1 ? 'Die ${diesMade.single.toolCode} was' : '${diesMade.length} dies were'} '
          'made but not attached to $partName — Save part again to attach '
          '${diesMade.length == 1 ? 'it' : 'them'}. ($error)',
          isError: true,
        );
      }
    }
    if (machinesMade.isNotEmpty) {
      final error = await _setMachinesOn(part.id, machineIds);
      if (!mounted) return;
      if (error == null) {
        setState(() {
          for (final draft in machinesMade) {
            heldMachines.remove(draft);
            _madeMachines.remove(draft);
          }
        });
      } else {
        _toast(
          '${machinesMade.length == 1 ? 'Machine ${machinesMade.single.assetId} was' : '${machinesMade.length} machines were'} '
          'made but not attached to $partName — Save part again to attach '
          '${machinesMade.length == 1 ? 'it' : 'them'}. ($error)',
          isError: true,
        );
      }
    }
  }

  /// The raw material on screen, if it is being typed for [rowKey]'s part
  /// before that part exists: held for its (row, die), as a die tab left is.
  void _holdLiveRawOf(Object rowKey) {
    final dieId = _rawDieId;
    final read = _rawDraft;
    if (_rawPartId != null || !identical(_rawRowKey, rowKey)) return;
    if (dieId == null || read == null || !_rawDirty) return;
    _rawDrafts[(rowKey, dieId)] = read();
  }

  /// Writes the raw material held for (row, die) as [part]'s plan for that
  /// die. One that does not save stays held, now for the part, and is tried
  /// again by its own Save or by Save and close.
  Future<void> _flushHeldRawOnto(
    ItemDefinition part,
    Object rowKey,
    List<int> dieIds,
  ) async {
    final items = context.read<ItemsProvider>();
    for (final dieId in dieIds) {
      final draft = _rawDrafts.remove((rowKey, dieId));
      if (draft == null) continue;
      // No form picked: nothing was recorded on it.
      if (!draft.formChosen) continue;
      final plan = await items.saveDieRawPlan(part.id, dieId, draft);
      if (!mounted) return;
      if (plan == null) {
        setState(() => _rawDrafts[(part.id, dieId)] = draft);
        _toast(
          'The raw material typed for ${_rawDieCode(dieId)} did not save: '
          '${items.errorMessage ?? 'open the die\'s tab and save it again'}.',
          isError: true,
        );
        continue;
      }
      if (_rawPartId != part.id) continue;
      if (_diePlans != null) {
        setState(() {
          _diePlans = {...?_diePlans, dieId: plan};
          _rawEpoch++;
        });
      } else {
        // Still being read: read again, so the answer has this plan in it.
        unawaited(_loadDiePlans(part.id));
      }
    }
  }

  /// Held dies and machines already made in the master, by draft, whose link
  /// to the part has not gone through yet — so a retry links them rather than
  /// making them again.
  final Map<DieSheetDraft, String> _madeDies = Map.identity();
  final Map<MachineSheetDraft, String> _madeMachines = Map.identity();

  /// Every save and every refusal on this screen is said here, in the app's
  /// own toast — nothing on the lines is drawn red.
  void _toast(String message, {bool isError = false}) {
    if (message.trim().isEmpty) return;
    // A list of what to fill in takes longer to read than "Saved": three
    // seconds, plus two a line, up to twelve. A tap still closes it.
    final lines = '\n'.allMatches(message).length;
    showAppToast(
      context,
      message,
      kind: isError ? AppToastKind.error : AppToastKind.success,
      duration: Duration(seconds: (3 + 2 * lines).clamp(3, 12)),
    );
  }

  bool get _hasUnsavedWork => _unsavedWork().isNotEmpty;

  /// What would be lost by leaving now, in the words the dialog uses. The
  /// section layout and an open raw sheet used to be left out, so the screen
  /// closed on them without a word.
  List<String> _unsavedWork() => [
    if (_controller.hasUnsavedWork) 'rows or edits to parts',
    if (_heldDies.values.any((held) => held.isNotEmpty) ||
        _heldMachines.values.any((held) => held.isNotEmpty) ||
        _heldExistingDieIds.values.any((held) => held.isNotEmpty))
      'dies or machines waiting for their part',
    if (_treeDirty && _livePart != null) 'the section layout',
    if ((_rawEditing && _rawDirty) || _rawDrafts.isNotEmpty) 'raw sheets',
    if (_showRoutePanel && _routeDirty) 'the route',
    if (_dieTyping) 'a die being typed',
    if (_machineTyping) 'a machine being typed',
  ];

  /// Back with something unwritten. Rows commit as the cursor leaves them,
  /// but the row under the cursor, an edit to a saved row and held dies were
  /// all dropped without a word when the screen closed.
  /// Asks whether to leave with unsaved work — Keep editing, Discard, or
  /// Save and close — and answers whether leaving is now all right. Back and
  /// quitting the app both ask through here.
  ///
  /// [fresh]: asked by Refresh, which leaves for a clear sheet rather than
  /// closing — the same three answers, worded for that.
  Future<bool> _askToLeave({bool fresh = false}) async {
    // One question at a time: Back and then Cmd+Q put two on screen.
    if (_askingToLeave) return false;
    _askingToLeave = true;
    try {
      return await _askToLeaveOnce(fresh: fresh);
    } finally {
      _askingToLeave = false;
    }
  }

  bool _askingToLeave = false;

  Future<bool> _askToLeaveOnce({bool fresh = false}) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          fresh ? 'Start fresh with unsaved work?' : 'Leave with unsaved work?',
        ),
        content: Text(
          'Not saved yet: ${_unsavedWork().join(', ')}.',
          style: const TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('stay'),
            child: const Text('Keep editing', style: TextStyle(fontSize: 14)),
          ),
          TextButton(
            key: const ValueKey<String>('leave_discard'),
            onPressed: () => Navigator.of(dialogContext).pop('discard'),
            child: const Text('Discard', style: TextStyle(fontSize: 14)),
          ),
          FilledButton(
            key: const ValueKey<String>('leave_save'),
            onPressed: () => Navigator.of(dialogContext).pop('save'),
            child: Text(
              fresh ? 'Save and start fresh' : 'Save and close',
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || choice == 'stay') return false;
    if (choice == 'save') {
      // Raw material typed for a part not saved yet goes with its row.
      _holdLiveRawOf(_cursorRowKey);
      await _handleSave();
      if (!mounted) return false;
      // The part's Save does not write the raw sheet or the route — each has
      // its own — so Save and close writes them too, once the part exists.
      final read = _rawDraft;
      if (_rawEditing && _rawDirty && read != null && _livePart != null) {
        await _saveRawSheet(read());
        if (!mounted) return false;
      }
      // And what is held for the other dies.
      await _saveHeldRawDrafts();
      if (!mounted) return false;
      final route = _routePanelKey.currentState;
      if (_showRoutePanel && _routeDirty && route != null) {
        await route.save();
        if (!mounted) return false;
      }
      final left = _unsavedWork();
      if (left.isNotEmpty) {
        _toast('Still not saved: ${left.join(', ')}.', isError: true);
        return false;
      }
    }
    _leaving = true;
    return true;
  }

  /// Back with something unwritten.
  Future<void> _confirmLeave() async {
    if (await _askToLeave() && mounted) Navigator.of(context).pop();
  }

  /// Refresh: a clear sheet with one new part to start on (owner,
  /// 2026-11-25). Anything not saved is asked about first, as Back asks.
  /// The screen is replaced by a new one rather than reset field by field,
  /// so nothing can carry over: the part tabs, held dies and machines, the
  /// raw sheet, the route, the die picked for the raw sheet. Saved parts
  /// stay saved; they reopen from the Items list.
  Future<void> _startFresh() async {
    if (_controller.isSavingNow) return;
    if (_hasUnsavedWork && !await _askToLeave(fresh: true)) return;
    if (!mounted) return;
    _leaving = true;
    final folded = widget.foldedOnOpen;
    await Navigator.of(context).pushReplacement<void, void>(
      PageRouteBuilder<void>(
        // In place, no slide: it is the same screen, emptied.
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => ItemMasterSheetScreen(foldedOnOpen: folded),
      ),
    );
  }

  Widget _refreshButton() => SheetActionButton(
    buttonKey: const ValueKey<String>('sheet_refresh_btn'),
    label: 'Refresh',
    icon: Icons.refresh_rounded,
    tooltip: _controller.isSavingNow
        ? 'Still saving'
        : 'Start fresh: a clear sheet with one new part. Saved parts stay '
              'saved; anything not saved is asked about first (Alt+F)',
    onPressed: _controller.isSavingNow ? null : () => unawaited(_startFresh()),
  );

  late final AppLifecycleListener _exitListener;

  /// The app is being quit. Nothing unsaved: let it. Otherwise the same
  /// question as Back — and Keep editing, or a save that did not finish,
  /// keeps the app open.
  Future<AppExitResponse> _onExitRequested() async {
    if (!mounted || _leaving || !_hasUnsavedWork) return AppExitResponse.exit;
    return await _askToLeave() ? AppExitResponse.exit : AppExitResponse.cancel;
  }

  /// Set once the user has chosen to go, so the pop is not intercepted again.
  bool _leaving = false;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _leaving || !_hasUnsavedWork,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_confirmLeave());
      },
      child: _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    return Scaffold(
      backgroundColor: SoftErpTheme.shellSurface,
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true):
              _handleSave,
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true):
              _handleSave,
          const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
              _stepPart(1),
          const SingleActivator(
            LogicalKeyboardKey.tab,
            control: true,
            shift: true,
          ): () =>
              _stepPart(-1),
        },
        child: Focus(
          autofocus: true,
          child: Column(
            children: [
              // Tab goes through what is typed on the sheet, and only that:
              // the top bar, the rail and the raw panel are clicked.
              SheetStep.noTab(_topBar()),
              Expanded(
                child: Row(
                  children: [
                    if (_railCollapsed)
                      SheetStep.noTab(_collapsedRail())
                    else
                      SheetStep.noTab(
                        Stack(
                          children: [
                            SheetSidebar(
                              controller: _controller.groupItemController,
                              sections: [..._sections],
                              activeSection: _controller.activeSection,
                              onSelectSection: _goTo,
                              // The part is pinned above the content now, so the
                              // sidebar naming it too would say it twice.
                              showIdentity: false,
                            ),
                            Positioned(
                              top: 4,
                              right: 4,
                              child: IconButton(
                                key: const ValueKey<String>('rail_collapse'),
                                tooltip: 'Fold the side column to icons',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _setRailCollapsed(true),
                                icon: const Icon(
                                  Icons.keyboard_double_arrow_left_rounded,
                                  size: 20,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    Expanded(child: _partArea()),
                  ],
                ),
              ),
              SheetStatusBar(
                isEditing: _controller.isEditing,
                // The section's name — this printed its id, `group_item`.
                location: _sectionTitle(_controller.activeSection),
                message: _controller.statusBarMessage,
                isError: false,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Each part's colour: its tab's, and the frame's while it is the one open.
  final PartTabColors _partColors = PartTabColors();

  void _addPart() {
    final sheet = _controller.groupItemController;
    sheet.addRow();
    final first = PartRowsForm.lineColumns(sheet.sheetDef).firstOrNull;
    if (first != null) sheet.focusCell(first.id, row: sheet.rowCount - 1);
  }

  /// Ctrl+Tab and Ctrl+Shift+Tab: the next part's tab, round and round.
  void _stepPart(int by) {
    final sheet = _controller.groupItemController;
    if (sheet.rowCount < 2) return;
    sheet.selectRow((sheet.row + by) % sheet.rowCount);
  }

  /// The parts as tabs, and under them the open part's sheet — its sections
  /// and its raw material — ringed in that part's colour.
  Widget _partArea() {
    return PartTabs(
      sheet: _controller.groupItemController,
      colors: _partColors,
      onAddPart: _addPart,
      onClose: _removeLine,
      showShortcuts: _altPressed,
      child: Row(
        children: [
          Expanded(child: _body()),
          // Raw material is a keyboard step of its own (_rawStep); its
          // fold strip and headings are clicked.
          _rawSheetPanel(),
        ],
      ),
    );
  }

  String _sectionTitle(String id) {
    for (final section in _sections) {
      if (section.id == id) return section.title;
    }
    return id;
  }

  /// Who the part was developed for, named only when a party is actually
  /// chosen. The prototype's sidebar read
  /// `draft.get(20)?.optionLabel ?? 'Gold Medal'`, so a part developed for
  /// nobody claimed a real company.
  // ignore: unused_element
  String? _developedForLine() {
    if (!_controller.isExternal) return 'Developed for: Self';
    final sheet = _controller.clientVendorController.sheetDef;
    final column = sheet.columnBoundTo(SheetBindsTo.developedForParty);
    if (column == null) return null;
    final value = _controller.clientVendorController.draft.get(column.id);
    final name = value?.optionLabel ?? value?.textValue;
    if (name == null || name.trim().isEmpty) {
      return 'Developed for: not chosen yet';
    }
    return 'Developed for: $name';
  }

  Widget _topBar() {
    return Container(
      // Edge to edge: in the screen's Column it took its content's width and
      // sat centred, its white and its rule stopping short of either side.
      width: double.infinity,
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        border: Border(bottom: BorderSide(color: SoftErpTheme.border)),
        boxShadow: SoftErpTheme.insetShadow,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded, size: 20),
              tooltip: 'Back',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            const SizedBox(width: 8),
            _crumb('Masters'),
            _crumbSep(),
            _crumb('Items'),
            _crumbSep(),
            _crumb(_crumbTitle(), isLast: true),
            const SizedBox(width: 20),
            if (_controller.isLoading)
              const Padding(
                padding: EdgeInsets.only(right: 12),
                child: SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _refreshButton(),
                if (_altPressed) ...[
                  const SizedBox(width: 4),
                  const KeyTipBadge(label: 'Alt+F'),
                ],
              ],
            ),
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Tooltip(
                  message:
                      'Saves every row: the part, its deal and people, dies '
                      'and machines waiting to be added, and the section layout. '
                      'The raw sheet and the route have their own Save.',
                  child: AppButton(
                    key: const ValueKey('save_item_sheet_btn'),
                    label: _controller.isSavingNow
                        ? 'Saving…'
                        : (_controller.isSaved
                              ? 'Save changes (Ctrl+S)'
                              : 'Save part (Ctrl+S)'),
                    icon: _controller.isSaved
                        ? Icons.check_circle_rounded
                        : Icons.save_rounded,
                    isLoading: _controller.isSavingNow,
                    onPressed: _controller.isSavingNow ? null : _handleSave,
                  ),
                ),
                if (_altPressed || _ctrlPressed) ...[
                  const SizedBox(width: 4),
                  const KeyTipBadge(label: 'Alt+S'),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _crumb(String text, {bool isLast = false}) => Text(
    text,
    style: TextStyle(
      fontSize: 14,
      fontWeight: isLast ? FontWeight.w800 : FontWeight.w600,
      color: isLast ? SoftErpTheme.textPrimary : SoftErpTheme.textSecondary,
    ),
  );

  Widget _crumbSep() => Padding(
    padding: EdgeInsets.symmetric(horizontal: 6),
    child: Text(
      '›',
      style: TextStyle(fontSize: 14, color: SoftErpTheme.textMuted),
    ),
  );

  /// The section the rail has selected, and only that one.
  ///
  /// This was all four stacked down one scroll, which is what made the screen
  /// feel cramped: four sections competing for one width, every grid truncating
  /// its headers, and 320px of card spent to show 92px of content. The rail
  /// already drove `activeSection` — it only ever scrolled to it.
  // --- raw sheet & strips (right-hand panel) ---------------------------------

  /// The raw material a part is cut from — sheet size, gauge, the strips laid
  /// across it, the cut plan, yields and weights — drawn as the animated sheet
  /// from the old Master Data dialog. The last step after item → client → die
  /// → machine, so it sits to the right of them. Stored on the part
  /// (`pen_paper_baseline`), so it opens once the part exists.
  /// Whether the raw sheet panel is drawn open beside the sections.
  bool get _rawPanelShown =>
      _rawPanelOpen ?? MediaQuery.sizeOf(context).width >= 1500;

  Widget _rawSheetPanel() {
    final part = _livePart;
    final rowKey = part == null ? _cursorRowKey : null;
    if (part?.id != _rawPartId || !identical(rowKey, _rawRowKey)) {
      // The cursor moved to another part with this one's raw sheet edited and
      // not saved. The panel is about to be rebuilt for the new part, which
      // threw the edits away; they are written to the part they were made on,
      // the way a part line saves when it is left.
      final leftId = _rawPartId;
      final leftRow = _rawRowKey;
      final leftDie = _rawDieId;
      final read = _rawDraft;
      if (leftId == null) {
        // Left a part still being typed: there is no part to write to, so
        // what was typed for its die is held for that (row, die).
        if (leftRow != null && leftDie != null && _rawDirty && read != null) {
          _rawDrafts[(leftRow, leftDie)] = read();
        }
      } else if (_rawEditing && _rawDirty && read != null) {
        final draft = read();
        // Written now, so no longer held.
        if (leftDie != null) _rawDrafts.remove((leftId, leftDie));
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => unawaited(_saveRawSheetOn(leftId, draft, dieId: leftDie)),
        );
      }
      _rawFromDraft = false;
      _rawPartId = part?.id;
      _rawRowKey = rowKey;
      // Another part: its own plan first, and its dies' plans read afresh.
      _rawDieId = null;
      _diePlans = null;
      _diePlansCached = null;
      _diePlansError = null;
      _diePlansRetryIn = null;
      final opened = part?.id;
      if (opened != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => unawaited(_loadDiePlans(opened)),
        );
      }
      _rawDirty = false;
    }
    if (part?.id != _routeForPartId) {
      _routeForPartId = part?.id;
      _route = null;
      final id = part?.id;
      if (id != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => unawaited(_loadRoute(id)),
        );
      }
    }
    final route = _route;
    final dieId = _rawDieId;
    final rawDie = dieId == null ? null : _savedDie(dieId);
    final baseline = dieId == null
        ? part?.penPaperBaseline ?? PenPaperBaseline.blank()
        // What was typed for this die and not saved, if anything; else its
        // plan. A die with no plan yet starts empty — and asks for its form.
        // By (part, die) — or (row, die) until the part is saved — so the
        // same die on two parts never shows one part's material on the other.
        : _rawDrafts[(part?.id ?? _cursorRowKey, dieId)] ??
              _diePlans?[dieId] ??
              // Until the server answers: this computer's copy, as a view.
              (_diePlans == null ? _diePlansCached?.plans[dieId] : null) ??
              PenPaperBaseline.blank();
    final panel = MasterDataPanel(
      // Bumped on Cancel, so the edits are thrown away with the old state;
      // keyed by die too, so another die's plan is a fresh panel.
      key: ValueKey<String>('raw_${part?.id ?? 0}_${dieId ?? 0}_$_rawEpoch'),
      baseline: baseline,
      embedded: true,
      showHeader: false,
      readOnly: !_rawEditing,
      // The saved part's own name: the Output row of Material data and the
      // review are about the part, not whichever row the cursor is on.
      itemName: part == null
          ? _partLabelNow
          : partNameWithNo(
              part.displayName.trim().isEmpty ? part.name : part.displayName,
              part.partNo,
              part.partNoSuffix,
            ),
      partNo: part?.partNo ?? _currentPartNoNow,
      // A new version is a new route id, so a baseline recorded on the old
      // one is flagged to be re-recorded.
      pipelineId: route != null ? 'route:${route.id}' : part?.defaultPipelineId,
      pipelineName: route != null
          ? '${route.title} v${route.version}'
          : part?.defaultPipelineName ?? '',
      stageNodes: [
        for (final step in route?.steps ?? const <RouteStep>[])
          PipelineStageNode(
            id: 'route-step-${step.seq}',
            name: step.stageName,
            stageIndex: step.seq - 1,
          ),
      ],
      unattachedHint:
          'No route yet — use Author route below, so stages and '
          'yields have a route to describe.',
      parts: _plannableParts(),
      // Alloy and the sheet's material are one thing: the panel shows the
      // part's Alloy cell and is not given a picker of its own.
      alloy: _alloyNow,
      // Grade is a property column like any other; the panel shows it.
      grade: _propertyNow('grade'),
      // One thickness in two places: the part's Thickness cell, edited from
      // either side.
      // A blank Thickness cell says nothing — handing the panel '' made it
      // read the part's thickness as 0 and wipe the one typed there.
      thickness: _cellNow(SheetBindsTo.variation('Thickness')).trim().isEmpty
          ? null
          : _cellNow(SheetBindsTo.variation('Thickness')),
      onThicknessChanged: _setThickness,
      // The die's liner cuts the sheet into strips; the rest is edge trim.
      dieLabel: rawDie == null
          ? null
          : rawDie.toolCode.trim().isEmpty
          ? '(no code)'
          : rawDie.toolCode.trim(),
      linerSizeMm: (rawDie?.linerSizeNm ?? 0) > 0
          ? rawDie!.linerSizeNm! / 1e6
          : null,
      saving: _rawSaving,
      onDirtyChanged: (changed) {
        // A held draft is unsaved even when the panel is back to what it
        // opened with.
        final dirty = changed || _rawFromDraft;
        if (mounted && dirty != _rawDirty) setState(() => _rawDirty = dirty);
      },
      onDraftSource: (read, alive) {
        if (alive) {
          _rawDraft = read;
        } else if (identical(_rawDraft, read)) {
          _rawDraft = null;
        }
      },
      onPagerSource: (next, alive) {
        if (alive) {
          _rawNextPage = next;
        } else if (identical(_rawNextPage, next)) {
          _rawNextPage = null;
        }
      },
      onSave: (saved) => unawaited(_saveRawSheet(saved)),
      // Only with something to throw away: there is no edit mode to leave.
      onCancel: _rawEditing && _rawDirty
          ? () => setState(() {
              _dropRawDraft();
              _rawDirty = false;
              _rawEpoch += 1;
            })
          : null,
    );

    final strip = SheetStep.noTab(
      Container(
        key: const ValueKey<String>('raw_panel_closed'),
        width: 44,
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          border: Border(left: BorderSide(color: SoftErpTheme.border)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 8),
            IconButton(
              key: const ValueKey<String>('raw_panel_open'),
              tooltip: 'Open the raw sheet & strips',
              onPressed: () => setState(() => _rawPanelOpen = true),
              icon: const Icon(Icons.keyboard_double_arrow_left_rounded),
            ),
            if (_altPressed) ...[
              const SizedBox(height: 4),
              const KeyTipBadge(label: 'Alt+M'),
            ],
            const SizedBox(height: 8),
            RotatedBox(
              quarterTurns: 1,
              child: Text(
                'Raw material',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final shown = _rawPanelShown;
    // Folded — by its button, or a window under 1500 wide — while editing:
    // the panel is kept, hidden, so folding is not a way to lose the edits.
    // The open panel sits at the same place in the tree either way, so
    // hiding it does not rebuild it from nothing.
    if (!shown && !_rawEditing) return strip;
    return Stack(
      children: [
        Offstage(offstage: !shown, child: _rawPanelFrame(part, panel)),
        if (!shown) strip,
      ],
    );
  }

  Widget _rawPanelFrame(ItemDefinition? part, Widget panel) {
    final name = part == null
        ? _partLabelNow
        : partNameWithNo(
            part.displayName.trim().isEmpty
                ? part.name
                : part.displayName.trim(),
            part.partNo,
            part.partNoSuffix,
          );
    return Container(
      key: const ValueKey<String>('raw_panel'),
      width: _rawPanelWidth,
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        border: Border(left: BorderSide(color: SoftErpTheme.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Headings are clicked; Tab goes through what is typed — here only
          // the die, which is a step of its own.
          Padding(
            padding: const EdgeInsets.fromLTRB(
              SheetStyle.cardPadding,
              10,
              8,
              6,
            ),
            child: Row(
              children: [
                SheetStep.noTab(SheetStyle.iconTile(Icons.grid_on_rounded)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    // Which die it is for: the die tab open under Die
                    // Process Master (owner, 2026-12-04).
                    _rawDieId == null
                        ? 'Raw material'
                        : 'Raw material · ${_rawDieCode(_rawDieId!)}',
                    key: const ValueKey<String>('raw_title'),
                    overflow: TextOverflow.ellipsis,
                    style: SheetStyle.sectionTitle,
                  ),
                ),
                const SizedBox(width: 6),
                SheetStep.noTab(
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_rawEditing && _rawDirty) ...[
                        Tooltip(
                          message:
                              'Not saved yet — Save raw sheet at the bottom '
                              'writes it. Save part does not.',
                          child: SheetStyle.unsavedPill(
                            key: const ValueKey<String>('raw_unsaved'),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      _rollButton(
                        key: 'raw_roll',
                        what: 'raw material',
                        rolled: _rawRolled,
                        onPressed: () =>
                            setState(() => _rawRolled = !_rawRolled),
                      ),
                      IconButton(
                        key: const ValueKey<String>('raw_panel_close'),
                        tooltip: 'Fold the raw sheet panel',
                        onPressed: () => setState(() => _rawPanelOpen = false),
                        icon: const Icon(
                          Icons.keyboard_double_arrow_right_rounded,
                        ),
                      ),
                      if (_altPressed) ...[
                        const SizedBox(width: 4),
                        const KeyTipBadge(label: 'Alt+M'),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (part == null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                SheetStyle.cardPadding,
                0,
                SheetStyle.cardPadding,
                8,
              ),
              child: Text(
                'Save the part to plan its raw sheet.',
                style: SheetStyle.hint,
              ),
            ),
          const Divider(height: 1),
          // Rolled up, it keeps its place and its state — Offstage, at a
          // sliver of the room — so rolling is never a way to lose an edit.
          Flexible(
            flex: _rawRolled ? 1 : 1000,
            child: _rolled(
              _rawRolled,
              // Knows when the cursor is in here: the other masters fold.
              Focus(
                focusNode: _rawFocusNode,
                onFocusChange: _onRawFocus,
                child: SheetStep(
                  key: const ValueKey<String>('raw_step'),
                  // Only a saved part's open die has a raw sheet to type
                  // into; with no die it is view only and Tab passes it by.
                  flow: _rawDieId == null || (part == null && !_rawEditing)
                      ? null
                      : _flow,
                  id: _rawStep,
                  actions: _rawStepActions(),
                  child: part == null && !_rawEditing
                      // Drawn so the shape of the step is visible, but not
                      // usable until there is a part to store it on.
                      ? IgnorePointer(
                          child: Opacity(opacity: 0.5, child: panel),
                        )
                      // The same panel in the same place either way, so the
                      // cover coming off does not rebuild it.
                      : Stack(
                          fit: StackFit.passthrough,
                          children: [
                            IgnorePointer(ignoring: _rawLoading, child: panel),
                            if (_rawLoading) _rawLoadingCover(),
                          ],
                        ),
                ),
              ),
            ),
          ),
          if (_photosInColumn) ...[
            const Divider(height: 1),
            SheetStep.noTab(
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  SheetStyle.cardPadding,
                  8,
                  8,
                  6,
                ),
                child: Row(
                  children: [
                    SheetStyle.iconTile(Icons.photo_library_outlined),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text('Photos', style: SheetStyle.sectionTitle),
                    ),
                  ],
                ),
              ),
            ),
            Flexible(
              flex: 1000,
              child: SheetStep.noTab(
                _PartPhotosSection(
                  key: const ValueKey<String>('part_photos_section'),
                  partId: part?.id,
                  partName: name,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Raw material, [rolled] up or not. Rolled, it is laid out
  /// at a size it fits (it would overflow the sliver it is given) and not
  /// drawn; the widgets stay the same either way, so their state does too.
  Widget _rolled(bool rolled, Widget child) => Offstage(
    offstage: rolled,
    child: OverflowBox(
      alignment: Alignment.topCenter,
      minHeight: rolled ? 0 : null,
      maxHeight: rolled ? 640 : null,
      child: child,
    ),
  );

  /// A section's chevron: up rolls it to its heading, down opens it again.
  Widget _rollButton({
    required String key,
    required String what,
    required bool rolled,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      key: ValueKey<String>(key),
      tooltip: rolled ? 'Roll $what down' : 'Roll $what up',
      onPressed: onPressed,
      icon: Icon(
        rolled ? Icons.expand_more_rounded : Icons.expand_less_rounded,
        size: 24,
      ),
    );
  }

  /// Raw material as a keyboard step: Tab through a page, past its last
  /// field to the next page, past Review to "Save raw material?", then on.
  SheetStepActions _rawStepActions() => SheetStepActions(
    title: () => 'Save raw material?',
    isDirty: () => _rawEditing && _rawDirty,
    save: () async {
      final read = _rawDraft;
      if (read == null) return true;
      // No part yet: held with the row, which is all a save can do.
      if (_livePart == null) return _holdRawForRow(read());
      await _saveRawSheet(read());
      return mounted && !_rawDirty;
    },
    discard: () => setState(() {
      _dropRawDraft();
      _rawDirty = false;
      _rawEpoch += 1;
    }),
    isLocked: () => !_rawEditing,
    // Enter on it: a die is what opens it.
    unlock: () {
      if (_livePart != null)
        _toast(_rawPickDieReason(_livePart), isError: true);
    },
    nextPage: () => _rawNextPage?.call() ?? false,
  );

  /// Reads [partId]'s route — the active one, else the newest draft, which is
  /// the order the service answers in. A build with no route service, or a
  /// read that fails, leaves the part unrouted rather than throwing.
  ///
  /// From this computer's copy first, so the route shows the moment the part
  /// opens (Docs/architecture/18-local-first-writes.md); then one quiet read
  /// of the server, which changes the route shown only if the server's is a
  /// different one (another version, status or steps).
  Future<void> _loadRoute(int partId) async {
    // Read inside a guard, as before: a screen with no route service (a
    // test, a build without routes) shows the part as unrouted.
    final ProcessRouteService service;
    final List<PartRoute>? local;
    try {
      service = context.read<ProcessRouteService>();
      local = await service.localRoutesFor(partId);
    } catch (_) {
      if (mounted && _livePart?.id == partId) setState(() => _route = null);
      return;
    }
    if (local != null) {
      if (!mounted || _livePart?.id != partId) return;
      setState(() => _route = local!.firstOrNull);
    }
    if (partId < 0 ||
        await PendingOverlay.instance.hasUnsettledWrite('local_items', partId)) {
      return;
    }
    PartRoute? route;
    try {
      final routes = await service
          .routesFor(partId)
          .timeout(const Duration(seconds: 10));
      route = routes.firstOrNull;
    } catch (_) {
      // Offline or slow: what the copy showed stands. With no copy, the part
      // shows as unrouted, as before.
      if (local != null) return;
      route = null;
    }
    if (!mounted || _livePart?.id != partId) return;
    if (await PendingOverlay.instance.hasUnsettledWrite('local_items', partId)) {
      return;
    }
    if (local != null && _sameRoute(_route, route)) return;
    setState(() => _route = route);
  }

  static bool _sameRoute(PartRoute? a, PartRoute? b) {
    if (a == null || b == null) return a == b;
    String steps(PartRoute r) => [
      for (final s in r.steps)
        '${s.seq}:${s.stageId}:${s.machineId}:${s.dieId}:${s.notes}',
    ].join('|');
    return a.id == b.id &&
        a.version == b.version &&
        a.status == b.status &&
        a.note == b.note &&
        steps(a) == steps(b);
  }

  /// Writes a raw sheet left unsaved on [partId] when the cursor moved off
  /// that part, and says so — the panel on screen is the new part's now.
  Future<void> _saveRawSheetOn(
    int partId,
    PenPaperBaseline baseline, {
    int? dieId,
  }) async {
    if (!mounted) return;
    final items = context.read<ItemsProvider>();
    final part = items.findById(partId);
    final name = part == null
        ? 'part #$partId'
        : (part.displayName.trim().isEmpty ? part.name : part.displayName);
    // No form picked: nothing to record — the Sheet it opened on is not one.
    if (!baseline.formChosen) {
      _toast(
        'The raw sheet for $name was not saved: no form was picked.',
        isError: true,
      );
      return;
    }
    if (dieId != null) {
      final plan = await items.saveDieRawPlan(partId, dieId, baseline);
      if (!mounted) return;
      _toast(
        plan == null
            ? 'The die\'s raw sheet for $name did not save: '
                  '${items.errorMessage ?? 'try again from that part'}.'
            : 'Raw material saved for the die on $name.',
        isError: plan == null,
      );
      return;
    }
    final saved = await items.setItemPenPaperBaseline(partId, baseline);
    if (!mounted) return;
    _toast(
      saved == null
          ? 'The raw sheet for $name did not save: '
                '${items.errorMessage ?? 'try again from that part'}.'
          : 'Raw material saved on $name.',
      isError: saved == null,
    );
  }

  /// "Save" on a part still being typed: there is nothing to write to yet,
  /// so the plan is held for (row, die) and written when the part is saved.
  bool _holdRawForRow(PenPaperBaseline baseline) {
    final dieId = _rawDieId;
    if (dieId == null || !_rawEditing) return false;
    if (!baseline.formChosen) {
      _toast(
        'Pick the raw material\'s form — Sheet, Strip, Coil or Roll — first.',
        isError: true,
      );
      return false;
    }
    setState(() {
      _rawDrafts[(_cursorRowKey, dieId)] = baseline;
      _rawFromDraft = true;
      _rawDirty = true;
      // The panel reopens on what is held, so the two cannot differ.
      _rawEpoch++;
    });
    _toast(
      'Raw material for ${_rawDieCode(dieId)} is held — it is saved with '
      'the part.',
    );
    return true;
  }

  Future<void> _saveRawSheet(PenPaperBaseline baseline) async {
    final opened = _livePart;
    if (opened == null) {
      _holdRawForRow(baseline);
      return;
    }
    if (_rawSaving) return;
    // The panel's Save is off until a form is picked; the keyboard's Save
    // comes here too, and is held the same way (owner, 2026-11-25).
    if (!baseline.formChosen) {
      _toast(
        'Pick the raw material\'s form — Sheet, Strip, Coil or Roll — first.',
        isError: true,
      );
      return;
    }
    final items = context.read<ItemsProvider>();
    setState(() => _rawSaving = true);
    // A thickness typed in the panel went into the part's row; it is saved
    // with the plan rather than waiting for the cursor to leave the row.
    // commitRow turns an edited saved row into an update of its part — or,
    // when its alloy or thickness changed and the answer was "Make a new
    // part", into a new part.
    final sheet = _controller.groupItemController;
    if (sheet.draft.isDirtySinceSave) {
      await _controller.commitRow(sheet.row);
      if (!mounted) return;
      if (sheet.draft.isDirtySinceSave) {
        // The row did not save — refused, or the question answered Cancel.
        // The plan belongs to that row's part, so it waits with it.
        setState(() => _rawSaving = false);
        _toast(
          _controller.statusBarMessage.isEmpty
              ? 'The part did not save, so its raw sheet waits.'
              : _controller.statusBarMessage,
          isError: true,
        );
        return;
      }
    }
    // Read AFTER the row saved: a row made into a new part is that part now.
    final part = _livePart;
    if (part == null) {
      setState(() => _rawSaving = false);
      return;
    }
    if (part.id != opened.id) {
      // "Make a new part": a whole new part. The plan on the panel was the
      // opened part's, so it is not saved onto the new one — it starts with
      // an empty raw sheet, to be filled for itself.
      setState(() {
        _rawSaving = false;
        _rawDirty = false;
      });
      _toast(
        'Made a new ${part.name}. Its raw sheet starts empty — the one '
        'shown was ${opened.name}\'s and stays with it.',
      );
      return;
    }
    final dieId = _rawDieId;
    if (dieId != null) {
      // A die's plan: written for that die, the part's own left as it is.
      final plan = await items.saveDieRawPlan(part.id, dieId, baseline);
      if (!mounted) return;
      setState(() {
        _rawSaving = false;
        if (plan != null) {
          _diePlans = {...?_diePlans, dieId: plan};
          _dropRawDraft();
          _rawDirty = false;
        }
      });
      _toast(
        plan == null
            ? (items.errorMessage ?? 'The die\'s raw sheet did not save.')
            : 'Raw material saved for ${_dieLabel(dieId)} on ${part.name}.',
        isError: plan == null,
      );
      return;
    }
    final saved = await items.setItemPenPaperBaseline(part.id, baseline);
    if (!mounted) return;
    setState(() {
      _rawSaving = false;
      // A failed save stays in edit mode, so what was typed is not lost.
      if (saved != null) {
        _rawDirty = false;
      }
    });
    _toast(
      saved == null
          ? (items.errorMessage ?? 'The raw sheet did not save.')
          : 'Raw material saved on ${saved.displayName.isEmpty ? saved.name : saved.displayName}.',
      isError: saved == null,
    );
  }

  /// Parts with a blank size, this one first — what the cut plan can be laid
  /// out for. The items screen offers the same list.
  List<SheetPart>? _plannableCache;
  List<ItemDefinition>? _plannableFrom;
  int? _plannableFor;

  List<SheetPart> _plannableParts() {
    final current = _livePart?.id;
    // Built on every rebuild — every keystroke — from the whole catalogue.
    // The provider swaps its list on any change, so identity says when.
    final all = context.read<ItemsProvider>().items;
    final cached = _plannableCache;
    if (cached != null &&
        identical(all, _plannableFrom) &&
        current == _plannableFor) {
      return cached;
    }
    _plannableFrom = all;
    _plannableFor = current;
    final parts = [
      for (final item in all)
        if (!item.isArchived && item.hasBlankSize)
          SheetPart(
            id: item.id,
            name: item.displayName.trim().isEmpty
                ? item.name
                : item.displayName,
            widthMm: item.blankWidthMm,
            heightMm: item.blankHeightMm,
          ),
    ];
    parts.sort((a, b) {
      if (a.id == current) return -1;
      if (b.id == current) return 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return _plannableCache = parts;
  }

  Future<void> _loadRailPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final collapsed = prefs.getBool(_railPrefKey) ?? false;
      if (mounted && collapsed != _railCollapsed) {
        setState(() => _railCollapsed = collapsed);
      }
    } catch (_) {
      // No preferences store (a test host): the rail simply starts open.
    }
  }

  Future<void> _setRailCollapsed(bool collapsed) async {
    setState(() => _railCollapsed = collapsed);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_railPrefKey, collapsed);
    } catch (_) {}
  }

  /// The rail folded to a strip of section icons: hover for the name, tap to
  /// go there, the chevron at the top opens it again.
  Widget _collapsedRail() {
    final sections = _sections;
    return Container(
      key: const ValueKey<String>('rail_collapsed'),
      width: 56,
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        border: Border(right: BorderSide(color: SoftErpTheme.border)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 8),
          IconButton(
            key: const ValueKey<String>('rail_expand'),
            tooltip: 'Open the side column',
            onPressed: () => _setRailCollapsed(false),
            icon: const Icon(Icons.keyboard_double_arrow_right_rounded),
          ),
          const Divider(height: 16),
          for (final section in sections)
            Tooltip(
              message: section.title,
              child: IconButton(
                key: ValueKey<String>('rail_icon_${section.id}'),
                onPressed: () => _goTo(section.id),
                isSelected: _controller.activeSection == section.id,
                icon: Icon(
                  section.icon,
                  color: _controller.activeSection == section.id
                      ? SoftErpTheme.accentInk
                      : SoftErpTheme.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _pinnedPart(),
        Expanded(
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
            child: _tree(),
          ),
        ),
      ],
    );
  }

  static const List<String> _sectionIds = [
    'group_item',
    'client_vendor',
    'die_master',
    'machine_master',
  ];

  /// Every section on one page, nested like a file tree. The nesting is the
  /// part's own (loaded from it, re-arranged by drag and drop or the indent
  /// buttons) and it is data: Die under Client links that client to these
  /// dies, Machine under Die links the machines to the dies, and so on.
  ///
  /// Every section shows: Developed For too, for an in-house part — its tick
  /// is in it. Kept as the one place a section could be left out; whatever
  /// was nested under one shows under its parent, so the tree has no gap.
  bool _visible(String id) => true;

  /// Where [id] shows: its parent, or the nearest visible ancestor.
  String _shownParentOf(String id) {
    var at = _parentOf[id] ?? 'group_item';
    while (at != 'group_item' && !_visible(at)) {
      at = _parentOf[at] ?? 'group_item';
    }
    return at;
  }

  List<String> _childrenOf(String id) => [
    for (final child in _sectionIds)
      if (child != 'group_item' &&
          _visible(child) &&
          _shownParentOf(child) == id)
        child,
    // Routing is the machines' own: always directly under them, after
    // whatever else is nested there, and wherever they are moved. It is not
    // part of the stored nesting (the server keeps only the four record
    // sections), so it is never dragged and nothing is nested under it.
    if (id == 'machine_master') 'routing',
  ];

  /// [id] and everything nested under it.
  Set<String> _subtree(String id) {
    final out = <String>{id};
    var grew = true;
    while (grew) {
      grew = false;
      for (final child in _sectionIds) {
        if (child == 'group_item' || out.contains(child)) continue;
        if (out.contains(_parentOf[child])) {
          out.add(child);
          grew = true;
        }
      }
    }
    return out;
  }

  bool _canNest(String child, String parent) =>
      child != 'group_item' &&
      child != parent &&
      _parentOf[child] != parent &&
      !_subtree(child).contains(parent);

  void _nest(String child, String parent) {
    if (!_canNest(child, parent)) return;
    setState(() {
      _parentOf = {..._parentOf, child: parent};
      _collapsed.remove(parent);
    });
  }

  /// One level out: becomes a sibling of its parent.
  void _outdent(String id) {
    final parent = _parentOf[id];
    if (parent == null || parent == 'group_item') return;
    _nest(id, _parentOf[parent] ?? 'group_item');
  }

  /// One level in: becomes a child of the sibling just above it.
  String? _siblingAbove(String id) {
    final siblings = _childrenOf(_shownParentOf(id));
    final at = siblings.indexOf(id);
    return at > 0 ? siblings[at - 1] : null;
  }

  /// Follows the part's stored nesting, unless a change is waiting to be
  /// saved here.
  ///
  /// Loaded once per part, it used to be: a nesting changed in another window
  /// never showed, and saving this one's then quietly put the old one back.
  void _syncTreeFromPart() {
    final part = _livePart;
    if (part == null || _treeDirty) return;
    final stored = {..._defaultTree, ...?part.sectionTree};
    if (part.id == _treeLoadedFor && mapEquals(stored, _savedTree)) return;
    _treeLoadedFor = part.id;
    _parentOf = Map<String, String>.of(stored);
    _savedTree = Map<String, String>.of(stored);
  }

  Future<void> _saveTree() async {
    final part = _livePart;
    if (part == null || _savingTree) return;
    setState(() => _savingTree = true);
    final items = context.read<ItemsProvider>();
    final saved = await items.saveSectionTree(part.id, Map.of(_parentOf));
    if (!mounted) return;
    setState(() {
      _savingTree = false;
      if (saved != null) {
        _savedTree = Map<String, String>.of(_parentOf);
        _treeLoadedFor = saved.id;
      }
    });
    _toast(
      saved == null
          ? (items.errorMessage ?? 'The section layout did not save.')
          : 'Section layout saved — the part\'s client, dies and machines now follow it.',
      isError: saved == null,
    );
  }

  Widget _tree() {
    _syncTreeFromPart();
    // Half the step when room is short: three levels at 28 px took 84 px from
    // the die and machine forms, which then wrapped and cut their helpers.
    // Read from the window, not a LayoutBuilder — the sections below hold
    // reorderable lists, which a LayoutBuilder above them breaks.
    final width = MediaQuery.sizeOf(context).width;
    final indent = _rawPanelShown || width < 1300
        ? _TreeNode.compactIndent
        : _TreeNode.wideIndent;
    final nodes = <Widget>[];
    void visit(String id, int depth, List<bool> continues, bool isLast) {
      final collapsed = _collapsed.contains(id);
      nodes.add(
        _TreeNode(
          indent: indent,
          depth: depth,
          continues: continues,
          isLast: isLast,
          child: _dropTarget(id, _sectionFor(id, collapsed: collapsed)),
        ),
      );
      // Folding a section folds only that section: what is nested under it
      // stays on the page.
      final kids = _childrenOf(id);
      for (var i = 0; i < kids.length; i += 1) {
        visit(
          kids[i],
          depth + 1,
          // Below the root, a line keeps running for every ancestor that still
          // has a sibling to come — the `│` in a file tree.
          depth == 0 ? const [] : [...continues, !isLast],
          i == kids.length - 1,
        );
      }
    }

    visit('group_item', 0, const [], true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [if (_treeDirty) SheetStep.noTab(_treeDirtyBar()), ...nodes],
    );
  }

  Widget _treeDirtyBar() {
    final saved = _livePart != null;
    return Container(
      key: const ValueKey<String>('tree_dirty_bar'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(
        color: SoftErpTheme.warningBg,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        border: Border.all(color: SoftErpTheme.warningBorder),
      ),
      child: Row(
        children: [
          Icon(
            Icons.account_tree_outlined,
            size: 18,
            color: SoftErpTheme.warningText,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              saved
                  ? 'Section layout changed — save it so this part\'s client, dies and machines follow it.'
                  : 'Section layout changed — it is saved with the part.',
              style: TextStyle(
                fontSize: 14,
                color: SoftErpTheme.warningText,
              ),
            ),
          ),
          TextButton(
            key: const ValueKey<String>('tree_undo'),
            onPressed: () => setState(() => _parentOf = Map.of(_savedTree)),
            child: const Text('Undo', style: TextStyle(fontSize: 14)),
          ),
          if (saved)
            SheetSaveButton(
              buttonKey: const ValueKey<String>('tree_save'),
              label: 'Save Section Layout',
              isLoading: _savingTree,
              onPressed: _saveTree,
            ),
        ],
      ),
    );
  }

  /// Every section is somewhere another can be dropped — "nest under this".
  Widget _dropTarget(String id, Widget child) {
    if (id == 'routing') return child;
    return DragTarget<String>(
      onWillAcceptWithDetails: (details) => _canNest(details.data, id),
      onAcceptWithDetails: (details) => _nest(details.data, id),
      builder: (context, candidates, rejected) {
        final hovering = candidates.isNotEmpty;
        final refused = rejected.isNotEmpty;
        if (!hovering && !refused) return child;
        return Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
            border: Border.all(
              color: hovering ? SoftErpTheme.accent : SoftErpTheme.dangerText,
              width: 2,
            ),
          ),
          child: child,
        );
      },
    );
  }

  /// The External party tick, by click or Alt+E. Ticked, the section opens
  /// at once on its companies (owner, 2026-11-27: "it needs to expand
  /// directly") — folded, the tick changed nothing anyone could see.
  void _setExternal(bool external) {
    _controller.setExternal(external);
    if (external && _collapsed.contains('client_vendor')) {
      setState(() => _collapsed.remove('client_vendor'));
    }
  }

  void _toggle(String id) => setState(() {
    if (!_collapsed.remove(id)) _collapsed.add(id);
  });

  /// The rail is a table of contents: open the section (and every one it is
  /// nested in) and bring it into view.
  void _goTo(String id) {
    // A folded section no longer hides what is nested under it, so only the
    // one asked for needs opening.
    setState(() => _collapsed.remove(id));
    _controller.setActiveSection(id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _sectionKeys[id]?.currentContext;
      if (target == null || !mounted) return;
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    });
  }

  // --- per-section edit / save / clear ---------------------------------------

  Future<void> _clearSection(String id) async {
    final part = _livePart;
    final (title, detail) = switch (id) {
      'client_vendor' => (
        'Clear who this part was developed for?',
        'Removes the company, the quotation and the people ticked on this part. '
            'The company and its people stay in the clients master.',
      ),
      'die_master' => (
        'Take every die off this part?',
        'The dies stay in the die master — only their link to this part goes.',
      ),
      _ => (
        'Take every machine off this part?',
        'The machines stay in the machine master. The route is left as it is.',
      ),
    };
    final ok = await showConfirmDialog(
      context,
      title: title,
      message: detail,
      confirmLabel: 'Clear',
      cancelLabel: 'Keep',
    );
    if (!ok || !mounted) return;

    String? error;
    if (id == 'client_vendor') {
      if (part == null) {
        _controller.clearDeal();
      } else {
        final items = context.read<ItemsProvider>();
        final saved = await items.setItemDevelopedFor(
          part.id,
          DevelopedFor.empty,
        );
        if (!mounted) return;
        if (saved == null) {
          error = items.errorMessage ?? 'That did not clear.';
        } else {
          _controller.dealClearedOnServer();
        }
      }
    } else if (id == 'die_master') {
      if (part == null) {
        setState(_stagedDies.clear);
      } else {
        error = await _setDies(const []);
      }
    } else {
      if (part == null) {
        setState(_stagedMachines.clear);
      } else {
        error = await _setMachines(const []);
      }
    }
    if (!mounted) return;
    _toast(error ?? 'Cleared.', isError: error != null);
  }

  /// What a folded section shows instead of its body: everything entered, as
  /// label–value pairs on one line, with the date and time of anything that
  /// was stamped. A pair with no label is the record's own name (a die's
  /// code, a machine's number). An empty section is one plain sentence.
  List<(String?, String)> _sectionSummary(String id) {
    final out = <(String?, String)>[];
    void add(String? label, Object? value) {
      final text = value?.toString().trim() ?? '';
      if (text.isNotEmpty) out.add((label, text));
    }

    String? cell(SheetController sheet, String binds) {
      final column = sheet.sheetDef.columnBoundTo(binds);
      if (column == null) return null;
      final value = sheet.draft.get(column.id);
      return value?.optionLabel ??
          value?.textValue ??
          value?.intValue?.toString();
    }

    String? money(double? amount) => amount == null ? null : rupeeStamp(amount);
    String? stamp(DateTime? at) => at == null ? null : partStamp(at);

    switch (id) {
      case 'client_vendor':
        if (!_controller.isExternal)
          return const [(null, 'Developed for: Self')];
        final partyColumn = _controller.clientVendorController.sheetDef
            .columnBoundTo(SheetBindsTo.developedForParty);
        String nameOf(SheetDraft deal) => partyColumn == null
            ? ''
            : (deal.get(partyColumn.id)?.optionLabel ?? '').trim();
        final companies = [
          for (var i = 0; i < _controller.dealTabCount; i += 1)
            if (nameOf(_controller.dealTabAt(i)).isNotEmpty)
              _controller.dealTabAt(i),
        ];
        if (companies.isEmpty) return const [(null, 'No company chosen yet')];
        // Each company as dies are listed: its name, then what it quoted and
        // when; the people only for the open one, whose are listed.
        for (final deal in companies) {
          out.add((null, nameOf(deal)));
          add(
            'Quotation',
            money(_moneyOf(deal, SheetBindsTo.developedForQuotation)),
          );
          add('Recorded', stamp(_storedDealOf(deal)?.at));
        }
        add('Cost', money(_moneyBoundTo(SheetBindsTo.developedForCost)));
        final people = _controller.peopleController;
        final tick = people.sheetDef.columnBoundTo(
          SheetBindsTo.personDealtWith,
        );
        final name = people.sheetDef.columnBoundTo(SheetBindsTo.personName);
        final role = people.sheetDef.columnBoundTo(
          SheetBindsTo.personDesignation,
        );
        final dealtWith = <String>[
          for (final d in people.drafts)
            if (tick != null && name != null && d.get(tick.id)?.intValue == 1)
              [
                (d.get(name.id)?.textValue ?? '').trim(),
                if (role != null)
                  (d.get(role.id)?.optionLabel ??
                          d.get(role.id)?.textValue ??
                          '')
                      .trim(),
              ].where((p) => p.isNotEmpty).join(', '),
        ].where((p) => p.isNotEmpty);
        if (companies.length == 1) add('Dealt with', dealtWith.join('; '));
      case 'die_master':
        final dies = [
          for (final d in _livePart?.dies ?? const <ItemDieLink>[]) (d, false),
          for (final d in _stagedDies) (heldDieLink(d), true),
        ];
        if (dies.isEmpty) return const [(null, 'No dies yet')];
        // The same lines the item report prints.
        for (final (die, held) in dies) {
          out.addAll(dieLines(die, held: held));
        }
      case 'machine_master':
        final groups = context.read<GroupsProvider>();
        final machines = [
          for (final m in _livePart?.machines ?? const <ItemMachineLink>[])
            (m, false),
          for (final m in _stagedMachines)
            (
              heldMachineLink(
                m,
                typeName: m.groupId == null
                    ? ''
                    : groups.findById(m.groupId!)?.name ?? '',
              ),
              true,
            ),
        ];
        if (machines.isEmpty) return const [(null, 'No machines yet')];
        for (final (machine, held) in machines) {
          out.addAll(machineLines(machine, held: held));
        }
      case 'routing':
        // As the dies list held ones: stages being laid out show folded too
        // (user, 2026-11-24 — a folded Routing said "No route yet" over a
        // route on screen).
        final route = _route;
        final panel = _showRoutePanel ? _routePanelKey.currentState : null;
        final laidOut = panel?.stageNamesOnScreen ?? const <String>[];
        final unsaved = panel != null && panel.isDirty && laidOut.isNotEmpty;
        if (route == null && !unsaved) {
          return const [(null, 'No route yet')];
        }
        if (route != null) {
          out.add((null, route.title));
          add('Version', 'v${route.version}');
          add('Status', switch (route.status) {
            RouteStatus.active => 'Active',
            RouteStatus.draft => 'Draft',
            RouteStatus.retired => 'Retired',
          });
          add(
            '${route.steps.length} ${route.steps.length == 1 ? 'stage' : 'stages'}',
            route.steps.map((step) => step.stageName).join(' → '),
          );
        }
        if (unsaved) {
          if (route == null) out.add((null, 'Route not saved yet'));
          add(route == null ? 'Stages' : 'Unsaved change', laidOut.join(' → '));
        }
      default:
        final sheet = _controller.groupItemController;
        final nameColumn =
            sheet.sheetDef.columnBoundTo(SheetBindsTo.name) ??
            sheet.sheetDef.itemColumn;
        add(
          'Group',
          nameColumn == null
              ? null
              : SheetEngine.groupPathString(
                  sheet.sheetDef,
                  sheet.draft,
                  nameColumn.id,
                ),
        );
        add('Part', cell(sheet, SheetBindsTo.name));
        add('Part No', cell(sheet, SheetBindsTo.partNo));
        add('Code', _partCodeNow);
        for (final column in sheet.sheetDef.columns) {
          if (!SheetBindsTo.isVariation(column.bindsTo)) continue;
          final value = sheet.draft.get(column.id);
          add(column.label, value?.optionLabel ?? value?.textValue);
        }
        final part = _livePart;
        add('Created', stamp(part?.createdAt));
        // Only when it says something the created stamp does not.
        if (part != null &&
            part.updatedAt.difference(part.createdAt).inMinutes.abs() >= 1) {
          add('Updated', stamp(part.updatedAt));
        }
        if (out.isEmpty) return const [(null, 'Nothing entered yet')];
    }
    return out;
  }

  /// The header controls of a section: move it, edit it, clear it.
  List<Widget> _sectionActions(String id, String heading) {
    // The part, and Routing (always under the machines), are not moved or
    // cleared from their bars.
    final root = id == 'group_item' || id == 'routing';
    final above = root ? null : _siblingAbove(id);
    final canOutdent = !root && (_parentOf[id] ?? 'group_item') != 'group_item';
    Widget action({
      required String key,
      required IconData icon,
      required String tip,
      VoidCallback? onPressed,
      Color? color,
    }) => IconButton(
      key: ValueKey<String>(key),
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      onPressed: onPressed,
      icon: Icon(icon, size: 20, color: onPressed == null ? null : color),
    );

    return [
      if (!root) ...[
        action(
          key: 'section_outdent_$id',
          icon: Icons.subdirectory_arrow_left_rounded,
          tip: canOutdent
              ? 'Move $heading one level out'
              : 'Already directly under the part',
          onPressed: canOutdent ? () => _outdent(id) : null,
        ),
        action(
          key: 'section_indent_$id',
          icon: Icons.subdirectory_arrow_right_rounded,
          tip: above == null
              ? 'Nothing above it at this level to nest under'
              : 'Nest $heading under the section above',
          onPressed: above == null ? null : () => _nest(id, above),
        ),
      ],
      // Not on the part itself: it was never pressable there. (The top bar's
      // Archive part was taken off the sheet too, owner 2026-11-25.)
      if (!root)
        action(
          key: 'section_clear_$id',
          icon: Icons.delete_outline_rounded,
          tip: 'Clear $heading for this part',
          onPressed: () => _clearSection(id),
          // Grey like the icons beside it and the × on a line; it asks
          // before it clears, so it need not shout.
        ),
    ];
  }

  Widget _sectionFor(String id, {required bool collapsed}) {
    switch (id) {
      case 'client_vendor':
        final tick = SheetStep.noTab(
          Align(
            widthFactor: 1,
            heightFactor: 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // A fixed box: the title bar sizes the heading by its
                // intrinsic width, and a bare Checkbox lays out a little
                // wider than it says — which sent the tick onto a second
                // line, and now would overflow the one line.
                SizedBox.square(
                  dimension: 40,
                  child: Checkbox(
                    key: const ValueKey<String>('developed_for_external'),
                    value: _controller.isExternal,
                    activeColor: SoftErpTheme.accent,
                    onChanged: (val) {
                      if (val != null) _setExternal(val);
                    },
                  ),
                ),
                Flexible(
                  child: Text(
                    'External party',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                ),
                if (_altPressed) ...[
                  const SizedBox(width: 4),
                  const KeyTipBadge(label: 'Alt+E'),
                ],
              ],
            ),
          ),
        );
        return _section(
          id: 'client_vendor',
          icon: Icons.storefront_rounded,
          heading: 'Developed For',
          // One line, the tick on it (owner, 2026-11-25). Unticked it reads
          // as a statement — "Developed For Self" — and there is nothing
          // under it, so the section takes one line. A Wrap, so a narrow
          // window puts the tick under rather than overflowing.
          // The gap is the tick's own padding, not the Wrap's spacing: a
          // Wrap leaves its spacing out of the width it asks for, so the
          // title bar gave it 12 px too few and the tick always wrapped.
          headingWidget: Wrap(
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text.rich(
                TextSpan(
                  text: 'Developed For',
                  children: [
                    if (!_controller.isExternal)
                      TextSpan(
                        text: ' Self',
                        style: TextStyle(color: SoftErpTheme.accentInk),
                      ),
                  ],
                ),
                key: _titleKey('client_vendor'),
                style: SheetStyle.sectionTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Padding(padding: const EdgeInsets.only(left: 12), child: tick),
            ],
          ),
          collapsed: collapsed,
          // The tick is on the title's line: room for it. Unticked there are
          // no chips at all, so the whole bar.
          titleShare: _controller.isExternal ? 0.7 : 1.0,
          trailing: _controller.isExternal
              ? MarginHealthBadge(
                  quotation: _moneyBoundTo(SheetBindsTo.developedForQuotation),
                  cost: _moneyBoundTo(SheetBindsTo.developedForCost),
                )
              : null,
          trailingEnd: _controller.isExternal ? _dealStampChip() : null,
          child: _controller.isExternal ? _partySheet() : null,
        );
      case 'die_master':
        return _section(
          id: 'die_master',
          icon: Icons.precision_manufacturing_rounded,
          heading: 'Die Process Master',
          collapsed: collapsed,
          trailing: _formHeading('die_heading', 'die_master', _dieHeading),
          child: _dieSheet(),
        );
      case 'machine_master':
        return _section(
          id: 'machine_master',
          icon: Icons.settings_suggest_rounded,
          heading: 'Machines',
          collapsed: collapsed,
          trailing: _formHeading(
            'machine_heading',
            'machine_master',
            _machineHeading,
          ),
          child: _machineSheet(),
        );
      case 'routing':
        return _section(
          id: 'routing',
          icon: Icons.route_rounded,
          heading: 'Routing',
          collapsed: collapsed,
          child: _routeSheet(),
        );
      default:
        return _section(
          id: 'group_item',
          icon: Icons.category_rounded,
          heading: 'Item Master',
          collapsed: collapsed,
          trailing: _identityChip(),
          trailingEnd: _stampChip(),
          child: _groupItemSheet(),
        );
    }
  }

  /// A die or machine form's heading, on the right of its section's title
  /// bar, drawn as Item Master's "Part code" chip is and starting where it
  /// starts: the bars end differently (the date beside the part code, the
  /// section buttons beside these), so right-aligning left them ragged.
  Widget? _formHeading(
    String key,
    String section,
    ({String label, String? value})? heading,
  ) {
    if (heading == null) return null;
    return _codeChip(heading.label, heading.value, key: ValueKey<String>(key));
  }

  /// "Part code: SADP48" — the words muted, the code bold in the accent; a
  /// code not there yet reads "assigned on save", muted.
  Widget _codeChip(String label, String? code, {Key? key}) {
    final none = code == null || code.isEmpty;
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: label,
              style: TextStyle(
                fontSize: 13,
                color: SoftErpTheme.textSecondary,
              ),
            ),
            TextSpan(
              text: none ? 'assigned on save' : code,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: none ? SoftErpTheme.textMuted : SoftErpTheme.accentInk,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The part, kept in view whichever section the rail is on.
  ///
  /// Switching to Dies has to keep saying which part they belong to. It also
  /// retires the strip's own pinned badge, which faked a frozen first column by
  /// jumping the scroll padding 0 to 190 mid-scroll and shoving every table
  /// sideways.
  Widget _pinnedPart() {
    final sheet = _controller.groupItemController.sheetDef;
    final draft = _controller.groupItemController.draft;
    final nameColumn =
        sheet.columnBoundTo(SheetBindsTo.name) ?? sheet.itemColumn;
    final value = nameColumn == null ? null : draft.get(nameColumn.id);
    final name = value?.optionLabel ?? value?.textValue;
    final path = nameColumn == null
        ? ''
        : SheetEngine.groupPathString(sheet, draft, nameColumn.id);
    final codeColumn = sheet.columnBoundTo(SheetBindsTo.partCode);
    final code = codeColumn == null
        ? null
        : draft.get(codeColumn.id)?.textValue;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        border: Border(bottom: BorderSide(color: SoftErpTheme.border)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: _controller.isSaved
                  ? SoftErpTheme.successBg
                  : SoftErpTheme.warningBg,
              borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
            ),
            child: Text(
              _controller.isSaved
                  ? 'SAVED #${_controller.savedItemId}'
                  : 'NEW RECORD',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: _controller.isSaved
                    ? SoftErpTheme.successText
                    : SoftErpTheme.warningText,
              ),
            ),
          ),
          const SizedBox(width: 12),
          if (path.isNotEmpty) ...[
            Flexible(
              child: Text(
                path,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Text('›', style: TextStyle(color: SoftErpTheme.textMuted)),
            ),
          ],
          Flexible(
            child: Text(
              (name == null || name.trim().isEmpty) ? 'Unnamed' : name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w900,
                color: (name == null || name.trim().isEmpty)
                    ? SoftErpTheme.textMuted
                    : SoftErpTheme.textPrimary,
              ),
            ),
          ),
          if (code != null && code.isNotEmpty) ...[
            const SizedBox(width: 12),
            Text(
              code,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: SoftErpTheme.accentInk,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Adds a top-level property to the sheet.
  ///
  /// Properties ARE the variation tree, so a column added here becomes a
  /// top-level property on every part the sheet writes — and is folded into
  /// the part code beside it, which is why a new one lands before the code
  /// rather than after.
  Future<void> _addProperty() async {
    final result = await showDialog<_NewProperty>(
      context: context,
      builder: (ctx) => const _AddPropertyDialog(),
    );

    if (!mounted || result == null) return;
    final provider = _sheetProps;
    if (provider == null) {
      // No store in this host (a test harness): a column for this session.
      _controller.groupItemController.addPropertyColumn(
        result.name,
        kind: _columnKindFor(result.kind),
      );
      return;
    }
    // Saved first, so the column is everyone's before anything is typed in
    // it. A name already on the sheet answers with that column.
    final saved = await provider.create(
      name: result.name,
      kind: result.kind,
      options: result.options,
    );
    if (!mounted) return;
    if (saved == null) {
      _toast(
        provider.errorMessage ?? 'The column was not added.',
        isError: true,
      );
      return;
    }
    _syncPropertyColumns();
    await _controller.loadReferenceData();
  }

  // --- the sheet's stored property columns --------------------------------

  static String _keyOf(String name) =>
      name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  /// A list and a free-text property are both a dropdown that takes a new
  /// value: what is typed joins the list for everyone, so the two differ only
  /// in what was picked when the column was added.
  static ColumnKind _columnKindFor(String kind) => switch (kind) {
    'material' => ColumnKind.material,
    'gauge' => ColumnKind.gauge,
    _ => ColumnKind.list,
  };

  /// The stored column [column] is, or null for one that is not stored
  /// (Alloy, Thickness, the identity columns).
  SheetProperty? _storedFor(ColumnDef column) {
    final binds = column.bindsTo;
    if (!SheetBindsTo.isVariation(binds)) return null;
    return _sheetProps?.byKey(SheetBindsTo.variationProperty(binds!));
  }

  /// Puts the stored columns on the sheet and takes off the ones removed.
  ///
  /// A column somebody has typed into and not saved stays until it is saved,
  /// rather than vanishing under them because another window removed it.
  ///
  /// A column it holds goes on even before a full read has succeeded — one
  /// just added here, say. Only removal waits for a successful read: an
  /// empty list that merely failed to load must not take columns off.
  void _syncPropertyColumns() {
    final provider = _sheetProps;
    if (provider == null) return;
    final sheet = _controller.groupItemController;
    final onSheet = <String, ColumnDef>{
      for (final column in sheet.sheetDef.columns)
        if (SheetBindsTo.isVariation(column.bindsTo))
          _keyOf(SheetBindsTo.variationProperty(column.bindsTo!)): column,
    };
    final stored = [...provider.properties]
      ..sort((a, b) => a.position.compareTo(b.position));
    for (final property in stored) {
      final existing = onSheet[property.key];
      if (existing == null) {
        sheet.addColumn(
          label: property.name,
          kind: _columnKindFor(property.kind),
          bindsTo: SheetBindsTo.variation(property.propertyName),
        );
      } else if (existing.label != property.name) {
        sheet.renameColumn(existing.id, property.name);
      }
    }
    final keep = {for (final property in stored) property.key};
    if (!provider.isLoaded) {
      _storedKeys = _storedKeys.union(keep);
      return;
    }
    for (final key in _storedKeys.difference(keep)) {
      final column = onSheet[key];
      if (column == null || _hasUnsavedTyping(column)) continue;
      sheet.removeColumn(column.id);
    }
    _storedKeys = keep;
  }

  bool _hasUnsavedTyping(ColumnDef column) {
    final sheet = _controller.groupItemController;
    for (var row = 0; row < sheet.rowCount; row += 1) {
      final draft = sheet.draftAt(row);
      final value = draft.get(column.id);
      if (value != null && value.isNotEmpty && draft.isDirtySinceSave) {
        return true;
      }
    }
    return false;
  }

  void _onSheetPropsChanged() {
    if (!mounted) return;
    _syncPropertyColumns();
    _onMastersChanged();
  }

  void _onOptionAdded(ColumnDef column, String label) {
    final property = _storedFor(column);
    if (property == null) return;
    unawaited(_sheetProps!.addOption(property.id, label));
  }

  /// The delete button on a value in a stored column's dropdown.
  ///
  /// The dropdown is the column's list plus every value a saved part
  /// carries, so a value still on a part cannot be deleted — it would be back
  /// on the next read. Drawn disabled, saying how many parts hold it.
  OptionRemoval? _optionRemovalFor(ColumnDef column, ColumnOption option) {
    final property = _storedFor(column);
    final provider = _sheetProps;
    if (property == null || provider == null) return null;
    // Gauges and materials are masters of their own, not this list.
    if (column.kind == ColumnKind.gauge || column.kind == ColumnKind.material) {
      return null;
    }
    final wanted = _keyOf(option.label);
    final parts = context
        .read<ItemsProvider>()
        .items
        .where((item) => !item.isArchived)
        .where((item) {
          final value = ItemSheetBinding.propertyValueOf(
            item,
            property.propertyName,
          );
          return value != null && _keyOf(value) == wanted;
        })
        .length;
    if (parts > 0) {
      return OptionRemoval.blocked(
        'On $parts saved part${parts == 1 ? '' : 's'} — change '
        '${parts == 1 ? 'it' : 'them'} first',
      );
    }
    return OptionRemoval(() async {
      final sure = await showConfirmDialog(
        context,
        title: 'Delete “${option.label}”?',
        message: 'It leaves the ${column.label} list for everyone.',
        confirmLabel: 'Delete',
      );
      if (!sure || !mounted) return false;
      final saved = await provider.removeOption(property.id, option.label);
      if (!mounted) return false;
      if (saved == null) {
        _toast(
          provider.errorMessage ?? 'The option was not deleted.',
          isError: true,
        );
        return false;
      }
      return true;
    });
  }

  Future<bool> _confirmRemoveColumn(ColumnDef column) async {
    if (_storedFor(column) == null) return true;
    return showConfirmDialog(
      context,
      title: 'Remove ${column.label} from the sheet?',
      message:
          'It goes for everyone, with its list of options. Parts keep '
          'the values they were saved with.',
      confirmLabel: 'Remove',
    );
  }

  void _onColumnRemoved(ColumnDef column) {
    final provider = _sheetProps;
    final property = _storedFor(column);
    if (provider == null || property == null) return;
    _storedKeys = {..._storedKeys}..remove(property.key);
    unawaited(() async {
      final done = await provider.remove(property.id);
      if (!done && mounted) {
        _toast(
          provider.errorMessage ?? 'The column was not removed.',
          isError: true,
        );
      }
    }());
  }

  void _onColumnRenamed(ColumnDef column, String label) {
    final property = _storedFor(column);
    if (property == null || property.name == label) return;
    unawaited(_sheetProps!.rename(property.id, label));
  }

  Future<void> _editOptions(ColumnDef column) async {
    final property = _storedFor(column);
    final provider = _sheetProps;
    if (property == null || provider == null) return;
    final result = await showDialog<_NewProperty>(
      context: context,
      builder: (ctx) => _AddPropertyDialog(editing: property),
    );
    if (!mounted || result == null) return;
    final saved = await provider.replaceOptions(property.id, result.options);
    if (!mounted) return;
    if (saved == null) {
      _toast(
        provider.errorMessage ?? 'The options were not saved.',
        isError: true,
      );
      return;
    }
    await _controller.loadReferenceData();
  }

  /// The part this screen is working on, as stored — null until it is saved.
  ///
  /// The die and machine sections key everything off this: with no part they
  /// hold what you enter and write it once the part exists.
  ItemDefinition? get _livePart {
    final id = _controller.savedItemId;
    if (id == null) return null;
    for (final item in context.read<ItemsProvider>().items) {
      if (item.id == id) return item;
    }
    return null;
  }

  String get _partCodeNow {
    final sheet = _controller.groupItemController.sheetDef;
    final column = sheet.columnBoundTo(SheetBindsTo.partCode);
    if (column == null) return '';
    return _controller.groupItemController.draft.get(column.id)?.textValue ??
        '';
  }

  /// The part's Alloy as the sheet shows it now — typed or picked, saved or
  /// not — so the raw sheet panel never names a different alloy.
  String get _alloyNow => _cellNow(SheetBindsTo.variation('Alloy'));

  /// What the cursor row's cell bound to [binds] holds now, saved or not.
  String _cellNow(String binds) {
    final column = _controller.groupItemController.sheetDef.columnBoundTo(
      binds,
    );
    if (column == null) return '';
    final value = _controller.groupItemController.draft.get(column.id);
    return (value?.optionLabel ?? value?.textValue ?? '').trim();
  }

  /// The cursor row's value for the property column called [key] (any case),
  /// or empty when there is no such column or nothing in it.
  String _propertyNow(String key) {
    for (final column in _controller.groupItemController.sheetDef.columns) {
      final binds = column.bindsTo;
      if (!SheetBindsTo.isVariation(binds)) continue;
      if (_keyOf(SheetBindsTo.variationProperty(binds!)) != _keyOf(key)) {
        continue;
      }
      return _cellNow(binds);
    }
    return '';
  }

  /// The open part's saved die with this id, or null.
  ItemDieLink? _savedDie(int dieId) {
    for (final die in _livePart?.dies ?? const <ItemDieLink>[]) {
      if (int.tryParse(die.id.trim()) == dieId) return die;
    }
    // Held from the master for the row's part, linked when it is saved.
    for (final die in _stagedExistingDies) {
      if (int.tryParse(die.id.trim()) == dieId) return die;
    }
    return null;
  }

  /// "die PT-2024", or "the die" when it has no code.
  String _dieLabel(int dieId) {
    final code = _savedDie(dieId)?.toolCode.trim() ?? '';
    return code.isEmpty ? 'the die' : 'die $code';
  }

  /// Reads every die's raw plan for the part — unless the sheet has moved on.
  Future<void> _loadDiePlans(int partId) =>
      _readDiePlans(partId, ++_planReadGeneration, 0);

  /// Which read of the die plans is the live one; an older one, still
  /// waiting to retry, stops when it sees a newer one started.
  int _planReadGeneration = 0;

  /// The quiet server check after the plans were shown from this computer's
  /// copy (Docs/architecture/18-local-first-writes.md).
  StreamSubscription<(int, Map<int, PenPaperBaseline>)>? _diePlansChecked;

  /// The server had newer plans for the open part: shown in place, with no
  /// spinner — unless the panel is being edited, when what is typed stands
  /// and the newer plan arrives with the replica.
  void _onDiePlansChecked((int, Map<int, PenPaperBaseline>) update) {
    final (partId, plans) = update;
    if (!mounted || partId != _rawPartId || _rawEditing) return;
    final pendingState = PendingOverlay.instance.stateOf('local_items', partId);
    if (pendingState == PendingState.waiting ||
        pendingState == PendingState.refused) {
      return;
    }
    setState(() {
      _diePlans = plans;
      _diePlansCached = null;
      _rawEpoch++;
    });
  }

  StreamSubscription<(int, int)>? _renumbered;

  /// A part saved here before the server had it has been numbered by the
  /// server (doc 18): the sheet and the sections below it keep the part under
  /// its new id, with whatever is being typed left as it is.
  void _onRenumbered((int, int) ids) {
    final (from, to) = ids;
    if (!mounted) return;
    _controller.renumber(from, to);
    setState(() {
      if (_rawPartId == from) _rawPartId = to;
      // A die made in the same Save, numbered: its tab and plan follow it.
      if (_rawDieId == from) _rawDieId = to;
      final plans = _diePlans;
      if (plans != null && plans.containsKey(from)) {
        _diePlans = {
          for (final e in plans.entries) (e.key == from ? to : e.key): e.value,
        };
      }
      if (_routeForPartId == from) _routeForPartId = to;
      if (_treeLoadedFor == from) _treeLoadedFor = to;
      if (_plannableFor == from) _plannableFor = to;
    });
  }

  /// Seconds until the next try, while a read that failed waits.
  int? _diePlansRetryIn;

  /// The wait before the next try; cancelled when the screen closes.
  Timer? _planRetry;

  /// This computer's copy of the part's die plans, shown — read only — until
  /// the server's answer replaces it.
  CachedDiePlans? _diePlansCached;

  /// Reads the part's die plans, and on a slow or lost connection keeps
  /// trying — 1, 2, 3, 5, 8, 13 s, then every 15 s — while the panel shows
  /// it is reading (owner, 2026-12-04: "if the network is slow then show a
  /// loading animation and fetch that data till then"). Stops once they are
  /// read, the sheet moves to another part, or the screen closes.
  Future<void> _readDiePlans(int partId, int generation, int attempt) async {
    final items = context.read<ItemsProvider>();
    bool stale() =>
        !mounted ||
        _rawPartId != partId ||
        generation != _planReadGeneration ||
        _diePlans != null;
    if (attempt == 0) {
      // What this computer saved or read in the last month, on screen at
      // once while the server is asked (owner, 2026-12-04).
      final cached = await items.cachedDieRawPlansFor(partId);
      if (stale()) return;
      if (cached != null) {
        setState(() {
          _diePlansCached = cached;
          _rawEpoch++;
        });
      }
    }
    final plans = await items.dieRawPlansFor(partId);
    if (stale()) return;
    if (plans == null) {
      // Left unread, so the panel stays a view: an empty copy typed into and
      // saved would overwrite the plan on file.
      const waits = [1, 2, 3, 5, 8, 13];
      final wait = attempt < waits.length ? waits[attempt] : 15;
      setState(() {
        _diePlansError = items.errorMessage ?? 'the server did not answer';
        _diePlansRetryIn = wait;
      });
      _planRetry?.cancel();
      _planRetry = Timer(Duration(seconds: wait), () {
        if (stale()) return;
        setState(() => _diePlansRetryIn = null);
        unawaited(_readDiePlans(partId, generation, attempt + 1));
      });
      return;
    }
    setState(() {
      _diePlans = plans;
      _diePlansCached = null;
      _diePlansError = null;
      _diePlansRetryIn = null;
      // A die tab opened while they were read built its panel from nothing
      // (and an editing panel does not take a new baseline): a fresh panel
      // on the plan as saved. Nothing can have been typed — it was a view.
      _rawEpoch++;
    });
  }

  /// A die's raw material is open and its saved plan is still being read.
  bool get _rawLoading =>
      _livePart != null && _rawDieId != null && _diePlans == null;

  /// Over the panel while its saved plan is read: a spinner, and when a try
  /// failed, that it is trying again and when.
  Widget _rawLoadingCover() {
    final error = _diePlansError;
    final retryIn = _diePlansRetryIn;
    final cached = _diePlansCached;
    if (cached != null &&
        _rawDieId != null &&
        cached.plans.containsKey(_rawDieId)) {
      // This computer's copy is on screen: a strip over its top says so and
      // that the server is being asked; the plan stays readable.
      final at = cached.at;
      String two(int n) => n.toString().padLeft(2, '0');
      final when =
          '${two(at.day)}/${two(at.month)}/${at.year} '
          '${two(at.hour)}:${two(at.minute)}';
      return Positioned(
        left: 0,
        right: 0,
        top: 0,
        child: Container(
          key: const ValueKey<String>('raw_loading'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: SoftErpTheme.warningBg,
            border: Border(bottom: BorderSide(color: SoftErpTheme.border)),
          ),
          child: Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Saved on this computer $when · '
                  '${error == null
                      ? 'checking the server…'
                      : retryIn == null
                      ? 'slow connection, trying again now'
                      : 'slow connection, trying again in ${retryIn}s'}'
                  ' — read only until it answers.',
                  key: const ValueKey<String>('raw_loading_cached'),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Positioned.fill(
      child: ColoredBox(
        color: SoftErpTheme.cardSurface.withValues(alpha: 0.6),
        child: Center(
          child: Container(
            key: const ValueKey<String>('raw_loading'),
            constraints: const BoxConstraints(maxWidth: 360),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: SoftErpTheme.cardSurface,
              borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
              border: Border.all(color: SoftErpTheme.border),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 36,
                  height: 36,
                  child: CircularProgressIndicator(strokeWidth: 3.5),
                ),
                const SizedBox(height: 14),
                Text(
                  'Reading the saved raw material…',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    retryIn == null
                        ? 'Slow connection — trying again now.'
                        : 'Slow connection — trying again in ${retryIn}s.',
                    key: const ValueKey<String>('raw_loading_retry'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: SoftErpTheme.textSecondary,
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

  /// The die tab open under Die Process Master changed: the raw material is
  /// that die's now (owner, 2026-12-04: "whatever die is selected, directly
  /// open the raw material to edit"). Edits typed for the die being left are
  /// HELD for it — neither saved nor thrown away (owner, 2026-12-04: "don't
  /// overwrite or automatically save current data if another die is
  /// selected") — and are back, still unsaved, when its tab is opened again.
  /// [picked]: the user chose the tab, so the cursor goes into the raw
  /// material, on its first form (Sheet).
  void _followDie(int? dieId, {required bool picked}) {
    // The part, or its row until it is saved: the same die open on another
    // part is another (owner, die), with its own raw material.
    final owner = _rawOwnerNow;
    if (dieId == _rawDieId) {
      if (picked && dieId != null) _focusRaw();
      return;
    }
    final leftDie = _rawDieId;
    final read = _rawDraft;
    if (leftDie != null) {
      if (_rawEditing && _rawDirty && read != null) {
        _rawDrafts[(owner, leftDie)] = read();
      } else {
        _rawDrafts.remove((owner, leftDie));
      }
    }
    final held = dieId != null && _rawDrafts.containsKey((owner, dieId));
    setState(() {
      _rawDieId = dieId;
      _rawFromDraft = held;
      _rawDirty = held;
      _rawEpoch++;
      if (dieId != null) {
        // Open, and unrolled: it is what is being filled in.
        _rawPanelOpen = true;
        _rawRolled = false;
      }
    });
    if (picked && dieId != null) _focusRaw();
  }

  /// The cursor onto the raw material's first entry, once it is built.
  void _focusRaw() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _flow.focusStep(_rawStep);
    });
  }

  /// "D1" — the die's code, or "die 31" when it has none.
  String _rawDieCode(int dieId) {
    final code = _savedDie(dieId)?.toolCode.trim() ?? '';
    return code.isEmpty ? 'die $dieId' : code;
  }

  /// Raw material typed for a die and not saved, held while another die's tab
  /// is open — by (part, die), or (row, die) while the part is still being
  /// typed. Saved only by its own Save (or Save and close), never by moving
  /// between dies; a row's are written when its part is saved.
  final Map<(Object, int), PenPaperBaseline> _rawDrafts = {};

  /// The panel on screen opened from a held draft: unsaved from the start,
  /// whatever the panel itself thinks.
  bool _rawFromDraft = false;

  /// The held draft of the die on screen is gone: saved, or thrown away.
  void _dropRawDraft() {
    final dieId = _rawDieId;
    if (dieId != null) _rawDrafts.remove((_rawOwnerNow, dieId));
    _rawFromDraft = false;
  }

  /// The dies of the open part with raw material held unsaved, for their tabs.
  Set<int> get _dieIdsWithHeldRaw {
    final owner = _rawOwnerNow;
    return {
      for (final key in _rawDrafts.keys)
        if (key.$1 == owner) key.$2,
      if (_rawDieId != null && _rawEditing && _rawDirty) _rawDieId!,
    };
  }

  /// Save and close: every held raw draft, each to its own die.
  Future<void> _saveHeldRawDrafts() async {
    final items = context.read<ItemsProvider>();
    for (final entry in _rawDrafts.entries.toList()) {
      // A row's are written with its part (_flushHeldRawOnto), not here.
      final partId = entry.key.$1;
      if (partId is! int) continue;
      if (!entry.value.formChosen) continue;
      final plan = await items.saveDieRawPlan(
        partId,
        entry.key.$2,
        entry.value,
      );
      if (!mounted) return;
      if (plan != null) _rawDrafts.remove(entry.key);
    }
  }

  // --- raw material in focus ------------------------------------------------

  /// The masters folded while the raw material is typed, to be opened again.
  final Set<String> _rawFolded = <String>{};

  /// The raw material has the cursor: the other masters fold and the die
  /// section shows only this die's tab (owner, 2026-12-04: "minimize the
  /// other masters and only show that die's tab").
  bool _rawFocused = false;

  static const List<String> _mastersFoldedForRaw = [
    'client_vendor',
    'machine_master',
    'routing',
  ];

  void _onRawFocus(bool focused) {
    if (focused) {
      if (_rawFocused || _rawDieId == null) return;
      setState(() {
        _rawFocused = true;
        for (final id in _mastersFoldedForRaw) {
          if (_collapsed.add(id)) _rawFolded.add(id);
        }
        // The die it is for stays in view.
        _collapsed.remove('die_master');
      });
      return;
    }
    // After the frame: focus may only be passing through, or gone to a
    // dialog over the sheet — the cursor has not left the raw material then.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_rawFocused) return;
      if (_rawFocusNode.hasFocus) return;
      final at = FocusManager.instance.primaryFocus?.context;
      final route = ModalRoute.of(context);
      if (at != null && route != null && ModalRoute.of(at) != route) return;
      _endRawFocus();
    });
  }

  void _endRawFocus() {
    if (!_rawFocused) return;
    setState(() {
      _rawFocused = false;
      _collapsed.removeAll(_rawFolded);
      _rawFolded.clear();
    });
  }

  final FocusNode _rawFocusNode = FocusNode(
    debugLabel: 'raw_material_area',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// Why raw material cannot be typed yet: no die picked. Says what to do
  /// from where the part is — dies saved, a die still held, or none.
  String _rawPickDieReason(ItemDefinition? part) {
    if (part != null && _rawDieId != null && _diePlans == null) {
      return _diePlansError == null
          ? 'Reading the raw material saved for this die…'
          : 'Slow connection — still reading the raw material saved for '
                'this die.';
    }
    final saved = (part?.dies ?? const <ItemDieLink>[]).any(
      (die) => int.tryParse(die.id.trim()) != null,
    );
    if (saved) {
      return 'Raw material is kept per die. Open the die\'s tab under Die '
          'Process Master, then fill it in.';
    }
    if (_stagedDies.isNotEmpty) {
      return 'The die is not saved yet. Save the part to write it, then '
          'open its tab under Die Process Master.';
    }
    return 'This part has no die yet. Add one under Die Process Master and '
        'save it.';
  }

  /// A thickness typed in the raw material panel, into the part's Thickness
  /// cell: the gauge option itself when it is one ("23 Gauge"), else the
  /// measurement as text, the way a typed thickness is kept.
  void _setThickness(String label) {
    final sheet = _controller.groupItemController;
    final column = sheet.sheetDef.columnBoundTo(
      SheetBindsTo.variation('Thickness'),
    );
    if (column == null) return;
    if (label.isEmpty) {
      sheet.updateValue(column.id, CellValue(columnId: column.id));
      return;
    }
    final wanted = label.toLowerCase();
    final option = sheet.options
        .where(
          (o) => o.columnId == column.id && o.label.toLowerCase() == wanted,
        )
        .firstOrNull;
    if (option != null) {
      sheet.setOption(column.id, option);
      return;
    }
    sheet.updateValue(
      column.id,
      CellValue(columnId: column.id, optionLabel: label),
    );
  }

  /// The letters typed after the open line's number: the B of 7B.
  String get _currentPartNoSuffixNow {
    final sheet = _controller.groupItemController.sheetDef;
    final seqCol =
        sheet.columnBoundTo(SheetBindsTo.partNo) ??
        sheet.columns.where((c) => c.kind == ColumnKind.seq).firstOrNull;
    if (seqCol == null) return '';
    return parsePartNo(
          _controller.groupItemController.draft.get(seqCol.id)?.textValue,
        )?.suffix ??
        '';
  }

  int? get _currentPartNoNow {
    final sheet = _controller.groupItemController.sheetDef;
    final seqCol =
        sheet.columnBoundTo(SheetBindsTo.partNo) ??
        sheet.columns.where((c) => c.kind == ColumnKind.seq).firstOrNull;
    if (seqCol == null) return null;
    return _controller.groupItemController.draft.get(seqCol.id)?.intValue;
  }

  String get _partLabelNow {
    final sheet = _controller.groupItemController.sheetDef;
    final column = sheet.columnBoundTo(SheetBindsTo.name) ?? sheet.itemColumn;
    if (column == null) return 'this part';
    final draft = _controller.groupItemController.draft;
    final value = draft.get(column.id);
    final name = value?.optionLabel ?? value?.textValue;
    if (name == null || name.trim().isEmpty) return 'this part';
    return partNameWithNo(name, _currentPartNoNow, _currentPartNoSuffixNow);
  }

  /// The floor's die sheet, as it already exists.
  ///
  /// `PartDieSection` is migrations 048's eleven columns column for column —
  /// PO date, made by, type, liner size, code, sets, store area, rack — with a
  /// die code derived from the part's own and a collision-avoiding suggestion
  /// behind it. It was written for the quick-entry dialog and mounted nowhere
  /// else; this section was a note saying it was not wired.
  Widget _dieSheet() {
    return PartDieSection(
      // The section card is the frame here; the die list draws its own only
      // where it stands alone, in the quick-entry dialog.
      framed: false,
      onHeading: (text) => setState(() => _dieHeading = text),
      onTypeChanged: (type) {
        if (type.isNotEmpty && type != _dieType) {
          setState(() => _dieType = type);
        }
      },
      lineKey: _cursorRowKey,
      flow: _flow,
      // The raw material is the open die tab's.
      onOpenDie: _followDie,
      unsavedDieIds: _dieIdsWithHeldRaw,
      onlyDieId: _rawFocused && _rawDieId != null ? '$_rawDieId' : null,
      onDirtyChanged: (dirty) {
        if (mounted && dirty != _dieTyping) setState(() => _dieTyping = dirty);
      },
      part: _livePart,
      partCode: _partCodeNow,
      partLabel: _partLabelNow,
      busy: _controller.isSavingNow,
      staged: _stagedDies,
      // Dies made for other parts, to make this one on too.
      existingDies: _masterDies,
      stagedExisting: _stagedExistingDies,
      onStageExisting: (die) {
        final id = int.tryParse(die.id.trim());
        if (id == null) return;
        final held = _heldExistingDieIds.putIfAbsent(_cursorRowKey, () => []);
        if (!held.contains(id)) setState(() => held.add(id));
      },
      onUnstageExisting: (dieId) {
        final id = int.tryParse(dieId.trim());
        final key = _cursorRowKey;
        setState(() {
          _heldExistingDieIds[key]?.remove(id);
          // What was typed for it on this row goes with it.
          if (id != null) _rawDrafts.remove((key, id));
        });
      },
      onStage: (draft) => setState(() => _stagedDies.add(draft)),
      onUnstage: (index) => setState(() => _stagedDies.removeAt(index)),
      onDiesChanged: _setDies,
      // A held die is written with its part, so its row offers the part's
      // own Save — the cursor row's, which is the row these dies are held on.
      heldSaveBuilder: (index) => _savePartButton(
        _controller.groupItemController.row,
        key: 'die_held_save_$index',
        readyTip: 'Save the part, and this die with it',
      ),
    );
  }

  Widget _machineSheet() => PartMachineSection(
    framed: false,
    onHeading: (text) => setState(() => _machineHeading = text),
    dieType: _dieType,
    lineKey: _cursorRowKey,
    flow: _flow,
    onDirtyChanged: (dirty) {
      if (mounted && dirty != _machineTyping) {
        setState(() => _machineTyping = dirty);
      }
    },
    part: _livePart,
    partCode: _partCodeNow,
    partLabel: _partLabelNow,
    busy: _controller.isSavingNow,
    staged: _stagedMachines,
    onStage: (draft) => setState(() => _stagedMachines.add(draft)),
    onUnstage: (index) => setState(() => _stagedMachines.removeAt(index)),
    onMachinesChanged: _setMachines,
  );

  /// The route as a keyboard step: past it, "Save the route?" when stages
  /// were laid out and not saved.
  Widget _routeSheet() => SheetStep(
    key: const ValueKey<String>('routing_step'),
    flow: _flow,
    id: _routeStep,
    actions: SheetStepActions(
      title: () => 'Save the route?',
      isDirty: () => _routeDirty,
      // The panel's own Save; true when nothing is left unsaved.
      save: () async => await _routePanelKey.currentState?.save() ?? true,
      discard: () {
        if (_showRoutePanel) {
          setState(() {
            _showRoutePanel = false;
            _routeMinimised = false;
            _routeDirty = false;
          });
        }
      },
    ),
    child: _routing(),
  );

  /// Dies and machines are written as two calls, not one.
  ///
  /// Each list is a full replace on the item, so sending only one of them in a
  /// single write would clear the other.
  Future<String?> _setDies(List<String> dieIds) async {
    final part = _livePart;
    if (part == null) return 'Save the part to link its dies.';
    return _setDiesOn(part.id, dieIds);
  }

  Future<String?> _setDiesOn(int partId, List<String> dieIds) async {
    final items = context.read<ItemsProvider>();
    final saved = await items.setItemLinks(partId, dieIds: dieIds);
    return saved == null ? (items.errorMessage ?? 'That did not save.') : null;
  }

  Future<String?> _setMachines(List<String> machineIds) async {
    final part = _livePart;
    if (part == null) return 'Save the part to link its machines.';
    return _setMachinesOn(part.id, machineIds);
  }

  Future<String?> _setMachinesOn(int partId, List<String> machineIds) async {
    final items = context.read<ItemsProvider>();
    final saved = await items.setItemLinks(partId, machineIds: machineIds);
    return saved == null ? (items.errorMessage ?? 'That did not save.') : null;
  }

  /// The heading's right end: the part's code, then when the part was made.
  /// The three buttons at a section bar's end (compact icon buttons, 40
  /// each), whose room the part's bar keeps so the chips line up.
  static const double _sectionActionsWidth = 3 * 40;

  /// When the part under the cursor was saved — the Date and Time its line
  /// leaves out. A part not saved yet shows the time now, muted: its save is
  /// what stamps it.
  Widget _stampChip() {
    final sheet = _controller.groupItemController.sheetDef;
    final draft = _controller.groupItemController.draft;
    String? stamped(String binds) {
      final column = sheet.columnBoundTo(binds);
      final text = column == null
          ? null
          : draft.get(column.id)?.textValue?.trim();
      return (text == null || text.isEmpty) ? null : text;
    }

    final date = stamped(SheetBindsTo.createdDate);
    if (date == null) return const _HeadingStamp.now();
    return _HeadingStamp(date: date, time: stamped(SheetBindsTo.createdTime));
  }

  /// The identity chip. Shows only what the sheet holds — the prototype's read
  /// `activeItem?.variantCode ?? 'SADPB2248'`, printing a variant code for a
  /// part that had none.
  Widget _identityChip() {
    final sheet = _controller.groupItemController.sheetDef;
    final column = sheet.columnBoundTo(SheetBindsTo.partCode);
    final code = column == null
        ? null
        : _controller.groupItemController.draft.get(column.id)?.textValue;
    return Container(
      key: _partCodeChipKey,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Align(
        widthFactor: 1,
        heightFactor: 1,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Both give way in a very narrow bar, the code last.
            Flexible(
              child: Text(
                'Part code: ',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
            Flexible(
              flex: 3,
              child: Text(
                (code == null || code.isEmpty) ? 'assigned on save' : code,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: (code == null || code.isEmpty)
                      ? SoftErpTheme.textMuted
                      : SoftErpTheme.accentInk,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  double? _moneyBoundTo(String binds) =>
      _moneyOf(_controller.clientVendorController.draft, binds);

  /// A money cell of one company tab.
  double? _moneyOf(SheetDraft deal, String binds) {
    final sheet = _controller.clientVendorController.sheetDef;
    final column = sheet.columnBoundTo(binds);
    if (column == null) return null;
    final value = deal.get(column.id);
    if (value == null) return null;
    // Rupees as typed, paise included — the text is the figure, and intValue
    // is only there for a whole amount. Stripping to digits and dots read
    // "Rs. 85,000" as 0.85 (the dot of "Rs." led).
    return SheetEngine.parseMoney(value.textValue) ??
        value.intValue?.toDouble();
  }

  /// The parts, one line each, drawn like the people under a company: see
  /// [PartRowsForm]. It replaced a grid of titled tables whose Save sat in an
  /// "Action" table of its own, which wrapped off the part's line.
  ///
  /// Over the open line, its versions when it has any (Docs/architecture/
  /// 16-part-versions.md). Flipping to a version makes it the sheet's part —
  /// its own row — so everything below (die, machines, routing, raw material,
  /// Developed For) is that version's real data, not the line's it came from.
  Widget _groupItemSheet() {
    final sheet = _controller.groupItemController;
    final form = _partRowsForm(sheet);
    final items = _itemsProviderOrNull;
    return ListenableBuilder(
      listenable: Listenable.merge([sheet, ?items]),
      builder: (context, _) {
        final versions = _versionsOfOpenLine();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // One child per slot, always: the line below must not move in
            // the tree when the bar comes and goes, or it loses its focus.
            if (versions != null)
              _versionBar(versions)
            else
              const SizedBox.shrink(),
            form,
          ],
        );
      },
    );
  }

  ItemsProvider? get _itemsProviderOrNull {
    try {
      return context.read<ItemsProvider>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  // --- versions (Docs/architecture/16-part-versions.md) --------------------

  /// The row flipping started from — the part being added, say — while the
  /// bar shows another version. Back returns to it, and the version shown is
  /// marked where it differs from it. Null when not flipped.
  Object? _versionAnchor;

  /// Rows the bar opened to show a saved version. One that is still as saved
  /// is closed again when the bar moves on; one being changed is kept.
  final Set<Object> _openedByVersions = <Object>{};

  /// Set while the bar moves the cursor: moving to a version is not leaving a
  /// line done, so the line left is not saved for it.
  bool _flipping = false;

  void _onRowLeft(int row) {
    if (_flipping) return;
    // Moved by hand: no longer flipping from anywhere.
    _versionAnchor = null;
    unawaited(_commitOnLeave(row));
  }

  /// The anchor's row, if it is still on the sheet.
  int get _anchorRow {
    final anchor = _versionAnchor;
    if (anchor == null) return -1;
    return _controller.groupItemController.indexOfRowKey(anchor);
  }

  /// The group the open line files under — its Type, else its Group — when
  /// it is one that exists.
  int? _leafGroupIdOf(SheetDraft draft) {
    final def = _controller.groupItemController.sheetDef;
    int? idOf(String binds) {
      final column = def.columnBoundTo(binds);
      return column == null ? null : draft.get(column.id)?.optionId;
    }

    final type = def.columnBoundTo(SheetBindsTo.set);
    final typeCell = type == null ? null : draft.get(type.id);
    final typed = (typeCell?.optionLabel ?? typeCell?.textValue ?? '').trim();
    // A Type named but not one that exists yet: no family to show.
    if (typed.isNotEmpty) return typeCell?.optionId;
    return idOf(SheetBindsTo.group);
  }

  String _nameOf(SheetDraft draft) {
    final column = _controller.groupItemController.sheetDef.columnBoundTo(
      SheetBindsTo.name,
    );
    final cell = column == null ? null : draft.get(column.id);
    return (cell?.optionLabel ?? cell?.textValue ?? '').trim();
  }

  String _partNoSuffixOf(SheetDraft draft) {
    final column = _controller.groupItemController.sheetDef.columnBoundTo(
      SheetBindsTo.partNo,
    );
    return column == null
        ? ''
        : parsePartNo(draft.get(column.id)?.textValue)?.suffix ?? '';
  }

  int? _partNoOf(SheetDraft draft) {
    final column = _controller.groupItemController.sheetDef.columnBoundTo(
      SheetBindsTo.partNo,
    );
    return column == null ? null : draft.get(column.id)?.intValue;
  }

  String _codeOf(SheetDraft draft) {
    final column = _controller.groupItemController.sheetDef.columnBoundTo(
      SheetBindsTo.partCode,
    );
    return column == null
        ? ''
        : (draft.get(column.id)?.textValue ?? '').trim();
  }

  /// The open line's versions: the saved parts with its group and name, and
  /// the lines on the sheet of that family not saved yet, by Part No. Null
  /// when there is nothing to flip to.
  ({String name, List<PartVersionEntry> entries, List<ItemDefinition> saved})?
  _versionsOfOpenLine() {
    final items = _itemsProviderOrNull?.items;
    if (items == null) return null;
    final sheet = _controller.groupItemController;
    final draft = sheet.draft;
    final groupId = _leafGroupIdOf(draft);
    final name = _nameOf(draft);
    if (groupId == null || name.isEmpty) return null;
    final family = partFamilyName(name);
    final saved = partVersionsOf(items, groupId: groupId, name: name);
    int rowOf(int itemId) {
      for (var i = 0; i < sheet.rowCount; i += 1) {
        if (sheet.draftAt(i).entityId == itemId) return i;
      }
      return -1;
    }

    final entries = <PartVersionEntry>[
      for (final part in saved)
        () {
          final at = rowOf(part.id);
          final row = at < 0 ? null : sheet.draftAt(at);
          return PartVersionEntry(
            itemId: part.id,
            rowKey: row?.rowKey,
            partNo: part.partNo,
            partNoSuffix: part.partNoSuffix,
            code: part.partCode,
            isThisLine: at >= 0 && at == sheet.row,
            isChanging: row != null && row.isDirtySinceSave,
          );
        }(),
      for (var i = 0; i < sheet.rowCount; i += 1)
        if (sheet.draftAt(i).entityId == null &&
            _leafGroupIdOf(sheet.draftAt(i)) == groupId &&
            partFamilyName(_nameOf(sheet.draftAt(i))) == family)
          PartVersionEntry(
            rowKey: sheet.draftAt(i).rowKey,
            partNo: _partNoOf(sheet.draftAt(i)),
            partNoSuffix: _partNoSuffixOf(sheet.draftAt(i)),
            code: _codeOf(sheet.draftAt(i)),
            isThisLine: i == sheet.row,
            isSaved: false,
          ),
    ];
    if (entries.length < 2) return null;
    // By Part No, a part with none last; saved before one being added.
    entries.sort((a, b) {
      final byNo = (a.partNo ?? 1 << 30).compareTo(b.partNo ?? 1 << 30);
      if (byNo != 0) return byNo;
      // 7, then 7A, then 7B.
      final byLetters = a.partNoSuffix.compareTo(b.partNoSuffix);
      if (byLetters != 0) return byLetters;
      if (a.isSaved != b.isSaved) return a.isSaved ? -1 : 1;
      return 0;
    });
    return (name: name, entries: entries, saved: saved);
  }

  /// The line's fields where [version] reads otherwise than [open]: "1.20"
  /// and "1.2" read alike, as identity reads them.
  Set<int> _differences(SheetDraft version, SheetDraft open) {
    String text(CellValue? v) => SheetEngine.identityValue(
      v?.optionLabel ?? v?.textValue ?? v?.intValue?.toString(),
    );
    return {
      for (final column in PartRowsForm.lineColumns(
        _controller.groupItemController.sheetDef,
      ))
        if (text(version.get(column.id)) != text(open.get(column.id)))
          column.id,
    };
  }

  /// What the line on [row] differs in from the row flipping started from,
  /// while another version is shown.
  Set<int> _versionChangedOn(int row) {
    final sheet = _controller.groupItemController;
    final anchor = _anchorRow;
    if (anchor < 0 || anchor == row || row != sheet.row) return const <int>{};
    return _differences(sheet.draftAt(row), sheet.draftAt(anchor));
  }

  Widget _versionBar(
    ({String name, List<PartVersionEntry> entries, List<ItemDefinition> saved})
    versions,
  ) {
    final sheet = _controller.groupItemController;
    final draft = sheet.draft;
    final entries = versions.entries;
    final shown = entries.indexWhere((e) => e.isThisLine);
    final anchor = _anchorRow;
    final anchorKey = anchor < 0 ? null : sheet.draftAt(anchor).rowKey;
    final anchorEntry = anchorKey == null || anchor == sheet.row
        ? null
        : entries.where((e) => e.rowKey == anchorKey).firstOrNull;
    final def = sheet.sheetDef;
    final propertyColumns = [
      for (final c in def.columns)
        if (SheetBindsTo.isVariation(c.bindsTo)) c,
    ];
    bool blank(CellValue? v) =>
        (v?.optionLabel ?? v?.textValue ?? '').trim().isEmpty;
    final newest = versions.saved.isEmpty ? null : versions.saved.last;
    final canTake =
        draft.entityId == null &&
        newest != null &&
        propertyColumns.isNotEmpty &&
        propertyColumns.every((c) => blank(draft.get(c.id)));
    return PartVersionBar(
      partName: versions.name,
      entries: entries,
      shown: shown < 0 ? 0 : shown,
      anchor: anchorEntry,
      onShow: (i) => _goToVersion(entries[i]),
      onBack: anchorEntry == null ? null : () => _goToVersion(anchorEntry),
      onNewVersion: draft.entityId != null && !draft.isDirtySinceSave
          ? _newVersion
          : null,
      takeFrom: canTake
          ? PartVersionEntry(
              itemId: newest.id,
              partNo: newest.partNo,
              partNoSuffix: newest.partNoSuffix,
              code: newest.partCode,
            )
          : null,
      onTakeProperties: canTake ? () => _takePropertiesFrom(newest.id) : null,
    );
  }

  /// Makes [entry] the sheet's part: its row if it is on the sheet, else its
  /// saved record opened as a row of its own, closed (its Edit opens it).
  void _goToVersion(PartVersionEntry entry) {
    final sheet = _controller.groupItemController;
    FocusManager.instance.primaryFocus?.unfocus();
    final from = sheet.draft.rowKey;
    var at = entry.rowKey == null ? -1 : sheet.indexOfRowKey(entry.rowKey!);
    if (at < 0 && entry.itemId != null) {
      for (var i = 0; i < sheet.rowCount; i += 1) {
        if (sheet.draftAt(i).entityId == entry.itemId) at = i;
      }
    }
    if (at == sheet.row) return;
    _flipping = true;
    try {
      if (at >= 0) {
        sheet.selectRow(at);
      } else {
        final draft = entry.itemId == null
            ? null
            : _binding.draftForId(entry.itemId!);
        if (draft == null) return;
        sheet.addRecord(draft);
        _openedByVersions.add(draft.rowKey);
      }
      final to = sheet.draft.rowKey;
      setState(() {
        _versionAnchor ??= from;
        if (_versionAnchor == to) _versionAnchor = null;
      });
      _closeVersionsLeft();
    } finally {
      _flipping = false;
    }
  }

  /// Closes the rows the bar opened that are no longer shown and are still as
  /// saved. One being changed stays: it is the user's line now.
  void _closeVersionsLeft() {
    final sheet = _controller.groupItemController;
    final keep = {sheet.draft.rowKey, ?_versionAnchor};
    for (final key in _openedByVersions.toList()) {
      if (keep.contains(key)) continue;
      final at = sheet.indexOfRowKey(key);
      if (at < 0) {
        _openedByVersions.remove(key);
        continue;
      }
      final row = sheet.draftAt(at);
      final untouched =
          sheet.isRowLocked(at) &&
          !row.isDirtySinceSave &&
          !_rowHolds(key);
      _openedByVersions.remove(key);
      if (untouched) sheet.removeRow(at);
    }
  }

  /// A new tab for the next version of the open part: its Group, Type, Part
  /// Name and properties; everything else blank for the user to change (the
  /// client, 2026-12-07). The Part No is left to the sheet, which previews
  /// the family's next number; the server stamps it on save.
  void _newVersion() {
    final sheet = _controller.groupItemController;
    final def = sheet.sheetDef;
    final source = sheet.draft;
    final copy = SheetDraft(sheetKey: def.key);
    for (final column in def.columns) {
      final binds = column.bindsTo;
      final keep =
          binds == SheetBindsTo.group ||
          binds == SheetBindsTo.set ||
          binds == SheetBindsTo.name ||
          SheetBindsTo.isVariation(binds);
      final value = source.get(column.id);
      if (keep && value != null) copy.set(column.id, value);
    }
    copy.markDirty();
    _flipping = true;
    try {
      sheet.addRow(draft: copy);
      setState(() => _versionAnchor = null);
      _closeVersionsLeft();
    } finally {
      _flipping = false;
    }
    final no = _partNoOf(sheet.draft);
    _toast(
      'New version of ${_nameOf(copy)}'
      '${no == null ? '' : ': No. $no${_partNoSuffixOf(sheet.draft)}'}. '
      'Change what is different, then save.',
    );
  }

  /// Fills the open line's properties from a saved version's.
  void _takePropertiesFrom(int itemId) {
    final from = _binding.draftForId(itemId);
    if (from == null) return;
    final sheet = _controller.groupItemController;
    for (final column in sheet.sheetDef.columns) {
      if (!SheetBindsTo.isVariation(column.bindsTo)) continue;
      final value = from.get(column.id);
      if ((value?.optionLabel ?? value?.textValue ?? '').trim().isEmpty) {
        continue;
      }
      sheet.updateValue(column.id, value!);
    }
  }

  Widget _partRowsForm(SheetController sheet) {
    return PartRowsForm(
      sheet: sheet,
      photoBuilder: _photosOn ? _rowPhoto : null,
      // Raw material open: the part's photo is big on its own line. Rolled
      // up, the photos fill the right column and the line keeps a small one.
      showcaseRow: _photosOn && !_photosInColumn ? sheet.row : null,
      showcasePhotoBuilder: (row, side) => _rowPhoto(row, size: side),
      statusBuilder: _rowStatus,
      actionBuilder: (row) => _rowEndAction(row) ?? const SizedBox.shrink(),
      currentRowOnly: true,
      onAddPart: _addPart,
      onAddProperty: _addProperty,
      onRemoveRow: _removeLine,
      flow: _flow,
      lineActions: _lineActions,
      showShortcuts: _altPressed,
      changedFields: _versionChangedOn,
    );
  }

  /// The keyboard's way down the sheet: part lines, the company and its
  /// people, the die form, the machine form — in the order the sections are
  /// drawn, which the user can rearrange.
  late final SheetFlow _flow = SheetFlow(
    order: _stepOrder,
    reveal: (section) {
      if (section == 'raw') {
        // Raw material is open to whoever arrives.
        if (_rawRolled || !_rawPanelShown) {
          setState(() {
            _rawPanelOpen = true;
            _rawRolled = false;
          });
          return true;
        }
        return false;
      }
      if (_collapsed.contains(section)) {
        setState(() => _collapsed.remove(section));
        return true;
      }
      return false;
    },
    onEnd: () => _toast('End of the sheet — Ctrl+S saves everything.'),
    crossing: _crossing,
  );

  /// The keyboard went on to another section: the one left folds, and the
  /// one ahead is opened by [SheetFlow.reveal] — only what is being typed in
  /// stays open (owner, 2026-12-18: "when item is registered and focus is
  /// shifting to next module, collapse earlier module and expand the one
  /// being edited"). Both slide in one movement ([SheetFold]).
  ///
  /// The die stays open while its raw material is typed: its tabs say whose
  /// raw material it is. Leaving the raw material, the die it was for is what
  /// is left behind.
  Future<void>? _crossing(SheetStepPlace from, SheetStepPlace to) {
    final left = from.section == 'raw' ? 'die_master' : from.section;
    final keep =
        left == to.section ||
        (left == 'die_master' && to.section == 'raw');
    setState(() {
      if (!keep) _collapsed.add(left);
      // The flow decides what is open from here on: what the raw material
      // folded for itself stays folded when the cursor leaves it.
      if (from.section == 'raw') _rawFolded.clear();
    });
    if (from.section == 'die_master' && to.section == 'raw') {
      return _announceRaw();
    }
    return null;
  }

  /// The die's raw material is next, in the panel on the right: said before
  /// the cursor goes there (owner, 2026-12-18: "show a dialog box that
  /// moving to raw material").
  Future<void> _announceRaw() {
    final dieId = _rawDieId;
    final code = dieId == null
        ? ''
        : (_savedDie(dieId)?.toolCode.trim() ?? '');
    return showSheetMoveNotice(
      context,
      title: 'Moving to raw material',
      detail: dieId == null ? null : 'Die ${code.isEmpty ? dieId : code}',
      icon: Icons.grid_on_rounded,
    );
  }

  /// The keyboard's order of steps, by id — for tests.
  @visibleForTesting
  List<Object> get keyboardStepIds => [for (final p in _stepOrder()) p.id];

  List<SheetStepPlace> _stepOrder() {
    final out = <SheetStepPlace>[];
    void visit(String id) {
      switch (id) {
        case 'group_item':
          final sheet = _controller.groupItemController;
          // Only the open tab's line is on screen; Tab goes on from it to
          // that part's sections, not to another part.
          out.add((id: PartRowsForm.stepId(sheet.draft.rowKey), section: id));
        case 'client_vendor':
          if (_controller.isExternal) {
            out.add((id: DealPeopleForm.companyStep, section: id));
            if (_controller.dealPartyId != null) {
              for (final draft in _controller.peopleController.drafts) {
                out.add((
                  id: DealPeopleForm.personStep(draft.rowKey),
                  section: id,
                ));
              }
            }
          }
        case 'die_master':
          out.add((id: PartDieSection.step, section: id));
          // Its raw material straight after it: Enter past the die goes to
          // Sheet (owner, 2026-12-04).
          out.add((id: _rawStep, section: 'raw'));
        case 'machine_master':
          out.add((id: PartMachineSection.step, section: id));
        case 'routing':
          out.add((id: _routeStep, section: id));
      }
      for (final kid in _childrenOf(id)) {
        visit(kid);
      }
    }

    visit('group_item');
    // No die section in the tree: raw material comes last.
    if (!out.any((p) => p.id == _rawStep)) {
      out.add((id: _rawStep, section: 'raw'));
    }
    return out;
  }

  /// A part line's save prompt: Save writes the line (its held dies and
  /// machines with it), Discard puts it back, Ctrl+Enter saves and opens the
  /// next line.
  SheetStepActions _lineActions(int row) {
    final sheet = _controller.groupItemController;
    final rowKey = sheet.draftAt(row).rowKey;
    int at() => sheet.indexOfRowKey(rowKey);
    bool saved() {
      final i = at();
      return i >= 0 &&
          sheet.draftAt(i).entityId != null &&
          !sheet.draftAt(i).isDirtySinceSave;
    }

    Future<bool> save() async {
      final i = at();
      if (i < 0) return false;
      await _saveRow(i);
      return saved();
    }

    return SheetStepActions(
      title: () => 'Save part ${at() + 1}?',
      isDirty: () {
        final i = at();
        if (i < 0 || sheet.isRowLocked(i)) return false;
        final held = _rowHolds(rowKey);
        return !saved() && (!sheet.isRowBlank(i) || held);
      },
      blockedReason: () {
        final i = at();
        if (i < 0) return null;
        final errors = sheet.errorsForRow(i);
        return errors.isEmpty ? null : errors.values.first.message;
      },
      save: save,
      discard: () {
        final i = at();
        if (i >= 0) _controller.discardRow(i);
      },
      saveAndAddAnother: () async {
        // Straight on to the next part: raw material waits.
        if (!await save()) return;
        sheet.addRow();
        final first = PartRowsForm.lineColumns(sheet.sheetDef).firstOrNull;
        if (first != null) sheet.focusCell(first.id, row: sheet.rowCount - 1);
      },
      isLocked: () {
        final i = at();
        return i >= 0 && sheet.isRowLocked(i);
      },
      unlock: () {
        final i = at();
        if (i < 0) return;
        sheet.setRowLocked(i, false);
        sheet.selectRow(i);
        setState(() {});
      },
    );
  }

  /// The line's ×. A blank line goes at once; one holding anything — typed
  /// cells, or dies and machines waiting for its part — asks first, naming
  /// what goes with it. Those used to go without a word, the held dies on the
  /// next save.
  Future<void> _removeLine(int row) async {
    final sheet = _controller.groupItemController;
    if (row < 0 || row >= sheet.rowCount) return;
    final draft = sheet.draftAt(row);
    final key = draft.rowKey;
    final dies =
        (_heldDies[key]?.length ?? 0) +
        (_heldExistingDieIds[key]?.length ?? 0);
    final machines = _heldMachines[key]?.length ?? 0;
    final typed = !sheet.isRowBlank(row);
    if (typed || dies > 0 || machines > 0) {
      String count(int n, String one) => '$n $one${n == 1 ? '' : 's'}';
      final held = [
        if (dies > 0) count(dies, 'die'),
        if (machines > 0) count(machines, 'machine'),
      ].join(' and ');
      final what = [
        if (typed) 'what was typed on this line',
        if (held.isNotEmpty) '$held waiting for it',
      ].join(', and ');
      final sure = await showConfirmDialog(
        context,
        title: 'Remove part ${row + 1}?',
        message:
            '${what[0].toUpperCase()}${what.substring(1)} '
            '${typed || dies + machines > 1 ? 'are' : 'is'} removed. '
            'None of it has been saved.',
        confirmLabel: 'Remove',
        destructive: true,
      );
      if (!mounted || sure != true) return;
    }
    // Looked up again: the line may have moved while the dialog was open.
    final at = sheet.indexOfDraft(draft);
    if (at < 0) return;
    setState(() {
      for (final die in _heldDies.remove(key) ?? const <DieSheetDraft>[]) {
        _madeDies.remove(die);
      }
      // Dies from the master are only let go of; they stay in the master.
      _heldExistingDieIds.remove(key);
      _rawDrafts.removeWhere((owner, _) => identical(owner.$1, key));
      for (final machine
          in _heldMachines.remove(key) ?? const <MachineSheetDraft>[]) {
        _madeMachines.remove(machine);
      }
    });
    sheet.removeRow(at);
  }

  /// Whether photos go out by the queue — then a part saved here and not
  /// numbered yet can have photos too (Docs/architecture/18-local-first-writes.md).
  bool get _photosQueue {
    try {
      return Provider.of<EntityPhotosProvider>(context, listen: false).queues;
    } on ProviderNotFoundException {
      return false;
    }
  }

  /// Whether this app keeps photos (an [EntityPhotosProvider] is provided).
  bool get _photosOn {
    try {
      Provider.of<EntityPhotosProvider>(context, listen: false);
      return true;
    } on ProviderNotFoundException {
      return false;
    }
  }

  /// A part line's photo — the size a person's is. A click opens the part's
  /// gallery: its views, up to five.
  Widget _rowPhoto(int row, {double size = 48}) {
    final id = _controller.groupItemController.draftAt(row).entityId;
    final part = id == null ? null : _partById(id);
    final name = part == null
        ? 'this part'
        : (part.displayName.trim().isEmpty
              ? part.name
              : part.displayName.trim());
    return MiniPhoto(
      owner: PhotoOwner.item,
      id: id?.toString(),
      size: size,
      what: 'part photo',
      fallbackUrl: part?.photoUrl,
      disabledReason: 'Save the part to add its photos',
      onOpen: id == null || (id < 0 && !_photosQueue)
          ? null
          : () => showPartPhotoGallery(context, itemId: '$id', partName: name),
    );
  }

  /// What a row's gutter chip says: saved, failed, or gone — status only.
  ///
  /// Rows commit one at a time, so without this a typist cannot tell which of
  /// fifty rows landed — every other signal on screen describes the sheet.
  /// The row's Save, and its Edit once saved, are at the END of the row
  /// ([_rowEndAction]); this gutter used to carry a second Save icon.
  Widget? _rowStatus(int row) {
    final sheet = _controller.groupItemController;
    final error = _controller.rowError(row);
    Widget chip({
      required String key,
      required IconData icon,
      required String tip,
      required Color color,
    }) => Tooltip(
      message: tip,
      child: SizedBox(
        key: ValueKey<String>(key),
        width: 28,
        height: 28,
        child: Icon(icon, size: 18, color: color),
      ),
    );

    if (_controller.isRowGone(row)) {
      return chip(
        key: 'row_gone_$row',
        icon: Icons.block_rounded,
        tip: error ?? 'This part is no longer in the catalogue.',
        color: SoftErpTheme.textMuted,
      );
    }
    if (error != null) {
      return chip(
        key: 'row_error_$row',
        icon: Icons.error_outline_rounded,
        tip: error,
        color: SoftErpTheme.dangerText,
      );
    }
    if (_controller.savedRows.contains(row)) {
      return chip(
        key: 'row_saved_$row',
        icon: Icons.check_circle_outline_rounded,
        tip: 'Saved as item #${sheet.draftAt(row).entityId}',
        color: SoftErpTheme.successText,
      );
    }
    return null;
  }

  /// The row's one Save, at the end of the row — and its Edit once saved.
  ///
  /// Save is drawn disabled, never hidden, until the row's required cells are
  /// filled; its tooltip names the first one missing. A saved row is closed
  /// (it shows its values and takes no input) until this same button's Edit.
  Widget? _rowEndAction(int row) {
    final sheet = _controller.groupItemController;
    if (row < 0 || row >= sheet.rowCount) return null;
    final saved = _controller.savedRows.contains(row);
    final locked = sheet.isRowLocked(row);

    // Deleted or archived (here or anywhere): there is nothing to edit, so
    // the button says why instead of offering an Edit that cannot save.
    final gone = _controller.isRowGone(row);
    if ((saved && locked) || gone) {
      return Tooltip(
        message: gone
            ? (_controller.rowError(row) ??
                  'This part is no longer in the catalogue.')
            : _savedLine(row),
        // Drawn as the Save Part it stands in for.
        child: SheetActionButton(
          buttonKey: ValueKey<String>('row_edit_$row'),
          label: 'Edit',
          icon: Icons.edit_outlined,
          onPressed: gone
              ? null
              : () {
                  sheet.setRowLocked(row, false);
                  sheet.selectRow(row);
                  setState(() {});
                },
        ),
      );
    }

    return _savePartButton(
      row,
      key: 'row_save_$row',
      readyTip: saved
          ? 'Save the changes to this part'
          : 'Save this row\'s part',
    );
  }

  /// The Save part button: the row's own, and the one a held die's row shows,
  /// since a held die is written only with its part. Enabled once the row's
  /// required cells are filled. Clicking when there is a collision or duplicate
  /// shows the Existing Part Conflict Card instead of failing silently.
  Widget _savePartButton(
    int row, {
    required String key,
    required String readyTip,
  }) {
    final sheet = _controller.groupItemController;
    final busy = _controller.isSavingNow;
    final savingThis = busy && identical(_savingDraft, sheet.draftAt(row));
    final blank = sheet.isRowBlank(row);
    final errors = sheet.errorsForRow(row);
    final String tip;
    if (blank) {
      tip = 'Type a part name first';
    } else if (errors.isNotEmpty) {
      tip = errors.values.first.message;
    } else if (busy) {
      tip = 'Still saving';
    } else {
      tip = readyTip;
    }
    // The same button as a person's Save contact, so the Saves on this page
    // look alike.
    final hasIncompleteErrors = errors.values.any(
      (e) =>
          e.code == 'required' ||
          e.code == 'edit_empty' ||
          e.code == 'parent_first' ||
          e.code == 'not_in_list' ||
          e.code == 'not_number',
    );
    return SheetSaveButton(
      buttonKey: ValueKey<String>(key),
      label: 'Save Part',
      tooltip: tip,
      isLoading: savingThis,
      onPressed: !blank && !busy && !hasIncompleteErrors
          ? () => unawaited(_clickedSavePart(row))
          : null,
    );
  }

  /// Save Part clicked: saves, then the keyboard goes on from the line to the
  /// next entry, as after the "Save part 1?" prompt.
  Future<bool> _clickedSavePart(int row) {
    final sheet = _controller.groupItemController;
    if (row < 0 || row >= sheet.rowCount) return Future.value(false);
    final rowKey = sheet.draftAt(row).rowKey;
    return _flow.clickedSave(PartRowsForm.stepId(rowKey), () async {
      await _onSavePartClicked(row);
      if (!mounted) return false;
      final i = sheet.indexOfRowKey(rowKey);
      return i >= 0 &&
          sheet.draftAt(i).entityId != null &&
          !sheet.draftAt(i).isDirtySinceSave;
    });
  }

  Future<void> _onSavePartClicked(int row) async {
    final sheet = _controller.groupItemController;
    if (row < 0 || row >= sheet.rowCount) return;
    if (sheet.isRowBlank(row)) {
      _toast('Type a part name first', isError: true);
      return;
    }

    final errors = sheet.errorsForRow(row);
    // 1. Check if there is an existing conflict or duplicate
    final handled = await _handleConflictIfAny(row);
    if (handled) return;

    // 2. If there are other validation errors that couldn't be resolved as conflicts:
    if (errors.isNotEmpty) {
      _toast(errors.values.first.message, isError: true);
      return;
    }

    // 3. Save row cleanly
    await _saveRow(row);
  }

  /// Checks if the part on [row] is already open in another tab or exists in
  /// the database. If so, presents the [ExistingPartConflictDialog] and handles
  /// the chosen action. Returns true if handled.
  Future<bool> _handleConflictIfAny(int row) async {
    final sheet = _controller.groupItemController;
    if (row < 0 || row >= sheet.rowCount) return false;
    final draft = sheet.draftAt(row);
    final errors = sheet.errorsForRow(row);

    final otherTabRow = _findOtherOpenTabFor(row);
    final conflictError = errors.values
        .where((e) => e.code == 'code_used')
        .firstOrNull;

    if (otherTabRow == null && conflictError == null) {
      return false;
    }

    // Look up matching existing part in database / memory
    var existingPart = _findExistingPartInDatabase(row);

    // If not found in cache, refresh from server to resolve any sync lag
    if (existingPart == null) {
      try {
        await context.read<ItemsProvider>().refresh();
        await _controller.loadReferenceData();
        if (mounted) {
          existingPart = _findExistingPartInDatabase(row);
        }
      } catch (_) {}
    }

    // The next Part No, offered for an existing part. A Part No already used
    // is no conflict on its own (owner, 2026-11-25): it is a die generation,
    // not a key.
    int? nextPartNo;
    final existNo = existingPart?.partNo;
    if (existNo != null) {
      final seqCol = sheet.sheetDef.columns
          .where((c) => c.kind == ColumnKind.seq)
          .firstOrNull;
      if (seqCol != null) {
        final scope = SheetEngine.groupPathString(
          sheet.sheetDef,
          draft,
          seqCol.id,
        );
        final last = sheet.counters[scope] ?? existNo;
        nextPartNo = (last >= existNo ? last : existNo) + 1;
      }
    }

    // Fetch creator from entity activity log
    String? creatorName;
    String? creatorRole;
    if (existingPart != null) {
      try {
        final auth = _maybeRead<AuthProvider>();
        if (auth != null) {
          final track = await auth.getEntityTrack(
            'items',
            '${existingPart.id}',
          );
          final createEvent =
              track.where((e) => e.action == 'created').firstOrNull ??
              track.firstOrNull;
          if (createEvent != null) {
            creatorName = createEvent.actorName;
            creatorRole = createEvent.actorRole;
          }
        }
      } catch (_) {}
      if (creatorName == null || creatorName.isEmpty) {
        final auth = _maybeRead<AuthProvider>();
        creatorName = auth?.user?.name ?? 'Operator';
        creatorRole = auth?.user?.role;
      }
    }

    if (!mounted) return true;

    final groupCol =
        sheet.sheetDef.columnBoundTo(SheetBindsTo.name) ??
        sheet.sheetDef.itemColumn;
    final groupPath = groupCol != null
        ? SheetEngine.groupPathString(sheet.sheetDef, draft, groupCol.id)
        : null;

    final action = await showDialog<ExistingPartConflictAction>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => ExistingPartConflictDialog(
        part: existingPart,
        draft: draft,
        sheet: sheet,
        openInTabRow: otherTabRow,
        nextPartNo: nextPartNo,
        creatorName: creatorName,
        creatorRole: creatorRole,
        conflictMessage: conflictError?.message,
        groupPath: groupPath,
      ),
    );

    if (!mounted ||
        action == null ||
        action == ExistingPartConflictAction.cancel) {
      return true;
    }

    switch (action) {
      case ExistingPartConflictAction.switchToTab:
        if (otherTabRow != null) {
          sheet.selectRow(otherTabRow);
        }
        return true;

      case ExistingPartConflictAction.useNextPartNo:
        if (nextPartNo != null) {
          final def = sheet.sheetDef;
          // A code typed for the old number makes way for the new one's.
          final codeCol = def.columnBoundTo(SheetBindsTo.partCode);
          final code = codeCol == null ? null : draft.get(codeCol.id);
          if (code != null && code.mode == ValueMode.edit) {
            sheet.updateValue(
              codeCol!.id,
              code.copyWith(mode: ValueMode.auto),
              row: row,
            );
          }
          final seqCol = def.columns
              .where((c) => c.kind == ColumnKind.seq)
              .firstOrNull;
          if (seqCol != null) {
            if (draft.entityId != null) {
              // A part on file: as if typed, so it is sent and the code
              // follows it. As a suggestion it was on screen only — No. 10
              // shown, No. 9 kept.
              sheet.updateTextValue(seqCol.id, '$nextPartNo', row: row);
            } else {
              // A new part's number is the server's to stamp.
              sheet.updateValue(
                seqCol.id,
                CellValue(
                  columnId: seqCol.id,
                  intValue: nextPartNo,
                  textValue: '$nextPartNo',
                  mode: ValueMode.auto,
                ),
                row: row,
              );
            }
          }
          await _saveRow(row);
        }
        return true;

      case ExistingPartConflictAction.openExistingPart:
        if (otherTabRow != null) {
          sheet.selectRow(otherTabRow);
        } else if (existingPart != null) {
          _controller.loadItems([existingPart]);
        }
        return true;

      case ExistingPartConflictAction.cancel:
        return true;
    }
  }

  /// Checks if another draft tab in [sheet.drafts] already holds the same part.
  int? _findOtherOpenTabFor(int currentRow) {
    final sheet = _controller.groupItemController;
    if (currentRow < 0 || currentRow >= sheet.rowCount) return null;
    final currentDraft = sheet.draftAt(currentRow);

    final currentTitle = PartTabs.titleOf(sheet, currentDraft).trim();
    final currentCode = PartTabs.codeOf(sheet, currentDraft).trim();
    final currentEntityId = currentDraft.entityId;

    if (currentTitle.isEmpty || currentTitle == 'New part') {
      return null;
    }

    final def = sheet.sheetDef;
    final itemCol = def.columnBoundTo(SheetBindsTo.name) ?? def.itemColumn;
    final currentPath = itemCol == null
        ? ''
        : SheetEngine.groupPathString(def, currentDraft, itemCol.id);
    final currentIdentity = itemCol == null
        ? ''
        : SheetEngine.identityKeyOf(def, currentDraft, itemCol.id);

    for (int i = 0; i < sheet.rowCount; i++) {
      if (i == currentRow) continue;
      final otherDraft = sheet.draftAt(i);

      if (currentEntityId != null && otherDraft.entityId == currentEntityId) {
        return i;
      }

      final otherCode = PartTabs.codeOf(sheet, otherDraft).trim();
      if (currentCode.isNotEmpty &&
          otherCode.isNotEmpty &&
          currentCode.toLowerCase() == otherCode.toLowerCase()) {
        return i;
      }

      final otherTitle = PartTabs.titleOf(sheet, otherDraft).trim();
      if (otherTitle.isNotEmpty &&
          otherTitle != 'New part' &&
          otherTitle.toLowerCase() == currentTitle.toLowerCase()) {
        if (itemCol != null) {
          final otherPath = SheetEngine.groupPathString(
            def,
            otherDraft,
            itemCol.id,
          );
          final otherIdentity = SheetEngine.identityKeyOf(
            def,
            otherDraft,
            itemCol.id,
          );
          if (currentPath.isNotEmpty &&
              currentPath.toLowerCase() == otherPath.toLowerCase() &&
              currentIdentity.toLowerCase() == otherIdentity.toLowerCase()) {
            return i;
          }
        }
      }
    }

    return null;
  }

  ItemDefinition? _findExistingPartInDatabase(int row) {
    final sheet = _controller.groupItemController;
    if (row < 0 || row >= sheet.rowCount) return null;
    final draft = sheet.draftAt(row);
    final items = context.read<ItemsProvider>().items;

    final currentTitle = PartTabs.titleOf(sheet, draft).trim();
    final currentCode = PartTabs.codeOf(sheet, draft).trim();
    final seqCol = sheet.sheetDef.columns
        .where((c) => c.kind == ColumnKind.seq)
        .firstOrNull;
    final currentPartNo = seqCol != null
        ? draft.get(seqCol.id)?.intValue
        : null;

    final def = sheet.sheetDef;
    final itemCol = def.columnBoundTo(SheetBindsTo.name) ?? def.itemColumn;
    final currentIdentity = itemCol == null
        ? ''
        : SheetEngine.identityKeyOf(def, draft, itemCol.id);

    if (currentCode.isNotEmpty) {
      for (final item in items) {
        if (item.partCode.trim().isNotEmpty &&
            item.partCode.trim().toLowerCase() == currentCode.toLowerCase()) {
          return item;
        }
      }
    }

    if (currentPartNo != null &&
        currentTitle.isNotEmpty &&
        currentTitle != 'New part') {
      for (final item in items) {
        if (item.partNo == currentPartNo &&
            item.name.trim().toLowerCase() == currentTitle.toLowerCase()) {
          return item;
        }
      }
    }

    if (currentIdentity.isNotEmpty &&
        currentTitle.isNotEmpty &&
        currentTitle != 'New part') {
      for (final item in items) {
        if (item.name.trim().toLowerCase() == currentTitle.toLowerCase()) {
          final itemIdent = SheetEngine.identityKey(
            '${_groupPathFor(item.groupId)} › ${item.name}',
            _identityValuesOfItem(item),
          );
          if (itemIdent.toLowerCase() == currentIdentity.toLowerCase()) {
            return item;
          }
        }
      }
    }

    if (currentTitle.isNotEmpty && currentTitle != 'New part') {
      for (final item in items) {
        if (item.name.trim().toLowerCase() == currentTitle.toLowerCase()) {
          return item;
        }
      }
    }

    return null;
  }

  String _groupPathFor(int groupId) {
    final groups = _maybeRead<GroupsProvider>();
    if (groups == null) return '';
    final group = groups.findById(groupId);
    if (group == null) return '';
    if (group.parentGroupId == null) return group.name;
    final parent = groups.findById(group.parentGroupId);
    return parent == null ? group.name : '${parent.name} › ${group.name}';
  }

  List<String> _identityValuesOfItem(ItemDefinition item) {
    final sheetDef = _controller.groupItemController.sheetDef;
    return [
      for (final column in sheetDef.columns)
        if (column.identity && SheetBindsTo.isVariation(column.bindsTo))
          _propertyValueOfItem(
            item,
            SheetBindsTo.variationProperty(column.bindsTo!),
          ),
    ];
  }

  String _propertyValueOfItem(ItemDefinition item, String property) {
    final wanted = property.trim().toLowerCase();
    for (final node in item.variationTree) {
      if (node.kind != ItemVariationNodeKind.property || node.isArchived)
        continue;
      if (node.name.trim().toLowerCase() != wanted) continue;
      final values = [
        for (final child in node.children)
          if (!child.isArchived && child.name.trim().isNotEmpty)
            child.name.trim(),
      ]..sort();
      return values.join(' / ');
    }
    return '';
  }

  /// "Saved as item #500 on 03 Nov 2026, 10:05" — the stamps the save wrote,
  /// which the line no longer draws as fields of their own.
  String _savedLine(int row) {
    final sheet = _controller.groupItemController;
    final draft = sheet.draftAt(row);
    final when = [
      for (final column in sheet.sheetDef.columns.where((c) => c.isStamp))
        draft.get(column.id)?.textValue?.trim() ?? '',
    ].where((t) => t.isNotEmpty && t != 'Set on save').join(', ');
    final what = 'Saved as item #${draft.entityId}';
    return when.isEmpty
        ? '$what — Edit to change it'
        : '$what on $when — Edit to change it';
  }

  /// Archive for the part on the selected row. Drawn always, disabled with
  /// why when there is nothing to archive — the sheet could create and edit a
  /// part but never retire one, and "Remove row" only took it off the screen.
  /// One row's Save: write it, carry the held dies and machines and the
  /// nesting with it, then close it until its Edit.
  Future<void> _saveRow(int row) async {
    final sheet = _controller.groupItemController;
    if (row < 0 || row >= sheet.rowCount) return;
    final before = sheet.draftAt(row);
    setState(() => _savingDraft = before);
    final bool ok;
    try {
      ok = await _controller.commitRow(row);
    } finally {
      _savingDraft = null;
    }
    if (!mounted) return;
    // Where that row is NOW: the index passed in can name a different row by
    // the time the save answers, and locking that one closed the wrong part.
    final at = ok
        ? (_controller.lastCommittedRow ?? -1)
        : sheet.indexOfDraft(before);
    if (ok) {
      final id = _committedPartId;
      if (id != null) _madeHere.add(id);
      await _flushStaged();
      if (mounted && _treeDirty) await _saveTree();
    } else if (before.entityId != null && !before.isDirtySinceSave) {
      // A saved part with nothing of its own to write: its Save still
      // attaches what is held for it — a die made on the last save whose link
      // did not go through is attached here, as the toast told them to do.
      await _flushStaged();
    }
    if (!mounted) return;
    final error = at < 0 ? null : _controller.rowError(at);
    // Saved — or already saved with nothing changed — closes the row. Not
    // while it holds an edit made during the save; that is still to write.
    final savedNow =
        at >= 0 &&
        error == null &&
        _controller.savedRows.contains(at) &&
        !sheet.draftAt(at).isDirtySinceSave;
    if (savedNow) sheet.setRowLocked(at, true);
    setState(() {});
    if (error != null) _openRefusingSections();
    _toast(error ?? _controller.statusBarMessage, isError: error != null);
  }

  /// The deal line's Save on a saved part: the deal travels with its part's
  /// row, so re-commit it.
  Future<bool> _saveDeal() async {
    final row = _controller.dealRow ?? _controller.groupItemController.row;
    await _handleSave();
    if (!mounted) return false;
    return _controller.rowError(row) == null;
  }

  /// The breadcrumb's last step: the part the cursor is on, by name and
  /// code — "New part" only while that line is not saved. It used to be the
  /// title the screen was opened with, so a saved part read as new.
  String _crumbTitle() {
    if (_controller.groupItemController.draft.entityId == null) {
      return widget.title;
    }
    final name = _pinnedPartName().trim();
    final code = _partCodeNow.trim();
    if (name.isEmpty) return widget.title;
    return code.isEmpty ? name : '$name · $code';
  }

  String _pinnedPartName() {
    final sheet = _controller.groupItemController.sheetDef;
    final column = sheet.columnBoundTo(SheetBindsTo.name) ?? sheet.itemColumn;
    if (column == null) return '';
    final draft = _controller.groupItemController.draft;
    final value = draft.get(column.id);
    final name = value?.optionLabel ?? value?.textValue ?? '';
    if (name.isEmpty) return '';
    return partNameWithNo(name, _currentPartNoNow, _currentPartNoSuffixNow);
  }

  /// The stored deal behind company tab [deal], by its company, or null.
  DevelopedFor? _storedDealOf(SheetDraft deal) {
    final column = _controller.clientVendorController.sheetDef.columnBoundTo(
      SheetBindsTo.developedForParty,
    );
    final party = column == null ? null : deal.get(column.id)?.refId;
    final part = _livePart;
    if (party == null || part == null) return null;
    final all = part.deals.isNotEmpty ? part.deals : [part.developedFor];
    return all.where((d) => d.clientId == party).firstOrNull;
  }

  /// When the OPEN company was recorded: each company has its own time.
  Widget _dealStampChip() {
    final recordedAt = _storedDealOf(
      _controller.clientVendorController.draft,
    )?.at;
    if (recordedAt == null) {
      return const _HeadingStamp.now(
        stampKey: ValueKey<String>('deal_heading_stamp'),
      );
    }
    return _HeadingStamp(
      stampKey: const ValueKey<String>('deal_heading_stamp'),
      date: partStampDate(recordedAt),
      time: partStampTime(recordedAt),
    );
  }

  /// The deal and the people at that company, as ordinary text fields. The
  /// spreadsheet cells here ate keystrokes (each rebuild re-selected the cell,
  /// so 85000 became 0) and were cramped pills; see [DealPeopleForm].
  /// The companies — drawn only with External party ticked; unticked, the
  /// heading reads "Developed For Self" and there is no body.
  Widget _partySheet() {
    final controller = _controller;
    final deals = controller.clientVendorController;
    final partyColumn = deals.sheetDef.columnBoundTo(
      SheetBindsTo.developedForParty,
    );
    final blocked = controller.dealTabsBlockedWhy;
    final tabs = <TabSpec>[
      for (var i = 0; i < controller.dealTabCount; i += 1)
        () {
          final deal = controller.dealTabAt(i);
          final name = partyColumn == null
              ? ''
              : (deal.get(partyColumn.id)?.optionLabel ?? '').trim();
          final quote = _moneyOf(deal, SheetBindsTo.developedForQuotation);
          final blank = deals.isRowBlank(i);
          return TabSpec(
            key: deal.rowKey,
            title: name.isEmpty ? 'New company' : name,
            code: quote == null ? '' : rupeeStamp(quote),
            saved: !deal.isDirtySinceSave && _storedDealOf(deal) != null,
            closeWhy:
                blocked ??
                (blank && controller.dealTabCount <= 1
                    ? 'Nothing to close — untick External party for none'
                    : null),
            closeTip:
                'Take this company off the part — written when the part saves',
          );
        }(),
    ];
    final openBlank = deals.isRowBlank(deals.row);
    return ColouredTabs(
      strip: TabList(
        tabs: tabs,
        selected: deals.row,
        onSelect: controller.selectDeal,
      ),
      colors: _companyColors,
      noun: 'company',
      plural: 'companies',
      keyPrefix: 'company',
      addWhy: blocked ?? (openBlank ? 'Fill in this company first' : null),
      onAdd: controller.addDeal,
      onClose: _closeDealTab,
      child: Padding(
        padding: SheetSaveRow.framedPadding,
        child: DealPeopleForm(
          controller: controller,
          lineKey: _cursorRowKey,
          partSaved: _livePart != null,
          recordedAt: _storedDealOf(deals.draft)?.at,
          flow: _flow,
          onSaveDeal: _saveDeal,
        ),
      ),
    );
  }

  final PartTabColors _companyColors = PartTabColors(offset: 3);

  /// A company tab holding a quotation or people is asked about first.
  Future<void> _closeDealTab(int i) async {
    final controller = _controller;
    final deals = controller.clientVendorController;
    if (!deals.isRowBlank(i)) {
      final column = deals.sheetDef.columnBoundTo(
        SheetBindsTo.developedForParty,
      );
      final name = column == null
          ? 'this company'
          : (controller.dealTabAt(i).get(column.id)?.optionLabel ??
                'this company');
      final ok = await showConfirmDialog(
        context,
        title: 'Take $name off this part?',
        message:
            'Its quotation and the people ticked come off when the part '
            'saves. The company stays in the clients master.',
        confirmLabel: 'Take off',
        cancelLabel: 'Keep',
      );
      if (!ok || !mounted) return;
    }
    controller.removeDeal(i);
  }

  /// Cancel on the route panel. Stages laid out and not saved are asked
  /// about first — Cancel used to drop them without a word.
  Future<void> _cancelRoute() async {
    if (_routeDirty) {
      final discard = await showConfirmDialog(
        context,
        title: 'Discard route changes?',
        message:
            'The stages laid out here are not saved. Discarding puts the '
            'part\'s route back as it was.',
        confirmLabel: 'Discard',
        destructive: true,
      );
      if (!mounted || discard != true) return;
    }
    setState(() {
      _showRoutePanel = false;
      _routeMinimised = false;
      _routeDirty = false;
    });
  }

  void _openRoutePanel() => setState(() {
    _showRoutePanel = true;
    _routeMinimised = false;
  });

  Widget _routing() {
    // The cursor row's own part — not `savedItemId`, which falls back to
    // whatever was saved last, so a new unsaved row read as saved and opened
    // the panel on somebody else's part.
    final rowPartId = _controller.groupItemController.draft.entityId;
    if (_showRoutePanel) {
      // Rebuilt with the row's id on every frame, so a save while the panel
      // is open lands in its Part field without closing it.
      final panel = RouteCreationPanel(
        key: _routePanelKey,
        sheetStyle: true,
        initialPartId: rowPartId,
        pendingPartName: rowPartId == null ? _pinnedPartName() : null,
        madeHereItemIds: _madeHere,
        onDirtyChanged: (dirty) {
          if (mounted && dirty != _routeDirty) {
            setState(() => _routeDirty = dirty);
          }
        },
        onMinimise: () => setState(() => _routeMinimised = true),
        onSaved: (record) {
          setState(() {
            _showRoutePanel = false;
            _routeMinimised = false;
            _routeDirty = false;
          });
          _toast('Saved ${record.title}.');
          final id = _controller.groupItemController.draft.entityId;
          if (id != null) unawaited(_loadRoute(id));
        },
        onCancel: () => unawaited(_cancelRoute()),
      );
      if (!_routeMinimised) return panel;
      // Minimised: the panel kept, hidden, under its card.
      final onScreen =
          _routePanelKey.currentState?.stageNamesOnScreen ?? const <String>[];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Visibility(visible: false, maintainState: true, child: panel),
          _RouteCard(
            key: const ValueKey<String>('route_card'),
            title: _route?.title ?? 'Route',
            detail: _routeDirty ? 'Not saved yet' : null,
            stages: onScreen.isNotEmpty
                ? onScreen
                : [
                    for (final step in _route?.steps ?? const <RouteStep>[])
                      step.labelWith(const []),
                  ],
            actionLabel: 'Open',
            onAction: () => setState(() => _routeMinimised = false),
          ),
        ],
      );
    }

    // A part with a route shows it, minimised: what it is and its stages in
    // order, one click from its editor.
    final route = _route;
    if (route != null) {
      return _RouteCard(
        key: const ValueKey<String>('route_card'),
        title: route.title,
        detail:
            'v${route.version} · ${switch (route.status) {
              RouteStatus.active => 'Active',
              RouteStatus.draft => 'Draft',
              RouteStatus.retired => 'Retired',
            }}',
        stages: [for (final step in route.steps) step.fullLabelWith(const [])],
        actionLabel: 'Edit route',
        onAction: _openRoutePanel,
      );
    }

    final hasPart = rowPartId != null;
    return Row(
      children: [
        Expanded(
          child: Text(
            hasPart
                ? 'This part can be routed through the process stages.'
                : 'Save the part to attach a route — you can lay out the '
                      'stages now.',
            style: TextStyle(
              fontSize: 14,
              color: SoftErpTheme.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Tooltip(
          message: hasPart
              ? 'Author the stage order for this part'
              : 'Lay out the stages now; it attaches once the part is saved',
          child: AppButton(
            label: 'Author route',
            icon: Icons.route_rounded,
            variant: AppButtonVariant.secondary,
            dense: true,
            onPressed: _openRoutePanel,
          ),
        ),
      ],
    );
  }

  // ignore: unused_element
  Widget _notYetWired(String heading, String detail) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SoftErpTheme.warningBg,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        border: Border.all(color: SoftErpTheme.warningBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            heading,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: SoftErpTheme.warningText,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            detail,
            style: TextStyle(
              fontSize: 14,
              color: SoftErpTheme.warningText,
            ),
          ),
        ],
      ),
    );
  }

  Widget _section({
    required String id,
    required IconData icon,
    required String heading,
    // Null: the heading says it all (Developed For Self) — no body.
    required Widget? child,
    Widget? headingWidget,
    Widget? trailing,

    /// At the bar's very end, after [trailing], kept whole while [trailing]
    /// gives way: a date and time.
    Widget? trailingEnd,
    bool collapsed = false,
    double titleShare = _TitleBar.titleShare,
  }) {
    // Saving and editing are per row now (each row's own Save, then Edit), so
    // the section itself is never locked.
    final body = child;
    return Container(
      key: _sectionKeys[id],
      margin: const EdgeInsets.only(bottom: SheetStyle.cardGap),
      padding: const EdgeInsets.all(SheetStyle.cardPadding),
      decoration: SheetStyle.card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The heading's controls are clicked; Tab is for the fields below.
          SheetStep.noTab(
            Row(
              children: [
                // The part itself is the root and stays put; everything else can
                // be dragged onto another section to nest under it.
                // Nor Routing, which always sits under the machines.
                if (id != 'group_item' && id != 'routing')
                  Draggable<String>(
                    data: id,
                    feedback: Material(
                      elevation: 6,
                      borderRadius: BorderRadius.circular(
                        SoftErpTheme.radiusSm,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Text(
                          heading,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                    child: Tooltip(
                      message:
                          'Drag onto another section to nest $heading under it',
                      child: MouseRegion(
                        cursor: SystemMouseCursors.grab,
                        child: Icon(
                          Icons.drag_indicator_rounded,
                          key: ValueKey<String>('section_drag_$id'),
                          size: 22,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ),
                  ),
                // Fold / unfold, like a folder in a file tree.
                IconButton(
                  key: ValueKey<String>('section_toggle_$id'),
                  tooltip: collapsed ? 'Open $heading' : 'Fold $heading',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _toggle(id),
                  // One chevron that turns with the fold, in its time.
                  icon: AnimatedRotation(
                    turns: collapsed ? 0 : 0.25,
                    duration: SheetFold.duration,
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 22,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                SheetStyle.iconTile(icon),
                const SizedBox(width: 10),
                // The title at its own width (at most half the bar), the
                // chips in the rest on ONE row, right-aligned (user,
                // 2026-11-24); they give way by cutting the part code short.
                // Every section's chips end at one place: the part's bar and
                // Routing's, which have no buttons, keep their room.
                Expanded(
                  child: _TitleBar(
                    title:
                        headingWidget ??
                        Text(
                          heading,
                          key: _titleKey(id),
                          style: SheetStyle.sectionTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    chips: trailing ?? const SizedBox.shrink(),
                    tail: trailingEnd ?? const SizedBox.shrink(),
                    share: titleShare,
                  ),
                ),
                const SizedBox(width: 8),
                if (id == 'group_item' || id == 'routing')
                  const SizedBox(width: _sectionActionsWidth)
                else
                  ..._sectionActions(id, heading),
              ],
            ),
          ),
          // Folded is hidden, not thrown away: a route being laid out, a die
          // half typed, a raw sheet being edited all live in the body, and
          // building it only when open disposed them on every fold. Folding
          // and opening slide (owner, 2026-12-18: "feels smooth").
          if (body != null)
            SheetFold(
              open: !collapsed,
              // Folded: one row of what is in it. Tap to open.
              // Tab into a folded section unfolds it (the keyboard flow does).
              folded: SheetStep.noTab(
                InkWell(
                  key: ValueKey<String>('section_summary_$id'),
                  borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
                  onTap: () => _toggle(id),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
                    child: _SummaryLine(_sectionSummary(id)),
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [const SizedBox(height: 12), body],
              ),
            ),
        ],
      ),
    );
  }
}

/// A folded section's one line: labels muted, what was entered in the ink,
/// pairs split by a dot. Clipped at the card's edge, so the whole of it is on
/// the tooltip — one pair per line.
class _SummaryLine extends StatelessWidget {
  const _SummaryLine(this.pairs);

  final List<(String?, String)> pairs;

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    for (final (i, (label, value)) in pairs.indexed) {
      if (i > 0) {
        spans.add(
          TextSpan(
            // A record's own name starts a new one: a wider gap before it.
            text: label == null ? '   |   ' : '  ·  ',
            style: TextStyle(color: SoftErpTheme.textMuted),
          ),
        );
      }
      if (label != null) {
        spans.add(
          TextSpan(
            text: '$label ',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textSecondary,
            ),
          ),
        );
      }
      spans.add(
        TextSpan(
          text: value,
          style: TextStyle(
            fontWeight: label == null ? FontWeight.w800 : FontWeight.w700,
            color: SoftErpTheme.textPrimary,
          ),
        ),
      );
    }
    return Tooltip(
      message: [
        for (final (label, value) in pairs)
          label == null ? value : '$label: $value',
      ].join('\n'),
      waitDuration: const Duration(milliseconds: 400),
      child: Text.rich(
        TextSpan(children: spans),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14),
      ),
    );
  }
}

/// One level of the section tree: indented by [depth], with the guides a file
/// tree draws — `├─` / `└─` into this section, and a `│` for each ancestor
/// that still has a sibling to come.
class _TreeNode extends StatelessWidget {
  const _TreeNode({
    required this.indent,
    required this.depth,
    required this.continues,
    required this.isLast,
    required this.child,
  });

  /// The step per level, with room to spare and without.
  static const double wideIndent = 28;
  static const double compactIndent = 14;

  final double indent;
  final int depth;
  final List<bool> continues;
  final bool isLast;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (depth == 0) return child;
    // A Stack rather than a Row with IntrinsicHeight: the sections hold
    // LayoutBuilders, which cannot answer intrinsic sizes.
    return Stack(
      children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _TreeGuidePainter(
              indent: indent,
              depth: depth,
              continues: continues,
              isLast: isLast,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.only(left: depth * indent),
          child: child,
        ),
      ],
    );
  }
}

class _TreeGuidePainter extends CustomPainter {
  _TreeGuidePainter({
    required this.indent,
    required this.depth,
    required this.continues,
    required this.isLast,
  });

  final double indent;
  final int depth;
  final List<bool> continues;
  final bool isLast;

  /// Where a level's line runs: most of the way across its step (22 of 28).
  double get _offset => indent * 22 / 28;
  // Level with the middle of a section's header row, which sits one card
  // padding below the card's top edge.
  static const double _elbowY = SheetStyle.cardPadding + 18;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = SoftErpTheme.textMuted
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    // Ancestors with siblings still to come keep their line running past.
    for (var level = 0; level < continues.length; level += 1) {
      if (!continues[level]) continue;
      final x = level * indent + _offset;
      canvas.drawLine(Offset(x, -18), Offset(x, size.height), paint);
    }
    // This node: down from the parent, across into the card; on past it when
    // a sibling follows (├), stopping at the elbow when it is the last (└).
    final x = (depth - 1) * indent + _offset;
    canvas.drawLine(
      Offset(x, -18),
      Offset(x, isLast ? _elbowY : size.height),
      paint,
    );
    canvas.drawLine(Offset(x, _elbowY), Offset(depth * indent, _elbowY), paint);
  }

  @override
  bool shouldRepaint(_TreeGuidePainter old) =>
      old.indent != indent ||
      old.depth != depth ||
      old.isLast != isLast ||
      !listEquals(old.continues, continues);
}

/// What [_AddPropertyDialog] answers with.
class _NewProperty {
  const _NewProperty(this.name, this.kind, this.options);

  final String name;

  /// What the user picked: 'list', 'text', 'material' or 'gauge'.
  final String kind;
  final List<String> options;
}

/// Names a new property, says what kind of answer it takes and, for free
/// text, lists the answers to offer. Opened with [editing] it edits
/// that column's options only.
///
/// A `StatefulWidget` rather than a `StatefulBuilder` because of the text
/// controllers. The caller used to make one, `await showDialog`, then dispose
/// it on the next line — but a dialog keeps rebuilding through its **exit**
/// transition, so `_AnimatedState.didUpdateWidget` called `addListener` on a
/// controller that had already been disposed. That threw, and the half-built
/// frame surfaced as `A RenderFlex overflowed by 99284 pixels on the bottom`
/// and `Tried to build dirty widget in the wrong build scope` — none of which
/// name the controller. Owning them here ties their life to the route's.
class _AddPropertyDialog extends StatefulWidget {
  const _AddPropertyDialog({this.editing});

  /// The column whose options are being edited, or null to add one.
  final SheetProperty? editing;

  @override
  State<_AddPropertyDialog> createState() => _AddPropertyDialogState();
}

class _AddPropertyDialogState extends State<_AddPropertyDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _option = TextEditingController();
  String _kind = 'list';
  late final List<String> _options = [...?widget.editing?.options];

  bool get _editing => widget.editing != null;
  bool get _takesOptions => _kind == 'text';

  @override
  void dispose() {
    _name.dispose();
    _option.dispose();
    super.dispose();
  }

  /// Adds what is in the option box — several at once when pasted with
  /// commas — skipping blanks and ones already listed (ignoring case).
  void _addOption() {
    final typed = _option.text;
    if (typed.trim().isEmpty) return;
    setState(() {
      for (final raw in typed.split(',')) {
        final label = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
        if (label.isEmpty) continue;
        if (_options.any((o) => o.toLowerCase() == label.toLowerCase())) {
          continue;
        }
        _options.add(label);
      }
      _option.clear();
    });
  }

  void _submit() {
    // An option still in the box counts — nobody should lose the last one
    // for not pressing Enter.
    _addOption();
    if (_editing) {
      final editing = widget.editing!;
      Navigator.of(
        context,
      ).pop(_NewProperty(editing.name, editing.kind, List.of(_options)));
      return;
    }
    final name = _name.text.trim();
    if (name.isEmpty) return;
    Navigator.of(context).pop(
      _NewProperty(name, _kind, _takesOptions ? List.of(_options) : const []),
    );
  }

  static TextStyle get _heading => SheetStyle.subHeading;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        _editing ? 'Options for ${widget.editing!.name}' : 'Add a property',
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!_editing) ...[
                TextField(
                  key: const ValueKey('property_name'),
                  controller: _name,
                  autofocus: true,
                  style: const TextStyle(fontSize: 15),
                  decoration: const InputDecoration(
                    labelText: 'Property name',
                    hintText: 'Plating, Temper, Coating…',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 20),
                Text('Answer type', style: _heading),
                const SizedBox(height: 8),
                // Two equal rows rather than a Wrap: picking one never
                // reflows the others.
                for (final row in const [
                  [('list', 'A list of values'), ('material', 'A material')],
                  [('gauge', 'A gauge'), ('text', 'Free text')],
                ]) ...[
                  Row(
                    children: [
                      for (final (i, option) in row.indexed) ...[
                        if (i > 0) const SizedBox(width: 8),
                        Expanded(
                          child: _KindTile(
                            label: option.$2,
                            selected: _kind == option.$1,
                            onTap: () => setState(() => _kind = option.$1),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ],
              AnimatedSize(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                alignment: Alignment.topCenter,
                child: _editing || _takesOptions
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (!_editing) ...[
                            const SizedBox(height: 12),
                            Text('Options', style: _heading),
                            const SizedBox(height: 8),
                          ],
                          TextField(
                            key: const ValueKey('property_option'),
                            controller: _option,
                            autofocus: _editing,
                            style: const TextStyle(fontSize: 15),
                            decoration: InputDecoration(
                              labelText: 'Add an option',
                              hintText: 'Nickel, Chrome… then Enter',
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                tooltip: 'Add',
                                icon: const Icon(Icons.add_rounded),
                                onPressed: _addOption,
                              ),
                            ),
                            onSubmitted: (_) => _addOption(),
                          ),
                          if (_options.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final option in _options)
                                  InputChip(
                                    key: ValueKey('property_option_$option'),
                                    label: Text(
                                      option,
                                      style: const TextStyle(fontSize: 14),
                                    ),
                                    onDeleted: () =>
                                        setState(() => _options.remove(option)),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel', style: TextStyle(fontSize: 14)),
        ),
        // A new property needs a name before it can be added.
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _name,
          builder: (context, name, _) => FilledButton(
            key: const ValueKey('property_submit'),
            onPressed: _editing || name.text.trim().isNotEmpty ? _submit : null,
            child: Text(
              _editing ? 'Save options' : 'Add',
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ),
      ],
    );
  }
}

/// One answer type in [_AddPropertyDialog]'s picker: fills its half of the
/// row, so selecting it changes colour and weight but never its size.
class _KindTile extends StatelessWidget {
  const _KindTile({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? SoftErpTheme.accent.withValues(alpha: 0.10)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        side: BorderSide(
          color: selected ? SoftErpTheme.accent : SoftErpTheme.borderStrong,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? SoftErpTheme.accentInk : SoftErpTheme.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

/// The date and time in the Item Master heading. Given a [date], it is the
/// part's stamp; without one it is the clock, moved on each minute, for a part
/// the save has not stamped yet.
class _HeadingStamp extends StatefulWidget {
  const _HeadingStamp({
    super.key,
    required String this.date,
    this.time,
    this.stampKey,
  });
  const _HeadingStamp.now({super.key, this.stampKey})
    : date = null,
      time = null;

  final String? date;
  final String? time;
  final Key? stampKey;

  @override
  State<_HeadingStamp> createState() => _HeadingStampState();
}

class _HeadingStampState extends State<_HeadingStamp> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(_HeadingStamp old) {
    super.didUpdateWidget(old);
    _schedule();
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// Wakes at the next minute — only while it is showing the clock.
  void _schedule() {
    _tick?.cancel();
    _tick = null;
    if (widget.date != null) return;
    final now = DateTime.now();
    _tick = Timer(Duration(seconds: 60 - now.second), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  Widget build(BuildContext context) {
    final saved = widget.date != null;
    final now = DateTime.now();
    final date = widget.date ?? partStampDate(now);
    final time = saved ? widget.time : partStampTime(now);
    final colour = saved ? SoftErpTheme.textPrimary : SoftErpTheme.textMuted;
    return Tooltip(
      message: saved
          ? 'Saved on $date${time == null ? '' : ' at $time'}'
          : 'Not saved yet — saving stamps the date and time',
      child: Container(
        key: widget.stampKey ?? const ValueKey<String>('part_heading_stamp'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: SoftErpTheme.sectionSurface,
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusXs),
          border: Border.all(color: SoftErpTheme.border),
        ),
        child: Align(
          widthFactor: 1,
          heightFactor: 1,
          // Date and time on one row, at their own width (user,
          // 2026-11-24): the heading gives way on the part code instead.
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.event_rounded, size: 16, color: colour),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  date,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: colour,
                  ),
                ),
              ),
              if (time != null) ...[
                const SizedBox(width: 10),
                Icon(Icons.schedule_rounded, size: 16, color: colour),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    time,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: colour,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The part's photos beside the sheet while it is being worked on: one large,
/// the other views under it, and the gallery a click away. The same photos
/// as the line's thumbnail — read from the part's gallery, and read again
/// when they change ([EntityPhotosProvider.revisionOf]: a phone shot, a
/// gallery Save).
class _PartPhotosSection extends StatefulWidget {
  const _PartPhotosSection({
    super.key,
    required this.partId,
    required this.partName,
  });

  /// Null until the part is saved: photos are kept on a part.
  final int? partId;
  final String partName;

  @override
  State<_PartPhotosSection> createState() => _PartPhotosSectionState();
}

class _PartPhotosSectionState extends State<_PartPhotosSection> {
  EntityPhotosProvider? _store;
  List<PartPhoto> _photos = const [];
  bool _loading = false;
  String? _error;
  int _revision = -1;

  /// The photo drawn large: the one clicked, else the main one.
  int? _shownId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final store = context.read<EntityPhotosProvider>();
    if (!identical(store, _store)) {
      _store?.removeListener(_onStoreChanged);
      _store = store..addListener(_onStoreChanged);
      _revision = -1;
      _reload();
    }
  }

  @override
  void didUpdateWidget(covariant _PartPhotosSection old) {
    super.didUpdateWidget(old);
    if (old.partId != widget.partId) {
      _photos = const [];
      _shownId = null;
      _error = null;
      _revision = -1;
      _reload();
    }
  }

  @override
  void dispose() {
    _store?.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    // Photos saved here come and go with the queue: drawn again either way.
    if (mounted) setState(() {});
    _reload();
  }

  /// Reads the part's photos when there is a part and its photos changed.
  void _reload() {
    final id = widget.partId;
    final store = _store;
    if (id == null || store == null || (id < 0 && !store.queues)) return;
    final revision = store.revisionOf(PhotoOwner.item, '$id');
    if (revision == _revision) return;
    _revision = revision;
    unawaited(_load(id));
  }

  Future<void> _load(int id) async {
    // At once from what this computer last read; the server's list after.
    if (_photos.isEmpty) {
      final kept = await _store!.keptPartPhotos('$id');
      if (!mounted || widget.partId != id) return;
      setState(() {
        if (kept != null) _photos = kept;
        _loading = kept == null;
      });
    }
    try {
      final photos = await _store!.partPhotos('$id');
      // Another part was picked meanwhile: its own read answers for it.
      if (!mounted || widget.partId != id) return;
      setState(() {
        _photos = photos;
        _loading = false;
        _error = null;
        if (!photos.any((p) => p.id == _shownId)) _shownId = null;
      });
    } catch (error) {
      if (!mounted || widget.partId != id) return;
      setState(() {
        _loading = false;
        _error = 'The photos did not load: $error';
      });
    }
  }

  Future<void> _openGallery() async {
    final id = widget.partId;
    if (id == null || (id < 0 && _store?.queues != true)) return;
    await showPartPhotoGallery(
      context,
      itemId: '$id',
      partName: widget.partName,
      openOn: _shownId,
    );
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.partId;
    if (id == null) {
      return _note(
        Icons.add_a_photo_outlined,
        'Save the part to add its photos',
      );
    }
    if (id < 0 && _store?.queues != true) {
      return _note(
        Icons.cloud_upload_outlined,
        'Saved on this computer — add its photos once it reaches the server',
      );
    }
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    // What the server keeps, less removals still in the queue, then the
    // photos saved on this computer and not sent yet (doc 18).
    final store = _store;
    final removing = store?.removingFrom(PhotoOwner.item, '$id') ?? const <int>{};
    final views = <_PartView>[
      for (final p in _photos)
        if (!removing.contains(p.id))
          _PartView(id: p.id, primary: p.isPrimary, url: p.viewUrl, thumbUrl: p.thumbUrl),
      for (final q in store?.queuedFor(PhotoOwner.item, '$id') ?? const <QueuedPhoto>[])
        _PartView(id: q.tempId, primary: false, bytes: q.bytes, queued: q),
    ];
    final error = _error;
    if (error != null && views.isEmpty) {
      return _note(Icons.broken_image_outlined, error);
    }
    if (views.isEmpty) {
      return _note(
        Icons.add_a_photo_outlined,
        'No photos of ${widget.partName} yet',
        action: 'Add photos',
      );
    }
    final shown =
        views.where((p) => p.id == _shownId).firstOrNull ??
        views.where((p) => p.primary).firstOrNull ??
        views.first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SheetStyle.cardPadding,
        4,
        SheetStyle.cardPadding,
        12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: InkWell(
              key: const ValueKey<String>('part_photos_large'),
              borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
              onTap: _openGallery,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
                child: ColoredBox(
                  color: SoftErpTheme.sectionSurface,
                  child: shown.image(big: true, fit: BoxFit.contain),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              for (final photo in views) ...[
                _thumb(photo, selected: identical(photo, shown)),
                const SizedBox(width: 8),
              ],
              const Spacer(),
              TextButton.icon(
                key: const ValueKey<String>('part_photos_manage'),
                onPressed: _openGallery,
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: Text(
                  '${views.length} of $maxPartPhotos',
                  style: const TextStyle(fontSize: 14),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _thumb(_PartView photo, {required bool selected}) {
    return Tooltip(
      message: photo.queued != null
          ? (photo.queued!.refused == null
                ? 'Saved on this computer. Being sent to the server in the background.'
                : 'Not saved: ${photo.queued!.refused}. See the Action Center.')
          : photo.primary
          ? 'The main photo'
          : 'Show this view',
      child: InkWell(
        key: ValueKey<String>('part_photos_thumb_${photo.id}'),
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
        onTap: () => setState(() => _shownId = photo.id),
        child: Container(
          width: 52,
          height: 52,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
            border: Border.all(
              color: selected ? SoftErpTheme.accent : SoftErpTheme.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: photo.image(big: false, fit: BoxFit.cover),
        ),
      ),
    );
  }

  /// Nothing to show yet: why, and the way to add some when there is one.
  Widget _note(IconData icon, String text, {String? action}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(SheetStyle.cardPadding),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: SoftErpTheme.textMuted),
            const SizedBox(height: 8),
            Text(
              text,
              key: const ValueKey<String>('part_photos_note'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: SoftErpTheme.textSecondary,
              ),
            ),
            if (action != null) ...[
              const SizedBox(height: 10),
              FilledButton.icon(
                key: const ValueKey<String>('part_photos_add'),
                onPressed: _openGallery,
                icon: const Icon(Icons.add_a_photo_outlined, size: 18),
                label: Text(action, style: const TextStyle(fontSize: 14)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A section bar's title, its chips and its tail: the title at its natural
/// width (at most [titleShare] of the bar), the tail (a date) at the far
/// right at its natural width, the chips right-aligned against it in what is
/// left — so the chips give way first, then the tail, never the bar's end.
/// All centred on the bar's height. A Row cannot do it: a flexible child
/// wastes the share it does not use, a rigid one runs the bar past its end.
class _TitleBar extends MultiChildRenderObjectWidget {
  _TitleBar({
    required Widget title,
    required Widget chips,
    required Widget tail,
    this.share = titleShare,
  }) : super(children: [title, chips, tail]);

  /// The most of the bar the title may take; [titleShare] unless a section
  /// says otherwise.
  final double share;

  static const double gap = 12;
  static const double tailGap = 8;
  static const double titleShare = 0.55;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTitleBar()..share = share;

  @override
  void updateRenderObject(BuildContext context, _RenderTitleBar renderObject) {
    renderObject.share = share;
  }
}

class _TitleBarParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderTitleBar extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _TitleBarParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _TitleBarParentData> {
  double _share = _TitleBar.titleShare;
  set share(double value) {
    if (value == _share) return;
    _share = value;
    markNeedsLayout();
  }

  double get share => _share;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _TitleBarParentData) {
      child.parentData = _TitleBarParentData();
    }
  }

  @override
  void performLayout() {
    final title = firstChild!;
    final chips = childAfter(title)!;
    final tail = childAfter(chips)!;
    final width = constraints.maxWidth;
    final wanted = title.getMaxIntrinsicWidth(double.infinity);
    title.layout(
      BoxConstraints(maxWidth: math.min(wanted, width * share)),
      parentUsesSize: true,
    );
    var room = math.max(0.0, width - title.size.width - _TitleBar.gap);
    tail.layout(BoxConstraints(maxWidth: room), parentUsesSize: true);
    if (tail.size.width > 0)
      room = math.max(0.0, room - tail.size.width - _TitleBar.tailGap);
    // Too little left for even a chip's icon and padding: left out, not
    // squeezed past its own edges. (Their texts give way with … above this;
    // a min intrinsic width over-states it — a code counts as one long word.)
    _chipsHidden = room < 48;
    chips.layout(
      _chipsHidden ? const BoxConstraints() : BoxConstraints(maxWidth: room),
      parentUsesSize: true,
    );
    final height = math.max(
      title.size.height,
      math.max(chips.size.height, tail.size.height),
    );
    Offset centred(RenderBox box, double x) =>
        Offset(x, (height - box.size.height) / 2);
    (title.parentData! as _TitleBarParentData).offset = centred(title, 0);
    final tailLeft = width - tail.size.width;
    (tail.parentData! as _TitleBarParentData).offset = centred(tail, tailLeft);
    final chipsRight = tail.size.width > 0
        ? tailLeft - _TitleBar.tailGap
        : width;
    final shownChips = _chipsHidden ? 0.0 : chips.size.width;
    (chips.parentData! as _TitleBarParentData).offset = centred(
      chips,
      chipsRight - shownChips,
    );
    size = constraints.constrain(Size(width, height));
  }

  bool _chipsHidden = false;

  @override
  void paint(PaintingContext context, Offset offset) {
    var child = firstChild;
    var index = 0;
    while (child != null) {
      final data = child.parentData! as _TitleBarParentData;
      if (!(index == 1 && _chipsHidden))
        context.paintChild(child, data.offset + offset);
      child = data.nextSibling;
      index += 1;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    var child = lastChild;
    var index = childCount - 1;
    while (child != null) {
      final data = child.parentData! as _TitleBarParentData;
      if (!(index == 1 && _chipsHidden)) {
        final hit = result.addWithPaintOffset(
          offset: data.offset,
          position: position,
          hitTest: (result, transformed) =>
              child!.hitTest(result, position: transformed),
        );
        if (hit) return true;
      }
      child = data.previousSibling;
      index -= 1;
    }
    return false;
  }
}

/// The Routing section minimised: the route's name, its version or that it is
/// not saved yet, its stages in order — "1 Shearing → 2 Blanking" — and the
/// way back into the editor.
class _RouteCard extends StatelessWidget {
  const _RouteCard({
    super.key,
    required this.title,
    required this.stages,
    required this.actionLabel,
    required this.onAction,
    this.detail,
  });

  final String title;
  final String? detail;
  final List<String> stages;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final chips = <Widget>[];
    for (var i = 0; i < stages.length; i += 1) {
      if (i > 0) {
        chips.add(
          Icon(
            Icons.arrow_forward_rounded,
            size: 16,
            color: SoftErpTheme.textSecondary,
          ),
        );
      }
      chips.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: SoftErpTheme.accentSurface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: SoftErpTheme.border),
          ),
          child: Text(
            '${i + 1}  ${stages[i]}',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: SoftErpTheme.textPrimary,
            ),
          ),
        ),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: SoftErpTheme.textPrimary,
                    ),
                  ),
                  if (detail != null)
                    Text(
                      detail!,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (stages.isEmpty)
                Text(
                  'No stages yet.',
                  style: TextStyle(
                    fontSize: 14,
                    color: SoftErpTheme.textSecondary,
                  ),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: chips,
                ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        AppButton(
          key: const ValueKey<String>('route_card_open'),
          label: actionLabel,
          icon: Icons.route_rounded,
          variant: AppButtonVariant.secondary,
          dense: true,
          onPressed: onAction,
        ),
        // In the sheet's save column, with Save Part and Save Die.
        ...SheetSaveRow.end(unframed: true),
      ],
    );
  }
}

/// One of a part's photos as the sheet's photo section draws it: one the
/// server keeps (by URL), or one saved on this computer and waiting for the
/// queue (from its bytes, marked).
class _PartView {
  const _PartView({
    required this.id,
    required this.primary,
    this.url,
    this.thumbUrl,
    this.bytes,
    this.queued,
  });

  final int id;
  final bool primary;
  final String? url;
  final String? thumbUrl;
  final Uint8List? bytes;
  final QueuedPhoto? queued;

  Widget image({required bool big, required BoxFit fit}) {
    Widget broken(BuildContext context, Object error, StackTrace? stack) => Center(
      child: Icon(
        Icons.broken_image_outlined,
        size: big ? 32 : 18,
        color: SoftErpTheme.textMuted,
      ),
    );
    final bytes = this.bytes;
    if (bytes == null) {
      // Kept on this computer under the asset: drawn from the disk once seen.
      return PaperImage(
        url: (big ? url : thumbUrl) ?? url ?? '',
        cacheKey: FileCache.assetKey(id, thumb: !big && thumbUrl != null),
        fit: fit,
        errorBuilder: broken,
      );
    }
    final waiting = queued?.refused == null;
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.memory(bytes, fit: fit, errorBuilder: broken),
        Positioned(
          right: 3,
          top: 3,
          child: Icon(
            waiting ? Icons.schedule_rounded : Icons.error_rounded,
            key: ValueKey<String>('part_photos_queued_$id'),
            size: big ? 20 : 14,
            color: waiting ? SoftErpTheme.textMuted : SoftErpTheme.dangerText,
          ),
        ),
      ],
    );
  }
}
