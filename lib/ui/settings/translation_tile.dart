import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../android/components/cine_collection.dart';
import '../theme/android_design.dart';
import '../widgets/focus_ring.dart';
import 'settings_rows.dart';

class TranslationTile extends StatefulWidget {
  const TranslationTile({super.key, required this.store});
  final LocalStore store;

  @override
  State<TranslationTile> createState() => _TranslationTileState();
}

class _TranslationTileState extends State<TranslationTile> {
  bool _enabling = false;

  Future<void> _enable(BuildContext context) async {
    if (_enabling) return;
    _enabling = true;
    try {
      if (await contentTranslation.modelReady()) {
        await widget.store.setTranslateContent(true);
        return;
      }
      if (!context.mounted) return;
      final download = contentTranslation.prepare();
      _showProgress(context, download);
      if (!await download) {
        throw AppFailure(tr('翻译模型下载失败，请检查网络后重试'));
      }
      await widget.store.setTranslateContent(true);
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr('翻译模型已就绪'))));
      }
    } finally {
      _enabling = false;
    }
  }

  void _showProgress(BuildContext context, Future<bool> download) => unawaited(
    showDialog<void>(
      context: context,
      animationStyle: cineDialogAnimation(context),
      builder: (_) => _DownloadDialog(download: download),
    ),
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: contentTranslation.downloadStarted,
    builder: (context, started, _) {
      final android = isAndroidUi(context);
      final design = android ? AndroidDesign.of(context) : null;
      Widget tile([FocusNode? focus]) => SwitchListTile(
        focusNode: focus,
        contentPadding: EdgeInsets.symmetric(
          horizontal: android ? 12 : 16,
          vertical: android ? 3 : 0,
        ),
        title: Text(tr('翻译站源内容'), style: design?.cardTitle),
        subtitle: started == null
            ? Text(
                tr('在标题和简介下方显示设备端翻译，首次开启需下载约 30 MB 翻译模型'),
                style: design?.meta,
              )
            : _Elapsed(started: started, template: '正在下载翻译模型（约 30 MB），已用时 {0}'),
        value: started != null || widget.store.translateContent,
        onChanged: (value) {
          if (started != null) {
            final download = contentTranslation.ongoingDownload;
            if (download != null) _showProgress(context, download);
            return;
          }
          saveSetting(
            context,
            () => value
                ? _enable(context)
                : widget.store.setTranslateContent(false),
          );
        },
      );
      return android
          ? ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: tile(),
            )
          : TileFocus(builder: tile);
    },
  );
}

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({required this.download});
  final Future<bool> download;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  @override
  void initState() {
    super.initState();
    widget.download.whenComplete(() {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
        Navigator.pop(context);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final started = contentTranslation.downloadStarted.value;
    final title = tr('正在下载翻译模型');
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        const LinearProgressIndicator(),
        Text(tr('约 30 MB，用时取决于网络速度。下载完成后会自动开启翻译，可以先关闭此窗口。')),
        if (started != null) _Elapsed(started: started, template: '已用时 {0}'),
      ],
    );
    if (isAndroidUi(context)) {
      return CineDialogPanel(
        title: title,
        body: body,
        actions: [
          CineActionPill(
            label: tr('后台下载'),
            icon: Icons.download_rounded,
            onPressed: () => Navigator.pop(context),
          ),
        ],
      );
    }
    return AlertDialog(
      title: Text(title),
      content: body,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('后台下载')),
        ),
      ],
    );
  }
}

class _Elapsed extends StatefulWidget {
  const _Elapsed({required this.started, required this.template});
  final DateTime started;
  final String template;

  @override
  State<_Elapsed> createState() => _ElapsedState();
}

class _ElapsedState extends State<_Elapsed> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = DateTime.now().difference(widget.started);
    final seconds = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    return Text(
      tr(widget.template, ['${elapsed.inMinutes}:$seconds']),
      style: isAndroidUi(context) ? AndroidDesign.of(context).meta : null,
    );
  }
}
