import 'dart:async';

import 'app_language.dart';
import 'core_bridge.dart';
import 'source_modules.dart';

typedef _Preparation = ({
  ModuleIndexEntry entry,
  SourceModule? module,
  Object? error,
});

Future<void> runModuleInstallQueue(
  AppRepository repository,
  List<ModuleIndexEntry> entries, {
  required bool Function() canContinue,
  required Future<bool> Function() ensurePython,
  required Future<bool> Function(ModuleIndexEntry, SourceModule) install,
  required void Function(ModuleIndexEntry, Object) onFailure,
  Map<String, SourceModule>? prepared,
  bool serial = false,
}) async {
  Future<bool>? python;
  Future<_Preparation> prepare(ModuleIndexEntry entry) async {
    try {
      if (entry.isPython && !await (python ??= ensurePython())) {
        return (entry: entry, module: null, error: tr('未安装 Python 运行环境'));
      }
      if (!canContinue()) return (entry: entry, module: null, error: null);
      if (prepared != null) {
        final module = prepared[entry.id];
        if (module == null || module.id != entry.id || module.token.isEmpty) {
          throw AppFailure(tr('备份模块列表无效'));
        }
        return (entry: entry, module: module, error: null);
      }
      final module = await repository.prepareModule(
        indexed: entry.id,
        repositoryId: entry.repositoryId,
        repositoryUrl: entry.bundled ? '' : entry.repositoryUrl,
        version: entry.bundled ? '' : entry.version,
        bundled: entry.bundled,
      );
      return (entry: entry, module: module, error: null);
    } catch (error) {
      return (entry: entry, module: null, error: error);
    }
  }

  Future<void> discard(List<String> tokens) async {
    try {
      await repository.discardModulePackages(tokens);
    } catch (_) {}
  }

  final limit = serial ? 1 : 2;
  final pending = <Future<_Preparation>>[];
  final unused = <String>[];
  var next = 0;
  try {
    while (canContinue()) {
      while (next < entries.length && pending.length < limit && canContinue()) {
        final entry = entries[next];
        if (entry.isPython && python == null && pending.isNotEmpty) break;
        pending.add(prepare(entry));
        next++;
      }
      if (pending.isEmpty) break;
      final (:entry, :module, :error) = await pending.removeAt(0);
      if (module != null) unused.add(module.token);
      if (!canContinue()) break;
      if (error != null) {
        onFailure(entry, error);
      } else if (module != null) {
        try {
          if (await install(entry, module)) unused.removeLast();
        } catch (failure) {
          onFailure(entry, failure);
        }
      }
    }
  } finally {
    if (unused.isNotEmpty) await discard(unused);
    for (final future in pending) {
      unawaited(
        future.then((preparation) async {
          if (preparation.module case final module?) {
            await discard([module.token]);
          }
        }),
      );
    }
  }
}
