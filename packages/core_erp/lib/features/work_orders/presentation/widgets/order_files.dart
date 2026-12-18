import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:printing/printing.dart';

import '../../../../core/media/cad_3d_viewer.dart';
import '../../../../core/media/cad_model.dart';
import '../../../../core/media/cnc_program.dart';
import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/upload_bar.dart';
import '../../domain/work_order_models.dart';
import 'cnc_file_widgets.dart';
import 'rename_in_place.dart';

/// What a file is, told from its extension alone (owner, 2026-12-15: "the 3D
/// document will be recognized from the extension it has").
enum OrderFileKind {
  /// A part in three dimensions: an order has a part for each.
  model(Icons.view_in_ar_outlined),

  /// A flat drawing this app can draw.
  drawing(Icons.architecture_rounded),
  program(Icons.code_rounded),
  image(Icons.image_outlined),
  pdf(Icons.picture_as_pdf_outlined),
  other(Icons.insert_drive_file_outlined);

  const OrderFileKind(this.icon);

  final IconData icon;

  static const Set<String> _models = <String>{
    'step', 'stp', 'x_t', 'x_b', 'xmt_txt', 'xmt_bin', //
    'stl', 'obj', '3mf', 'iges', 'igs', 'glb', 'gltf',
  };
  static const Set<String> _images = <String>{'png', 'jpg', 'jpeg', 'webp'};

  /// What a part's 3D file can be.
  static List<String> get modelExtensions => _models.toList();

  /// Everything the server keeps, as the file dialog offers it.
  static final List<String> extensions = <String>[
    ..._models, 'dxf', 'dwg', 'pdf', ..._images, //
    ...CncProgram.extensions, 'csv', 'doc', 'docx', 'xls', 'xlsx',
  ];

  static String extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  static OrderFileKind of(String name) {
    final ext = extensionOf(name);
    if (_models.contains(ext)) return model;
    if (ext == 'dxf') return drawing;
    if (CncProgram.extensions.contains(ext) || ext == 'csv') return program;
    if (_images.contains(ext)) return image;
    return ext == 'pdf' ? pdf : other;
  }
}

/// One of an order's files as a window shows it: the file, and what it read
/// as once its bytes are here.
class OrderFile {
  OrderFile({
    required this.sectionId,
    required this.name,
    required this.size,
    this.id = 0,
    this.key = '',
    Uint8List? bytes,
  }) : kind = OrderFileKind.of(name) {
    if (bytes != null) read(bytes);
  }

  /// 0 until the order it is on is taken.
  /// The server's, once kept: a file just added to a taken order is given
  /// it then.
  int id;
  final int sectionId;

  /// Changed by [renamed]'s rules: its extension never is.
  String name;
  final int size;
  final OrderFileKind kind;

  /// Where it is stored; empty until it is.
  String key;
  Uint8List? bytes;
  CadModel? model;
  CncProgram? program;

  /// Its bytes could not be had.
  bool failed = false;

  void read(Uint8List from) {
    bytes = from;
    failed = false;
    switch (kind) {
      case OrderFileKind.model || OrderFileKind.drawing:
        model = CadModel.parse(from, fileName: name);
      case OrderFileKind.program:
        final read = CncProgram.parse(from, fileName: name);
        program = read.isText ? read : null;
      case _:
    }
  }

  /// [name] without its extension: what is typed to rename it.
  String get stem => _split(name).$1;

  /// What it is called once [typed] is given to it: the extension it came
  /// with stays, typed or not, as the server keeps it.
  String renamed(String typed) {
    final end = _split(name).$2;
    final text = typed.trim();
    return text.toLowerCase().endsWith(end.toLowerCase())
        ? '${text.substring(0, text.length - end.length).trim()}$end'
        : '$text$end';
  }

  static (String, String) _split(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 1 ? (name, '') : (name.substring(0, dot), name.substring(dot));
  }

  OrderFileRecord toRecord() => OrderFileRecord(
    sectionId: sectionId,
    fileKey: key,
    fileName: name,
    sizeBytes: size,
  );

  static String sizeLabel(int bytes) => switch (bytes) {
    < 1000 => '$bytes B',
    < 1000000 => '${(bytes / 1000).toStringAsFixed(0)} KB',
    _ => '${(bytes / 1000000).toStringAsFixed(1)} MB',
  };
}

