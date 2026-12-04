// 「新建对话 → 切走 → 切回来说这条对话不存在」的回归（2026-12-01 用户报）。
//
// 现象：
//   1. 新建对话、输入内容，切到一条已有的历史对话再切回来 —— 界面说这条对话不存在；
//   2. 再新建一条、点发送 —— 又说对话不存在。
//
// 假后端（`_FakeBackend`）照**真后端的路由规则**回话，两条规则缺一不可：
//   * `GET /api/ai/conversations` 只回最新的 N 条（真后端 `LIMIT 200`）；
//   * `POST /api/ai/conversations/{id}/runs` / `.../messages` 先查会话在不在，
//     不在就回 400 `会话不存在: <id>`。
//
// 断言是**可观察的事实**：列表里没有那条新对话时，新建对话必须重新建一条并切到它，
// 而不是把一条界面上根本找不到的"幽灵会话"当成新对话。

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/run_event_source.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/state/ai_workspace_store.dart';

/// 只实现测试要用的那些接口；其余一律返回空。
class _FakeSource implements RunEventSource {
  _FakeSource(this.backend);

  final _FakeBackend backend;

  @override
  bool get isLocal => false;

  @override
  Future<AiConversation> createConversation({
    String? conversationId,
    String? title,
    String? providerId,
    String? modelId,
  }) async {
    return AiConversation.fromJson(
      backend.create(title ?? '新对话'),
    );
  }

  @override
  Future<List<AiConversation>> listConversations() async => backend
      .listConversations(includeArchived: false)
      .map(AiConversation.fromJson)
      .toList();

  @override
  Future<RunHandles> startRun(RunStartRequest request) =>
      throw UnimplementedError();

  @override
  Stream<AiRunEvent> events(String runId, {int after = 0}) =>
      const Stream.empty();

  @override
  Future<List<AiMessage>> listMessages(String conversationId) async => const [];

  @override
  Future<List<AiMessagePart>> messageBodyParts(String messageId) async =>
      const [];

  @override
  Future<void> deleteConversation(String conversationId) async {}

  @override
  Future<int> pendingOutbox() async => 0;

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

/// 照真后备的规则回话的最小后端。
class _FakeBackend {
  _FakeBackend({this.listLimit = 200});

  /// `GET /api/ai/conversations` 最多回几条（真后端 `LIMIT 200`）。
  final int listLimit;

  /// 会话表（新的在前，与 `updated_at DESC` 一致）。
  final List<Map<String, dynamic>> conversations = [];

  int _seq = 0;

  /// 见过"会话不存在"的请求（人话原文），测试据此证明发送真的撞上了这条规则。
  final List<String> missingHits = [];

  Map<String, dynamic> create(String title) {
    final conv = <String, dynamic>{
      'id': 'c${++_seq}',
      'title': title,
      'archived': false,
      'messageCount': 0,
    };
    conversations.insert(0, conv);
    return conv;
  }

  /// 往列表里塞 N 条历史会话（最近的那条排在最前）。
  void seedHistory(int count) {
    for (var i = 0; i < count; i++) {
      create('历史对话 $i');
    }
  }

  List<Map<String, dynamic>> listConversations({
    required bool includeArchived,
  }) => conversations
      .where((c) => includeArchived || c['archived'] != true)
      .take(listLimit)
      .toList();

  Map<String, dynamic>? find(String id) {
    for (final c in conversations) {
      if (c['id'] == id) return c;
    }
    return null;
  }

  http.Client client() => MockClient((request) async {
    final path = request.url.path;
    if (request.method == 'GET' && path == '/api/ai/providers') {
      return _json([
        {
          'id': 'p1',
          'name': '本地模型',
          'displayName': '本地模型',
          'api': 'openai',
          'enabled': true,
          'hasCredential': true,
        },
      ]);
    }
    if (request.method == 'GET' && path.startsWith('/api/ai/providers/') &&
        path.endsWith('/models')) {
      return _json([
        {
          'id': 'm1',
          'providerId': 'p1',
          'displayName': '模型一',
          'enabled': true,
        },
      ]);
    }
    if (request.method == 'GET' && path == '/api/ai/conversations') {
      return _json(listConversations(includeArchived: false));
    }
    if (request.method == 'POST' && path == '/api/ai/conversations') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      return _json(create((body['title'] ?? '新对话').toString()), 201);
    }
    // 发送 / 追加消息：先查会话在不在（真后端 `conversations::get`）
    final run = RegExp(r'^/api/ai/conversations/([^/]+)/(runs|messages)$')
        .firstMatch(path);
    if (run != null) {
      final id = run.group(1)!;
      if (find(id) == null) {
        missingHits.add('会话不存在: $id');
        return _json({
          'error': 'CONFIG_ERROR',
          'detail': '会话不存在: $id',
        }, 400);
      }
      return _json({
        'runId': 'r1',
        'userMessageId': 'u1',
        'assistantMessageId': 'a1',
      });
    }
    final messages = RegExp(r'^/api/ai/conversations/([^/]+)/messages$')
        .firstMatch(path);
    if (messages != null && request.method == 'GET') {
      return _json(const []);
    }
    return _json(const {});
  });

