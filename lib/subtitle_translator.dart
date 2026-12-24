import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'subtitle_parser.dart';

class SubtitleTranslationWindow {
  SubtitleTranslationWindow(
    this.translate,
    this.onUpdate, {
    this.radius = const Duration(minutes: 2),
    this.batchSize = 8,
  });

  final Future<String?> Function(String text) translate;
  final VoidCallback onUpdate;
  final Duration radius;
  final int batchSize;
  final _cache = <String, String?>{};
  List<String> _pending = const [];
  Timer? _timer;
  Duration? _center;
  Duration? _offset;
  bool _working = false;
  bool _closed = false;

  String? cached(String text) => _cache[text];

  void update(SubtitleTimeline timeline, Duration position, Duration offset) {
    if (_closed) return;
    final center = _center;
    if (center != null &&
        (position - center).abs() < const Duration(seconds: 2) &&
        offset == _offset) {
      return;
    }
    _center = position;
    _offset = offset;
    final time = position - offset;
    int distance(SubtitleCue cue) => time < cue.start
        ? (cue.start - time).inMilliseconds
        : time >= cue.end
        ? (time - cue.end).inMilliseconds + 1
        : 0;
    final nearby =
        timeline.window(position, radius: radius, offset: offset).toList()
          ..sort((a, b) => distance(a).compareTo(distance(b)));
    _pending = {
      for (final cue in nearby) cue.text,
    }.where((text) => !_cache.containsKey(text)).take(240).toList();
    _schedule();
  }

  void _schedule() {
    if (_closed || _working || _pending.isEmpty) return;
    _timer ??= Timer(const Duration(milliseconds: 20), () {
      _timer = null;
      unawaited(_batch());
    });
  }

  Future<void> _batch() async {
    _working = true;
    var changed = false;
    try {
      for (var i = 0; i < batchSize && !_closed && _pending.isNotEmpty; i++) {
        final text = _pending.removeAt(0);
        if (_cache.containsKey(text)) continue;
        String? result;
        try {
          result = await translate(text);
        } catch (_) {}
        if (_closed) break;
        _cache[text] = result;
        if (_cache.length > 600) _cache.remove(_cache.keys.first);
        changed |= result != null;
      }
    } finally {
      _working = false;
      if (!_closed && changed) onUpdate();
      _schedule();
    }
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
    _pending = const [];
    _cache.clear();
  }
}

class SubtitleTranslator {
  SubtitleTranslator._(this._entry);

  static bool get supported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  static final _pool = <(TranslateLanguage, TranslateLanguage), _ModelLease>{};
  final _ModelLease _entry;
  bool _released = false;

  static Future<SubtitleTranslator?> open(
    TranslateLanguage source,
    TranslateLanguage target,
  ) async {
    if (!supported || source == target) return null;
    final key = (source, target);
    final entry = _pool.putIfAbsent(key, () => _ModelLease(key));
    entry._idle?.cancel();
    entry._users++;
    final lease = SubtitleTranslator._(entry);
    final available = await (entry._prepare ??= entry._prepareModels());
    if (!available) {
      entry._prepare = null;
      lease.release();
      return null;
    }
    return lease;
  }

  Future<String?> translate(String text) =>
      _released ? Future.value() : _entry.translate(text);

  void release() {
    if (_released) return;
    _released = true;
    final entry = _entry;
    if (--entry._users != 0) return;
    entry._idle = Timer(const Duration(seconds: 60), () {
      _pool.remove(entry.key);
      unawaited(entry.close());
    });
  }
}

class _ModelLease {
  _ModelLease(this.key);

  final (TranslateLanguage, TranslateLanguage) key;
  final _cache = <String, String?>{};
  final _pending = <String, Future<String?>>{};
  Future<void> _serial = Future.value();
  Future<bool>? _prepare;
  Timer? _idle;
  OnDeviceTranslator? _translator;
  int _users = 0;
  bool _closed = false;

  Future<bool> _prepareModels() async {
    try {
      final manager = OnDeviceTranslatorModelManager();
      for (final language in {key.$1, key.$2}) {
        if (language == TranslateLanguage.english) continue;
        final code = language.bcpCode;
        if (!await manager.isModelDownloaded(code) &&
            !await manager
                .downloadModel(code, isWifiRequired: true)
                .timeout(const Duration(minutes: 5))) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> translate(String text) {
    if (_cache.containsKey(text)) {
      final result = _cache.remove(text);
      _cache[text] = result;
      return Future.value(result);
    }
    return _pending.putIfAbsent(text, () {
      final task = _serial
          .then((_) async {
            if (_closed || _users == 0) return null;
            try {
              final result = (await (_translator ??= OnDeviceTranslator(
                sourceLanguage: key.$1,
                targetLanguage: key.$2,
              )).translateText(text)).trim();
              if (_closed) return null;
              final translated = result.isEmpty || result == text
                  ? null
                  : result;
              _cache[text] = translated;
              if (_cache.length > 600) _cache.remove(_cache.keys.first);
              return translated;
            } catch (_) {
              return null;
            }
          })
          .whenComplete(() => _pending.remove(text));
      _serial = task.then<void>((_) {});
      return task;
    });
  }

  Future<void> close() async {
    _closed = true;
    _cache.clear();
    final translator = _translator;
    _translator = null;
    try {
      await translator?.close();
    } catch (_) {}
  }
}
