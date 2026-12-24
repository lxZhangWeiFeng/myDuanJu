import 'dart:convert';
import 'dart:typed_data';

import 'package:duanju_app/danmaku_filters.dart';
import 'package:duanju_app/danmaku_models.dart';
import 'package:duanju_app/danmaku_parser.dart';
import 'package:duanju_app/danmaku_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'imports bounded XML with modes, colors, entities, and deduplication',
    () {
      final xml = '''<?xml version="1.0"?>
<i>
<d p="1.25,5,25,16711680,0">&lt;置顶&gt; &amp; 清晰</d>
<d p="2,4,25,255,0"><![CDATA[底部]]></d>
<d p="1.25,5,25,16711680,0">&lt;置顶&gt; &amp; 清晰</d>
<d p="-1,1,1,0">无效</d>
</i>''';
      final items = parseDanmaku(
        Uint8List.fromList(utf8.encode(xml)),
        'comments.xml',
      );
      expect(items, hasLength(2));
      expect(items[0].timeMs, 1250);
      expect(items[0].mode, DanmakuMode.top);
      expect(items[0].color, 0xffff0000);
      expect(items[0].text, '<置顶> & 清晰');
      expect(items[1].mode, DanmakuMode.bottom);
    },
  );

  test('imports JSON comments and rejects oversized or unsafe XML', () {
    final json = jsonEncode({
      'comments': [
        {'p': '3.5,1,65280,0', 'm': '普通'},
        {'p': '3.5,1,65280,0', 'm': '普通'},
        {'p': 'nan,1,1,0', 'm': '无效'},
      ],
    });
    final items = parseDanmaku(
      Uint8List.fromList(utf8.encode(json)),
      'comments.json',
    );
    expect(items, hasLength(1));
    expect(items.single.timeMs, 3500);
    expect(items.single.color, 0xff00ff00);
    expect(
      () => parseDanmaku(
        Uint8List.fromList(utf8.encode('<!DOCTYPE i><i></i>')),
        'bad.xml',
      ),
      throwsFormatException,
    );
    expect(
      () => parseDanmaku(Uint8List(danmakuMaxBytes + 1), 'large.json'),
      throwsFormatException,
    );
  });

  test('normalizes regex rules and server origins defensively', () {
    expect(normalizeDanmakuRegexes(['剧透', '剧透', '[', r'(a)\1', 'a' * 121]), [
      '剧透',
    ]);
    expect(compileDanmakuRegex(r'剧透\d'), isNotNull);
    expect(compileDanmakuRegex(r'(a)\1'), isNull);
    expect(compileDanmakuRegex('剧透.*'), isNotNull);
    expect(
      normalizeDanmakuServerUrl('https://example.com/api/v2/'),
      'https://example.com/api/v2',
    );
    expect(normalizeDanmakuServerUrl('http://example.com/a b'), isNull);
    expect(normalizeDanmakuServerUrl('file:///tmp/danmaku'), isNull);
  });

  test('incremental scheduler keeps modes, lanes, and visibility bounded', () {
    final scheduler = DanmakuScheduler(
      width: 800,
      rows: 4,
      measure: (_, _) => 120,
      lifetimeMs: 4000,
      maxDensity: 8,
      showTop: false,
      showBottom: true,
    );
    scheduler.append([
      const DanmakuItem(
        id: 'top',
        text: 'top',
        timeMs: 0,
        mode: DanmakuMode.top,
      ),
      const DanmakuItem(
        id: 'bottom',
        text: 'bottom',
        timeMs: 0,
        mode: DanmakuMode.bottom,
      ),
      const DanmakuItem(id: 'scroll', text: 'scroll', timeMs: 1000),
    ]);
    expect(scheduler.flights, hasLength(2));
    expect(scheduler.flights.any((flight) => flight.item.id == 'top'), isFalse);
    final bottom = scheduler.flights.singleWhere(
      (flight) => flight.item.id == 'bottom',
    );
    expect(bottom.lane, 3);
    expect(scheduler.nextStart(0), 1000);
    scheduler.prune(5000);
    expect(scheduler.flights, isEmpty);
  });
}
