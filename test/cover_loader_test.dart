import 'dart:async';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/cover_loader.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CoverRepository extends FakeRepository {
  final started = <String>[];
  final pending = <String, Completer<CoverAsset>>{};

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) {
    started.add(drama.id);
    return (pending[drama.id] = Completer<CoverAsset>()).future;
  }
}

String _id(int index) => 'hongguo:$index';

void _complete(_CoverRepository repository, Iterable<int> indices) {
  for (final index in indices) {
    final pending = repository.pending[_id(index)];
    if (pending != null && !pending.isCompleted) {
      pending.complete(CoverAsset.file('/covers/$index.jpg'));
    }
  }
}

void main() {
  testWidgets('静止首屏立即填满六个并发槽位', (tester) async {
    final repository = _CoverRepository();
    final requests = [
      for (var index = 0; index < 8; index++)
        CoverLoader.request(repository, drama('$index'), defer: false),
    ];

    expect(repository.started, [
      for (var index = 0; index < 6; index++) _id(index),
    ]);
    _complete(repository, [0]);
    await tester.pump();
    expect(repository.started.last, _id(7));

    _complete(repository, [1, 2, 3, 4, 5, 7]);
    await tester.pump();
    expect(repository.started, hasLength(8));
    _complete(repository, [6]);
    await tester.pump();
    for (final request in requests) {
      await request.asset;
    }
  });

  testWidgets('快速滚动防抖、取消与满槽 LIFO 调度', (tester) async {
    final repository = _CoverRepository();
    final active = [
      for (var index = 10; index < 16; index++)
        CoverLoader.request(repository, drama('$index'), defer: false),
    ];
    final deferred = [
      for (var index = 16; index < 19; index++)
        CoverLoader.request(repository, drama('$index'), defer: true),
    ];

    expect(repository.started, [
      for (var index = 10; index < 16; index++) _id(index),
    ]);
    deferred[1].cancel();
    await tester.pump(const Duration(milliseconds: 149));
    expect(repository.started, hasLength(6));
    await tester.pump(const Duration(milliseconds: 1));
    expect(repository.started, hasLength(6));

    _complete(repository, [10]);
    await tester.pump();
    expect(repository.started.last, _id(18));
    _complete(repository, [11]);
    await tester.pump();
    expect(repository.started.last, _id(16));

    _complete(repository, [12, 13, 14, 15, 16, 18]);
    await tester.pump();
    for (final request in [...active, deferred[0], deferred[2]]) {
      await request.asset;
    }
  });
}
