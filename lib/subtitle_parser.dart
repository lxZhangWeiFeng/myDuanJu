enum SubtitleFormat { srt, vtt, ass }

class SubtitleCue {
  const SubtitleCue(this.start, this.end, this.text);

  final Duration start;
  final Duration end;
  final String text;
}

class SubtitleTimeline {
  SubtitleTimeline(Iterable<SubtitleCue> cues)
    : cues = List.unmodifiable(
        [...cues]..sort((a, b) => a.start.compareTo(b.start)),
      ) {
    var latest = Duration.zero;
    for (final cue in this.cues) {
      if (cue.end > latest) latest = cue.end;
      _ends.add(latest);
    }
  }

  final List<SubtitleCue> cues;
  final _ends = <Duration>[];

  Iterable<SubtitleCue> at(
    Duration position, {
    Duration offset = Duration.zero,
  }) {
    final time = position - offset;
    return _between(time, time);
  }

  Iterable<SubtitleCue> window(
    Duration position, {
    required Duration radius,
    Duration offset = Duration.zero,
  }) {
    final time = position - offset;
    return _between(time - radius, time + radius);
  }

  Iterable<SubtitleCue> _between(Duration from, Duration to) sync* {
    var lo = 0;
    var hi = cues.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_ends[mid] <= from) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    for (var i = lo; i < cues.length && cues[i].start <= to; i++) {
      if (cues[i].end > from) yield cues[i];
    }
  }
}

final _clock = RegExp(r'^(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{1,3})$');
final _tag = RegExp(r'<[^>]*>');
final _assOverride = RegExp(r'\{[^}]*\}');
final _vttEntities = RegExp(r'&(nbsp|amp|lt|gt|lrm|rlm|quot|apos);');
final _timing = RegExp(r'^\s*(\S+)\s*-->\s*(\S+)');
const _entities = {
  'nbsp': '\u00a0',
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'lrm': '\u200e',
  'rlm': '\u200f',
  'quot': '"',
  'apos': "'",
};

Duration? _time(String raw) {
  final match = _clock.firstMatch(raw.trim());
  if (match == null) return null;
  final hours = int.tryParse(match[1] ?? '0');
  final minutes = int.parse(match[2]!);
  final seconds = int.parse(match[3]!);
  if (hours == null || hours > 999 || minutes >= 60 || seconds >= 60) {
    return null;
  }
  return Duration(
    hours: hours,
    minutes: minutes,
    seconds: seconds,
    milliseconds: int.parse(match[4]!.padRight(3, '0')),
  );
}

SubtitleTimeline parseSubtitles(String input, SubtitleFormat format) {
  final text = input
      .replaceFirst('\ufeff', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  final cues = format == SubtitleFormat.ass
      ? _assCues(text)
      : _timedCues(text, format);
  return SubtitleTimeline(cues);
}

Iterable<SubtitleCue> _timedCues(String text, SubtitleFormat format) sync* {
  for (final block in text.split(RegExp(r'\n[ \t]*\n'))) {
    final lines = block.trim().split('\n');
    if (lines.isEmpty) continue;
    if (format == SubtitleFormat.vtt &&
        RegExp(
          r'^(?:WEBVTT|NOTE|STYLE|REGION)(?:\s|$)',
        ).hasMatch(lines.first)) {
      continue;
    }
    final timingIndex = lines.first.contains('-->') ? 0 : 1;
    if (lines.length <= timingIndex + 1) continue;
    final match = _timing.firstMatch(lines[timingIndex]);
    if (match == null) continue;
    final cueText = lines
        .skip(timingIndex + 1)
        .join('\n')
        .replaceAll(_tag, '')
        .replaceAllMapped(_vttEntities, (match) => _entities[match[1]]!)
        .trim();
    final cue = _cue(match[1]!, match[2]!, cueText);
    if (cue != null) yield cue;
  }
}

Iterable<SubtitleCue> _assCues(String text) sync* {
  var events = false;
  var columns = <String>[];
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('[')) {
      events = line.toLowerCase() == '[events]';
      continue;
    }
    if (!events) continue;
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final key = line.substring(0, colon).toLowerCase();
    final value = line.substring(colon + 1);
    if (key == 'format') {
      columns = value
          .split(',')
          .map((name) => name.trim().toLowerCase())
          .toList();
      continue;
    }
    if (key != 'dialogue') continue;
    final start = columns.indexOf('start');
    final end = columns.indexOf('end');
    final content = columns.indexOf('text');
    if (start < 0 || end < 0 || content < 0) continue;
    final parts = <String>[];
    var left = 0;
    for (var i = 0; i < content; i++) {
      final comma = value.indexOf(',', left);
      if (comma < 0) break;
      parts.add(value.substring(left, comma));
      left = comma + 1;
    }
    if (parts.length != content) continue;
    final suffix = <String>[];
    var right = value.length;
    for (var i = columns.length - 1; i > content; i--) {
      final comma = value.lastIndexOf(',', right - 1);
      if (comma < left) break;
      suffix.add(value.substring(comma + 1, right));
      right = comma;
    }
    if (suffix.length != columns.length - content - 1) continue;
    final body = value.substring(left, right);
    if (RegExp(r'\\p[1-9]').hasMatch(body)) continue;
    parts.addAll([body, ...suffix.reversed]);
    final cue = _cue(
      parts[start],
      parts[end],
      body
          .replaceAll(_assOverride, '')
          .replaceAll(r'\N', '\n')
          .replaceAll(r'\n', '\n')
          .replaceAll(r'\h', '\u00a0')
          .trim(),
    );
    if (cue != null) yield cue;
  }
}

SubtitleCue? _cue(String rawStart, String rawEnd, String text) {
  final start = _time(rawStart);
  final end = _time(rawEnd);
  if (start == null || end == null || end <= start || text.isEmpty) return null;
  return SubtitleCue(start, end, text);
}
