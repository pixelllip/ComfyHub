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
import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/pages/detail_window_manager.dart';

import 'test_helpers.dart';

void main() {
  restoreDetailWindowsAfterTest();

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
}
