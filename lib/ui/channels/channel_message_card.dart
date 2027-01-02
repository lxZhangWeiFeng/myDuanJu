import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../local_store.dart';
import '../../telegram_controller.dart';
import '../../telegram_models.dart';
import '../components/cine_cards.dart';
import '../components/cine_browse.dart';
import '../cover_blur.dart';
import '../shell/app_shell.dart' show ShellForeground;
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import 'channel_media_viewer.dart';
import 'channel_video_player.dart';
import 'channel_widgets.dart';

final _activeChannelAudio = ValueNotifier<Object?>(null);

class ChannelMessageCard extends StatefulWidget {
  const ChannelMessageCard({
    super.key,
    required this.controller,
    required this.message,
    required this.channelName,
    required this.onHashtag,
    required this.onChannel,
    required this.onReply,
    required this.onSearch,
    this.highlighted = false,
  });
  final TelegramController controller;
  final ChannelMessage message;
  final String channelName;
  final ValueChanged<String> onHashtag, onChannel, onSearch;
  final ValueChanged<int> onReply;
  final bool highlighted;
  @override
  State<ChannelMessageCard> createState() => _ChannelMessageCardState();
}

class _ChannelMessageCardState extends State<ChannelMessageCard> {
  final _revealed = <int>{};
  final _recognizers = <TapGestureRecognizer>[];
  Object? _spanKey;
  List<InlineSpan> _cachedSpans = const [];
  bool _expanded = false, _translating = false;
  int? _audio;
  final _audioOwner = Object();
  String? _autoTranslationText;

