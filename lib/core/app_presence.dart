import 'package:flutter/widgets.dart';

/// 软件此刻在不在前台 —— 系统通知的唯一判据。
///
/// 状态取自 Flutter 的生命周期，不自己数窗口：
///   * Windows：窗口有焦点是 `resumed`，切到别的程序是 `inactive`，最小化是 `hidden`；
///   * Android：切到后台或锁屏会依次经过 `inactive`、`hidden`、`paused`。
///
/// 还没有收到第一条生命周期消息时按**前台**算：宁可少弹一条，也不要在窗口正被
/// 看着的时候弹。监听在 `main()` 里装一次，之后不再摘。
class AppPresence {
  AppPresence._();

  static AppLifecycleState? _state;
  static WidgetsBinding? _binding;
  static bool _installed = false;

  /// 只有 `resumed` 算前台；`inactive` / `hidden` / `paused` / `detached` 都不算。
  static bool get isForeground {
    final state = _state;
    return state == null || state == AppLifecycleState.resumed;
  }

  /// 装生命周期监听，进程内只装一次。
  ///
  /// 用 [WidgetsBindingObserver] 而不是 `AppLifecycleListener`：这里只收原始状态，
  /// 不需要按状态分发；后者会对状态跳变做断言，而桌面端的状态序列由原生一侧给出，
  /// 不该因为多收到一条消息就让调试构建崩掉。
  static void install() {
    if (_installed) return;
    final binding = WidgetsBinding.instance;
    _binding = binding;
    _state = binding.lifecycleState;
    binding.addObserver(_observer);
    _installed = true;
  }

  static final WidgetsBindingObserver _observer = _PresenceObserver();

  /// 用例用：摘掉监听并把状态清回"还不知道"。
  @visibleForTesting
  static void debugReset() {
    _binding?.removeObserver(_observer);
    _binding = null;
    _state = null;
    _installed = false;
  }
}

class _PresenceObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    AppPresence._state = state;
  }
}
