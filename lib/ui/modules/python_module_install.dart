part of 'modules_page.dart';

extension _PythonModuleActions on _ModulesPageState {
  bool _canContinuePython(int epoch) =>
      mounted &&
      _store.profile.admin &&
      !_store.locked &&
      _store.profileEpoch == epoch;

  Future<void> _managePython() => _run(() async {
    await _configurePython(_store.profileEpoch, importing: false);
  });

  Future<bool> _configurePython(int epoch, {required bool importing}) =>
      configurePythonModuleRuntime(
        context,
        _repository,
        importing: importing,
        canContinue: () => _canContinuePython(epoch),
        onProgress: (progress) {
          if (progress == null) {
            _showPythonProgress();
          } else if (importing) {
            _showPythonProgress(importing: progress);
          } else {
            _showPythonProgress(runtime: progress);
          }
        },
        onDone: importing
            ? null
            : (installed) => _show(
                installed ? tr('Python 运行环境已安装') : tr('Python 运行环境已删除'),
              ),
      );

  Future<void> _installPython() => _run(() async {
    final epoch = _store.profileEpoch;
    final PlatformFile? file;
    try {
      file = await FilePicker.pickFile(
        type: Platform.isAndroid ? FileType.any : FileType.custom,
        allowedExtensions: Platform.isAndroid ? null : ['py'],
      );
    } on PlatformException catch (error) {
      if (error.code == 'explorer_not_found') {
        throw AppFailure(tr('当前设备没有系统文件管理器'));
      }
      rethrow;
    }
    if (file == null || !_canContinuePython(epoch)) return;
    if (path.extension(file.name).toLowerCase() != '.py') {
      throw AppFailure(tr('请选择 .py 站源文件'));
    }
    const limit = 512 * 1024;
    final size = await file.length();
    if (size != null && (size <= 0 || size > limit)) {
      throw AppFailure(tr('Python 站源文件为空或超过 512 KiB'));
    }
    if (!_canContinuePython(epoch) ||
        !await _configurePython(epoch, importing: true) ||
        !_canContinuePython(epoch)) {
      return;
    }
    final repository = _repository;
    Directory? temporary;
    SourceModule? module;
    try {
      _showPythonProgress(importing: tr('正在检查 Python 站源…'));
      var location = file.path;
      if (location == null) {
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in file.readAsByteStream()) {
          if (bytes.length + chunk.length > limit) {
            throw AppFailure(tr('Python 站源文件超过 512 KiB'));
          }
          bytes.add(chunk);
        }
        temporary = await (await getApplicationCacheDirectory()).createTemp(
          'python-source-',
        );
        location = path.join(temporary.path, 'main.py');
        await File(location).writeAsBytes(bytes.takeBytes());
      }
      if (!_canContinuePython(epoch)) return;
      module = await repository.preparePythonModule(location, file.name);
      if (_canContinuePython(epoch)) await _install(module);
    } finally {
      _showPythonProgress();
      if (temporary != null) {
        try {
          await temporary.delete(recursive: true);
        } on FileSystemException catch (_) {}
      }
      if (module != null && _canContinuePython(epoch)) {
        try {
          await repository.discardModulePackages([module.token]);
        } on AppFailure catch (_) {}
      }
    }
  });
}
