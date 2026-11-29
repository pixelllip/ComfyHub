// 打开一次会话时"旧回复的正文按需取"在界面上的回归（2026-11-29）：
//
//   1. 较早的助手回复只取回"位置占位"时，气泡里给一行「展开全文」；
//   2. 点它才去取那一条的完整正文，取回后那一行消失、思考全文出现；
//   3. 取不回来时如实显示原因与原样（不静默、也不假装成功）；
//   4. 正文块只留开头时**不出现两遍正文**：整段正文仍走 `message.text`。

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/state/ai_workspace_store.dart';

const String _convId = 'c-long';

/// 一条较早的助手回复：后端把思考 / 工具输出 / 阶段正文都抹掉了，**只给位置占位**。
///
/// 真实块数是 7（思考 + 阶段 + 两句正文 + 两张工具卡），这里只给 2 个占位 ——
/// 这正是精简后的形状（`parts.length < partsTotal`）。
Map<String, dynamic> _oldAssistant(String id, int seq) => {
  'id': id,
  'conversationId': _convId,
  'seq': seq,
  'role': 'assistant',
  'status': 'complete',
  'text': '这是那一轮的终稿正文，展开前也要看得到。',
  'parts': [
    {'type': 'reasoning'},
    {'type': 'text', 'text': '这是那一轮的终稿正文，展开前也要看得到。'},
  ],
  'partsTotal': 7,
};

/// 最后几条：完整正文（`partsTotal` 不出现）。
Map<String, dynamic> _freshAssistant(String id, int seq) => {
  'id': id,
  'conversationId': _convId,
  'seq': seq,
  'role': 'assistant',
  'status': 'complete',
  'text': '最新一轮的回答',
  'parts': [
    {'type': 'reasoning', 'text': '最新一轮的思考'},
    {'type': 'text', 'text': '最新一轮的回答'},
  ],
};

int _bodyRequests = 0;
AiWorkspaceStore? lastStore;

MockClient _backend({bool withBody = true}) => MockClient((request) async {
  final path = request.url.path;
  Object? body;
  if (path == '/api/ai/providers') {
    body = [
      {
        'id': 'local-gw',
        'displayName': '本机网关',
        'api': 'openai-completions',
        'baseURL': 'http://127.0.0.1:11434/v1',
        'credentialRef': 'LOCAL_KEY',
        'endpointTrust': 'loopback',
        'enabled': true,
        'revision': 1,
        'credential': {
          'configured': true,
          'source': 'managed',
          'writable': true,
        },
      },
    ];
  } else if (path == '/api/ai/providers/local-gw/models') {
    body = [
      {
        'providerId': 'local-gw',
        'id': 'm-text',
        'displayName': '纯文本模型',
        'inputModalities': ['text'],
        'tools': false,
        'reasoning': true,
        'enabled': true,
      },
    ];
  } else if (path == '/api/ai/conversations' && request.method == 'POST') {
    body = {
      'id': 'c-new',
      'title': '新对话',
      'providerId': 'local-gw',
      'modelId': 'm-text',
      'messageCount': 0,
    };
  } else if (path == '/api/ai/conversations') {
    body = [
      {
        'id': _convId,
        'title': '一段长对话',
        'providerId': 'local-gw',
        'modelId': 'm-text',
        'messageCount': 4,
        'updatedAt': '2026-11-28T01:00:00.000Z',
      },
    ];
  } else if (path == '/api/ai/conversations/$_convId/messages') {
    body = [
      {
        'id': 'u-1',
        'conversationId': _convId,
        'seq': 1,
        'role': 'user',
        'status': 'complete',
        'text': '先画一张水墨',
        'parts': [
          {'type': 'text', 'text': '先画一张水墨'},
        ],
      },
      // 较早、被精简的那一条（思考几万字只给了占位）
      _oldAssistant('a-old', 2),
      {
        'id': 'u-2',
        'conversationId': _convId,
        'seq': 3,
        'role': 'user',
        'status': 'complete',
        'text': '再改一下',
        'parts': [
          {'type': 'text', 'text': '再改一下'},
        ],
      },
      _freshAssistant('a-new', 4),
      // 正文块只留开头的那一条（整段正文在 `text` 里）。
      // ⚠ 真后端里这种块后面一定还跟着思考 / 工具块（否则根本不算"重"），
      // 所以这里也补一块 ——— 占位的判定是按块数差出来的。
      {
        'id': 'a-truncated-text',
        'conversationId': _convId,
        'seq': 6,
        'role': 'assistant',
        'status': 'complete',
        'text': '整段正文的开头……结尾',
        'parts': [
          {'type': 'text', 'text': '整段正文的开'},
          {'type': 'reasoning'},
        ],
        'partsTotal': 4,
      },
    ];
  } else if (RegExp(r'^/api/ai/messages/[^/]+/body-parts$').hasMatch(path)) {
    _bodyRequests++;
    body = withBody
        ? [
            {'type': 'reasoning', 'text': '这里是完整的思考过程全文。'},
            {'type': 'text', 'text': '描绘水墨山水的完整正文。'},
          ]
        // **块数一样、但一条带内容的都没有**（后端把请求当成了别的路由、照样回空块）：
        // 只看块数的判据会把这种事当成功 —— 用户点开就是一片空白。
        : [
            {'type': 'reasoning'},
            {'type': 'text'},
          ];
  } else if (path == '/api/ai/skills') {
    body = <Object>[];
  } else {
    body = <Object>[];
  }
  return http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
});

