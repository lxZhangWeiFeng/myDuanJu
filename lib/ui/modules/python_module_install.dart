part of 'modules_page.dart';

Future<String?> _installLocalPythonModule(
  BuildContext context,
  AppRepository repository,
  LocalStore store, {
  required bool Function() canContinue,
  required ValueChanged<String?> onProgress,
  required ValueChanged<PythonRuntimeInfo> onStatus,
}) async {
  if (!canContinue()) return null;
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
  if (file == null || !canContinue()) return null;
  if (path.extension(file.name).toLowerCase() != '.py') {
    throw AppFailure(tr('请选择 .py 站源文件'));
  }
  const limit = 512 * 1024;
  final size = await file.length();
  if (size != null && (size <= 0 || size > limit)) {
    throw AppFailure(tr('Python 站源文件为空或超过 512 KiB'));
  }
  if (!context.mounted ||
      !await configurePythonModuleRuntime(
        context,
        repository,
        canContinue: canContinue,
        onProgress: onProgress,
        onStatus: onStatus,
      ) ||
      !canContinue()) {
    return null;
  }
  Directory? temporary;
  SourceModule? module;
  try {
    onProgress(tr('正在检查 Python 站源…'));
    var location = file.path;
    if (location == null) {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (!canContinue()) return null;
        if (bytes.length + chunk.length > limit) {
          throw AppFailure(tr('Python 站源文件超过 512 KiB'));
        }
        bytes.add(chunk);
      }
      temporary = await (await getApplicationCacheDirectory()).createTemp(
        'python-source-',
      );
      if (!canContinue()) return null;
      location = path.join(temporary.path, 'main.py');
      await File(location).writeAsBytes(bytes.takeBytes());
    }
    if (!canContinue()) return null;
    module = await repository.preparePythonModule(location, file.name);
    if (!context.mounted || !canContinue()) return null;
    onProgress(null);
    return await _installPreparedModule(context, repository, store, module);
  } finally {
    if (temporary != null) {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException catch (_) {}
    }
    if (module != null) {
      try {
        await repository.discardModulePackages([module.token]);
      } catch (_) {}
    }
  }
}
