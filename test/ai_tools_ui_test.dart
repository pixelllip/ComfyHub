// AI 工具 / Skills 接线回归（M4 / M5）：
//
//   (a) 右侧栏渲染后端返回的 skills，删除走 DELETE /api/ai/skills/{name}；
//   (b) tool.requested / tool.completed 事件在助手气泡里生成工具卡（含结果预览）；
//   (c) approval=pending 时出「批准 / 拒绝」，点批准 POST 到
//       /api/ai/tool-calls/{callId}/approve；
//   (d) 模型选择器是"搜索框 + 懒构建列表"，不是把 69 个模型一次全建出来；
//   (e) 工具权限页显示生效的白名单与逐工具权限，改动走 PUT /api/ai/tools/policy。
//
// 假后端沿用 test/ai_home_test.dart 的写法（MockClient + 手拼 SSE），不另造一套。

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/api_client.dart';
import 'package:viewer/core/layout_constants.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/core/theme.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/pages/ai_provider_settings_page.dart';
import 'package:viewer/pages/ai_tools_settings_page.dart';
import 'package:viewer/pages/media_detail_page.dart';
import 'package:viewer/state/ai_workspace_store.dart';
import 'package:viewer/state/library_store.dart';
import 'package:viewer/widgets/nsfw_blur.dart';
import 'test_helpers.dart';

/// 记录这次用例里后端收到的请求，用来断言"界面上的动作真的打到了对的接口"。
class _Recorder {
  final List<String> calls = [];
  final List<Map<String, dynamic>> policyPuts = [];

  /// 「立即更新」打过几次 `POST /api/ai/capabilities/refresh`（models.dev）。
  int capabilityRefreshes = 0;

  /// 可变的 skills 列表：删除之后 fake 要真的少一个（否则刷新又回来了）
  List<Map<String, dynamic>> skills = [];

  /// 长期记忆（M6）：PUT 整篇 / POST 追加都要真的改掉这份内容
  String memory = '';

  /// 追加过的记忆条目（按顺序），用来断言"「添加」真的发出去了"
  final List<String> memoryAdded = [];

  /// 删过的记忆下标（每次一批），用来断言删除真的发出去了、且下标对得上
  final List<List<int>> memoryDeleted = [];

  /// 「待复核」列表（2026-12-23）：GET /api/ai/memory 的 `review` 字段
  List<Map<String, dynamic>> memoryReview = [];

  /// 确认过的记忆下标（每次一批）
  final List<List<int>> memoryConfirmed = [];

  /// 下一次「重新扫描」会登记几个（模拟往投放口里拷了东西）
  int rescanRegistered = 0;

  String? get lastPolicyPut =>
      policyPuts.isEmpty ? null : jsonEncode(policyPuts.last);
}

int _entryCount(String content) =>
    content.split('\n').where((l) => l.trim().isNotEmpty).length;

/// 按真实 SSE 格式拼事件（冒号后必须有空格）。
String _sse(int seq, String type, String dataJson) =>
    'id: $seq\nevent: $type\ndata: $dataJson\n\n';

http.Response _sseResponse(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: {'content-type': 'text/event-stream; charset=utf-8'},
);

Map<String, dynamic> _skill(
  String name, {
  String description = '',
  String source = 'user',
  String? validationError,
  String? conflict,
}) => {
  'name': name,
  'description': description,
  'source': source,
  'enabled': true,
  'userInvocable': true,
  'modelInvocable': true,
  'sizeBytes': 1024,
  'fileCount': 1,
  'validationError': ?validationError,
  'conflict': ?conflict,
};

Map<String, dynamic> _tool(
  String name, {
  String category = 'files',
  String access = 'ask',
}) => {
  'name': name,
  'description': '$name 的说明',
  'category': category,
  'mutating': category == 'files',
  'access': access,
  'overridden': false,
};

