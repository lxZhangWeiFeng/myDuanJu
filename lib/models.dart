import 'dart:collection';
import 'dart:convert';

import 'app_language.dart';

const hongguoSourceId = 'hongguo';

bool validSourceId(String id) => RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(id);

class SourceSite {
  const SourceSite(
    this.id,
    this.name,
    this.description, {
    this.group = '',
    this.groupLabel = '',
    this.entryLabel = '',
    this.available = true,
    this.pagedSearch = false,
    this.searchSuggestions = false,
    this.recommends = false,
    this.danmaku = false,
    this.devices = false,
    this.account = false,
    this.metadata = false,
    this.seasons = false,
    this.adult = false,
    this.vipPrompt = true,
  });
  factory SourceSite.fromJson(Map<String, dynamic> json) => SourceSite(
    json['id'] as String? ?? '',
    json['name'] as String? ?? '',
    json['description'] as String? ?? '',
    group: json['group'] as String? ?? '',
    groupLabel: json['groupName'] as String? ?? '',
    entryLabel: json['entryName'] as String? ?? '',
    available: json['available'] == true,
    pagedSearch: json['search'] == true,
    searchSuggestions: json['suggestions'] == true,
    recommends: json['recommendations'] == true,
    danmaku: json['danmaku'] == true,
    devices: json['devices'] == true,
    account: json['account'] == true,
    metadata: json['metadata'] == true,
    seasons: json['seasons'] == true,
    adult: json['adult'] == true,
    vipPrompt: json['vipPrompt'] != false,
  );
  final String id;
  final String name;
  final String description;
  final String group;
  final String groupLabel;
  final String entryLabel;
  final bool available;
  final bool pagedSearch;
  final bool searchSuggestions;
  final bool recommends;
  final bool danmaku;
  final bool devices;
  final bool account;
  final bool metadata;
  final bool seasons;
  final bool adult;
  final bool vipPrompt;
  bool get onlineSearch => pagedSearch;
  String get groupId => group.isEmpty ? id : group;
  String get groupName => groupLabel.isEmpty ? name : groupLabel;
  String get entryName => entryLabel.isEmpty ? name : entryLabel;

  static List<SourceSite> _installed = const [];
  static List<String> _order = const [];
  static List<SourceSite> _all = const [];
  static List<SourceSite> _available = const [];
  static int _revision = 0;

  static int get revision => _revision;

  static void install(Iterable<SourceSite> sites) {
    _installed = List.unmodifiable(sites.where((site) => site.id.isNotEmpty));
    _arrange();
    _revision++;
  }

  static void arrange(Iterable<String> order) {
    _order = List.unmodifiable(order);
    _arrange();
  }

  static void _arrange() {
    int rank(SourceSite site) {
      final index = _order.indexOf(site.id);
      return index < 0 ? _order.length + _installed.indexOf(site) : index;
    }

    _all = List.unmodifiable(
      [..._installed]..sort((a, b) => rank(a).compareTo(rank(b))),
    );
    _available = List.unmodifiable(_all.where((site) => site.available));
  }

  static List<SourceSite> get allValues => _all;
  static List<SourceSite> get values => _available;
  static bool isAvailable(String id) => _available.any((site) => site.id == id);
  static bool isKnown(String id) => _all.any((site) => site.id == id);
  static bool isAdult(String id) =>
      _all.any((site) => site.id == id && site.adult);
  static SourceSite byId(String id) => _all.firstWhere(
    (site) => site.id == id,
    orElse: () => SourceSite(id, id, '', available: false),
  );
}

class SourceGroup {
  const SourceGroup(this.id, this.name, this.sources);
  final String id;
  final String name;
  final List<SourceSite> sources;

  static List<SourceGroup> fromSources(Iterable<SourceSite> sources) {
    final groups = <String, List<SourceSite>>{};
    for (final source in sources) {
      (groups[source.groupId] ??= []).add(source);
    }
    return [
      for (final group in groups.entries)
        SourceGroup(group.key, group.value.first.groupName, group.value),
    ];
  }
}

