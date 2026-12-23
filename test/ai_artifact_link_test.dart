// 主动提交超时后的迟到产物（2026-12-22）：
//
// `comfy_submit` 返回 timeout 时只有 `pendingArtifacts: true` 与空的 `mediaIds`。
// 后台捕获完成后会把 mediaIds / nsfwMediaIds / capturedPromptId 补进同一个
// tool_result 块；界面不能靠让 AI 轮询，而要自己等到这份更新，再把产物卡挂在
// 那条回复的气泡最下方。

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

class _ArtifactSource implements RunEventSource {
  List<AiMessage> messages = const [];

  @override
  bool get isLocal => false;

  @override
  Future<List<AiMessage>> listMessages(String conversationId) async => messages;

  @override
  Future<int> pendingOutbox() async => 0;

  @override
  Future<List<AiConversation>> listConversations() async => const [
    AiConversation(id: 'c1', title: '测试会话'),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _callId = 'call-late-1';

AiMessagePart _toolCallPart() => AiMessagePart(
  type: 'tool_call',
  toolCallId: _callId,
  payload: const {'name': 'comfy_submit', 'arguments': '{}'},
  rawPayload: const {'name': 'comfy_submit', 'arguments': '{}'},
);

AiMessagePart _toolResultPart(Map<String, dynamic> payload) => AiMessagePart(
  type: 'tool_result',
  toolCallId: _callId,
  text: '等待超过 420 秒，任务还在 ComfyUI 里跑',
  payload: payload,
  rawPayload: payload,
);

AiMessage _assistantWith(Map<String, dynamic> resultPayload) => AiMessage(
  id: 'a1',
  conversationId: 'c1',
  seq: 2,
  role: 'assistant',
  status: 'complete',
  text: '图还在生成，跑完会自动挂到这条回复下方。',
  parts: [
    const AiMessagePart(type: 'text', text: '图还在生成，跑完会自动挂到这条回复下方。'),
    _toolCallPart(),
    _toolResultPart(resultPayload),
  ],
);

Map<String, dynamic> _timeoutPayload() => {
  'name': 'comfy_submit',
  'ok': true,
  'status': 'timeout',
  'runKey': 'run-late-1',
  'mediaIds': <int>[],
  'nsfwMediaIds': <int>[],
  'pendingArtifacts': true,
};

Map<String, dynamic> _attachedPayload() => {
  'name': 'comfy_submit',
  'ok': true,
  'status': 'success',
  'runKey': 'run-late-1',
  'mediaIds': <int>[3425],
  'nsfwMediaIds': <int>[3425],
  'capturedPromptId': 3447,
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('超时提交的迟到产物由界面自己等：补回后进入气泡产物', (tester) async {
    final source = _ArtifactSource()
      ..messages = [_assistantWith(_timeoutPayload())];
    final store = AiWorkspaceStore(
      api: AiApiClient('http://127.0.0.1:8080'),
      source: source,
    );
    store.conversation = const AiConversation(id: 'c1', title: '测试会话');
    store.conversations = const [AiConversation(id: 'c1', title: '测试会话')];

    await store.debugReloadMessages('c1');
    expect(
      store.producedMediaIds(store.messages.last),
      isEmpty,
      reason: '超时那一刻还没有产物 id',
    );
    expect(
      store.artifactWaitArmed,
      isTrue,
      reason: '界面应接管这段等待，而不是让 AI 继续调用查询工具',
    );

    source.messages = [_assistantWith(_attachedPayload())];
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump();

    final message = store.messages.last;
    expect(store.producedMediaIds(message), [3425]);
    expect(store.producedNsfwMediaIds(message), [3425]);
    expect(store.producedPromptIds(message), [3447]);
    expect(store.artifactWaitArmed, isFalse, reason: '产物挂上之后要停掉轮询，不能一直打消息接口');
    store.dispose();
  });

  testWidgets('更早消息被精简时，保留完整块也要合并新到的产物键', (tester) async {
    final source = _ArtifactSource()
      ..messages = [_assistantWith(_timeoutPayload())];
    final store = AiWorkspaceStore(
      api: AiApiClient('http://127.0.0.1:8080'),
      source: source,
    );
    store.conversation = const AiConversation(id: 'c1', title: '测试会话');
    store.conversations = const [AiConversation(id: 'c1', title: '测试会话')];

    await store.debugReloadMessages('c1');
    // 同一条消息现在已落在「只给位置占位」的较早窗口里：摸到精简占位时，
    // `_keepKnownParts` 会保留屏幕上的完整块（正文 / 参数不能压回占位），
    // 但产物键必须以刚读到的占位为准。
    source.messages = [
      AiMessage(
        id: 'a1',
        conversationId: 'c1',
        seq: 2,
        role: 'assistant',
        status: 'complete',
        text: '图还在生成，跑完会自动挂到这条回复下方。',
        partsTotal: 5,
        parts: [
          const AiMessagePart(type: 'text', text: '图还在生成，跑完会自动挂到这条回复下方。'),
          const AiMessagePart(
            type: 'tool_call',
            toolCallId: _callId,
            payload: {'name': 'comfy_submit', 'truncated': true},
            rawPayload: {'name': 'comfy_submit', 'truncated': true},
            truncated: true,
          ),
          AiMessagePart(
            type: 'tool_result',
            toolCallId: _callId,
            text: null,
            payload: {..._attachedPayload(), 'truncated': true},
            rawPayload: {..._attachedPayload(), 'truncated': true},
            truncated: true,
          ),
        ],
      ),
    ];
    await store.debugReloadMessages('c1');

    final message = store.messages.last;
    expect(message.bodyTruncated, isTrue);
    expect(message.parts.first.text, '图还在生成，跑完会自动挂到这条回复下方。');
    expect(store.producedMediaIds(message), [3425]);
    expect(store.producedPromptIds(message), [3447]);
    expect(store.artifactWaitArmed, isFalse);
    store.dispose();
  });
}
