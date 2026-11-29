// 不同会话区对话**并发进行**的回归（2026-11-27 用户反馈"新版 app 并没有实现"）。
//
// 以前 Run 是 App 级的单实例：A 会话在等回复时，切到 B 也发不出去（提示"正在生成"、
// 按发送只会把 B 那条排进 A 的队列），体验上就是"同一时间只能聊一条"。
//
// 这里钉住四条：
//   1. A 在跑时，B 里发送**当场开自己的 Run**，不排队、也不打断 A；
//   2. 队列按**会话**接续：B 排着的提问只等 B 那一轮，A 还在跑不该压着它；
//   3. 一条会话收尾时，别把还在跑的另一条会话的消息 / 流式正文冲回库里那份；
//   4. 「停止」只停自己那条会话。
//
// 不碰平台通道：事件源是假的，每条会话有自己的一道闸门。

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

/// 事件源：每条会话的第一轮各由一道闸门控制，闸门没开时这一轮"还在生成"。
class _PerConversationSource implements RunEventSource {
  final List<({String conversationId, String text, String runId})> started = [];
  final List<String> cancelled = [];

  /// `conversationId → 闸门`（第 N 轮都等同一道闸门，测试里每条会话只用到第一轮）。
  final Map<String, Completer<void>> gates = {};

  /// 库里那条助手消息的**已落库正文**：真实后端要整轮跑完才写，这里同理。
  final Map<String, List<AiMessage>> stored = {};

  /// 每条会话最近一次发出去的提问（假后端不许把它落库 —— 它整轮跑完才写）。
  final Map<String, String> askedText = {};

  int _runs = 0;

  @override
  bool get isLocal => false;

  @override
  Future<RunHandles> startRun(RunStartRequest request) async {
    _runs++;
    final runId = 'r$_runs';
    started.add((
      conversationId: request.conversationId,
      text: request.text,
      runId: runId,
    ));
    askedText[request.conversationId] = request.text;
    return RunHandles(
      runId: runId,
      conversationId: request.conversationId,
      userMessageId: '${request.conversationId}-u$_runs',
      assistantMessageId: '${request.conversationId}-a$_runs',
    );
  }

  @override
  Stream<AiRunEvent> events(String runId, {int after = 0}) async* {
    final turn = started.firstWhere((s) => s.runId == runId);
    final gate = gates[turn.conversationId];
    if (gate != null) await gate.future;
    yield AiRunEvent('text.delta', {
      'messageId': '${turn.conversationId}-a',
      'text': '${turn.conversationId}：答完了',
    });
    yield const AiRunEvent('run.completed', {});
  }

