import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../drama_details.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../../source_account.dart';
import 'cinema_detail_view.dart';
import '../app_scope.dart';
import '../downloads/download_picker_page.dart';
import '../player/episode_grid.dart' show sameEpisodeCatalog;
import '../player/playback_handle.dart';
import '../player/playback_page.dart';
import '../player/playback_sheets.dart';
import '../search/search_page.dart';
import '../settings/source_account_view.dart';
import '../shell/app_shell.dart';
import '../theme/app_design.dart';
import '../widgets/choice_panel.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/motion/motion_widgets.dart';
import '../widgets/status_view.dart';
import '../components/cine_poster_card.dart';
import 'detail_copy_dialog.dart';
import 'detail_dialogs.dart';
import 'television_detail.dart';

class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.store,
    required this.drama,
    this.autoplay = false,
    this.directPlay = false,
    this.resumeFrom,
  });
  final LocalStore store;
  final Drama drama;
  final bool autoplay;
  final bool directPlay;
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
  final _televisionDetail = GlobalKey<TelevisionDetailState>();
  bool _entered = false;
  PlaybackHandle? _watched;
  late final bool _direct =
      !AppScope.of(context).television &&
      (widget.directPlay || widget.store.playbackPreferences.directPlay);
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
  void dispose() {
    _cancelPreopen();
    _handle?.dispose();
    _details?.dispose();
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

  void _discardStalePreopen() {
    final handle = _handle;
    if (handle == null || sameEpisodeCatalog(handle.session.detail, _detail)) {
      return;
    }
    _handle = null;
    _preopenedDrama = null;
    handle.dispose();
  }

  void _detailsChanged() {
    _discardStalePreopen();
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
    if (index < 0 || index >= details.episodes.length) return false;
    final catalog = _detail;
    final episode = details.episodes[index];
    if (episode.vip &&
        SourceSite.byId(details.drama.source).vipPrompt &&
        !await _confirmVip()) {
      return false;
    }
    if (!mounted || !details.allowed || !sameEpisodeCatalog(catalog, _detail)) {
      return false;
    }
    _discardStalePreopen();
    final position = positionOverride ?? _startAt(index, resume: resume);
    final background = AppScope.of(context).backgroundPlayback;
    final existing = background?.session;
    final docked =
        existing != null && sameEpisodeCatalog(existing.detail, catalog)
        ? background?.takeMatching(
            details.drama.id,
            episodeCount: details.episodes.length,
            index: index,
            episodeNumber: episode.number,
          )
        : null;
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

  @override
  Widget build(BuildContext context) => BackdropGroup(child: _buildPage());

  Widget _buildPage() => ListenableBuilder(
    listenable: _details!,
    builder: (context, _) {
      final details = _details!;
      if (useCineUi(context)) {
        if (details.allowed && _curtain) return _transition(widget.drama);
        return _cinemaPage(details);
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
      return _televisionPage(details);
    },
  );

  Widget _cinemaPage(DramaDetails details) {
    final drama = details.drama;
    final store = widget.store;
    final ready = details.allowed && _ready;
    final canDownload = _canDownload;
    return CinemaDetailView(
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

  Future<void> _selectSeason(DramaSeason season) async {
    final details = _details!;
    if (season.drama.id == details.drama.id) return;
    _cancelPreopen();
    _handle?.dispose();
    _handle = null;
    _preopenedDrama = null;
    await details.selectSeason(season);
  }

  Widget _episodeStatus(DramaDetails details, {bool autofocus = false}) =>
      FadeSwitcher(
        child: details.loading
            ? StatusView.loading(key: const ValueKey('loading'))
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
          builder: (_) => DetailDescriptionDialog(drama: details.drama),
        ),
        onOtherFollows: widget.store.canManageOtherFollows
            ? () => _manageOtherFollows(details.drama)
            : null,
      ),
    );
  }

  Widget _transition(Drama drama) {
    final design = AppDesign.of(context);
    final brightness = Theme.of(context).brightness;
    final height =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical;
    final titleHeight =
        MediaQuery.textScalerOf(context).scale(design.sectionTitle.fontSize!) *
        2.8;
    final posterHeight = (height - titleHeight - 96).clamp(96.0, 252.0);
    return Scaffold(
      backgroundColor: design.canvas,
      body: Stack(
        fit: StackFit.expand,
        children: [
          CoverBackdrop(
            drama: drama,
            sigma: 36,
            opacity: brightness == Brightness.dark ? 0.55 : 0.45,
            overlay: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [design.canvas.withValues(alpha: .2), design.canvas],
            ),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 12,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: posterHeight * 3 / 4.2,
                      child: AspectRatio(
                        aspectRatio: 3 / 4.2,
                        child: CinePosterFrame(
                          child: DramaCover(
                            drama: drama,
                            radius: 0,
                            details: false,
                            adaptiveDecode: true,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      drama.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: design.sectionTitle,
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
          ),
        ],
      ),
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
}
