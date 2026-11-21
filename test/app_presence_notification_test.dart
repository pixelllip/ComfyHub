// 「系统通知只在软件不在前台时发」的回归。
//
// 判据在 `SystemNotifications.showReply` / `showApproval`（两个系统出口）里：
//   · 前台（resumed）→ 一条都不发；
//   · 切到别的程序（inactive）/ 最小化（hidden）/ 手机切后台（paused）→ 照样发；
//   · 回到前台之后又不再发。
//
// 真正发通知的那一侧是平台相关的（Windows 是 `local_notifier` 的 toast，
// Android 是 `comfyhub/notifications` 方法通道），用例不碰原生插件 ——
// 用 `SystemNotifications.debugSender` / `debugApprovalSender` 换掉出口，
// 只验"发不发、发了几条、标题对不对"。
//
// 生命周期用 `flutter/lifecycle` 的入站消息模拟，与原生一侧走同一条解析路径
// （`ServicesBinding._generateStateTransitions`），不直接改 binding 的私有状态。

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:viewer/core/app_presence.dart';
import 'package:viewer/core/system_notifications.dart';

/// 拦下真正发往系统的那一步，返回收到的通知。
List<({String title, String body, bool failed})> _mockSender() {
  final sent = <({String title, String body, bool failed})>[];
  SystemNotifications.debugSender = (title, body, failed) async {
    sent.add((title: title, body: body, failed: failed));
    return true;
  };
  addTearDown(() => SystemNotifications.debugSender = null);
  return sent;
}

/// 从"平台"推一条生命周期消息（与原生侧同一条通道）。
Future<void> _lifecycle(AppLifecycleState state, WidgetTester tester) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.lifecycle.name,
    SystemChannels.lifecycle.codec.encodeMessage(
      'AppLifecycleState.${state.name}',
    ),
    (_) {},
  );
}

Future<bool> _showReply() => SystemNotifications.showReply(
  title: '设计角色卡',
  body: '已答完：第一句结论',
  failed: false,
);

/// 拦下"待确认通知"真正发往系统的那一步，返回收到的通知。
///
/// 与 [_mockSender] 分开：两类通知各用自己的出口，互不掩盖。
List<({String title, String body})> _mockApprovalSender() {
  final sent = <({String title, String body})>[];
  SystemNotifications.debugApprovalSender = (title, body) async {
    sent.add((title: title, body: body));
    return true;
  };
  addTearDown(() => SystemNotifications.debugApprovalSender = null);
  return sent;
}

Future<bool> _showApproval() => SystemNotifications.showApproval(
  title: '有条操作在等你确认',
  body: 'AI 想执行「comfy_submit」，批准后才会继续。',
);

/// 这台设备有没有接系统通知（非 Windows / Android 的宿主上用例直接跳过）。
final bool _supported = SystemNotifications.supported;

void main() {
  tearDown(AppPresence.debugReset);

  testWidgets('窗口在前台：一条系统通知都不发', (tester) async {
    AppPresence.install();
    await _lifecycle(AppLifecycleState.resumed, tester);
    expect(AppPresence.isForeground, isTrue);

    final sent = _mockSender();
    expect(await _showReply(), isFalse, reason: '前台时不算"真的交给了系统"');
    expect(sent, isEmpty, reason: '回复就在界面上，不该再弹系统通知');
  }, skip: !_supported);

  testWidgets('切到别的程序（inactive）才发，回到前台后又不再发', (tester) async {
    AppPresence.install();
    await _lifecycle(AppLifecycleState.resumed, tester);
    final sent = _mockSender();

    await _lifecycle(AppLifecycleState.inactive, tester);
    expect(AppPresence.isForeground, isFalse);
    expect(await _showReply(), isTrue);
    expect(sent, hasLength(1));
    expect(sent.single.title, '设计角色卡');
    expect(sent.single.failed, isFalse);

    await _lifecycle(AppLifecycleState.resumed, tester);
    expect(AppPresence.isForeground, isTrue);
    expect(await _showReply(), isFalse);
    expect(sent, hasLength(1), reason: '回到窗口之后不再追加通知');
  }, skip: !_supported);

  testWidgets('最小化（hidden）也算不在前台', (tester) async {
    AppPresence.install();
    await _lifecycle(AppLifecycleState.resumed, tester);
    final sent = _mockSender();

    await _lifecycle(AppLifecycleState.inactive, tester);
    await _lifecycle(AppLifecycleState.hidden, tester);
    expect(AppPresence.isForeground, isFalse);
    expect(await _showReply(), isTrue);
    expect(sent, hasLength(1));

    // 收尾回到前台，别把后面的用例留在后台状态
    await _lifecycle(AppLifecycleState.inactive, tester);
    await _lifecycle(AppLifecycleState.resumed, tester);
  }, skip: !_supported);

  testWidgets('手机切后台（paused）也算不在前台', (tester) async {
    AppPresence.install();
    await _lifecycle(AppLifecycleState.resumed, tester);
    final sent = _mockSender();

    await _lifecycle(AppLifecycleState.inactive, tester);
    await _lifecycle(AppLifecycleState.hidden, tester);
    await _lifecycle(AppLifecycleState.paused, tester);
    expect(AppPresence.isForeground, isFalse);
    expect(await _showReply(), isTrue);
    expect(sent, hasLength(1));

    // 收尾：paused → hidden → inactive → resumed
    for (final state in const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      await _lifecycle(state, tester);
    }
    expect(AppPresence.isForeground, isTrue);
  }, skip: !_supported);

  testWidgets('待确认通知也走同一条前台判据：前台不发，切到后台才发', (tester) async {
    AppPresence.install();
    await _lifecycle(AppLifecycleState.resumed, tester);
    final sent = _mockApprovalSender();

    expect(await _showApproval(), isFalse, reason: '审批卡就在界面上，不重复提醒');
    expect(sent, isEmpty);

    await _lifecycle(AppLifecycleState.inactive, tester);
    expect(await _showApproval(), isTrue);
    expect(sent, hasLength(1));
    expect(sent.single.title, '有条操作在等你确认');
    expect(sent.single.body, contains('comfy_submit'));

    await _lifecycle(AppLifecycleState.resumed, tester);
    expect(await _showApproval(), isFalse);
    expect(sent, hasLength(1), reason: '回到窗口之后不再追加通知');
  }, skip: !_supported);
}
