import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:mime/mime.dart';
import 'package:provider/provider.dart';

import '../../../../core/media/cad_3d_viewer.dart';
import '../../../../core/media/cad_model.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../clients/domain/client_definition.dart';
import '../../../clients/presentation/providers/clients_provider.dart';
import '../../domain/quote_models.dart';
import '../providers/quotes_provider.dart';

const List<String> _kCadExtensions = <String>[
  'stl',
  'obj',
  '3mf',
  'dxf',
  'step',
  'stp',
  'x_t',
  'x_b',
  'xmt_txt',
  'xmt_bin',
  'iges',
  'igs',
  'glb',
  'gltf',
];

const List<String> _kMaterialPresets = <String>[
  'Al 6061-T6',
  'MS / EN8',
  'SS 304',
  'SS 316',
  'Brass',
  'Delrin / POM',
  'EN19',
];

class QuotesScreen extends StatefulWidget {
  const QuotesScreen({
    super.key,
    this.machines = const <QuoteMachineOption>[],
    this.onOrderCreated,
    this.openOrdersNavigation,
  });

  final List<QuoteMachineOption> machines;
  final VoidCallback? onOrderCreated;
  final VoidCallback? openOrdersNavigation;

  @override
  State<QuotesScreen> createState() => _QuotesScreenState();
}

class _QuotesScreenState extends State<QuotesScreen> {
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _notesController = TextEditingController();
  String _statusFilter = '';

  int? _editingId;
  bool _creatingNew = false;
  int? _clientId;
  QuoteStatus _status = QuoteStatus.draft;
  List<QuoteLine> _lines = const <QuoteLine>[];

  final Map<String, CadModel> _parsedModels = <String, CadModel>{};
  final Set<String> _loadingKeys = <String>{};
  int? _inspectedLineIndex;
  bool _isUploading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final quotesProvider = context.read<QuotesProvider>();
      final clientsProvider = context.read<ClientsProvider>();
      unawaited(quotesProvider.loadQuotes());
      if (clientsProvider.clients.isEmpty && !clientsProvider.isLoading) {
        unawaited(clientsProvider.initialize());
      }
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  void _startNewQuote() {
    final clients = context.read<ClientsProvider>().clients.where((c) => !c.isArchived);
    setState(() {
      _creatingNew = true;
      _editingId = null;
      _clientId = clients.isNotEmpty ? clients.first.id : null;
      _status = QuoteStatus.draft;
      _notesController.text = '';
      _lines = <QuoteLine>[
        _defaultLine(seq: 1),
      ];
      _inspectedLineIndex = 0;
    });
  }

  void _selectQuote(QuoteRecord quote) {
    setState(() {
      _creatingNew = false;
      _editingId = quote.id;
      _clientId = quote.clientId;
      _status = quote.status;
      _notesController.text = quote.notes;
      _lines = quote.lines.isNotEmpty
          ? quote.lines
          : <QuoteLine>[_defaultLine(seq: 1)];
      _inspectedLineIndex = 0;
    });
    for (final line in _lines) {
      if (line.cadFileKey.isNotEmpty && !_parsedModels.containsKey(line.cadFileKey)) {
        unawaited(_loadModelBytes(line));
      }
    }
  }

  QuoteLine _defaultLine({
    int seq = 1,
    String title = 'CNC Part',
    String cadFileKey = '',
    String cadFileName = '',
    String cadFormat = '',
    Map<String, dynamic> cadBounds = const <String, dynamic>{},
  }) {
    final defaultMachine = widget.machines.isNotEmpty ? widget.machines.first : null;
    return QuoteLine(
      seq: seq,
      title: title,
      cadFileKey: cadFileKey,
      cadFileName: cadFileName,
      cadFormat: cadFormat,
      cadBounds: cadBounds,
      materialName: _kMaterialPresets.first,
      machineId: defaultMachine?.id,
      machineName: defaultMachine?.name ?? '',
      routeSteps: <QuoteRouteStep>[
        QuoteRouteStep(
          seq: 1,
          stageName: 'CNC Machining',
          machineId: defaultMachine?.id,
          machineName: defaultMachine?.name ?? '',
          estimatedMinutes: 30,
        ),
        const QuoteRouteStep(
          seq: 2,
          stageName: 'Deburr & QC',
          estimatedMinutes: 10,
        ),
      ],
      estimatedMinutes: 40,
      quantity: 1,
      unitPrice: 0,
      setupFee: 0,
    );
  }

