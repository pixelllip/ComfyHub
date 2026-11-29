import 'package:viewer/pages/detail_window_manager.dart';

/// 测试环境初始化：禁用多窗口（测试在 VM 中运行，不是 Windows 桌面）。
///
/// 在测试文件的 `main()` 中调用：
/// ```dart
/// void main() {
///   disableDetailWindowsForTest();
///   // ... 测试
/// }
/// ```
void disableDetailWindowsForTest() {
  DetailWindowManager.debugSupported = false;
}

/// 恢复多窗口的自动平台判断（测试结束后调用）。
void restoreDetailWindowsAfterTest() {
  DetailWindowManager.debugSupported = null;
}
