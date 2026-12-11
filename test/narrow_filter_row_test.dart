// 窗口很窄（320 逻辑像素，**产品约定的最小宽度**）时，画廊 / 提示词库 / 标签页
// 顶部筛选控件排版的回归：
//
//   原来它们都是 `SingleChildScrollView(scrollDirection: horizontal)` ——
//   窗口一窄，右边的「仅收藏 / 未关联 / 一键清除未关联 / 排序」就被切在屏幕外，
//   需要横向拖动才能看到，该交互**不符合直觉**：
//   「一行显示不完的控件用两行显示，两行还不行就三行」。
//
// 现在统一走会折行的容器：
//   · 画廊 / 预设页 = `FilterGroupRow` + `FilterGroup`（2026-10-11 起"组内联排、整组换行"）；
//   · 标签页仍是 `FilterChipRow`（`Wrap`）。
// 这组用例盯的就是：
//   ① 一行放不下时**真的折行**（不是被裁）；
//   ② 每个控件都完整落在页面里（没有被任何裁剪祖先切掉）；
//   ③ 全程没有 `RenderFlex overflow`。

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/api_client.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/pages/gallery_page.dart';
import 'package:viewer/pages/prompts_page.dart';
import 'package:viewer/pages/tags_page.dart';
import 'package:viewer/state/library_store.dart';
import 'package:viewer/widgets/common.dart';

/// 320 逻辑像素：`windows/runner/win32_window.cpp` 里 `kMinWindowWidthLogical` 的值，
/// 即**可拖动到的最小宽度**。更窄的窗口不存在，不必测试。
const _minWidth = 320.0;

final _mediaJson = {
  'id': 1,
  'kind': 'IMAGE',
  'title': 'neon-street.png',
  'originalName': 'neon-street.png',
  'storedName': 'abc.png',
  'mimeType': 'image/png',
  'sizeBytes': 253976,
  'width': 1216,
  'height': 832,
  'favorite': false,
  'createdAt': '2026-09-16T01:00:00.000Z',
  'source': 'ComfyUI',
};

final _promptJson = {
  'id': 1,
  'title': '雨夜霓虹街道 · 赛博朋克',
  'kind': 'IMAGE',
  'positivePrompt': 'neon street, rain, cyberpunk, masterpiece, best quality',
  'favorite': false,
  'mediaCount': 1,
  // 注意：tags 是**对象数组**（`Prompt.fromJson` 会按 `Tag.fromJson` 解析），
  // 写成字符串数组会抛异常 → 整页提示词变成"共 0 条"，用例就测不到筛选行了
  'tags': [
    {'id': 1, 'name': '赛博朋克'},
  ],
};

/// 长分类名：就是它们把筛选行撑到第二、第三行的
const _categories = ['风格与画质调校', '角色与服装设定', '负面与排除词'];

MockClient _mockClient() => MockClient((request) async {
  final path = request.url.path;
  Object? body;
  var status = 200;
  Map<String, dynamic> page(List<Map<String, dynamic>> items) => {
    'items': items,
    'total': items.length,
    'page': 1,
    'size': 24,
    'pages': 1,
  };

  if (path == '/api/media') {
    body = page([_mediaJson]);
  } else if (path == '/api/prompts') {
    body = page([_promptJson]);
  } else if (path == '/api/tags') {
    body = [
      {'id': 1, 'name': '赛博朋克', 'useCount': 12, 'category': _categories[0]},
      {'id': 2, 'name': '电影感', 'useCount': 7, 'category': _categories[1]},
      {'id': 3, 'name': '8K', 'useCount': 3, 'category': _categories[2]},
    ];
  } else if (path == '/api/tags/categories') {
    body = _categories;
  } else if (path == '/api/stats') {
    body = {
      'prompts': 1,
      'media': 1,
      'tags': 3,
      'favoritePrompts': 1,
      'favoriteMedia': 0,
      'byKind': {'IMAGE': 1},
      'byMediaKind': {'IMAGE': 1},
    };
  } else {
    body = <Object>[];
  }

  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
});

Future<LibraryStore> _store() async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = LibraryStore(
    settings,
    api: ApiClient(settings.baseUrl, client: _mockClient()),
  );
  await store.refreshAll();
  return store;
}

Future<void> _pump(WidgetTester tester, Widget page, LibraryStore store) async {
  // 只给最小宽度，高度给足：这一页本身是可滚的，这里盯的是**横向**放不下时怎么办
  tester.view.physicalSize = const Size(_minWidth, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryStore>.value(value: store),
        // 画廊 / 预设页的筛选栏要读 `SettingsStore`（折叠状态记在它里面）
        ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
      ],
      child: MaterialApp(home: page),
    ),
  );
  await tester.pumpAndSettle();
}

