import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/universal_barcode_inspector_dialog.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../inventory/data/repositories/inventory_repository.dart';
import '../../../inventory/domain/variation_stock_record.dart';
import '../../../groups/presentation/providers/groups_provider.dart';
import '../../../items/presentation/providers/items_provider.dart';
import '../../../items/domain/item_definition.dart';
import '../../../delivery_challans/presentation/widgets/challan_excel_view.dart';
import '../providers/search_provider.dart';
import '../../domain/search_result.dart';
import '../../../../core/media/paper_image.dart';
import 'dart:async';
import '../../../../widgets/variation_path_selector_dialog.dart';

class GlobalSearchOverlay extends StatefulWidget {
  const GlobalSearchOverlay({super.key, this.onOpenRecord});

  /// Opens a found record in its own master screen. The screens live in the
  /// app, not in this package; with none given the profile has no button.
  final void Function(SearchResult record)? onOpenRecord;

  @override
  State<GlobalSearchOverlay> createState() => _GlobalSearchOverlayState();
}

class _GlobalSearchOverlayState extends State<GlobalSearchOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _fadeAnimation;

  int? _selectedItemId;
  List<int> _selectedVariationValueNodeIds = [];
  Map<int, String> _customVariationValues = {};
  ItemVariationNodeDefinition? _leaf;
  int? _selectedRootPropertyId;

  List<VariationStockRecord> _allStock = [];
  bool _isLoadingStock = false;
  VariationStockRecord? _selectedStock;
  bool _isLeftPaneMinimized = false;

  final TextEditingController _barcodeController = TextEditingController();
  final FocusNode _barcodeFocusNode = FocusNode();

  /// "Search everything": what is typed, and the record whose profile is open.
  final TextEditingController _everythingController = TextEditingController();
  final FocusNode _everythingFocusNode = FocusNode();
  Timer? _everythingDebounce;
  SearchResult? _profile;
  bool _wasVisible = false;

  void _onEverythingTyped(String text, SearchProvider provider) {
    _everythingDebounce?.cancel();
    _everythingDebounce = Timer(const Duration(milliseconds: 220), () {
      if (mounted) unawaited(provider.searchEverything(text));
    });
  }

  /// A hit was picked: a part goes to the stock lookup it always had, any
  /// other record opens its profile.
  void _pickHit(SearchResult hit, List<ItemDefinition> items) {
    if (hit.type == 'item') {
      final id = int.tryParse('${hit.metadata['baseItemId'] ?? hit.id}');
      setState(() {
        _profile = null;
        _selectedItemId = id;
        _selectedVariationValueNodeIds = [];
        _customVariationValues = {};
        _selectedRootPropertyId = null;
        _leaf = null;
        final item = _getSelectedItem(items);
        if (item != null && item.topLevelProperties.length == 1) {
          _selectedRootPropertyId = item.topLevelProperties.first.id;
        }
        _updateSelectedStock();
      });
      return;
    }
    setState(() {
      _profile = hit;
      _selectedItemId = null;
      _leaf = null;
      _selectedStock = null;
      _isLeftPaneMinimized = false;
    });
  }

  /// A record listed on a profile was clicked: a part goes to its stock
  /// view; anything else opens its own profile, found again by its name so
  /// it arrives with its fields. Not found (renamed meanwhile): its name and
  /// kind are still shown.
  Future<void> _openRelated(
    RelatedRecord row,
    SearchProvider provider,
    List<ItemDefinition> items,
  ) async {
    final bare = SearchResult(
      type: row.type,
      id: row.id,
      label: row.label,
      subLabel: row.subLabel,
      metadata: {if (row.type == 'item') 'baseItemId': row.id},
    );
    if (row.type == 'item') return _pickHit(bare, items);
    final found = await provider.findRecord(row.type, row.id, row.label);
    if (mounted) _pickHit(found ?? bare, items);
  }

  bool _isLookingUpBarcode = false;

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 200),
        )..addStatusListener((status) {
          if (status == AnimationStatus.dismissed) {
            setState(() {
              _selectedItemId = null;
              _selectedVariationValueNodeIds = [];
              _customVariationValues = {};
              _selectedRootPropertyId = null;
              _leaf = null;
              _selectedStock = null;
              _profile = null;
              _everythingController.clear();
            });
          }
        });
    _scaleAnimation = Tween<double>(
      begin: 0.95,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));
    _fadeAnimation = Tween<double>(
      begin: 0.0,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    _fetchStock();
  }

  @override
  void dispose() {
    _controller.dispose();
    _barcodeFocusNode.dispose();
    _barcodeController.dispose();
    _everythingDebounce?.cancel();
    _everythingController.dispose();
    _everythingFocusNode.dispose();
    super.dispose();
  }

  Future<void> _fetchStock() async {
    setState(() {
      _isLoadingStock = true;
    });
    try {
      final records = await context
          .read<InventoryRepository>()
          .getVariationStock();
      if (mounted) {
        setState(() {
          _allStock = records;
          _isLoadingStock = false;
          _updateSelectedStock();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoadingStock = false;
        });
      }
    }
  }

  ItemDefinition? _getSelectedItem(List<ItemDefinition> items) {
    if (_selectedItemId == null) return null;
    return items.where((i) => i.id == _selectedItemId).firstOrNull;
  }

  void _updateSelectedStock() {
    if (_selectedItemId == null) {
      _selectedStock = null;
      return;
    }
    _selectedStock = _allStock.where((record) {
      if (record.itemId != _selectedItemId) return false;
      if (_leaf != null) {
        return record.variationLeafNodeId == _leaf!.id;
      }
      return true;
    }).firstOrNull;
  }

  String _variationSelectionLabel(ItemDefinition item) {
    if (_leaf != null) {
      return _leaf!.displayName.isNotEmpty ? _leaf!.displayName : _leaf!.name;
    }
    if (_selectedVariationValueNodeIds.isEmpty &&
        _customVariationValues.isEmpty) {
      return '';
    }
    return 'Properties selected';
  }

  Future<void> _handleBarcodeSubmit(
    String code,
    SearchProvider provider,
  ) async {
    if (code.trim().isEmpty) return;
    setState(() => _isLookingUpBarcode = true);
    try {
      // The universal resolver, not the piece-barcode lookup this used to call.
      //
      // That one searched `piece_barcodes` and nothing else, so scanning a
      // sheet you were holding produced "Barcode not found" — the identical
      // message it gave to a code that never existed. A snackbar cannot tell
      // those apart either, which is why a failed scan now opens the inspector
      // rather than a one-line dismissal: it is the only place that can say
      // *which* kind of nothing this is.
      final scan = await provider.scanBarcode(code.trim());
      if (mounted) {
        await showUniversalBarcodeInspector(
          context,
          scan: scan,
          // Every barcode the trail mentions is a step you can take. Following
          // one re-enters this same handler, so walking from a sheet to its
          // challan to the vendor is the same gesture each time.
          onFollowBarcode: (next) {
            Navigator.of(context).pop();
            _handleBarcodeSubmit(next, provider);
          },
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLookingUpBarcode = false);
        _barcodeController.clear();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<SearchProvider>(
      builder: (context, provider, child) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          // Opened by the scan action rather than by search, so put the caret
          // where the code is going to be typed. Consumed once — left standing
          // it would steal focus back on every rebuild of a search.
          final opened = provider.isOverlayVisible && !_wasVisible;
          _wasVisible = provider.isOverlayVisible;
          if (provider.consumeBarcodeFocusRequest()) {
            _barcodeFocusNode.requestFocus();
          } else if (opened) {
            // Opened to search: the caret is where the search is typed.
            _everythingFocusNode.requestFocus();
          }
          if (provider.isOverlayVisible &&
              !_controller.isAnimating &&
              _controller.status != AnimationStatus.completed) {
            _controller.forward();
          } else if (!provider.isOverlayVisible &&
              !_controller.isAnimating &&
              _controller.status != AnimationStatus.dismissed) {
            _controller.reverse();
          }
        });

        if (!provider.isOverlayVisible &&
            _controller.status == AnimationStatus.dismissed) {
          return const SizedBox.shrink();
        }

        final items = context.watch<ItemsProvider>().items;
        final groupsProvider = context.watch<GroupsProvider>();
        final selectedItem = _getSelectedItem(items);
        final hasVariations =
            selectedItem != null && selectedItem.topLevelProperties.isNotEmpty;

        final profile = _profile;
        final bool isFullySelected =
            profile != null ||
            (_selectedItemId != null && (!hasVariations || _leaf != null));

        final screenWidth = MediaQuery.of(context).size.width;
        final isTablet = screenWidth >= 600;
        final expandedWidth = screenWidth * 0.9;
        final narrowWidth = isTablet ? 450.0 : screenWidth * 0.9;
        final targetWidth = isFullySelected ? expandedWidth : narrowWidth;

        return Stack(
          children: [
            GestureDetector(
              onTap: () {
                provider.hideOverlay();
              },
              child: FadeTransition(
                opacity: _fadeAnimation,
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 5.0, sigmaY: 5.0),
                  child: Container(
                    color: SoftErpTheme.cardSurfaceAlt.withOpacity(0.4),
                  ),
                ),
              ),
            ),
            Center(
              child: FadeTransition(
                opacity: _fadeAnimation,
                child: ScaleTransition(
                  scale: _scaleAnimation,
                  child: Material(
                    color: Colors.transparent,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 400),
                      curve: Curves.easeOutCubic,
                      width: targetWidth,
                      height: MediaQuery.of(context).size.height * 0.9,
                      decoration: SoftErpTheme.surfaceDecoration(
                        radius: SoftErpTheme.radiusLg,
                        elevated: true,
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Header
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20.0,
                              vertical: 16.0,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    if (_selectedItemId != null)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          right: 12.0,
                                        ),
                                        child: IconButton(
                                          icon: Icon(
                                            _isLeftPaneMinimized
                                                ? Icons
                                                      .keyboard_double_arrow_right_rounded
                                                : Icons
                                                      .keyboard_double_arrow_left_rounded,
                                          ),
                                          onPressed: () {
                                            setState(() {
                                              _isLeftPaneMinimized =
                                                  !_isLeftPaneMinimized;
                                            });
                                          },
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(),
                                          color: SoftErpTheme.textSecondary,
                                        ),
                                      ),
                                    Text(
                                      'Lookup',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge
                                          ?.copyWith(
                                            fontWeight: FontWeight.w900,
                                            color: SoftErpTheme.textPrimary,
                                          ),
                                    ),
                                  ],
                                ),
                                IconButton(
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () => provider.hideOverlay(),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                ),
                              ],
                            ),
                          ),
                          const Divider(height: 1),
                          Expanded(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Left Pane: Item Selection
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 300),
                                  curve: Curves.easeOutCubic,
                                  width: _isLeftPaneMinimized
                                      ? 0.0
                                      : (narrowWidth - 2.0),
                                  clipBehavior: Clip.hardEdge,
                                  decoration: BoxDecoration(
                                    color: SoftErpTheme.sectionSurface,
                                  ),
                                  child: OverflowBox(
                                    alignment: Alignment.topLeft,
                                    minWidth: narrowWidth - 2.0,
                                    maxWidth: narrowWidth - 2.0,
                                    child: Container(
                                      padding: const EdgeInsets.all(24),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          _EverythingSearch(
                                            controller: _everythingController,
                                            focusNode: _everythingFocusNode,
                                            provider: provider,
                                            selected: profile,
                                            onTyped: (text) =>
                                                _onEverythingTyped(
                                                  text,
                                                  provider,
                                                ),
                                            onPick: (hit) =>
                                                _pickHit(hit, items),
                                          ),
                                          const SizedBox(height: 24),
                                          Text(
                                            'Barcode Lookup',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: SoftErpTheme.textSecondary,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          TextField(
                                            controller: _barcodeController,
                                            focusNode: _barcodeFocusNode,
                                            decoration: InputDecoration(
                                              hintText:
                                                  'Scan or type barcode...',
                                              border: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              contentPadding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 12,
                                                  ),
                                              suffixIcon: _isLookingUpBarcode
                                                  ? const Padding(
                                                      padding: EdgeInsets.all(
                                                        12,
                                                      ),
                                                      child:
                                                          CircularProgressIndicator(
                                                            strokeWidth: 2,
                                                          ),
                                                    )
                                                  : const Icon(
                                                      Icons.qr_code_scanner,
                                                    ),
                                            ),
                                            onSubmitted: (val) =>
                                                _handleBarcodeSubmit(
                                                  val,
                                                  provider,
                                                ),
                                          ),
                                          const SizedBox(height: 24),
                                          Text(
                                            'Select Item',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: SoftErpTheme.textSecondary,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          SearchableSelectField<int>(
                                            value: _selectedItemId,
                                            decoration: InputDecoration(
                                              hintText: 'Search item...',
                                              border: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              contentPadding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 12,
                                                  ),
                                            ),
                                            dialogTitle: 'Select Item',
                                            searchHintText: 'Search by name',
                                            options: items
                                                .map((item) {
                                                  final primaryGroup =
                                                      groupsProvider
                                                          .findById(
                                                            item.groupId,
                                                          )
                                                          ?.name ??
                                                      'No primary group';
                                                  final fullVariationName =
                                                      item
                                                          .displayName
                                                          .isNotEmpty
                                                      ? item.displayName
                                                      : item.name;
                                                  return SearchableSelectOption<
                                                    int
                                                  >(
                                                    value: item.id,
                                                    label: fullVariationName,
                                                    searchText:
                                                        '$fullVariationName $primaryGroup',
                                                  );
                                                })
                                                .toList(growable: false),
                                            onChanged: (value) {
                                              setState(() {
                                                _profile = null;
                                                _selectedItemId = value;
                                                _selectedVariationValueNodeIds =
                                                    [];
                                                _customVariationValues = {};
                                                _selectedRootPropertyId = null;
                                                _leaf = null;
                                                _updateSelectedStock();
                                              });
                                              if (value != null) {
                                                final item = _getSelectedItem(
                                                  items,
                                                );
                                                if (item != null &&
                                                    item
                                                        .topLevelProperties
                                                        .isNotEmpty) {
                                                  if (item
                                                          .topLevelProperties
                                                          .length ==
                                                      1) {
                                                    _selectedRootPropertyId =
                                                        item
                                                            .topLevelProperties
                                                            .first
                                                            .id;
                                                  }
                                                }
                                              }
                                            },
                                          ),
                                          if (hasVariations) ...[
                                            const SizedBox(height: 16),
                                            Text(
                                              'Variation Path',
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color:
                                                    SoftErpTheme.textSecondary,
                                              ),
                                            ),
                                            const SizedBox(height: 8),
                                            Expanded(
                                              child: VariationPathSelectorWidget(
                                                key: ValueKey(selectedItem.id),
                                                item: selectedItem,
                                                initialRootPropertyId:
                                                    _selectedRootPropertyId,
                                                initialValueNodeIds:
                                                    _selectedVariationValueNodeIds,
                                                initialCustomVariationValues:
                                                    _customVariationValues,
                                                useTilesForValues: true,
                                                readOnly: false,
                                                showHeaderAndFooter: false,
                                                onChanged: (result) {
                                                  setState(() {
                                                    _selectedVariationValueNodeIds =
                                                        result.valueNodeIds;
                                                    _customVariationValues = result
                                                        .customVariationValues;
                                                    _leaf = result.leaf;
                                                    if (selectedItem
                                                            .topLevelProperties
                                                            .length ==
                                                        1) {
                                                      _selectedRootPropertyId =
                                                          selectedItem
                                                              .topLevelProperties
                                                              .first
                                                              .id;
                                                    }
                                                    _updateSelectedStock();
                                                  });
                                                },
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                // Right Pane: Stock & Ledger. Its left edge is
                                // the divider: one of its own beside the left
                                // pane was a pixel more than the window held
                                // while it slid open.
                                Expanded(
                                  child: DecoratedBox(
                                    position: DecorationPosition.foreground,
                                    decoration: BoxDecoration(
                                      border: Border(
                                        left: BorderSide(
                                          color: isFullySelected
                                              ? SoftErpTheme.border
                                              : Colors.transparent,
                                        ),
                                      ),
                                    ),
                                    child: ClipRect(
                                      child: AnimatedOpacity(
                                        duration: const Duration(
                                          milliseconds: 300,
                                        ),
                                        opacity: isFullySelected ? 1.0 : 0.0,
                                        child: profile != null
                                            ? RecordProfileView(
                                                key: ValueKey<String>(
                                                  'profile_${profile.type}_${profile.id}',
                                                ),
                                                record: profile,
                                                onOpen:
                                                    widget.onOpenRecord == null
                                                    ? null
                                                    : () {
                                                        final open = widget
                                                            .onOpenRecord!;
                                                        provider.hideOverlay();
                                                        open(profile);
                                                      },
                                                onOpenRelated: (row) =>
                                                    unawaited(
                                                      _openRelated(
                                                        row,
                                                        provider,
                                                        items,
                                                      ),
                                                    ),
                                                onClose: () => setState(
                                                  () => _profile = null,
                                                ),
                                              )
                                            : isFullySelected
                                            ? Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.stretch,
                                                children: [
                                                  // Stock Info Top
                                                  Container(
                                                    padding:
                                                        const EdgeInsets.all(
                                                          24,
                                                        ),
                                                    child: Row(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .center,
                                                      children: [
                                                        Container(
                                                          width: 60,
                                                          height: 60,
                                                          decoration: BoxDecoration(
                                                            color: SoftErpTheme
                                                                .accent
                                                                .withOpacity(
                                                                  0.1,
                                                                ),
                                                            shape:
                                                                BoxShape.circle,
                                                          ),
                                                          child: Icon(
                                                            Icons.inventory_2,
                                                            size: 30,
                                                            color: SoftErpTheme
                                                                .accent,
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                          width: 20,
                                                        ),
                                                        Expanded(
                                                          child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: [
                                                              Text(
                                                                selectedItem
                                                                        ?.name ??
                                                                    '',
                                                                style: const TextStyle(
                                                                  fontSize: 20,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                ),
                                                              ),
                                                              if (_leaf != null)
                                                                Text(
                                                                  _leaf!
                                                                          .displayName
                                                                          .isNotEmpty
                                                                      ? _leaf!
                                                                            .displayName
                                                                      : _leaf!
                                                                            .name,
                                                                  style: TextStyle(
                                                                    fontSize:
                                                                        14,
                                                                    color: SoftErpTheme
                                                                        .textSecondary,
                                                                  ),
                                                                ),
                                                            ],
                                                          ),
                                                        ),
                                                        Column(
                                                          crossAxisAlignment:
                                                              CrossAxisAlignment
                                                                  .end,
                                                          children: [
                                                            Text(
                                                              'Stock Available',
                                                              style: TextStyle(
                                                                fontSize: 12,
                                                                color: SoftErpTheme
                                                                    .textSecondary,
                                                              ),
                                                            ),
                                                            if (_isLoadingStock)
                                                              const SizedBox(
                                                                width: 20,
                                                                height: 20,
                                                                child:
                                                                    CircularProgressIndicator(
                                                                      strokeWidth:
                                                                          2,
                                                                    ),
                                                              )
                                                            else
                                                              Text(
                                                                _selectedStock !=
                                                                        null
                                                                    ? '${_selectedStock!.quantity}'
                                                                    : '0',
                                                                style: TextStyle(
                                                                  fontSize: 24,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  color:
                                                                      _selectedStock !=
                                                                              null &&
                                                                          _selectedStock!.quantity >
                                                                              0
                                                                      ? SoftErpTheme
                                                                            .successText
                                                                      : SoftErpTheme
                                                                            .dangerText,
                                                                ),
                                                              ),
                                                          ],
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  const Divider(height: 1),
                                                  // Ledger Below
                                                  Expanded(
                                                    child: ChallanExcelView(
                                                      isEmbedded: true,
                                                      filterItemId:
                                                          _selectedItemId,
                                                      filterVariationLeafNodeId:
                                                          _leaf?.id,
                                                      title: 'In/Out Ledger',
                                                      onClose: () {},
                                                    ),
                                                  ),
                                                ],
                                              )
                                            : const SizedBox.shrink(),
                                      ),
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
            ),
          ],
        );
      },
    );
  }
}

/// What each kind of record is called, and drawn with.
({String one, String many, IconData icon}) recordKind(
  String type,
) => switch (type) {
  'client' => (one: 'Client', many: 'Clients', icon: Icons.business_rounded),
  'vendor' => (
    one: 'Vendor',
    many: 'Vendors',
    icon: Icons.local_shipping_rounded,
  ),
  'department' => (
    one: 'Department',
    many: 'Departments',
    icon: Icons.account_tree_rounded,
  ),
  'employee' => (one: 'Employee', many: 'Employees', icon: Icons.badge_rounded),
  'machine' => (
    one: 'Machine',
    many: 'Machines',
    icon: Icons.precision_manufacturing_rounded,
  ),
  'die' => (one: 'Die', many: 'Dies', icon: Icons.hexagon_outlined),
  _ => (one: 'Part', many: 'Parts', icon: Icons.inventory_2_rounded),
};

/// One field for every master: what is typed is looked for in clients,
/// vendors, departments, employees, machines, dies and parts, and the hits are
/// listed under it by kind.
class _EverythingSearch extends StatelessWidget {
  const _EverythingSearch({
    required this.controller,
    required this.focusNode,
    required this.provider,
    required this.selected,
    required this.onTyped,
    required this.onPick,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final SearchProvider provider;
  final SearchResult? selected;
  final ValueChanged<String> onTyped;
  final ValueChanged<SearchResult> onPick;

  @override
  Widget build(BuildContext context) {
    final hits = provider.everything;
    final typed = controller.text.trim().isNotEmpty;
    final byKind = <String, List<SearchResult>>{};
    for (final hit in hits) {
      byKind.putIfAbsent(hit.type, () => []).add(hit);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Search everything',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: SoftErpTheme.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey<String>('lookup_everything_field'),
          controller: controller,
          focusNode: focusNode,
          style: const TextStyle(fontSize: 16),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Client, vendor, person, machine, die, part…',
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: provider.everythingLoading
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : !typed
                ? null
                : IconButton(
                    tooltip: 'Clear the search',
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () {
                      controller.clear();
                      onTyped('');
                    },
                  ),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          ),
          onChanged: onTyped,
          onSubmitted: (_) {
            if (hits.isNotEmpty) onPick(hits.first);
          },
        ),
        if (typed) ...[
          const SizedBox(height: 10),
          if (provider.everythingError != null)
            Text(
              provider.everythingError!,
              key: const ValueKey<String>('lookup_everything_error'),
              style: TextStyle(fontSize: 14, color: SoftErpTheme.dangerText),
            )
          else if (hits.isEmpty && !provider.everythingLoading)
            Text(
              provider.everythingQuery.trim() == controller.text.trim()
                  ? 'Nothing found for "${controller.text.trim()}".'
                  : 'Searching…',
              key: const ValueKey<String>('lookup_everything_empty'),
              style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: ListView(
                key: const ValueKey<String>('lookup_everything_results'),
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final entry in byKind.entries) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 4),
                      child: Text(
                        recordKind(entry.key).many.toUpperCase(),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                          color: SoftErpTheme.textSecondary,
                        ),
                      ),
                    ),
                    for (final hit in entry.value)
                      _HitRow(
                        hit: hit,
                        selected:
                            selected?.type == hit.type &&
                            selected?.id == hit.id,
                        onTap: () => onPick(hit),
                      ),
                  ],
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _HitRow extends StatelessWidget {
  const _HitRow({
    required this.hit,
    required this.selected,
    required this.onTap,
  });

  final SearchResult hit;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final kind = recordKind(hit.type);
    return Material(
      color: selected
          ? SoftErpTheme.accent.withValues(alpha: 0.12)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: ValueKey<String>('lookup_hit_${hit.type}_${hit.id}'),
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              _RecordAvatar(record: hit, size: 36),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hit.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                    Text(
                      hit.subLabel.isEmpty ? kind.one : hit.subLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        color: SoftErpTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: SoftErpTheme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The record's photo or logo, or its kind's icon when it has none.
class _RecordAvatar extends StatelessWidget {
  const _RecordAvatar({required this.record, required this.size});

  final SearchResult record;
  final double size;

  @override
  Widget build(BuildContext context) {
    final kind = recordKind(record.type);
    final icon = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: SoftErpTheme.accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(kind.icon, size: size * 0.52, color: SoftErpTheme.accent),
    );
    final url = record.photoUrl.trim();
    if (url.isEmpty) return icon;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.28),
      child: PaperImage(
        url: url,
        width: size,
        height: size,
        errorBuilder: (_, _, _) => icon,
        placeholder: icon,
      ),
    );
  }
}

/// A found record's profile: who or what it is, then everything on file
/// about it, one line each, with a way into its own screen.
class RecordProfileView extends StatelessWidget {
  const RecordProfileView({
    super.key,
    required this.record,
    required this.onClose,
    this.onOpen,
    this.onOpenRelated,
  });

  final SearchResult record;
  final VoidCallback onClose;

  /// A record listed on the profile was clicked (a part of this die, a
  /// member of this department). Null draws those rows as plain lines.
  final ValueChanged<RelatedRecord>? onOpenRelated;

  /// Opens the record in its master screen; null draws the button disabled.
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    // The pane slides open from nothing: drawn once there is room for it.
    return LayoutBuilder(
      builder: (context, box) =>
          box.maxWidth < 520 ? const SizedBox.shrink() : _profile(context),
    );
  }

  Widget _profile(BuildContext context) {
    final kind = recordKind(record.type);
    final status = record.status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(24),
          color: SoftErpTheme.cardSurface,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _RecordAvatar(record: record, size: 84),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _Pill(
                          text: kind.one,
                          background: SoftErpTheme.accent.withValues(
                            alpha: 0.1,
                          ),
                          foreground: SoftErpTheme.accent,
                        ),
                        if (status != null)
                          _Pill(
                            key: const ValueKey<String>('profile_status'),
                            text: status.label,
                            background: switch (status.tone) {
                              'good' => SoftErpTheme.successBg,
                              'warn' => SoftErpTheme.warningBg,
                              'bad' => SoftErpTheme.dangerBg,
                              _ => SoftErpTheme.sectionSurface,
                            },
                            foreground: switch (status.tone) {
                              'good' => SoftErpTheme.successText,
                              'warn' => SoftErpTheme.warningText,
                              'bad' => SoftErpTheme.dangerText,
                              _ => SoftErpTheme.textSecondary,
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      record.label,
                      key: const ValueKey<String>('profile_name'),
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w900,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                    if (record.subLabel.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          record.subLabel,
                          style: TextStyle(
                            fontSize: 16,
                            color: SoftErpTheme.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Tooltip(
                message: onOpen == null
                    ? 'This screen cannot open ${kind.many.toLowerCase()} '
                          'from here'
                    : 'Open in ${kind.many}',
                child: FilledButton.icon(
                  key: const ValueKey<String>('profile_open'),
                  onPressed: onOpen,
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: Text(
                    'Open in ${kind.many}',
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Close this profile',
                icon: const Icon(Icons.close_rounded),
                onPressed: onClose,
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _body(context, kind.one)),
      ],
    );
  }

  Widget _body(BuildContext context, String kindName) {
    final details = record.details;
    final people = record.people;
    final related = record.related;
    final stats = record.stats;
    if (details.isEmpty && people.isEmpty && related.isEmpty) {
      return Center(
        child: Text(
          'Nothing more is on file for this ${kindName.toLowerCase()}.',
          style: TextStyle(fontSize: 16, color: SoftErpTheme.textSecondary),
        ),
      );
    }
    // Fields under their headings, in the order they came.
    final groups = <String, List<({String label, String value})>>{};
    for (final line in details) {
      groups.putIfAbsent(line.group, () => []).add((
        label: line.label,
        value: line.value,
      ));
    }
    final left = <Widget>[
      for (final group in groups.entries)
        _ProfileCard(
          title: group.key,
          children: [
            for (final line in group.value)
              _FieldRow(label: line.label, value: line.value),
          ],
        ),
    ];
    final right = <Widget>[
      if (people.isNotEmpty || record.type == 'client')
        _ProfileCard(
          title: 'People',
          count: people.length,
          children: [
            if (people.isEmpty)
              const _Muted('No people are on file for this company yet.'),
            for (final person in people) _PersonRow(person: person),
          ],
        ),
      for (final list in related)
        _ProfileCard(
          title: list.title,
          count: list.total,
          children: [
            if (list.rows.isEmpty) const _Muted('None yet.'),
            for (final row in list.rows)
              _RelatedRow(
                row: row,
                onTap: onOpenRelated == null ? null : () => onOpenRelated!(row),
              ),
            if (list.total > list.rows.length)
              _Muted('and ${list.total - list.rows.length} more'),
          ],
        ),
    ];
    Widget column(List<Widget> cards) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, card) in cards.indexed) ...[
          if (index > 0) const SizedBox(height: 16),
          card,
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 900 && right.isNotEmpty && left.isNotEmpty;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (stats.isNotEmpty) ...[
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final stat in stats)
                      Container(
                        constraints: const BoxConstraints(minWidth: 150),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: SoftErpTheme.accent.withValues(alpha: 0.07),
                          borderRadius: BorderRadius.circular(
                            SoftErpTheme.radiusSm,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              stat.value,
                              style: TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w900,
                                color: SoftErpTheme.textPrimary,
                              ),
                            ),
                            Text(
                              stat.label,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: SoftErpTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
              ],
              if (wide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: column(left)),
                    const SizedBox(width: 16),
                    Expanded(flex: 4, child: column(right)),
                  ],
                )
              else
                column([...left, ...right]),
            ],
          ),
        );
      },
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.text,
    required this.background,
    required this.foreground,
  });

  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w800,
        color: foreground,
      ),
    ),
  );
}

