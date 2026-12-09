import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:core_erp/core/media/paper_image.dart';
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/app_flow_hooks.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/services/generic_asset_service.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../items/domain/item_definition.dart';
import '../../../items/presentation/providers/items_provider.dart';
import '../../../items/presentation/screens/items_screen.dart';
import '../../../items/domain/item_expression.dart';
import '../../../items/presentation/widgets/item_expression_field.dart';
import '../../../items/presentation/utils/naming_format_helper.dart';
import '../../../groups/presentation/group_picker_field.dart';
import '../../domain/inventory_set_definition.dart';
import '../../domain/set_name_builder.dart';
import '../providers/inventory_provider.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

/// The shelf handoff runs in two visible legs: the composition row drifts left
/// and fades, then the shelf tile flies in from the right. Paced so the carry
/// over reads as one continuous movement rather than a swap.
const Duration _kDepartureDuration = Duration(milliseconds: 460);
const Duration _kArrivalDuration = Duration(milliseconds: 520);
const Duration _kShelfMotionDuration = Duration(milliseconds: 460);

class InventorySetEditorDialog extends StatefulWidget {
  const InventorySetEditorDialog({
    super.key,
    this.setDefinition,
    this.onSaved,
    this.onCancel,
  });

  final InventorySetDefinition? setDefinition;

  /// Set when embedded: replaces closing with the saved set.
  final ValueChanged<InventorySetDefinition>? onSaved;

  /// Set when embedded: replaces closing.
  final VoidCallback? onCancel;

  static Future<void> open(
    BuildContext context, {
    InventorySetDefinition? setDefinition,
  }) {
    return showErpFormDialog<void>(
      context,
      // Headroom for the third column; the dialog only grows into it once
      // completed rows start parking on the shelf.
      maxWidth: 1400,
      maxHeight: 780,
      child: InventorySetEditorDialog(setDefinition: setDefinition),
    );
  }

  @override
  State<InventorySetEditorDialog> createState() =>
      _InventorySetEditorDialogState();
}

class _InventorySetEditorDialogState extends State<InventorySetEditorDialog> {
  /// How many trailing rows stay in the editing column when Add Row pushes the
  /// older ones onto the shelf.
  static const int _maxEditorRows = 2;

  static const double _twoColumnWidth = 1120;
  static const double _threeColumnWidth = 1400;

  final _formKey = GlobalKey<FormState>();
  final GlobalKey _compositionViewportKey = GlobalKey();
  final ScrollController _compositionScrollController = ScrollController();
  late final TextEditingController _nameController;

  late final List<_EditableInventorySetLine> _lines;

  /// Rows that have finished the handoff and now live on the shelf, in shelf
  /// display order: newest first, and the user can drag them around. This is
  /// presentation only — saved line positions still follow composition order.
  final List<_EditableInventorySetLine> _shelfOrder =
      <_EditableInventorySetLine>[];

  /// Rows mid-flight: still occupying their slot in the composition column,
  /// animating out, not yet drawn on the shelf.
  final Set<_EditableInventorySetLine> _departingLines =
      <_EditableInventorySetLine>{};

  /// Rows that finished their exit while a drag or fling was still running;
  /// their slot closes once the scroll settles.
  final Set<_EditableInventorySetLine> _awaitingScrollSettle =
      <_EditableInventorySetLine>{};

  /// Shelved rows the user tapped back open; they stay in the editing column
  /// until the next Add Row.
  final Set<_EditableInventorySetLine> _pinnedLines =
      <_EditableInventorySetLine>{};

  /// The group the set is filed under, or null for a set nobody has filed.
  /// Stored in the entity_links graph rather than on the set, which is why the
  /// save sends it as its own key.
  int? _selectedGroupId;

  /// The set's photo, held as the read URL the upload returns — the same shape
  /// clients and vendors use, so it needs no set id and works before first save.
  String _photoUrl = '';
  bool _isUploadingPhoto = false;

  ValueNotifier<bool>? _scrollingNotifier;
  double _pendingCompensation = 0;
  double _compensationAnchor = 0;
  bool _isCompensationScheduled = false;

  bool get _isEditMode => widget.setDefinition != null;

  /// The version this form was filled from. Sent with the save, so a set that
  /// moved on refuses the write instead of losing the other person's edit.
  int? _expectedVersion;

  /// Whether anything in this form has been changed by hand. A reload throws
  /// the lot away, so it is only done silently while this is false.
  bool _touched = false;

  /// Whether the Set Name was typed rather than built from the items. Like an
  /// item's name: built from its parts until someone types one, and a typed
  /// name is never written over.
  bool _nameTyped = false;

  /// How the name is arranged — the items' order, what joins them, which
  /// are left out. Until someone arranges it, [buildSetName]'s.
  SetNameArrangement _arrangement = SetNameArrangement();

  /// The name the items in Composition give, right now, as arranged.
  String get _builtName {
    final labels = [
      for (final line in _lines)
        if (line.itemId != null) line.itemLabel,
    ];
    _arrangement.sync(labels);
    return _arrangement.touched ? _arrangement.compose() : buildSetName(labels);
  }

  /// An arrangement change: the name follows it again, even over a typed one
  /// — arranging IS choosing the name.
  void _arrange(void Function() change) {
    setState(() {
      change();
      _touched = true;
      _nameTyped = false;
      _followItems();
    });
  }

