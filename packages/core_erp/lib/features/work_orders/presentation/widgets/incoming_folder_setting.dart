import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/labelled_field.dart';
import '../../data/watched_folder.dart';

/// Settings › Incoming Files (owner, 2026-12-16): the folder on this computer
/// that a part's Upload lists, Downloads unless another is chosen. Kept for
/// this computer, whoever signs in.
class IncomingFolderSetting extends StatefulWidget {
  const IncomingFolderSetting({super.key, this.folder, this.pickFolder});

  /// This computer's own when null.
  final WatchedFolder? folder;

  /// The system's own folder dialog when null.
  final Future<String?> Function()? pickFolder;

  @override
  State<IncomingFolderSetting> createState() => _IncomingFolderSettingState();
}

class _IncomingFolderSettingState extends State<IncomingFolderSetting> {
  late final WatchedFolder _folder = widget.folder ?? LocalWatchedFolder();
  FolderPlace? _place;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    final place = await _folder.where();
    if (mounted) setState(() => _place = place);
  }

  Future<void> _set(String? path) async {
    setState(() => _busy = true);
    try {
      await _folder.choose(path);
      await _read();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose() async {
    final pick =
        widget.pickFolder ??
        () => getDirectoryPath(
          initialDirectory: _place?.path,
          confirmButtonText: 'Watch',
        );
    final path = await pick();
    if (path == null || path.trim().isEmpty || !mounted) return;
    await _set(path);
  }

  @override
  Widget build(BuildContext context) {
    final place = _place;
    final path = place?.path;
    return LabelledField(
      label: 'Watched Folder',
      actions: [
        Tooltip(
          message:
              'Files that arrive here are listed when a part\'s file is '
              'uploaded in New Order. Where a browser or WhatsApp saves '
              'files is set in that app.',
          child: Icon(
            CupertinoIcons.info_circle,
            size: 18,
            color: SoftErpTheme.textSecondary,
          ),
        ),
      ],
      child: Row(
        children: [
          Expanded(
            child: Container(
              key: const ValueKey<String>('incoming_folder_path'),
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: SoftErpTheme.cardSurface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: SoftErpTheme.border),
              ),
              child: Row(
                children: [
                  Icon(
                    CupertinoIcons.folder,
                    size: 18,
                    color: SoftErpTheme.textSecondary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      place == null
                          ? ''
                          : path == null
                          ? 'No Downloads folder here'
                          : place.chosen
                          ? path
                          : 'Downloads · $path',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        color: SoftErpTheme.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          AppButton(
            key: const ValueKey<String>('incoming_folder_choose'),
            label: 'Choose',
            variant: AppButtonVariant.secondary,
            isLoading: _busy,
            onPressed: _busy ? null : _choose,
          ),
          if (place?.chosen ?? false) ...[
            const SizedBox(width: 8),
            Tooltip(
              message: 'Watch Downloads again',
              child: AppButton(
                key: const ValueKey<String>('incoming_folder_downloads'),
                label: 'Downloads',
                variant: AppButtonVariant.secondary,
                onPressed: _busy ? null : () => _set(null),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
