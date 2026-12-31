import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../playback_preferences.dart';
import '../../playback_session.dart';
import '../../subtitle_parser.dart';
import '../../subtitle_translator.dart';
import '../app_scope.dart';
import 'player_chrome.dart';

class PlaybackEnhancementSettings extends StatelessWidget {
  const PlaybackEnhancementSettings({
    super.key,
    required this.session,
    required this.onFailure,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;

  @override
  Widget build(BuildContext context) {
    final sections = Column(
      children: [
        ExpansionTile(
          leading: const Icon(Icons.skip_next_rounded),
          title: Text(tr('片头片尾')),
          children: [
            SkipPlaybackSettings(session: session, onFailure: onFailure),
          ],
        ),
        ExpansionTile(
          leading: const Icon(Icons.subtitles_outlined),
          title: Text(tr('音轨与字幕')),
          children: [_TrackSettings(session: session, onFailure: onFailure)],
        ),
        ExpansionTile(
          leading: const Icon(Icons.tune_rounded),
          title: Text(tr('画质与音量增益')),
          children: [_PictureSettings(session: session, onFailure: onFailure)],
        ),
        ExpansionTile(
          leading: const Icon(Icons.repeat_rounded),
          title: Text(tr('循环播放')),
          children: [_LoopSettings(session: session, onFailure: onFailure)],
        ),
      ],
    );
    if (AppScope.formFactorOf(context) == FormFactor.television) {
      return sections;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: PlayerGlass(child: sections),
    );
  }
}

Future<void> _change(
  Future<void> Function() action,
  VoidCallback onFailure,
) async {
  try {
    await action();
  } catch (_) {
    onFailure();
  }
}

class SkipPlaybackSettings extends StatelessWidget {
  const SkipPlaybackSettings({
    super.key,
    required this.session,
    required this.onFailure,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final rule = session.skipRule;
      final series = session.seriesSkipRule;
      final overridden = session.hasEpisodeSkipRule;
      final origin = overridden
          ? tr('本集设置')
          : series != null
          ? tr('整剧设置')
          : !rule.isEmpty
          ? tr('站源标记')
          : '';
      final duration = session.player.state.duration;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            title: Text(tr('自动跳过片头片尾')),
            subtitle: Text(
              [
                session.episode.label,
                if (origin.isNotEmpty) origin,
              ].join(' · '),
            ),
            value: session.autoSkip,
            onChanged: (enabled) =>
                _change(() => session.setAutoSkip(enabled), onFailure),
          ),
          if (session.autoSkip && !session.incognito && !session.audio)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                tr('同一部剧中，若两集手动跳过的时长相近，将建议整剧应用。'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (!session.skipSuggestion.isEmpty)
            ListTile(
              title: Text(tr('建议跳过{0}', [session.skipSuggestionLabel])),
              trailing: FilledButton.tonal(
                onPressed: session.acceptSkipSuggestion,
                child: Text(tr('应用到整剧')),
              ),
            ),
          _StepSetting(
            label: tr('片头终点 · {0} 秒', [rule.introSeconds]),
            onMinus: rule.introSeconds == 0
                ? null
                : () => _change(
                    () => session.setSkipRule(
                      introSeconds: session.skipRule.introSeconds - 1,
                    ),
                    onFailure,
                  ),
            onPlus: () => _change(
              () => session.setSkipRule(
                introSeconds: session.skipRule.introSeconds + 1,
              ),
              onFailure,
            ),
          ),
          _StepSetting(
            label: tr('片尾长度 · {0} 秒', [rule.outroSeconds]),
            onMinus: rule.outroSeconds == 0
                ? null
                : () => _change(
                    () => session.setSkipRule(
                      outroSeconds: session.skipRule.outroSeconds - 1,
                    ),
                    onFailure,
                  ),
            onPlus: () => _change(
              () => session.setSkipRule(
                outroSeconds: session.skipRule.outroSeconds + 1,
              ),
              onFailure,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: !session.ready
                      ? null
                      : () => _change(
                          () => session.setSkipRule(
                            introSeconds: session.currentPosition.round(),
                          ),
                          onFailure,
                        ),
                  child: Text(tr('设为片头终点')),
                ),
                OutlinedButton(
                  onPressed: !session.ready || duration <= Duration.zero
                      ? null
                      : () => _change(
                          () => session.setSkipRule(
                            outroSeconds:
                                (duration.inMilliseconds / 1000 -
                                        session.currentPosition)
                                    .round(),
                          ),
                          onFailure,
                        ),
                  child: Text(tr('设为片尾起点')),
                ),
                if (!rule.isEmpty &&
                    session.detail.episodes.length > 1 &&
                    (series?.introSeconds != rule.introSeconds ||
                        series?.outroSeconds != rule.outroSeconds))
                  TextButton(
                    onPressed: () => _change(
                      () => session.setSkipRule(
                        series: true,
                        introSeconds: rule.introSeconds,
                        outroSeconds: rule.outroSeconds,
                      ),
                      onFailure,
                    ),
                    child: Text(tr('应用到整剧')),
                  ),
                if (overridden)
                  TextButton(
                    onPressed: () => _change(
                      () => session.setSkipRule(clear: true),
                      onFailure,
                    ),
                    child: Text(tr('清除本集设置')),
                  )
                else if (!rule.isEmpty)
                  TextButton(
                    onPressed: () => _change(
                      () =>
                          session.setSkipRule(introSeconds: 0, outroSeconds: 0),
                      onFailure,
                    ),
                    child: Text(tr('本集不跳过')),
                  ),
                if (series != null)
                  TextButton(
                    onPressed: () => _change(
                      () => session.setSkipRule(series: true, clear: true),
                      onFailure,
                    ),
                    child: Text(tr('清除整剧设置')),
                  ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

class _StepSetting extends StatelessWidget {
  const _StepSetting({required this.label, this.onMinus, this.onPlus});

  final String label;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(label),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (AppScope.formFactorOf(context) == FormFactor.television) ...[
          IconButton(
            tooltip: tr('减少'),
            onPressed: onMinus,
            icon: const Icon(Icons.remove),
          ),
          IconButton(
            tooltip: tr('增加'),
            onPressed: onPlus,
            icon: const Icon(Icons.add),
          ),
        ] else ...[
          PlayerAction(
            icon: Icons.remove_rounded,
            label: tr('减少'),
            onPressed: onMinus,
            glass: false,
          ),
          PlayerAction(
            icon: Icons.add_rounded,
            label: tr('增加'),
            onPressed: onPlus,
            glass: false,
          ),
        ],
      ],
    ),
  );
}

String _trackLabel(String id, String? title, String? language) {
  if (id == 'auto') return tr('自动');
  if (id == 'no') return tr('关闭');
  final names = [
    title,
    language,
  ].nonNulls.where((text) => text.isNotEmpty).toSet();
  return names.isEmpty ? tr('轨道 {0}', [id]) : '${names.join(' · ')} ($id)';
}

class _TrackSettings extends StatefulWidget {
  const _TrackSettings({required this.session, required this.onFailure});

  final PlaybackSession session;
  final VoidCallback onFailure;

  @override
  State<_TrackSettings> createState() => _TrackSettingsState();
}

class _TrackSettingsState extends State<_TrackSettings> {
  var _source = TranslateLanguage.chinese;
  var _target = TranslateLanguage.english;
  bool _allowCellular = false;
  bool _working = false;
  String? _status;

  PlaybackSession get _session => widget.session;

  Future<void> _pick() async {
    if (_working) return;
    final generation = _session.videoGeneration;
    setState(() {
      _working = true;
      _status = null;
    });
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['srt', 'ass', 'vtt'],
      );
      if (file == null || !mounted) return;
      final format = SubtitleFormat.values
          .asNameMap()[file.name.split('.').last.toLowerCase()];
      if (format == null) throw const FormatException();
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (bytes.length + chunk.length > 4 * 1024 * 1024) {
          throw const FormatException();
        }
        bytes.add(chunk);
      }
      if (!mounted || generation != _session.videoGeneration) return;
      final data = bytes.takeBytes();
      final contents = _subtitleString(data);
      if (!await _session.loadExternalSubtitle(file.name, format, contents) &&
          mounted) {
        setState(() => _status = tr('未找到可用的外挂字幕'));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status = tr('无法读取字幕：请选择不超过 4 MB 的 SRT、ASS 或 VTT 文件'));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String _translationErrorText(SubtitleTranslationError? error) =>
      switch (error) {
        SubtitleTranslationError.offline => tr('当前无网络连接，无法下载离线翻译模型'),
        SubtitleTranslationError.wifiRequired => tr(
          '当前非 Wi-Fi 网络，首次下载离线翻译模型需连接 Wi-Fi 或允许使用移动网络',
        ),
        SubtitleTranslationError.downloadFailed => tr('离线翻译模型下载失败，请检查网络后重试'),
        SubtitleTranslationError.unsupported => tr('此平台不支持设备端字幕翻译，仍可使用外挂字幕'),
        _ => tr('离线模型不可用，请检查网络后重试'),
      };

  Future<void> _translate(bool enabled) async {
    if (!enabled) {
      _session.disableSubtitleTranslation();
      setState(() => _status = null);
      return;
    }
    setState(() {
      _working = true;
      _status = _allowCellular
          ? tr('正在准备离线翻译模型…')
          : tr('正在准备离线模型（首次需使用 Wi-Fi）');
    });
    final ready = await _session.enableSubtitleTranslation(
      _source,
      _target,
      allowCellular: _allowCellular,
    );
    if (mounted) {
      setState(() {
        _working = false;
        _status = ready
            ? null
            : _translationErrorText(_session.subtitleTranslationError);
      });
    }
  }

  String _subtitleString(Uint8List bytes) {
    if (bytes.length >= 2) {
      final marker = bytes[0] << 8 | bytes[1];
      if (marker == 0xfffe || marker == 0xfeff) {
        final endian = marker == 0xfffe ? Endian.little : Endian.big;
        final data = ByteData.sublistView(bytes);
        return String.fromCharCodes([
          for (var i = 2; i + 1 < bytes.length; i += 2)
            data.getUint16(i, endian),
        ]);
      }
    }
    return utf8.decode(bytes);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      final player = _session.player;
      return StreamBuilder<Track>(
        stream: player.stream.track,
        initialData: player.state.track,
        builder: (context, _) => StreamBuilder<Tracks>(
          stream: player.stream.tracks,
          initialData: player.state.tracks,
          builder: (context, snapshot) {
            final tracks = snapshot.requireData;
            final track = player.state.track;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (tracks.audio.isNotEmpty)
                  _selector<AudioTrack>(
                    tr('音轨'),
                    tracks.audio,
                    track.audio,
                    (row) => _trackLabel(row.id, row.title, row.language),
                    (row) => _change(
                      () => player.setAudioTrack(row),
                      widget.onFailure,
                    ),
                  ),
                if (tracks.subtitle.isNotEmpty)
                  _selector<SubtitleTrack>(
                    tr('内封字幕'),
                    tracks.subtitle,
                    track.subtitle,
                    (row) => _trackLabel(row.id, row.title, row.language),
                    (row) {
                      _session.clearExternalSubtitle();
                      unawaited(
                        _change(
                          () => player.setSubtitleTrack(row),
                          widget.onFailure,
                        ),
                      );
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.file_open_outlined),
                  title: Text(tr('导入外挂字幕')),
                  subtitle: Text(
                    _session.externalSubtitleName ?? 'SRT / ASS / VTT',
                  ),
                  onTap: _working ? null : _pick,
                  trailing: !_session.hasExternalSubtitle
                      ? null
                      : IconButton(
                          tooltip: tr('移除外挂字幕'),
                          onPressed: _working
                              ? null
                              : _session.clearExternalSubtitle,
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
                if (_session.hasExternalSubtitle) ...[
                  _StepSetting(
                    label: tr('字幕偏移 · {0} 秒', [
                      (_session.subtitleOffset.inMilliseconds / 1000)
                          .toStringAsFixed(1),
                    ]),
                    onMinus: () => _session.updateSubtitleStyle(
                      offset:
                          _session.subtitleOffset -
                          const Duration(milliseconds: 500),
                    ),
                    onPlus: () => _session.updateSubtitleStyle(
                      offset:
                          _session.subtitleOffset +
                          const Duration(milliseconds: 500),
                    ),
                  ),
                  _StepSetting(
                    label: tr('字幕字号 · {0}%', [
                      (_session.subtitleScale * 100).round(),
                    ]),
                    onMinus: () => _session.updateSubtitleStyle(
                      scale: _session.subtitleScale - .1,
                    ),
                    onPlus: () => _session.updateSubtitleStyle(
                      scale: _session.subtitleScale + .1,
                    ),
                  ),
                  _StepSetting(
                    label: tr('字幕距底部 · {0}%', [
                      (_session.subtitleBottom * 100).round(),
                    ]),
                    onMinus: () => _session.updateSubtitleStyle(
                      bottom: _session.subtitleBottom - .04,
                    ),
                    onPlus: () => _session.updateSubtitleStyle(
                      bottom: _session.subtitleBottom + .04,
                    ),
                  ),
                  if (SubtitleTranslator.supported &&
                      !_session.subtitleTranslationEnabled) ...[
                    _selector<TranslateLanguage>(
                      tr('字幕原语言'),
                      _languages.keys.toList(),
                      _source,
                      _languageLabel,
                      _working
                          ? null
                          : (selected) => setState(() => _source = selected),
                    ),
                    _selector<TranslateLanguage>(
                      tr('字幕译入语言'),
                      _languages.keys.toList(),
                      _target,
                      _languageLabel,
                      _working
                          ? null
                          : (selected) => setState(() => _target = selected),
                    ),
                    CheckboxListTile(
                      title: Text(tr('允许使用移动网络下载模型')),
                      value: _allowCellular,
                      onChanged: _working
                          ? null
                          : (value) =>
                                setState(() => _allowCellular = value ?? false),
                    ),
                  ],
                  SwitchListTile(
                    title: Text(tr('离线双语字幕')),
                    subtitle: SubtitleTranslator.supported
                        ? null
                        : Text(tr('此平台不支持设备端字幕翻译，仍可使用外挂字幕')),
                    value: _session.subtitleTranslationEnabled,
                    onChanged:
                        SubtitleTranslator.supported &&
                            !_working &&
                            _source != _target
                        ? _translate
                        : null,
                  ),
                ],
                if (_status case final status?)
                  ListTile(
                    title: Text(status),
                    trailing:
                        !_working &&
                            _session.hasExternalSubtitle &&
                            SubtitleTranslator.supported &&
                            !_session.subtitleTranslationEnabled &&
                            _session.subtitleTranslationError != null &&
                            _source != _target
                        ? TextButton(
                            onPressed: () => _translate(true),
                            child: Text(tr('重试')),
                          )
                        : null,
                  ),
              ],
            );
          },
        ),
      );
    },
  );
}

const _languages = {
  TranslateLanguage.chinese: '中文',
  TranslateLanguage.english: '英文',
  TranslateLanguage.japanese: '日语',
  TranslateLanguage.korean: '韩语',
  TranslateLanguage.french: '法语',
  TranslateLanguage.spanish: '西班牙语',
  TranslateLanguage.german: '德语',
  TranslateLanguage.russian: '俄语',
};

String _languageLabel(TranslateLanguage language) => tr(_languages[language]!);

Widget _selector<T>(
  String label,
  List<T> values,
  T? value,
  String Function(T) name,
  ValueChanged<T>? onChanged,
) => ListTile(
  title: Text(label),
  trailing: SizedBox(
    width: 146,
    child: DropdownButton<T>(
      isExpanded: true,
      value: values.contains(value) ? value : null,
      items: [
        for (final row in values)
          DropdownMenuItem(
            value: row,
            child: Text(name(row), overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: onChanged == null
          ? null
          : (row) {
              if (row != null) onChanged(row);
            },
    ),
  ),
);

class _PictureSettings extends StatelessWidget {
  const _PictureSettings({required this.session, required this.onFailure});

  final PlaybackSession session;
  final VoidCallback onFailure;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => Column(
      children: [
        if (!session.audio) ...[
          _selector(
            tr('画质增强'),
            VideoEnhancement.values,
            session.videoEnhancement,
            (mode) => switch (mode) {
              VideoEnhancement.off => tr('关闭'),
              VideoEnhancement.sharpen => tr('轻量锐化'),
              VideoEnhancement.fast => tr('Anime4K 快速'),
              VideoEnhancement.standard => tr('Anime4K 标准'),
            },
            (mode) =>
                _change(() => session.setVideoEnhancement(mode), onFailure),
          ),
          if (!session.canTuneVideo)
            ListTile(subtitle: Text(tr('画质增强需切换至 mpv 内核'))),
          ListTile(
            title: Text(tr('画面旋转 · {0}°', [session.videoAdjustments.rotation])),
            trailing: IconButton(
              tooltip: tr('旋转 90°'),
              icon: const Icon(Icons.rotate_right_rounded),
              onPressed: () => _change(
                () => session.setVideoAdjustments(
                  session.videoAdjustments.copyWith(
                    rotation: (session.videoAdjustments.rotation + 90) % 360,
                  ),
                ),
                onFailure,
              ),
            ),
          ),
          SwitchListTile(
            title: Text(tr('水平镜像')),
            value: session.videoAdjustments.mirror,
            onChanged: (value) => _change(
              () => session.setVideoAdjustments(
                session.videoAdjustments.copyWith(mirror: value),
              ),
              onFailure,
            ),
          ),
          if (session.canTuneVideo)
            for (final (label, value, update) in [
              (
                tr('画面亮度'),
                session.videoAdjustments.brightness,
                (int value) =>
                    session.videoAdjustments.copyWith(brightness: value),
              ),
              (
                tr('对比度'),
                session.videoAdjustments.contrast,
                (int value) =>
                    session.videoAdjustments.copyWith(contrast: value),
              ),
              (
                tr('饱和度'),
                session.videoAdjustments.saturation,
                (int value) =>
                    session.videoAdjustments.copyWith(saturation: value),
              ),
            ])
              _StepSetting(
                label: '$label · $value',
                onMinus: value <= -100
                    ? null
                    : () => _change(
                        () => session.setVideoAdjustments(update(value - 5)),
                        onFailure,
                      ),
                onPlus: value >= 100
                    ? null
                    : () => _change(
                        () => session.setVideoAdjustments(update(value + 5)),
                        onFailure,
                      ),
              ),
        ],
        SwitchListTile(
          title: Text(tr('允许 200% 音量增益')),
          subtitle: session.canTuneVideo ? null : const Text('mpv'),
          value: session.preferences.volumeBoost,
          onChanged: session.canTuneVideo
              ? (value) =>
                    _change(() => session.setVolumeBoost(value), onFailure)
              : null,
        ),
        if (session.volumeLimit > 100)
          StreamBuilder<double>(
            stream: session.player.stream.volume,
            initialData: session.player.state.volume,
            builder: (context, snapshot) => Slider(
              max: session.volumeLimit,
              value: (snapshot.data ?? 100).clamp(0.0, session.volumeLimit),
              semanticFormatterCallback: (value) =>
                  tr('音量 {0}%', [value.round()]),
              onChanged: session.setVolume,
            ),
          ),
      ],
    ),
  );
}

class _LoopSettings extends StatelessWidget {
  const _LoopSettings({required this.session, required this.onFailure});

  final PlaybackSession session;
  final VoidCallback onFailure;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => Column(
      children: [
        _selector(
          tr('循环播放'),
          PlaybackLoop.values,
          session.loopMode,
          (loop) => switch (loop) {
            PlaybackLoop.sequential => tr('顺序连播'),
            PlaybackLoop.episode => tr('单集循环'),
            PlaybackLoop.ab => tr('A-B 区间循环'),
          },
          (mode) => _change(() => session.setLoopMode(mode), onFailure),
        ),
        if (session.loopMode == PlaybackLoop.ab) ...[
          ListTile(
            title: Text(
              tr('A 点 · {0}', [
                session.loopA?.toString().split('.').first ?? '—',
              ]),
            ),
            onTap: session.ready ? session.markLoopA : null,
          ),
          ListTile(
            title: Text(
              tr('B 点 · {0}', [
                session.loopB?.toString().split('.').first ?? '—',
              ]),
            ),
            subtitle: Text(tr('播放到指定位置后，选择 A 点或 B 点')),
            onTap: !session.ready || session.loopA == null
                ? null
                : () => _change(() async {
                    if (!await session.markLoopB() && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(tr('B 点须至少比 A 点晚 0.5 秒'))),
                      );
                    }
                  }, onFailure),
          ),
          ListTile(
            title: Text(tr('清除 A-B 区间')),
            onTap: session.loopA == null ? null : session.clearLoopRange,
          ),
        ],
      ],
    ),
  );
}
