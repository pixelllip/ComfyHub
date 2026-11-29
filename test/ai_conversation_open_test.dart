// 打开会话的两条回归（2026-11-29 用户报）：
//
//   1. **打开历史会话卡数百毫秒**：以前把整段历史一次取全 —— 20 多条消息里
//      思考好几万字、工具结果两三万字，一次近 1MB。现在只取最后几条的完整正文，
//      更早的只留"位置占位"，点「展开全文」时按需补那一条。
//   2. **每次进入 App 打开新对话，却不在历史列表最前面**：新建 / 冷启动落在
//      哪条会话上，那一条就必须是列表第一条。
//
// 每条都钉成可观察的事实：请求了哪几条、`parts` 有没有被换掉、列表顺序是什么。

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

/// 打开会话时从后端**真实收到**的一条旧回复。
///
/// 现在的后端已经把旧消息的正文精简掉了，所以这里只有"位置占位"：思考块没有正文，
/// 而且没有 `partsTotal`（真值只有点「展开全文」时那条接口才回）。
AiMessage _truncatedMessage(String id) => AiMessage(
  id: id,
  conversationId: 'c1',
  seq: 1,
  role: 'assistant',
  status: 'complete',
  text: '终稿正文',
  parts: [
    const AiMessagePart(type: 'reasoning'),
    const AiMessagePart(type: 'tool_call', toolCallId: 'call-old', truncated: true),
    const AiMessagePart(type: 'text', text: '终稿正文'),
  ],
);

class _BodySource implements RunEventSource {
  _BodySource(this._messages);

  final List<AiMessage> _messages;
  final List<String> bodyRequests = [];

  /// 取正文时回什么（默认给回完整的那份）。
  List<AiMessagePart> Function(String messageId)? onBodyParts;

  /// 让取正文慢一点（验"同一条只发一次"）。
  bool holdBody = false;

  @override
  bool get isLocal => false;

  @override
  Future<List<AiMessage>> listMessages(String conversationId) async => _messages;

  @override
  Future<List<AiMessagePart>> messageBodyParts(String messageId) async {
    bodyRequests.add(messageId);
    if (holdBody) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    if (onBodyParts != null) return onBodyParts!(messageId);
    return const [
      AiMessagePart(type: 'reasoning', text: '完整的思考正文'),
      AiMessagePart(type: 'tool_call', toolCallId: 'call-old'),
      AiMessagePart(type: 'text', text: '终稿正文'),
    ];  }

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
  Future<List<AiConversation>> listConversations() async => const [];

  @override
  Future<void> deleteConversation(String conversationId) async {}

  @override
  Future<int> pendingOutbox() async => 0;

  @override
  Stream<AiRunEvent> events(String runId, {int after = 0}) =>
      const Stream.empty();

  @override
  Future<RunHandles> startRun(RunStartRequest request) =>
      throw UnimplementedError();

  @override
  Future<void> cancelRun(String runId, {bool afterAction = false}) async {}