class CatalogFilterOption {
  const CatalogFilterOption(this.value, this.name);
  final String value;
  final String name;
  factory CatalogFilterOption.fromJson(Map<String, dynamic> json) =>
      switch (json) {
        {'value': final String value, 'name': final String name} =>
          CatalogFilterOption(value, name),
        _ => const CatalogFilterOption('', ''),
      };
  @override
  bool operator ==(Object other) =>
      other is CatalogFilterOption &&
      value == other.value &&
      name == other.name;
  @override
  int get hashCode => Object.hash(value, name);
}

class CatalogFilter {
  CatalogFilter(this.key, this.name, List<CatalogFilterOption> options)
    : options = List.unmodifiable(options);
  final String key;
  final String name;
  final List<CatalogFilterOption> options;
  factory CatalogFilter.fromJson(Map<String, dynamic> json) => CatalogFilter(
    json['key'] is String ? json['key'] as String : '',
    json['name'] is String ? json['name'] as String : '',
    [
      if (json['options'] case final List options)
        for (final option in options)
          if (option case {
            'value': final String value,
            'name': final String name,
          })
            CatalogFilterOption(value, name),
    ],
  );
  @override
  bool operator ==(Object other) =>
      other is CatalogFilter &&
      key == other.key &&
      name == other.name &&
      options.length == other.options.length &&
      options.indexed.every((entry) => entry.$2 == other.options[entry.$1]);
  @override
  int get hashCode => Object.hash(key, name, Object.hashAll(options));
}

class CatalogCategories extends ListBase<CatalogCategory> {
  CatalogCategories(List<CatalogCategory> items, {required this.includeAll})
    : _items = List.unmodifiable(items);
  final List<CatalogCategory> _items;
  final bool includeAll;
  @override
  int get length => _items.length;
  @override
  set length(int value) =>
      throw UnsupportedError('CatalogCategories is immutable');
  @override
  CatalogCategory operator [](int index) => _items[index];
  @override
  void operator []=(int index, CatalogCategory value) =>
      throw UnsupportedError('CatalogCategories is immutable');
}

class CatalogCategory {
  const CatalogCategory(
    this.id,
    this.name, {
    this.local = false,
    this.children = const [],
    this.selectable = true,
    this.layout = '',
    this.group = '',
    this.filters = const [],
  });
  static const all = CatalogCategory('', '全部');
  final String id;
  final String name;
  final bool local;
  final List<CatalogCategory> children;
  final bool selectable;
  final String layout;
  final String group;
  final List<CatalogFilter> filters;
  bool get isContainer => !selectable;
  CatalogCategory? child(String id) =>
      children.where((item) => item.id == id).firstOrNull;
  CatalogCategory? findDescendant(String id) {
    for (final child in children) {
      if (child.id == id) return child;
      final found = child.findDescendant(id);
      if (found != null) return found;
    }
    return null;
  }

  CatalogCategory? get firstSelectable {
    if (selectable) return this;
    for (final child in children) {
      final found = child.firstSelectable;
      if (found != null) return found;
    }
    return null;
  }

  int get maxDepth => children.isEmpty
      ? 1
      : 1 +
            children
                .map((child) => child.maxDepth)
                .reduce((first, second) => first > second ? first : second);
  factory CatalogCategory.fromJson(
    Map<String, dynamic> json, {
    int depth = 1,
  }) => CatalogCategory(
    json['id'] as String? ?? '',
    json['name'] as String? ?? '全部',
    selectable: json['selectable'] as bool? ?? true,
    layout: json['layout'] as String? ?? '',
    group: json['group'] as String? ?? '',
    filters: List.unmodifiable([
      if (json['filters'] case final List filters)
        for (final filter in filters)
          if (filter case {
            'key': final String key,
            'name': final String name,
            'options': final List options,
          })
            CatalogFilter.fromJson({
              'key': key,
              'name': name,
              'options': options,
            }),
    ]),
    children: depth >= 3
        ? const []
        : List.unmodifiable([
            for (final child in json['children'] as List? ?? const [])
              if (child case {'id': String _, 'name': String _})
                CatalogCategory.fromJson(
                  Map<String, dynamic>.from(child),
                  depth: depth + 1,
                ),
          ]),
  );
}

