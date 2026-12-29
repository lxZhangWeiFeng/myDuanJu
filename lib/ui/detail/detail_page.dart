import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_details.dart';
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
import '../shell/shell_metrics.dart';
import '../theme/app_design.dart';
import '../widgets/desktop_content.dart';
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
import 'detail_dialogs.dart';
import 'detail_episode_widgets.dart';
import 'detail_landscape_hero.dart';
import 'detail_metrics.dart';
import 'episode_group_strip.dart';
import 'season_strip.dart';
import 'television_detail.dart';

part 'detail_phone_layout.dart';
part 'detail_wide_layout.dart';
part 'detail_info_sections.dart';
part 'detail_episodes_section.dart';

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
  bool _phoneBarResetPending = false;
  bool _reverseEpisodes = false;
  final _televisionDetail = GlobalKey<TelevisionDetailState>();
  bool _entered = false;
  PlaybackHandle? _watched;
  late final bool _direct =
      !AppScope.of(context).television &&
      widget.store.playbackPreferences.directPlay;
  late bool _autoplayPending = widget.autoplay || _direct;
  late bool _curtain = widget.autoplay || _direct;

  void _updateState(VoidCallback update) => setState(update);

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
    final show = _phoneScroll.hasClients && _phoneScroll.offset > 110;
    if (show != _phoneBarTitle.value) _phoneBarTitle.value = show;
  }

  bool get _usesPhoneLayout {
    final form = AppScope.formFactorOf(context);
    return !isAndroidUi(context) &&
        form != FormFactor.television &&
        (form == FormFactor.phone ||
            !AppBreakpoints.isWide(AppBreakpoints.of(context)));
  }

  void _resetPhoneBarAfterLayout() {
    if (_phoneBarResetPending || !_phoneBarTitle.value) return;
    _phoneBarResetPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _phoneBarResetPending = false;
      if (!mounted || _usesPhoneLayout) return;
      _phoneBarTitle.value = false;
    });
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
    builder: (_) => DetailOtherFollowsDialog(store: widget.store, drama: drama),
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
    if (_pagerReady(pager)) {
      _groupTarget = null;
      pager!.jumpToPage(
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
      if (!_usesPhoneLayout) _resetPhoneBarAfterLayout();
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
      if (_usesPhoneLayout) return _phonePage(details);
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
}