  @override
  Future<void> cancelRun(String runId, {bool afterAction = false}) async {
    cancelled.add(runId);
    // 真实后端会随即推一条 run.cancelled；这里让那条闸门开出来收尾。
    final turn = started.firstWhere((s) => s.runId == runId);
    final gate = gates[turn.conversationId];
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  Future<bool> answerToolApproval(String callId, bool approved) async => true;

  @override
  Future<AiConversation> createConversation({
    String? conversationId,
    String? title,
    String? providerId,
    String? modelId,
  }) async => AiConversation(
    id: conversationId ?? 'c-new',
    title: title ?? '新对话',
    providerId: providerId,
    modelId: modelId,
  );

  @override
  Future<List<AiMessage>> listMessages(String conversationId) async {
    final base = stored[conversationId];
    if (base != null) return base;
    // 历史两条 + 这一轮**已落库的提问**（与真实后端一致：助手那条要整轮跑完才有）
    return [
      ..._twoMessages(conversationId, 2),
      if (askedText[conversationId] != null)
        AiMessage(
          id: '$conversationId-user',
          conversationId: conversationId,
          seq: 3,
          role: 'user',
          status: 'complete',
          text: askedText[conversationId]!,
        ),
    ];
  }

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
    AiConversation(id: 'c1', title: '会话一', messageCount: 2),
    AiConversation(id: 'c2', title: '会话二', messageCount: 2),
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
}

AiWorkspaceStore _store(_PerConversationSource source) {
  final store = AiWorkspaceStore(
    api: AiApiClient('http://127.0.0.1:8080'),
    source: source,
    prefs: null,
  );
  store.conversations = const [
    AiConversation(id: 'c1', title: '会话一'),
    AiConversation(id: 'c2', title: '会话二'),
  ];
  store.conversation = store.conversations.first;
  store.messages = _twoMessages('c1', 1);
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

/// 一条会话原有的两条历史消息（切换会话后用来验证"没被别处的收尾冲掉"）。
List<AiMessage> _twoMessages(String conversationId, int count) => [
  for (var i = 1; i <= count; i++)
    AiMessage(
      id: '$conversationId-h$i',
      conversationId: conversationId,
      seq: i,
      role: i.isOdd ? 'user' : 'assistant',
      status: 'complete',
      text: '$conversationId 历史 $i',
    ),
];

Future<void> _waitFor(bool Function() condition, {String? reason}) async {
  for (var i = 0; i < 800; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('等不到条件成立${reason == null ? '' : '：$reason'}');
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('A 在跑时切到 B 发送：B 当场开自己的 Run，不排队也不打断 A', () async {
    final source = _PerConversationSource()
      ..gates['c1'] = Completer<void>()
      ..gates['c2'] = Completer<void>();
    final store = _store(source);

    final inA = store.send('A 的问题');
    await _waitFor(
      () => store.sending && source.started.length == 1,
      reason: 'A 应该已经在跑',
    );
    expect(store.isConversationBusy('c1'), isTrue);
    expect(store.isConversationBusy('c2'), isFalse);

    // 切到 B：B 不该被 A 拖住
    await store.openConversation('c2');
    expect(store.sending, isFalse, reason: 'B 没有在跑，不该显示"正在生成"');
    expect(store.streamingMessage, isNull, reason: 'A 的流式气泡不能被画到 B 上');

    final inB = store.send('B 的问题');
    await _waitFor(
      () => source.started.length == 2,
      reason: 'B 的提问必须真的开出一轮 Run，而不是排进队列',
    );
    expect(
      store.queuedMessages,
      isEmpty,
      reason: '并发之后 B 不该因为 A 在跑就被排进队列',
    );
    expect(store.isConversationBusy('c2'), isTrue);
    expect(store.sending, isTrue, reason: '此刻停在 B 上，B 有一轮在跑');

    // 两条会话的流式气泡各在各的页面上。
    // ⚠ 这里必须等一下：`startRun` 返回后还要再把两条气泡插进 `messages`，
    // 落到哪一页取决于那一刻停在谁上面 —— 正是这段窗口最容易出错的地方。
    await _waitFor(
      () => store.messages.any((m) => m.status == 'streaming'),
      reason: 'B 的那条流式气泡还没插进来',
    );
    expect(
      store.messages.where((m) => m.status == 'streaming').single.conversationId,
      'c2',
    );
    await store.openConversation('c1');
    await _waitFor(
      () => store.messages.any((m) => m.status == 'streaming'),
      reason: 'A 那一轮仍在跑，切回来要认回它的流式气泡',
    );
    expect(
      store.messages.where((m) => m.status == 'streaming').single.conversationId,
      'c1',
    );

    source.gates['c1']!.complete();
    source.gates['c2']!.complete();
    await inA;
    await inB;
    // ⚠ 这里只等"两轮都收尾"：停在 A 上时 B 那一轮的事件**按设计不会动 A 的页面**
    // （`_replaceMessage` 按助手消息 id 找，找不到就不改），B 的答案是库里那一份，
    // 切过去才看得到。所以不拿"当前页面上的气泡状态"当并发是否完成的判据。
    await _waitFor(() => !store.anyRunning, reason: '两轮都该收尾');
    expect(store.streamingMessage, isNull, reason: 'A 那一轮结束了，转圈要停');
    await store.openConversation('c2');
    expect(store.streamingMessage, isNull, reason: 'B 那一轮也结束了');
  });

  test('B 排队的提问只等 B 那一轮：A 还在跑也不压着它', () async {
    final source = _PerConversationSource()
      ..gates['c1'] = Completer<void>()
      ..gates['c2'] = Completer<void>();
    final store = _store(source);

    final inA = store.send('A 的问题');
    await _waitFor(() => store.sending && source.started.length == 1);

    await store.openConversation('c2');
    final inB = store.send('B 的问题');
    await _waitFor(() => source.started.length == 2);

    // B 里再发一条 → 进 B 自己的队列（同一条会话仍然只有一轮）
    await store.sendMessage(OutgoingMessage.plain('B 的第二句'));
    expect(store.queuedMessages.map((i) => i.preview), ['B 的第二句']);
    expect(source.started, hasLength(2), reason: '同一会话不许并发两轮');

    // B 那一轮结束 → B 的第二句立刻接上（A 还卡在闸门上）
    source.gates['c2']!.complete();
    await inB;
    await _waitFor(
      () => source.started.length == 3,
      reason: 'B 空出来就该接它自己排着的提问',
    );
    expect(source.started.last.conversationId, 'c2');
    expect(
      store.isConversationBusy('c1'),
      isTrue,
      reason: 'A 那一轮一直没结束，不该被 B 的接续影响',
    );
    expect(store.queuedMessages, isEmpty);

    source.gates['c1']!.complete();
    await inA;
    await _waitFor(() => !store.anyRunning);
  });

  test('一条会话收尾时，不冲掉另一条会话正在长的那条回复', () async {
    final source = _PerConversationSource()
      ..gates['c1'] = Completer<void>()
      ..gates['c2'] = Completer<void>();
    final store = _store(source);

    final inA = store.send('A 的问题');
    await _waitFor(() => store.sending && source.started.length == 1);

    await store.openConversation('c2');
    final inB = store.send('B 的问题');
    await _waitFor(() => source.started.length == 2);

    // A 这一轮先结束：它的收尾会去对齐库、刷会话列表 —— 但此刻屏幕上是 B
    source.gates['c1']!.complete();
    await inA;
    await _waitFor(() => !store.isConversationBusy('c1'));

    expect(
      store.conversation?.id,
      'c2',
      reason: '对齐库不许把用户切回别的会话',
    );
    final live = store.messages.where((m) => m.status == 'streaming');
    expect(live, hasLength(1), reason: 'B 的那一轮还在跑，流式气泡不能被冲掉');
    expect(live.single.conversationId, 'c2');
    expect(
      store.streamingMessage?.id,
      live.single.id,
      reason: '转圈要还挂在 B 这条正在长的回复上（A 的收尾不该把它摘掉）',
    );
    expect(
      store.messages.every((m) => m.conversationId == 'c2'),
      isTrue,
      reason: 'B 的页面上不许出现 A 的消息',
    );

    source.gates['c2']!.complete();
    await inB;
    await _waitFor(() => !store.anyRunning);
  });

  test('「停止」只停当前这条会话，不动另一条', () async {
    final source = _PerConversationSource()
      ..gates['c1'] = Completer<void>()
      ..gates['c2'] = Completer<void>();
    final store = _store(source);

    final inA = store.send('A 的问题');
    await _waitFor(() => store.sending && source.started.length == 1);
    await store.openConversation('c2');
    final inB = store.send('B 的问题');
    await _waitFor(() => source.started.length == 2);

    // 停在 B 上点停止：只有 B 那一轮被取消
    await store.stop();
    await inB;
    expect(source.cancelled, ['r2'], reason: '只取消 B 那一轮');
    expect(store.isConversationBusy('c1'), isTrue);
    await store.openConversation('c1');
    await _waitFor(
      () => store.messages.any((m) => m.status == 'streaming'),
      reason: 'A 那一轮仍在跑，切回来要认回它的流式气泡',
    );
    expect(store.sending, isTrue, reason: 'A 那一轮没被牵连');
    expect(
      store.streamingMessage,
      isNotNull,
      reason: 'A 还在生成，B 的"用户停止"不能被当成 A 的收尾理由',
    );

    source.gates['c1']!.complete();
    await inA;
    await _waitFor(() => !store.anyRunning);
  });
}
