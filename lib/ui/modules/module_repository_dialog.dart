import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../source_modules.dart';
import '../android/components/cine_browse.dart';
import '../android/components/cine_cards.dart';
import '../android/components/cine_collection.dart';
import '../theme/android_design.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';
import 'installed_module_widgets.dart';

Future<bool> showModuleRepositoryManager(
  BuildContext context,
  AppRepository repository,
  List<ModuleRepository> initial,
) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      animationStyle: cineDialogAnimation(context),
      builder: (_) => _RepositoryManager(repository, initial),
    ) ??
    false;

class _RepositoryManager extends StatefulWidget {
  const _RepositoryManager(this.repository, this.initial);
  final AppRepository repository;
  final List<ModuleRepository> initial;

  @override
  State<_RepositoryManager> createState() => _RepositoryManagerState();
}

class _RepositoryManagerState extends State<_RepositoryManager> {
  late List<ModuleRepository> _repositories = widget.initial;
  bool _busy = false;
  bool _changed = false;
  ({String message, bool error})? _feedback;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) _run(widget.repository.moduleRepositories, changed: false);
    });
  }

  Future<void> _run(
    Future<List<ModuleRepository>> Function() work, {
    bool changed = true,
    String? successMessage,
  }) async {
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _feedback = null;
    });
    try {
      final repositories = await work();
      if (!mounted) return;
      setState(() {
        _repositories = repositories;
        _changed = _changed || changed;
        if (successMessage != null) {
          _feedback = (message: successMessage, error: false);
        }
      });
    } catch (failure) {
      if (mounted) {
        setState(() => _feedback = (message: '$failure', error: true));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyLink(String url) => _run(
    () async {
      await Clipboard.setData(ClipboardData(text: url));
      return _repositories;
    },
    changed: false,
    successMessage: tr('链接已复制'),
  );

  Future<void> _edit([ModuleRepository? repository]) async {
    final saved = await showDialog<List<ModuleRepository>>(
      context: context,
      barrierDismissible: false,
      animationStyle: cineDialogAnimation(context),
      builder: (_) => _RepositoryEditor(widget.repository, repository),
    );
    if (!mounted || saved == null) return;
    setState(() {
      _changed = true;
      _repositories = saved;
      _feedback = null;
    });
  }

  Future<void> _delete(ModuleRepository repo) async {
    final title = tr('删除订阅源 {0}？', [repo.label]);
    final message = tr('仅删除订阅源，已安装的站源模块会保留。');
    final accepted = isAndroidUi(context)
        ? await showCineConfirm(
            context,
            title: title,
            message: message,
            action: tr('删除'),
            danger: true,
          )
        : await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: Text(title),
              content: Text(message),
              actions: [
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    autofocus: true,
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(tr('取消')),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(tr('删除')),
                  ),
                ),
              ],
            ),
          );
    if (accepted != true || !mounted) return;
    await _run(() => widget.repository.deleteModuleRepository(repo.id));
  }

  String _status(ModuleRepository repo) {
    if (!repo.available) return tr('当前安装包未启用官方仓库');
    if (!repo.enabled) return tr('已停用');
    if (repo.lastError.isNotEmpty) return tr('同步失败：{0}', [repo.lastError]);
    final time = repo.lastSyncedAt;
    if (time == null) return tr('尚未同步');
    final locale = MaterialLocalizations.of(context);
    final stamp =
        '${locale.formatCompactDate(time)} ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(time))}';
    return tr('正常 · {0} 个模块 · {1}', [repo.moduleCount, stamp]);
  }

  Widget _item(ModuleRepository repo, bool android) {
    final colors = Theme.of(context).colorScheme;
    final hasError = repo.active && repo.lastError.isNotEmpty;
    final textStyle = Theme.of(context).textTheme.bodySmall;
    final body = Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Text(
                  repo.label,
                  style: Theme.of(context).textTheme.titleMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (repo.builtIn)
                android
                    ? CineBadge(label: tr('官方'))
                    : ModuleBadge(label: tr('官方')),
              Tooltip(
                message: tr('切换 {0} 的启停状态', [repo.label]),
                child: Switch(
                  value: repo.active,
                  onChanged: !repo.available || _busy
                      ? null
                      : (value) => _run(
                          () => widget.repository.saveModuleRepository(
                            repo.withEnabled(value),
                          ),
                        ),
                ),
              ),
            ],
          ),
          Row(
            spacing: 6,
            children: [
              Icon(
                !repo.active
                    ? Icons.pause_circle_outline_rounded
                    : hasError
                    ? Icons.error_outline_rounded
                    : repo.lastSyncedAt == null
                    ? Icons.schedule_rounded
                    : Icons.check_circle_outline_rounded,
                size: 16,
                color: hasError ? colors.error : colors.primary,
              ),
              Expanded(
                child: Text(
                  _status(repo),
                  style: textStyle?.copyWith(
                    color: hasError ? colors.error : colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          if (hasError && repo.lastSyncedAt != null)
            Text(
              tr('上次同步：{0} · {1} 个模块', [
                MaterialLocalizations.of(
                  context,
                ).formatCompactDate(repo.lastSyncedAt!),
                repo.moduleCount,
              ]),
              style: textStyle,
            ),
          SelectableText(repo.url, maxLines: 2, style: textStyle),
          if (repo.note.isNotEmpty) Text(repo.note, style: textStyle),
          if (!repo.builtIn)
            Text(tr('优先级：{0}', [repo.priority]), style: textStyle),
          Wrap(
            spacing: 6,
            children: [
              _RepositoryIcon(
                Icons.refresh_rounded,
                tr('刷新'),
                !_busy && repo.active
                    ? () => _run(
                        () async => (await widget.repository.moduleIndex(
                          force: true,
                          repositoryId: repo.id,
                        )).repositories,
                      )
                    : null,
              ),
              if (!repo.builtIn) ...[
                _RepositoryIcon(
                  Icons.edit_outlined,
                  tr('编辑'),
                  _busy ? null : () => _edit(repo),
                ),
                _RepositoryIcon(
                  Icons.copy_rounded,
                  tr('复制链接'),
                  _busy ? null : () => _copyLink(repo.url),
                ),
                _RepositoryIcon(
                  Icons.delete_outline_rounded,
                  tr('删除'),
                  _busy ? null : () => _delete(repo),
                ),
              ],
            ],
          ),
        ],
      ),
    );
    return android
        ? CineGroupedCard(padding: EdgeInsets.zero, child: body)
        : GroupCard(children: [body]);
  }

  @override
  Widget build(BuildContext context) {
    final android = isAndroidUi(context);
    final canAdd =
        !_busy &&
        _repositories.where((repo) => !repo.builtIn).length <
            customModuleRepositoryLimit;
    final feedback = _feedback;
    final body = SizedBox(
      width: 540,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: math.min(540, MediaQuery.sizeOf(context).height * .65),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (feedback != null)
              Semantics(
                liveRegion: true,
                child: _RepositoryFeedback(
                  feedback.message,
                  error: feedback.error,
                ),
              ),
            if (_repositories.isEmpty && feedback?.error == true)
              FocusRing(
                radius: 20,
                child: TextButton(
                  onPressed: _busy
                      ? null
                      : () => _run(
                          widget.repository.moduleRepositories,
                          changed: false,
                        ),
                  child: Text(tr('重试')),
                ),
              ),
            if (_repositories.isNotEmpty)
              Flexible(
                child: ListView.separated(
                  primary: false,
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: _repositories.length,
                  itemBuilder: (_, i) => _item(_repositories[i], android),
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                ),
              ),
          ],
        ),
      ),
    );
    void close() => Navigator.of(context).pop(_changed);
    return PopScope(
      canPop: !_busy && !_changed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) close();
      },
      child: _RepositoryDialog(
        title: tr('管理订阅源'),
        body: body,
        scroll: false,
        actions: [
          _RepositoryAction(tr('关闭'), _busy ? null : close),
          _RepositoryAction(
            tr('新增订阅源'),
            canAdd ? () => _edit() : null,
            primary: true,
          ),
        ],
      ),
    );
  }
}