class _Muted extends StatelessWidget {
  const _Muted(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 14,
        fontStyle: FontStyle.italic,
        color: SoftErpTheme.textSecondary,
      ),
    ),
  );
}

/// One headed block of the profile.
class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.title, required this.children, this.count});

  final String title;
  final int? count;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
    decoration: BoxDecoration(
      color: SoftErpTheme.sectionSurface,
      borderRadius: BorderRadius.circular(SoftErpTheme.radiusSm),
      border: Border.all(color: SoftErpTheme.border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title.toUpperCase(),
                style: TextStyle(
                  fontSize: 13,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w800,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
            if (count != null)
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        ...children,
      ],
    ),
  );
}

/// "Phone   98220 11111  [copy]", or the label with "Not on file".
class _FieldRow extends StatelessWidget {
  const _FieldRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 132,
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.textSecondary,
              ),
            ),
          ),
        ),
        Expanded(
          child: value.isEmpty
              ? Text(
                  'Not on file',
                  style: TextStyle(
                    fontSize: 16,
                    fontStyle: FontStyle.italic,
                    color: SoftErpTheme.textSecondary,
                  ),
                )
              : SelectableText(
                  value,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
        ),
        if (value.isNotEmpty) _CopyButton(what: label, text: value),
      ],
    ),
  );
}

