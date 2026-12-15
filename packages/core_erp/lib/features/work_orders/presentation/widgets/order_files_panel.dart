import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_order_part_panel.dart';
import 'order_files.dart';
import 'rename_in_place.dart';

String _why(Object error) =>
    error is StateError ? error.message : 'The server could not be reached.';

/// The second column of the order form: the customer's files, in the folders
/// the shop keeps them in, one under another on their lines (owner,
/// 2026-12-15: "like normal this Windows folder structure hierarchy"). A
/// folder is made, renamed or deleted right here, for every order to come; a
/// file is renamed for this one.
class OrderFilesPanel extends StatefulWidget {
  const OrderFilesPanel({super.key, required this.setup, required this.draft});

  final CncOrderSetup setup;
  final CncOrderDraft draft;

  @override
  State<OrderFilesPanel> createState() => OrderFilesPanelState();
}

class OrderFilesPanelState extends State<OrderFilesPanel> {
  static const int _maxBytes = 100 * 1024 * 1024;

  /// Null until they are read.
  List<OrderFileSection>? _sections;
  String? _unread;
  OrderFile? _shown;

  /// The section files are on their way into.
  int? _storingIn;

  /// A new section is being named.
  bool _naming = false;
  String? _refused;
  final TextEditingController _name = TextEditingController();
  final FocusNode _nameFocus = FocusNode(debugLabel: 'order_section_name');
  final FocusNode _addFocus = FocusNode(debugLabel: 'order_files_add');

  CncOrderDraft get _draft => widget.draft;

  @override
  void initState() {
    super.initState();
    _draft.addListener(_changed);
    unawaited(_load());
  }

