import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 手机端启动的硬约束：media_kit 已从项目中移除。
///
/// 2026-11-15 真机事故（黑屏卡在启动页）：`MediaKit.ensureInitialized()` 无条件执行，
/// 而安卓包里没有 `libmpv.so`。2026-11-29 起 Windows 视频改用系统播放器
/// （见 `widgets/windows_video_card.dart`），media_kit 依赖整体移除。
///
/// 这个测试确保 media_kit 不会被意外加回来。
void main() {
  test('main.dart 不再引用 media_kit（已改用系统播放器）', () {
    final source = File('lib/main.dart').readAsStringSync();
    expect(
      source.contains('MediaKit.ensureInitialized'),
      isFalse,
      reason: 'media_kit 已移除，main.dart 不应再调用 MediaKit.ensureInitialized()',
    );
    expect(
      source.contains("import 'package:media_kit"),
      isFalse,
      reason: 'media_kit 已移除，main.dart 不应再 import media_kit',
    );
  });
}
