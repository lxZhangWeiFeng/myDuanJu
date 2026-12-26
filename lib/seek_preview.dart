import 'dart:async';
import 'dart:convert';

import 'core_bridge.dart';
import 'local_seek_preview.dart';
import 'models.dart';
import 'seek_preview_image.dart';

export 'seek_preview_image.dart';

class SeekPreviewCache {
  SeekPreviewCache(this.repository, this.plan, this.user);
  final AppRepository repository;
  final PlaybackPlan plan;
  final String user;
  SeekSheet? _sheet;
  bool _loading = false;
  bool _disposed = false;
  bool _fetching = false;
  int _sequence = 0;
  DateTime? _retryAt;

  bool get ready => _sheet != null;
  bool get canLoad =>
      !_disposed && !_loading && _retryAt?.isAfter(DateTime.now()) != true;

  Future<SeekSheet?> load() async {
    if (_sheet != null) return _sheet;
    if (!canLoad) return null;
    final sequence = ++_sequence;
    _loading = true;
    try {
      final sheet = await _read(sequence);
      if (_disposed || sequence != _sequence) {
        sheet?.image.dispose();
        return null;
      }
      _sheet = sheet;
      return sheet;
    } catch (_) {
      return null;
    } finally {
      if (sequence == _sequence) {
        _loading = false;
        if (_sheet == null) {
          _retryAt = DateTime.now().add(const Duration(seconds: 30));
        }
      }
    }
  }

  Future<SeekSheet?> _read(int sequence) async {
    if (plan.local) {
      final bytes = await readLocalSeekPreview(plan.url, user);
      if (bytes == null || sequence != _sequence) return null;
      return SeekSheet.decode(bytes, localPreviewGrid);
    }
    _fetching = true;
    final Map<String, dynamic>? data;
    try {
      data = await repository.seekPreview(plan.session);
    } finally {
      if (sequence == _sequence) _fetching = false;
    }
    if (sequence != _sequence || data == null) return null;
    final encoded = data['image'];
    if (encoded is! String || encoded.length > 175000) return null;
    final grid = PreviewGrid(
      data['columns'] as int,
      data['rows'] as int,
      intervalMs: data['intervalMs'] as int,
    );
    return SeekSheet.decode(base64Decode(encoded), grid);
  }

  void cancel() {
    if (!_loading) return;
    _sequence++;
    _loading = false;
    if (_fetching) {
      _fetching = false;
      unawaited(
        repository.cancelSeekPreview(plan.session).catchError((Object _) {}),
      );
    }
  }

  void dispose() {
    _disposed = true;
    cancel();
    _sheet?.image.dispose();
    _sheet = null;
  }
}