  /// Puts the built name in the box while the name is not a typed one.
  void _followItems() {
    if (_nameTyped) return;
    final built = _builtName;
    if (_nameController.text == built) return;
    _nameController.value = TextEditingValue(
      text: built,
      selection: TextSelection.collapsed(offset: built.length),
    );
  }

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    _lines = <_EditableInventorySetLine>[];
    _seedFrom(widget.setDefinition);
    _compositionScrollController.addListener(_handleCompositionScroll);
    // The set may have moved on since whoever opened this drew their list.
    // Catching that here is what makes a refused save rare, and meaningful
    // when it does happen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshFromServer();
    });
  }

  /// Fills the whole form from [set] — name, group, photo, rows and version.
  ///
  /// Every row is rebuilt, so this first forgets the old ones exactly as
  /// [_removeLine] does: the listener comes off, the controllers are disposed,
  /// and all four identity collections are purged. They hold *references* to
  /// the row objects, and a stranded entry means an animation applied to a row
  /// that no longer exists.
  void _seedFrom(InventorySetDefinition? set) {
    for (final line in _lines) {
      line.quantityController.removeListener(_handleQuantityChanged);
      line.dispose();
    }
    _lines.clear();
    _shelfOrder.clear();
    _departingLines.clear();
    _awaitingScrollSettle.clear();
    _pinnedLines.clear();
    // The handoff is measured against rows that are all gone now.
    _pendingCompensation = 0;
    _compensationAnchor = 0;
    _isCompensationScheduled = false;
    _scrollingNotifier?.removeListener(_flushSettledDepartures);
    _scrollingNotifier = null;

    _nameController.text = set?.name ?? '';
    _selectedGroupId = set?.groupId;
    _photoUrl = set?.photoUrl ?? '';
    _expectedVersion = set?.version;
    _touched = false;

    _lines.addAll(
      set?.lines.map(
            (line) => _EditableInventorySetLine(
              itemId: line.itemId,
              variationLeafNodeId: line.variationLeafNodeId,
              selectionKey: '${line.itemId}::${line.variationLeafNodeId}',
              itemLabel: line.itemDisplayName.trim().isEmpty
                  ? line.itemName
                  : line.itemDisplayName,
              variationPathLabel: line.variationPathLabel,
              variationPathNodeIds: line.variationPathNodeIds,
              quantity: line.quantity.toString(),
            ),
          ) ??
          <_EditableInventorySetLine>[_EditableInventorySetLine()],
    );
    for (final line in _lines) {
      line.quantityController.addListener(_handleQuantityChanged);
    }
    // A saved set keeps its name unless that name IS the built one, in which
    // case it goes on following its items.
    _arrangement = SetNameArrangement();
    final stored = (set?.name ?? '').trim();
    _nameTyped = stored.isNotEmpty && stored != _builtName;
    _followItems();
    // An existing set opens with its older rows already shelved — no flight.
    // Reversed so the shelf starts out newest-first like every later arrival.
    _shelfOrder.addAll(_positionalDepartures().reversed);
    if (_compositionScrollController.hasClients) {
      _compositionScrollController.jumpTo(0);
    }
  }

  /// Re-reads the set behind this form. Silent when nothing has been typed;
  /// otherwise the user is asked, because taking the server's copy throws away
  /// what they have in front of them.
  Future<void> _refreshFromServer({bool force = false}) async {
    final id = widget.setDefinition?.id;
    if (id == null) return;
    final inventory = context.read<InventoryProvider>();
    await inventory.initialize();
    await inventory.reloadSets();
    if (!mounted) return;
    final fresh = inventory.sets.where((set) => set.id == id).firstOrNull;
    if (fresh == null || fresh.version == _expectedVersion) return;
    if (!force && _touched) return;
    setState(() => _seedFrom(fresh));
  }

  @override
  void dispose() {
    _scrollingNotifier?.removeListener(_flushSettledDepartures);
    _compositionScrollController.removeListener(_handleCompositionScroll);
    _compositionScrollController.dispose();
    _nameController.dispose();
    for (final line in _lines) {
      line.quantityController.removeListener(_handleQuantityChanged);
      line.dispose();
    }
    super.dispose();
  }

  /// Uploads a picture for the set and keeps the returned read URL. Mirrors the
  /// client and vendor photo flow, so there is one upload path to reason about.
  /// Someone else changed this set while it was open. Reloading is the only way
  /// to save again, and it is destructive: the save replaces the name, the
  /// photo, the group link and the lines together, so keeping half of this form
  /// would just relocate the lost edit.
  Future<void> _offerReload(String? message) async {
    final name = widget.setDefinition?.name ?? 'This set';
    if (_isUploadingPhoto) {
      // A reload mid-upload would land the finished URL on a photo that has
      // since been replaced.
      showAppToast(
        context,
        'Wait for the picture to finish uploading, then try again.',
        kind: AppToastKind.warning,
      );
      return;
    }
    final reload = await showConfirmDialog(
      context,
      title: '"$name" changed while you had it open',
      message:
          '${message ?? 'Someone else edited this set.'}\n\n'
          'Reloading brings in their version and discards everything you have '
          'typed here. Keeping your edits leaves them on screen, but this set '
          'cannot be saved until you reload.',
      confirmLabel: 'Discard and reload',
      cancelLabel: 'Keep my edits',
    );
    if (!reload || !mounted) return;
    await _refreshFromServer(force: true);
  }

  Future<void> _pickSetPhoto() async {
    // Taken before the picker's await, while the context is certainly live.
    final service = GenericAssetService.resolve(context);
    const typeGroup = XTypeGroup(
      label: 'Images',
      extensions: <String>['png', 'jpg', 'jpeg', 'webp'],
    );
    final file = await openFile(acceptedTypeGroups: const [typeGroup]);
    if (file == null) return;

    setState(() => _isUploadingPhoto = true);
    try {
      final bytes = await file.readAsBytes();
      final contentType =
          file.mimeType ??
          lookupMimeType(file.name, headerBytes: bytes.take(24).toList()) ??
          'image/png';
      final queued = await service.queueUpload(
        bytes: bytes,
        fileName: file.name,
        contentType: contentType,
        label: 'Set photo',
      );
      if (queued != null) {
        if (!mounted) return;
        setState(() {
          _photoUrl = queued;
          _touched = true;
        });
        return;
      }
      final intent = await service.createUploadIntent(
        GenericAssetUploadIntentInput(
          fileName: file.name,
          contentType: contentType,
          sizeBytes: bytes.length,
          sha256: sha256.convert(bytes).toString(),
        ),
      );
      // A mock intent has nothing to PUT to; the read URL still comes back.
      if (intent.uploadUrl.host != 'mock.local') {
        final response = await http.put(
          intent.uploadUrl,
          headers: intent.headers,
          body: bytes,
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw Exception('Upload failed with status ${response.statusCode}.');
        }
      }
      final readUrl = intent.readUrl;
      if (readUrl == null) throw Exception('Upload returned no read URL.');
      if (!mounted) return;
      setState(() {
        _photoUrl = readUrl;
        _touched = true;
      });
    } catch (error) {
      if (!mounted) return;
      showAppSnack(SnackBar(content: Text('Photo upload failed: $error')));
    } finally {
      if (mounted) setState(() => _isUploadingPhoto = false);
    }
  }

  /// Keeps the left-column preview quantities in sync while the user types.
  void _handleQuantityChanged() {
    if (!mounted) {
      return;
    }
    _touched = true;
    setState(() {});
  }

  bool _isLineComplete(_EditableInventorySetLine line) {
    if (line.selectionKey == null || line.itemId == null) {
      return false;
    }
    return (int.tryParse(line.quantityController.text.trim()) ?? 0) > 0;
  }

  /// Rows Add Row pushes off: complete, not reopened, and no longer among the
  /// trailing [_maxEditorRows].
  List<_EditableInventorySetLine> _positionalDepartures() {
    final departures = <_EditableInventorySetLine>[];
    for (var index = 0; index < _lines.length - _maxEditorRows; index++) {
      final line = _lines[index];
      if (_pinnedLines.contains(line) || !_isLineComplete(line)) {
        continue;
      }
      departures.add(line);
    }
    return departures;
  }

  /// Scrolling a finished row up past the top of the composition column hands
  /// it to the shelf, the same as Add Row does.
  void _handleCompositionScroll() {
    if (!mounted || !_compositionScrollController.hasClients) {
      return;
    }
    final viewportBox =
        _compositionViewportKey.currentContext?.findRenderObject()
            as RenderBox?;
    if (viewportBox == null || !viewportBox.hasSize) {
      return;
    }
    final departures = <_EditableInventorySetLine>[];
    for (var index = 0; index < _lines.length - 1; index++) {
      final line = _lines[index];
      if (_shelfOrder.contains(line) ||
          _departingLines.contains(line) ||
          _pinnedLines.contains(line) ||
          !_isLineComplete(line)) {
        continue;
      }
      final rowContext = line.rowKey.currentContext;
      if (rowContext == null || !rowContext.mounted) {
        continue;
      }
      RenderBox? rowBox;
      try {
        rowBox = rowContext.findRenderObject() as RenderBox?;
      } catch (_) {
        continue;
      }
      if (rowBox == null || !rowBox.hasSize || !rowBox.attached || !viewportBox.attached) {
        continue;
      }
      final top = rowBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy;
      if (top + rowBox.size.height < -8) {
        departures.add(line);
      }
    }
    _beginDeparture(departures);
  }

  /// Scroll and animation callbacks can land mid-frame, where setState would
  /// throw; defer to the next frame when that happens.
  bool _deferToNextFrame(VoidCallback action) {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      return false;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        action();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
    return true;
  }

  void _beginDeparture(List<_EditableInventorySetLine> lines) {
    final fresh = lines
        .where(
          (line) =>
              !_shelfOrder.contains(line) && !_departingLines.contains(line),
        )
        .toList(growable: false);
    if (fresh.isEmpty || !_isShelfEnabled || !mounted) {
      return;
    }
    if (_deferToNextFrame(() => _beginDeparture(fresh))) {
      return;
    }
    setState(() {
      _departingLines.addAll(fresh);
    });
  }

  /// Second leg of the handoff. The row has faded out by now, so its slot can
  /// close — but not while a drag or fling is running, since the scroll
  /// correction below would cancel the gesture. Holding an invisible slot for a
  /// moment costs nothing.
  void _completeDeparture(_EditableInventorySetLine line) {
    if (!mounted || !_departingLines.contains(line)) {
      return;
    }
    _watchScrollSettle();
    if (_scrollingNotifier?.value ?? false) {
      _awaitingScrollSettle.add(line);
      return;
    }
    if (_deferToNextFrame(() => _completeDeparture(line))) {
      return;
    }

    final vacated = _extentVacatedAboveFold(line);
    if (vacated > 0 && !_isCompensationScheduled) {
      _compensationAnchor = _compositionScrollController.position.pixels;
    }
    setState(() {
      _departingLines.remove(line);
      // Last in, first out: a new arrival always lands on top, whatever order
      // the user has dragged the rest into.
      _shelfOrder.insert(0, line);
    });
    _scheduleScrollCompensation(vacated);
  }

  void _watchScrollSettle() {
    if (!_compositionScrollController.hasClients) {
      return;
    }
    final notifier = _compositionScrollController.position.isScrollingNotifier;
    if (identical(_scrollingNotifier, notifier)) {
      return;
    }
    _scrollingNotifier?.removeListener(_flushSettledDepartures);
    _scrollingNotifier = notifier;
    notifier.addListener(_flushSettledDepartures);
  }

  void _flushSettledDepartures() {
    if ((_scrollingNotifier?.value ?? false) || _awaitingScrollSettle.isEmpty) {
      return;
    }
    final settled = _awaitingScrollSettle.toList(growable: false);
    _awaitingScrollSettle.clear();
    for (final line in settled) {
      _completeDeparture(line);
    }
  }

  /// Height the row is about to give back from above the viewport top — the
  /// part that would otherwise yank the visible rows upward.
  double _extentVacatedAboveFold(_EditableInventorySetLine line) {
    if (!_compositionScrollController.hasClients) {
      return 0;
    }
    final viewportBox =
        _compositionViewportKey.currentContext?.findRenderObject()
            as RenderBox?;
    final rowContext = line.rowKey.currentContext;
    if (rowContext == null || !rowContext.mounted) {
      return 0;
    }
    RenderBox? rowBox;
    try {
      rowBox = rowContext.findRenderObject() as RenderBox?;
    } catch (_) {
      return 0;
    }
    if (viewportBox == null ||
        rowBox == null ||
        !viewportBox.hasSize ||
        !rowBox.hasSize ||
        !viewportBox.attached ||
        !rowBox.attached) {
      return 0;
    }
    try {
      if (rowBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy >= 0) {
        return 0;
      }
    } catch (_) {
      return 0;
    }
    return rowBox.size.height + 12;
  }

  void _scheduleScrollCompensation(double vacated) {
    if (vacated <= 0) {
      return;
    }
    _pendingCompensation += vacated;
    if (_isCompensationScheduled) {
      return;
    }
    _isCompensationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _isCompensationScheduled = false;
      final total = _pendingCompensation;
      _pendingCompensation = 0;
      if (!mounted || !_compositionScrollController.hasClients) {
        return;
      }
      final position = _compositionScrollController.position;
      final target = (_compensationAnchor - total).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if ((position.pixels - target).abs() > 0.5) {
        _compositionScrollController.jumpTo(target);
      }
    });
  }

  bool get _isShelfEnabled => MediaQuery.of(context).size.width >= 900;

  @override
  Widget build(BuildContext context) {
    final inventory = context.watch<InventoryProvider>();
    final items =
        context
            .watch<ItemsProvider>()
            .items
            .where((item) => !item.isArchived)
            .toList(growable: false)
          ..sort(
            (a, b) => a.displayName.toLowerCase().compareTo(
              b.displayName.toLowerCase(),
            ),
          );
    final selectableReferences = _buildSelectableReferences(items);
    final selectableReferenceByKey = {
      for (final reference in selectableReferences) reference.key: reference,
    };
    final previewEntries = _buildPreviewEntries(
      items: items,
      selectableReferenceByKey: selectableReferenceByKey,
    );

    final isNarrow = MediaQuery.of(context).size.width < 900;

    final editorIndices = <int>[];
    for (var index = 0; index < _lines.length; index++) {
      // Departing rows keep their slot in the composition column until their
      // exit animation finishes.
      if (isNarrow || !_shelfOrder.contains(_lines[index])) {
        editorIndices.add(index);
      }
    }
    final hasShelf = !isNarrow && _shelfOrder.isNotEmpty;

    final header = Container(
      height: 76,
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFBFBFB)),
        border: Border(bottom: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFE7EBF0)))),
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _isEditMode ? 'Edit Set' : 'Create Set',
                  style: _inventoryInterStyle(
                    color: SoftErpTheme.adaptInk(const Color(0xFF111827)),
                    size: 22,
                    weight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Build a named composition of exact item variations and quantities.',
                  style: _inventoryInterStyle(
                    color: SoftErpTheme.adaptInk(const Color(0xFF6B7280)),
                    size: 13,
                    weight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: widget.onCancel ?? () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );

    final footer = Container(
      height: 76,
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFFBFBFB)),
        border: Border(top: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFE7EBF0)))),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(16)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.secondary,
            onPressed: widget.onCancel ?? () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 12),
          AppButton(
            label: _isEditMode ? 'Save Changes' : 'Create Set',
            isLoading: inventory.isSaving,
            onPressed: _save,
          ),
        ],
      ),
    );

    final detailsCard = _CreateGroupSurfaceCard(
      title: 'Set Details',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            key: const ValueKey<String>('set-editor-name-field'),
            controller: _nameController,
            onChanged: (value) => setState(() {
              _touched = true;
              // Emptied by hand: back to following the items.
              _nameTyped = value.trim().isNotEmpty;
              if (!_nameTyped) _followItems();
            }),
            style: _inventoryInterStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF0F172A)),
              size: 14,
              weight: FontWeight.w500,
            ),
            decoration: _editorFieldDecoration(
              label: 'Set Name',
              helper: _nameHelper(),
            ).copyWith(
              helperMaxLines: 2,
              suffixIcon: _useBuiltNameButton(),
            ),
            validator: (value) =>
                value == null || value.trim().isEmpty ? 'Required' : null,
          ),
          _nameArranger(),
          const SizedBox(height: 16),
          // The same scope an item files into, so a group holds a kit next to
          // the items it is built from. Optional: a set need not be filed.
          GroupPickerField(
            tapTargetKey: const ValueKey<String>('set-editor-group-field'),
            value: _selectedGroupId,
            scope: GroupPickerScope.filable,
            decoration: _editorFieldDecoration(
              label: 'Group',
              helper: 'File the set beside the items it is built from.',
            ),
            dialogTitle: 'Group',
            nullOptionLabel: 'Ungrouped',
            onChanged: (value) => setState(() {
              _selectedGroupId = value;
              _touched = true;
            }),
          ),
          const SizedBox(height: 16),
          _SetPhotoField(
            photoUrl: _photoUrl,
            isUploading: _isUploadingPhoto,
            onPick: _pickSetPhoto,
            onClear: () => setState(() {
              _photoUrl = '';
              _touched = true;
            }),
          ),
        ],
      ),
    );

    final leftColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        detailsCard,
        const SizedBox(height: 24),
        _SetSelectionPreviewCard(entries: previewEntries),
      ],
    );

    final shelfCard = _CreateGroupSurfaceCard(
      title: 'Added Items',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Newest on top. Drag to rearrange, or tap one to reopen it.',
            style: _inventoryInterStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
              size: 12,
              weight: FontWeight.w400,
            ),
          ),
          const SizedBox(height: 16),
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            onReorder: _handleShelfReorder,
            // The default proxy paints an opaque elevated sheet over the tile;
            // the tile already carries its own surface.
            proxyDecorator: (child, index, animation) =>
                Material(color: Colors.transparent, child: child),
            children: [
              for (var slot = 0; slot < _shelfOrder.length; slot++)
                Padding(
                  key: ObjectKey(_shelfOrder[slot]),
                  padding: EdgeInsets.only(
                    bottom: slot == _shelfOrder.length - 1 ? 0 : 10,
                  ),
                  child: _buildShelvedTile(
                    line: _shelfOrder[slot],
                    dragIndex: slot,
                    selectableReferenceByKey: selectableReferenceByKey,
                  ),
                ),
            ],
          ),
        ],
      ),
    );

    final compositionCard = _CreateGroupSurfaceCard(
      title: 'Composition',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Each row must point to an exact item variation instance.',
            style: _inventoryInterStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
              size: 12,
              weight: FontWeight.w400,
            ),
          ),
          const SizedBox(height: 16),
          // No AnimatedSize here: a departing row has already faded out by the
          // time its slot closes, and an animated collapse would fight the
          // scroll compensation in _completeDeparture.
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var slot = 0; slot < editorIndices.length; slot++) ...[
                _DepartingLineRow(
                  key: ObjectKey(_lines[editorIndices[slot]]),
                  rowKey: _lines[editorIndices[slot]].rowKey,
                  isDeparting: _departingLines.contains(
                    _lines[editorIndices[slot]],
                  ),
                  duration: _kDepartureDuration,
                  onDeparted: () =>
                      _completeDeparture(_lines[editorIndices[slot]]),
                  child: _buildLineRow(
                    index: editorIndices[slot],
                    line: _lines[editorIndices[slot]],
                    selectableReferences: selectableReferences,
                    selectableReferenceByKey: selectableReferenceByKey,
                  ),
                ),
                if (slot != editorIndices.length - 1)
                  const SizedBox(height: 12),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              label: 'Add Row',
              variant: AppButtonVariant.secondary,
              onPressed: _addLine,
            ),
          ),
        ],
      ),
    );

    final content = Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          header,
          if (isNarrow)
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    leftColumn,
                    const SizedBox(height: 24),
                    compositionCard,
                  ],
                ),
              ),
            )
          else
            // Each column scrolls on its own so the shelf stays in view while
            // the composition list runs long — and so scrolling the rows is
            // what drives the handoff.
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Keyed so inserting the shelf column re-parents rather
                    // than shifting the composition scroll view onto a
                    // different element (and its controller with it).
                    Expanded(
                      key: const ValueKey<String>('set-editor-details-column'),
                      flex: 4,
                      child: SingleChildScrollView(child: leftColumn),
                    ),
                    const SizedBox(width: 24),
                    if (hasShelf) ...[
                      Expanded(
                        key: const ValueKey<String>('set-editor-shelf-column'),
                        flex: 4,
                        child: SingleChildScrollView(child: shelfCard),
                      ),
                      const SizedBox(width: 24),
                    ],
                    Expanded(
                      key: const ValueKey<String>(
                        'set-editor-composition-column',
                      ),
                      flex: 6,
                      child: SingleChildScrollView(
                        key: _compositionViewportKey,
                        controller: _compositionScrollController,
                        child: compositionCard,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          footer,
        ],
      ),
    );

    final surface = Material(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(16),
      child: content,
    );

    if (isNarrow) {
      return surface;
    }

    // The dialog widens as the shelf column appears rather than squeezing the
    // composition rows into the existing two-column width.
    return LayoutBuilder(
      builder: (context, constraints) {
        return Center(
          child: AnimatedContainer(
            duration: _kShelfMotionDuration,
            curve: Curves.easeOutCubic,
            width: math.min(
              hasShelf ? _threeColumnWidth : _twoColumnWidth,
              constraints.maxWidth,
            ),
            height: math.min(740.0, constraints.maxHeight),
            child: surface,
          ),
        );
      },
    );
  }

  Widget _buildLineRow({
    required int index,
    required _EditableInventorySetLine line,
    required List<_SelectableSetReference> selectableReferences,
    required Map<String, _SelectableSetReference> selectableReferenceByKey,
  }) {
    final selectedReference = line.selectionKey == null
        ? null
        : selectableReferenceByKey[line.selectionKey!];
    final itemLabel =
        selectedReference?.itemLabel ??
        (line.itemLabel.trim().isEmpty ? null : line.itemLabel);
    final variationLabel =
        selectedReference?.variationPathLabel ??
        (line.variationPathLabel.trim().isEmpty
            ? null
            : line.variationPathLabel);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 5,
                child: SearchableSelectField<String?>(
                  tapTargetKey: ValueKey<String>('inventory-set-item-$index'),
                  value: line.selectionKey,
                  decoration: _editorFieldDecoration(
                    label: 'Item',
                    helper:
                        'Search by item name, alias, or variation-path terms.',
                  ),
                  dialogTitle: 'Select Item',
                  searchHintText: 'Search item or variation path',
                  options: selectableReferences
                      .map(
                        (reference) => SearchableSelectOption<String?>(
                          value: reference.key,
                          label: reference.optionLabel,
                          searchText: reference.searchText,
                        ),
                      )
                      .toList(growable: false),
                  // Someone entering a factory's books hits items that do not
                  // exist yet on nearly every row. Sending them out to the
                  // items master and back loses the set they were halfway
                  // through building, so the item is made from here.
                  canCreateOption: (query, _) => query.trim().isNotEmpty,
                  createOptionLabelBuilder: (query) =>
                      'Create item "${query.trim()}"',
                  onCreateOption: _createItemForLine,
                  // The `+` line lives in the picker rather than behind it:
                  // stacking a dialog on the dialog you are already in means
                  // losing sight of the row you were filling.
                  inlinePanelBuilder: _expressionPanel,
                  onChanged: (value) => _handleReferenceSelection(
                    index,
                    value,
                    selectableReferenceByKey,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                flex: 2,
                child: TextFormField(
                  controller: line.quantityController,
                  focusNode: line.quantityFocusNode,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: _inventoryInterStyle(
                    color: SoftErpTheme.adaptInk(const Color(0xFF0F172A)),
                    size: 14,
                    weight: FontWeight.w600,
                  ),
                  decoration: _editorFieldDecoration(
                    label: 'Qty',
                    helper: 'Required',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: IconButton(
                  onPressed: _lines.length == 1
                      ? null
                      : () => _removeLine(index),
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: SoftErpTheme.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFD8E0EA))),
            ),
            child: itemLabel == null
                ? Row(
                    children: [
                      Icon(
                        Icons.link_off_rounded,
                        size: 16,
                        color: SoftErpTheme.textMuted,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Pick an exact item reference.',
                        style: _inventoryInterStyle(
                          color: SoftErpTheme.textMuted,
                          size: 12,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ],
                  )
                : Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _ReadOnlyReferenceChip(
                        icon: Icons.inventory_2_outlined,
                        label: itemLabel,
                      ),
                      _ReadOnlyReferenceChip(
                        icon: selectedReference?.variationLeafNodeId == 0
                            ? Icons.layers_clear_outlined
                            : Icons.account_tree_outlined,
                        label: variationLabel ?? 'Base item',
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildShelvedTile({
    required _EditableInventorySetLine line,
    required int dragIndex,
    required Map<String, _SelectableSetReference> selectableReferenceByKey,
  }) {
    final reference = selectableReferenceByKey[line.selectionKey];
    final itemLabel = reference?.itemLabel ?? line.itemLabel.trim();
    final variationLabel =
        reference?.variationPathLabel ?? line.variationPathLabel.trim();
    return _ShelvedLineTile(
      dragIndex: dragIndex,
      itemLabel: itemLabel.isEmpty ? 'Item #${line.itemId}' : itemLabel,
      variationLabel: variationLabel.isEmpty ? 'Base item' : variationLabel,
      isBaseItem:
          (reference?.variationLeafNodeId ?? line.variationLeafNodeId) == 0,
      quantity: int.tryParse(line.quantityController.text.trim()) ?? 0,
      onReopen: () => _reopenLine(line),
      onRemove: _lines.length == 1
          ? null
          : () => _removeLine(_lines.indexOf(line)),
    );
  }

  /// Shelf-only reordering; [_lines] keeps its composition order so saved line
  /// positions are unaffected.
  void _handleShelfReorder(int oldIndex, int newIndex) {
    setState(() {
      final target = newIndex > oldIndex ? newIndex - 1 : newIndex;
      _shelfOrder.insert(target, _shelfOrder.removeAt(oldIndex));
    });
  }

  /// Pulls a shelved row back into the editing column, scrolls it into view and
  /// leaves its quantity ready to overwrite.
  void _reopenLine(_EditableInventorySetLine line) {
    setState(() {
      _shelfOrder.remove(line);
      _departingLines.remove(line);
      _awaitingScrollSettle.remove(line);
      _pinnedLines.add(line);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final rowContext = line.rowKey.currentContext;
      if (rowContext != null) {
        Scrollable.ensureVisible(
          rowContext,
          duration: _kShelfMotionDuration,
          curve: Curves.easeOutCubic,
          alignment: 0.5,
        );
      }
      line.quantityFocusNode.requestFocus();
      line.quantityController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: line.quantityController.text.length,
      );
    });
  }

  void _addLine() {
    _touched = true;
    setState(() {
      // Starting a new row means the reopened ones are done; let them shelve.
      _pinnedLines.clear();
      final line = _EditableInventorySetLine();
      line.quantityController.addListener(_handleQuantityChanged);
      _lines.add(line);
    });
    _beginDeparture(_positionalDepartures());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_compositionScrollController.hasClients) {
        return;
      }
      _compositionScrollController.animateTo(
        _compositionScrollController.position.maxScrollExtent,
        duration: _kShelfMotionDuration,
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _removeLine(int index) {
    _touched = true;
    final line = _lines.removeAt(index);
    _pinnedLines.remove(line);
    _shelfOrder.remove(line);
    _departingLines.remove(line);
    _awaitingScrollSettle.remove(line);
    line.quantityController.removeListener(_handleQuantityChanged);
    line.dispose();
    setState(_followItems);
  }

  /// Opens the ordinary item editor with the typed name prefilled, then hands
  /// the new item straight back to the row that asked for it.
  ///
  /// A fresh item has no variations, so it selects as its base reference. If
  /// the editor did spawn some, the first leaf stands in and the picker can be
  /// reopened to choose another.
  /// The `+` line, shown inside the picker once the query has one.
  ///
  /// Only appears once a `+` is typed, so an ordinary search is untouched —
  /// the expression is opt-in by the one character that means it.
  Widget? _expressionPanel(
    BuildContext panelContext,
    SearchableSelectInlinePanel<String?> panel,
  ) {
    if (!panel.query.contains(ItemExpression.separator)) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: ItemExpressionField(
        // Driven by the picker's own search box — the panel holds no text.
        text: panel.query,
        onTextChanged: panel.setQuery,
        onApplied: (itemId) {
          final item = panelContext
              .read<ItemsProvider>()
              .items
              .where((candidate) => candidate.id == itemId)
              .firstOrNull;
          if (item == null) return;
          // The value just added is the newest leaf, so that is what the row
          // should end up pointing at.
          final leaves = item.leafVariationNodes;
          panel.select(
            SearchableSelectOption<String?>(
              value: '${item.id}::${leaves.isEmpty ? 0 : leaves.last.id}',
              label: item.displayName.trim().isEmpty
                  ? item.name
                  : item.displayName,
            ),
          );
        },
      ),
    );
  }

  Future<SearchableSelectOption<String?>?> _createItemForLine(
    String query,
  ) async {
    final created = await ItemsScreen.openEditor(
      context,
      initialName: query.trim(),
      // The Sets card inside is live: this dialog's save now carries the
      // version it opened at, so a membership write made in there is refused
      // here rather than silently undone.
      // Carries the pipeline builder in with it, so the new item can be given
      // a pipeline without leaving the set half-built.
      onCreatePipeline: AppFlowHooks.createPipelineFor(context),
    );
    if (created == null || !mounted) {
      return null;
    }
    final leaves = created.leafVariationNodes;
    final leafId = leaves.isEmpty ? 0 : leaves.first.id;
    final label = created.displayName.trim().isEmpty
        ? created.name
        : created.displayName;
    return SearchableSelectOption<String?>(
      value: '${created.id}::$leafId',
      label: label,
    );
  }

  Future<void> _handleReferenceSelection(
    int index,
    String? selectionKey,
    Map<String, _SelectableSetReference> selectableReferenceByKey,
  ) async {
    _touched = true;
    if (selectionKey == null) {
      setState(() {
        final line = _lines[index];
        line.itemId = null;
        line.variationLeafNodeId = null;
        line.itemLabel = '';
        line.variationPathLabel = '';
        line.variationPathNodeIds = const <int>[];
        line.selectionKey = null;
        _followItems();
      });
      return;
    }
    // An item created from inside the picker is not in the map this build
    // captured, so fall back to rebuilding against the provider as it stands
    // now. Final, so the promotion survives into the setState closure.
    final reference =
        selectableReferenceByKey[selectionKey] ??
        _buildSelectableReferences(
          context.read<ItemsProvider>().items,
        ).where((candidate) => candidate.key == selectionKey).firstOrNull;
    if (reference == null) {
      return;
    }
    setState(() {
      final line = _lines[index];
      line.selectionKey = reference.key;
      line.itemId = reference.itemId;
      line.variationLeafNodeId = reference.variationLeafNodeId;
      line.itemLabel = reference.itemLabel;
      line.variationPathLabel = reference.variationPathLabel;
      line.variationPathNodeIds = reference.variationPathNodeIds;
      _followItems();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final line = _lines[index];
      line.quantityFocusNode.requestFocus();
      line.quantityController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: line.quantityController.text.length,
      );
    });
  }

  /// Collapses the composition rows into one preview entry per distinct
  /// reference, mirroring the duplicate merge that [_save] performs.
  List<_SetSelectionEntry> _buildPreviewEntries({
    required List<ItemDefinition> items,
    required Map<String, _SelectableSetReference> selectableReferenceByKey,
  }) {
    final itemById = {for (final item in items) item.id: item};
    final entries = <String, _SetSelectionEntry>{};
    for (final line in _lines) {
      final selectionKey = line.selectionKey;
      final itemId = line.itemId;
      if (selectionKey == null || itemId == null) {
        continue;
      }
      final reference = selectableReferenceByKey[selectionKey];
      final itemLabel = reference?.itemLabel ?? line.itemLabel.trim();
      final variationLabel =
          reference?.variationPathLabel ?? line.variationPathLabel.trim();
      final quantity = int.tryParse(line.quantityController.text.trim()) ?? 0;
      final existing = entries[selectionKey];
      entries[selectionKey] = _SetSelectionEntry(
        itemId: itemId,
        itemLabel: itemLabel.isEmpty ? 'Item #$itemId' : itemLabel,
        variationLabel: variationLabel.isEmpty ? 'Base item' : variationLabel,
        isBaseItem:
            (reference?.variationLeafNodeId ?? line.variationLeafNodeId) == 0,
        quantity: (existing?.quantity ?? 0) + (quantity > 0 ? quantity : 0),
        photoUrl: itemById[itemId]?.photoUrl ?? '',
      );
    }
    return entries.values.toList(growable: false);
  }

  List<_SelectableSetReference> _buildSelectableReferences(
    List<ItemDefinition> items,
  ) {
    final references = <_SelectableSetReference>[];
    for (final item in items) {
      final itemLabel = item.displayName.trim().isEmpty
          ? item.name
          : item.displayName;
      final propertyNames = item.topLevelProperties
          .map(
            (property) => property.displayName.trim().isEmpty
                ? property.name
                : property.displayName,
          )
          .where((name) => name.trim().isNotEmpty)
          .join(' ');
      final baseSearchPrefix =
          '$itemLabel ${item.name} ${item.alias} ${item.displayName} $propertyNames';
      if (item.leafVariationNodes.isEmpty) {
        references.add(
          _SelectableSetReference(
            itemId: item.id,
            variationLeafNodeId: 0,
            itemLabel: itemLabel,
            variationPathLabel: 'Base item',
            variationPathNodeIds: const <int>[],
            optionLabel: '$itemLabel • Base item',
            searchText: '$baseSearchPrefix base item no variation',
          ),
        );
        continue;
      }

      final leafPaths = _leafPathNodeIdsByLeafId(item);
      for (final leaf in item.leafVariationNodes) {
        final pathNodeIds = leafPaths[leaf.id] ?? const <int>[];
        // A node's own displayName is blank for most variation values, so build
        // the label from the value path the way every other picker in the app
        // does. Falling back to the node name keeps something readable if the
        // helper comes back empty.
        final builtLabel = NamingFormatHelper.buildVariationSelectionLabel(
          item,
          pathNodeIds,
          const <int, String>{},
          false,
        ).trim();
        final variationPathLabel = builtLabel.isNotEmpty
            ? builtLabel
            : (leaf.displayName.trim().isEmpty
                  ? leaf.name.trim()
                  : leaf.displayName.trim());
        references.add(
          _SelectableSetReference(
            itemId: item.id,
            variationLeafNodeId: leaf.id,
            itemLabel: itemLabel,
            variationPathLabel: variationPathLabel,
            variationPathNodeIds: pathNodeIds,
            // Never leave a dangling bullet, and never repeat the item name
            // when the built label already leads with it.
            optionLabel: variationPathLabel.isEmpty
                ? itemLabel
                : (variationPathLabel.startsWith(itemLabel)
                      ? variationPathLabel
                      : '$itemLabel • $variationPathLabel'),
            searchText: '$baseSearchPrefix $variationPathLabel',
          ),
        );
      }
    }
    references.sort(
      (a, b) =>
          a.optionLabel.toLowerCase().compareTo(b.optionLabel.toLowerCase()),
    );
    return references;
  }

  Map<int, List<int>> _leafPathNodeIdsByLeafId(ItemDefinition item) {
    final byLeafId = <int, List<int>>{};

    void visit(ItemVariationNodeDefinition node, List<int> activeValuePath) {
      if (node.kind == ItemVariationNodeKind.value) {
        final nextPath = [...activeValuePath, node.id];
        if (node.activeChildren.isEmpty) {
          byLeafId[node.id] = nextPath;
          return;
        }
        for (final child in node.activeChildren) {
          visit(child, nextPath);
        }
        return;
      }
      for (final child in node.activeChildren) {
        visit(child, activeValuePath);
      }
    }

    for (final root in item.topLevelProperties) {
      visit(root, const <int>[]);
    }
    return byLeafId;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      return;
    }

    final parsedLines = <SaveInventorySetLineInput>[];
    for (var index = 0; index < _lines.length; index++) {
      final line = _lines[index];
      final quantity = int.tryParse(line.quantityController.text.trim());
      if (line.itemId == null ||
          line.variationLeafNodeId == null ||
          quantity == null ||
          quantity <= 0) {
        showAppSnack(
          SnackBar(
            content: Text(
              'Complete row ${index + 1} with an item reference and quantity.',
            ),
          ),
        );
        return;
      }
      parsedLines.add(
        SaveInventorySetLineInput(
          itemId: line.itemId!,
          variationLeafNodeId: line.variationLeafNodeId!,
          quantity: quantity,
          position: index,
          itemName: line.itemLabel,
          itemDisplayName: line.itemLabel,
          variationPathLabel: line.variationPathLabel,
          variationPathNodeIds: line.variationPathNodeIds,
        ),
      );
    }
    if (parsedLines.isEmpty) {
      showAppSnack(
        const SnackBar(content: Text('Add at least one composition row.')),
      );
      return;
    }

    final merged = <String, SaveInventorySetLineInput>{};
    for (final line in parsedLines) {
      final key = '${line.itemId}::${line.variationLeafNodeId}';
      final current = merged[key];
      if (current == null) {
        merged[key] = line;
      } else {
        merged[key] = SaveInventorySetLineInput(
          itemId: line.itemId,
          variationLeafNodeId: line.variationLeafNodeId,
          quantity: current.quantity + line.quantity,
          position: current.position,
          itemName: current.itemName,
          itemDisplayName: current.itemDisplayName,
          variationPathLabel: current.variationPathLabel,
          variationPathNodeIds: current.variationPathNodeIds,
        );
      }
    }

    final result = await context.read<InventoryProvider>().trySaveSet(
      SaveInventorySetInput(
        id: widget.setDefinition?.id,
        name: name,
        photoUrl: _photoUrl,
        // This form owns the whole set, so it always speaks about the group —
        // including to clear it.
        groupId: _selectedGroupId,
        groupIdSpecified: true,
        // What this form was filled from. A set that has moved on since then
        // refuses the save rather than replacing whatever happened meanwhile.
        // Null while creating: there is nothing to conflict with.
        expectedVersion: _expectedVersion,
        lines: merged.values.toList(growable: false)
          ..sort((a, b) => a.position.compareTo(b.position)),
      ),
    );
    final saved = result.set;

    if (!mounted) {
      return;
    }
    final provider = context.read<InventoryProvider>();
    if (result.outcome == SetSaveOutcome.conflict) {
      await _offerReload(provider.errorMessage);
      return;
    }
    if (provider.errorMessage != null) {
      showAppToast(context, provider.errorMessage!, kind: AppToastKind.error);
      return;
    }
    // The set is now one version further on, and nothing in this form is
    // unsaved — so a host that keeps the editor open can save again.
    _expectedVersion = saved?.version ?? _expectedVersion;
    _touched = false;
    showAppToast(
      context,
      widget.setDefinition == null ? 'Set created' : 'Set saved',
      kind: AppToastKind.success,
    );
    final onSaved = widget.onSaved;
    if (onSaved == null) {
      Navigator.of(context).pop();
    } else if (saved != null) {
      onSaved(saved);
    }
  }

  static const Map<String, String> _joinNames = {
    ' + ': 'plus',
    ', ': 'comma',
    ' & ': 'and',
    ' / ': 'slash',
    ' × ': 'times',
  };

  /// The name's items as chips in order, each pair joined by a separator
  /// that can be changed — " + " here, ", " there, like the terms of an
  /// equation (user, 2026-11-24). A chip moves left or right, or leaves the
  /// name; one left out comes back with a tap.
  Widget _nameArranger() {
    _builtName; // brings the arrangement in line with the rows
    final names = _arrangement.included;
    final out = _arrangement.leftOut;
    if (names.length + out.length < 2) return const SizedBox.shrink();
    final chipText = TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: SoftErpTheme.adaptInk(const Color(0xFF0F172A)));
    BoxDecoration pill(Color fill, Color line) => BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: line),
    );

    Widget join(int gap) {
      final current = _arrangement.joinAt(gap);
      return PopupMenuButton<String>(
        key: ValueKey<String>('set-name-join-$gap'),
        tooltip: 'What joins these two',
        initialValue: current,
        onSelected: (separator) => _arrange(() => _arrangement.setJoin(gap, separator)),
        itemBuilder: (_) => [
          for (final separator in SetNameArrangement.separators)
            PopupMenuItem<String>(
              value: separator,
              child: Text(
                '${separator.trim()}   ${_joinNames[separator] ?? ''}',
                style: const TextStyle(fontSize: 14),
              ),
            ),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: pill(SoftErpTheme.adapt(const Color(0xFFEEF2FF)), SoftErpTheme.adapt(const Color(0xFFC7D2FE))),
          child: Text(
            current.trim(),
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: SoftErpTheme.adaptInk(const Color(0xFF4F46E5))),
          ),
        ),
      );
    }

    Widget part(int i) {
      final name = names[i];
      return PopupMenuButton<String>(
        key: ValueKey<String>('set-name-part-$i'),
        tooltip: 'Move $name, or leave it out of the name',
        onSelected: (choice) => _arrange(() {
          switch (choice) {
            case 'left':
              _arrangement.move(i, -1);
            case 'right':
              _arrangement.move(i, 1);
            case 'out':
              _arrangement.leaveOut(name);
          }
        }),
        itemBuilder: (_) => [
          PopupMenuItem<String>(value: 'left', enabled: i > 0, child: const Text('Move left', style: TextStyle(fontSize: 14))),
          PopupMenuItem<String>(value: 'right', enabled: i < names.length - 1, child: const Text('Move right', style: TextStyle(fontSize: 14))),
          PopupMenuItem<String>(value: 'out', enabled: names.length > 1, child: const Text('Leave out of the name', style: TextStyle(fontSize: 14))),
        ],
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
          decoration: pill(SoftErpTheme.cardSurface, SoftErpTheme.adapt(const Color(0xFFD8E0EA))),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(name, style: chipText),
              Icon(Icons.arrow_drop_down_rounded, size: 20, color: SoftErpTheme.adaptInk(const Color(0xFF6B7280))),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Arrange the name',
            style: _inventoryInterStyle(color: SoftErpTheme.adaptInk(const Color(0xFF6B7280)), size: 13, weight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (var i = 0; i < names.length; i += 1) ...[
                if (i > 0) join(i - 1),
                part(i),
              ],
              for (final name in out)
                Tooltip(
                  message: 'Put $name back in the name',
                  child: InkWell(
                    key: ValueKey<String>('set-name-out-$name'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _arrange(() => _arrangement.putBack(name)),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: pill(SoftErpTheme.adapt(const Color(0xFFF8FAFC)), SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
                      child: Text(
                        '+ $name',
                        style: TextStyle(fontSize: 14, color: SoftErpTheme.textMuted),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _nameHelper() {
    if (_nameTyped) {
      return _builtName.isEmpty
          ? 'Your own name. Add items below and ↻ offers one built from them.'
          : 'Your own name. ↻ puts back the one built from the items.';
    }
    return _builtName.isEmpty
        ? 'Fills in from the items you add below — or type your own.'
        : 'Built from the items below — arrange it under here, or type your own.';
  }

  /// Drawn always; disabled, with the reason, when it has nothing to do.
  Widget _useBuiltNameButton() {
    final built = _builtName;
    final String? why = built.isEmpty
        ? 'Add items below to build a name from them'
        : (_nameController.text.trim() == built
              ? 'The name is already built from the items'
              : null);
    return Tooltip(
      message: why ?? 'Use the name built from the items: $built',
      child: IconButton(
        key: const ValueKey<String>('set-editor-use-built-name'),
        icon: const Icon(Icons.autorenew_rounded, size: 20),
        onPressed: why != null
            ? null
            : () => setState(() {
                _touched = true;
                _nameTyped = false;
                _followItems();
              }),
      ),
    );
  }

  InputDecoration _editorFieldDecoration({
    required String label,
    required String helper,
  }) {
    return InputDecoration(
      labelText: label,
      helperText: helper,
      filled: true,
      fillColor: SoftErpTheme.cardSurface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD8E0EA))),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFD8E0EA))),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFF6049E3))),
      ),
      helperStyle: _inventoryInterStyle(
        color: SoftErpTheme.adaptInk(const Color(0xFF6B7280)),
        size: 12,
        weight: FontWeight.w400,
      ),
    );
  }
}

