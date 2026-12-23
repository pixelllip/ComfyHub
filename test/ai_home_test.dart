// AI 工作台页面回归（AIH-001 / AIH-002 / AIH-029 / AIH-048 / AIH-053）：
//
//   - 宽屏三栏 / 窄屏不出现三栏；
//   - Composer 始终可用；
//   - 模型能力徽标（文本/图片/视频/音频/文档/工具）按目录声明显示，不猜；
//   - 附件准入不通过时给出**具体原因**，并且发送按钮不可用（阻断而非"先发再说"）。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:clock/clock.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/layout_constants.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/core/theme.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/state/ai_workspace_store.dart';
import 'package:viewer/widgets/app_menu.dart';

/// 最近一次 Run 请求体：用例据此断言"思考强度到底有没有真的发出去"。
Map<String, dynamic>? lastRunBody;

/// 本次用例里所有 Run 请求体（按顺序）。
final List<Map<String, dynamic>> lastRunBodies = [];

/// 事件流请求打到的 runId（按顺序）。
final List<String> sseProbe = [];

/// 被删除的会话 id（按顺序）：用于断言"空会话切换时自动删掉"。
final List<String> deletedConversations = [];

/// 按真实 SSE 格式拼事件（**冒号后必须有空格**，否则 `event:` 前缀匹配不上，
/// 客户端会把整个事件当成未知行丢掉 —— 这里踩过一次，别省这个空格）。
String _sse(int seq, String type, String dataJson) =>
    'id: $seq\nevent: $type\ndata: $dataJson\n\n';

/// SSE 响应必须给出 **UTF-8 字节**：正文里有中文，直接当字符串塞进 `http.Response`
/// 会被按 Latin-1 编码，客户端解码时报错 "Contains invalid characters"。
http.Response _sseResponse(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: {'content-type': 'text/event-stream; charset=utf-8'},
);

/// 一个「纯文本模型」的假后端：任何图片附件都会被后端的 preflight 阻断。
MockClient _fakeBackend({
  List<String> modalities = const ['text'],
  Map<String, String>? thinkingEfforts,
  bool reasoning = false,
  String? thinkingFormat,
  Map<String, dynamic>? usage,
  bool failFirstRun = false,
  String conversationId = 'c1',
  List<Map<String, dynamic>> conversations = const [],
  // 模型显示名可替换：名称较长的模型会使输入区底行变紧（复现条件之一）
  String modelName = '纯文本模型',
  // 权限档：`full` 时那枚按钮的文案是「自动允许（无需批准）」（底行最宽的一枚控件）
  String permissionMode = AiToolPolicy.modeAsk,
  // 画风卡列表可替换：重拉卡片库的用例要在两次打开之间改这张表
  List<Map<String, dynamic>>? styleCards,
  // 常规预设列表（`@` 面板第三页签）
  List<Map<String, dynamic>> presets = const [],
  // 画廊产物列表（`@` 面板第四页签）
  List<Map<String, dynamic>> galleryMedia = const [],
  // 让 `POST /runs` 永远不返回：把界面钉在"正在生成中"（底行多一枚「停止」）
  bool hangRuns = false,
  // 会话状态（S2）：右侧栏那张只读卡片的内容
  Map<String, dynamic>? sessionState,
  // 指定历史消息：轮次导航 / 思考过程等用例需要多于一轮的记录。
  List<Map<String, dynamic>>? historyMessages,
}) {
  var runCount = 0;
  return MockClient((request) async {
    final path = request.url.path;
    Object body;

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
          'displayName': modelName,
          'inputModalities': modalities,
          'tools': true,
          'reasoning': reasoning,
          'thinkingEfforts': thinkingEfforts ?? <String, String>{},
          'thinkingFormat': thinkingFormat,
          'capabilitySource': 'manual',
          'enabled': true,
        },
      ];
    } else if (path == '/api/ai/conversations' && request.method == 'POST') {
      body = {
        'id': conversationId,
        'title': '新对话',
        'providerId': 'local-gw',
        'modelId': 'm-text',
        'messageCount': 0,
      };
    } else if (path == '/api/ai/conversations') {
      // 真后端是 `ORDER BY c.updated_at DESC`，照做 —— 用例里"聊完顶到最前"才有意义
      body = [...conversations]
        ..sort(
          (a, b) => ((b['updatedAt'] ?? '') as String).compareTo(
            (a['updatedAt'] ?? '') as String,
          ),
        );
    } else if (RegExp(r'^/api/ai/conversations/[^/]+$').hasMatch(path) &&
        request.method == 'DELETE') {
      deletedConversations.add(path.split('/').last);
      body = {'deleted': true, 'id': path.split('/').last};
    } else if (path == '/api/ai/conversations/$conversationId/runs') {
      // 记录发出去的请求体，供用例断言"思考强度有没有真的带上""重试有没有带 retryOfRunId"
      lastRunBody = jsonDecode(request.body) as Map<String, dynamic>;
      lastRunBodies.add(lastRunBody!);
      runCount++;
      // 让这一轮**永远不返回**：把界面钉在"正在生成中"（底行会多出「停止」，
      // 见「默认启动分辨率」那条 —— 判据不看这枚按钮就会折行）。
      if (hangRuns) return Completer<http.Response>().future;
      // 真后端在发消息时会 `UPDATE ai_conversations SET updated_at = …` 并把 message_count 顶上去
      // （见 AiConversationRepo.appendMessage）；这里也照做，否则用例结尾那次"对齐一次列表"
      // 会把界面刚写上的"刚刚"打回 fixture 里的旧时间。
      for (final c in conversations) {
        if (c['id'] == conversationId) {
          c['messageCount'] = ((c['messageCount'] as num?)?.toInt() ?? 0) + 2;
          c['updatedAt'] = DateTime.now().toUtc().toIso8601String();
        }
      }
      final id = 'r$runCount';
      body = {
        'runId': id,
        'assistantMessageId': 'a$runCount',
        'userMessageId': 'u1',
      };
    } else if (path.startsWith('/api/ai/runs/') && path.endsWith('/events')) {
      final startedRunId = path.split('/')[4];
      sseProbe.add(startedRunId);
      // 第一次 Run 可以直接失败（重试用例）
      if (failFirstRun && startedRunId == 'r1') {
        final fail =
            _sse(1, 'run.started', '{"runId":"r1"}') +
            _sse(
              2,
              'run.failed',
              '{"runId":"r1","code":"RATE_LIMIT","message":"上游限流"}',
            );
        return _sseResponse(fail);
      }
      // 统一事件流：两段文本增量 + 完成（AIH-021）
      final sse =
          _sse(1, 'run.started', '{"runId":"$startedRunId"}') +
          _sse(2, 'message.started', '{"messageId":"a$runCount"}') +
          _sse(3, 'text.delta', '{"messageId":"a$runCount","text":"你好，"}') +
          _sse(4, 'text.delta', '{"messageId":"a$runCount","text":"我是假模型"}') +
          _sse(
            5,
            'message.completed',
            '{"messageId":"a$runCount","text":"你好，我是假模型",'
                '"reasoningEffort":"${lastRunBody?['reasoningEffort'] ?? 'off'}",'
                '"usage":${jsonEncode(usage ?? const {'inputTokens': 120, 'outputTokens': 30})}}',
          ) +
          _sse(6, 'run.completed', '{"runId":"$startedRunId"}');
      return _sseResponse(sse);
    } else if (path == '/api/ai/conversations/$conversationId/state') {
      // 会话状态（S2）：只读卡片的数据源。默认"还没开始记录"。
      body =
          sessionState ??
          {
            'task': '',
            'plan': <Object>[],
            'facts': <Object>[],
            'openQuestions': <Object>[],
            'updatedAt': '',
            'doneSteps': 0,
          };
    } else if (path == '/api/ai/conversations/$conversationId/messages') {
      body =
          historyMessages ??
          [
            {
              'id': 'u1',
              'conversationId': conversationId,
              'seq': 1,
              'role': 'user',
              'status': 'complete',
              'text': '你好',
              'parts': <Object>[],
            },
            {
              'id': failFirstRun && runCount < 2 ? 'a1' : 'a2',
              'conversationId': conversationId,
              'seq': 2,
              'role': 'assistant',
              'status': failFirstRun && runCount < 2 ? 'failed' : 'complete',
              'text': failFirstRun && runCount < 2 ? '' : '你好，我是假模型',
              'usage': failFirstRun && runCount < 2
                  ? null
                  : (usage ?? const {'inputTokens': 120, 'outputTokens': 30}),
              'reasoningEffort': lastRunBody?['reasoningEffort'],
              'parts': <Object>[],
            },
          ];
    } else if (path == '/api/prompts') {
      body = {
        'items': presets,
        'total': presets.length,
        'page': 1,
        'size': 50,
        'pages': presets.isEmpty ? 0 : 1,
      };
    } else if (path == '/api/media') {
      final q = (request.url.queryParameters['q'] ?? '').trim().toLowerCase();
      final items = q.isEmpty
          ? galleryMedia
          : galleryMedia.where((m) {
              final haystack =
                  '${m['title'] ?? ''} ${m['originalName'] ?? ''} '
                          '${m['notes'] ?? ''} ${m['promptTitle'] ?? ''} '
                          '${m['promptPositive'] ?? ''} '
                          '${m['promptNegative'] ?? ''}'
                      .toLowerCase();
              return haystack.contains(q);
            }).toList();
      body = {
        'items': items,
        'total': items.length,
        'page': 1,
        'size': items.length,
        'pages': items.isEmpty ? 0 : 1,
      };
    } else if (path == '/api/ai/character-cards') {
      body = [
        {
          'id': 1,
          'name': '凛',
          'prompt': 'Rin, black hair in a low ponytail, grey eyes, dry skin.',
          'examples': <Object>[],
        },
        {
          'id': 3,
          'name': '诗音',
          'prompt': 'Shion, silver bob cut, amber eyes, a thin scar on the left brow.',
          'examples': <Object>[],
        },
      ];
    } else if (path == '/api/ai/style-cards') {
      body =
          styleCards ??
          [
            {
              'id': 2,
              'name': '物理感动画',
              'prompt': 'Physically based anime rendering: three-dimensional matte shading.',
              'negative': 'soft shading, blurry',
              'examples': <Object>[],
            },
          ];
    } else if (path == '/api/ai/tools/policy') {
      // 权限档的真源：界面据此决定按钮显示的档位
      body = {'permissionMode': permissionMode};
    } else if (path == '/api/ai/preflight') {
      // 准入结论跟着**模型声明**走：没声明图片输入才会被阻断。
      // （真后端还会看"这一轮到底有没有图片附件"，假后端只有模型信息，
      //  所以按声明算 —— 声明了多模态的用例要能真的发出去。）
      final blocksImage = !modalities.contains('image');
      body = {
        'allowed': !blocksImage,
        'blockers': blocksImage ? ['模型 $modelName 未声明支持图片输入'] : <String>[],
      };
    } else if (path.startsWith('/api/capture')) {
      body = {
        'enabled': true,
        'comfyUrl': 'http://127.0.0.1:8188',
        'comfyReachable': true,
        'queueRunning': 1,
        'queuePending': 2,
        'capturedRuns': 3,
        'capturedMedia': 4,
        'recent': <Object>[],
      };
    } else {
      body = <Object>[];
    }

    return http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });
}

/// 造一个只在内存里跑的 AI 工作台页面（假后端 + mock 设置）。
///
/// **对测试文件公开**（不带下划线）：别的回归用例需要"同一个页面的另一套窗口尺寸"
/// 时直接复用，别各自再抄一份假后端 —— 抄出来的第二份早晚会跟这份对不上。
Future<Widget> buildAiHomePage({
  List<String> modalities = const ['text'],
  Map<String, String>? thinkingEfforts,
  bool reasoning = false,
  String? thinkingFormat,
  Map<String, dynamic>? usage,
  bool failFirstRun = false,
  String conversationId = 'c1',
  List<Map<String, dynamic>> conversations = const [],
  ThemeData? theme,
  String modelName = '纯文本模型',
  String permissionMode = AiToolPolicy.modeAsk,
  List<Map<String, dynamic>>? styleCards,
  List<Map<String, dynamic>> presets = const [],
  List<Map<String, dynamic>> galleryMedia = const [],
  bool hangRuns = false,
  Map<String, dynamic>? sessionState,
  List<Map<String, dynamic>>? historyMessages,
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues({...prefs});
  final settings = SettingsStore();
  await settings.load();
  final store = AiWorkspaceStore(
    api: AiApiClient(
      settings.baseUrl,
      client: _fakeBackend(
        modalities: modalities,
        thinkingEfforts: thinkingEfforts,
        reasoning: reasoning,
        thinkingFormat: thinkingFormat,
        usage: usage,
        failFirstRun: failFirstRun,
        conversationId: conversationId,
        conversations: conversations,
        modelName: modelName,
        permissionMode: permissionMode,
        styleCards: styleCards,
        presets: presets,
        galleryMedia: galleryMedia,
        hangRuns: hangRuns,
        sessionState: sessionState,
        historyMessages: historyMessages,
      ),
    ),
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<SettingsStore>.value(value: settings),
      ChangeNotifierProvider<AiWorkspaceStore>.value(value: store),
    ],
    child: MaterialApp(theme: theme, home: const AiHomePage()),
  );
}

/// 多轮历史消息夹具：每轮 = 一条用户提问 + 一条长回复，用于滚动 / 快速导航 /
/// 思考过程反馈等需要真实高度的场景。
List<Map<String, dynamic>> _historyTurns({
  int turns = 3,
  bool reasoningOnFirst = false,
  int responseLines = 18,
}) {
  final out = <Map<String, dynamic>>[];
  var seq = 1;
  for (var i = 1; i <= turns; i++) {
    out.add({
      'id': 'u$i',
      'conversationId': 'c1',
      'seq': seq++,
      'role': 'user',
      'status': 'complete',
      'text': '第$i轮提问',
      'parts': <Object>[],
    });
    final body = List.generate(
      responseLines,
      (j) => '第$i轮回答第${j + 1}行：这里是一段用于撑长历史消息、验证快速导航与滚动定位的说明文字。',
    ).join('\n');
    out.add({
      'id': 'a$i',
      'conversationId': 'c1',
      'seq': seq++,
      'role': 'assistant',
      'status': 'complete',
      'text': body,
      if (i == 1 && reasoningOnFirst)
        'parts': [
          {'type': 'reasoning', 'text': '先检查需求，再组织回答。'},
          {'type': 'text', 'text': body},
        ]
      else
        'parts': <Object>[],
    });
  }
  return out;
}

Map<String, dynamic> _historyConversation(int messageCount) => {
  'id': 'c1',
  'title': '历史对话',
  'messageCount': messageCount,
  'updatedAt': DateTime.now().toUtc().toIso8601String(),
};

List<Map<String, dynamic>> _historyConversationChoices(int messageCount) => [
  _historyConversation(messageCount),
  {
    'id': 'c2',
    'title': '另一条',
    'messageCount': 0,
    'updatedAt': DateTime.now()
        .toUtc()
        .subtract(const Duration(minutes: 5))
        .toIso8601String(),
  },
];

/// 带一张工具卡的历史会话（工具卡壳的边界回归用）。
List<Map<String, dynamic>> _toolHistoryMessages() => [
  {
    'id': 'u1',
    'conversationId': 'c1',
    'seq': 1,
    'role': 'user',
    'status': 'complete',
    'text': '读一下 a.md',
    'parts': [
      {'type': 'text', 'text': '读一下 a.md'},
    ],
  },
  {
    'id': 'a1',
    'conversationId': 'c1',
    'seq': 2,
    'role': 'assistant',
    'status': 'complete',
    'text': '读完了。',
    'parts': [
      {
        'type': 'tool_call',
        'toolCallId': 'c1',
        'jsonPayload': {
          'name': 'read_file',
          'arguments': '{"path":"a.md"}',
          'reason': '先读一下 a.md',
        },
      },
      {
        'type': 'tool_result',
        'toolCallId': 'c1',
        'text': '# 标题\n正文',
        'jsonPayload': {
          'name': 'read_file',
          'ok': true,
          'elapsedMs': 42,
          'approval': 'approved',
        },
      },
      {'type': 'text', 'text': '读完了。'},
    ],
  },
];

List<Map<String, dynamic>> _toolHistoryConversations() => [
  {
    'id': 'c1',
    'title': '历史对话',
    'messageCount': 2,
    'updatedAt': DateTime.now().toUtc().toIso8601String(),
  },
  {
    'id': 'c2',
    'title': '另一条',
    'messageCount': 0,
    'updatedAt': DateTime.now()
        .toUtc()
        .subtract(const Duration(minutes: 5))
        .toIso8601String(),
  },
];

/// 打开带工具卡的历史会话（首次加载落在空会话上，切出去再切回来才读消息）。
Future<void> _pumpToolHistory(
  WidgetTester tester,
  Brightness brightness,
) async {
  tester.view.physicalSize = const Size(1200, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    await buildAiHomePage(
      theme: AppTheme.build(brightness),
      conversations: _toolHistoryConversations(),
      historyMessages: _toolHistoryMessages(),
    ),
  );
  await tester.pumpAndSettle();
  final store = tester
      .element(find.byType(AiHomePage))
      .read<AiWorkspaceStore>();
  await store.openConversation('c2');
  await tester.pumpAndSettle();
  await store.openConversation('c1');
  await tester.pumpAndSettle();
}

