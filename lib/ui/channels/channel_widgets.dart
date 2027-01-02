import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../telegram_controller.dart';
import '../../telegram_image_cache.dart';
import '../../telegram_models.dart';
import '../app_scope.dart';
import '../components/cine_browse.dart';
import '../components/cine_quick_sheets.dart';
import '../theme/app_design.dart';

String channelTitle(TelegramController controller, TelegramChannel channel) {
  final alias = controller.store.telegram.preference(channel.channelId).alias;
  return alias.isEmpty ? channel.title : alias;
}

String channelRelativeTime(int unixSeconds) {
  final date = DateTime.fromMillisecondsSinceEpoch(
    unixSeconds * 1000,
  ).toLocal();
  final now = DateTime.now();
  final elapsed = now.difference(date);
  if (elapsed.inSeconds < 60) return tr('刚刚');
  if (elapsed.inMinutes < 60) return tr('{0} 分钟前', [elapsed.inMinutes]);
  String pad(int value) => value.toString().padLeft(2, '0');
  final time = '${pad(date.hour)}:${pad(date.minute)}';
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(date.year, date.month, date.day);
  if (day == today) return tr('今天 {0}', [time]);
  final yesterday = DateTime(now.year, now.month, now.day - 1);
  if (day == yesterday) return tr('昨天 {0}', [time]);
  final monthDay = '${pad(date.month)}-${pad(date.day)}';
  return date.year == now.year ? '$monthDay $time' : '${date.year}-$monthDay';
}

String channelCompactCount(int count) {
  if (!englishActive) {
    return count >= 10000
        ? '${(count / 10000).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}万'
        : '$count';
  }
  final (value, suffix) = count >= 1000000
      ? (count / 1000000, 'M')
      : (count / 1000, 'K');
  return count >= 1000
      ? '${value.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}$suffix'
      : '$count';
}

String channelDuration(double seconds) {
  final value = seconds.toInt();
  return '${value ~/ 60}:${(value % 60).toString().padLeft(2, '0')}';
}

String channelFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final (size, unit) = bytes < 1048576
      ? (bytes / 1024, 'KB')
      : bytes < 1073741824
      ? (bytes / 1048576, 'MB')
      : (bytes / 1073741824, 'GB');
  return '${size.toStringAsFixed(1)} $unit';
}

Future<void> channelAction(
  BuildContext context,
  Future<void> Function() action,
) async {
  try {
    await action();
  } catch (error) {
    if (context.mounted) channelNotice(context, '$error');
  }
}

void channelNotice(BuildContext context, String message) =>
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));

Future<void> openChannelUrl(BuildContext context, String value) =>
    channelAction(context, () async {
      final uri = Uri.tryParse(value);
      if (uri == null || !{'http', 'https', 'tg'}.contains(uri.scheme)) {
        throw FormatException(tr('链接无效'));
      }
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw StateError(tr('无法打开链接'));
      }
    });

Future<String?> channelInput(
  BuildContext context,
  String title, {
  String initial = '',
  bool secret = false,
  String? hint,
}) async {
  final input = TextEditingController(text: initial);
  final result = await showDialog<String>(
    context: context,
    builder: (panel) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: input,
        autofocus: true,
        obscureText: secret,
        keyboardType: secret ? TextInputType.number : TextInputType.text,
        maxLength: secret ? 16 : null,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (value) => Navigator.pop(panel, value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(panel),
          child: Text(tr('取消')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(panel, input.text),
          child: Text(tr('确定')),
        ),
      ],
    ),
  );
  await Future<void>.delayed(const Duration(milliseconds: 250));
  input.dispose();
  return result;
}

Future<bool> channelConfirm(
  BuildContext context,
  String title,
  String message,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (panel) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(panel, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(panel, true),
            child: Text(tr('确定')),
          ),
        ],
      ),
    ) ??
    false;