  @override
  void dispose() {
    _draft.removeListener(_changed);
    _name.dispose();
    _nameFocus.dispose();
    _addFocus.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (!_draft.files.contains(_shown)) _shown = null;
    });
  }

  /// The cursor on the first section: Enter then picks its files.
  void focusFirst() => _addFocus.requestFocus();

  Future<void> _load() async {
    setState(() => _unread = null);
    try {
      final read = await context.read<WorkOrdersProvider>().fileSections();
      if (!mounted) return;
      setState(() => _sections = read);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Only when nothing else took the cursor while they were read.
        final now = FocusManager.instance.primaryFocus;
        if (mounted && now?.context?.widget is! EditableText) focusFirst();
      });
    } catch (error) {
      if (mounted) setState(() => _unread = _why(error));
    }
  }

  // --- sections -----------------------------------------------------------

  void _nameOne() {
    setState(() {
      _naming = true;
      _refused = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _nameFocus.requestFocus();
      final at = _nameFocus.context;
      if (at != null) Scrollable.ensureVisible(at, alignment: 1);
    });
  }

  void _stopNaming() => setState(() {
    _naming = false;
    _name.clear();
    _refused = null;
  });

  Future<void> _make() async {
    if (_name.text.trim().isEmpty) return _stopNaming();
    try {
      final made = await context.read<WorkOrdersProvider>().createFileSection(
        _name.text,
      );
      if (!mounted) return;
      _sections = [...?_sections, made];
      _stopNaming();
    } catch (error) {
      if (!mounted) return;
      setState(() => _refused = _why(error));
      _nameFocus.requestFocus();
    }
  }

  Future<String?> _renameFolder(OrderFileSection section, String typed) async {
    try {
      final now = await context.read<WorkOrdersProvider>().renameFileSection(
        section.id,
        typed,
      );
      if (mounted) {
        setState(
          () => _sections = [
            for (final s in _sections!) s.id == now.id ? now : s,
          ],
        );
      }
      return null;
    } catch (error) {
      return _why(error);
    }
  }

  Future<void> _delete(OrderFileSection section) async {
    try {
      await context.read<WorkOrdersProvider>().deleteFileSection(section.id);
      if (!mounted) return;
      setState(
        () => _sections = [
          for (final s in _sections!)
            if (s.id != section.id) s,
        ],
      );
    } catch (error) {
      if (mounted) {
        showAppToast(
          context,
          '${section.name} was not deleted. ${_why(error)}',
          kind: AppToastKind.error,
        );
      }
    }
  }

  // --- files --------------------------------------------------------------

  Future<List<PickedOrderFile>> _pick(String label) async {
    final custom = widget.setup.pickFiles;
    if (custom != null) {
      return custom(label, OrderFileKind.extensions, many: true);
    }
    final picked = await openFiles(
      acceptedTypeGroups: <XTypeGroup>[
        XTypeGroup(label: label, extensions: OrderFileKind.extensions),
      ],
    );
    return <PickedOrderFile>[
      for (final f in picked)
        PickedOrderFile(name: f.name, bytes: await f.readAsBytes()),
    ];
  }

  /// Why [file] cannot be taken into [section]; null when it can.
  String? _cannot(PickedOrderFile file, OrderFileSection section) {
    if (file.bytes.isEmpty) return '${file.name} is empty.';
    if (file.bytes.length > _maxBytes) {
      return '${file.name} is over 100 MB, the most a file can be.';
    }
    return _draft.files.any(
          (f) =>
              f.sectionId == section.id &&
              f.name.toLowerCase() == file.name.toLowerCase(),
        )
        ? '${file.name} is in ${section.name} already.'
        : null;
  }

  Future<void> _take(OrderFileSection section) async {
    if (_storingIn != null) return;
    final picked = await _pick(section.name);
    if (picked.isEmpty || !mounted) return;
    setState(() => _storingIn = section.id);
    _draft.storing += 1;
    _draft.changed();
    try {
      for (final one in picked) {
        final why = _cannot(one, section);
        if (why != null) {
          showAppToast(context, why, kind: AppToastKind.error);
          continue;
        }
        final String key;
        try {
          key = await widget.setup.uploadFile(
            bytes: one.bytes,
            fileName: one.name,
            contentType: lookupMimeType(one.name) ?? 'application/octet-stream',
          );
        } catch (error) {
          if (!mounted) return;
          showAppToast(
            context,
            '${one.name} was not stored. ${_why(error)}',
            kind: AppToastKind.error,
          );
          continue;
        }
        if (!mounted) return;
        _draft.addFile(
          OrderFile(
            sectionId: section.id,
            name: one.name,
            size: one.bytes.length,
            key: key,
            bytes: one.bytes,
          ),
        );
      }
    } finally {
      if (mounted) {
        _storingIn = null;
        _draft.storing -= 1;
        _draft.changed();
      }
    }
  }

  // --- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final sections = _sections;
    return Column(
      key: const ValueKey<String>('order_files_panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LabelledField(
          label: 'Files · ${_draft.files.length}',
          actions: [
            FieldNameButton(
              key: const ValueKey<String>('order_section_new'),
              label: 'Create folder',
              icon: Icons.create_new_folder_outlined,
              tooltip: sections == null
                  ? 'The folders are not read yet'
                  : 'New folder, for other orders too',
              onPressed: sections == null || _naming ? null : _nameOne,
            ),
          ],
          child: const SizedBox.shrink(),
        ),
        const SizedBox(height: 10),
        if (_shown case final shown?) ...[
          OrderFilePreview(
            file: shown,
            onClose: () => setState(() => _shown = null),
          ),
          const SizedBox(height: 10),
        ],
        Expanded(child: sections == null ? _unreadYet() : _list(sections)),
      ],
    );
  }

  Widget _unreadYet() => Center(
    child: _unread == null
        ? const CircularProgressIndicator(strokeWidth: 2)
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _unread!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
              TextButton(
                key: const ValueKey<String>('order_sections_retry'),
                onPressed: _load,
                child: const Text('Try again', style: TextStyle(fontSize: 14)),
              ),
            ],
          ),
  );

  Widget _list(List<OrderFileSection> sections) => SingleChildScrollView(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, section) in sections.indexed)
          Padding(
            key: ValueKey<int>(section.id),
            padding: const EdgeInsets.only(bottom: 16),
            child: _section(section, first: i == 0),
          ),
        if (_naming) _newSection(),
      ],
    ),
  );

  Widget _section(OrderFileSection section, {required bool first}) {
    final files = [
      for (final f in _draft.files)
        if (f.sectionId == section.id) f,
    ];
    final storing = _storingIn == section.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OrderSectionTitle(
          name: section.name,
          count: files.length,
          onRename: (typed) => _renameFolder(section, typed),
          action: ExcludeFocus(
            child: IconButton(
              key: ValueKey<String>('order_section_delete_${section.name}'),
              tooltip: files.isNotEmpty || storing
                  ? 'Take its files off first'
                  : 'Delete ${section.name}',
              onPressed: files.isNotEmpty || storing
                  ? null
                  : () => _delete(section),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
            ),
          ),
        ),
        const SizedBox(height: 10),
        OrderFileGrid(
          files: files,
          shown: _shown,
          onOpen: (file) => setState(() => _shown = file),
          onRename: (file, typed) async => _draft.renameFile(file, typed),
          onRemove: _draft.removeFile,
          add: _AddTile(
            key: ValueKey<String>('order_section_add_${section.name}'),
            focusNode: first ? _addFocus : null,
            storing: storing,
            small: files.isEmpty,
            tooltip: 'Add files to ${section.name}',
            onTap: _storingIn == null ? () => _take(section) : null,
          ),
        ),
      ],
    );
  }

  /// A new folder, named where it will be. Esc does without it.
  Widget _newSection() => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): _stopNaming},
    child: Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: TextField(
        key: const ValueKey<String>('order_section_name'),
        controller: _name,
        focusNode: _nameFocus,
        style: const TextStyle(fontSize: 16),
        inputFormatters: [LengthLimitingTextInputFormatter(40)],
        decoration: labelledFieldDecoration(
          hintText: 'Folder name',
          errorText: _refused,
          suffix: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: const ValueKey<String>('order_section_save'),
                tooltip: 'Make the folder',
                onPressed: _make,
                icon: const Icon(Icons.check_rounded, size: 20),
              ),
              IconButton(
                key: const ValueKey<String>('order_section_cancel'),
                tooltip: 'Do without it',
                onPressed: _stopNaming,
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ).copyWith(errorStyle: const TextStyle(fontSize: 14)),
        onEditingComplete: () {},
        onSubmitted: (_) => _make(),
      ),
    ),
  );
}