/// 该控件是否被祖先裁剪区裁掉？（被裁 = 不可见）
bool _clipped(WidgetTester tester, Finder finder) {
  final rect = tester.getRect(finder.first);
  for (
    var node = tester.renderObject(finder.first).parent;
    node != null;
    node = node.parent
  ) {
    if (node is RenderClipRect || node is RenderClipRRect) {
      final box = node as RenderBox;
      final origin = box.localToGlobal(Offset.zero);
      final viewport = Rect.fromLTWH(
        origin.dx,
        origin.dy,
        box.size.width,
        box.size.height,
      );
      if (!viewport.contains(rect.topLeft) ||
          !viewport.contains(rect.bottomRight - const Offset(0.01, 0.01))) {
        return true;
      }
    }
  }
  return false;
}

/// 共同断言：所有控件都在页面上、都完整可见、筛选行不再靠横向滚动、没有 overflow。
Future<void> _expectAllVisible(WidgetTester tester, List<String> labels) async {
  // 不应存在任何横向 `Scrollable` —— 该交互已排除。
  // 注意 `TextField` 内部也有一个横向 `Scrollable`（`restorationId: editable`，
  // 是它自己的光标滚动），要把它排掉，否则用例会在无关的东西上红。
  final horizontal = find.byType(Scrollable).evaluate().where((e) {
    final s = e.widget as Scrollable;
    if (s.axisDirection != AxisDirection.right &&
        s.axisDirection != AxisDirection.left) {
      return false;
    }
    return s.restorationId != 'editable';
  }).toList();
  expect(horizontal, isEmpty, reason: '筛选行不许再靠横向滚动兜底');
  // 2026-10-11 起画廊 / 预设页是"**组**"（`FilterGroupRow` + `FilterGroup`）：
  // 组内联排、整组换行；标签页仍是扁平的 `FilterChipRow`。
  // 这一条盯的是"必须走会折行的容器"——换回 `Row` 就会把某一组切在屏幕外。
  expect(
    find.byType(FilterGroupRow).evaluate().isNotEmpty ||
        find.byType(FilterChipRow).evaluate().isNotEmpty,
    isTrue,
    reason: '筛选行要走会折行的容器（FilterGroupRow 或 FilterChipRow）',
  );
  // ★ **组之间不得使用分隔线**：
  // 分隔线在 `Wrap` 里是独立的一项，换行时会孤零零留在行尾。
  // 分组的边界交给 `FilterGroup` 自己的容器 —— 它换行时整块走。
  expect(
    find.byType(VerticalDivider),
    findsNothing,
    reason: '筛选行里不许出现竖分隔线（换行时会断在行尾）',
  );

  for (final label in labels) {
    final finder = find.text(label);
    expect(finder, findsWidgets, reason: '「$label」必须还在页面上');
    expect(_clipped(tester, finder), isFalse, reason: '「$label」不能被裁掉');
  }
  expect(tester.takeException(), isNull, reason: '最小宽度下不许 RenderFlex overflow');
}

