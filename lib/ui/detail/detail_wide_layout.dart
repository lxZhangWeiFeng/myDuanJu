part of 'detail_page.dart';

extension _DetailWideLayout on _DetailPageState {
  Widget _widePage(DramaDetails details, {required bool desktop}) {
    final m = desktop ? detailDesktopMetrics : detailPadMetrics;
    final padding = MediaQuery.paddingOf(context);
    final top = padding.top + 64;
    final left = padding.left;
    final right = padding.right;
    final bottom = math.max(
      40 + padding.bottom,
      ShellMetrics.bottomClearanceOf(context),
    );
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
                    bottom,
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
          final margin = desktopContentMargin(
            context,
            constraints.maxWidth - left - right,
            maxWidth: side + gap + inset * 2 + AppLayoutWidth.wideContent,
          );
          return _withBackdrop(
            drama,
            top + 336,
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: margin + side + inset + left,
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      margin + inset + left,
                      top + 4,
                      0,
                      bottom,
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
                      margin + inset + right,
                      bottom,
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
          builder: (_) => DetailDescriptionDialog(drama: details.drama),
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
                  _cover(drama, detailPhoneMetrics),
                  const SizedBox(height: 20),
                  Text(
                    drama.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: AppDesign.of(context).sectionTitle,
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
}