class _EditableInventorySetLine {
  _EditableInventorySetLine({
    this.itemId,
    this.variationLeafNodeId,
    this.selectionKey,
    this.itemLabel = '',
    this.variationPathLabel = '',
    this.variationPathNodeIds = const <int>[],
    String quantity = '1',
  }) : quantityController = TextEditingController(text: quantity),
       quantityFocusNode = FocusNode(debugLabel: 'set_line_quantity');

  int? itemId;
  int? variationLeafNodeId;
  String? selectionKey;
  String itemLabel;
  String variationPathLabel;
  List<int> variationPathNodeIds;
  final TextEditingController quantityController;
  final FocusNode quantityFocusNode;

  /// Measures the row inside the composition viewport so scrolling it out of
  /// sight can hand it to the shelf without the remaining rows jumping.
  final GlobalKey rowKey = GlobalKey();

  void dispose() {
    quantityController.dispose();
    quantityFocusNode.dispose();
  }
}

class _SelectableSetReference {
  const _SelectableSetReference({
    required this.itemId,
    required this.variationLeafNodeId,
    required this.itemLabel,
    required this.variationPathLabel,
    required this.variationPathNodeIds,
    required this.optionLabel,
    required this.searchText,
  });

  final int itemId;
  final int variationLeafNodeId;
  final String itemLabel;
  final String variationPathLabel;
  final List<int> variationPathNodeIds;
  final String optionLabel;
  final String searchText;