class CatalogCategoryMeta {
  const CatalogCategoryMeta({
    this.id = '',
    this.name = '',
    this.group = '',
    this.layout = '',
    this.cover = '',
    this.remark = '',
  });
  final String id;
  final String name;
  final String group;
  final String layout;
  final String cover;
  final String remark;
  factory CatalogCategoryMeta.fromJson(Map<String, dynamic> json) =>
      CatalogCategoryMeta(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        group: json['group'] as String? ?? '',
        layout: json['layout'] as String? ?? '',
        cover: json['cover'] as String? ?? json['coverUrl'] as String? ?? '',
        remark: json['remark'] as String? ?? '',
      );
}

int intValue(Object? value) =>
    value is num ? value.toInt() : int.tryParse('$value') ?? 0;

class Drama {
  const Drama({
    required this.id,
    required this.source,
    required this.title,
    this.sourceId = '',
    this.description = '',
    this.cover = '',
    this.episodes = 0,
    this.category = '',
    bool? vip,
    this.heat = '',
    this.views = '',
    this.onlineDate = '',
    this.score = '',
    this.tags = const [],
    this.releaseStatus = '',
    this.badge = '',
    this.remark = '',
    this.kind = '',
    this.layout = '',
    this.open = '',
    this.childCategory = '',
    this.childLayout = '',
  }) : vipStatus = vip;
  final String id;
  final String source;
  final String sourceId;
  final String title;
  final String description;
  final String cover;
  final int episodes;
  final String category;
  final bool? vipStatus;
  bool get vip => vipStatus == true;
  final String heat;
  final String views;
  final String onlineDate;
  final String score;
  final List<String> tags;
  final String releaseStatus;
  final String badge;
  final String remark;
  final String kind;
  final String layout;
  final String open;
  final String childCategory;
  final String childLayout;
  bool get isCollection => open == 'collection' && childCategory.isNotEmpty;
  bool get opensDirectPlay => open == 'play';
  String get releaseLabel => switch (releaseStatus) {
    'finished' || 'completed' => tr('已完结'),
    'ongoing' => tr('连载中'),
    _ => tr('状态未知'),
  };

  factory Drama.fromJson(Map<String, dynamic> json) => Drama(
    id: json['id'] as String? ?? '',
    source: json['source'] as String? ?? 'hongguo',
    sourceId: json['sourceId'] as String? ?? '',
    title: json['title'] as String? ?? '短剧',
    description: json['description'] as String? ?? '',
    cover: json['cover'] as String? ?? '',
    episodes: intValue(json['episodes']),
    category: json['category'] as String? ?? '',
    vip: json['vip'] == true
        ? true
        : json['vip'] == false &&
              (json['source'] != 'huangdou' ||
                  intValue(json['metadataSchema']) >= 1)
        ? false
        : null,
    heat: json['heat']?.toString() ?? '',
    views: json['views']?.toString() ?? '',
    onlineDate: json['onlineDate'] as String? ?? '',
    score: json['score'] as String? ?? '',
    tags: (json['tags'] as List? ?? const []).whereType<String>().toList(),
    releaseStatus: json['releaseStatus'] as String? ?? '',
    badge: json['badge'] as String? ?? '',
    remark: json['remark'] as String? ?? '',
    kind: json['kind'] as String? ?? '',
    layout: json['layout'] as String? ?? '',
    open: json['open'] as String? ?? '',
    childCategory: json['childCategory'] as String? ?? '',
    childLayout: json['childLayout'] as String? ?? '',
  );
  Map<String, dynamic> toJson() => {
    'metadataSchema': 1,
    'id': id,
    'source': source,
    'sourceId': sourceId,
    'title': title,
    'description': description,
    'cover': cover,
    'episodes': episodes,
    'category': category,
    'vip': vipStatus,
    'heat': heat,
    'views': views,
    'onlineDate': onlineDate,
    'score': score,
    'tags': tags,
    'releaseStatus': releaseStatus,
    'badge': badge,
    if (remark.isNotEmpty) 'remark': remark,
    if (kind.isNotEmpty) 'kind': kind,
    if (layout.isNotEmpty) 'layout': layout,
    if (open.isNotEmpty) 'open': open,
    if (childCategory.isNotEmpty) 'childCategory': childCategory,
    if (childLayout.isNotEmpty) 'childLayout': childLayout,
  };

