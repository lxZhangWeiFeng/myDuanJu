import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/app_language_en.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => applyLanguage('zh'));

  test('chinese keeps the source text and fills arguments', () {
    applyLanguage('zh');
    expect(tr('第 {0} 集', [3]), '第 3 集');
    expect(appLocale.languageCode, 'zh');
  });

  test('english translates known text and falls back to the source', () {
    applyLanguage('en');
    expect(tr('第 {0} 集', [3]), 'Episode 3');
    expect(
      tr('看到第 {0} 集 / 共 {1} 集', [2, 10]),
      'Watched to ep. 2 / 10 episodes',
    );
    expect(tr('来自站源的分类'), '来自站源的分类');
    expect(['a', 'b'].join(tr('、')), 'a, b');
    expect(['a', 'b'].join(tr('；')), 'a; b');
    expect(appLocale.languageCode, 'en');
  });

  test('native source errors preserve Chinese prefixes and counts', () {
    applyLanguage('zh');
    for (final message in [
      'example：站源文件不完整或已损坏',
      'example：模块缺少名称',
      '一次最多导出 400 个站源，请分批导出',
      'example：一次最多导出 400 个站源，请分批导出',
    ]) {
      expect(trNativeError(message), message);
    }
  });

  test('native source errors translate reasons and dynamic export limits', () {
    applyLanguage('en');
    expect(
      trNativeError('站源文件不完整或已损坏'),
      'Source files are incomplete or damaged',
    );
    expect(
      trNativeError('example-1：站源文件不完整或已损坏'),
      'example-1: Source files are incomplete or damaged',
    );
    expect(
      trNativeError('example：模块缺少名称'),
      'example: The source manifest is missing a name',
    );
    for (final count in [1, 400, 401]) {
      final message = '一次最多导出 $count 个站源，请分批导出';
      final translated =
          'Export up to $count sources at a time. Split larger selections into batches.';
      expect(trNativeError(message), translated);
      expect(trNativeError('example：$message'), 'example: $translated');
    }
    expect(trNativeError('example：未知错误'), 'example: 未知错误');
    expect(trNativeError('示例站源：未知错误'), '示例站源：未知错误');
    expect(
      trNativeError('https://example.com/error'),
      'https://example.com/error',
    );
    expect(trNativeError('未知错误'), '未知错误');
    for (final message in ['无法读取已安装站源文件，请检查存储权限', '无法创建站源导出文件，请检查缓存目录与剩余空间']) {
      expect(trNativeError(message), isNot(message));
    }
  });

  test('danmaku options have English translations', () {
    applyLanguage('en');
    for (final message in [
      '开放弹幕源地址',
      '手动搜索改绑',
      '导入本地 XML / JSON',
      '正则屏蔽规则',
      '已设置 {0} 条正则规则',
      '同屏密度',
      '显示顶部固定弹幕',
      '显示底部固定弹幕',
      '智能归一化合并',
      '时间偏移',
      '-1 秒',
      '+1 秒',
      '复位',
      '搜索开放弹幕',
      '切回原生弹幕',
      '有 {0} 条规则语法无效，保存时会忽略',
    ]) {
      expect(
        tr(message, [3]),
        allOf(isNotEmpty, isNot(message)),
        reason: message,
      );
    }
  });

  test('switching reports whether the language changed', () {
    applyLanguage('zh');
    expect(languageSetting, 'zh');
    expect(applyLanguage('en'), isTrue);
    expect(languageSetting, 'en');
    expect(applyLanguage('en'), isFalse);
    expect(applyLanguage('zh'), isTrue);
    expect(languageSetting, 'zh');
  });

  test('placeholder substitution does not re-expand argument text', () {
    applyLanguage('en');
    expect(
      tr('{0} 集未能导出：{1}', ['{1}', 'disk full']),
      '{1} episodes couldn\'t be exported: disk full',
    );
  });

  test('english fallback episode title is not treated as a named episode', () {
    applyLanguage('en');
    final episode = Episode(const {'id': '1', 'currentEpisode': 3}, 3);
    expect(episode.title, 'Ep. 3');
    expect(episode.named, isFalse);
    expect(episode.label, 'Episode 3');
  });

  test(
    'aggregate status preserves both progress counts and translates filters',
    () {
      applyLanguage('en');
      expect(
        tr('正在搜索 {0}/{1} 个站源…', [3, 5]),
        'Searching sources: 3 of 5 complete…',
      );
      expect(
        tr('在 {0} 个站源中找到 {1} 个结果', [2, 12]),
        'Found 12 results across 2 sources',
      );
      expect(tr('全部站源 ({0})', [5]), 'All sources (5)');
      expect(tr('近 7 天'), 'Last 7 days');
      expect(tr('未看完'), 'Not finished');
    },
  );

  test('repository labels and probe results have English translations', () {
    applyLanguage('en');
    expect(tr('管理订阅源'), 'Manage repositories');
    expect(tr('来源：{0}', ['Fixture']), 'Repository: Fixture');
    expect(tr('检测到 {0} 个可用模块', [4]), 'Found 4 available modules');
  });

  test('订阅源空状态和链接填写指引有完整英文翻译', () {
    applyLanguage('en');
    for (final message in [
      '尚未配置订阅源。请点击「新增订阅源」手动添加。',
      '还没有配置在线订阅源，请先手动添加订阅源。',
      '已配置的订阅源均已停用，请在管理订阅源中启用。',
      '未指定订阅源',
      '如何填写订阅源链接',
      '可填写直接指向 index.json 的 HTTP 或 HTTPS 链接，也支持 GitHub 文件链接（blob / raw）和仓库主页链接。',
      '建议填写具体分支下 index.json 的完整地址。GitHub 文件链接会自动转换为原始文件地址，并使用多个镜像加速。',
      '填完可先点「测试连接」验证地址。测试会显示可用模块数，并在索引提供名称时自动填入空白名称。',
    ]) {
      expect(tr(message), allOf(isNotEmpty, isNot(message)), reason: message);
    }
    expect(
      tr('仅填写仓库主页（如 {0}）时，会读取 HEAD/index.json，不使用 CDN 镜像。', [
        'https://github.com/owner/repo',
      ]),
      'A repository homepage such as https://github.com/owner/repo loads HEAD/index.json without CDN mirrors.',
    );
  });

  test('accessibility and glass settings have English translations', () {
    applyLanguage('en');
    expect(tr('关怀大字模式'), 'Large text mode');
    expect(tr('快捷键速查'), 'Keyboard shortcut guide');
    for (final message in [
      '放大界面文字，最高可达两倍',
      '毛玻璃已启用',
      '播放器快捷键',
      '应用快捷键',
      '点击播放器的宽屏按钮',
      '翻页',
    ]) {
      expect(tr(message), allOf(isNotEmpty, isNot(message)), reason: message);
    }
  });

  test('aggregate comparison and route switching messages are translated', () {
    applyLanguage('en');
    expect(tr('{0} 源 · 最高 {1} 集', [3, 24]), '3 sources · Up to 24 episodes');
    expect(
      tr('目标站源没有第 {0} 集，已切到第 {1} 集', [8, 7]),
      'Episode 8 is unavailable on this source. Switched to episode 7.',
    );
    expect(tr('站源测速排行'), 'Source speed ranking');
    expect(tr('搜索更多站源'), 'Search more sources');
  });

  test('episode skipping and subtitle settings are translated', () {
    applyLanguage('en');
    expect(tr('片尾长度 · {0} 秒', [12]), 'Outro length · 12 s');
    expect(tr('离线双语字幕'), 'Offline bilingual subtitles');
    expect(tr('单集循环'), 'Repeat episode');
  });

  test('cast controls and tap-to-pause settings have English translations', () {
    applyLanguage('en');
    for (final message in [
      '单击屏幕暂停/播放',
      '横屏和平板播放时单击画面暂停或继续播放；关闭时单击仅显示或隐藏播控',
      '切换设备',
      '暂时无法读取设备音量',
      '设备不支持音量控制',
      '快退 15 秒',
      '快进 15 秒',
    ]) {
      expect(tr(message), allOf(isNotEmpty, isNot(message)), reason: message);
    }
    expect(tr('共 {0} 集', [24]), '24 episodes');
  });

  test('english texts keep every placeholder they use', () {
    final placeholder = RegExp(r'\{\d+\}');
    for (final MapEntry(:key, :value) in englishTexts.entries) {
      final source = placeholder.allMatches(key).map((m) => m[0]).toSet();
      final target = placeholder.allMatches(value).map((m) => m[0]).toSet();
      expect(source.containsAll(target), isTrue, reason: key);
    }
  });

  test('channel review messages have English translations', () {
    applyLanguage('en');
    for (final message in [
      '已结束',
      '查看回复的原消息',
      '收起音频',
      '当前用户不可浏览此频道',
      '仅管理员可管理 Telegram 订阅',
      '批量加入结果',
      '媒体尚未就绪，请刷新后重试',
    ]) {
      expect(tr(message), allOf(isNotEmpty, isNot(message)), reason: message);
    }
    expect(tr('{0} 次浏览', [42]), '42 views');
    expect(
      tr('成功 {0}，待审核 {1}，失败 {2}', [2, 1, 3]),
      'Joined 2, pending approval 1, failed 3',
    );
  });

  test(
    'review fixes and offline translation messages have English translations',
    () {
      applyLanguage('en');
      for (final message in [
        '本集暂不支持原生弹幕',
        '仅 Wi-Fi 下载已暂停',
        '移动网络下暂停活动下载，并拦截新建或恢复下载任务',
        '起播时画面长时间没有进度',
        '允许使用移动网络下载模型',
        '正在准备离线翻译模型…',
        '当前无网络连接，无法下载离线翻译模型',
        '当前非 Wi-Fi 网络，首次下载离线翻译模型需连接 Wi-Fi 或允许使用移动网络',
        '离线翻译模型下载失败，请检查网络后重试',
        '离线模型不可用，请检查网络后重试',
      ]) {
        expect(tr(message), allOf(isNotEmpty, isNot(message)), reason: message);
      }
      expect(
        tr('读取原密码失败，请重新输入密码或清除配置：{0}', ['keychain locked']),
        'Failed to read the saved password. Re-enter it or clear the configuration: keychain locked',
      );
    },
  );
}
