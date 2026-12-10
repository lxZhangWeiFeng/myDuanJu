import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../cover_loader.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import 'motion/motion_widgets.dart';

const vipGold = Color(0xFFF6C86B);
const onVipGold = Color(0xFF40300D);

enum CoverOrientation { portrait, square, landscape }

class CoverAspectCache extends ChangeNotifier {
  CoverAspectCache._();
  static final instance = CoverAspectCache._();

  final _dramas = <(String, String), (String, double)>{};
  final _sourceSamples = <String, Map<String, double>>{};
  final _sourceOrientation = <String, CoverOrientation>{};
  final _sourceChanges = ValueNotifier(0);
  bool _notifyScheduled = false;
  bool _sourceChanged = false;

  Listenable get sourceChanges => _sourceChanges;

  double? ofDrama(Drama drama) {
    final cached = _dramas[(drama.source, drama.id)];
    return cached?.$1 == drama.cover ? cached?.$2 : null;
  }

  CoverOrientation orientationOfDrama(Drama drama) {
    final ratio = ofDrama(drama);
    return ratio == null ? orientationOfSource(drama.source) : classify(ratio);
  }

  CoverOrientation orientationOfSource(String sourceId) =>
      _sourceOrientation[sourceId] ?? CoverOrientation.portrait;

  double aspectForSource(String sourceId) =>
      switch (orientationOfSource(sourceId)) {
        CoverOrientation.portrait => 2 / 3,
        CoverOrientation.square => 1.0,
        CoverOrientation.landscape => 16 / 10,
      };

  static CoverOrientation classify(double ratio) {
    if (ratio > 1.18) return CoverOrientation.landscape;
    if (ratio >= 0.85) return CoverOrientation.square;
    return CoverOrientation.portrait;
  }

  void record(Drama drama, double ratio) {
    if (drama.id.isEmpty || ofDrama(drama) == ratio) return;
    final key = (drama.source, drama.id);
    _dramas.remove(key);
    _dramas[key] = (drama.cover, ratio);
    if (_dramas.length > 1024) _dramas.remove(_dramas.keys.first);

    if (drama.source.isNotEmpty) {
      final samples = _sourceSamples.putIfAbsent(drama.source, () => {});
      if (samples.length < 32 || samples.containsKey(drama.id)) {
        samples[drama.id] = ratio;
        final values = samples.values.toList()..sort();
        final median =
            (values[(values.length - 1) ~/ 2] + values[values.length ~/ 2]) / 2;
        final next = classify(median);
        if (next != orientationOfSource(drama.source)) {
          _sourceOrientation[drama.source] = next;
          _sourceChanged = true;
        }
      }
    }

    _scheduleNotify();
  }

  void _scheduleNotify() {
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (_sourceChanged) {
        _sourceChanged = false;
        _sourceChanges.value++;
      }
      notifyListeners();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

class VipBadge extends StatelessWidget {
  const VipBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: vipGold,
      borderRadius: BorderRadius.circular(6),
    ),
    child: const Text(
      'VIP',
      style: TextStyle(
        color: onVipGold,
        fontSize: 11,
        fontWeight: FontWeight.w800,
        height: 1.2,
      ),
    ),
  );
}

