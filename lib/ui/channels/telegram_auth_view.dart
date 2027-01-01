import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr/qr.dart';

import '../../app_language.dart';
import '../../resource_settings.dart';
import '../../resource_settings_editor.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../components/cine_browse.dart';
import '../components/glass_surface.dart';
import '../theme/app_design.dart';
import 'channel_widgets.dart';

Future<void> showTelegramAccount(
  BuildContext context,
  TelegramController controller,
) => showChannelSheet<void>(
  context,
  tr('Telegram 账号'),
  (panel) => [
    SizedBox(
      height:
          (MediaQuery.sizeOf(panel).height -
                  MediaQuery.viewInsetsOf(panel).bottom -
                  MediaQuery.paddingOf(panel).vertical -
                  180)
              .clamp(0, 540)
              .toDouble(),
      child: TelegramAuthView(controller: controller),
    ),
  ],
);

Future<void> showTelegramProxy(
  BuildContext context,
  TelegramController controller,
) async {
  if (!controller.store.profile.admin) {
    channelNotice(context, tr('请联系管理员配置 Telegram 账号与代理'));
    return;
  }
  final editor = ResourceSettingsEditor(
    controller.repository,
    controller.store,
  );
  await editor.load();
  if (!context.mounted) {
    editor.dispose();
    return;
  }
  await showChannelSheet<void>(
    context,
    tr('Telegram 独立代理'),
    (panel) => [
      ListenableBuilder(
        listenable: editor,
        builder: (context, _) {
          final settings = editor.settings;
          if (settings == null) {
            return CineNotice(message: editor.error ?? tr('正在加载'));
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (mode, title) in [
                ('follow', '跟随全局'),
                ('direct', '直连'),
                ('auto', '系统代理'),
                ('manual', '手动代理'),
              ])
                ListTile(
                  title: Text(tr(title)),
                  leading: Icon(
                    (settings.sourceProxies['telegram']?.mode ?? 'follow') ==
                            mode
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                  ),
                  onTap: editor.saving
                      ? null
                      : () => channelAction(context, () async {
                          String? address;
                          if (mode == 'manual') {
                            address = await channelInput(
                              context,
                              tr('Telegram 代理地址'),
                              initial:
                                  settings.sourceProxies['telegram']?.url ?? '',
                              hint: 'socks5://127.0.0.1:1080',
                            );
                            if (address == null) return;
                          }
                          await editor.save(
                            settings.withSourceProxy(
                              'telegram',
                              mode == 'follow'
                                  ? null
                                  : SourceProxy(mode, address ?? ''),
                            ),
                          );
                        }),
                ),
            ],
          );
        },
      ),
    ],
  );
  editor.dispose();
}

class TelegramAuthView extends StatefulWidget {
  const TelegramAuthView({super.key, required this.controller});
  final TelegramController controller;
  @override
  State<TelegramAuthView> createState() => _TelegramAuthViewState();
}

class _TelegramAuthViewState extends State<TelegramAuthView> {
  final _apiId = TextEditingController();
  final _apiHash = TextEditingController();
  final _phone = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  bool _phoneMode = false, _editingCredentials = false, _testing = false;
  String _connection = '';
  Timer? _clock;
  String _qrValue = '';
  _TelegramQrPainter? _qrPainter;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (widget.controller.status.state == TelegramAuthState.qrWaiting) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    for (final input in [_apiId, _apiHash, _phone, _code, _password]) {
      input.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) =>
      channelAction(context, action);

