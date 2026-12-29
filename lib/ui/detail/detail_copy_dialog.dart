import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../content_translation.dart';
import '../../drama_details.dart';
import '../../models.dart';
import '../components/cine_cards.dart';
import '../components/cine_collection.dart';
import '../theme/app_design.dart';
import '../widgets/copy_feedback.dart';

Future<void> copySelectedDramaText(
  BuildContext context,
  DramaDetails details,
) async {
  if (!details.allowed) return;
  final drama = details.drama;
  final tags = drama.tags
      .map((tag) => tag.trim())
      .where((tag) => tag.isNotEmpty)
      .toSet();
  final episodeCount = details.episodes.isNotEmpty
      ? details.episodes.length
      : drama.episodes;
  final fields = <({String label, String text})>[
    (label: tr('剧名'), text: drama.title.trim()),
    if (contentTranslation.active.value)
      (
        label: tr('译名'),
        text: contentTranslation.cached(drama.title)?.trim() ?? '',
      ),
    (label: tr('来源'), text: SourceSite.byId(drama.source).name.trim()),
    (label: tr('分类'), text: drama.category.trim()),
    if (episodeCount > 0)
      (label: tr('集数'), text: tr('共 {0} 集', [episodeCount])),
    (label: tr('简介'), text: drama.description.trim()),
    if (tags.isNotEmpty) (label: tr('标签'), text: tags.join(tr('、'))),
    if (drama.vipStatus != null)
      (label: tr('VIP 状态'), text: drama.vip ? tr('VIP 内容') : tr('免费内容')),
    if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
      (label: tr('更新状态'), text: drama.releaseLabel),
    (label: tr('上线时间'), text: drama.onlineDate.trim()),
    (label: tr('评分'), text: drama.score.trim()),
    (label: tr('热度'), text: drama.heat.trim()),
    if (drama.views.trim() != '0') (label: tr('播放量'), text: drama.views.trim()),
    (label: tr('标记'), text: drama.badge.trim()),
  ].where((field) => field.text.isNotEmpty).toList();
  if (fields.isEmpty) return;
  final selected = fields.toSet();
  final text = await showDialog<String>(
    context: context,
    animationStyle: cineDialogAnimation(context),
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) {
        final all = selected.length == fields.length;

        void copy() {
          final values = fields.where(selected.contains);
          final result = selected.length == 1
              ? selected.single.text
              : values
                    .map((field) => tr('{0}：{1}', [field.label, field.text]))
                    .join('\n');
          Navigator.pop(dialog, result);
        }

        final body = SizedBox(
          width: AppLayoutWidth.compactDialog,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  autofocus: true,
                  onPressed: () => update(() {
                    if (all) {
                      selected.clear();
                    } else {
                      selected.addAll(fields);
                    }
                  }),
                  child: Text(all ? tr('取消全选') : tr('全选')),
                ),
              ),
              for (final field in fields)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: selected.contains(field),
                  title: Text(field.label),
                  subtitle: Text(
                    field.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onChanged: (value) => update(() {
                    if (value == true) {
                      selected.add(field);
                    } else {
                      selected.remove(field);
                    }
                  }),
                ),
            ],
          ),
        );
        void cancel() => Navigator.pop(dialog);
        final title = tr('选择复制内容');
        final confirm = selected.isEmpty ? null : copy;
        if (useCineUi(context)) {
          return CineDialogPanel(
            title: title,
            body: body,
            actions: [
              CineFilterPill(label: tr('取消'), onPressed: cancel),
              CineActionPill(label: tr('复制所选'), onPressed: confirm),
            ],
          );
        }
        return AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: body),
          actions: [
            TextButton(onPressed: cancel, child: Text(tr('取消'))),
            FilledButton(onPressed: confirm, child: Text(tr('复制所选'))),
          ],
        );
      },
    ),
  );
  if (text == null ||
      !context.mounted ||
      !details.allowed ||
      details.drama.id != drama.id) {
    return;
  }
  await copyWithFeedback(context, text, tr('已复制所选文案'));
}
