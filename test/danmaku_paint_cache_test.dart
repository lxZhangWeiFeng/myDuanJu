import 'dart:async';
import 'dart:ui' as ui;

import 'package:duanju_app/danmaku_emoji.dart';
import 'package:duanju_app/danmaku_models.dart';
import 'package:duanju_app/danmaku_paint_cache.dart';
import 'package:duanju_app/danmaku_scheduler.dart';
import 'package:duanju_app/danmaku_style.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const scaler = TextScaler.noScaling;
  const style = DanmakuStyle(stroke: 1);

  test(
    'flight handle hits refresh fill and outline LRU without remeasurement',
    () {
      final cache = DanmakuPaintCache(onImageReady: () {});
      addTearDown(cache.dispose);
      const item = DanmakuItem(id: 'active', text: 'active', timeMs: 0);
      final flight = DanmakuFlight(
        item,
        parseDanmakuSegments(item.text),
        0,
        100,
      );
      final first = cache.resolve(flight, style, scaler, 16);
      final cold = cache.painter(
        parseDanmakuSegments('cold'),
        style,
        scaler,
        16,
      );
      for (var index = 0; index < 237; index++) {
        cache.painter(parseDanmakuSegments('entry$index'), style, scaler, 16);
      }
      final hit = cache.resolve(flight, style, scaler, 16);
      expect(hit.fill, same(first.fill));
      expect(hit.outline, same(first.outline));
      cache.painter(parseDanmakuSegments('overflow'), style, scaler, 16);
      expect(cold.disposed, isTrue);
      expect(first.fill.disposed, isFalse);
      expect(first.outline!.disposed, isFalse);
      for (var index = 0; index < 240; index++) {
        cache.painter(
          parseDanmakuSegments('replacement$index'),
          style,
          scaler,
          16,
        );
      }
      expect(first.fill.disposed, isTrue);
      expect(first.outline!.disposed, isTrue);
      final rebuilt = cache.resolve(flight, style, scaler, 16);
      expect(rebuilt.fill, isNot(same(first.fill)));
      expect(rebuilt.fill.disposed, isFalse);
      expect(rebuilt.outline!.disposed, isFalse);
      cache.clear();
      expect(rebuilt.fill.disposed, isTrue);
      expect(cache.resolve(flight, style, scaler, 16).fill.disposed, isFalse);
    },
  );

  test(
    'emoji drawing promotes image LRU and retains the 48-image bound',
    () async {
      Completer<void>? loaded;
      final cache = DanmakuPaintCache(onImageReady: () => loaded?.complete());
      addTearDown(cache.dispose);
      final assets = danmakuEmojiCodepoints.keys
          .map(danmakuEmojiAsset)
          .whereType<String>()
          .toSet()
          .toList();
      expect(assets.length, greaterThan(48));
      Future<void> draw(String asset) async {
        final entry = cache.painter(
          [DanmakuSegment.emoji(asset)],
          style,
          scaler,
          16,
        );
        final recorder = ui.PictureRecorder();
        loaded = Completer<void>();
        cache.paintEmojis(ui.Canvas(recorder), entry, ui.Offset.zero, 1);
        recorder.endRecording().dispose();
        if (!cache.cachedImageAssets.contains(asset)) {
          await loaded!.future.timeout(const Duration(seconds: 5));
        }
        loaded = null;
      }

      for (final asset in assets.take(48)) {
        await draw(asset);
      }
      expect(cache.cachedImageAssets, hasLength(48));
      expect(cache.cachedImageAssets.first, assets.first);
      await draw(assets.first);
      expect(cache.cachedImageAssets.last, assets.first);
      await draw(assets[48]);
      expect(cache.cachedImageAssets, hasLength(48));
      expect(cache.cachedImageAssets, contains(assets.first));
      expect(cache.cachedImageAssets, isNot(contains(assets[1])));
      expect(cache.cachedImageAssets.last, assets[48]);
    },
  );
}
