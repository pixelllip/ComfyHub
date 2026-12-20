// 并发会话的回归：不同会话可以同时各跑一轮，提问卡与输入区（整个下方控件）
// 按会话互相独立。
//
//   1. A 会话还在生成时，切到 B 发送 → B **立刻**开新 Run（不再排进同一条全局队列）；
//   2. 同一条会话内仍然排队（不会开出两条）；
//   3. A 的提问卡只出现在 A：切到 B 时输入区是普通输入框，切回来仍然是那张卡；
//   4. 停止只停当前会话的那一轮；
//   5. 后台会话的流式增量**不通知界面**（不重建可见会话），切回来才读内存里那份；
//   6. 附件托盘按会话各一份。
//
// 不碰任何平台通道：事件源是假的，每个 Run 一条自己的 StreamController。

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

class _SessionSource implements RunEventSource {
  final Map<String, StreamController<AiRunEvent>> _streams = {};
  final List<({String runId, String conversationId, String text})> started = [];
  final List<({String runId, bool afterAction})> cancelled = [];
  int _seq = 0;

  @override
  bool get isLocal => false;

  @override
  Future<RunHandles> startRun(RunStartRequest request) async {
    _seq++;
    final runId = 'r$_seq';
    _streams[runId] = StreamController<AiRunEvent>.broadcast();
    started.add((
      runId: runId,
      conversationId: request.conversationId,
      text: request.text,
    ));
    return RunHandles(
      runId: runId,
      conversationId: request.conversationId,
      userMessageId: 'u$_seq',
      assistantMessageId: 'a$_seq',
    );
  }

  @override
  Stream<AiRunEvent> events(String runId, {int after = 0}) =>
      _streams[runId]!.stream;

  void emit(String runId, AiRunEvent event) => _streams[runId]!.add(event);

  /// 答完这一轮：`message.completed` + `run.completed`，然后关流。
  Future<void> finish(String runId, {String text = '答完了'}) async {
    final controller = _streams[runId]!;
    controller.add(AiRunEvent('message.completed', {'text': text}));
    controller.add(AiRunEvent('run.completed', {'runId': runId}));
    await controller.close();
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
}

AiWorkspaceStore _store(_SessionSource source) {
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
  );
  return store;
}