class _RepositoryEditor extends StatefulWidget {
  const _RepositoryEditor(this.repository, this.initial);
  final AppRepository repository;
  final ModuleRepository? initial;

  @override
  State<_RepositoryEditor> createState() => _RepositoryEditorState();
}

class _RepositoryEditorState extends State<_RepositoryEditor> {
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _url = TextEditingController(text: widget.initial?.url);
  late final _note = TextEditingController(text: widget.initial?.note);
  late final _priority = TextEditingController(
    text: '${widget.initial?.priority ?? 0}',
  );
  late bool _enabled = widget.initial?.enabled ?? true;
  late bool _autoUpdate = widget.initial?.autoUpdate ?? true;
  bool _busy = false;
  String? _error;
  ModuleRepositoryProbe? _probe;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _note.dispose();
    _priority.dispose();
    super.dispose();
  }

  void _report(String error) => setState(() => _error = error);

  Future<void> _work(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _probe = null;
    });
    try {
      await work();
    } catch (failure) {
      if (mounted) _report('$failure');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    final url = normalizeModuleRepositoryUrl(_url.text);
    if (url == null) return _report(tr('请填写有效的 HTTP 或 HTTPS 仓库链接'));
    FocusScope.of(context).unfocus();
    await _work(() async {
      final probe = await widget.repository.testModuleRepository(url);
      if (!mounted) return;
      if (_name.text.trim().isEmpty && probe.name.isNotEmpty) {
        _name.text = probe.name;
      }
      _url.text = probe.url.isEmpty ? url : probe.url;
      setState(() => _probe = probe);
    });
  }

  Future<void> _save() async {
    final url = normalizeModuleRepositoryUrl(_url.text);
    if (url == null) return _report(tr('请填写有效的 HTTP 或 HTTPS 仓库链接'));
    final name = _name.text.trim();
    if (name.isEmpty || name.runes.length > 64) {
      return _report(tr('请输入 1 至 64 字符的订阅源名称'));
    }
    final note = _note.text.trim();
    if (note.runes.length > 200) return _report(tr('订阅源备注不能超过 200 字符'));
    final priority = int.tryParse(_priority.text.trim());
    if (priority == null || priority < -9999 || priority > 9999) {
      return _report(tr('订阅源优先级无效'));
    }
    FocusScope.of(context).unfocus();
    await _work(() async {
      final result = await widget.repository.saveModuleRepository(
        ModuleRepository(
          id: widget.initial?.id ?? '',
          name: name,
          url: url,
          note: note,
          priority: priority,
          enabled: _enabled,
          autoUpdate: _autoUpdate,
        ),
      );
      if (mounted) Navigator.of(context).pop(result);
    });
  }

  Widget _field(
    TextEditingController controller,
    String label,
    int limit, {
    bool url = false,
    TextInputType? keyboardType,
  }) => FormTextField(
    controller: controller,
    decoration: isAndroidUi(context)
        ? cineFieldDecoration(context, label: label).copyWith(counterText: '')
        : InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
            counterText: '',
          ),
    maxLength: limit,
    url: url,
    keyboardType: keyboardType,
    enabled: !_busy,
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: _RepositoryDialog(
      title: widget.initial == null ? tr('新增订阅源') : tr('编辑订阅源'),
      body: SizedBox(
        width: 470,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            _field(_name, tr('订阅源名称'), 64),
            Row(
              spacing: 8,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: _field(_url, tr('订阅源链接'), 2048, url: true)),
                _RepositoryIcon(
                  Icons.content_paste_rounded,
                  tr('粘贴'),
                  _busy
                      ? null
                      : () async {
                          final data = await Clipboard.getData(
                            Clipboard.kTextPlain,
                          );
                          if (data?.text case final String value
                              when mounted && !_busy) {
                            _url.text = value.trim();
                          }
                        },
                ),
              ],
            ),
            _field(_note, tr('备注（选填）'), 200),
            _field(
              _priority,
              tr('优先级（数值越大越优先）'),
              5,
              keyboardType: const TextInputType.numberWithOptions(signed: true),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('启用')),
              value: _enabled,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _enabled = value),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('参与更新检查')),
              value: _autoUpdate,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _autoUpdate = value),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?)
              _RepositoryFeedback(error, error: true),
            ListenableBuilder(
              listenable: _url,
              builder: (_, _) =>
                  _probe != null &&
                      normalizeModuleRepositoryUrl(_url.text) == _probe!.url
                  ? _RepositoryFeedback(
                      tr('检测到 {0} 个可用模块', [_probe!.moduleCount]),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
      actions: [
        _RepositoryAction(
          tr('取消'),
          _busy ? null : () => Navigator.pop(context),
        ),
        _RepositoryAction(tr('测试连接'), _busy ? null : _test),
        _RepositoryAction(tr('保存'), _busy ? null : _save, primary: true),
      ],
    ),
  );
}

