import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// Cached list cells stay mounted beyond the viewport. TickerMode also
/// detaches Flutter's multi-frame image listener while retaining its frame.
class VisibleMedia extends StatefulWidget {
  const VisibleMedia({super.key, required this.child});
  final Widget child;

  @override
  State<VisibleMedia> createState() => _VisibleMediaState();
}

class _VisibleMediaState extends State<VisibleMedia> {
  final _key = UniqueKey();
  bool _visible = false;

  void _changed(VisibilityInfo info) {
    final visible = !info.visibleBounds.isEmpty;
    if (mounted && visible != _visible) setState(() => _visible = visible);
  }

  @override
  void dispose() {
    VisibilityDetectorController.instance.forget(_key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VisibilityDetector(
    key: _key,
    onVisibilityChanged: _changed,
    child: TickerMode(
      enabled: _visible && (ModalRoute.isCurrentOf(context) ?? true),
      child: widget.child,
    ),
  );
}

/// Avoid a visibility observer on ordinary JPEGs and static stickers.
bool _animated(Uint8List bytes) {
  if (bytes.length < 3) return false;
  if (bytes[0] == 71 && bytes[1] == 73 && bytes[2] == 70) return true;
  // Animated WebP uses the animation flag of the VP8X extended header.
  if (bytes.length > 20 && bytes[0] == 82 && bytes[15] == 88) {
    return bytes[20] & 2 != 0;
  }
  if (bytes.length < 33 || bytes[0] != 137 || bytes[1] != 80) return false;
  // An animated PNG has an acTL chunk before its first IDAT.
  final data = ByteData.sublistView(bytes);
  for (int i = 8; i + 12 <= bytes.length; i += 12 + data.getUint32(i)) {
    final type = data.getUint32(i + 4);
    if (type == 0x6163544c) return true;
    if (type == 0x49444154) break;
  }
  return false;
}

/// Decode to the actual physical pixel bounds, preserving aspect ratio.
/// Zoomable viewers keep extra detail up to the existing 2048-pixel limit.
class MediaImage extends StatelessWidget {
  MediaImage(
    Uint8List bytes, {
    super.key,
    this.fit = BoxFit.contain,
    this.width,
    this.height,
    this.zoomable = false,
    this.gaplessPlayback = false,
    this.excludeFromSemantics = false,
    this.frameBuilder,
    this.errorBuilder,
  }) : provider = MemoryImage(bytes),
       animated = _animated(bytes);

  MediaImage.file(
    File file, {
    super.key,
    required this.fit,
    this.width,
    this.height,
    this.errorBuilder,
  }) : provider = FileImage(file),
       animated = true,
       zoomable = false,
       gaplessPlayback = false,
       excludeFromSemantics = false,
       frameBuilder = null;

  final ImageProvider provider;
  final BoxFit fit;
  final double? width;
  final double? height;
  final bool animated;
  final bool zoomable;
  final bool gaplessPlayback;
  final bool excludeFromSemantics;
  final ImageFrameBuilder? frameBuilder;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final ratio = MediaQuery.devicePixelRatioOf(context);
      int? pixels(double logical) => logical.isFinite
          ? (logical * ratio * (zoomable ? 2 : 1)).ceil().clamp(1, 2048)
          : null;
      final w = pixels(constraints.constrainWidth(width ?? double.infinity));
      final h = pixels(constraints.constrainHeight(height ?? double.infinity));
      final image = Image(
        image: w == null && h == null
            ? provider
            : fit == BoxFit.cover && w != null && h != null
            ? _CoverThumbnail(provider, w, h)
            : ResizeImage(
                provider,
                width: w,
                height: h,
                policy: ResizeImagePolicy.fit,
              ),
        width: width,
        height: height,
        fit: fit,
        gaplessPlayback: gaplessPlayback,
        excludeFromSemantics: excludeFromSemantics,
        frameBuilder: frameBuilder,
        errorBuilder: errorBuilder,
      );
      return animated ? VisibleMedia(child: image) : image;
    },
  );
}

/// A square crop of a portrait needs the full target width. Fitting the
/// entire portrait into the square would leave the crop blurry. Bound
/// the longer edge too, so a panorama never creates a huge texture.
class _CoverThumbnail extends ResizeImage {
  const _CoverThumbnail(super.imageProvider, int w, int h)
    : super(width: w, height: h);

  @override
  ImageStreamCompleter loadImage(
    ResizeImageKey key,
    ImageDecoderCallback decode,
  ) => super.loadImage(
    key,
    (buffer, {getTargetSize}) => decode(
      buffer,
      getTargetSize: (w, h) {
        final cover = math.max(width! / w, height! / h);
        final limit = math.min(2048, 2 * math.max(width!, height!));
        final scale = math.min(1.0, math.min(cover, limit / math.max(w, h)));
        return ui.TargetImageSize(
          width: (w * scale).ceil(),
          height: (h * scale).ceil(),
        );
      },
    ),
  );
}