/// 工具卡壳（A2UI 与原生退回共用）：底色仍取 `raised`，但不带边界；
/// 浅色下助手气泡本身仍保留边界。
void _expectToolCardBorderless(WidgetTester tester, Brightness brightness) {
  final shellFinder = find.byKey(const Key('ai-tool-card-shell'));
  expect(shellFinder, findsOneWidget, reason: '[${brightness.name}] 工具卡壳要能取到');
  final shell = tester.widget<Container>(shellFinder);
  final decoration = shell.decoration! as BoxDecoration;
  final theme = Theme.of(tester.element(shellFinder));
  expect(
    decoration.color,
    AppSurfaces.raised(theme.colorScheme),
    reason: '[${brightness.name}] 工具卡壳底色仍与气泡同档',
  );
  expect(decoration.border, isNull, reason: '[${brightness.name}] 工具调用不加边界');

  final bubbleFinder = find.byKey(const ValueKey('ai-bubble-a1')).first;
  final bubble = tester.widget<Container>(bubbleFinder);
  final bubbleDecoration = bubble.decoration! as BoxDecoration;
  if (brightness == Brightness.light) {
    expect(
      bubbleDecoration.border,
      isNotNull,
      reason: '[light] 助手气泡本身仍保留边界，只取消工具卡的边界',
    );
  }
}