  Future<void> _loadModelBytes(QuoteLine line) async {
    final key = line.cadFileKey.trim();
    if (key.isEmpty || _loadingKeys.contains(key)) return;
    setState(() => _loadingKeys.add(key));
    try {
      final bytes = await context.read<QuotesProvider>().fetchCadBytes(
        objectKey: key,
      );
      if (bytes == null || bytes.isEmpty || !mounted) return;
      final parsed = CadModel.parse(
        bytes,
        fileName: line.cadFileName.isNotEmpty ? line.cadFileName : key,
      );
      setState(() => _parsedModels[key] = parsed);
    } catch (_) {
      // Missing/offline bytes keep metadata intact without crashing the card.
    } finally {
      if (mounted) setState(() => _loadingKeys.remove(key));
    }
  }

  Future<void> _pickCadFiles({int? replaceIndex}) async {
    if (_isUploading) return;
    final files = await openFiles(
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(label: '3D CAD / Drawing', extensions: _kCadExtensions),
      ],
    );
    if (files.isEmpty || !mounted) return;

    setState(() => _isUploading = true);
    final provider = context.read<QuotesProvider>();
    try {
      for (final file in files) {
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        final fileName = file.name;
        final model = CadModel.parse(bytes, fileName: fileName);
        final contentType =
            lookupMimeType(fileName) ?? 'application/octet-stream';
        final key = await provider.uploadCadFile(
          bytes: bytes,
          fileName: fileName,
          contentType: contentType,
        );
        final baseTitle = fileName.replaceFirst(RegExp(r'\.[^.]+$'), '').trim();
        final boundsJson = model.bounds?.toJson() ?? const <String, dynamic>{};

        if (!mounted) return;
        setState(() {
          _parsedModels[key] = model;
          if (replaceIndex != null &&
              replaceIndex >= 0 &&
              replaceIndex < _lines.length &&
              files.length == 1) {
            final current = _lines[replaceIndex];
            _lines = <QuoteLine>[
              for (var i = 0; i < _lines.length; i++)
                if (i == replaceIndex)
                  current.copyWith(
                    title: current.title.isEmpty || current.title == 'CNC Part'
                        ? baseTitle
                        : current.title,
                    cadFileKey: key,
                    cadFileName: fileName,
                    cadFormat: model.format,
                    cadBounds: boundsJson,
                  )
                else
                  _lines[i],
            ];
            _inspectedLineIndex = replaceIndex;
          } else {
            final next = _defaultLine(
              seq: _lines.length + 1,
              title: baseTitle.isEmpty ? 'CNC Part' : baseTitle,
              cadFileKey: key,
              cadFileName: fileName,
              cadFormat: model.format,
              cadBounds: boundsJson,
            );
            // Replace initial blank placeholder line if untouched.
            if (_lines.length == 1 &&
                _lines.first.cadFileKey.isEmpty &&
                _lines.first.title == 'CNC Part' &&
                _lines.first.unitPrice == 0) {
              _lines = <QuoteLine>[next.copyWith(seq: 1)];
              _inspectedLineIndex = 0;
            } else {
              _lines = <QuoteLine>[..._lines, next];
              _inspectedLineIndex = _lines.length - 1;
            }
          }
        });
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          SnackBar(content: Text('Could not attach CAD file: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<void> _saveQuote() async {
    final client = context
        .read<ClientsProvider>()
        .clients
        .where((c) => c.id == _clientId)
        .firstOrNull;
    if (client == null) {
      showAppSnack(const SnackBar(content: Text('Select a customer first.')));
      return;
    }
    if (_lines.isEmpty || _lines.every((l) => l.title.trim().isEmpty)) {
      showAppSnack(const SnackBar(content: Text('Add at least one part line.')));
      return;
    }
    final sanitizedLines = _lines
        .asMap()
        .entries
        .map(
          (e) => e.value.copyWith(
            seq: e.key + 1,
            title: e.value.title.trim().isEmpty
                ? 'CNC Part ${e.key + 1}'
                : e.value.title.trim(),
          ),
        )
        .toList(growable: false);

    final input = QuoteSaveInput(
      clientId: client.id,
      clientName: client.name,
      status: _status,
      notes: _notesController.text.trim(),
      lines: sanitizedLines,
    );

    final provider = context.read<QuotesProvider>();
    final saved = _creatingNew || _editingId == null
        ? await provider.createQuote(input)
        : await provider.updateQuote(_editingId!, input);

    if (!mounted) return;
    if (saved == null) {
      showAppSnack(
        SnackBar(content: Text(provider.errorMessage ?? 'Could not save quote.')),
      );
      return;
    }
    _selectQuote(saved);
    showAppSnack(SnackBar(content: Text('Saved ${saved.quoteNo}.')));
  }

  Future<void> _changeStatus(QuoteRecord quote, QuoteStatus next) async {
    final provider = context.read<QuotesProvider>();
    final updated = await provider.updateStatus(quote.id, next);
    if (!mounted) return;
    if (updated == null) {
      showAppSnack(
        SnackBar(content: Text(provider.errorMessage ?? 'Could not update status.')),
      );
      return;
    }
    _selectQuote(updated);
  }

  Future<void> _convertQuoteToOrder(QuoteRecord quote) async {
    final poController = TextEditingController();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Convert ${quote.quoteNo} to Order'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Creates ${quote.lines.length} CNC part item(s), saves the static '
                '1–2 step route on each part, and places canonical production order(s) '
                'for ${quote.clientName}.',
                style: TextStyle(color: SoftErpTheme.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: poController,
                decoration: const InputDecoration(
                  labelText: 'Customer PO Number (optional)',
                  hintText: 'e.g. PO-2026-441',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Create Order'),
          ),
        ],
      ),
    );
    final poNumber = poController.text.trim();
    poController.dispose();
    if (confirm != true || !mounted) return;

    final provider = context.read<QuotesProvider>();
    final result = await provider.convertToOrder(
      quote.id,
      poNumber: poNumber.isEmpty ? null : poNumber,
    );
    if (!mounted) return;
    if (result == null) {
      showAppSnack(
        SnackBar(content: Text(provider.errorMessage ?? 'Conversion failed.')),
      );
      return;
    }
    _selectQuote(result.quote);
    widget.onOrderCreated?.call();
    showAppSnack(
      SnackBar(
        content: Text(
          result.alreadyConverted
              ? 'Already converted (${result.orderNos.join(', ')}).'
              : 'Created order ${result.orderNos.join(', ')}.',
        ),
        action: widget.openOrdersNavigation == null
            ? null
            : SnackBarAction(
                label: 'View Orders',
                onPressed: widget.openOrdersNavigation!,
              ),
      ),
    );
  }

  Future<void> _deleteQuote(QuoteRecord quote) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${quote.quoteNo}?'),
        content: const Text('This removes the quote permanently.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final deleted = await context.read<QuotesProvider>().deleteQuote(quote.id);
    if (!mounted) return;
    if (deleted) {
      setState(() {
        _editingId = null;
        _creatingNew = false;
        _lines = const <QuoteLine>[];
      });
      showAppSnack(SnackBar(content: Text('Deleted ${quote.quoteNo}.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final quotesProvider = context.watch<QuotesProvider>();
    final clientsProvider = context.watch<ClientsProvider>();
    final needle = _searchController.text.trim().toLowerCase();
    final filtered = quotesProvider.quotes.where((q) {
      if (_statusFilter.isNotEmpty && q.status.apiValue != _statusFilter) {
        return false;
      }
      if (needle.isNotEmpty) {
        return q.quoteNo.toLowerCase().contains(needle) ||
            q.clientName.toLowerCase().contains(needle) ||
            q.lines.any(
              (l) =>
                  l.title.toLowerCase().contains(needle) ||
                  l.cadFileName.toLowerCase().contains(needle),
            );
      }
      return true;
    }).toList(growable: false);

    final selectedQuote = !_creatingNew && _editingId != null
        ? quotesProvider.quotes.where((q) => q.id == _editingId).firstOrNull
        : null;

    final wide = MediaQuery.of(context).size.width >= 960;
    final listPane = _QuoteListPane(
      quotes: filtered,
      isLoading: quotesProvider.isLoading,
      selectedId: _creatingNew ? null : _editingId,
      searchController: _searchController,
      statusFilter: _statusFilter,
      onSearchChanged: (_) => setState(() {}),
      onStatusFilterChanged: (value) => setState(() => _statusFilter = value),
      onNewQuote: _startNewQuote,
      onSelect: _selectQuote,
    );

    final detailPane = _creatingNew || selectedQuote != null
        ? _buildEditorPane(
            selectedQuote: selectedQuote,
            clients: clientsProvider.clients.where((c) => !c.isArchived).toList(),
            isSaving: quotesProvider.isSaving,
          )
        : _EmptyQuoteWorkspace(onNewQuote: _startNewQuote, onDropCad: _startWithCad);

    return Scaffold(
      backgroundColor: SoftErpTheme.canvas,
      body: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 340, child: listPane),
                VerticalDivider(width: 1, color: SoftErpTheme.border),
                Expanded(child: detailPane),
              ],
            )
          : (_creatingNew || selectedQuote != null)
              ? Column(
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() {
                          _creatingNew = false;
                          _editingId = null;
                        }),
                        icon: const Icon(Icons.arrow_back_rounded, size: 18),
                        label: const Text('All Quotes'),
                      ),
                    ),
                    Expanded(child: detailPane),
                  ],
                )
              : listPane,
    );
  }

  Future<void> _startWithCad() async {
    _startNewQuote();
    await _pickCadFiles();
  }

  Widget _buildEditorPane({
    required QuoteRecord? selectedQuote,
    required List<ClientDefinition> clients,
    required bool isSaving,
  }) {
    final isLocked = selectedQuote?.isConverted == true;
    final activeIndex = (_inspectedLineIndex != null &&
            _inspectedLineIndex! >= 0 &&
            _inspectedLineIndex! < _lines.length)
        ? _inspectedLineIndex!
        : (_lines.isNotEmpty ? 0 : -1);
    final activeLine = activeIndex >= 0 ? _lines[activeIndex] : null;
    final activeModel = activeLine != null && activeLine.cadFileKey.isNotEmpty
        ? _parsedModels[activeLine.cadFileKey]
        : null;
    final isModelLoading = activeLine != null &&
        activeLine.cadFileKey.isNotEmpty &&
        _loadingKeys.contains(activeLine.cadFileKey);

    final grandTotal = _lines.fold<double>(0, (s, l) => s + l.computedTotal);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 10,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    selectedQuote?.quoteNo ?? 'New CNC Quote',
                    style: TextStyle(
                      color: SoftErpTheme.textPrimary,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 10),
                  _QuoteStatusBadge(status: _status),
                  if (selectedQuote?.convertedOrderNo != null) ...[
                    const SizedBox(width: 8),
                    ActionChip(
                      avatar: const Icon(Icons.receipt_long_outlined, size: 16),
                      label: Text('Order ${selectedQuote!.convertedOrderNo!}'),
                      onPressed: widget.openOrdersNavigation,
                    ),
                  ],
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!isLocked) ...[
                    AppButton(
                      label: _isUploading ? 'Attaching CAD…' : 'Drop / Pick 3D File',
                      icon: Icons.upload_file_outlined,
                      variant: AppButtonVariant.secondary,
                      dense: true,
                      isLoading: _isUploading,
                      onPressed: () => _pickCadFiles(),
                    ),
                    AppButton(
                      label: 'Save Quote',
                      icon: Icons.save_outlined,
                      dense: true,
                      isLoading: isSaving,
                      onPressed: _saveQuote,
                    ),
                  ],
                  if (selectedQuote != null && !isLocked) ...[
                    if (selectedQuote.status == QuoteStatus.draft)
                      OutlinedButton.icon(
                        onPressed: isSaving
                            ? null
                            : () => _changeStatus(selectedQuote, QuoteStatus.sent),
                        icon: const Icon(Icons.send_outlined, size: 16),
                        label: const Text('Mark Sent'),
                      ),
                    if (selectedQuote.status != QuoteStatus.approved)
                      OutlinedButton.icon(
                        onPressed: isSaving
                            ? null
                            : () => _changeStatus(selectedQuote, QuoteStatus.approved),
                        icon: const Icon(Icons.verified_outlined, size: 16),
                        label: const Text('Approve'),
                      ),
                    FilledButton.icon(
                      onPressed: isSaving
                          ? null
                          : () => _convertQuoteToOrder(selectedQuote),
                      icon: const Icon(Icons.precision_manufacturing_outlined, size: 16),
                      label: const Text('Convert to Order'),
                    ),
                    IconButton(
                      tooltip: 'Delete quote',
                      onPressed: isSaving ? null : () => _deleteQuote(selectedQuote),
                      icon: Icon(Icons.delete_outline, color: SoftErpTheme.dangerText),
                    ),
                  ],
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Customer & notes bar
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: SoftErpTheme.cardSurface,
              borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
              border: Border.all(color: SoftErpTheme.border),
            ),
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: 280,
                  child: DropdownButtonFormField<int>(
                    isExpanded: true,
                    initialValue: clients.any((c) => c.id == _clientId) ? _clientId : null,
                    decoration: const InputDecoration(
                      labelText: 'Customer',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: clients
                        .map(
                          (c) => DropdownMenuItem<int>(
                            value: c.id,
                            child: Text(c.name, overflow: TextOverflow.ellipsis),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: isLocked
                        ? null
                        : (v) => setState(() => _clientId = v),
                  ),
                ),
                SizedBox(
                  width: 340,
                  child: TextField(
                    controller: _notesController,
                    enabled: !isLocked,
                    decoration: const InputDecoration(
                      labelText: 'Tolerance / Finish / Quote Notes',
                      hintText: 'e.g. ±0.05mm, natural anodize, 5 days lead time',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Interactive 3D CAD Viewport for the currently inspected line
          if (activeLine != null && activeLine.cadFileKey.isNotEmpty) ...[
            if (activeModel != null)
              Cad3dViewer(model: activeModel, height: 250)
            else if (isModelLoading)
              Container(
                height: 180,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: SoftErpTheme.cardSurface,
                  borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
                  border: Border.all(color: SoftErpTheme.border),
                ),
                child: const CircularProgressIndicator(strokeWidth: 2),
              ),
            const SizedBox(height: 16),
          ],

          // Part lines
          Row(
            children: [
              Text(
                'Quoted Parts (${_lines.length})',
                style: TextStyle(
                  color: SoftErpTheme.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              if (!isLocked)
                TextButton.icon(
                  onPressed: () => setState(() {
                    _lines = <QuoteLine>[
                      ..._lines,
                      _defaultLine(seq: _lines.length + 1),
                    ];
                    _inspectedLineIndex = _lines.length - 1;
                  }),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add Part Line'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < _lines.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _QuoteLineCard(
                index: i,
                line: _lines[i],
                isSelected: i == _inspectedLineIndex,
                isLocked: isLocked,
                machines: widget.machines,
                onInspect: () {
                  setState(() => _inspectedLineIndex = i);
                  if (_lines[i].cadFileKey.isNotEmpty &&
                      !_parsedModels.containsKey(_lines[i].cadFileKey)) {
                    unawaited(_loadModelBytes(_lines[i]));
                  }
                },
                onPickCad: () => _pickCadFiles(replaceIndex: i),
                onChanged: (updated) {
                  setState(() {
                    _lines = <QuoteLine>[
                      for (var j = 0; j < _lines.length; j++)
                        j == i ? updated : _lines[j],
                    ];
                  });
                },
                onDelete: _lines.length <= 1 || isLocked
                    ? null
                    : () => setState(() {
                          _lines = <QuoteLine>[
                            for (var j = 0; j < _lines.length; j++)
                              if (j != i) _lines[j],
                          ];
                          _inspectedLineIndex = 0;
                        }),
              ),
            ),

          // Grand Total Footer
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: SoftErpTheme.cardSurface,
              borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
              border: Border.all(color: SoftErpTheme.border),
            ),
            child: Row(
              children: [
                Text(
                  '${_lines.length} line(s) • ${_lines.fold<int>(0, (s, l) => s + l.quantity)} total pcs',
                  style: TextStyle(color: SoftErpTheme.textSecondary, fontSize: 13),
                ),
                const Spacer(),
                Text(
                  'Total: ₹${grandTotal.toStringAsFixed(2)}',
                  style: TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuoteListPane extends StatelessWidget {
  const _QuoteListPane({
    required this.quotes,
    required this.isLoading,
    required this.selectedId,
    required this.searchController,
    required this.statusFilter,
    required this.onSearchChanged,
    required this.onStatusFilterChanged,
    required this.onNewQuote,
    required this.onSelect,
  });

  final List<QuoteRecord> quotes;
  final bool isLoading;
  final int? selectedId;
  final TextEditingController searchController;
  final String statusFilter;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<String> onStatusFilterChanged;
  final VoidCallback onNewQuote;
  final ValueChanged<QuoteRecord> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: SoftErpTheme.cardSurface,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'CNC Quotes',
                  style: TextStyle(
                    color: SoftErpTheme.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              AppButton(
                label: 'New Quote',
                icon: Icons.add_rounded,
                dense: true,
                onPressed: onNewQuote,
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: searchController,
            onChanged: onSearchChanged,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search_rounded, size: 18),
              hintText: 'Search quote, customer, CAD file…',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final entry in <String, String>{
                  '': 'All',
                  'draft': 'Draft',
                  'sent': 'Sent',
                  'approved': 'Approved',
                  'converted': 'Converted',
                }.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(entry.value),
                      selected: statusFilter == entry.key,
                      onSelected: (_) => onStatusFilterChanged(entry.key),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: isLoading && quotes.isEmpty
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : quotes.isEmpty
                    ? Center(
                        child: Text(
                          'No quotes yet.\nClick "New Quote" to drop a 3D file.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: SoftErpTheme.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      )
                    : ListView.separated(
                        itemCount: quotes.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (context, index) {
                          final q = quotes[index];
                          final selected = q.id == selectedId;
                          return InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => onSelect(q),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: selected
                                    ? SoftErpTheme.accent.withValues(alpha: 0.08)
                                    : SoftErpTheme.canvas,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: selected
                                      ? SoftErpTheme.accent
                                      : SoftErpTheme.border,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        q.quoteNo,
                                        style: TextStyle(
                                          color: SoftErpTheme.textPrimary,
                                          fontWeight: FontWeight.w800,
                                          fontSize: 13,
                                        ),
                                      ),
                                      const Spacer(),
                                      _QuoteStatusBadge(status: q.status),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    q.clientName.isNotEmpty
                                        ? q.clientName
                                        : 'Customer #${q.clientId}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: SoftErpTheme.textPrimary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Text(
                                        '${q.lineCount} part(s)',
                                        style: TextStyle(
                                          color: SoftErpTheme.textSecondary,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                      const Spacer(),
                                      Text(
                                        '₹${q.totalAmount.toStringAsFixed(0)}',
                                        style: TextStyle(
                                          color: SoftErpTheme.textPrimary,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

class _QuoteLineCard extends StatelessWidget {
  const _QuoteLineCard({
    required this.index,
    required this.line,
    required this.isSelected,
    required this.isLocked,
    required this.machines,
    required this.onInspect,
    required this.onPickCad,
    required this.onChanged,
    required this.onDelete,
  });

  final int index;
  final QuoteLine line;
  final bool isSelected;
  final bool isLocked;
  final List<QuoteMachineOption> machines;
  final VoidCallback onInspect;
  final VoidCallback onPickCad;
  final ValueChanged<QuoteLine> onChanged;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final bounds = line.boundsLabel;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(SoftErpTheme.radiusMd),
        border: Border.all(
          color: isSelected ? SoftErpTheme.accent : SoftErpTheme.border,
          width: isSelected ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 12,
                backgroundColor: SoftErpTheme.accent.withValues(alpha: 0.14),
                child: Text(
                  '${index + 1}',
                  style: TextStyle(
                    color: SoftErpTheme.accentDark,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (line.cadFileName.isNotEmpty) ...[
                Chip(
                  avatar: const Icon(Icons.view_in_ar_outlined, size: 15),
                  label: Text(
                    bounds.isEmpty
                        ? '${line.cadFormat.isNotEmpty ? '${line.cadFormat} • ' : ''}${line.cadFileName}'
                        : '${line.cadFileName} ($bounds)',
                  ),
                  visualDensity: VisualDensity.compact,
                ),
                const SizedBox(width: 6),
                TextButton(
                  onPressed: onInspect,
                  child: const Text('Inspect 3D'),
                ),
              ] else if (!isLocked)
                TextButton.icon(
                  onPressed: onPickCad,
                  icon: const Icon(Icons.attach_file_rounded, size: 16),
                  label: const Text('Attach 3D File'),
                ),
              const Spacer(),
              Text(
                '₹${line.computedTotal.toStringAsFixed(2)}',
                style: TextStyle(
                  color: SoftErpTheme.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                ),
              ),
              if (onDelete != null)
                IconButton(
                  onPressed: onDelete,
                  icon: Icon(Icons.close_rounded, size: 18, color: SoftErpTheme.textSecondary),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              SizedBox(
                width: 220,
                child: TextFormField(
                  key: ValueKey('qt-title-$index-${line.id}'),
                  initialValue: line.title,
                  enabled: !isLocked,
                  decoration: const InputDecoration(
                    labelText: 'Part Name',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) => onChanged(line.copyWith(title: v)),
                ),
              ),
              SizedBox(
                width: 170,
                child: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _kMaterialPresets.contains(line.materialName)
                      ? line.materialName
                      : null,
                  decoration: InputDecoration(
                    labelText: line.materialName.isEmpty
                        ? 'Material'
                        : 'Material (${line.materialName})',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: _kMaterialPresets
                      .map((m) => DropdownMenuItem<String>(value: m, child: Text(m)))
                      .toList(growable: false),
                  onChanged: isLocked
                      ? null
                      : (v) {
                          if (v != null) onChanged(line.copyWith(materialName: v));
                        },
                ),
              ),
              SizedBox(
                width: 200,
                child: DropdownButtonFormField<int?>(
                  isExpanded: true,
                  initialValue: machines.any((m) => m.id == line.machineId)
                      ? line.machineId
                      : null,
                  decoration: const InputDecoration(
                    labelText: 'Primary Machine',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Any / Assign later'),
                    ),
                    ...machines.map(
                      (m) => DropdownMenuItem<int?>(
                        value: m.id,
                        child: Text(m.name, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ],
                  onChanged: isLocked
                      ? null
                      : (v) {
                          final picked = machines.where((m) => m.id == v).firstOrNull;
                          final updatedSteps = line.routeSteps
                              .asMap()
                              .entries
                              .map(
                                (e) => e.key == 0
                                    ? QuoteRouteStep(
                                        seq: 1,
                                        stageName: e.value.stageName,
                                        machineId: picked?.id,
                                        machineName: picked?.name ?? '',
                                        estimatedMinutes: e.value.estimatedMinutes,
                                      )
                                    : e.value,
                              )
                              .toList(growable: false);
                          onChanged(
                            line.copyWith(
                              machineId: picked?.id,
                              clearMachineId: picked == null,
                              machineName: picked?.name ?? '',
                              routeSteps: updatedSteps,
                            ),
                          );
                        },
                ),
              ),
              SizedBox(
                width: 90,
                child: TextFormField(
                  key: ValueKey('qt-qty-$index-${line.id}'),
                  initialValue: '${line.quantity}',
                  enabled: !isLocked,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Qty (pcs)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) {
                    final parsed = int.tryParse(v.trim());
                    if (parsed != null && parsed >= 1) {
                      onChanged(line.copyWith(quantity: parsed));
                    }
                  },
                ),
              ),
              SizedBox(
                width: 110,
                child: TextFormField(
                  key: ValueKey('qt-rate-$index-${line.id}'),
                  initialValue: line.unitPrice == 0 ? '' : '${line.unitPrice}',
                  enabled: !isLocked,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Rate / pc (₹)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) => onChanged(
                    line.copyWith(unitPrice: double.tryParse(v.trim()) ?? 0),
                  ),
                ),
              ),
              SizedBox(
                width: 110,
                child: TextFormField(
                  key: ValueKey('qt-setup-$index-${line.id}'),
                  initialValue: line.setupFee == 0 ? '' : '${line.setupFee}',
                  enabled: !isLocked,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Setup Fee (₹)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) => onChanged(
                    line.copyWith(setupFee: double.tryParse(v.trim()) ?? 0),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // 1–2 Step Static Route Presets
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Route:',
                style: TextStyle(
                  color: SoftErpTheme.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              for (final step in line.routeSteps)
                Chip(
                  label: Text(
                    step.machineName.isEmpty
                        ? '${step.seq}. ${step.stageName}'
                        : '${step.seq}. ${step.stageName} (${step.machineName})',
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              if (!isLocked) ...[
                ChoiceChip(
                  label: const Text('1-Step: CNC'),
                  selected: line.routeSteps.length == 1,
                  onSelected: (_) => onChanged(
                    line.copyWith(
                      routeSteps: <QuoteRouteStep>[
                        QuoteRouteStep(
                          seq: 1,
                          stageName: 'CNC Machining',
                          machineId: line.machineId,
                          machineName: line.machineName,
                          estimatedMinutes: 30,
                        ),
                      ],
                    ),
                  ),
                ),
                ChoiceChip(
                  label: const Text('2-Step: CNC + QC'),
                  selected: line.routeSteps.length == 2,
                  onSelected: (_) => onChanged(
                    line.copyWith(
                      routeSteps: <QuoteRouteStep>[
                        QuoteRouteStep(
                          seq: 1,
                          stageName: 'CNC Machining',
                          machineId: line.machineId,
                          machineName: line.machineName,
                          estimatedMinutes: 30,
                        ),
                        const QuoteRouteStep(
                          seq: 2,
                          stageName: 'Deburr & QC',
                          estimatedMinutes: 10,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _QuoteStatusBadge extends StatelessWidget {
  const _QuoteStatusBadge({required this.status});

  final QuoteStatus status;

  @override
  Widget build(BuildContext context) {
    final color = switch (status) {
      QuoteStatus.draft => const Color(0xFF64748B),
      QuoteStatus.sent => const Color(0xFF2563EB),
      QuoteStatus.approved => const Color(0xFF059669),
      QuoteStatus.converted => const Color(0xFF7C3AED),
      QuoteStatus.cancelled => const Color(0xFFDC2626),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        status.label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _EmptyQuoteWorkspace extends StatelessWidget {
  const _EmptyQuoteWorkspace({
    required this.onNewQuote,
    required this.onDropCad,
  });

  final VoidCallback onNewQuote;
  final VoidCallback onDropCad;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 460),
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: SoftErpTheme.cardSurface,
          borderRadius: BorderRadius.circular(SoftErpTheme.radiusLg),
          border: Border.all(color: SoftErpTheme.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.view_in_ar_outlined,
              size: 46,
              color: SoftErpTheme.accent,
            ),
            const SizedBox(height: 14),
            Text(
              'Quote Straight from a 3D File',
              style: TextStyle(
                color: SoftErpTheme.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Open an STL, OBJ, 3MF, DXF, STEP or IGES file to inspect the 3D '
              'envelope, set material, 1–2 CNC machine steps and price, then '
              'convert approved quotes straight into an order.',
              textAlign: TextAlign.center,
              style: TextStyle(color: SoftErpTheme.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                AppButton(
                  label: 'Pick 3D CAD File',
                  icon: Icons.upload_file_outlined,
                  onPressed: onDropCad,
                ),
                AppButton(
                  label: 'Blank Quote',
                  icon: Icons.add_rounded,
                  variant: AppButtonVariant.secondary,
                  onPressed: onNewQuote,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
