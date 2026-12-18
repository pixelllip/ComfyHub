// 气泡渲染回归：**同一条消息里的正文只能出现一次**。
//
// 一条带附件的请求消息中，同一句话出现两次（图片位于中间）。
// 根因是 `_MessageBubble` 里有两条渲染正文的路：
//   ① `_orderedBody()` 按有序块（parts）渲染；
//   ② 一条"没有段可用时退回整段正文"的兜底 `if (segments.isEmpty && m.text.isNotEmpty)`。
// 而**请求消息的 `segments` 刻意不传**（其为纯文本，不走 segments 路径），
// 因此兜底分支对请求消息**始终成立** → 正文渲染两遍。
// 有附件时附件块正好插在两条正文中间，一眼就能看出来（就是截图里的样子）。
//
// 正确判据只能是"**有序块与段都没有产出任何内容**"，所以这里把三种情况都钉住：
// 有 parts / 只有附件 / 什么都没有（老数据），以及"流式过程中 parts 还没到"。

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/state/ai_workspace_store.dart';

const _plainAsk = '你好，这是一条普通提问';
const _attachAsk = '这是一条带附件的提问';
const _legacyAsk = '这是一条老数据提问（没有有序块）';
const _streamDelta = '流式正文正在生成';

String _sse(int seq, String type, String dataJson) =>
    'id: $seq\nevent: $type\ndata: $dataJson\n\n';

