import 'catalog_sort.dart';

const danmakuRegexLimit = 30;
const danmakuRegexLength = 120;
final _mergePunctuation = RegExp(r'[~～…`＂＇“”‘’"\x27<>+=\\|•—–]');

String normalizeDanmakuMergeKey(String text) {
  final normalized = normalizedSearchText(
    text,
  ).replaceAll(_mergePunctuation, '');
  final result = StringBuffer();
  int? last;
  var count = 0;
  for (final rune in normalized.runes) {
    count = rune == last ? count + 1 : 1;
    last = rune;
    if (count <= 2) result.writeCharCode(rune);
  }
  return result.toString();
}

RegExp? compileDanmakuRegex(String input) {
  final text = input.trim();
  if (text.isEmpty || text.length > danmakuRegexLength) return null;
  var inClass = false, escaped = false, repetitions = 0;
  for (var i = 0; i < text.length; i++) {
    final char = text[i];
    if (escaped) {
      if (!inClass && '123456789k'.contains(char)) return null;
      escaped = false;
      continue;
    }
    if (char == r'\') {
      escaped = true;
      continue;
    }
    if (char == '[') {
      inClass = true;
      continue;
    }
    if (char == ']') {
      inClass = false;
      continue;
    }
    if (inClass) continue;
    if (char == '(' && i + 1 < text.length && text[i + 1] == '?') {
      if (!text.startsWith('(?:', i)) return null;
      i += 2;
      continue;
    }
    if ('*+?{'.contains(char)) {
      if (i == 0 || text[i - 1] == ')' || ++repetitions > 2) return null;
      if (char == '{') {
        final end = text.indexOf('}', i + 1);
        if (end < 0) return null;
        final bounds = text.substring(i + 1, end).split(',');
        if (bounds.any(
          (part) => part.isNotEmpty && (int.tryParse(part) ?? 201) > 200,
        )) {
          return null;
        }
        i = end;
      }
    }
  }
  try {
    return RegExp(text, caseSensitive: false, unicode: true);
  } on FormatException {
    return null;
  }
}

List<String> normalizeDanmakuRegexes(Object? input) {
  if (input is! List) return const [];
  final rules = <String>{};
  for (final raw in input.whereType<String>().take(300)) {
    final text = raw.trim();
    if (!rules.contains(text) && compileDanmakuRegex(text) != null) {
      rules.add(text);
    }
    if (rules.length >= danmakuRegexLimit) break;
  }
  return List.unmodifiable(rules);
}

String? normalizeDanmakuServerUrl(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  if (text.isEmpty) return '';
  if (text.length > 2048 || text.contains(RegExp(r'\s'))) return null;
  final uri = Uri.tryParse(text);
  if (uri == null ||
      !const {'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    return null;
  }
  return uri
      .replace(path: uri.path.replaceFirst(RegExp(r'/+$'), ''))
      .toString();
}
