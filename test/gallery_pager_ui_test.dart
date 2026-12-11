import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/api_client.dart';
import 'package:viewer/core/page_size.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/pages/gallery_page.dart';
import 'package:viewer/state/library_store.dart';
import 'package:viewer/widgets/media_thumb.dart';
import 'package:viewer/widgets/paged_swipe.dart';

MockClient _client({int total = 60}) {
  return MockClient((request) async {
    final path = request.url.path;
    final page = int.tryParse(request.url.queryParameters['page'] ?? '1') ?? 1;
    final size =
        int.tryParse(request.url.queryParameters['size'] ?? '24') ?? 24;
    Object? body;
    var status = 200;
    if (path == '/api/media') {
      final start = (page - 1) * size;
      final end = (start + size).clamp(0, total);
      body = {
        'items': [
          for (var i = start; i < end; i++)
            {
              'id': i + 1,
              'kind': 'IMAGE',
              'title': 'shot-${i + 1}.png',
              'originalName': 'shot-${i + 1}.png',
              'storedName': 's${i + 1}.png',
              'mimeType': 'image/png',
              'sizeBytes': 1024,
              'favorite': false,
              'source': 'ComfyUI',
              'createdAt': '2026-11-07T01:00:00.000Z',
              'fileUrl': '/api/media/${i + 1}/file',
              'thumbUrl': '/api/media/${i + 1}/thumb',
            },
        ],
        'total': total,
        'page': page,
        'size': size,
        'pages': (total + size - 1) ~/ size,
      };
    } else if (path == '/api/tags' || path == '/api/tags/categories') {
      body = <Object>[];
    } else if (path == '/api/stats') {
      body = {
        'prompts': 0,
        'media': total,
        'tags': 0,
        'favoritePrompts': 0,
        'favoriteMedia': 0,
        'byKind': <String, int>{},
        'byMediaKind': <String, int>{},
      };
    } else if (path == '/api/prompts') {
      body = {
        'items': <Object>[],
        'total': 0,
        'page': 1,
        'size': 24,
        'pages': 0,
      };
    } else {
      status = 404;
      body = {'error': 'not found: $path'};
    }
    return http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });
}

Future<LibraryStore> _store() async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = LibraryStore(
    settings,
    api: ApiClient(settings.baseUrl, client: _client()),
  );
  await store.refreshAll();
  return store;
}

