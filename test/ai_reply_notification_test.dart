// 「AI 答完 / 失败发系统通知」的回归：
//
//   1. 成功一轮只发一条，主标题是**触发这次回复的会话名**，摘要是回复的第一句；
//   2. 失败一轮发的是失败通知，摘要带原因；
//   3. 通知偏好默认开启，关掉之后落盘（重启仍然关着）。
//
// 这里不碰任何平台通道：Store 只负责组装 `AiReplyNotice`，发不发由 `lib/app.dart`
// 的注入点决定 —— 那条注入点用一个假的回调就够验。

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

class _FakeSource implements RunEventSource {
  _FakeSource({required this.runEvents});

  /// 这一次 Run 要回放的事件。
  final List<AiRunEvent> runEvents;

  @override
  bool get isLocal => false;

  @override
  Future<RunHandles> startRun(RunStartRequest request) async => RunHandles(
    runId: 'r1',
    conversationId: request.conversationId,
    userMessageId: 'u1',
    assistantMessageId: 'a1',
  );

  @override
  Future<void> cancelRun(String runId, {bool afterAction = false}) async {}

  @override
  Future<bool> answerToolApproval(String callId, bool approved) async => true;

  @override
  Future<AiConversation> createConversation({
    String? conversationId,
    String? title,
    String? providerId,
    String? modelId,
  }) async => AiConversation(
    id: conversationId ?? 'c1',
    title: title ?? '新对话',
    providerId: providerId,
    modelId: modelId,
  );

  @override
  Future<List<AiMessage>> listMessages(String conversationId) async => const [
    AiMessage(
      id: 'u1',
      conversationId: 'c1',
      seq: 1,
      role: 'user',
      status: 'complete',
      text: '画一个角色',
    ),
    AiMessage(
      id: 'a1',
      conversationId: 'c1',
      seq: 2,
      role: 'assistant',
      status: 'complete',
      text: '库里的最终回答',
    ),
  ];

  /// 假源不做精简：没有"完整正文"可另取。
  @override
  Future<List<AiMessagePart>> messageBodyParts(String messageId) async =>
      const [];

  @override
  Future<void> deleteConversation(String conversationId) async {}

  @override
  Future<int> pendingOutbox() async => 0;

  @override
  Future<List<AiConversation>> listConversations() async => const [
    AiConversation(id: 'c1', title: '设计角色卡'),
  ];

  @override
  Stream<AiRunEvent> events(String runId, {int after = 0}) =>
      Stream<AiRunEvent>.fromIterable(runEvents);

  @override
  Future<({bool ok, String? kitVersion, String? reason})> ensureRunKit({
    String? baseUrl,
    String? token,
  }) async => (ok: true, kitVersion: null, reason: null);

  @override
  Future<int> recoverUnfinishedRuns() async => 0;

  @override
  Future<({bool ok, int applied, int pending, String? error})> syncNow({
    String? baseUrl,
    String? token,
  }) async => (ok: true, applied: 0, pending: 0, error: null);

  @override
  Future<({bool ok, String mode, int applied, int cursor, String? error})>
  pullChanges({String? baseUrl, String? token}) async =>
      (ok: true, mode: 'up_to_date', applied: 0, cursor: 0, error: null);

  @override
  Future<bool> answerQuestion(
    String questionId,
    String? answer, {
    int? optionIndex,
  }) async => true;

  @override
  Future<bool> skipQuestion(String questionId) async => true;
}

AiWorkspaceStore _store(_FakeSource source, List<AiReplyNotice> notices) {
  final store = AiWorkspaceStore(
    // `sendMessage` 要读 `_api.baseUrl`（手机本地 Run 的长期记忆落点），
    // 这里不需要它真的出网，给一个不会用到的客户端即可。
    api: AiApiClient('http://127.0.0.1:8080'),
    source: source,
    notifyReply: notices.add,
  );
  store.conversation = const AiConversation(id: 'c1', title: '设计角色卡');
  store.conversations = const [AiConversation(id: 'c1', title: '设计角色卡')];
  store.selectedProvider = const AiProvider(
    id: 'p1',
    displayName: '本机网关',
    api: 'openai-completions',
    baseURL: 'http://127.0.0.1:11434/v1',
    credentialRef: 'P1_KEY',
    endpointTrust: 'loopback',
    enabled: true,
    revision: 1,
    credential: AiCredentialStatus.none,
  );
  store.selectedModel = const AiModel(
    providerId: 'p1',
    id: 'm1',
    displayName: '纯文本模型',
    inputModalities: ['text'],
    tools: true,
    reasoning: false,
    capabilitySource: 'manual',
    enabled: true,
  );
  return store;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('答完：主标题是会话名，摘要取回复第一句（去掉 Markdown 记号）', () async {
    final notices = <AiReplyNotice>[];
    final store = _store(
      _FakeSource(
        runEvents: const [
          AiRunEvent('message.completed', {
            'messageId': 'a1',
            'text': '**第一句结论**\n\n下面是详细说明。',
            'steps': 0,
          }),
          AiRunEvent('run.completed', {'runId': 'r1'}),
        ],
      ),
      notices,
    );

    await store.send('画一个角色');

    expect(notices, hasLength(1), reason: '一轮只发一条通知');
    expect(notices.single.failed, isFalse);
    expect(notices.single.conversationTitle, '设计角色卡');
    expect(notices.single.body, startsWith('已答完：'));
    expect(notices.single.body, contains('第一句结论'));
    expect(
      notices.single.body,
      isNot(contains('**')),
      reason: '摘要里不该带 Markdown 记号',
    );
  });

  test('失败：发失败通知，摘要带原因', () async {
    final notices = <AiReplyNotice>[];
    final store = _store(
      _FakeSource(
        runEvents: const [
          AiRunEvent('run.failed', {
            'runId': 'r1',
            'code': 'UPSTREAM',
            'message': '上游返回 429，请稍后再试',
          }),
        ],
      ),
      notices,
    );

    await store.send('画一个角色');

    expect(notices, hasLength(1));
    expect(notices.single.failed, isTrue);
    expect(notices.single.conversationTitle, '设计角色卡');
    expect(notices.single.body, startsWith('没答成功：'));
    expect(notices.single.body, contains('429'));
  });

  test('通知偏好默认开启；关掉之后落盘', () async {
    final settings = SettingsStore();
    await settings.load();
    expect(settings.aiReplyNotifications, isTrue, reason: '可选关闭 = 默认开着');

    await settings.setAiReplyNotifications(false);
    expect(settings.aiReplyNotifications, isFalse);

    final reopened = SettingsStore();
    await reopened.load();
    expect(reopened.aiReplyNotifications, isFalse, reason: '关掉的状态要能跨重启保持');
  });
}