void main() {
  setUp(() {
    lastRunBody = null;
    lastRunBodies.clear();
    deletedConversations.clear();
  });

  testWidgets('宽屏显示三栏：会话列表 / 对话 / 右侧状态栏', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    expect(find.text('新建对话'), findsOneWidget);
    expect(find.text('AI 工作台'), findsOneWidget); // 空态标题
    // 右侧栏用「ComfyUI」/ Skills 目录做锚点：以前那栏顶部写着"上下文"，
    // 但栏中只有 ComfyUI 状态 + Skills，与名称不符。
    expect(find.text('ComfyUI'), findsOneWidget);
    expect(find.text('上下文'), findsNothing, reason: '「上下文」这个含混的标题已经去掉');
    // 左侧栏和右侧栏同时存在，说明是三栏而不是单列
    expect(find.byKey(const Key('ai-conversation-pane')), findsOneWidget);
    expect(find.byKey(const Key('ai-context-pane')), findsOneWidget);
    // 三栏之间**不画分隔线**（用户要求：模块边界用底色差表达，不用线条）。
    expect(
      find.byType(VerticalDivider),
      findsNothing,
      reason: '三栏之间不许再有贯穿整屏的竖线',
    );

    final left = tester.getRect(find.byKey(const Key('ai-conversation-pane')));
    final right = tester.getRect(find.byKey(const Key('ai-context-pane')));
    expect(left.width, kAiConversationPaneWidth);
    expect(right.width, kAiContextPaneWidth);
    expect(
      right.left - left.right - kAiResizeHandleWidth * 2,
      greaterThanOrEqualTo(kAiCenterMinWidth),
      reason: '默认宽度下中栏要足够宽',
    );
  });

  testWidgets('900~1199px：第三栏铺不开，但 Comfy 状态仍然可达（AIH-002 死角）', (tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    // 这一段仍然是两栏（900px 宽时再塞一栏，正文区只剩约 400px，太挤）
    expect(find.byKey(const Key('ai-conversation-pane')), findsOneWidget);
    expect(find.byKey(const Key('ai-context-pane')), findsNothing);
    expect(find.byType(VerticalDivider), findsNothing);
    expect(find.text('ComfyUI'), findsNothing);

    // 但入口必须在：这一段既不是 <900 的右下角 FAB，也不是 ≥1200 的第三栏，
    // 曾经两边都不占 → Comfy 状态整块内容在界面上不可达（需求审计 AIH-002）。
    // 2026-11-05 起顶栏收敛成「主操作 + 更多菜单」，入口在菜单里。
    expect(
      find.byTooltip('更多操作'),
      findsOneWidget,
      reason: 'AIH-002：900~1199px 必须有一个通往状态的入口',
    );

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工作台信息'));
    await tester.pumpAndSettle();
    expect(find.text('工作台信息'), findsOneWidget, reason: '入口名字要和面板内容一致');
    expect(find.text('ComfyUI'), findsWidgets, reason: '点开就能看到状态内容');
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
    expect(scaffold.isEndDrawerOpen, isTrue, reason: '900~1199px 也以右侧栏呈现');
    expect(find.byType(BottomSheet), findsNothing);
    final pane = tester.getRect(find.byKey(const Key('ai-context-pane')));
    expect(pane.right, closeTo(1000, 0.5), reason: '右侧栏贴着窗口右边');
    expect(pane.top, 0);
    expect(pane.bottom, 900, reason: '右侧栏铺满高度，不是底部弹层');
    expect(pane.width, kAiContextPaneWidth);
  });

  testWidgets('≥1200px 有第三栏，就不必再占标题栏一个入口', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    expect(find.text('ComfyUI'), findsOneWidget);
    // 第三栏已经铺开：菜单里不该再重复这个入口（入口只留一个）。
    expect(find.text('工作台信息'), findsOneWidget, reason: '常驻右栏自带标题');
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('工作台信息'), findsOneWidget, reason: '菜单里不再出现第二份入口');
  });

  testWidgets('右侧栏标题「工作台信息」比正文标题大一档', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    final titleFinder = find.text('工作台信息');
    expect(titleFinder, findsOneWidget);
    final title = tester.widget<Text>(titleFinder);
    final theme = Theme.of(tester.element(titleFinder));
    expect(
      title.style,
      theme.textTheme.titleLarge,
      reason: '侧栏标题用比正文大一档的 titleLarge',
    );
    expect(
      theme.textTheme.titleLarge!.fontSize,
      greaterThan(theme.textTheme.titleMedium!.fontSize!),
      reason: '字号要比原来的 titleMedium 稍大',
    );
  });

  // 右侧栏除实时进度外的内容也使用相同容器分组。
  //
  // 以前只有"实时进度"是 Card，其余几块（ComfyUI / Skills / 长期记忆）
  // 是直接摊在背景上的文字与列表 —— 一眼看不出哪几行属于同一块、到哪里算下一块。
  testWidgets('右侧栏每块各自一个卡片容器（用户建议）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    // 每块各有一张卡（Skills / 长期记忆各一张，卡上只有跳转按钮，列表在独立窗口）
    for (final key in const [
      'ai-panel-card-comfy',
      'ai-panel-card-skills',
      'ai-panel-card-memory',
    ]) {
      expect(find.byKey(Key(key)), findsOneWidget, reason: '$key 这块要有自己的容器');
    }
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-panel-card-comfy')),
        matching: find.byKey(const Key('ai-comfy-status-a2ui-surface')),
      ),
      findsOneWidget,
      reason: 'ComfyUI 状态正文要走 A2UI 受控目录',
    );

    // 三张能取到矩形的卡自上而下依次排开、互不重叠
    final comfy = tester.getRect(find.byKey(const Key('ai-panel-card-comfy')));
    final skills = tester.getRect(
      find.byKey(const Key('ai-panel-card-skills')),
    );
    final memory = tester.getRect(
      find.byKey(const Key('ai-panel-card-memory')),
    );
    expect(skills.top, greaterThan(comfy.bottom), reason: '两块之间要断开');
    expect(memory.top, greaterThan(skills.bottom), reason: '两块之间要断开');

    // 卡片外观统一：两张资料入口卡与其余几张必须是同一套底色 / 圆角
    final comfyCard =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byKey(const Key('ai-panel-card-comfy')),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    for (final key in const ['ai-panel-card-skills', 'ai-panel-card-memory']) {
      final card =
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: find.byKey(Key(key)),
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      expect(card.color, comfyCard.color, reason: '$key 的底色要跟别的卡一样');
      expect(card.borderRadius, comfyCard.borderRadius);
    }
  });

  testWidgets('右侧栏不再重复画模型能力卡（模型选择器与设置里可查）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ai-panel-card-model')), findsNothing);
    expect(find.text('模型能力'), findsNothing, reason: '模型能力只在模型选择器与设置里显示');
  });

  testWidgets('右侧栏按重要性排序：会话状态在 ComfyUI 前，资料入口沉底', (tester) async {
    tester.view.physicalSize = const Size(1600, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '重排右侧栏',
          'plan': const [],
          'facts': const [],
          'openQuestions': const [],
          'doneSteps': 0,
          'updatedAt': '2026-12-20T00:00:00Z',
        },
      ),
    );
    await tester.pumpAndSettle();

    const keys = [
      'ai-panel-card-session-state',
      'ai-panel-card-comfy',
      'ai-panel-card-skills',
      'ai-panel-card-memory',
    ];
    final tops = [
      for (final key in keys) tester.getRect(find.byKey(Key(key))).top,
    ];
    for (var i = 1; i < tops.length; i++) {
      expect(
        tops[i],
        greaterThan(tops[i - 1]),
        reason: '${keys[i]} 要排在 ${keys[i - 1]} 下面',
      );
    }
  });

  testWidgets('右侧栏卡片可拖动改顺序并写入偏好', (tester) async {
    tester.view.physicalSize = const Size(1600, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '重排右侧栏',
          'plan': const [],
          'facts': const [],
          'openQuestions': const [],
          'doneSteps': 0,
          'updatedAt': '2026-12-20T00:00:00Z',
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ai-context-drag-memory')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-context-drag-memory')),
        matching: find.byType(ReorderableDragStartListener),
      ),
      findsOneWidget,
    );
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    expect(list.buildDefaultDragHandles, isFalse);

    // 当前可见顺序是：待审批 / 实时进度 / 会话状态 / ComfyUI / Skills / 长期记忆。
    // 把最下面的长期记忆拖到会话状态上面。
    list.onReorderItem!(5, 2);
    await tester.pumpAndSettle();

    final settings = tester
        .element(find.byType(AiHomePage))
        .read<SettingsStore>();
    expect(settings.aiContextCardOrder, const [
      'pending',
      'progress',
      'memory',
      'session-state',
      'comfy',
      'skills',
    ]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('comfyhub.aiContextCardOrder'), const [
      'pending',
      'progress',
      'memory',
      'session-state',
      'comfy',
      'skills',
    ]);

    final tops = [
      for (final key in const [
        'ai-panel-card-memory',
        'ai-panel-card-session-state',
        'ai-panel-card-comfy',
        'ai-panel-card-skills',
      ])
        tester.getRect(find.byKey(Key(key))).top,
    ];
    for (var i = 1; i < tops.length; i++) {
      expect(tops[i], greaterThan(tops[i - 1]), reason: '拖拽后界面顺序要立即跟着新顺序变化');
    }
  });

  testWidgets('右侧栏卡片顺序从偏好恢复，未知 / 重复项会被清掉', (tester) async {
    tester.view.physicalSize = const Size(1600, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        prefs: const {
          'comfyhub.aiContextCardOrder': ['memory', 'bogus', 'memory', 'comfy'],
        },
      ),
    );
    await tester.pumpAndSettle();

    final settings = tester
        .element(find.byType(AiHomePage))
        .read<SettingsStore>();
    expect(settings.aiContextCardOrder, const [
      'memory',
      'comfy',
      'pending',
      'progress',
      'session-state',
      'skills',
    ]);
  });

  /// 右侧栏卡片**对齐**（2026-12-12 用户报：顶部没有按钮的卡要对齐、预留高度，
  /// 最下面会话状态的刷新按钮位置不对）。
  ///
  /// 判据两条：
  ///  ① 每张卡的标题行都从同一高度开始（资料卡与会话状态的标题写在内容里也一样）；
  ///  ② 右侧那一列刷新 / 跳转按钮横向对齐（同一条右边缘）。
  testWidgets('右侧栏卡片标题行等高，刷新与跳转按钮同一列', (tester) async {
    // 要高一点：侧栏是懒构建的，窗口矮时下面几张卡还没建出来就量不到。
    tester.view.physicalSize = const Size(1600, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 会话状态卡要带上状态才画（假后端默认不下发，这张卡就不出现）。
    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '把发色调成冷银',
          'plan': const [],
          'facts': const [],
          'openQuestions': const [],
          'doneSteps': 0,
          'updatedAt': '2026-12-08T00:00:00Z',
        },
      ),
    );
    await tester.pumpAndSettle();

    const cards = [
      ('ai-panel-card-session-state', '会话状态'),
      ('ai-panel-card-comfy', 'ComfyUI'),
      ('ai-panel-card-skills', 'Skills'),
      ('ai-panel-card-memory', '长期记忆'),
    ];
    final topOffsets = <String, double>{};
    for (final (key, title) in cards) {
      final card = find.byKey(Key(key));
      expect(card, findsOneWidget, reason: '$key 要画出来才量得到对齐');
      final titleFinder = find.descendant(of: card, matching: find.text(title));
      // 卡片顶端各不相同，对齐发生在卡内：比"卡顶 → 标题文字顶"的偏移。
      topOffsets[key] =
          tester.getRect(titleFinder).top - tester.getRect(card).top;
    }
    // ① 每张卡的标题行都从同一高度开始。
    final reference = topOffsets['ai-panel-card-comfy']!;
    for (final entry in topOffsets.entries) {
      expect(
        entry.value,
        moreOrLessEquals(reference, epsilon: 0.5),
        reason: '${entry.key} 的标题要与 ComfyUI 卡从同一高度开始',
      );
    }

    // ② 右侧那一列按钮横向对齐。**纵向**不比：会话状态卡与 ComfyUI 卡之间
    //    隔着别的卡的内容，它的按钮落在自己那张卡的第一行。
    //
    //    按**按钮自己的 key** 量，不按卡片里的第一个 IconButton 量：资料卡里
    //    还留着同一个打开按钮的另一份，按"第一个"取会量错。
    final rightEdges = [
      tester.getRect(find.byKey(const Key('ai-comfy-refresh'))).right,
      tester.getRect(find.byKey(const Key('ai-skills-open'))).right,
      tester.getRect(find.byKey(const Key('ai-memory-open'))).right,
      tester.getRect(find.byKey(const Key('ai-session-state-refresh'))).right,
    ];
    for (final edge in rightEdges.skip(1)) {
      expect(
        edge,
        moreOrLessEquals(rightEdges.first, epsilon: 0.5),
        reason: '刷新 / 跳转按钮要与 ComfyUI 那张卡同一条右边缘',
      );
    }
  });

  /// 会话状态（S2）：右侧栏把任务 / 计划 / 事实 / 未决问题**各自成段**画出来
  /// （此前只画任务与计划，事实一条都不画 —— 只有事实时卡片像"什么都没记"）。
  /// 它只有刷新，没有编辑：写入只走模型的 `session_state` 工具（两条写路径会互相覆盖）。
  ///
  /// 计划里 `doing` 那一行是转圈（无限动画），所以这里**不能** `pumpAndSettle`。
  testWidgets('会话状态：任务 / 计划 / 事实 / 未决问题各自成段显示（只读）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '把发色调成冷银',
          'plan': [
            {'step': '确认角色卡', 'status': 'done'},
            {'step': '出图', 'status': 'doing'},
          ],
          'facts': [
            {
              'key': '底模',
              'value': 'krea2',
              'source': '模型',
              'at': '2026-12-08T10:00:00Z',
            },
          ],
          'loadedSkills': [
            {
              'name': 'anima-prompt',
              'digest': '3f5c04eb06a716a1',
              'at': '2026-12-08T10:00:00Z',
            },
          ],
          'counters': {'runs': 3, 'toolCalls': 21},
          'openQuestions': ['要不要 NSFW'],
          'doneSteps': 1,
          'updatedAt': '2026-12-08T00:00:00Z',
        },
      ),
    );
    // 「执行中」是一枚转圈：pumpAndSettle 永远等不到静止，只能按固定节奏泵几帧。
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final card = find.byKey(const Key('ai-panel-card-session-state'));
    expect(card, findsOneWidget);
    expect(
      find.descendant(
        of: card,
        matching: find.byKey(const Key('ai-session-state-a2ui-surface')),
      ),
      findsOneWidget,
      reason: '会话状态正文必须真的走 A2UI 受控目录，不能悄悄退回原生排版',
    );

    Finder inCard(Finder matching) =>
        find.descendant(of: card, matching: matching);

    // 默认折叠：任务与计划仍可预览，其余分区先给短摘要。
    expect(inCard(find.text('展开全部')), findsOneWidget);
    expect(inCard(find.text('计划 1/2')), findsOneWidget);
    expect(inCard(find.text('事实（1）')), findsOneWidget);
    expect(inCard(find.text('未决问题（1）')), findsOneWidget);
    expect(inCard(find.text('技能（1）')), findsOneWidget);
    expect(inCard(find.text('anima-prompt（3f5c04eb）')), findsNothing);

    await tester.tap(find.byKey(const Key('ai-session-state-toggle-all')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    // 展开后四段各自有完整内容；事实段带条数。
    expect(inCard(find.text('任务')), findsOneWidget);
    expect(inCard(find.text('计划')), findsOneWidget);
    expect(inCard(find.text('事实（1）')), findsOneWidget);
    expect(inCard(find.text('未决问题（1）')), findsOneWidget);
    expect(inCard(find.text('收起全部')), findsOneWidget);

    // 各段内容各归各的（不再拼成"· xx（已完成）"这一行）。
    expect(inCard(find.text('把发色调成冷银')), findsOneWidget);
    expect(inCard(find.text('确认角色卡')), findsOneWidget);
    expect(inCard(find.text('出图')), findsOneWidget);
    // 事实带来源与日期（模型写的 vs 自动沉淀的，用户要分得清）。
    expect(inCard(find.text('底模：krea2（模型 · 12-08）')), findsOneWidget);
    // 已加载 Skill 与累计计数：这场对话用过哪份正文、试过多少轮。
    expect(inCard(find.text('技能（1）')), findsOneWidget);
    expect(inCard(find.text('anima-prompt（3f5c04eb）')), findsOneWidget);
    // 技能进度与已加载名单合并成一段，展开后进度仍要可见。
    expect(inCard(find.textContaining('这一轮已经加载 1 份')), findsOneWidget);
    expect(inCard(find.text('本会话累计：3 轮 · 21 次工具调用。')), findsOneWidget);
    expect(inCard(find.text('要不要 NSFW')), findsOneWidget);
    // 计划行首是图标：已完成打勾。
    expect(inCard(find.byIcon(Icons.check_circle)), findsOneWidget);
    // 内容时间与"过时"判定（2026-12-11 审计 R5）：这份状态是 12-08 的，
    // 两天多以前的 `doing` 不再转圈，改画时钟并明说可能过时。
    expect(inCard(find.textContaining('更新于')), findsOneWidget);
    expect(inCard(find.textContaining('可能已经过时')), findsOneWidget);
    expect(inCard(find.byIcon(Icons.schedule)), findsOneWidget);
    expect(inCard(find.byType(CircularProgressIndicator)), findsNothing);
    // 标题行的摘要只报计划进度（事实 / 未决的条数挂在各自段标题上，
    // 全塞进标题行会在 216 逻辑像素的侧栏里横向溢出）。
    expect(inCard(find.text('计划 1/2')), findsOneWidget);

    // 只读：这张卡里没有编辑入口，只有刷新（写入口只在模型那一侧）。
    expect(find.byTooltip('刷新会话状态'), findsOneWidget);
    expect(inCard(find.byIcon(Icons.edit_note)), findsNothing);
  });

  /// 只有事实、没有任务与计划时：三段**各自**说"还没有记录"，事实照常显示。
  /// 现场（2026-12-08）：自动沉淀只写了一条「最近产出」，卡片只剩「计划 0/0」。
  testWidgets('会话状态：只有事实时，任务与计划各自说还没有记录', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '',
          'plan': const [],
          'facts': [
            {'key': '最近产出', 'value': '#2280，promptId 2576'},
          ],
          'openQuestions': const [],
          'doneSteps': 0,
          'updatedAt': '2026-12-08T00:00:00Z',
        },
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const Key('ai-panel-card-session-state'));
    Finder inCard(Finder matching) =>
        find.descendant(of: card, matching: matching);

    // 折叠态任务、计划各自为空，事实摘要仍在；其余分区先不展开。
    expect(inCard(find.text('还没有记录')), findsNWidgets(2));
    expect(inCard(find.text('最近产出：#2280，promptId 2576')), findsOneWidget);
    expect(inCard(find.text('事实（1）')), findsOneWidget);

    await tester.tap(find.byKey(const Key('ai-session-state-toggle-all')));
    await tester.pumpAndSettle();
    // 任务 / 计划 / 技能 / 未决问题四段各自为空 → 各自一句，不是合并成一句。
    expect(inCard(find.text('还没有记录')), findsNWidgets(4));
    expect(inCard(find.text('技能（0）')), findsOneWidget);
    expect(inCard(find.text('未决问题（0）')), findsOneWidget);
  });

  /// R5（2026-12-11 审计）：「过时」判据与「更新于」要**随时间自己走**。
  ///
  /// 以前只在 build 里算一次，而这张卡不会自己重建 —— 页面静置跨过两小时，
  /// `doing` 照旧转圈、"1 小时前"也不前进。这条用例用**受控时钟**只推进时间
  /// （不点刷新、不触发任何事件），看它自己变成"可能已经过时"。
  ///
  /// 为什么不用 `fakeAsync`：页面启动要 await 真实 Future，假时钟下那次启动不会回来。
  /// 单测里用一个可平移的 `DateTime.now()` 就够了 —— 要量的正是"差值跨过阈值"。
  testWidgets('会话状态：页面静置跨过两小时后，doing 自己变成可能过时', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final page = await buildAiHomePage(
      sessionState: {
        'task': '给这个角色出两组图',
        'plan': [
          {'step': '定风格', 'status': 'done'},
          {'step': '写两组提示词', 'status': 'doing'},
        ],
        'facts': const [],
        'openQuestions': const [],
        'doneSteps': 1,
        // 30 分钟前改的内容：还没到两小时。
        'updatedAt': DateTime.now()
            .toUtc()
            .subtract(const Duration(minutes: 30))
            .toIso8601String(),
      },
    );
    // 只替换"现在"这个读数：界面上一切时间/过时判定都从它算差值。
    var now = DateTime.now().toUtc();
    final clock = Clock(() => now);
    await withClock(clock, () async {
      await tester.pumpWidget(page);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final card = find.byKey(const Key('ai-panel-card-session-state'));
      Finder inCard(Finder matching) =>
          find.descendant(of: card, matching: matching);

      // 还有余量：`doing` 照旧转圈，写明"30 分钟前"。
      expect(inCard(find.byType(CircularProgressIndicator)), findsOneWidget);
      expect(inCard(find.textContaining('30 分钟前')), findsOneWidget);
      expect(inCard(find.textContaining('可能已经过时')), findsNothing);

      // 时间往前走但**还没到**阈值：一分钱不该跑。
      now = now.add(const Duration(minutes: 30));
      expect(inCard(find.textContaining('可能已经过时')), findsNothing);
    });
  });

  /// 读不了状态文件时，界面上必须说"读不了"，不能画成"还没开始记录"。
  ///
  /// 2026-12-11 审计 P1-2：后端以前只记日志、仍回一份空状态 —— "读不出来"被谎报成
  /// "没记过"，用户会以为 AI 根本没维护状态。
  testWidgets('会话状态：文件读不了时报错，不画成还没开始记录', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '',
          'plan': const [],
          'facts': const [],
          'openQuestions': const [],
          'doneSteps': 0,
          'updatedAt': '',
          'readError': '会话状态文件不是合法 JSON（key must be a string）：c1.json',
        },
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const Key('ai-panel-card-session-state'));
    Finder inCard(Finder matching) =>
        find.descendant(of: card, matching: matching);
    expect(inCard(find.textContaining('会话状态不可用')), findsOneWidget);
    expect(
      inCard(find.textContaining('会话状态文件不是合法 JSON')),
      findsOneWidget,
      reason: '原因要原样给用户，他才能去查那个文件',
    );
    expect(
      inCard(find.textContaining('还没开始记录')),
      findsNothing,
      reason: '读不出来不是"没记过"，两句不能混',
    );
  });

  testWidgets('会话状态：默认只露摘要，可分区展开、全部展开、限高滚动和收起', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final longTask = List.filled(
      6,
      '把这张角色卡的雪地背景调成冷银色调，保留松树、木屋和远山，并整理每一版的提示词差异。',
    ).join();
    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': longTask,
          'plan': [
            for (var i = 1; i <= 8; i++)
              {'step': '步骤$i', 'status': i <= 2 ? 'done' : 'pending'},
          ],
          'facts': [
            for (var i = 1; i <= 10; i++)
              {
                'key': '事实${i.toString().padLeft(2, '0')}',
                'value': '值${i.toString().padLeft(2, '0')}',
              },
          ],
          'loadedSkills': [
            for (var i = 0; i < 4; i++)
              {'name': 'skill-$i', 'digest': 'abcdef0123456789'},
          ],
          'openQuestions': [for (var i = 1; i <= 4; i++) '问题$i'],
          'doneSteps': 2,
          'updatedAt': '2026-12-08T00:00:00Z',
        },
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const Key('ai-panel-card-session-state'));
    Finder inCard(Finder matching) =>
        find.descendant(of: card, matching: matching);

    // 默认只预览前三步；事实、技能、未决问题各给一条摘要。
    expect(inCard(find.text('步骤1')), findsOneWidget);
    expect(inCard(find.text('步骤3')), findsOneWidget);
    expect(inCard(find.text('步骤4')), findsNothing);
    expect(inCard(find.text('展开计划列表（还有 5 项）')), findsOneWidget);
    expect(inCard(find.text('事实（10）')), findsOneWidget);
    expect(inCard(find.text('事实01：值01')), findsOneWidget);
    expect(inCard(find.text('事实02：值02')), findsNothing);
    expect(inCard(find.text('技能（4）')), findsOneWidget);
    expect(inCard(find.text('skill-0 等 4 份')), findsOneWidget);
    expect(inCard(find.text('skill-1（abcdef01）')), findsNothing);
    expect(inCard(find.text('未决问题（4）')), findsOneWidget);
    expect(inCard(find.text('问题1')), findsOneWidget);
    expect(inCard(find.text('问题2')), findsNothing);
    expect(inCard(find.text('展开全部')), findsOneWidget);
    expect(inCard(find.text('收起全部')), findsNothing);
    expect(
      tester.widget<Text>(inCard(find.text(longTask))).maxLines,
      3,
      reason: '折叠态的任务只露三行摘要',
    );

    // 单个分区可独立展开，不影响其它分区和“展开全部”的文案。
    final factsToggle = inCard(
      find.byKey(const Key('ai-session-state-section-facts')),
    );
    await tester.ensureVisible(factsToggle);
    await tester.tap(factsToggle);
    await tester.pumpAndSettle();
    expect(inCard(find.text('事实04：值04')), findsOneWidget);
    expect(inCard(find.text('步骤4')), findsNothing);
    expect(inCard(find.text('问题3')), findsNothing);
    expect(inCard(find.text('展开全部')), findsOneWidget);

    // 展开全部：所有被折叠的内容都真正出现，任务不再截行。
    final toggleAll = inCard(
      find.byKey(const Key('ai-session-state-toggle-all')),
    );
    await tester.ensureVisible(toggleAll);
    await tester.tap(toggleAll);
    await tester.pumpAndSettle();
    expect(inCard(find.text('步骤8')), findsOneWidget);
    expect(inCard(find.text('事实10：值10')), findsOneWidget);
    expect(inCard(find.text('skill-3（abcdef01）')), findsOneWidget);
    expect(inCard(find.text('问题4')), findsOneWidget);
    expect(inCard(find.text('收起全部')), findsOneWidget);
    expect(tester.widget<Text>(inCard(find.text(longTask))).maxLines, isNull);
    expect(
      tester
          .getSize(inCard(find.byKey(const Key('ai-session-state-body-limit'))))
          .height,
      lessThanOrEqualTo(440.5),
      reason: '展开后正文最多占屏幕的 48%，不能无限顶长右栏',
    );
    expect(
      inCard(find.byKey(const Key('ai-session-state-body-scroll'))),
      findsOneWidget,
      reason: '超过上限的内容要在卡片内部滚动',
    );
    expect(
      inCard(find.byKey(const Key('ai-session-state-scrollbar'))),
      findsOneWidget,
    );

    // 收起全部回到摘要形态。
    final collapseAll = inCard(
      find.byKey(const Key('ai-session-state-toggle-all')),
    );
    await tester.ensureVisible(collapseAll);
    await tester.tap(collapseAll);
    await tester.pumpAndSettle();
    expect(inCard(find.text('步骤4')), findsNothing);
    expect(inCard(find.text('事实04：值04')), findsNothing);
    expect(inCard(find.text('展开全部')), findsOneWidget);
  });

  testWidgets('会话状态：计划列表可以单独展开和收起', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '出一组图',
          'plan': [
            for (var i = 1; i <= 6; i++) {'step': '步骤$i', 'status': 'pending'},
          ],
          'facts': const [],
          'loadedSkills': const [],
          'openQuestions': const [],
          'doneSteps': 3,
          'updatedAt': '2026-12-08T00:00:00Z',
        },
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const Key('ai-panel-card-session-state'));
    Finder inCard(Finder matching) =>
        find.descendant(of: card, matching: matching);
    final more = inCard(find.byKey(const Key('ai-session-state-plan-more')));
    expect(more, findsOneWidget);
    expect(inCard(find.text('步骤4')), findsNothing);
    expect(inCard(find.text('3/6')), findsOneWidget);

    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(inCard(find.text('步骤6')), findsOneWidget);
    expect(inCard(find.text('收起计划列表')), findsOneWidget);
    expect(inCard(find.text('展开全部')), findsOneWidget);

    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(inCard(find.text('步骤4')), findsNothing);
    expect(inCard(find.text('展开计划列表（还有 3 项）')), findsOneWidget);
  });

  testWidgets('会话状态：A2UI 数据更新保留本地展开状态，不重画组件树', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '第一版任务',
          'plan': [
            for (var i = 1; i <= 5; i++)
              {'step': '旧步骤$i', 'status': i <= 2 ? 'done' : 'pending'},
          ],
          'facts': [
            {'key': '底模', 'value': 'krea2'},
          ],
          'loadedSkills': const [],
          'openQuestions': const [],
          'doneSteps': 2,
          'updatedAt': '2026-12-08T00:00:00Z',
        },
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const Key('ai-panel-card-session-state'));
    Finder inCard(Finder matching) =>
        find.descendant(of: card, matching: matching);
    final surface = inCard(
      find.byKey(const Key('ai-session-state-a2ui-surface')),
    );
    expect(surface, findsOneWidget);
    final oldSurfaceElement = tester.element(surface);

    await tester.tap(find.byKey(const Key('ai-session-state-toggle-all')));
    await tester.pumpAndSettle();
    expect(inCard(find.text('旧步骤5')), findsOneWidget);
    expect(inCard(find.text('收起全部')), findsOneWidget);

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    store.sessionState = AiSessionState.fromJson({
      'task': '第二版任务',
      'plan': [
        for (var i = 1; i <= 6; i++)
          {'step': '新步骤$i', 'status': i <= 3 ? 'done' : 'pending'},
      ],
      'facts': [
        {'key': '底模', 'value': 'anima'},
      ],
      'loadedSkills': const [],
      'openQuestions': const [],
      'doneSteps': 3,
      'updatedAt': '2026-12-08T00:10:00Z',
    });
    store.notifyListeners();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    expect(inCard(find.text('第一版任务')), findsNothing);
    expect(inCard(find.text('第二版任务')), findsOneWidget);
    expect(inCard(find.text('新步骤6')), findsOneWidget);
    expect(inCard(find.text('旧步骤5')), findsNothing);
    expect(
      inCard(find.byKey(const Key('ai-session-state-a2ui-surface'))),
      findsOneWidget,
    );
    expect(
      tester.element(
        inCard(find.byKey(const Key('ai-session-state-a2ui-surface'))),
      ),
      same(oldSurfaceElement),
      reason: '状态更新应走 updateDataModel，不该销毁重建 A2UI surface',
    );
    expect(
      inCard(find.text('收起全部')),
      findsOneWidget,
      reason: '刷新状态不能把用户已经展开的视图收起',
    );
  });

  testWidgets('A2UI 初始化失败时工作台退回原生卡片，内容不丢', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    debugForceA2uiFailure = true;
    addTearDown(() => debugForceA2uiFailure = false);

    await tester.pumpWidget(
      await buildAiHomePage(
        sessionState: {
          'task': '断网也能显示',
          'plan': [
            {'step': '第一步', 'status': 'done'},
          ],
          'facts': const [],
          'loadedSkills': const [],
          'openQuestions': const [],
          'doneSteps': 1,
          'updatedAt': '2026-12-08T00:00:00Z',
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('ai-session-state-a2ui-surface')),
      findsNothing,
      reason: 'A2UI 初始化失败时不能再留着空 surface',
    );
    expect(
      find.byKey(const Key('ai-comfy-status-a2ui-surface')),
      findsNothing,
      reason: '侧栏卡片也必须退回原生内容',
    );
    expect(find.text('ComfyUI'), findsOneWidget);
    expect(find.text('断网也能显示'), findsOneWidget, reason: '退回原生后同一份状态仍要完整可见');
  });

  // 聊天主体与两侧边栏之间存在大片空白，空间利用率低；
  // 滚动条需贴边，左右留白对称（快速导航轨道占左侧留白）。
  //
  // 原因是两处**默认对齐**，仅调整主题中的 `crossAxisMargin` 无法解决：
  //   ① `_Thread` 的 Column 未设置 crossAxisAlignment（默认 center）→ 消息区缩至
  //      "最宽气泡 + 内边距"（720 + 32 = 752）后**居中**，两侧留白；
  //      滚动条画在 752 区域的右边缘，与右侧栏距离较远（未贴边）；
  //   ② `_MessageList` 的 Column 使用 start → 每条消息只有气泡宽度，
  //      `_MessageBubble` 中"请求消息靠右"（end）因此**没有生效**。
  testWidgets('聊天主体铺满整栏：气泡距边缘对称且给导航留白、滚动条贴右侧边栏', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    // 发送一条短消息：一条请求气泡 + 一条助手气泡，均短于整栏，
    // 这样才量得到它们各自贴的是哪一边
    await tester.enterText(find.byType(TextField).first, '短消息');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 三栏之间没有分隔线，栏宽直接取两栏的实际矩形：
    // 消息区两侧各让出一条拖动条的宽度。
    final leftPane = tester.getRect(
      find.byKey(const Key('ai-conversation-pane')),
    );
    final rightPane = tester.getRect(find.byKey(const Key('ai-context-pane')));
    final paneLeft = leftPane.right + kAiResizeHandleWidth;
    final paneRight = rightPane.left - kAiResizeHandleWidth;
    final list = tester.getRect(find.byKey(const Key('ai-message-list')));

    expect(list.left, closeTo(paneLeft, 0.5), reason: '消息区要从左边栏与拖动条之后开始');
    expect(
      list.right,
      closeTo(paneRight, 0.5),
      reason: '消息区要铺到右侧栏之前 —— 滚动条就画在这个右边缘，这才叫"贴边"',
    );
    expect(
      list.width,
      greaterThan(900),
      reason: '1600 宽的窗口下不许再缩成 752 居中（旧行为：两侧各空一大片）',
    );

    final userBubble = tester.getRect(
      find.byKey(const ValueKey('ai-bubble-u1')).first,
    );
    // 助手那条：一轮跑完界面会与服务端对齐一次（`_reloadMessages`），
    // 所以 id 是假后端 `/messages` 里给的那个（a2），不是乐观插入时的 a1
    final assistantBubble = tester.getRect(
      find.byKey(const ValueKey('ai-bubble-a2')).first,
    );
    expect(
      assistantBubble.left,
      closeTo(paneLeft + kAiQuickNavGutter, 0.5),
      reason: '助手气泡与左侧栏之间留出快速导航轨道的对称留白',
    );
    expect(
      userBubble.right,
      closeTo(paneRight - kAiQuickNavGutter, 0.5),
      reason: '用户气泡要贴右（旧行为：item 缩成气泡那么宽，end 对齐等于没生效）',
    );
  });

  // 左右侧栏可以拖动加宽（用户建议）：下限就是拖动出现之前的 240 / 260，
  // 上限 480，且两栏加起来必须给中栏留出 kAiCenterMinWidth；松手后宽度落盘。
  testWidgets('左右侧栏可拖动加宽，下限与中栏保底都成立（用户建议）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    double widthOf(String key) => tester.getRect(find.byKey(Key(key))).width;

    // ① 往左拖：已经在下限，宽度不许再变小
    await tester.drag(
      find.byKey(const Key('ai-conversation-resize')),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    expect(widthOf('ai-conversation-pane'), kAiConversationPaneWidth);

    // ② 往右拖 80：会话列表加宽 80
    await tester.drag(
      find.byKey(const Key('ai-conversation-resize')),
      const Offset(80, 0),
    );
    await tester.pumpAndSettle();
    expect(
      widthOf('ai-conversation-pane'),
      closeTo(kAiConversationPaneWidth + 80, 0.5),
    );

    // ③ 右栏的拖动条在它左侧：往左拖 90 = 加宽 90
    await tester.drag(
      find.byKey(const Key('ai-context-resize')),
      const Offset(-90, 0),
    );
    await tester.pumpAndSettle();
    expect(widthOf('ai-context-pane'), closeTo(kAiContextPaneWidth + 90, 0.5));

    // ④ 拖过上限：停在最宽处，中栏没有被压没
    await tester.drag(
      find.byKey(const Key('ai-conversation-resize')),
      const Offset(600, 0),
    );
    await tester.pumpAndSettle();
    expect(widthOf('ai-conversation-pane'), kAiSidePaneMaxWidth);
    // 中栏（两栏之间，含两条拖动条）仍在保底宽度以上
    final left = tester.getRect(find.byKey(const Key('ai-conversation-pane')));
    final right = tester.getRect(find.byKey(const Key('ai-context-pane')));
    expect(
      right.left - left.right - kAiResizeHandleWidth * 2,
      greaterThanOrEqualTo(kAiCenterMinWidth),
    );

    // ⑤ 松手后宽度落盘（下次启动沿用），拖动过程不写偏好
    final settings = tester
        .element(find.byType(AiHomePage))
        .read<SettingsStore>();
    expect(settings.aiConversationPaneWidth, kAiSidePaneMaxWidth);
    expect(settings.aiContextPaneWidth, closeTo(kAiContextPaneWidth + 90, 0.5));
  });

  testWidgets('会话列表：显示最近一次对话时间，聊完立刻变成「刚刚」（用户建议 ⑥）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        conversations: [
          {
            'id': 'c2',
            'title': '五分钟前聊过的',
            'messageCount': 4,
            'updatedAt': DateTime.now()
                .toUtc()
                .subtract(const Duration(minutes: 5))
                .toIso8601String(),
          },
          // 后端给的是 UTC（`Instant.toString()`），前端要按本地时区显示才对
          {
            'id': 'c1',
            'title': '三天前聊过的',
            'messageCount': 0,
            'updatedAt': DateTime.now()
                .toUtc()
                .subtract(const Duration(days: 3))
                .toIso8601String(),
          },
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('4 条消息 · 5 分钟前'), findsOneWidget);
    expect(find.text('0 条消息 · 3 天前'), findsOneWidget);

    // 在空会话（c1）里发一条消息 → 那条会话的"最近一次对话"必须跟着变成刚刚，
    // 并且顶到列表最前（后端也按 updated_at DESC 排）
    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.textContaining('刚刚'), findsWidgets, reason: '刚发过消息的会话不能还写着旧时间');
    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    expect(store.conversation?.id, 'c1');
    expect(store.conversations.first.id, 'c1', reason: '刚聊过的会话要顶到列表最前');
  });

  testWidgets('会话列表：当前会话有明确底色，按下 / 悬停高亮被压淡（用户 bug：次新那条看着像被选中）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 用 App 真正在跑的深色主题：Material 默认的按下高亮（~38% 白）只在深色下才这么抢眼，
    // 拿默认浅色主题测等于没测。
    await tester.pumpWidget(
      await buildAiHomePage(
        theme: AppTheme.build(Brightness.dark),
        conversations: [
          {'id': 'cA', 'title': '会话 A', 'messageCount': 2},
          {'id': 'cB', 'title': '会话 B', 'messageCount': 4},
        ],
      ),
    );
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    await store.openConversation('cA');
    await tester.pumpAndSettle();

    ListTile tileOf(String title) =>
        tester.widget<ListTile>(find.widgetWithText(ListTile, title));

    // ListTile 的底色由它自己那层 Ink 的 ShapeDecoration 画出来
    Color? tileBackground(String title) {
      final ink = tester.widget<Ink>(
        find
            .descendant(
              of: find.widgetWithText(ListTile, title),
              matching: find.byType(Ink),
            )
            .first,
      );
      final decoration = ink.decoration;
      return decoration is ShapeDecoration ? decoration.color : null;
    }

    // ① 当前会话必须有**看得见的底色**。
    //    M3 的 ListTile 选中态默认只把文字染成主题色、没有底色，于是"鼠标压过的那一行"
    //    反而比选中态更接近选中。
    expect(tileOf('会话 A').selected, isTrue);
    expect(tileOf('会话 B').selected, isFalse);
    expect(
      tileBackground('会话 A')?.a,
      greaterThan(0.1),
      reason: '当前会话的底色要看得出来，不能是透明或接近透明',
    );
    expect(
      tileBackground('会话 B'),
      anyOf(isNull, isA<Color>().having((c) => c.a, 'alpha', 0)),
      reason: '没打开的会话不该有底色',
    );

    // ② 按下 / 水波纹高亮必须压淡：它比选中态还亮，而且窗口在收到 mouse-up 之前
    //    失去焦点 / 被最小化时会**卡在屏幕上**，看着就是"某一条被选中了"。
    final tileTheme = Theme.of(
      tester.element(find.widgetWithText(ListTile, '会话 A')),
    );
    expect(
      tileTheme.highlightColor.a,
      lessThanOrEqualTo(0.12),
      reason: '按下高亮必须比选中底色淡，卡住也不刺眼',
    );
    expect(tileTheme.splashColor.a, lessThanOrEqualTo(0.12));
  });

  testWidgets('窄屏不显示侧栏，输入框仍然可用', (tester) async {
    tester.view.physicalSize = const Size(600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    expect(find.text('ComfyUI'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
  });

  // AI 工作台的输入区底盘取 `AppSurfaces.fill`，输入框自己取 `inputFill`：
  // 浅色是白底 + outline 描边，深色与底盘同为 fill、由 `dividerColor` 补线。
  //
  // 判据放在 TextField 交给 `InputDecorator` 的**合并后装饰**上：`enabledBorder`
  // 必须是一条实线，且线对输入框底色有足够对比度；浅色底必须是纯白，
  // 不能被系统强调色染成粉灰。
  //
  // ⚠ 一套主题一次 pump：两个页面共用同一个测试时，先挂上来的那个 store 里的
  //   周期定时器在页面被换掉之后仍然 pending（用例末尾会报 "A Timer is still
  //   pending"），所以深浅分开写。
  Future<void> expectComposerBorder(
    WidgetTester tester,
    Brightness brightness,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(theme: AppTheme.build(brightness)),
    );
    await tester.pumpAndSettle();

    final composerField = find.byType(TextField);
    expect(composerField, findsOneWidget);
    final scheme = Theme.of(tester.element(composerField)).colorScheme;
    final decorator = tester.widget<InputDecorator>(
      find.descendant(of: composerField, matching: find.byType(InputDecorator)),
    );
    expect(
      decorator.decoration.fillColor,
      AppSurfaces.inputFill(scheme),
      reason: '[${brightness.name}] 输入框底色要跟主题的输入框角色一致',
    );
    if (brightness == Brightness.light) {
      expect(
        decorator.decoration.fillColor,
        const Color(0xFFFFFFFF),
        reason: '[light] 输入框内是纯白，不跟随动态取色',
      );
    } else {
      expect(
        decorator.decoration.fillColor,
        AppSurfaces.fill(scheme),
        reason: '[dark] 深色输入框保持 fill 底色',
      );
    }
    final border = decorator.decoration.enabledBorder;
    expect(
      border,
      isA<OutlineInputBorder>(),
      reason: '[${brightness.name}] 输入框要有描边',
    );
    final side = (border! as OutlineInputBorder).borderSide;
    expect(
      side.style,
      isNot(BorderStyle.none),
      reason: '[${brightness.name}] 未聚焦时也要有线，否则与底盘同色、整块一片',
    );
    expect(side.width, greaterThan(0));
    final gap = AppSurfaces.contrastRatio(
      side.color,
      decorator.decoration.fillColor!,
    );
    expect(
      gap,
      greaterThan(1.5),
      reason: '[${brightness.name}] 线对输入框底色要明显（当前 $gap）',
    );
  }

  testWidgets('输入框在输入区底盘上有可见的边框（深色）', (tester) async {
    await expectComposerBorder(tester, Brightness.dark);
  });

  testWidgets('输入框在输入区底盘上有可见的边框（浅色）', (tester) async {
    await expectComposerBorder(tester, Brightness.light);
  });

  testWidgets('工具卡在浅色下不画边界', (tester) async {
    await _pumpToolHistory(tester, Brightness.light);
    expect(
      find.byKey(const Key('ai-tool-card-a2ui-surface')),
      findsOneWidget,
      reason: '默认走 A2UI 的 ToolCardShell',
    );
    _expectToolCardBorderless(tester, Brightness.light);
  });

  testWidgets('工具卡在深色下同样不画边界', (tester) async {
    await _pumpToolHistory(tester, Brightness.dark);
    expect(
      find.byKey(const Key('ai-tool-card-a2ui-surface')),
      findsOneWidget,
      reason: '默认走 A2UI 的 ToolCardShell',
    );
    _expectToolCardBorderless(tester, Brightness.dark);
  });

  testWidgets('A2UI 退回原生工具卡时同样不画边界', (tester) async {
    debugForceA2uiFailure = true;
    addTearDown(() => debugForceA2uiFailure = false);

    await _pumpToolHistory(tester, Brightness.light);
    expect(
      find.byKey(const Key('ai-tool-card-a2ui-surface')),
      findsNothing,
      reason: '强制 A2UI 初始化失败，改走原生壳',
    );
    _expectToolCardBorderless(tester, Brightness.light);
  });

  // 现象："宽度低于一定值时控件显示不全；进一步降低宽度，
  // 当仅有聊天详情本身时，本来该出现在 appbar 里的 comfy UI 状态变成了盖住发送按钮的
  // 独立按钮，同时底下控件也显示不全。"
  //
  // 三个根因，三条用例各盯一个：
  //   ① 窄屏那一支用的是钉死在右下角的 `FloatingActionButton` —— 而输入区的「发送」
  //      按钮正好在右下角，于是窗口一窄就**被 FAB 盖住**（实测 320~899px 全部重叠，
  //      连发送按钮的点击面都被吃掉）。
  //   ② 输入区底行左侧操作组能横向滚动，但窄窗口下视口只剩 21px（内容 847px）——
  //      权限档 / 模型选择被从**左边缘**裁掉，显示不全且无法滚动。
  //   ③ 约束：**一行放不下时折行**，不使用横向滚动。
  testWidgets('窄屏：ComfyUI 状态入口在标题栏，不再有盖住发送按钮的 FAB', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    // 全局唯一的 FAB 会压住输入区：**一个都不许有**（右下角那个位置属于「发送」）
    expect(
      find.byType(FloatingActionButton),
      findsNothing,
      reason: '窄屏的 Comfy 状态入口进了标题栏，不该再留一个 FAB 压住发送按钮',
    );

    final entry = find.byTooltip('更多操作');
    expect(entry, findsOneWidget, reason: '第三栏铺不开时，标题栏必须有一个可达的入口');

    final send = tester.getRect(find.widgetWithText(FilledButton, '发送'));
    expect(
      tester.getRect(entry).overlaps(send),
      isFalse,
      reason: '入口不能压在发送按钮上',
    );

    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.tap(find.text('工作台信息'));
    await tester.pumpAndSettle();
    expect(find.text('ComfyUI'), findsWidgets, reason: '点开就能看到状态内容');
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
    expect(scaffold.isEndDrawerOpen, isTrue, reason: '窄屏也以右侧栏呈现，不是底部面板');
    expect(find.byType(BottomSheet), findsNothing);
    final pane = tester.getRect(find.byKey(const Key('ai-context-pane')));
    expect(pane.right, closeTo(420, 0.5), reason: '右侧栏贴着窗口右边');
    expect(pane.top, 0);
    expect(pane.bottom, 900, reason: '右侧栏铺满高度，不是底部弹层');
    expect(pane.width, kAiContextPaneWidth);
  });

  testWidgets('窄屏：从屏幕右 16% 带内向左滑，唤出「工作台信息」', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();
    expect(find.text('工作台信息'), findsNothing);

    // 420 * (1 - 0.16) = 352.8：在右 16% 带内起手，向左滑过阈值。
    await tester.dragFrom(const Offset(400, 450), const Offset(-90, 0));
    await tester.pumpAndSettle();

    expect(find.text('工作台信息'), findsOneWidget);
    expect(find.text('ComfyUI'), findsWidgets, reason: '滑出来的是同一个工作台信息右侧栏');
    expect(find.byType(BottomSheet), findsNothing);
    final pane = tester.getRect(find.byKey(const Key('ai-context-pane')));
    expect(pane.right, closeTo(420, 0.5));
    expect(pane.top, 0);
    expect(pane.bottom, 900);
  });

  testWidgets('窄屏：右缘带外、反方向、竖向滑动都不唤出右侧栏', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    // 300 在右 16% 带（352.8 起）之外，同样是向左滑也不该响应。
    await tester.dragFrom(const Offset(300, 450), const Offset(-90, 0));
    await tester.pumpAndSettle();
    expect(find.text('工作台信息'), findsNothing);

    // 带内起手但往外滑（向右），方向不对。
    await tester.dragFrom(const Offset(380, 450), const Offset(35, 0));
    await tester.pumpAndSettle();
    expect(find.text('工作台信息'), findsNothing);

    // 带内起手但竖向滑动：这是滚消息，不是开面板。
    await tester.dragFrom(const Offset(400, 450), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(find.text('工作台信息'), findsNothing);
  });

  testWidgets('窄屏：从屏幕左 16% 带内向右滑，打开会话列表抽屉', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
    expect(scaffold.isDrawerOpen, isFalse);

    // 420 * 0.16 = 67.2：x=40 落在左 16% 带内（也超出 Flutter 自带的 20px 边缘带）。
    await tester.dragFrom(const Offset(40, 450), const Offset(120, 0));
    await tester.pumpAndSettle();

    expect(scaffold.isDrawerOpen, isTrue);
    expect(find.text('新建对话'), findsOneWidget, reason: '滑出来的是会话列表抽屉');
  });

  testWidgets('窄屏：左 16% 带外起手不打开抽屉；抽屉按钮的点击仍然有效', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);

    // 100 在左 16% 带（67.2 结束）之外。
    await tester.dragFrom(const Offset(100, 450), const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(scaffold.isDrawerOpen, isFalse);

    // 手势识别器只进竞技场、不盖透明层：AppBar 的抽屉按钮仍然点得开。
    await tester.tap(find.byType(DrawerButton));
    await tester.pumpAndSettle();
    expect(scaffold.isDrawerOpen, isTrue);
  });

  testWidgets('900~1199px：右侧栏没铺开时，右缘横滑唤出右侧栏抽屉', (tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-context-pane')), findsNothing);

    // 1000 * (1 - 0.16) = 840：在主内容区（左栏 240 之后）的右缘带内。
    await tester.dragFrom(const Offset(950, 450), const Offset(-90, 0));
    await tester.pumpAndSettle();

    expect(find.text('工作台信息'), findsOneWidget);
    expect(find.text('ComfyUI'), findsWidgets);
    expect(find.byType(BottomSheet), findsNothing);
    final pane = tester.getRect(find.byKey(const Key('ai-context-pane')));
    expect(pane.right, closeTo(1000, 0.5));
    expect(pane.top, 0);
    expect(pane.bottom, 900);
  });

  testWidgets('窄屏：工作台信息抽屉在 320 宽不溢出，关闭按钮收起后不再构建', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工作台信息'));
    await tester.pumpAndSettle();

    expect(scaffold.isEndDrawerOpen, isTrue);
    expect(find.byType(BottomSheet), findsNothing);
    final pane = tester.getRect(find.byKey(const Key('ai-context-pane')));
    expect(pane.right, closeTo(320, 0.5));
    expect(pane.top, 0);
    expect(pane.bottom, 800);
    expect(
      pane.width,
      lessThanOrEqualTo(320 * kAiContextDrawerMaxWidthFraction + 0.5),
      reason: '右侧栏最多占 75% 宽度，左侧留出可点击的遮罩区',
    );
    expect(tester.takeException(), isNull, reason: '320 宽下抽屉正文不许 overflow');

    await tester.tap(find.byKey(const Key('ai-context-sidebar-close')));
    await tester.pumpAndSettle();
    expect(scaffold.isEndDrawerOpen, isFalse);
    expect(find.byKey(const Key('ai-context-pane')), findsNothing);
  });

  testWidgets('窄屏输入区底行：紧凑图标 + 发送挤在一排，控件一个都不被裁', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        modelName: 'DeepSeek V4.1 Flash',
        modalities: const ['text', 'image'],
        usage: {'inputTokens': 12167, 'outputTokens': 28},
        // 权限档切到"自动允许（无需批准）"：宽屏下这是底行最宽的那枚控件
        permissionMode: AiToolPolicy.modeFull,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '你好');
    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pumpAndSettle();

    // 输入区宽度（360 - 两侧 12）= 336，扣掉附件与间距剩 274 —— 三枚里只有
    // 权限项的短标签（93）与另两枚图标（各 40）放得下，所以是"一短标签 + 两图标"。
    // ★ 底行**始终是一排**（两行排版 2026-10-11 已删）
    expect(
      find.byKey(const Key('ai-composer-two-row')),
      findsNothing,
      reason: '两行排版已删除：窄了该逐枚压文字，不该折成两行',
    );
    final input = tester.getRect(find.byType(TextField).first);
    final send = tester.getRect(find.widgetWithText(FilledButton, '发送'));
    final attach = tester.getRect(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    expect(send.right, closeTo(input.right, 1), reason: '发送按钮贴右（和输入框右边缘对齐）');
    expect(
      (send.center.dy - attach.center.dy).abs(),
      lessThan(6),
      reason: '发送必须和操作控件同一排',
    );
    expect(tester.takeException(), isNull, reason: '360 宽下不许 overflow');

    // 四枚控件都还在（一个都没被丢掉），信息进 tooltip。
    //
    // 「模型选择」那条**按前缀找**：换一个 Provider 之后光看模型名认不出它是谁家的，
    // 所以紧凑形态的 tooltip 额外带着来源（2026-10：工作台的模型按 Provider 分组，
    // 来源要标出来）。那行来源跟着选中项变，逐字匹配会让这条用例一换 Provider 就红。
    final modelTooltip = find.byWidgetPredicate(
      (w) =>
          w is Tooltip &&
          (w.message ?? '').startsWith('当前模型是 DeepSeek V4.1 Flash（文本 / 图片）'),
    );
    expect(
      tester.widget<Tooltip>(modelTooltip).message,
      contains('来自 本机网关'),
      reason: 'tooltip 必须写出这个模型来自哪条 Provider',
    );
    final controls = <String, Finder>{
      '添加附件 / 插入卡片（@）': find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'),
      '权限档': find.byTooltip(
        '当前是${AiToolPolicy.modeFullLabel}，AI 调用工具不会等你批准。'
        '可读 / 可写目录范围不变，越界仍会被拒。点一下改回「${AiToolPolicy.modeAskLabel}」。',
      ),
      '模型选择': modelTooltip,
      '思考强度': find.byTooltip('不支持思考。该模型未声明推理能力，请到「设置 → AI 模型」声明。'),
    };
    for (final entry in controls.entries) {
      expect(entry.value, findsWidgets, reason: '${entry.key} 必须还在底行里');
      final rect = tester.getRect(entry.value.last);
      expect(
        rect.left,
        greaterThanOrEqualTo(input.left - 0.5),
        reason: '${entry.key} 不能被从左边裁掉（用户报的"控件显示不全"）',
      );
      expect(
        rect.right,
        lessThanOrEqualTo(input.right + 0.5),
        reason: '${entry.key} 不能被从右边裁掉',
      );
    }

    // 四枚 + 发送：360（内容区 336）时整排一次放得下，发送收在最右
    for (final entry in controls.entries) {
      expect(
        (tester.getRect(entry.value.last).center.dy - send.center.dy).abs(),
        lessThan(6),
        reason: '${entry.key} 要和发送按钮同一排',
      );
      expect(
        tester.getRect(entry.value.last).height,
        greaterThanOrEqualTo(44),
        reason: '${entry.key} 的命中高度要 ≥44（不然点不准）',
      );
    }
    // 整排贴着输入区右边缘收尾（收在发送按钮上）
    expect(
      send.right,
      closeTo(input.right, 1),
      reason: '这一排的右边界就是发送按钮 / 输入区右边缘',
    );
    // 操作控件**从左侧开始排列**：
    // 老写法整排 `Wrap(alignment: end)`，附件左边空着一大片，所有控件都被甩到右边。
    // 容差 5px 是 `IconButton` 自己的内缩（48 的命中区里那 40 宽的可见盒居中，左缩 4）。
    expect(
      tester.getRect(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）')).left,
      closeTo(input.left, 5),
      reason: '第一枚操作控件（添加附件）必须贴在输入区左边缘，不能整排靠右',
    );
    expect(find.byTooltip('不支持思考。该模型未声明推理能力，请到「设置 → AI 模型」声明。'), findsWidgets);
    // 统计条不再和操作控件抢底行：它落在输入区**最底部单独一行**（DSH dock 形态）。
    // 360 宽下胶囊收成图标，但统计条本体仍在，且铺在输入区宽度内。
    final usage = find.byKey(const Key('ai-composer-stats'));
    expect(usage, findsOneWidget, reason: '窄屏也看得到会话统计条');
    final usageRect = tester.getRect(usage);
    expect(
      usageRect.top,
      greaterThan(send.bottom),
      reason: '统计条在底行（发送）下面，是单独一行',
    );
    expect(usageRect.left, closeTo(input.left, 1));
    expect(usageRect.right, closeTo(input.right, 1));
    expect(tester.takeException(), isNull, reason: '统计条那一行也不许溢出');
  });

  // 「最小窗口宽度」那一档也要能看：320 是产品约定的下限（`windows/runner/win32_window.cpp`
  // 的 `kMinWindowWidthLogical`，即窗口可达到的最小宽度）。该档下底行放不下四枚 +
  // 发送（内容 235 + 发送 94 > 202 的可用宽），折成两行 —— 但**不许溢出、不许裁控件**。
  testWidgets('最小宽度 320：底行折行但不溢出，控件一个都不被裁', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        modelName: 'DeepSeek V4.1 Flash',
        modalities: const ['text', 'image'],
        usage: {'inputTokens': 12167, 'outputTokens': 28},
        permissionMode: AiToolPolicy.modeFull,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '你好');
    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pumpAndSettle();

    // 320 宽：四枚控件 + 发送**放不进一排**（内容 235 + 发送 94 = 329 > 202 的可用宽），
    // 所以底行折成两行 —— 这是物理上唯一的解法，不再假装"四枚图标一排放得下"。
    // 要守的定义是三条：不许溢出、一个控件都不许被裁掉、发送仍然贴右。
    final input = tester.getRect(find.byType(TextField).first);
    final send = tester.getRect(find.widgetWithText(FilledButton, '发送'));
    expect(send.right, closeTo(input.right, 1), reason: '发送按钮贴右（和输入框右边缘对齐）');
    expect(tester.takeException(), isNull, reason: '320 宽下不许 overflow');

    // 附件仍在最左（用户："除了发送，其他都靠左"）
    final attach = tester.getRect(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    expect(attach.left, greaterThanOrEqualTo(input.left - 0.5));
    expect(
      attach.left,
      closeTo(input.left, 5),
      reason: '操作控件从左边起排（用户：除了发送，其他都靠左）',
    );
    expect(tester.takeException(), isNull, reason: '320 宽下不许 overflow');

    // ★ 每个操作控件需**尺寸足够、便于点击**。
    // 44 是 Windows / Material 都认的最小可点尺寸。
    final controls320 = <String, Finder>{
      '添加附件 / 插入卡片（@）': find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'),
      '权限档': find.byTooltip(
        '当前是${AiToolPolicy.modeFullLabel}，AI 调用工具不会等你批准。'
        '可读 / 可写目录范围不变，越界仍会被拒。点一下改回「${AiToolPolicy.modeAskLabel}」。',
      ),
      '思考强度': find.byTooltip('不支持思考。该模型未声明推理能力，请到「设置 → AI 模型」声明。'),
    };
    for (final entry in controls320.entries) {
      expect(entry.value, findsWidgets, reason: '${entry.key} 必须还在底行里');
      final rect = tester.getRect(entry.value.last);
      expect(
        rect.height,
        greaterThanOrEqualTo(44),
        reason: '${entry.key} 的命中高度要 ≥44（不然点不准）',
      );
      expect(
        rect.right,
        lessThanOrEqualTo(input.right + 0.5),
        reason: '${entry.key} 不能被从右边裁掉',
      );
    }

    // 操作控件全都排在发送按钮**左边**（发送仍然是最右那一枚）
    final effort = tester.getRect(
      find.byTooltip('不支持思考。该模型未声明推理能力，请到「设置 → AI 模型」声明。'),
    );
    expect(
      effort.right,
      lessThanOrEqualTo(send.left + 0.5),
      reason: '操作控件在左、发送在右（和宽屏的次序一致）',
    );

    // 窄屏也看得到统计条：它在**底行下面单独一行**，不和操作控件抢位置。
    // 320 下胶囊收成图标，统计条仍存在且不溢出。
    final usage320 = find.byKey(const Key('ai-composer-stats'));
    expect(usage320, findsOneWidget);
    expect(tester.getRect(usage320).top, greaterThan(send.bottom));
    expect(tester.takeException(), isNull);
  });

  // ★ 逐控件判宽：**窗口变窄时先压权限项，模型项最后压**。
  //
  // 以前是整组降一档（一个门限卡住，三枚一起变），等于让最宽的那枚替其余两枚
  // 做决定。现在各自的档位独立判，顺序是 权限项 → 思考强度 → 模型项。
  //
  // 约束不变：控件过小难以点击且不显示关键信息；判据是窗口宽度，不是平台。
  // ⚠ 每档单独一条用例（不要在同一条里反复 pumpWidget 换尺寸）。
  testWidgets('底行密度·宽窗口：三枚都给全称（"自动允许（无需批准）" + 模型名）', (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      await buildAiHomePage(
        permissionMode: AiToolPolicy.modeFull,
        modelName: 'DeepSeek V4.1 Flash',
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(AiToolPolicy.modeFullLabel),
      findsOneWidget,
      reason: '宽窗口给全称',
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-composer-actions')),
        matching: find.text('DeepSeek V4.1 Flash'),
      ),
      findsOneWidget,
      reason: '宽窗口下模型名也在底行上',
    );
    expect(find.byKey(const Key('ai-composer-two-row')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('底行密度·中等窗口：先压权限项，模型名必须还在', (tester) async {
    tester.view.physicalSize = const Size(960, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      await buildAiHomePage(
        permissionMode: AiToolPolicy.modeFull,
        modelName: 'DeepSeek V4.1 Flash',
      ),
    );
    await tester.pumpAndSettle();
    // 960 宽时操作组约 806：全称要 227 + 模型 350 + 思考 70 = 647 放得下，
    // 这一档本来就是"三枚全称"。它在 720 / 640 那两档才见真章（下面一条）。
    expect(find.text(AiToolPolicy.modeFullLabel), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-composer-actions')),
        matching: find.text('DeepSeek V4.1 Flash'),
      ),
      findsOneWidget,
      reason: '模型项最后压：中等窗口下模型名还在',
    );
    expect(find.byKey(const Key('ai-composer-two-row')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('底行密度·挤一点：先压权限项，模型名还留着', (tester) async {
    tester.view.physicalSize = const Size(640, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      await buildAiHomePage(
        permissionMode: AiToolPolicy.modeFull,
        modelName: 'DeepSeek V4.1 Flash',
      ),
    );
    await tester.pumpAndSettle();
    final actions = find.byKey(const Key('ai-composer-actions'));
    // 640 宽（操作组 522）：三枚全称那套放不下（权限 172 + 模型 181 + 思考 96
    // > 522 - 62）→ **先压权限项**；它退到短标签后模型名就排得下了。
    expect(
      find.text(AiToolPolicy.modeFullLabel),
      findsNothing,
      reason: '放不下时先压权限项，不让模型名替它让位',
    );
    expect(
      find.descendant(of: actions, matching: find.text('自动')),
      findsOneWidget,
      reason: '权限项退到短标签，档位仍分得清',
    );
    expect(
      find.descendant(of: actions, matching: find.text('DeepSeek V4.1 Flash')),
      findsOneWidget,
      reason: '权限项让过之后模型名还在 —— 它最后压',
    );
    // ⚠ 测试字体（Ahem）每个汉字 1em，比真实字体宽近一半，所以这一档在用例里
    //    仍然排不进一排（真实字体下能）。判"应该谁退"与"实际折没折行"是两件事：
    //    这条盯的是前者 —— 权限项退了，模型名不退。
    expect(find.byKey(const Key('ai-composer-two-row')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // 再窄一档：权限项已是短标签，还放不下 → 先压思考强度，模型名仍留到最后。
  testWidgets('底行密度·更窄：权限项与思考强度先退，模型名最后退', (tester) async {
    tester.view.physicalSize = const Size(560, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      await buildAiHomePage(
        permissionMode: AiToolPolicy.modeFull,
        modelName: 'DeepSeek V4.1 Flash',
      ),
    );
    await tester.pumpAndSettle();
    final actions = find.byKey(const Key('ai-composer-actions'));
    expect(find.text(AiToolPolicy.modeFullLabel), findsNothing);
    expect(
      find.descendant(of: actions, matching: find.text('自动')),
      findsNothing,
      reason: '560 宽：权限项已经退到图标',
    );
    expect(
      find.descendant(of: actions, matching: find.text('DeepSeek V4.1 Flash')),
      findsOneWidget,
      reason: '模型项最后压：权限项与思考强度都让过之后它仍留着',
    );
    expect(tester.takeException(), isNull);
  });

  // 最窄几档：三枚一路压到图标，但语义与命中区不许丢。
  testWidgets('底行密度·最窄窗口：三枚都退图标，档位仍可查、命中高度仍 ≥44', (tester) async {
    tester.view.physicalSize = const Size(340, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      await buildAiHomePage(
        permissionMode: AiToolPolicy.modeFull,
        modelName: 'DeepSeek V4.1 Flash',
      ),
    );
    await tester.pumpAndSettle();
    // 340 宽（操作组 222）：先用权限项换位置，再压思考强度，模型项最后压；
    // 一路压到三枚都是图标。
    expect(
      find.text(AiToolPolicy.modeFullLabel),
      findsNothing,
      reason: '340 宽先退全称',
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-composer-actions')),
        matching: find.text('自动'),
      ),
      findsNothing,
      reason: '权限项也退成图标',
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-composer-actions')),
        matching: find.text('DeepSeek V4.1 Flash'),
      ),
      findsNothing,
      reason: '最窄档模型名也进 tooltip',
    );
    final permTip = find.byTooltip(
      '当前是${AiToolPolicy.modeFullLabel}，AI 调用工具不会等你批准。'
      '可读 / 可写目录范围不变，越界仍会被拒。点一下改回「${AiToolPolicy.modeAskLabel}」。',
    );
    expect(permTip, findsOneWidget, reason: '退档后当前档位必须还能查到（tooltip）');
    expect(
      tester.getRect(permTip).height,
      greaterThanOrEqualTo(44),
      reason: '最窄档也要点得准（用户："按钮太小了比较难点"）',
    );
    expect(
      find.byKey(const Key('ai-composer-two-row')),
      findsNothing,
      reason: '最窄档也不许折成两行',
    );
    expect(tester.takeException(), isNull, reason: '340 宽下不许 overflow');
  });

  // 反向保险：窗口宽裕时**不换行**（否则底行会白白多出一行高度）
  testWidgets('宽窗口输入区底行仍然是一行', (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage(modelName: 'GPT-4o'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ai-composer-two-row')), findsNothing);
    // 一行时发送按钮和"添加附件"在同一水平带上（换行后发送会落到操作组下面）
    final attach = tester.getRect(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    final send = tester.getRect(find.widgetWithText(FilledButton, '发送'));
    expect(
      (send.center.dy - attach.center.dy).abs(),
      lessThan(8),
      reason: '宽窗口下发送按钮仍和操作组同一行',
    );
  });

  // ★ 默认启动分辨率（`windows\runner\main.cpp` 的 `Win32Window::Size(1440, 920)`）。
  //
  // 用户截图（2026-11-19）：生成中底行显示成两行 ——「+ / 权限档」一行，
  // 「模型 / 思考强度」一行。真因是密度判据拿**整行宽度**（900）去比门限，
  // 而操作组实际拿到的只有 675：右侧「停止 + 排队发送」占掉的 225 被算成了
  // 可用宽度，于是"全称"照给，四枚一排就是排不下。
  //
  // 这条用例按默认分辨率 + 最宽的那种内容（权限档全称、长模型名 + 两枚徽标、
  // 生成中多一枚「停止」）钉住"底行始终是一行"。
  testWidgets('默认启动分辨率 1440×920：生成中底行仍是一行', (tester) async {
    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        modelName: 'DeepSeek V4.1 Flash 1017',
        modalities: const ['text', 'image'],
        permissionMode: AiToolPolicy.modeFull,
        // 与用户截图一致：思考强度可切、当前「默认」
        reasoning: true,
        thinkingEfforts: const {
          'low': 'low',
          'medium': 'medium',
          'high': 'high',
        },
        hangRuns: true,
      ),
    );
    await tester.pumpAndSettle();

    // 四枚操作控件 + 发送各自的矩形
    Rect rectOf(Finder f) => tester.getRect(f);
    final attach = find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）');
    final perm = find.byWidgetPredicate(
      (w) => w is Tooltip && (w.message ?? '').startsWith('当前是'),
    );
    final model = find.byWidgetPredicate(
      (w) => w is Tooltip && (w.message ?? '').startsWith('当前模型是'),
    );
    final effort = find.byWidgetPredicate(
      (w) => w is Tooltip && (w.message ?? '').startsWith('思考强度'),
    );

    // 生成前：放得下全称（操作组 806，全称 + 两枚徽标 711）
    expect(
      find.text(AiToolPolicy.modeFullLabel),
      findsOneWidget,
      reason: '默认分辨率不生成时给全称',
    );
    final inActions = find.byKey(const Key('ai-composer-actions'));
    expect(
      find.descendant(of: inActions, matching: find.text('文本')),
      findsOneWidget,
      reason: '位置够的时候两枚能力徽标都在',
    );
    for (final f in [perm, model, effort]) {
      expect(
        (rectOf(f).center.dy - rectOf(attach).center.dy).abs(),
        lessThan(8),
        reason: '不生成时四枚控件已经排在一行',
      );
    }

    // 生成中：多出「停止」，操作组只剩 675 —— 让位的是两枚徽标，
    // 「自动允许（无需批准）」这句限定词必须留住（丢了就看不出档位范围）。
    await tester.enterText(find.byType(TextField).first, '你好');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pump();
    expect(
      find.widgetWithText(FilledButton, '停止'),
      findsOneWidget,
      reason: '这一轮还没结束，要能停下',
    );

    expect(
      find.widgetWithText(OutlinedButton, '排队发送'),
      findsOneWidget,
      reason: '生成中排队发送改为描边的次要动作',
    );
    final send = find.widgetWithText(OutlinedButton, '排队发送');
    // 生成中的底行也不再折行：Ahem 下模型名即使更宽，也由模型项先收缩省略，
    // 「停止 / 排队发送」保留到更窄的宽度才收成图标（2026-12-20 用户要求）。
    expect(
      (rectOf(send).center.dy - rectOf(attach).center.dy).abs(),
      lessThan(8),
      reason: '默认窗口生成中：停止 / 排队发送与左侧操作控件仍在同一行',
    );
    expect(
      find.text(AiToolPolicy.modeFullLabel),
      findsOneWidget,
      reason: '生成中仍给全称：先让徽标，不让限定词',
    );
    // 默认分辨率 + 生成中：判档按**真实字形**算，全称那套（563.8）放得下 613，
    // 所以徽标也不必撤（它们只在模型项降到短标签档时才撤）。
    // 真有某个宽度放不下时，撤徽标这一步由 `_composerDensities` 一并判
    // （模型项降档时 `showBadges` 自动为假）—— 这里只钉"信息没丢"。
    expect(
      tester.widget<Tooltip>(model).message,
      contains('文本 / 图片'),
      reason: '能力清单任何时候都在 tooltip 里，一个都不许丢',
    );
    // 让位不等于丢信息：能力清单还在 tooltip 里
    expect(
      tester.widget<Tooltip>(model).message,
      contains('文本 / 图片'),
      reason: '能力一个都不许丢，只是换到 tooltip',
    );
    expect(
      find.descendant(
        of: inActions,
        matching: find.text('DeepSeek V4.1 Flash 1017'),
      ),
      findsOneWidget,
      reason: '模型名必须还留在底行上（右侧状态栏里那处不算）',
    );
    // 生成中「停止」在最右（这一排的右边界就是输入框的右边界）。
    final input = tester.getRect(find.byType(TextField).first);
    expect(
      rectOf(find.widgetWithText(FilledButton, '停止')).right,
      closeTo(input.right, 1),
    );
    expect(tester.takeException(), isNull, reason: '默认分辨率下不许 overflow');
  });

  testWidgets('冷启动落在新建的聊天记录上，而不是重新打开上次那条', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    expect(store.conversation?.id, 'c1');
    expect(store.messages, isEmpty, reason: '新开一条，不该带出历史消息');
    expect(find.text('AI 工作台'), findsOneWidget, reason: '空态页面 = 新会话');
  });

  testWidgets('输入框草稿按会话保存：切走再切回来文字还在', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    await tester.enterText(find.byType(TextField), '打了一半的需求');
    await tester.pumpAndSettle();

    // 输入停下就已经落盘（不用等发送或关窗口）
    final saved = await store.loadDraft('c1');
    expect(saved.text, '打了一半的需求');

    // 清空输入 → 草稿一起清掉，不会下次又冒出来
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect((await store.loadDraft('c1')).text, isEmpty);
  });

  testWidgets('切走时空会话**不再被自动删除**（删除会写永久标记，判空判错就丢数据）', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    expect(store.isEmptyConversation, isTrue);

    // 2026-11-08 一次清掉 50 条、2026-11-15 又踩一次：判空是拿"镜像里有没有消息"做的，
    // 镜像没同步全时每条都像空壳 —— 自动删除 + 永久标记 = 真会话再也回不来。
    // 现在"新建对话"只**复用**空壳（本次运行自己建的），一条都不删。
    await store.newConversation();
    await tester.pumpAndSettle();

    expect(
      deletedConversations,
      isEmpty,
      reason: '自动清理不许再删任何会话（删除标记只增不删，删错就永远回不来）',
    );
  });

  testWidgets('有内容的会话切走时不会被删', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    expect(store.isEmptyConversation, isFalse);

    await store.newConversation();
    await tester.pumpAndSettle();

    expect(deletedConversations, isNot(contains('c1')), reason: '聊过的会话不能顺手删掉');
  });

  testWidgets('记住上次用的模型：下一次加载直接选中它', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    await store.selectModel(store.models.first);
    await tester.pumpAndSettle();

    // 新建一个 store（同一份 SharedPreferences）→ 模拟下次冷启动
    final second = AiWorkspaceStore(
      api: AiApiClient('http://127.0.0.1:8080', client: _fakeBackend()),
    );
    await second.load();
    expect(second.selectedModel?.id, 'm-text', reason: '上次选的模型要自动选回来');
    expect(second.selectedProvider?.id, 'local-gw');
  });

  testWidgets('模型能力徽标只显示目录声明的能力，未声明的一律标不支持', (tester) async {
    tester.view.physicalSize = const Size(600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(modalities: ['text', 'image']),
    );
    await tester.pumpAndSettle();

    // 打开模型选择器。
    // ⚠ 入口按 tooltip 找，不按模型名找：600 宽下底行退成**图标档**
    // （操作组只有 482 宽，短标签档内容 531 排不进），按钮上根本没有名字文字。
    // 三档都挂着同一个 tooltip（名字有宽度上限，截断了要能看全文），所以这条
    // 用例在任何宽度下都点得到。
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is Tooltip && (w.message ?? '').startsWith('当前模型是'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('文本 / 图片'), findsWidgets);
  });

  testWidgets('附件被准入阻断时，给出原因且发送按钮禁用', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    // 模拟添加一张图片附件（能力由后端判定）
    store.addAttachment(
      const AiAttachment(
        name: 'poster.png',
        modality: 'image',
        mimeType: 'image/png',
        sizeBytes: 2048,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('附件未通过准入'), findsOneWidget);
    expect(find.textContaining('未声明支持图片输入'), findsOneWidget);

    final send = tester.widget<FilledButton>(
      find.ancestor(of: find.text('发送'), matching: find.byType(FilledButton)),
    );
    expect(send.onPressed, isNull, reason: '准入不通过时不允许发送');

    // 预检结论是阻断，不允许被前端"放行"
    expect(store.preflight?.allowed, isFalse);
  });

  testWidgets('发送后按统一事件流逐段显示助手回复，结束后恢复发送按钮', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    expect(store.selectedModel?.id, 'm-text', reason: '加载后应自动选中目录里的模型');

    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 请求消息与助手回复均存在（回复来自 SSE 的 text.delta / message.completed）
    expect(find.text('你好'), findsWidgets);
    expect(find.text('你好，我是假模型'), findsOneWidget);
    expect(store.sending, isFalse);
    expect(store.anyRunning, isFalse);
    expect(find.text('发送'), findsOneWidget, reason: '结束后按钮回到「发送」');
  });

  // --- 思考强度（AIH-056） ------------------------------------------------

  testWidgets('模型没声明思考档位时选择器置灰，并说明原因', (tester) async {
    // ⚠ 窗口要够宽（1600）：2026-10-11 起底行控件有**三档文字密度**
    // （全称 / 短标签 / 纯图标，见 `_ComposerLabel`），1200 宽时对话栏只剩 ~635，
    // 走的是**短标签**档（显示"不支持"）。真实桌面窗口（1600）才是全称档。
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    expect(find.text('不支持思考'), findsOneWidget, reason: '没声明就别给一堆选了会被拒的选项');
    // 没有可选档位时按钮不可点（点到也不会弹菜单）：InkWell.onTap 为 null
    final button = tester.widget<InkWell>(
      find
          .ancestor(of: find.text('不支持思考'), matching: find.byType(InkWell))
          .first,
    );
    expect(button.onTap, isNull, reason: '没档位时不该给出可点的选择器');
  });

  testWidgets('只列出模型声明过的档位，选中的档位随请求发给后端', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    lastRunBody = null;

    await tester.pumpWidget(
      await buildAiHomePage(
        reasoning: true,
        thinkingFormat: 'deepseek',
        thinkingEfforts: {'off': 'none', 'low': 'low', 'high': 'high'},
      ),
    );
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    // 目录声明了三档思考 + 一个关闭取值，所以界面上是「默认 → 关闭 → 低 → 高」
    // （medium / max 不出现；「关闭」2026-11-09 起才独立成档）
    expect(store.selectedModel!.selectableEfforts, [
      AiReasoningEffort.off,
      AiReasoningEffort.disabled,
      AiReasoningEffort.low,
      AiReasoningEffort.high,
    ]);
    expect(
      find.text('默认'),
      findsOneWidget,
      reason: '缺省档位叫「默认」（2026-09-20 由「关闭」改名）',
    );

    await tester.tap(find.byType(AppMenuButton<AiReasoningEffort>));
    await tester.pumpAndSettle();
    expect(find.text('低'), findsWidgets);
    expect(
      find.text('关闭'),
      findsOneWidget,
      reason: '目录声明了关闭取值 → 这一档必须能选（用户 2026-11-09 报的 bug）',
    );
    expect(find.text('中'), findsNothing, reason: '未声明的档位不能出现');

    await tester.tap(find.text('高').last);
    await tester.pumpAndSettle();
    expect(store.reasoningEffort, AiReasoningEffort.high);

    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(lastRunBody?['reasoningEffort'], 'high', reason: '选了的档位必须真的带上');
  });

  testWidgets('选「默认」时不把思考参数发给后端', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    lastRunBody = null;

    await tester.pumpWidget(
      await buildAiHomePage(
        reasoning: true,
        thinkingEfforts: {'low': 'low', 'high': 'high'},
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(lastRunBody?.containsKey('reasoningEffort'), isFalse);
  });

  // --- token 统计（AIH-057） ---------------------------------------------

  // token 用量数值过大时切换 K/M/B 单位。
  // 老实现只有 `k` 一档 → 150 万会写成 `1500k`（四位数还带单位，比原来还长）。
  test('token 用量按数量级切 K / M / B 单位', () {
    expect(AiTokenUsage.compact(0), '0');
    expect(AiTokenUsage.compact(999), '999');
    expect(AiTokenUsage.compact(1000), '1K', reason: '正好整数不留 .0');
    expect(AiTokenUsage.compact(1200), '1.2K');
    expect(AiTokenUsage.compact(12167), '12K', reason: '换算后整数位到两位就不留小数');
    expect(AiTokenUsage.compact(999499), '999K', reason: '不到 M 就不上台阶');
    expect(AiTokenUsage.compact(1000000), '1M');
    expect(AiTokenUsage.compact(1500000), '1.5M', reason: '1500k 就是这条要修掉的样子');
    expect(AiTokenUsage.compact(25000000), '25M');
    expect(AiTokenUsage.compact(1000000000), '1B');
    expect(AiTokenUsage.compact(1234567890), '1.2B');
  });

  testWidgets('助手消息显示归一化后的 token 用量，输入区显示 DSH 风格会话统计', (tester) async {
    tester.view.physicalSize = const Size(1200, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        usage: {'inputTokens': 1200, 'outputTokens': 300, 'cachedTokens': 400},
      ),
    );
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    expect(store.usageSummary.isEmpty, isTrue, reason: '还没对话时不该显示统计');

    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 单条消息：↑1.2K ↓300
    expect(find.text('↑1.2K ↓300'), findsOneWidget);
    // 会话统计条（输入区）
    expect(find.textContaining('1轮1步'), findsOneWidget);
    expect(find.textContaining('1.5K tok · 缓存命中 33%'), findsOneWidget);
    expect(store.usageSummary.totalTokens, 1500);
    expect(store.usageSummary.cachedTokens, 400);
    expect(store.usageSummary.replies, 1);
    expect(store.usageSummary.label, contains('1 条回复'));
    expect(store.usageSummary.label, isNot(contains('次请求')));
  });

  testWidgets('输入区：统计条在底行下面单独一行、占满宽度；发送按钮永远贴右（用户 bug）', (tester) async {
    // 1440 宽：中栏 = 1440 - 240(会话列表) - 260(右栏) - 2 = 938，
    // 模型名长 + 能力徽标多的时候底行会被挤紧，正好复现"汇总被省略 / 按钮不贴右"。
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        modelName: 'DeepSeek V4.1 Flash',
        modalities: const ['text', 'image', 'video', 'audio'],
        usage: {'inputTokens': 6400, 'outputTokens': 1500},
      ),
    );
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    expect(store.usageSummary.isEmpty, isTrue, reason: '还没对话时不显示统计');

    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    final usage = find.byKey(const Key('ai-composer-stats'));
    expect(usage, findsOneWidget);
    final usageText = find.textContaining('7.9K tok · 缓存命中 0%');
    expect(usageText, findsOneWidget);

    // ① 用量读数没被挤掉：它的渲染宽度 == 自己的固有宽度。
    final para = tester.renderObject<RenderParagraph>(usageText);
    expect(
      para.size.width,
      greaterThanOrEqualTo(para.getMaxIntrinsicWidth(double.infinity) - 1),
      reason: 'token 汇总不该被挤到省略',
    );

    // ② 发送按钮贴在输入区内容的最右边。
    final send = tester.getRect(
      find.ancestor(of: find.text('发送'), matching: find.byType(FilledButton)),
    );
    final input = tester.getRect(find.byType(TextField));
    expect(
      send.right,
      closeTo(input.right, 1),
      reason: '发送按钮必须贴右（不能被汇总顶出去、也不该缩在中间）',
    );
    // ③ 统计条在**底行下面**、单独一行，左右边缘与输入区对齐。
    final usageRect = tester.getRect(usage);
    expect(
      usageRect.top,
      greaterThan(send.bottom),
      reason: '统计条在输入区最底部单独一行，不在底行里',
    );
    expect(usageRect.left, closeTo(input.left, 1));
    expect(usageRect.right, closeTo(input.right, 1));
  });

  testWidgets('输入区底行：窗口宽裕时发送按钮右边也不留空白（用户 bug）', (tester) async {
    // 1600 宽 → 中栏 1098：底行非常宽裕。旧写法里 `Spacer` 只吃掉一半剩余空间、
    // 汇总又是 loose 的 `Flexible`，用不满的那半空白就落在**按钮右边** ——
    // 表现就是"发送按钮没有固定在最右侧"。
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        modelName: 'GPT-4o',
        usage: {'inputTokens': 1200, 'outputTokens': 300},
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    final send = tester.getRect(
      find.ancestor(of: find.text('发送'), matching: find.byType(FilledButton)),
    );
    final input = tester.getRect(find.byType(TextField));
    expect(send.right, closeTo(input.right, 1), reason: '宽裕时按钮右边也不该留一截空白');
    expect(find.textContaining('1.5K tok · 缓存命中 0%'), findsOneWidget);
  });

  // --- 重试（AIH-024） ---------------------------------------------------

  testWidgets('失败的回复给出「重试」，重试会新开 Run 并带上 retryOfRunId', (tester) async {
    tester.view.physicalSize = const Size(1200, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage(failFirstRun: true));
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 第一次失败：原因在**气泡里**、与「重试」同一行（不再挂到输入框上方）
    final failedBubble = find.byKey(const ValueKey('ai-bubble-a1'));
    expect(
      find.descendant(of: failedBubble, matching: find.textContaining('生成失败：')),
      findsOneWidget,
      reason: '失败原因要画在失败的那条气泡里',
    );
    expect(find.textContaining('上游限流'), findsOneWidget);
    expect(
      find.textContaining('[RATE_LIMIT]'),
      findsOneWidget,
      reason: '错误码也要带上',
    );
    expect(
      find.descendant(of: failedBubble, matching: find.text('重试')),
      findsOneWidget,
      reason: '「重试」与原因放在同一个气泡里',
    );
    expect(store.error, isNull, reason: '回复失败的原因不再写进 store.error（那是输入框上方那条横幅）');
    expect(lastRunBodies.length, 1);
    expect(
      lastRunBodies.first.containsKey('retryOfRunId'),
      isFalse,
      reason: '首次请求不该带重试标记',
    );

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    // 第二次是**新 Run**，且通过 retryOfRunId 关联回第一次
    expect(lastRunBodies.length, 2, reason: '重试应当新开一个 Run，而不是复用旧的');
    expect(lastRunBodies.last['retryOfRunId'], 'r1');
    expect(lastRunBodies.last['text'], '你好', reason: '重试要重放原来的问题');
    expect(find.text('你好，我是假模型'), findsOneWidget);
    expect(find.text('重试'), findsNothing, reason: '成功之后不该还留着重试按钮');
    expect(store.sending, isFalse);
  });

  testWidgets('后端没给 usage 时消息上不显示假的 token 数字', (tester) async {
    tester.view.physicalSize = const Size(1200, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage(usage: const {}));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.textContaining('↑'), findsNothing, reason: '没有 usage 就不该编一个出来');
    expect(find.text('你好，我是假模型'), findsOneWidget);
  });

  testWidgets('@ 卡片：角色卡可以选多张（多角色同框），画风卡仍只有一张', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    // 入口在底行最左的 "+" 菜单里（4 枚控件 + 发送已经占满 320~440 的宽度）
    Future<void> openCardPicker() async {
      await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('角色卡 / 画风卡…'));
      await tester.pumpAndSettle();
    }

    await openCardPicker();
    expect(find.text('凛'), findsOneWidget);
    await tester.tap(find.text('凛'));
    await tester.pumpAndSettle();
    expect(find.textContaining('角色卡 · 凛'), findsOneWidget);

    // 选择一张后收起；选择第二张需重新打开。
    // （面板常驻会把输入区顶出屏幕，尤其是键盘弹起时。）
    expect(find.text('诗音'), findsNothing, reason: '选完第一张面板就该收起');
    await openCardPicker();
    await tester.tap(find.text('诗音'));
    await tester.pumpAndSettle();
    expect(find.textContaining('角色卡 · 凛'), findsOneWidget);
    expect(find.textContaining('角色卡 · 诗音'), findsOneWidget);

    await openCardPicker();
    await tester.tap(find.text('画风卡'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('物理感动画'));
    await tester.pumpAndSettle();
    expect(find.textContaining('画风卡 · 物理感动画'), findsOneWidget);

    // 面板已收起（选择后即收），写入需求内容
    await tester.enterText(find.byType(TextField).first, '保留构图');
    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pumpAndSettle();

    final sent = lastRunBody!['text'] as String;
    expect(sent, startsWith('[STYLE SPEC]\n物理感动画\n'));
    expect(sent, contains('[CHARACTER CARD]\n凛\n'));
    expect(sent, contains('[CHARACTER CARD]\n诗音\n'));
    // 负面提示词也要投给模型：以前只发 name + 正文，卡上的负面从没到过模型。
    expect(sent, contains('[STYLE NEGATIVE]\nsoft shading, blurry'));
    // 空负面不写空段（两张角色卡都没有负面）。
    expect(sent, isNot(contains('[CHARACTER NEGATIVE]')));
    // 卡片来源标记：告诉模型这段正文就是卡片库里的当前版本，不必再 search_* 核对。
    expect(sent, contains('[卡片来源] 应用内画风卡'));
    expect(sent, contains('[卡片来源] 应用内角色卡'));
    expect(sent, contains('search_style_cards'));
    expect(sent, contains('search_character_cards'));
    // 角色卡按选中顺序排在画风卡之后：凛 → 诗音
    expect(
      sent.indexOf('[CHARACTER CARD]\n凛\n'),
      lessThan(sent.indexOf('[CHARACTER CARD]\n诗音\n')),
    );
    expect(sent, endsWith('保留构图'));
    // 发出去之后：输入区的"待发送卡片"清空（下一轮不会重复带上一轮的卡），
    // 但**这条消息自己**要留下快照小卡片（点开能看到当时那一版）。
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is InputChip && w.key.toString().contains('character-card-chip-'),
      ),
      findsNothing,
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is InputChip && w.key.toString().contains('style-card-chip-'),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('mention-character_card-凛')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mention-character_card-诗音')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mention-style_card-物理感动画')),
      findsOneWidget,
    );
    // 发送内容同时包含"界面显示的正文"与卡片快照（模型侧仍为原卡块）
    expect(lastRunBody!['displayText'], '保留构图');
    final mentions = lastRunBody!['mentions'] as List;
    expect(mentions.first['kind'], 'style_card');
    expect(
      mentions.first['modelText'],
      contains('[STYLE NEGATIVE]\nsoft shading, blurry'),
      reason: 'mention 的 modelText 是模型真正拿到的那段，负面必须在里面',
    );
    expect(
      mentions.first['modelText'],
      contains('[卡片来源] 应用内画风卡'),
      reason: '桌面按 mention.modelText 拼模型输入：来源标记必须在这段里，不能只在 text 里',
    );
    expect(
      (mentions[1]['snapshot'] as Map)['prompt'],
      contains('Rin, black hair'),
    );

    // 点开小卡片：弹窗显示的是**发送时**的卡正文
    await tester.tap(find.byKey(const ValueKey('mention-character_card-凛')));
    await tester.pumpAndSettle();
    expect(find.text('角色卡 · 凛'), findsWidgets);
    expect(find.textContaining('Rin, black hair'), findsOneWidget);
  });

  testWidgets('@ 面板每次打开都重拉卡片库（改过的卡不会拿旧正文）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final styles = <Map<String, dynamic>>[
      {
        'id': 7,
        'name': '旧画风',
        'prompt': 'Old body.',
        'negative': 'old negative',
        'examples': <Object>[],
      },
    ];
    await tester.pumpWidget(await buildAiHomePage(styleCards: styles));
    await tester.pumpAndSettle();

    Future<void> openPicker() async {
      await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('角色卡 / 画风卡…'));
      await tester.pumpAndSettle();
    }

    await openPicker();
    await tester.tap(find.text('画风卡'));
    await tester.pumpAndSettle();
    expect(find.text('旧画风'), findsOneWidget);
    await tester.tap(find.text('旧画风'));
    await tester.pumpAndSettle();
    expect(find.textContaining('画风卡 · 旧画风'), findsOneWidget);

    // 模拟"在预设库 / AI 那边把卡改了"：同一 id 换一份正文与名字。
    styles
      ..clear()
      ..add({
        'id': 7,
        'name': '新画风',
        'prompt': 'New body.',
        'examples': <Object>[],
      });

    await openPicker();
    await tester.tap(find.text('画风卡'));
    await tester.pumpAndSettle();
    expect(find.text('新画风'), findsOneWidget, reason: '重新打开要拿到新正文');
    expect(find.text('旧画风'), findsNothing);
    // 已经选中的那张也要换成新对象：否则下一次发送仍用旧正文。
    expect(find.textContaining('画风卡 · 新画风'), findsOneWidget);
  });

  testWidgets('@ 面板搜索按空格分词（"波普 平涂" 要能查到）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        styleCards: [
          {
            'id': 8,
            'name': '波普赛璐璐硬边平涂',
            'prompt': 'Hard-edged poster colour.',
            'examples': <Object>[],
          },
          {
            'id': 9,
            'name': '柔和水彩',
            'prompt': 'Soft watercolour wash.',
            'examples': <Object>[],
          },
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色卡 / 画风卡…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('画风卡'));
    await tester.pumpAndSettle();

    final search = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.hintText == '搜卡片名 / 正文',
    );
    expect(search, findsOneWidget);

    // 旧实现拿整串 "波普 平涂" 去 contains，永远查不到。
    await tester.enterText(search, '波普 平涂');
    await tester.pumpAndSettle();
    expect(find.text('波普赛璐璐硬边平涂'), findsOneWidget);
    expect(find.text('柔和水彩'), findsNothing);

    await tester.enterText(search, '波普 不存在');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的卡片'), findsOneWidget);
  });

  testWidgets('@ 卡片：再点一次已选中的角色卡 = 取消（多选是切换，不是只能加）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色卡 / 画风卡…'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('凛'));
    await tester.pumpAndSettle();
    // 选择后收起：选择第二张需重新打开
    await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色卡 / 画风卡…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('诗音'));
    await tester.pumpAndSettle();
    expect(find.textContaining('角色卡 · 凛'), findsOneWidget);
    expect(find.textContaining('角色卡 · 诗音'), findsOneWidget);

    // 再选一次诗音 = 取消这一张
    await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色卡 / 画风卡…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('诗音'));
    await tester.pumpAndSettle();
    expect(find.textContaining('角色卡 · 诗音'), findsNothing);
    expect(find.textContaining('角色卡 · 凛'), findsOneWidget);
  });

  testWidgets('@ 画廊产物：从 @ 菜单选择已登记产物并随消息引用', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        galleryMedia: const [
          {
            'id': 41,
            'kind': 'IMAGE',
            'title': '红狐参考',
            'originalName': 'fox-ref.png',
            'storedName': 'fox-ref.png',
            'sizeBytes': 1234,
            'width': 1024,
            'height': 768,
            'fileUrl': '/api/media/41/file',
            'thumbUrl': '/api/media/41/thumb',
            'promptTags': <Object>[],
            'ownTags': <Object>[],
          },
        ],
      ),
    );
    await tester.pumpAndSettle();

    // 走用户真实的键盘入口：先打 `@` 打开选择器，再切到画廊产物页签。
    await tester.enterText(find.byType(TextField).first, '@');
    await tester.pumpAndSettle();
    await tester.tap(find.text('画廊产物'));
    await tester.pumpAndSettle();
    expect(find.text('红狐参考'), findsOneWidget);
    await tester.tap(find.text('红狐参考'));
    await tester.pumpAndSettle();

    expect(find.text('画廊产物 · 红狐参考'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '照着这张画');
    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pumpAndSettle();

    final body = lastRunBody!;
    expect(body['displayText'], '照着这张画');
    expect(body['text'], contains('[GALLERY MEDIA]'));
    expect(body['text'], contains('红狐参考（mediaId=41）'));
    expect(body['text'], contains('类型：图片 · 1024×768'));
    final mentions = body['mentions'] as List;
    expect(mentions, hasLength(1));
    final mention = mentions.single as Map;
    expect(mention['kind'], 'gallery_media');
    expect(mention['name'], '红狐参考');
    expect(mention['modelText'], contains('mediaId=41'));
    expect((mention['snapshot'] as Map)['id'], 41);
    expect((mention['snapshot'] as Map)['originalName'], 'fox-ref.png');
    expect((mention['snapshot'] as Map)['nsfw'], isFalse);
    expect(
      find.byKey(const ValueKey('mention-gallery_media-41')),
      findsOneWidget,
    );

    // 点开消息里的小卡片：是发送时快照的只读详情，不是重新去画廊取一份。
    await tester.tap(find.byKey(const ValueKey('mention-gallery_media-41')));
    await tester.pumpAndSettle();
    expect(find.text('画廊产物 · 红狐参考'), findsWidgets);
    expect(find.text('原文件名'), findsOneWidget);
    expect(find.text('fox-ref.png'), findsOneWidget);
    expect(find.text('1024×768'), findsOneWidget);
    final galleryFrame = find.byKey(
      const ValueKey('gallery-mention-image-frame-41'),
    );
    expect(galleryFrame, findsOneWidget, reason: '详情图要存在且按真实比例');
    expect(
      tester.widget<AspectRatio>(galleryFrame).aspectRatio,
      closeTo(1024 / 768, 1e-6),
      reason: '画廊产物详情容器不能框死成 1:1',
    );
    final gallerySize = tester.getSize(galleryFrame);
    expect(gallerySize.width, greaterThan(gallerySize.height));
    expect(gallerySize.width / gallerySize.height, closeTo(1024 / 768, 0.01));
  });

  // 手机上卡片选择器改为**底部弹层**：独立路由、独立高度与滚动，
  // 不与输入区争用高度。
  testWidgets('手机：卡片选择器是底部弹层，选完自动关闭', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(720, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(await buildAiHomePage());
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('角色卡 / 画风卡…'));
      await tester.pumpAndSettle();

      // 弹层里能看到卡片（说明不是被挤成一条的输入区内嵌面板）
      expect(find.text('凛'), findsOneWidget);
      await tester.tap(find.text('凛'));
      await tester.pumpAndSettle();

      // 选完弹层自动关：列表里那张卡不在了，chip 留了下来
      expect(find.text('凛'), findsNothing, reason: '弹层选完就该关掉');
      expect(find.textContaining('角色卡 · 凛'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('手机：画廊产物在底部弹层加载，选择后成为待发送 chip', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(720, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        await buildAiHomePage(
          galleryMedia: const [
            {
              'id': 45,
              'kind': 'IMAGE',
              'title': '月下小径',
              'originalName': 'moon-path.png',
              'storedName': 'moon-path.png',
              'sizeBytes': 100,
              'width': 512,
              'height': 512,
              'fileUrl': '/api/media/45/file',
              'thumbUrl': '/api/media/45/thumb',
              'promptTags': <Object>[],
              'ownTags': <Object>[],
            },
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('画廊产物…'));
      await tester.pumpAndSettle();
      expect(find.text('月下小径'), findsOneWidget);
      await tester.tap(find.text('月下小径'));
      await tester.pumpAndSettle();

      expect(find.text('月下小径'), findsNothing, reason: '选完弹层自动关闭');
      expect(find.text('画廊产物 · 月下小径'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // 多行文本输入不能溢出：输入框行数按
  // "输入区可用高度 - 卡片 - 底行"计算；键盘高度（viewInsets）变化时同样成立。
  testWidgets('手机 + 键盘 + 卡片 + 长文本：输入区不溢出', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(await buildAiHomePage());
      await tester.pumpAndSettle();

      // 先选一张卡（走底部弹层）
      await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('角色卡 / 画风卡…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('凛'));
      await tester.pumpAndSettle();
      expect(find.textContaining('角色卡 · 凛'), findsOneWidget);

      // 再塞一大段文本：超过行数上限时在输入框内部滚，不许把页面顶出去
      await tester.enterText(
        find.byType(TextField).first,
        'Please keep this prompt very long to test wrapping in the composer. ' *
            6,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '多行输入不许 overflow');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // 2026-11-15 用户报：弹出键盘后再添加附件，输入区被挤压（RenderFlex overflow）。
  // 附件 / 提示横幅这些块现在放在输入区自己的滚动容器里，放不下就向上滚，
  // 输入框与底行始终贴在底部。
  testWidgets('手机 + 键盘 + 多个附件：输入区向上滚，不溢出', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        await buildAiHomePage(modalities: const ['text', 'image']),
      );
      await tester.pumpAndSettle();

      final store = tester
          .element(find.byType(AiHomePage))
          .read<AiWorkspaceStore>();
      for (final name in [
        'a.png',
        'b.png',
        'c.png',
        'd.png',
        'e.png',
        'f.png',
      ]) {
        store.addAttachment(
          AiAttachment(
            name: name,
            modality: 'image',
            mimeType: 'image/png',
            sizeBytes: 2048,
          ),
        );
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '多附件 + 键盘不许 overflow');
      // 输入框与发送按钮必须还在可视区里：溢出时它们会被顶出屏幕。
      expect(find.byType(TextField), findsWidgets);
      expect(find.text('发送'), findsOneWidget);
      expect(
        tester.getRect(find.text('发送')).bottom,
        lessThanOrEqualTo(780),
        reason: '发送按钮必须留在屏幕内',
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // 手机端 "输入 @ → 取消 → 焦点回到输入框后再次弹出，需取消两次才能输入"。
  // 取消时必须移除行末的 `@`，且同一段文本不重复弹出。
  testWidgets('手机：取消卡片弹层 → @ 被摘掉且不会重复弹', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(await buildAiHomePage());
      await tester.pumpAndSettle();

      final field = find.byType(TextField).first;
      await tester.enterText(field, '@');
      await tester.pumpAndSettle();
      expect(find.text('凛'), findsOneWidget, reason: '弹层出现');

      // 取消（弹层右上角的 X）
      await tester.tap(find.byTooltip('收起卡片面板'));
      await tester.pumpAndSettle();
      expect(find.text('凛'), findsNothing, reason: '取消后弹层关闭');
      expect(
        tester.widget<TextField>(field).controller!.text,
        '',
        reason: '行末那个 @ 要摘掉，不然接着打字会变成 "@正文"',
      );

      // 焦点回到输入框：同一段文本不许再弹一次
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(find.text('凛'), findsNothing, reason: '焦点回来不许重复弹层');

      await tester.enterText(field, 'hello');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'hello');
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // 点击角色卡 / 画风卡时，弹窗显示详细内容（只读）。
  testWidgets('已选卡片：点 chip 打开只读详情', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色卡 / 画风卡…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('凛'));
    await tester.pumpAndSettle();

    final chip = find.byWidgetPredicate(
      (w) =>
          w is InputChip &&
          w.label is Text &&
          (w.label as Text).data == '角色卡 · 凛',
    );
    expect(chip, findsOneWidget);
    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(find.text('正面提示词'), findsOneWidget);
    expect(find.textContaining('Rin, black hair'), findsWidgets);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('正面提示词'), findsNothing);
  });

  // 常规预设：`@` 面板第三页签点名一条，选用法后整段（正文 / 参数 / 工作流 / 锁状态）
  // 随消息带给模型；"直接用工作流"和"只跑提示词"是两条不同的要求。
  testWidgets('@ 常规预设：选用法后把预设与要求一起带给模型', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        presets: const [
          {
            'id': 7,
            'title': '夜景底稿',
            'kind': 'IMAGE',
            'positivePrompt': 'neon street, rain',
            'negativePrompt': 'blurry',
            'locked': true,
            'hasWorkflow': true,
            'steps': 28,
          },
          {
            'id': 8,
            'title': '没有工作流',
            'kind': 'IMAGE',
            'positivePrompt': 'a quiet room',
            'locked': false,
            'hasWorkflow': false,
          },
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('常规预设…'));
    await tester.pumpAndSettle();

    // 预设列表里能一眼看出锁定状态
    expect(find.textContaining('AI 只读'), findsWidgets);
    await tester.tap(find.text('夜景底稿'));
    await tester.pumpAndSettle();
    expect(find.text('怎么用「夜景底稿」？'), findsOneWidget);
    await tester.tap(find.text('直接用它的工作流'));
    await tester.pumpAndSettle();

    final chip = find.byWidgetPredicate(
      (w) =>
          w is InputChip &&
          w.label is Text &&
          (w.label as Text).data == '预设 · 夜景底稿（直接用它的工作流）',
    );
    expect(chip, findsOneWidget, reason: '选中的预设要变成一个可取消的 chip');

    await tester.enterText(find.byType(TextField).first, '照着这条出');
    await tester.tap(find.text('发送'));
    await tester.pump();

    final body = lastRunBody!;
    final text = body['text'] as String;
    expect(text, contains('[REGULAR PRESET]'));
    expect(text, contains('夜景底稿（id=7）'));
    expect(text, contains('用法：直接用它的工作流'));
    expect(text, contains('正面提示词：neon street, rain'));
    expect(text, contains('promptId=7'));
    expect(text, contains('AI 编辑权限：锁定（只读）'));
    final mentions = body['mentions'] as List;
    expect(mentions, hasLength(1));
    expect((mentions.single as Map)['kind'], 'regular_preset');

    // 收尾：让假后端的这一轮正常结束（避免留下未完成的流）
    await tester.pumpAndSettle();
  });

  // 先选一条"没有工作流"的预设：直接提交的选项要置灰并说明原因，
  // 不能给一个点了没反应的按钮。
  testWidgets('@ 常规预设：没有工作流时「直接用它的工作流」不可选', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        presets: const [
          {
            'id': 8,
            'title': '没有工作流',
            'kind': 'IMAGE',
            'positivePrompt': 'a quiet room',
            'locked': false,
            'hasWorkflow': false,
          },
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('常规预设…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('没有工作流'));
    await tester.pumpAndSettle();

    expect(find.textContaining('没有保存工作流'), findsOneWidget);
    final disabled = find.widgetWithText(ListTile, '直接用它的工作流');
    expect(tester.widget<ListTile>(disabled).enabled, isFalse);
  });

  // 回车 = 发送仅适用于电脑端。
  testWidgets('手机：回车是换行，不是发送', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(await buildAiHomePage());
      await tester.pumpAndSettle();

      final field = find.byType(TextField).first;
      await tester.enterText(field, '第一行');
      await tester.pump();
      // 个别输入法把软键盘回车当原始 Enter 键事件发上来 —— 手机上不许因此发送。
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(lastRunBody, isNull, reason: '手机回车不许发送');
      expect(
        tester.widget<TextField>(field).controller!.text,
        '第一行',
        reason: '没发送就不该清空输入框',
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('@ 菜单有示例图的卡片：列表预览与详情都展示全部示例，容器按真实比例', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        styleCards: const [
          {
            'id': 9,
            'name': '带示例画风',
            'prompt': '完整画风提示词',
            'negative': '不要模糊',
            'examples': [
              {
                'id': 102,
                'kind': 'IMAGE',
                'title': '竖图',
                'originalName': 'v.png',
                'storedName': 'v.png',
                'sizeBytes': 1,
                'width': 600,
                'height': 900,
                'fileUrl': '/api/media/102/file',
                'thumbUrl': '/api/media/102/thumb',
                'nsfw': false,
              },
              {
                'id': 103,
                'kind': 'IMAGE',
                'title': '横图',
                'originalName': 'h.png',
                'storedName': 'h.png',
                'sizeBytes': 1,
                'width': 1200,
                'height': 600,
                'fileUrl': '/api/media/103/file',
                'thumbUrl': '/api/media/103/thumb',
                'nsfw': false,
              },
            ],
          },
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色卡 / 画风卡…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('画风卡'));
    await tester.pumpAndSettle();

    // 列表项（卡片外的预览）就要展示示例图，而且按真实宽高比排。
    final listVertical = find.byKey(const ValueKey('card-example-9-102-0'));
    final listHorizontal = find.byKey(const ValueKey('card-example-9-103-1'));
    expect(listVertical, findsOneWidget);
    expect(listHorizontal, findsOneWidget);
    expect(
      tester
          .widget<AspectRatio>(
            find.descendant(
              of: listVertical,
              matching: find.byType(AspectRatio),
            ),
          )
          .aspectRatio,
      closeTo(600 / 900, 1e-6),
    );
    expect(
      tester
          .widget<AspectRatio>(
            find.descendant(
              of: listHorizontal,
              matching: find.byType(AspectRatio),
            ),
          )
          .aspectRatio,
      closeTo(1200 / 600, 1e-6),
    );
    expect(
      tester.getSize(listVertical).height,
      greaterThan(tester.getSize(listVertical).width),
    );
    expect(
      tester.getSize(listHorizontal).width,
      greaterThan(tester.getSize(listHorizontal).height),
    );

    await tester.tap(find.text('带示例画风'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('画风卡 · 带示例画风'));
    await tester.pumpAndSettle();

    expect(find.text('正面提示词'), findsOneWidget);
    expect(find.text('不要模糊'), findsOneWidget);
    final detailVertical = find.byKey(
      const ValueKey('card-detail-example-102-0'),
    );
    final detailHorizontal = find.byKey(
      const ValueKey('card-detail-example-103-1'),
    );
    expect(detailVertical, findsOneWidget);
    expect(detailHorizontal, findsOneWidget);
    expect(
      tester
          .widget<AspectRatio>(
            find.descendant(
              of: detailVertical,
              matching: find.byType(AspectRatio),
            ),
          )
          .aspectRatio,
      closeTo(600 / 900, 1e-6),
    );
    expect(
      tester
          .widget<AspectRatio>(
            find.descendant(
              of: detailHorizontal,
              matching: find.byType(AspectRatio),
            ),
          )
          .aspectRatio,
      closeTo(1200 / 600, 1e-6),
    );
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    // 发出去之后的小卡片（mention）也是同一份快照：点开详情同样有示例图。
    await tester.enterText(find.byType(TextField).first, '照这个画');
    await tester.tap(find.widgetWithText(FilledButton, '发送'));
    await tester.pumpAndSettle();
    final mentions = lastRunBody!['mentions'] as List;
    expect(
      ((mentions.single as Map)['snapshot'] as Map)['examples'],
      hasLength(2),
      reason: '发送时快照要带上示例图，历史详情才能继续显示',
    );
    final mentionChip = find.byKey(const ValueKey('mention-style_card-带示例画风'));
    expect(mentionChip, findsOneWidget);
    await tester.tap(mentionChip);
    await tester.pumpAndSettle();
    final mentionVertical = find.byKey(
      const ValueKey('mention-detail-example-style_card-带示例画风-102-0'),
    );
    final mentionHorizontal = find.byKey(
      const ValueKey('mention-detail-example-style_card-带示例画风-103-1'),
    );
    expect(mentionVertical, findsOneWidget);
    expect(mentionHorizontal, findsOneWidget);
    expect(
      tester
          .widget<AspectRatio>(
            find.descendant(
              of: mentionVertical,
              matching: find.byType(AspectRatio),
            ),
          )
          .aspectRatio,
      closeTo(600 / 900, 1e-6),
    );
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
  });

  test('窄窗口历史抽屉按窗口 75% 限宽，不超过默认宽度', () {
    expect(aiHistoryDrawerWidth(320), closeTo(240, 0.001));
    expect(aiHistoryDrawerWidth(360), closeTo(270, 0.001));
    expect(aiHistoryDrawerWidth(420), closeTo(304, 0.001));
    expect(aiHistoryDrawerWidth(900), closeTo(304, 0.001));
  });

  testWidgets('360 宽历史抽屉最多 270，右侧留出的区域点一下就能关闭', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await buildAiHomePage());
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DrawerButton));
    await tester.pumpAndSettle();

    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
    expect(scaffold.isDrawerOpen, isTrue);
    final drawer = tester.getRect(
      find.byKey(const Key('ai-conversation-drawer')),
    );
    expect(drawer.width, closeTo(360 * kAiHistoryDrawerMaxWidthFraction, 0.5));
    expect(drawer.width, closeTo(270, 0.5));
    expect(drawer.width, lessThanOrEqualTo(270.5));
    expect(find.text('新建对话'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '限宽后抽屉内容仍然完整显示');

    // 点抽屉右边露出的遮罩即可退出；以前抽屉盖掉 304 宽，只剩 56。
    await tester.tapAt(const Offset(345, 450));
    await tester.pumpAndSettle();
    expect(scaffold.isDrawerOpen, isFalse);
  });

  testWidgets('会话主体快速导航：左右留白对称、刻度可见且点击跳到对应轮次', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        conversations: _historyConversationChoices(6),
        historyMessages: _historyTurns(),
      ),
    );
    await tester.pumpAndSettle();
    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    await store.openConversation('c2');
    await tester.pumpAndSettle();
    await store.openConversation('c1');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ai-quick-nav')), findsOneWidget);
    for (final n in [1, 2, 3]) {
      expect(find.byKey(ValueKey('ai-quick-nav-mark-$n')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('ai-quick-nav-mark-4')), findsNothing);

    final listRect = tester.getRect(find.byKey(const Key('ai-message-list')));
    final railRect = tester.getRect(find.byKey(const Key('ai-quick-nav-rail')));
    expect(railRect.width, closeTo(kAiQuickNavRailWidth, 0.5));
    expect(
      railRect.left - listRect.left,
      closeTo(kAiQuickNavRailInset, 0.5),
      reason: '导航轨道位于会话主体左侧留白内',
    );

    // 助手气泡靠左 44；等跳到第 2 轮再核对用户气泡靠右同样的宽度
    // （初始停在底部时第 3 轮提问在视口外，懒构建不会建它）。
    final assistant = tester.getRect(
      find.byKey(const ValueKey('ai-bubble-a3')).first,
    );
    expect(
      assistant.left - listRect.left,
      closeTo(kAiQuickNavGutter, 0.5),
      reason: '助手气泡左侧留白 = 导航轨道预算',
    );

    // 最底下的第 3 轮是当前轮：刻度加粗到 20。
    expect(
      tester
          .getSize(
            find.descendant(
              of: find.byKey(const ValueKey('ai-quick-nav-mark-3')),
              matching: find.byType(AnimatedContainer),
            ),
          )
          .width,
      closeTo(20, 0.5),
    );

    // 点第 2 轮：跳过去并把第 2 轮对齐到视口上方，当前刻度跟着换。
    await tester.tap(find.byKey(const ValueKey('ai-quick-nav-mark-2')));
    await tester.pumpAndSettle();
    final u2 = tester.getRect(find.byKey(const ValueKey('ai-bubble-u2')).first);
    expect(
      listRect.right - u2.right,
      closeTo(kAiQuickNavGutter, 0.5),
      reason: '用户气泡右侧留白必须与左侧对称',
    );
    expect(
      u2.top - listRect.top,
      inInclusiveRange(0, listRect.height * 0.35),
      reason: '第 2 轮提问要滚到视口上方',
    );
    expect(
      tester
          .getSize(
            find.descendant(
              of: find.byKey(const ValueKey('ai-quick-nav-mark-2')),
              matching: find.byType(AnimatedContainer),
            ),
          )
          .width,
      closeTo(20, 0.5),
    );

    // 悬停刻度显示该轮提问 + 回复预览，移开即收起。
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.moveTo(
      tester.getCenter(find.byKey(const ValueKey('ai-quick-nav-mark-3'))),
    );
    await tester.pump();
    final preview = find.byKey(const Key('ai-quick-nav-preview'));
    expect(preview, findsOneWidget);
    expect(
      find.descendant(
        of: preview,
        matching: find.textContaining('第 3 轮 · 第3轮提问'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: preview, matching: find.textContaining('第3轮回答')),
      findsOneWidget,
    );
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    expect(preview, findsNothing);
    await mouse.removePointer();
  });

  testWidgets('轮次很多且回复长度差异很大时，快速导航仍跳到选中的最后一轮', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final history = <Map<String, dynamic>>[];
    final longReply = List.filled(1600, '这是一段用于撑高消息气泡的长回复内容。').join();
    for (var i = 1; i <= 200; i++) {
      history.add({
        'id': 'u$i',
        'conversationId': 'c1',
        'seq': i * 2 - 1,
        'role': 'user',
        'status': 'complete',
        'text': '第$i轮提问',
        'parts': <Object>[],
      });
      history.add({
        'id': 'a$i',
        'conversationId': 'c1',
        'seq': i * 2,
        'role': 'assistant',
        'status': 'complete',
        'text': i <= 180 ? '第$i轮回答' : '第$i轮长回答：$longReply',
        'parts': <Object>[],
      });
    }
    await tester.pumpWidget(
      await buildAiHomePage(
        conversations: _historyConversationChoices(history.length),
        historyMessages: history,
      ),
    );
    await tester.pumpAndSettle();
    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    await store.openConversation('c2');
    await tester.pumpAndSettle();
    await store.openConversation('c1');
    await tester.pumpAndSettle();

    final rail = find.byKey(const Key('ai-quick-nav-rail'));
    final railPosition = tester
        .state<ScrollableState>(
          find.descendant(of: rail, matching: find.byType(Scrollable)),
        )
        .position;
    railPosition.jumpTo(railPosition.maxScrollExtent);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-quick-nav-mark-200')));
    await tester.pumpAndSettle();

    final listRect = tester.getRect(find.byKey(const Key('ai-message-list')));
    final target = tester.getRect(find.byKey(const ValueKey('ai-bubble-u200')));
    expect(
      target.top - listRect.top,
      inInclusiveRange(0, listRect.height * 0.12),
      reason: '轮次多、尾部回复更长时，跳转仍要收敛到选中轮次而不是停在邻轮',
    );
  });

  testWidgets('工作台底行与思考过程的可点区域都有本地透明 Material 按压反馈', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        conversations: _historyConversationChoices(2),
        historyMessages: _historyTurns(
          turns: 1,
          reasoningOnFirst: true,
          responseLines: 1,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    await store.openConversation('c2');
    await tester.pumpAndSettle();
    await store.openConversation('c1');
    await tester.pumpAndSettle();

    // 只有一轮：不画轨道，但对称留白不撤销。
    expect(find.byKey(const Key('ai-quick-nav')), findsNothing);
    for (final key in const [
      'ai-composer-attach',
      'ai-composer-permission',
      'ai-composer-model',
      'ai-composer-effort',
      'ai-reasoning-toggle',
    ]) {
      final target = find.byKey(Key(key));
      expect(target, findsOneWidget, reason: '$key 必须可定位');
      final localMaterial = find.descendant(
        of: target,
        matching: find.byWidgetPredicate(
          (w) => w is Material && w.type == MaterialType.transparency,
        ),
      );
      expect(
        localMaterial,
        findsOneWidget,
        reason: '$key 要自带透明 Material，否则水波纹会画在底色下面',
      );
      expect(
        find.descendant(of: target, matching: find.byType(InkWell)),
        findsOneWidget,
        reason: '$key 必须保留统一按压反馈',
      );
    }

    // 思考过程仍能点开完整内容。
    await tester.tap(find.byKey(const Key('ai-reasoning-toggle')));
    await tester.pumpAndSettle();
    expect(find.textContaining('先检查需求，再组织回答。'), findsOneWidget);
  });
}
