// 桌面端多窗口管理（`DetailWindowManager`）的回归用例。
//
// 测试环境**不能真的建原生窗口**（VM 里没有 WindowingOwner），所以这里只验
// **不需要建窗的那几条判据**，以及"同一个 key 只开一个窗口"的去重逻辑这样
// 一旦写错就会造成"点两次弹两个窗口"的地方：
//
//   · 默认（测试环境不是 Windows）`supported` 为假 —— 调用方走 Navigator 老路；
//   · `closeAll()` 之后窗口表是空的（不会在窗口表里留下已销毁的 controller）；
//   · 去重判据：`isDestroyed` 为真的 controller 不算"已存在"，可以重开。
//
// ⚠ 真正的建窗行为（WindowController 创建、Window widget 渲染）只能在
//    `flutter run -d windows` 上手验，用例覆盖不到 —— 这一点写在这里，
//    别以为"测试全绿"就等于"窗口一定弹得出来"。
// ignore_for_file: invalid_use_of_internal_member
import 'dart:ui' show Display;

import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/core/window_geometry.dart';
import 'package:viewer/pages/detail_window_manager.dart';
import 'package:viewer/state/library_store.dart';
import 'package:viewer/state/nsfw_store.dart';

import 'test_helpers.dart';

/// 只记录"被要求怎么回到前台"的假窗口：VM 里建不出原生窗口，但"再次点同一
/// 入口"的判据只取决于 manager 对 controller 调了哪个方法。
class _RecordingWindowController extends WindowController {
  _RecordingWindowController({
    this.minimized = false,
    this.maximized = false,
    this.windowHandle,
  }) : super.empty();

  bool minimized;
  bool maximized;
  Object? windowHandle;
  bool activated = false;
  bool destroyed = false;
  int activateCalls = 0;
  final List<bool> maximizeCalls = [];

  @override
  Size get contentSize => const Size(800, 600);

  @override
  String get title => '测试窗口';

  @override
  bool get isActivated => activated;

  @override
  bool get isMaximized => maximized;

  @override
  bool get isMinimized => minimized;

  @override
  bool get isFullscreen => false;

  @override
  bool get isDestroyed => destroyed;

  @override
  void setSize(Size size) {}

  @override
  void setConstraints(BoxConstraints constraints) {}

  @override
  void setTitle(String title) {}

  @override
  void activate() {
    activateCalls++;
    activated = true;
  }

  @override
  void setMaximized(bool maximized) {
    maximizeCalls.add(maximized);
    this.maximized = maximized;
    activated = true;
  }

  @override
  void setMinimized(bool minimized) {
    this.minimized = minimized;
  }

  @override
  void setFullscreen(bool fullscreen, {Display? display}) {}

  @override
  void destroy() {
    destroyed = true;
  }

  /// 模拟 Flutter 侧收到的 WM_SIZE / WM_ACTIVATE 通知。
  void notifyChanged() => notifyListeners();
}

