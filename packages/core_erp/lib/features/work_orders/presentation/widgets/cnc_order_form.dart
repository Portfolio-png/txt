import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/utils/typed_date.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/enter_chain_scope.dart';
import '../../../../core/widgets/erp_form_dialog.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../clients/domain/client_definition.dart';
import '../../../clients/domain/client_inputs.dart';
import '../../../clients/presentation/providers/clients_provider.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_order_part_panel.dart';
import 'order_files_panel.dart';

/// "New Order", one column after another (owner, 2026-12-15): whose order it
/// is and for when; Next, and the window widens for its parts, with the files
/// the customer sent beside them. Files are not needed: "let's say they don't
/// have a 3D file for it, then what? After all, we are a management software."
/// The files are a third column, opened by Upload Files at the top, as Upload
/// PO opens its panel on the other New Order. A 3D file still starts a part.
class CncOrderForm extends StatefulWidget {
  const CncOrderForm({super.key, required this.setup});

  final CncOrderSetup setup;

  static Future<void> open(BuildContext context, CncOrderSetup setup) =>
      showDialog<void>(
        context: context,
        // A click beside the window must not lose an order half written.
        barrierDismissible: false,
        builder: (_) => Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: CncOrderForm(setup: setup),
        ),
      );

  @override
  State<CncOrderForm> createState() => _CncOrderFormState();
}

enum _Column { order, parts }

class _CncOrderFormState extends State<CncOrderForm> {
  /// As the global search opens (global_search_overlay.dart).
  static const Duration _opening = Duration(milliseconds: 400);
  static const Curve _curve = Curves.easeOutCubic;

  final GlobalKey<EnterChainScopeState> _orderChain = GlobalKey();
  final GlobalKey<FormState> _orderForm = GlobalKey();
  final GlobalKey<FormState> _partsForm = GlobalKey();
  final GlobalKey<OrderFilesPanelState> _files = GlobalKey();
  final GlobalKey<CncOrderPartPanelState> _parts = GlobalKey();
  final ScrollController _across = ScrollController();

  final CncOrderDraft _draft = CncOrderDraft();
  final TextEditingController _orderDate = TextEditingController(
    text: formatDay(DateTime.now()),
  );
  final TextEditingController _poNumber = TextEditingController();
  final TextEditingController _completion = TextEditingController();
  final TextEditingController _orderCode = TextEditingController();
  int? _clientId;

  _Column _last = _Column.order;

  /// The files column is open (Upload Files).
  bool _uploading = false;

  /// Enter was pressed past the last field: once more creates the order.
  bool _enterCreates = false;

  /// What is being saved, or null.
  bool? _savingDraft;

