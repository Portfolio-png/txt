import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:provider/provider.dart';

import '../../../quotes/presentation/providers/quotes_provider.dart';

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
///
/// The same panel shows an order already taken ([SavedOrderFiles]): files
/// added there are kept at once by [keep], renamed by [rename], and none is
/// taken off.
///
/// Opened by a part's Upload ([part]), it shows the same folders with only
/// that part's files in them; + picks files that are the part's (owner,
/// 2026-12-16).
class OrderFilesPanel extends StatefulWidget {
  const OrderFilesPanel({
    super.key,
    required this.uploadFile,
    required this.draft,
    this.part,
    this.pickFiles,
    this.keep,
    this.rename,
    this.fetch,
    this.alsoSections = const <OrderFileSection>[],
  });

  final OrderFileUpload uploadFile;
  final CncOrderDraft draft;

  /// The part whose files are shown and added; the whole order's when null.
  final CncPartDraft? part;

  /// The file dialog; the system's own when null.
  final OrderFilePicker? pickFiles;

  /// Keeps a file just stored on the order; answers why it was not.
  final Future<String?> Function(OrderFile file)? keep;
  final Future<String?> Function(OrderFile file, String typed)? rename;

  /// Reads a file that was not picked here, to show it.
  final OrderFileFetch? fetch;

  /// Folders since deleted that this order still has files in.
  final List<OrderFileSection> alsoSections;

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

