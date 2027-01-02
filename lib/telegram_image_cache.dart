import 'dart:async';

import 'package:flutter/painting.dart';

abstract final class TelegramImageCache {
  static const _limit = 180;
  static final _providers = <ImageProvider, Object?>{};

  static ImageProvider provider(String url, {int? width}) {
    final image = ResizeImage.resizeIfNeeded(width, null, NetworkImage(url));
    _providers.remove(image);
    _providers[image] = null;
    if (_providers.length > _limit) {
      final oldest = _providers.keys.first;
      _providers.remove(oldest);
      unawaited(oldest.evict());
    }
    return image;
  }

  static void clear() {
    for (final provider in _providers.keys) {
      unawaited(provider.evict());
    }
    _providers.clear();
  }
}
