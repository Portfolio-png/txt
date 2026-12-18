import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:mime/mime.dart';
import 'package:provider/provider.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/upload_bar.dart';
import '../../data/watched_folder.dart';
import '../../domain/work_order_models.dart';
import '../providers/work_orders_provider.dart';
import 'cnc_order_part_panel.dart';
import 'order_files.dart';
import 'order_pipeline_picker.dart';

String _why(Object error) =>
    error is StateError ? error.message : 'The server could not be reached.';

/// Shown in place of the order's folders when the Marketplace's Watched
/// Folder is on (owner, 2026-12-16: "put this feature as like a card … treat
/// PM as a marketplace").
///
/// A part's own column, opened by its Upload (owner, 2026-12-16): the files
/// in the watched folder, newest first, kept up to date as more arrive. One
/// clicked is only shown at the top; its tick uploads it as the part's file
/// and shuts the column, its cross puts it back.
class PartFolderPanel extends StatefulWidget {
  const PartFolderPanel({
    super.key,
    required this.part,
    required this.draft,
    required this.folder,
    required this.uploadFile,
    required this.onDone,
    this.pickFolder,
  });

  final CncPartDraft part;
  final CncOrderDraft draft;
  final WatchedFolder folder;
  final OrderFileUpload uploadFile;

  /// The tick's file is the part's now: the column shuts.
  final VoidCallback onDone;

  /// Asks for another folder; the system's own dialog when null.
  final Future<String?> Function()? pickFolder;

  @override
  State<PartFolderPanel> createState() => _PartFolderPanelState();
}

class _PartFolderPanelState extends State<PartFolderPanel> {
  static const int _maxBytes = 100 * 1024 * 1024;

  FolderPlace? _place;
  List<FolderFile>? _files;

  /// Why the folder cannot be listed, or null.
  String? _unread;

  /// The file clicked and shown, not the part's until its tick.
  OrderFile? _looking;

  /// Where [_looking] is in the folder.
  String? _lookingAt;

  /// The file being read to be shown, by its path.
  String? _reading;

  /// The file the tick is sending, by its path.
  String? _storing;

  StreamSubscription<void>? _watching;
  Timer? _settle;

  @override
  void initState() {
    super.initState();
    unawaited(_locate());
  }

  @override
  void dispose() {
    unawaited(_watching?.cancel());
    _settle?.cancel();
    super.dispose();
  }

  Future<void> _locate() async {
    await _watching?.cancel();
    _watching = null;
    final place = await widget.folder.where();
    if (!mounted) return;
    setState(() {
      _place = place;
      _files = null;
      _unread = place.path == null ? 'No Downloads folder here' : null;
    });
    final path = place.path;
    if (path == null) return;
    await _list();
    if (!mounted) return;
    // A file still being written fires many times: listed once it is quiet.
    _watching = widget.folder.changes(path).listen((_) {
      _settle?.cancel();
      _settle = Timer(const Duration(milliseconds: 300), _list);
    }, onError: (_) {});
  }

  Future<void> _list() async {
    final path = _place?.path;
    if (path == null) return;
    try {
      final files = await widget.folder.files(path);
      if (!mounted || _place?.path != path) return;
      setState(() {
        _files = files;
        _unread = null;
      });
    } catch (_) {
      if (mounted) setState(() => _unread = 'This folder cannot be read');
    }
  }

  Future<void> _another() async {
    final pick =
        widget.pickFolder ??
        () => getDirectoryPath(
          initialDirectory: _place?.path,
          confirmButtonText: 'Watch',
        );
    final path = await pick();
    if (path == null || path.trim().isEmpty || !mounted) return;
    await widget.folder.choose(path);
    await _locate();
  }

  /// Shows [one] at the top. The part's own file is shown as it is.
  Future<void> _look(FolderFile one) async {
    if (_storing != null || _lookingAt == one.path) return;
    final mine = widget.part.file;
    if (mine != null && mine.name == one.name && mine.size == one.size) {
      return _cancel();
    }
    if (one.size > _maxBytes) {
      return _say('${one.name} is over 100 MB, the most a file can be.');
    }
    if (one.size == 0) return _say('${one.name} is empty.');
    setState(() => _reading = one.path);
    try {
      final bytes = await widget.folder.read(one);
      if (!mounted || _reading != one.path) return;
      setState(() {
        _looking = OrderFile(
          sectionId: 0,
          name: one.name,
          size: bytes.length,
          bytes: bytes,
        );
        _lookingAt = one.path;
      });
    } catch (_) {
      _say('${one.name} cannot be read.');
    } finally {
      if (mounted && _reading == one.path) setState(() => _reading = null);
    }
  }