/// Copies a value; shows a tick for a moment so the click is seen to land.
class _CopyButton extends StatefulWidget {
  const _CopyButton({required this.what, required this.text});

  final String what;
  final String text;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  Timer? _reset;
  bool _copied = false;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: _copied ? 'Copied' : 'Copy ${widget.what.toLowerCase()}',
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 32, height: 28),
    style: IconButton.styleFrom(
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    iconSize: 18,
    color: _copied ? SoftErpTheme.successText : SoftErpTheme.textSecondary,
    icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded),
    onPressed: () {
      unawaited(Clipboard.setData(ClipboardData(text: widget.text)));
      _reset?.cancel();
      setState(() => _copied = true);
      _reset = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) setState(() => _copied = false);
      });
    },
  );
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.person});

  final ({String name, String role, String phone, String email}) person;

  @override
  Widget build(BuildContext context) {
    final initials = person.name
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .take(2)
        .map((word) => word.characters.first.toUpperCase())
        .join();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 21,
            backgroundColor: SoftErpTheme.accent.withValues(alpha: 0.12),
            child: Text(
              initials,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: SoftErpTheme.accent,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  person.name,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                if (person.role.isNotEmpty)
                  Text(
                    person.role,
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                for (final (what, text) in [
                  ('Phone', person.phone),
                  ('Email', person.email),
                ])
                  if (text.isNotEmpty)
                    Row(
                      children: [
                        Flexible(
                          child: SelectableText(
                            text,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: SoftErpTheme.textPrimary,
                            ),
                          ),
                        ),
                        _CopyButton(what: what, text: text),
                      ],
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RelatedRow extends StatelessWidget {
  const _RelatedRow({required this.row, this.onTap});

  final RelatedRecord row;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    key: ValueKey<String>('profile_related_${row.type}_${row.id}'),
    onTap: onTap,
    borderRadius: BorderRadius.circular(8),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
      child: Row(
        children: [
          Icon(
            recordKind(row.type).icon,
            size: 20,
            color: SoftErpTheme.textSecondary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.textPrimary,
                  ),
                ),
                if (row.subLabel.isNotEmpty)
                  Text(
                    row.subLabel,
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          if (onTap != null)
            Icon(
              Icons.chevron_right_rounded,
              size: 22,
              color: SoftErpTheme.textSecondary,
            ),
        ],
      ),
    ),
  );
}
