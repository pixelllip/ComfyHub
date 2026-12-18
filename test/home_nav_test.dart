// 首页落地页的回归测试：
//
//   需求（AIH-001 / DEC-001）是「打开 App 就落在 AI 工作台」，导航顺序
//   AI 工作台 → 画廊 → 提示词 → 标签 → 设置。
//   这里不依赖真实后端（用 MockClient 返回空数据），断言的是 lib/app.dart 里
//   _destinations 与 pages 两个列表的顺序和默认选中项。

import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/app.dart';
import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/api_client.dart';
import 'package:viewer/core/backend_launcher.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/pages/gallery_page.dart';
import 'package:viewer/pages/prompts_page.dart';
import 'package:viewer/state/ai_workspace_store.dart';
import 'package:viewer/state/library_store.dart';

/// 空后端：AI 侧返回空列表，画廊 / 提示词返回空分页。
///
/// [hits] 用来数"某一页被进入时有没有真的重新拉数据"（见下面第一条用例）。
MockClient _emptyBackend([Map<String, int>? hits]) {
  return MockClient((request) async {
    final path = request.url.path;
    if (hits != null) hits[path] = (hits[path] ?? 0) + 1;
    Object body;
    if (path.startsWith('/api/ai/')) {
      body = <Object>[];
    } else if (path == '/api/tags' || path == '/api/tags/categories') {
      body = <Object>[];
    } else if (path == '/api/stats') {
      body = {
        'prompts': 0,
        'media': 0,
        'tags': 0,
        'favoritePrompts': 0,
        'favoriteMedia': 0,
        'byKind': <String, int>{},
        'byMediaKind': <String, int>{},
      };
    } else {
      body = {
        'items': <Object>[],
        'total': 0,
        'page': 1,
        'size': 24,
        'pages': 0,
      };
    }
    return http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });
}

Future<Widget> _makeShell({Map<String, int>? hits}) async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final mock = _emptyBackend(hits);
  final library = LibraryStore(
    settings,
    api: ApiClient(settings.baseUrl, client: mock),
  );
  await library.refreshAll();
  final ai = AiWorkspaceStore(api: AiApiClient(settings.baseUrl, client: mock));

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<SettingsStore>.value(value: settings),
      ChangeNotifierProvider<LibraryStore>.value(value: library),
      ChangeNotifierProvider<AiWorkspaceStore>.value(value: ai),
      // ⚠ 2026-10-11 起 `HomeShell` **自己**负责拉起后端（原 `StartupGate` 的职责并进来了，
      // 因为壳子必须是最高级：后端重启不许把壳子换掉）。所以它要 `BackendLauncher`。
      // 用 `skip()` 的实例：测试里不真的起后端，也不显示加载页。
      ChangeNotifierProvider<BackendLauncher>(
        create: (_) => BackendLauncher(settings)..skip(),
      ),
    ],
    child: const MaterialApp(home: HomeShell()),
  );
}

