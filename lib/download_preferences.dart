import 'app_language.dart';

class DownloadPreferences {
  const DownloadPreferences({
    this.quality = 0,
    this.includeVip = false,
    this.downloadDanmaku = true,
    this.wifiOnly = false,
    this.hlsConcurrency = 6,
    this.speedLimitKBps = 0,
  });
  static const qualities = [0, 1080, 720, 480];
  final int quality;
  final bool includeVip;
  final bool downloadDanmaku;
  final bool wifiOnly;
  final int hlsConcurrency;
  final int speedLimitKBps;
  String get qualityLabel => quality == 0 ? tr('自动 · 优先高清') : '${quality}P';

  DownloadPreferences copyWith({
    int? quality,
    bool? includeVip,
    bool? downloadDanmaku,
    bool? wifiOnly,
    int? hlsConcurrency,
    int? speedLimitKBps,
  }) => DownloadPreferences(
    quality: quality ?? this.quality,
    includeVip: includeVip ?? this.includeVip,
    downloadDanmaku: downloadDanmaku ?? this.downloadDanmaku,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    hlsConcurrency: (hlsConcurrency ?? this.hlsConcurrency).clamp(1, 8),
    speedLimitKBps: (speedLimitKBps ?? this.speedLimitKBps).clamp(0, 102400),
  );

  factory DownloadPreferences.fromJson(Map<String, dynamic> json) {
    final quality = json['quality'] ?? 0;
    final includeVip = json['includeVip'] ?? false;
    final downloadDanmaku = json['downloadDanmaku'] ?? true;
    final wifiOnly = json['wifiOnly'] ?? false;
    final hlsConcurrency = json['hlsConcurrency'] ?? 6;
    final speedLimitKBps = json['speedLimitKBps'] ?? 0;
    if (quality is! int ||
        !qualities.contains(quality) ||
        includeVip is! bool ||
        downloadDanmaku is! bool ||
        wifiOnly is! bool ||
        hlsConcurrency is! int ||
        speedLimitKBps is! int) {
      throw FormatException(tr('下载偏好无效'));
    }
    return DownloadPreferences(
      quality: quality,
      includeVip: includeVip,
      downloadDanmaku: downloadDanmaku,
      wifiOnly: wifiOnly,
      hlsConcurrency: hlsConcurrency.clamp(1, 8),
      speedLimitKBps: speedLimitKBps.clamp(0, 102400),
    );
  }

  Map<String, dynamic> toJson() => {
    'quality': quality,
    'includeVip': includeVip,
    'downloadDanmaku': downloadDanmaku,
    'wifiOnly': wifiOnly,
    'hlsConcurrency': hlsConcurrency,
    'speedLimitKBps': speedLimitKBps,
  };
}