  static http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {
        'content-type': 'application/json; charset=utf-8',
      });
}

AiWorkspaceStore _store(_FakeBackend backend) => AiWorkspaceStore(
  api: AiApiClient('http://127.0.0.1:8080', client: backend.client()),
  source: _FakeSource(backend),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('冷启动有 250 条历史：新对话掉出 200 条窗口后，切走再切回必须重建', () async {
    // 真后端只回最新 200 条（`LIMIT 200`）；用户实际有 250 条历史。
    final backend = _FakeBackend(listLimit: 200)..seedHistory(250);
    final store = _store(backend);
    await store.load();
    final shell = store.conversation!;
    expect(store.conversations.first.id, shell.id, reason: '新对话必须排在第一条');

    // 输入内容，然后底下的真实情形：这条空壳的新鲜度掉出窗口 —— 后端那份列表
    // 已经不再包含它（更新的空壳被别处建出来 / 时间戳被一轮轮刷新挤下去）。
    await store.saveDraft(shell.id, '要发的问题');
    backend.conversations.removeWhere((c) => c['id'] == shell.id);

    // 切到一条历史对话，再点「新建对话」切回来（面板按钮走的就是 `newConversation`）
    await store.openConversation(store.conversations[2].id);
    await store.newConversation();

    // ★ 不修的话这里拿到的是那条幽灵：它既不在列表里，也不在库里
    final next = store.conversation!;
    expect(
      store.conversations.any((c) => c.id == next.id),
      isTrue,
      reason: '打开的新对话必须真的在列表里，否则界面上就是"它不存在"',
    );
    expect(backend.find(next.id), isNotNull, reason: '它必须真的落在库里');
    expect(next.id, isNot(shell.id), reason: '不在列表里的空壳不能当新对话');
  });

  test('点「新建对话」：当前空壳不在列表里时必须真的建一条新的', () async {
    final backend = _FakeBackend()..seedHistory(3);
    final store = _store(backend);
    await store.load();

    final first = store.conversation!;
    await store.saveDraft(first.id, '第一段内容');
    // 它从列表里消失（后端那份不再有它），随后用户点「新建对话」
    backend.conversations.removeWhere((c) => c['id'] == first.id);
    await store.refreshConversations();

    await store.newConversation();

    final second = store.conversation!;
    expect(second.id, isNot(first.id), reason: '不能把界面上已经没有的空壳当成新对话');
    expect(backend.find(second.id), isNotNull, reason: '必须是后端真的建出来的那一条');
    expect(
      store.conversations.any((c) => c.id == second.id),
      isTrue,
      reason: '新建出来必须出现在列表里',
    );
  });

  test('空壳还在列表里时，点「新建对话」照旧复用它（不白建一条）', () async {
    final backend = _FakeBackend()..seedHistory(3);
    final store = _store(backend);
    await store.load();
    final shell = store.conversation!;

    await store.openConversation(store.conversations[2].id);
    await store.newConversation();
    // 冷启动不是"本次运行建的"：不复用它也是对的（那是另一条纪律）。
    // 这里要的是"本次运行建的"空壳 —— 再点一次「新建对话」用的就是它。
    final built = store.conversation!;
    expect(store.conversations.first.id, built.id);
    await store.openConversation(store.conversations[2].id);
    await store.newConversation();

    expect(
      store.conversation?.id,
      built.id,
      reason: '能复用的空壳必须复用（多建一条就是列表里多一行"新对话"）',
    );
    expect(store.conversations.first.id, built.id);
    expect(shell.id, isNot(built.id));
  });
}
