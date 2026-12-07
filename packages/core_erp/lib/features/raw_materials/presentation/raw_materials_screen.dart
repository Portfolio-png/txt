import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/soft_master_data.dart';
import '../../../core/widgets/soft_primitives.dart';
import '../../items/presentation/providers/items_provider.dart';
import '../data/rivet_repository.dart';
import '../data/spring_repository.dart';
import '../domain/rivet.dart';
import '../domain/spring.dart';
import 'rivet_form_dialog.dart';
import 'spring_form_dialog.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

/// Which raw-material master the screen shows.
enum RawMaterialKind { rivets, springs }

/// Rivets and Springs as masters of their own under Alloys in the sidebar
/// (owner, 2026-12-02: "attach rivets and spring under alloys with the add
/// spring and add rivets form with list and card view"). The same forms the
/// Rivets / Springs group windows open; this is the list of them.
class RawMaterialsScreen extends StatefulWidget {
  const RawMaterialsScreen({super.key, required this.kind});

  final RawMaterialKind kind;

  /// The Add form, for the shell's shortcut.
  static Future<void> openEditor(BuildContext context, RawMaterialKind kind) =>
      switch (kind) {
        RawMaterialKind.rivets => RivetFormDialog.open(context),
        RawMaterialKind.springs => SpringFormDialog.open(context),
      };

  @override
  State<RawMaterialsScreen> createState() => _RawMaterialsScreenState();
}

class _RawMaterialsScreenState extends State<RawMaterialsScreen> {
  String get _prefsKey => '${widget.kind.name}_grid_view';
  bool _isGridView = false;
  String _query = '';
  List<_Row>? _rows;
  String? _error;

  @override
  void initState() {
    super.initState();
    _restoreGridView();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _restoreGridView() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _isGridView = prefs.getBool(_prefsKey) ?? false);
  }

  Future<void> _setGridView(bool value) async {
    setState(() => _isGridView = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsKey, value);
  }

  Future<void> _load() async {
    try {
      final rows = switch (widget.kind) {
        RawMaterialKind.rivets => [
          for (final r in await context.read<RivetRepository>().list())
            if (!r.isArchived) _Row.rivet(r),
        ],
        RawMaterialKind.springs => [
          for (final s in await context.read<SpringRepository>().list())
            if (!s.isArchived) _Row.spring(s),
        ],
      };
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _rows ??= const [];
        _error = '$error';
      });
    }
  }

  Future<void> _open([_Row? row]) async {
    final saved = switch (widget.kind) {
      RawMaterialKind.rivets => await RivetFormDialog.open(context, rivet: row?.rivet),
      RawMaterialKind.springs => await SpringFormDialog.open(context, spring: row?.spring),
    };
    if (saved == null || !mounted) return;
    await _load();
    if (!mounted) return;
    try {
      // A rivet or spring is an item: the Items list shows it too.
      await context.read<ItemsProvider>().refresh();
    } on ProviderNotFoundException {
      // A window without the items list has nothing to refresh.
    }
  }

  String get _one => widget.kind == RawMaterialKind.rivets ? 'rivet' : 'spring';
  String get _many => widget.kind == RawMaterialKind.rivets ? 'Rivets' : 'Springs';

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final q = _query.trim().toLowerCase();
    final shown = rows == null
        ? null
        : [
            for (final r in rows)
              if (q.isEmpty || r.searchText.toLowerCase().contains(q)) r,
          ];
    return SoftMasterDataPage(
      title: _many,
      subtitle: widget.kind == RawMaterialKind.rivets
          ? 'Each rivet with its sizes, code and the vendors who sell it.'
          : 'Each spring with its kind, sizes, wire and the vendors who sell it.',
      action: AppButton(
        key: ValueKey<String>('${_one}s-add'),
        label: 'Add ${_one[0].toUpperCase()}${_one.substring(1)}',
        icon: Icons.add,
        onPressed: () => _open(),
      ),
      toolbar: SoftMasterToolbar(
        children: [
          SoftMasterSearchField(
            hintText: 'Search $_many by name, code or type',
            onChanged: (v) => setState(() => _query = v),
          ),
          SoftViewToggleButton(
            isGridView: _isGridView,
            onTap: () => _setGridView(!_isGridView),
          ),
        ],
      ),
      messages: [
        if (_error != null)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: SoftErpTheme.dangerBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(_error!, style: TextStyle(fontSize: 14, color: SoftErpTheme.dangerText)),
          ),
      ],
      body: shown == null
          ? const Center(child: CircularProgressIndicator())
          : shown.isEmpty
          ? AppEmptyState(
              title: rows!.isEmpty ? 'No $_many yet' : 'No $_one matches',
              message: rows.isEmpty
                  ? 'Add your first $_one with the button above.'
                  : 'Try another name, code or type.',
              icon: Icons.hardware_outlined,
            )
          : _isGridView
          ? SoftEntityCardGrid(
              itemCount: shown.length,
              itemBuilder: (context, i) => _card(shown[i]),
            )
          : SoftMasterTable(
              minWidth: 1180,
              columns: const [
                SoftTableColumn('Name', flex: 3),
                SoftTableColumn('Code', flex: 1),
                SoftTableColumn('Type', flex: 2),
                SoftTableColumn('Sizes', flex: 4),
                SoftTableColumn('Vendors', flex: 1),
                SoftTableColumn('Actions', flex: 1),
              ],
              itemCount: shown.length,
              rowBuilder: (context, i) => _tableRow(shown[i]),
            ),
    );
  }

  Widget _card(_Row row) => SoftEntityCard(
    key: ValueKey<String>('$_one-card-${row.itemId}'),
    title: row.name,
    subtitle: row.code.isEmpty ? row.type : 'Code ${row.code} · ${row.type}',
    fallbackIcon: Icons.hardware_outlined,
    onTap: () => _open(row),
    visibleDetailCount: 3,
    details: [
      for (final (label, value) in row.sizes)
        SoftEntityDetail(icon: Icons.straighten_outlined, label: label, value: value),
      SoftEntityDetail(
        icon: Icons.storefront_outlined,
        label: 'Vendors',
        value: row.vendorCount == 0 ? 'None' : '${row.vendorCount}',
      ),
    ],
  );

  Widget _tableRow(_Row row) => SoftMasterRow(
    key: ValueKey<String>('$_one-row-${row.itemId}'),
    onTap: () => _open(row),
    children: [
      Expanded(flex: 3, child: SoftInlineText(row.name, weight: FontWeight.w700)),
      Expanded(flex: 1, child: SoftInlineText(row.code.isEmpty ? '—' : row.code)),
      Expanded(flex: 2, child: SoftInlineText(row.type)),
      Expanded(
        flex: 4,
        child: SoftInlineText(
          row.sizes.isEmpty
              ? '—'
              : [for (final (l, v) in row.sizes) '$l $v'].join(' · '),
          maxLines: 2,
        ),
      ),
      Expanded(
        flex: 1,
        child: SoftStatusPill(
          label: row.vendorCount == 0
              ? 'No vendor'
              : '${row.vendorCount} vendor${row.vendorCount == 1 ? '' : 's'}',
        ),
      ),
      Expanded(
        flex: 1,
        child: SoftActionLink(label: 'Edit', onTap: () => _open(row)),
      ),
    ],
  );
}