void main() {
  testWidgets('画廊：320px 下筛选行折行，每个控件都完整可见', (tester) async {
    final store = await _store();
    addTearDown(store.dispose);
    await _pump(tester, const GalleryPage(), store);

    // 前提：这一排确实放不下一行（否则用例没测到折行）。
    // 「全部」有两处（类型 / 状态），取第一个即可 —— 它们在同一组里。
    final firstRow = tester.getRect(find.text('全部').first).top;
    expect(
      tester.getRect(find.text('清除未关联产物')).top,
      greaterThan(firstRow),
      reason: '「清除未关联产物」被挤到后面的行 = 真的折行了',
    );

    await _expectAllVisible(tester, const ['全部', '最新加入', '导出产物', '清除未关联产物']);

    // 筛选选项收进菜单：按钮上只显示**当前值**，选项在展开后才出现。
    expect(find.byTooltip('按类型筛选'), findsOneWidget);
    expect(find.byTooltip('按状态筛选'), findsOneWidget);
    expect(find.byTooltip('排序'), findsWidgets);
    expect(find.textContaining('共 1 个'), findsOneWidget);
  });

  testWidgets('预设库：320px 下筛选行折行，每个控件都完整可见', (tester) async {
    final store = await _store();
    addTearDown(store.dispose);
    await _pump(tester, const PromptsPage(), store);

    // 2026-10-11 起筛选栏是"**组**"（`FilterGroupRow`）：组内联排、放不下整组换行。
    // 「清理」那一组在最右边，窄屏必然被挤到后面的行。
    final firstRow = tester.getRect(find.text('全部').first).top;
    expect(
      tester.getRect(find.text('一键清除未关联')).top,
      greaterThan(firstRow),
      reason: '「一键清除未关联」被挤到后面的行 = 真的折行了',
    );

    await _expectAllVisible(tester, const ['全部', '最新创建', '一键清除未关联']);
    expect(find.byTooltip('按用途筛选'), findsOneWidget);
    expect(find.byTooltip('按状态筛选'), findsOneWidget);
    expect(find.textContaining('共 1 条'), findsOneWidget);
  });

  testWidgets('标签页：320px 下分类行折行，长分类名不被裁', (tester) async {
    final store = await _store();
    addTearDown(store.dispose);
    await _pump(tester, const TagsPage(), store);

    await _expectAllVisible(tester, ['全部分类', '按使用频率']);

    // 分类收进菜单：长分类名只在展开后出现，按钮上仍是「全部分类」。
    await tester.tap(find.byTooltip('按分类筛选'));
    await tester.pumpAndSettle();
    for (final category in _categories) {
      expect(find.text(category), findsWidgets, reason: '「$category」必须在菜单里');
    }
  });

  // 宽窗口：**分区按功能分区显示**（2026-10-11 起筛选选项按功能分区显示，
  // 不再是"所有 chip 挤一行"）。分区标题就是分区的证据。
  testWidgets('画廊：宽窗口下筛选分区排在同一行', (tester) async {
    // 「导出产物」只在桌面出现（`_canExport` 判据是 Windows），连同它的
    // 尺寸一起按桌面密度验证。
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final store = await _store();
    addTearDown(store.dispose);
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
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

    // 分区标题都在
    for (final title in ['类型', '状态', '排序', '导出', '清理']) {
      expect(find.text(title), findsOneWidget, reason: '「$title」分区标题必须在');
    }
    // 菜单化之后每个分区只占一个控件，1600 宽足够全部排在同一行。
    // 分区容器高度不一定相同（菜单组是 Chip，动作组是文字按钮；不同平台的
    // `VisualDensity` 还会再差一档），`Wrap` 按垂直中心对齐，所以比中心线。
    final centers = <double>[
      for (var i = 0; i < find.byType(FilterGroup).evaluate().length; i++)
        tester.getRect(find.byType(FilterGroup).at(i)).center.dy,
    ]..sort();
    expect(
      centers.last - centers.first,
      lessThanOrEqualTo(1),
      reason: '宽窗口下各分区应排在同一行',
    );
    expect(
      centers.last - centers.first,
      lessThanOrEqualTo(2),
      reason: '宽窗口下各分区应排在同一行',
    );
    expect(find.text('最新加入'), findsOneWidget);
    expect(find.byTooltip('按类型筛选'), findsOneWidget);
    expect(find.text('清除未关联产物'), findsOneWidget);

    // 「导出产物」与同一排的「清除未关联产物」同高，并且各自装在一个分区容器里：
    // 以前它是挂在行右侧的独立小按钮，展开筛选后比旁边的容器矮一截、还贴着顶。
    final export = find.widgetWithText(TextButton, '导出产物');
    final clean = find.widgetWithText(TextButton, '清除未关联产物');
    expect(
      tester.getRect(export).height,
      closeTo(tester.getRect(clean).height, 0.01),
      reason: '同一排的控制条必须同高',
    );
    expect(
      find.ancestor(of: export, matching: find.byType(FilterGroup)),
      findsOneWidget,
    );
  });

  // 收起筛选栏：按钮在搜索栏右侧，收起后**露出生效筛选摘要**
  // （否则无法判断处于筛选状态，会误认为"图片数量减少"）
  testWidgets('画廊：收起筛选栏后露出生效筛选摘要', (tester) async {
    final store = await _store();
    addTearDown(store.dispose);
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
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

    // 展开状态：分区标题在、摘要不在
    expect(find.text('类型'), findsOneWidget);
    expect(find.byTooltip('收起筛选'), findsOneWidget);

    await tester.tap(find.byTooltip('收起筛选'));
    await tester.pumpAndSettle();

    // 收起状态：分区没了，但**摘要露出来**（含当前排序档）
    expect(find.text('类型'), findsNothing);
    expect(find.byTooltip('展开筛选'), findsOneWidget);
    expect(
      find.textContaining('最新加入'),
      findsWidgets,
      reason: '收起后必须能看出当前生效的筛选项',
    );
  });

  // 折叠状态需**记住**。
  // 缺少该逻辑时，每次进入画廊都需要重新收起。
  testWidgets('画廊：筛选栏折叠状态被记住', (tester) async {
    final store = await _store();
    addTearDown(store.dispose);
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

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
    expect(store.settings.galleryFiltersCollapsed, isFalse, reason: '默认展开');

    await tester.tap(find.byTooltip('收起筛选'));
    await tester.pumpAndSettle();
    expect(store.settings.galleryFiltersCollapsed, isTrue, reason: '收起后要记进设置');
  });
}
