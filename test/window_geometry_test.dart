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

  setUp(() {
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('restore 把窗口类型、句柄和同类型错位量交给原生侧', () async {
    if (!Platform.isWindows) {
      markTestSkipped('窗口位置通道只在 Windows 上有原生接收端');
      return;
    }
    final controller = _HandleWindowController();

    final used = await WindowGeometryStore.restore(
      key: 'media',
      controller: controller,
      offsetIndex: 2,
    );

    expect(used, isTrue);
    expect(calls, hasLength(1));
    expect(calls.single.method, 'restoreWindow');
    expect(calls.single.arguments, {
      'key': 'media',
      'handle': '1234',
      'offsetX': 80,
      'offsetY': 80,
    });
  });

  test('save 只提交窗口类型与句柄，不传位置（位置由原生侧现读）', () async {
    if (!Platform.isWindows) {
      markTestSkipped('窗口位置通道只在 Windows 上有原生接收端');
      return;
    }
    final controller = _HandleWindowController();

    final saved = await WindowGeometryStore.save(
      key: 'prompt-edit',
      controller: controller,
    );

    expect(saved, isTrue);
    expect(calls.single.method, 'saveWindow');
    expect(calls.single.arguments, {'key': 'prompt-edit', 'handle': '1234'});
  });

  test('拿不到原生句柄时直接跳过，不发请求也不报错', () async {
    final controller = _HandleWindowController(address: 0);

    final used = await WindowGeometryStore.restore(
      key: 'media',
      controller: controller,
    );

    expect(used, isFalse);
    expect(calls, isEmpty);
  });
}