class _RepositoryDialog extends StatelessWidget {
  const _RepositoryDialog({
    required this.title,
    required this.body,
    required this.actions,
    this.scroll = true,
  });
  final String title;
  final Widget body;
  final List<Widget> actions;
  final bool scroll;

  @override
  Widget build(BuildContext context) => isAndroidUi(context)
      ? CineDialogPanel(
          title: title,
          body: body,
          actions: actions,
          scrollable: scroll,
        )
      : AlertDialog(
          title: Text(title),
          content: scroll ? SingleChildScrollView(child: body) : body,
          actions: actions,
        );
}

class _RepositoryFeedback extends StatelessWidget {
  const _RepositoryFeedback(this.message, {this.error = false});
  final String message;
  final bool error;

  @override
  Widget build(BuildContext context) => isAndroidUi(context)
      ? CineNotice(message: message, warning: error)
      : Text(
          message,
          style: TextStyle(
            color: error ? Theme.of(context).colorScheme.error : null,
          ),
        );
}

class _RepositoryIcon extends StatelessWidget {
  const _RepositoryIcon(this.icon, this.label, this.onPressed);
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FocusRing(
    radius: 24,
    child: IconButton(tooltip: label, icon: Icon(icon), onPressed: onPressed),
  );
}

class _RepositoryAction extends StatelessWidget {
  const _RepositoryAction(this.label, this.onPressed, {this.primary = false});
  final String label;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) => isAndroidUi(context)
      ? primary
            ? CineActionPill(label: label, onPressed: onPressed)
            : CineFilterPill(label: label, onPressed: onPressed)
      : FocusRing(
          radius: 20,
          child: primary
              ? FilledButton(onPressed: onPressed, child: Text(label))
              : TextButton(onPressed: onPressed, child: Text(label)),
        );
}
