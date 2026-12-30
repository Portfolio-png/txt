import 'dart:async';

import 'package:camera/camera.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/soft_erp_theme.dart';
import 'cnc_order_part_panel.dart';

/// Where the camera's photos come from: the phone's back camera, or a
/// stand-in in tests (the plugin needs a real device). Copied from the
/// challan phone app (apps/challan_mobile/lib/photos/capture_source.dart).
abstract class ReportCaptureSource {
  /// Readies the camera. Answers why not, or null when it is ready.
  Future<String?> open();

  /// The live view, filling what it is given.
  Widget preview(BuildContext context);

  /// One photo's bytes, or null when none was taken.
  Future<Uint8List?> take();

  /// How far the camera zooms, or null when it cannot. 1.0 is no zoom.
  Future<({double min, double max})?> zoomRange();

  Future<void> setZoom(double level);

  Future<void> close();
}

/// The phone's back camera, through the `camera` plugin.
class PhoneCaptureSource implements ReportCaptureSource {
  CameraController? _controller;

  @override
  Future<String?> open() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) return 'This device has no camera the app can use.';
      final back = cameras.firstWhere(
        (camera) => camera.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        back,
        ResolutionPreset.high,
        // A photo, not a video: no microphone permission to ask for.
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );
      await controller.initialize();
      _controller = controller;
      return null;
    } on CameraException catch (error) {
      return error.code == 'CameraAccessDenied'
          ? 'Camera access is off for this app. Turn it on in Settings.'
          : (error.description ?? 'The camera could not start.');
    }
  }

  @override
  Widget preview(BuildContext context) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const ColoredBox(color: Colors.black);
    }
    // Cover the screen like the system camera does, cropping rather than
    // letterboxing.
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: controller.value.previewSize?.height ?? 1,
          height: controller.value.previewSize?.width ?? 1,
          child: CameraPreview(controller),
        ),
      ),
    );
  }

  @override
  Future<Uint8List?> take() async {
    final controller = _controller;
    if (controller == null || controller.value.isTakingPicture) return null;
    final shot = await controller.takePicture();
    return shot.readAsBytes();
  }

  @override
  Future<({double min, double max})?> zoomRange() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return null;
    try {
      final min = await controller.getMinZoomLevel();
      final max = await controller.getMaxZoomLevel();
      return max > min ? (min: min, max: max) : null;
    } on CameraException {
      return null;
    }
  }

  @override
  Future<void> setZoom(double level) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    try {
      await controller.setZoomLevel(level);
    } on CameraException {
      // A zoom the lens refused leaves it where it was.
    }
  }

  @override
  Future<void> close() async {
    final controller = _controller;
    _controller = null;
    await controller?.dispose();
  }
}

/// Photos already on the device, picked from its files.
typedef ReportFolderPicker = Future<List<PickedOrderFile>> Function();

Future<List<PickedOrderFile>> _pickFromFolder() async {
  final files = await openFiles(
    acceptedTypeGroups: const <XTypeGroup>[
      XTypeGroup(
        label: 'Photos',
        extensions: <String>['jpg', 'jpeg', 'png', 'heic', 'webp'],
      ),
    ],
  );
  return [
    for (final f in files)
      PickedOrderFile(name: f.name, bytes: await f.readAsBytes()),
  ];
}

/// Whether Add photo opens the camera here: an Android or iOS phone or
/// tablet. The PC and the Mac keep the file picker.
bool get reportCameraHere =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// The camera a report's Add photo opens on a phone or tablet (owner,
/// 2026-12-28; Figma Mumbai 27–29). Camera first; the folder at the top left
/// for photos already on the device; › at the top right keeps the shot and
/// takes the next; Add at the bottom right goes back with every photo.
/// Back closes it, keeping the photos already kept.
class ReportCameraScreen extends StatefulWidget {
  const ReportCameraScreen({
    super.key,
    required this.title,
    this.source,
    this.pickFromFolder,
  });

