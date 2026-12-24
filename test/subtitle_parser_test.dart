import 'dart:async';

import 'package:duanju_app/subtitle_parser.dart';
import 'package:duanju_app/subtitle_translator.dart';
import 'package:flutter_test/flutter_test.dart';

Duration _s(int seconds) => Duration(seconds: seconds);

void main() {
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
}
