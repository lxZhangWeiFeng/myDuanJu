import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

final contentTranslation = ContentTranslation();
final channelContentTranslation = ContentTranslation(toChinese: true);

final _chinese = RegExp(r'[\u4e00-\u9fff]');

class ContentTranslation {
  ContentTranslation({
    this._supportedOverride,
    this._cacheLimit = _defaultCacheLimit,
    this._announceDelay = const Duration(milliseconds: 120),
    this._checkModel,
    this._downloadModel,
    this._translateText,
    this._closeTranslator,
    this.toChinese = false,
  });

  final active = ValueNotifier(false);
  final downloadStarted = ValueNotifier<DateTime?>(null);
  final revision = ValueNotifier(0);
  final _cache = <String, String?>{};
  final _pending = <String, Future<String?>>{};
  final _inFlight = <Future<String?>>{};
  final bool? _supportedOverride;
  final int _cacheLimit;
  final Duration _announceDelay;
  final Future<bool> Function()? _checkModel;
  final Future<bool> Function()? _downloadModel;
  final Future<String> Function(String source)? _translateText;
  final Future<void> Function()? _closeTranslator;
  final bool toChinese;
  final _foreignTranslators = <TranslateLanguage, OnDeviceTranslator>{};
  OnDeviceTranslatorModelManager? _models;
  OnDeviceTranslator? _translator;
  Timer? _announcement;
  Future<bool>? _download;
  TranslateLanguage _downloadSource = TranslateLanguage.english;
  bool _desired = false;
  int _activation = 0;
  int _cacheEpoch = 0;

  void clearCache() {
    _cacheEpoch++;
    _cache.clear();
    _pending.clear();
    _announcement?.cancel();
    _announcement = null;
  }

  static const _defaultCacheLimit = 600;
  static const _model = TranslateLanguage.chinese;
  static const _downloadLimit = Duration(minutes: 10);

  static bool get supported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  bool get _isSupported => _supportedOverride ?? supported;

  Future<bool>? get ongoingDownload => _download;

  OnDeviceTranslatorModelManager get _modelManager =>
      _models ??= OnDeviceTranslatorModelManager();

  String? _readCache(String source) {
    final hit = _cache.remove(source);
    _cache[source] = hit;
    return hit;
  }

  void _writeCache(String source, String? value) {
    _cache.remove(source);
    _cache[source] = value;
    if (_cache.length > _cacheLimit) _cache.remove(_cache.keys.first);
  }

  String? cached(String text) {
    final source = text.trim();
    if (!_cache.containsKey(source)) return null;
    return _readCache(source);
  }

  void _announce() => _announcement ??= Timer(_announceDelay, () {
    _announcement = null;
    revision.value++;
  });

  String? lookup(String text) {
    final source = text.trim();
    if (_cache.containsKey(source)) return _readCache(source);
    unawaited(translate(source));
    return null;
  }

  void sync(bool enabled, {VoidCallback? onMissingModel}) {
    if (enabled == _desired) return;
    _desired = enabled;
    final token = ++_activation;
    if (!enabled) {
      _announcement?.cancel();
      _announcement = null;
      active.value = false;
      _cache.removeWhere((_, value) => value == null);
      _closeWhenIdle();
      return;
    }
    unawaited(
      modelReady().then((ready) {
        if (!_desired || token != _activation) return;
        if (ready) {
          active.value = true;
        } else {
          _desired = false;
          onMissingModel?.call();
        }
      }),
    );
  }

  void _closeWhenIdle() {
    final translator = _translator;
    _translator = null;
    final foreign = _foreignTranslators.values.toList();
    _foreignTranslators.clear();
    if (foreign.isNotEmpty) {
      unawaited(
        Future.wait(_inFlight.toList())
            .whenComplete(
              () => Future.wait([
                for (final translator in foreign) translator.close(),
              ]),
            )
            .catchError((Object _) => <String?>[]),
      );
    }
    final close = translator != null ? translator.close : _closeTranslator;
    if (close == null) return;
    final inFlight = _inFlight.toList();
    if (inFlight.isEmpty) {
      unawaited(close().catchError((_) {}));
      return;
    }
    unawaited(
      Future.wait(inFlight)
          .whenComplete(() {
            unawaited(close().catchError((_) {}));
          })
          .catchError((Object _) => <String?>[]),
    );
  }

