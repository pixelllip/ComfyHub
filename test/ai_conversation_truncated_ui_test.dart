// 打开一次会话时"旧回复的正文按需取"在界面上的回归（2026-11-29）：
//
//   1. 较早的助手回复只取回"位置占位"时，一显示就**自动**补全全文（不需要再点）；
//   2. 取不回来时如实显示原因与原样（不静默、也不假装成功），失败后给「重试」；
//   3. 正文块只留开头时**不出现两遍正文**：整段正文仍走 `message.text`。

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

/// 一条带工具卡、但终稿正文块被截成"开头 + 省略号"的旧回复。
Map<String, dynamic> _cutAssistantWithTool(String id, int seq) => {
  'id': id,
  'conversationId': _convId,
  'seq': seq,
  'role': 'assistant',
  'status': 'complete',
  'text': '整段正文的开头，后面还有完整结尾。',
  'parts': [
    {'type': 'reasoning'},
    {
      'type': 'tool_call',
      'toolCallId': 'call-cut',
      'jsonPayload': {'name': 'comfy_submit', 'truncated': true},
    },
    {
      'type': 'tool_result',
      'toolCallId': 'call-cut',
      'jsonPayload': {'name': 'comfy_submit', 'ok': true, 'truncated': true},
    },
    {'type': 'text', 'text': '整段正文的开头…'},
  ],
  'partsTotal': 4,
};

int _bodyRequests = 0;
AiWorkspaceStore? lastStore;

