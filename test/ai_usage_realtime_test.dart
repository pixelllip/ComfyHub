import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

/// 假事件源：每个 node 由测试手动 emit，验证底栏在整轮收尾前就刷新。
class _LiveSource implements RunEventSource {
  final StreamController<AiRunEvent> _events = StreamController<AiRunEvent>();
  final List<AiMessage> _stored = [];
  int started = 0;
  bool finished = false;

  @override
  bool get isLocal => false;

  @override
  Future<RunHandles> startRun(RunStartRequest request) async {
    started++;
    return RunHandles(
      runId: 'r1',
      conversationId: request.conversationId,
      userMessageId: 'u1',
      assistantMessageId: 'a1',
    );
  }

  @override
  Stream<AiRunEvent> events(String runId, {int after = 0}) => _events.stream;

  void emit(AiRunEvent event) => _events.add(event);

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
  Future<List<AiMessage>> listMessages(String conversationId) async {
    if (conversationId != 'c1') return const [];
    if (finished) return _stored;
    // 真实后端在整轮结束前不落正文 / usage / stats；切走再切回只能靠内存实时状态。
    return const [
      AiMessage(
        id: 'u1',
        conversationId: 'c1',
        seq: 1,
        role: 'user',
        status: 'complete',
        text: '你好',
      ),
      AiMessage(
        id: 'a1',
        conversationId: 'c1',
        seq: 2,
        role: 'assistant',
        status: 'streaming',
        text: '',
      ),
    ];
  }

  @override
  Future<List<AiMessagePart>> messageBodyParts(String messageId) async =>
      const [];

  @override
  Future<void> deleteConversation(String conversationId) async {}

  @override
  Future<int> pendingOutbox() async => 0;

  @override
  Future<List<AiConversation>> listConversations() async => const [
    AiConversation(id: 'c1', title: '会话甲'),
    AiConversation(id: 'c2', title: '会话乙'),
  ];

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

  void finishWith(String text, AiTokenUsage usage, AiRunStats stats) {
    finished = true;
    _stored
      ..clear()
      ..addAll([
        const AiMessage(
          id: 'u1',
          conversationId: 'c1',
          seq: 1,
          role: 'user',
          status: 'complete',
          text: '你好',
        ),
        AiMessage(
          id: 'a1',
          conversationId: 'c1',
          seq: 2,
          role: 'assistant',
          status: 'complete',
          text: text,
          usage: usage,
          runStats: stats,
        ),
      ]);
    emit(
      AiRunEvent('message.completed', {
        'messageId': 'a1',
        'text': text,
        'usage': {
          'inputTokens': usage.inputTokens,
          'outputTokens': usage.outputTokens,
          'cachedTokens': usage.cachedTokens,
          'reasoningTokens': usage.reasoningTokens,
        },
      }),
    );
    emit(const AiRunEvent('run.completed', {'runId': 'r1'}));
    _events.close();
  }
}

AiWorkspaceStore _store(_LiveSource source) {
  final store = AiWorkspaceStore(
    api: AiApiClient('http://127.0.0.1:8080'),
    source: source,
  );
  store.conversations = const [
    AiConversation(id: 'c1', title: '会话甲'),
    AiConversation(id: 'c2', title: '会话乙'),
  ];
  store.conversation = const AiConversation(id: 'c1', title: '会话甲');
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
    contextWindow: 4000,
  );
  return store;
}

