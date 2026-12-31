import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../../app_language.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import 'player_chrome.dart';

class SubtitleOverlay extends StatelessWidget {
  const SubtitleOverlay({
    super.key,
    required this.session,
    required this.player,
    required this.embedded,
  });

  final PlaybackSession session;
  final Player player;
  final bool embedded;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          if (session.hasExternalSubtitle) {
            return ValueListenableBuilder(
              valueListenable: session.subtitleFrame,
              builder: (context, frame, _) => _lines(frame),
            );
          }
          if (!embedded) return const SizedBox.shrink();
          return StreamBuilder<List<String>>(
            stream: player.stream.subtitle,
            initialData: player.state.subtitle,
            builder: (context, snapshot) {
              final lines = snapshot.data
                  ?.where((line) => line.isNotEmpty)
                  .join('\n');
              return _lines(
                lines == null || lines.isEmpty
                    ? null
                    : (original: lines, translation: null),
              );
            },
          );
        },
      ),
    ),
  );

  Widget _lines(SubtitleFrame? frame) {
    if (frame == null) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) => Align(
        alignment: Alignment(0, 1 - session.subtitleBottom * 2),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: box.maxWidth * .08),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(CineRadius.radiusXS),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: _text(frame.original, Colors.white, box.maxHeight),
                  ),
                  if (frame.translation case final translated?
                      when translated.isNotEmpty)
                    Flexible(
                      child: _text(
                        translated,
                        const Color(0xffffe7a0),
                        box.maxHeight,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _text(String text, Color color, double height) => Text(
    text,
    textAlign: TextAlign.center,
    maxLines: 3,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      color: color,
      fontSize: (height * .042).clamp(12.0, 25.0) * session.subtitleScale,
      height: 1.14,
    ),
  );
}

class PlaybackNoticeCapsule extends StatelessWidget {
  const PlaybackNoticeCapsule({super.key, required this.session});

  final PlaybackSession session;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: session.notice,
    builder: (context, notice, _) {
      if (notice == null || session.locked) return const SizedBox.shrink();
      final child = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Semantics(
              liveRegion: true,
              child: Text(
                notice.text,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
          if (notice.undo != null)
            TextButton(
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              onPressed: session.undoSkipIntro,
              child: Text(tr('撤销')),
            ),
          if (notice.suggestion)
            TextButton(
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              onPressed: session.acceptSkipSuggestion,
              child: Text(tr('应用到整剧')),
            ),
        ],
      );
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Align(
            alignment: const Alignment(0, -.42),
            child: AppScope.formFactorOf(context) != FormFactor.television
                ? PlayerHud(child: child)
                : Material(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(22),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      child: child,
                    ),
                  ),
          ),
        ),
      );
    },
  );
}
