import 'dart:async';

import 'package:duanju_app/content_translation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('channel model downloads queue different source languages', () async {
    final first = Completer<bool>();
    final second = Completer<bool>();
    var downloads = 0;
    final service = ContentTranslation(
      toChinese: true,
      supportedOverride: true,
      checkModel: () async => false,
      downloadModel: () {
        downloads++;
        return downloads == 1 ? first.future : second.future;
      },
    );
    final english = service.prepare(text: 'Hello');
    final japanese = service.prepare(text: 'こんにちは');
    await Future<void>.delayed(Duration.zero);
    expect(downloads, 1);
    first.complete(true);
    expect(await english, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(downloads, 2);
    second.complete(true);
    expect(await japanese, isTrue);
  });

  test(
    'channel translation accepts foreign text and keeps a separate cache',
    () async {
      var calls = 0;
      final service = ContentTranslation(
        toChinese: true,
        supportedOverride: true,
        announceDelay: Duration.zero,
        checkModel: () async => true,
        translateText: (text) async {
          calls++;
          return '中文译文';
        },
      );
      expect(await service.activate(text: 'Hello'), isTrue);
      expect(await service.translate('Hello'), '中文译文');
      expect(await service.translate('Hello'), '中文译文');
      expect(calls, 1);
      expect(await service.translate('纯中文'), isNull);
      expect(contentTranslation.cached('Hello'), isNull);
      service.sync(false);
      await Future<void>.delayed(Duration.zero);
    },
  );

  test(
    'sync does not activate when model is missing and triggers callback',
    () async {
      var missing = 0;
      final service = ContentTranslation(
        supportedOverride: true,
        checkModel: () async => false,
      );

      service.sync(true, onMissingModel: () => missing++);
      await Future<void>.delayed(Duration.zero);

      expect(service.active.value, isFalse);
      expect(missing, 1);
    },
  );

  test(
    'sync activates when model is ready and closes translator on disable',
    () async {
      var closed = 0;
      final service = ContentTranslation(
        supportedOverride: true,
        checkModel: () async => true,
        closeTranslator: () async => closed++,
      );

      service.sync(true);
      await Future<void>.delayed(Duration.zero);
      expect(service.active.value, isTrue);

      service.sync(false);
      expect(service.active.value, isFalse);
      expect(closed, 1);
    },
  );

  test('waits for in-flight translations before closing translator', () async {
    final completer = Completer<String>();
    final started = Completer<void>();
    var closed = 0;
    final service = ContentTranslation(
      supportedOverride: true,
      announceDelay: Duration.zero,
      checkModel: () async => true,
      translateText: (_) {
        started.complete();
        return completer.future;
      },
      closeTranslator: () async => closed++,
    );

    service.sync(true);
    await Future<void>.delayed(Duration.zero);

    final pending = service.translate('正在翻译');
    await started.future;
    service.sync(false);
    await Future<void>.delayed(Duration.zero);
    expect(closed, 0);

    completer.complete('Translating');
    expect(await pending, isNull);
    await Future<void>.delayed(Duration.zero);
    expect(closed, 1);
  });

  test('caches empty, unchanged, and failed results until disabled', () async {
    var calls = 0;
    final service = ContentTranslation(
      supportedOverride: true,
      announceDelay: Duration.zero,
      checkModel: () async => true,
      translateText: (source) async {
        calls++;
        return switch (source) {
          '空结果' => '',
          '原样' => '原样',
          '异常' => throw StateError('boom'),
          _ => 'Translated $source',
        };
      },
    );

    service.sync(true);
    await Future<void>.delayed(Duration.zero);

    expect(await service.translate('空结果'), isNull);
    expect(await service.translate('原样'), isNull);
    expect(await service.translate('异常'), isNull);
    expect(calls, 3);

    expect(service.lookup('空结果'), isNull);
    expect(service.lookup('原样'), isNull);
    expect(service.lookup('异常'), isNull);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 3);

    service.sync(false);
    service.sync(true);
    await Future<void>.delayed(Duration.zero);

    expect(await service.translate('异常'), isNull);
    expect(calls, 4);
  });

  test('evicts least recently used cache entries', () async {
    var calls = 0;
    final service = ContentTranslation(
      supportedOverride: true,
      cacheLimit: 2,
      announceDelay: Duration.zero,
      checkModel: () async => true,
      translateText: (source) async {
        calls++;
        return 'EN:$source';
      },
    );

    service.sync(true);
    await Future<void>.delayed(Duration.zero);

    expect(await service.translate('一'), 'EN:一');
    expect(await service.translate('二'), 'EN:二');
    expect(service.lookup('一'), 'EN:一');
    expect(await service.translate('三'), 'EN:三');

    expect(service.cached('一'), 'EN:一');
    expect(service.cached('三'), 'EN:三');
    expect(service.cached('二'), isNull);
    expect(calls, 3);
  });

  test(
    'each foreign source must be ready even when English is active',
    () async {
      var ready = true, calls = 0, downloads = 0;
      final service = ContentTranslation(
        toChinese: true,
        supportedOverride: true,
        checkModel: () async => ready,
        downloadModel: () async {
          downloads++;
          return true;
        },
        translateText: (_) async {
          calls++;
          return '中文译文';
        },
      );
      expect(await service.activate(text: 'Hello'), isTrue);
      expect(await service.translate('Hello'), '中文译文');
      ready = false;
      for (final text in ['こんにちは', '안녕하세요', 'Привет', 'مرحبا', 'สวัสดี']) {
        expect(await service.translate(text), isNull);
        expect(await service.activate(text: text), isFalse);
      }
      expect(calls, 1);
      expect(downloads, 0);
      ready = true;
      expect(await service.translate('こんにちは'), '中文译文');
      expect(calls, 2);
      service.sync(false);
    },
  );

  test(
    'Chinese with Latin names stays Chinese and foreign sentences translate',
    () async {
      final service = ContentTranslation(
        toChinese: true,
        supportedOverride: true,
        checkModel: () async => true,
        translateText: (_) async => '译文',
      );
      await service.activate();
      expect(await service.translate('今天介绍 Flutter 的使用方法以及配置流程'), isNull);
      expect(await service.translate('在频道中查看 Telegram 视频'), isNull);
      expect(await service.translate('Hello world，欢迎'), '译文');
      expect(await service.translate('こんにちは 世界'), '译文');
      service.sync(false);
    },
  );

  test(
    'cache clearing discards old work and still waits to close after failure',
    () async {
      final started = Completer<void>(), pending = Completer<String>();
      var closed = 0;
      final service = ContentTranslation(
        supportedOverride: true,
        checkModel: () async => true,
        translateText: (_) {
          started.complete();
          return pending.future;
        },
        closeTranslator: () async {
          closed++;
          throw StateError('close failed');
        },
      );
      await service.activate();
      final translation = service.translate('待翻译文本');
      await started.future;
      service.clearCache();
      service.sync(false);
      expect(closed, 0);
      pending.completeError(StateError('translation failed'));
      expect(await translation, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(closed, 1);
      expect(service.cached('待翻译文本'), isNull);
    },
  );

  test(
    'prepare shares ongoing download and clears state when finished',
    () async {
      final completer = Completer<bool>();
      var downloads = 0;
      final service = ContentTranslation(
        supportedOverride: true,
        checkModel: () async => false,
        downloadModel: () {
          downloads++;
          return completer.future;
        },
      );

      final first = service.prepare();
      final second = service.prepare();
      expect(identical(first, second), isTrue);
      expect(service.ongoingDownload, same(first));
      expect(service.downloadStarted.value, isNotNull);

      completer.complete(true);
      expect(await first, isTrue);
      expect(downloads, 1);
      expect(service.ongoingDownload, isNull);
      expect(service.downloadStarted.value, isNull);
    },
  );
}
