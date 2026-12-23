// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/src/widgets/_window.dart';

/// 原生侧给一扇窗口摆好的外框（物理像素，含标题栏与边框）。
///
/// 开窗时记下它，关窗 / 尺寸变化保存时再交回原生侧比对：当前外框和它完全
/// 一样，说明用户没有动过这扇窗 —— 位置只是同类型窗口错位出来的那一档，
/// 不能写回共享的那份记忆，否则每开一次窗口记忆就会往右下漂一截。
@immutable
class WindowBounds {
  const WindowBounds({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final int x;
  final int y;
  final int width;
  final int height;

  /// 原生通道传回来的 `{x, y, width, height}`；形状不对（含旧版 bool 返回值）返回 null。
  static WindowBounds? fromChannel(Object? value) {
    if (value is! Map) return null;
    final x = value['x'];
    final y = value['y'];
    final width = value['width'];
    final height = value['height'];
    if (x is! int || y is! int || width is! int || height is! int) return null;
    if (width <= 0 || height <= 0) return null;
    return WindowBounds(x: x, y: y, width: width, height: height);
  }

  Map<String, Object> toChannel() => {
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };

  @override
  bool operator ==(Object other) =>
      other is WindowBounds &&
      other.x == x &&
      other.y == y &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);

  @override
  String toString() => 'WindowBounds($x, $y, ${width}x$height)';
}

/// 桌面独立窗口的位置记忆（Windows）。
///
/// 原生侧（`windows/runner/window_channel.cpp` + `window_geometry.cpp`）按
/// **窗口类型**记住普通状态下的外框，落在
/// `<工作区根>\app-support\window-geometry.txt`。这里是 Dart 侧的唯一入口：
/// 取当前 controller 的原生窗口句柄，再请原生侧还原或保存。
///
/// 不占用设置项：这是默认行为，用户不需要也不能在设置里关掉它。读写失败只影响
/// "下次是否回到原位置"，不能反过来拦住开窗 / 关窗。
class WindowGeometryStore {
  WindowGeometryStore._();

  static const MethodChannel _channel = MethodChannel('comfyhub/window');

  /// 同一类型同时开多扇时的错位量（逻辑像素）。
  static const int cascadeOffset = 40;

  /// 用例用：替换原生切前台调用（VM 里没有 `comfyhub/window` 通道）。
  @visibleForTesting
  static Future<bool> Function(WindowController controller)? debugBringToFront;

  /// 取 [WindowController] 背后原生窗口的句柄值。
  ///
  /// `WindowControllerWin32` 在 SDK 里带 `@internal`，这里用动态读取避开对
  /// Windows 专属实现的编译期依赖；读不到（测试里的假 controller、还没建出
  /// 原生窗口）一律返回 null，按"这次不记忆位置"处理。
  static int? handleOf(WindowController controller) {
    if (!Platform.isWindows) return null;
    try {
      final dynamic native = controller;
      final dynamic handle = native.windowHandle;
      final dynamic address = handle.address;
      if (address is int && address != 0) return address;
    } on NoSuchMethodError {
      // 测试里的假 controller 或非 Win32 实现：没有 windowHandle 是正常的。
      return null;
    } catch (e) {
      debugPrint('[window-geometry] 取不到原生窗口句柄：$e');
    }
    return null;
  }

  /// 还原 [key] 类型上次记住的外框；没有记录时由原生侧居中到主窗口所在显示器。
  ///
  /// [avoid] 是当前还开着的同类型窗口。它们的普通状态外框占着某个位置时，
  /// 原生侧按 [offset]（逻辑像素）往右下让开一档，直到不与它们同位
  /// （Windows 文件资源管理器的多窗口也是这么错开的）。
  ///
  /// 返回原生侧实际摆好的外框；拿不到原生句柄或通道失败时返回 null。
  static Future<WindowBounds?> restore({
    required String key,
    required WindowController controller,
    List<WindowController> avoid = const [],
    int offset = cascadeOffset,
  }) async {
    final address = handleOf(controller);
    if (address == null) return null;
    final avoidHandles = <String>[];
    for (final other in avoid) {
      final otherAddress = handleOf(other);
      if (otherAddress != null) {
        avoidHandles.add(otherAddress.toRadixString(16));
      }
    }
    final value = await _invoke('restoreWindow', {
      'key': key,
      'handle': address.toRadixString(16),
      'stepX': offset,
      'stepY': offset,
      'avoid': avoidHandles,
    });
    return WindowBounds.fromChannel(value);
  }

  /// 记住 [key] 类型当前的外框；返回窗口此刻的外框，失败返回 null。
  ///
  /// [placed] 是开窗时原生侧摆好的外框。当前外框与它完全相同（用户没拖动 /
  /// 缩放这扇窗，只是按同类型错位摆放）时，原生侧只返回外框，不写回共享记忆。
  static Future<WindowBounds?> save({
    required String key,
    required WindowController controller,
    WindowBounds? placed,
  }) async {
    final address = handleOf(controller);
    if (address == null) return null;
    final value = await _invoke('saveWindow', {
      'key': key,
      'handle': address.toRadixString(16),
      if (placed != null) 'placed': placed.toChannel(),
    });
    return WindowBounds.fromChannel(value);
  }

  /// 把已有独立窗口叫回前台；返回 true 表示已交给原生侧（异步执行）。
  ///
  /// Flutter SDK 的 `WindowController.activate()` 在 Windows 上只调用
  /// `ShowWindow(SW_RESTORE)`：窗口已可见且未最小化时不会真正取得前台，
  /// 最大化窗口还会被还原。这里复用 `comfyhub/window` 通道，由原生侧
  /// `BringWindowToTop` + `SetForegroundWindow` 完成且不改变最大化状态。
  static bool bringToFront(WindowController controller) {
    final debug = debugBringToFront;
    if (debug != null) {
      unawaited(debug(controller));
      return true;
    }
    final address = handleOf(controller);
    if (address == null) return false;
    unawaited(_invoke('bringToFront', {'handle': address.toRadixString(16)}));
    return true;
  }

  /// 通道失败只影响位置记忆，不向调用方抛：返回 null 由上层按"这次不记"处理。
  static Future<Object?> _invoke(
    String method,
    Map<String, Object> args,
  ) async {
    try {
      return await _channel.invokeMethod<Object?>(method, args);
    } on MissingPluginException {
      debugPrint('[window-geometry] 原生侧没有 $method 通道');
      return null;
    } catch (e) {
      debugPrint('[window-geometry] $method 失败：$e');
      return null;
    }
  }
}
