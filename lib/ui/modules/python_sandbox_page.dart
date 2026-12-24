part of 'modules_page.dart';

String _pythonImportNames(Iterable<String> names, {int limit = 6}) {
  final entries = names.toList();
  final text = entries.take(limit).join(tr('、'));
  return entries.length > limit
      ? tr('{0} 等 {1} 项', [text, entries.length])
      : text;
}

String _pythonCheckSummary(PythonCompatibility report) {
  final startup = _pythonImportNames(report.unavailable(conditional: false));
  final conditional = _pythonImportNames(report.unavailable(conditional: true));
  return [
    if (startup.isNotEmpty) tr('顶层导入不可用：{0}', [startup]),
    if (conditional.isNotEmpty) tr('条件或延迟导入不可用：{0}', [conditional]),
    if (!report.inventoryReady)
      tr('运行环境未就绪，暂无法核对库是否可用。')
    else if (!report.hasUnavailable)
      tr('未发现不可用的静态导入。'),
    if (report.hasDynamicImports || report.incomplete)
      tr('存在未完全检查的导入，仍需实际运行验证。'),
  ].join('\n');
}

class _PythonSandboxPage extends StatefulWidget {
  const _PythonSandboxPage({required this.repository, required this.store});

  final AppRepository repository;
  final LocalStore store;

  @override
  State<_PythonSandboxPage> createState() => _PythonSandboxPageState();
}

class _PythonSandboxPageState extends State<_PythonSandboxPage> {
  late final int _epoch;
  PythonRuntimeInfo? _runtime;
  String? _statusError;
  String? _progress;
  ({String message, bool warning})? _feedback;
  List<PythonSourceCheck>? _checks;
  bool _checking = false;
  bool _working = false;
  bool _leaving = false;

  bool get _busy => _checking || _working;
  bool get _available => !Platform.isIOS && _canContinue();

  bool _canContinue() =>
      mounted && !_leaving && _canManageModules(widget.store, _epoch);

  @override
  void initState() {
    super.initState();
    _epoch = widget.store.profileEpoch;
    _checkRuntime();
  }

  void _setRuntime(PythonRuntimeInfo info) => setState(() {
    if (_runtime?.installed != info.installed ||
        _runtime?.version != info.version) {
      _checks = null;
    }
    _runtime = info;
    _statusError = null;
  });

  void _showProgress(String? message) {
    if (_canContinue()) setState(() => _progress = message);
  }

  Future<void> _checkRuntime() async {
    if (!_available || _busy) return;
    setState(() {
      _checking = true;
      _feedback = null;
    });
    try {
      final runtime = await widget.repository.pythonRuntime();
      if (_canContinue()) _setRuntime(runtime);
    } catch (failure) {
      if (_canContinue()) {
        setState(() {
          _runtime = null;
          _statusError = '$failure';
          _checks = null;
        });
      }
    } finally {
      if (mounted && !_leaving) setState(() => _checking = false);
    }
  }

