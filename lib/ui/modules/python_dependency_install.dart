part of 'modules_page.dart';

Widget _pythonDependencyDialog<T>(
  BuildContext context, {
  required String title,
  required Widget body,
  required String close,
  String? action,
  VoidCallback? onAction,
  bool danger = false,
}) {
  void dismiss() => Navigator.pop<T>(context);
  if (isAndroidUi(context)) {
    return CineDialogPanel(
      title: title,
      body: body,
      actions: [
        CineFilterPill(label: close, onPressed: dismiss),
        if (action != null)
          CineActionPill(label: action, onPressed: onAction, danger: danger),
      ],
    );
  }
  return AlertDialog(
    title: Text(title),
    content: SizedBox(width: 520, child: SingleChildScrollView(child: body)),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(onPressed: dismiss, child: Text(close)),
      ),
      if (action != null)
        FocusRing(
          radius: 20,
          child: FilledButton(onPressed: onAction, child: Text(action)),
        ),
    ],
  );
}

typedef _PythonDependencyInput = ({String name, String version, String sha256});

class _PythonDependencyEditor extends StatefulWidget {
  const _PythonDependencyEditor({this.filename});

  final String? filename;

  @override
  State<_PythonDependencyEditor> createState() =>
      _PythonDependencyEditorState();
}

class _PythonDependencyEditorState extends State<_PythonDependencyEditor> {
  final _name = TextEditingController();
  final _version = TextEditingController();
  final _digest = TextEditingController();
  static final _sha256 = RegExp(r'^[0-9a-fA-F]{64}$');

  @override
  void dispose() {
    _name.dispose();
    _version.dispose();
    _digest.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_name, _version, _digest]),
    builder: (context, _) {
      final filename = widget.filename;
      final local = filename != null;
      final name = _name.text.trim();
      final version = _version.text.trim();
      final sha256 = _digest.text.trim();
      final ready = local
          ? _sha256.hasMatch(sha256)
          : name.isNotEmpty && version.isNotEmpty;
      Widget input(TextEditingController controller, String label, int limit) =>
          FormTextField(
            controller: controller,
            url: true,
            maxLength: limit,
            keyboardType: TextInputType.visiblePassword,
            decoration: isAndroidUi(context)
                ? cineFieldDecoration(context, label: label)
                : InputDecoration(labelText: label),
          );
      return _pythonDependencyDialog<_PythonDependencyInput>(
        context,
        title: local ? tr('导入本地 wheel') : tr('从 PyPI 安装依赖'),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            if (local) ...[
              SelectableText(filename),
              Text(tr('请填写可信发布方公布的 SHA-256，仅核对自己计算的摘要不能验证来源。')),
              input(_digest, 'SHA-256', 64),
            ] else ...[
              Text(tr('请填写 PyPI 上的发行包名和明确版本。发行包名可能与脚本里的导入名不同。')),
              input(_name, tr('PyPI 发行包名'), 64),
              input(_version, tr('版本号'), 80),
            ],
          ],
        ),
        close: tr('取消'),
        action: tr('检查依赖包'),
        onAction: ready
            ? () => Navigator.pop<_PythonDependencyInput>(context, (
                name: name,
                version: version,
                sha256: sha256,
              ))
            : null,
      );
    },
  );
}

Future<PythonDependencyPreview?> _prepareLocalPythonWheel(
  BuildContext context,
  AppRepository repository, {
  required bool Function() canContinue,
  required ValueChanged<String?> onProgress,
}) async {
  final PlatformFile? file;
  try {
    file = await FilePicker.pickFile(
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isAndroid ? null : ['whl'],
    );
  } on PlatformException catch (error) {
    if (error.code == 'explorer_not_found') {
      throw AppFailure(tr('当前设备没有系统文件管理器'));
    }
    rethrow;
  }
  if (file == null || !canContinue() || !context.mounted) return null;
  final filename = file.name;
  if (!filename.endsWith('.whl')) throw AppFailure(tr('请选择发布方提供的 .whl 文件'));
  const maxBytes = 8 * 1024 * 1024;
  final size = await file.length();
  if (size != null && (size <= 0 || size > maxBytes)) {
    throw AppFailure(tr('Python wheel 为空或超过 8 MiB'));
  }
  if (!canContinue() || !context.mounted) return null;
  final input = await showDialog<_PythonDependencyInput>(
    context: context,
    animationStyle: cineDialogAnimation(context),
    builder: (_) => _PythonDependencyEditor(filename: filename),
  );
  if (input == null || !canContinue()) return null;
  onProgress(tr('正在校验 Python 依赖包…'));
  Directory? temporary;
  try {
    var location = file.path;
    if (location == null) {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (!canContinue()) return null;
        if (bytes.length + chunk.length > maxBytes) {
          throw AppFailure(tr('Python wheel 为空或超过 8 MiB'));
        }
        bytes.add(chunk);
      }
      temporary = await (await getApplicationCacheDirectory()).createTemp(
        'python-wheel-',
      );
      location = path.join(temporary.path, 'package.whl');
      await File(location).writeAsBytes(bytes.takeBytes());
    }
    if (!canContinue()) return null;
    return await repository.preparePythonDependency(
      file: location,
      filename: filename,
      sha256: input.sha256,
    );
  } finally {
    if (temporary != null) {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException catch (_) {}
    }
  }
}

