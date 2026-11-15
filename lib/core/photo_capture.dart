import 'dart:io' show File, Platform;

import 'package:flutter/services.dart';

/// 手机相机与「上传前压缩」。
///
/// 为什么上传前要压：手机原图常见 4000×3000 / 5~12MB，直接走局域网既慢又容易撞
/// 手机内联预算（8MB/张）；压缩只生成一份**上传用的副本**，用户相册里的原图不动。
///
/// 只做 Android；桌面走文件选择器（没有"拍一张"这条语义）。
class PhotoCapture {
  PhotoCapture._();

  static const MethodChannel _channel = MethodChannel('comfyhub/photo');

  static bool get supported {
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  /// 打开系统相机拍一张，返回缓存里的文件路径；用户取消返回 null。
  static Future<String?> capture() async {
    if (!supported) throw UnsupportedError('当前平台没有相机通道');
    try {
      return await _channel.invokeMethod<String>('capture');
    } on PlatformException catch (e) {
      if (e.code == 'CANCELLED') return null;
      rethrow;
    }
  }

  /// 压到长边 [maxSide]、JPEG 质量 [quality]；失败/小图原样返回路径。
  ///
  /// 不抛异常是刻意的：压缩只是"让上传更顺"，不是发送的前置条件；
  /// 压缩失败还应该能继续发原图。
  static Future<String> compressForUpload(
    String path, {
    int maxSide = 2048,
    int quality = 88,
  }) async {
    if (!supported) return path;
    try {
      final size = await File(path).length();
      if (size <= 8 * 1024 * 1024) return path;
      final out = await _channel.invokeMethod<String>('compress', {
        'path': path,
        'maxSide': maxSide,
        'quality': quality,
      });
      return (out == null || out.isEmpty) ? path : out;
    } catch (_) {
      return path;
    }
  }
}
