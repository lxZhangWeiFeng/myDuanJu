import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/detail_landscape_hero.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CoverRepository extends FakeRepository {
  int retries = 0;

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) async {
    if (force) {
      retries++;
      await WidgetsBinding.instance.endOfFrame;
    }
    throw AppFailure('加载失败');
  }
}

void main() {
  testWidgets('通栏封面重试不打开预览，滚动后重算比例不触发构建异常', (tester) async {
    final repository = _CoverRepository();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final item = drama('landscape');
    final ratio = ValueNotifier(1.4);
    addTearDown(ratio.dispose);
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<double>(
              valueListenable: ratio,
              builder: (context, value, _) {
                final layout = DetailLandscapeLayout(
                  width: 420,
                  screenHeight: 720,
                  ratio: value,
                  statusBarHeight: 0,
                  toolbarHeight: 56,
                );
                return Stack(
                  children: [
                    SingleChildScrollView(
                      controller: scroll,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DetailLandscapeHero(
                            drama: item,
                            layout: layout,
                            scroll: scroll,
                            canvas: Colors.white,
                            heroTag: 'cover',
                            title: Text(item.title),
                          ),
                          const SizedBox(height: 1000),
                        ],
                      ),
                    ),
                    DetailLandscapeToolbar(
                      layout: layout,
                      scroll: scroll,
                      title: item.title,
                      leading: (
                        icon: Icons.arrow_back,
                        label: '返回',
                        onPressed: null,
                      ),
                      actions: const [],
                      inset: 12,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('重试海报'));
    await tester.pumpAndSettle();
    expect(repository.retries, 1);
    expect(find.byType(InteractiveViewer), findsNothing);

    scroll.jumpTo(120);
    await tester.pump();
    ratio.value = 2;
    await tester.pump();
    expect(tester.takeException(), isNull);
    scroll.jumpTo(0);
    await tester.pump();
    await tester.tapAt(const Offset(80, 100));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });
}
