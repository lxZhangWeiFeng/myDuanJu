import 'package:lpinyin/lpinyin.dart';

import 'app_language.dart';
import 'catalog_sort.dart';
import 'source_modules.dart';

Iterable<String> _pinyinKeywords(String name) sync* {
  final text = normalizedSearchText(name);
  yield PinyinHelper.getPinyinE(text, separator: '');
  try {
    yield PinyinHelper.getShortPinyin(text);
  } on PinyinException {
    return;
  }
}

String sourceSearchKeywords(String name, Iterable<String> extra) =>
    [name, ...extra, ..._pinyinKeywords(name)].join('\n');

bool matchesSourceKeywords(String keywords, String query) {
  final term = query.trim().toLowerCase();
  if (term.isEmpty || keywords.toLowerCase().contains(term)) return true;
  final normalized = normalizedSearchText(term);
  return normalized.isNotEmpty &&
      keywords
          .split('\n')
          .any((word) => normalizedSearchText(word).contains(normalized));
}

bool matchesModuleQuery(
  SourceModule module,
  String query, {
  String customGroup = '',
}) =>
    query.trim().isEmpty ||
    matchesSourceKeywords(
      sourceSearchKeywords(module.name, [
        module.id,
        module.description,
        customGroup,
        ...module.hosts,
      ]),
      query,
    );

bool matchesModuleIndexQuery(ModuleIndexEntry entry, String query) =>
    query.trim().isEmpty ||
    matchesSourceKeywords(
      sourceSearchKeywords(entry.name, [
        entry.id,
        entry.description,
        entry.repo,
      ]),
      query,
    );

enum SourceSectionKind { pinned, named, regular, restricted, disabled }

typedef SourceSectionKey = ({SourceSectionKind kind, String name});

String sourceSectionTitle(SourceSectionKey section) => switch (section.kind) {
  SourceSectionKind.pinned => tr('常用置顶'),
  SourceSectionKind.named => section.name,
  SourceSectionKind.regular => tr('常规站源'),
  SourceSectionKind.restricted => tr('限制级站源'),
  SourceSectionKind.disabled => tr('已停用'),
};

Map<SourceSectionKey, List<T>> groupSourceItems<T>(
  Iterable<T> items, {
  required String Function(T) idOf,
  required bool Function(T) isAdult,
  required Set<String> pinned,
  required String Function(String) customGroupOf,
  bool Function(String)? isEnabled,
  String Function(String)? builtInGroupOf,
}) {
  final sections = <SourceSectionKey, List<T>>{};
  for (final item in items) {
    final id = idOf(item);
    final custom = customGroupOf(id).trim();
    final builtIn = (builtInGroupOf?.call(id) ?? '').trim();
    final key = switch ((
      isEnabled?.call(id) ?? true,
      pinned.contains(id),
      custom,
      isAdult(item),
      builtIn,
    )) {
      (false, _, _, _, _) => (kind: SourceSectionKind.disabled, name: ''),
      (true, true, _, _, _) => (kind: SourceSectionKind.pinned, name: ''),
      (_, _, final name, _, _) when name.isNotEmpty => (
        kind: SourceSectionKind.named,
        name: name,
      ),
      (_, _, _, true, _) => (kind: SourceSectionKind.restricted, name: ''),
      (_, _, _, _, final name) when name.isNotEmpty => (
        kind: SourceSectionKind.named,
        name: name,
      ),
      _ => (kind: SourceSectionKind.regular, name: ''),
    };
    (sections[key] ??= []).add(item);
  }
  return {
    for (final kind in SourceSectionKind.values)
      for (final entry in sections.entries)
        if (entry.key.kind == kind) entry.key: entry.value,
  };
}
