part of 'detail_page.dart';

extension _DetailPhoneLayout on _DetailPageState {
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
              style: AppDesign.of(context).sectionTitle,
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
    final design = AppDesign.of(context);
    final pills = <Widget>[
      DetailInfoPill(
        label: SourceSite.byId(drama.source).name,
        background: colors.secondaryContainer,
        foreground: colors.onSecondaryContainer,
      ),
      if (drama.score.isNotEmpty)
        DetailInfoPill(
          icon: Icons.star_rounded,
          label: drama.score,
          background: design.vipGold,
          foreground: design.onVipGold,
        ),
      if (drama.episodes > 0)
        DetailInfoPill(label: tr('共 {0} 集', [drama.episodes])),
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        DetailInfoPill(label: drama.releaseLabel),
      if (drama.category.isNotEmpty) DetailInfoPill(label: drama.category),
      if (drama.vip) const VipBadge(),
      if (drama.source == 'huangdou')
        DetailInfoPill(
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

  TextStyle _phoneHeroTitleStyle(DetailMetrics metrics) => TextStyle(
    fontSize: metrics.title,
    fontWeight: FontWeight.w800,
    height: 1.25,
    letterSpacing: -.2,
  );

  Widget _phoneHeroHeader(
    DramaDetails details,
    DetailMetrics m,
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
      radius: CineRadius.radiusMD,
      details: false,
      smartFill: true,
      adaptiveDecode: true,
    );
    Widget coverBox(Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(CineRadius.radiusMD),
        boxShadow: [CineShadow.poster(Theme.of(context).brightness)],
      ),
      child: _coverPreview(drama, CineRadius.radiusMD, child),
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
      borderRadius: BorderRadius.circular(CineRadius.radiusMD),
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
                      size: CineIconSize.regular,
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
                          style: AppDesign.of(context).cardTitle.copyWith(
                            fontWeight: FontWeight.w700,
                            color: colors.onSurface,
                          ),
                        ),
                        Text(
                          tr('看到第 {0} 集 · 共 {1} 集', [watch.episode, total]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppDesign.of(
                            context,
                          ).meta.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '$percent%',
                    style: AppDesign.of(context).meta.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colors.primary,
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: CineIconSize.regular,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
              ClipRRect(
                borderRadius: BorderRadius.circular(CineRadius.radiusPill),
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

  Widget _episodeHeader(DramaDetails details, DetailMetrics m) {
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
          textStyle: AppDesign.of(context).cardTitle,
        ),
        icon: Icon(icon, size: CineIconSize.md),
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

  Widget _phoneActions(DramaDetails details, DetailMetrics m) {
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
    const m = detailPhoneMetrics;
    final colors = Theme.of(context).colorScheme;
    final padding = MediaQuery.paddingOf(context);
    final height = MediaQuery.sizeOf(context).height;
    final shell = ShellMetrics.maybeOf(context);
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
                          icon: const Icon(
                            Icons.apps_rounded,
                            size: CineIconSize.regular,
                          ),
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
      radius: CineRadius.radiusXL,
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
                minimum: EdgeInsets.only(bottom: shell?.bottomClearance ?? 0),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: _phoneActions(details, m),
                ),
              ),
            ),
          if (immersive != null &&
              shell != null &&
              shell.bottomClearance > padding.bottom)
            SizedBox(height: shell.bottomClearance - padding.bottom),
        ],
      ),
    );
  }
}
