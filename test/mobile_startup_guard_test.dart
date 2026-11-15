import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 手机端启动的硬约束：`MediaKit.ensureInitialized()` **只能在 Windows 上**调用。
///
/// 2026-11-15 真机事故（黑屏卡在启动页，一句界面提示都没有）：
/// 这一行原来无条件执行，而安卓包里没有 `libmpv.so`（手机走官方 `video_player`，
/// 见 `lib/widgets/video_view.dart` 的 `PlatformVideoView`）。于是
/// `MediaKit.ensureInitialized` 抛 `Cannot find libmpv.so`，`main()` 在
/// `runApp` 之前就结束了 —— 进程还活着、引擎也在跑，但一个像素都画不出来。
///
/// 为什么扫源码而不是把 `main()` 跑一遍：`main()` 会真的去初始化引擎与偏好目录，
/// 在单测进程里既慢又会写盘。这里的判据只有一条 —— **那行调用前面必须紧挨着一个
/// `Platform.isWindows` 条件**，改了就必须看得见。
void main() {
  test('main.dart 只在 Windows 上初始化 media_kit（安卓没有 libmpv.so）', () {
    final source = File('lib/main.dart').readAsStringSync();
    final call = source.indexOf('MediaKit.ensureInitialized()');
    expect(
      call,
      greaterThan(0),
      reason: 'main.dart 里找不到 MediaKit.ensureInitialized()，测试与实现已脱节',
    );

    final guard = source.lastIndexOf('Platform.isWindows', call);
    expect(
      guard,
      greaterThan(0),
      reason:
          '这行调用前面没有 Platform.isWindows 判据。'
          '安卓没有 libmpv.so，无条件初始化会让 main() 在 runApp 之前抛异常（整屏黑）。',
    );

    final between = source.substring(guard, call);
    expect(
      between.contains('}'),
      isFalse,
      reason:
          'Platform.isWindows 的条件块在这行之前就结束了 —— '
          '这行实际上又变成无条件执行（安卓启动必黑屏）。',
    );
  });
}
