import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'danmaku_models.dart';

Future<List<DanmakuItem>> importDanmaku(
  Stream<List<int>> bytes,
  String name,
) async {
  final data = BytesBuilder(copy: false);
  await for (final chunk in bytes) {
    if (data.length + chunk.length > danmakuMaxBytes) {
      throw FormatException(tr('弹幕文件超过 8 MiB 上限'));
    }
    data.add(chunk);
  }
  return compute(_parseImport, (data.takeBytes(), name));
}

List<DanmakuItem> _parseImport((Uint8List, String) input) =>
    parseDanmaku(input.$1, input.$2);

List<DanmakuItem> parseDanmaku(Uint8List bytes, String name) {
  if (bytes.length > danmakuMaxBytes) {
    throw FormatException(tr('弹幕文件超过 8 MiB 上限'));
  }
  final content = _decode(bytes);
  final items = <DanmakuItem>[];
  final seen = <(int, DanmakuMode, int?, String)>{};
  final rows = name.toLowerCase().endsWith('.xml')
      ? _xmlRows(content)
      : _jsonRows(content);
  for (final item in rows) {
    if (!seen.add((item.timeMs, item.mode, item.color, item.text))) continue;
    items.add(item.copyWith(id: 'import:${items.length}'));
    if (items.length == danmakuMaxItems) break;
  }
  items.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return List.unmodifiable(items);
}

String _decode(Uint8List bytes) {
  if (bytes.length >= 2) {
    final marker = bytes[0] << 8 | bytes[1];
    final endian = switch (marker) {
      0xfffe => Endian.little,
      0xfeff => Endian.big,
      _ when bytes[0] == 0 => Endian.big,
      _ when bytes[1] == 0 => Endian.little,
      _ => null,
    };
    if (endian != null) {
      if (bytes.length.isOdd) throw const FormatException();
      final start = marker == 0xfffe || marker == 0xfeff ? 2 : 0;
      final data = ByteData.sublistView(bytes);
      final units = Uint16List((bytes.length - start) ~/ 2);
      for (var i = 0; i < units.length; i++) {
        units[i] = data.getUint16(start + i * 2, endian);
      }
      return String.fromCharCodes(units);
    }
  }
  return utf8.decode(bytes);
}

Iterable<DanmakuItem> _jsonRows(String content) sync* {
  final decoded = jsonDecode(content);
  if (decoded is! Map) throw const FormatException();
  if (decoded['comments'] case final List comments) {
    for (final row in comments.whereType<Map>()) {
      final p = row['p'], text = row['m'];
      if (p is! String || p.length > 512 || text is! String) continue;
      if (_packed(p, text, colorIndex: 2) case final item?) yield item;
    }
  } else if (decoded['items'] case final List items) {
    for (final row in items.whereType<Map>()) {
      if (DanmakuItem.read(row, fallbackId: 'local') case final item?) {
        yield item;
      }
    }
  } else {
    throw const FormatException();
  }
}

final _xmlToken = RegExp(
  r'<!--|<!\[CDATA\[|<!DOCTYPE\b|<!ENTITY\b|<d(?=[\s>])',
  caseSensitive: false,
);
final _pAttribute = RegExp(r'''(?:^|\s)p\s*=\s*(?:"([^"]*)"|'([^']*)')''');
final _entities = RegExp(
  r'&(#x[0-9a-fA-F]{1,6}|#[0-9]{1,8}|amp|lt|gt|quot|apos);',
);
final _markup = RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>|<!--[\s\S]*?-->|<[^>]+>');

Iterable<DanmakuItem> _xmlRows(String content) sync* {
  var from = 0;
  while (from < content.length) {
    final match = _xmlToken.allMatches(content, from).firstOrNull;
    if (match == null) break;
    final token = match[0]!;
    from = match.end;
    if (token == '<!--' || token == '<![CDATA[') {
      final end = content.indexOf(token == '<!--' ? '-->' : ']]>', from);
      if (end < 0) break;
      from = end + 3;
      continue;
    }
    if (token.toUpperCase().startsWith('<!')) throw const FormatException();
    final end = content.indexOf('>', from);
    if (end < 0) break;
    if (end - from > 1024) continue;
    final attrs = content.substring(from, end);
    if (attrs.contains('<')) continue;
    final p = _pAttribute.firstMatch(attrs);
    from = end + 1;
    if (p == null || attrs.endsWith('/')) continue;
    final closing = content.indexOf('</d>', from);
    if (closing < 0) break;
    if (closing - from > 4096) continue;
    final body = content.substring(from, closing);
    if (body.contains(RegExp(r'<d(?=[\s>])'))) continue;
    from = closing + 4;
    final text = body.splitMapJoin(
      _markup,
      onMatch: (tag) => tag[1] ?? '',
      onNonMatch: _decodeEntities,
    );
    if (_packed(p[1] ?? p[2]!, text, colorIndex: 3) case final item?) {
      yield item;
    }
  }
}

String _decodeEntities(String text) =>
    text.replaceAllMapped(_entities, (match) {
      final entity = match[1]!;
      return switch (entity) {
        'amp' => '&',
        'lt' => '<',
        'gt' => '>',
        'quot' => '"',
        'apos' => "'",
        _ => _numericEntity(entity),
      };
    });

String _numericEntity(String value) {
  final hex = value.startsWith('#x');
  final rune = int.parse(value.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
  if (rune == 0 || rune > 0x10ffff || rune >= 0xd800 && rune <= 0xdfff) {
    return '';
  }
  return String.fromCharCode(rune);
}

DanmakuItem? _packed(String p, String raw, {required int colorIndex}) {
  final fields = p.split(',');
  if (fields.length <= colorIndex) return null;
  final seconds = double.tryParse(fields[0].trim());
  if (seconds == null ||
      !seconds.isFinite ||
      seconds < 0 ||
      seconds >= danmakuMaxDurationMs / 1000) {
    return null;
  }
  final time = (seconds * 1000).round();
  final text = cleanDanmakuText(raw);
  if (text.isEmpty || time >= danmakuMaxDurationMs) return null;
  return DanmakuItem(
    id: 'local',
    text: text,
    timeMs: time,
    mode: danmakuMode(fields[1].trim()),
    color: danmakuColor(fields[colorIndex], rgb: true),
  );
}
