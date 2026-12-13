import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../source_organization.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'focus_ring.dart';
import 'search_field.dart';
import 'translated_text.dart';

class ChoiceOption<T> {
  const ChoiceOption(
    this.value,
    this.label, {
    this.translate,
    this.group,
    this.groupKey,
    this.pinned = false,
    this.searchKeywords,
  });
  final T value;
  final String label;
  final String? translate;
  final String? group;
  final Object? groupKey;
  final bool pinned;
  final String? searchKeywords;
}

class ChoiceGrid {
  const ChoiceGrid({
    required this.phone,
    required this.wide,
    required this.television,
    required this.wideWidth,
    required this.televisionWidth,
  });
  final int phone;
  final int wide;
  final int television;
  final double wideWidth;
  final double televisionWidth;

  static const sources = ChoiceGrid(
    phone: 3,
    wide: 3,
    television: 2,
    wideWidth: 420,
    televisionWidth: 400,
  );
  static const categories = ChoiceGrid(
    phone: 4,
    wide: 5,
    television: 4,
    wideWidth: 520,
    televisionWidth: 440,
  );
}

typedef ChoiceAction = ({String label, IconData icon, VoidCallback onPressed});

Future<T?> showChoiceModal<T>({
  required BuildContext context,
  required ChoiceGrid grid,
  required WidgetBuilder builder,
}) {
  final form = AppScope.formFactorOf(context);
  switch (form) {
    case FormFactor.phone:
      final maxHeight = math.min(
        640.0,
        MediaQuery.sizeOf(context).height * 0.78,
      );
      return showModalBottomSheet<T>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        showDragHandle: true,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        sheetAnimationStyle: Motion.reduced(context)
            ? AnimationStyle.noAnimation
            : null,
        useSafeArea: true,
        constraints: BoxConstraints(maxHeight: maxHeight),
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
        builder: builder,
      );
    case FormFactor.pad || FormFactor.window:
      return showAnchoredPanel<T>(
        context: context,
        width: grid.wideWidth,
        builder: builder,
      );
    case FormFactor.television:
      return showGeneralDialog<T>(
        context: context,
        barrierDismissible: true,
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        barrierColor: Colors.black54,
        transitionDuration: Motion.of(
          context,
          const Duration(milliseconds: 220),
        ),
        pageBuilder: (context, _, _) => Align(
          alignment: Alignment.centerRight,
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            elevation: 8,
            child: SizedBox(
              width: grid.televisionWidth,
              height: double.infinity,
              child: builder(context),
            ),
          ),
        ),
        transitionBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          ),
          child: child,
        ),
      );
  }
}

Future<T?> showChoicePanel<T>({
  required BuildContext context,
  required String title,
  required List<ChoiceOption<T>> options,
  required T? selected,
  required ChoiceGrid grid,
  ChoiceAction? action,
  bool searchable = false,
}) {
  final form = AppScope.formFactorOf(context);
  final twoLine = options.any((option) => option.translate != null);
  final columns = switch (form) {
    FormFactor.phone => grid.phone,
    FormFactor.pad || FormFactor.window => grid.wide,
    FormFactor.television => grid.television,
  };
  return showChoiceModal<T>(
    context: context,
    grid: grid,
    builder: (context) => _ChoicePanel<T>(
      form: form,
      title: title,
      options: options,
      selected: selected,
      twoLine: twoLine,
      columns: twoLine ? math.max(2, columns - 1) : columns,
      action: action,
      searchable: searchable,
    ),
  );
}