/// One rivet or spring, as the list shows it.
class _Row {
  const _Row({
    required this.itemId,
    required this.name,
    required this.code,
    required this.type,
    required this.sizes,
    required this.vendorCount,
    this.rivet,
    this.spring,
  });

  factory _Row.rivet(RivetDefinition r) => _Row(
    itemId: r.itemId,
    name: r.name,
    code: r.code,
    type: [
      if (r.rivetType.trim().isNotEmpty) r.rivetType.trim(),
      '${r.headType.label} head',
    ].join(' · '),
    sizes: [
      for (final dim in RivetDimension.values)
        if ((r.dimensions[dim]?.mm ?? '').isNotEmpty)
          (dim.label, '${r.dimensions[dim]!.mm} mm'),
    ],
    vendorCount: r.vendors.length,
    rivet: r,
  );

  factory _Row.spring(SpringDefinition s) => _Row(
    itemId: s.itemId,
    name: s.name,
    code: s.code,
    type: [
      s.kind.label,
      if (s.springType.trim().isNotEmpty) s.springType.trim(),
    ].join(' · '),
    sizes: [
      for (final size in springSizesFor(s.kind))
        if ((s.sizes[size] ?? '').trim().isNotEmpty)
          (size.label, size.count ? s.sizes[size]!.trim() : '${s.sizes[size]!.trim()} mm'),
      if (springHasGauge(s.kind) && s.wireGauge.trim().isNotEmpty)
        ('Wire gauge', s.wireGauge.trim()),
      if (springHasThickness(s.kind) && s.wireThickness.trim().isNotEmpty)
        ('Wire thickness', s.wireThickness.trim()),
    ],
    vendorCount: s.vendors.length,
    spring: s,
  );

  final int itemId;
  final String name;
  final String code;
  final String type;
  final List<(String, String)> sizes;
  final int vendorCount;
  final RivetDefinition? rivet;
  final SpringDefinition? spring;

  String get searchText => '$name $code $type';
}