Future<void> _waitFor(bool Function() condition, {String? reason}) async {
  for (var i = 0; i < 1000; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail(reason ?? '等不到条件成立');
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('A 会话生成中切到 B：B 立刻开新 Run，同一条会话内仍然排队', () async {
    final source = _SessionSource();
    final store = _store(source);

    final a = store.send('甲的第一问');
    await _waitFor(
      () => store.sending && source.started.length == 1,
      reason: 'A 应该已经开始生成',
    );

    // 同一条会话再发：排队，不能开第二个 Run。
    await store.sendMessage(OutgoingMessage.plain('甲的第二问'));
    expect(store.queuedMessages.map((e) => e.preview), ['甲的第二问']);
    expect(source.started, hasLength(1), reason: '同一条会话一次只跑一轮');

    // 切到 B：B 没有在跑，发送必须**立刻**开新 Run。
    await store.openConversation('c2');
    expect(store.sending, isFalse);
    final b = store.send('乙的第一问');
    await _waitFor(
      () => source.started.length == 2,
      reason: '不同会话应该能同时各跑一轮（B 不必等 A 结束）',
    );
    expect(source.started[1].conversationId, 'c2');
    expect(store.sending, isTrue);

    // 两条会话各自在跑：队列是**一条列表**，容纳各会话排着的提问；
    // 这里只有 A 排着的「甲的第二问」，B 那条不在队列里（它已经真的发出去了）。
    expect(store.queuedMessages.map((e) => e.preview), ['甲的第二问']);
    expect(
      store.queuedMessages.every((e) => e.conversationId == 'c1'),
      isTrue,
      reason: 'B 的提问不该被排进队列',
    );
    await store.openConversation('c1');
    expect(store.sending, isTrue);
    expect(store.queuedMessages.map((e) => e.preview), ['甲的第二问']);

    // 后台会话收尾不能盖掉当前屏幕的消息。
    await store.openConversation('c2');
    // 假源的库里没有消息（`listMessages` 恒空），所以屏幕上是本机乐观插入的
    // **提问 + 助手占位**两条（刚发出、库里还没落进这一轮）。
    expect(store.messages, hasLength(2));
    expect(store.messages.last.conversationId, 'c2');
    expect(store.messages.last.status, 'streaming');
    source.emit('r1', const AiRunEvent('text.delta', {'text': '甲还在写'}));
    await source.finish('r1', text: '甲答完了');
    // A 的队列接上第二条：这是**同一条会话自己的**接续，不会影响 B。
    await _waitFor(
      () => source.started.length == 3,
      reason: 'A 这一轮结束后，排队的第二条应该接上',
    );
    expect(source.started[2].conversationId, 'c1');
    expect(source.started[2].text, '甲的第二问');
    // ⚠ 上面那次 `_waitFor` 让出过控制权：A 的接续把它自己切成了当前会话，这不算错 ——
    // 要验的是"A 的操作没有把 A 的气泡写进 B 的页面"，所以先把用户手动切回 B 再验。
    await store.openConversation('c2');
    expect(
      store.messages.every((m) => m.conversationId == 'c2'),
      isTrue,
      reason:
          'A 收尾只重读 A，不能把 A 的气泡塞进 B（实际：${store.messages.map((m) => '${m.id}/${m.conversationId}/${m.status}').join(', ')}）',
    );
    expect(store.sending, isTrue, reason: 'B 的这一轮还在跑');

    await source.finish('r3', text: '甲第二问的答复');
    await a;
    expect(store.sending, isTrue, reason: 'A 全都答完了，B 仍在跑');

    await source.finish('r2', text: '乙答完了');
    await b;
    await _waitFor(() => !store.sending);
  });

  test('提问卡按会话独立：A 在等回答时切到 B 仍是普通输入框', () async {
    final source = _SessionSource();
    final store = _store(source);

    final a = store.send('甲的问题');
    await _waitFor(() => store.sending);

    source.emit(
      'r1',
      const AiRunEvent('tool.requested', {
        'callId': 'call_1',
        'name': 'ask_user_question',
        'approval': 'pending',
      }),
    );
    source.emit(
      'r1',
      const AiRunEvent('user.question', {
        'runId': 'r1',
        'question': {
          'questionId': 'q1',
          'runId': 'r1',
          'conversationId': 'c1',
          'question': '先做哪一个？',
          'options': ['甲方案', '乙方案'],
          'groupId': 'g1',
          'callId': 'call_1',
          'index': 0,
          'total': 1,
        },
      }),
    );
    await _waitFor(() => store.pendingQuestions.isNotEmpty);
    expect(store.pendingQuestions.single.questionId, 'q1');

    // 切到另一条会话：提问卡不能跟过来。
    await store.openConversation('c2');
    expect(store.pendingQuestions, isEmpty, reason: 'B 没有提问卡，输入区是普通输入框');

    // 切回去：同一张卡还在，等待回答。
    await store.openConversation('c1');
    expect(store.pendingQuestions.single.questionId, 'q1');

    await store.answerQuestion('q1', optionIndex: 0);
    expect(store.pendingQuestions, isEmpty, reason: '答完这张卡，输入区让位');

    source.emit('r1', const AiRunEvent('message.completed', {'text': '按甲方案做'}));
    await source.finish('r1', text: '按甲方案做');
    await a;
  });

  // 2026-12-20 用户截图：一次问 4 题，第 2/3/4 题显示成第 1 题的选项。
  // 根因：本地乐观更新用 `call.question.options[optionIndex]`（卡片的**第一题**）
  // 解析答案文字。每一题必须按自己的 `optionIndex` 取自己的选项。
  test('多题提问：每题的回答文字按自己的选项解析，不串到第一题', () async {
    final source = _SessionSource();
    final store = _store(source);
    final a = store.send('问几件事');
    await _waitFor(() => store.sending);

    source.emit(
      'r1',
      const AiRunEvent('tool.requested', {
        'callId': 'call_1',
        'name': 'ask_user_question',
        'approval': 'pending',
      }),
    );
    const questions = [
      ('q1', '用哪个角色？', ['成熟鲸鱼娘', '赤发吉他手 Akane Rin', '原创金发少女']),
      ('q2', '把场景设在哪里？', ['夜晚大平层', '暖光浴室', '午后花田']),
      ('q3', '露骨程度要到哪一档？', ['全裸单人', '全裸双人', '半裸 / 内衣']),
    ];
    for (var i = 0; i < questions.length; i++) {
      final (id, text, options) = questions[i];
      source.emit(
        'r1',
        AiRunEvent('user.question', {
          'runId': 'r1',
          'question': {
            'questionId': id,
            'runId': 'r1',
            'conversationId': 'c1',
            'question': text,
            'options': options,
            'groupId': 'g1',
            'index': i,
            'total': questions.length,
            'answered': false,
            'allowFreeText': true,
          },
        }),
      );
    }
    await _waitFor(() => store.pendingQuestions.length == 3);

    expect((await store.answerQuestion('q1', optionIndex: 1)).ok, isTrue);
    expect((await store.answerQuestion('q2', optionIndex: 1)).ok, isTrue);
    expect((await store.answerQuestion('q3', optionIndex: 2)).ok, isTrue);

    final call = store.toolCallsFor(store.messages.last).single;
    expect(call.allQuestions.map((q) => q.answer).toList(), [
      '赤发吉他手 Akane Rin',
      '暖光浴室',
      '半裸 / 内衣',
    ], reason: '第 2、3 题不能取第 1 题的选项文字');
    expect(call.allQuestions.map((q) => q.optionIndex).toList(), [
      1,
      1,
      2,
    ], reason: '各题的选项下标照旧保留');

    // 后端确认回来的答案（SSE）即使来得晚、卡已经标成"已回答"，也要能改到这张卡：
    // 以前这时 `_liveAskCallId` 找不到 pending 的调用会退回 questionId，patch 落空。
    source.emit(
      'r1',
      const AiRunEvent('user.question.answered', {
        'questionId': 'q3',
        'answer': '半裸 / 内衣（已确认）',
        'optionIndex': 2,
      }),
    );
    await _waitFor(
      () =>
          store
              .toolCallsFor(store.messages.last)
              .single
              .allQuestions
              .last
              .answer ==
          '半裸 / 内衣（已确认）',
      reason: '最后一题的 SSE 确认要能按 questionId 找回那条调用',
    );

    source.emit('r1', const AiRunEvent('message.completed', {'text': '按选择继续'}));
    await source.finish('r1', text: '按选择继续');
    await a;
  });

  test('停止只停当前会话：B 的「停止」不会取消 A', () async {
    final source = _SessionSource();
    final store = _store(source);

    final a = store.send('甲的问题');
    await _waitFor(() => store.sending && source.started.length == 1);
    await store.openConversation('c2');
    final b = store.send('乙的问题');
    await _waitFor(() => source.started.length == 2);

    await store.stop();
    expect(source.cancelled.single.runId, 'r2', reason: 'B 的停止只能取消 B 的 Run');

    // A 没有被取消，仍能正常收尾。
    expect(source.cancelled, hasLength(1));
    source.emit('r2', const AiRunEvent('run.cancelled', {}));
    await source.finish('r2', text: '');
    await b;

    await store.openConversation('c1');
    await source.finish('r1', text: '甲答完了');
    await a;
  });

  test('后台会话的流式增量不通知界面（切回来才读内存里那份）', () async {
    final source = _SessionSource();
    final store = _store(source);

    final a = store.send('甲的问题');
    await _waitFor(() => store.sending);
    await store.openConversation('c2');

    var notices = 0;
    store.addListener(() => notices++);
    for (var i = 0; i < 6; i++) {
      source.emit('r1', AiRunEvent('text.delta', {'text': '第$i段'}));
    }
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(notices, 0, reason: 'A 在后台长正文时不该重建可见界面（否则 B 每帧跟着重画）');

    // 切回 A：内存里已经攒好的正文当场能看到。
    await store.openConversation('c1');
    expect(store.messages.last.text, contains('第5段'));

    notices = 0;
    source.emit('r1', const AiRunEvent('text.delta', {'text': '新一段'}));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(notices, greaterThan(0), reason: '可见会话的流式增量要正常刷新');

    await source.finish('r1', text: '甲答完了');
    await a;
  });

  test('附件托盘按会话各一份：切走再切回来还在，不会串到别的会话', () async {
    final source = _SessionSource();
    final store = _store(source);

    store.attachments.add(
      const AiAttachment(
        id: 'att1',
        name: '参考图.png',
        modality: 'image',
        mimeType: 'image/png',
        sizeBytes: 12,
      ),
    );
    expect(store.attachments, hasLength(1));

    await store.openConversation('c2');
    expect(store.attachments, isEmpty, reason: 'B 的输入区不该出现 A 的附件');

    await store.openConversation('c1');
    expect(store.attachments.map((a) => a.name), [
      '参考图.png',
    ], reason: '切回来时 A 的附件还在（草稿里存过）');
  });
}
