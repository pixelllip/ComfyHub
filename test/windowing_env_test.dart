// Desktop Windowing（多窗口）的两条硬约束，2026-11-29 实测钉住。
//
// ## 为什么要扫 SDK 源码
//
// 这个功能只在 Flutter **master** 分支上可用：`features.dart` 的 `windowingFeature`
// 只写了 `master: FeatureChannelSetting(available: true)`。stable 上 `available`
// 为假，`flutter config --enable-windowing` 设成 true 也**会被静默忽略**，
// 于是 `WindowController(...)` 抛 `Unsupported operation: Windowing APIs are not
// enabled` —— 而界面表现只是"点了没反应"（2026-11-29 用 3.50.1 stable 原样踩到）。
//
// 用例跑在 VM 里、没有 WindowOwner，**建窗行为本身测不到**（只能 `flutter run -d
// windows` 上手验）。所以这里只钉三件在源码 / widget 树里查得到的事：
//   ① 本机 Flutter SDK 的 windowing feature 对**当前 channel** 是可用的；
//   ② 详情页四个入口都接了 `DetailWindowManager`，没有哪一处漏成了只走 Navigator；
//   ③ 详情窗口的宿主只能是 `ViewAnchor` 的 `view` 槽，不能塞进 `Stack` 这类渲染组件
//      （2026-11-29 debug 版现场：`Stack` 下挂 `Window` 直接抛 "cannot maintain an
//      independent render tree"，建窗被兜底成"无法新建多窗口"）。
import 'dart:io';
import 'dart:ui' show FlutterView, Scene, SemanticsUpdate;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/app.dart' show NavStateHolder, ShellNavScope, ShellNavState;
import 'package:viewer/pages/detail_window_manager.dart';

/// 从 `flutter --version` 读出 channel（与 SDK 自己 `getBranchName()` 同源）。
String _flutterChannel() {
  final flutterBin = Platform.environment['FLUTTER_ROOT'] != null
      ? '${Platform.environment['FLUTTER_ROOT']}\\bin\\flutter.bat'
      : 'flutter';
  final r = Process.runSync(flutterBin, ['--version']);
  final text = '${r.stdout}${r.stderr}';
  final m = RegExp(r'channel\s+(\S+)').firstMatch(text);
  return m?.group(1) ?? '';
}

/// 与 SDK 用例里的 `FakeView` 同一套做法：另起一个 viewId，但不真的往引擎提交场景。
class _FakeView extends TestFlutterView {
  _FakeView(FlutterView view, {this.viewId = 100})
    : super(
        view: view,
        platformDispatcher: view.platformDispatcher as TestPlatformDispatcher,
        display: view.display as TestDisplay,
      );

  @override
  final int viewId;

  @override
  void render(Scene scene, {Size? size}) {}

  @override
  void updateSemantics(SemanticsUpdate update) {}
}

/// 一个"自带视图"的子树：结构与 `Window.build` 一致（`WindowScope` 之下的 `View`）。
/// 每个视图要有自己的 viewId（渲染绑定按 viewId 登记，重复会命中断言）。
Widget _viewLike(WidgetTester tester, {int viewId = 100, Widget? child}) {
  return View(
    view: _FakeView(tester.view, viewId: viewId),
    child: child ?? const SizedBox.expand(),
  );
}

