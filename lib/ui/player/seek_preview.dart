import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../playback_session.dart';
import '../../seek_preview.dart';
import '../theme/app_design.dart';

class SeekPreview extends StatefulWidget {
  SeekPreview({
    required this.session,
    required this.positionMs,
    this.child = const SizedBox.shrink(),
  }) : super(
         key: ValueKey((
           session,
           session.videoGeneration,
           session.seekSequence,
         )),
       );

  final PlaybackSession session;
  final int positionMs;
  final Widget child;

  @override
  State<SeekPreview> createState() => _SeekPreviewState();
}

class _SeekPreviewState extends State<SeekPreview> {
  SeekSheet? _sheet;
  Timer? _delay;
  bool _loading = false;
  late final _session = widget.session;
  late final int _generation;
  late final int _seek;

  bool get _current =>
      mounted &&
      _generation == _session.videoGeneration &&
      _seek == _session.seekSequence &&
      _session.usable;

  @override
  void initState() {
    super.initState();
    _generation = _session.videoGeneration;
    _seek = _session.seekSequence;
    _scheduleLoad();
  }

  @override
  void didUpdateWidget(SeekPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_sheet != null && !_session.previewCached) {
      _sheet!.image.dispose();
      _sheet = null;
    }
    _scheduleLoad();
  }

  void _scheduleLoad() {
    if (_sheet != null || _delay != null || _loading || !_session.canPreview) {
      return;
    }
    if (_session.previewCached) {
      unawaited(_load());
    } else {
      _delay = Timer(const Duration(milliseconds: 150), _load);
    }
  }

  Future<void> _load() async {
    _delay = null;
    if (!_current) return;
    _loading = true;
    final sheet = await _session.loadSeekPreview();
    _loading = false;
    if (sheet == null) return;
    if (!_current) {
      sheet.image.dispose();
      return;
    }
    setState(() => _sheet = sheet);
  }

  @override
  void dispose() {
    _delay?.cancel();
    if (_current && _loading) _session.cancelSeekPreview();
    _sheet?.image.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sheet = _sheet;
    if (sheet == null ||
        !_current ||
        !_session.previewCached ||
        !_session.canPreview) {
      return widget.child;
    }
    final grid = sheet.grid;
    final frame = grid.frameAt(
      widget.positionMs,
      _session.player.state.duration.inMilliseconds,
    );
    if (frame == null) return widget.child;
    final width = sheet.image.width / grid.columns;
    final height = sheet.image.height / grid.rows;
    final source = Rect.fromLTWH(
      (frame % grid.columns) * width,
      (frame ~/ grid.columns) * height,
      width,
      height,
    );
    final scale = math.min(152 / width, 100 / height);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(CineRadius.radiusXS),
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: Size(width * scale, height * scale),
                    painter: _FramePainter(sheet, source),
                  ),
                ),
              ),
            ),
          ),
        ),
        widget.child,
      ],
    );
  }
}

class _FramePainter extends CustomPainter {
  const _FramePainter(this.sheet, this.source);
  final SeekSheet sheet;
  final Rect source;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      sheet.image,
      source,
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  bool shouldRepaint(_FramePainter oldDelegate) =>
      oldDelegate.sheet != sheet || oldDelegate.source != source;
}
