// 「待确认通知」的回归：
//
//   1. 待批清单里**新出现**一项 → 组装一条通知（标题固定、摘要是"在等什么"）；
//   2. 同一项在下一轮 5 秒轮询里还在 → 不再弹（否则每 5 秒骚扰一次）；
//   3. 处理掉之后又来一项 → 照常弹第二条；
//   4. 手机排队的提交 / 多项混在一起 → 说清条数与来源；
//   5. 拉取失败 → 不提醒（拉不到不等于"拿到了新的待办"）；
//   6. 偏好默认开启、关掉之后落盘。
//
// Store 只负责组装 `AiApprovalNotice`，发不发由 `app.dart` 的注入点决定
// （"只在软件不在前台时发"在 test/app_presence_notification_test.dart 里验）。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/state/ai_workspace_store.dart';

/// 假后端：只回答 `GET /api/ai/pending`，清单由用例自己摆。
class _PendingBackend {
  /// 这一轮 `approvals[]` 里有什么。
  List<Map<String, dynamic>> approvals = [];

  /// 接口直接失败（模拟后端不可达 / 接口挂了）。
  bool fails = false;

  int polls = 0;

  MockClient get client => MockClient((request) async {
    final path = Uri.decodeComponent(request.url.path);
    if (path != '/api/ai/pending') {
      return http.Response(
        '[]',
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    polls++;
    if (fails) {
      return http.Response(
        jsonEncode({'error': '待审批接口挂了'}),
        503,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    return http.Response(
      jsonEncode({'asks': <Object>[], 'approvals': approvals}),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });
}

/// 一条桌面 Run 的工具调用（`callId` 不是 `submit:`）。
Map<String, dynamic> _toolCall(String callId, {String name = 'comfy_submit'}) =>
    {
      'callId': callId,
      'runId': 'r1',
      'conversationId': 'c1',
      'name': name,
      'argumentsJson': jsonEncode({'promptId': 311}),
      'askedAt': '2026-09-27T05:31:00Z',
    };

/// 一条手机排队的提交（`callId` 形如 `submit:<queueId>`）。
Map<String, dynamic> _queuedSubmit(String queueId) => {
  'callId': 'submit:$queueId',
  'runId': '',
  'conversationId': 'c1',
  'name': 'comfy_submit',
  'argumentsJson': jsonEncode({'promptId': 310}),
  'askedAt': '2026-09-27T05:30:00Z',
};

(AiWorkspaceStore, List<AiApprovalNotice>) _store(_PendingBackend backend) {
  final notices = <AiApprovalNotice>[];
  final store = AiWorkspaceStore(
    api: AiApiClient('http://127.0.0.1:8080', client: backend.client),
    notifyApproval: notices.add,
  );
  return (store, notices);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('新出现的待批项发一条；同一项下一轮不再发', () async {
    final backend = _PendingBackend();
    final (store, notices) = _store(backend);

    backend.approvals = [_toolCall('call_1')];
    await store.refreshPending();
    expect(notices, hasLength(1));
    expect(notices.single.title, '有条操作在等你确认');
    expect(notices.single.body, contains('comfy_submit'));
    expect(notices.single.body, contains('批准后才会继续'));

    // 5 秒一轮：同一条还在清单里，不许每轮都弹一次
    await store.refreshPending();
    expect(notices, hasLength(1), reason: '同一条只提醒一次');

    // 人处理掉（清单空了）之后又来一条新的 → 照常提醒
    backend.approvals = [];
    await store.refreshPending();
    backend.approvals = [_toolCall('call_2')];
    await store.refreshPending();
    expect(notices, hasLength(2));
  });

  test('手机排队的提交单独说人话', () async {
    final backend = _PendingBackend();
    final (store, notices) = _store(backend);

    backend.approvals = [_queuedSubmit('q1')];
    await store.refreshPending();

    expect(notices, hasLength(1));
    expect(notices.single.body, contains('手机排队的提交'));
    expect(
      notices.single.body,
      contains('批准后才会开始生成'),
      reason: '排队提交点批准之后才真的提交，不能写成"模型继续执行"',
    );
  });

  test('多项待批：说清总数与其中几项来自手机', () async {
    final backend = _PendingBackend();
    final (store, notices) = _store(backend);

    backend.approvals = [_queuedSubmit('q1'), _toolCall('call_1')];
    await store.refreshPending();

    expect(notices, hasLength(1), reason: '同一批只发一条，不按条数连弹');
    expect(notices.single.body, contains('有 2 项操作等你确认'));
    expect(notices.single.body, contains('其中 1 项是手机排队的提交'));
  });

  test('拉取失败不提醒（拉不到 ≠ 拿到新的待办）', () async {
    final backend = _PendingBackend()..fails = true;
    final (store, notices) = _store(backend);

    await store.refreshPending();
    expect(backend.polls, 1);
    expect(notices, isEmpty);
  });

  test('偏好默认开启；关掉之后落盘', () async {
    final settings = SettingsStore();
    await settings.load();
    expect(settings.aiApprovalNotifications, isTrue, reason: '可选关闭 = 默认开着');

    await settings.setAiApprovalNotifications(false);
    expect(settings.aiApprovalNotifications, isFalse);

    final reopened = SettingsStore();
    await reopened.load();
    expect(reopened.aiApprovalNotifications, isFalse, reason: '关掉的状态要能跨重启保持');
    // 两类通知互不牵连：关掉待确认通知不该顺手关掉回复通知
    expect(reopened.aiReplyNotifications, isTrue);
  });
}