  void _cancel() => setState(() {
    _looking = null;
    _lookingAt = null;
  });

  /// The tick: what is shown is stored and becomes the part's file.
  Future<void> _upload() async {
    final looking = _looking;
    final bytes = looking?.bytes;
    if (looking == null || bytes == null || _storing != null) return;
    final draft = widget.draft;
    setState(() => _storing = _lookingAt);
    draft.storing += 1;
    draft.changed();
    var done = false;
    try {
      final sections = await context.read<WorkOrdersProvider>().fileSections();
      final section = _sectionFor(looking.kind, sections);
      if (section == null) return _say('Make a folder in Upload Files first.');
      final taken = draft.files.any(
        (f) =>
            !identical(f, widget.part.file) &&
            f.sectionId == section.id &&
            f.name.toLowerCase() == looking.name.toLowerCase(),
      );
      if (taken) return _say('${looking.name} is in ${section.name} already.');
      final key = await widget.uploadFile(
        bytes: bytes,
        fileName: looking.name,
        contentType: lookupMimeType(looking.name) ?? 'application/octet-stream',
      );
      if (!mounted) return;
      // Read once already: it is not read again.
      draft.attachToPart(
        widget.part,
        OrderFile(
            sectionId: section.id,
            name: looking.name,
            size: looking.size,
            key: key,
          )
          ..bytes = bytes
          ..model = looking.model
          ..program = looking.program,
      );
      done = true;
    } catch (error) {
      _say('${looking.name} was not stored. ${_why(error)}');
    } finally {
      if (mounted) setState(() => _storing = null);
      draft.storing -= 1;
      draft.changed();
    }
    if (done && mounted) widget.onDone();
  }

  /// The order's folder a file of [kind] is kept in: 3D files, 2D files or
  /// G code, by its name, or the first there is.
  static OrderFileSection? _sectionFor(
    OrderFileKind kind,
    List<OrderFileSection> sections,
  ) {
    if (sections.isEmpty) return null;
    bool named(OrderFileSection s, List<String> words) =>
        words.any(s.name.toLowerCase().contains);
    final words = switch (kind) {
      OrderFileKind.model => const <String>['3d'],
      OrderFileKind.program => const <String>['g code', 'g-code', 'program'],
      _ => const <String>['2d', 'drawing'],
    };
    return sections.where((s) => named(s, words)).firstOrNull ?? sections.first;
  }

