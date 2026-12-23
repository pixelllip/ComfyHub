// ignore_for_file: invalid_use_of_internal_member

import 'dart:io' show Platform;
import 'dart:ui' show Display;

import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/core/window_geometry.dart';

class _FakeHandle {
  const _FakeHandle(this.address);
  final int address;
}

/// 只暴露一个假的原生句柄：不建原生窗口，验证 Dart 侧发出去的请求内容。
class _HandleWindowController extends WindowController {
  _HandleWindowController({int address = 0x1234}) : super.empty() {
    windowHandle = _FakeHandle(address);
  }

  late dynamic windowHandle;

  @override
  Size get contentSize => const Size(800, 600);

  @override
  String get title => '测试窗口';

  @override
  bool get isActivated => false;

  @override
  bool get isMaximized => false;

  @override
  bool get isMinimized => false;

  @override
  bool get isFullscreen => false;

  @override
  bool get isDestroyed => false;

  @override
  void setSize(Size size) {}

  @override
  void setConstraints(BoxConstraints constraints) {}

  @override
  void setTitle(String title) {}

  @override
  void activate() {}

  @override
  void setMaximized(bool maximized) {}

  @override
  void setMinimized(bool minimized) {}

  @override
  void setFullscreen(bool fullscreen, {Display? display}) {}

  @override
  void destroy() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('comfyhub/window');
  late List<MethodCall> calls;
  late Map<String, Object?> replies;

  setUp(() {
    calls = [];
    replies = {
      'restoreWindow': {'x': 100, 'y': 120, 'width': 800, 'height': 600},
      'saveWindow': {'x': 100, 'y': 120, 'width': 800, 'height': 600},
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return replies[call.method];
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('restore 把窗口类型、句柄、错位步长和同类型窗口句柄交给原生侧', () async {
    if (!Platform.isWindows) {
      markTestSkipped('窗口位置通道只在 Windows 上有原生接收端');
      return;
    }
    final controller = _HandleWindowController();
    final other = _HandleWindowController(address: 0x5678);

    final placed = await WindowGeometryStore.restore(
      key: 'media',
      controller: controller,
      avoid: [other],
      offset: 40,
    );

    expect(
      placed,
      const WindowBounds(x: 100, y: 120, width: 800, height: 600),
      reason: '原生侧摆好的外框要传回来，后面保存时才能判断用户动没动过窗口',
    );
    expect(calls, hasLength(1));
    expect(calls.single.method, 'restoreWindow');
    expect(calls.single.arguments, {
      'key': 'media',
      'handle': '1234',
      'stepX': 40,
      'stepY': 40,
      'avoid': ['5678'],
    });
  });

  test('save 把窗口类型、句柄和开窗时摆好的外框交给原生侧，并取回此刻外框', () async {
    if (!Platform.isWindows) {
      markTestSkipped('窗口位置通道只在 Windows 上有原生接收端');
      return;
    }
    final controller = _HandleWindowController();
    const placed = WindowBounds(x: 140, y: 160, width: 800, height: 600);
    replies['saveWindow'] = {'x': 200, 'y': 220, 'width': 900, 'height': 650};

    final saved = await WindowGeometryStore.save(
      key: 'prompt-edit',
      controller: controller,
      placed: placed,
    );

    expect(saved, const WindowBounds(x: 200, y: 220, width: 900, height: 650));
    expect(calls.single.method, 'saveWindow');
    expect(calls.single.arguments, {
      'key': 'prompt-edit',
      'handle': '1234',
      'placed': {'x': 140, 'y': 160, 'width': 800, 'height': 600},
    });
  });

  test('save 没给 placed 时不传这个字段（主窗口 / 没有摆位信息的窗口）', () async {
    if (!Platform.isWindows) {
      markTestSkipped('窗口位置通道只在 Windows 上有原生接收端');
      return;
    }
    final controller = _HandleWindowController();

    final saved = await WindowGeometryStore.save(
      key: 'prompt-edit',
      controller: controller,
    );

    expect(saved, isNotNull);
    expect(calls.single.arguments, {'key': 'prompt-edit', 'handle': '1234'});
  });

  test('拿不到原生句柄时直接跳过，不发请求也不报错', () async {
    final controller = _HandleWindowController(address: 0);

    final placed = await WindowGeometryStore.restore(
      key: 'media',
      controller: controller,
    );
    final saved = await WindowGeometryStore.save(
      key: 'media',
      controller: controller,
    );

    expect(placed, isNull);
    expect(saved, isNull);
    expect(calls, isEmpty);
  });

  test('原生侧回旧版 bool 或通道失败时按没摆位处理，不抛', () async {
    if (!Platform.isWindows) {
      markTestSkipped('窗口位置通道只在 Windows 上有原生接收端');
      return;
    }
    replies['restoreWindow'] = true;
    replies['saveWindow'] = false;
    final controller = _HandleWindowController();

    final placed = await WindowGeometryStore.restore(
      key: 'media',
      controller: controller,
    );
    final saved = await WindowGeometryStore.save(
      key: 'media',
      controller: controller,
    );

    expect(placed, isNull);
    expect(saved, isNull);
  });
}
