// 临时调查用例：量"上下滑动时右侧滚动条跳变"的实测幅度。
// 调查完即删，不进仓库。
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
import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/state/ai_workspace_store.dart';

http.Response _sseResponse(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: {'content-type': 'text/event-stream; charset=utf-8'},
);

const String _historyId = 'c1';

String _variedText(int i) {
  if (i % 5 == 0) {
    final b = StringBuffer('第 $i 条：很长的回答。\n\n```json\n');
    for (var k = 0; k < 14; k++) {
      b.writeln('{"node": $k, "input": "checkpoint-$i", "value": "value-$k"}');
    }
    b.writeln('```\n\n后面还有一段收尾说明文字，再加一点点高度。');
    return b.toString();
  }
  if (i % 3 == 0) {
    return '第 $i 条：中等长度的一段说明文字，大概三四行的样子，'
        '用来把气泡高度做出层次。再来一句凑数的话。';
  }
  return '第 $i 条：短句。';
}

Object? _body(String method, String path) {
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
        'credential': {'configured': true, 'source': 'managed', 'writable': true},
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
        'reasoning': true,
        'enabled': true,
      },
    ];
  }
  if (path == '/api/ai/conversations' && method == 'GET') {
    return [
      {
        'id': _historyId,
        'title': '卡顿复现',
        'providerId': 'local-gw',
        'modelId': 'm-text',
        'messageCount': 31,
      },
    ];
  }
  if (path == '/api/ai/conversations/$_historyId/messages') {
    return [
      for (var i = 1; i <= 30; i++)
        {
          'id': 'h$i',
          'conversationId': _historyId,
          'seq': i,
          'role': i.isOdd ? 'user' : 'assistant',
          'status': 'complete',
          'text': _variedText(i),
          'parts': <Object>[],
        },
      {
        'id': 'a1',
        'conversationId': _historyId,
        'seq': 31,
        'role': 'assistant',
        'status': 'complete',
        'text': '最后一条回答。',
        'parts': <Object>[],
      },
    ];
  }
  if (path == '/api/ai/skills') return <Object>[];
  if (path == '/api/ai/tools/policy') {
    return {
      'writeRoots': <Object>[],
      'readRoots': <Object>[],
      'overrides': <String, String>{},
      'maxToolSteps': 8,
      'maxCallsPerRun': 16,
      'maxReadBytes': 2 * 1024 * 1024,
      'maxWriteBytes': 4 * 1024 * 1024,
      'permissionMode': 'ask',
    };
  }
  if (path == '/api/ai/skills/roots') {
    return {
      'userRoot': r'D:\ComfyHub\storage\ai\skills',
      'builtinRoot': r'D:\ComfyHub\skills\builtin',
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
  if (path.startsWith('/api/ai/runs/') && path.endsWith('/events')) {
    return _sseResponse('');
  }
  return http.Response(
    jsonEncode(_body(request.method, path)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
});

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

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const Key('ai-message-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('量：滚动条滑块的几何在滑动过程中变了多少次', (tester) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(await _homePage(_backend()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('卡顿复现'));
    await tester.pumpAndSettle();

    final position = _position(tester);

    Future<void> frame() async {
      await tester.pump(const Duration(milliseconds: 16));
    }

    // 记录每一帧：总长、pixels、以及滚动条滑块（Scrollbar 的 render object）
    // 在屏幕上的矩形 —— 这才是用户眼睛看到的那一条。
    final rects = <Rect>[];
    final maxes = <double>[];
    final progress = <double>[];
    void sample() {
      maxes.add(position.maxScrollExtent);
      progress.add(position.pixels / position.maxScrollExtent);
      final bar = tester.renderObjectList<RenderBox>(
        find.byType(RawScrollbar, skipOffstage: false),
      );
      Rect? hit;
      for (final r in bar) {
        if (r.hasSize && r.size.width <= 24 && r.size.height > 40) {
          hit = r.localToGlobal(Offset.zero) & r.size;
        }
      }
      if (hit != null) rects.add(hit);
    }

    sample();
    debugPrint('打开时 max=${position.maxScrollExtent.toStringAsFixed(0)} '
        'thumb=${rects.isEmpty ? "-" : rects.last}');

    // 手指/滚轮往上滑：60 个手势帧
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('ai-message-list'))),
    );
    for (var i = 0; i < 60; i++) {
      await gesture.moveBy(const Offset(0, 40));
      await frame();
      sample();
    }
    // 松手后的惯性
    await gesture.up();
    for (var i = 0; i < 30; i++) {
      await frame();
      sample();
    }
    // 再往下滑 60 帧
    final gesture2 = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('ai-message-list'))),
    );
    for (var i = 0; i < 60; i++) {
      await gesture2.moveBy(const Offset(0, -40));
      await frame();
      sample();
    }
    await gesture2.up();
    for (var i = 0; i < 30; i++) {
      await frame();
      sample();
    }

    var rectChanges = 0;
    var maxChanges = 0;
    for (var i = 1; i < rects.length; i++) {
      if ((rects[i].top - rects[i - 1].top).abs() > 0.5) rectChanges++;
    }
    for (var i = 1; i < maxes.length; i++) {
      if ((maxes[i] - maxes[i - 1]).abs() > 0.5) maxChanges++;
    }
    final maxLo = maxes.reduce((a, b) => a < b ? a : b);
    final maxHi = maxes.reduce((a, b) => a > b ? a : b);
    debugPrint('采样 $rects 帧');
    debugPrint('滑块 top 变化次数=$rectChanges 总长变化次数=$maxChanges '
        '总长范围=${maxLo.toStringAsFixed(0)}~${maxHi.toStringAsFixed(0)} '
        '摆动=${(((maxHi - maxLo) / maxHi) * 100).toStringAsFixed(1)}%');
    // 逐帧列出：总长、进度、本帧进度相对上一帧的跳幅
    for (var i = 0; i < maxes.length; i++) {
      final d = i == 0 ? 0.0 : progress[i] - progress[i - 1];
      final flag = d.abs() > 0.03 ? '   <== 跳' : '';
      debugPrint(
        'frame $i: max=${maxes[i].toStringAsFixed(0)} '
        'p=${progress[i].toStringAsFixed(3)} '
        'dp=${d.toStringAsFixed(3)}$flag',
      );
    }
    debugPrint('末尾 max=${position.maxScrollExtent.toStringAsFixed(0)} '
        'pixels=${position.pixels.toStringAsFixed(0)}');
  });
}