void main() {
  testWidgets('桌面画廊有多页时必须显示显式翻页按钮', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('第 1 / 3 页'), findsOneWidget);
    expect(find.byTooltip('下一页'), findsOneWidget);
    expect(find.byTooltip('上一页'), findsOneWidget);

    // 不只是"在树里"：整条翻页栏必须真的落在窗口可视区内。
    final bar = tester.getRect(find.text('第 1 / 3 页'));
    expect(bar.top, greaterThan(0));
    expect(bar.bottom, lessThanOrEqualTo(1100));

    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 3 页'), findsOneWidget);
  });

  testWidgets('桌面画廊自动每页：按实际网格区域排满，上传在顶栏', (tester) async {
    // 自动每页数量只在桌面生效；`flutter test` 默认平台是 Android。
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();
    // 画廊量到实际区域后会用新的每页数量重拉一次（250ms 合并计时器）。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    // 网格自己的矩形就是"实际可用区域"；每页数量必须和它算出来的一致，
    // 而不是窗口高度减一个固定值。
    final grid = tester.getRect(find.byType(GridView));
    final metrics = galleryGridMetricsFor(Size(grid.width, grid.height));
    expect(store.mediaPageSize, metrics.pageSize);
    expect(store.media.items.length, metrics.pageSize);

    // 最后一排必须完整落在网格里，不能被翻页栏 / 上传按钮切掉。
    final thumbs = find.byType(MediaThumb);
    expect(thumbs.evaluate().length, metrics.pageSize);
    for (var i = 0; i < thumbs.evaluate().length; i++) {
      expect(
        tester.getRect(thumbs.at(i)).bottom,
        lessThanOrEqualTo(grid.bottom + 0.01),
        reason: '第 ${i + 1} 张预览超出了网格底部',
      );
    }

    // 上传产物在 AppBar；导出产物在搜索栏下方。两者都在网格上方，
    // 不再有压住最后一排的悬浮按钮，也不再占翻页条。
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byTooltip('上传产物'), findsOneWidget);
    expect(find.text('导出产物'), findsOneWidget);
    expect(
      tester.getRect(find.text('导出产物')).bottom,
      lessThan(grid.top),
      reason: '导出产物应在网格上方的工具栏里',
    );

    // 翻页条只是一条紧凑的控制条，不铺满整行。
    final pill = tester.getRect(find.byKey(const Key('page-bar-pill')));
    expect(pill.width, lessThan(grid.width * 0.6));
  });

  testWidgets('手机画廊换页：目标页的格子与缩略图提前建好，翻页不重建', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();

    // 上传产物在 AppBar，不占翻页条，也不会压住缩略图。
    expect(find.byTooltip('上传产物'), findsOneWidget);

    // 邻页（第 2 页，id 25 起）此时是 Offstage，但格子应该已经建好：
    // 翻页那一帧只移动图层，不重新建图 / 重新加载缩略图。
    final targetThumb = find.byWidgetPredicate(
      (w) => w is MediaThumb && w.media.id == 25,
      skipOffstage: false,
    );
    expect(targetThumb, findsOneWidget, reason: '邻页要提前建好，否则翻页时才加载会闪');
    final targetImage = find.byWidgetPredicate(
      (w) => w is CachedThumbImage && w.mediaId == 25,
      skipOffstage: false,
    );
    expect(targetImage, findsOneWidget, reason: '邻页的缩略图控件也要提前在树里');
    final before = tester.state<CachedThumbImageState>(targetImage);

    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();

    expect(find.text('第 2 / 3 页'), findsOneWidget);
    final after = tester.state<CachedThumbImageState>(
      find.byWidgetPredicate(
        (w) => w is CachedThumbImage && w.mediaId == 25,
        skipOffstage: false,
      ),
    );
    expect(
      identical(after, before),
      isTrue,
      reason: '翻页不许重建目标页的格子（重建 = 缩略图重新走一遍加载，表现为闪烁）',
    );
  });

  testWidgets('桌面画廊：翻页条能回首页 / 尾页，页码可直接编辑跳转', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('第 1 / 3 页'), findsOneWidget);

    // 左翻 / 右翻旁边各有"回到第一页 / 回到最后一页"
    await tester.tap(find.byTooltip('回到最后一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 3 / 3 页'), findsOneWidget);

    await tester.tap(find.byTooltip('回到第一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 / 3 页'), findsOneWidget);

    // 点页码本身 → 就地变成无边框输入（不是常驻输入框）；失焦提交跳转。
    await tester.tap(find.byKey(const Key('page-number-text')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('page-number-input')),
      findsOneWidget,
      reason: '点页码应当进入编辑态',
    );
    await tester.enterText(find.byKey(const Key('page-number-input')), '2');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 3 页'), findsOneWidget);

    // 超出范围时夹到边界，不把页码打成越界值。
    await tester.tap(find.byKey(const Key('page-number-text')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('page-number-input')), '99');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('第 3 / 3 页'), findsOneWidget);
  });

  testWidgets('桌面画廊：多选操作与翻页合并成一条底栏，进多选不改变每页数量', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    final pageSizeBefore = store.mediaPageSize;
    final itemsBefore = store.media.items.length;
    expect(
      tester.getRect(find.byType(PageBar)).height,
      kPageBarOuterHeight,
      reason: '平时底栏就是一条翻页条的高度',
    );

    await tester.longPress(find.byType(MediaThumb).first);
    await tester.pumpAndSettle();

    expect(find.text('已选 1 张'), findsOneWidget);
    // ★ 底栏高度没变：每页数量与这一页的内容都不重算，不会"进多选就少一行"。
    expect(store.mediaPageSize, pageSizeBefore, reason: '进多选不许改每页数量');
    expect(store.media.items.length, itemsBefore, reason: '进多选不许重新分页');
    expect(
      tester.getRect(find.byKey(const Key('selection-bar'))).height,
      kPageBarOuterHeight,
      reason: '多选底栏与翻页条同高，网格不会被挤矮',
    );

    // 同一条栏里翻页照常可用
    expect(find.byKey(const Key('page-bar-pill')), findsOneWidget);
    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 3 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面窄窗口多选：翻页胶囊仍在同一条底栏里，且真的能翻页', (tester) async {
    // 桌面窗口可以拉到 900 以下（那时是手机样式的底部导航），而且桌面没有
    // 滑动手势 —— 多选底栏必须自己带翻页，不能只靠左右滑动。
    debugMouseFirstOverride = true;
    addTearDown(() => debugMouseFirstOverride = null);
    tester.view.physicalSize = const Size(744, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(MediaThumb).first);
    await tester.pumpAndSettle();

    expect(find.text('已选 1 张'), findsOneWidget);
    expect(
      find.byKey(const Key('page-bar-pill')),
      findsOneWidget,
      reason: '桌面窄窗口进多选后翻页胶囊必须还在',
    );
    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 3 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面更窄的窗口多选：翻页保留，批量操作收进「更多操作」', (tester) async {
    debugMouseFirstOverride = true;
    addTearDown(() => debugMouseFirstOverride = null);
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(MediaThumb).first);
    await tester.pumpAndSettle();

    // 420 宽放不下「胶囊 + 五个图标」：翻页留着，操作收进一个菜单。
    expect(find.byKey(const Key('page-bar-pill')), findsOneWidget);
    expect(find.byTooltip('更多操作'), findsOneWidget);
    expect(find.byIcon(Icons.drive_file_move_outline), findsNothing);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    for (final label in ['关联提示词', '收藏', '移到集合…', '移出集合', '删除']) {
      expect(find.text(label), findsOneWidget, reason: '「$label」必须在更多菜单里');
    }

    // 关掉菜单后照常翻页
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 3 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('画廊筛选：类型 / 状态是下拉菜单，状态可以连续多选', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();

    // 类型：展开后选中，菜单收起，按钮显示当前值。
    await tester.tap(find.byTooltip('按类型筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('图片'));
    await tester.pumpAndSettle();
    expect(store.mediaKind, 'IMAGE');
    expect(find.text('图片'), findsOneWidget);

    // 状态：勾一个之后菜单不关，可以接着勾第二个。
    await tester.tap(find.byTooltip('按状态筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅收藏'));
    await tester.pumpAndSettle();
    expect(store.mediaOnlyFavorite, isTrue);
    await tester.tap(find.text('未关联'));
    await tester.pumpAndSettle();
    expect(store.mediaUntagged, isTrue);
    expect(find.text('仅收藏、未关联'), findsOneWidget, reason: '按钮要如实显示两个状态都开着');
  });
}