MockClient _backend(
  _Recorder rec, {
  int modelCount = 1,
  String sse = '',
  List<Map<String, dynamic>> assistantParts = const [],
  String assistantText = '好的，我看一下文件。',
  bool approvalAccepted = true,
  List<Map<String, dynamic>>? tools,
  Map<String, dynamic>? policy,

  /// `GET /api/capture/jobs` 的返回值（右侧栏实时进度）
  Map<String, dynamic>? comfyJobs,

  /// 让 `POST /runs` 永远不返回：把界面钉在"正在生成中"这个状态（见用例 (i)）
  bool hangRuns = false,
}) {
  return MockClient((request) async {
    final path = request.url.path;
    rec.calls.add('${request.method} $path');
    Object body;

    if (path == '/api/capture/jobs') {
      body =
          comfyJobs ??
          {
            'queueRunning': 0,
            'queuePending': 0,
            'comfyReachable': true,
            'submissions': <Object>[],
          };
    } else if (path == '/api/ai/providers') {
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
        for (var i = 0; i < modelCount; i++)
          {
            'providerId': 'local-gw',
            'id': 'model-${i.toString().padLeft(2, '0')}',
            'displayName': '模型 ${i.toString().padLeft(2, '0')}',
            'inputModalities': ['text', if (i.isEven) 'image'],
            'tools': true,
            'reasoning': i.isEven,
            'capabilitySource': 'manual',
            'enabled': true,
          },
      ];
    } else if (path == '/api/ai/conversations' && request.method == 'POST') {
      body = {
        'id': 'c1',
        'title': '新对话',
        'providerId': 'local-gw',
        'modelId': 'model-00',
        'messageCount': 0,
      };
    } else if (path == '/api/ai/conversations') {
      body = <Object>[];
    } else if (RegExp(r'^/api/ai/conversations/[^/]+$').hasMatch(path) &&
        request.method == 'DELETE') {
      body = {'deleted': true, 'id': path.split('/').last};
    } else if (path == '/api/ai/conversations/c1/runs') {
      if (hangRuns) {
        // 不返回 = 这一次 Run 一直"在生成中"（`store.sending` 不会落回 false）
        return Completer<http.Response>().future;
      }
      body = {'runId': 'r1', 'assistantMessageId': 'a1', 'userMessageId': 'u1'};
    } else if (path.startsWith('/api/ai/runs/') && path.endsWith('/events')) {
      return _sseResponse(sse);
    } else if (path == '/api/ai/conversations/c1/messages') {
      body = [
        {
          'id': 'u1',
          'conversationId': 'c1',
          'seq': 1,
          'role': 'user',
          'status': 'complete',
          'text': '你好',
          'parts': <Object>[],
        },
        {
          'id': 'a1',
          'conversationId': 'c1',
          'seq': 2,
          'role': 'assistant',
          // 后端落库后的状态：给了 parts 就是写完了（complete）；
          // 没有 parts 说明这一轮还没收尾（例如工具卡还在等批准），仍是 streaming
          'status': assistantParts.isEmpty ? 'streaming' : 'complete',
          'text': assistantText,
          'parts': assistantParts,
        },
      ];
    } else if (path == '/api/ai/skills' && request.method == 'GET') {
      body = rec.skills;
    } else if (path.startsWith('/api/ai/skills/') &&
        request.method == 'DELETE') {
      final name = Uri.decodeComponent(path.split('/').last);
      rec.skills = rec.skills.where((s) => s['name'] != name).toList();
      body = {'deleted': true, 'id': name};
    } else if (path == '/api/ai/skills/roots') {
      // 投放口路径由后端算好（两种运行布局都对），界面只负责显示
      body = {
        'userRoot': r'D:\ComfyHub\storage\ai\skills',
        'builtinRoot': r'D:\ComfyHub\skills\builtin',
        'userRootExists': true,
      };
    } else if (path == '/api/ai/skills/rescan') {
      // 投放口里新拷进来的东西在这里被自动登记
      body = {
        'registered': rec.rescanRegistered,
        'names': rec.rescanRegistered > 0
            ? const ['dropped-in']
            : const <String>[],
        'errors': const <String>[],
        'skills': rec.skills,
      };
    } else if (path == '/api/ai/memory' && request.method == 'GET') {
      body = {
        'content': rec.memory,
        'path': r'D:\ComfyHub\storage\ai\memory.md',
        'entryCount': _entryCount(rec.memory),
        'maxChars': 8000,
        'maxEntries': 100,
        'review': rec.memoryReview,
      };
    } else if (path == '/api/ai/memory' && request.method == 'PUT') {
      rec.memory = (jsonDecode(request.body) as Map)['content'].toString();
      body = {
        'content': rec.memory,
        'path': r'D:\ComfyHub\storage\ai\memory.md',
        'entryCount': _entryCount(rec.memory),
        'maxChars': 8000,
        'maxEntries': 100,
        'review': rec.memoryReview,
      };
    } else if (path == '/api/ai/memory/entries' && request.method == 'POST') {
      final entry = (jsonDecode(request.body) as Map)['content'].toString();
      rec.memoryAdded.add(entry);
      rec.memory = rec.memory.isEmpty ? '- $entry' : '${rec.memory}\n- $entry';
      body = {
        'content': rec.memory,
        'path': r'D:\ComfyHub\storage\ai\memory.md',
        'entryCount': _entryCount(rec.memory),
        'maxChars': 8000,
        'maxEntries': 100,
        'review': rec.memoryReview,
      };
    } else if (path == '/api/ai/memory/delete' && request.method == 'POST') {
      // 与后端同语义：下标指向"一行一条"的顺序（0 起），越界的忽略
      final want = ((jsonDecode(request.body) as Map)['indices'] as List)
          .cast<num>()
          .map((e) => e.toInt())
          .toSet();
      rec.memoryDeleted.add(want.toList()..sort());
      final kept = <String>[];
      var i = 0;
      for (final line in rec.memory.split('\n')) {
        if (line.trim().isEmpty) continue;
        if (!want.contains(i)) kept.add(line);
        i++;
      }
      rec.memory = kept.join('\n');
      rec.memoryReview = [
        for (final row in rec.memoryReview)
          if (!want.contains(row['index'])) row,
      ];
      body = {
        'content': rec.memory,
        'path': r'D:\ComfyHub\storage\ai\memory.md',
        'entryCount': _entryCount(rec.memory),
        'maxChars': 8000,
        'maxEntries': 100,
        'review': rec.memoryReview,
      };
    } else if (path == '/api/ai/memory/confirm' && request.method == 'POST') {
      final want = ((jsonDecode(request.body) as Map)['indices'] as List)
          .cast<num>()
          .map((e) => e.toInt())
          .toSet();
      rec.memoryConfirmed.add(want.toList()..sort());
      rec.memoryReview = [
        for (final row in rec.memoryReview)
          if (!want.contains(row['index'])) row,
      ];
      body = {
        'content': rec.memory,
        'path': r'D:\ComfyHub\storage\ai\memory.md',
        'entryCount': _entryCount(rec.memory),
        'maxChars': 8000,
        'maxEntries': 100,
        'review': rec.memoryReview,
      };
    } else if (path == '/api/ai/memory' && request.method == 'DELETE') {
      rec.memory = '';
      body = {
        'content': '',
        'path': r'D:\ComfyHub\storage\ai\memory.md',
        'entryCount': 0,
        'maxChars': 8000,
        'maxEntries': 100,
        'review': rec.memoryReview,
      };
    } else if (path == '/api/ai/attachments/stats') {
      // 附件缓存卡（2026-11-04）：统计与 GC 规则都由后端给，界面只展示。
      body = {
        'count': 3,
        'bytes': 123456,
        'maxBytes': 2147483648,
        'graceDays': 7,
        'byOrigin': [
          {'origin': 'upload', 'count': 1, 'bytes': 1000},
          {'origin': 'crop', 'count': 1, 'bytes': 2000},
          {'origin': 'search', 'count': 1, 'bytes': 120456},
        ],
      };
    } else if (path == '/api/ai/attachments/gc') {
      body = {
        'removed': 0,
        'freedBytes': 0,
        'keptReferenced': 3,
        'orphanFiles': 0,
        'remaining': 3,
        'remainingBytes': 123456,
      };
    } else if (path == '/api/ai/tools') {
      body =
          tools ??
          [
            _tool('read_file', category: 'files', access: 'ask'),
            _tool('load_skill', category: 'skill', access: 'allow'),
          ];
    } else if (path == '/api/ai/tools/policy' && request.method == 'PUT') {
      final sent = jsonDecode(request.body) as Map<String, dynamic>;
      rec.policyPuts.add(sent);
      body = {...(policy ?? _defaultPolicy()), ...sent};
    } else if (path == '/api/ai/tools/policy') {
      body = policy ?? _defaultPolicy();
    } else if (path.startsWith('/api/ai/tool-calls/')) {
      final segments = path.split('/');
      body = {
        'callId': segments[4],
        'approved': segments.last == 'approve',
        'accepted': approvalAccepted,
      };
    } else if (path == '/api/ai/preflight') {
      body = {'allowed': true, 'blockers': <String>[]};
    } else if (path.startsWith('/api/capture')) {
      body = {
        'enabled': true,
        'comfyUrl': 'http://127.0.0.1:8188',
        'comfyReachable': true,
        'queueRunning': 0,
        'queuePending': 0,
        'capturedRuns': 0,
        'capturedMedia': 0,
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

/// AI 设置页的假后端（只覆盖「模型能力目录」那张卡要用的那几个接口）。
///
/// ⚠ **不再有 `/api/ai/builtin/*`**（2026-10：内置模型目录整块删掉了，能力改走 models.dev）。
/// 这条 fake 里要是还留着它，用例就会"因为一个界面上已经不存在的接口而通过"。
MockClient _providerBackend(
  _Recorder rec, {
  int remoteEntries = 1240,
  String? statusError,
  String? refreshMessage,
}) {
  Map<String, dynamic> status({String? lastMessage}) => {
    'version': '2026-10-a',
    'builtinRules': 12,
    'customEntries': 3,
    'remoteSource': 'models.dev',
    'remoteFetchedAt': '2026-10-01T00:00:00Z',
    'remoteEntries': remoteEntries,
    'remoteAgeHours': 40,
    'remoteStale': false,
    'refreshIntervalDays': 7,
    'probeEnabled': false,
    'lastMessage': lastMessage,
  };

  return MockClient((request) async {
    final path = request.url.path;
    Object body;
    if (path == '/api/ai/capabilities/status' && statusError != null) {
      // 真的失败（不是 body 里带个 error 字段）：`AiCapabilityStatus.error` 是**客户端**
      // 在 catch 里填的，后端回 200 带个 error 键它根本不看。
      return http.Response(
        jsonEncode({'error': statusError}),
        404,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    if (path == '/api/ai/capabilities/status') {
      body = status();
    } else if (path == '/api/ai/capabilities/refresh') {
      rec.capabilityRefreshes++;
      body = status(lastMessage: refreshMessage ?? '已更新：写入 1240 条。');
    } else if (path == '/api/ai/capabilities/probe-toggle') {
      final sent = jsonDecode(request.body) as Map<String, dynamic>;
      body = status()..['probeEnabled'] = sent['enabled'];
    } else if (path == '/api/ai/providers') {
      body = [
        {
          'id': 'command-code-goat',
          'displayName': '内置网关',
          'api': 'openai-completions',
          'baseURL': 'http://127.0.0.1:11434/v1',
          'credentialRef': 'GOAT_KEY',
          'endpointTrust': 'loopback',
          'enabled': true,
          'revision': 1,
          'credential': {
            'configured': false,
            'source': 'none',
            'writable': true,
          },
        },
      ];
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

Map<String, dynamic> _defaultPolicy() => {
  'writeRoots': [r'D:\myProject\FlutterProject\viewer\comfyui'],
  'readRoots': [r'D:\myProject\FlutterProject\viewer'],
  'overrides': <String, String>{},
  'maxToolSteps': 8,
  'maxCallsPerRun': 16,
  // 自动提交工作流次数：0 = 不限制（与后端 ToolPolicyConfig 的出厂值一致）
  'maxAutoSubmitsPerRun': 0,
  // 审批等待时长：300 秒 = 5 分钟（与后端 ToolPolicyConfig 的出厂值一致）
  'approvalTimeoutSeconds': 300,
  // 与后端 ToolPolicyConfig 的出厂值保持一致（2026-09-19 上调成 2MB / 4MB）
  'maxReadBytes': 2 * 1024 * 1024,
  'maxWriteBytes': 4 * 1024 * 1024,
  'defaultWriteRoot': r'D:\myProject\FlutterProject\viewer\comfyui',
};

Future<AiWorkspaceStore> _store(
  _Recorder rec, {
  int modelCount = 1,
  String sse = '',
  String assistantText = '好的，我看一下文件。',
}) async {
  SharedPreferences.setMockInitialValues({});
  final store = AiWorkspaceStore(
    api: AiApiClient(
      'http://127.0.0.1:8080',
      client: _backend(
        rec,
        modelCount: modelCount,
        sse: sse,
        assistantText: assistantText,
      ),
    ),
  );
  return store;
}

Future<Widget> _homePage(
  _Recorder rec, {
  int modelCount = 1,
  String sse = '',
  List<Map<String, dynamic>> assistantParts = const [],
  Map<String, dynamic>? comfyJobs,
  bool hangRuns = false,
  String? assistantText,

  /// 这一页按哪个平台渲染。**回车 = 发送是电脑端的行为**（手机软键盘的回车只换行，
  /// 见 `ai_home_page.dart` 里按平台分叉的 `Shortcuts`），而 `flutter test` 默认平台
  /// 是 android —— 要测那条桌面规则就得把它显式设成 windows。
  TargetPlatform? platform,
}) async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = AiWorkspaceStore(
    api: AiApiClient(
      settings.baseUrl,
      client: _backend(
        rec,
        modelCount: modelCount,
        sse: sse,
        assistantParts: assistantParts,
        comfyJobs: comfyJobs,
        hangRuns: hangRuns,
        assistantText: assistantText ?? '好的，我看一下文件。',
      ),
    ),
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<SettingsStore>.value(value: settings),
      ChangeNotifierProvider<AiWorkspaceStore>.value(value: store),
    ],
    child: MaterialApp(
      theme: platform == null ? null : ThemeData(platform: platform),
      home: const AiHomePage(),
    ),
  );
}

/// 产物 JSON（详情页 `GET /api/media/{id}` 的返回形状）。
Map<String, dynamic> _mediaJson(int id) => {
  'id': id,
  'kind': 'IMAGE',
  'title': '产物 $id',
  'originalName': 'media-$id.png',
  'storedName': 'media-$id.png',
  'sizeBytes': 100,
  'width': 1024,
  'height': 1024,
  'favorite': false,
  'nsfw': false,
  'hasWorkflow': false,
  'fileUrl': '/api/media/$id/file',
  'thumbUrl': '/api/media/$id/thumb',
  'collectionSize': 1,
};

/// 产物详情用的假库（只回答 `GET /api/media/{id}`）。
///
/// 记下请求路径，用例据此断言详情页**没有**按 `collectionId` 去列画廊集合。
Future<LibraryStore> _libraryStore(List<String> calls) async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final client = MockClient((request) async {
    calls.add(
      '${request.method} ${request.url.path}'
      '${request.url.hasQuery ? '?${request.url.query}' : ''}',
    );
    final match = RegExp(r'^/api/media/(\d+)$').firstMatch(request.url.path);
    if (match != null) {
      final id = int.parse(match.group(1)!);
      return http.Response(
        jsonEncode(_mediaJson(id)),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    return http.Response('{"error":"not found"}', 404);
  });
  return LibraryStore(
    settings,
    api: ApiClient(settings.baseUrl, client: client),
  );
}

void main() {
  disableDetailWindowsForTest();
  // 纯 dart 用例也要用 SharedPreferences 的 mock（草稿 / 上次模型记录）
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('(a) 右侧栏列出后端的 skills：来源徽标 + 删除打到 DELETE /api/ai/skills/{name}', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder()
      ..skills = [
        _skill(
          'anima-prompt',
          description: '把需求转成 Anima 优化提示词',
          source: 'builtin',
        ),
        _skill('my-skill', description: '我自己写的', source: 'user'),
        _skill(
          'broken-skill',
          description: '格式不对',
          validationError: 'frontmatter 缺少 description',
        ),
      ];

    await tester.pumpWidget(await _homePage(rec));
    await tester.pumpAndSettle();

    // 侧栏只留一张卡片 + 跳转按钮（列表在独立窗口里，2026-12-08）
    expect(find.text('anima-prompt'), findsNothing);
    expect(find.text('Skills'), findsOneWidget);
    expect(find.text('3 个'), findsOneWidget);

    await tester.tap(find.byKey(const Key('ai-skills-open')));
    await tester.pumpAndSettle();
    expect(find.text('搜索 Skill（名称 / 说明）'), findsOneWidget);

    // 后端返回什么就显示什么（不是硬编码的 7 条占位目录）
    expect(find.text('anima-prompt'), findsOneWidget);
    expect(find.text('my-skill'), findsOneWidget);
    expect(find.text('broken-skill'), findsOneWidget);
    expect(find.text('内置'), findsOneWidget);
    expect(find.text('用户'), findsNWidgets(2));
    // 不合法的那条要标出来（不静默忽略）
    expect(find.textContaining('格式不合法'), findsOneWidget);

    // 搜索：只留命中的那条（描述也参与匹配）
    await tester.enterText(find.byType(TextField).first, '格式不对');
    await tester.pumpAndSettle();
    expect(find.text('broken-skill'), findsOneWidget);
    expect(find.text('my-skill'), findsNothing);

    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();

    // 内置条目没有删除按钮，仅自定义来源有
    expect(find.byTooltip('删除 Skill'), findsNWidgets(2));

    await tester.tap(find.byTooltip('删除 Skill').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('删除 Skill「broken-skill」？'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(rec.calls, contains('DELETE /api/ai/skills/broken-skill'));
    expect(
      find.text('broken-skill'),
      findsNothing,
      reason: '删完要重新拉列表，不能还留在界面上',
    );
    expect(find.text('my-skill'), findsOneWidget);
  });

  testWidgets('(a2) skills 投放口：显示后端给的绝对路径，没有「从 DSH 导入」按钮', (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder()
      ..skills = [_skill('anima-prompt', source: 'builtin')];
    await tester.pumpWidget(await _homePage(rec));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('ai-skills-open')));
    await tester.pumpAndSettle();

    // 该按钮已移除
    expect(find.text('从 DSH 导入'), findsNothing);
    expect(rec.calls.any((c) => c.contains('import-dsh')), isFalse);

    // 投放口路径需可见（说明复制位置），并提供打开 / 复制两个入口
    expect(find.textContaining(r'D:\ComfyHub\storage\ai\skills'), findsWidgets);
    expect(find.text('打开文件夹'), findsOneWidget);
    expect(find.text('复制路径'), findsOneWidget);

    // 往目录里拷了东西之后：点刷新 = 重新扫描 + 自动登记
    rec.rescanRegistered = 1;
    await tester.tap(find.byTooltip('重新扫描 Skills 投放口'));
    await tester.pumpAndSettle();
    expect(rec.calls, contains('POST /api/ai/skills/rescan'));
    expect(
      find.textContaining('自动登记 1 个'),
      findsWidgets,
      reason: '要如实说这次自动登记了什么',
    );
  });

  testWidgets('(a3) 长期记忆：侧栏只显示条数，管理页能改 / 加一条 / 清空', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder()..memory = '- 用户偏好 4:3 画幅\n- 出图统一用 Anima';
    await tester.pumpWidget(await _homePage(rec));
    await tester.pumpAndSettle();

    // 侧栏卡片：标题 + 条数 + 跳转按钮，不展开、不显示正文
    expect(find.text('长期记忆'), findsOneWidget);
    expect(find.text('2 条'), findsOneWidget);
    expect(
      find.textContaining('用户偏好 4:3 画幅'),
      findsNothing,
      reason: '侧栏常驻屏幕，记忆正文（偏好与上下文）不应显示在其上',
    );

    // 跳转到管理页：列表视图默认可见
    await tester.tap(find.byKey(const Key('ai-memory-open')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('memory.md'),
      findsWidgets,
      reason: '要告诉用户真源文件在哪',
    );
    expect(
      find.text('2 / 100 条'),
      findsOneWidget,
      reason: '要能看出条数占用（用户要求条数可控）',
    );

    // 整篇编辑是另一个模式：切过去才能改全文 → 保存 → PUT 出去的正文就是改过的
    await tester.tap(find.text('整篇编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, '- 用户偏好 4:3 画幅\n- 出图统一用 Anima'),
      '- 只保留这一条',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(rec.calls, contains('PUT /api/ai/memory'));
    expect(rec.memory, '- 只保留这一条');
    expect(find.text('1 / 100 条'), findsOneWidget, reason: '页面上的条数要跟着刷新');

    // 再加一条：走 POST /memory/entries
    await tester.enterText(
      find.widgetWithText(TextField, '例如 交付一律 16:9、带字幕'),
      '交付 16:9',
    );
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(rec.memoryAdded, ['交付 16:9']);
    expect(rec.memory, contains('交付 16:9'));

    // 列表中需同时出现（否则会显示为未添加）
    expect(find.textContaining('交付 16:9'), findsWidgets);

    // 清空要先确认
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.text('清空长期记忆？'), findsOneWidget);
    await tester.tap(find.text('清空').last);
    await tester.pumpAndSettle();
    expect(rec.calls, contains('DELETE /api/ai/memory'));
    expect(rec.memory, isEmpty);
  });

  testWidgets('(a3b) 长期记忆：能按关键词搜、单条删与批量删（用户要求：条数多了也好查好删）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder()
      ..memory =
          '- [2026-09-10] 画幅一律 4:3\n- [2026-09-11] 出图用 Anima 模型\n- [2026-09-12] 交付带字幕';
    await tester.pumpWidget(await _homePage(rec));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('ai-memory-open')));
    await tester.pumpAndSettle();

    // 只看管理页里的那几行（侧栏卡片不显示记忆正文）
    Finder inDialog(Finder f) => find.descendant(
      of: find.byType(Scaffold).last,
      matching: f,
    );

    // 日期前缀只是给人看时间用的，列表里剥掉（不然后缀里全是方括号，正文反而看不见）
    expect(inDialog(find.text('画幅一律 4:3')), findsOneWidget);
    expect(inDialog(find.textContaining('[2026-09-10]')), findsNothing);

    // 搜索：只剩匹配的那条
    await tester.enterText(
      find.widgetWithText(TextField, '搜索记忆（按关键词过滤）'),
      '字幕',
    );
    await tester.pumpAndSettle();
    expect(inDialog(find.text('交付带字幕')), findsOneWidget);
    expect(
      inDialog(find.text('画幅一律 4:3')),
      findsNothing,
      reason: '搜索要真的过滤掉不匹配的条目',
    );

    // 清空搜索 → 三条都在
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(inDialog(find.text('画幅一律 4:3')), findsOneWidget);

    // 单条删除（每行那个小垃圾桶）：删中间的 → 发出去的就是下标 1
    await tester.tap(find.byTooltip('删掉这一条').at(1));
    await tester.pumpAndSettle();
    expect(rec.memoryDeleted, [
      [1],
    ]);
    expect(rec.memory, contains('画幅一律 4:3'));
    expect(rec.memory, isNot(contains('Anima')));

    // 批量删除：勾两条 → 删除选中（先确认）
    await tester.tap(find.byType(Checkbox).at(0));
    await tester.tap(find.byType(Checkbox).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('删除选中'));
    await tester.pumpAndSettle();
    expect(find.text('删除这 2 条记忆？'), findsOneWidget, reason: '不可逆的批量删除要先确认');
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(rec.memoryDeleted.last, [0, 1]);
    expect(rec.memory, isEmpty);
  });

  /// 长期记忆的**逐条编辑**（2026-12-08 用户要求）：
  /// 改的是原始行（`- [日期] [等级] …`），保存走整篇 PUT，其它条目原样保留。
  testWidgets('(a3c) 管理窗口里逐条编辑记忆：保留日期与证据等级，其它条不动', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder()
      ..memory =
          '- [2026-09-10] [偏好] 画幅一律 4:3\n- [2026-09-11] [实测] 出图用 Anima 模型';
    await tester.pumpWidget(await _homePage(rec));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('ai-memory-open')));
    await tester.pumpAndSettle();

    // 列表里展示去掉 `- [日期]` 前缀的正文；原始行留给编辑框。
    expect(find.textContaining('画幅一律 4:3'), findsOneWidget);
    await tester.tap(find.byTooltip('编辑这条记忆').last);
    await tester.pumpAndSettle();

    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(
      tester.widget<TextField>(field).controller?.text,
      contains('[2026-09-11]'),
      reason: '编辑框里是**原始行**，不能把日期 / 等级 / 证据剥掉',
    );
    await tester.enterText(
      field,
      '- [2026-09-11] [实测] 出图统一用 Anima v2 [证据: #2280]',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(rec.calls, contains('PUT /api/ai/memory'));
    expect(
      rec.memory,
      contains('- [2026-09-11] [实测] 出图统一用 Anima v2 [证据: #2280]'),
    );
    expect(
      rec.memory,
      contains('- [2026-09-10] [偏好] 画幅一律 4:3'),
      reason: '只改选中的那一条，其它条目要原样保留',
    );
  });

  /// 2026-12-23：「待复核」只说事实 —— 日期、内容、证据，动作是「确认」「删掉」；
  /// 不显示"这是 AI 记的、还没核过"这类话。
  testWidgets('(a3d) 待复核：显示日期 / 内容 / 证据，确认后离列，删掉后消失', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder()
      ..memory =
          '- [2026-12-22] [实测] 四句台词逐字正确 [证据: #3434, promptId 3458]\n'
          '- [2026-12-21] [偏好] 用户偏好竖幅 [证据: 用户说：竖幅]'
      ..memoryReview = [
        {
          'index': 0,
          'date': '2026-12-22',
          'kind': '实测',
          'content': '四句台词逐字正确',
          'evidence': '#3434, promptId 3458',
        },
        {
          'index': 1,
          'date': '2026-12-21',
          'kind': '偏好',
          'content': '用户偏好竖幅',
          'evidence': '用户说：竖幅',
        },
      ];
    await tester.pumpWidget(await _homePage(rec));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ai-memory-open')));
    await tester.pumpAndSettle();

    // 默认「全部」不显示待复核行；切过去才出现。
    expect(find.text('四句台词逐字正确'), findsNothing);
    await tester.tap(find.text('待复核'));
    await tester.pumpAndSettle();
    expect(find.text('四句台词逐字正确'), findsOneWidget);
    expect(find.text('2026-12-22'), findsOneWidget);
    expect(find.text('证据：#3434, promptId 3458'), findsOneWidget);
    expect(find.textContaining('还没核过'), findsNothing);
    expect(find.textContaining('AI 记的'), findsNothing);

    // 确认第一条 → 发出下标 0，离列；第二条还在。
    await tester.tap(find.text('确认').first);
    await tester.pumpAndSettle();
    expect(rec.memoryConfirmed, [
      [0],
    ]);
    expect(find.text('四句台词逐字正确'), findsNothing);
    expect(find.text('用户偏好竖幅'), findsOneWidget);

    // 删掉剩下那条 → 发出下标 1，列表清空。
    await tester.tap(find.text('删掉').first);
    await tester.pumpAndSettle();
    expect(rec.memoryDeleted.last, [1]);
    expect(find.text('没有待复核的记忆。'), findsOneWidget);
  });

  testWidgets('(b) tool.requested / tool.completed 事件生成可见的工具卡（预览默认折叠）', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"好的，"}') +
        _sse(
          4,
          'tool.requested',
          '{"runId":"r1","callId":"call-1","name":"read_file",'
              '"arguments":"{\\"path\\":\\"a.md\\"}","reason":"先读一下 a.md",'
              '"approval":"not_required"}',
        ) +
        _sse(5, 'tool.started', '{"callId":"call-1","name":"read_file"}') +
        _sse(
          6,
          'tool.completed',
          '{"callId":"call-1","name":"read_file","elapsedMs":42,"preview":"# 标题\\n正文"}',
        ) +
        _sse(
          7,
          'message.completed',
          '{"messageId":"a1","text":"好的，我看一下文件。","steps":1,"parts":['
              '{"type":"text","text":"好的，我看一下文件。"},'
              '{"type":"tool_call","toolCallId":"call-1","jsonPayload":{"name":"read_file","arguments":"{\\"path\\":\\"a.md\\"}","reason":"先读一下 a.md"}},'
              '{"type":"tool_result","toolCallId":"call-1","text":"# 标题\\n正文","jsonPayload":{"name":"read_file","ok":true,"elapsedMs":42,"approval":"approved"}}'
              ']}',
        ) +
        _sse(8, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(
      await _homePage(
        rec,
        sse: sse,
        assistantParts: [
          {'type': 'text', 'text': '好的，我看一下文件。'},
          {
            'type': 'tool_call',
            'toolCallId': 'call-1',
            'jsonPayload': {
              'name': 'read_file',
              'arguments': '{"path":"a.md"}',
              'reason': '先读一下 a.md',
            },
          },
          {
            'type': 'tool_result',
            'toolCallId': 'call-1',
            'text': '# 标题\n正文',
            'jsonPayload': {
              'name': 'read_file',
              'ok': true,
              'elapsedMs': 42,
              'approval': 'approved',
            },
          },
        ],
      ),
    );
    await tester.pumpAndSettle();

    // 发一条消息把 Run 跑起来，SSE 里才有工具事件
    await tester.enterText(find.byType(TextField).first, '看看 a.md');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 工具卡：**模型写的调用原因**当标题 + 状态 + 耗时；用途/机器名退到副标题。
    expect(find.text('先读一下 a.md'), findsOneWidget);
    expect(
      find.byKey(const Key('ai-tool-card-a2ui-surface')),
      findsOneWidget,
      reason: '普通工具卡正文要走 A2UI 受控目录',
    );
    expect(find.textContaining('读取文件 · read_file'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    // 状态色是**语义色**：完成固定用 `AppColors.success`（绿），不是主色 ——
    // 主色跟着系统强调色走，用它画"已完成"会让同一件事在不同机器上换颜色。
    final toolTheme = Theme.of(tester.element(find.text('已完成')));
    final okChip = tester.widget<Text>(find.text('已完成'));
    expect(okChip.style?.color, AppColors.ofTheme(toolTheme).success);
    expect(okChip.style?.color, isNot(toolTheme.colorScheme.primary));
    expect(find.text('42 ms'), findsOneWidget);
    // 结果预览默认折叠
    expect(find.textContaining('# 标题'), findsNothing);

    await tester.tap(find.byTooltip('展开 先读一下 a.md 的结果'));
    await tester.pumpAndSettle();
    expect(find.textContaining('# 标题'), findsWidgets);
    // 参数 / 结果各占一块；成功调用没有第三块「说明」
    expect(find.text('调用参数'), findsOneWidget);
    expect(find.text('调用结果'), findsOneWidget);
    expect(find.text('说明'), findsNothing);
    // 参数缩进成多行，不再是压成一行的原始 JSON
    expect(find.textContaining('"path": "a.md"'), findsOneWidget);
  });

  testWidgets('(b1) 工具卡：失败原因放第三块「说明」，不冒充结果', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final parts = [
      {
        'type': 'tool_call',
        'toolCallId': 'c1',
        'jsonPayload': {
          'name': 'write_file',
          'arguments': '{"path":"a.md","content":"x"}',
          'reason': '写个文件',
        },
      },
      {
        'type': 'tool_result',
        'toolCallId': 'c1',
        'text': '缺少参数 path',
        'jsonPayload': {
          'name': 'write_file',
          'ok': false,
          'code': 'INVALID_ARGUMENT',
          'approval': 'approved',
        },
      },
    ];
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'message.completed',
          '{"messageId":"a1","text":"写完了。","steps":1,'
              '"parts":${jsonEncode(parts)}}',
        ) +
        _sse(4, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '写个文件');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('展开 写个文件 的结果'));
    await tester.pumpAndSettle();

    expect(find.text('调用参数'), findsOneWidget);
    expect(find.text('调用结果'), findsOneWidget);
    expect(find.text('说明'), findsOneWidget);
    expect(find.textContaining('缺少参数 path'), findsWidgets);
    expect(
      find.text('INVALID_ARGUMENT'),
      findsOneWidget,
      reason: '错误码要如实放在说明里',
    );
    // 失败固定用 error 角色（不从种子色派生），换强调色也不会变成别的颜色
    final failTheme = Theme.of(tester.element(find.text('失败')));
    expect(
      tester.widget<Text>(find.text('失败')).style?.color,
      failTheme.colorScheme.error,
    );
  });

  // 现象（截图）：工具卡标题还有空间，却只显示半句即被省略号截断，
  // 右侧空着一大块；展开键还被推到行的最右端，离耗时很远。
  // 根因：标题是 `Flexible(flex: 1)`，后面还跟着 `Spacer(flex: 1)` ——
  // 剩余空间按 1:1 分给两者，标题最多只能用一半。
  testWidgets('(b2) 工具卡标题用满整行，展开键紧挨耗时', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 长到任何宽度都放不下：标题必然被省略号截断，但**截断点**应在行的右端。
    const reason =
        '取最近那次成功运行的 API 图，读出提示词输入与画幅节点的实际取值，'
        '再按 2:3 的比例核对一遍可用选项与 megapixels 范围，'
        '最后把参数覆盖到本次提交里，确认没有漏掉任何一个必填项';
    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'tool.requested',
          jsonEncode({
            'runId': 'r1',
            'callId': 'c1',
            'name': 'comfy_get_run',
            'arguments': '{"id":1560}',
            'reason': reason,
            'approval': 'not_required',
          }),
        ) +
        _sse(4, 'tool.started', '{"callId":"c1","name":"comfy_get_run"}') +
        _sse(
          5,
          'tool.completed',
          jsonEncode({
            'callId': 'c1',
            'name': 'comfy_get_run',
            'elapsedMs': 137,
            'preview': '{"prompt":{}}',
          }),
        ) +
        _sse(
          6,
          'message.completed',
          jsonEncode({
            'messageId': 'a1',
            'text': '读完了。',
            'steps': 1,
            'parts': [
              {'type': 'text', 'text': '读完了。'},
              {
                'type': 'tool_call',
                'toolCallId': 'c1',
                'jsonPayload': {
                  'name': 'comfy_get_run',
                  'arguments': '{"id":1560}',
                  'reason': reason,
                },
              },
              {
                'type': 'tool_result',
                'toolCallId': 'c1',
                'text': '{"prompt":{}}',
                'jsonPayload': {
                  'name': 'comfy_get_run',
                  'ok': true,
                  'elapsedMs': 137,
                  'approval': 'approved',
                },
              },
            ],
          }),
        ) +
        _sse(7, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '读一下那次运行');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    final title = find.text(reason);
    final elapsed = find.text('137 ms');
    final chevron = find.descendant(
      of: find.byTooltip('展开 $reason 的结果'),
      matching: find.byIcon(Icons.expand_more),
    );
    expect(title, findsOneWidget);
    expect(elapsed, findsOneWidget);
    expect(chevron, findsOneWidget);

    /// 同一个界面上量两档宽度：桌面端要"标题用满整行"，手机端不许溢出、
    /// 展开键同样要贴着耗时。
    ///
    /// 手机端不量标题占比：360 宽时状态徽标 + 耗时本来就占掉小半行，
    /// 占比阈值在那档宽度下没有判别力（能区分的是"展开键被推到另一端"）。
    void expectHeader(String where, {double? minTitleShare}) {
      final titleRect = tester.getRect(title);
      final elapsedRect = tester.getRect(elapsed);
      final chevronRect = tester.getRect(chevron);
      final rowWidth = chevronRect.right - titleRect.left;
      expect(
        chevronRect.left - elapsedRect.right,
        lessThan(12),
        reason: '$where：展开键要紧挨耗时，不能被推到行的另一端',
      );
      if (minTitleShare != null) {
        expect(
          titleRect.width,
          greaterThan(rowWidth * minTitleShare),
          reason: '$where：标题要用满扣掉状态 / 耗时 / 展开键之后的整行宽度',
        );
      }
      expect(tester.takeException(), isNull);
    }

    expectHeader('桌面端', minTitleShare: 0.6);

    // 窄屏（手机）不许溢出，展开键同样要贴着耗时。
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    expectHeader('手机端');
  });

  testWidgets('(e3) 回复末尾贴出「生成的产物」画廊入口卡（用户建议 ⑤）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"跑好了。"}') +
        _sse(
          4,
          'tool.requested',
          '{"callId":"call-s","name":"comfy_submit","arguments":"{\\"promptId\\":7}",'
              '"approval":"approved"}',
        ) +
        _sse(5, 'tool.started', '{"callId":"call-s","name":"comfy_submit"}') +
        _sse(
          6,
          'tool.completed',
          '{"callId":"call-s","name":"comfy_submit","elapsedMs":9000,"preview":"完成",'
              '"result":{"promptId":7,"status":"success","mediaIds":[31,32],"mediaCount":2}}',
        ) +
        _sse(
          7,
          'message.completed',
          '{"messageId":"a1","text":"跑好了。","steps":1}',
        ) +
        _sse(8, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '帮我跑一张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 后端确认入库了两个产物：回复末尾要有入口卡（不是靠模型在正文里嘴上说）
    expect(find.text('生成的产物（2）'), findsOneWidget);
    expect(find.text('查看详情'), findsOneWidget);
  });

  testWidgets('(e3b) 产物卡列出全部缩略图，不只前 6 张（2026-11-09）', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    const ids = [31, 32, 33, 34, 35, 36, 37];
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"跑好了。"}') +
        _sse(
          4,
          'tool.requested',
          '{"callId":"call-s","name":"comfy_submit","arguments":"{\\"promptId\\":7}",'
              '"approval":"approved"}',
        ) +
        _sse(5, 'tool.started', '{"callId":"call-s","name":"comfy_submit"}') +
        _sse(
          6,
          'tool.completed',
          '{"callId":"call-s","name":"comfy_submit","elapsedMs":9000,"preview":"完成",'
              '"result":{"promptId":7,"status":"success",'
              '"mediaIds":[31,32,33,34,35,36,37],"mediaCount":7}}',
        ) +
        _sse(
          7,
          'message.completed',
          '{"messageId":"a1","text":"跑好了。","steps":1}',
        ) +
        _sse(8, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我跑七张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.text('生成的产物（7）'), findsOneWidget);
    // 此前为 `take(6)`：第 7 张不会出现在卡片上
    for (final id in ids) {
      expect(
        find.byKey(ValueKey('produced-media-$id')),
        findsOneWidget,
        reason: '产物 #$id 的缩略图要在卡里',
      );
    }
  });

  testWidgets('(e3c) 点工作台产物缩略图：详情只在这一批里切换，不进画廊的分组', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"跑好了。"}') +
        _sse(
          4,
          'tool.requested',
          '{"callId":"call-s","name":"comfy_submit","arguments":"{\\"promptId\\":7}",'
              '"approval":"approved"}',
        ) +
        _sse(5, 'tool.started', '{"callId":"call-s","name":"comfy_submit"}') +
        _sse(
          6,
          'tool.completed',
          '{"callId":"call-s","name":"comfy_submit","elapsedMs":9000,"preview":"完成",'
              '"result":{"promptId":7,"status":"success","mediaIds":[31,32],"mediaCount":2}}',
        ) +
        _sse(
          7,
          'message.completed',
          '{"messageId":"a1","text":"跑好了。","steps":1}',
        ) +
        _sse(8, 'run.completed', '{"runId":"r1"}');

    final calls = <String>[];
    final library = await _libraryStore(calls);
    addTearDown(library.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryStore>.value(
        value: library,
        child: await _homePage(rec, sse: sse),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我跑两张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    final thumbnail = find.byKey(const ValueKey('produced-media-31'));
    expect(thumbnail, findsOneWidget);
    await tester.ensureVisible(thumbnail);
    await tester.pumpAndSettle();
    await tester.tap(thumbnail);
    await tester.pumpAndSettle();

    expect(find.byType(MediaDetailPage), findsOneWidget);
    // 两张的批次：点第 1 张，计数就该是 1 / 2，而不是它所在画廊集合的成员数
    expect(
      find.text('1 / 2'),
      findsOneWidget,
      reason: '详情页要按工作台的这一批产物算数量，不能按画廊分组',
    );
    expect(
      calls.where((c) => c.contains('collectionId=')),
      isEmpty,
      reason: '从工作台产物卡进来时不该再去列画廊集合成员',
    );
  });

  // 现象："更新长期记忆之后，侧边栏没有立即刷新状态"。
  //
  // 后端 `remember` 工具**直接写 memory.md**，前端右侧栏读取 `store.memory`
  // （启动时拉取一次）。Run 期间没有 `memory` 事件，也没有其他位置重新拉取 ——
  // 因此记录一条后，面板上的条数/预览保持旧值，需切换页面才更新。
  // 处理：`tool.completed` 中识别 remember 后静默重拉一次。
  testWidgets('(e5) AI 用 remember 写完长期记忆，右侧栏当场刷新（用户 bug）', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    // 记住之前：面板是 "0 条"
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"好，我记住了。"}') +
        _sse(
          4,
          'tool.requested',
          '{"callId":"call-m","name":"remember","arguments":"{\\"content\\":\\"画幅一律 4:3\\"}",'
              '"approval":"not_required"}',
        ) +
        _sse(5, 'tool.started', '{"callId":"call-m","name":"remember"}') +
        // 真后端在这一刻 memory.md 已经写完了（工具先落盘、后发事件），
        // 所以假后端在事件发出前就把内容改掉 —— 事件本身**不带**记忆正文。
        _sse(
          6,
          'tool.completed',
          '{"callId":"call-m","name":"remember","elapsedMs":3,"preview":"已记住",'
              '"result":{"entryCount":1,"maxEntries":100}}',
        ) +
        _sse(
          7,
          'message.completed',
          '{"messageId":"a1","text":"好，我记住了。","steps":1}',
        ) +
        _sse(8, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();

    expect(find.text('长期记忆'), findsOneWidget);
    expect(find.text('0 条'), findsOneWidget, reason: '记住之前是空的');
    expect(
      rec.calls.where((c) => c == 'GET /api/ai/memory').length,
      1,
      reason: '只在进页面时拉过一次',
    );

    // 模拟"工具已经把 memory.md 写了"（真后端在发 tool.completed 之前就落盘了）
    rec.memory = '- [2026-09-20] 画幅一律 4:3';

    await tester.enterText(find.byType(TextField).first, '记住我喜欢 4:3');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 关键断言：不用切页面、不用手动刷新，条数当场跟上（面板上不印正文，只认条数）
    expect(find.text('1 条'), findsOneWidget, reason: 'AI 记完一条，面板条数必须当场变');
    expect(
      find.textContaining('画幅一律 4:3'),
      findsNothing,
      reason: '面板上不印记忆正文（用户建议 2026-09-20）',
    );
    expect(
      rec.calls.where((c) => c == 'GET /api/ai/memory').length,
      greaterThan(1),
      reason: '必须真的重新拉了一次记忆（不是界面自己瞎猜一个条数）',
    );
  });

  testWidgets('(e4) 右侧栏显示 ComfyUI 实时进度（用户"其他建议"第 1 条）', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      await _homePage(
        rec,
        comfyJobs: {
          'queueRunning': 1,
          'queuePending': 2,
          'comfyReachable': true,
          'runningLabel': '雨夜霓虹',
          'current': {
            'promptId': 'p-1',
            'state': 'running',
            'value': 12,
            'max': 30,
            'percent': 40,
            'nodeId': '9',
            'nodeName': 'KSampler',
          },
          'submissions': [
            {
              'promptId': 'p-1',
              'submittedBy': 'ai',
              'title': '赛博朋克少女',
              'status': 'running',
              'elapsedMs': 12000,
              'mediaIds': <Object>[],
              // 后端从 ComfyUI 的 WS 帧里拿到的真实进度（value/max 都是 ComfyUI 自己发的）
              'progress': {
                'promptId': 'p-1',
                'state': 'running',
                'value': 12,
                'max': 30,
                'percent': 40,
                'nodeId': '9',
                'nodeName': 'KSampler',
              },
            },
          ],
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('实时进度'), findsOneWidget);
    expect(
      find.byKey(const Key('ai-comfy-progress-a2ui-surface')),
      findsOneWidget,
      reason: '实时进度卡正文要走 A2UI 受控目录',
    );
    expect(find.textContaining('正在生成「雨夜霓虹」'), findsOneWidget);
    expect(find.textContaining('赛博朋克少女'), findsWidgets);
    // ★ **当前步骤 + 百分比**均需可见，不只显示进行中
    expect(find.textContaining('正在执行 KSampler（12/30）'), findsOneWidget);
    expect(find.textContaining('40%'), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator).first,
    );
    expect(bar.value, closeTo(0.4, 0.001));
    // 进度是真的打到了后端那个接口（不是界面自己编的）
    expect(rec.calls.any((c) => c.contains('/api/capture/jobs')), isTrue);
    // 队列数只在实时进度卡上说一次：ComfyUI 卡不再重复「运行中 / 等待中」。
    for (final label in const ['运行中', '等待中']) {
      expect(
        find.descendant(
          of: find.byKey(const Key('ai-panel-card-comfy')),
          matching: find.text(label),
        ),
        findsNothing,
        reason: '「$label」只留在实时进度卡上',
      );
    }
  });

  testWidgets('(e4b) 后端只给了节点、没给 value/max → 不画假百分比，如实说进度未知', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      await _homePage(
        rec,
        comfyJobs: {
          'queueRunning': 1,
          'comfyReachable': true,
          'submissions': [
            {
              'promptId': 'p-2',
              'title': '没有采样步数的那种',
              'status': 'running',
              'mediaIds': <Object>[],
              // 只有 executing 帧（知道在哪个节点），没有 progress/progress_state 帧
              'progress': {
                'promptId': 'p-2',
                'state': 'running',
                'nodeId': '9',
              },
            },
          ],
        },
      ),
    );
    // ⚠ 这里**不能** pumpAndSettle：进度未知时界面用的是**不确定态**进度条，
    // 它一直在动 —— pumpAndSettle 会等"再没有帧要画"，于是必然超时。
    // 这不是产品缺陷，是用例得按"有持续动画的页面"来推进。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    // 节点名没登记过 → 只说节点 id，**不编名字**
    expect(find.textContaining('正在执行 节点 9'), findsOneWidget);
    // 百分比整键缺席 → 不确定态进度条（value == null），绝不当 0%
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator).first,
    );
    expect(bar.value, isNull);
    expect(find.textContaining('0%'), findsNothing);
  });

  // 用户："允许我在我们软件直接中断当前在运行的 comfy 任务，在生成进度卡片里给一个停止按钮。"
  testWidgets('(e4-停止) 实时进度卡上的「停止」真的打到 ComfyUI 中断接口', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      await _homePage(
        rec,
        comfyJobs: {
          'queueRunning': 1,
          'queuePending': 0,
          'comfyReachable': true,
          'runningLabel': '雨夜霓虹',
          'submissions': [
            {
              'promptId': 'p-1',
              'title': '赛博朋克少女',
              'status': 'running',
              'elapsedMs': 12000,
              'mediaIds': <Object>[],
            },
          ],
        },
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const Key('comfy-stop-button'));
    expect(button, findsOneWidget, reason: '有任务在跑时卡片上要有停止按钮');
    // 与其它卡片的动作同一套：只有图标、不带文字、同尺寸、右缘对齐。
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-comfy-progress-a2ui-surface')),
        matching: find.text('停止'),
      ),
      findsNothing,
      reason: '停止是图标按钮，不再带文字',
    );
    final stopRect = tester.getRect(button);
    final refreshRect = tester.getRect(
      find.byKey(const Key('ai-comfy-refresh')),
    );
    expect(stopRect.size, refreshRect.size, reason: '与其它卡的动作同尺寸');
    expect(
      stopRect.right,
      closeTo(refreshRect.right, 0.001),
      reason: '与其它卡的动作落在同一条右缘',
    );
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(
      rec.calls,
      contains('POST /api/capture/interrupt'),
      reason: '停止必须是后端转发给 ComfyUI 的真动作，不能只改界面状态',
    );
    expect(find.text('已让 ComfyUI 停止当前任务。'), findsOneWidget);
  });

  // 现象（截图）：右侧栏「实时进度」中名称、当前步骤均只有一行，
  // 「正在执行 自定义采样器（高级）（7/8…」被截掉，后面的百分比也看不到；
  // 最近提交那行更是只剩「test · …」。
  // 根因：名字与"状态 · 耗时 · 产物数"挤在同一个 `Row` 里，步骤只给了一行。
  testWidgets('(e4c) 实时进度：名字与当前步骤可以折行，不截掉关键信息', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 长到一行放不下（右侧栏只有三百来像素宽）。
    const title =
        '赛博朋克少女与雨夜霓虹 city_pop 4k 超清（第二阶段·细化）'
        '· 参考图三张 · 高分辨率修复';
    final rec = _Recorder();
    await tester.pumpWidget(
      await _homePage(
        rec,
        comfyJobs: {
          'queueRunning': 1,
          'comfyReachable': true,
          'runningLabel': '雨夜霓虹',
          'submissions': [
            {
              'promptId': 'p-1',
              'title': title,
              'status': 'running',
              'elapsedMs': 66000,
              'mediaIds': <Object>[],
              'progress': {
                'promptId': 'p-1',
                'state': 'running',
                'value': 7,
                'max': 8,
                'percent': 40,
                'nodeId': '9',
                'nodeName': '自定义采样器（高级）K采样',
              },
            },
          ],
        },
      ),
    );
    await tester.pumpAndSettle();

    // 内容宽度 = 进度条宽度（它与上面几行同宽）。
    final contentWidth = tester
        .getSize(find.byType(LinearProgressIndicator).first)
        .width;
    // 名字独占整行：旧布局里它和右侧"生成中 · 1.1 分钟"挤一行，只剩约六成。
    expect(
      tester.getRect(find.text(title)).width,
      greaterThan(contentWidth * 0.95),
      reason: '名字要占满整行，不能为了给状态腾地方而截成半句',
    );
    // 步骤名 + 步数 + 百分比一整个 `Text`：两行内必须全部画出来。
    final stepText = find.textContaining('正在执行 自定义采样器（高级）K采样');
    expect(stepText, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(stepText).didExceedMaxLines,
      isFalse,
      reason: '步骤与百分比不许停在半句（旧布局只有一行，必然截断）',
    );
    expect(find.textContaining('40%'), findsOneWidget);
    expect(find.textContaining('生成中'), findsOneWidget);
    expect(find.textContaining('1.1 分钟'), findsOneWidget);
  });

  testWidgets(
    '(c) approval=pending 时出「批准 / 拒绝」，批准 POST /api/ai/tool-calls/{id}/approve',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final rec = _Recorder();
      final sse =
          _sse(1, 'run.started', '{"runId":"r1"}') +
          _sse(2, 'message.started', '{"messageId":"a1"}') +
          _sse(
            3,
            'tool.requested',
            '{"runId":"r1","callId":"call-9","name":"write_file",'
                '"arguments":"{\\"path\\":\\"x.txt\\"}","approval":"pending"}',
          );

      await tester.pumpWidget(await _homePage(rec, sse: sse));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '写个文件');
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();

      expect(find.text('write_file'), findsOneWidget);
      expect(find.text('待批准'), findsOneWidget);
      expect(find.text('批准'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.textContaining('在等你的批准'), findsOneWidget);

      await tester.tap(find.text('批准'));
      // 批准后卡片进入「运行中」（真的在转圈），所以这里不能用 pumpAndSettle
      await tester.pump(const Duration(milliseconds: 400));

      expect(rec.calls, contains('POST /api/ai/tool-calls/call-9/approve'));
      expect(find.text('运行中'), findsOneWidget, reason: '批准生效后就该进入运行中');
    },
  );

  testWidgets('(c2) 点晚了（accepted=false）如实告知，不假装成功', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'tool.requested',
          '{"runId":"r1","callId":"call-9","name":"write_file","arguments":"{}","approval":"pending"}',
        );

    SharedPreferences.setMockInitialValues({});
    final settings = SettingsStore();
    await settings.load();
    final store = AiWorkspaceStore(
      api: AiApiClient(
        settings.baseUrl,
        client: _backend(rec, sse: sse, approvalAccepted: false),
      ),
    );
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

    await tester.enterText(find.byType(TextField).first, '写个文件');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('批准'));
    await tester.pumpAndSettle();

    expect(store.notice, contains('没有生效'));
    expect(find.textContaining('没有生效'), findsOneWidget);
  });

  testWidgets('(b2) reasoning.delta 累积成折叠的「思考过程」', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    // 思考正文写得比折叠摘要（160 字）长：这样才能断言"折叠时只给摘要、展开后才有全文"
    final filler = '先看需求，再定风格。' * 20;
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'reasoning.delta', '{"messageId":"a1","text":"$filler"}') +
        _sse(4, 'reasoning.delta', '{"messageId":"a1","text":"尾巴结论。"}') +
        _sse(5, 'text.delta', '{"messageId":"a1","text":"好的"}') +
        _sse(
          6,
          'message.completed',
          '{"messageId":"a1","text":"好的","steps":0}',
        ) +
        _sse(7, 'run.completed', '{"runId":"r1"}');
    // 后端落库后的有序块：思考/正文按流顺序各一块（与 message.completed 之后库里的一致）
    final parts = [
      {'type': 'reasoning', 'text': '$filler尾巴结论。'},
      {'type': 'text', 'text': '好的'},
    ];

    await tester.pumpWidget(
      await _homePage(rec, sse: sse, assistantParts: parts),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '帮我想想');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.text('思考过程'), findsOneWidget);
    expect(find.text('思考过程'), findsOneWidget);
    // 默认折叠：只给一段摘要。生成结束后看的是**开头**（`(b3)` 钉的是"生成中看末尾"），
    // 而摘要固定只显示一行 —— 最后那句"尾巴结论"铺不开。
    final summary = tester.widget<Text>(find.textContaining('先看需求').first);
    expect(summary.maxLines, 1, reason: '收起时摘要固定只显示一行');
    expect(
      summary.overflow,
      TextOverflow.ellipsis,
      reason: '装不下的部分用省略号收尾',
    );
    final summaryRect = tester.getRect(find.textContaining('先看需求').first);
    final reasonRect = tester.getRect(find.textContaining('思考过程').first);
    expect(
      summaryRect.height,
      lessThanOrEqualTo(reasonRect.height * 1.5),
      reason: '收起时摘要只占一行，不许把整段思考铺开',
    );
    await tester.tap(find.text('思考过程'));
    await tester.pumpAndSettle();
    expect(find.textContaining('尾巴结论。'), findsOneWidget);
  });

  testWidgets('(b3) 思考过程在**流式生成中**也是折叠的（用户要求默认自动折叠）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final filler = '先看需求，再定风格。' * 20;
    // 只有思考增量、没有 run.completed：停在"正在生成"这一刻
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'reasoning.delta', '{"messageId":"a1","text":"$filler尾巴结论。"}') +
        _sse(4, 'text.delta', '{"messageId":"a1","text":"好的"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我想想');
    await tester.tap(find.text('发送'));
    // 只推进有限的帧：Run 停在流式过程中
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    expect(find.text('思考中…'), findsOneWidget, reason: '流式中要有明确的进行中标记');
    // 流式生成中摘要显示**当前思考的末尾一行**（不是开头）。
    expect(find.textContaining('尾巴结论'), findsWidgets, reason: '生成中要看"现在想到哪了"');
    // 但仍然只显示摘要、没有自动展开整段（展开后会出现完整正文的分块）。
    expect(find.text('思考过程'), findsOneWidget);
    // 点击后仍可查看全文
    await tester.tap(find.text('思考过程'));
    await tester.pumpAndSettle();
    expect(find.textContaining('尾巴结论。'), findsOneWidget);
  });

  testWidgets('(b5) 折叠摘要的长短不许改变气泡宽度（用户 bug 2026-10-25）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    // 停在流式生成中，而且思考的**最后一行很短**（"好。"）。
    //
    // 现象：气泡宽度随折叠摘要的最后一行变化 ——
    // 收起时气泡"按内容收缩"，思考逐行写入，每换一行
    // 气泡右边缘跳动一次。气泡宽度属于版面，不应取决于当前行长度。
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'reasoning.delta',
          '{"messageId":"a1","text":"先看需求，再定风格。\\n再检查一下手。\\n好。"}',
        );

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我想想');
    await tester.tap(find.text('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    expect(find.text('思考中…'), findsOneWidget, reason: '前提：停在流式生成中');
    final list = tester.getRect(find.byKey(const Key('ai-message-list')));
    final bubble = tester.getRect(
      find.byKey(const ValueKey('ai-bubble-a1')).first,
    );
    // 消息区左右各留快速导航的对称留白 → 气泡该占满剩下那一行。
    // 旧行为实测只有 160 宽（缩成摘要最后一行那么宽）。
    expect(
      bubble.width,
      closeTo(list.width - kAiQuickNavGutter * 2, 0.5),
      reason: '气泡宽度不许跟着折叠摘要最后一行长短变（旧行为：缩成「好。」那么宽）',
    );
    expect(bubble.left, closeTo(list.left + kAiQuickNavGutter, 0.5));

    // 展开也不许变宽 —— 展开/收起是同一个面板的两种形态，气泡得留在原地。
    await tester.tap(find.text('思考过程'));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byKey(const ValueKey('ai-bubble-a1')).first).width,
      closeTo(bubble.width, 0.5),
      reason: '展开完整思考后气泡宽度要保持不变',
    );
  });

  testWidgets('(d) 模型选择器懒构建并可按搜索过滤', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(await _homePage(rec, modelCount: 69));
    await tester.pumpAndSettle();

    final store = tester
        .element(find.byType(AiHomePage))
        .read<AiWorkspaceStore>();
    expect(store.models.length, 69);

    // 打开选择器（按钮上就是当前模型名）
    await tester.tap(find.text('模型 00').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('共 69 个模型'), findsOneWidget);

    // 懒构建：69 个模型不能一次全建出来（否则每行 6 个徽标，弹出就卡）
    final built = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(ListTile),
    );
    expect(built.evaluate().length, lessThan(69));

    // 搜索过滤
    await tester.enterText(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      ),
      '模型 42',
    );
    await tester.pumpAndSettle();
    // 只认对话框里的那几行：聊天框和右侧栏也会显示当前模型名
    final inDialog = find.byType(Dialog);
    expect(
      find.descendant(
        of: inDialog,
        matching: find.widgetWithText(ListTile, '模型 42'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: inDialog, matching: find.text('模型 00')),
      findsNothing,
    );

    await tester.tap(
      find.descendant(
        of: inDialog,
        matching: find.widgetWithText(ListTile, '模型 42'),
      ),
    );
    await tester.pumpAndSettle();
    expect(store.selectedModel?.id, 'model-42');
  });

  testWidgets('(e) 工具权限页：默认策略说清楚，逐工具权限改动走 PUT /api/ai/tools/policy', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      MaterialApp(
        home: AiToolsSettingsPage(
          api: AiApiClient('http://127.0.0.1:8080', client: _backend(rec)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认状态要大声、明确
    expect(find.textContaining('其它位置一律拒绝'), findsOneWidget);
    expect(find.textContaining(r'viewer\comfyui'), findsWidgets);
    expect(find.text('写白名单'), findsOneWidget);
    expect(find.text('读白名单'), findsOneWidget);
    // 逐工具权限已经收进子页（工具上百个，摊在主页会拉成几百行）
    expect(find.text('逐工具权限'), findsOneWidget);
    // 附件缓存卡：占用按来源分开显示，且说清"引用的不删 / 没引用的留 7 天"。
    expect(find.text('参考图 / 截图缓存'), findsOneWidget);
    expect(find.textContaining('共 3 张'), findsOneWidget);
    expect(find.textContaining('网络参考图'), findsWidgets);
    expect(find.textContaining('保留 7 天'), findsOneWidget);

    // 进子页：工具清单与下拉都在那里
    final entry = find.text('逐工具权限');
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('read_file'), findsOneWidget);
    expect(find.text('load_skill'), findsOneWidget);

    // 把 read_file 改成「拒绝」→ 立刻 PUT
    final dropdown = find.byType(DropdownButton<String>).first;
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('拒绝').last);
    await tester.pumpAndSettle();

    expect(rec.lastPolicyPut, contains('"overrides"'));
    expect(rec.lastPolicyPut, contains('"read_file":"deny"'));
  });

  testWidgets('(e1a) 自动提交工作流次数可设置，写入 maxAutoSubmitsPerRun', (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      MaterialApp(
        home: AiToolsSettingsPage(
          api: AiApiClient('http://127.0.0.1:8080', client: _backend(rec)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('自动提交工作流次数'), findsOneWidget);
    expect(find.text('不限制'), findsOneWidget, reason: '出厂值是不限制');

    // 第四个数字下拉才是自动提交次数（前三个是审批等待、轮数与调用总数）
    final dropdown = find.byType(DropdownButton<int>).at(3);
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('3 次').last);
    await tester.pumpAndSettle();

    expect(rec.policyPuts, isNotEmpty);
    expect(rec.policyPuts.last['maxAutoSubmitsPerRun'], 3);
    expect(find.text('3 次'), findsOneWidget);
    expect(find.text('不限制'), findsNothing);
  });

  testWidgets('(e1d) 审批等待时长可设置，写入 approvalTimeoutSeconds', (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      MaterialApp(
        home: AiToolsSettingsPage(
          api: AiApiClient('http://127.0.0.1:8080', client: _backend(rec)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('审批等待'), findsOneWidget);
    expect(find.text('等待时长'), findsOneWidget);
    // 出厂 300 秒 = 5 分钟；界面上要说得出来"等多久没人点就按拒绝"
    expect(find.text('5 分钟'), findsOneWidget);
    expect(find.textContaining('等够这个时长就按拒绝处理'), findsOneWidget);

    // 审批卡排在预算之前 → 第一个数字下拉就是等待时长
    final dropdown = find.byType(DropdownButton<int>).first;
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('30 分钟').last);
    await tester.pumpAndSettle();

    expect(rec.policyPuts, isNotEmpty);
    expect(rec.policyPuts.last['approvalTimeoutSeconds'], 1800);
    expect(find.text('30 分钟'), findsOneWidget);
    expect(find.text('5 分钟'), findsNothing);
  });

  testWidgets('(e1c) 旧后端没有这个键：如实说不支持，不画一个假的「不限制」', (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    // 旧后端两样新键都没有：自动提交次数与审批等待都不该画一个假的下拉
    final legacy = Map<String, dynamic>.of(_defaultPolicy())
      ..remove('maxAutoSubmitsPerRun')
      ..remove('approvalTimeoutSeconds');
    await tester.pumpWidget(
      MaterialApp(
        home: AiToolsSettingsPage(
          api: AiApiClient(
            'http://127.0.0.1:8080',
            client: _backend(rec, policy: legacy),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('版本较旧'), findsNWidgets(2));
    expect(find.text('自动提交工作流次数'), findsNothing);
    expect(find.text('等待时长'), findsNothing, reason: '不许画一个点了没用、也读不回来的下拉');
    expect(find.byType(DropdownButton<int>), findsNWidgets(2));
  });

  testWidgets('(e1b) 逐工具设成「允许」后界面真的显示「允许」，不是悄悄回落到「询问」', (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    // 假后端要像真后端一样"按覆盖重算生效权限"，否则这条用例只是自欺欺人
    var tools = [
      _tool('read_file', category: 'files', access: 'ask'),
      _tool('write_file', category: 'files', access: 'ask'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: AiToolsSettingsPage(
          api: AiApiClient(
            'http://127.0.0.1:8080',
            client: MockClient((request) async {
              final path = request.url.path;
              Object body;
              if (path == '/api/ai/tools' && request.method == 'GET') {
                body = tools;
              } else if (path == '/api/ai/tools/policy' &&
                  request.method == 'PUT') {
                final sent = jsonDecode(request.body) as Map<String, dynamic>;
                rec.policyPuts.add(sent);
                final overrides =
                    (sent['overrides'] as Map?)?.cast<String, dynamic>() ?? {};
                tools = [
                  for (final t in tools)
                    {
                      ...t,
                      'access': overrides[t['name']] ?? t['access'],
                      'overridden': overrides.containsKey(t['name']),
                    },
                ];
                body = {
                  'writeRoots': const [r'D:\ComfyHub\comfyui'],
                  'readRoots': const [r'D:\ComfyHub\comfyui'],
                  'overrides': overrides,
                  'defaultWriteRoot': r'D:\ComfyHub\comfyui',
                };
              } else if (path == '/api/ai/tools/policy') {
                body = {
                  'writeRoots': const [r'D:\ComfyHub\comfyui'],
                  'readRoots': const [r'D:\ComfyHub\comfyui'],
                  'defaultWriteRoot': r'D:\ComfyHub\comfyui',
                };
              } else {
                body = <Object>[];
              }
              return http.Response(
                jsonEncode(body),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 进「逐工具权限」子页：第一行是 read_file，第二行是 write_file
    final entry = find.text('逐工具权限');
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();

    final dropdowns = find.byType(DropdownButton<String>);
    expect(dropdowns, findsNWidgets(2), reason: '两个工具两行下拉');
    final dropdown = dropdowns.at(1);
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('允许').last);
    await tester.pumpAndSettle();

    expect(
      rec.policyPuts.last['overrides'],
      containsPair('write_file', 'allow'),
    );
    // 关键：界面需如实显示生效后的档位（此前「点允许后仍显示询问」）
    expect(find.text('允许'), findsWidgets);
    expect(find.text('询问'), findsWidgets, reason: 'read_file 还是询问，别的行不受影响');
  });

  testWidgets('(e2) 加一个写目录会 PUT writeRoots', (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      MaterialApp(
        home: AiToolsSettingsPage(
          api: AiApiClient('http://127.0.0.1:8080', client: _backend(rec)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final field = find.widgetWithText(TextField, '要放行的目录（绝对路径）').first;
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, r'D:\out');
    await tester.pumpAndSettle();

    final add = find.widgetWithText(FilledButton, '添加').first;
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pumpAndSettle();

    expect(rec.lastPolicyPut, contains(r'D:\\out'));
    expect(rec.lastPolicyPut, contains('"writeRoots"'));
  });

  testWidgets('(f) 能力目录嵌在选中的 Provider 详情里，折叠着不占地方', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      MaterialApp(
        home: AiProviderSettingsPage(
          api: AiApiClient(
            'http://127.0.0.1:8080',
            client: _providerBackend(rec),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 没选中 Provider 时**不许**出现：它是这一条的详情，不是页顶的一张常驻卡
    // （模型能力目录区域占用窗口空间过大）。
    expect(find.text('模型能力目录'), findsNothing);

    await tester.tap(find.text('内置网关'));
    await tester.pumpAndSettle();

    // 折叠状态：只有标题 + 一眼能看出的新鲜度，模型目录才是这一页的主体
    expect(find.text('模型能力目录'), findsOneWidget);
    expect(find.textContaining('models.dev'), findsOneWidget);
    expect(find.text('立即更新'), findsNothing, reason: '默认折叠，低频动作不许占着屏');

    await tester.tap(find.text('模型能力目录'));
    await tester.pumpAndSettle();
    expect(find.text('立即更新'), findsOneWidget);
    // 开关与它的说明是**兄弟**（`Row([Switch, Expanded(Text)])`），别去找祖先关系
    expect(find.text('允许实测校准（发真实请求，可能产生少量费用）'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);

    // ⚠ 内置目录那套**整块没了**：它抄自 `%USERPROFILE%\.dsh\settings.yaml`，
    // 而运行期不许依赖 .dsh（AGENTS §10）。留着就会有人以为还能"用内置目录对齐"。
    expect(find.text('内置模型目录'), findsNothing);
    expect(find.textContaining('冻结副本'), findsNothing);
    expect(find.text('用内置目录对齐模型能力'), findsNothing);
  });

  testWidgets('(f2) 「立即更新」拉 models.dev 并如实回报结果', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      MaterialApp(
        home: AiProviderSettingsPage(
          api: AiApiClient(
            'http://127.0.0.1:8080',
            client: _providerBackend(rec, refreshMessage: '已更新：写入 1240 条。'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('内置网关'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模型能力目录'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('立即更新'));
    await tester.pumpAndSettle();

    expect(rec.capabilityRefreshes, 1, reason: '必须真的打了 models.dev 那条刷新接口');
    expect(find.textContaining('已更新：写入 1240 条'), findsWidgets);
  });

  testWidgets('(f3) 能力目录读取失败要如实显示原因', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      MaterialApp(
        home: AiProviderSettingsPage(
          api: AiApiClient(
            'http://127.0.0.1:8080',
            client: _providerBackend(rec, statusError: '在线目录读不出来'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('内置网关'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('模型能力目录'));
    await tester.pumpAndSettle();

    expect(find.textContaining('在线目录读不出来'), findsOneWidget);
  });

  testWidgets('(g) 输入 / 弹出 Skill 菜单并写入 /skill-name', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder()
      ..skills = [
        _skill('anima-prompt', description: '把需求转成 Anima 优化提示词'),
        _skill('my-skill', description: '我自己写的'),
      ];

    await tester.pumpWidget(await _homePage(rec));
    await tester.pumpAndSettle();

    // 还没打 `/` 时不显示菜单
    expect(find.text('/anima-prompt'), findsNothing);

    await tester.enterText(find.byType(TextField).first, '/');
    await tester.pumpAndSettle();
    expect(find.text('/anima-prompt'), findsOneWidget);
    expect(find.text('/my-skill'), findsOneWidget);

    // 打一半要按查询词过滤
    await tester.enterText(find.byType(TextField).first, '/anima');
    await tester.pumpAndSettle();
    expect(find.text('/anima-prompt'), findsOneWidget);
    expect(find.text('/my-skill'), findsNothing);

    await tester.tap(find.text('/anima-prompt'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller?.text,
      '/anima-prompt ',
    );
    expect(find.text('/anima-prompt'), findsNothing, reason: '选完菜单要收起来');
  });

  testWidgets('(h) 点发送后输入框立刻清空，不用等模型整轮跑完', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 刻意**不给任何 SSE 事件**，而且只推进一帧：Run 请求已经发出、整轮还没回来，
    // 正好用来证明"清空发生在等待之前"——以前 `await store.send()` 之后才 clear，
    // 否则整个生成过程中输入内容仍留在输入框，显示为点击无反应。
    final rec = _Recorder();
    await tester.pumpWidget(await _homePage(rec, sse: ''));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '帮我画一张赛博朋克少女');
    await tester.pump();
    // 发送按钮上还有刚输入的文字（发送前的基线）
    expect(find.text('发送'), findsOneWidget);
    await tester.tap(find.text('发送'));
    await tester.pump(); // 只推进一帧：这一次 Run 还没跑完

    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.controller?.text, isEmpty, reason: '发送后输入框必须马上清空');
    // Run 真的发出去了（不是"点了没反应"，也不是"清空了却没发"）
    expect(
      rec.calls.any((c) => c.contains('/runs')),
      isTrue,
      reason: 'Run 真的发出去了',
    );
  });

  testWidgets('(i) 正在生成中按回车：排进队列，不丢字也不再偷偷发一次', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // `hangRuns` = 这一次 Run 永远不返回，正好停在"正在生成中"这个状态
    final rec = _Recorder();
    await tester.pumpWidget(
      await _homePage(rec, hangRuns: true, platform: TargetPlatform.windows),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '第一句');
    await tester.tap(find.text('发送'));
    await tester.pump();
    final runsAfterFirst = rec.calls.where((c) => c.endsWith('/runs')).length;
    expect(runsAfterFirst, 1);

    // 生成中又打了一句、又按了回车：现在不再拒绝，而是**排进队列**
    await tester.enterText(find.byType(TextField).first, '生成中打的第二句');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller?.text,
      isEmpty,
      reason: '已经排进队列，输入框要清空（这条消息不会丢）',
    );
    expect(find.textContaining('排队 1 条'), findsOneWidget);
    expect(find.text('生成中打的第二句'), findsOneWidget, reason: '队列里要看得到原文');
    expect(
      rec.calls.where((c) => c.endsWith('/runs')).length,
      runsAfterFirst,
      reason: '当前这一轮还没结束，不能同时开第二轮 Run',
    );

    // 排队中的正文可以就地改（改完仍排原位）
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    final editField = find.byKey(const Key('ai-queue-edit-field'));
    expect(editField, findsOneWidget);
    await tester.enterText(editField, '改过的第二句');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(find.text('改过的第二句'), findsOneWidget);
    expect(find.text('生成中打的第二句'), findsNothing);

    // 「立即推送」：这一条挪到队首，并请求当前这一轮在动作边界收尾。
    await tester.tap(find.text('立即推送'));
    await tester.pump();
    expect(
      find.textContaining('当前这一步结束就回答'),
      findsOneWidget,
      reason: '要说清楚"什么时候开始回答这条"',
    );
  });

  testWidgets('(i2) 手机宽度下排队卡片不溢出，编辑 / 立即推送都在', (tester) async {
    // 384 逻辑像素 = 真机 1080 / 2.8125。溢出不靠断言：Flutter 自己会抛。
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.8125;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      await _homePage(rec, hangRuns: true, platform: TargetPlatform.android),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '第一句');
    await tester.tap(find.text('发送'));
    await tester.pump();

    await tester.enterText(
      find.byType(TextField).first,
      '生成中排队的第二句，内容长一点，看看窄屏会不会把按钮挤出去。',
    );
    // 384 宽下生成中的发送组已经按压缩顺序收成图标（只剩 tooltip），点按钮本体。
    await tester.tap(find.byKey(const Key('ai-composer-submit')));
    await tester.pump();

    expect(find.textContaining('排队 1 条'), findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('立即推送'), findsOneWidget);
  });

  testWidgets('(j) 输入法组字期间（composing）回车不发送、也不清空输入框', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(
      await _homePage(rec, sse: '', platform: TargetPlatform.windows),
    );
    await tester.pumpAndSettle();

    // 输入法正在组字：拼音 "nihao" 还没上屏（composing range 非空）
    await tester.enterText(find.byType(TextField).first, '');
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'nihao',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(
      rec.calls.any((c) => c.endsWith('/runs')),
      isFalse,
      reason: '组字中的回车是"选词/上屏"，不能把半截拼音发出去（AIH-053）',
    );
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller?.text,
      'nihao',
      reason: '组字期间更不能清空输入框',
    );

    // 上屏之后再回车：这次要真的发出去
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(
      rec.calls.any((c) => c.endsWith('/runs')),
      isTrue,
      reason: '上屏后回车就该发出去',
    );
  });

  test('发出去的那句话：会话草稿必须在第一次界面通知之前就作废', () async {
    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(
          2,
          'message.completed',
          '{"messageId":"a1","text":"收到","steps":0}',
        ) +
        _sse(3, 'run.completed', '{"runId":"r1"}');
    final store = await _store(rec, sse: sse, assistantText: '收到');
    await store.load();
    expect(store.conversation?.id, 'c1');
    await store.saveDraft('c1', '只发一次的话');

    // 页面就是这么做的：一收到通知就去"取回草稿"（见 _AiHomePageState._onStoreChanged）
    String? draftSeenAtFirstNotify;
    var first = true;
    store.addListener(() {
      if (!first) return;
      first = false;
      store.loadDraft('c1').then((d) => draftSeenAtFirstNotify = d.text);
    });

    await store.send('只发一次的话');

    expect(
      draftSeenAtFirstNotify,
      isEmpty,
      reason: '第一次通知时草稿必须已经作废；否则页面的"取回草稿"会把刚发出去的话塞回输入框',
    );
    expect((await store.loadDraft('c1')).text, isEmpty);
  });

  test('逐字回包只替换那一条消息：流式期间不能重建整段历史（O(n) 热点的回归）', () async {
    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'text.delta', '{"messageId":"a1","text":"你"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"好"}') +
        _sse(4, 'text.delta', '{"messageId":"a1","text":"呀"}') +
        _sse(
          5,
          'message.completed',
          '{"messageId":"a1","text":"你好呀","steps":0}',
        ) +
        _sse(6, 'run.completed', '{"runId":"r1"}');
    final store = await _store(rec, sse: sse, assistantText: '你好呀');

    // 流式期间每一帧的请求消息实例：此前 `messages.map().toList()` 每帧重建一个
    final userInstances = <AiMessage>{};
    store.addListener(() {
      if (store.sending && store.messages.length >= 2) {
        userInstances.add(store.messages.first);
      }
    });

    await store.load();
    await store.send('你好');

    expect(store.messages.length, 2);
    expect(store.messages.last.text, '你好呀');
    expect(
      userInstances.length,
      1,
      reason: '逐字回包只该替换变化的那一条，其余 AiMessage 对象必须原样复用',
    );
  });

  // --- 产物预览 ------------------------------------------

  testWidgets('AppBar 的消息数跟着对话实时变（不用切走再切回来）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"跑好了。"}') +
        _sse(
          4,
          'message.completed',
          '{"messageId":"a1","text":"跑好了。","steps":0}',
        ) +
        _sse(5, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();

    // 打开时是空会话（标题栏已经显示 0 条）
    expect(find.textContaining('0 条消息'), findsWidgets);

    await tester.enterText(find.byType(TextField).first, '帮我跑一张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 现象：该数字仅在拉取会话列表时由后端返回，本机乐观插入的消息不更新它，
    // 标题栏保持"打开会话时"的值，需切换页面才更新。
    // 当前已发送 1 问 + 1 答 = 2 条，需立即显示 2。
    // ⚠ 标题栏是"模型 · N 条消息"、侧栏那一行是"N 条消息 · 刚刚"，
    // 两处都在说同一个数字，本来就都该是 2（所以这里只认标题栏那一句）。
    final store = tester.element(find.byType(AiHomePage)).read<AiWorkspaceStore>();
    final header = find.descendant(
      of: find.byType(AppBar),
      matching: find.textContaining('2 条消息'),
    );
    expect(
      header,
      findsOneWidget,
      reason: '标题栏要立刻显示 2（实际消息：${store.messages.length}，'
          '列表里：${store.conversations.map((c) => '${c.id}=${c.messageCount}').join(',')}）',
    );
  });

  testWidgets('一条回复只有一个选择域：正文用 Text，跨段拖选才拉得下去（用户 bug：仅能选 3 行）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 一段会被解析成**多个块**的回复（正文段 / 标题 / 段内粗体）：
    // 换行在 SSE 的 data 里必须是转义的 `\n`，所以这里写成 `\\n`（JSON 解析后才是真换行）。
    const reply = '第一段说明。\\n\\n## 小标题\\n\\n最后一段里带 **粗体**。';

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'message.completed',
          '{"messageId":"a1","text":"$reply","steps":0}',
        ) +
        _sse(4, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(
      await _homePage(rec, sse: sse, assistantText: reply),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '写一段');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 每个块各为一个 SelectableText 时，拖选到当前块末尾无法继续（"仅能选择 3 行"）。
    // 现在正文一律是 `Text`，整条气泡包在**一个** SelectionArea 里 —— 选择可以跨段落连续拉下去。
    final inBubble = find.descendant(
      of: find.byType(SelectionArea),
      matching: find.byType(SelectableText),
    );
    expect(inBubble, findsNothing, reason: '气泡里不能再有嵌套的选择域：那会让拖选只能停在当前这一段');

    // 三个块都真的渲染出来了（不是"没选中所以没文本"）。
    // 正文是 Text.rich，所以要 findRichText: true 才匹配得到。
    expect(find.textContaining('第一段说明', findRichText: true), findsOneWidget);
    expect(find.textContaining('小标题', findRichText: true), findsOneWidget);
    expect(find.textContaining('最后一段', findRichText: true), findsOneWidget);
  });

  testWidgets('产物卡的预览图走画廊接口（/api/media/{id}/thumb），不是附件接口', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"跑好了。"}') +
        _sse(
          4,
          'tool.completed',
          '{"callId":"call-s","name":"comfy_submit","elapsedMs":900,"preview":"完成",'
              '"result":{"promptId":7,"status":"success","mediaIds":[31],"mediaCount":1}}',
        ) +
        _sse(
          5,
          'message.completed',
          '{"messageId":"a1","text":"跑好了。","steps":1}',
        ) +
        _sse(6, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我跑一张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.text('生成的产物（1）'), findsOneWidget);

    // 两套 id 空间不同：媒体 id 传入附件接口必然 404，界面显示"预览图不可用"
    final urls = tester
        .widgetList<Image>(find.byType(Image))
        .map((w) => w.image)
        .whereType<NetworkImage>()
        .map((p) => p.url)
        .toList();
    expect(
      urls.any((u) => u.contains('/api/media/31/thumb')),
      isTrue,
      reason: '产物缩略图必须走画廊接口，实际：$urls',
    );
    expect(
      urls.any((u) => u.contains('/api/ai/attachments/')),
      isFalse,
      reason: '不能把媒体 id 当附件 id 用，实际：$urls',
    );
  });

  testWidgets('「生成的产物」里也含生成它的那份工作流：卡上能直接打开（用户建议 ①）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'tool.completed',
          '{"callId":"call-s","name":"comfy_submit","elapsedMs":900,"preview":"完成",'
              // capturedPromptId = 捕获真正入库的那份提示词（= 改过参数之后跑的节点图）
              '"result":{"promptId":7,"capturedPromptId":42,"status":"success","mediaIds":[31],"mediaCount":1}}',
        ) +
        _sse(
          4,
          'message.completed',
          '{"messageId":"a1","text":"跑好了。","steps":1}',
        ) +
        _sse(5, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(
      await _homePage(rec, sse: sse, assistantText: '跑好了。'),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我跑一张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 标题需说明"几张图 + 几份工作流"（"生成的产物"包括生成的工作流）
    expect(find.text('生成的产物（1 个 · 含 1 份工作流）'), findsOneWidget);

    await tester.tap(find.text('查看工作流'));
    await tester.pumpAndSettle();
    expect(
      rec.calls.any((c) => c.contains('/api/prompts/42/workflow')),
      isTrue,
      reason: '必须打开**本次入库**的那份工作流（capturedPromptId），实际：${rec.calls}',
    );
    expect(find.textContaining('本次生成的工作流'), findsOneWidget);
  });

  // 真实后端的 `message.completed` **一定带 parts**（工具结果就在 parts 里），
  // 而上面那条用例的 parts 是空的 —— 只覆盖了"回落到实时状态"的写法。
  // 真库抽样（2026-11-20）：212 条带 mediaIds 的块里 0 条带 capturedPromptId，
  // 于是定稿之后「查看工作流」消失。这里把**落库后的真实形状**固定住。
  testWidgets('定稿 / 重开后的真实 parts 形状：工作流入口照样在', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final parts = [
      {'type': 'text', 'text': '跑好了。'},
      {
        'type': 'tool_call',
        'toolCallId': 'call-s',
        'jsonPayload': {'name': 'comfy_submit', 'arguments': '{}'},
      },
      {
        'type': 'tool_result',
        'toolCallId': 'call-s',
        'text': '完成',
        'jsonPayload': {
          'name': 'comfy_submit',
          'ok': true,
          'code': null,
          'elapsedMs': 900,
          'approval': 'not_required',
          'mediaIds': [31],
          // 后端 `push_tool_result` 现在会一起落这两个键
          'capturedPromptId': 42,
          'nsfwMediaIds': <int>[],
        },
      },
    ];
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'tool.completed',
          '{"callId":"call-s","name":"comfy_submit","elapsedMs":900,"preview":"完成",'
              '"result":{"promptId":7,"capturedPromptId":42,"status":"success",'
              '"mediaIds":[31],"mediaCount":1}}',
        ) +
        _sse(
          4,
          'message.completed',
          '{"messageId":"a1","text":"跑好了。","steps":1,'
              '"parts":${jsonEncode(parts)}}',
        ) +
        _sse(5, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(
      await _homePage(rec, sse: sse, assistantParts: parts, assistantText: '跑好了。'),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我跑一张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.text('生成的产物（1 个 · 含 1 份工作流）'), findsOneWidget);
    await tester.tap(find.text('查看工作流'));
    await tester.pumpAndSettle();
    expect(
      rec.calls.any((c) => c.contains('/api/prompts/42/workflow')),
      isTrue,
      reason: 'parts 里给了 capturedPromptId，就必须能打开本次入库的工作流',
    );
  });

  // AI 声明了 nsfw=true 的那几张才该糊。以前 `tool.completed` 只抄了 mediaIds，
  // `nsfwMediaIds` 从来没进过界面状态：模糊开关开着也一张都不糊（2026-11-20）。
  testWidgets('产物卡只糊 AI 声明为成人内容的那几张（实时事件）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'tool.completed',
          '{"callId":"call-s","name":"comfy_submit","elapsedMs":900,"preview":"完成",'
              '"result":{"promptId":7,"status":"success","mediaIds":[31,32],'
              '"nsfwMediaIds":[32],"mediaCount":2}}',
        ) +
        _sse(4, 'message.completed', '{"messageId":"a1","text":"跑好了。","steps":1}') +
        _sse(5, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我跑两张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    bool nsfwOf(int id) => tester
        .widget<NsfwBlur>(
          find.descendant(
            of: find.byKey(ValueKey('produced-media-$id')),
            matching: find.byType(NsfwBlur),
          ),
        )
        .nsfw;

    expect(nsfwOf(32), isTrue, reason: 'AI 说了 nsfw=true 的那张要糊');
    expect(nsfwOf(31), isFalse, reason: '没声明的正常内容不许跟着糊');
  });

  // 同一条规则在**落库后的 parts** 上也要成立：否则重开 App 就打回"一张都不糊"。
  testWidgets('产物卡的打码标记在 parts 回放后仍然有效', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final parts = [
      {
        'type': 'tool_call',
        'toolCallId': 'call-s',
        'jsonPayload': {'name': 'comfy_submit', 'arguments': '{}'},
      },
      {
        'type': 'tool_result',
        'toolCallId': 'call-s',
        'text': '完成',
        'jsonPayload': {
          'name': 'comfy_submit',
          'ok': true,
          'mediaIds': [31, 32],
          'nsfwMediaIds': [32],
        },
      },
    ];
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'message.completed',
          '{"messageId":"a1","text":"跑好了。","steps":1,'
              '"parts":${jsonEncode(parts)}}',
        ) +
        _sse(4, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse, assistantParts: parts));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '帮我跑两张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    final blurred = tester
        .widget<NsfwBlur>(
          find.descendant(
            of: find.byKey(const ValueKey('produced-media-32')),
            matching: find.byType(NsfwBlur),
          ),
        )
        .nsfw;
    expect(blurred, isTrue, reason: 'parts 里记着 nsfwMediaIds，回放时也要糊');
  });

  testWidgets('权限档可在输入区切换，切到「自动允许（无需批准）」会写回后端（PUT permissionMode）', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    await tester.pumpWidget(await _homePage(rec));
    await tester.pumpAndSettle();

    // 默认就是「询问」
    expect(find.text(AiToolPolicy.modeAskLabel), findsOneWidget);

    await tester.tap(find.text(AiToolPolicy.modeAskLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.text(AiToolPolicy.modeFullLabel).last);
    await tester.pumpAndSettle();

    expect(rec.policyPuts.length, 1, reason: '切档必须真的写回后端');
    expect(rec.policyPuts.last['permissionMode'], 'full');
    // 界面上要如实显示新档位（而且给出"目录范围没放宽"的说明）
    // 档位名称：原为「完全权限」，易被理解为"任何操作均可执行"。
    expect(AiToolPolicy.modeFullLabel, '自动允许（无需批准）');
    // ⚠ 2026-12-12 起底行控件**逐枚**判宽度（见 `_composerDensities`）：
    // 窗口变窄时先从权限项开始压，模型项最后压。1200 窗口下操作组约 754，
    // 三枚全称那套约 564 放得下 —— 所以这里显示的是**全称**，不是短标签。
    // 窄窗口才退短标签 / 图标，由 `ai_home_test.dart` 的「底行密度」那几条盯。
    expect(find.text(AiToolPolicy.modeFullLabel), findsWidgets, reason: '这一档给全称');
    // 切档后的说明文字在 tooltip 里（点开菜单/悬停能看到）
    expect(
      find.byTooltip(
        '当前是${AiToolPolicy.modeFullLabel}，AI 调用工具不会等你批准。'
        '可读 / 可写目录范围不变，越界仍会被拒。点一下改回「${AiToolPolicy.modeAskLabel}」。',
      ),
      findsWidgets,
      reason: '档位说明与"目录范围没放宽"那句必须还能查到',
    );
  });

  testWidgets('(b4) 工具卡按 parts 的真实顺序插在正文之间（不重排到最后）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    // 一轮里：思考 → 正文 → 工具 → 正文。
    // 工具卡必须位于两段正文**之间**（严格按消息到达顺序）。
    final parts = [
      {'type': 'reasoning', 'text': '先想一想'},
      {'type': 'text', 'text': '前半句正文'},
      {
        'type': 'tool_call',
        'toolCallId': 'c1',
        'jsonPayload': {'name': 'read_file', 'arguments': '{"path":"a.txt"}'},
      },
      {
        'type': 'tool_result',
        'toolCallId': 'c1',
        'text': '文件内容',
        'jsonPayload': {'name': 'read_file', 'ok': true, 'elapsedMs': 12},
      },
      {'type': 'text', 'text': '后半句正文'},
    ];
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":"前半句正文"}') +
        _sse(
          4,
          'message.completed',
          '{"messageId":"a1","text":"前半句正文后半句正文","steps":1,'
              '"parts":${jsonEncode(parts)}}',
        ) +
        _sse(5, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '看看这个文件');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.text('read_file'), findsWidgets, reason: '工具卡要渲染出来');
    final first = tester.getTopLeft(find.textContaining('前半句正文')).dy;
    final card = tester.getTopLeft(find.text('read_file').first).dy;
    final last = tester.getTopLeft(find.textContaining('后半句正文')).dy;
    expect(card, greaterThan(first), reason: '工具卡不能跑到第一段正文前面');
    expect(card, lessThan(last), reason: '工具卡必须夹在正文之间，不能被重排到最后');
  });

  testWidgets('用户翻上去时不自动跟随，右下角给「回到最新消息」（用户建议 ③④）', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    // 一条足够长的回复：列表一定会超出视口，才谈得上"滚动位置"
    final long = List.generate(120, (i) => '第 $i 行内容，用来把列表撑长。').join('\n\n');
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'text.delta', '{"messageId":"a1","text":${jsonEncode(long)}}') +
        _sse(
          4,
          'message.completed',
          '{"messageId":"a1","text":${jsonEncode(long)},"steps":0}',
        ) +
        _sse(5, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '给我一段长文');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 贴底时不该有这个按钮
    expect(find.byTooltip('回到最新消息'), findsNothing);

    // 往上翻：按钮出现，而且**不会**被自动跟随拽回底部。
    // 拖动对象要点名消息区那一个（侧栏的会话列表也是可滚动的，而且是先建出来的）——
    // 消息区现在用 `SingleChildScrollView + Column`（精确总长），
    // 但那条纪律不变：**滚动跟的是"消息区"，不是"某个 ListView 类型"**。
    await tester.drag(
      find.byKey(const Key('ai-message-list')),
      const Offset(0, 900),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到最新消息'), findsOneWidget);

    final scrollable = find
        .descendant(
          of: find.byKey(const Key('ai-message-list')),
          matching: find.byType(Scrollable),
        )
        .first;
    final offsetAfterDrag = tester
        .widget<Scrollable>(scrollable)
        .controller!
        .offset;
    expect(
      offsetAfterDrag,
      lessThan(
        tester
            .widget<Scrollable>(scrollable)
            .controller!
            .position
            .maxScrollExtent,
      ),
    );

    // 点一下回到最新消息：按钮消失，并且真的到了底部
    await tester.tap(find.byTooltip('回到最新消息'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到最新消息'), findsNothing);
    final controller = tester.widget<Scrollable>(scrollable).controller!;
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });
  // -------------------------------------------------------------------------
  //  关键步骤（环节）折叠
  //  「关键步骤之间 AI 的操作可以再折叠（关键步骤名显示这是哪个粗略环节）」：
  //  环节名由后端从 `[步骤]…[/步骤]` 里摘出来（只可能是那六个），界面把它画成
  //  一个可折叠的组头，把这一环节里的工具卡收进去。
  // -------------------------------------------------------------------------

  /// (e) `step` 块之后的**连续**工具卡折进一组；默认收起（标题上写着几个操作），点一下展开。
  testWidgets('(e) 环节组：连续的工具卡折进一组，默认收起', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final parts = [
      {'type': 'step', 'text': '正在查资料'},
      {
        'type': 'tool_call',
        'toolCallId': 'c1',
        'jsonPayload': {
          'name': 'search_prompts',
          'arguments': '{"query":"shinku"}',
        },
      },
      {
        'type': 'tool_result',
        'toolCallId': 'c1',
        'text': '库里 2 条',
        'jsonPayload': {'name': 'search_prompts', 'ok': true, 'elapsedMs': 8},
      },
      {
        'type': 'tool_call',
        'toolCallId': 'c2',
        'jsonPayload': {
          'name': 'danbooru_lookup',
          'arguments': '{"query":"shinku"}',
        },
      },
      {
        'type': 'tool_result',
        'toolCallId': 'c2',
        'text': '角色 tag：shinku_(nte)',
        'jsonPayload': {'name': 'danbooru_lookup', 'ok': true, 'elapsedMs': 20},
      },
      {'type': 'text', 'text': '查到了。'},
    ];
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'message.completed',
          jsonEncode({
            'messageId': 'a1',
            'text': '查到了。',
            'steps': 1,
            'parts': parts,
          }),
        ) +
        _sse(4, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(
      await _homePage(
        rec,
        sse: sse,
        assistantParts: parts,
        assistantText: '查到了。',
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '查一下真红');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(find.text('正在查资料'), findsOneWidget);
    expect(find.text('2 个操作'), findsOneWidget, reason: '收起时也要能看出这里做过几件事');
    // 默认收起：工具卡一张都不建
    expect(find.text('search_prompts'), findsNothing);
    expect(find.text('danbooru_lookup'), findsNothing);
    // 正文照旧在（环节只折"操作"，不折正文）
    expect(find.textContaining('查到了。'), findsOneWidget);

    await tester.tap(find.text('正在查资料'));
    await tester.pumpAndSettle();
    expect(find.text('search_prompts'), findsOneWidget);
    expect(find.text('danbooru_lookup'), findsOneWidget);
  });

  /// (f) 环节中间夹有正文：**正文不得移到工具卡之后**，
  /// 第二组标记「续」以表示属于同一环节的第二段操作。
  testWidgets('(f) 环节中间夹了正文：正文留在原位，第二组标「续」', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    final parts = [
      {'type': 'step', 'text': '正在生成图片'},
      {
        'type': 'tool_call',
        'toolCallId': 'c1',
        'jsonPayload': {'name': 'comfy_submit', 'arguments': '{"promptId":1}'},
      },
      {
        'type': 'tool_result',
        'toolCallId': 'c1',
        'text': 'ok',
        'jsonPayload': {'name': 'comfy_submit', 'ok': true, 'elapsedMs': 3000},
      },
      {'type': 'text', 'text': '第一张出来了。'},
      {
        'type': 'tool_call',
        'toolCallId': 'c2',
        'jsonPayload': {
          'name': 'comfy_submit',
          'arguments': '{"promptId":1,"overrides":{}}',
        },
      },
      {
        'type': 'tool_result',
        'toolCallId': 'c2',
        'text': 'ok',
        'jsonPayload': {'name': 'comfy_submit', 'ok': true, 'elapsedMs': 3200},
      },
    ];
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(
          3,
          'message.completed',
          jsonEncode({
            'messageId': 'a1',
            'text': '第一张出来了。',
            'steps': 2,
            'parts': parts,
          }),
        ) +
        _sse(4, 'run.completed', '{"runId":"r1"}');

    await tester.pumpWidget(
      await _homePage(
        rec,
        sse: sse,
        assistantParts: parts,
        assistantText: '第一张出来了。',
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '出一张');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    final headY = tester.getTopLeft(find.text('正在生成图片').first).dy;
    final textY = tester.getTopLeft(find.textContaining('第一张出来了。')).dy;
    expect(find.text('（续）'), findsOneWidget, reason: '第二组要标出这是同一环节的续');
    final contY = tester.getTopLeft(find.text('（续）')).dy;
    expect(headY, lessThan(textY), reason: '第一组在正文之前');
    expect(textY, lessThan(contY), reason: '正文夹在两组之间 —— 不许被挪到工具卡后面');
  });

  /// (g) 组内存在**待批准**调用：不得折叠 —— 批准按钮位于收起的分组中时，
  /// 无法确定点击位置（呈现为"AI 卡住"）。
  testWidgets('(g) 环节组里有等批准的调用：不许折叠，批准按钮当场看得见', (tester) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final rec = _Recorder();
    // 只有环节头 + 一个等批准的调用，**没有** run.completed：停在"等你点批准"这一刻
    final sse =
        _sse(1, 'run.started', '{"runId":"r1"}') +
        _sse(2, 'message.started', '{"messageId":"a1"}') +
        _sse(3, 'step.started', '{"messageId":"a1","phase":"正在写文件"}') +
        _sse(
          4,
          'tool.requested',
          '{"messageId":"a1","callId":"c1","name":"write_file","arguments":"{\\"path\\":\\"a.txt\\"}","approval":"pending"}',
        );

    await tester.pumpWidget(await _homePage(rec, sse: sse));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '写个文件');
    await tester.tap(find.text('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    expect(find.text('正在写文件'), findsOneWidget, reason: '流式期间环节头就要当场出现');
    expect(find.textContaining('有等你处理的'), findsOneWidget);
    expect(find.text('批准'), findsOneWidget, reason: '批准按钮不许被折进收起的分组里');
  });
}