class DramaCover extends StatelessWidget {
  const DramaCover({
    super.key,
    required this.drama,
    this.radius = 12,
    this.fit = BoxFit.cover,
    this.smartFill = false,
    this.details = true,
    this.rank,
    this.sourceTag,
    this.showScore = false,
    this.exploreBlur = false,
    this.fullResolution = false,
  });
  final Drama drama;
  final double radius;
  final BoxFit fit;
  final bool smartFill;
  final bool details;
  final bool exploreBlur;
  final bool showScore;
  final bool fullResolution;
  final int? rank;
  final String? sourceTag;
  static const imagesDisabled = bool.fromEnvironment('DISABLE_REMOTE_IMAGES');

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.movie_creation_outlined,
          size: 32,
          color: colors.onSurfaceVariant.withValues(alpha: 0.7),
        ),
      ),
    );
    final loadsImage = !imagesDisabled && drama.id.isNotEmpty;
    final blurred =
        CoverBlurScope.of(context)?.blurs(drama, explore: exploreBlur) ?? false;
    final image = ImageFiltered(
      enabled: blurred,
      imageFilter: ImageFilter.blur(
        sigmaX: 16,
        sigmaY: 16,
        tileMode: TileMode.clamp,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (loadsImage)
            ColoredBox(color: colors.surfaceContainerHighest)
          else
            placeholder,
          if (loadsImage)
            CoverImage(
              key: ValueKey((drama.source, drama.id, drama.cover)),
              drama: drama,
              repository: AppScope.of(context).repository,
              placeholder: placeholder,
              fit: fit,
              smartFill: smartFill,
              fullResolution: fullResolution,
            ),
        ],
      ),
    );
    final hasBadge = details && (drama.badge.isNotEmpty || drama.episodes > 0);
    final hasScore = details && showScore && drama.score.isNotEmpty;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          image,
          if (details && (hasBadge || hasScore))
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0.48, 1.0],
                    colors: [Colors.transparent, Color(0xD6000000)],
                  ),
                ),
              ),
            ),
          if (hasBadge || hasScore)
            Positioned(
              left: 8,
              right: 8,
              bottom: 7,
              child: IgnorePointer(
                child: Row(
                  children: [
                    if (hasBadge)
                      Expanded(
                        child: Text(
                          drama.badge.isNotEmpty
                              ? drama.badge
                              : tr('共 {0} 集', [drama.episodes]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            shadows: [
                              Shadow(color: Color(0x80000000), blurRadius: 4),
                            ],
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (hasScore) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          drama.score,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFFFCA4D),
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            shadows: [
                              Shadow(color: Color(0x99000000), blurRadius: 4),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          if (sourceTag case final source
              when source != null && source.isNotEmpty)
            Positioned(
              left: 8,
              right: 8,
              top: rank == null ? 8 : 32,
              child: ExcludeSemantics(
                child: IgnorePointer(
                  child: Row(
                    spacing: 4,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.secondaryContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              child: Text(
                                source,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: colors.onSecondaryContainer,
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (details && drama.vip && rank == null)
                        const VipBadge(),
                    ],
                  ),
                ),
              ),
            ),
          if (details &&
              drama.vip &&
              (sourceTag?.isNotEmpty != true || rank != null))
            Positioned(
              left: rank == null ? 8 : null,
              right: rank == null ? null : 8,
              top: 8,
              child: const VipBadge(),
            ),
          if (rank case final rank?)
            Positioned(left: 0, top: 0, child: RankBadge(rank: rank)),
        ],
      ),
    );
  }
}

class RankBadge extends StatelessWidget {
  const RankBadge({super.key, required this.rank});
  final int rank;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final top = rank <= 3;
    return Container(
      constraints: const BoxConstraints(minWidth: 28),
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: !top
            ? const Color(0x8C000000)
            : theme.brightness == Brightness.dark
            ? theme.colorScheme.inversePrimary
            : theme.colorScheme.primary,
        borderRadius: const BorderRadius.only(bottomRight: Radius.circular(10)),
      ),
      child: Text(
        '$rank',
        style: TextStyle(
          color: Colors.white,
          fontSize: top ? 15 : 13,
          fontWeight: FontWeight.w800,
          height: 1,
        ),
      ),
    );
  }
}

class CoverImage extends StatefulWidget {
  const CoverImage({
    super.key,
    required this.drama,
    required this.repository,
    required this.placeholder,
    this.fit = BoxFit.cover,
    this.retryable = true,
    this.smartFill = false,
    this.fullResolution = false,
  });
  final Drama drama;
  final AppRepository repository;
  final Widget placeholder;
  final BoxFit fit;
  final bool retryable;
  final bool smartFill;
  final bool fullResolution;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  static const _decodeWidth = 440;
  CoverRequest? _request;
  Future<CoverAsset>? _asset;
  CoverAsset? _known;
  int _revision = 0;
  bool _failed = false;
  bool _retryOnFailure = false;
  bool _retryQueued = false;
  CoverAsset? _failedAsset;
  ImageStream? _measuredStream;
  ImageStreamListener? _measuredListener;
  ImageProvider? _measuredProvider;
  double? _imageRatio;

  @override
  void initState() {
    super.initState();
    _revision = widget.repository.catalogUpdates.coverRevision(widget.drama.id);
    widget.repository.catalogUpdates.addListener(_metadataChanged);
    _load();
  }