  @override
  void initState() {
    super.initState();
    _activeChannelAudio.addListener(_audioChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _autoTranslate();
  }

  void _autoTranslate() {
    final message = widget.message;
    if (_autoTranslationText == message.text ||
        message.text.trim().isEmpty ||
        !ShellForeground.of(context) ||
        !(ModalRoute.of(context)?.isCurrent ?? true) ||
        !widget.controller.store.telegram
            .preference(message.channelId)
            .autoTranslate) {
      return;
    }
    _autoTranslationText = message.text;
    unawaited(
      channelAction(context, () async {
        await widget.controller.translate(message);
      }),
    );
  }

  void _audioChanged() {
    if (_activeChannelAudio.value != _audioOwner && _audio != null) {
      setState(() => _audio = null);
    }
  }

  void _closeAudio() {
    setState(() => _audio = null);
    if (_activeChannelAudio.value == _audioOwner) {
      _activeChannelAudio.value = null;
    }
  }

  @override
  void didUpdateWidget(ChannelMessageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _autoTranslate();
    if (oldWidget.message.channelId != widget.message.channelId ||
        oldWidget.message.id != widget.message.id) {
      _audio = null;
      if (_activeChannelAudio.value == _audioOwner) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_activeChannelAudio.value == _audioOwner) {
            _activeChannelAudio.value = null;
          }
        });
      }
      _revealed.clear();
      _expanded = false;
    }
  }

  @override
  void dispose() {
    _activeChannelAudio.removeListener(_audioChanged);
    if (_activeChannelAudio.value == _audioOwner) {
      _activeChannelAudio.value = null;
    }
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    super.dispose();
  }

  TapGestureRecognizer _tap(VoidCallback action) {
    final recognizer = TapGestureRecognizer()..onTap = action;
    _recognizers.add(recognizer);
    return recognizer;
  }

  void _link(String value) {
    final parsed = Uri.tryParse(value);
    final uri = parsed != null && parsed.hasScheme
        ? parsed
        : Uri.tryParse('https://$value');
    final segments =
        uri?.pathSegments.where((part) => part.isNotEmpty).toList() ??
        const <String>[];
    final channelLink =
        uri != null &&
        {'http', 'https'}.contains(uri.scheme) &&
        {'t.me', 'telegram.me'}.contains(uri.host) &&
        (segments.length == 1 &&
                RegExp(
                  r'^(?:[A-Za-z0-9_]+|\+[A-Za-z0-9_-]+)$',
                ).hasMatch(segments.first) ||
            segments.length == 2 &&
                {'s', 'joinchat'}.contains(segments.first) &&
                RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(segments.last));
    if (RegExp(r'^@[A-Za-z0-9_]{3,}$').hasMatch(value) || channelLink) {
      widget.onChannel(value);
    } else {
      openChannelUrl(context, uri == null ? value : uri.toString());
    }
  }

  List<InlineSpan> _spans() {
    final colors = Theme.of(context).colorScheme;
    final revealed = _revealed.toList()..sort();
    final key = (
      widget.message.channelId,
      widget.message.id,
      widget.message.text,
      widget.message.entities,
      revealed.join(','),
      colors.primary,
      colors.onSurfaceVariant,
      colors.outlineVariant,
      colors.surfaceContainerHighest,
      englishActive,
    );
    if (_spanKey == key) return _cachedSpans;
    _spanKey = key;
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
    final message = widget.message;
    final text = message.text;
    final entities = message.entities
        .where(
          (entity) =>
              entity.offset >= 0 &&
              entity.length > 0 &&
              entity.offset + entity.length <= text.length,
        )
        .toList();
    final offsets = <int>{
      0,
      text.length,
      for (final entity in entities) ...[
        entity.offset,
        entity.offset + entity.length,
      ],
    }.toList()..sort();
    return _cachedSpans = [
      for (var index = 0; index + 1 < offsets.length; index++)
        if (!entities.any(
          (entity) =>
              entity.type == 'pre' &&
              entity.offset < offsets[index] &&
              entity.offset + entity.length > offsets[index],
        ))
          (() {
            final block = entities
                .where(
                  (entity) =>
                      entity.type == 'pre' && entity.offset == offsets[index],
                )
                .firstOrNull;
            if (block != null) return WidgetSpan(child: _codeBlock(block));
            final start = offsets[index], end = offsets[index + 1];
            final active = entities
                .where(
                  (entity) =>
                      entity.offset <= start &&
                      entity.offset + entity.length >= end,
                )
                .toList();
            final types = active.map((entity) => entity.type).toSet();
            final spoiler = active
                .where(
                  (entity) =>
                      entity.type == 'spoiler' &&
                      !_revealed.contains(entity.offset),
                )
                .firstOrNull;
            final link = active
                .where(
                  (entity) => {
                    'text_url',
                    'url',
                    'hashtag',
                    'mention',
                    'mention_name',
                    'email',
                    'phone',
                  }.contains(entity.type),
                )
                .firstOrNull;
            final code = types.contains('code') || types.contains('pre');
            final inlineCode = active
                .where((entity) => entity.type == 'code')
                .firstOrNull;
            final quoted = types.contains('blockquote');
            VoidCallback? action;
            if (spoiler != null) {
              action = () => setState(() => _revealed.add(spoiler.offset));
            } else if (link != null) {
              final value = text.substring(
                link.offset,
                link.offset + link.length,
              );
              action = () {
                if (link.type == 'hashtag') {
                  widget.onHashtag(value);
                } else if (link.type == 'email' ||
                    link.type == 'phone' ||
                    link.type == 'mention_name') {
                  copyChannelText(context, value);
                } else {
                  _link(link.type == 'text_url' ? link.url : value);
                }
              };
            } else if (inlineCode != null) {
              action = () => copyChannelText(
                context,
                text.substring(
                  inlineCode.offset,
                  inlineCode.offset + inlineCode.length,
                ),
              );
            }
            return TextSpan(
              text: text.substring(start, end),
              semanticsLabel: spoiler == null ? null : tr('剧透内容，点击揭晓'),
              recognizer: action == null ? null : _tap(action),
              style: TextStyle(
                fontWeight: types.contains('bold') ? FontWeight.w700 : null,
                fontStyle: types.contains('italic') || quoted
                    ? FontStyle.italic
                    : null,
                fontFamily: code ? 'monospace' : null,
                color: spoiler != null
                    ? Colors.transparent
                    : link != null
                    ? colors.primary
                    : quoted
                    ? colors.onSurfaceVariant
                    : null,
                backgroundColor: spoiler != null
                    ? colors.outlineVariant
                    : code || quoted
                    ? colors.surfaceContainerHighest
                    : null,
                decoration: TextDecoration.combine([
                  if (types.contains('underline')) TextDecoration.underline,
                  if (types.contains('strike')) TextDecoration.lineThrough,
                ]),
              ),
            );
          })(),
    ];
  }

  Widget _codeBlock(MessageEntity entity) {
    final text = widget.message.text.substring(
      entity.offset,
      entity.offset + entity.length,
    );
    final colors = Theme.of(context).colorScheme;
    final concealed = widget.message.entities.any(
      (spoiler) =>
          spoiler.type == 'spoiler' &&
          spoiler.offset <= entity.offset &&
          spoiler.offset + spoiler.length >= entity.offset + entity.length &&
          !_revealed.contains(spoiler.offset),
    );
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  entity.language.isEmpty ? tr('代码') : entity.language,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: tr('复制代码'),
                onPressed: concealed
                    ? null
                    : () => copyChannelText(context, text),
                icon: const Icon(Icons.copy_rounded, size: 16),
              ),
            ],
          ),
          if (concealed)
            TextButton(
              onPressed: () => setState(() {
                _revealed.addAll(
                  widget.message.entities
                      .where(
                        (spoiler) =>
                            spoiler.type == 'spoiler' &&
                            spoiler.offset <= entity.offset &&
                            spoiler.offset + spoiler.length >=
                                entity.offset + entity.length,
                      )
                      .map((spoiler) => spoiler.offset),
                );
              }),
              child: Text(tr('剧透内容，点击揭晓')),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Text(
                text,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _translate() async {
    if (!ContentTranslation.supported) {
      channelNotice(context, tr('此平台暂不支持离线翻译'));
      return;
    }
    setState(() => _translating = true);
    await channelAction(context, () async {
      final translation = widget.controller.translation;
      if (!await translation.modelReady(text: widget.message.text)) {
        if (!mounted ||
            !await channelConfirm(
              context,
              tr('下载翻译模型'),
              tr('首次离线翻译需要下载语言模型'),
            ) ||
            !mounted) {
          return;
        }
        if (!await translation.prepare(text: widget.message.text)) {
          throw StateError(tr('翻译模型下载失败'));
        }
      }
      await translation.activate(text: widget.message.text);
      await widget.controller.translate(widget.message);
    });
    if (mounted) setState(() => _translating = false);
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final store = widget.controller.store;
    final private =
        store.telegram.preference(message.channelId).visibility ==
        ChannelVisibility.vault;
    final bookmarked = widget.controller.isBookmarked(message);
    final translated = widget.controller.translated(message);
    final long =
        message.text.length > 500 || '\n'.allMatches(message.text).length > 8;
    final visual = message.media
        .where(
          (media) => {'photo', 'video', 'gif', 'sticker'}.contains(media.kind),
        )
        .toList();
    final colors = Theme.of(context).colorScheme;
    return CineGroupedCard(
      borderColor: widget.highlighted ? colors.primary : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.channelName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppDesign.of(context).cardTitle,
                ),
              ),
              if (message.pinned) const Icon(Icons.push_pin_outlined, size: 16),
              IconButton(
                tooltip: tr('消息操作'),
                icon: const Icon(Icons.more_horiz),
                onPressed: () => showChannelSheet<void>(
                  context,
                  tr('消息操作'),
                  (panel) => [
                    ListTile(
                      leading: const Icon(Icons.copy),
                      title: Text(tr('复制原文')),
                      onTap: () {
                        Navigator.pop(panel);
                        copyChannelText(context, message.text);
                      },
                    ),
                    if (message.webUrl.isNotEmpty)
                      ListTile(
                        leading: const Icon(Icons.open_in_new),
                        title: Text(tr('打开原消息')),
                        onTap: () {
                          Navigator.pop(panel);
                          openChannelUrl(context, message.webUrl);
                        },
                      ),
                    if (message.media.isNotEmpty)
                      ListTile(
                        leading: const Icon(Icons.download_outlined),
                        title: Text(tr('保存全部附件')),
                        enabled: store.canDownload,
                        onTap: !store.canDownload
                            ? null
                            : () {
                                Navigator.pop(panel);
                                channelAction(context, () async {
                                  for (final media in message.media) {
                                    await widget.controller.repository
                                        .tgSaveMedia(
                                          media.mediaKey,
                                          private: private,
                                        );
                                  }
                                  if (context.mounted) {
                                    channelNotice(context, tr('附件已保存'));
                                  }
                                });
                              },
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (message.forwardedFrom case final forward?)
            InkWell(
              onTap: forward.username.isEmpty
                  ? null
                  : () => widget.onChannel('@${forward.username}'),
              child: Text(
                tr('转发自 {0}', [forward.title]),
                style: TextStyle(color: colors.primary),
              ),
            ),
          if (message.replyTo case final reply?)
            InkWell(
              onTap: () => widget.onReply(reply.messageId),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  border: Border(
                    left: BorderSide(color: colors.primary, width: 3),
                  ),
                ),
                child: Text(
                  [
                    if (reply.senderName.isNotEmpty) reply.senderName,
                    reply.excerpt.isEmpty ? tr('查看回复的原消息') : reply.excerpt,
                  ].join('\n'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          if (message.text.isNotEmpty)
            Text.rich(
              TextSpan(children: _spans()),
              style: AppDesign.of(context).body,
              maxLines: long && !_expanded ? 9 : null,
              overflow: long && !_expanded
                  ? TextOverflow.ellipsis
                  : TextOverflow.clip,
            ),
          if (long)
            TextButton(
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(tr(_expanded ? '收起全文' : '展开全文')),
            ),
          if (visual.isNotEmpty)
            ChannelAlbumGrid(
              controller: widget.controller,
              message: message,
              media: visual,
              onOpen: (media) => showChannelMediaViewer(
                context,
                widget.controller,
                message,
                index: message.media.indexOf(media),
                onLocate: () => widget.onReply(message.id),
              ),
            ),
          for (final (index, media) in message.media.indexed)
            if (!visual.contains(media))
              if (_audio == index)
                ChannelVideoPlayer(
                  key: ValueKey(
                    '${message.channelId}:${message.id}:$index:${media.mediaKey}',
                  ),
                  controller: widget.controller,
                  message: message,
                  media: media,
                  audioOnly: true,
                  onClose: _closeAudio,
                )
              else
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    {'audio', 'voice'}.contains(media.kind)
                        ? Icons.play_circle_outline
                        : Icons.insert_drive_file_outlined,
                  ),
                  title: Text(
                    media.fileName.isEmpty
                        ? tr(media.kind == 'voice' ? '语音消息' : '音频与附件')
                        : media.fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      channelFileSize(media.fileSize),
                      if (media.duration > 0) channelDuration(media.duration),
                      media.mimeType,
                    ].join(' · '),
                  ),
                  onTap: {'audio', 'voice'}.contains(media.kind)
                      ? () {
                          _activeChannelAudio.value = _audioOwner;
                          setState(() => _audio = index);
                        }
                      : store.canDownload
                      ? () => saveChannelMedia(
                          context,
                          widget.controller,
                          media,
                          private: private,
                        )
                      : null,
                  trailing: IconButton(
                    tooltip: tr('保存原文件'),
                    onPressed: store.canDownload
                        ? () => saveChannelMedia(
                            context,
                            widget.controller,
                            media,
                            private: private,
                          )
                        : null,
                    icon: const Icon(Icons.download_outlined),
                  ),
                ),
          if (message.linkPreview case final preview?)
            InkWell(
              onTap: () => _link(preview.url),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                  border: Border(
                    left: BorderSide(color: colors.primary, width: 3),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            preview.siteName,
                            style: AppDesign.of(context).meta,
                          ),
                          Text(
                            preview.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppDesign.of(context).cardTitle,
                          ),
                          Text(
                            preview.description,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (preview.thumbUrl.isNotEmpty)
                      SizedBox.square(
                        dimension: 72,
                        child: ChannelImage(
                          url: preview.thumbUrl,
                          blur: _blur(context),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          if (message.poll case final poll?)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Text(poll.question, style: AppDesign.of(context).cardTitle),
                for (final option in poll.options)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (option.chosen || option.correct)
                            const Icon(Icons.check_circle_outline, size: 16),
                          Expanded(child: Text(option.text)),
                          Text(
                            poll.totalVoters <= 0
                                ? '0%'
                                : '${(option.voters * 100 / poll.totalVoters).round()}%',
                          ),
                        ],
                      ),
                      LinearProgressIndicator(
                        value: poll.totalVoters <= 0
                            ? 0
                            : (option.voters / poll.totalVoters).clamp(0, 1),
                      ),
                    ],
                  ),
                Text(
                  tr('{0} 人投票', [poll.totalVoters]) +
                      (poll.closed ? ' · ${tr('已结束')}' : ''),
                  style: AppDesign.of(context).meta,
                ),
              ],
            ),
          if (message.reactions.isNotEmpty)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final reaction in message.reactions)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: reaction.chosen
                          ? colors.primaryContainer
                          : colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '${reaction.emoticon.isEmpty ? '✦' : reaction.emoticon} ${channelCompactCount(reaction.count)}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          if (translated != null)
            CineNotice(message: tr('[译] {0}', [translated])),
          Row(
            children: [
              Expanded(
                child: Text(
                  [
                    channelRelativeTime(message.date),
                    if (message.views > 0)
                      tr('{0} 次浏览', [channelCompactCount(message.views)]),
                    if (message.editDate > 0) tr('已编辑'),
                  ].join(' · '),
                  style: AppDesign.of(context).meta,
                ),
              ),
              if (message.text.isNotEmpty)
                IconButton(
                  tooltip: tr(_translating ? '翻译中' : '译'),
                  onPressed: _translating ? null : _translate,
                  icon: const Icon(Icons.translate_rounded, size: 18),
                ),
              IconButton(
                tooltip: tr('收藏'),
                onPressed: () => channelAction(
                  context,
                  () => store.setChannelBookmark(message, !bookmarked),
                ),
                icon: Icon(
                  bookmarked ? Icons.star_rounded : Icons.star_border_rounded,
                  color: bookmarked ? colors.primary : null,
                ),
              ),
              IconButton(
                tooltip: tr('发现搜片'),
                onPressed: message.text.isEmpty
                    ? null
                    : () => widget.onSearch(message.text),
                icon: const Icon(Icons.travel_explore_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }

  bool _blur(BuildContext context) =>
      widget.controller.store.telegram
          .preference(widget.message.channelId)
          .blurMedia ||
      (CoverBlurScope.of(context)?.enabled == true &&
          CoverBlurScope.of(context)?.mode != CoverBlur.off);
}

class ChannelAlbumGrid extends StatelessWidget {
  const ChannelAlbumGrid({
    super.key,
    required this.controller,
    required this.message,
    required this.media,
    required this.onOpen,
  });
  final TelegramController controller;
  final ChannelMessage message;
  final List<ChannelMedia> media;
  final ValueChanged<ChannelMedia> onOpen;
  Widget _tile(int index, {int extra = 0}) {
    final item = media[index];
    return ChannelMediaTile(
      key: ValueKey(
        '${message.channelId}:${message.id}:$index:${item.mediaKey}',
      ),
      controller: controller,
      message: message,
      media: item,
      onOpen: onOpen,
      extra: extra,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (media.length == 1) {
      return AspectRatio(
        aspectRatio: media.first.width > 0 && media.first.height > 0
            ? (media.first.width / media.first.height).clamp(.65, 1.8)
            : 1.4,
        child: _tile(0),
      );
    }
    if (media.length == 3) {
      return AspectRatio(
        aspectRatio: 1.5,
        child: Row(
          spacing: 4,
          children: [
            Expanded(child: _tile(0)),
            Expanded(
              child: Column(
                spacing: 4,
                children: [
                  Expanded(child: _tile(1)),
                  Expanded(child: _tile(2)),
                ],
              ),
            ),
          ],
        ),
      );
    }
    final count = math.min(9, media.length);
    final columns = media.length <= 4 ? 2 : 3;
    final rows = (count / columns).ceil();
    return AspectRatio(
      aspectRatio: columns / rows,
      child: Column(
        spacing: 4,
        children: [
          for (var row = 0; row < rows; row++)
            Expanded(
              child: Row(
                spacing: 4,
                children: [
                  for (var column = 0; column < columns; column++)
                    Expanded(
                      child: row * columns + column < count
                          ? _tile(
                              row * columns + column,
                              extra: row * columns + column == count - 1
                                  ? media.length - count
                                  : 0,
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class ChannelMediaTile extends StatefulWidget {
  const ChannelMediaTile({
    super.key,
    required this.controller,
    required this.message,
    required this.media,
    required this.onOpen,
    this.extra = 0,
    this.badge,
  });
  final TelegramController controller;
  final ChannelMessage message;
  final ChannelMedia media;
  final ValueChanged<ChannelMedia> onOpen;
  final int extra;
  final String? badge;
  @override
  State<ChannelMediaTile> createState() => _ChannelMediaTileState();
}

class _ChannelMediaTileState extends State<ChannelMediaTile> {
  bool _revealed = false;
  bool? _blurred;
  @override
  void didUpdateWidget(ChannelMediaTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.media.mediaKey != widget.media.mediaKey ||
        oldWidget.media.spoiler != widget.media.spoiler) {
      _revealed = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = widget.media;
    final scope = CoverBlurScope.of(context);
    final shouldBlur =
        widget.controller.store.telegram
            .preference(widget.message.channelId)
            .blurMedia ||
        scope != null && scope.enabled && scope.mode != CoverBlur.off;
    if (_blurred != shouldBlur) {
      _revealed = false;
      _blurred = shouldBlur;
    }
    final blurred = (media.spoiler || shouldBlur) && !_revealed;
    final video = media.kind == 'video' || media.kind == 'gif';
    return FocusRing(
      radius: 16,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          if (blurred) {
            setState(() => _revealed = true);
          } else {
            widget.onOpen(media);
          }
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ChannelImage(
                url: media.thumbUrl.isEmpty && !video
                    ? media.streamUrl
                    : media.thumbUrl,
                blur: blurred,
                label: tr(video ? '播放视频' : '查看图片'),
              ),
              if (video || blurred)
                Center(
                  child: Icon(
                    blurred
                        ? Icons.visibility_off_rounded
                        : Icons.play_circle_fill_rounded,
                    color: Colors.white,
                    size: 40,
                    shadows: const [Shadow(blurRadius: 12)],
                  ),
                ),
              if (video)
                Positioned(
                  bottom: 8,
                  right: 8,
                  child: CineBadge(
                    label: media.kind == 'gif'
                        ? 'GIF'
                        : channelDuration(media.duration),
                  ),
                ),
              if (widget.badge case final badge?)
                Positioned(top: 8, right: 8, child: CineBadge(label: badge)),
              if (widget.extra > 0)
                Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black45,
                    child: Center(
                      child: Text(
                        '+${widget.extra}',
                        style: const TextStyle(
                          fontSize: 32,
                          color: Colors.white,
                          shadows: [Shadow(blurRadius: 10)],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
