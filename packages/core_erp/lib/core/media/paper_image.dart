import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/socket_service.dart';
import 'file_cache.dart';

/// A stored picture, drawn from this computer when it is kept here — at once,
/// also offline — and downloaded once otherwise ([FileCache]).
///
/// Use it wherever a stored photo is shown by its link: a signed link is new
/// on every read, so `Image.network` downloaded the same photo again on every
/// launch and showed nothing offline.
class PaperImage extends StatefulWidget {
  const PaperImage({
    super.key,
    required this.url,
    this.cacheKey,
    this.bytes,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.errorBuilder,
    this.placeholder,
  });

  /// From bytes held on this computer (a photo saved here, not sent yet).
  const PaperImage.memory(
    Uint8List this.bytes, {
    super.key,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.errorBuilder,
  }) : url = '',
       cacheKey = null,
       placeholder = null;

  /// Where to download it from when it is not kept here.
  final String url;

  /// What it is kept under: a stored asset's key ([FileCache.assetKey]) —
  /// else its link without the signature ([FileCache.keyOfUrl]).
  final String? cacheKey;

  final Uint8List? bytes;
  final double? width;
  final double? height;
  final BoxFit fit;
  final ImageErrorWidgetBuilder? errorBuilder;

  /// Drawn while it is read or downloaded; empty by default.
  final Widget? placeholder;

  @override
  State<PaperImage> createState() => _PaperImageState();
}

class _PaperImageState extends State<PaperImage> {
  Uint8List? _bytes;
  bool _failed = false;
  String? _asked;

  String get _key => widget.cacheKey ?? FileCache.keyOfUrl(widget.url);

  @override
  void initState() {
    super.initState();
    SocketService.instance.streamLive.addListener(_onStreamLive);
    _ask();
  }

  @override
  void dispose() {
    SocketService.instance.streamLive.removeListener(_onStreamLive);
    super.dispose();
  }

  void _onStreamLive() {
    if (!mounted || !_failed) return;
    if (SocketService.instance.streamLive.value) {
      _asked = null;
      setState(() => _failed = false);
      _ask();
    }
  }

  @override
  void didUpdateWidget(PaperImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url || old.cacheKey != widget.cacheKey || old.bytes != widget.bytes) {
      _ask();
    }
  }

  void _ask() {
    if (widget.bytes != null) return;
    final key = _key;
    if (key.isEmpty && widget.url.isEmpty) {
      _failed = true;
      return;
    }
    // Drawn at once from memory; the disk or the network only on a miss.
    final hot = FileCache.instance.peek(key);
    if (hot != null) {
      _bytes = hot;
      _failed = false;
      _asked = key;
      return;
    }
    if (_asked == key && _bytes != null) return;
    _asked = key;
    _failed = false;
    FileCache.instance.fetch(key, widget.url).then((bytes) {
      if (!mounted || _asked != key) return;
      setState(() {
        _bytes = bytes;
        _failed = bytes == null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final bytes = widget.bytes ?? _bytes;
    if (bytes == null) {
      if (_failed) {
        final error = widget.errorBuilder;
        return error != null
            ? error(context, 'not available', null)
            : SizedBox(width: widget.width, height: widget.height);
      }
      return widget.placeholder ?? SizedBox(width: widget.width, height: widget.height);
    }
    final box = [widget.width, widget.height].whereType<double>().fold<double>(0, (a, b) => a > b ? a : b);
    return Image.memory(
      bytes,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      gaplessPlayback: true,
      // Decoded near the size it is drawn (twice, for a sharp screen).
      cacheWidth: box.isFinite && box > 0 ? (box * 2).round() : null,
      errorBuilder: widget.errorBuilder,
    );
  }
}
