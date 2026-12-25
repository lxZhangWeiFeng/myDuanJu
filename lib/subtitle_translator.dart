import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import 'app_device.dart';
import 'subtitle_parser.dart';

enum SubtitleTranslationError {
  unsupported,
  sameLanguage,
  offline,
  wifiRequired,
  downloadFailed,
}

typedef SubtitleTranslatorOpenResult = ({
  SubtitleTranslator? translator,
  SubtitleTranslationError? error,
});

abstract class SubtitleModelStore {
  Future<bool> isModelDownloaded(String code);
  Future<bool> downloadModel(String code, {required bool isWifiRequired});
}

class _MlKitSubtitleModelStore implements SubtitleModelStore {
  _MlKitSubtitleModelStore() : _manager = OnDeviceTranslatorModelManager();

  final OnDeviceTranslatorModelManager _manager;

  @override
  Future<bool> isModelDownloaded(String code) =>
      _manager.isModelDownloaded(code);

  @override
  Future<bool> downloadModel(String code, {required bool isWifiRequired}) =>
      _manager.downloadModel(code, isWifiRequired: isWifiRequired);
}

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

  @visibleForTesting
  factory SubtitleTranslator.forTesting(
    Future<String> Function(String) translate,
  ) => SubtitleTranslator._(
    _ModelLease((
      TranslateLanguage.english,
      TranslateLanguage.chinese,
    ), translate).._users = 1,
  );

  static bool get supported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  static final _pool = <(TranslateLanguage, TranslateLanguage), _ModelLease>{};
  final _ModelLease _entry;
  bool _released = false;

  static Future<SubtitleTranslator?> open(
    TranslateLanguage source,
    TranslateLanguage target, {
    bool allowCellular = false,
  }) async => (await openDetailed(
    source,
    target,
    allowCellular: allowCellular,
  )).translator;

  static Future<SubtitleTranslatorOpenResult> openDetailed(
    TranslateLanguage source,
    TranslateLanguage target, {
    bool allowCellular = false,
    SubtitleModelStore? modelStore,
    Future<String> Function()? networkType,
    bool? supportedOverride,
  }) async {
    final isSupported = supportedOverride ?? supported;
    if (!isSupported) {
      return (translator: null, error: SubtitleTranslationError.unsupported);
    }
    if (source == target) {
      return (translator: null, error: SubtitleTranslationError.sameLanguage);
    }
    final useCustom = modelStore != null || networkType != null;
    final key = (source, target);
    final entry = useCustom
        ? _ModelLease(key)
        : _pool.putIfAbsent(key, () => _ModelLease(key));
    entry._idle?.cancel();
    entry._users++;
    final lease = SubtitleTranslator._(entry);
    final Future<SubtitleTranslationError?> preparation;
    if (useCustom) {
      preparation = entry._prepareModels(
        allowCellular: allowCellular,
        modelStore: modelStore,
        networkType: networkType,
      );
    } else if (entry._prepare != null &&
        (!allowCellular || entry._prepareAllowsCellular)) {
      preparation = entry._prepare!;
    } else {
      entry._prepareAllowsCellular = allowCellular;
      preparation = entry._prepare = entry._prepareModels(
        allowCellular: allowCellular,
      );
    }
    final error = await preparation;
    if (error != null) {
      if (identical(entry._prepare, preparation)) {
        entry._prepare = null;
        entry._prepareAllowsCellular = false;
      }
      lease.release();
      if (useCustom) {
        unawaited(entry.close());
      }
      return (translator: null, error: error);
    }
    return (translator: lease, error: null);
  }

  Future<String?> translate(String text) =>
      _released ? Future.value() : _entry.translate(text);

  void release() {
    if (_released) return;
    _released = true;
    final entry = _entry;
    if (--entry._users != 0) return;
    if (entry._translate != null) {
      unawaited(entry.close());
      return;
    }
    entry._idle = Timer(const Duration(seconds: 60), () {
      _pool.remove(entry.key);
      unawaited(entry.close());
    });
  }
}

class _ModelLease {
  _ModelLease(this.key, [this._translate]);

  final Future<String> Function(String)? _translate;

  final (TranslateLanguage, TranslateLanguage) key;
  final _cache = <String, String?>{};
  final _pending = <String, Future<String?>>{};
  Future<void> _serial = Future.value();
  Future<SubtitleTranslationError?>? _prepare;
  bool _prepareAllowsCellular = false;
  Timer? _idle;
  OnDeviceTranslator? _translator;
  int _users = 0;
  bool _closed = false;

  Future<SubtitleTranslationError?> _prepareModels({
    required bool allowCellular,
    SubtitleModelStore? modelStore,
    Future<String> Function()? networkType,
  }) async {
    try {
      final store = modelStore ?? _MlKitSubtitleModelStore();
      final readNetwork = networkType ?? AppDevice.networkType;
      for (final language in {key.$1, key.$2}) {
        if (language == TranslateLanguage.english) continue;
        final code = language.bcpCode;
        if (await store.isModelDownloaded(code)) continue;
        final network = await readNetwork();
        if (network == 'none') {
          return SubtitleTranslationError.offline;
        }
        if (!allowCellular && network != 'wifi' && network != 'ethernet') {
          return SubtitleTranslationError.wifiRequired;
        }
        final ok = await store
            .downloadModel(code, isWifiRequired: !allowCellular)
            .timeout(const Duration(minutes: 5));
        if (!ok) {
          return SubtitleTranslationError.downloadFailed;
        }
      }
      return null;
    } catch (_) {
      return SubtitleTranslationError.downloadFailed;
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
              final translate =
                  _translate ??
                  (_translator ??= OnDeviceTranslator(
                    sourceLanguage: key.$1,
                    targetLanguage: key.$2,
                  )).translateText;
              final result = (await translate(text)).trim();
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
          .whenComplete(() {
            _pending.remove(text);
          });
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