  Future<void> _run(Future<String?> Function() work) async {
    if (!_available || _busy) return;
    setState(() {
      _working = true;
      _feedback = null;
    });
    try {
      final message = await work();
      if (_canContinue() && message != null) {
        setState(() => _feedback = (message: message, warning: false));
      }
    } catch (failure) {
      if (_canContinue()) {
        setState(() => _feedback = (message: '$failure', warning: true));
      }
    } finally {
      if (mounted && !_leaving) {
        setState(() {
          _working = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _changeRuntime(PythonRuntimeInfo info) => _run(() async {
    final result = await changePythonModuleRuntime(
      context,
      widget.repository,
      info,
      canContinue: _canContinue,
      onProgress: _showProgress,
    );
    if (result == null || !_canContinue()) return null;
    _setRuntime(result);
    return result.installed ? tr('Python 运行环境已安装') : tr('Python 运行环境已删除');
  });

  Future<void> _importSource() => _run(() async {
    final message = await _installLocalPythonModule(
      context,
      widget.repository,
      widget.store,
      canContinue: _canContinue,
      onProgress: _showProgress,
      onStatus: _setRuntime,
    );
    if (message != null && _canContinue()) setState(() => _checks = null);
    return message;
  });

  Future<void> _addDependency({required bool fromPyPI}) => _run(() async {
    final installed = await _installPythonWheel(
      context,
      widget.repository,
      fromPyPI: fromPyPI,
      canContinue: _canContinue,
      onProgress: _showProgress,
    );
    if (installed == null || !_canContinue()) return null;
    setState(() => _checks = null);
    return tr('已安装共享依赖 {0}', [installed.label]);
  });

  Future<void> _manageDependencies() => _run(() async {
    final removed = await _removePythonWheel(
      context,
      widget.repository,
      canContinue: _canContinue,
      onProgress: _showProgress,
    );
    if (removed == null || !_canContinue()) return null;
    setState(() => _checks = null);
    return tr('已删除共享依赖 {0}', [removed.label]);
  });

  Future<void> _scanCompatibility() => _run(() async {
    setState(() {
      _checks = null;
      _progress = tr('正在检查已安装的 Python 站源…');
    });
    final checks = await widget.repository.checkPythonCompatibility();
    if (_canContinue()) {
      setState(
        () => _checks = [
          ...checks.where((item) => item.hasIssue),
          ...checks.where((item) => !item.hasIssue),
        ],
      );
    }
    return null;
  });

  Future<void> _showCheck(PythonSourceCheck check) async {
    if (!_available || _busy) return;
    final store = widget.store;
    final report = check.compatibility;
    final latest = check.lastIssue;
    String namesWith(PythonImportStatus status) =>
        (report?.imports ?? const <PythonImportCheck>[])
            .where((item) => item.status == status)
            .map((item) => item.name)
            .join(tr('、'));
    final message = [
      if (check.error.isNotEmpty) check.error,
      if (report != null) ...[
        tr('目标运行包：CPython WASI {0}', [report.runtimeVersion]),
        _pythonCheckSummary(report),
        for (final (status, label) in [
          (PythonImportStatus.missing, tr('运行包未提供')),
          (PythonImportStatus.relative, tr('单文件站源不支持的相对导入')),
          (PythonImportStatus.provided, tr('运行包中找到')),
          (PythonImportStatus.bridge, tr('内置兼容接口')),
          (PythonImportStatus.shared, tr('由共享依赖提供')),
          (PythonImportStatus.unchecked, tr('未核对的导入项')),
        ])
          if (namesWith(status) case final names when names.isNotEmpty)
            tr('{0}：{1}', [label, names]),
      ],
      if (latest != null) tr('本次启动最近一次运行异常：{0}', [latest.message]),
      tr('静态检查不执行脚本，不能验证库的功能或实际运行结果。'),
    ].join('\n\n');
    await showDialog<void>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (dialog) => ListenableBuilder(
        listenable: store.sessionListenable,
        builder: (_, _) {
          final allowed = _canContinue();
          final title = allowed ? check.name : tr('检查 Python 站源兼容性');
          final body = SelectableText(allowed ? message : tr('仅管理员可修改本机资源设置'));
          if (isAndroidUi(dialog)) {
            return CineDialogPanel(
              title: title,
              body: body,
              actions: [_cineModuleClose(dialog)],
            );
          }
          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(child: body),
            ),
            actions: [_closeModuleDialog(dialog)],
          );
        },
      ),
    );
  }

  Widget _checkRow(PythonSourceCheck check) {
    final report = check.compatibility;
    final latest = check.lastIssue;
    final summary = [
      if (check.error.isNotEmpty) check.error,
      if (report != null) _pythonCheckSummary(report),
      if (latest != null) tr('最近运行异常：{0}', [latest.message]),
    ].join('\n');
    return GroupCard(
      children: [
        SettingsTile(
          icon: check.hasIssue
              ? Icons.warning_amber_rounded
              : Icons.code_rounded,
          title: check.name,
          subtitle: summary,
          enabled: !_busy,
          onTap: _busy ? null : () => _showCheck(check),
        ),
      ],
    );
  }

  String _runtimeLabel() {
    if (_checking) return tr('正在检查运行环境…');
    if (_runtime case final info?) {
      final status = info.installed ? tr('已安装') : tr('未安装');
      final size = (info.bytes / (1024 * 1024)).toStringAsFixed(1);
      return '$status · CPython WASI ${info.version} · $size MiB';
    }
    final failure = _statusError;
    return failure == null ? tr('无法读取运行环境状态') : tr('无法读取运行环境状态：{0}', [failure]);
  }

  Widget _notice(String message, {bool warning = false}) => isAndroidUi(context)
      ? CineNotice(message: message, warning: warning)
      : GroupCard(
          children: [
            SettingsTile(
              title: message,
              icon: warning
                  ? Icons.error_outline_rounded
                  : Icons.info_outline_rounded,
            ),
          ],
        );

  List<Widget> _sections() {
    if (!_canContinue()) {
      return [_notice(tr('仅管理员可修改本机资源设置'))];
    }
    if (Platform.isIOS) {
      return [_notice(tr('iOS 暂不支持 Python 站源'))];
    }
    final checks = _checks;
    final ready = _runtime?.installed == true;
    final canAddDependency = ready && !_busy;
    return [
      SettingsCard(
        children: [
          SettingsTile(
            icon: Icons.memory_rounded,
            title: tr('Python 运行环境'),
            subtitle: _runtimeLabel(),
          ),
          if (_runtime case final info?)
            SettingsTile(
              icon: info.installed
                  ? Icons.delete_outline_rounded
                  : Icons.download_rounded,
              title: info.installed ? tr('删除运行环境') : tr('下载运行环境'),
              enabled: !_busy,
              onTap: _busy ? null : () => _changeRuntime(info),
            )
          else if (!_checking)
            SettingsTile(
              icon: Icons.refresh_rounded,
              title: tr('重试'),
              enabled: !_busy,
              onTap: _busy ? null : _checkRuntime,
            ),
        ],
      ),
      SettingsCard(
        children: [
          SettingsTile(
            icon: Icons.code_rounded,
            title: tr('导入 Python 站源'),
            subtitle: tr('选择本地 .py 文件'),
            enabled: !_busy,
            onTap: _busy ? null : _importSource,
          ),
          SettingsTile(
            icon: Icons.fact_check_outlined,
            title: tr('检查 Python 站源兼容性'),
            subtitle: tr('静态检查已安装的站源，不执行脚本'),
            enabled: !_busy,
            onTap: _busy ? null : _scanCompatibility,
          ),
        ],
      ),
      SettingsCard(
        children: [
          SettingsTile(
            icon: Icons.cloud_download_outlined,
            title: tr('从 PyPI 安装依赖'),
            subtitle: ready ? tr('按发行包名和版本安装纯 Python wheel') : tr('请先下载运行环境'),
            enabled: canAddDependency,
            onTap: canAddDependency
                ? () => _addDependency(fromPyPI: true)
                : null,
          ),
          SettingsTile(
            icon: Icons.file_open_outlined,
            title: tr('导入本地 wheel'),
            subtitle: ready ? tr('使用发布方的 SHA-256 校验') : tr('请先下载运行环境'),
            enabled: canAddDependency,
            onTap: canAddDependency
                ? () => _addDependency(fromPyPI: false)
                : null,
          ),
          SettingsTile(
            icon: Icons.inventory_2_outlined,
            title: tr('已安装的 Python 依赖'),
            subtitle: tr('查看或删除共享依赖'),
            enabled: !_busy,
            onTap: _busy ? null : _manageDependencies,
          ),
        ],
      ),
      if (_progress case final progress?)
        Semantics(liveRegion: true, child: _notice(progress)),
      if (_feedback case final feedback?)
        Semantics(
          liveRegion: true,
          child: _notice(feedback.message, warning: feedback.warning),
        ),
      _notice(tr('仅支持部分 Spider 脚本，不会自动安装缺失的第三方库。请只导入可信文件。')),
      if (checks != null)
        Semantics(
          liveRegion: true,
          child: _notice(
            checks.isEmpty
                ? tr('没有已安装的 Python 站源')
                : tr('已检查 {0} 个 Python 站源，{1} 个有异常或不可用的导入。', [
                    checks.length,
                    checks.where((item) => item.hasIssue).length,
                  ]),
          ),
        ),
    ];
  }

  Widget _content(EdgeInsets padding) {
    final sections = _sections();
    final checks = _available
        ? _checks ?? const <PythonSourceCheck>[]
        : const <PythonSourceCheck>[];
    return ListView.separated(
      primary: false,
      padding: padding,
      itemCount: sections.length + checks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (_, index) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: SizedBox(
            width: double.infinity,
            child: index < sections.length
                ? sections[index]
                : _checkRow(checks[index - sections.length]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store.sessionListenable,
    builder: (context, _) {
      final title = tr('PY 沙箱');
      final busy = _available && _busy;
      final refresh = _available && _runtime != null;
      return PopScope<Object?>(
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) _leaving = true;
        },
        child: isAndroidUi(context)
            ? CinePageFrame(
                title: title,
                back: true,
                busy: busy,
                actions: [
                  if (refresh)
                    CineRoundAction(
                      icon: Icons.refresh_rounded,
                      label: tr('刷新'),
                      onPressed: busy ? null : _checkRuntime,
                    ),
                ],
                body: (_, top, bottom, inset) => _content(
                  EdgeInsets.fromLTRB(inset, top + 8, inset, bottom),
                ),
              )
            : Scaffold(
                appBar: AppBar(
                  title: Text(title),
                  actions: [
                    if (refresh)
                      BarButton(
                        icon: Icons.refresh_rounded,
                        tooltip: tr('刷新'),
                        onPressed: busy ? null : _checkRuntime,
                      ),
                  ],
                ),
                body: SafeArea(
                  top: false,
                  child: Column(
                    children: [
                      if (busy) const LinearProgressIndicator(),
                      Expanded(
                        child: _content(
                          const EdgeInsets.fromLTRB(16, 12, 16, 24),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      );
    },
  );
}