  Future<void> _test() async {
    setState(() => _testing = true);
    await _run(() async {
      final result = await widget.controller.testConnection();
      if (mounted) {
        setState(
          () => _connection = result.connected
              ? tr('连接成功 · {0} ms', [result.latencyMs])
              : tr('连接失败，请检查 Telegram 代理设置'),
        );
      }
    });
    if (mounted) setState(() => _testing = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final status = controller.status;
      final admin = controller.store.profile.admin && !controller.store.locked;
      final busy = controller.authorizing;
      final authorized = status.state == TelegramAuthState.authorized;
      if (_qrValue != status.tokenUrl) {
        _qrValue = status.tokenUrl;
        _qrPainter = _qrValue.isEmpty ? null : _TelegramQrPainter(_qrValue);
      }
      final seconds = status.expiresAt <= 0
          ? 0
          : ((status.expiresAt - DateTime.now().millisecondsSinceEpoch) / 1000)
                .ceil()
                .clamp(0, 600);
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: GlassSurface(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  Icon(
                    authorized
                        ? Icons.verified_user_outlined
                        : Icons.send_rounded,
                    size: 44,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  Text(
                    tr(authorized ? '已登录 Telegram' : '连接你的 Telegram'),
                    textAlign: TextAlign.center,
                    style: AppDesign.of(context).sectionTitle,
                  ),
                  if (controller.error.isNotEmpty)
                    CineNotice(message: controller.error, warning: true),
                  if (!admin)
                    CineNotice(message: tr('请联系管理员配置 Telegram 账号与代理')),
                  if (authorized) ...[
                    if (status.user case final user?) ...[
                      if (user.avatarUrl.isNotEmpty)
                        Center(
                          child: SizedBox.square(
                            dimension: 64,
                            child: ChannelImage(
                              url: user.avatarUrl,
                              radius: 32,
                            ),
                          ),
                        ),
                      Text(
                        [
                          user.firstName,
                          user.lastName,
                        ].where((value) => value.isNotEmpty).join(' '),
                        textAlign: TextAlign.center,
                      ),
                      Text(
                        [
                          if (user.username.isNotEmpty) '@${user.username}',
                          user.phoneMasked,
                        ].join(' '),
                        textAlign: TextAlign.center,
                      ),
                    ],
                    CineNotice(
                      message: tr(
                        status.connected ? 'Telegram 已连接' : 'Telegram 正在连接',
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: controller.loadingChannels
                          ? null
                          : () => _run(controller.refreshChannels),
                      icon: const Icon(Icons.sync),
                      label: Text(tr('同步账号频道')),
                    ),
                    if (admin)
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () async {
                                if (!await channelConfirm(
                                      context,
                                      tr('退出 Telegram'),
                                      tr('退出后将删除本机 Telegram 会话与临时媒体缓存'),
                                    ) ||
                                    !mounted) {
                                  return;
                                }
                                await _run(controller.logout);
                              },
                        child: Text(tr('退出登录')),
                      ),
                  ] else if (admin && status.configured) ...[
                    if (status.state == TelegramAuthState.passwordRequired) ...[
                      Text(tr('两步验证密码')),
                      if (status.hint.isNotEmpty) Text(status.hint),
                      TextField(
                        controller: _password,
                        obscureText: true,
                        autofillHints: const [AutofillHints.password],
                        decoration: InputDecoration(labelText: tr('两步验证密码')),
                      ),
                      FilledButton(
                        onPressed: busy
                            ? null
                            : () => _run(() async {
                                await controller.verifyPassword(_password.text);
                                if (mounted) _password.clear();
                              }),
                        child: Text(tr('验证并登录')),
                      ),
                    ] else if (status.state == TelegramAuthState.codeSent) ...[
                      CineNotice(message: tr('请查看 Telegram 客户端或短信中的验证码')),
                      TextField(
                        controller: _code,
                        keyboardType: TextInputType.number,
                        autofillHints: const [AutofillHints.oneTimeCode],
                        decoration: InputDecoration(labelText: tr('验证码')),
                      ),
                      FilledButton(
                        onPressed: busy
                            ? null
                            : () => _run(() async {
                                await controller.verifyCode(_code.text.trim());
                                if (mounted) _code.clear();
                              }),
                        child: Text(tr('验证并登录')),
                      ),
                    ] else ...[
                      SegmentedButton<bool>(
                        segments: [
                          ButtonSegment(
                            value: false,
                            icon: const Icon(Icons.qr_code_rounded),
                            label: Text(tr('扫码登录')),
                          ),
                          ButtonSegment(
                            value: true,
                            icon: const Icon(Icons.phone_outlined),
                            label: Text(tr('手机号登录')),
                          ),
                        ],
                        selected: {_phoneMode},
                        onSelectionChanged: busy
                            ? null
                            : (values) =>
                                  setState(() => _phoneMode = values.first),
                      ),
                      if (_phoneMode) ...[
                        TextField(
                          controller: _phone,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(
                            labelText: tr('国际格式手机号'),
                            hintText: '+86…',
                          ),
                        ),
                        FilledButton(
                          onPressed: busy
                              ? null
                              : () => _run(
                                  () => controller.sendCode(_phone.text.trim()),
                                ),
                          child: Text(tr('发送验证码')),
                        ),
                      ] else ...[
                        if (status.tokenUrl.isNotEmpty && seconds > 0)
                          Center(
                            child: Semantics(
                              label: tr('Telegram 登录二维码'),
                              image: true,
                              child: Container(
                                width: 224,
                                height: 224,
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(24),
                                ),
                                child: CustomPaint(painter: _qrPainter),
                              ),
                            ),
                          ),
                        Text(
                          tr('Telegram → 设置 → 设备 → 连接桌面设备'),
                          textAlign: TextAlign.center,
                        ),
                        if (status.tokenUrl.isNotEmpty)
                          Text(
                            seconds > 0
                                ? tr('二维码 {0} 秒后过期', [seconds])
                                : tr('二维码已过期，请刷新'),
                            textAlign: TextAlign.center,
                          ),
                        FilledButton.icon(
                          onPressed: busy
                              ? null
                              : () => _run(controller.startQr),
                          icon: const Icon(Icons.qr_code_rounded),
                          label: Text(
                            tr(status.tokenUrl.isEmpty ? '生成登录二维码' : '刷新二维码'),
                          ),
                        ),
                      ],
                    ],
                  ],
                  if (admin &&
                      !authorized &&
                      (busy ||
                          {
                            TelegramAuthState.connecting,
                            TelegramAuthState.qrWaiting,
                            TelegramAuthState.codeSent,
                            TelegramAuthState.passwordRequired,
                          }.contains(status.state)))
                    TextButton(
                      onPressed: () => _run(controller.cancelAuth),
                      child: Text(tr('取消登录')),
                    ),
                  if (busy) const LinearProgressIndicator(),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: admin
                            ? () => showTelegramProxy(context, controller)
                            : null,
                        icon: const Icon(Icons.route_outlined),
                        label: Text(tr('Telegram 代理')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _testing ? null : _test,
                        icon: const Icon(Icons.network_check),
                        label: Text(tr(_testing ? '正在测试' : '测试连通性')),
                      ),
                    ],
                  ),
                  if (_connection.isNotEmpty)
                    Text(_connection, textAlign: TextAlign.center),
                  if (admin)
                    ExpansionTile(
                      key: ValueKey(status.configured),
                      initiallyExpanded:
                          !status.configured || _editingCredentials,
                      title: Text(tr('API 凭据配置')),
                      onExpansionChanged: (value) =>
                          _editingCredentials = value,
                      children: [
                        Text(tr('凭据仅保存在本机，不进入导出或云端同步')),
                        TextButton(
                          onPressed: () => openChannelUrl(
                            context,
                            'https://my.telegram.org/apps',
                          ),
                          child: Text(tr('前往 my.telegram.org/apps 获取凭据')),
                        ),
                        TextField(
                          controller: _apiId,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'api_id',
                          ),
                        ),
                        TextField(
                          controller: _apiHash,
                          obscureText: true,
                          enableSuggestions: false,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'api_hash',
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: FilledButton(
                            onPressed: busy
                                ? null
                                : () => _run(() async {
                                    final id = int.tryParse(_apiId.text.trim());
                                    if (id == null ||
                                        id <= 0 ||
                                        !RegExp(
                                          r'^[a-fA-F0-9]{32}$',
                                        ).hasMatch(_apiHash.text.trim())) {
                                      throw FormatException(tr('API 凭据格式无效'));
                                    }
                                    await controller.saveCredentials(
                                      apiId: id,
                                      apiHash: _apiHash.text.trim(),
                                    );
                                    if (mounted) {
                                      _apiHash.clear();
                                      setState(
                                        () => _editingCredentials = false,
                                      );
                                    }
                                  }),
                            child: Text(tr('保存并激活')),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _TelegramQrPainter extends CustomPainter {
  _TelegramQrPainter(String value)
    : image = QrImage(
        QrCode(
          payload: QrPayload.fromString(value),
          errorCorrectLevel: QrErrorCorrectLevel.medium,
        ),
      );
  final QrImage image;
  @override
  void paint(Canvas canvas, Size size) {
    final cell = size.width / image.moduleCount;
    final paint = Paint()..color = Colors.black;
    for (var row = 0; row < image.moduleCount; row++) {
      for (var column = 0; column < image.moduleCount; column++) {
        if (image.isDark(row, column)) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(column * cell, row * cell, cell + .1, cell + .1),
              Radius.circular(cell * .16),
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_TelegramQrPainter oldDelegate) =>
      oldDelegate.image != image;
}