/// Renames a file; answers why it could not, or null when done.
typedef OrderFileRename =
    Future<String?> Function(OrderFile file, String typed);

/// A folder's files in rows, each a small picture over its name, as a folder
/// is looked at on the computer. [add] comes after the last one.
class OrderFileGrid extends StatelessWidget {
  const OrderFileGrid({
    super.key,
    required this.files,
    required this.shown,
    required this.onOpen,
    this.onRename,
    this.onRemove,
    this.add,
  });

  static const double _least = 88;
  static const double _gap = 8;
  static const double pictureHeight = 62;

  final List<OrderFile> files;

  /// The file being previewed, marked among the others.
  final OrderFile? shown;
  final ValueChanged<OrderFile> onOpen;
  final OrderFileRename? onRename;
  final ValueChanged<OrderFile>? onRemove;
  final Widget? add;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final across = math.max(3, (box.maxWidth + _gap) ~/ (_least + _gap));
      final width = (box.maxWidth - _gap * (across - 1)) / across;
      return Wrap(
        spacing: _gap,
        runSpacing: 10,
        children: [
          for (final file in files)
            SizedBox(
              key: ObjectKey(file),
              // A hair under, so rounding never sends the last one down.
              width: width - 0.01,
              child: _OrderFileTile(
                file: file,
                chosen: identical(file, shown),
                onTap: () => onOpen(file),
                onRename: onRename == null
                    ? null
                    : (typed) => onRename!(file, typed),
                onRemove: onRemove == null ? null : () => onRemove!(file),
              ),
            ),
          ?add,
        ],
      );
    },
  );
}

class _OrderFileTile extends StatelessWidget {
  const _OrderFileTile({
    required this.file,
    required this.chosen,
    required this.onTap,
    required this.onRename,
    required this.onRemove,
  });

  final OrderFile file;
  final bool chosen;
  final VoidCallback onTap;
  final Future<String?> Function(String typed)? onRename;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 14, color: SoftErpTheme.textPrimary);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: OrderFileGrid.pictureHeight,
          child: Tooltip(
            message: '${file.name} · ${OrderFile.sizeLabel(file.size)}',
            child: Material(
              color: SoftErpTheme.cardSurface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(
                  color: chosen ? SoftErpTheme.accent : SoftErpTheme.border,
                  width: chosen ? 2 : 1,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: ValueKey<String>('order_file_${file.name}'),
                onTap: onTap,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: _picture(),
                        ),
                      ),
                    ),
                    // On the file itself while it goes to the server.
                    Positioned(
                      left: 7,
                      right: 7,
                      bottom: 6,
                      child: UploadBar(fileKey: file.key),
                    ),
                    if (onRemove != null)
                      Positioned(
                        top: 3,
                        right: 3,
                        child: OrderFileClose(
                          key: ValueKey<String>(
                            'order_file_remove_${file.name}',
                          ),
                          tooltip: 'Remove ${file.name}',
                          onPressed: onRemove!,
                          size: 20,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 2),
        if (onRename case final rename?)
          RenameInPlace(
            key: ValueKey<String>('order_file_name_${file.name}'),
            text: file.stem,
            shown: file.name,
            style: style,
            textAlign: TextAlign.center,
            onRename: rename,
          )
        else
          Text(
            file.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: style,
          ),
      ],
    );
  }

  Widget _picture() {
    final model = file.model;
    final bytes = file.bytes;
    if (model != null && model.hasGeometry) {
      // The viewer's own edge and the room inside it fall outside the tile:
      // the part has all of it.
      return LayoutBuilder(
        builder: (context, box) => IgnorePointer(
          child: OverflowBox(
            minWidth: box.maxWidth + 24,
            maxWidth: box.maxWidth + 24,
            minHeight: 0,
            maxHeight: double.infinity,
            child: Cad3dViewer(
              model: model,
              height: box.maxHeight,
              showHeader: false,
              showFooter: false,
              allowFullScreen: false,
            ),
          ),
        ),
      );
    }
    if (file.kind == OrderFileKind.image && bytes != null) {
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        cacheWidth: 360,
        errorBuilder: (_, _, _) => _sign(),
      );
    }
    return _sign();
  }

  Widget _sign() => Center(
    child: Icon(
      file.failed ? Icons.cloud_off_outlined : file.kind.icon,
      size: 28,
      color: SoftErpTheme.textSecondary,
    ),
  );
}