  String get key => '$itemId::$variationLeafNodeId';
}

/// First leg of the handoff: holds the composition row in place, then drifts it
/// left toward the shelf and calls [onDeparted] once it is out of sight.
class _DepartingLineRow extends StatefulWidget {
  const _DepartingLineRow({
    super.key,
    required this.rowKey,
    required this.isDeparting,
    required this.duration,
    required this.onDeparted,
    required this.child,
  });

  final Key rowKey;
  final bool isDeparting;
  final Duration duration;
  final VoidCallback onDeparted;
  final Widget child;

  @override
  State<_DepartingLineRow> createState() => _DepartingLineRowState();
}

class _DepartingLineRowState extends State<_DepartingLineRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  late final Animation<double> _exit = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInCubic,
  );

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_handleStatus);
    if (widget.isDeparting) {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(covariant _DepartingLineRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isDeparting && !oldWidget.isDeparting) {
      _controller.forward();
    } else if (!widget.isDeparting && oldWidget.isDeparting) {
      _controller.reverse();
    }
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && widget.isDeparting) {
      widget.onDeparted();
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: widget.rowKey,
      child: FadeTransition(
        opacity: Tween<double>(begin: 1, end: 0).animate(_exit),
        child: SlideTransition(
          position: Tween<Offset>(
            begin: Offset.zero,
            end: const Offset(-0.55, 0),
          ).animate(_exit),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Compact ledger row for a composition line that has moved onto the shelf.
/// Slides in from the composition column the first time it is built.
class _ShelvedLineTile extends StatefulWidget {
  // Identity lives on the keyed wrapper the reorderable list requires, so a
  // fresh tile (and its fly-in) is built only for a genuinely new arrival.
  const _ShelvedLineTile({
    required this.dragIndex,
    required this.itemLabel,
    required this.variationLabel,
    required this.isBaseItem,
    required this.quantity,
    required this.onReopen,
    this.onRemove,
  });

  final int dragIndex;
  final String itemLabel;
  final String variationLabel;
  final bool isBaseItem;
  final int quantity;
  final VoidCallback onReopen;
  final VoidCallback? onRemove;

  @override
  State<_ShelvedLineTile> createState() => _ShelvedLineTileState();
}

class _ShelvedLineTileState extends State<_ShelvedLineTile>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _kArrivalDuration,
  );
  late final Animation<double> _entrance = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _entrance,
      child: SlideTransition(
        position: Tween<Offset>(
          // Starts clear of the shelf column so the tile visibly travels in
          // from the composition side rather than fading in place.
          begin: const Offset(1.15, 0),
          end: Offset.zero,
        ).animate(_entrance),
        child: Material(
          color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: widget.onReopen,
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 10, 6, 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // The name gets the full tile width and wraps — this column
                  // exists to read item names in full, so nothing is clipped.
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ReorderableDragStartListener(
                        index: widget.dragIndex,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: Tooltip(
                            message: 'Drag to rearrange',
                            child: Container(
                              width: 24,
                              height: 24,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: SoftErpTheme.cardSurface,
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(
                                  color: SoftErpTheme.adapt(const Color(0xFFD8E0EA)),
                                ),
                              ),
                              child: Icon(
                                Icons.drag_handle_rounded,
                                size: 15,
                                color: SoftErpTheme.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            widget.itemLabel,
                            softWrap: true,
                            style: _inventoryInterStyle(
                              color: SoftErpTheme.adaptInk(const Color(0xFF0F172A)),
                              size: 13,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove row',
                        onPressed: widget.onRemove,
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        iconSize: 15,
                        constraints: const BoxConstraints.tightFor(
                          width: 26,
                          height: 26,
                        ),
                        icon: Icon(
                          Icons.close_rounded,
                          color: SoftErpTheme.textMuted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(left: 32, right: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            widget.isBaseItem
                                ? Icons.layers_clear_outlined
                                : Icons.account_tree_outlined,
                            size: 12,
                            color: SoftErpTheme.textMuted,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            widget.variationLabel,
                            softWrap: true,
                            style: _inventoryInterStyle(
                              color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                              size: 11,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: SoftErpTheme.cardSurface,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFD8E0EA))),
                          ),
                          child: Text(
                            '×${widget.quantity}',
                            style: _inventoryInterStyle(
                              color: SoftErpTheme.adaptInk(const Color(0xFF334155)),
                              size: 12,
                              weight: FontWeight.w700,
                            ),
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
    );
  }
}

/// The set's picture: a preview that doubles as the pick target, so the whole
/// tile is clickable rather than hiding the action behind a small button.
class _SetPhotoField extends StatelessWidget {
  const _SetPhotoField({
    required this.photoUrl,
    required this.isUploading,
    required this.onPick,
    required this.onClear,
  });

  final String photoUrl;
  final bool isUploading;
  final Future<void> Function() onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final hasPhoto = photoUrl.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Set Photo',
          style: _inventoryInterStyle(
            color: SoftErpTheme.adaptInk(const Color(0xFF334155)),
            size: 13,
            weight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 92,
              height: 92,
              child: Material(
                color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: isUploading ? null : () => onPick(),
                  child: Ink(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFD8E0EA))),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: isUploading
                          ? const Center(
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : hasPhoto
                          ? PaperImage(
                              url: photoUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) =>
                                  Center(
                                    child: Icon(
                                      Icons.broken_image_outlined,
                                      size: 20,
                                      color: SoftErpTheme.textMuted,
                                    ),
                                  ),
                            )
                          : Center(
                              child: Icon(
                                Icons.add_photo_alternate_outlined,
                                size: 22,
                                color: SoftErpTheme.textMuted,
                              ),
                            ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hasPhoto
                        ? 'Shown on the set card in Inventory and Items.'
                        : 'Add a photo so this set is recognisable at a glance '
                              'in card view.',
                    style: _inventoryInterStyle(
                      color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                      size: 11.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      AppButton(
                        label: hasPhoto ? 'Replace' : 'Upload',
                        icon: Icons.upload_outlined,
                        variant: AppButtonVariant.secondary,
                        onPressed: isUploading ? null : () => onPick(),
                      ),
                      if (hasPhoto && !isUploading)
                        AppButton(
                          label: 'Remove',
                          variant: AppButtonVariant.secondary,
                          onPressed: onClear,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SetSelectionEntry {
  const _SetSelectionEntry({
    required this.itemId,
    required this.itemLabel,
    required this.variationLabel,
    required this.isBaseItem,
    required this.quantity,
    required this.photoUrl,
  });

  final int itemId;
  final String itemLabel;
  final String variationLabel;
  final bool isBaseItem;
  final int quantity;
  final String photoUrl;
}

/// Left-column visual confirmation of what the composition currently holds:
/// a thumbnail collage that expands into an itemised list when tapped.
class _SetSelectionPreviewCard extends StatefulWidget {
  const _SetSelectionPreviewCard({required this.entries});

  final List<_SetSelectionEntry> entries;

  @override
  State<_SetSelectionPreviewCard> createState() =>
      _SetSelectionPreviewCardState();
}

class _SetSelectionPreviewCardState extends State<_SetSelectionPreviewCard> {
  static const int _maxCollageTiles = 6;

  final Set<int> _requestedAssetItemIds = <int>{};
  bool _isListExpanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureAssetsLoaded());
  }

  @override
  void didUpdateWidget(covariant _SetSelectionPreviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureAssetsLoaded());
  }

  /// Item media lives in [ItemsProvider] keyed by item id and is only fetched
  /// on demand, so pull it once per distinct item that lands in the preview.
  void _ensureAssetsLoaded() {
    if (!mounted) {
      return;
    }
    final provider = context.read<ItemsProvider>();
    for (final entry in widget.entries) {
      if (!_requestedAssetItemIds.add(entry.itemId)) {
        continue;
      }
      if (provider.assetsForItem(entry.itemId).isEmpty) {
        provider.loadItemAssets(entry.itemId);
      }
    }
  }

  String _imageUrlFor(ItemsProvider provider, _SetSelectionEntry entry) {
    var resolved = entry.photoUrl.trim();
    for (final asset in provider.assetsForItem(entry.itemId)) {
      final readUrl = asset.readUrl?.toString() ?? '';
      if (readUrl.isEmpty) {
        continue;
      }
      resolved = readUrl;
      if (asset.isPrimary) {
        break;
      }
    }
    return resolved;
  }

  @override
  Widget build(BuildContext context) {
    final itemsProvider = context.watch<ItemsProvider>();
    final entries = widget.entries;
    final totalUnits = entries.fold<int>(
      0,
      (sum, entry) => sum + entry.quantity,
    );

    return _CreateGroupSurfaceCard(
      title: 'Selection Preview',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            entries.isEmpty
                ? 'Pick items in the composition to preview them here.'
                : 'Tap the collage to list everything that is selected.',
            style: _inventoryInterStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
              size: 12,
              weight: FontWeight.w400,
            ),
          ),
          const SizedBox(height: 16),
          if (entries.isEmpty)
            _buildEmptyState()
          else ...[
            _buildCollage(itemsProvider, entries),
            const SizedBox(height: 14),
            _buildSummaryToggle(entries.length, totalUnits),
            if (_isListExpanded) ...[
              const SizedBox(height: 14),
              for (var index = 0; index < entries.length; index++) ...[
                _buildListRow(itemsProvider, entries[index]),
                if (index != entries.length - 1) const SizedBox(height: 10),
              ],
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
      ),
      child: Column(
        children: [
          Icon(
            Icons.photo_library_outlined,
            size: 26,
            color: SoftErpTheme.textMuted,
          ),
          const SizedBox(height: 10),
          Text(
            'No selections yet',
            textAlign: TextAlign.center,
            style: _inventoryInterStyle(
              color: SoftErpTheme.textMuted,
              size: 12,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCollage(
    ItemsProvider itemsProvider,
    List<_SetSelectionEntry> entries,
  ) {
    final overflowCount = entries.length > _maxCollageTiles
        ? entries.length - (_maxCollageTiles - 1)
        : 0;
    final visibleEntries = overflowCount > 0
        ? entries.take(_maxCollageTiles - 1).toList(growable: false)
        : entries;

    return Semantics(
      button: true,
      label: _isListExpanded
          ? 'Hide the list of selected items'
          : 'Show the list of selected items',
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _isListExpanded = !_isListExpanded),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              const spacing = 8.0;
              const columns = 3;
              final tileSize =
                  (constraints.maxWidth - spacing * (columns - 1)) / columns;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final entry in visibleEntries)
                    SizedBox(
                      width: tileSize,
                      height: tileSize,
                      child: _SetSelectionTile(
                        imageUrl: _imageUrlFor(itemsProvider, entry),
                        label: entry.itemLabel,
                        quantity: entry.quantity,
                      ),
                    ),
                  if (overflowCount > 0)
                    SizedBox(
                      width: tileSize,
                      height: tileSize,
                      child: _SetSelectionOverflowTile(count: overflowCount),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildSummaryToggle(int selectionCount, int totalUnits) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() => _isListExpanded = !_isListExpanded),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '$selectionCount selection${selectionCount == 1 ? '' : 's'}'
                ' • $totalUnits unit${totalUnits == 1 ? '' : 's'}',
                style: _inventoryInterStyle(
                  color: SoftErpTheme.adaptInk(const Color(0xFF475569)),
                  size: 12,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              _isListExpanded ? 'Hide list' : 'Show list',
              style: _inventoryInterStyle(
                color: SoftErpTheme.adaptInk(const Color(0xFF6049E3)),
                size: 12,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              _isListExpanded
                  ? Icons.keyboard_arrow_up_rounded
                  : Icons.keyboard_arrow_down_rounded,
              size: 18,
              color: SoftErpTheme.adaptInk(const Color(0xFF6049E3)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildListRow(ItemsProvider itemsProvider, _SetSelectionEntry entry) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF8FAFC)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            height: 40,
            child: _SetSelectionTile(
              imageUrl: _imageUrlFor(itemsProvider, entry),
              label: entry.itemLabel,
              quantity: 0,
              borderRadius: 10,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  entry.itemLabel,
                  softWrap: true,
                  style: _inventoryInterStyle(
                    color: SoftErpTheme.adaptInk(const Color(0xFF0F172A)),
                    size: 13,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        entry.isBaseItem
                            ? Icons.layers_clear_outlined
                            : Icons.account_tree_outlined,
                        size: 12,
                        color: SoftErpTheme.textMuted,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        entry.variationLabel,
                        softWrap: true,
                        style: _inventoryInterStyle(
                          color: SoftErpTheme.adaptInk(const Color(0xFF64748B)),
                          size: 11,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: SoftErpTheme.cardSurface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFD8E0EA))),
            ),
            child: Text(
              '×${entry.quantity}',
              style: _inventoryInterStyle(
                color: SoftErpTheme.adaptInk(const Color(0xFF334155)),
                size: 12,
                weight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SetSelectionTile extends StatelessWidget {
  const _SetSelectionTile({
    required this.imageUrl,
    required this.label,
    required this.quantity,
    this.borderRadius = 12,
  });

  final String imageUrl;
  final String label;
  final int quantity;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final placeholder = _SetSelectionTilePlaceholder(label: label);
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (imageUrl.isEmpty)
            placeholder
          else
            PaperImage(
              url: imageUrl,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) => placeholder,
            ),
          if (quantity > 1)
            Positioned(
              right: 4,
              bottom: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: SoftErpTheme.adaptFill(const Color(0xE60F172A)),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '×$quantity',
                  style: _inventoryInterStyle(
                    color: Colors.white,
                    size: 10,
                    weight: FontWeight.w700,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SetSelectionTilePlaceholder extends StatelessWidget {
  const _SetSelectionTilePlaceholder({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [SoftErpTheme.adaptFill(const Color(0xFFFDFBF6)), SoftErpTheme.adaptFill(const Color(0xFFF1F5F9))],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              _selectionToken(label),
              style: _inventoryInterStyle(
                color: SoftErpTheme.adaptInk(const Color(0xFF6049E3)),
                size: 18,
                weight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SetSelectionOverflowTile extends StatelessWidget {
  const _SetSelectionOverflowTile({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFEEF2FF)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFD8DCF7))),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Text(
            '+$count',
            style: _inventoryInterStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF6049E3)),
              size: 18,
              weight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}

String _selectionToken(String label) {
  final parts = label
      .split(RegExp(r'\s+'))
      .where((part) => part.trim().isNotEmpty)
      .take(2)
      .map((part) => part.substring(0, 1).toUpperCase())
      .toList(growable: false);
  return parts.isEmpty ? 'IT' : parts.join();
}

class _ReadOnlyReferenceChip extends StatelessWidget {
  const _ReadOnlyReferenceChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: SoftErpTheme.adaptFill(const Color(0xFFF1F5F9)),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: SoftErpTheme.adaptInk(const Color(0xFF64748B))),
          const SizedBox(width: 6),
          Text(
            label,
            style: _inventoryInterStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF475569)),
              size: 12,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _CreateGroupSurfaceCard extends StatelessWidget {
  const _CreateGroupSurfaceCard({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: _inventoryInterStyle(
              color: SoftErpTheme.adaptInk(const Color(0xFF1E293B)),
              size: 16,
              weight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 20),
          child,
        ],
      ),
    );
  }
}

TextStyle _inventoryInterStyle({
  required Color color,
  required double size,
  required FontWeight weight,
}) {
  return TextStyle(
    fontFamily: 'Inter',
    color: color,
    fontSize: size,
    fontWeight: weight,
    height: 1.3,
  );
}