  TranslateLanguage _foreignLanguage(String text) {
    if (RegExp(r'[\u3040-\u30ff]').hasMatch(text)) {
      return TranslateLanguage.japanese;
    }
    if (RegExp(r'[\uac00-\ud7af]').hasMatch(text)) {
      return TranslateLanguage.korean;
    }
    if (RegExp(r'[\u0400-\u04ff]').hasMatch(text)) {
      return TranslateLanguage.russian;
    }
    if (RegExp(r'[\u0600-\u06ff]').hasMatch(text)) {
      return TranslateLanguage.arabic;
    }
    if (RegExp(r'[\u0e00-\u0e7f]').hasMatch(text)) {
      return TranslateLanguage.thai;
    }
    return TranslateLanguage.english;
  }

  Future<bool> modelReady({String text = ''}) async {
    if (!_isSupported) return false;
    try {
      if (_checkModel != null) return await _checkModel();
      if (!await _modelManager.isModelDownloaded(_model.bcpCode)) return false;
      final language = _foreignLanguage(text);
      return !toChinese ||
          language == TranslateLanguage.english ||
          await _modelManager.isModelDownloaded(language.bcpCode);
    } catch (_) {
      return false;
    }
  }

  Future<bool> prepare({String text = ''}) {
    final source = _foreignLanguage(text);
    if (toChinese && _download != null && _downloadSource != source) {
      return _download!.then<bool>(
        (ready) => ready ? prepare(text: text) : false,
      );
    }
    _downloadSource = source;
    return _download ??= _fetch(text).whenComplete(() {
      _download = null;
    });
  }

  Future<bool> activate({String text = ''}) async {
    final activation = _activation;
    if (!await modelReady(text: text)) return false;
    if (activation != _activation) return false;
    _cache.removeWhere((_, value) => value == null);
    _desired = true;
    active.value = true;
    return true;
  }

  Future<bool> _fetch(String text) async {
    if (!_isSupported) return false;
    downloadStarted.value = DateTime.now();
    try {
      if (await modelReady(text: text)) return true;
      final task = _downloadModel != null
          ? _downloadModel()
          : _modelManager.downloadModel(_model.bcpCode, isWifiRequired: false);
      if (!await task.timeout(_downloadLimit)) return false;
      final language = _foreignLanguage(text);
      if (toChinese &&
          language != TranslateLanguage.english &&
          _downloadModel == null) {
        return await _modelManager
            .downloadModel(language.bcpCode, isWifiRequired: false)
            .timeout(_downloadLimit);
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      downloadStarted.value = null;
    }
  }

  Future<String?> translate(String text) {
    final source = text.trim();
    if (!active.value ||
        (!toChinese && !_chinese.hasMatch(source)) ||
        toChinese && !_needsChineseTranslation(source)) {
      return Future.value(null);
    }
    if (_cache.containsKey(source)) return Future.value(_readCache(source));
    final pending = _pending[source];
    if (pending != null) return pending;
    late final Future<String?> task;
    task = _run(source, _activation, _cacheEpoch).whenComplete(() {
      if (identical(_pending[source], task)) _pending.remove(source);
      _inFlight.remove(task);
    });
    _inFlight.add(task);
    return _pending[source] = task;
  }

  bool _needsChineseTranslation(String text) {
    if (_foreignLanguage(text) != TranslateLanguage.english) return true;
    final latin = RegExp(r'[A-Za-z]').allMatches(text).length;
    final chinese = _chinese.allMatches(text).length;
    return latin > 0 && (chinese == 0 || latin > chinese * 2);
  }

  Future<String?> _run(String source, int activation, int epoch) async {
    try {
      if (!await modelReady(text: source) ||
          !active.value ||
          activation != _activation ||
          epoch != _cacheEpoch) {
        return null;
      }
      final raw = _translateText != null
          ? await _translateText(source)
          : toChinese
          ? await (_foreignTranslators.putIfAbsent(
              _foreignLanguage(source),
              () => OnDeviceTranslator(
                sourceLanguage: _foreignLanguage(source),
                targetLanguage: TranslateLanguage.chinese,
              ),
            )).translateText(source)
          : await (_translator ??= OnDeviceTranslator(
              sourceLanguage: TranslateLanguage.chinese,
              targetLanguage: TranslateLanguage.english,
            )).translateText(source);
      final result = raw.trim();
      if (!active.value || activation != _activation || epoch != _cacheEpoch) {
        return null;
      }
      if (result.isEmpty || result == source) {
        _writeCache(source, null);
        return null;
      }
      _writeCache(source, result);
      _announce();
      return result;
    } catch (_) {
      if (active.value && activation == _activation && epoch == _cacheEpoch) {
        _writeCache(source, null);
      }
      return null;
    }
  }
}
