import 'dart:ui';

import 'app_language_en.dart';

const appLanguages = {'system': '跟随系统', 'zh': '简体中文', 'en': 'English'};

final _placeholder = RegExp(r'\{(\d+)\}');

final _nativeModuleError = RegExp(
  r'^([a-z0-9][a-z0-9_-]{0,31})：(.+)$',
  dotAll: true,
);
final _nativeModuleExportLimit = RegExp(r'^一次最多导出 ([0-9]+) 个站源，请分批导出$');

var _setting = 'zh';
var _english = false;

String get languageSetting => _setting;
bool get englishActive => _english;

Locale get appLocale =>
    _english ? const Locale('en', 'US') : const Locale('zh', 'CN');

bool applyLanguage(String setting) {
  _setting = appLanguages.containsKey(setting) ? setting : 'zh';
  final english = switch (_setting) {
    'en' => true,
    'zh' => false,
    _ => PlatformDispatcher.instance.locale.languageCode != 'zh',
  };
  if (english == _english) return false;
  _english = english;
  return true;
}

String trNativeError(String text) {
  if (!_english) return text;
  final translated = tr(text);
  if (translated != text) return translated;
  final source = _nativeModuleError.firstMatch(text);
  final reason = source?.group(2)?.trimLeft() ?? text;
  final limit = _nativeModuleExportLimit.firstMatch(reason);
  final message = limit == null
      ? tr(reason)
      : tr('一次最多导出 {0} 个站源，请分批导出', [limit.group(1)]);
  return source == null ? message : '${source.group(1)}: $message';
}

String tr(String text, [List<Object?> args = const []]) {
  final template = _english ? englishTexts[text] ?? text : text;
  if (args.isEmpty) return template;
  return template.replaceAllMapped(_placeholder, (match) {
    final index = int.parse(match.group(1)!);
    return index < args.length ? '${args[index]}' : match.group(0)!;
  });
}
