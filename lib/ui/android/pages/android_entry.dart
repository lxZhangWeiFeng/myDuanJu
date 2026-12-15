import 'package:flutter/material.dart';

import '../../../app_build.dart';
import '../../../app_language.dart';
import '../../theme/android_design.dart';
import '../components/cine_cards.dart';
import '../components/glass_surface.dart';

const androidEntryButtonStyle = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(44, 38)),
  padding: WidgetStatePropertyAll(
    EdgeInsets.symmetric(
      horizontal: CineSpace.spaceMD,
      vertical: CineSpace.spaceXS,
    ),
  ),
  shape: WidgetStatePropertyAll(
    RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(11))),
  ),
  tapTargetSize: MaterialTapTargetSize.padded,
);

class AndroidEntryMark extends StatelessWidget {
  const AndroidEntryMark({
    super.key,
    this.icon = Icons.play_circle_fill_rounded,
    this.size = 68,
    this.warning = false,
    this.round = false,
  });

  final IconData icon;
  final double size;
  final bool warning;
  final bool round;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final design = AndroidDesign.of(context);
    final fill = warning ? colors.errorContainer : colors.primaryContainer;
    final ink = warning ? colors.onErrorContainer : colors.onPrimaryContainer;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(size * (round ? 0.5 : 0.32)),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                fill,
                Color.alphaBlend(ink.withValues(alpha: 0.12), fill),
              ],
            ),
            border: Border.all(color: design.hairline),
          ),
          child: Icon(icon, size: size * 0.55, color: ink),
        ),
      ),
    );
  }
}

class AndroidEntryHeading extends StatelessWidget {
  const AndroidEntryHeading({super.key, required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: CineSpace.spaceXS,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: design.displayTitle,
            textAlign: TextAlign.center,
          ),
        ),
        if (subtitle case final text?)
          Text(
            text,
            style: design.body.copyWith(color: design.textSecondary),
            textAlign: TextAlign.center,
          ),
      ],
    );
  }
}

class AndroidBootScreen extends StatelessWidget {
  const AndroidBootScreen({super.key, this.error, this.onRetry});

  final String? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final retry = onRetry;
    return Scaffold(
      backgroundColor: design.canvas,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(CineSpace.spaceXL),
            child: switch (error) {
              final error? => CineEmptyState(
                icon: Icons.error_outline_rounded,
                title: tr('无法打开{0}', [appName]),
                description: error,
                primaryAction: retry == null
                    ? null
                    : CineEmptyAction(label: tr('重新打开'), onPressed: retry),
              ),
              null => Column(
                mainAxisSize: MainAxisSize.min,
                spacing: CineSpace.spaceLG,
                children: [
                  const AndroidEntryMark(size: 76),
                  const AndroidEntryHeading(title: appName),
                  SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      semanticsLabel: tr('正在打开{0}', [appName]),
                      strokeWidth: 2,
                      color: colors.primary,
                      backgroundColor: colors.primaryContainer,
                    ),
                  ),
                ],
              ),
            },
          ),
        ),
      ),
    );
  }
}

class AndroidEntryDialog extends StatelessWidget {
  const AndroidEntryDialog({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.warning = false,
    this.primaryAction,
    this.actions = const [],
  });

  final IconData icon;
  final String title;
  final Widget body;
  final bool warning;
  final Widget? primaryAction;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final design = AndroidDesign.of(context);
    return GlassDialog(
      tierOverride: ModalRoute.isCurrentOf(context) == false
          ? GlassTier.tintedGlass
          : null,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CineSpace.spaceMD,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: AndroidEntryMark(icon: icon, size: 52, warning: warning),
            ),
            Semantics(
              header: true,
              child: Text(title, style: tabular(design.pageTitle)),
            ),
            DefaultTextStyle.merge(
              style: design.body.copyWith(color: design.textSecondary),
              child: body,
            ),
            if (actions.isNotEmpty)
              Wrap(
                alignment: WrapAlignment.end,
                spacing: CineSpace.spaceXXS,
                runSpacing: CineSpace.spaceXXS,
                children: actions,
              ),
            ?primaryAction,
          ],
        ),
      ),
    );
  }
}
