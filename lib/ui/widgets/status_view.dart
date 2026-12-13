import 'package:flutter/material.dart';

import '../../app_language.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

class StatusAction {
  const StatusAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final void Function(BuildContext)? onPressed;
  final bool destructive;
}

class StatusView extends StatelessWidget {
  const StatusView({
    super.key,
    required this.title,
    this.message,
    this.icon = Icons.movie_filter_outlined,
    this.action,
    this.onAction,
    this.autofocus = false,
    this.secondaryActions = const [],
  }) : loading = false;

  StatusView.loading({super.key, String? title})
    : title = title ?? tr('正在加载'),
      message = null,
      icon = null,
      action = null,
      onAction = null,
      autofocus = false,
      secondaryActions = const [],
      loading = true;

  final String title;
  final String? message;
  final IconData? icon;
  final String? action;
  final VoidCallback? onAction;
  final bool autofocus;
  final List<StatusAction> secondaryActions;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isError =
        icon == Icons.cloud_off_rounded || icon == Icons.error_outline_rounded;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FadeSwitcher(
              scale: true,
              child: loading
                  ? const CircularProgressIndicator(key: ValueKey(true))
                  : Container(
                      key: const ValueKey(false),
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: isError
                            ? colors.errorContainer.withValues(alpha: 0.7)
                            : colors.surfaceContainerHigh,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        icon,
                        size: 36,
                        color: isError
                            ? colors.onErrorContainer
                            : colors.onSurfaceVariant,
                      ),
                    ),
            ),
            const SizedBox(height: 20),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            if (message case final message?) ...[
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (action case final action?) ...[
              const SizedBox(height: 24),
              FocusRing(
                radius: 999,
                child: FilledButton.tonal(
                  autofocus: autofocus,
                  onPressed: onAction,
                  child: Text(action),
                ),
              ),
            ],
            if (secondaryActions.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final action in secondaryActions)
                    Builder(
                      builder: (anchor) => FocusRing(
                        radius: 999,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            foregroundColor: action.destructive
                                ? colors.error
                                : null,
                          ),
                          onPressed: action.onPressed == null
                              ? null
                              : () => action.onPressed!(anchor),
                          icon: Icon(action.icon),
                          label: Text(action.label),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