void main() {
  testWidgets('App 默认落在 AI 工作台，导航顺序是 AI 工作台 → 画廊 → 提示词 → 标签 → 设置', (
    tester,
  ) async {
    // 宽屏（>=900）才会走 NavigationRail 布局，和真实桌面端一致
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final hits = <String, int>{};
    await tester.pumpWidget(await _makeShell(hits: hits));
    await tester.pumpAndSettle();

    // 1) 首屏就是 AI 工作台，不是画廊
    expect(find.byType(AiHomePage), findsOneWidget);
    expect(find.byType(GalleryPage), findsNothing);

    // 2) 导航：默认选中第 0 个，顺序以 AI 工作台打头
    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail.selectedIndex, 0);
    final labels = rail.destinations
        .map((d) => (d.label as Text).data)
        .toList();
    // 「提示词」改名为「预设」（预设 = 可复用的一段提示词 + 用途）
    expect(labels, ['AI 工作台', '画廊', '预设', '标签', '设置']);

    // 3) 点第二个才进画廊。
    //    ⚠ 判据是 `findsNothing` **且这不是"被销毁了"** —— `IndexedStack` 把没选中的页
    //    放进 `Offstage`，而 finder 默认跳过 offstage 子树，所以"找不到"= "没在显示"。
    //    页面本身仍然挂在树上（状态、滚动位置都保住了），见第 5 条的侧边栏断言。
    final mediaBefore = hits['/api/media'] ?? 0;
    await tester.tap(find.text('画廊'));
    await tester.pumpAndSettle();
    expect(
      hits['/api/media'] ?? 0,
      greaterThan(mediaBefore),
      reason: '进入画廊主页要自动刷新一次（页面常驻，initState 不会再跑）',
    );
    expect(find.byType(GalleryPage), findsOneWidget);
    expect(
      tester.getRect(find.byType(GalleryPage)).height,
      greaterThan(0),
      reason: '画廊必须真的占着内容区',
    );
    expect(find.byType(AiHomePage), findsNothing, reason: '工作台被藏起来了（不是被销毁）');

    // 4) 第三个是预设库
    final promptsBefore = hits['/api/prompts'] ?? 0;
    await tester.tap(find.text('预设'));
    await tester.pumpAndSettle();
    expect(
      hits['/api/prompts'] ?? 0,
      greaterThan(promptsBefore),
      reason: '进入预设主页要自动刷新一次',
    );
    expect(find.byType(PromptsPage), findsOneWidget);
    expect(tester.getRect(find.byType(PromptsPage)).height, greaterThan(0));

    // 5) ★ **侧边栏必须常驻**。
    //
    // 判据用**几何**：换页前后 `NavigationRail` 的矩形必须逐像素相同。
    // 光看 `findsOneWidget` 抓不到这个 bug —— 每次 build 现拼一个导航栏也只有一个，
    // 但它会重新挂载（视觉上闪、滚动位置/动画状态全丢）。
    final railRect = tester.getRect(find.byType(NavigationRail));
    expect(railRect.width, greaterThan(0), reason: '侧边栏要有宽度');
    // ★ 更要紧的是 **State 的 identity**：几何相同不代表没被重建。
    // "每次 build 现拼一个 NavigationRail" 时矩形一模一样，但它其实被重新挂载了
    // （表现为"侧边栏闪一下 / 非常驻"）。
    final railState = tester.state(find.byType(NavigationRail));

    final tagsBefore = hits['/api/tags'] ?? 0;
    await tester.tap(find.text('标签'));
    await tester.pumpAndSettle();
    expect(
      hits['/api/tags'] ?? 0,
      greaterThan(tagsBefore),
      reason: '进入标签主页要自动刷新一次',
    );
    await tester.tap(find.text('画廊'));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byType(NavigationRail)),
      railRect,
      reason: '来回换页时侧边栏的位置/尺寸一个字都不该动',
    );
    expect(
      identical(tester.state(find.byType(NavigationRail)), railState),
      isTrue,
      reason: '侧边栏必须是**同一个** State —— 换页不许把它重建掉',
    );
    // 而且它必须真的在屏幕左边、铺满整个窗口高度（"常驻在最外层"）
    expect(railRect.left, 0, reason: '侧边栏贴着窗口左边');
    expect(
      railRect.height,
      tester.view.physicalSize.height / tester.view.devicePixelRatio,
      reason: '侧边栏铺满整个窗口高度（不是跟着内容一起换）',
    );
  });

  // ★ **后端重启时外壳不得被替换**（"让后端能够静默重启，
  // 不显示那个加载中界面，导致整个前端热重启；我要的桌面端侧边栏常驻呢？"）
  //
  // 老结构是 `StartupGate` 用 `return HomeShell()` / `return _StartupView()` **二选一**，
  // 所以 `isReady` 一变假，整个壳子（含侧边栏 + 五页状态）就被换成加载页。
  // 现在壳子是最高级、加载页只是覆盖物 —— 这条用例盯的就是"重启前后是同一个 State"。
  testWidgets('后端重启：侧边栏与五页状态原地不动，不再弹加载页', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final settings = SettingsStore();
    await settings.load();
    final mock = _emptyBackend();
    final library = LibraryStore(
      settings,
      api: ApiClient(settings.baseUrl, client: mock),
    );
    await library.refreshAll();
    final ai = AiWorkspaceStore(
      api: AiApiClient(settings.baseUrl, client: mock),
    );
    final launcher = BackendLauncher(settings)..skip();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SettingsStore>.value(value: settings),
          ChangeNotifierProvider<LibraryStore>.value(value: library),
          ChangeNotifierProvider<AiWorkspaceStore>.value(value: ai),
          ChangeNotifierProvider<BackendLauncher>.value(value: launcher),
        ],
        child: const MaterialApp(home: HomeShell()),
      ),
    );
    await tester.pumpAndSettle();

    // 先逛一圈，让"访问过的页"有状态可丢
    await tester.tap(find.text('画廊'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预设'));
    await tester.pumpAndSettle();
    final railState = tester.state(find.byType(NavigationRail));
    final galleryState = tester.state(
      find.byType(GalleryPage, skipOffstage: false),
    );
    expect(find.byType(NavigationRail), findsOneWidget);

    // 模拟后端**重启**：isReady 变假（真去 kill 进程在单测里做不到）
    launcher.debugSetPhase(StartupPhase.starting, message: '正在重启本地服务…');
    await tester.pumpAndSettle();

    // ① 壳子还在、而且是**同一个 State**
    expect(
      find.byType(NavigationRail),
      findsOneWidget,
      reason: '后端重启不许把侧边栏换掉（老结构就是在这里换成加载页的）',
    );
    expect(
      identical(tester.state(find.byType(NavigationRail)), railState),
      isTrue,
      reason: '侧边栏必须是同一个 State —— 重建就是用户看到的"前端热重启"',
    );
    // ② 已经逛过的页也还在（状态没丢）
    expect(
      identical(
        tester.state(find.byType(GalleryPage, skipOffstage: false)),
        galleryState,
      ),
      isTrue,
      reason: '逛过的页面必须留着（换页/重启都不许销毁它）',
    );
    // ③ 不该出现启动页的那些文案
    expect(find.text('跳过，先进入界面'), findsNothing, reason: '重启时不该再弹冷启动的加载页');
    expect(find.text('重试'), findsNothing);

    // ④ 后端回来之后仍然一切照旧
    launcher.debugSetPhase(StartupPhase.ready, message: '已就绪');
    await tester.pumpAndSettle();
    expect(
      identical(tester.state(find.byType(NavigationRail)), railState),
      isTrue,
    );
    expect(find.text('跳过，先进入界面'), findsNothing);
  });

  // 2026-11-16 真机：手机横屏 + 弹键盘时输入区 `BOTTOM OVERFLOWED BY 43 PIXELS`，
  // 底行（附件 / 权限 / 模型 / 发送）被压到导航栏后面，点都点不到。
  // 根因是输入区上限按"整页的 85%"算：横屏 / 键盘弹起时整页只剩两三百像素，
  // 15% 留不出顶栏（状态栏 + 56）的高度。这里用手机横屏尺寸 + 键盘把它钉住。
  testWidgets('手机横屏 + 键盘：输入区不溢出，底行完整落在键盘上方', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(817, 384);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 150);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(await _makeShell());
      await tester.pumpAndSettle();

      expect(
        tester.takeException(),
        isNull,
        reason: '横屏 + 键盘不许 BOTTOM OVERFLOWED',
      );
      final send = tester.getRect(find.text('发送'));
      expect(
        send.bottom,
        lessThanOrEqualTo(384 - 150),
        reason: '发送按钮必须完整落在键盘上方（不许被压到键盘 / 导航栏后面）',
      );
      expect(send.top, greaterThanOrEqualTo(0));
      // 附件入口也要在：底行整排都在可视区里
      expect(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'), findsOneWidget);

      // 收掉页面（审批横幅 / 同步轮询会挂定时器），避免用例结束时报"Timer 还在"
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
