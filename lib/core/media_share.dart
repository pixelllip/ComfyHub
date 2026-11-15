import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// 把缓存到本机的一条产物交给**系统分享面板**。
///
/// 与「保存到手机相册」的区别：保存是让文件进相册，分享是发给别的 App（微信 / 相册 /
/// 云盘…）。手机用户拿到图的下一步通常就是发给别人，所以这条是必要的退路。
///
/// 只做 Android：桌面没有"系统分享面板"这套语义（桌面有导出 / 资源管理器）。
class MediaShare {
  MediaShare._();

  static const MethodChannel _channel = MethodChannel('comfyhub/share');

  static bool get supported {
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  /// [path] 必须是本机已有文件（通常是 [MediaCache] 的缓存原件）。
  /// 失败抛异常，由调用方如实显示 —— 不静默当作"分享成功"。
  static Future<void> shareFile({
    required String path,
    required String mime,
  }) async {
    if (!supported) throw UnsupportedError('当前平台没有系统分享面板');
    final ok = await _channel.invokeMethod<bool>('shareFile', {
      'path': path,
      'mime': mime,
    });
    if (ok != true) throw StateError('系统没有打开分享面板');
  }
}
