import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'catalog_sort.dart';
import 'core_bridge.dart';
import 'danmaku_filters.dart';
import 'danmaku_models.dart';
import 'models.dart';
import 'playback_preferences.dart';

export 'danmaku_filters.dart' show normalizeDanmakuMergeKey;

enum DanmakuOrigin { native, open, local }

class DanmakuController extends ChangeNotifier {
  DanmakuController(this.repository, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final AppRepository repository;
  final DateTime Function() _now;
  final _pages = <int, DanmakuPage>{};
  final _failures = <int, DateTime>{};
  PlaybackPlan? _plan;
  int _generation = 0;
  int? _pendingStart;
  bool _closed = false;
  bool _enabled = true;
  bool _available = false;
  bool _foreground = true;
  bool _playing = false;
  bool _buffering = false;
  bool _seeking = false;
  int positionMs = 0;
  int durationMs = 0;
  double rate = 1;
  int motionRevision = 0;
  int dataRevision = 0;
  List<DanmakuItem> items = const [];
  DanmakuMerge _merge = DanmakuMerge.ten;
  List<String> _words = const [];
  List<String> _normalizedWords = const [];
  int _blocked = 0;
  DateTime? _anchorTime;
  int _anchorPosition = 0;
  double _anchorRate = 1;
  bool _anchorMoving = false;

  DanmakuOrigin _origin = DanmakuOrigin.native;
  String _sourceLabel = '';
  String _serverUrl = '';
  ({String id, String title, int number, String label, bool automatic})?
  _episode;
  List<DanmakuItem> _external = const [];
  List<String> _regexRules = const [];
  List<RegExp> _regexes = const [];
  bool _smartMerge = true;
  bool _showTop = true, _showBottom = true;
  int _offsetMs = 0;
  int _bindingTicket = 0;
  bool _binding = false;
  bool _attempted = false;
  bool _sourceFailed = false;
  bool _noMatch = false;
  int layoutRevision = 0;
  List<double> densityCurve = const [];

  bool get enabled => _enabled;
  bool get hasNative => _plan?.hasDanmaku ?? false;
  bool get supported => hasNative || _origin != DanmakuOrigin.native;
  DanmakuOrigin get origin => _origin;
  String get sourceLabel => _sourceLabel;
  String get serverUrl => _serverUrl;
  int get offsetMs => _offsetMs;
  bool get binding => _binding;

  void setEpisode({
    required String id,
    required String title,
    required int number,
    required String label,
    bool automatic = true,
  }) {
    final previous = _episode;
    final next = (
      id: id,
      title: title,
      number: number,
      label: label,
      automatic: automatic,
    );
    if (_closed || previous == next) return;
    _episode = next;
    if (previous?.id == id) return;
    _cancelBinding();
    _attempted = _sourceFailed = _noMatch = false;
    _origin = DanmakuOrigin.native;
    _sourceLabel = '';
    _external = const [];
    _offsetMs = 0;
    _rebuildItems();
    _resetMotion(layout: true);
    notifyListeners();
  }

  void setServerUrl(String value) {
    final next = normalizeDanmakuServerUrl(value) ?? '';
    if (_closed || next == _serverUrl) return;
    _serverUrl = next;
    _cancelBinding();
    _attempted = _sourceFailed = _noMatch = false;
    if (_origin == DanmakuOrigin.open) useNative(preferNative: false);
    notifyListeners();
    _autoOpen();
  }

  void _cancelBinding() {
    _bindingTicket++;
    _binding = false;
  }

  void useNative({bool preferNative = true}) {
    if (_closed) return;
    _cancelBinding();
    _attempted = preferNative;
    _sourceFailed = _noMatch = false;
    _origin = DanmakuOrigin.native;
    _sourceLabel = '';
    _external = const [];
    _rebuildItems();
    _resetMotion(layout: true);
    notifyListeners();
    _ensureWindow();
  }

  bool useLocal(String name, List<DanmakuItem> items) {
    if (_closed || _episode == null || items.isEmpty) return false;
    _cancelBinding();
    _useExternal(DanmakuOrigin.local, name, items);
    return true;
  }

  Future<List<OpenDanmakuGroup>> searchOpen(String keyword) async {
    if (_closed || _serverUrl.isEmpty) return const [];
    final url = _serverUrl;
    final episode = _episode;
    final found = await repository.openDanmakuSearch(url, keyword);
    return !_closed && url == _serverUrl && episode == _episode
        ? found
        : const [];
  }

  Future<bool> bindOpen(OpenDanmakuEpisode episode) async {
    if (_closed || _serverUrl.isEmpty || _episode == null) return false;
    final ticket = ++_bindingTicket;
    final url = _serverUrl;
    _binding = true;
    notifyListeners();
    try {
      final items = await repository.openDanmakuComments(url, episode.id);
      if (items.isEmpty) return false;
      if (!_closed && ticket == _bindingTicket) {
        _useExternal(DanmakuOrigin.open, episode.label, items);
        return true;
      }
      return false;
    } finally {
      if (!_closed && ticket == _bindingTicket) {
        _binding = false;
        notifyListeners();
      }
    }
  }

  void _useExternal(
    DanmakuOrigin source,
    String label,
    List<DanmakuItem> rows,
  ) {
    _cancel();
    _sourceFailed = _noMatch = false;
    _origin = source;
    _sourceLabel = label;
    _external = List.unmodifiable(rows.take(danmakuMaxItems));
    _enabled = true;
    _rebuildItems();
    _resetMotion(layout: true);
    notifyListeners();
  }

  void _autoOpen() {
    final episode = _episode;
    if (_closed ||
        !_enabled ||
        !_available ||
        !_foreground ||
        !_playing ||
        _buffering ||
        positionMs == 0 ||
        episode == null ||
        !episode.automatic ||
        _serverUrl.isEmpty ||
        _attempted ||
        _binding ||
        hasNative ||
        _origin != DanmakuOrigin.native) {
      return;
    }
    _attempted = _binding = true;
    final ticket = ++_bindingTicket;
    final url = _serverUrl;
    Future<void>(() async {
      if (_closed || ticket != _bindingTicket) return;
      try {
        final result = await repository.openDanmakuMatch(
          url,
          episode.title,
          episode.number,
          episode.label,
        );
        if (_closed || ticket != _bindingTicket || hasNative || !_enabled) {
          return;
        }
        if (result.best case final best?) {
          final rows = await repository.openDanmakuComments(url, best.id);
          if (!_closed && ticket == _bindingTicket && !hasNative && _enabled) {
            _useExternal(DanmakuOrigin.open, best.label, rows);
          }
        } else {
          _noMatch = true;
        }
      } catch (_) {
        if (!_closed && ticket == _bindingTicket) _sourceFailed = true;
      } finally {
        if (!_closed && ticket == _bindingTicket) {
          _binding = false;
          notifyListeners();
        }
      }
    });
    notifyListeners();
  }

  void setOffsetMs(int value) {
    final offset = value.clamp(-600000, 600000);
    if (_closed || _offsetMs == offset) return;
    _offsetMs = offset;
    _rebuildItems();
    _resetMotion(layout: true);
    notifyListeners();
  }

  void setBlockedRegexes(List<String> rules) {
    final next = normalizeDanmakuRegexes(rules);
    if (_closed || listEquals(_regexRules, next)) return;
    _regexRules = next;
    _regexes = next.map(compileDanmakuRegex).nonNulls.toList();
    _rulesChanged();
  }

  void setSmartMerge(bool enabled) {
    if (_closed || enabled == _smartMerge) return;
    _smartMerge = enabled;
    _rulesChanged();
  }

  void setVisibleModes({required bool top, required bool bottom}) {
    if (_closed || top == _showTop && bottom == _showBottom) return;
    _showTop = top;
    _showBottom = bottom;
    _rulesChanged();
  }

  void _rulesChanged() {
    _rebuildItems();
    _resetMotion(layout: true);
    notifyListeners();
  }

  bool get visible =>
      !_closed &&
      supported &&
      _enabled &&
      _available &&
      _foreground &&
      !_seeking &&
      durationMs > 0 &&
      positionMs < durationMs;
  bool get moving => visible && _playing && !_buffering;
  double get estimatedPositionMs {
    if (_seeking || !_anchorMoving || _anchorTime == null) {
      return positionMs.toDouble();
    }
    final elapsedMs = _now().difference(_anchorTime!).inMicroseconds / 1000;
    return (_anchorPosition + math.max(0.0, elapsedMs) * _anchorRate)
        .clamp(0.0, danmakuMaxDurationMs.toDouble())
        .toDouble();
  }

  bool get loading => _pendingStart != null || binding;
  bool get canRetry => _sourceFailed || visible && _failures.isNotEmpty;
  List<String> get blockedWords => _words;
  DanmakuMerge get mergeWindow => _merge;
  int get itemCount => items.fold<int>(0, (total, item) => total + item.count);
  int get blockedCount => _blocked;
  String get status {
    if (!_enabled) return tr('弹幕已关闭');
    if (_binding) return tr('正在匹配开放弹幕');
    if (_sourceFailed) return tr('开放弹幕暂不可用，可重试');
    if (_noMatch) return tr('未匹配到弹幕，请手动搜索');
    if (_origin != DanmakuOrigin.native) return tr('已载入 {0} 条弹幕', [itemCount]);
    if (_plan != null && !supported) return tr('本集暂不支持原生弹幕');
    if (canRetry) return tr('弹幕暂不可用，可重试');
    if (loading && _pages.isEmpty) return tr('正在加载弹幕');
    if (_pages.isNotEmpty) {
      if (items.isNotEmpty) {
        return _plan?.danmakuLocal == true
            ? tr('已载入 {0} 条离线弹幕', [itemCount])
            : tr('已载入 {0} 条弹幕', [itemCount]);
      }
      return _blocked > 0 ? tr('这段弹幕都被屏蔽了') : tr('这段暂无弹幕');
    }
    return tr('等待播放');
  }

  void setPlan(PlaybackPlan? plan) {
    if (_closed || identical(_plan, plan)) return;
    _cancel();
    _plan = plan;
    _pages.clear();
    _failures.clear();
    _rebuildItems();
    _seeking = false;
    _available = false;
    positionMs = durationMs = 0;
    _updateDensity();
    _resetMotion(layout: true);
    notifyListeners();
  }

  void setEnabled(bool enabled) {
    if (_closed || _enabled == enabled) return;
    _enabled = enabled;
    if (!enabled && _binding) {
      _cancelBinding();
      _attempted = false;
    }
    _cancel();
    _failures.clear();
    _pages.clear();
    _rebuildItems();
    _resetMotion(layout: true);
    notifyListeners();
    _ensureWindow();
  }

  void setBlockedWords(List<String> words) {
    if (_closed) return;
    final next = List<String>.unmodifiable(words);
    if (listEquals(next, _words)) return;
    _words = next;
    _normalizedWords = List.unmodifiable(
      next.map(normalizedSearchText).where((word) => word.isNotEmpty),
    );
    _rulesChanged();
  }

  void setMergeWindow(DanmakuMerge merge) {
    if (_closed || _merge == merge) return;
    _merge = merge;
    _rulesChanged();
  }

  void update({
    required Duration position,
    required Duration duration,
    required double speed,
    required bool playing,
    required bool buffering,
    required bool foreground,
    required bool available,
    bool discontinuity = false,
  }) {
    if (_closed) return;
    final wasVisible = visible, wasMoving = moving;
    final wasCanRetry = canRetry;
    final previousRate = rate;
    final previousDataRevision = dataRevision;
    final previousPending = _pendingStart;
    final nextPosition = position.inMilliseconds.clamp(0, danmakuMaxDurationMs);
    final nextDuration = duration.inMilliseconds;
    final normalizedDuration =
        nextDuration > 0 && nextDuration <= danmakuMaxDurationMs
        ? nextDuration
        : 0;
    final nextRate = speed.isFinite && speed > 0 ? speed : 1.0;
    if (!_enabled || !supported) {
      if (!_seeking) positionMs = nextPosition;
      durationMs = normalizedDuration;
      rate = nextRate;
      _playing = playing;
      _buffering = buffering;
      _foreground = foreground;
      _available = available;
      if (wasVisible) {
        _cancel();
        _resetMotion();
        notifyListeners();
      }
      _autoOpen();
      return;
    }
    final elapsed = _anchorTime == null
        ? 0
        : _now()
              .difference(_anchorTime!)
              .inMilliseconds
              .clamp(0, danmakuMaxDurationMs);
    final expected =
        _anchorPosition + (_anchorMoving ? elapsed * _anchorRate : 0);
    final drift = !_seeking && (nextPosition - expected).abs() > 600;
    final densityDurationChanged = normalizedDuration != durationMs;
    final durationChanged = densityDurationChanged && durationMs > 0;
    final jumped =
        !_seeking &&
        (discontinuity ||
            nextPosition < positionMs ||
            nextPosition - positionMs > 2000);
    if (durationChanged) {
      _cancel();
      _pages.clear();
      _failures.clear();
      _rebuildItems();
    } else if (jumped) {
      _cancel();
    }
    if (!_seeking) positionMs = nextPosition;
    durationMs = normalizedDuration;
    if (densityDurationChanged) _updateDensity();
    rate = nextRate;
    _playing = playing;
    _buffering = buffering;
    _foreground = foreground;
    _available = available;
    if (wasVisible && !visible) _cancel();
    if (!wasVisible && !visible) {
      if (dataRevision != previousDataRevision ||
          _pendingStart != previousPending ||
          canRetry != wasCanRetry) {
        notifyListeners();
      }
      return;
    }
    final motionChanged =
        (visible && drift) ||
        jumped ||
        durationChanged ||
        wasVisible != visible ||
        wasMoving != moving ||
        previousRate != rate;
    if (motionChanged) {
      _resetMotion(
        layout: jumped || durationChanged || (!wasVisible && visible),
      );
    }
    if (motionChanged ||
        dataRevision != previousDataRevision ||
        _pendingStart != previousPending ||
        canRetry != wasCanRetry) {
      notifyListeners();
    }
    _ensureWindow();
  }

  void beginSeek() {
    if (_closed) return;
    _cancel();
    _seeking = true;
    _resetMotion(layout: true);
    notifyListeners();
  }

  void endSeek(Duration position) {
    if (_closed) return;
    _seeking = false;
    positionMs = position.inMilliseconds.clamp(0, danmakuMaxDurationMs);
    _resetMotion(layout: true);
    notifyListeners();
    _ensureWindow();
  }

  void retry() {
    if (_closed || (!visible && !_sourceFailed)) return;
    if (_sourceFailed) {
      _attempted = _sourceFailed = false;
      _autoOpen();
    }
    _failures.clear();
    _ensureWindow();
    notifyListeners();
  }

  void _resetMotion({bool layout = false}) {
    motionRevision++;
    if (layout) layoutRevision++;
    _anchorTime = _now();
    _anchorPosition = positionMs;
    _anchorRate = rate;
    _anchorMoving = moving;
  }

  void _cancel() {
    _generation++;
    if (_pendingStart != null) {
      _pendingStart = null;
      unawaited(repository.cancelDanmaku().catchError((Object _) {}));
    }
  }

  DanmakuPage? _covering(int position) {
    DanmakuPage? found;
    for (final page in _pages.values) {
      if (page.startMs <= position &&
          position < page.nextMs &&
          (found == null || page.startMs > found.startMs)) {
        found = page;
      }
    }
    return found;
  }

  void _ensureWindow() {
    _autoOpen();
    if (!visible ||
        _buffering ||
        _pendingStart != null ||
        _origin != DanmakuOrigin.native ||
        !hasNative) {
      return;
    }
    final raw = math.max(0, positionMs - _offsetMs);
    if (raw >= durationMs) return;
    final page = _covering(raw);
    var start = raw ~/ danmakuWindowMs * danmakuWindowMs;
    if (page == null && _pages.containsKey(start)) start = raw;
    if (page != null) {
      if (!moving ||
          raw < page.nextMs - danmakuLifetimeMs ||
          page.nextMs >= durationMs ||
          _covering(page.nextMs) != null) {
        return;
      }
      start = page.nextMs;
    }
    final retryAt = _failures[start];
    if (retryAt != null && _now().isBefore(retryAt)) return;
    unawaited(_load(start));
  }

  Future<void> _load(int start) async {
    final ticket = _generation;
    final plan = _plan!;
    final duration = durationMs;
    _pendingStart = start;
    notifyListeners();
    try {
      final page = await repository.danmaku(
        plan,
        startMs: start,
        durationMs: duration,
      );
      if (_closed || ticket != _generation) return;
      if (page.episodeId != plan.danmakuId ||
          page.startMs != start ||
          page.nextMs <= start ||
          page.nextMs > duration ||
          page.items.length > 90 ||
          page.items.any(
            (item) => item.timeMs < start || item.timeMs >= page.nextMs,
          )) {
        throw FormatException(tr('弹幕时间范围无效'));
      }
      _pages[start] = page;
      _failures.remove(start);
      final nearest = _pages.keys.toList()
        ..sort(
          (a, b) => (a - positionMs).abs().compareTo((b - positionMs).abs()),
        );
      for (final key in nearest.skip(6)) {
        _pages.remove(key);
      }
      _rebuildItems();
    } catch (_) {
      if (_closed || ticket != _generation) return;
      _failures[start] = _now().add(const Duration(seconds: 15));
      while (_failures.length > 8) {
        _failures.remove(_failures.keys.first);
      }
    } finally {
      if (!_closed && ticket == _generation) {
        _pendingStart = null;
        notifyListeners();
        _ensureWindow();
      }
    }
  }

  void _rebuildItems() {
    final unique = <String, DanmakuItem>{};
    final pages = _pages.values.toList()
      ..sort((a, b) => a.startMs.compareTo(b.startMs));
    for (final page in pages) {
      for (final item in page.items) {
        unique.putIfAbsent(item.id, () => item);
      }
    }
    final sorted =
        (_origin == DanmakuOrigin.native
              ? unique.values.toList()
              : [..._external])
          ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    var blocked = 0;
    final kept = <DanmakuItem>[];
    for (final item in sorted) {
      if (_isBlocked(item.text)) {
        blocked++;
      } else if ((item.mode != DanmakuMode.top || _showTop) &&
          (item.mode != DanmakuMode.bottom || _showBottom)) {
        final time = item.timeMs + _offsetMs;
        kept.add(_offsetMs == 0 ? item : item.copyWith(timeMs: time));
      }
    }
    _blocked = blocked;
    _densityItems = kept;
    items = List.unmodifiable(_mergeItems(kept));
    _updateDensity();
    dataRevision++;
  }

  List<DanmakuItem> _densityItems = const [];

  void _updateDensity() {
    if (durationMs <= 0 || _densityItems.length < 4) {
      densityCurve = const [];
      return;
    }
    const bins = 80;
    final counts = List<int>.filled(bins, 0);
    var samples = 0;
    for (final item in _densityItems) {
      if (item.timeMs < 0 || item.timeMs >= durationMs) continue;
      counts[item.timeMs * bins ~/ durationMs] += item.count;
      samples++;
    }
    if (samples < 4) {
      densityCurve = const [];
      return;
    }
    final peak = counts.reduce(math.max);
    densityCurve = List.unmodifiable(
      counts.map((value) => math.sqrt(value / peak)),
    );
  }

  List<DanmakuItem> _mergeItems(List<DanmakuItem> source) {
    final window = _merge.seconds * 1000;
    if (window <= 0) return source;
    final merged = <DanmakuItem>[];
    final bases = <String>[];
    final starts = <(String, DanmakuMode), int>{};
    final slots = <(String, DanmakuMode), int>{};
    for (final item in source) {
      final normalized = _smartMerge
          ? normalizeDanmakuMergeKey(item.text)
          : item.text;
      final key = (normalized.isEmpty ? item.text : normalized, item.mode);
      final slot = slots[key];
      final start = starts[key];
      if (slot != null && start != null && item.timeMs - start < window) {
        final previous = merged[slot];
        final count = previous.count + 1;
        merged[slot] = previous.copyWith(
          id: '${bases[slot]}#$count',
          count: count,
        );
        continue;
      }
      slots[key] = merged.length;
      starts[key] = item.timeMs;
      bases.add(item.id);
      merged.add(item);
    }
    return merged;
  }

  bool _isBlocked(String text) {
    if (_regexes.isNotEmpty) {
      final capped = String.fromCharCodes(text.runes.take(120));
      if (_regexes.any((pattern) => pattern.hasMatch(capped))) return true;
    }
    if (_normalizedWords.isEmpty) return false;
    final normalized = normalizedSearchText(text);
    if (normalized.isEmpty) return false;
    for (final word in _normalizedWords) {
      if (normalized.contains(word)) return true;
    }
    return false;
  }

  @override
  void dispose() {
    _closed = true;
    _cancelBinding();
    _cancel();
    super.dispose();
  }
}