http.StreamedResponse _jsonResponse(Object? body) => http.StreamedResponse(
  Stream.value(utf8.encode(jsonEncode(body))),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// `MockClient`（非 streaming）要的是 `Response`：同一份 JSON 的两种外衣。
http.Response _jsonRes(Object? body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// 会话 c1 里的三条历史消息：
/// ① 普通请求消息（有序块中有 text）
/// ② 带附件的请求消息（有序块 = text + attachment）
/// ③ 旧数据请求消息（**没有**有序块，只能靠兜底渲染）
const _conversationId = 'c1';

/// 快照卡用例的那条会话：一条请求 + 一条带 `load_skill` 的回复
/// （快照在 `tool_result` 块里，与后端 `Sink::push_tool_result` 落的一模一样）。
const _skillConversationId = 'c-skill';
const _skillAsk = '用 anima 出一张图';
const _cancelConversationId = 'c-cancel';

List<Map<String, dynamic>> _skillHistory() => [
  {
    'id': 'us1',
    'conversationId': _skillConversationId,
    'seq': 1,
    'role': 'user',
    'status': 'complete',
    'text': _skillAsk,
    'parts': [
      {'type': 'text', 'text': _skillAsk},
    ],
  },
  {
    'id': 'as1',
    'conversationId': _skillConversationId,
    'seq': 2,
    'role': 'assistant',
    'status': 'complete',
    'text': '我先读一下规则。',
    'parts': [
      {'type': 'text', 'text': '我先读一下规则。'},
      {
        'type': 'tool_call',
        'toolCallId': 'call_skill',
        'jsonPayload': {
          'name': 'load_skill',
          'arguments': '{"name":"anima-prompt"}',
          'reason': '先读一遍提示词规则',
        },
      },
      {
        'type': 'tool_result',
        'toolCallId': 'call_skill',
        'text':
            '<skill_content name="anima-prompt" version="2.2.0">\n'
            '# 我是谁\n'
            '这份规则管提示词正文，还该配合 `card-writer`。\n'
            '\n'
            '# Anima 提示词\n'
            '先找 erotic-core。\n'
            '</skill_content>',
        'jsonPayload': {
          'name': 'load_skill',
          'ok': true,
          'elapsedMs': 12,
          'approval': 'not_required',
          'skillSnapshot': {
            'name': 'anima-prompt',
            'description': '把模糊输入转成 Anima 优化的提示词',
            'version': '2.2.0',
            'source': 'builtin',
            'digest': '0123456789abcdef',
            'chars': 23145,
            'files': [
              {'path': 'references/tags.md', 'size': 4096},
            ],
            'excerpt': '# Anima 提示词\n\n先找 erotic-core…',
          },
        },
      },
    ],
  },
];

List<Map<String, dynamic>> _history() => [
  {
    'id': 'u1',
    'conversationId': _conversationId,
    'seq': 1,
    'role': 'user',
    'status': 'complete',
    'text': _plainAsk,
    'parts': [
      {'type': 'text', 'text': _plainAsk},
    ],
  },
  {
    'id': 'u2',
    'conversationId': _conversationId,
    'seq': 2,
    'role': 'user',
    'status': 'complete',
    'text': _attachAsk,
    'parts': [
      {'type': 'text', 'text': _attachAsk},
      {'type': 'attachment', 'text': 'cat.png', 'attachmentId': 'att-1'},
    ],
  },
  {
    'id': 'u3',
    'conversationId': _conversationId,
    'seq': 3,
    'role': 'user',
    'status': 'complete',
    'text': _legacyAsk,
    // 老数据（AIH-019 之前落库的消息）：一个有序块都没有
    'parts': <Object>[],
  },
  {
    'id': 'a1',
    'conversationId': _conversationId,
    'seq': 4,
    'role': 'assistant',
    'status': 'complete',
    'text': '好的，我看到了。',
    'parts': [
      {'type': 'text', 'text': '好的，我看到了。'},
    ],
  },
  // 失败的一轮：原因来自 `ai_runs`（后端挂在消息的 `failure` 上）。
  // 界面必须把它画进**气泡**、与「重试」同一行，而不是输入框上方那条关不掉的横幅。
  {
    'id': 'a2',
    'conversationId': _conversationId,
    'seq': 5,
    'role': 'assistant',
    'status': 'failed',
    'text': '',
    'failure': {'code': 'UPSTREAM_ERROR', 'message': '上游限流了'},
    'parts': <Object>[],
  },
];

/// 被打断的回复：已经说了一半的正文要留着，气泡里给「继续」而不是「重试」。
List<Map<String, dynamic>> _cancelHistory() => [
  {
    'id': 'uc1',
    'conversationId': _cancelConversationId,
    'seq': 1,
    'role': 'user',
    'status': 'complete',
    'text': '把这段话写完',
    'parts': [
      {'type': 'text', 'text': '把这段话写完'},
    ],
  },
  {
    'id': 'ac1',
    'conversationId': _cancelConversationId,
    'seq': 2,
    'role': 'assistant',
    'status': 'cancelled',
    'text': '已经写了一半的回复',
    'parts': [
      {'type': 'text', 'text': '已经写了一半的回复'},
    ],
  },
];

Object? _json(String method, String path) {
  if (path == '/api/ai/providers') {
    return [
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
  }
  if (path == '/api/ai/providers/local-gw/models') {
    return [
      {
        'providerId': 'local-gw',
        'id': 'm-text',
        'displayName': '纯文本模型',
        'inputModalities': ['text'],
        'tools': false,
        'reasoning': false,
        'enabled': true,
      },
    ];
  }
  if (path == '/api/ai/conversations' && method == 'POST') {
    return {
      'id': 'c-new',
      'title': '新对话',
      'providerId': 'local-gw',
      'modelId': 'm-text',
      'messageCount': 0,
    };
  }
  if (path == '/api/ai/conversations') {
    return [
      {
        'id': _conversationId,
        'title': '渲染回归',
        'providerId': 'local-gw',
        'modelId': 'm-text',
        'messageCount': 4,
        'updatedAt': '2026-09-19T02:00:00.000Z',
      },
      {
        'id': _skillConversationId,
        'title': '技能回合',
        'providerId': 'local-gw',
        'modelId': 'm-text',
        'messageCount': 2,
        'updatedAt': '2026-12-01T02:00:00.000Z',
      },
      {
        'id': _cancelConversationId,
        'title': '中断后继续',
        'providerId': 'local-gw',
        'modelId': 'm-text',
        'messageCount': 2,
        'updatedAt': '2026-12-16T02:00:00.000Z',
      },
    ];
  }
  if (RegExp(r'^/api/ai/conversations/[^/]+$').hasMatch(path) &&
      method == 'DELETE') {
    return {'deleted': true, 'id': path.split('/').last};
  }
  if (RegExp(r'^/api/ai/conversations/[^/]+/runs$').hasMatch(path)) {
    return {'runId': 'r1', 'assistantMessageId': 'a9', 'userMessageId': 'u9'};
  }
  if (RegExp(r'^/api/ai/conversations/[^/]+/messages$').hasMatch(path)) {
    final convId = path.split('/')[4];
    if (convId == _conversationId) return _history();
    if (convId == _skillConversationId) return _skillHistory();
    if (convId == _cancelConversationId) return _cancelHistory();
    return [
      {
        'id': 'u9',
        'conversationId': convId,
        'seq': 1,
        'role': 'user',
        'status': 'complete',
        'text': '说说看',
        'parts': [
          {'type': 'text', 'text': '说说看'},
        ],
      },
      {
        'id': 'a9',
        'conversationId': convId,
        'seq': 2,
        'role': 'assistant',
        'status': 'complete',
        'text': _streamDelta,
        'parts': [
          {'type': 'text', 'text': _streamDelta},
        ],
      },
    ];
  }
  if (path == '/api/ai/skills') return <Object>[];
  if (path == '/api/ai/skills/roots') {
    return {
      'userRoot': r'D:\x\skills',
      'builtinRoot': r'D:\y\skills',
      'userRootExists': true,
    };
  }
  if (path == '/api/capture/jobs') {
    return {
      'queueRunning': 0,
      'queuePending': 0,
      'comfyReachable': true,
      'submissions': <Object>[],
    };
  }
  return <Object>[];
}

MockClient _backend() => MockClient((request) async {
  final path = request.url.path;
  return http.Response(
    jsonEncode(_json(request.method, path)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
});

/// 事件流由用例自己喂（用来观察"流式过程中"的渲染）。
MockClient _streamingBackend(Stream<List<int>> events) =>
    MockClient.streaming((request, _) async {
      final path = request.url.path;
      if (path.startsWith('/api/ai/runs/') && path.endsWith('/events')) {
        return http.StreamedResponse(
          events,
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      }
      return _jsonResponse(_json(request.method, path));
    });

/// 与 [_skillHistory] 完全一样，只把回包正文换成 [body]：
/// 用来把"正文比一屏长"这种情况单独撑出来。
List<Map<String, dynamic>> _skillHistoryWithBody(String body) {
  final history = _skillHistory();
  final parts = history[1]['parts'] as List;
  final result = parts[2] as Map;
  result['text'] = '<skill_content name="anima-prompt" version="2.2.0">\n'
      '$body\n</skill_content>';
  return history;
}

Future<Widget> _homePage(MockClient client) async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = AiWorkspaceStore(
    api: AiApiClient('http://127.0.0.1:8080', client: client),
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<SettingsStore>.value(value: settings),
      ChangeNotifierProvider<AiWorkspaceStore>.value(value: store),
    ],
    child: const MaterialApp(home: AiHomePage()),
  );
}

/// 打开那条历史会话（冷启动落在空会话上，历史要点开左侧列表才进来）。
Future<void> _openHistory(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.tap(find.text('渲染回归'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('用户消息：有序块里有正文时只渲染一次（不再走整段正文的兜底）', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _homePage(_backend()));
    await _openHistory(tester);

    expect(
      find.text(_plainAsk),
      findsOneWidget,
      reason: '同一句正文在一条消息里出现两次（用户 2026-09-19 报的截图就是这个）',
    );
  });

  testWidgets('带附件的用户消息：正文一次 + 附件一次（图片不会把正文挤成上下两段）', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _homePage(_backend()));
    await _openHistory(tester);

    expect(find.text(_attachAsk), findsOneWidget, reason: '正文只该有一次');
    // 附件仍然要渲染（修重复不能把附件一起弄丢）：缩略图就是那个 Image
    expect(find.byType(Image), findsWidgets, reason: '附件缩略图还要在');
  });

  testWidgets('历史里的失败回复：原因画在气泡里，与「重试」同一行', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _homePage(_backend()));
    await _openHistory(tester);

    final bubble = find.byKey(const ValueKey('ai-bubble-a2'));
    expect(
      find.descendant(of: bubble, matching: find.textContaining('生成失败：')),
      findsOneWidget,
      reason: '失败原因必须在这条气泡里，不能画到输入框上方',
    );
    expect(find.textContaining('[UPSTREAM_ERROR] 上游限流了'), findsOneWidget);
    expect(
      find.descendant(of: bubble, matching: find.text('重试')),
      findsOneWidget,
      reason: '「重试」要和原因放在同一个气泡里',
    );
  });

  testWidgets('停止后的回复：已完成的部分还在，按钮是「继续」', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _homePage(_backend()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('中断后继续'));
    await tester.pumpAndSettle();

    expect(find.text('已经写了一半的回复'), findsOneWidget);
    final bubble = find.byKey(const ValueKey('ai-bubble-ac1'));
    expect(
      find.descendant(of: bubble, matching: find.textContaining('已完成的部分还在')),
      findsOneWidget,
      reason: '要告诉用户已完成的内容没丢',
    );
    expect(
      find.descendant(of: bubble, matching: find.text('继续')),
      findsOneWidget,
      reason: '有已完成内容时，接着回答而不是从头重试',
    );
    expect(
      find.descendant(of: bubble, matching: find.text('重试')),
      findsNothing,
    );
  });

  testWidgets('老数据（一个有序块都没有）仍然退回整段正文', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _homePage(_backend()));
    await _openHistory(tester);

    expect(
      find.text(_legacyAsk),
      findsOneWidget,
      reason: 'AIH-019 之前落库的消息没有 parts，兜底那条必须还在（不能把老数据变成空白）',
    );
  });

  testWidgets('流式生成中（parts 还没到）助手正文也只渲染一次', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final events = StreamController<List<int>>();
    await tester.pumpWidget(await _homePage(_streamingBackend(events.stream)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '说说看');
    await tester.tap(find.text('发送'));
    await tester.pump();

    // 流式阶段：助手消息的 parts 还没到，正文只存在于实时段里
    events.add(
      utf8.encode(
        _sse(1, 'run.started', '{"runId":"r1"}') +
            _sse(
              2,
              'text.delta',
              jsonEncode({'messageId': 'a9', 'text': _streamDelta}),
            ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.textContaining(_streamDelta, findRichText: true),
      findsOneWidget,
      reason: '流式正文走"实时段"这条渲染路，兜底不能再渲染一遍',
    );

    events.add(
      utf8.encode(
        _sse(
              3,
              'message.completed',
              jsonEncode({'messageId': 'a9', 'text': _streamDelta, 'steps': 0}),
            ) +
            _sse(4, 'run.completed', '{"runId":"r1"}'),
      ),
    );
    // 不能 await：单订阅 controller 的 done future 要等消费方收尾
    unawaited(events.close());
    await tester.pumpAndSettle();

    expect(
      find.textContaining(_streamDelta, findRichText: true),
      findsOneWidget,
      reason: '落库后（有 parts 了）同样只渲染一次',
    );
  });

  // 现象："AI 的思考、回答和工具调用错位（未按时间顺序显示），
  // 直到最终答复生成时才回到正确位置"。
  //
  // 根因：`message.parts`（权威有序块）**只在整条消息结束时**才到（后端在
  // `message.completed` 里一次给全）。流式阶段气泡退回 `segments`，而实时段里
  // 早先只有思考与正文 —— 工具卡只能在末尾统一补一坨，于是
  // "思考 → 工具 → 正文" 被画成 "思考 → 正文 → 工具"，落库那一瞬间又跳回去。
  // 防线：实时段里也要记下**工具卡到达的位置**，这条用例量三个块的纵向坐标。
  testWidgets('流式生成中：思考 / 工具卡 / 正文按到达顺序交错（工具卡不能堆到最后）', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const reasoning = '先看看这个文件长什么样';
    const body = '看完了，里面写的是标题。';

    final events = StreamController<List<int>>();
    await tester.pumpWidget(await _homePage(_streamingBackend(events.stream)));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '看看 a.md');
    await tester.tap(find.text('发送'));
    await tester.pump();

    // 到达顺序：思考 → 工具调用（请求 / 开始 / 完成）→ 正文
    events.add(
      utf8.encode(
        _sse(1, 'run.started', '{"runId":"r1"}') +
            _sse(
              2,
              'reasoning.delta',
              jsonEncode({'messageId': 'a9', 'text': reasoning}),
            ) +
            _sse(
              3,
              'tool.requested',
              '{"runId":"r1","callId":"call-1","name":"read_file",'
                  '"arguments":"{}","approval":"not_required"}',
            ) +
            _sse(4, 'tool.started', '{"callId":"call-1","name":"read_file"}') +
            _sse(
              5,
              'tool.completed',
              '{"callId":"call-1","name":"read_file","elapsedMs":8,"preview":"# 标题"}',
            ) +
            _sse(
              6,
              'text.delta',
              jsonEncode({'messageId': 'a9', 'text': body}),
            ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    final reasoningY = tester.getTopLeft(find.text(reasoning)).dy;
    final toolY = tester.getTopLeft(find.text('read_file')).dy;
    final bodyY = tester
        .getTopLeft(find.textContaining(body, findRichText: true))
        .dy;

    expect(reasoningY, lessThan(toolY), reason: '思考在工具卡上面');
    expect(
      toolY,
      lessThan(bodyY),
      reason: '工具卡要插在它到达时的那个位置（正文之前），不能等所有正文铺完再补到末尾',
    );

    // 收尾（不能 await：单订阅 controller 的 done future 要等消费方收尾）
    unawaited(events.close());
    await tester.pumpAndSettle();
  });
  // `load_skill` 的**快照卡**（2026-12-01）：重开 App 之后（历史回放）那张卡仍然要画成
  // "这次加载的是哪一份 skill"，而不是一句被 `<skill_content>` 包裹的预览。
  // 快照由后端落进 `tool_result` 块，界面只摊开两行：`技能名 · 来源 · 版本 · 字数`。
  // 2026-12-04 用户反馈"截断的返回结果没有意义"：卡片上**不再画正文开头**，
  // 正文 / 指纹 / 说明都进详情弹窗（点卡片任意处打开）。
  testWidgets('历史里的 load_skill：快照卡只给两行，点开才看正文', (tester) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/ai/conversations/$_skillConversationId/messages') {
        return _jsonRes(_skillHistory());
      }
      return _jsonRes(_json(request.method, path));
    });
    await tester.pumpWidget(await _homePage(client));
    await tester.pumpAndSettle();

    await tester.tap(find.text('技能回合'));
    await tester.pumpAndSettle();

    expect(
      find.text('anima-prompt · 内置 · v2.2.0'),
      findsOneWidget,
      reason: '卡片第二行说清"哪一份、哪一版、从哪来"，大小与指纹进详情',
    );
    expect(
      find.text('正文开头'),
      findsNothing,
      reason: '截断的正文开头不画：它既不能判断规则写没写对，也看不出上下文里进了什么',
    );
    expect(
      find.textContaining('先找 erotic-core'),
      findsNothing,
      reason: '正文的开头不该再漏到卡片上',
    );

    // 点卡片收起的两行 → 只读详情：元信息（键值表）+ 整段正文都在这里
    await tester.tap(find.text('anima-prompt · 内置 · v2.2.0'));
    await tester.pumpAndSettle();
    expect(find.text('技能 · anima-prompt'), findsOneWidget);
    expect(
      find.text('把模糊输入转成 Anima 优化的提示词'),
      findsOneWidget,
      reason: '用途在键值表里摊开，不用再点一次',
    );
    expect(find.textContaining('指纹 0123456789abcdef'), findsOneWidget);
    expect(find.textContaining('references/tags.md'), findsOneWidget);
    // 2026-12-05 用户："这么显示我看什么？"：正文按 Markdown 排（标题是标题，不是
    // 带着井号的一行等宽字），而且 `_resultText` 的包裹标签不再印出来。
    expect(
      find.text('Anima 提示词'),
      findsOneWidget,
      reason: '正文里的 Markdown 标题要按标题排出来',
    );
    expect(
      find.textContaining('<skill_content'),
      findsNothing,
      reason: '包裹标签是给模型的协议，不是内容',
    );
    expect(
      find.textContaining('先找 erotic-core'),
      findsOneWidget,
      reason: '详情给的是这次加载的正文（这一节是规则本身，默认展开）',
    );

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('技能 · anima-prompt'), findsNothing);
  });

  // 技能详情：**阅读器**弹窗（2026-12-05 改版，用户口径："弹窗尽可能占满可用屏幕，
  // 标题栏固定，正文独立滚动，底部操作栏固定"）。
  //
  // 旧实现是"正文高度 → 头部测量 → 外层还能滚多少 → 重排"的收敛链：既要帧后回调，
  // 又要一个量尺，正文到底能不能滚还取决于时机。现在尺寸只由屏幕决定，这里钉住：
  // ① 只有一个滚动区（正文），且它真的能滚；
  // ② 标题栏与底部按钮是固定的，滚正文时一动不动；
  // ③ 往回滚得回来（不是死锁在里面）。
  testWidgets('技能详情：标题栏与底部按钮固定，只滚正文', (tester) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 30 节规则正文（比一屏长得多）：夹具那份只有两节，撑不出"要滚"的局面
    final longBody = [
      for (var i = 1; i <= 30; i++)
        '# 规则 $i\n${'这一节的规则正文，需要连着读下去。' * 6}\n',
    ].join('\n');
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/ai/conversations/$_skillConversationId/messages') {
        return _jsonRes(_skillHistoryWithBody(longBody));
      }
      return _jsonRes(_json(request.method, path));
    });
    await tester.pumpWidget(await _homePage(client));
    await tester.pumpAndSettle();

    await tester.tap(find.text('技能回合'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('anima-prompt · 内置 · v2.2.0'));

    await tester.pumpAndSettle();
    expect(find.text('技能 · anima-prompt'), findsOneWidget);

    // 弹窗里正文那个滚动区（`SelectionArea` 自己也会带一个不可滚的 `Scrollable`，
    // 键值表溢出时也有一根自己的，所以按 key 精确定位正文）
    final scroll = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(SkillDetailDialog.bodyScrollKey),
        matching: find.byType(Scrollable),
      ),
    );
    expect(
      scroll.position.maxScrollExtent,
      greaterThan(0),
      reason: '正文必须能滚（旧方案里它经常恒为 0）',
    );

    final titleFinder = find.text('技能 · anima-prompt');
    final closeFinder = find.text('关闭');
    final titleBefore = tester.getRect(titleFinder);
    final closeBefore = tester.getRect(closeFinder);

    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.getRect(titleFinder), titleBefore, reason: '标题栏固定');
    expect(tester.getRect(closeFinder), closeBefore, reason: '底部按钮固定');

    // ③ 往回滚得回顶部
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, 0);
    expect(find.text('规则 1'), findsOneWidget);

    await tester.tap(closeFinder);
    await tester.pumpAndSettle();
    expect(find.byType(SkillDetailDialog), findsNothing);
  });

  // 技能详情里正文的**拆分规则**（2026-12-05）：结构性那几节默认收起，规则本身默认展开。
  // 判据要窄：只有标题字面上讲"这份文档怎么用"的才折；正文里出现"用法"不算。
  test('SkillSection：按标题切节，只折"怎么用这份"的那几节', () {
    const body = '''
<skill_content name="x" version="8">
# 我是谁
看完再看 r2i-prompt。

## 边界
| 管 | 不管 |
| --- | --- |
| 构图 | 出图 |

# 审美统筹
先定一个记忆点，再定几何。

## 顺序
1. 先判介质
2. 再选构图
''';
    final sections = SkillSection.split(skillBodyOf(body));
    expect(
      sections.map((s) => s.heading).toList(),
      ['我是谁', '边界', '审美统筹', '顺序'],
    );
    expect(
      sections.where((s) => s.structural).map((s) => s.heading).toList(),
      ['我是谁', '边界'],
      reason: '讲"这份文档怎么用"的默认收起，规则正文（审美统筹 / 顺序）必须展开',
    );
    expect(sections[2].structural, isFalse);
    expect(
      sections[2].body,
      contains('先定一个记忆点'),
      reason: '每一节的正文要跟着那一节走',
    );
  });

  test('SkillSection：代码块里的井号不算标题', () {
    const body = '# 规则\n```bash\n# 这是注释，不是标题\npip install x\n```\n后面照旧';
    final sections = SkillSection.split(body);
    expect(sections.length, 1, reason: '代码围栏里的 # 不许把一节切碎');
    expect(sections.single.body, contains('# 这是注释'));
  });

  test('skillBodyOf：只剥最外层那对包裹标签', () {
    expect(
      skillBodyOf('<skill_content name="a" version="2">\n正文\n</skill_content>'),
      '正文',
    );
    expect(skillBodyOf('没有包裹的正文'), '没有包裹的正文');
    expect(
      skillBodyOf('正文里提到 <skill_content> 这个标签'),
      '正文里提到 <skill_content> 这个标签',
      reason: '正文中间出现的同名标签不是包裹，不能删',
    );
  });

  // 环节标记的兜底摘取（手机 harness 本地跑模型，后端那条摘取链路不在它前面）。
  // 只摘"名字恰好是那六个"的：别的方括号文本一个字都不能动（与后端"绝不吞内容"同一条纪律）。
  test('stripStepMarkers：只摘固定枚举的环节标记', () {
    expect(stripStepMarkers('[步骤]正在查资料[/步骤]接着干'), '接着干');
    expect(stripStepMarkers('前[步骤]正在分析请求[/步骤]后'), '前后');
    expect(stripStepMarkers('[步骤] 正在写文件 [/步骤]ok'), 'ok', reason: '允许名字两边有空白');
    // 枚举外的名字、别的方括号：原样保留（那是模型真的写出来的字）
    expect(stripStepMarkers('[步骤]正在玩耍[/步骤]x'), '[步骤]正在玩耍[/步骤]x');
    expect(stripStepMarkers('看 [1] 这张图'), '看 [1] 这张图');
    expect(stripStepMarkers('没有标记'), '没有标记');
  });
}