Future<void> _waitFor(
  bool Function() condition, {
  required String reason,
}) async {
  for (var i = 0; i < 500; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail(reason);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('每个节点结束就刷新底栏：usage / stats 先于 message.completed 生效，且切会话不丢', () async {
    final source = _LiveSource();
    final store = _store(source);
    final sending = store.send('你好');
    await _waitFor(
      () => source.started == 1 && store.sending,
      reason: '应该已经开了第一轮',
    );
    expect(store.usageSummary.isEmpty, isTrue);

    // 第 1 个模型节点结束：累计用量先到，统计紧随其后。
    source.emit(
      const AiRunEvent('usage.updated', {
        'inputTokens': 1000,
        'outputTokens': 100,
        'cachedTokens': 800,
        'reasoningTokens': 0,
      }),
    );
    await _waitFor(
      () => store.usageSummary.totalTokens == 1100,
      reason: 'usage.updated 到达后底栏 token 应立刻刷新（不等整轮结束）',
    );
    expect(store.sending, isTrue, reason: '整轮还没有收尾');
    expect(store.messages.last.status, 'streaming');
    expect(store.usageSummary.turns, 1);
    expect(store.usageSummary.steps, 1, reason: '老 harness 只有 usage 时也按已收节点推进');
    expect(store.usageSummary.cacheHitPercent, '80');

    source.emit(
      const AiRunEvent('stats.updated', {
        'messageId': 'a1',
        'steps': 1,
        'llmMs': 1000,
        'toolMs': 0,
        'ttftMs': 200,
        'ttftSteps': 1,
        'decodeMs': 800,
        'decodeTokens': 100,
        'contextTokens': 1000,
        'contextWindow': 4000,
        'elapsedMs': 1200,
      }),
    );
    await _waitFor(
      () => store.usageSummary.contextPercent == 25,
      reason: 'stats.updated 到达后上下文占用环应刷新',
    );
    expect(store.usageSummary.steps, 1);
    expect(store.usageSummary.tokensPerSecond, 125);
    expect(store.usageSummary.averageTtftMs, 200);

    // 切走再切回：后端列表里仍是空的 streaming 占位，内存里的实时统计必须盖回来。
    await store.openConversation('c2');
    await store.openConversation('c1');
    expect(store.usageSummary.totalTokens, 1100);
    expect(store.usageSummary.steps, 1);
    expect(store.usageSummary.contextPercent, 25);

    // 第 2 个节点：总量刷新，但直到权威 stats 到达前不重复加步数（权威值覆盖）。
    source.emit(
      const AiRunEvent('usage.updated', {
        'inputTokens': 1800,
        'outputTokens': 250,
        'cachedTokens': 1400,
        'reasoningTokens': 0,
      }),
    );
    await _waitFor(
      () => store.usageSummary.totalTokens == 2050,
      reason: '第二个节点的累计 usage 要立刻刷新',
    );
    expect(store.usageSummary.steps, 1, reason: '已经收到过权威 stats，不能盲目再加一步');
    expect(store.usageSummary.uncachedInputTokens, 400);
    expect(store.usageSummary.cachedTokens, 1400);

    const finalStats = AiRunStats(
      steps: 2,
      llmMs: 2200,
      toolMs: 300,
      ttftMs: 450,
      ttftSteps: 2,
      decodeMs: 1500,
      decodeTokens: 240,
      elapsedMs: 2600,
      contextTokens: 1300,
      contextWindow: 4000,
    );
    source.emit(
      const AiRunEvent('stats.updated', {
        'messageId': 'a1',
        'steps': 2,
        'llmMs': 2200,
        'toolMs': 300,
        'ttftMs': 450,
        'ttftSteps': 2,
        'decodeMs': 1500,
        'decodeTokens': 240,
        'contextTokens': 1300,
        'contextWindow': 4000,
        'elapsedMs': 2600,
      }),
    );
    await _waitFor(
      () => store.usageSummary.steps == 2,
      reason: '第二个模型节点结束，步数应变为 2',
    );
    expect(store.sending, isTrue);
    expect(store.usageSummary.turns, 1);
    expect(store.usageSummary.toolMs, 300);
    expect(store.usageSummary.tokensPerSecond, 160);
    expect(store.usageSummary.averageTtftMs, 225);
    expect(store.usageSummary.contextPercent, 33);

    // 整轮收尾后，历史消息里的 usage + stats 仍然给出同一组数字。
    source.finishWith(
      '答完了',
      const AiTokenUsage(
        inputTokens: 1800,
        outputTokens: 250,
        cachedTokens: 1400,
      ),
      finalStats,
    );
    await sending;
    expect(store.sending, isFalse);
    expect(store.usageSummary.totalTokens, 2050);
    expect(store.usageSummary.steps, 2);
    expect(store.usageSummary.tokensPerSecond, 160);
    expect(store.usageSummary.contextPercent, 33);
  });
}
