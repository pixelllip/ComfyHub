// 会话列表顺序的回归（2026-11-29 用户报："每次进入 App 打开新对话，但历史对话里
// 它没有排到最前面"）。
//
// 规则：**点哪条会话，就把那一条挪到列表最前**，其余会话保持原有相对顺序。
//
// 踩过的坑（这里是"不再犯"的防线）：第一版除了把当前会话顶到最前面，还把其余会话
// **按 `updatedAt` 重排**了一遍 —— 空壳会话的 `updated_at` 是它被建出来那一刻（几天前），
// 于是当前那条沉底、其余按时间跳位，界面上表现为"点一条，两条记录对调"。

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

class _ListSource implements RunEventSource {
  _ListSource(this._messages);

  final List<AiMessage> _messages;

  @override
  bool get isLocal => false;

  @override
  Future<List<AiMessage>> listMessages(String conversationId) async =>
      _messages;

  /// 假源不做精简：没有"完整正文"可另取。
  @override
  Future<List<AiMessagePart>> messageBodyParts(String messageId) async =>
      const [];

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

AiWorkspaceStore _store(List<AiConversation> conversations) {
  final store = AiWorkspaceStore(
    api: AiApiClient('http://127.0.0.1:8080'),
    source: _ListSource(const []),
  );
  store.conversations = conversations;
  return store;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // 后端按 `updated_at DESC` 回来的顺序；空壳会话的 `updated_at` 是几天前。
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

  test('点第二行：它排第一，别的照旧', () async {
    final store = _store(history);
    await store.openConversation('c-empty');
    expect(store.conversations.map((c) => c.id).toList(), [
      'c-empty',
      'c1',
      'c2',
      'c3',
    ]);
  });

  test('点中间一行：它排第一，别的照旧', () async {
    final store = _store(history);
    await store.openConversation('c2');
    expect(store.conversations.map((c) => c.id).toList(), [
      'c2',
      'c1',
      'c-empty',
      'c3',
    ]);
  });

  test('连着点两条：每一条都排到第一，其余顺序不乱', () async {
    final store = _store(history);
    await store.openConversation('c3');
    expect(store.conversations.map((c) => c.id).toList(), [
      'c3',
      'c1',
      'c-empty',
      'c2',
    ]);
    await store.openConversation('c2');
    expect(store.conversations.map((c) => c.id).toList(), [
      'c2',
      'c3',
      'c1',
      'c-empty',
    ]);
  });

  test('冷启动刚建出来的那条空会话排第一（用户报：进 App 打开新对话，它没排最前）', () async {
    final store = _store([history[0], history[2]]);
    await store.newConversation();

    expect(store.conversation?.messageCount, 0, reason: '前提：新对话是空会话');
    expect(
      store.conversations.first.id,
      store.conversation!.id,
      reason: '正在聊的那条必须是列表第一条',
    );
    expect(store.conversations.skip(1).map((c) => c.id).toList(), ['c1', 'c2']);
  });
}