MockClient _backend({
  bool withBody = true,
  List<Map<String, dynamic>>? messages,
  Map<String, List<Map<String, dynamic>>>? fullBodies,
}) => MockClient((request) async {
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
    body = messages ?? [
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
    final messageId = request.url.pathSegments[3];
    final override = fullBodies?[messageId];
    body =
        override ??
        (withBody
            ? messageId == 'a-truncated-text'
                  ? [
                      {'type': 'reasoning', 'text': '这里是完整的思考过程全文。'},
                      {'type': 'text', 'text': '整段正文的开头……结尾'},
                    ]
                  : [
                      {'type': 'reasoning', 'text': '这里是完整的思考过程全文。'},
                      {'type': 'text', 'text': '这是那一轮的终稿正文，展开前也要看得到。'},
                    ]
            // **块数一样、但一条带内容的都没有**（后端把请求当成了别的路由、照样回空块）：
            // 只看块数的判据会把这种事当成功 —— 用户点开就是一片空白。
            : [
                {'type': 'reasoning'},
                {'type': 'text'},
              ]);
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
  List<Map<String, dynamic>>? messages,
  Map<String, List<Map<String, dynamic>>>? fullBodies,
  Size size = const Size(1200, 2400),
}) async {
  // 视口足够高：这一页的几条消息一屏放得下 —— 打开会话落在**最新一条**（设计如此），
  // 把视口做高比"靠滚动把旧气泡翻上来"稳得多（不需要依赖任何一次布局估算）。
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = AiWorkspaceStore(
    api: AiApiClient(
      'http://127.0.0.1:8080',
      client: _backend(
        withBody: withBody,
        messages: messages,
        fullBodies: fullBodies,
      ),
    ),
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

/// 一条旧回复在最上面、下面还有足够多的新消息把它顶出视口的会话。
List<Map<String, dynamic>> _manyMessages() {
  final out = <Map<String, dynamic>>[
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
    _oldAssistant('a-old', 2),
  ];
  for (var i = 0; i < 24; i++) {
    final seq = 3 + i * 2;
    final ask = '继续第 $i 次调整';
    out.add({
      'id': 'u-$seq',
      'conversationId': _convId,
      'seq': seq,
      'role': 'user',
      'status': 'complete',
      'text': ask,
      'parts': [
        {'type': 'text', 'text': ask},
      ],
    });
    out.add({
      'id': 'a-${seq + 1}',
      'conversationId': _convId,
      'seq': seq + 1,
      'role': 'assistant',
      'status': 'complete',
      'text': '第 $i 次改完后的回答，内容足够把旧回复顶出视口。',
      'parts': [
        {'type': 'text', 'text': '第 $i 次改完后的回答，内容足够把旧回复顶出视口。'},
      ],
    });
  }
  return out;
}

void main() {
  setUp(() => _bodyRequests = 0);

  testWidgets('较早的回复一显示就自动补全全文，不再要求点「展开全文」', (tester) async {
    await _openLongConversation(tester);

    // 这一页几条消息都在视口里：进入视口后自动补全，不再要求用户点一次。
    expect(_bodyRequests, 2, reason: '两条被精简的回复各自动取一次');
    expect(find.text('展开全文'), findsNothing, reason: '正文已补全，展开入口自行消失');
    expect(lastStore?.bodyLoaded('a-old'), isTrue);
    expect(find.textContaining('完整的思考过程全文'), findsWidgets);
    expect(find.textContaining('这是那一轮的终稿正文'), findsOneWidget);
  });

  testWidgets('旧回复还在视口外时不取，划到它时才自动补全', (tester) async {
    await _openLongConversation(
      tester,
      size: const Size(1200, 800),
      messages: _manyMessages(),
    );
    expect(_bodyRequests, 0, reason: '打开会话落在最新一条，旧回复还没被划到');

    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const Key('ai-message-list')),
        matching: find.byType(Scrollable),
      ),
    );
    scrollable.position.jumpTo(0);
    await tester.pumpAndSettle();

    expect(_bodyRequests, 1, reason: '划到旧回复时自动补全那一条');
    expect(lastStore?.bodyLoaded('a-old'), isTrue);
    expect(find.textContaining('完整的思考过程全文'), findsWidgets);
  });

  testWidgets('取不回完整正文：如实显示原因（不假装成功）', (tester) async {
    await _openLongConversation(tester, withBody: false);

    await tester.ensureVisible(find.text('重试').first);
    await tester.tap(find.text('重试').first);
    await tester.pumpAndSettle();

    // 取回的是"只有占位、没有内容"的那一份 → 不能拿它把摘要换成空白
    expect(
      lastStore?.bodyErrorOf('a-old'),
      contains('没有返回这条回复的完整内容'),
      reason: '取不回来要如实说原因，不能假装成功',
    );
    // 这一页只有几条消息，消息区不滚动，整棵树都在树里。
    expect(find.text('重试'), findsWidgets, reason: '失败后每一条都给「重试」');
    expect(lastStore?.bodyLoaded('a-old'), isFalse);
    // 界面上也要看得到这句原因（展开入口变成原因 + 重试）
    expect(find.textContaining('没有返回这条回复的完整内容'), findsWidgets);

    // 「重试」必须真的再发一次（失败的那一条不会被"已经展开过"挡住）
    expect(_bodyRequests, greaterThanOrEqualTo(3), reason: '重试要真的再取一次');
  });

  testWidgets('正文块只留开头时，整段正文只渲染一遍', (tester) async {
    await _openLongConversation(tester);

    // 那条消息的正文块原本是"整段正文的开"，`text` 是"整段正文的开头……结尾"：
    // 自动补全后必须按完整正文显示，且不能把占位的开头再单独画一遍。
    expect(find.textContaining('整段正文的开头'), findsOneWidget);
    expect(
      find.text('整段正文的开'),
      findsNothing,
      reason: '正文块的开头不能单独再画一段（会与全文重复）',
    );
  });

  testWidgets('正文块被截断且取不回时：有工具卡也照样显示完整终稿，不露省略号', (tester) async {
    await _openLongConversation(
      tester,
      withBody: false,
      messages: [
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
        _cutAssistantWithTool('a-cut', 2),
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
      ],
    );

    // 工具卡还在、终稿正文块被截断、完整块又取不回来：气泡必须退回完整 message.text，
    // 不能只画工具卡（整段终稿消失），也不能把"开头 + 省略号"当正文露出来。
    expect(find.textContaining('后面还有完整结尾'), findsOneWidget);
    expect(find.text('整段正文的开头…'), findsNothing);
  });

  testWidgets('带卡片的请求消息不显示「展开全文」，卡片正文也不铺在气泡里', (tester) async {
    await _openLongConversation(
      tester,
      messages: [
        {
          'id': 'u-card',
          'conversationId': _convId,
          'seq': 1,
          'role': 'user',
          'status': 'complete',
          'text': '[STYLE SPEC]\n卡正文不该出现在气泡里\n\n画一只猫',
          'parts': [
            {
              'type': 'mention',
              'jsonPayload': {
                'kind': 'style_card',
                'name': '水墨',
                'modelText': '[STYLE SPEC]\n卡正文不该出现在气泡里',
                'snapshot': {'prompt': '卡正文不该出现在气泡里'},
              },
            },
            {'type': 'text', 'text': '画一只猫'},
          ],
        },
        _freshAssistant('a-new', 2),
      ],
    );

    expect(find.text('展开全文'), findsNothing, reason: '请求消息的 parts 本来完整，不该给展开入口');
    expect(
      find.textContaining('卡正文不该出现在气泡里'),
      findsNothing,
      reason: '卡正文只在点开卡片详情时看，气泡里只留引用卡片和用户输入',
    );
    expect(find.text('画一只猫'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mention-style_card-水墨')),
      findsOneWidget,
    );
    expect(_bodyRequests, 0, reason: '请求消息不需要再去后端取正文');
  });

  testWidgets('快速导航到旧轮次后，上一条旧回复补全撑高不会把目标轮次推走', (tester) async {
    final messages = <Map<String, dynamic>>[];
    for (var t = 1; t <= 8; t++) {
      messages.add({
        'id': 'u-$t',
        'conversationId': _convId,
        'seq': t * 2 - 1,
        'role': 'user',
        'status': 'complete',
        'text': '第$t轮提问',
        'parts': [
          {'type': 'text', 'text': '第$t轮提问'},
        ],
      });
      final expandedText = List.generate(
        t == 1 ? 220 : 3,
        (j) => '第$t轮完整回复第${j + 1}行，这里是一段会明显撑高消息气泡的正文。',
      ).join('\n');
      messages.add({
        'id': 'a-$t',
        'conversationId': _convId,
        'seq': t * 2,
        'role': 'assistant',
        'status': 'complete',
        'text': t == 1 ? '第1轮摘要' : expandedText,
        'parts': [
          {'type': 'text', 'text': t == 1 ? '第1轮摘要' : expandedText},
        ],
        if (t == 1) 'partsTotal': 2,
      });
    }
    await _openLongConversation(
      tester,
      size: const Size(1200, 800),
      messages: messages,
      fullBodies: {
        'a-1': [
          {
            'type': 'text',
            'text': List.generate(
              220,
              (j) => '第1轮完整回复第${j + 1}行，这里是一段会明显撑高消息气泡的正文。',
            ).join('\n'),
          },
        ],
      },
    );

    await tester.tap(find.byKey(const ValueKey('ai-quick-nav-mark-2')));
    await tester.pumpAndSettle();
    final listRect = tester.getRect(find.byKey(const Key('ai-message-list')));
    final target = tester.getRect(find.byKey(const ValueKey('ai-bubble-u-2')));
    expect(lastStore?.bodyLoaded('a-1'), isTrue);
    expect(
      target.top - listRect.top,
      inInclusiveRange(0, listRect.height * 0.15),
      reason: '前一条旧回复在目标上方补全后，目标轮次仍应停在视口上方',
    );
  });
}