  @override
  void initState() {
    super.initState();
    _draft.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _orderChain.currentState?.focusFirst();
    });
  }

  @override
  void dispose() {
    _draft.removeListener(_changed);
    _draft.dispose();
    _across.dispose();
    for (final field in [_orderDate, _poNumber, _completion, _orderCode]) {
      field.dispose();
    }
    super.dispose();
  }

  /// Parts that came from a file, last counted.
  int _fromFiles = 0;

  /// A 3D file dropped in is a part: the cursor goes to what it still needs.
  void _changed() {
    if (!mounted) return;
    final fromFiles = _draft.parts.where((part) => part.file != null).length;
    final came = fromFiles > _fromFiles;
    _fromFiles = fromFiles;
    setState(() {});
    if (came && _last == _Column.parts) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _parts.currentState?.focusMissing();
      });
    }
  }

  // --- from column to column ----------------------------------------------

  void _open(_Column column, VoidCallback then) {
    setState(() => _last = column);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      then();
      // Where the window cannot be as wide as its columns, the first one goes
      // out at the left as the new one comes.
      final most = MediaQuery.sizeOf(context).width - 32;
      final over = _widths(most).fold<double>(0, (sum, w) => sum + w) - most;
      if (over > 0 && _across.hasClients) {
        _across.animateTo(over, duration: _opening, curve: _curve);
      }
    });
  }

  void _toggleUpload() {
    if (_uploading) return setState(() => _uploading = false);
    _uploading = true;
    _open(_Column.parts, () => _files.currentState?.focusFirst());
  }

  void _openParts() {
    _last = _Column.parts;
    _draft.startParts();
    _open(_Column.parts, () => _parts.currentState?.focusMissing());
  }

  void _next() {
    switch (_last) {
      case _Column.order:
        if (!_orderForm.currentState!.validate()) return _focusWrong();
        _openParts();
      case _Column.parts:
        unawaited(_save(asDraft: false));
    }
  }

  void _focusWrong() {
    // The first two are the only ones that must be filled in; a wrong date
    // is marked where it stands.
    if (_dayError(_orderDate.text, required: true) != null) {
      _orderChain.currentState?.focusFirst();
    }
  }

  // --- saving --------------------------------------------------------------

  DateTime get _from =>
      parseTypedDay(_orderDate.text, from: DateTime.now()) ?? DateTime.now();

  String? _dayError(String? typed, {bool required = false}) {
    final text = (typed ?? '').trim();
    if (text.isEmpty) return required ? 'When was it ordered?' : null;
    return parseTypedDay(text, from: _from) == null
        ? 'A date like 25-12-2026, or 14d'
        : null;
  }

  void _say(String what) =>
      showAppToast(context, what, kind: AppToastKind.error);

  Future<void> _save({required bool asDraft}) async {
    if (_savingDraft != null) return;
    final orderFine = _orderForm.currentState!.validate();
    final partsFine = _partsForm.currentState!.validate();
    if (!orderFine || !partsFine) {
      if (orderFine) _parts.currentState?.focusMissing();
      return;
    }
    if (_draft.busy) return _say('Wait for the files to finish storing.');
    final missing = _draft.missing;
    if (missing.isNotEmpty) return _say('Add ${missing.join(' and ')} first.');

    setState(() => _savingDraft = asDraft);
    try {
      // A pipeline still being written is kept first, and is this order's.
      final kept = await _draft.keepWritten(widget.setup.pipelines);
      if (!mounted) return;
      if (!kept) {
        return _say(
          _draft.writing?.error ?? 'The pipeline could not be saved.',
        );
      }
      String? iso(String typed) =>
          parseTypedDay(typed, from: _from)?.toIso8601String().substring(0, 10);
      final parts = _draft.intakeParts;
      final jobs = context.read<WorkOrdersProvider>();
      final made = await jobs.intakeOrder(
        WorkOrderIntake(
          clientId: _clientId!,
          quantity: parts.first.quantity,
          poNumber: _poNumber.text,
          orderNo: _orderCode.text,
          draft: asDraft,
          startDate: iso(_orderDate.text),
          endDate: iso(_completion.text),
          parts: parts,
          files: [for (final file in _draft.files) file.toRecord()],
          pipeline: _draft.pipeline,
          skipStageIds: _draft.skipStageIds,
          stagePlaces: _draft.stagePlaces,
          pipelineFromJob: _draft.likeOrder?.jobId,
        ),
      );
      if (!mounted) return;
      if (made == null) {
        return _say(jobs.errorMessage ?? 'The order could not be saved.');
      }
      final what = asDraft ? 'draft saved' : 'order created';
      showAppToast(
        context,
        [
          parts.length == 1
              ? '${made.orderNo}: $what.'
              : '${made.orderNo}: $what with ${parts.length} parts.',
          if (made.currentStage case final stage?) 'It is at ${stage.name}.',
        ].join(' '),
        kind: AppToastKind.success,
      );
      Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _savingDraft = null);
    }
  }

  // --- build ---------------------------------------------------------------

  static const double _orderWidth = 420;

  /// How wide each column open now is, in a window at most [most] wide. The
  /// first never changes; the others share what is left of it.
  List<double> _widths(double most) {
    if (_last == _Column.order) return [math.min(_orderWidth, most)];
    final left = most - _orderWidth;
    if (!_uploading) return [_orderWidth, left.clamp(400.0, 560.0)];
    final parts = (left * 0.45).clamp(400.0, 520.0);
    return [_orderWidth, (left - parts).clamp(460.0, 640.0), parts];
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final widths = _widths(screen.width - 32);
    final width = math.min(
      widths.fold<double>(0, (sum, w) => sum + w),
      screen.width - 32,
    );
    final height = math.min(
      _last == _Column.order ? 676.0 : 873.0,
      screen.height - 40,
    );
    final saving = _savingDraft != null;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        for (final enter in const [
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.numpadEnter,
        ]) ...{
          SingleActivator(enter, control: true): _next,
          SingleActivator(enter, meta: true): _next,
        },
      },
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: AnimatedContainer(
          key: const ValueKey<String>('cnc_order_form'),
          duration: _opening,
          curve: _curve,
          width: width,
          height: height,
          child: ErpFormScaffold(
            title: 'Create New Order',
            bodyScrollable: false,
            headerActions: _UploadButton(
              open: _uploading,
              files: _draft.files.length,
              onTap: _last == _Column.order ? null : _toggleUpload,
            ),
            bodyPadding: EdgeInsets.zero,
            body: SizedBox.expand(
              child: SingleChildScrollView(
                controller: _across,
                scrollDirection: Axis.horizontal,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _column(widths[0], _order(), first: true),
                    // The parts stand second, before the files they come from
                    // (owner, 2026-12-15: "switch the second column to the third").
                    if (widths.length > 1)
                      _column(
                        widths.last,
                        Form(
                          key: _partsForm,
                          child: CncOrderPartPanel(
                            key: _parts,
                            setup: widget.setup,
                            draft: _draft,
                            onEnd: () {
                              if (_enterCreates) return _next();
                              setState(() => _enterCreates = true);
                              _parts.currentState?.hold();
                            },
                            onHoldChanged: (holding) {
                              if (!holding && _enterCreates) {
                                setState(() => _enterCreates = false);
                              }
                            },
                          ),
                        ),
                      ),
                    if (widths.length > 2)
                      _column(
                        widths[1],
                        OrderFilesPanel(
                          key: _files,
                          uploadFile: widget.setup.uploadFile,
                          pickFiles: widget.setup.pickFiles,
                          draft: _draft,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            footer: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 8,
              children: [
                if (_enterCreates)
                  Text(
                    'Enter again creates',
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                AppButton(
                  key: const ValueKey<String>('cnc_order_cancel'),
                  label: 'Cancel',
                  variant: AppButtonVariant.secondary,
                  onPressed: saving ? null : () => Navigator.of(context).pop(),
                ),
                if (_last == _Column.parts) ...[
                  AppButton(
                    key: const ValueKey<String>('orders-editor-save-draft'),
                    label: 'Save Draft',
                    variant: AppButtonVariant.secondary,
                    isLoading: _savingDraft == true,
                    onPressed: saving ? null : () => _save(asDraft: true),
                  ),
                  AppButton(
                    key: const ValueKey<String>('orders-editor-create-order'),
                    label: 'Create Order',
                    isLoading: _savingDraft == false,
                    onPressed: saving ? null : _next,
                  ),
                ] else
                  AppButton(
                    key: const ValueKey<String>('cnc_order_next'),
                    label: 'Next',
                    onPressed: _draft.busy ? null : _next,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _column(double width, Widget child, {bool first = false}) =>
      AnimatedContainer(
        duration: _opening,
        curve: _curve,
        width: width,
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
        decoration: BoxDecoration(
          border: first
              ? null
              : Border(left: BorderSide(color: SoftErpTheme.border)),
        ),
        child: child,
      );

  // --- the first column ----------------------------------------------------

  static const List<String> _orderFields = <String>[
    'orders-editor-start-date-field',
    'orders-editor-client-field',
    'orders-editor-po-number-field',
    'orders-editor-end-date-field',
    'orders-editor-order-no-field',
  ];

  Widget _order() => Form(
    key: _orderForm,
    child: EnterChainScope(
      key: _orderChain,
      fieldKeys: () => _orderFields,
      // Once the next column is open it is gone to, not opened again.
      onEnd: () => switch (_last) {
        _Column.order => _next(),
        _Column.parts => _parts.currentState?.focusMissing(),
      },
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _DayField(
              name: 'orders-editor-start-date-field',
              label: 'Order Date',
              controller: _orderDate,
              from: DateTime.now,
              validator: (typed) => _dayError(typed, required: true),
            ),
            const SizedBox(height: 22),
            LabelledField(label: 'Client Name', child: _client()),
            const SizedBox(height: 22),
            _text(
              'orders-editor-po-number-field',
              'PO Number',
              _poNumber,
              'Optional',
            ),
            const SizedBox(height: 22),
            _DayField(
              name: 'orders-editor-end-date-field',
              label: 'Completion Date',
              hint: 'Optional',
              controller: _completion,
              from: () => _from,
              validator: _dayError,
            ),
            const SizedBox(height: 22),
            _text(
              'orders-editor-order-no-field',
              'Order Code',
              _orderCode,
              'Automatic',
            ),
          ],
        ),
      ),
    ),
  );

  Widget _text(
    String name,
    String label,
    TextEditingController controller,
    String hint,
  ) => LabelledField(
    label: label,
    child: TextFormField(
      key: ValueKey<String>(name),
      controller: controller,
      style: const TextStyle(fontSize: 16),
      decoration: labelledFieldDecoration(hintText: hint),
      onEditingComplete: () {},
    ),
  );

  Widget _client() {
    final clients = [
      for (final one in context.watch<ClientsProvider>().clients)
        if (!one.isArchived) one,
    ];
    return SearchableSelectField<int>(
      key: const ValueKey<String>('orders-editor-client-field'),
      tapTargetKey: const ValueKey<String>('orders-editor-client-field'),
      value: _clientId,
      decoration: labelledFieldDecoration(hintText: 'Select'),
      dialogTitle: 'Client',
      searchHintText: 'Search client',
      options: [
        for (final one in clients)
          SearchableSelectOption<int>(value: one.id, label: one.displayLabel),
      ],
      createOptionLabelBuilder: (name) => 'New client "$name"',
      onCreateOption: _newClient,
      onChanged: (id) => setState(() => _clientId = id),
      validator: (id) => id == null ? 'Whose order is it?' : null,
    );
  }

  /// A client is a name here; the rest of it is written in Clients, and not in
  /// a window over this one.
  Future<SearchableSelectOption<int>?> _newClient(String name) async {
    final clients = context.read<ClientsProvider>();
    final ClientDefinition? made = await clients.createClient(
      CreateClientInput(name: name.trim()),
    );
    if (!mounted) return null;
    if (made == null) {
      _say(clients.errorMessage ?? '$name could not be added.');
      return null;
    }
    return SearchableSelectOption<int>(
      value: made.id,
      label: made.displayLabel,
    );
  }
}

/// A date that is typed, or picked from the calendar at its end.
class _DayField extends StatelessWidget {
  const _DayField({
    required this.name,
    required this.label,
    required this.controller,
    required this.from,
    required this.validator,
    this.hint,
  });

  final String name;
  final String label;
  final String? hint;
  final TextEditingController controller;

  /// What "14d" is counted from, and where the calendar opens.
  final DateTime Function() from;
  final FormFieldValidator<String> validator;

  /// Written out in full once it is left.
  void _tidy(bool focused) {
    if (focused) return;
    final day = parseTypedDay(controller.text, from: from());
    if (day != null) controller.text = formatDay(day);
  }

  Future<void> _pick(BuildContext context) async {
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      initialDate: parseTypedDay(controller.text, from: from()) ?? from(),
    );
    if (picked != null) controller.text = formatDay(picked);
  }

  @override
  Widget build(BuildContext context) => LabelledField(
    label: label,
    child: Focus(
      skipTraversal: true,
      canRequestFocus: false,
      onFocusChange: _tidy,
      child: TextFormField(
        key: ValueKey<String>(name),
        controller: controller,
        style: const TextStyle(fontSize: 16),
        decoration: labelledFieldDecoration(
          hintText: hint,
          suffixIcon: Icons.calendar_today_outlined,
          onSuffixTap: () => _pick(context),
        ),
        autovalidateMode: AutovalidateMode.onUnfocus,
        validator: validator,
        onEditingComplete: () {},
      ),
    ),
  );
}

/// Opens the files column, and closes it again; the files stay. Drawn as
/// Upload PO is on the other New Order.
class _UploadButton extends StatelessWidget {
  const _UploadButton({
    required this.open,
    required this.files,
    required this.onTap,
  });

  final bool open;
  final int files;

  /// Null until the order is filled in.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ink = onTap == null
        ? SoftErpTheme.textSecondary
        : open
        ? SoftErpTheme.accentDarkInk
        : SoftErpTheme.textPrimary;
    return Tooltip(
      message: onTap == null
          ? 'Fill in the order first'
          : open
          ? 'Put the files away; they stay with the order'
          : 'The customer\'s files: 3D, drawings, programs',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey<String>('cnc_order_upload'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: open
                  ? SoftErpTheme.adaptFill(const Color(0xFFF1EDFF))
                  : SoftErpTheme.adaptFill(const Color(0xFFFDFDFF)),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: open
                    ? SoftErpTheme.adapt(const Color(0xFFD7CCFF))
                    : SoftErpTheme.border,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(CupertinoIcons.cloud_upload, size: 19, color: ink),
                const SizedBox(width: 8),
                Text(
                  // Put away, it says how many there are.
                  open || files == 0 ? 'Upload Files' : 'Files · $files',
                  style: TextStyle(
                    color: ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