  Drama merge(Drama fresh) {
    if (id != fresh.id) return fresh;
    const genericCategories = {
      '短剧',
      '真人剧',
      '漫剧',
      'AI剧',
      'AI 剧',
      'AI短剧',
      'AI 短剧',
      'AI漫剧',
      'AI 漫剧',
    };
    return Drama(
      id: id,
      source: fresh.source.isEmpty ? source : fresh.source,
      sourceId: fresh.sourceId.isEmpty ? sourceId : fresh.sourceId,
      title: fresh.title.isEmpty || fresh.title == '短剧' ? title : fresh.title,
      description: fresh.description.isEmpty ? description : fresh.description,
      cover: fresh.cover.isEmpty || _sameImage(cover, fresh.cover)
          ? cover
          : fresh.cover,
      episodes: fresh.episodes > 0 ? fresh.episodes : episodes,
      category:
          fresh.category.isEmpty ||
              genericCategories.contains(fresh.category) &&
                  category.isNotEmpty &&
                  !genericCategories.contains(category)
          ? category
          : fresh.category,
      vip: fresh.vipStatus ?? vipStatus,
      heat: fresh.heat.isEmpty ? heat : fresh.heat,
      views: fresh.views.isEmpty ? views : fresh.views,
      onlineDate: fresh.onlineDate.isEmpty ? onlineDate : fresh.onlineDate,
      score: fresh.score.isEmpty ? score : fresh.score,
      tags: fresh.tags.isEmpty ? tags : fresh.tags,
      releaseStatus:
          fresh.releaseStatus.isEmpty || fresh.releaseStatus == 'unknown'
          ? releaseStatus
          : fresh.releaseStatus,
      badge: fresh.badge.isEmpty ? badge : fresh.badge,
      remark: fresh.remark.isEmpty ? remark : fresh.remark,
      kind: fresh.kind.isEmpty ? kind : fresh.kind,
      layout: fresh.layout.isEmpty ? layout : fresh.layout,
      open: fresh.open.isEmpty ? open : fresh.open,
      childCategory: fresh.childCategory.isEmpty
          ? childCategory
          : fresh.childCategory,
      childLayout: fresh.childLayout.isEmpty ? childLayout : fresh.childLayout,
    );
  }
}

bool _sameImage(String a, String b) {
  if (a.isEmpty) return false;
  final left = Uri.tryParse(a);
  final right = Uri.tryParse(b);
  return left != null &&
      right != null &&
      left.hasAuthority &&
      left.host == right.host &&
      left.path == right.path;
}

class Episode {
  Episode(this.raw, int fallback)
    : id = raw['id'] as String? ?? '',
      title = raw['title'] as String? ?? tr('第{0}集', [fallback]),
      number = intValue(raw['currentEpisode']) > 0
          ? intValue(raw['currentEpisode'])
          : fallback,
      vip = raw['vip'] == true,
      vertical = raw['vertical'] as bool?,
      audio = raw['mediaType'] == 'audio';
  final Map<String, dynamic> raw;
  final String id;
  final String title;
  final int number;
  final bool vip;
  final bool? vertical;
  final bool audio;