/// A folder's name on its line, over its files. With [onRename] a click on it
/// changes it.
class OrderSectionTitle extends StatelessWidget {
  const OrderSectionTitle({
    super.key,
    required this.name,
    required this.count,
    this.onRename,
    this.action,
  });

  final String name;
  final int count;
  final Future<String?> Function(String typed)? onRename;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w700,
      color: SoftErpTheme.textPrimary,
    );
    return Container(
      height: 38,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: SoftErpTheme.border)),
      ),
      child: Row(
        children: [
          Icon(
            count > 0 ? Icons.folder_rounded : Icons.folder_outlined,
            size: 20,
            color: SoftErpTheme.textSecondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: onRename == null
                  ? Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    )
                  : RenameInPlace(
                      key: ValueKey<String>('order_section_rename_$name'),
                      text: name,
                      style: style,
                      maxLength: 40,
                      onRename: onRename!,
                    ),
            ),
          ),
          if (count > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 14,
                  color: SoftErpTheme.textSecondary,
                ),
              ),
            ),
          ?action,
        ],
      ),
    );
  }
}

/// After a folder's last file: picks files into it.
class _AddTile extends StatelessWidget {
  const _AddTile({
    super.key,
    required this.storing,
    required this.small,
    required this.tooltip,
    required this.onTap,
    this.focusNode,
  });

  final bool storing;

