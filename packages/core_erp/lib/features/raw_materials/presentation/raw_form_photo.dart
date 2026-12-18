import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../../core/services/entity_photos.dart';
import '../../../core/theme/soft_erp_theme.dart';
import '../../../core/widgets/mini_photo.dart';

/// Opens the file picker for a rivet's or spring's photo.
Future<XFile?> pickRawFormPhoto() => openFile(
  acceptedTypeGroups: const [
    XTypeGroup(label: 'Images', extensions: ['png', 'jpg', 'jpeg', 'webp']),
  ],
);

/// A rivet's or spring's photo (owner, 2026-12-18: "give a way to add
/// photo"). Saved: the item's own photo slot — add, replace, take it on the
/// phone. New: a photo picked now, held by the form and put on the item once
/// it is saved, since a record that does not exist yet has nowhere to keep
/// it.
///
/// [large] fills the drawing's place (an Other spring, known by its photo);
/// otherwise a square beside the item name.
class RawFormPhoto extends StatelessWidget {
  const RawFormPhoto({
    super.key,
    required this.keyPrefix,
    required this.noun,
    required this.itemId,
    required this.name,
    required this.stagedBytes,
    required this.onPick,
    required this.onDrop,
    this.large = false,
  });

  /// 'rivet' or 'spring': the keys are `$keyPrefix-photo`, `-photo-pick`
  /// and `-photo-drop`.
  final String keyPrefix;
  final String noun;

  /// The saved item, or null while it is new.
  final int? itemId;
  final String name;
  final Uint8List? stagedBytes;
  final VoidCallback onPick;
  final VoidCallback onDrop;
  final bool large;

  static const double squareSize = 120;

  @override
  Widget build(BuildContext context) {
    if (!large) {
      return SizedBox.square(dimension: squareSize, child: _slot(context, squareSize, squareSize));
    }
    return AspectRatio(
      aspectRatio: 1.08,
      child: LayoutBuilder(
        builder: (context, box) => _slot(context, box.maxWidth, box.maxHeight),
      ),
    );
  }

  Widget _slot(BuildContext context, double width, double height) {
    if (!MiniPhoto.isAvailable(context)) {
      // Drawn off, with the reason, rather than left out.
      return Tooltip(
        message: 'Photos are not kept in this window',
        child: _frame(
          _PhotoHint(
            icon: Icons.no_photography_outlined,
            text: large ? 'Photos are not kept in this window.' : 'Photo',
            large: large,
          ),
        ),
      );
    }
    final id = itemId;
    if (id != null) {
      return MiniPhoto(
        key: ValueKey<String>('$keyPrefix-photo'),
        owner: PhotoOwner.item,
        id: '$id',
        size: width,
        height: height,
        fit: large ? BoxFit.contain : BoxFit.cover,
        what: '$noun photo',
        label: large ? 'Add the $noun’s photo' : 'Photo',
        note: 'for $noun $name',
      );
    }
    final bytes = stagedBytes;
    return Tooltip(
      message: bytes == null
          ? 'Add a photo: it is saved with the $noun'
          : 'Saved with the $noun. Click to pick another',
      child: _frame(
        InkWell(
          key: ValueKey<String>('$keyPrefix-photo-pick'),
          borderRadius: BorderRadius.circular(14),
          onTap: onPick,
          child: bytes == null
              ? _PhotoHint(
                  icon: Icons.add_a_photo_outlined,
                  text: large
                      ? 'Add the $noun’s photo\nIt is saved with the $noun.'
                      : 'Photo',
                  large: large,
                )
              : Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Padding(
                      padding: EdgeInsets.all(large ? 8 : 4),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.memory(
                          bytes,
                          fit: large ? BoxFit.contain : BoxFit.cover,
                        ),
                      ),
                    ),
                    Positioned(
                      right: large ? 8 : 4,
                      top: large ? 8 : 4,
                      child: IconButton.filledTonal(
                        key: ValueKey<String>('$keyPrefix-photo-drop'),
                        tooltip: 'Take this photo out',
                        visualDensity: large ? null : VisualDensity.compact,
                        onPressed: onDrop,
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ),
                  ],
                ),
        ),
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
  const _PhotoHint({required this.icon, required this.text, required this.large});

  final IconData icon;
  final String text;
  final bool large;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: large ? 48 : 32, color: SoftErpTheme.accentInk),
          SizedBox(height: large ? 12 : 6),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: large ? 15 : 14,
              fontWeight: FontWeight.w600,
              color: SoftErpTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
