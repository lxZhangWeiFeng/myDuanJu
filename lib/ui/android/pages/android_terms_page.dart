import 'package:flutter/material.dart';

import '../../../app_build.dart';
import '../../../app_language.dart';
import '../../theme/app_design.dart';
import '../../components/cine_cards.dart';
import '../../components/cine_pressable.dart';
import '../../components/glass_surface.dart';
import 'android_entry.dart';

const _clauseRadius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));

class AndroidTermsPage extends StatelessWidget {
  const AndroidTermsPage({
    super.key,
    required this.clauses,
    required this.checked,
    required this.remaining,
    required this.onToggle,
    required this.onAccept,
  });

  final List<String> clauses;
  final List<bool> checked;
  final int remaining;
  final ValueChanged<int>? onToggle;
  final VoidCallback? onAccept;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final selectedCount = checked.where((value) => value).length;
    return Scaffold(
      backgroundColor: design.canvas,
      extendBody: true,
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppLayoutWidth.readable,
            ),
            child: Builder(
              builder: (context) => ListView.separated(
                padding: EdgeInsets.fromLTRB(
                  CineSpace.spaceMD,
                  CineSpace.spaceXL,
                  CineSpace.spaceMD,
                  MediaQuery.paddingOf(context).bottom + CineSpace.spaceLG,
                ),
                itemCount: clauses.length + 1,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: CineSpace.spaceXS),
                itemBuilder: (context, index) => index == 0
                    ? Padding(
                        padding: const EdgeInsets.only(
                          bottom: CineSpace.spaceMD,
                        ),
                        child: Column(
                          spacing: CineSpace.spaceSM,
                          children: [
                            const AndroidEntryMark(),
                            AndroidEntryHeading(
                              title: tr('{0} 使用条款', [appName]),
                              subtitle: tr('请逐条阅读并勾选，全部勾选后才能继续。'),
                            ),
                            CineBadge(
                              label: tr('已勾选 {0} / {1}', [
                                selectedCount,
                                clauses.length,
                              ]),
                              tone: CineBadgeTone.accent,
                            ),
                          ],
                        ),
                      )
                    : _ClauseCard(
                        number: index,
                        clause: clauses[index - 1],
                        checked: checked[index - 1],
                        onTap: onToggle == null
                            ? null
                            : () => onToggle!(index - 1),
                      ),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            CineSpace.spaceMD,
            CineSpace.spaceXS,
            CineSpace.spaceMD,
            CineDockSizes.bottomGap,
          ),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AppLayoutWidth.dialog,
              ),
              child: GlassSurface(
                borderRadius: const BorderRadius.all(
                  Radius.circular(CineRadius.radiusXL),
                ),
                padding: const EdgeInsets.all(CineSpace.spaceXS),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: onAccept,
                    style: androidEntryButtonStyle,
                    child: Text(
                      remaining > 0
                          ? tr('同意并继续（{0} 秒）', [remaining])
                          : tr('同意并继续'),
                      textAlign: TextAlign.center,
                      style: tabular(null),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ClauseCard extends StatelessWidget {
  const _ClauseCard({
    required this.number,
    required this.clause,
    required this.checked,
    required this.onTap,
  });

  final int number;
  final String clause;
  final bool checked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final design = AppDesign.of(context);
    final colors = Theme.of(context).colorScheme;
    final emphasis = TextStyle(
      color: design.danger,
      fontWeight: FontWeight.w700,
    );
    return CinePressable(
      expand: true,
      checked: checked,
      onTap: onTap,
      haptic: CineHaptic.selection,
      borderRadius: _clauseRadius,
      semanticLabel: '$number. ${clause.replaceAll('**', '')}',
      child: CineGroupedCard(
        borderRadius: _clauseRadius,
        borderColor: checked ? colors.primary : null,
        color: checked
            ? Color.alphaBlend(
                colors.primary.withValues(alpha: 0.07),
                design.surfaceCard,
              )
            : null,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CineSpace.spaceSM,
          children: [
            Icon(
              checked
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 22,
              color: checked ? colors.primary : design.textSecondary,
            ),
            Expanded(
              child: Text.rich(
                TextSpan(
                  text: '$number. ',
                  children: [
                    for (final (part, text) in clause.split('**').indexed)
                      TextSpan(text: text, style: part.isOdd ? emphasis : null),
                  ],
                ),
                style: tabular(design.body),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
