import 'package:duanju_app/main.dart' show configureImageCache;
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('image cache limits follow power changes in both directions', () {
    final cache = ImageCache();
    for (final lowPower in [false, true, false]) {
      configureImageCache(cache, lowPower: lowPower);
      expect(cache.maximumSize, lowPower ? 100 : 200);
      expect(cache.maximumSizeBytes, lowPower ? 32 << 20 : 64 << 20);
    }
  });
}