  @override
  void didUpdateWidget(covariant CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.smartFill != widget.smartFill ||
        oldWidget.fullResolution != widget.fullResolution) {
      _clearMeasure();
    }
    if (oldWidget.repository != widget.repository) {
      oldWidget.repository.catalogUpdates.removeListener(_metadataChanged);
      widget.repository.catalogUpdates.addListener(_metadataChanged);
    }
    if (oldWidget.repository != widget.repository ||
        oldWidget.drama.source != widget.drama.source ||
        oldWidget.drama.id != widget.drama.id) {
      _clearMeasure();
      _failed = _retryOnFailure = false;
      _failedAsset = null;
      _revision = widget.repository.catalogUpdates.coverRevision(
        widget.drama.id,
      );
      _load();
    }
  }

  @override
  void dispose() {
    _clearMeasure();
    _request?.cancel();
    widget.repository.catalogUpdates.removeListener(_metadataChanged);
    super.dispose();
  }

  void _stopMeasuring() {
    final stream = _measuredStream;
    final listener = _measuredListener;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
    _measuredStream = null;
    _measuredListener = null;
  }

  void _clearMeasure() {
    _stopMeasuring();
    _measuredProvider = null;
    _imageRatio = null;
  }

  void _measureProvider(ImageProvider provider) {
    if (_measuredProvider == provider) return;
    _stopMeasuring();
    _measuredProvider = provider;
    final drama = widget.drama;
    _imageRatio = CoverAspectCache.instance.ofDrama(drama);
    final stream = provider.resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener(
      (info, synchronous) {
        final ratio = info.image.width / info.image.height;
        info.dispose();
        if (!identical(_measuredStream, stream)) return;
        _stopMeasuring();
        CoverAspectCache.instance.record(drama, ratio);
        if (synchronous) {
          _imageRatio = ratio;
        } else if (mounted && _imageRatio != ratio) {
          setState(() => _imageRatio = ratio);
        }
      },
      onError: (_, _) {
        if (identical(_measuredStream, stream)) _stopMeasuring();
      },
    );
    _measuredStream = stream;
    _measuredListener = listener;
    stream.addListener(listener);
  }

  void _load() {
    _request?.cancel();
    _request = null;
    _known = widget.repository.cachedCover(widget.drama);
    _asset = CoverLoader.cached(widget.repository, widget.drama);
    if (_asset != null) return;
    final request = _request = CoverLoader.request(
      widget.repository,
      widget.drama,
    );
    _asset = request.asset;
  }

  void _metadataChanged() {
    final revision = widget.repository.catalogUpdates.coverRevision(
      widget.drama.id,
    );
    if (revision == _revision) return;
    _revision = revision;
    _retryOnFailure = true;
    if (_failed) _queueRetry();
  }

  void _queueRetry() {
    if (_retryQueued || !_retryOnFailure) return;
    _retryQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _retryQueued = false;
      if (!mounted || !_retryOnFailure) return;
      _retryOnFailure = false;
      _retry(_failedAsset);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _retry(CoverAsset? asset) async {
    if (asset != null) await _imageProvider(asset).evict();
    if (!mounted) return;
    _clearMeasure();
    _request?.cancel();
    setState(() {
      _request = null;
      _known = null;
      _failed = _retryOnFailure = false;
      _failedAsset = null;
      _asset = widget.repository.cover(
        widget.repository.catalogUpdates.current(widget.drama),
        force: true,
      );
    });
  }

  Widget _failure(CoverAsset? asset) {
    _failed = true;
    _failedAsset = asset;
    if (_retryOnFailure) _queueRetry();
    if (!widget.retryable) return widget.placeholder;
    return Center(
      child: IconButton(
        tooltip: tr('重试海报'),
        onPressed: () => _retry(asset),
        icon: Icon(
          Icons.refresh_rounded,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<CoverAsset>(
    future: _asset,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        final known = _known;
        return known == null ? widget.placeholder : _image(known);
      }
      if (snapshot.hasError || !snapshot.hasData) return _failure(null);
      return _image(snapshot.data!);
    },
  );

  ImageProvider _imageProvider(CoverAsset asset) {
    final ImageProvider<Object> provider = switch (asset.bytes) {
      final bytes? => MemoryImage(bytes),
      null => FileImage(File(asset.path!)),
    };
    return widget.fullResolution
        ? provider
        : ResizeImage.resizeIfNeeded(_decodeWidth, null, provider);
  }

  Widget _image(CoverAsset asset) {
    final provider = _imageProvider(asset);
    if (widget.smartFill || widget.fullResolution) _measureProvider(provider);
    Widget foreground(BoxFit fit) => Image(
      image: provider,
      fit: fit,
      excludeFromSemantics: true,
      frameBuilder: fadeInFrameBuilder,
      errorBuilder: (_, _, _) => _failure(asset),
    );
    if (!widget.smartFill) return foreground(widget.fit);

    return LayoutBuilder(
      builder: (context, constraints) {
        final ratio = _imageRatio;
        final size = constraints.biggest;
        if (ratio == null || !size.isFinite || size.isEmpty) {
          return foreground(widget.fit);
        }

        final scale = ratio / size.aspectRatio;
        if (widget.fit == BoxFit.contain
            ? (scale - 1).abs() < .02
            : scale >= .78 && scale <= 1.28) {
          return foreground(widget.fit);
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            ClipRect(
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(
                  sigmaX: 18,
                  sigmaY: 18,
                  tileMode: TileMode.clamp,
                ),
                child: Image(
                  image: provider,
                  fit: BoxFit.cover,
                  color: const Color(0x48000000),
                  colorBlendMode: BlendMode.darken,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ),
            foreground(BoxFit.contain),
          ],
        );
      },
    );
  }
}
