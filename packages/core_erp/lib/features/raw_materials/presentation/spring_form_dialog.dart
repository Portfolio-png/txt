import 'dart:async' show unawaited;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/services/entity_photos.dart';
import '../../../core/theme/soft_erp_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/enter_chain_scope.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/erp_form_dialog.dart';
import '../../../core/widgets/length_unit_field.dart';
import '../../../core/widgets/mini_photo.dart';
import '../../items/presentation/providers/items_provider.dart';
import '../../vendors/presentation/providers/vendors_provider.dart';
import '../data/naming_format_memory.dart';
import '../data/spring_repository.dart';
import '../domain/rivet.dart' show RivetVendorPrice, validateLengthText;
import '../domain/spring.dart';
import 'naming_format_editor.dart';
import 'spring_drawing.dart';
import 'vendor_prices_editor.dart';

/// Add or change a spring: the drawing of its kind on the left with each size
/// labelled, the fields on the right, the name built from the blocks the user
/// arranged as they type. The same shape as the rivet form.
///
/// An Other spring has no drawing: its PHOTO takes the drawing's place, and
/// it asks only for its Spring Type and Spring Code (owner, 2026-12-07). A
/// new one's photo is held here and uploaded once the spring is saved — a
/// record that does not exist yet has nowhere to keep it.
///
/// Opened from Raw Materials › Springs, or as the item editor's Spring view.
/// Answers the saved spring, or null.
class SpringFormDialog extends StatefulWidget {
  const SpringFormDialog({
    super.key,
    this.spring,
    this.attachToItemId,
    this.onSaved,
    this.onCancel,
  });

  final SpringDefinition? spring;

  /// An item already filed under Springs that has no spring spec yet: saving
  /// gives THIS item the spec instead of making a new spring.
  final int? attachToItemId;

  /// Set when the form is shown inside another window (the item editor's
  /// Spring view): the host decides what saving and closing do. Unset, the
  /// form pops itself with the saved spring.
  final ValueChanged<SpringDefinition>? onSaved;
  final VoidCallback? onCancel;

  /// Overrides the photo picker, for tests.
  @visibleForTesting
  static Future<XFile?> Function()? debugPickPhoto;

  static Future<SpringDefinition?> open(
    BuildContext context, {
    SpringDefinition? spring,
  }) {
    return showErpFormDialog<SpringDefinition>(
      context,
      maxWidth: 1180,
      maxHeight: 900,
      child: SpringFormDialog(spring: spring),
    );
  }

  @override
  State<SpringFormDialog> createState() => _SpringFormDialogState();
}

/// The drawing mark a size lights up: the same names.
SpringMark _markOf(SpringSize size) =>
    SpringMark.values.firstWhere((m) => m.name == size.name);

