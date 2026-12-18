import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:viewer/core/message_extent_cache.dart';
import 'package:viewer/widgets/extent_cached_list_view.dart';

void main() {
  testWidgets('高度缓存齐全时，总长从第一帧起等于各项之和，滚动不再变化', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);

    final cache = AiMessageExtentCache();
    final heights = <double>[
      for (var i = 0; i < 40; i++)
        i % 5 == 0 ? 600.0 : (i % 3 == 0 ? 120.0 : 40.0),
    ];
    final ids = <String>[for (var i = 0; i < heights.length; i++) 'id-$i'];
    final signatures = <String>[
      for (var i = 0; i < heights.length; i++) 'sig-$i',
    ];
    const layoutKey = 'test-layout';
    for (var i = 0; i < heights.length; i++) {
      cache.put(
        layoutKey: layoutKey,
        messageId: ids[i],
        signature: signatures[i],
        height: heights[i],
      );
    }

    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ExtentCachedListView(
            controller: controller,
            itemCount: heights.length,
            itemIdAt: (i) => ids[i],
            itemSignatureAt: (i) => signatures[i],
            cache: cache,
            layoutKey: layoutKey,
            itemBuilder: (context, i) =>
                SizedBox(height: heights[i], child: Text('item $i')),
          ),
        ),
      ),
    );
    await tester.pump();

    final position = controller.position;
    final total = heights.fold<double>(0, (a, b) => a + b);
    expect(position.viewportDimension, closeTo(800, 0.5));
    expect(
      position.maxScrollExtent,
      closeTo(total - 800, 1.0),
      reason: '缓存齐全时总长应等于各项高度之和，而不是按已建子项平均估算',
    );

    final seen = <double>{position.maxScrollExtent};
    for (var i = 0; i < 60; i++) {
      position.jumpTo(
        (position.pixels - 180).clamp(0.0, position.maxScrollExtent),
      );
      await tester.pump();
      seen.add(position.maxScrollExtent);
    }
    final lo = seen.reduce((a, b) => a < b ? a : b);
    final hi = seen.reduce((a, b) => a > b ? a : b);
    expect(
      hi - lo,
      lessThanOrEqualTo(0.5),
      reason: '缓存齐全后滚动不应重估总长（实际范围 $lo~$hi）',
    );
  });

  testWidgets('视口上方已建子项变高时，阅读锚点保持在原来的屏幕位置', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 400);
    addTearDown(tester.view.reset);

    final cache = AiMessageExtentCache();
    final ids = <String>[for (var i = 0; i < 7; i++) 'id-$i'];
    final signatures = <String>[for (var i = 0; i < 7; i++) 'sig-$i'];
    final heights = <double>[40, 120, 100, 100, 100, 100, 100];
    const layoutKey = 'anchor-test';
    for (var i = 0; i < heights.length; i++) {
      cache.put(
        layoutKey: layoutKey,
        messageId: ids[i],
        signature: signatures[i],
        height: heights[i],
      );
    }

    final controller = ScrollController();
    addTearDown(controller.dispose);
    var firstHeight = heights[0];
    late StateSetter setState;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setStateForTest) {
              setState = setStateForTest;
              return SizedBox(
                height: 300,
                child: ExtentCachedListView(
                  controller: controller,
                  itemCount: heights.length,
                  itemIdAt: (i) => ids[i],
                  itemSignatureAt: (i) => signatures[i],
                  cache: cache,
                  layoutKey: layoutKey,
                  itemBuilder: (context, i) => SizedBox(
                    height: i == 0 ? firstHeight : heights[i],
                    child: Text('item $i'),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    final position = controller.position;
    position.jumpTo(200);
    await tester.pumpAndSettle();
    final before = tester.getRect(find.text('item 2')).top;

    // 第 0 条在视口上方（仍在缓存区里）变高 80px。
    setState(() => firstHeight = 120);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(
      tester.getRect(find.text('item 2')).top,
      closeTo(before, 1.0),
      reason: '上方消息变高后，正在阅读的那条不能往下被推开',
    );
    expect(
      position.pixels,
      closeTo(280, 1.0),
      reason: '偏移要补上上方增加的高度，锚点才留在原处',
    );
  });
}
