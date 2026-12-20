// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/src/widgets/_window.dart';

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
  static Future<bool> Function(WindowController controller)?
  debugBringToFront;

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
  /// [offsetIndex] 是当前同时打开的同类型窗口序号，原生侧按 `cascadeOffset`
  /// 依次错开。返回是否用到了记住的位置。
  static Future<bool> restore({
    required String key,
    required WindowController controller,
    int offsetIndex = 0,
  }) async {
    final address = handleOf(controller);
    if (address == null) return false;
    return _invoke('restoreWindow', {
      'key': key,
      'handle': address.toRadixString(16),
      'offsetX': offsetIndex * cascadeOffset,
      'offsetY': offsetIndex * cascadeOffset,
    });
  }

  /// 记住 [key] 类型当前的外框。失败只留日志，不向用户报错。
  static Future<bool> save({
    required String key,
    required WindowController controller,
  }) async {
    final address = handleOf(controller);
    if (address == null) return false;
    return _invoke('saveWindow', {
      'key': key,
      'handle': address.toRadixString(16),
    });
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
    unawaited(
      _invoke('bringToFront', {'handle': address.toRadixString(16)}),
    );
    return true;
  }

  static Future<bool> _invoke(String method, Map<String, Object> args) async {
    try {
      return await _channel.invokeMethod<bool>(method, args) ?? false;
    } on MissingPluginException {
      debugPrint('[window-geometry] 原生侧没有 $method 通道');
      return false;
    } catch (e) {
      debugPrint('[window-geometry] $method 失败：$e');
      return false;
    }
  }
}
