import 'dart:async';

import 'package:flutter/painting.dart';

abstract final class TelegramImageCache {
  static const _widths = [128, 256, 384, 512, 720, 1080, 1440];
  static final _providers =
      <ImageProvider, ({int bytes, bool thumbnail, int generation})>{};
  static int _maxBytes = 16 << 20, _maxEntries = 96, _bytes = 0;
  static int _generation = 0;

  static int quantizeWidth(int width) {
    for (final bucket in _widths) {
      if (width <= bucket) return bucket;
    }
    return _widths.last;
  }

  static void configure({required bool lowPower}) {
    _maxBytes = (lowPower ? 8 : 16) << 20;
    _maxEntries = lowPower ? 48 : 96;
    _enforceBudget();
  }

  static ImageProvider provider(
    String url, {
    int width = 720,
    bool thumbnail = true,
  }) {
    final decodeWidth = quantizeWidth(width);
    final image = ResizeImage.resizeIfNeeded(
      decodeWidth,
      null,
      NetworkImage(url),
    );
    final previous = _providers.remove(image);
    if (previous != null) _bytes -= previous.bytes;
    final bytes = decodeWidth * (decodeWidth * 3 ~/ 4) * 4;
    _providers[image] = (
      bytes: bytes,
      thumbnail: thumbnail,
      generation: ++_generation,
    );
    _bytes += bytes;
    _enforceBudget();
    return image;
  }

  static void _evictProvider(ImageProvider provider, int generation) {
    unawaited(
      provider
          .obtainKey(ImageConfiguration.empty)
          .then((key) {
            final current = _providers[provider];
            if (current == null || current.generation == generation) {
              PaintingBinding.instance.imageCache.evict(key);
            }
          })
          .catchError((Object _) {}),
    );
  }

  static void _evict(ImageProvider provider) {
    final removed = _providers.remove(provider)!;
    _bytes -= removed.bytes;
    _evictProvider(provider, removed.generation);
  }

  static void _enforceBudget() {
    while (_providers.length > 1 &&
        (_bytes > _maxBytes || _providers.length > _maxEntries)) {
      _evict(_providers.keys.first);
    }
  }

  static void trim({int keepThumbnails = 16}) {
    for (final entry in _providers.entries.toList()) {
      if (!entry.value.thumbnail) _evict(entry.key);
    }
    while (_providers.length > keepThumbnails) {
      _evict(_providers.keys.first);
    }
  }

  static void clear() {
    final snapshot = _providers.entries.toList();
    _providers.clear();
    _bytes = 0;
    for (final entry in snapshot) {
      _evictProvider(entry.key, entry.value.generation);
    }
  }
}
