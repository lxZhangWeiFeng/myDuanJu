import 'dart:typed_data';
import 'dart:ui' as ui;

class PreviewGrid {
  const PreviewGrid(this.columns, this.rows, {this.intervalMs = 0});

  final int columns;
  final int rows;
  final int intervalMs;

  bool get valid =>
      columns > 0 &&
      columns <= 16 &&
      rows > 0 &&
      rows <= 16 &&
      columns * rows <= 100 &&
      intervalMs >= 0 &&
      intervalMs <= 3600000;

  int? frameAt(int positionMs, int durationMs) {
    if (!valid || durationMs <= 0) return null;
    final position = positionMs.clamp(0, durationMs - 1);
    final count = columns * rows;
    final frame = intervalMs > 0
        ? position ~/ intervalMs
        : position * count ~/ durationMs;
    return frame < count ? frame : null;
  }
}

class SeekSheet {
  const SeekSheet(this.image, this.grid);
  static const maxBytes = 256 * 1024;
  final ui.Image image;
  final PreviewGrid grid;

  static Future<SeekSheet?> decode(Uint8List bytes, PreviewGrid grid) async {
    if (!grid.valid ||
        bytes.length < 3 ||
        bytes.length > maxBytes ||
        bytes[0] != 255 ||
        bytes[1] != 216 ||
        bytes[2] != 255) {
      return null;
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width;
      final h = descriptor.height;
      if (w > 2048 ||
          h > 2048 ||
          w * h > 1536 * 1024 ||
          w % grid.columns != 0 ||
          h % grid.rows != 0 ||
          w ~/ grid.columns < 8 ||
          h ~/ grid.rows < 8) {
        return null;
      }
      codec = await descriptor.instantiateCodec();
      final frame = await codec.getNextFrame();
      return SeekSheet(frame.image, grid);
    } catch (_) {
      return null;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }
}
