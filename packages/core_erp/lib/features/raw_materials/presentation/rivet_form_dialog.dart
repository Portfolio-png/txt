import 'dart:async' show unawaited;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/services/entity_photos.dart';
import '../../../core/theme/soft_erp_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/enter_chain_scope.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/erp_form_dialog.dart';
import '../../../core/widgets/length_unit_field.dart';
import '../../items/presentation/providers/items_provider.dart';
import '../../vendors/presentation/providers/vendors_provider.dart';
import '../data/naming_format_memory.dart';
import '../data/rivet_repository.dart';
import '../domain/rivet.dart';
import '../domain/spring.dart' show NameToken;
import 'naming_format_editor.dart';
import 'raw_form_photo.dart';
import 'rivet_drawing.dart';
import 'vendor_prices_editor.dart';

/// Add or change a rivet: the drawing on the left with each dimension
/// labelled, the fields on the right, and the name built from them as you type.
/// The name's blocks to rearrange, as a spring's, run the full width above
/// the vendors (owner, 2026-12-07). Its photo sits beside the name (owner,
/// 2026-12-18); a new rivet's is held here and put on it once it is saved.
///
/// Opens with the cursor in the first field; a type picked with the mouse
/// sends it to the first field still empty, so Enter goes on from there.
///
/// Opened from Raw Materials › Rivets. Answers the saved rivet, or null.
class RivetFormDialog extends StatefulWidget {
  const RivetFormDialog({
    super.key,
    this.rivet,
    this.attachToItemId,
    this.onSaved,
    this.onCancel,
  });

  final RivetDefinition? rivet;

  /// An item already filed under Rivets that has no rivet spec yet (made in
  /// the plain item form). Saving gives THIS item the spec instead of making
  /// a new rivet.
  final int? attachToItemId;

  /// Set when the form is shown inside another window (the item editor's
  /// Rivet view) rather than as its own dialog: the host decides what saving
  /// and closing do. Unset, the form pops itself with the saved rivet.
  final ValueChanged<RivetDefinition>? onSaved;
  final VoidCallback? onCancel;

  /// Overrides the photo picker, for tests.
  @visibleForTesting
  static Future<XFile?> Function()? debugPickPhoto;

  static Future<RivetDefinition?> open(
    BuildContext context, {
    RivetDefinition? rivet,
  }) {
    return showErpFormDialog<RivetDefinition>(
      context,
      maxWidth: 1180,
      maxHeight: 900,
      child: RivetFormDialog(rivet: rivet),
    );
  }

  @override
  State<RivetFormDialog> createState() => _RivetFormDialogState();
}