  static final _numbered = RegExp(
    r'^(第|ep\.?|e)?\s*\d+\s*[集章话話回期节節]?$',
    caseSensitive: false,
  );

  bool get named {
    final text = title.trim();
    return text.isNotEmpty && !_numbered.hasMatch(text);
  }

  String get label => named ? title.trim() : tr('第 {0} 集', [number]);
}

bool episodesNamed(List<Episode> episodes) =>
    episodes.where((episode) => episode.named).length * 2 > episodes.length;

class DramaDetail {
  DramaDetail(
    this.drama,
    this.episodes, {
    this.warning = '',
    this.seasons = const [],
  });
  final Drama drama;
  final List<Episode> episodes;
  final String warning;
  final List<DramaSeason> seasons;

  DramaSeason? get nextSeason {
    final index = seasons.indexWhere((season) => season.drama.id == drama.id);
    return index < 0 || index + 1 >= seasons.length ? null : seasons[index + 1];
  }

  factory DramaDetail.fromJson(Map<String, dynamic> json) {
    final rows = json['chapters'] as List? ?? const [];
    return DramaDetail(
      Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
      [
        for (var i = 0; i < rows.length; i++)
          Episode(Map<String, dynamic>.from(rows[i] as Map), i + 1),
      ],
      warning: json['warning'] as String? ?? '',
    );
  }
}

class DramaSeason {
  const DramaSeason({required this.number, required this.drama});
  final int number;
  final Drama drama;

  String get label => tr('第{0}季', [number]);

  bool get upcoming {
    final date = DateTime.tryParse(drama.onlineDate);
    if (date == null) return drama.episodes == 0;
    final now = DateTime.now();
    return date.isAfter(DateTime(now.year, now.month, now.day));
  }

  String? get onlineLabel {
    final date = DateTime.tryParse(drama.onlineDate);
    if (date == null) return null;
    String two(int value) => value.toString().padLeft(2, '0');
    final day = '${two(date.month)}-${two(date.day)}';
    return upcoming ? tr('{0} 待上线', [day]) : tr('{0} 上线', [day]);
  }

  factory DramaSeason.fromJson(Map<String, dynamic> json) => DramaSeason(
    number: json['number'] as int? ?? 0,
    drama: Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
  );
}

class CatalogPage {
  CatalogPage(
    this.items, {
    this.categories = const [],
    this.hasMore = false,
    this.warning = '',
    this.note = '',
    this.layout = '',
    this.categoryMeta,
    this.page = 1,
    this.fresh = false,
  });
  final List<Drama> items;
  final List<CatalogCategory> categories;
  final bool hasMore;
  final String warning;
  final String note;
  final String layout;
  final CatalogCategoryMeta? categoryMeta;
  final int page;
  final bool fresh;
  factory CatalogPage.fromJson(Map<String, dynamic> json) => CatalogPage(
    [
      for (final row in json['items'] as List? ?? const [])
        Drama.fromJson(Map<String, dynamic>.from(row as Map)),
    ],
    categories: [
      for (final row in json['categories'] as List? ?? const [])
        CatalogCategory.fromJson(Map<String, dynamic>.from(row as Map)),
    ],
    hasMore: json['hasMore'] == true,
    warning: json['warning'] as String? ?? '',
    note: json['note'] as String? ?? '',
    layout: json['layout'] as String? ?? '',
    categoryMeta: json['categoryMeta'] == null
        ? null
        : CatalogCategoryMeta.fromJson(
            Map<String, dynamic>.from(json['categoryMeta'] as Map),
          ),
    page: intValue(json['page']) > 0 ? intValue(json['page']) : 1,
    fresh: json['fresh'] == true,
  );
}

