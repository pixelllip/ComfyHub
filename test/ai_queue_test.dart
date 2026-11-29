// 「生成中提交的新问题排队」的回归：
//
//   1. 正在生成时提交不再被拒绝，而是按顺序排队；
//   2. 当前这一轮结束后自动按提交顺序发出；
//   3. 「立即推送」把某一条挪到队首，并请求后端**软取消**（`afterAction`）——
//      已经说出去的话不截断，这一轮跑完再收尾。
//
// 不碰任何平台通道：事件源是假的，Store 只负责排队与接续。

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

/// 每一轮都由一个闸门控制：闸门没开时这一轮"还在生成"。
class _QueueSource implements RunEventSource {
  final List<String> started = [];
  final List<({String runId, bool afterAction})> cancelled = [];
  Completer<void>? gate;
  int _runs = 0;

  @override
  bool get isLocal => false;

  @override
  Future<RunHandles> startRun(RunStartRequest request) async {
    _runs++;
    started.add(request.text);
    return RunHandles(
      runId: 'r$_runs',
      conversationId: 'c1',
      userMessageId: 'u$_runs',
      assistantMessageId: 'a$_runs',
    );
  }

  @override
  Stream<AiRunEvent> events(String runId, {int after = 0}) async* {
    final held = gate;
    if (held != null) await held.future;
    yield const AiRunEvent('message.completed', {
      'messageId': 'a',
      'text': '答完了',
    });
    yield AiRunEvent('run.completed', {'runId': runId});
  }

  @override
  Future<void> cancelRun(String runId, {bool afterAction = false}) async {
    cancelled.add((runId: runId, afterAction: afterAction));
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
    id: conversationId ?? 'c1',
    title: title ?? '新对话',
    providerId: providerId,
    modelId: modelId,
  );

  @override
  Future<List<AiMessage>> listMessages(String conversationId) async => const [];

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
    AiConversation(id: 'c1', title: '排队测试'),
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

AiWorkspaceStore _store(_QueueSource source) {
  final store = AiWorkspaceStore(
    api: AiApiClient('http://127.0.0.1:8080'),
    source: source,
  );
  store.conversation = const AiConversation(id: 'c1', title: '排队测试');
  store.conversations = const [AiConversation(id: 'c1', title: '排队测试')];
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

/// 等到条件成立（假源里都是微任务，几轮事件循环足够）。
Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 500; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('等不到条件成立');
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('生成中提交 → 排队；这一轮结束后按提交顺序自动发出', () async {
    final source = _QueueSource()..gate = Completer<void>();
    final store = _store(source);

    final first = store.send('第一句');
    await _waitFor(() => store.sending && source.started.length == 1);

    // 生成中再发两条：都不许被拒绝，也不许开第三个 Run
    await store.sendMessage(OutgoingMessage.plain('第二句'));
    await store.sendMessage(OutgoingMessage.plain('第三句'));
    expect(store.queuedMessages.map((item) => item.preview), ['第二句', '第三句']);
    expect(source.started, ['第一句'], reason: '当前这一轮还没结束');

    // 排队中的正文可以改：改完仍排在原位，发出去的是改过的那句
    store.editQueuedMessage(
      store.queuedMessages.first.id,
      OutgoingMessage.plain('第二句（改过）'),
    );
    expect(store.queuedMessages.first.preview, '第二句（改过）');

    // 这一轮结束 → 队列自动按顺序接上
    source.gate!.complete();
    await first;
    await _waitFor(() => !store.sending && store.queuedMessages.isEmpty);
    expect(source.started, ['第一句', '第二句（改过）', '第三句']);
  });

  test('立即推送：挪到队首、请求软取消，这一轮结束后先答它', () async {
    final source = _QueueSource()..gate = Completer<void>();
    final store = _store(source);

    final first = store.send('第一句');
    await _waitFor(() => store.sending && source.started.length == 1);
    await store.sendMessage(OutgoingMessage.plain('第二句'));
    await store.sendMessage(OutgoingMessage.plain('第三句'));

    await store.pushQueuedNow(store.queuedMessages.last.id);
    expect(store.queuedMessages.first.preview, '第三句', reason: '被推送的那条要排到队首');
    expect(source.cancelled, hasLength(1));
    expect(
      source.cancelled.single.afterAction,
      isTrue,
      reason: '必须是"当前动作结束后停"，不能把已经说出去的话截断',
    );

    source.gate!.complete();
    await first;
    await _waitFor(() => !store.sending && store.queuedMessages.isEmpty);
    expect(source.started, ['第一句', '第三句', '第二句']);
  });

  test('立即推送一长段提示词：输入区上方的提示只取一小段摘要（用户 bug）', () async {
    final source = _QueueSource()..gate = Completer<void>();
    final store = _store(source);
    // 真实场景：排队的那条是整段生图提示词（几百上千字）。
    final longPrompt = 'a character reference sheet for one single character — '
        'full-length front view on the left, profile in the middle, back view on '
        'the right, identical outfit and lighting, clean 2.5D anime illustration '
        'with crisp unbroken contour lines and soft frontal key light. '
        '${'更多描述文字 ' * 40}';

    final first = store.send('第一句');
    await _waitFor(() => store.sending && source.started.length == 1);
    await store.sendMessage(OutgoingMessage.plain(longPrompt));

    await store.pushQueuedNow(store.queuedMessages.single.id);
    expect(store.notice, startsWith('当前这一轮结束就回答：'));
    expect(
      store.notice!.runes.length,
      lessThan(80),
      reason: '横幅是一句话，不能把整段提示词搬进来（会把输入区顶掉大半屏）',
    );
    expect(store.notice, endsWith('…'), reason: '被截断时要有省略号');
    expect(
      store.queuedMessages.single.preview.runes.length,
      greaterThan(200),
      reason: '队列里的完整正文一个字都不能少',
    );

    source.gate!.complete();
    await first;
    await _waitFor(() => !store.sending && store.queuedMessages.isEmpty);
  });
}
