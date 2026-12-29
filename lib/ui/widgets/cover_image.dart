import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../cover_loader.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../theme/app_design.dart';
import 'motion/motion_widgets.dart';

enum CoverOrientation { portrait, square, landscape }

class CoverAspectCache extends ChangeNotifier {
  CoverAspectCache._();
  static final instance = CoverAspectCache._();

  final _dramas =
      <(String, String), ({String cover, Object? revision, double ratio})>{};
  final _sourceSamples = <String, Map<String, double>>{};
  final _sourceOrientation = <String, CoverOrientation>{};
  final _sourceChanges = ValueNotifier(0);
  bool _notifyScheduled = false;
  bool _sourceChanged = false;

  Listenable get sourceChanges => _sourceChanges;

  double? ofDrama(Drama drama) {
    final cached = _dramas[(drama.source, drama.id)];
    return cached?.cover == drama.cover ? cached?.ratio : null;
  }

  bool _hasMeasured(Drama drama, Object? revision) {
    final cached = _dramas[(drama.source, drama.id)];
    return revision != null &&
        cached?.cover == drama.cover &&
        identical(cached?.revision, revision);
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

  void record(Drama drama, double ratio, {Object? revision}) {
    if (drama.id.isEmpty) return;
    final unchanged = ofDrama(drama) == ratio;
    if (unchanged && _hasMeasured(drama, revision)) return;
    final key = (drama.source, drama.id);
    _dramas.remove(key);
    _dramas[key] = (cover: drama.cover, revision: revision, ratio: ratio);
    if (_dramas.length > 1024) _dramas.remove(_dramas.keys.first);
    if (unchanged) return;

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

class CoverAspectBuilder extends StatefulWidget {
  const CoverAspectBuilder({
    super.key,
    required this.drama,
    required this.builder,
  });

  final Drama drama;
  final Widget Function(BuildContext context, double ratio) builder;

  @override
  State<CoverAspectBuilder> createState() => _CoverAspectBuilderState();
}

class _CoverAspectBuilderState extends State<CoverAspectBuilder> {
  final _cache = CoverAspectCache.instance;
  late double _ratio = _currentRatio;

  double get _currentRatio =>
      _cache.ofDrama(widget.drama) ??
      _cache.aspectForSource(widget.drama.source);

  @override
  void initState() {
    super.initState();
    _cache.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant CoverAspectBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    _ratio = _currentRatio;
  }

  void _changed() {
    final ratio = _currentRatio;
    if (_ratio != ratio) setState(() => _ratio = ratio);
  }

  @override
  void dispose() {
    _cache.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _ratio);
}

class VipBadge extends StatelessWidget {
  const VipBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: design.vipGold,
        borderRadius: BorderRadius.circular(CineRadius.radiusXS),
      ),
      child: Text(
        'VIP',
        style: design.micro.copyWith(
          color: design.onVipGold,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class DramaCover extends StatelessWidget {
  const DramaCover({
    super.key,
    required this.drama,
    this.radius = CineRadius.radiusControl,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.measureAspect = false,
    this.smartFill = false,
    this.details = true,
    this.rank,
    this.sourceTag,
    this.showScore = false,
    this.exploreBlur = false,
    this.fullResolution = false,
    this.adaptiveDecode = false,
  });
  final Drama drama;
  final double radius;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final bool measureAspect;
  final bool smartFill;
  final bool details;
  final bool exploreBlur;
  final bool showScore;
  final bool fullResolution;
  final bool adaptiveDecode;
  final int? rank;
  final String? sourceTag;
  static const imagesDisabled = bool.fromEnvironment('DISABLE_REMOTE_IMAGES');

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final design = AppDesign.of(context);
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
    final image = Stack(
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
            alignment: alignment,
            measureAspect: measureAspect,
            smartFill: smartFill && !blurred,
            blurred: blurred,
            fullResolution: fullResolution,
            adaptiveDecode: adaptiveDecode,
          ),
      ],
    );
    final hasBadge = details && (drama.badge.isNotEmpty || drama.episodes > 0);
    final hasScore = details && showScore && drama.score.isNotEmpty;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          _blurredCover(image, enabled: blurred),
          if (details && (hasBadge || hasScore))
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.48, 1.0],
                    colors: [Colors.transparent, design.scrimBottom],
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
                          style: design.meta.copyWith(
                            color: design.rankGold,
                            fontWeight: FontWeight.w800,
                            shadows: const [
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
                              borderRadius: BorderRadius.circular(
                                CineRadius.radiusBadge,
                              ),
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
        borderRadius: const BorderRadius.only(
          bottomRight: Radius.circular(CineRadius.radiusSM),
        ),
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

Widget _blurredCover(Widget child, {bool enabled = true}) => RepaintBoundary(
  child: ImageFiltered(
    enabled: enabled,
    imageFilter: ImageFilter.blur(
      sigmaX: 10,
      sigmaY: 10,
      tileMode: TileMode.clamp,
    ),
    child: child,
  ),
);

class CoverImage extends StatefulWidget {
  const CoverImage({
    super.key,
    required this.drama,
    required this.repository,
    required this.placeholder,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.measureAspect = false,
    this.retryable = true,
    this.blurred = false,
    this.smartFill = false,
    this.fullResolution = false,
    this.adaptiveDecode = false,
  });
  final Drama drama;
  final AppRepository repository;
  final Widget placeholder;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final bool measureAspect;
  final bool retryable;
  final bool blurred;
  final bool smartFill;
  final bool fullResolution;
  final bool adaptiveDecode;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverFileImage extends FileImage {
  const _CoverFileImage(super.file, this.revision);

  final Object? revision;

  @override
  bool operator ==(Object other) =>
      other is _CoverFileImage &&
      identical(revision, other.revision) &&
      super == other;

  @override
  int get hashCode => Object.hash(super.hashCode, revision);
}

const _maxDecodeSide = 1440;
const _maxSmartCrop = 1.28;

typedef _CoverCropKey = ({Object source, int width, int height});

class _CroppedCoverImage extends ImageProvider<_CoverCropKey> {
  const _CroppedCoverImage(this.source, this.width, this.height);

  final ImageProvider<Object> source;
  final int width;
  final int height;

  @override
  Future<_CoverCropKey> obtainKey(ImageConfiguration configuration) => source
      .obtainKey(configuration)
      .then((key) => (source: key, width: width, height: height));

  TargetImageSize _targetSize(int imageWidth, int imageHeight) {
    if (imageWidth <= 0 || imageHeight <= 0) return const TargetImageSize();
    final coverScale = math.max(width / imageWidth, height / imageHeight);
    final scale = math.min(
      coverScale,
      _maxDecodeSide / math.max(imageWidth, imageHeight),
    );
    return TargetImageSize(
      width: (imageWidth * scale).ceil().clamp(
        1,
        math.min(imageWidth, _maxDecodeSide),
      ),
      height: (imageHeight * scale).ceil().clamp(
        1,
        math.min(imageHeight, _maxDecodeSide),
      ),
    );
  }

  @override
  ImageStreamCompleter loadImage(
    _CoverCropKey key,
    ImageDecoderCallback decode,
  ) {
    final stream = source.loadImage(
      key.source,
      (buffer, {getTargetSize}) => decode(buffer, getTargetSize: _targetSize),
    );
    stream.addEphemeralErrorListener((_, _) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });
    return stream;
  }

  @override
  bool operator ==(Object other) =>
      other is _CroppedCoverImage &&
      source == other.source &&
      width == other.width &&
      height == other.height;

  @override
  int get hashCode => Object.hash(source, width, height);
}

class _CoverImageState extends State<CoverImage> {
  static const _decodeWidth = 440;
  static const _decodeStep = 96;
  CoverRequest? _request;
  Future<CoverAsset>? _asset;
  CoverAsset? _known;
  int _revision = 0;
  bool _failed = false;
  bool _loaded = false;
  bool _retryOnFailure = false;
  bool _retryQueued = false;
  ImageProvider? _failedImage;
  ImageStream? _measuredStream;
  ImageStreamListener? _measuredListener;
  ImageProvider? _measuredProvider;
  double? _imageRatio;

  @override
  void initState() {
    super.initState();
    _revision = widget.repository.catalogUpdates.coverRevision(widget.drama.id);
    widget.repository.catalogUpdates.addDramaListener(
      widget.drama.id,
      _metadataChanged,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _load();
  }

  @override
  void didUpdateWidget(covariant CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blurred != widget.blurred ||
        oldWidget.smartFill != widget.smartFill ||
        oldWidget.measureAspect != widget.measureAspect ||
        oldWidget.fullResolution != widget.fullResolution ||
        oldWidget.adaptiveDecode != widget.adaptiveDecode) {
      _clearMeasure();
    }
    if (oldWidget.repository != widget.repository ||
        oldWidget.drama.id != widget.drama.id) {
      oldWidget.repository.catalogUpdates.removeDramaListener(
        oldWidget.drama.id,
        _metadataChanged,
      );
      widget.repository.catalogUpdates.addDramaListener(
        widget.drama.id,
        _metadataChanged,
      );
    }
    if (oldWidget.repository != widget.repository ||
        oldWidget.drama.source != widget.drama.source ||
        oldWidget.drama.id != widget.drama.id ||
        oldWidget.drama.cover != widget.drama.cover) {
      _clearMeasure();
      _failed = _retryOnFailure = false;
      _failedImage = null;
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
    widget.repository.catalogUpdates.removeDramaListener(
      widget.drama.id,
      _metadataChanged,
    );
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

  void _measureProvider(ImageProvider provider, CoverAsset asset) {
    if (widget.blurred || _measuredProvider == provider) return;
    _stopMeasuring();
    _measuredProvider = provider;
    final drama = widget.drama;
    final cache = CoverAspectCache.instance;
    _imageRatio = cache.ofDrama(drama);
    if (widget.adaptiveDecode &&
        !widget.fullResolution &&
        cache._hasMeasured(drama, asset.revision)) {
      return;
    }
    final stream = provider.resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener(
      (info, synchronous) {
        final ratio = info.image.width / info.image.height;
        info.dispose();
        if (!identical(_measuredStream, stream)) return;
        _stopMeasuring();
        if (!widget.blurred) {
          cache.record(drama, ratio, revision: asset.revision);
        }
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
      defer: Scrollable.recommendDeferredLoadingForContext(context),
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
      _retry(_failedImage);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _retry(ImageProvider? image) async {
    if (image != null) await image.evict();
    if (!mounted) return;
    _clearMeasure();
    _request?.cancel();
    setState(() {
      _request = null;
      _known = null;
      _failed = _retryOnFailure = false;
      _failedImage = null;
      _asset = widget.repository.cover(
        widget.repository.catalogUpdates.current(widget.drama),
        force: true,
      );
    });
  }

  Widget _failure(ImageProvider? image) {
    _failed = true;
    _failedImage = image;
    if (_retryOnFailure) _queueRetry();
    if (!widget.retryable) return widget.placeholder;
    return Center(
      child: IconButton(
        tooltip: tr('重试海报'),
        onPressed: () => _retry(image),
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

  static int _decodeSide(double pixels) {
    final target = math.min(pixels, _maxDecodeSide);
    return ((target / _decodeStep).ceil() * _decodeStep).clamp(
      _decodeStep,
      _maxDecodeSide,
    );
  }

  ImageProvider<Object> _source(CoverAsset asset) => switch (asset.bytes) {
    final bytes? => MemoryImage(bytes),
    null => _CoverFileImage(File(asset.path!), asset.revision),
  };

  ImageProvider _imageProvider(CoverAsset asset, {Size? pixels}) {
    final provider = _source(asset);
    if (widget.blurred) return ResizeImage(provider, width: 64);
    if (widget.fullResolution) return provider;
    if (pixels == null || !pixels.isFinite || pixels.isEmpty) {
      return ResizeImage(provider, width: _decodeWidth);
    }
    final width = _decodeSide(pixels.width);
    final height = _decodeSide(pixels.height);
    if (widget.fit == BoxFit.cover) {
      return _CroppedCoverImage(provider, width, height);
    }
    return ResizeImage(
      provider,
      width: width,
      height: height,
      policy: ResizeImagePolicy.fit,
    );
  }

  Widget _image(CoverAsset asset) {
    if (!widget.smartFill && !widget.adaptiveDecode) {
      return _renderImage(asset, _imageProvider(asset), Size.zero);
    }
    final dpr = widget.adaptiveDecode
        ? MediaQuery.devicePixelRatioOf(context)
        : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final provider = _imageProvider(
          asset,
          pixels: dpr == null ? null : size * dpr,
        );
        return _renderImage(asset, provider, size);
      },
    );
  }

  Widget _renderImage(CoverAsset asset, ImageProvider provider, Size size) {
    if (!widget.blurred &&
        (widget.measureAspect || widget.smartFill || widget.fullResolution)) {
      _measureProvider(provider, asset);
    }
    Widget foreground(BoxFit fit) => Image(
      image: provider,
      fit: fit,
      alignment: widget.alignment,
      excludeFromSemantics: true,
      frameBuilder: fadeInFrameBuilder,
      errorBuilder: (_, _, _) => _failure(provider),
    );
    final ratio = _imageRatio;
    if (!widget.smartFill || ratio == null || !size.isFinite || size.isEmpty) {
      return foreground(widget.fit);
    }

    final scale = ratio / size.aspectRatio;
    if (widget.fit == BoxFit.contain
        ? (scale - 1).abs() < .02
        : scale >= 1 / _maxSmartCrop && scale <= _maxSmartCrop) {
      return foreground(widget.fit);
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: _blurredCover(
            Image(
              image: ResizeImage(_source(asset), width: 64),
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
  }
}
