import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../components/cine_collection.dart';
import '../components/cine_settings.dart';
import '../app_scope.dart';
import '../theme/app_design.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';

bool settingsSplit(BuildContext context) =>
    switch (AppScope.formFactorOf(context)) {
      FormFactor.phone => false,
      FormFactor.television => true,
      FormFactor.pad ||
      FormFactor.window => AppBreakpoints.isWide(AppBreakpoints.of(context)),
    };

Future<void> saveSetting(
  BuildContext context,
  Future<void> Function() change,
) => change().catchError((Object failure) {
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$failure')));
  }
});

Future<T?> showOptionDialog<T>(
  BuildContext context, {
  required String title,
  required Map<T, String> options,
  required T? selected,
  Map<T, String> subtitles = const {},
}) {
  if (isCineMobileUi(context)) {
    return showCineOptions(
      context,
      title: title,
      options: options,
      selected: selected,
      subtitles: subtitles,
    );
  }
  if (AppScope.formFactorOf(context) == FormFactor.phone) {
    return showModalBottomSheet<T>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) {
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final option in options.entries)
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 20,
                            ),
                            selected: option.key == selected,
                            selectedColor: colors.primary,
                            subtitle: subtitles.containsKey(option.key)
                                ? Text(subtitles[option.key]!)
                                : null,
                            title: Text(
                              option.value,
                              style: option.key == selected
                                  ? const TextStyle(fontWeight: FontWeight.w600)
                                  : null,
                            ),
                            trailing: option.key == selected
                                ? Icon(
                                    Icons.check_rounded,
                                    color: colors.primary,
                                  )
                                : null,
                            onTap: () {
                              unawaited(
                                HapticFeedback.selectionClick().catchError(
                                  (Object _) {},
                                ),
                              );
                              Navigator.pop(context, option.key);
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
  return showDialog<T>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(title),
      children: [
        for (final option in options.entries)
          TileFocus(
            builder: (focusNode) => ListTile(
              focusNode: focusNode,
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              autofocus: option.key == selected,
              selected: option.key == selected,
              title: Text(option.value),
              subtitle: subtitles.containsKey(option.key)
                  ? Text(subtitles[option.key]!)
                  : null,
              trailing: option.key == selected
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(context, option.key),
            ),
          ),
      ],
    ),
  );
}

class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => GroupCard(
    children: [
      for (final (index, child) in children.indexed) ...[
        if (index > 0)
          if (useCineUi(context))
            const Divider(height: 1, indent: 12, endIndent: 12)
          else
            const Divider(indent: 16, endIndent: 16),
        child,
      ],
    ],
  );
}

VoidCallback showSettingsWorkDialog(BuildContext context, String message) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierColor:
        DialogTheme.of(context).barrierColor ??
        Theme.of(context).dialogTheme.barrierColor ??
        Colors.black54,
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
    barrierDismissible: false,
    animationStyle: cineDialogAnimation(context),
    builder: (context) => PopScope(
      canPop: false,
      child: useCineUi(context)
          ? CineDialogPanel(
              title: message,
              body: const LinearProgressIndicator(),
              scrollActions: true,
            )
          : AlertDialog(
              content: Row(
                spacing: 20,
                children: [
                  const CircularProgressIndicator(),
                  Expanded(child: Text(message)),
                ],
              ),
            ),
    ),
  );
  unawaited(navigator.push(route));
  return () {
    if (navigator.mounted && route.isActive) navigator.removeRoute(route);
  };
}

class SwitchTile extends StatelessWidget {
  const SwitchTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    void toggle(bool next) {
      unawaited(HapticFeedback.selectionClick().catchError((Object _) {}));
      change?.call(next);
    }

    if (useCineUi(context)) {
      final design = AppDesign.of(context);
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 3,
          ),
          title: Text(
            title,
            style: design.cardTitle.copyWith(
              color: change == null ? design.textSecondary : design.textPrimary,
            ),
          ),
          subtitle: subtitle == null
              ? null
              : Text(subtitle!, style: design.meta),
          value: value,
          onChanged: change == null ? null : toggle,
        ),
      );
    }
    return TileFocus(
      builder: (focusNode) => SwitchListTile(
        focusNode: focusNode,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        value: value,
        onChanged: change == null ? null : toggle,
      ),
    );
  }
}

class ValueTile<T> extends StatelessWidget {
  const ValueTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String? subtitle;
  final Map<T, String> options;
  final T? value;
  final ValueChanged<T>? onChanged;

  Future<void> _choose(BuildContext context) async {
    final selection = await showOptionDialog<T>(
      context,
      title: title,
      options: options,
      selected: value,
    );
    if (selection != null && selection != value) onChanged?.call(selection);
  }

  @override
  Widget build(BuildContext context) {
    final label = options[value];
    final enabled = onChanged != null;
    final onTap = enabled ? () => _choose(context) : null;
    if (isCineMobileUi(context) || !settingsSplit(context)) {
      return SettingsTile(
        title: title,
        subtitle: subtitle,
        value: label,
        enabled: enabled,
        onTap: onTap,
      );
    }
    final colors = Theme.of(context).colorScheme;
    return SettingsTile(
      title: title,
      subtitle: subtitle,
      enabled: enabled,
      onTap: onTap,
      trailing: label == null
          ? null
          : Container(
              height: 40,
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
              decoration: BoxDecoration(
                border: Border.all(
                  color: enabled ? colors.outline : colors.outlineVariant,
                ),
                borderRadius: BorderRadius.circular(CineRadius.radiusBadge),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  Text(
                    label,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: enabled
                          ? colors.onSurface
                          : colors.onSurface.withValues(alpha: 0.38),
                    ),
                  ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: CineIconSize.md,
                    color: enabled
                        ? colors.onSurface
                        : colors.onSurface.withValues(alpha: 0.38),
                  ),
                ],
              ),
            ),
    );
  }
}

class SettingsGroupItem extends StatelessWidget {
  const SettingsGroupItem({
    super.key,
    required this.label,
    required this.selected,
    required this.focusNode,
    required this.autofocus,
    required this.onTap,
    required this.onFocus,
  });
  final String label;
  final bool selected;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback onTap;
  final VoidCallback? onFocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final television = AppScope.of(context).television;
    final item = FocusPill(
      focusNode: focusNode,
      selected: selected,
      textStyle: theme.textTheme.titleSmall?.copyWith(
        fontSize: 15,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: theme.colorScheme.onSurface,
      ),
      child: InkWell(
        focusNode: focusNode,
        autofocus: autofocus,
        focusColor: television ? Colors.transparent : null,
        onTap: onTap,
        onFocusChange: (focused) {
          if (focused) onFocus?.call();
        },
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          alignment: Alignment.centerLeft,
          child: Text(label),
        ),
      ),
    );
    return Semantics(
      selected: selected,
      child: television ? item : FocusRing(radius: 24, scale: 1, child: item),
    );
  }
}
