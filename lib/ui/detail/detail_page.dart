import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_details.dart';
import '../../local_profiles.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../../source_account.dart';
import '../android/pages/android_detail_page.dart';
import '../app_scope.dart';
import '../downloads/download_picker_page.dart';
import '../player/docked_playback_bar.dart';
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../player/playback_sheets.dart';
import '../search/search_page.dart';
import '../settings/source_account_view.dart';
import '../shell/app_shell.dart';
import '../theme/android_design.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/copy_feedback.dart';
import '../widgets/cover_image.dart';
import '../widgets/cover_viewer.dart';
import '../widgets/focus_ring.dart';
import '../widgets/follow_button.dart';
import '../theme/motion.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/pull_refresh.dart';
import '../widgets/status_view.dart';
import '../widgets/translated_text.dart';
import 'detail_copy_dialog.dart';
import 'detail_landscape_hero.dart';
import 'episode_group_strip.dart';
import 'season_strip.dart';
import 'television_detail.dart';

class _Metrics {
  const _Metrics({
    required this.cover,
    required this.coverRadius,
    required this.title,
    required this.meta,
    required this.tag,
    required this.note,
    required this.body,
    required this.bodyHeight,
    required this.button,
    required this.buttonText,
    required this.buttonIcon,
    required this.section,
    required this.summary,
    required this.chip,
    required this.chipRadius,
    required this.chipText,
    required this.chipPadding,
    required this.cell,
    required this.cellRadius,
    required this.cellText,
    required this.cellGap,
    this.columns = 0,
    this.cellWidth = 0,
    this.follow = 40,
  });
  final Size cover;
  final double coverRadius;
  final double title;
  final double meta;
  final double tag;
  final double note;
  final double body;
  final double bodyHeight;
  final double button;
  final double buttonText;
  final double buttonIcon;
  final double section;
  final double summary;
  final double chip;
  final double chipRadius;
  final double chipText;
  final double chipPadding;
  final double cell;
  final double cellRadius;
  final double cellText;
  final double cellGap;
  final int columns;
  final double cellWidth;
  final double follow;

  int columnsFor(double width) => columns > 0
      ? columns
      : math.max(4, ((width + cellGap) / (cellWidth + cellGap)).floor());
}

const _phone = _Metrics(
  cover: Size(120, 180),
  coverRadius: 12,
  title: 22,
  meta: 13,
  tag: 12,
  note: 12,
  body: 14,
  bodyHeight: 1.6,
  button: 52,
  buttonText: 16,
  buttonIcon: 24,
  section: 17,
  summary: 13,
  chip: 36,
  chipRadius: 10,
  chipText: 13,
  chipPadding: 14,
  cell: 54,
  cellRadius: 12,
  cellText: 16,
  cellGap: 10,
  columns: 5,
);

const _desktop = _Metrics(
  cover: Size(160, 240),
  coverRadius: 14,
  title: 28,
  meta: 14,
  tag: 12,
  note: 13,
  body: 14,
  bodyHeight: 1.7,
  button: 48,
  buttonText: 15,
  buttonIcon: 22,
  section: 18,
  summary: 13,
  chip: 32,
  chipRadius: 8,
  chipText: 13,
  chipPadding: 14,
  cell: 52,
  cellRadius: 12,
  cellText: 16,
  cellGap: 10,
  cellWidth: 72,
);

const _pad = _Metrics(
  cover: Size(150, 225),
  coverRadius: 14,
  title: 24,
  meta: 14,
  tag: 13,
  note: 13,
  body: 15,
  bodyHeight: 1.6,
  button: 56,
  buttonText: 16,
  buttonIcon: 24,
  section: 18,
  summary: 13,
  chip: 40,
  chipRadius: 10,
  chipText: 14,
  chipPadding: 16,
  cell: 56,
  cellRadius: 12,
  cellText: 17,
  cellGap: 12,
  cellWidth: 76,
  follow: 44,
);