Future<PythonDependencyInfo?> _installPythonWheel(
  BuildContext context,
  AppRepository repository, {
  required bool fromPyPI,
  required bool Function() canContinue,
  required ValueChanged<String?> onProgress,
}) async {
  if (!canContinue() || !context.mounted) return null;
  PythonDependencyPreview? preview;
  try {
    if (fromPyPI) {
      final input = await showDialog<_PythonDependencyInput>(
        context: context,
        animationStyle: cineDialogAnimation(context),
        builder: (_) => const _PythonDependencyEditor(),
      );
      if (input == null || !canContinue()) return null;
      onProgress(tr('正在从 PyPI 下载并校验依赖…'));
      preview = await repository.preparePythonDependency(
        name: input.name,
        version: input.version,
      );
    } else {
      preview = await _prepareLocalPythonWheel(
        context,
        repository,
        canContinue: canContinue,
        onProgress: onProgress,
      );
    }
    if (preview == null || !canContinue() || !context.mounted) return null;
    final dependency = preview.dependency;
    final update = preview.previous.isNotEmpty;
    final message = [
      preview.filename,
      preview.fromPyPI ? tr('已核对 PyPI 公布的 SHA-256。') : tr('已核对输入的 SHA-256。'),
      'SHA-256: ${dependency.sha256}',
      if (dependency.imports.isNotEmpty)
        tr('提供的导入名：{0}', [_pythonImportNames(dependency.imports)]),
      if (dependency.requiresPython.isNotEmpty)
        tr('包声明的 Python 版本要求：{0}', [dependency.requiresPython]),
      if (dependency.requires.isNotEmpty)
        tr('包声明的其他依赖（不会自动安装）：{0}', [dependency.requires.join(tr('；'))]),
      if (dependency.requiresCount > dependency.requires.length)
        tr('仅显示部分依赖声明'),
      if (update) tr('将替换当前安装的版本：{0}', [preview.previous]),
      tr('此依赖由所有 Python 站源共享。只安装可信依赖；通过校验不代表库的接口一定兼容 WASI。'),
    ].join('\n\n');
    onProgress(null);
    final accepted = await showDialog<bool>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (dialog) => _pythonDependencyDialog<bool>(
        dialog,
        title: update
            ? tr('替换 {0}？', [dependency.label])
            : tr('安装 {0}？', [dependency.label]),
        body: SelectableText(message),
        close: tr('取消'),
        action: update ? tr('替换') : tr('安装'),
        onAction: () => Navigator.pop(dialog, true),
      ),
    );
    if (accepted != true || !canContinue()) return null;
    onProgress(tr('正在安装 Python 依赖…'));
    await repository.installPythonDependency(preview);
    return canContinue() ? dependency : null;
  } finally {
    if (preview != null && canContinue()) {
      try {
        await repository.discardPythonDependency(preview.token);
      } catch (_) {}
    }
  }
}

Future<PythonDependencyInfo?> _removePythonWheel(
  BuildContext context,
  AppRepository repository, {
  required bool Function() canContinue,
  required ValueChanged<String?> onProgress,
}) async {
  onProgress(tr('正在读取已安装的 Python 依赖…'));
  final items = await repository.pythonDependencies();
  if (!canContinue() || !context.mounted) return null;
  onProgress(null);
  final item = await showDialog<PythonDependencyInfo>(
    context: context,
    animationStyle: cineDialogAnimation(context),
    builder: (dialog) => _pythonDependencyDialog<PythonDependencyInfo>(
      dialog,
      title: tr('已安装的 Python 依赖'),
      body: items.isEmpty
          ? Text(tr('没有已安装的 Python 依赖'))
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Text(tr('选择依赖以删除。删除后不会卸载站源。')),
                SettingsCard(
                  children: [
                    for (final item in items)
                      SettingsTile(
                        title: item.label,
                        icon: item.error.isEmpty
                            ? Icons.inventory_2_outlined
                            : Icons.warning_amber_rounded,
                        subtitle: item.error.isNotEmpty
                            ? item.error
                            : item.imports.isEmpty
                            ? null
                            : _pythonImportNames(item.imports),
                        onTap: () => Navigator.pop(dialog, item),
                      ),
                  ],
                ),
              ],
            ),
      close: tr('关闭'),
    ),
  );
  if (item == null || !canContinue() || !context.mounted) return null;
  final accepted = await showDialog<bool>(
    context: context,
    animationStyle: cineDialogAnimation(context),
    builder: (dialog) => _pythonDependencyDialog<bool>(
      dialog,
      title: tr('删除 {0}？', [item.label]),
      body: Text(tr('其他 Python 站源也将无法使用此依赖。')),
      close: tr('取消'),
      action: tr('删除'),
      danger: true,
      onAction: () => Navigator.pop(dialog, true),
    ),
  );
  if (accepted != true || !canContinue()) return null;
  onProgress(tr('正在删除 Python 依赖…'));
  await repository.removePythonDependency(item.id);
  return canContinue() ? item : null;
}