/// A small × on top of a picture.
class OrderFileClose extends StatelessWidget {
  const OrderFileClose({
    super.key,
    required this.tooltip,
    required this.onPressed,
    this.size = 24,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      constraints: BoxConstraints.tightFor(width: size, height: size),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: SoftErpTheme.cardSurface,
        foregroundColor: SoftErpTheme.textPrimary,
        side: BorderSide(color: SoftErpTheme.border),
      ),
      icon: Icon(Icons.close_rounded, size: size * 0.62),
    ),
  );
}

/// The file clicked on, shown small over the folders and not over the window
/// (owner, 2026-12-15: "don't make this preview bigger, keep it smaller"):
/// what it can be looked at with is in its corner, and its name under it.
class OrderFilePreview extends StatelessWidget {
  const OrderFilePreview({
    super.key,
    required this.file,
    this.onClose,
    this.closeTooltip = 'Close the preview',
    this.onRetry,
    this.actions = const <Widget>[],
  });

  static const double height = 190;

  final OrderFile file;

  /// No close in its corner when null.
  final VoidCallback? onClose;
  final String closeTooltip;

  /// Asks for the file again after it could not be had.
  final VoidCallback? onRetry;

  /// Buttons at the end of its name's line.
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final onClose = this.onClose;
    final close = onClose == null
        ? null
        : OrderFileClose(
            key: const ValueKey<String>('order_file_preview_close'),
            tooltip: closeTooltip,
            onPressed: onClose,
            size: 28,
          );
    final model = file.model;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          key: const ValueKey<String>('order_file_preview'),
          height: height,
          // Another file is another picture, looked at from the start.
          child: KeyedSubtree(
            key: ObjectKey(file),
            child: model != null && model.hasGeometry
                ? Cad3dViewer(
                    model: model,
                    // It keeps 10 above and below the drawing.
                    height: height - 22,
                    showHeader: false,
                    showFooter: false,
                    // Its tools, with a full screen, close or not.
                    corner: close ?? const SizedBox.shrink(),
                  )
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: SoftErpTheme.cardSurface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: SoftErpTheme.border),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(11),
                      child: Stack(
                        children: [
                          Positioned.fill(child: _body()),
                          if (close != null)
                            Positioned(top: 6, right: 6, child: close),
                        ],
                      ),
                    ),
                  ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      file.name,
                      key: const ValueKey<String>('order_file_preview_name'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                  ),
                  ...actions,
                ],
              ),
              UploadBarSlot(fileKey: file.key),
            ],
          ),
        ),
        Divider(height: 1, color: SoftErpTheme.border),
      ],
    );
  }

  /// Whether [file] can be drawn here: a model with a shape, a program, a
  /// picture or a PDF. Anything else has no preview.
  static bool canShow(OrderFile file) =>
      (file.model?.hasGeometry ?? false) ||
      file.program != null ||
      file.kind == OrderFileKind.image ||
      file.kind == OrderFileKind.pdf;

  Widget _body() {
    final bytes = file.bytes;
    if (file.failed) {
      return _said(
        'It could not be read from the server',
        action: onRetry == null
            ? null
            : TextButton(
                key: const ValueKey<String>('order_file_retry'),
                onPressed: onRetry,
                child: const Text('Try again', style: TextStyle(fontSize: 14)),
              ),
      );
    }
    if (bytes == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (file.program case final program?) {
      return CncProgramListing(program: program);
    }
    return switch (file.kind) {
      OrderFileKind.image => InteractiveViewer(
        maxScale: 8,
        child: Image.memory(
          bytes,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => _said('This picture cannot be read'),
        ),
      ),
      OrderFileKind.pdf => PdfPreview(
        build: (_) => bytes,
        useActions: false,
        canDebug: false,
        loadingWidget: const CircularProgressIndicator(strokeWidth: 2),
        onError: (_, _) => _said('This PDF cannot be read'),
        pdfFileName: file.name,
      ),
      _ => _said('No preview · ${OrderFile.sizeLabel(file.size)}'),
    };
  }

  Widget _said(String what, {Widget? action}) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(file.kind.icon, size: 40, color: SoftErpTheme.textSecondary),
        const SizedBox(height: 10),
        Text(
          what,
          style: TextStyle(fontSize: 14, color: SoftErpTheme.textSecondary),
        ),
        ?action,
      ],
    ),
  );
}