  /// The files shown: the part's, or the order's.
  List<OrderFile> get _mine => widget.part?.files ?? _draft.files;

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
      if (!_mine.contains(_shown)) _shown = null;
    });
  }

  /// The cursor on the first section: Enter then picks its files.
  void focusFirst() => _addFocus.requestFocus();

  Future<void> _load() async {
    setState(() => _unread = null);
    try {
      final read = await context.read<WorkOrdersProvider>().fileSections();
      if (!mounted) return;
      // The cursor stays with the parts: files are beside them, not a step.
      setState(
        () => _sections = [
          ...read,
          for (final gone in widget.alsoSections)
            if (!read.any((s) => s.id == gone.id)) gone,
        ],
      );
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
    final custom = widget.pickFiles;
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
          key = await widget.uploadFile(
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
        final file = OrderFile(
          sectionId: section.id,
          name: one.name,
          size: one.bytes.length,
          key: key,
          bytes: one.bytes,
        );
        if (widget.part case final part?) {
          _draft.addToPart(part, file);
        } else {
          _draft.addFile(file);
        }
        final refused = await widget.keep?.call(file);
        if (refused != null && mounted) {
          _draft.removeFile(file);
          showAppToast(
            context,
            '${one.name} was not added. $refused',
            kind: AppToastKind.error,
          );
        }
      }
    } finally {
      if (mounted) {
        _storingIn = null;
        _draft.storing -= 1;
        _draft.changed();
      }
    }
  }

  void _open(OrderFile file) {
    setState(() {
      _shown = file;
      file.failed = false;
    });
    unawaited(_read(file));
  }

  Future<void> _read(OrderFile file) async {
    final fetch = widget.fetch;
    if (fetch == null || file.bytes != null) return;
    Uint8List? bytes;
    try {
      bytes = await fetch(file.key);
    } catch (_) {
      bytes = null;
    }
    if (!mounted || file.bytes != null) return;
    setState(() {
      bytes == null || bytes.isEmpty ? file.failed = true : file.read(bytes);
    });
  }

  // --- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final sections = _sections;
    final part = widget.part;
    return Column(
      key: const ValueKey<String>('order_files_panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (part != null) ...[
          Text(
            part.label,
            key: const ValueKey<String>('part_side_title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
        ],
        LabelledField(
          label: 'Files · ${_mine.length}',
          actions: [
            FieldNameButton(
              key: const ValueKey<String>('order_section_new'),
              label: 'Create folder',
              icon: CupertinoIcons.folder_badge_plus,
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
            onRetry: widget.fetch == null ? null : () => _open(shown),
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
      for (final f in _mine)
        if (f.sectionId == section.id) f,
    ];
    // Another part's files keep the folder too.
    final kept = _draft.files.any((f) => f.sectionId == section.id);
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
              tooltip: kept || storing
                  ? 'Take its files off first'
                  : 'Delete ${section.name}',
              onPressed: kept || storing ? null : () => _delete(section),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
            ),
          ),
        ),
        const SizedBox(height: 10),
        OrderFileGrid(
          files: files,
          shown: _shown,
          onOpen: _open,
          onRename:
              widget.rename ??
              (file, typed) async => _draft.renameFile(file, typed),
          onRemove: widget.keep == null ? _draft.removeFile : null,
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

/// The customer's files on an order that was taken, in its folders, as New
/// Order shows them: more are added into a folder, and a folder is made or
/// renamed, right here (owner, 2026-12-15: "if the 3D files come after or
/// another way, another time, then give that same section thing").
class SavedOrderFiles extends StatefulWidget {
  const SavedOrderFiles({
    super.key,
    required this.orderNo,
    required this.fetch,
    this.uploadFile,
    this.pickFiles,
  });

  final String orderNo;
  final OrderFileFetch fetch;

  /// Where a file is stored; the server's file store when null.
  final OrderFileUpload? uploadFile;
  final OrderFilePicker? pickFiles;

  @override
  State<SavedOrderFiles> createState() => _SavedOrderFilesState();
}

class _SavedOrderFilesState extends State<SavedOrderFiles> {
  /// Its files; only what is in it matters, not the parts it would make.
  final CncOrderDraft _files = CncOrderDraft();
  List<OrderFileSection> _sections = const <OrderFileSection>[];
  bool _read = false;
  String? _unread;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _files.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _unread = null);
    try {
      final read = await context.read<WorkOrdersProvider>().orderFiles(
        widget.orderNo,
      );
      if (!mounted) return;
      _files.files
        ..clear()
        ..addAll([
          for (final one in read)
            OrderFile(
              id: one.id,
              sectionId: one.sectionId,
              name: one.fileName,
              size: one.sizeBytes,
              key: one.fileKey,
            ),
        ]);
      setState(() {
        _sections = {
          for (final one in read)
            one.sectionId: OrderFileSection(
              id: one.sectionId,
              name: one.sectionName,
            ),
        }.values.toList();
        _read = true;
      });
      // Those with a picture are read for it; the others when clicked on.
      for (final file in List.of(_files.files)) {
        if (!mounted) return;
        if (file.kind == OrderFileKind.model ||
            file.kind == OrderFileKind.drawing ||
            file.kind == OrderFileKind.image) {
          await _fetch(file);
        }
      }
    } catch (error) {
      if (mounted) setState(() => _unread = _why(error));
    }
  }

  Future<void> _fetch(OrderFile file) async {
    if (file.bytes != null) return;
    Uint8List? bytes;
    try {
      bytes = await widget.fetch(file.key);
    } catch (_) {
      bytes = null;
    }
    if (!mounted || file.bytes != null) return;
    bytes == null || bytes.isEmpty ? file.failed = true : file.read(bytes);
    _files.changed();
  }

  Future<String?> _keep(OrderFile file) async {
    try {
      final now = await context
          .read<WorkOrdersProvider>()
          .addOrderFiles(widget.orderNo, [
            OrderFileRecord(
              sectionId: file.sectionId,
              fileKey: file.key,
              fileName: file.name,
              sizeBytes: file.size,
            ),
          ]);
      // The server's own id, so it can be renamed.
      final kept = now.lastWhere(
        (one) => one.sectionId == file.sectionId && one.fileName == file.name,
        orElse: () => now.last,
      );
      file.id = kept.id;
      return null;
    } catch (error) {
      return _why(error);
    }
  }

  Future<String?> _rename(OrderFile file, String typed) async {
    try {
      final name = await context.read<WorkOrdersProvider>().renameOrderFile(
        file.id,
        typed,
      );
      if (mounted) {
        file.name = name;
        _files.changed();
      }
      return null;
    } catch (error) {
      return _why(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_read) {
      return Center(
        child: _unread == null
            ? const CircularProgressIndicator(strokeWidth: 2)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _unread!,
                    style: TextStyle(
                      fontSize: 14,
                      color: SoftErpTheme.textSecondary,
                    ),
                  ),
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
        child: KeyedSubtree(
          key: const ValueKey<String>('saved_order_files'),
          child: OrderFilesPanel(
            uploadFile:
                widget.uploadFile ??
                ({required bytes, required fileName, required contentType}) =>
                    context.read<QuotesProvider>().uploadCadFile(
                      bytes: bytes,
                      fileName: fileName,
                      contentType: contentType,
                    ),
            alsoSections: _sections,
            pickFiles: widget.pickFiles,
            draft: _files,
            keep: _keep,
            rename: _rename,
            fetch: widget.fetch,
          ),
        ),
      ),
    );
  }
}
