import 'dart:typed_data';
import 'dart:ui' as ui;

/// Whether [data] is a picture whose header claims at most [maxPixels]. A
/// small file can claim a size that would take gigabytes to decode, so this
/// comes before any decoding of a picture another person sent.
Future<bool> pictureFits(Uint8List data, {int maxPixels = 40000000}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(data);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    return descriptor.width > 0 &&
        descriptor.height > 0 &&
        descriptor.width <= 20000 &&
        descriptor.height <= 20000 &&
        descriptor.width * descriptor.height <= maxPixels;
  } catch (_) {
    return false;
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}
