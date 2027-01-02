import 'dart:async';

import 'package:flutter/material.dart';

import '../app_build.dart';
import '../app_language.dart';
import '../local_store.dart';
import 'components/cine_cards.dart';
import 'components/cine_entry.dart';
import 'components/cine_pressable.dart';
import 'components/cine_settings.dart';
import 'components/glass_surface.dart';
import 'app_scope.dart';
import 'theme/app_design.dart';
import 'widgets/focus_ring.dart';

const termsVersion = 2;
List<String> get _clauses => [
  tr('{0} 是开源软件，框架与模块商店中的站源模块代码公开，仅供个人学习与技术研究，**不收费，不提供任何付费服务**。', [appName]),
  tr('{0} 与红果短剧及其他各站源的运营方**无任何关联**，未获得其授权或认可；文中提到的名称和商标归各自权利人所有。', [appName]),
  tr(
    '{0} 本身**不存储、不上传、不分发任何影视内容**，所有内容均来自第三方站点，版权归原权利人所有；应用不解除源站 VIP 或其他授权限制。',
    [appName],
  ),
  tr(
    '除内置的红果外，站源以模块形式由你自行安装，模块会访问安装时列出的第三方站点；**从文件或地址安装的模块未经模块商店收录，请只安装可信来源的模块，由此产生的后果由你自行承担**。',
  ),
  tr('通过本应用观看或下载的内容仅供试看和个人学习交流，**请于下载后 24 小时内删除**；如喜欢相关作品，请支持正版。'),
  tr('**不得在任何公开平台（如社交媒体、短视频平台、论坛、公开群组等）宣传、分享本应用及其安装包、下载链接或通过本应用获取的内容**。'),
  tr(
    '站源内容（包括其中的广告、链接、二维码、联系方式等）均由第三方提供，**请自行鉴别真伪，切勿轻信其中的充值、投资、博彩、兼职等信息**；**由此造成的任何财产损失，作者不承担任何责任**。',
  ),
  tr('观看记录、追剧和下载等数据只保存在本设备。'),
  tr('你应遵守所在地法律法规及各站点的服务条款，**不得将本应用用于违法或商业用途**；**因使用本应用产生的一切后果由你自行承担**。'),
  tr('本应用按「现状」提供，不对可用性、稳定性或适用性作任何保证，**作者不承担由此造成的任何直接或间接损失**。'),
  tr('如不同意本条款，**请立即停止使用并卸载本应用**。'),
];

TextSpan _clauseSpan(int number, String clause, TextStyle emphasis) => TextSpan(
  text: '$number. ',
  children: [
    for (final (part, text) in clause.split('**').indexed)
      TextSpan(text: text, style: part.isOdd ? emphasis : null),
  ],
);

class CineTermsDocument extends StatelessWidget {
  const CineTermsDocument({super.key});

  @override
  Widget build(BuildContext context) => CineSettingsPane(
    title: tr('使用条款'),
    content: (context) {
      final design = AppDesign.of(context);
      final emphasis = TextStyle(
        color: Theme.of(context).colorScheme.error,
        fontWeight: FontWeight.w700,
      );
      return CineGroupedCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            CineSectionHeader(title: tr('{0} 使用条款', [appName])),
            for (final (index, clause) in _clauses.indexed)
              Text.rich(
                _clauseSpan(index + 1, clause, emphasis),
                style: design.body,
              ),
          ],
        ),
      );
    },
  );
}

class TermsPage extends StatefulWidget {
  const TermsPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<TermsPage> createState() => _TermsPageState();
}