Future<T?> showAnchoredPanel<T>({
  required BuildContext context,
  required double width,
  required WidgetBuilder builder,
  ThemeData? theme,
}) {
  final navigator = Navigator.of(context);
  final overlay = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final anchor = context.findRenderObject()! as RenderBox;
  return navigator.push(
    _AnchoredRoute<T>(
      anchor:
          anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size,
      width: width,
      builder: builder,
      theme: theme,
      transitionDuration: Motion.of(context, Motion.short),
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

class _ChoicePanel<T> extends StatefulWidget {
  const _ChoicePanel({
    required this.form,
    required this.title,
    required this.options,
    required this.selected,
    required this.twoLine,
    required this.columns,
    required this.action,
    required this.searchable,
  });
  final FormFactor form;
  final String title;
  final List<ChoiceOption<T>> options;
  final T? selected;
  final bool twoLine;
  final int columns;
  final ChoiceAction? action;
  final bool searchable;

  @override
  State<_ChoicePanel<T>> createState() => _ChoicePanelState<T>();
}

class _ChoicePanelState<T> extends State<_ChoicePanel<T>> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<Widget> _grids(List<ChoiceOption<T>> options) {
    final form = widget.form;
    final television = form == FormFactor.television;
    final spacing = television ? 12.0 : 8.0;
    final delegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: widget.columns,
      mainAxisSpacing: spacing,
      crossAxisSpacing: spacing,
      mainAxisExtent: switch ((form, widget.twoLine)) {
        (FormFactor.phone, false) => 48,
        (FormFactor.phone, true) => 58,
        (FormFactor.pad || FormFactor.window, false) => 36,
        (FormFactor.pad || FormFactor.window, true) => 50,
        (FormFactor.television, false) => 48,
        (FormFactor.television, true) => 64,
      },
    );
    final pinned = <ChoiceOption<T>>[];
    final groups =
        <Object?, ({String? title, List<ChoiceOption<T>> options})>{};
    for (final option in options) {
      if (option.pinned) {
        pinned.add(option);
      } else {
        final group = groups.putIfAbsent(
          option.groupKey ?? option.group,
          () => (title: option.group, options: <ChoiceOption<T>>[]),
        );
        group.options.add(option);
      }
    }
    final theme = Theme.of(context);
    final padding = television
        ? const EdgeInsets.all(12)
        : form == FormFactor.phone
        ? const EdgeInsets.symmetric(vertical: 6)
        : const EdgeInsets.all(6);
    return [
      for (final group in [
        if (pinned.isNotEmpty) (title: tr('常用置顶'), options: pinned),
        ...groups.values,
      ]) ...[
        if (group.title case final title?)
          SliverToBoxAdapter(
            child: Padding(
              padding: padding.copyWith(bottom: 2),
              child: Semantics(
                header: true,
                child: Text(title, style: theme.textTheme.labelLarge),
              ),
            ),
          ),
        SliverPadding(
          padding: padding,
          sliver: SliverGrid.builder(
            gridDelegate: delegate,
            itemCount: group.options.length,
            itemBuilder: (_, index) {
              final option = group.options[index];
              return _ChoiceCell<T>(
                key: ValueKey(option.value),
                option: option,
                selected: option.value == widget.selected,
                form: form,
              );
            },
          ),
        ),
      ],
      if (options.isEmpty && _query.text.trim().isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(padding: padding, child: Text(tr('没有匹配的站源'))),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final form = widget.form;
    final search = widget.searchable;
    final action = widget.action;
    final theme = Theme.of(context);
    final television = form == FormFactor.television;
    final phone = form == FormFactor.phone;
    final bottomInset = phone
        ? math.max(
            search ? MediaQuery.viewInsetsOf(context).bottom : 0.0,
            MediaQuery.paddingOf(context).bottom,
          )
        : 0.0;
    final query = _query.text.trim();
    final options = query.isEmpty
        ? widget.options
        : [
            for (final option in widget.options)
              if (matchesSourceKeywords(
                [option.label, ?option.searchKeywords].join('\n'),
                query,
              ))
                option,
          ];
    void runAction() {
      Navigator.pop(context);
      action?.onPressed();
    }

    final header = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                style:
                    (television
                            ? theme.textTheme.headlineSmall
                            : theme.textTheme.titleLarge)
                        ?.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: television || phone ? null : 17,
                        ),
              ),
              Text(
                tr('{0} 个', [options.length]),
                style:
                    (television
                            ? theme.textTheme.bodyMedium
                            : theme.textTheme.bodySmall)
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (search && action != null)
          FocusRing(
            radius: 24,
            child: IconButton(
              tooltip: action.label,
              onPressed: runAction,
              icon: Icon(action.icon),
            ),
          ),
        if (phone)
          FocusRing(
            radius: 24,
            child: IconButton(
              tooltip: tr('关闭面板'),
              style: IconButton.styleFrom(minimumSize: const Size.square(48)),
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
            ),
          ),
      ],
    );
    Widget scroll(List<Widget> slivers) => CustomScrollView(
      primary: false,
      shrinkWrap: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: slivers,
    );
    final grids = _grids(options);
    return Padding(
      padding: switch (form) {
        FormFactor.phone => EdgeInsets.fromLTRB(16, 0, 16, 16 + bottomInset),
        FormFactor.pad ||
        FormFactor.window => const EdgeInsets.fromLTRB(16, 12, 16, 12),
        FormFactor.television => const EdgeInsets.fromLTRB(32, 36, 48, 32),
      },
      child: search
          ? scroll([
              SliverToBoxAdapter(child: header),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
                sliver: SliverToBoxAdapter(
                  child: SearchField(
                    controller: _query,
                    hint: tr('搜索站源（支持拼音）'),
                    onSubmitted: (_) {},
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ),
              ...grids,
            ])
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                header,
                SizedBox(height: television ? 20 : 12),
                Flexible(child: scroll(grids)),
                if (action != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: FocusRing(
                      radius: 999,
                      child: TextButton.icon(
                        onPressed: runAction,
                        icon: Icon(action.icon),
                        label: Text(action.label),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _ChoiceCell<T> extends StatelessWidget {
  const _ChoiceCell({
    super.key,
    required this.option,
    required this.selected,
    required this.form,
  });
  final ChoiceOption<T> option;
  final bool selected;
  final FormFactor form;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = switch (form) {
      FormFactor.phone => 12.0,
      FormFactor.pad || FormFactor.window => 10.0,
      FormFactor.television => 14.0,
    };
    return FocusRing(
      radius: radius,
      child: Material(
        color: selected ? colors.secondaryContainer : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: selected
              ? BorderSide.none
              : BorderSide(color: colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: selected,
          focusColor: Colors.transparent,
          onTap: () {
            if (!selected) HapticFeedback.selectionClick();
            Navigator.pop(context, option.value);
          },
          child: Semantics(
            selected: selected,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      option.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: form == FormFactor.television ? 15 : 14,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected
                            ? colors.onSecondaryContainer
                            : colors.onSurface,
                      ),
                    ),
                    if (option.translate case final source?)
                      TranslatedText(
                        source,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: form == FormFactor.television ? 13 : 11,
                          color: selected
                              ? colors.onSecondaryContainer
                              : colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AnchoredRoute<T> extends PopupRoute<T> {
  _AnchoredRoute({
    required this.anchor,
    required this.width,
    required this.builder,
    this.theme,
    required this.transitionDuration,
    required this.barrierLabel,
  });
  final Rect anchor;
  final double width;
  final WidgetBuilder builder;
  final ThemeData? theme;
  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  final Duration transitionDuration;

  @override
  Widget buildPage(BuildContext context, _, _) {
    final activeTheme = theme ?? Theme.of(context);
    final colors = activeTheme.colorScheme;
    final panel = Material(
      color: colors.surfaceContainerHigh,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Builder(builder: builder),
    );
    return CustomSingleChildLayout(
      delegate: _AnchoredLayout(anchor, width),
      child: theme != null ? Theme(data: activeTheme, child: panel) : panel,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    _,
    Widget child,
  ) => FadeTransition(
    opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
    child: child,
  );
}

class _AnchoredLayout extends SingleChildLayoutDelegate {
  const _AnchoredLayout(this.anchor, this.width);
  final Rect anchor;
  final double width;
  static const _margin = 16.0;
  static const _gap = 6.0;

  bool _placeAbove(double maxHeight) {
    final below = maxHeight - anchor.bottom - _gap - _margin;
    final above = anchor.top - _gap - _margin;
    return below < 220 && above > below;
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxWidth = math.min(width, constraints.maxWidth - _margin * 2);
    final above = _placeAbove(constraints.maxHeight);
    final available = above
        ? anchor.top - _gap - _margin
        : constraints.maxHeight - anchor.bottom - _gap - _margin;
    return BoxConstraints(
      maxWidth: maxWidth,
      minWidth: maxWidth,
      maxHeight: math.max(0, available),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = (anchor.right - childSize.width).clamp(
      _margin,
      math.max(_margin, size.width - childSize.width - _margin),
    );
    final y = _placeAbove(size.height)
        ? math.max(_margin, anchor.top - _gap - childSize.height)
        : anchor.bottom + _gap;
    return Offset(x.toDouble(), y.toDouble());
  }

  @override
  bool shouldRelayout(_AnchoredLayout oldDelegate) =>
      anchor != oldDelegate.anchor || width != oldDelegate.width;
}