  /// What the photos are for: "SO-1042 · Flange shaft · Turning".
  final String title;
  final ReportCaptureSource? source;
  final ReportFolderPicker? pickFromFolder;

  /// Opens the camera; answers the photos kept, in order (empty when none).
  static Future<List<PickedOrderFile>> open(
    BuildContext context, {
    required String title,
    ReportCaptureSource? source,
    ReportFolderPicker? pickFromFolder,
  }) async {
    final kept = await Navigator.of(context, rootNavigator: true)
        .push<List<PickedOrderFile>>(
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => ReportCameraScreen(
              title: title,
              source: source,
              pickFromFolder: pickFromFolder,
            ),
          ),
        );
    return kept ?? const <PickedOrderFile>[];
  }

  @override
  State<ReportCameraScreen> createState() => _ReportCameraScreenState();
}

class _ReportCameraScreenState extends State<ReportCameraScreen> {
  late final ReportCaptureSource _source =
      widget.source ?? PhoneCaptureSource();
  bool _opening = true;
  String? _cameraError;
  ({double min, double max})? _zoom;
  double _zoomAt = 1;

  final List<PickedOrderFile> _kept = <PickedOrderFile>[];

  /// The shot just taken, waiting for › or Add.
  Uint8List? _shot;
  bool _busy = false;
  String? _error;
  int _taken = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    final error = await _source.open();
    final zoom = error == null ? await _source.zoomRange() : null;
    if (!mounted) return;
    setState(() {
      _opening = false;
      _cameraError = error;
      _zoom = zoom;
    });
  }

  @override
  void dispose() {
    unawaited(_source.close());
    super.dispose();
  }

  String _nameOf() {
    _taken += 1;
    final at = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'photo-${at.year}${two(at.month)}${two(at.day)}-'
        '${two(at.hour)}${two(at.minute)}${two(at.second)}-$_taken.jpg';
  }

  Future<void> _shoot() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await _source.take();
      if (!mounted) return;
      setState(() {
        _shot = bytes;
        _error = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = 'The photo was not taken: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Keeps the shot on screen, if any, and goes back to the camera.
  void _keepShot() {
    final shot = _shot;
    if (shot == null) return;
    setState(() {
      _kept.add(PickedOrderFile(name: _nameOf(), bytes: shot));
      _shot = null;
    });
  }

  void _retake() => setState(() => _shot = null);

  Future<void> _folder() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final picked = await (widget.pickFromFolder ?? _pickFromFolder)();
      if (!mounted || picked.isEmpty) return;
      setState(() {
        // A shot waiting on screen is kept first: it was taken first.
        final shot = _shot;
        if (shot != null) {
          _kept.add(PickedOrderFile(name: _nameOf(), bytes: shot));
          _shot = null;
        }
        _kept.addAll(picked);
        _error = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = 'The photos could not be opened.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _add() {
    _keepShot();
    Navigator.of(context).pop(List<PickedOrderFile>.of(_kept));
  }

  Future<void> _setZoom(double level) async {
    setState(() => _zoomAt = level);
    await _source.setZoom(level);
  }

  int get _count => _kept.length + (_shot == null ? 0 : 1);

  @override
  Widget build(BuildContext context) {
    final shot = _shot;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Back closes the camera; the photos already kept stay.
        Navigator.of(context).pop(List<PickedOrderFile>.of(_kept));
      },
      child: Scaffold(
        key: const ValueKey<String>('report_camera'),
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (shot != null)
              Image.memory(
                shot,
                key: const ValueKey<String>('report_camera_shot'),
                fit: BoxFit.contain,
              )
            else if (_opening)
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              )
            else if (_cameraError != null)
              _CameraOff(message: _cameraError!)
            else
              _source.preview(context),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                child: Column(
                  children: [
                    _topBar(),
                    const Spacer(),
                    if (_error != null) _ErrorLine(text: _error!),
                    if (shot == null && _zoom != null) _zoomPills(),
                    const SizedBox(height: 16),
                    shot == null ? _shootBar() : _reviewBar(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    return Row(
      children: [
        _RoundButton(
          key: const ValueKey<String>('report_camera_folder'),
          icon: Icons.folder_open_outlined,
          tooltip: 'Photos on this device',
          onTap: _busy ? null : _folder,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(128),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Text(
                widget.title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        _RoundButton(
          key: const ValueKey<String>('report_camera_next'),
          icon: Icons.chevron_right_rounded,
          tooltip: _shot == null
              ? 'Take a photo first'
              : 'Keep it and take the next',
          onTap: _shot == null || _busy ? null : _keepShot,
        ),
      ],
    );
  }

  Widget _zoomPills() {
    final zoom = _zoom!;
    final levels = <double>[1, if (zoom.max >= 2) 2];
    if (levels.length < 2) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.black.withAlpha(115),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final level in levels)
            GestureDetector(
              key: ValueKey<String>('report_camera_zoom_${level.toInt()}'),
              onTap: () => _setZoom(level.clamp(zoom.min, zoom.max)),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _zoomAt == level
                      ? Colors.white.withAlpha(64)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  '${level.toInt()}×',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _shootBar() {
    final canShoot = !_busy && !_opening && _cameraError == null;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: _kept.isEmpty
                ? const SizedBox.shrink()
                : _Stack(photos: _kept),
          ),
        ),
        Semantics(
          button: true,
          label: 'Take photo',
          child: GestureDetector(
            key: const ValueKey<String>('report_camera_shutter'),
            onTap: canShoot ? _shoot : null,
            child: Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 4),
              ),
              padding: const EdgeInsets.all(6),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: canShoot ? Colors.white : Colors.white38,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: _AddButton(
              count: _count,
              onTap: _count == 0 || _busy ? null : _add,
            ),
          ),
        ),
      ],
    );
  }

  Widget _reviewBar() {
    return Row(
      children: [
        _PillButton(
          key: const ValueKey<String>('report_camera_retake'),
          icon: Icons.replay_rounded,
          label: 'Retake',
          onTap: _busy ? null : _retake,
        ),
        const Spacer(),
        _AddButton(count: _count, onTap: _busy ? null : _add),
      ],
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: onTap == null ? 0.35 : 1,
        child: Material(
          color: Colors.black.withAlpha(115),
          shape: CircleBorder(
            side: BorderSide(color: Colors.white.withAlpha(64)),
          ),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 52,
              height: 52,
              child: Icon(icon, color: Colors.white, size: 28),
            ),
          ),
        ),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.35 : 1,
      child: Material(
        color: filled ? SoftErpTheme.accent : Colors.black.withAlpha(128),
        borderRadius: BorderRadius.circular(28),
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 20, 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white, size: 22),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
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

class _AddButton extends StatelessWidget {
  const _AddButton({required this.count, required this.onTap});

  final int count;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => _PillButton(
    key: const ValueKey<String>('report_camera_add'),
    icon: Icons.check_rounded,
    label: count == 0 ? 'Add' : 'Add $count',
    onTap: onTap,
    filled: true,
  );
}

/// The photos kept so far, as a small stack with their count.
class _Stack extends StatelessWidget {
  const _Stack({required this.photos});

  final List<PickedOrderFile> photos;

  @override
  Widget build(BuildContext context) {
    final shown = photos.length > 3
        ? photos.sublist(photos.length - 3)
        : photos;
    return SizedBox(
      key: const ValueKey<String>('report_camera_kept'),
      width: 84,
      height: 76,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = 0; i < shown.length; i++)
            Positioned(
              left: i * 6.0,
              top: 12 - i * 4.0,
              child: Container(
                width: 60,
                height: 60,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white, width: 2),
                ),
                child: Image.memory(shown[i].bytes, fit: BoxFit.cover),
              ),
            ),
          Positioned(
            left: 52,
            top: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: SoftErpTheme.accent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '${photos.length}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CameraOff extends StatelessWidget {
  const _CameraOff({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.no_photography_outlined,
              color: Colors.white70,
              size: 48,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.black.withAlpha(160),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 14),
      ),
    );
  }
}