class _TermsPageState extends State<TermsPage> {
  final _checked = List.filled(_clauses.length, false);
  late final Timer _timer;
  var _remaining = 5;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() => _remaining--);
      if (_remaining == 0) timer.cancel();
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  bool get _reading => _remaining > 0;

  bool get _allChecked => _checked.every((checked) => checked);

  void _toggle(int index) => setState(() => _checked[index] = !_checked[index]);

  void _toggleAll() =>
      setState(() => _checked.fillRange(0, _checked.length, !_allChecked));

  Widget _selectAllButton() => FocusRing(
    radius: 24,
    child: TextButton.icon(
      onPressed: _busy ? null : _toggleAll,
      icon: Icon(_allChecked ? Icons.deselect : Icons.done_all),
      label: Text(tr(_allChecked ? '取消全选' : '一键勾选全部')),
    ),
  );

  Future<void> _accept() async {
    setState(() => _busy = true);
    try {
      await widget.store.setAcceptedTerms(termsVersion);
    } catch (failure) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('保存失败：{0}', [failure]))));
    }
  }

  VoidCallback? get _onAccept =>
      !_reading && _allChecked && !_busy ? _accept : null;

  String get _acceptLabel =>
      _reading ? tr('同意并继续（{0} 秒）', [_remaining]) : tr('同意并继续');

  Widget _cineTerms(BuildContext context) {
    final clauses = _clauses;
    final design = AppDesign.of(context);
    final selectedCount = _checked.where((value) => value).length;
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
                            const CineEntryMark(),
                            CineEntryHeading(
                              title: tr('{0} 使用条款', [appName]),
                              subtitle: tr('请阅读使用条款，可逐条或一键勾选，全部勾选后才能继续。'),
                            ),
                            Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: CineSpace.spaceSM,
                              children: [
                                CineBadge(
                                  label: tr('已勾选 {0} / {1}', [
                                    selectedCount,
                                    clauses.length,
                                  ]),
                                  tone: CineBadgeTone.accent,
                                ),
                                _selectAllButton(),
                              ],
                            ),
                          ],
                        ),
                      )
                    : _ClauseCard(
                        number: index,
                        clause: clauses[index - 1],
                        checked: _checked[index - 1],
                        onTap: _busy ? null : () => _toggle(index - 1),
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
                    onPressed: _onAccept,
                    style: cineEntryButtonStyle,
                    child: Text(
                      _acceptLabel,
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

  @override
  Widget build(BuildContext context) {
    if (useCineUi(context)) return _cineTerms(context);
    final theme = Theme.of(context);
    final body = theme.textTheme.bodyMedium?.copyWith(height: 1.6);
    final emphasis = TextStyle(
      color: theme.colorScheme.error,
      fontWeight: FontWeight.w600,
    );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(
              horizontal: televisionInset,
              vertical: 27,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AppLayoutWidth.dialog,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      tr('{0} 使用条款', [appName]),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    tr('请阅读使用条款，可逐条或一键勾选，全部勾选后才能继续。'),
                    textAlign: TextAlign.center,
                    style: body?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  _selectAllButton(),
                  for (final (index, clause) in _clauses.indexed)
                    MergeSemantics(
                      child: FocusRing(
                        radius: 8,
                        scale: 1,
                        child: Material(
                          type: MaterialType.transparency,
                          borderRadius: BorderRadius.circular(
                            CineRadius.radiusBadge,
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            autofocus: index == 0,
                            focusColor: Colors.transparent,
                            onTap: _busy ? null : () => _toggle(index),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ExcludeFocus(
                                  child: Checkbox(
                                    value: _checked[index],
                                    onChanged: _busy
                                        ? null
                                        : (_) => _toggle(index),
                                  ),
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      0,
                                      12,
                                      8,
                                      12,
                                    ),
                                    child: Text.rich(
                                      _clauseSpan(index + 1, clause, emphasis),
                                      style: body,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  FocusRing(
                    radius: 24,
                    child: FilledButton(
                      style: const ButtonStyle(
                        minimumSize: WidgetStatePropertyAll(
                          Size.fromHeight(48),
                        ),
                      ),
                      onPressed: _onAccept,
                      child: Text(_acceptLabel),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _clauseRadius = BorderRadius.all(Radius.circular(CineRadius.radiusMD));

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
      autofocus: number == 1 && desktopPlatform,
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
                _clauseSpan(number, clause, emphasis),
                style: tabular(design.body),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
