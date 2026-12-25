import 'dart:async';

import 'package:duanju_app/subtitle_parser.dart';
import 'package:duanju_app/subtitle_translator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

class _FakeSubtitleModelStore implements SubtitleModelStore {
  final Set<String> downloaded = {};
  final List<(String, bool)> downloadCalls = [];
  bool downloadResult = true;
  Object? downloadError;

  @override
  Future<bool> isModelDownloaded(String code) async =>
      downloaded.contains(code);

  @override
  Future<bool> downloadModel(
    String code, {
    required bool isWifiRequired,
  }) async {
    downloadCalls.add((code, isWifiRequired));
    if (downloadError != null) throw downloadError!;
    if (downloadResult) downloaded.add(code);
    return downloadResult;
  }
}

Duration _s(int seconds) => Duration(seconds: seconds);

void main() {
  test(
    'model lease deduplicates, serializes and recovers after translation errors',
    () async {
      final gate = Completer<String>();
      final calls = <String>[];
      final translator = SubtitleTranslator.forTesting((text) async {
        calls.add(text);
        if (text == 'first') return gate.future;
        if (text == 'error' && calls.where((s) => s == text).length == 1) {
          throw StateError('single failure');
        }
        return 'translated $text';
      });
      addTearDown(translator.release);
      final first = translator.translate('first');
      expect(translator.translate('first'), same(first));
      final second = translator.translate('second');
      final failed = translator.translate('error');
      final later = translator.translate('later');
      await pumpEventQueue();
      expect(calls, ['first']);
      gate.complete('translated first');
      expect(await Future.wait([first, second, failed, later]).timeout(_s(2)), [
        'translated first',
        'translated second',
        null,
        'translated later',
      ]);
      expect(
        await translator.translate('error').timeout(_s(2)),
        'translated error',
      );
      expect(await translator.translate('first'), 'translated first');
      expect(calls, ['first', 'second', 'error', 'later', 'error']);
    },
  );

  test(
    'closing the model lease drains active and queued translations',
    () async {
      final gate = Completer<String>();
      final translator = SubtitleTranslator.forTesting((text) => gate.future);
      final active = translator.translate('active');
      final queued = translator.translate('queued');
      await pumpEventQueue();
      translator.release();
      gate.complete('ignored');
      expect(
        await Future.wait([
          active,
          queued,
          translator.translate('released'),
        ]).timeout(_s(2)),
        [null, null, null],
      );
    },
  );
  test(
    'SRT reads BOM, CRLF, multiline and overlapping cues with signed offsets',
    () {
      final timeline = parseSubtitles(
        '\ufeff1\r\n00:00:01,500 --> 00:00:04,000\r\n<i>你好</i>\r\n世界\r\n\r\n'
        '2\r\n00:00:02,000 --> 00:00:03,000\r\n第二行\r\n\r\n'
        '3\r\n00:00:10,000 --> 00:00:09,000\r\ninvalid',
        SubtitleFormat.srt,
      );
      expect(timeline.cues, hasLength(2));
      expect(timeline.at(_s(2)).map((cue) => cue.text), ['你好\n世界', '第二行']);
      expect(
        timeline
            .at(_s(1), offset: const Duration(milliseconds: -500))
            .single
            .text,
        '你好\n世界',
      );
      expect(timeline.at(_s(4)), isEmpty);
      expect(
        timeline
            .at(_s(4), offset: const Duration(milliseconds: 500))
            .single
            .text,
        '你好\n世界',
      );
    },
  );

  test(
    'VTT distinguishes comments, identifiers, settings and text entities',
    () {
      final timeline = parseSubtitles('''WEBVTT
Kind: captions

NOTE ignore this line
00:00:01.000 --> 00:00:03.000
Ignored

line-2
00:01.500 --> 00:02.500 align:center
<v Speaker>One &amp; &lt;two&gt;</v>

00:06.000 --> 00:08.000
Last
''', SubtitleFormat.vtt);
      expect(timeline.cues, hasLength(2));
      expect(timeline.at(_s(2)).single.text, 'One & <two>');
      expect(timeline.cues.first.start, const Duration(milliseconds: 1500));
    },
  );

  test(
    'ASS uses Events Format, centiseconds, text commas and line escapes',
    () {
      final timeline = parseSubtitles(r'''[Script Info]
Title: Subtitle
[Events]
Format: Layer, Start, End, Style, Text
Dialogue: 0,0:00:00.50,0:00:03.25,Default,{\i1}Hello, world\Nnext line
Dialogue: 0,0:00:04.00,0:00:06.00,Default,{\p1}m 0 0 l 50 50
''', SubtitleFormat.ass);
      expect(timeline.cues.single.start, const Duration(milliseconds: 500));
      expect(timeline.cues.single.end, const Duration(milliseconds: 3250));
      expect(timeline.cues.single.text, 'Hello, world\nnext line');
    },
  );

  test(
    'translation prioritizes nearby text and drops stale work after a seek',
    () async {
      final started = Completer<void>();
      final near = Completer<String?>();
      final calls = <String>[];
      var updates = 0;
      final window = SubtitleTranslationWindow(
        (text) async {
          calls.add(text);
          if (text == 'near') {
            started.complete();
            return near.future;
          }
          return 'translated $text';
        },
        () => updates++,
        batchSize: 2,
      );
      addTearDown(window.dispose);
      final timeline = SubtitleTimeline([
        SubtitleCue(_s(20), _s(21), 'past'),
        SubtitleCue(_s(125), _s(126), 'near'),
        SubtitleCue(_s(131), _s(132), 'future'),
        SubtitleCue(_s(400), _s(401), 'after seek'),
        SubtitleCue(_s(401), _s(402), 'after seek'),
        SubtitleCue(_s(850), _s(851), 'out of range'),
      ]);
      window.update(timeline, _s(125), Duration.zero);
      await started.future;
      expect(calls, ['near']);
      window.update(timeline, _s(400), Duration.zero);
      near.complete('translated near');
      await Future<void>.delayed(const Duration(milliseconds: 85));
      expect(calls, ['near', 'after seek']);
      expect(window.cached('after seek'), 'translated after seek');
      window.update(timeline, _s(400), _s(1));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(calls, ['near', 'after seek']);
      expect(updates, greaterThan(0));
    },
  );

  test(
    'translation does not schedule after disposal during an active batch',
    () async {
      final started = Completer<void>();
      final first = Completer<String?>();
      final calls = <String>[];
      final window = SubtitleTranslationWindow((text) {
        calls.add(text);
        started.complete();
        return first.future;
      }, () => fail('update after dispose'));
      final timeline = SubtitleTimeline([
        SubtitleCue(_s(10), _s(11), 'first'),
        SubtitleCue(_s(12), _s(13), 'second'),
      ]);
      window.update(timeline, _s(10), Duration.zero);
      await started.future;
      window.dispose();
      first.complete('done');
      await pumpEventQueue();
      expect(calls, ['first']);
      expect(window.cached('first'), isNull);
    },
  );

  test(
    'openDetailed reports offline, wifiRequired, cellular opt-in, and download failures',
    () async {
      final store = _FakeSubtitleModelStore();

      final offline = await SubtitleTranslator.openDetailed(
        TranslateLanguage.chinese,
        TranslateLanguage.english,
        modelStore: store,
        networkType: () async => 'none',
        supportedOverride: true,
      );
      expect(offline.translator, isNull);
      expect(offline.error, SubtitleTranslationError.offline);
      expect(store.downloadCalls, isEmpty);

      final wifiRequired = await SubtitleTranslator.openDetailed(
        TranslateLanguage.chinese,
        TranslateLanguage.english,
        modelStore: store,
        networkType: () async => 'cellular',
        supportedOverride: true,
      );
      expect(wifiRequired.translator, isNull);
      expect(wifiRequired.error, SubtitleTranslationError.wifiRequired);
      expect(store.downloadCalls, isEmpty);

      store.downloadResult = false;
      final failed = await SubtitleTranslator.openDetailed(
        TranslateLanguage.chinese,
        TranslateLanguage.english,
        allowCellular: true,
        modelStore: store,
        networkType: () async => 'cellular',
        supportedOverride: true,
      );
      expect(failed.translator, isNull);
      expect(failed.error, SubtitleTranslationError.downloadFailed);
      expect(store.downloadCalls, [('zh', false)]);

      store.downloadResult = true;
      final cellularOk = await SubtitleTranslator.openDetailed(
        TranslateLanguage.chinese,
        TranslateLanguage.english,
        allowCellular: true,
        modelStore: store,
        networkType: () async => 'cellular',
        supportedOverride: true,
      );
      expect(cellularOk.error, isNull);
      expect(cellularOk.translator, isNotNull);
      cellularOk.translator!.release();
      expect(store.downloadCalls, [('zh', false), ('zh', false)]);

      final cachedOffline = await SubtitleTranslator.openDetailed(
        TranslateLanguage.chinese,
        TranslateLanguage.english,
        modelStore: store,
        networkType: () async => 'none',
        supportedOverride: true,
      );
      expect(cachedOffline.error, isNull);
      expect(cachedOffline.translator, isNotNull);
      cachedOffline.translator!.release();
    },
  );
}
