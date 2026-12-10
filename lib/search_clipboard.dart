import 'package:flutter/widgets.dart' show StringCharacters;

final _lineBreaks = RegExp(r'[\r\n\u0085\u2028\u2029]+');

String normalizeClipboardSearchText(String? text) => (text ?? '')
    .split(_lineBreaks)
    .map((line) => line.trim())
    .where((line) => line.isNotEmpty)
    .join(' ');

String? clipboardSearchQuery(
  String? text, {
  String current = '',
  String submitted = '',
}) {
  final query = normalizeClipboardSearchText(text);
  if (query.isEmpty ||
      query.characters.length > 48 ||
      query == normalizeClipboardSearchText(current) ||
      query == normalizeClipboardSearchText(submitted)) {
    return null;
  }
  return query;
}
