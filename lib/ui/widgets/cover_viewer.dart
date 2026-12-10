import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import 'cover_image.dart';
import 'focus_ring.dart';

Future<void> showCoverViewer(
  BuildContext context,
  Drama drama, {
  String? heroTag,
}) {
  final duration = Motion.of(context, const Duration(milliseconds: 220));
  return Navigator.of(context, rootNavigator: true).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      fullscreenDialog: true,
      transitionDuration: duration,
      reverseTransitionDuration: duration,
      pageBuilder: (_, _, _) => _CoverViewer(
        drama: drama,
        heroTag: duration == Duration.zero ? null : heroTag,
      ),
      transitionsBuilder: (_, animation, _, child) => FadeTransition(
        opacity: animation.drive(CurveTween(curve: Curves.easeOutCubic)),
        child: child,
      ),
    ),
  );
}

class _CoverViewer extends StatefulWidget {
  const _CoverViewer({required this.drama, this.heroTag});
  final Drama drama;
  final String? heroTag;

  @override
  State<_CoverViewer> createState() => _CoverViewerState();
}

class _CoverViewerState extends State<_CoverViewer>
    with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  final _drag = ValueNotifier(0.0);
  final _pointers = <int>{};
  late final _motion = AnimationController(vsync: this)..addListener(_tick);
  Matrix4Tween? _zoomTween;
  Tween<double>? _dragTween;
  Offset _doubleTapPosition = Offset.zero;
  Offset? _pointerOrigin;
  Offset? _swipeOrigin;
  bool _swiping = false;

  double get _scale => _transform.value.getMaxScaleOnAxis();

  @override
  void dispose() {
    _motion.dispose();
    _transform.dispose();
    _drag.dispose();
    super.dispose();
  }

  void _close() {
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop();
  }

  void _tick() {
    final progress = Curves.easeOutCubic.transform(_motion.value);
    if (_zoomTween case final tween?) {
      _transform.value = tween.transform(progress);
    }
    if (_dragTween case final tween?) _drag.value = tween.transform(progress);
  }

  void _animate({Matrix4? zoom}) {
    final duration = Motion.of(context, const Duration(milliseconds: 220));
    _motion.stop();
    if (duration == Duration.zero) {
      if (zoom != null) _transform.value = zoom;
      _drag.value = 0;
      return;
    }
    _zoomTween = zoom == null
        ? null
        : Matrix4Tween(begin: _transform.value, end: zoom);
    _dragTween = _drag.value == 0 ? null : Tween(begin: _drag.value, end: 0.0);
    _motion
      ..duration = duration
      ..forward(from: 0);
  }

  void _doubleTap() {
    if (_scale > 1.05) {
      _animate(zoom: Matrix4.identity());
      return;
    }
    const zoom = 2.5;
    final focalPoint = _transform.toScene(_doubleTapPosition);
    final translation = _doubleTapPosition - focalPoint * zoom;
    _animate(
      zoom: Matrix4.diagonal3Values(zoom, zoom, zoom)
        ..setTranslationRaw(translation.dx, translation.dy, 0),
    );
  }

  void _pointerDown(PointerDownEvent event) {
    _pointerOrigin = _pointers.isEmpty ? event.localPosition : null;
    _pointers.add(event.pointer);
  }

  void _pointerUp(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.isEmpty) _pointerOrigin = null;
  }

  void _interactionStart(ScaleStartDetails details) {
    _motion.stop();
    _drag.value = 0;
    _swiping = false;
    _swipeOrigin = _scale <= 1.02 && details.pointerCount == 1
        ? _pointerOrigin
        : null;
  }

  void _interactionUpdate(ScaleUpdateDetails details) {
    final origin = _swipeOrigin;
    if (origin == null) return;
    if (details.pointerCount != 1 || details.scale != 1 || _scale > 1.02) {
      _swipeOrigin = null;
      _drag.value = 0;
      return;
    }
    final delta = details.localFocalPoint - origin;
    if (!_swiping) {
      if (delta.distance < 6) return;
      if (delta.dy.abs() <= delta.dx.abs()) {
        _swipeOrigin = null;
        return;
      }
      _swiping = true;
    }
    _drag.value = delta.dy;
  }

  void _interactionEnd(ScaleEndDetails details) {
    final drag = _drag.value;
    final speed = details.velocity.pixelsPerSecond;
    final fling =
        speed.dy.abs() > 600 &&
        speed.dy.abs() > speed.dx.abs() &&
        speed.dy.sign == drag.sign;
    if (_swipeOrigin != null &&
        details.pointerCount == 0 &&
        (drag.abs() > 90 || fling)) {
      _close();
    } else if (drag != 0) {
      _animate();
    }
    _swipeOrigin = null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppTheme.systemBars(Brightness.dark),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(
            LogicalKeyboardKey.escape,
            includeRepeats: false,
          ): _close,
        },
        child: Material(
          type: MaterialType.transparency,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ValueListenableBuilder(
                valueListenable: _drag,
                builder: (context, drag, _) => ColoredBox(
                  color: Colors.black.withValues(
                    alpha: .92 * (1 - drag.abs() / 320).clamp(0.0, 1.0),
                  ),
                ),
              ),
              Listener(
                onPointerDown: _pointerDown,
                onPointerUp: _pointerUp,
                onPointerCancel: (event) {
                  _swipeOrigin = null;
                  _pointerUp(event);
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: _close,
                  onDoubleTapDown: (details) =>
                      _doubleTapPosition = details.localPosition,
                  onDoubleTap: _doubleTap,
                  child: SizedBox.expand(
                    child: InteractiveViewer(
                      transformationController: _transform,
                      clipBehavior: Clip.none,
                      minScale: 1,
                      maxScale: 5,
                      panEnabled: true,
                      scaleEnabled: true,
                      onInteractionStart: _interactionStart,
                      onInteractionUpdate: _interactionUpdate,
                      onInteractionEnd: _interactionEnd,
                      child: Center(
                        child: ValueListenableBuilder(
                          valueListenable: _drag,
                          builder: (context, drag, child) =>
                              Transform.translate(
                                offset: Offset(0, drag),
                                child: child,
                              ),
                          child: _image(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SafeArea(
                bottom: false,
                minimum: const EdgeInsets.all(8),
                child: Align(
                  alignment: Alignment.topRight,
                  child: FocusRing(
                    radius: 24,
                    child: IconButton.filled(
                      autofocus: true,
                      tooltip: tr('关闭封面预览'),
                      onPressed: _close,
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(48),
                        visualDensity: VisualDensity.standard,
                        backgroundColor:
                            (dark
                                    ? colors.surfaceContainerHigh
                                    : colors.inverseSurface)
                                .withValues(alpha: .8),
                        foregroundColor: dark
                            ? colors.onSurface
                            : colors.onInverseSurface,
                      ),
                      icon: const Icon(Icons.close_rounded),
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

  Widget _image() => ListenableBuilder(
    listenable: CoverAspectCache.instance,
    builder: (context, _) {
      final drama = widget.drama;
      final cache = CoverAspectCache.instance;
      final cover = DramaCover(
        drama: drama,
        radius: 0,
        fit: BoxFit.contain,
        details: false,
        fullResolution: true,
      );
      return AspectRatio(
        aspectRatio:
            cache.ofDrama(drama) ?? cache.aspectForSource(drama.source),
        child: Semantics(
          image: true,
          label: drama.title,
          child: switch (widget.heroTag) {
            final tag? => Hero(tag: tag, child: cover),
            null => cover,
          },
        ),
      );
    },
  );
}