  @override
  Future<bool> answerToolApproval(String callId, bool approved) async => true;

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

AiWorkspaceStore _store(_BodySource source) =>
    AiWorkspaceStore(api: AiApiClient('http://127.0.0.1:8080'), source: source);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('被精简的旧回复', () {
    test('点「展开全文」才去取，取回后整条换成完整正文且不再标精简', () async {
      final source = _BodySource([_truncatedMessage('msg-old')]);
      final store = _store(source);
      store.conversations = const [AiConversation(id: 'c1', title: '一段长对话')];

      await store.openConversation('c1');
      expect(source.bodyRequests, isEmpty, reason: '打开会话时不该自动取全文');
      expect(store.messages.single.bodyTruncated, isTrue);

      expect(await store.loadFullBody('msg-old'), isTrue);
      expect(source.bodyRequests, ['msg-old']);
      final message = store.messages.single;
      // "这一条本来是精简的"这件事不翻面（`bodyTruncated` 仍为真），
      // "已经展开"另有一份记录 —— 界面据此决定要不要再给展开入口
      expect(store.bodyLoaded('msg-old'), isTrue, reason: '取回之后记下已展开');
      expect(message.parts[0].text, '完整的思考正文');
      expect(message.partsTotal, isNull, reason: '取回的这一份不是精简的');
      expect(store.bodyErrorOf('msg-old'), isNull);
    });

    test('同一条连点两次只发一次请求', () async {
      final source = _BodySource([_truncatedMessage('msg-old')])
        ..holdBody = true;
      final store = _store(source);
      store.conversations = const [AiConversation(id: 'c1', title: '一段长对话')];
      await store.openConversation('c1');

      final results = await Future.wait([
        store.loadFullBody('msg-old'),
        store.loadFullBody('msg-old'),
      ]);
      expect(source.bodyRequests, ['msg-old'], reason: '正在取的那一条不重复发请求');
      // 第一次取回了全文，第二次没发请求（没东西可取）
      expect(results.first, isTrue);
    });

    test('后端没给回完整正文：如实记下原因，原摘要一个字不动', () async {
      final source = _BodySource([_truncatedMessage('msg-old')])
        ..onBodyParts = (_) => const [
          AiMessagePart(type: 'reasoning', truncated: true),
        ];
      final store = _store(source);
      store.conversations = const [AiConversation(id: 'c1', title: '一段长对话')];
      await store.openConversation('c1');

      expect(await store.loadFullBody('msg-old'), isFalse);
      expect(store.bodyErrorOf('msg-old'), isNotNull, reason: '失败要有人话原因');
      expect(store.bodyLoaded('msg-old'), isFalse, reason: '没取回来就不能算展开');
      expect(store.messages.single.parts[0].text, isNull);
      expect(store.messages.single.bodyTruncated, isTrue, reason: '不能假装成功');
    });
  });

  group('列表顺序：只有「新对话」在第一条，点历史会话什么都不挪', () {
    // 后端按 `updated_at DESC` 回来的顺序。
    final history = [
      AiConversation(
        id: 'c1',
        title: '水墨 2.5D v7',
        messageCount: 26,
        updatedAt: DateTime(2026, 11, 28, 14, 17),
      ),
      AiConversation(
        id: 'c-empty',
        title: '新对话',
        messageCount: 0,
        createdAt: DateTime(2026, 11, 28, 13, 47),
      ),
      AiConversation(
        id: 'c2',
        title: '一般连通性测试',
        messageCount: 2,
        updatedAt: DateTime(2026, 11, 20, 10),
      ),
      AiConversation(
        id: 'c3',
        title: '这是 一张角色设定图',
        messageCount: 6,
        updatedAt: DateTime(2026, 11, 25, 14, 33),
      ),
    ];

    test('点一条历史会话：列表顺序一条都不动（用户：不是点哪个哪个到最前）', () async {
      final store = _store(_BodySource([_truncatedMessage('msg-old')]));
      store.conversations = history;

      await store.openConversation('c2');
      expect(store.conversation?.id, 'c2', reason: '正文区打开的是它');
      expect(
        store.conversations.map((c) => c.id).toList(),
        ['c1', 'c-empty', 'c2', 'c3'],
        reason: '它只在原位被选中，不从原位置揪到最前',
      );

      // 再点另一条：同样只是原位选中
      await store.openConversation('c3');
      expect(store.conversations.map((c) => c.id).toList(), [
        'c1',
        'c-empty',
        'c2',
        'c3',
      ]);
    });

    test('「新建对话」建出来的那条排第一（其余不动）', () async {
      final store = _store(_BodySource([_truncatedMessage('msg-old')]));
      store.conversations = [history[0], history[2]];

      await store.newConversation();

      expect(store.conversation?.messageCount, 0, reason: '前提：新对话是空会话');
      expect(store.conversations.first.id, store.conversation!.id);
      expect(store.conversations.skip(1).map((c) => c.id).toList(), ['c1', 'c2']);
    });

    test('冷启动落在哪条空壳上，那条就排第一（用户报：进 App 打开新对话，它没排最前）', () async {
      final source = _BodySource([_truncatedMessage('msg-old')]);
      final store = _store(source);
      // 库里有两条空壳（先后不定），冷启动复用"本次运行建的"那一套逻辑走不到这里，
      // 所以这里直接验「新建对话」之后的表现：它就是冷启动同一段代码。
      store.conversations = [history[0], history[1], history[2]];
      await store.newConversation();

      final top = store.conversations.first;
      expect(top.messageCount, 0, reason: '第一条是新对话');
      expect(top.id, store.conversation!.id, reason: '且正是当前打开的那条');
    });
  });
}
