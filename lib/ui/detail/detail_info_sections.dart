part of 'detail_page.dart';

extension _DetailInfoSections on _DetailPageState {
  Widget _cover(
    Drama drama,
    DetailMetrics m, {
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
        boxShadow: [CineShadow.poster(Theme.of(context).brightness)],
      ),
      child: preview ? _coverPreview(drama, m.coverRadius, cover) : cover,
    );
  }

  Widget _headline(
    DramaDetails details,
    DetailMetrics m, {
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

  Widget _followingHeadline(
    DramaDetails details,
    DetailMetrics m,
    double top,
  ) => ConstrainedBox(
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

  Widget? _stats(Drama drama, DetailMetrics m) {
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

  Widget? _tags(Drama drama, DetailMetrics m) {
    if (drama.tags.isEmpty) return null;
    final colors = Theme.of(context).colorScheme;
    final canSearch = _canSearchTag(SourceSite.byId(drama.source));
    final hint = canSearch ? tr('点按搜索标签，长按或右键复制') : tr('长按或右键复制标签');
    final style = TextStyle(fontSize: m.tag, color: colors.onSurfaceVariant);
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusBadge));
    Widget chip(String tag) {
      void copy() => unawaited(_copyText(tag, tr('已复制「{0}」', [tag])));
      return FocusRing(
        radius: CineRadius.radiusBadge,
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

  Widget _description(Drama drama, DetailMetrics m) {
    final colors = Theme.of(context).colorScheme;
    final style = TextStyle(
      fontSize: m.body,
      height: m.bodyHeight,
      color: colors.onSurfaceVariant,
    );
    const radius = BorderRadius.all(Radius.circular(CineRadius.radiusControl));
    void copy() => unawaited(_copyText(drama.description, tr('已复制简介')));
    void toggle() {
      unawaited(HapticFeedback.selectionClick());
      _updateState(() => _expanded = !_expanded);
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
              radius: CineRadius.radiusControl,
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
                  radius: CineRadius.radiusPanel,
                  child: TextButton.icon(
                    onPressed: copy,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.copy_rounded, size: CineIconSize.sm),
                    label: Text(tr('复制简介')),
                  ),
                ),
                FocusRing(
                  radius: CineRadius.radiusPanel,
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

  Widget _warning(String text, DetailMetrics m) {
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

  Widget _playButton(DramaDetails details, DetailMetrics m) {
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

  Widget _downloadButton(DetailMetrics m) => FocusRing(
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
}