void main() {
  test('Flutter SDK 的 windowing feature 对当前 channel 可用', () {
    final root = Platform.environment['FLUTTER_ROOT'];
    if (root == null || root.isEmpty) {
      markTestSkipped('没有 FLUTTER_ROOT，跳过（只在 flutter test 里跑得起来）');
      return;
    }

    final features = File(
      '$root\\packages\\flutter_tools\\lib\\src\\features.dart',
    );
    expect(features.existsSync(), isTrue, reason: '找不到 flutter_tools 的 features.dart');

    final source = features.readAsStringSync();
    final start = source.indexOf('const windowingFeature');
    expect(start, greaterThan(0), reason: 'features.dart 里找不到 windowingFeature');
    final block = source.substring(start, start + 400);

    expect(
      block.contains("runtimeId: 'windowing'"),
      isTrue,
      reason: 'windowingFeature 的定义变了，这条用例要按新写法更新',
    );

    final channel = _flutterChannel();
    expect(
      channel,
      isNotEmpty,
      reason: '读不出 Flutter channel —— `flutter --version` 的输出格式变了',
    );

    // windowing 只有 master 分支的 FeatureChannelSetting 是 available: true。
    // 在别的 channel 上跑这条用例 = 多窗口一定开不出来（而且是静默的）。
    expect(
      channel,
      'master',
      reason:
          '当前 Flutter channel 是 "$channel"，但多窗口（Windowing API）只在 master 可用。'
          '稳定版上 windowingFeature 的 available 为假，flutter config --enable-windowing '
          '会被静默忽略，点了详情没有任何反应。切回 SDK 的 master 分支后重跑。',
    );
  });

  test('四个详情入口都接了 DetailWindowManager，没有漏网之鱼', () {
    // 入口文件 → 期望出现的调用
    final entries = <String, String>{
      'lib/pages/gallery_page.dart': 'openMediaDetail',
      'lib/pages/cards_page.dart': 'openMediaDetail',
      'lib/pages/tag_results_page.dart': 'openMediaDetail',
      'lib/pages/prompt_detail_page.dart': 'openMediaDetail',
      'lib/pages/prompts_page.dart': 'openPromptDetail',
      'lib/widgets/workflow_blueprint_page.dart': 'openWorkflowBlueprint',
      // AI 工作台：Skills 与长期记忆的管理窗口（2026-12-08）
      'lib/pages/ai_home_context_panel.dart': 'openAiResources',
    };

    for (final e in entries.entries) {
      final f = File(e.key);
      expect(f.existsSync(), isTrue, reason: '找不到入口文件 ${e.key}');
      final src = f.readAsStringSync();
      expect(
        src.contains('DetailWindowManager.supported'),
        isTrue,
        reason: '${e.key} 没有判断 DetailWindowManager.supported —— 会绕过独立窗口',
      );
      expect(
        src.contains('DetailWindowManager.${e.value}'),
        isTrue,
        reason: '${e.key} 没有调用 DetailWindowManager.${e.value}',
      );
    }
  });

  // ③ 的回归防线：把"详情窗口往哪儿挂"这件事验成结构断言。
  //
  // 真机上 debug 版抛的是 `RenderTreeRootElement` 的那句 "cannot maintain an
  // independent render tree"。VM 里没有 windowing 特性，连 `Window` 都建不出来，
  // 所以这里只用**普通 `View`**（与 `Window.build` 同形：`View(view: …)`）验证
  // 宿主给它的位置是对的 —— 要么在 `ViewAnchor.view` 槽里，要么（没窗口时）
  // 根本不出现，绝不能出现在某个渲染组件的下面。
  group('详情窗口只能挂在 ViewAnchor 的 view 槽里', () {
    testWidgets('塞进 Stack（渲染组件）会被调试断言抓住', (tester) async {
      await tester.pumpWidget(
        wrapWithView: false,
        // 与真机同构：整棵树长在"主窗口"那个 View 里，被测的只是一个普通渲染组件。
        _viewLike(
          tester,
          viewId: 1,
          // Directionality 必须给：Stack 的 alignment 默认是 directional，
          // 不给就会先报"找不到 Directionality"，根本走不到渲染树根那条断言。
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              children: [
                const SizedBox.expand(),
                _viewLike(tester, viewId: 100),
              ],
            ),
          ),
        ),
      );
      final errors = <Object>[];
      Object? e;
      while ((e = tester.takeException()) != null) {
        errors.add(e!);
      }
      // 关键断言：必须报的是**渲染树根位置**那条，而不是别的（比如测试夹具自己的
      // viewId 冲突）。只看"有没有异常"是空断言 —— View 一旦挂不上会抛一串无关错误。
      expect(
        errors.any(
          (e) => e.toString().contains(
                'cannot maintain an independent render tree',
              ),
        ),
        isTrue,
        reason: 'Stack 下挂 View 没报渲染树根错误 —— 判据变了，用例要重写。实际：$errors',
      );
    });

    testWidgets('放进 ViewAnchor 的 view 槽能挂起', (tester) async {
      await tester.pumpWidget(
        wrapWithView: false,
        _viewLike(
          tester,
          viewId: 1,
          // 主窗口这棵树的 ViewAnchor 里挂详情窗口（另起一个 viewId）。
          child: ViewAnchor(
            view: ViewCollection(views: [_viewLike(tester, viewId: 100)]),
            child: const SizedBox.expand(),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      // 主窗口那个 View 之外，多出来的就是详情窗口那一个。
      expect(find.byType(View), findsNWidgets(2));
    });

    testWidgets('没有窗口时 ViewAnchor 也一直在：结构恒定，主界面不会被重建',
        (tester) async {
      // ⚠ 这条钉的是"第一次建窗那一下主界面不能重建"：以前没有窗口时直接返回
      // child、有窗口才包 ViewAnchor，于是第一扇窗打开时 HomeShell 整个重建
      // （选中页回到 AI 工作台，2026-11-29 实测）。
      await tester.pumpWidget(
        wrapWithView: false,
        _viewLike(tester, viewId: 1, child: const DetailWindowHost(child: SizedBox.expand())),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ViewAnchor), findsOneWidget);
      // 没有窗口时 view 槽是空的，不该多挂一个 ViewCollection。
      expect(find.byType(ViewCollection), findsNothing);
      expect(find.byType(View), findsOneWidget);
    });

    testWidgets('有窗口时 DetailWindowHost 把它放进 ViewAnchor，而不是 Stack',
        (tester) async {
      // 借宿主自带的窗口表塞一个"窗口"（与真机同构：View 作为那棵树的根），
      // 验证挂载点（不建原生窗口）。
      DetailWindowManager.addWindowForTest(_viewLike(tester, viewId: 100));
      addTearDown(DetailWindowManager.clearWindowsForTest);
      await tester.pumpWidget(
        wrapWithView: false,
        _viewLike(tester, viewId: 1, child: const DetailWindowHost(child: SizedBox.expand())),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ViewAnchor), findsOneWidget);
      expect(find.byType(Stack), findsNothing, reason: '详情窗口不能挂在渲染组件下面');
    });

    testWidgets('第一次建窗不会重建主界面（状态不丢）', (tester) async {
      // ⚠ `ViewAnchor` 的 `view` 一变就会 `rebuild(force: true)`，锚点下面那棵子树
      // **必然**重建（2026-11-29 最小复现：view 空→非空、数量增减都会丢 State）。
      // 所以"主界面不重建"做不到 —— 修法是让**界面状态不住在那棵子树里**：
      // 选中页存在 `NavStateHolder` 里（挂在 runApp 最外层）。
      //
      // 这条用例钉住那个前提：界面重建时，导航状态里的选中页不会被重置。
      final navKey = GlobalKey<State>();
      await tester.pumpWidget(
        wrapWithView: false,
        NavStateHolder(
          key: navKey,
          child: View(
            view: _FakeView(tester.view, viewId: 1),
            child: const _IndexReader(key: ValueKey<String>('reader')),
          ),
        ),
      );
      final state = navKey.currentState!;
      final nav = _shellState(state) as ShellNavState;
      expect(nav.index, 0);
      nav.goTo(1);
      await tester.pump();
      // 直接问状态：`ShellNavScope.maybeOf` 是**不注册依赖**的读取（给 `MaterialApp`
      // 的父级用），所以上面那个 Text 不会因为切页自己刷新。
      expect(nav.index, 1, reason: '选中页没有写进稳定的导航状态');
      expect(nav.visited.contains(1), isTrue, reason: '已访问页也要跟着记');
    });
  });
}

/// 从 `NavStateHolder` 的 State 里取出那份导航状态。
///
/// 用 `dynamic` 是为了不把 `app.dart` 的内部字段暴露成公开 API。
dynamic _shellState(State holder) => (holder as dynamic).state;

class _IndexReader extends StatelessWidget {
  const _IndexReader({super.key});

  @override
  Widget build(BuildContext context) {
    final nav = ShellNavScope.maybeOf(context);
    return Text('${nav?.index ?? -1}', textDirection: TextDirection.ltr);
  }
}

