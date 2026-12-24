import 'package:flutter/foundation.dart';

import 'models.dart';

enum SourceHealthStatus { healthy, slow, blocked, unreachable }

class SourceHealth {
  const SourceHealth({
    required this.id,
    required this.status,
    required this.latencyMs,
    required this.checkedAt,
  });

  factory SourceHealth.fromJson(Map json) => SourceHealth(
    id: json['id'] as String,
    status: SourceHealthStatus.values.byName(json['status'] as String),
    latencyMs: intValue(json['latencyMs']),
    checkedAt: DateTime.fromMillisecondsSinceEpoch(intValue(json['checkedAt'])),
  );

  final String id;
  final SourceHealthStatus status;
  final int latencyMs;
  final DateTime checkedAt;
}

class SourceHealthRegistry extends ChangeNotifier {
  SourceHealthRegistry(this._load);

  final Future<List<SourceHealth>> Function(List<String>) _load;
  final _results = <String, SourceHealth>{};
  final _checking = <String>{};

  SourceHealth? operator [](String id) => _results[id];
  bool isChecking(String id) => _checking.contains(id);

  Future<void> check(Iterable<String> ids) async {
    final pending = ids.toSet().difference(_checking);
    if (pending.isEmpty) return;
    _checking.addAll(pending);
    notifyListeners();
    try {
      final items = await _load(pending.toList());
      for (final item in items) {
        if (!pending.contains(item.id)) continue;
        final previous = _results[item.id];
        if (previous == null || !item.checkedAt.isBefore(previous.checkedAt)) {
          _results[item.id] = item;
        }
      }
    } finally {
      _checking.removeAll(pending);
      notifyListeners();
    }
  }

  int compare(String a, String b) {
    final left = this[a];
    final right = this[b];
    int rank(SourceHealth? health) => switch (health?.status) {
      SourceHealthStatus.healthy => 0,
      SourceHealthStatus.slow => 1,
      null => 2,
      SourceHealthStatus.blocked => 3,
      SourceHealthStatus.unreachable => 4,
    };
    final order = rank(left).compareTo(rank(right));
    if (order != 0) return order;
    if (left == null || right == null || rank(left) >= 2) return 0;
    return left.latencyMs.compareTo(right.latencyMs);
  }
}