Future<void> _openLongConversation(
  WidgetTester tester, {
  bool withBody = true,
}) async {
  // 视口足够高：这一页的几条消息一屏放得下 —— 打开会话落在**最新一条**（设计如此），
  // 把视口做高比"靠滚动把旧气泡翻上来"稳得多（不需要依赖任何一次布局估算）。
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = AiWorkspaceStore(
    api: AiApiClient('http://127.0.0.1:8080', client: _backend(withBody: withBody)),
  );
  lastStore = store;
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<SettingsStore>.value(value: settings),
        ChangeNotifierProvider<AiWorkspaceStore>.value(value: store),
      ],
      child: const MaterialApp(home: AiHomePage()),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('一段长对话'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => _bodyRequests = 0);

  testWidgets('较早的回复给一行「展开全文」，点哪一条才取哪一条', (tester) async {
    await _openLongConversation(tester);

    expect(find.text('展开全文'), findsNWidgets(2), reason: '两条被精简的回复各给一个入口');
    expect(_bodyRequests, 0, reason: '打开会话时不自动取全文');
    // 终稿正文展开前就看得到（不依赖那次请求）
    expect(find.textContaining('这是那一轮的终稿正文'), findsOneWidget);

    // 点第一条（a-old）：只取它那一条
    await tester.tap(find.text('展开全文').first);
    await tester.pumpAndSettle();

    expect(_bodyRequests, 1);
    expect(
      find.text('展开全文'),
      findsOneWidget,
      reason: '取回的那一条不再提示，另一条还在',
    );
    expect(find.textContaining('完整的思考过程全文'), findsOneWidget);
  });

  testWidgets('取不回完整正文：如实显示原因（不假装成功）', (tester) async {
    await _openLongConversation(tester, withBody: false);

    await tester.ensureVisible(find.text('展开全文').first);
    await tester.tap(find.text('展开全文').first);
    await tester.pumpAndSettle();

    // 取回的是"只有占位、没有内容"的那一份 → 不能拿它把摘要换成空白
    expect(
      lastStore?.bodyErrorOf('a-old'),
      contains('没有返回这条回复的完整内容'),
      reason: '取不回来要如实说原因，不能假装成功',
    );
    // 这一页只有几条消息，消息区不滚动，整棵树都在树里。
    expect(find.text('重试'), findsOneWidget, reason: '失败后给「重试」');
    expect(lastStore?.bodyLoaded('a-old'), isFalse);
    // 界面上也要看得到这句原因（展开入口变成原因 + 重试）
    expect(find.textContaining('没有返回这条回复的完整内容'), findsOneWidget);

    // 「重试」必须真的再发一次（失败的那一条不会被"已经展开过"挡住）
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(_bodyRequests, 2, reason: '重试要真的再取一次');
  });

  testWidgets('正文块只留开头时，整段正文只渲染一遍', (tester) async {
    await _openLongConversation(tester);

    // 那条消息的正文块是"整段正文的开"，`text` 是"整段正文的开头……结尾"：
    // 必须按 `text` 整段显示，且不能出现两遍。
    expect(find.textContaining('整段正文的开头'), findsOneWidget);
    expect(
      find.text('整段正文的开'),
      findsNothing,
      reason: '正文块的开头不能单独再画一段（会与全文重复）',
    );
  });
}