Future<bool> unlockChannelVault(BuildContext context, LocalStore store) async {
  if (store.channelVaultUnlocked) return true;
  final configured =
      store.telegram.vaultPinHash.isNotEmpty || store.profile.protected;
  final epoch = store.profileEpoch;
  final pin = await channelInput(
    context,
    tr(configured ? '解锁私密区' : '设置私密区解锁码'),
    secret: true,
    hint: tr('4 至 16 位数字'),
  );
  if (pin == null || !context.mounted || store.profileEpoch != epoch) {
    return false;
  }
  await channelAction(context, () async {
    if (configured) {
      await store.unlockChannelVault(pin);
    } else {
      await store.setChannelVaultPin(pin);
    }
  });
  return store.profileEpoch == epoch && store.channelVaultUnlocked;
}

Future<void> saveChannelMedia(
  BuildContext context,
  TelegramController controller,
  ChannelMedia media, {
  bool private = false,
}) => channelAction(context, () async {
  final saved = await controller.repository.tgSaveMedia(
    media.mediaKey,
    private: private,
  );
  if (context.mounted) channelNotice(context, tr('已保存至 {0}', [saved.file]));
});

Future<T?> showChannelSheet<T>(
  BuildContext context,
  String title,
  List<Widget> Function(BuildContext) items,
) => showCineQuickActions<T>(
  context: context,
  title: title,
  form: AppScope.formFactorOf(context),
  builder: (panel) => CineMenuPanel(
    title: title,
    header: const SizedBox.shrink(),
    items: items(panel),
  ),
  televisionBuilder: (panel) =>
      Column(mainAxisSize: MainAxisSize.min, children: items(panel)),
);

class ChannelImage extends StatelessWidget {
  const ChannelImage({
    super.key,
    required this.url,
    this.previewUrl = '',
    this.blur = false,
    this.fit = BoxFit.cover,
    this.label = '',
    this.radius = 16,
    this.maxDecodeWidth = 720,
  });
  final String url, label, previewUrl;
  final bool blur;
  final BoxFit fit;
  final double radius;
  final int maxDecodeWidth;

  @override
  Widget build(BuildContext context) {
    final uri = Uri.tryParse(url);
    final local =
        uri != null &&
        uri.scheme == 'http' &&
        {'127.0.0.1', '::1', 'localhost'}.contains(uri.host) &&
        uri.userInfo.isEmpty &&
        uri.path.startsWith('/tg/');
    Widget image = !local || const bool.fromEnvironment('DISABLE_REMOTE_IMAGES')
        ? const Center(child: Icon(Icons.image_outlined))
        : LayoutBuilder(
            builder: (context, constraints) => Image(
              image: TelegramImageCache.provider(
                url,
                thumbnail: maxDecodeWidth <= 720,
                width: TelegramImageCache.quantizeWidth(
                  ((constraints.hasBoundedWidth
                              ? constraints.maxWidth
                              : MediaQuery.sizeOf(context).width) *
                          MediaQuery.devicePixelRatioOf(context))
                      .round()
                      .clamp(64, maxDecodeWidth),
                ),
              ),
              fit: fit,
              gaplessPlayback: true,
              width: double.infinity,
              height: double.infinity,
              frameBuilder: (context, child, frame, synchronous) =>
                  frame != null || synchronous || previewUrl.isEmpty
                  ? child
                  : Stack(
                      fit: StackFit.expand,
                      children: [
                        ChannelImage(url: previewUrl, fit: fit, radius: 0),
                        const Center(child: CircularProgressIndicator()),
                      ],
                    ),
              errorBuilder: (_, _, _) =>
                  const Center(child: Icon(Icons.broken_image_outlined)),
            ),
          );
    if (blur) {
      image = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: image,
      );
    }
    return Semantics(
      image: true,
      label: label,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: ColoredBox(
          color: AppDesign.of(context).surfaceElevated,
          child: image,
        ),
      ),
    );
  }
}

class ChannelAvatar extends StatelessWidget {
  const ChannelAvatar({super.key, required this.channel, this.size = 42});
  final TelegramChannel channel;
  final double size;
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: channel.avatarUrl.isEmpty
        ? CircleAvatar(child: Text(channel.title.characters.firstOrNull ?? 'T'))
        : ChannelImage(
            url: channel.avatarUrl,
            radius: size,
            label: channel.title,
            maxDecodeWidth: 256,
          ),
  );
}

Future<void> copyChannelText(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) channelNotice(context, tr('已复制'));
}
