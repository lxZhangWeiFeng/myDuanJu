import 'package:duanju_app/search_clipboard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pasted search text trims and joins lines without changing words', () {
    expect(
      normalizeClipboardSearchText('  第一  季\r\n \n\t第 2 集\u2028重播  '),
      '第一  季 第 2 集 重播',
    );
    expect(normalizeClipboardSearchText(null), isEmpty);
    expect(normalizeClipboardSearchText('\r\n   \t'), isEmpty);
  });

  test('clipboard search only suggests one to 48 visible characters', () {
    final longest = List.filled(48, 'e\u0301').join();
    expect(clipboardSearchQuery(null), isNull);
    expect(clipboardSearchQuery('  \r\n  '), isNull);
    expect(clipboardSearchQuery(' 好 '), '好');
    expect(clipboardSearchQuery(' 春\n 秋 '), '春 秋');
    expect(clipboardSearchQuery(' $longest '), longest);
    expect(clipboardSearchQuery('$longest!'), isNull);
  });

  test('clipboard query does not duplicate current or submitted searches', () {
    expect(clipboardSearchQuery(' 长歌 ', current: '长歌'), isNull);
    expect(clipboardSearchQuery('长歌\n重播', submitted: '长歌 重播'), isNull);
    expect(clipboardSearchQuery('长歌', current: '重播', submitted: '新剧'), '长歌');
  });
}
