import 'app_language.dart';

const danmakuWindowMs = 30000;
const danmakuLifetimeMs = 8000;
const danmakuMaxDurationMs = 86400000;

const danmakuMaxItems = 20000;
const danmakuMaxBytes = 8 * 1024 * 1024;

enum DanmakuMode { scroll, top, bottom }

DanmakuMode danmakuMode(Object? value) => switch (value) {
  5 || '5' || 'top' => DanmakuMode.top,
  4 || '4' || 'bottom' => DanmakuMode.bottom,
  _ => DanmakuMode.scroll,
};

int? danmakuColor(Object? value, {bool rgb = false}) {
  final color = value is int
      ? value
      : value is String
      ? int.tryParse(value.trim())
      : null;
  if (color == null || color < 0 || color > (rgb ? 0xffffff : 0xffffffff)) {
    return null;
  }
  if (color == 0) return null;
  return color <= 0xffffff ? color | 0xff000000 : color;
}

final _controlCharacters = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]');

String cleanDanmakuText(String text) => String.fromCharCodes(
  text.replaceAll(_controlCharacters, ' ').trim().runes.take(181),
);

class DanmakuItem {
  const DanmakuItem({
    required this.id,
    required this.text,
    required this.timeMs,
    this.count = 1,
    this.mode = DanmakuMode.scroll,
    this.color,
  });
  final String id;
  final String text;
  final int timeMs;
  final int count;
  final DanmakuMode mode;
  final int? color;

  DanmakuItem copyWith({String? id, int? timeMs, int? count}) => DanmakuItem(
    id: id ?? this.id,
    text: text,
    timeMs: timeMs ?? this.timeMs,
    count: count ?? this.count,
    mode: mode,
    color: color,
  );

  static DanmakuItem? read(
    Map row, {
    String fallbackId = '',
    bool allowNegative = false,
  }) {
    final rawId = row['id'];
    final id = rawId is String && rawId.isNotEmpty ? rawId : fallbackId;
    final text = row['text'];
    final time = row['timeMs'];
    if (id.isEmpty ||
        id.length > 120 ||
        text is! String ||
        time is! int ||
        (!allowNegative && time < 0) ||
        time >= danmakuMaxDurationMs) {
      return null;
    }
    final cleaned = cleanDanmakuText(text);
    if (cleaned.isEmpty) return null;
    return DanmakuItem(
      id: id,
      text: cleaned,
      timeMs: time,
      mode: danmakuMode(row['mode']),
      color: danmakuColor(row['color']),
    );
  }
}

class OpenDanmakuEpisode {
  const OpenDanmakuEpisode({
    required this.id,
    required this.animeTitle,
    required this.episodeTitle,
  });

  final int id;
  final String animeTitle;
  final String episodeTitle;

  String get label =>
      [animeTitle, episodeTitle].where((text) => text.isNotEmpty).join(' · ');

  static OpenDanmakuEpisode? read(Object? value, {String title = ''}) {
    if (value is! Map ||
        value['episodeId'] is! int ||
        (value['episodeId'] as int) <= 0) {
      return null;
    }
    return OpenDanmakuEpisode(
      id: value['episodeId'] as int,
      animeTitle:
          value['animeTitle'] is String &&
              (value['animeTitle'] as String).isNotEmpty
          ? value['animeTitle'] as String
          : title,
      episodeTitle: value['episodeTitle'] is String
          ? value['episodeTitle'] as String
          : '',
    );
  }
}

typedef OpenDanmakuMatch = ({
  OpenDanmakuEpisode? best,
  List<OpenDanmakuEpisode> candidates,
});
typedef OpenDanmakuGroup = ({String title, List<OpenDanmakuEpisode> episodes});

class DanmakuPage {
  const DanmakuPage({
    required this.episodeId,
    required this.startMs,
    required this.nextMs,
    required this.items,
  });
  final String episodeId;
  final int startMs;
  final int nextMs;
  final List<DanmakuItem> items;

  factory DanmakuPage.fromJson(
    Map<String, dynamic> json, {
    required String episodeId,
    required int startMs,
    required int durationMs,
  }) {
    final next = json['nextMs'];
    final rows = json['items'];
    if (json['episodeId'] != episodeId ||
        json['startMs'] != startMs ||
        next is! int ||
        next <= startMs ||
        next > durationMs ||
        rows is! List) {
      throw FormatException(tr('弹幕分集或时间范围不符'));
    }
    final items = <DanmakuItem>[];
    final seen = <String>{};
    for (final row in rows.take(90)) {
      if (row is! Map) continue;
      final item = DanmakuItem.read(row);
      if (item == null ||
          item.timeMs < startMs ||
          item.timeMs >= next ||
          !seen.add(item.id)) {
        continue;
      }
      items.add(item);
    }
    items.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return DanmakuPage(
      episodeId: episodeId,
      startMs: startMs,
      nextMs: next,
      items: List.unmodifiable(items),
    );
  }
}
