import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../source_health.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/android_design.dart';

class SourceHealthBadge extends StatelessWidget {
  const SourceHealthBadge({
    super.key,
    required this.id,
    this.compact = false,
    this.showUnknown = false,
  });

  final String id;
  final bool compact;
  final bool showUnknown;

  static double compactHeight(BuildContext context) {
    final style = AppDesign.of(context).micro;
    final scaler = MediaQuery.textScalerOf(context);
    return (scaler.scale(style.fontSize!) * style.height!).ceilToDouble() + 2;
  }

  @override
  Widget build(BuildContext context) {
    final registry = AppScope.of(context).repository.sourceHealth;
    return ListenableBuilder(
      listenable: registry,
      builder: (context, _) {
        final result = registry[id];
        final design = AppDesign.of(context);
        if (result == null) {
          return showUnknown
              ? Text(tr('未测速'), style: design.meta)
              : const SizedBox.shrink();
        }
        final ink = switch (result.status) {
          SourceHealthStatus.healthy => design.updateGreen,
          SourceHealthStatus.slow => design.vipGold,
          _ => design.danger,
        };
        final status = switch (result.status) {
          SourceHealthStatus.healthy => tr('连接正常'),
          SourceHealthStatus.slow => tr('连接较慢'),
          SourceHealthStatus.blocked => tr('访问受限'),
          SourceHealthStatus.unreachable => tr('无法连接'),
        };
        final latency = '${result.latencyMs} ms';
        return Tooltip(
          message: '$status · $latency',
          excludeFromSemantics: true,
          child: Semantics(
            label: '$status · $latency',
            excludeSemantics: true,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: design.surfaceCard,
                borderRadius: BorderRadius.circular(CineRadius.radiusSM),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: CineSpace.spaceXXS,
                  vertical: 1,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: compact ? 82 : double.infinity,
                  ),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '● ',
                          style: TextStyle(color: ink),
                        ),
                        TextSpan(
                          text: compact ? latency : '$status · $latency',
                        ),
                      ],
                    ),
                    style: tabular(
                      design.micro,
                    ).copyWith(color: design.textPrimary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class SourceHealthButton extends StatelessWidget {
  const SourceHealthButton({
    super.key,
    required this.ids,
    this.iconOnly = false,
  });

  final List<String> ids;
  final bool iconOnly;

  void _open(BuildContext context, SourceHealthRegistry registry) {
    var failed = false;
    final operation = registry.check(ids).catchError((Object _) {
      failed = true;
    });
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        useRootNavigator: true,
        showDragHandle: true,
        builder: (context) => FutureBuilder<void>(
          future: operation,
          builder: (context, _) => ListenableBuilder(
            listenable: registry,
            builder: (context, _) {
              final ranked = ids.toSet().toList()
                ..sort((a, b) {
                  final order = registry.compare(a, b);
                  return order == 0
                      ? ids.indexOf(a).compareTo(ids.indexOf(b))
                      : order;
                });
              return SafeArea(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    ListTile(
                      title: Text(
                        tr('站源测速排行'),
                        style: AppDesign.of(context).pageTitle,
                      ),
                    ),
                    if (failed) ListTile(subtitle: Text(tr('测速未能完成，请重试'))),
                    for (final id in ranked)
                      ListTile(
                        title: Text(SourceSite.byId(id).name),
                        trailing: registry.isChecking(id)
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : SourceHealthBadge(id: id, compact: true),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final registry = AppScope.of(context).repository.sourceHealth;
    return ListenableBuilder(
      listenable: registry,
      builder: (context, _) {
        final label = ids.any(registry.isChecking) ? tr('正在测速…') : tr('测速体检');
        final onPressed = ids.isEmpty ? null : () => _open(context, registry);
        const icon = Icon(Icons.speed_rounded);
        return iconOnly
            ? IconButton(tooltip: label, onPressed: onPressed, icon: icon)
            : TextButton.icon(
                onPressed: onPressed,
                icon: icon,
                label: Text(label),
              );
      },
    );
  }
}
