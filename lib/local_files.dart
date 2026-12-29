import 'dart:convert';
import 'dart:io';

import 'app_language.dart';
import 'local_store_persistence.dart';

import 'package:path/path.dart' as path;

class LocalFiles implements LocalStorePersistence {
  LocalFiles(this.root);

  static const marker = 'users.json';

  final Directory root;

  Directory get _staging => Directory('${root.path}.new');
  Directory get _retired => Directory('${root.path}.old');

  File _file(Directory directory, String name) =>
      File(path.join(directory.path, name));

  Future<void> _writes = Future<void>.value();
  static int _nextTemporaryFile = 0;
  static int _nextCorruptFile = 0;

  Future<void> _enqueueWrite(Future<void> Function() action) {
    final next = _writes.catchError((Object _) {}).then<void>((_) => action());
    _writes = next;
    return next;
  }

  Future<bool> _complete(Directory directory) async =>
      await _file(directory, marker).exists() ||
      await File('${_file(directory, marker).path}.bak').exists();

  Future<bool> _hasData(Directory directory) async {
    if (!await directory.exists()) return false;
    await for (final entry in directory.list(followLinks: false)) {
      final name = path.basename(entry.path);
      if (const {
            'users',
            marker,
            'users.json.bak',
            'settings.json',
            'settings.json.bak',
          }.contains(name) ||
          name.endsWith('.corrupt')) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<bool> exists() async {
    if (!await _hasData(root)) {
      for (final candidate in [_staging, _retired]) {
        if (candidate.path == _staging.path
            ? !await _complete(candidate)
            : !await _hasData(candidate)) {
          continue;
        }
        if (await root.exists()) await root.delete(recursive: true);
        await candidate.rename(root.path);
        break;
      }
    }
    if (await _hasData(root) && !await _complete(root)) return true;
    for (final leftover in [_staging, _retired]) {
      if (await leftover.exists()) await leftover.delete(recursive: true);
    }
    return _complete(root);
  }

  @override
  Future<Object?> read(String name, {void Function()? onFallback}) async {
    final file = _file(root, name);
    final backup = File('${file.path}.bak');
    var found = false;
    for (final candidate in [file, backup]) {
      if (!await candidate.exists()) continue;
      found = true;
      final bytes = await load(candidate);
      try {
        final value = jsonDecode(utf8.decode(bytes));
        if (candidate == backup || value == null) onFallback?.call();
        return value;
      } on FormatException {
        continue;
      }
    }
    if (found) throw FormatException(tr('{0} 内容无法解析', [name]));
    if (onFallback != null && await file.parent.exists()) {
      await for (final entry in file.parent.list(followLinks: false)) {
        if (entry.path.startsWith('${file.path}.') &&
            entry.path.endsWith('.corrupt')) {
          onFallback();
          break;
        }
      }
    }
    return null;
  }

  @override
  Future<void> quarantine(String name) async {
    final file = _file(root, name);
    for (final candidate in [file, File('${file.path}.bak')]) {
      if (!await candidate.exists()) continue;
      var target = File('${candidate.path}.corrupt');
      while (await target.exists()) {
        target = File(
          '${candidate.path}.${DateTime.now().microsecondsSinceEpoch}.${++_nextCorruptFile}.corrupt',
        );
      }
      await candidate.rename(target.path);
    }
  }

  Future<List<int>> load(File file) => file.readAsBytes();

  Future<void> persist(File file, String content, {bool flush = true}) =>
      file.writeAsString(content, flush: flush);

  Future<void> _write(
    Directory directory,
    String name,
    Object? value, {
    bool flush = true,
  }) async {
    final file = _file(directory, name);
    await file.parent.create(recursive: true);
    final temp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.${++_nextTemporaryFile}.tmp',
    );
    try {
      await persist(temp, jsonEncode(value), flush: flush);
      if (await file.exists()) await file.rename('${file.path}.bak');
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) {
        await temp.delete().catchError((Object _) => temp);
      }
    }
  }

  @override
  Future<void> write(String name, Object? value, {bool flush = true}) =>
      _enqueueWrite(() => _write(root, name, value, flush: flush));

  Future<void> writeBatch(Map<String, Object?> files) {
    if (files.isEmpty) return Future<void>.value();
    return _replace(files, preserveExisting: true);
  }

  @override
  Future<void> replaceAll(Map<String, Object?> files) =>
      _replace(files, preserveExisting: false);

  Future<void> _replace(
    Map<String, Object?> files, {
    required bool preserveExisting,
  }) => _enqueueWrite(() async {
    try {
      if (await _staging.exists()) await _staging.delete(recursive: true);
      if (preserveExisting && await root.exists()) {
        await for (final entity in root.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is Directory) continue;
          if (entity is! File) {
            throw FileSystemException('Invalid store file', entity.path);
          }
          final target = _file(
            _staging,
            path.relative(entity.path, from: root.path),
          );
          await target.parent.create(recursive: true);
          await entity.copy(target.path);
        }
      }
      for (final entry in files.entries) {
        if (entry.key != marker) await _write(_staging, entry.key, entry.value);
      }
      if (!preserveExisting || files.containsKey(marker)) {
        await _write(_staging, marker, files[marker]);
      }
    } catch (_) {
      await _staging.delete(recursive: true).catchError((Object _) => _staging);
      rethrow;
    }
    if (await _retired.exists()) await _retired.delete(recursive: true);
    if (await root.exists()) await root.rename(_retired.path);
    try {
      await _staging.rename(root.path);
    } catch (_) {
      if (await _retired.exists()) await _retired.rename(root.path);
      if (await _staging.exists()) await _staging.delete(recursive: true);
      rethrow;
    }
    await _retired.delete(recursive: true).catchError((Object _) => _retired);
  });

  @override
  Future<void> remove(String directory) async {
    final target = Directory(path.join(root.path, directory));
    if (await target.exists()) await target.delete(recursive: true);
  }

  @override
  Future<Map<String, String>> dump() async {
    final files = <String, String>{};
    if (!await root.exists()) return files;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File) continue;
      final name = path.relative(entity.path, from: root.path);
      files[name.replaceAll(r'\', '/')] = await entity
          .readAsString()
          .catchError((Object _) => '');
    }
    return files;
  }
}