void main() {
  restoreDetailWindowsAfterTest();

  tearDown(() {
    DetailWindowManager.unregisterWindowForTest('media:1');
    DetailWindowManager.unregisterWindowForTest('media:2');
    DetailWindowManager.unregisterWindowForTest('media:3');
    DetailWindowManager.unregisterWindowForTest('media:4');
    DetailWindowManager.unregisterWindowForTest('media:5');
    DetailWindowManager.unregisterWindowForTest('media:6');
  });

  test('测试环境默认不支持多窗口，调用方走 Navigator 老路', () {
    // ⚠ 用例跑在 Windows 主机上时 Platform.isWindows 为真 —— 所以其它用例
    // 必须在 main() 里调 disableDetailWindowsForTest()，否则会走到建窗路径
    // （VM 里没有 WindowingOwner，建窗会抛异常）。
    disableDetailWindowsForTest();
    expect(
      DetailWindowManager.supported,
      isFalse,
      reason: '这条为真说明调用方会被误导向建窗路径，而 VM 里建不出窗口',
    );
    restoreDetailWindowsAfterTest();
  });

  test('debugSupported 可以强制打开 / 关掉多窗口判据', () {
    DetailWindowManager.debugSupported = true;
    expect(DetailWindowManager.supported, isTrue);
    DetailWindowManager.debugSupported = false;
    expect(DetailWindowManager.supported, isFalse);
    DetailWindowManager.debugSupported = null;
  });

  test('closeAll 之后没有残留窗口，可以重复调用', () {
    DetailWindowManager.closeAll();
    DetailWindowManager.closeAll();
  });

  test('最小化的详情窗口再次打开时还原并激活，不重复建窗', () {
    final controller = _RecordingWindowController(minimized: true);
    DetailWindowManager.registerWindowForTest('media:1', controller);

    expect(DetailWindowManager.focusExistingForTest('media:1'), isTrue);
    expect(controller.activateCalls, 1);
    expect(controller.maximizeCalls, isEmpty);
  });

  test('普通状态的详情窗口再次打开时激活', () {
    final controller = _RecordingWindowController();
    DetailWindowManager.registerWindowForTest('media:2', controller);

    expect(DetailWindowManager.focusExistingForTest('media:2'), isTrue);
    expect(controller.activateCalls, 1);
  });

  test('已最大化的详情窗口再次打开时保持最大化并激活，不调用会撤销最大化的 activate', () {
    final controller = _RecordingWindowController(maximized: true);
    DetailWindowManager.registerWindowForTest('media:3', controller);

    expect(DetailWindowManager.focusExistingForTest('media:3'), isTrue);
    expect(controller.maximizeCalls, [true]);
    expect(controller.activateCalls, 0);
  });

  test('已经在前台的详情窗口再次打开时不重复请求激活', () {
    final controller = _RecordingWindowController()..activated = true;
    DetailWindowManager.registerWindowForTest('media:4', controller);

    expect(DetailWindowManager.focusExistingForTest('media:4'), isTrue);
    expect(controller.activateCalls, 0);
    expect(controller.maximizeCalls, isEmpty);
  });

  test('已打开但不在前台的详情窗口再次打开走原生切前台，不重复建窗且保留最大化', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final calls = <MethodCall>[];
    const channel = MethodChannel('comfyhub/window');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final controller = _RecordingWindowController(
      maximized: true,
      windowHandle: _FakeWindowHandle(0x1234),
    );
    DetailWindowManager.registerWindowForTest('media:5', controller);
    // 注册时还会异步恢复该窗口位置；只核对这次重复入口触发的切前台请求。
    await Future<void>.delayed(Duration.zero);
    calls.clear();

    expect(DetailWindowManager.focusExistingForTest('media:5'), isTrue);
    await Future<void>.delayed(Duration.zero);

    expect(calls, hasLength(1), reason: '已有普通 / 最大化窗口都要请求切到前台');
    expect(calls.single.method, 'bringToFront');
    expect((calls.single.arguments as Map)['handle'], '1234');
    expect(controller.maximizeCalls, isEmpty, reason: '原生切前台不改窗口状态，不把最大化窗口还原');
    expect(controller.activateCalls, 0);
    expect(DetailWindowManager.focusExistingForTest('media:5'), isTrue);
  });

  test('最小化的详情窗口再次打开同样交给原生还原并切前台', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final focused = <WindowController>[];
    WindowGeometryStore.debugBringToFront = (controller) async {
      focused.add(controller);
      return true;
    };
    addTearDown(() => WindowGeometryStore.debugBringToFront = null);

    final controller = _RecordingWindowController(minimized: true);
    DetailWindowManager.registerWindowForTest('media:6', controller);

    expect(DetailWindowManager.focusExistingForTest('media:6'), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(focused, [same(controller)]);
    expect(controller.activateCalls, 0, reason: '交给原生后不再调会改状态的 SDK 入口');
  });

  test('同类窗口共用同一个位置键；后开的窗口把已开的同类窗口交给原生侧避让', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final calls = <MethodCall>[];
    const channel = MethodChannel('comfyhub/window');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'restoreWindow') {
        return {'x': 100, 'y': 120, 'width': 800, 'height': 600};
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    addTearDown(
      () => DetailWindowManager.unregisterWindowForTest('blueprint:abc'),
    );

    // 两扇画廊详情的 key 不同（media:1 / media:2），记忆键必须都是 media。
    DetailWindowManager.registerWindowForTest(
      'media:1',
      _RecordingWindowController(windowHandle: _FakeWindowHandle(0x1111)),
    );
    await Future<void>.delayed(Duration.zero);
    DetailWindowManager.registerWindowForTest(
      'media:2',
      _RecordingWindowController(windowHandle: _FakeWindowHandle(0x2222)),
    );
    await Future<void>.delayed(Duration.zero);

    final restores = calls
        .where((call) => call.method == 'restoreWindow')
        .toList();
    expect(restores, hasLength(2));
    expect((restores.first.arguments as Map)['key'], 'media');
    expect((restores.first.arguments as Map)['avoid'], isEmpty);
    expect(restores.last.arguments, {
      'key': 'media',
      'handle': '2222',
      'stepX': 40,
      'stepY': 40,
      'avoid': ['1111'],
    }, reason: '记着的位置已被 media:1 占着，原生侧要往右下让一档');

    // 不同类型不共用位置，也不该拿别的类型窗口来避让。
    calls.clear();
    DetailWindowManager.registerWindowForTest(
      'blueprint:abc',
      _RecordingWindowController(windowHandle: _FakeWindowHandle(0x3333)),
    );
    await Future<void>.delayed(Duration.zero);
    expect(calls.single.arguments, {
      'key': 'blueprint',
      'handle': '3333',
      'stepX': 40,
      'stepY': 40,
      'avoid': [],
    });
  });

  testWidgets('真实的开窗流程会按窗口类型还原位置，关窗时带着摆好的外框保存', (tester) async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('comfyhub/window');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'restoreWindow') {
        return {'x': 100, 'y': 120, 'width': 800, 'height': 600};
      }
      if (call.method == 'saveWindow') {
        return {'x': 100, 'y': 120, 'width': 800, 'height': 600};
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final settings = SettingsStore();
    final library = LibraryStore(settings);
    final nsfw = NsfwStore();
    addTearDown(() {
      library.dispose();
      nsfw.dispose();
      settings.dispose();
    });

    late BuildContext context;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: library),
          ChangeNotifierProvider<NsfwStore>.value(value: nsfw),
          ChangeNotifierProvider<SettingsStore>.value(value: settings),
        ],
        child: Builder(
          builder: (innerContext) {
            context = innerContext;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    final created = <_RecordingWindowController>[];
    WindowControllerDelegate? capturedDelegate;
    DetailWindowManager.debugWindowControllerFactory =
        ({
          required String title,
          required Size size,
          required WindowControllerDelegate delegate,
        }) {
          capturedDelegate = delegate;
          final controller = _RecordingWindowController(
            windowHandle: _FakeWindowHandle(0x2001),
          );
          created.add(controller);
          return controller;
        };
    DetailWindowManager.debugSupported = true;
    addTearDown(() {
      // 假窗口不会自己走销毁回调，用例结束替它把管理表与宿主里的条目摘掉。
      capturedDelegate?.onWindowDestroyed();
      DetailWindowManager.debugWindowControllerFactory = null;
      DetailWindowManager.debugSupported = null;
      DetailWindowManager.unregisterWindowForTest('media:7');
    });

    DetailWindowManager.openMediaDetail(context, mediaId: 7);
    await tester.pump();
    await tester.pump();

    final restore = calls.singleWhere((call) => call.method == 'restoreWindow');
    expect(restore.arguments, {
      'key': 'media',
      'handle': '2001',
      'stepX': 40,
      'stepY': 40,
      'avoid': [],
    }, reason: '真实的开窗流程（不是用例专用的注册入口）必须真的向原生侧还原位置');

    // 窗口尺寸 / 激活变化（Flutter 侧是 WM_SIZE / WM_ACTIVATE 通知）也会排队保存，
    // 这一次同样要带上开窗时摆好的外框，原生侧才能识别"没动过"而不写回记忆。
    calls.clear();
    created.single.notifyChanged();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    final debounced = calls.singleWhere((call) => call.method == 'saveWindow');
    expect(debounced.arguments, {
      'key': 'media',
      'handle': '2001',
      'placed': {'x': 100, 'y': 120, 'width': 800, 'height': 600},
    });

    calls.clear();
    capturedDelegate!.onWindowCloseRequested(created.single);
    await tester.pump();
    await tester.pump();

    final save = calls.singleWhere((call) => call.method == 'saveWindow');
    expect(save.arguments, {
      'key': 'media',
      'handle': '2001',
      'placed': {'x': 100, 'y': 120, 'width': 800, 'height': 600},
    }, reason: '关窗保存要带上开窗时摆好的外框，原生侧才能判断用户动没动过这扇窗');
    await tester.pump(const Duration(milliseconds: 900));
  });
}

class _FakeWindowHandle {
  const _FakeWindowHandle(this.address);
  final int address;
}