  void _say(String what) {
    if (mounted) showAppToast(context, what, kind: AppToastKind.error);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _top(),
        const SizedBox(height: 12),
        _header(),
        const SizedBox(height: 6),
        Expanded(child: _listing()),
      ],
    );
  }

  /// The file clicked, with its tick and cross; else the part's own, with a
  /// cross that takes it off; else what to do.
  Widget _top() {
    if (_reading != null) {
      return const _Frame(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final part = widget.part;
    final looking = _looking;
    if (looking != null) {
      final sending = _storing != null;
      return OrderFilePreview(
        file: looking,
        actions: [
          _Mark(
            key: const ValueKey<String>('part_file_cancel'),
            icon: CupertinoIcons.xmark,
            tooltip: 'Not this one',
            onPressed: sending ? null : _cancel,
          ),
          const SizedBox(width: 8),
          _Mark(
            key: const ValueKey<String>('part_file_upload'),
            icon: CupertinoIcons.checkmark_alt,
            tooltip: 'Upload as ${part.label}\'s file',
            onPressed: sending ? null : _upload,
            filled: true,
            busy: sending,
          ),
        ],
      );
    }
    final file = part.file;
    if (file != null) {
      return OrderFilePreview(
        file: file,
        actions: [
          _Mark(
            key: const ValueKey<String>('part_file_remove'),
            icon: CupertinoIcons.xmark,
            tooltip: 'Take ${file.name} off ${part.label}',
            onPressed: () => widget.draft.detachFromPart(part),
          ),
        ],
      );
    }
    return _Choose(part: part);
  }

  Widget _header() {
    final place = _place;
    final path = place?.path ?? '';
    final name = path.isEmpty
        ? 'Downloads'
        : path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty).lastOrNull ??
              path;
    return Row(
      children: [
        Icon(
          CupertinoIcons.folder,
          size: 19,
          color: SoftErpTheme.textSecondary,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Tooltip(
            message: path.isEmpty ? 'Where files arrive' : path,
            child: Text(
              name,
              key: const ValueKey<String>('watched_folder_name'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.textPrimary,
              ),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey<String>('watched_folder_change'),
          tooltip: 'Watch another folder',
          onPressed: _another,
          icon: const Icon(Icons.drive_file_move_outline, size: 20),
        ),
      ],
    );
  }

  Widget _listing() {
    final unread = _unread;
    if (unread != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_off_outlined,
              size: 34,
              color: SoftErpTheme.textSecondary,
            ),
            const SizedBox(height: 8),
            Text(
              unread,
              style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
            ),
            TextButton(
              onPressed: _another,
              child: const Text(
                'Choose a folder',
                style: TextStyle(fontSize: 14),
              ),
            ),
          ],
        ),
      );
    }
    final files = _files;
    if (files == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (files.isEmpty) {
      return Center(
        child: Text(
          'Nothing here yet',
          style: TextStyle(fontSize: 15, color: SoftErpTheme.textSecondary),
        ),
      );
    }
    final mine = widget.part.file;
    return ListView.builder(
      key: const ValueKey<String>('watched_folder_files'),
      itemCount: files.length,
      itemBuilder: (context, i) {
        final one = files[i];
        final kind = OrderFileKind.of(one.name);
        final chosen = mine != null && mine.name == one.name;
        final storing = _storing == one.path;
        // The one shown at the top.
        final shown =
            _lookingAt == one.path ||
            (_looking == null && _reading == null && chosen);
        return Material(
          color: shown
              ? SoftErpTheme.adaptFill(const Color(0xFFF1EDFF))
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            key: ValueKey<String>('watched_file_${one.name}'),
            borderRadius: BorderRadius.circular(10),
            onTap: _storing == null ? () => _look(one) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                children: [
                  Icon(kind.icon, size: 22, color: SoftErpTheme.textSecondary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          one.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            color: SoftErpTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${OrderFile.sizeLabel(one.size)} · '
                          '${folderFileAge(one.modified)}',
                          style: TextStyle(
                            fontSize: 13,
                            color: SoftErpTheme.textSecondary,
                          ),
                        ),
                        // On the file itself, while it goes to the server.
                        if (storing)
                          const UploadBarSlot(fileKey: '', storing: true)
                        else if (chosen)
                          UploadBarSlot(fileKey: mine.key),
                      ],
                    ),
                  ),
                  if (chosen && !storing)
                    Icon(
                      CupertinoIcons.checkmark_alt,
                      size: 20,
                      color: SoftErpTheme.accentDarkInk,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Where a part's file will be shown, before it has one: a title and an
/// information mark, not a sentence (owner, 2026-12-16).
class _Choose extends StatelessWidget {
  const _Choose({required this.part});

  final CncPartDraft part;

  @override
  Widget build(BuildContext context) => _Frame(
    key: const ValueKey<String>('part_file_choose'),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          Icons.file_open_outlined,
          size: 38,
          color: SoftErpTheme.textSecondary,
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Choose a file',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: SoftErpTheme.textPrimary,
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message:
                  'Click a file below to see it here. The tick uploads it '
                  'as ${part.label}\'s file.',
              child: Icon(
                CupertinoIcons.info_circle,
                key: const ValueKey<String>('part_file_choose_info'),
                size: 18,
                color: SoftErpTheme.textSecondary,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

/// A part's own column, opened by its pipeline button (owner, 2026-12-16):
/// what it goes through, and nothing of its file (one button, one window).
class PartPipelinePanel extends StatelessWidget {
  const PartPipelinePanel({super.key, required this.part, required this.setup});

  final CncPartDraft part;
  final CncOrderSetup setup;

  @override
  Widget build(BuildContext context) {
    final earlier = OrderPipeline.of(
      context.watch<WorkOrdersProvider>().workOrders,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
        Expanded(
          child: OrderPipelinePicker(
            key: ObjectKey(part),
            service: setup.pipelines,
            choice: part.pipelineChoice,
            machines: setup.machines,
            earlier: earlier,
          ),
        ),
      ],
    );
  }
}

/// The box at the top of a part's Upload, the height of a preview.
class _Frame extends StatelessWidget {
  const _Frame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    height: OrderFilePreview.height,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: SoftErpTheme.cardSurface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: SoftErpTheme.border),
    ),
    child: child,
  );
}

/// A tick or a cross beside a shown file's name.
class _Mark extends StatelessWidget {
  const _Mark({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.filled = false,
    this.busy = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool filled;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final ink = filled ? Colors.white : SoftErpTheme.textPrimary;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: filled ? SoftErpTheme.accent : SoftErpTheme.cardSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: filled
              ? BorderSide.none
              : BorderSide(color: SoftErpTheme.border),
        ),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 38,
            height: 34,
            child: Center(
              child: busy
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: ink,
                      ),
                    )
                  : Icon(icon, size: 19, color: ink),
            ),
          ),
        ),
      ),
    );
  }
}