class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.store,
    required this.drama,
    this.autoplay = false,
    this.resumeFrom,
  });
  final LocalStore store;
  final Drama drama;
  final bool autoplay;
  final ({int episode, double position})? resumeFrom;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  DramaDetails? _details;
  PlaybackHandle? _handle;
  String? _preopenedDrama;
  Timer? _preopenTimer;
  bool _watching = false;
  bool _confirmingVip = false;
  var _currentEpisode = GlobalKey();
  String _keyedDrama = '';
  bool _expanded = false;
  final _played = <Object>{};
  PageController? _groupPager;
  (String, bool)? _groupPagerKey;
  int? _groupTarget;
  bool _groupDragging = false;
  final _phoneScroll = ScrollController();
  final _phoneBarTitle = ValueNotifier(false);
  bool _reverseEpisodes = false;
  final _televisionDetail = GlobalKey<TelevisionDetailState>();
  bool _entered = false;
  PlaybackHandle? _watched;
  late final bool _direct =
      !AppScope.of(context).television &&
      widget.store.playbackPreferences.directPlay;
  late bool _autoplayPending = widget.autoplay || _direct;
  late bool _curtain = widget.autoplay || _direct;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _details ??= DramaDetails(
      AppScope.of(context).repository,
      widget.store,
      widget.drama,
    )..addListener(_detailsChanged);
  }

  @override
  void initState() {
    super.initState();
    _phoneScroll.addListener(_onPhoneScroll);
  }

  void _onPhoneScroll() {
    if (!_phoneScroll.hasClients) return;
    final show = _phoneScroll.offset > 110;
    if (show != _phoneBarTitle.value) _phoneBarTitle.value = show;
  }

  @override
  void dispose() {
    _cancelPreopen();
    _handle?.dispose();
    _details?.dispose();
    _groupPager?.dispose();
    _phoneScroll
      ..removeListener(_onPhoneScroll)
      ..dispose();
    _phoneBarTitle.dispose();
    super.dispose();
  }

  bool get _canDownload =>
      AppScope.of(context).repository.supportsDownloads &&
      widget.store.canDownload;

  bool get _ready => !_details!.loading && _details!.episodes.isNotEmpty;

  Future<void> _refresh() async {
    final details = _details!;
    await details.load(force: true);
    if (!mounted || details.error == null || details.episodes.isEmpty) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(details.error!)));
  }

  double _startAt(int index, {required bool resume}) {
    final watch = _details!.watch;
    return resume &&
            watch?.episode == _details!.episodes[index].number &&
            !watch!.finished
        ? watch.position
        : 0.0;
  }

  DramaDetail get _detail {
    final details = _details!;
    return DramaDetail(
      details.drama,
      details.episodes,
      warning: details.warning,
      seasons: details.seasons,
    );
  }

  PlaybackHandle _open(
    int index, {
    required double position,
    bool autoplay = true,
  }) => PlaybackHandle(
    repository: AppScope.of(context).repository,
    store: widget.store,
    detail: _detail,
    index: index,
    position: position,
    autoplay: autoplay,
    preopen: widget.store.playbackPreferences.preopens(
      television: AppScope.of(context).television,
    ),
    television: AppScope.of(context).television,
  );

  void _detailsChanged() {
    final seasons = _details!.seasons;
    _handle?.session.syncSeasons(seasons);
    _watched?.session.syncSeasons(seasons);
    _preopen();
    unawaited(_autoplay());
  }

  Future<void> _autoplay() async {
    final details = _details!;
    if (!_autoplayPending || !mounted || details.loading) return;
    _autoplayPending = false;
    if (_ready && details.allowed) {
      if (_direct) await _awaitVideoSize();
      if (!mounted) return;
      final from = widget.resumeFrom;
      final index = from == null
          ? details.resumeIndex
          : alignedEpisodeIndex(details.episodes, from.episode);
      if (from != null && details.episodes[index].number != from.episode) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              tr('目标站源没有第 {0} 集，已切到第 {1} 集', [
                from.episode,
                details.episodes[index].number,
              ]),
            ),
          ),
        );
      }
      final watched = await _play(
        index,
        resume: true,
        positionOverride: from?.position,
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (_direct && watched) {
        Navigator.pop(context);
        return;
      }
    }
    if (_curtain) {
      setState(() => _curtain = false);
    } else if (AppScope.of(context).television &&
        details.currentIndex == null) {
      _televisionDetail.currentState?.focusPlay();
    }
  }

  Future<void> _awaitVideoSize() async {
    final session = _handle?.session;
    if (session == null) return;
    final known = Completer<void>();
    void check() {
      if ((session.aspectKnown || session.audio || session.error != null) &&
          !known.isCompleted) {
        known.complete();
      }
    }

    session.addListener(check);
    check();
    try {
      await known.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    } finally {
      session.removeListener(check);
    }
  }

  void _revealDetails() {
    if (!mounted || !_curtain || _direct) return;
    _entered = true;
    setState(() => _curtain = false);
  }

  void _cancelPreopen() {
    _preopenTimer?.cancel();
    _preopenTimer = null;
  }

  void _preopen() {
    _cancelPreopen();
    final details = _details!;
    if (_handle != null ||
        _watching ||
        !mounted ||
        !_ready ||
        !details.allowed ||
        _preopenedDrama == details.drama.id ||
        (AppScope.of(context).backgroundPlayback?.matchesDrama(
              details.drama.id,
              episodeCount: details.episodes.length,
            ) ??
            false)) {
      return;
    }
    final dramaId = details.drama.id;
    _preopenTimer = Timer(const Duration(milliseconds: 350), () {
      _preopenTimer = null;
      if (_handle != null ||
          _watching ||
          !mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          !_ready ||
          !details.allowed ||
          details.drama.id != dramaId ||
          _preopenedDrama == dramaId ||
          (AppScope.of(context).backgroundPlayback?.matchesDrama(
                dramaId,
                episodeCount: details.episodes.length,
              ) ??
              false)) {
        return;
      }
      _preopenedDrama = dramaId;
      final index = details.resumeIndex;
      _handle = _open(
        index,
        position: _startAt(index, resume: true),
        autoplay: false,
      );
    });
  }

  Future<bool> _confirmVip() async {
    _confirmingVip = true;
    try {
      return await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(tr('这是一集 VIP 内容')),
              content: Text(tr('站源可能只提供试看或限制播放。')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(tr('取消')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(tr('尝试播放')),
                ),
              ],
            ),
          ) ==
          true;
    } finally {
      _confirmingVip = false;
    }
  }

  Future<bool> _play(
    int index, {
    bool resume = false,
    double? positionOverride,
  }) async {
    _cancelPreopen();
    if (_watching || _confirmingVip) return false;
    final details = _details!;
    final episode = details.episodes[index];
    if (episode.vip &&
        SourceSite.byId(details.drama.source).vipPrompt &&
        !await _confirmVip()) {
      return false;
    }
    if (!mounted || !details.allowed) return false;
    final position = positionOverride ?? _startAt(index, resume: resume);
    final background = AppScope.of(context).backgroundPlayback;
    final docked = background?.takeMatching(
      details.drama.id,
      episodeCount: details.episodes.length,
      index: index,
      episodeNumber: episode.number,
    );
    final PlaybackHandle handle;
    if (docked != null) {
      _handle?.dispose();
      _handle = null;
      handle = docked;
      handle.session.syncSeasons(details.seasons);
      if (index != handle.session.index ||
          !resume ||
          positionOverride != null) {
        handle.session.start(index, position: position);
      } else if (handle.session.paused) {
        handle.session.setPlaying(true);
      }
    } else {
      background?.stop();
      handle = _handle ?? _open(index, position: position);
      _handle = null;
      handle.session.syncSeasons(details.seasons);
      handle.session.start(index, position: position);
    }
    _preopenedDrama = details.drama.id;
    _watching = true;
    _watched = handle;
    final route = MaterialPageRoute<void>(
      builder: (_) => PlaybackPage(store: widget.store, handle: handle),
    );
    final navigator = Navigator.of(context, rootNavigator: true);
    final revealOnBack = _curtain && !_direct;
    void revealDuringGesture() {
      if (navigator.userGestureInProgress && route.isCurrent) _revealDetails();
    }

    if (revealOnBack) {
      navigator.userGestureInProgressNotifier.addListener(revealDuringGesture);
    }
    try {
      await navigator.push(route);
    } finally {
      if (revealOnBack) {
        navigator.userGestureInProgressNotifier.removeListener(
          revealDuringGesture,
        );
      }
      _watching = false;
      _watched = null;
      _preopenedDrama = null;
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return true;
    _revealDetails();
    if (_curtain) return true;
    final played = handle.session.detail.drama.id;
    if (played != details.drama.id) {
      _preopenedDrama = played;
      final season = details.seasons
          .where((season) => season.drama.id == played)
          .firstOrNull;
      if (season != null) await details.selectSeason(season);
      if (!mounted) return true;
    }
    if (AppScope.of(context).television) _focusWatched(details);
    _preopen();
    return true;
  }

  void _focusWatched(DramaDetails details) {
    final index = details.currentIndex;
    if (index == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _televisionDetail.currentState?.focusEpisode(index);
    });
  }

  void _download() => openPage<void>(
    context,
    (_) => DownloadPickerPage(store: widget.store, detail: _detail),
  );

  void _manageOtherFollows(Drama drama) => showDialog<void>(
    context: context,
    builder: (_) => _OtherFollowsDialog(store: widget.store, drama: drama),
  );

  void _toggleReverseEpisodes(DramaDetails details) {
    HapticFeedback.selectionClick();
    final next = !_reverseEpisodes;
    setState(() => _reverseEpisodes = next);
    details.selectGroup(details.groupAt(0, reversed: next));
  }

  void _locate(int index) {
    HapticFeedback.selectionClick();
    final details = _details!;
    final group = index ~/ episodeGroupSize;
    details.selectGroup(group);
    final pager = _groupPager;
    if (pager != null && pager.hasClients) {
      _groupTarget = null;
      pager.jumpToPage(
        details.pageOf(group, reversed: _groupPagerKey?.$2 ?? false),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _currentEpisode.currentContext;
      if (target == null || !target.mounted) return;
      final box = target.findRenderObject();
      final position = Scrollable.maybeOf(
        target,
        axis: Axis.vertical,
      )?.position;
      if (box == null || position == null) return;
      unawaited(
        position.ensureVisible(
          box,
          alignment: 0.3,
          duration: Motion.of(target, Motion.short),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => BackdropGroup(child: _buildPage());

  Widget _buildPage() => ListenableBuilder(
    listenable: _details!,
    builder: (context, _) {
      final details = _details!;
      _renewKeys(details.drama.id);
      if (isAndroidUi(context)) {
        if (details.allowed && _curtain) return _transition(widget.drama);
        return _androidPage(details);
      }
      if (!details.allowed) {
        return Scaffold(
          appBar: AppBar(),
          body: StatusView(
            title: tr('当前用户无权访问'),
            message: tr('请返回剧库后重新选择。'),
            icon: Icons.lock_outline_rounded,
          ),
        );
      }
      if (_curtain) return _transition(widget.drama);
      final form = AppScope.formFactorOf(context);
      if (form == FormFactor.television) return _televisionPage(details);
      if (form == FormFactor.phone || MediaQuery.sizeOf(context).width < 840) {
        return _phonePage(details);
      }
      return _widePage(details, desktop: form == FormFactor.window);
    },
  );

  Widget _androidPage(DramaDetails details) {
    final drama = details.drama;
    final store = widget.store;
    final ready = details.allowed && _ready;
    final canDownload = _canDownload;
    return AndroidDetailPage(
      details: details,
      store: store,
      canDownload: canDownload,
      canSearchTags: _canSearchTag(SourceSite.byId(drama.source)),
      onRefresh: _refresh,
      onRoutes: () => _routes(details),
      onEpisode: (index) {
        if (details.allowed && index >= 0 && index < details.episodes.length) {
          unawaited(_play(index));
        }
      },
      onSeason: (season) => unawaited(_selectSeason(season)),
      onSearchTag: (tag) => _searchTag(drama, tag),
      onPlay: ready ? () => _play(details.resumeIndex, resume: true) : null,
      onDownload: canDownload && ready ? _download : null,
      onAggregateSearch: _canSearchAcrossSources(details)
          ? () => _searchAcrossSources(details)
          : null,
      onManageFollows: store.canManageOtherFollows
          ? () => _manageOtherFollows(drama)
          : null,
      onLogin:
          details.allowed &&
              store.profile.admin &&
              !store.locked &&
              details.errorCode == 'source_login' &&
              sourceAccountAvailable(drama.source)
          ? () => _loginForDetails(details)
          : null,
    );
  }

  void _routes(DramaDetails details) {
    final store = widget.store;
    final epoch = store.profileEpoch;
    unawaited(
      showDetailRoutes(
        context,
        store,
        details.drama,
        onStart: _ready
            ? () => unawaited(_play(details.resumeIndex, resume: true))
            : null,
        onDrama: (target) {
          if (!mounted ||
              epoch != store.profileEpoch ||
              !store.allowsSource(target.source)) {
            return;
          }
          final watch = details.watch;
          final episode =
              watch?.episode ?? details.episodes.firstOrNull?.number ?? 1;
          final position = watch != null && !watch.finished
              ? watch.position
              : 0.0;
          unawaited(
            openPage<void>(
              context,
              (_) => DetailPage(
                store: store,
                drama: target,
                autoplay: true,
                resumeFrom: (episode: episode, position: position),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _loginForDetails(DramaDetails details) async {
    final drama = details.drama;
    final account = await showSourceAccountLogin(context, source: drama.source);
    if (account != null &&
        mounted &&
        details.allowed &&
        details.drama.id == drama.id) {
      await _refresh();
    }
  }

  PreferredSizeWidget _appBar(DramaDetails details, double height) {
    final colors = Theme.of(context).colorScheme;
    return AppBar(
      toolbarHeight: height,
      backgroundColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.scrolledUnder)
            ? colors.surfaceContainer
            : Colors.transparent,
      ),
      actions: [
        IconButton(
          icon: const Icon(Icons.swap_horiz_rounded),
          tooltip: tr('线路与换源'),
          onPressed: details.allowed ? () => _routes(details) : null,
        ),
        IconButton(
          tooltip: tr('更新剧集信息'),
          onPressed: details.loading ? null : _refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
        _moreButton(details),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _withBackdrop(Drama drama, double height, Widget child) {
    final theme = Theme.of(context);
    final surface = theme.colorScheme.surface;
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: height,
          child: RepaintBoundary(
            child: CoverBackdrop(
              drama: drama,
              sigma: 36,
              opacity: theme.brightness == Brightness.dark ? 0.55 : 0.45,
              overlay: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0, 0.92],
                colors: [surface.withValues(alpha: 0), surface],
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }

  Widget _enter(int index, Widget child) => EnterOnce(
    id: 'section-$index',
    played: _played,
    index: index,
    child: child,
  );

  PreferredSizeWidget _phoneAppBar(DramaDetails details, double height) {
    final colors = Theme.of(context).colorScheme;
    Widget frostIcon({
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
      required bool solid,
    }) => AnimatedContainer(
      duration: Motion.of(context, Motion.short),
      curve: Motion.standard,
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: solid
            ? Colors.transparent
            : colors.surfaceContainerHigh.withValues(alpha: 0.72),
        shape: BoxShape.circle,
      ),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        icon: Icon(icon),
      ),
    );
    return AppBar(
      toolbarHeight: height,
      titleSpacing: 0,
      leadingWidth: 56,
      backgroundColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.scrolledUnder)
            ? colors.surfaceContainer.withValues(alpha: 0.96)
            : Colors.transparent,
      ),
      leading: ValueListenableBuilder<bool>(
        valueListenable: _phoneBarTitle,
        builder: (context, shown, _) => Center(
          child: frostIcon(
            icon: Icons.arrow_back_rounded,
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            onPressed: () => unawaited(Navigator.maybePop(context)),
            solid: shown,
          ),
        ),
      ),
      title: ValueListenableBuilder<bool>(
        valueListenable: _phoneBarTitle,
        builder: (context, shown, _) => ExcludeSemantics(
          excluding: !shown,
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: Motion.of(context, Motion.short),
            curve: Motion.standard,
            child: Text(
              details.drama.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ),
      actions: [
        IconButton(
          icon: const Icon(Icons.swap_horiz_rounded),
          tooltip: tr('线路与换源'),
          onPressed: details.allowed ? () => _routes(details) : null,
        ),
        ValueListenableBuilder<bool>(
          valueListenable: _phoneBarTitle,
          builder: (context, shown, _) => Center(
            child: frostIcon(
              icon: Icons.refresh_rounded,
              tooltip: tr('更新剧集信息'),
              onPressed: details.loading ? null : _refresh,
              solid: shown,
            ),
          ),
        ),
        _moreButton(details),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget _coverPreview(Drama drama, double radius, Widget cover) {
    final tag = _detailCoverTag(drama);
    return FocusRing(
      radius: radius,
      child: Tooltip(
        message: tr('查看封面'),
        child: InkWell(
          onTap: () => unawaited(showCoverViewer(context, drama, heroTag: tag)),
          borderRadius: BorderRadius.circular(radius),
          child: Hero(tag: tag, child: cover),
        ),
      ),
    );
  }

  Widget _phoneInfoPills(Drama drama) {
    final colors = Theme.of(context).colorScheme;
    final pills = <Widget>[
      _InfoPill(
        label: SourceSite.byId(drama.source).name,
        background: colors.secondaryContainer,
        foreground: colors.onSecondaryContainer,
      ),
      if (drama.score.isNotEmpty)
        _InfoPill(
          icon: Icons.star_rounded,
          label: drama.score,
          background: const Color(0x29FFC542),
          foreground: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFFFFD15C)
              : const Color(0xFF795200),
        ),
      if (drama.episodes > 0) _InfoPill(label: tr('共 {0} 集', [drama.episodes])),
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        _InfoPill(label: drama.releaseLabel),
      if (drama.category.isNotEmpty) _InfoPill(label: drama.category),
      if (drama.vip) const VipBadge(),
      if (drama.source == 'huangdou')
        _InfoPill(
          label: drama.vipStatus == null
              ? tr('VIP 状态待补齐')
              : drama.vip
              ? tr('VIP 内容')
              : tr('免费内容'),
        ),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: pills,
    );
  }

  String _detailCoverTag(Drama drama) =>
      'detail-cover:${identityHashCode(this)}:${drama.id}';

  TextStyle _phoneHeroTitleStyle(_Metrics metrics) => TextStyle(
    fontSize: metrics.title,
    fontWeight: FontWeight.w800,
    height: 1.25,
    letterSpacing: -.2,
  );

  Widget _phoneHeroHeader(
    DramaDetails details,
    _Metrics m,
    double ratio, {
    DetailLandscapeLayout? immersive,
    EdgeInsets gutters = EdgeInsets.zero,
  }) {
    final drama = details.drama;
    final colors = Theme.of(context).colorScheme;
    final orientation = CoverAspectCache.classify(ratio);
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Semantics(
          header: true,
          child: _titleText(drama.title, _phoneHeroTitleStyle(m)),
        ),
        TranslatedText(
          drama.title,
          builder: (translation) => _titleText(
            translation,
            TextStyle(
              fontSize: m.meta,
              height: 1.4,
              color: colors.onSurfaceVariant,
            ),
            maxLines: 2,
          ),
        ),
      ],
    );
    final metadata = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        _phoneInfoPills(drama),
        if (_stats(drama, m) case final stats?)
          Padding(padding: const EdgeInsets.only(top: 2), child: stats),
      ],
    );
    if (immersive != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          DetailLandscapeHero(
            drama: drama,
            layout: immersive,
            scroll: _phoneScroll,
            canvas: colors.surface,
            heroTag: _detailCoverTag(drama),
            title: Padding(
              padding: gutters,
              child: SizedBox(width: double.infinity, child: heading),
            ),
          ),
          Padding(padding: gutters, child: metadata),
        ],
      );
    }
    final info = _enter(
      0,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [heading, metadata],
      ),
    );
    final cover = DramaCover(
      drama: drama,
      radius: 14,
      details: false,
      smartFill: true,
      adaptiveDecode: true,
    );
    Widget coverBox(Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 22,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: _coverPreview(drama, 14, child),
    );
    if (orientation == CoverOrientation.landscape) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          coverBox(AspectRatio(aspectRatio: 16 / 9, child: cover)),
          info,
        ],
      );
    }
    final size = orientation == CoverOrientation.square
        ? const Size(124, 124)
        : const Size(118, 177);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        coverBox(SizedBox.fromSize(size: size, child: cover)),
        Expanded(
          child: Padding(padding: const EdgeInsets.only(top: 2), child: info),
        ),
      ],
    );
  }

  Widget? _phoneProgressCard(DramaDetails details) {
    final watch = details.watch;
    final current = details.currentIndex;
    if (watch == null || current == null) return null;
    final colors = Theme.of(context).colorScheme;
    final total = details.episodes.length;
    final resume = details.episodes[details.resumeIndex].number;
    final done = watch.finished && current == total - 1;
    final ratio = (current + 1) / total;
    final percent = (ratio * 100).round();
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _ready ? () => _play(details.resumeIndex, resume: true) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Column(
            spacing: 10,
            children: [
              Row(
                spacing: 10,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.play_arrow_rounded,
                      size: 20,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          done ? tr('已看完') : tr('继续播放 · 第 {0} 集', [resume]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: colors.onSurface,
                          ),
                        ),
                        Text(
                          tr('看到第 {0} 集 · 共 {1} 集', [watch.episode, total]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '$percent%',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: colors.primary,
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 4,
                  backgroundColor: colors.surfaceContainerHighest,
                  stopIndicatorColor: Colors.transparent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _episodeHeader(DramaDetails details, _Metrics m) {
    final colors = Theme.of(context).colorScheme;
    Widget action(
      String label,
      IconData icon,
      VoidCallback onPressed, {
      Color? color,
    }) => FocusRing(
      radius: 22,
      child: TextButton.icon(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(48, 48),
          foregroundColor: color,
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        icon: Icon(icon, size: 18),
        label: Text(label),
      ),
    );
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _episodeTitle(details, m),
        if (details.episodes.length > 1)
          Semantics(
            toggled: _reverseEpisodes,
            child: action(
              _reverseEpisodes ? tr('倒序') : tr('正序'),
              Icons.swap_vert_rounded,
              () => _toggleReverseEpisodes(details),
              color: _reverseEpisodes
                  ? colors.primary
                  : colors.onSurfaceVariant,
            ),
          ),
        if (details.currentIndex case final current?)
          action(tr('定位当前'), Icons.my_location_rounded, () => _locate(current)),
      ],
    );
  }

  Widget _phoneActions(DramaDetails details, _Metrics m) {
    final colors = Theme.of(context).colorScheme;
    final drama = details.drama;
    final actions = [
      FocusRing(
        radius: m.button / 2,
        child: Material(
          color: colors.surfaceContainerHighest,
          shape: const CircleBorder(),
          child: FollowIcon(
            store: widget.store,
            drama: drama,
            color: colors.onSurfaceVariant,
            activeColor: colors.primary,
            extent: m.button,
          ),
        ),
      ),
      if (widget.store.canManageOtherFollows)
        FocusRing(
          radius: m.button / 2,
          child: IconButton.filledTonal(
            tooltip: tr('为其他用户追剧'),
            onPressed: () => _manageOtherFollows(drama),
            style: IconButton.styleFrom(
              minimumSize: Size.square(m.button),
              backgroundColor: colors.surfaceContainerHighest,
            ),
            icon: const Icon(Icons.group_add_outlined, size: 21),
          ),
        ),
      if (_canDownload)
        FocusRing(
          radius: m.button / 2,
          child: IconButton.filledTonal(
            tooltip: tr('下载选集'),
            onPressed: _ready ? _download : null,
            style: IconButton.styleFrom(
              minimumSize: Size.square(m.button),
              backgroundColor: colors.surfaceContainerHighest,
            ),
            icon: const Icon(Icons.download_rounded, size: 22),
          ),
        ),
    ];
    final play = _playButton(details, m);
    const gap = 8.0;
    final textSize = MediaQuery.textScalerOf(context).scale(m.buttonText);
    return LayoutBuilder(
      builder: (context, constraints) {
        final remaining =
            constraints.maxWidth - actions.length * (m.button + gap);
        if (remaining < 72 + 4 * textSize) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap,
            children: [
              play,
              Wrap(
                alignment: WrapAlignment.center,
                spacing: gap,
                runSpacing: gap,
                children: actions,
              ),
            ],
          );
        }
        return Row(
          spacing: gap,
          children: [
            ...actions,
            Expanded(child: play),
          ],
        );
      },
    );
  }

  Widget _phonePage(DramaDetails details) => CoverAspectBuilder(
    drama: details.drama,
    builder: (context, ratio) => LayoutBuilder(
      builder: (context, constraints) =>
          _phoneLayout(details, ratio, constraints.maxWidth),
    ),
  );

  bool _canSearchAcrossSources(DramaDetails details) =>
      details.allowed &&
      widget.store.canBrowse &&
      widget.store.sources.length > 1 &&
      details.drama.title.trim().isNotEmpty;

  void _searchAcrossSources(DramaDetails details) {
    if (_canSearchAcrossSources(details)) {
      unawaited(
        openAggregateSearchForDrama(context, widget.store, details.drama),
      );
    }
  }

  Widget _moreButton(DramaDetails details) => IconButton(
    icon: const Icon(Icons.more_horiz_rounded),
    tooltip: tr('更多操作'),
    onPressed: details.allowed ? () => _more(details) : null,
  );

  Future<void> _more(DramaDetails details) async {
    if (!details.allowed) return;
    if (!_canSearchAcrossSources(details)) {
      return copySelectedDramaText(context, details);
    }
    final drama = details.drama;
    final store = widget.store;
    final epoch = store.profileEpoch;
    final items = <ChoiceAction>[
      (
        label: tr('复制文案'),
        icon: Icons.copy_rounded,
        onPressed: () => copySelectedDramaText(context, details),
      ),
      (
        label: tr('跨站源搜索此剧'),
        icon: Icons.travel_explore_rounded,
        onPressed: () => _searchAcrossSources(details),
      ),
    ];
    final selected = await showDialog<VoidCallback>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('更多操作')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final item in items)
                ListTile(
                  autofocus: item == items.first,
                  leading: Icon(item.icon),
                  title: Text(item.label),
                  onTap: () => Navigator.pop(dialog, item.onPressed),
                ),
            ],
          ),
        ),
      ),
    );
    if (mounted &&
        details.allowed &&
        details.drama.id == drama.id &&
        store.profileEpoch == epoch) {
      selected?.call();
    }
  }

  Widget _phoneLayout(DramaDetails details, double ratio, double width) {
    const m = _phone;
    final colors = Theme.of(context).colorScheme;
    final padding = MediaQuery.paddingOf(context);
    final height = MediaQuery.sizeOf(context).height;
    final left = padding.left;
    final right = padding.right;
    final gutters = EdgeInsets.only(left: 16 + left, right: 16 + right);
    final drama = details.drama;
    final immersive =
        DetailLandscapeLayout.supportsViewport(width, height) &&
            CoverAspectCache.classify(ratio) == CoverOrientation.landscape
        ? DetailLandscapeLayout(
            width: width - padding.horizontal,
            screenHeight: height - padding.bottom,
            ratio: ratio,
            statusBarHeight: padding.top,
            toolbarHeight: math.max(
              kToolbarHeight,
              MediaQuery.textScalerOf(context).scale(17) * 1.25 + 8,
            ),
            titleHeight: DetailLandscapeLayout.measureTitleHeight(
              context,
              drama.title,
              _phoneHeroTitleStyle(m),
              width: width - gutters.horizontal,
              maxLines: 3,
            ),
          )
        : null;
    final top = immersive == null ? padding.top + kToolbarHeight : 0.0;
    final progressCard = _phoneProgressCard(details);
    final extras = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (immersive != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _phoneActions(details, m),
          ),
        if (progressCard != null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: _enter(1, progressCard),
          ),
        if (_tags(drama, m) case final tags?)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _enter(2, tags),
          ),
        if (drama.description.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _enter(3, _description(drama, m)),
          ),
        if (details.warning.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _warning(details.warning, m),
          ),
      ],
    );
    Widget bottomSpacer() {
      final background = AppScope.of(context).backgroundPlayback;
      final spacer = SizedBox(height: padding.bottom);
      if (background == null) return spacer;
      return ListenableBuilder(
        listenable: background,
        builder: (context, _) => background.session?.usable == true
            ? const SizedBox.shrink()
            : spacer,
      );
    }

    final scroll = PullRefresh(
      edgeOffset: top,
      onRefresh: _refresh,
      child: CustomScrollView(
        controller: _phoneScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: immersive != null
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _phoneHeroHeader(
                        details,
                        m,
                        ratio,
                        immersive: immersive,
                        gutters: gutters,
                      ),
                      Padding(padding: gutters, child: extras),
                    ],
                  )
                : _withBackdrop(
                    drama,
                    top + 280,
                    Padding(
                      padding: gutters.copyWith(top: top + 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [_phoneHeroHeader(details, m, ratio), extras],
                      ),
                    ),
                  ),
          ),
          if (details.seasons.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16 + left, 14, 16 + right, 4),
                child: _seasonRow(details, m),
              ),
            ),
          if (details.episodes.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _episodeStatus(details),
            )
          else ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16 + left, 14, 8 + right, 2),
                child: _episodeHeader(details, m),
              ),
            ),
            if (details.groupCount > 1)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(
                    left: left,
                    right: 12 + right,
                    top: 4,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _groupStrip(
                          details,
                          m,
                          reversed: _reverseEpisodes,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                        ),
                      ),
                      Builder(
                        builder: (anchor) => IconButton(
                          tooltip: tr('选集分段'),
                          onPressed: () => unawaited(
                            _openGroupPicker(
                              anchor,
                              details,
                              reversed: _reverseEpisodes,
                            ),
                          ),
                          style: IconButton.styleFrom(
                            foregroundColor: colors.onSurfaceVariant,
                          ),
                          icon: const Icon(Icons.apps_rounded, size: 20),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(left, 12, right, 28),
              sliver: SliverToBoxAdapter(
                child: _swipeGroups(
                  details,
                  m,
                  gutter: 16,
                  reversed: _reverseEpisodes,
                ),
              ),
            ),
          ],
          if (immersive != null && padding.bottom > 0)
            SliverToBoxAdapter(child: bottomSpacer()),
        ],
      ),
    );
    Widget toolbarAction(
      IconData icon,
      String label,
      VoidCallback? onPressed,
    ) => FocusRing(
      radius: 24,
      child: IconButton(
        tooltip: label,
        onPressed: onPressed,
        icon: Icon(icon, size: 22),
        style: IconButton.styleFrom(minimumSize: const Size.square(48)),
      ),
    );

    return Scaffold(
      backgroundColor: immersive == null ? null : colors.surface,
      extendBodyBehindAppBar: immersive == null,
      appBar: immersive == null
          ? _phoneAppBar(details, kToolbarHeight)
          : DetailLandscapeToolbar(
              layout: immersive,
              scroll: _phoneScroll,
              title: drama.title,
              inset: 12,
              leading: toolbarAction(
                Icons.arrow_back_rounded,
                MaterialLocalizations.of(context).backButtonTooltip,
                () => Navigator.maybePop(context),
              ),
              actions: [
                toolbarAction(
                  Icons.swap_horiz_rounded,
                  tr('线路与换源'),
                  () => _routes(details),
                ),
                toolbarAction(
                  Icons.refresh_rounded,
                  tr('更新剧集信息'),
                  details.loading ? null : _refresh,
                ),
                toolbarAction(
                  Icons.more_horiz_rounded,
                  tr('更多操作'),
                  () => _more(details),
                ),
              ],
            ),
      body: scroll,
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DockedPlaybackBar(
            store: widget.store,
            bottomInset: immersive != null,
          ),
          if (immersive == null)
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                border: Border(
                  top: BorderSide(
                    color: colors.outlineVariant.withValues(alpha: .45),
                    width: .5,
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: _phoneActions(details, m),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _widePage(DramaDetails details, {required bool desktop}) {
    final m = desktop ? _desktop : _pad;
    final padding = MediaQuery.paddingOf(context);
    final top = padding.top + 64;
    final left = padding.left;
    final right = padding.right;
    final bottom = padding.bottom;
    final inset = desktop ? 32.0 : 24.0;
    final gap = desktop ? 40.0 : 32.0;
    final side = desktop ? 420.0 : 380.0;
    final drama = details.drama;
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: desktop ? 20 : 18,
          children: [
            _cover(drama, m, preview: true, adaptiveDecode: true),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: _enter(0, _followingHeadline(details, m, 4)),
              ),
            ),
          ],
        ),
        if (_stats(drama, m) case final stats?)
          Padding(
            padding: EdgeInsets.only(top: desktop ? 18 : 16),
            child: _enter(1, stats),
          ),
        if (_tags(drama, m) case final tags?)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _enter(2, tags),
          ),
        Padding(
          padding: EdgeInsets.only(top: desktop ? 22 : 20),
          child: Row(
            spacing: 12,
            children: [
              Expanded(child: _playButton(details, m)),
              if (_canDownload) _downloadButton(m),
            ],
          ),
        ),
        if (drama.description.trim().isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: desktop ? 22 : 20),
            child: _enter(3, _description(drama, m)),
          ),
        if (details.warning.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _warning(details.warning, m),
          ),
      ],
    );
    final episodeList = details.episodes.isEmpty
        ? SizedBox(
            key: const ValueKey('status'),
            height: 320,
            child: _episodeStatus(details),
          )
        : Column(
            key: const ValueKey('episodes'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _episodeHeader(details, m),
              if (details.groupCount > 1)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: _wideGroupBar(details, m, reversed: _reverseEpisodes),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: desktop
                    ? _grid(details, m, reversed: _reverseEpisodes)
                    : _swipeGroups(details, m, reversed: _reverseEpisodes),
              ),
            ],
          );
    final episodes = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (details.seasons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _seasonRow(details, m),
          ),
        FadeSwitcher(alignment: Alignment.topCenter, child: episodeList),
      ],
    );
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: _appBar(details, 64),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final split =
              constraints.maxWidth - left - right - inset * 2 >=
              side + gap + 480;
          if (!split) {
            return SingleChildScrollView(
              child: _withBackdrop(
                drama,
                top + 336,
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    inset + left,
                    top + 4,
                    inset + right,
                    40 + bottom,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: gap,
                    children: [info, episodes],
                  ),
                ),
              ),
            );
          }
          return _withBackdrop(
            drama,
            top + 336,
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: side + inset + left,
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      inset + left,
                      top + 4,
                      0,
                      40 + bottom,
                    ),
                    child: info,
                  ),
                ),
                SizedBox(width: gap),
                Expanded(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      0,
                      top + 4,
                      inset + right,
                      40 + bottom,
                    ),
                    child: episodes,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _televisionPage(DramaDetails details) {
    if (_ready && !_entered) {
      _entered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _televisionDetail.currentState?.focusPlay();
      });
    }
    return Scaffold(
      body: TelevisionDetail(
        key: _televisionDetail,
        onMore: () => _more(details),
        details: details,
        store: widget.store,
        status: _episodeStatus(details, autofocus: true),
        onResume: _ready
            ? () => _play(details.resumeIndex, resume: true)
            : null,
        onEpisode: _play,
        onSeason: (season) => unawaited(_selectSeason(season)),
        onDescription: () => showDialog<void>(
          context: context,
          builder: (_) => _DescriptionDialog(drama: details.drama),
        ),
        onOtherFollows: widget.store.canManageOtherFollows
            ? () => _manageOtherFollows(details.drama)
            : null,
      ),
    );
  }

  Widget _transition(Drama drama) {
    final theme = Theme.of(context);
    final surface = theme.colorScheme.surface;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(backgroundColor: Colors.transparent),
      body: Stack(
        fit: StackFit.expand,
        children: [
          CoverBackdrop(
            drama: drama,
            sigma: 36,
            opacity: theme.brightness == Brightness.dark ? 0.55 : 0.45,
            overlay: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [surface.withValues(alpha: .2), surface],
            ),
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _cover(drama, _phone),
                  const SizedBox(height: 20),
                  Text(
                    drama.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 20),
                  const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cover(
    Drama drama,
    _Metrics m, {
    bool preview = false,
    bool adaptiveDecode = false,
  }) {
    final cover = SizedBox.fromSize(
      size: m.cover,
      child: DramaCover(
        drama: drama,
        radius: m.coverRadius,
        adaptiveDecode: adaptiveDecode,
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(m.coverRadius),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D000000),
            blurRadius: 26,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: preview ? _coverPreview(drama, m.coverRadius, cover) : cover,
    );
  }

  Widget _headline(
    DramaDetails details,
    _Metrics m, {
    double spacing = 8,
    List<Widget> trailing = const [],
  }) {
    final drama = details.drama;
    TextStyle sub(double size) => TextStyle(
      fontSize: size,
      height: 1.5,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final meta = [
      SourceSite.byId(drama.source).name,
      if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: spacing,
      children: [
        _titleText(
          drama.title,
          TextStyle(
            fontSize: m.title,
            fontWeight: FontWeight.w800,
            height: 1.3,
          ),
        ),
        TranslatedText(
          drama.title,
          builder: (translation) => _titleText(translation, sub(m.meta)),
        ),
        Text(meta.join(' · '), style: sub(m.meta)),
        if (drama.score.isNotEmpty)
          Text(tr('评分 {0}', [drama.score]), style: sub(m.meta)),
        if (drama.category.isNotEmpty) Text(drama.category, style: sub(m.meta)),
        if (drama.source == 'huangdou')
          Text(
            drama.vipStatus == null
                ? tr('VIP 状态待补齐')
                : drama.vip
                ? tr('VIP 内容')
                : tr('免费内容'),
            style: sub(m.tag),
          ),
        ...trailing,
      ],
    );
  }

  Widget _followingHeadline(DramaDetails details, _Metrics m, double top) =>
      ConstrainedBox(
        constraints: BoxConstraints(minHeight: m.cover.height - top),
        child: IntrinsicHeight(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _headline(details, m),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FollowPill(
                      store: widget.store,
                      drama: details.drama,
                      height: m.follow,
                    ),
                    if (widget.store.canManageOtherFollows)
                      FocusRing(
                        radius: m.follow / 2,
                        child: IconButton.filledTonal(
                          tooltip: tr('为其他用户追剧'),
                          onPressed: () => _manageOtherFollows(details.drama),
                          style: IconButton.styleFrom(
                            minimumSize: Size.square(m.follow),
                            fixedSize: Size.square(m.follow),
                          ),
                          icon: Icon(
                            Icons.group_add_outlined,
                            size: m.follow * 0.48,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  Widget? _stats(Drama drama, _Metrics m) {
    final stats = [
      if (drama.onlineDate.isNotEmpty) tr('{0} 上线', [drama.onlineDate]),
      if (drama.views.isNotEmpty && drama.views != '0')
        tr('播放 {0}', [drama.views]),
    ];
    if (stats.isEmpty) return null;
    return Text(
      stats.join(' · '),
      style: TextStyle(
        fontSize: m.note,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  Future<void> _copyText(String text, String toastLabel) =>
      copyWithFeedback(context, text, toastLabel);

  Widget _titleText(String title, TextStyle style, {int maxLines = 3}) {
    final text = Text(
      title,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    return desktopPlatform ? SelectionArea(child: text) : text;
  }

  bool _canSearchTag(SourceSite source) =>
      widget.store.canBrowse &&
      source.available &&
      widget.store.allowsSource(source.id);

  void _searchTag(Drama drama, String tag) {
    final source = SourceSite.byId(drama.source);
    if (!_details!.allowed || !_canSearchTag(source)) return;
    unawaited(
      openPage<void>(
        context,
        (_) => SearchPage(store: widget.store, source: source, query: tag),
      ),
    );
  }

  Widget? _tags(Drama drama, _Metrics m) {
    if (drama.tags.isEmpty) return null;
    final colors = Theme.of(context).colorScheme;
    final canSearch = _canSearchTag(SourceSite.byId(drama.source));
    final hint = canSearch ? tr('点按搜索标签，长按或右键复制') : tr('长按或右键复制标签');
    final style = TextStyle(fontSize: m.tag, color: colors.onSurfaceVariant);
    const radius = BorderRadius.all(Radius.circular(8));
    Widget chip(String tag) {
      void copy() => unawaited(_copyText(tag, tr('已复制「{0}」', [tag])));
      return FocusRing(
        radius: 8,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.contextMenu): copy,
          },
          child: Tooltip(
            message: hint,
            triggerMode: TooltipTriggerMode.manual,
            excludeFromSemantics: true,
            child: Semantics(
              hint: hint,
              child: Material(
                color: colors.surfaceContainerHighest,
                borderRadius: radius,
                child: InkWell(
                  borderRadius: radius,
                  onTap: canSearch
                      ? () {
                          unawaited(HapticFeedback.selectionClick());
                          _searchTag(drama, tag);
                        }
                      : null,
                  onLongPress: copy,
                  onSecondaryTap: copy,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: TranslatedText(
                      tag,
                      builder: (translation) =>
                          Text([tag, translation].join(' · '), style: style),
                      placeholder: Text(tag, style: style),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [for (final tag in drama.tags.take(12)) chip(tag)],
    );
  }

  Widget _description(Drama drama, _Metrics m) {
    final colors = Theme.of(context).colorScheme;
    final style = TextStyle(
      fontSize: m.body,
      height: m.bodyHeight,
      color: colors.onSurfaceVariant,
    );
    const radius = BorderRadius.all(Radius.circular(12));
    void copy() => unawaited(_copyText(drama.description, tr('已复制简介')));
    void toggle() {
      unawaited(HapticFeedback.selectionClick());
      setState(() => _expanded = !_expanded);
    }

    bool exceedsThreeLines(
      String content,
      TextStyle textStyle,
      double maxWidth,
    ) {
      final painter = TextPainter(
        text: TextSpan(text: content, style: textStyle),
        maxLines: 3,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      );
      try {
        painter.layout(maxWidth: maxWidth);
        return painter.didExceedMaxLines;
      } finally {
        painter.dispose();
      }
    }

    Widget body(String? translation) {
      Widget paragraph(String text, TextStyle style) => Text(
        text,
        style: style,
        maxLines: _expanded ? null : 3,
        overflow: _expanded ? null : TextOverflow.ellipsis,
      );
      final text = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          paragraph(drama.description, style),
          if (translation != null)
            paragraph(translation, style.copyWith(fontStyle: FontStyle.italic)),
        ],
      );
      if (!_expanded) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final textWidth = math.max(0.0, constraints.maxWidth - 24);
            final overflowed =
                exceedsThreeLines(drama.description, style, textWidth) ||
                (translation != null &&
                    exceedsThreeLines(
                      translation,
                      style.copyWith(fontStyle: FontStyle.italic),
                      textWidth,
                    ));
            return FocusRing(
              radius: 12,
              offset: -3,
              child: Semantics(
                hint: overflowed ? tr('点按展开，长按复制简介') : tr('长按复制简介'),
                child: InkWell(
                  borderRadius: radius,
                  onTap: overflowed ? toggle : null,
                  onLongPress: copy,
                  onSecondaryTap: copy,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      spacing: 8,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        text,
                        if (overflowed)
                          Text(
                            tr('展开简介'),
                            style: TextStyle(
                              fontSize: m.note,
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                            ),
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
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Column(
          spacing: 4,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SelectionArea(child: text),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.end,
              children: [
                FocusRing(
                  radius: 20,
                  child: TextButton.icon(
                    onPressed: copy,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: Text(tr('复制简介')),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: toggle,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: Text(tr('收起简介')),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: AnimatedSize(
        duration: Motion.of(context, Motion.long),
        curve: Motion.standard,
        alignment: Alignment.topCenter,
        child: TranslatedText(
          drama.description,
          builder: body,
          placeholder: body(null),
        ),
      ),
    );
  }

  Widget _warning(String text, _Metrics m) {
    final color = Theme.of(context).colorScheme.error;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            Icons.error_outline_rounded,
            size: m.note + 3,
            color: color,
          ),
        ),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: m.note, height: 1.5, color: color),
          ),
        ),
      ],
    );
  }

  Widget _playButton(DramaDetails details, _Metrics m) {
    final label = details.watch != null && details.episodes.isNotEmpty
        ? tr('继续播放 · 第 {0} 集', [details.episodes[details.resumeIndex].number])
        : tr('立即播放');
    return FocusRing(
      radius: m.button / 2,
      child: FilledButton.icon(
        key: const ValueKey('detail-play'),
        onPressed: _ready
            ? () => _play(details.resumeIndex, resume: true)
            : null,
        style: FilledButton.styleFrom(
          minimumSize: Size(0, m.button),
          iconSize: m.buttonIcon,
          textStyle: TextStyle(
            fontSize: m.buttonText,
            fontWeight: FontWeight.w700,
          ),
        ),
        icon: const Icon(Icons.play_arrow_rounded),
        label: FadeSwitcher(
          child: Text(
            label,
            key: ValueKey(label),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  Widget _downloadButton(_Metrics m) => FocusRing(
    radius: m.button / 2,
    child: FilledButton.tonalIcon(
      onPressed: _ready ? _download : null,
      style: FilledButton.styleFrom(
        minimumSize: Size(0, m.button),
        iconSize: m.buttonIcon - 2,
        textStyle: TextStyle(
          fontSize: m.buttonText - 1,
          fontWeight: FontWeight.w600,
        ),
      ),
      icon: const Icon(Icons.download_rounded),
      label: Text(tr('下载选集')),
    ),
  );

  Widget _episodeStatus(DramaDetails details, {bool autofocus = false}) =>
      FadeSwitcher(
        child: details.loading
            ? AppScope.formFactorOf(context) == FormFactor.phone
                  ? const _EpisodeGridSkeleton(key: ValueKey('loading'))
                  : StatusView.loading(key: const ValueKey('loading'))
            : _episodeError(details, autofocus),
      );

  Widget _episodeError(DramaDetails details, bool autofocus) {
    final unavailable = details.errorCode == 'source_unavailable';
    return StatusView(
      key: const ValueKey('error'),
      title: unavailable
          ? tr('剧集已下架或不存在')
          : details.error != null
          ? tr('剧集信息暂时不可用')
          : tr('暂时没有可播放的集数'),
      message: unavailable
          ? tr('该剧集可能已被下架或删除。')
          : details.error ?? tr('可以更新剧集信息后重试。'),
      icon: Icons.error_outline_rounded,
      action: unavailable ? null : tr('重试'),
      onAction: unavailable ? null : () => details.load(force: true),
      autofocus: autofocus,
    );
  }

  Widget _episodeTitle(DramaDetails details, _Metrics m) {
    final current = details.currentIndex;
    final summary = [
      tr('{0} 集', [details.episodes.length]),
      if (current != null) tr('当前第 {0} 集', [details.episodes[current].number]),
    ].join(' · ');
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          tr('选集'),
          style: TextStyle(fontSize: m.section, fontWeight: FontWeight.w700),
        ),
        Text(
          summary,
          style: TextStyle(
            fontSize: m.summary,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _seasonRow(DramaDetails details, _Metrics m) => SeasonStrip(
    seasons: details.seasons,
    current: details.drama.id,
    store: widget.store,
    metaSize: m.meta,
    tagSize: m.tag,
    sectionSize: m.section,
    currentStatus: tr('正在浏览'),
    collapsed: AppScope.formFactorOf(context) == FormFactor.window,
    onSelected: (season) => unawaited(_selectSeason(season)),
  );

  Future<void> _selectSeason(DramaSeason season) async {
    final details = _details!;
    if (season.drama.id == details.drama.id) return;
    _cancelPreopen();
    _handle?.dispose();
    _handle = null;
    _preopenedDrama = null;
    await details.selectSeason(season);
  }

  List<Widget> _groupChips(
    DramaDetails details,
    _Metrics m, {
    required bool reversed,
  }) => [
    for (var page = 0; page < details.groupCount; page++)
      _groupChip(details, m, details.groupAt(page, reversed: reversed)),
  ];

  Widget _wideGroupBar(
    DramaDetails details,
    _Metrics m, {
    required bool reversed,
  }) {
    if (details.groupCount <= 8) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: _groupChips(details, m, reversed: reversed),
      );
    }
    return Row(
      spacing: 8,
      children: [
        Expanded(child: _groupStrip(details, m, reversed: reversed)),
        Builder(
          builder: (anchor) => FocusRing(
            radius: m.chipRadius,
            child: OutlinedButton.icon(
              onPressed: () => unawaited(
                _openGroupPicker(anchor, details, reversed: reversed),
              ),
              style: OutlinedButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(m.chipRadius),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: Size(0, m.chip),
                foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
                textStyle: TextStyle(fontSize: m.chipText),
              ),
              icon: const Icon(Icons.apps_rounded, size: 16),
              label: Text(tr('全部')),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _openGroupPicker(
    BuildContext anchor,
    DramaDetails details, {
    required bool reversed,
  }) async {
    final dramaId = details.drama.id;
    final groups = List.generate(
      details.groupCount,
      (page) => details.groupAt(page, reversed: reversed),
    );
    final picked = await showChoicePanel<int>(
      context: anchor,
      title: tr('选集分段'),
      selected: details.group,
      grid: ChoiceGrid.categories,
      options: [
        for (final group in groups)
          ChoiceOption(group, details.groupLabel(group)),
      ],
    );
    if (!mounted || picked == null || details.drama.id != dramaId) return;
    _swipeTo(details, picked);
  }

  Widget _groupStrip(
    DramaDetails details,
    _Metrics m, {
    required bool reversed,
    EdgeInsetsGeometry padding = EdgeInsets.zero,
  }) => EpisodeGroupStrip(
    details: details,
    reversed: reversed,
    labelStyle: (Theme.of(context).textTheme.labelLarge ?? const TextStyle())
        .copyWith(fontSize: m.chipText, fontWeight: FontWeight.w600),
    minimumHeight: m.chip,
    chipPadding: m.chipPadding + 2,
    spacing: 8,
    padding: padding,
    chipBuilder: (group) => _groupChip(details, m, group),
  );

  Widget _groupChip(DramaDetails details, _Metrics m, int group) => _GroupChip(
    label: details.groupLabel(group),
    selected: group == details.group,
    metrics: m,
    onPressed: () {
      if (group != details.group) unawaited(HapticFeedback.selectionClick());
      _swipeTo(details, group);
    },
  );

  PageController _groupPagerFor(DramaDetails details, bool reversed) {
    final key = (details.drama.id, reversed);
    final pager = _groupPager;
    if (pager != null && key == _groupPagerKey) return pager;
    if (pager != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => pager.dispose());
    }
    _groupPagerKey = key;
    _groupTarget = null;
    _groupDragging = false;
    return _groupPager = PageController(
      initialPage: details.pageOf(details.group, reversed: reversed),
      keepPage: false,
    );
  }

  Widget _swipeGroups(
    DramaDetails details,
    _Metrics m, {
    double gutter = 0,
    required bool reversed,
  }) {
    final pager = _groupPagerFor(details, reversed);
    final targetPage = details.pageOf(details.group, reversed: reversed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_groupPager, pager)) _followGroup(targetPage);
    });
    final extent = _cellExtent(details, m);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _columnsFor(
          details,
          m,
          constraints.maxWidth - gutter * 2,
        );
        double heightOf(int page) {
          final resolvedGroup = details.groupAt(page, reversed: reversed);
          final rows = (details.episodesIn(resolvedGroup).length / columns)
              .ceil();
          return rows * extent + math.max(0, rows - 1) * m.cellGap;
        }

        return NotificationListener<ScrollNotification>(
          onNotification: (notification) =>
              _groupScrolled(notification, details, reversed: reversed),
          child: AnimatedBuilder(
            animation: pager,
            builder: (context, child) {
              final page =
                  pager.hasClients &&
                      pager.positions.length == 1 &&
                      pager.position.hasContentDimensions
                  ? pager.page ?? targetPage.toDouble()
                  : targetPage.toDouble();
              final last = details.groupCount - 1;
              final low = page.floor().clamp(0, last);
              final high = (low + 1).clamp(0, last);
              return SizedBox(
                height: lerpDouble(heightOf(low), heightOf(high), page - low),
                child: child,
              );
            },
            child: PageView.builder(
              key: ValueKey((details.drama.id, reversed)),
              controller: pager,
              itemCount: details.groupCount,
              itemBuilder: (context, page) {
                final resolvedGroup = details.groupAt(page, reversed: reversed);
                return OverflowBox(
                  alignment: Alignment.topCenter,
                  maxHeight: double.infinity,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: _groupRows(
                      details,
                      m,
                      resolvedGroup,
                      columns,
                      extent,
                      reversed: reversed,
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  bool _groupScrolled(
    ScrollNotification notification,
    DramaDetails details, {
    required bool reversed,
  }) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _groupDragging = true;
      _groupTarget = null;
    } else if (notification is ScrollEndNotification && _groupDragging) {
      _groupDragging = false;
      final pager = _groupPager;
      final page = pager != null && pager.hasClients
          ? pager.page?.round()
          : null;
      if (page != null) {
        final group = details.groupAt(page, reversed: reversed);
        if (group >= 0 &&
            group < details.groupCount &&
            group != details.group) {
          _swipeTo(details, group);
        }
      }
    }
    return false;
  }

  void _followGroup(int group) {
    final pager = _groupPager;
    if (!mounted || pager == null || !pager.hasClients || _groupDragging) {
      return;
    }
    final page = pager.page;
    if (page == null || _groupTarget == group) return;
    if ((page - group).abs() < .01) return;
    final duration = Motion.of(context, Motion.long);
    if (duration == Duration.zero) {
      pager.jumpToPage(group);
      return;
    }
    final from = page.round();
    if ((group - from).abs() > 1) {
      pager.jumpToPage(group > from ? group - 1 : group + 1);
    }
    _groupTarget = group;
    unawaited(
      pager
          .animateToPage(group, duration: duration, curve: Motion.standard)
          .whenComplete(() {
            if (identical(_groupPager, pager) && _groupTarget == group) {
              _groupTarget = null;
            }
          }),
    );
  }

  void _renewKeys(String drama) {
    if (drama == _keyedDrama) return;
    _keyedDrama = drama;
    _currentEpisode = GlobalKey();
  }

  void _swipeTo(DramaDetails details, int group) => details.selectGroup(group);

  int _columnsFor(DramaDetails details, _Metrics m, double width) {
    if (!details.namedEpisodes) {
      if (m.columns == 0) return m.columnsFor(width);
      return ((width + m.cellGap) / (48 + m.cellGap)).floor().clamp(
        1,
        m.columns,
      );
    }
    return math.max(1, ((width + m.cellGap) / (280 + m.cellGap)).floor());
  }

  double _cellExtent(DramaDetails details, _Metrics m) {
    final named = details.namedEpisodes;
    final base = named && m.columns == 0 ? 44.0 : m.cell;
    final text = named && m.columns == 0 ? 14.0 : m.cellText;
    final scaler = MediaQuery.textScalerOf(context);
    return math.max(base, scaler.scale(text) + scaler.scale(11) + 14);
  }

  Widget _grid(DramaDetails details, _Metrics m, {required bool reversed}) {
    final extent = _cellExtent(details, m);
    return LayoutBuilder(
      builder: (context, constraints) {
        final fade = Motion.of(context, Motion.medium);
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: fade == Duration.zero ? 1 : 0, end: 1),
          duration: fade,
          curve: Motion.standard,
          builder: (context, value, child) =>
              Opacity(opacity: value, child: child),
          child: _groupRows(
            details,
            m,
            details.group,
            _columnsFor(details, m, constraints.maxWidth),
            extent,
            reversed: reversed,
          ),
        );
      },
    );
  }

  Widget _groupRows(
    DramaDetails details,
    _Metrics m,
    int group,
    int columns,
    double extent, {
    required bool reversed,
  }) {
    final current = details.currentIndex;
    final indices = details.episodeIndicesIn(group, reversed: reversed);
    final named = details.namedEpisodes;
    Widget cell(int index) {
      final episode = details.episodes[index];
      return _EpisodeCell(
        key: index == current
            ? _currentEpisode
            : ValueKey('episode-${episode.number}'),
        episode: episode,
        named: named,
        metrics: m,
        current: index == current,
        watched: current != null && index < current,
        onPressed: () => _play(index),
      );
    }

    return Column(
      spacing: m.cellGap,
      children: [
        for (var row = 0; row < indices.length; row += columns)
          SizedBox(
            height: extent,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: m.cellGap,
              children: [
                for (var offset = row; offset < row + columns; offset++)
                  Expanded(
                    child: offset < indices.length
                        ? cell(indices[offset])
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({
    required this.label,
    this.icon,
    this.background,
    this.foreground,
  });
  final String label;
  final IconData? icon;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fg = foreground ?? colors.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: background ?? colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 3,
        children: [
          if (icon case final icon?) Icon(icon, size: 13, color: fg),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.2,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupChip extends StatelessWidget {
  const _GroupChip({
    required this.label,
    required this.selected,
    required this.metrics,
    required this.onPressed,
  });
  final String label;
  final bool selected;
  final _Metrics metrics;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final m = metrics;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(m.chipRadius),
    );
    final padding = EdgeInsets.symmetric(horizontal: m.chipPadding);
    final size = Size(0, m.chip);
    return FocusRing(
      radius: m.chipRadius,
      child: selected
          ? FilledButton.tonal(
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                textStyle: TextStyle(
                  fontSize: m.chipText,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: Text(label),
            )
          : OutlinedButton(
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                shape: shape,
                padding: padding,
                minimumSize: size,
                foregroundColor: colors.onSurfaceVariant,
                side: BorderSide(color: colors.outlineVariant),
                textStyle: TextStyle(fontSize: m.chipText),
              ),
              child: Text(label),
            ),
    );
  }
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    super.key,
    required this.episode,
    required this.named,
    required this.metrics,
    required this.current,
    required this.watched,
    required this.onPressed,
  });
  final Episode episode;
  final bool named;
  final _Metrics metrics;
  final bool current;
  final bool watched;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(metrics.cellRadius);
    final style = TextStyle(
      fontSize: named && metrics.columns == 0 ? 14 : metrics.cellText,
      fontWeight: current
          ? FontWeight.w800
          : watched
          ? FontWeight.w400
          : FontWeight.w600,
      color: current
          ? colors.onPrimaryContainer
          : watched
          ? colors.onSurfaceVariant
          : colors.onSurface,
    );
    return FocusRing(
      radius: metrics.cellRadius,
      child: Semantics(
        button: true,
        selected: current,
        onTap: onPressed,
        label: [
          named ? episode.label : tr('第 {0} 集', [episode.number]),
          if (episode.vip) 'VIP',
        ].join(tr('，')),
        excludeSemantics: true,
        child: Material(
          color: current ? colors.primaryContainer : colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: current
                ? BorderSide(
                    color: colors.primary.withValues(alpha: 0.7),
                    width: 1.5,
                  )
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: named ? 12 : 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: named
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                children: [
                  if (episode.vip)
                    Text(
                      'VIP',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: dark ? vipGold : const Color(0xFFB08200),
                      ),
                    ),
                  Flexible(
                    child: named
                        ? Row(
                            spacing: 6,
                            children: [
                              if (current)
                                Icon(
                                  Icons.play_arrow_rounded,
                                  size: 16,
                                  color: colors.primary,
                                ),
                              Expanded(
                                child: Text(
                                  episode.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: style,
                                ),
                              ),
                            ],
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: 2,
                            children: [
                              if (current)
                                Icon(
                                  Icons.play_arrow_rounded,
                                  size: 13,
                                  color: colors.primary,
                                ),
                              Flexible(
                                child: Text(
                                  '${episode.number}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: style,
                                ),
                              ),
                            ],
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
}

class _DescriptionDialog extends StatefulWidget {
  const _DescriptionDialog({required this.drama});
  final Drama drama;

  @override
  State<_DescriptionDialog> createState() => _DescriptionDialogState();
}

class _DescriptionDialogState extends State<_DescriptionDialog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null) return KeyEventResult.ignored;
    if (_scroll.hasClients) {
      final position = _scroll.position;
      _scroll.animateTo(
        (position.pixels + step).clamp(0, position.maxScrollExtent),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      );
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) => _onKey(event),
    child: AlertDialog(
      title: Text(widget.drama.title),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          controller: _scroll,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Text(
                widget.drama.description,
                style: const TextStyle(fontSize: 16, height: 1.7),
              ),
              TranslatedText(
                widget.drama.description,
                style: const TextStyle(
                  fontSize: 16,
                  height: 1.7,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('关闭')),
          ),
        ),
      ],
    ),
  );
}

class _OtherFollowsDialog extends StatefulWidget {
  const _OtherFollowsDialog({required this.store, required this.drama});
  final LocalStore store;
  final Drama drama;

  @override
  State<_OtherFollowsDialog> createState() => _OtherFollowsDialogState();
}

class _OtherFollowsDialogState extends State<_OtherFollowsDialog> {
  Set<String>? _followed;
  final _busy = <String>{};
  String? _error;

  List<LocalProfile> get _others => [
    for (final profile in widget.store.profiles)
      if (!profile.admin) profile,
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final followed = await widget.store.profilesFollowing(widget.drama.id);
      if (mounted) setState(() => _followed = followed);
    } catch (failure) {
      if (mounted) {
        setState(() {
          _followed = {};
          _error = failure is StateError ? failure.message : '$failure';
        });
      }
    }
  }

  Future<void> _toggle(LocalProfile profile, bool next) async {
    if (_busy.contains(profile.id)) return;
    setState(() {
      _busy.add(profile.id);
      _error = null;
      if (next) {
        _followed!.add(profile.id);
      } else {
        _followed!.remove(profile.id);
      }
    });
    try {
      await widget.store.setFavoriteForProfile(
        profile.id,
        widget.drama,
        following: next,
      );
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        if (next) {
          _followed!.remove(profile.id);
        } else {
          _followed!.add(profile.id);
        }
        _error = failure is StateError ? failure.message : '$failure';
      });
    } finally {
      if (mounted) setState(() => _busy.remove(profile.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final followed = _followed;
    final others = _others;
    final firstEnabled = others.indexWhere(
      (profile) =>
          (followed?.contains(profile.id) ?? false) ||
          profile.allows(widget.drama.source),
    );
    return AlertDialog(
      title: Text(tr('为其他用户追剧')),
      content: SizedBox(
        width: 420,
        child: followed == null
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  heightFactor: 1,
                  child: SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 360),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final (index, profile) in others.indexed)
                          Builder(
                            builder: (context) {
                              final checked = followed.contains(profile.id);
                              final allowed = profile.allows(
                                widget.drama.source,
                              );
                              final enabled =
                                  (checked || allowed) &&
                                  !_busy.contains(profile.id);
                              final subtitle = !allowed
                                  ? tr('未开放此站源')
                                  : !profile.browse
                                  ? tr('仅看追剧')
                                  : null;
                              return TileFocus(
                                builder: (focusNode) => ListTile(
                                  focusNode: focusNode,
                                  autofocus: index == firstEnabled,
                                  enabled: enabled,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  title: Text(
                                    profile.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: subtitle == null
                                      ? null
                                      : Text(subtitle),
                                  trailing: ExcludeFocus(
                                    child: Checkbox(
                                      value: checked,
                                      onChanged: enabled
                                          ? (value) =>
                                                _toggle(profile, value ?? false)
                                          : null,
                                    ),
                                  ),
                                  onTap: enabled
                                      ? () => _toggle(profile, !checked)
                                      : null,
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                  if (_error case final error?)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        error,
                        style: TextStyle(fontSize: 13, color: colors.error),
                      ),
                    ),
                ],
              ),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: followed != null && firstEnabled < 0,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('完成')),
          ),
        ),
      ],
    );
  }
}

class _EpisodeGridSkeleton extends StatelessWidget {
  const _EpisodeGridSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final box = colors.surfaceContainerHigh.withValues(alpha: 0.65);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Container(
            width: 112,
            height: 20,
            decoration: BoxDecoration(
              color: box,
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: 15,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 5,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              mainAxisExtent: 54,
            ),
            itemBuilder: (_, _) => DecoratedBox(
              decoration: BoxDecoration(
                color: box,
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