class PlaybackPlan {
  const PlaybackPlan({
    required this.url,
    this.decryptedUrl = '',
    this.headers = const {},
    this.decryptionKey = '',
    this.quality = 0,
    this.qualities = const [],
    this.session = '',
    this.danmakuId = '',
    this.danmakuLocal = false,
    this.hasPreview = false,
    this.prefetchedBytes = 0,
    this.expiresAt = 0,
    this.routeIndex = 0,
    this.routeCount = 1,
    this.local = false,
  });
  final String url;
  final String decryptedUrl;
  final Map<String, String> headers;
  final String decryptionKey;
  final int quality;
  final List<int> qualities;
  final String session;
  final String danmakuId;
  final bool danmakuLocal;
  final bool hasPreview;
  final int prefetchedBytes;
  final int expiresAt;
  final int routeIndex;
  final int routeCount;
  final bool local;
  bool get hasDanmaku => session.isNotEmpty && danmakuId.isNotEmpty;
  bool get hasAlternative => session.isNotEmpty && routeIndex + 1 < routeCount;
  String get decryptedOrRawUrl => decryptedUrl.isNotEmpty ? decryptedUrl : url;
  factory PlaybackPlan.fromJson(Map<String, dynamic> json) => PlaybackPlan(
    url: json['url'] as String? ?? '',
    decryptedUrl: json['decryptedUrl'] as String? ?? '',
    local: json['local'] == true,
    headers: (json['headers'] as Map? ?? {}).map(
      (key, value) => MapEntry(key.toString(), value.toString()),
    ),
    decryptionKey: json['decryptionKey'] as String? ?? '',
    quality: intValue(json['quality']),
    qualities: (json['qualities'] as List? ?? []).map(intValue).toSet().toList()
      ..sort((a, b) => b.compareTo(a)),
    session: json['session'] as String? ?? '',
    danmakuId: json['danmakuId'] as String? ?? '',
    danmakuLocal: json['danmakuLocal'] == true,
    hasPreview: json['hasPreview'] == true,
    prefetchedBytes: intValue(json['prefetchedBytes']),
    expiresAt: intValue(json['expiresAt']),
    routeIndex: intValue(json['routeIndex']),
    routeCount: intValue(json['routeCount']) > 0
        ? intValue(json['routeCount'])
        : 1,
  );
}

class WatchEntry {
  WatchEntry({
    required this.drama,
    required this.episode,
    required this.position,
    required this.duration,
    required this.updatedAt,
  });
  final Drama drama;
  final int episode;
  final double position;
  final double duration;
  final DateTime updatedAt;
  bool get finished => duration > 1 && position >= duration - 1;
  Map<String, dynamic> toJson() => {
    'drama': drama.toJson(),
    'episode': episode,
    'position': position,
    'duration': duration,
    'updatedAt': updatedAt.toIso8601String(),
  };
  factory WatchEntry.fromJson(Map<String, dynamic> json) => WatchEntry(
    drama: Drama.fromJson(Map<String, dynamic>.from(json['drama'] as Map)),
    episode: intValue(json['episode']),
    position: (json['position'] as num?)?.toDouble() ?? 0,
    duration: (json['duration'] as num?)?.toDouble() ?? 0,
    updatedAt:
        DateTime.tryParse(json['updatedAt'].toString()) ?? DateTime(2000),
  );
}

