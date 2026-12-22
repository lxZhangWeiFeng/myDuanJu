import 'dart:convert';

import 'app_language.dart';

const officialModuleRepositoryId = 'official';
const officialModuleRepositoryUrl =
    'https://raw.githubusercontent.com/guoapp-modules/index/main/index.json';
const customModuleRepositoryLimit = 50;

final _repositoryId = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$');
final _githubRepo = RegExp(r'^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$');
final _invalidUrlCharacter = RegExp(r'[\\\s]');
final _repositoryAuthority = RegExp(
  r'^https?://([^/?#]*)',
  caseSensitive: false,
);
final _invalidNameCharacter = RegExp(r'[\x00\r\n]');

String? normalizeModuleRepositoryUrl(String input) {
  final trimmed = input.trim();
  if (utf8.encode(trimmed).length > 2048 ||
      _invalidUrlCharacter.hasMatch(trimmed)) {
    return null;
  }
  final authority = _repositoryAuthority.firstMatch(trimmed)?.group(1);
  if (authority == null || authority.contains('@') || authority.endsWith(':')) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty || uri.port < 1 || uri.port > 65535) {
    return null;
  }
  final host = uri.host.toLowerCase();
  final normalized = uri.replace(host: host, port: uri.port).removeFragment();
  if (normalized.hasPort ||
      (host != 'github.com' && host != 'www.github.com')) {
    return normalized.toString();
  }
  final parts = normalized.path
      .replaceFirst(RegExp(r'^/+'), '')
      .replaceFirst(RegExp(r'/+$'), '')
      .split('/');
  if (parts.length < 2) return null;
  final repo = '${parts[0]}/${parts[1].replaceFirst(RegExp(r'\.git$'), '')}';
  if (!_githubRepo.hasMatch(repo) ||
      repo.endsWith('/.') ||
      repo.endsWith('/..')) {
    return null;
  }
  final String path;
  if (parts.length == 2) {
    path = 'HEAD/index.json';
  } else if (parts.length >= 5 && (parts[2] == 'raw' || parts[2] == 'blob')) {
    path = parts.skip(3).join('/');
  } else {
    return null;
  }
  return 'https://raw.githubusercontent.com/$repo/$path';
}

class ModuleRepository {
  const ModuleRepository({
    this.id = '',
    required this.name,
    required this.url,
    this.enabled = true,
    this.autoUpdate = true,
    this.priority = 0,
    this.note = '',
    this.available = true,
    this.lastSyncedAt,
    this.lastError = '',
    this.moduleCount = 0,
  });

  factory ModuleRepository.fromJson(Map<String, dynamic> json) =>
      ModuleRepository(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        url: json['url'] as String? ?? '',
        enabled: json['enabled'] != false,
        autoUpdate: json['autoUpdate'] != false,
        priority: json['priority'] as int? ?? 0,
        note: json['note'] as String? ?? '',
        available: json['available'] != false,
        lastSyncedAt: switch (json['lastSyncedAt']) {
          final int millis when millis > 0 && millis <= 8640000000000000 =>
            DateTime.fromMillisecondsSinceEpoch(millis),
          _ => null,
        },
        lastError: json['lastError'] as String? ?? '',
        moduleCount: json['moduleCount'] as int? ?? 0,
      );

  final String id;
  final String name;
  final String url;
  final bool enabled;
  final bool autoUpdate;
  final int priority;
  final String note;
  final bool available;
  final DateTime? lastSyncedAt;
  final String lastError;
  final int moduleCount;

  bool get builtIn => id == officialModuleRepositoryId;
  bool get active => enabled && available;
  String get label => builtIn ? tr('官方仓库') : name;

  ModuleRepository withEnabled(bool value) => ModuleRepository(
    id: id,
    name: name,
    url: url,
    enabled: value,
    autoUpdate: autoUpdate,
    priority: priority,
    note: note,
  );

  Map<String, Object> toJson() => {
    if (id.isNotEmpty) 'id': id,
    'name': name,
    'url': url,
    'enabled': enabled,
    'autoUpdate': autoUpdate,
    'priority': priority,
    if (note.isNotEmpty) 'note': note,
  };
}

List<ModuleRepository> readModuleRepositoryBackup(Object? data) {
  Never invalid() => throw FormatException(tr('备份订阅源列表无效'));
  if (data is! List || data.length > customModuleRepositoryLimit + 1) {
    invalid();
  }
  final repositories = <ModuleRepository>[];
  final ids = <String>{};
  final urls = {officialModuleRepositoryUrl};
  var customCount = 0;
  for (final row in data) {
    if (row is! Map ||
        row['id'] is! String ||
        row['name'] is! String ||
        row['url'] is! String ||
        row.containsKey('enabled') && row['enabled'] is! bool ||
        row.containsKey('autoUpdate') && row['autoUpdate'] is! bool ||
        row.containsKey('priority') && row['priority'] is! int ||
        row.containsKey('note') && row['note'] is! String) {
      invalid();
    }
    final id = row['id'] as String;
    final builtIn = id == officialModuleRepositoryId;
    final rawName = (row['name'] as String).trim();
    final name = builtIn ? '官方仓库' : rawName;
    final priority = row['priority'] as int? ?? 0;
    final note = (row['note'] as String? ?? '').trim();
    final url = builtIn
        ? officialModuleRepositoryUrl
        : normalizeModuleRepositoryUrl(row['url'] as String);
    if (!_repositoryId.hasMatch(id) ||
        id == 'bundled' ||
        !ids.add(id) ||
        name.isEmpty ||
        name.runes.length > 64 ||
        _invalidNameCharacter.hasMatch(name) ||
        url == null ||
        !builtIn && !urls.add(url) ||
        priority < -9999 ||
        priority > 9999 ||
        note.runes.length > 200 ||
        !builtIn && ++customCount > customModuleRepositoryLimit) {
      invalid();
    }
    repositories.add(
      ModuleRepository(
        id: id,
        name: name,
        url: url,
        enabled: row['enabled'] != false,
        autoUpdate: row['autoUpdate'] != false,
        priority: priority,
        note: builtIn ? '' : note,
      ),
    );
  }
  return List.unmodifiable(repositories);
}

class ModuleRepositoryProbe {
  const ModuleRepositoryProbe(this.name, this.url, this.moduleCount);

  factory ModuleRepositoryProbe.fromJson(Map<String, dynamic> json) =>
      ModuleRepositoryProbe(
        json['name'] as String? ?? '',
        json['url'] as String? ?? '',
        json['moduleCount'] as int? ?? 0,
      );

  final String name;
  final String url;
  final int moduleCount;
}

typedef ModuleRepositoryBackup = ({
  Future<List<ModuleRepository>> Function() load,
  Future<void> Function(List<ModuleRepository>) save,
});
