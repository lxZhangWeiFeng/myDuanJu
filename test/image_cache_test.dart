import 'dart:async';

import 'package:duanju_app/main.dart' show configureImageCache;
import 'package:duanju_app/telegram_image_cache.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('image cache limits follow power changes in both directions', () {
    final cache = ImageCache();
    for (final lowPower in [false, true, false]) {
      configureImageCache(cache, lowPower: lowPower);
      expect(cache.maximumSize, lowPower ? 100 : 200);
      expect(cache.maximumSizeBytes, lowPower ? 32 << 20 : 64 << 20);
    }
  });

  test('Telegram decode widths use bounded upward buckets', () {
    for (final (width, expected) in [
      (1, 128),
      (128, 128),
      (129, 256),
      (257, 384),
      (385, 512),
      (513, 720),
      (721, 1080),
      (1081, 1440),
      (1280, 1440),
      (2048, 1440),
    ]) {
      expect(TelegramImageCache.quantizeWidth(width), expected);
    }
  });

  final cache = PaintingBinding.instance.imageCache;
  Future<Object> track(
    String url, {
    int width = 128,
    bool thumbnail = true,
  }) async {
    final provider = TelegramImageCache.provider(
      url,
      width: width,
      thumbnail: thumbnail,
    );
    final key = await provider.obtainKey(ImageConfiguration.empty);
    cache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Completer<ImageInfo>().future),
    );
    return key;
  }

  setUp(() {
    TelegramImageCache.clear();
    TelegramImageCache.configure(lowPower: false);
    cache.clear();
  });
  tearDown(() {
    TelegramImageCache.clear();
    cache.clear();
  });

  test('Telegram image bytes evict least recently used entries only', () async {
    final unrelated = const NetworkImage('https://example.com/poster');
    final posterKey = await unrelated.obtainKey(ImageConfiguration.empty);
    cache.putIfAbsent(
      posterKey,
      () => OneFrameImageStreamCompleter(Completer<ImageInfo>().future),
    );
    final first = await track('http://localhost/tg/1', width: 1080);
    final second = await track('http://localhost/tg/2', width: 1080);
    final third = await track('http://localhost/tg/3', width: 1080);
    await track('http://localhost/tg/1', width: 1080);
    await track('http://localhost/tg/4', width: 1080);
    await track('http://localhost/tg/5', width: 1080);
    expect(cache.containsKey(first), isTrue);
    expect(cache.containsKey(second), isFalse);
    expect(cache.containsKey(third), isTrue);
    expect(cache.containsKey(posterKey), isTrue);
    TelegramImageCache.configure(lowPower: true);
    await Future<void>.delayed(Duration.zero);
    expect(cache.containsKey(third), isFalse);
    expect(cache.containsKey(posterKey), isTrue);
  });

  test('Telegram low power retains the newest full size image', () async {
    TelegramImageCache.configure(lowPower: true);
    final first = await track(
      'http://localhost/tg/large-first',
      width: 1280,
      thumbnail: false,
    );
    final newest = await track(
      'http://localhost/tg/large-newest',
      width: 1280,
      thumbnail: false,
    );
    await Future<void>.delayed(Duration.zero);
    expect(cache.containsKey(first), isFalse);
    expect(cache.containsKey(newest), isTrue);
    TelegramImageCache.configure(lowPower: true);
    await Future<void>.delayed(Duration.zero);
    expect(cache.containsKey(newest), isTrue);
  });

  test('Telegram cache re-entry is not evicted by an earlier clear', () async {
    final key = await track('http://localhost/tg/reenter', width: 256);
    TelegramImageCache.clear();
    final reentered = await track('http://localhost/tg/reenter', width: 256);
    expect(reentered, key);
    await Future<void>.delayed(Duration.zero);
    expect(cache.containsKey(key), isTrue);
  });

  test(
    'Telegram entry limits shrink with power mode and trim large images',
    () async {
      for (final lowPower in [false, true]) {
        TelegramImageCache.clear();
        TelegramImageCache.configure(lowPower: lowPower);
        final first = await track('http://localhost/tg/first');
        for (var index = 0; index < (lowPower ? 48 : 96); index++) {
          await track('http://localhost/tg/$index');
        }
        expect(cache.containsKey(first), isFalse);
      }
      TelegramImageCache.clear();
      final oldest = await track('http://localhost/tg/oldest');
      final newest = await track('http://localhost/tg/newest');
      final large = await track(
        'http://localhost/tg/large',
        width: 720,
        thumbnail: false,
      );
      TelegramImageCache.trim(keepThumbnails: 1);
      await Future<void>.delayed(Duration.zero);
      expect(cache.containsKey(large), isFalse);
      expect(cache.containsKey(oldest), isFalse);
      expect(cache.containsKey(newest), isTrue);
    },
  );
}