class DownloadJob {
  const DownloadJob({
    required this.id,
    required this.drama,
    required this.episode,
    required this.state,
    this.bytes = 0,
    this.total = 0,
    this.progress = 0,
    this.quality = 0,
    this.actualQuality = 0,
    this.error = '',
    this.created = 0,
    this.revision = 0,
    this.archived = false,
    this.durationMs = 0,
    this.danmakuCached = false,
    this.danmakuCount = 0,
  });
  final int created;
  final int revision;
  final bool archived;
  final int durationMs;
  final bool danmakuCached;
  final int danmakuCount;
  final String id;
  final Drama drama;
  final Episode episode;
  final String state;
  final int bytes;
  final int total;
  final double progress;
  final int quality;
  final int actualQuality;
  final String error;
  bool get completed => state == 'completed';
  bool get active => state == 'queued' || state == 'downloading';
  bool get resumable => state == 'paused' || state == 'failed';
  bool get converting => state == 'converting';
  String get stateLabel => switch (state) {
    'queued' => tr('等待下载'),
    'downloading' => tr('正在下载'),
    'converting' => tr('正在处理'),
    'paused' => tr('已暂停'),
    'failed' => tr('下载失败'),
    'completed' => tr('已下载'),
    'removing' => tr('正在取消'),
    _ => tr('等待更新'),
  };
  factory DownloadJob.fromJson(Map<String, dynamic> value) => DownloadJob(
    id: value['id'] as String? ?? '',
    drama: Drama.fromJson(Map<String, dynamic>.from(value['drama'] as Map)),
    episode: Episode(
      Map<String, dynamic>.from(value['chapter'] as Map),
      intValue(value['index']),
    ),
    state: value['state'] as String? ?? 'failed',
    bytes: intValue(value['bytes']),
    total: intValue(value['total']),
    progress: ((value['progress'] as num?)?.toDouble() ?? 0).clamp(0, 1),
    quality: intValue(value['quality']),
    actualQuality: intValue(value['actualQuality']),
    error: value['error'] as String? ?? '',
    created: intValue(value['created']),
    revision: intValue(value['revision']),
    archived: value['archived'] == true,
    durationMs: intValue(value['durationMs']),
    danmakuCached: value['danmakuCached'] == true,
    danmakuCount: intValue(value['danmakuCount']),
  );
}

typedef DownloadConversion = ({
  String input,
  String key,
  String output,
  bool direct,
});
String normalizeCastUdn(String udn) => udn.trim().toLowerCase();

typedef CastDevice = ({String id, String udn, String name, bool hasVolume});
typedef CastPlayResult = ({String name, String mode, bool vpnWarning});
typedef CastNextResult = ({bool supported, String mode});
typedef CastStatus = ({
  String state,
  String transportState,
  String mode,
  bool vpnWarning,
  bool relTimeValid,
  bool advancedToNext,
  int trackGeneration,
  double position,
  double duration,
  bool canVolume,
  int volume,
  bool volumeKnown,
  bool muted,
  bool mutedKnown,
});

class SavedCastDevice {
  const SavedCastDevice({
    required this.id,
    this.udn = '',
    required this.name,
    this.hasVolume = false,
    this.manual = false,
    required this.lastUsedAt,
  });

  final String id;
  final String udn;
  final String name;
  final bool hasVolume;
  final bool manual;
  final DateTime lastUsedAt;

  factory SavedCastDevice.fromJson(Map<String, dynamic> json) =>
      SavedCastDevice(
        id: json['id'] as String? ?? '',
        udn: json['udn'] as String? ?? '',
        name: json['name'] as String? ?? '',
        hasVolume: json['hasVolume'] == true,
        manual: json['manual'] == true,
        lastUsedAt:
            DateTime.tryParse('${json['lastUsedAt']}') ?? DateTime(2000),
      );

  Map<String, Object> toJson() => {
    'id': id,
    'udn': udn,
    'name': name,
    'hasVolume': hasVolume,
    'manual': manual,
    'lastUsedAt': lastUsedAt.toIso8601String(),
  };

  CastDevice toCastDevice() =>
      (id: id, udn: udn, name: name, hasVolume: hasVolume);
}

List<Map<String, dynamic>> readJsonList(String? value) {
  try {
    return (jsonDecode(value ?? '[]') as List)
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  } catch (_) {
    return [];
  }
}