class _SpringFormDialogState extends State<SpringFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _chainKey = GlobalKey<EnterChainScopeState>();
  bool _enterSaves = false;
  final _type = TextEditingController();
  final _gauge = TextEditingController();
  final _grade = TextEditingController();
  final _thickness = TextEditingController();
  final _code = TextEditingController();

  /// Every kind's sizes keep their text: switching kind and back loses nothing.
  final Map<SpringSize, TextEditingController> _sizes = {
    for (final size in SpringSize.values) size: TextEditingController(),
  };
  final Map<SpringSize, String> _sizeUnits = {
    for (final size in SpringSize.values) size: 'mm',
  };
  final List<VendorPriceLine> _vendors = <VendorPriceLine>[];
  late final Map<SpringMark, FocusNode> _focus = {
    for (final mark in SpringMark.values) mark: FocusNode(),
  };

  SpringDefinition? _editing;
  SpringKind _kind = SpringKind.doubleHook;
  List<NameToken> _format = defaultSpringNameFormat(SpringKind.doubleHook);
  SpringMark? _focused;
  bool _saving = false;
  String? _error;
  SpringDefinition? _existing;
  bool _coilIdLinked = true;
  bool _syncingCoilId = false;
  List<NameToken>? _lastFormat;
  bool _formatTouched = false;

  String _formatMemoryKey(SpringKind kind) => 'spring:${kind.label}';

  void _loadLastFormat(SpringKind kind) {
    final key = _formatMemoryKey(kind);
    _lastFormat = NamingFormatMemory.cached(key);
    NamingFormatMemory.load(key).then((loaded) {
      if (!mounted || loaded == null || _kind != kind) return;
      setState(() {
        _lastFormat = loaded;
        if (_isNew && !_formatTouched) {
          _format = List.of(loaded);
        }
      });
    });
  }

  /// An Other spring's photo, picked before the spring exists.
  XFile? _stagedPhoto;
  Uint8List? _stagedBytes;

  @override
  void initState() {
    super.initState();
    _lastFormat = NamingFormatMemory.cached(_formatMemoryKey(_kind));
    _fill(widget.spring);
    _loadLastFormat(_kind);
    for (final entry in _focus.entries) {
      entry.value.addListener(() {
        if (!mounted) return;
        setState(() {
          if (entry.value.hasFocus) {
            _focused = entry.key;
          } else if (_focused == entry.key) {
            _focused = null;
          }
        });
      });
    }
    for (final c in <TextEditingController>[
      _type,
      _gauge,
      _grade,
      _thickness,
      _code,
      ..._sizes.values,
    ]) {
      c.addListener(() => setState(() {}));
    }
    _sizes[SpringSize.coilOd]!.addListener(_onOdOrGaugeChanged);
    _gauge.addListener(_onOdOrGaugeChanged);
    _sizes[SpringSize.coilId]!.addListener(_onCoilIdTyped);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadVendors();
      _loadTypes();
    });
  }

  /// The types the shop's springs have, offered as chips.
  List<String> _savedTypes = const <String>[];

  /// Types added with + in this form, not on a saved spring yet.
  final List<String> _addedTypes = <String>[];

  List<String> get _typeChoices {
    final out = <String>[..._savedTypes];
    for (final type in _addedTypes) {
      if (!out.any((t) => t.toLowerCase() == type.toLowerCase())) out.add(type);
    }
    return out;
  }

  Future<void> _loadTypes() async {
    try {
      final springs = await context.read<SpringRepository>().list();
      if (!mounted) return;
      setState(() => _savedTypes = springTypesIn(springs));
    } catch (_) {
      // No list: the type is typed, or added with +.
    }
  }

  /// The +: a new type, offered from now on and picked for this spring.
  Future<void> _addType() async {
    final added = await showDialog<String>(
      context: context,
      builder: (_) => const _AddSpringTypeDialog(),
    );
    final type = springTitleCase(added ?? '');
    if (type.isEmpty || !mounted) return;
    setState(() {
      if (!_typeChoices.any((t) => t.toLowerCase() == type.toLowerCase())) {
        _addedTypes.add(type);
      }
      _type.text = type;
    });
  }

  void _fill(SpringDefinition? spring) {
    _editing = spring;
    if (spring == null) {
      _format = List.of(_lastFormat ?? defaultSpringNameFormat(_kind));
      return;
    }
    _kind = spring.kind;
    _format = List.of(spring.nameFormat);
    _type.text = spring.springType;
    _gauge.text = spring.wireGauge;
    _grade.text = spring.wireGrade;
    _thickness.text = spring.wireThickness;
    _code.text = spring.code;
    for (final size in SpringSize.values) {
      _sizes[size]!.text = spring.sizes[size] ?? '';
      _sizeUnits[size] = spring.unitOf(size);
    }
    final existingId = (spring.sizes[SpringSize.coilId] ?? '').trim();
    if (existingId.isEmpty) {
      _coilIdLinked = true;
    } else {
      final calcNm = calculateCoilIdNanometres(
        odText: _sizes[SpringSize.coilOd]!.text,
        odUnit: _sizeUnits[SpringSize.coilOd] ?? 'mm',
        gaugeText: _gauge.text,
      );
      final actualNm = parseLengthToNanometres(
        existingId,
        _sizeUnits[SpringSize.coilId] ?? 'mm',
      ).nanometres;
      _coilIdLinked =
          calcNm != null &&
          actualNm != null &&
          (calcNm - actualNm).abs() <= 1000;
    }
    for (final line in _vendors) {
      line.price.dispose();
    }
    _vendors
      ..clear()
      ..addAll(
        spring.vendors.map(
          (v) => VendorPriceLine(
            vendorId: v.vendorId,
            price: v.price,
            basis: v.basis,
          ),
        ),
      );
  }

  Future<void> _loadVendors() async {
    try {
      final provider = context.read<VendorsProvider>();
      if (provider.vendors.isEmpty) await provider.refresh();
    } on ProviderNotFoundException {
      // A window without the vendor list offers none.
    }
  }

  @override
  void dispose() {
    for (final c in <TextEditingController>[
      _type,
      _gauge,
      _grade,
      _thickness,
      _code,
      ..._sizes.values,
    ]) {
      c.dispose();
    }
    for (final f in _focus.values) {
      f.dispose();
    }
    for (final line in _vendors) {
      line.price.dispose();
    }
    super.dispose();
  }

  void _onOdOrGaugeChanged() {
    if (!_coilIdLinked || _syncingCoilId) return;
    _syncCoilIdFromOdAndGauge();
  }

  void _onCoilIdTyped() {
    if (_syncingCoilId || !_coilIdLinked) return;
    setState(() => _coilIdLinked = false);
  }

  void _syncCoilIdFromOdAndGauge() {
    final idNm = calculateCoilIdNanometres(
      odText: _sizes[SpringSize.coilOd]!.text,
      odUnit: _sizeUnits[SpringSize.coilOd] ?? 'mm',
      gaugeText: _gauge.text,
    );
    if (idNm == null) return;
    final formatted = formatLengthFromNanometres(
      idNm,
      _sizeUnits[SpringSize.coilId] ?? 'mm',
    );
    if (_sizes[SpringSize.coilId]!.text == formatted) return;
    _syncingCoilId = true;
    try {
      _sizes[SpringSize.coilId]!.text = formatted;
    } finally {
      _syncingCoilId = false;
    }
  }

  void _toggleCoilIdLink() {
    setState(() {
      _coilIdLinked = !_coilIdLinked;
      if (_coilIdLinked) {
        _syncCoilIdFromOdAndGauge();
      }
    });
  }

  List<String> get _chainFields => <String>[
    'spring-type',
    'spring-code',
    for (final size in SpringSize.values) ...<String>[
      size.count ? 'spring-${size.key}' : 'spring-${size.key}-input',
      if (!size.count) 'spring-${size.key}-unit',
    ],
    'spring-wireGauge',
    'spring-wireGrade',
    'spring-wireThickness',
  ];

  bool get _isNew => _editing == null && widget.attachToItemId == null;

  Map<SpringSize, String> get _sizeTexts => {
    for (final size in SpringSize.values) size: _sizes[size]!.text,
  };

  String get _name => springName(
    kind: _kind,
    springType: _type.text,
    sizes: _sizeTexts,
    sizeUnits: _sizeUnits,
    wireGauge: springHasGauge(_kind) ? _gauge.text : '',
    wireGrade: springHasWire(_kind) ? _grade.text : '',
    format: _format,
    code: _code.text,
    wireThickness: springHasThickness(_kind) ? _thickness.text : '',
  );

  EntityPhotosProvider? get _photos {
    try {
      return context.read<EntityPhotosProvider>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  ItemsProvider? get _itemsProvider {
    try {
      return context.read<ItemsProvider>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _pickPhoto() async {
    final file =
        await (SpringFormDialog.debugPickPhoto?.call() ??
            openFile(
              acceptedTypeGroups: const [
                XTypeGroup(
                  label: 'Images',
                  extensions: ['png', 'jpg', 'jpeg', 'webp'],
                ),
              ],
            ));
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() {
      _stagedPhoto = file;
      _stagedBytes = bytes;
    });
  }

  void _dropPhoto() => setState(() {
    _stagedPhoto = null;
    _stagedBytes = null;
  });

  /// The photo picked for a new Other spring, onto the spring just saved.
  /// The spring is saved either way; a photo that did not go up is said.
  Future<void> _uploadStagedPhoto(SpringDefinition saved) async {
    final file = _stagedPhoto;
    final photos = _photos;
    if (file == null || photos == null || !springByPhoto(saved.kind)) return;
    final error = await photos.upload(PhotoOwner.item, '${saved.itemId}', file);
    if (!mounted) return;
    if (error == null) {
      _dropPhoto();
    } else {
      showAppToast(
        context,
        'Saved ${saved.name}, but its photo did not upload: $error. '
        'Open the spring to add it again.',
        kind: AppToastKind.error,
      );
    }
  }

  Map<SpringMark, String> get _marks => <SpringMark, String>{
    SpringMark.coilHook: _kind.label,
    for (final size in SpringSize.values)
      _markOf(size): (() {
        final t = _sizes[size]!.text.trim();
        if (t.isEmpty || size.count) return t;
        final u = _sizeUnits[size] ?? 'mm';
        return u == 'mm' ? t : '$t $u';
      })(),
    SpringMark.wireGauge: _gauge.text,
  };

  /// A new kind: blocks it cannot name drop out of the format, and a format
  /// nobody arranged follows the new kind's default.
  void _pickKind(SpringKind kind) {
    setState(() {
      final untouched =
          !_formatTouched || _sameFormat(_format, defaultSpringNameFormat(_kind));
      _kind = kind;
      _lastFormat = NamingFormatMemory.cached(_formatMemoryKey(kind));
      if (untouched) {
        _format = List.of(_lastFormat ?? defaultSpringNameFormat(kind));
      } else {
        final allowed = springNameBlocks(kind).toSet();
        _format = [
          for (final t in _format)
            if (allowed.contains(t.block)) t,
        ];
        if (_format.isEmpty) {
          _format = List.of(_lastFormat ?? defaultSpringNameFormat(kind));
        }
      }
    });
    _loadLastFormat(kind);
  }

  static bool _sameFormat(List<NameToken> a, List<NameToken> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _close() {
    if (widget.onCancel != null) {
      widget.onCancel!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _error = null;
      _existing = null;
    });
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final repository = context.read<SpringRepository>();
    final input = SpringInput(
      kind: _kind,
      springType: _type.text,
      sizes: _sizeTexts,
      sizeUnits: Map.of(_sizeUnits),
      wireGauge: _gauge.text,
      wireGrade: _grade.text,
      wireThickness: _thickness.text,
      code: _code.text,
      nameFormat: _format,
      vendors: _vendors
          .map((line) => line.toPrice())
          .whereType<RivetVendorPrice>()
          .toList(growable: false),
    );
    setState(() => _saving = true);
    try {
      final targetId = _editing?.itemId ?? widget.attachToItemId;
      final saved = targetId == null
          ? await repository.create(input)
          : await repository.update(targetId, input);
      unawaited(NamingFormatMemory.save(_formatMemoryKey(_kind), _format));
      _lastFormat = List.of(_format);
      if (!mounted) return;
      _itemsProvider?.applyRawFormSave(saved.itemId, saved.name);
      await _uploadStagedPhoto(saved);
      if (!mounted) return;
      showAppToast(
        context,
        _isNew ? 'Added ${saved.name}' : 'Saved ${saved.name}',
        kind: AppToastKind.success,
      );
      if (widget.onSaved != null) {
        // The host may keep the form open: it now edits the saved spring.
        setState(() {
          _saving = false;
          _editing = saved;
        });
        widget.onSaved!(saved);
      } else {
        Navigator.of(context).pop(saved);
      }
    } on SpringApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error.message;
        _existing = error.existing?.itemId == _editing?.itemId
            ? null
            : error.existing;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save the spring: $error';
      });
    }
  }

  void _openExisting() {
    final existing = _existing;
    if (existing == null) return;
    setState(() {
      _fill(existing);
      _error = null;
      _existing = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.of(context).size.width >= 1000;
    final savedId = _editing?.itemId ?? widget.attachToItemId;
    final drawingPane = _DrawingPane(
      kind: _kind,
      marks: _marks,
      focused: _focused,
      name: _name,
      code: _code.text,
      photo: springByPhoto(_kind)
          ? _SpringPhoto(
              itemId: savedId,
              name: _name,
              stagedBytes: _stagedBytes,
              onPick: _pickPhoto,
              onDrop: _dropPhoto,
            )
          : null,
    );
    final fieldsPane = _fields();
    final showLastOrder =
        !_isNew &&
        _lastFormat != null &&
        !_sameFormat(_lastFormat!, _format);
    final naming = NamingFormatEditor(
      key: const ValueKey<String>('spring-naming-format'),
      tokens: _format,
      blocks: springNameBlocks(_kind),
      labelOf: springBlockLabel,
      onChanged: (next) => setState(() {
        _formatTouched = true;
        _format = next;
      }),
      onReset: _sameFormat(_format, defaultSpringNameFormat(_kind))
          ? null
          : () => setState(() {
              _formatTouched = true;
              _format = defaultSpringNameFormat(_kind);
            }),
      lastUsedTokens: showLastOrder ? _lastFormat : null,
      onUseLastUsed: showLastOrder
          ? () => setState(() {
              _formatTouched = true;
              _format = List.of(_lastFormat!);
            })
          : null,
    );
    final vendors = VendorPricesEditor(
      lines: _vendors,
      onChanged: () => setState(() {}),
      keyPrefix: 'spring',
      noun: 'spring',
    );
    return Form(
      key: _formKey,
      child: ErpFormScaffold(
        title: _isNew ? 'Add spring' : 'Edit spring',
        subtitle: 'Raw Materials › Springs',
        onClose: _close,
        errorBanner: _error == null
            ? null
            : _ErrorBanner(
                message: _error!,
                onOpenExisting: _existing == null ? null : _openExisting,
              ),
        // The naming format runs the full width, from under the drawing to
        // above the vendors, where it is easy to see (owner, 2026-12-07).
        body: EnterChainScope(
          key: _chainKey,
          fieldKeys: () => _chainFields,
          inReadingOrder: true,
          onEnd: () {
            if (_enterSaves) {
              if (!_saving) _save();
              return;
            }
            setState(() => _enterSaves = true);
            _chainKey.currentState?.hold();
          },
          onHoldChanged: (holding) {
            if (!holding && _enterSaves) setState(() => _enterSaves = false);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (isWide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(width: 440, child: drawingPane),
                    const SizedBox(width: 28),
                    Expanded(child: fieldsPane),
                  ],
                )
              else ...<Widget>[
                drawingPane,
                const SizedBox(height: 20),
                fieldsPane,
              ],
              const SizedBox(height: 24),
              naming,
              const SizedBox(height: 24),
              vendors,
            ],
          ),
        ),
        footer: Row(
          children: <Widget>[
            const Spacer(),
            if (_enterSaves) ...<Widget>[
              Text(
                'Enter saves',
                style: TextStyle(fontSize: 13, color: SoftErpTheme.textSecondary),
              ),
              const SizedBox(width: 12),
            ],
            AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.secondary,
              onPressed: _close,
            ),
            const SizedBox(width: 12),
            AppButton(
              key: const ValueKey<String>('spring-save'),
              label: _isNew ? 'Add spring' : 'Save spring',
              icon: Icons.check_rounded,
              isLoading: _saving,
              onPressed: _saving ? null : _save,
            ),
          ],
        ),
      ),
    );
  }

  Widget _text(
    String key,
    TextEditingController controller,
    String label, {
    SpringMark? mark,
    String? suffix,
    String? hint,
    bool number = false,
    String? Function(String text)? check,
  }) {
    return TextFormField(
      key: ValueKey<String>('spring-$key'),
      controller: controller,
      focusNode: mark == null ? null : _focus[mark],
      keyboardType: number
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      textInputAction: TextInputAction.next,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
        hintText: hint,
      ),
      validator: check == null ? null : (value) => check((value ?? '').trim()),
    );
  }

  Widget _sizeField(SpringSize size) {
    // The inner size of the pair, checked against the outer.
    final (SpringSize? outer, String? outerLabel) = switch (size) {
      SpringSize.coilId => (SpringSize.coilOd, 'Coil OD'),
      SpringSize.smallOd => (SpringSize.largeOd, 'Large OD'),
      _ => (null, null),
    };
    if (size.count) {
      return _text(
        size.key,
        _sizes[size]!,
        size.label,
        mark: _markOf(size),
        hint: 'How many coils',
        number: true,
        check: (t) {
          if (t.isEmpty) return size.required ? '${size.label} is needed' : null;
          return isValidCoilNumber(t) ? null : 'A number above 0, like 6 or 6.5';
        },
      );
    }
    final unit = _sizeUnits[size] ?? 'mm';
    return FormField<String>(
      key: ValueKey<String>('spring-${size.key}-form'),
      initialValue: _sizes[size]!.text,
      validator: (_) {
        final t = _sizes[size]!.text.trim();
        if (t.isEmpty) return size.required ? '${size.label} is needed' : null;
        final err = validateLengthText(t, _sizeUnits[size] ?? 'mm');
        if (err != null) return err;
        if (outer != null &&
            !coilIdUnderOd(
              _sizes[outer]!.text,
              t,
              odUnit: _sizeUnits[outer] ?? 'mm',
              idUnit: _sizeUnits[size] ?? 'mm',
            )) {
          return 'Smaller than $outerLabel';
        }
        return null;
      },
      builder: (state) {
        final field = LengthUnitField(
          fieldKey: ValueKey<String>('spring-${size.key}-input'),
          unitKey: ValueKey<String>('spring-${size.key}-unit'),
          controller: _sizes[size]!,
          label: size.label,
          unitSymbol: unit,
          errorText: state.errorText,
          onChanged: () => state.didChange(_sizes[size]!.text),
          onUnitChanged: (nextUnit) {
            setState(() => _sizeUnits[size] = nextUnit);
            if (_coilIdLinked &&
                (size == SpringSize.coilOd || size == SpringSize.coilId)) {
              _syncCoilIdFromOdAndGauge();
            }
            state.didChange(_sizes[size]!.text);
          },
        );
        return Focus(
          key: ValueKey<String>('spring-${size.key}'),
          focusNode: _focus[_markOf(size)],
          child: size == SpringSize.coilId
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(child: field),
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 4),
                      child: IconButton(
                        key: const ValueKey<String>('spring-coilId-link'),
                        icon: Icon(
                          _coilIdLinked ? Icons.link : Icons.link_off,
                          size: 20,
                          color: _coilIdLinked
                              ? SoftErpTheme.accent
                              : SoftErpTheme.textSecondary,
                        ),
                        tooltip: _coilIdLinked
                            ? 'Calculated from Coil OD − 2 × Wire Gauge (click to unlink)'
                            : 'Unlinked from Coil OD & Wire Gauge (click to link)',
                        onPressed: _toggleCoilIdLink,
                      ),
                    ),
                  ],
                )
              : field,
        );
      },
    );
  }

  Widget _fields() {
    Widget pair(Widget a, Widget b) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(child: a),
        const SizedBox(width: 16),
        Expanded(child: b),
      ],
    );
    final sizes = springSizesFor(_kind);
    final byPhoto = springByPhoto(_kind);

    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const _SectionTitle('Spring Kind'),
          SegmentedButton<SpringKind>(
            key: const ValueKey<String>('spring-kind'),
            segments: <ButtonSegment<SpringKind>>[
              for (final kind in SpringKind.values)
                ButtonSegment<SpringKind>(
                  value: kind,
                  label: Text(
                    kind.label,
                    key: ValueKey<String>('spring-kind-${kind.name}'),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
            selected: <SpringKind>{_kind},
            onSelectionChanged: (s) => _pickKind(s.first),
          ),
          const SizedBox(height: 18),
          pair(
            _text(
              'type',
              _type,
              byPhoto ? 'Spring Type *' : 'Spring Type',
              hint: '5 A Steel',
              check: byPhoto
                  ? (t) => t.isEmpty ? 'Spring Type is needed' : null
                  : null,
            ),
            _text(
              'code',
              _code,
              byPhoto ? 'Spring Code *' : 'Spring Code',
              hint: 'Your code for it',
              // An Other spring is told from others of its type by its code.
              check: byPhoto
                  ? (t) => t.isEmpty
                        ? 'Spring Code is needed: it tells this spring apart'
                        : null
                  : null,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final type in _typeChoices)
                ChoiceChip(
                  key: ValueKey<String>('spring-type-$type'),
                  label: Text(type, style: const TextStyle(fontSize: 14)),
                  selected:
                      _type.text.trim().toLowerCase() == type.toLowerCase(),
                  onSelected: (_) => setState(() => _type.text = type),
                ),
              ActionChip(
                key: const ValueKey<String>('spring-type-add'),
                avatar: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add type', style: TextStyle(fontSize: 14)),
                tooltip: 'Add a spring type',
                onPressed: _addType,
              ),
            ],
          ),
          if (!byPhoto) ...<Widget>[
            const SizedBox(height: 22),
            _SectionTitle(_kind == SpringKind.conical ? 'Cone' : 'Coil'),
            for (var i = 0; i < sizes.length; i += 2) ...<Widget>[
              if (i > 0) const SizedBox(height: 14),
              pair(
                _sizeField(sizes[i]),
                i + 1 < sizes.length
                    ? _sizeField(sizes[i + 1])
                    : const SizedBox.shrink(),
              ),
            ],
            const SizedBox(height: 22),
            const _SectionTitle('Wire'),
            pair(
              springHasGauge(_kind)
                  ? _text(
                      'wireGauge',
                      _gauge,
                      'Wire Gauge',
                      mark: SpringMark.wireGauge,
                      hint: 'As the vendor writes it, e.g. 22 SWG',
                    )
                  : const SizedBox.shrink(),
              _text('wireGrade', _grade, 'Wire Grade', hint: 'e.g. SS 302'),
            ),
          ] else ...<Widget>[
            const SizedBox(height: 22),
            const _SectionTitle('Wire'),
            pair(
              _text(
                'wireThickness',
                _thickness,
                'Wire Thickness',
                hint: 'As the shop says it, e.g. 22 SWG or 0.8 mm',
              ),
              const SizedBox.shrink(),
            ),
            const SizedBox(height: 14),
            Text(
              'Known by its photo: add it on the left. No sizes.',
              style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

/// The drawing, and under it the name the spring will be saved as.
class _DrawingPane extends StatelessWidget {
  const _DrawingPane({
    required this.kind,
    required this.marks,
    required this.focused,
    required this.name,
    required this.code,
    this.photo,
  });

  final SpringKind kind;
  final Map<SpringMark, String> marks;
  final SpringMark? focused;
  final String name;
  final String code;

  /// Shown in the drawing's place: an Other spring's photo.
  final Widget? photo;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SoftErpTheme.sectionSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SoftErpTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          photo ?? SpringDrawing(kind: kind, values: marks, focused: focused),
          const SizedBox(height: 14),
          Text(
            'ITEM NAME',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: SoftErpTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          SelectableText(
            name,
            key: const ValueKey<String>('spring-name-preview'),
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: SoftErpTheme.textPrimary,
              height: 1.3,
            ),
          ),
          if (code.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: SoftErpTheme.accentSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'Code ${code.trim()}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: SoftErpTheme.accentDarkInk,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            'Built from the blocks in Naming Format. It changes as you type.',
            style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// An Other spring's photo, where the drawing would be. Saved: the spring's
/// own photo slot (add, replace, take on the phone). New: a photo picked now,
/// held until the spring is saved.
class _SpringPhoto extends StatelessWidget {
  const _SpringPhoto({
    required this.itemId,
    required this.name,
    required this.stagedBytes,
    required this.onPick,
    required this.onDrop,
  });

  final int? itemId;
  final String name;
  final Uint8List? stagedBytes;
  final VoidCallback onPick;
  final VoidCallback onDrop;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1.08,
      child: LayoutBuilder(
        builder: (context, box) {
          if (!MiniPhoto.isAvailable(context)) {
            return _frame(
              const _PhotoHint(
                icon: Icons.no_photography_outlined,
                text: 'Photos are not kept in this window.',
              ),
            );
          }
          final id = itemId;
          if (id != null) {
            return MiniPhoto(
              key: const ValueKey<String>('spring-photo'),
              owner: PhotoOwner.item,
              id: '$id',
              size: box.maxWidth,
              height: box.maxHeight,
              fit: BoxFit.contain,
              what: 'spring photo',
              label: 'Add the spring’s photo',
              note: 'for spring $name',
            );
          }
          final bytes = stagedBytes;
          return _frame(
            InkWell(
              key: const ValueKey<String>('spring-photo-pick'),
              borderRadius: BorderRadius.circular(14),
              onTap: onPick,
              child: bytes == null
                  ? const _PhotoHint(
                      icon: Icons.add_a_photo_outlined,
                      text:
                          'Add the spring’s photo\n'
                          'It is saved with the spring.',
                    )
                  : Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Image.memory(bytes, fit: BoxFit.contain),
                        ),
                        Positioned(
                          right: 8,
                          top: 8,
                          child: IconButton.filledTonal(
                            key: const ValueKey<String>('spring-photo-drop'),
                            tooltip: 'Take this photo out',
                            onPressed: onDrop,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ),
                      ],
                    ),
            ),
          );
        },
      ),
    );
  }

  Widget _frame(Widget child) => DecoratedBox(
    decoration: BoxDecoration(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: SoftErpTheme.borderStrong),
    ),
    child: child,
  );
}

class _PhotoHint extends StatelessWidget {
  const _PhotoHint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 48, color: SoftErpTheme.accentInk),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w800,
          color: SoftErpTheme.textPrimary,
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, this.onOpenExisting});

  final String message;
  final VoidCallback? onOpenExisting;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: SoftErpTheme.dangerBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.error_outline_rounded,
            color: SoftErpTheme.dangerText,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 14,
                color: SoftErpTheme.dangerText,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (onOpenExisting != null)
            TextButton(
              key: const ValueKey<String>('spring-open-existing'),
              onPressed: onOpenExisting,
              child: const Text(
                'Open that spring',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
    );
  }
}

/// The + beside the type chips: one field, Add or Enter.
class _AddSpringTypeDialog extends StatefulWidget {
  const _AddSpringTypeDialog();

  @override
  State<_AddSpringTypeDialog> createState() => _AddSpringTypeDialogState();
}

class _AddSpringTypeDialogState extends State<_AddSpringTypeDialog> {
  final _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  void _done() => Navigator.of(context).pop(_typed.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add a spring type'),
      content: SizedBox(
        width: 360,
        child: TextField(
          key: const ValueKey<String>('spring-type-new'),
          controller: _typed,
          autofocus: true,
          style: const TextStyle(fontSize: 16),
          decoration: const InputDecoration(
            labelText: 'Spring Type',
            hintText: 'e.g. 5 A Steel',
          ),
          onSubmitted: (_) => _done(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel', style: TextStyle(fontSize: 14)),
        ),
        FilledButton(
          key: const ValueKey<String>('spring-type-new-add'),
          onPressed: _done,
          child: const Text('Add', style: TextStyle(fontSize: 14)),
        ),
      ],
    );
  }
}