  /// The folder is empty: no higher than its line needs.
  final bool small;
  final String tooltip;
  final VoidCallback? onTap;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: SoftErpTheme.cardSurfaceAlt,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: SoftErpTheme.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        focusNode: focusNode,
        focusColor: SoftErpTheme.accentSurface,
        onTap: onTap,
        child: SizedBox(
          width: 48,
          height: small ? 34 : OrderFileGrid.pictureHeight,
          child: Center(
            child: storing
                ? const SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    Icons.add_rounded,
                    size: 24,
                    color: SoftErpTheme.textSecondary,
                  ),
          ),
        ),
      ),
    ),
  );
}

/// The customer's files on an order that was taken, in their folders: looked
/// at the same way, and renamed, but none added or taken off.
class SavedOrderFiles extends StatefulWidget {
  const SavedOrderFiles({
    super.key,
    required this.orderNo,
    required this.fetch,
  });

  final String orderNo;
  final OrderFileFetch fetch;

  @override
  State<SavedOrderFiles> createState() => _SavedOrderFilesState();
}

class _SavedOrderFilesState extends State<SavedOrderFiles> {
  /// By section, named as the shop names it; null until they are read.
  Map<String, List<OrderFile>>? _bySection;
  String? _unread;
  OrderFile? _shown;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _unread = null);
    try {
      final read = await context.read<WorkOrdersProvider>().orderFiles(
        widget.orderNo,
      );
      if (!mounted) return;
      final sections = <String, List<OrderFile>>{};
      for (final one in read) {
        (sections[one.sectionName] ??= []).add(
          OrderFile(
            id: one.id,
            sectionId: one.sectionId,
            name: one.fileName,
            size: one.sizeBytes,
            key: one.fileKey,
          ),
        );
      }
      setState(() => _bySection = sections);
      // Those with a picture are read for it; the others when clicked on.
      for (final file in sections.values.expand((files) => files)) {
        if (!mounted) return;
        if (file.kind == OrderFileKind.model ||
            file.kind == OrderFileKind.drawing ||
            file.kind == OrderFileKind.image) {
          await _read(file);
        }
      }
    } catch (error) {
      if (mounted) setState(() => _unread = _why(error));
    }
  }

  Future<void> _read(OrderFile file) async {
    if (file.bytes != null) return;
    Uint8List? bytes;
    try {
      bytes = await widget.fetch(file.key);
    } catch (_) {
      bytes = null;
    }
    if (!mounted || file.bytes != null) return;
    setState(() {
      bytes == null || bytes.isEmpty ? file.failed = true : file.read(bytes);
    });
  }

  Future<String?> _rename(OrderFile file, String typed) async {
    try {
      final name = await context.read<WorkOrdersProvider>().renameOrderFile(
        file.id,
        typed,
      );
      if (mounted) setState(() => file.name = name);
      return null;
    } catch (error) {
      return _why(error);
    }
  }

  void _open(OrderFile file) {
    setState(() {
      _shown = file;
      file.failed = false;
    });
    unawaited(_read(file));
  }

  @override
  Widget build(BuildContext context) {
    final sections = _bySection;
    if (sections == null || sections.isEmpty) {
      return Center(
        child: sections == null && _unread == null
            ? const CircularProgressIndicator(strokeWidth: 2)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _unread ?? 'No files',
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
                  if (_unread != null)
                    TextButton(
                      onPressed: _load,
                      child: const Text(
                        'Try again',
                        style: TextStyle(fontSize: 14),
                      ),
                    ),
                ],
              ),
      );
    }
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          key: const ValueKey<String>('saved_order_files'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_shown case final shown?) ...[
              OrderFilePreview(
                file: shown,
                onClose: () => setState(() => _shown = null),
                onRetry: () => _open(shown),
              ),
              const SizedBox(height: 16),
            ],
            Expanded(
              child: ListView(
                children: [
                  for (final MapEntry(key: name, value: files)
                      in sections.entries) ...[
                    OrderSectionTitle(name: name, count: files.length),
                    const SizedBox(height: 10),
                    OrderFileGrid(
                      files: files,
                      shown: _shown,
                      onOpen: _open,
                      onRename: _rename,
                    ),
                    const SizedBox(height: 20),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