class _RivetFormDialogState extends State<RivetFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _chainKey = GlobalKey<EnterChainScopeState>();
  bool _enterSaves = false;
  final _type = TextEditingController();
  final _code = TextEditingController();
  final Map<RivetDimension, TextEditingController> _dims = {
    for (final dim in RivetDimension.values) dim: TextEditingController(),
  };
  final Map<RivetDimension, FocusNode> _focus = {
    for (final dim in RivetDimension.values) dim: FocusNode(),
  };
  final List<VendorPriceLine> _vendors = <VendorPriceLine>[];

  RivetDefinition? _editing;
  RivetHeadType _headType = RivetHeadType.flat;
  List<NameToken> _format = defaultRivetNameFormat;
  RivetDimension? _focused;
  final Map<RivetDimension, String> _dimUnits = <RivetDimension, String>{
    for (final dim in RivetDimension.values) dim: 'mm',
  };
  bool _saving = false;
  String? _error;
  RivetDefinition? _existing;
  List<NameToken>? _lastFormat;
  bool _formatTouched = false;

  /// The rivet's photo, picked before the rivet exists.
  XFile? _stagedPhoto;
  Uint8List? _stagedBytes;

  @override
  void initState() {
    super.initState();
    _lastFormat = NamingFormatMemory.cached('rivet');
    _fill(widget.rivet);
    NamingFormatMemory.load('rivet').then((loaded) {
      if (!mounted || loaded == null) return;
      setState(() {
        _lastFormat = loaded;
        if (_isNew && !_formatTouched) {
          _format = List.of(loaded);
        }
      });
    });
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
    for (final c in <TextEditingController>[_type, ..._dims.values]) {
      c.addListener(() => setState(() {}));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadVendors();
      // Opened: the cursor in the first field, for the Enter route.
      if (mounted) _chainKey.currentState?.focusFirst();
    });
  }

  void _fill(RivetDefinition? rivet) {
    _editing = rivet;
    if (rivet == null) {
      _format = List.of(_lastFormat ?? defaultRivetNameFormat);
      return;
    }
    _type.text = rivet.rivetType;
    _code.text = rivet.code;
    _headType = rivet.headType;
    _format = List.of(rivet.nameFormat);
    for (final dim in RivetDimension.values) {
      final length = rivet.dimensions[dim];
      _dims[dim]!.text = length?.typedText ?? '';
      _dimUnits[dim] = length?.unit ?? 'mm';
    }
    for (final line in _vendors) {
      line.price.dispose();
    }
    _vendors
      ..clear()
      ..addAll(
        rivet.vendors.map(
          (v) => VendorPriceLine(
            vendorId: v.vendorId,
            price: v.price,
            basis: v.basis,
          ),
        ),
      );
  }

  Future<void> _loadVendors() async {
    final provider = _vendorsProvider;
    if (provider != null && provider.vendors.isEmpty) {
      await provider.refresh();
    }
  }

  VendorsProvider? get _vendorsProvider {
    try {
      return context.read<VendorsProvider>();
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

  EntityPhotosProvider? get _photos {
    try {
      return context.read<EntityPhotosProvider>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _pickPhoto() async {
    final file =
        await (RivetFormDialog.debugPickPhoto?.call() ?? pickRawFormPhoto());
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

  /// The photo picked for a new rivet, onto the rivet just saved. The rivet
  /// is saved either way; a photo that did not go up is said.
  Future<void> _uploadStagedPhoto(RivetDefinition saved) async {
    final file = _stagedPhoto;
    final photos = _photos;
    if (file == null || photos == null) return;
    final error = await photos.upload(PhotoOwner.item, '${saved.itemId}', file);
    if (!mounted) return;
    if (error == null) {
      _dropPhoto();
    } else {
      showAppToast(
        context,
        'Saved ${saved.name}, but its photo did not upload: $error. '
        'Open the rivet to add it again.',
        kind: AppToastKind.error,
      );
    }
  }

  @override
  void dispose() {
    _type.dispose();
    _code.dispose();
    for (final c in _dims.values) {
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

  Map<RivetDimension, String> get _values => {
    for (final dim in RivetDimension.values) dim: _dims[dim]!.text,
  };

  Map<RivetDimension, String> get _drawingValues => {
    for (final dim in RivetDimension.values)
      dim: (() {
        final t = _dims[dim]!.text.trim();
        if (t.isEmpty) return '';
        final u = _dimUnits[dim] ?? 'mm';
        return u == 'mm' ? t : '$t $u';
      })(),
  };

  String get _name => rivetName(
    rivetType: _type.text,
    headType: _headType,
    dimensions: _values,
    dimensionUnits: _dimUnits,
    format: _format,
  );

  bool _sameFormat(List<NameToken> a, List<NameToken> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool get _formatIsDefault => _sameFormat(_format, defaultRivetNameFormat);

  bool get _hasSilver => rivetHasSilverLayer(_type.text);

  /// Picking Copper or Aluminium clears the silver layer: those rivets have none.
  void _pickType(String type) {
    setState(() {
      _type.text = type;
      if (!rivetHasSilverLayer(type)) {
        _dims[RivetDimension.silverLayer]!.clear();
      }
    });
    _toFirstEmpty();
  }

  /// A pick made with the mouse: the cursor to the first box still empty
  /// (boxes it turned on or off are redrawn on the next frame), so Enter
  /// goes on from there rather than from the button clicked.
  void _toFirstEmpty() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _chainKey.currentState?.focusFirstEmpty();
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _error = null;
      _existing = null;
    });
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final repository = context.read<RivetRepository>();
    final input = RivetInput(
      rivetType: _type.text,
      headType: _headType,
      dimensions: _values,
      dimensionUnits: Map.of(_dimUnits),
      code: _code.text,
      nameFormat: _format,
      vendors: _vendors
          .map((line) => line.toPrice())
          .whereType<RivetVendorPrice>()
          .toList(growable: false),
    );
    setState(() => _saving = true);
    try {
      final editing = _editing;
      final targetId = editing?.itemId ?? widget.attachToItemId;
      final saved = targetId == null
          ? await repository.create(input)
          : await repository.update(targetId, input);
      unawaited(NamingFormatMemory.save('rivet', _format));
      _lastFormat = List.of(_format);
      if (!mounted) return;
      _itemsProvider?.applyRawFormSave(saved.itemId, saved.name);
      await _uploadStagedPhoto(saved);
      if (!mounted) return;
      showAppToast(
        context,
        editing == null ? 'Added ${saved.name}' : 'Saved ${saved.name}',
        kind: AppToastKind.success,
      );
      if (widget.onSaved != null) {
        // The host may keep the form open: it now edits the saved rivet, and
        // its button is no longer spinning.
        setState(() {
          _saving = false;
          _editing = saved;
        });
        widget.onSaved!(saved);
      } else {
        Navigator.of(context).pop(saved);
      }
    } on RivetApiException catch (error) {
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
        _error = 'Could not save the rivet: $error';
      });
    }
  }

  /// Enter's route: each box to type in. The unit beside a size keeps what
  /// it shows and is not a stop — a click or Tab reaches it (owner,
  /// 2026-12-18: Enter "is not working" when every size opened a unit list).
  List<String> get _chainFields => <String>[
    for (final dim in RivetDimension.values) 'rivet-${dim.key}-input',
    'rivet-code',
  ];

  /// New: neither a rivet being edited nor an item to give a spec to.

  bool get _isNew => _editing == null && widget.attachToItemId == null;

  void _close() {
    if (widget.onCancel != null) {
      widget.onCancel!();
    } else {
      Navigator.of(context).maybePop();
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
    final drawingPane = _DrawingPane(
      rivetType: _type.text,
      headType: _headType,
      values: _drawingValues,
      focused: _focused,
      name: _name,
      code: _code.text,
      photo: RawFormPhoto(
        keyPrefix: 'rivet',
        noun: 'rivet',
        itemId: _editing?.itemId ?? widget.attachToItemId,
        name: _name,
        stagedBytes: _stagedBytes,
        onPick: _pickPhoto,
        onDrop: _dropPhoto,
      ),
    );
    final fieldsPane = _fields(context);
    final showLastOrder =
        !_isNew &&
        _lastFormat != null &&
        !_sameFormat(_lastFormat!, _format);
    final naming = NamingFormatEditor(
      key: const ValueKey<String>('rivet-naming-format'),
      tokens: _format,
      blocks: rivetNameBlocks,
      labelOf: rivetBlockLabel,
      onChanged: (next) => setState(() {
        _formatTouched = true;
        _format = next;
      }),
      onReset: _formatIsDefault
          ? null
          : () => setState(() {
              _formatTouched = true;
              _format = defaultRivetNameFormat;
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
      keyPrefix: 'rivet',
      noun: 'rivet',
    );
    return Form(
      key: _formKey,
      child: ErpFormScaffold(
        title: _isNew ? 'Add rivet' : 'Edit rivet',
        subtitle: 'Raw Materials › Rivets',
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
              key: const ValueKey<String>('rivet-save'),
              label: _isNew ? 'Add rivet' : 'Save rivet',
              icon: Icons.check_rounded,
              isLoading: _saving,
              onPressed: _saving ? null : _save,
            ),
          ],
        ),
      ),
    );
  }

  Widget _fields(BuildContext context) {
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const _SectionTitle('Rivet Type'),
          FormField<String>(
            key: const ValueKey<String>('rivet-type'),
            validator: (_) =>
                _type.text.trim().isEmpty ? 'Pick the rivet type' : null,
            builder: (field) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SegmentedButton<String>(
                  emptySelectionAllowed: true,
                  segments: <ButtonSegment<String>>[
                    for (final type in rivetTypes)
                      ButtonSegment<String>(
                        value: type,
                        label: Text(
                          type,
                          key: ValueKey<String>('rivet-type-$type'),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                  selected: <String>{
                    for (final type in rivetTypes)
                      if (type.toLowerCase() == _type.text.trim().toLowerCase())
                        type,
                  },
                  onSelectionChanged: (picked) {
                    if (picked.isEmpty) return;
                    _pickType(picked.first);
                    field.didChange(picked.first);
                  },
                ),
                if (field.hasError)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 4),
                    child: Text(
                      field.errorText!,
                      style: TextStyle(
                        fontSize: 13,
                        color: SoftErpTheme.dangerText,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const _SectionTitle('Head Type'),
          SegmentedButton<RivetHeadType>(
            key: const ValueKey<String>('rivet-head-type'),
            segments: <ButtonSegment<RivetHeadType>>[
              for (final type in RivetHeadType.values)
                ButtonSegment<RivetHeadType>(
                  value: type,
                  label: Text(
                    '${type.code} — ${type.label}',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
            selected: <RivetHeadType>{_headType},
            onSelectionChanged: (s) {
              setState(() => _headType = s.first);
              _toFirstEmpty();
            },
          ),
          const SizedBox(height: 18),
          const _SectionTitle('Rivet Code'),
          SizedBox(
            width: 280,
            child: TextFormField(
              key: const ValueKey<String>('rivet-code'),
              controller: _code,
              textInputAction: TextInputAction.next,
              style: const TextStyle(fontSize: 15),
              decoration: const InputDecoration(hintText: 'Your code for it'),
            ),
          ),
          const SizedBox(height: 22),
          const _SectionTitle('Dimensions (mm)'),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 520 ? 2 : 1;
              final width =
                  (constraints.maxWidth - (columns - 1) * 16) / columns;
              return Wrap(
                spacing: 16,
                runSpacing: 14,
                children: <Widget>[
                  for (final dim in RivetDimension.values)
                    SizedBox(width: width, child: _dimensionField(dim)),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _dimensionField(RivetDimension dim) {
    final isSilver = dim == RivetDimension.silverLayer;
    final isHeadLength = dim == RivetDimension.headLength;
    final enabled =
        (!isSilver || _hasSilver) &&
        (!isHeadLength || rivetHasHeadLength(_headType));
    final why = isSilver
        ? 'Only a bimetal rivet has a silver layer.'
        : 'Only a flat head has a Head Length.';
    final unit = _dimUnits[dim] ?? 'mm';
    final field = FormField<String>(
      key: ValueKey<String>('rivet-${dim.key}-form'),
      initialValue: _dims[dim]!.text,
      validator: (_) {
        if (!enabled) return null;
        final text = _dims[dim]!.text.trim();
        if (text.isEmpty) {
          // A bimetal rivet's silver layer is needed; Head Length may wait.
          return dim.required || isSilver ? '${dim.label} is needed' : null;
        }
        return validateLengthText(text, _dimUnits[dim] ?? 'mm');
      },
      builder: (state) => Focus(
        key: ValueKey<String>('rivet-${dim.key}'),
        focusNode: _focus[dim],
        child: LengthUnitField(
          fieldKey: ValueKey<String>('rivet-${dim.key}-input'),
          unitKey: ValueKey<String>('rivet-${dim.key}-unit'),
          controller: _dims[dim]!,
          label: dim.label,
          unitSymbol: unit,
          enabled: enabled,
          errorText: state.errorText,
          helperText: enabled
              ? (isHeadLength ? 'How tall the head is' : null)
              : (isSilver ? 'Only a bimetal rivet has one' : 'Flat head only'),
          onChanged: () {
            state.didChange(_dims[dim]!.text);
          },
          onUnitChanged: (nextUnit) {
            setState(() => _dimUnits[dim] = nextUnit);
            state.didChange(_dims[dim]!.text);
          },
        ),
      ),
    );
    // Drawn disabled with the reason, never hidden.
    return enabled ? field : Tooltip(message: why, child: field);
  }
}

/// The drawing, and under it the name the rivet will be saved as.
class _DrawingPane extends StatelessWidget {
  const _DrawingPane({
    required this.rivetType,
    required this.headType,
    required this.values,
    required this.focused,
    required this.name,
    required this.code,
    required this.photo,
  });

  final String rivetType;
  final RivetHeadType headType;
  final Map<RivetDimension, String> values;
  final RivetDimension? focused;
  final String name;
  final String code;

  /// Beside the name: the rivet's photo.
  final Widget photo;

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
          RivetDrawing(
            rivetType: rivetType,
            headType: headType,
            values: values,
            focused: focused,
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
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
                      key: const ValueKey<String>('rivet-name-preview'),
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
              ),
              const SizedBox(width: 14),
              photo,
            ],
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
              key: const ValueKey<String>('rivet-open-existing'),
              onPressed: onOpenExisting,
              child: const Text(
                'Open that rivet',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
    );
  }
}
