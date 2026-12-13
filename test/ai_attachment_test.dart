// AI 附件（M3）的界面回归：
//
//   · 选好文件后**先上传**再进托盘，托盘里图片显示缩略图、视频显示预览帧（同一张 /thumb 接口）；
//   · 发送时把 attachmentIds 交给后端（准入判定在创建 Run 之前，不通过不会有上游请求）；
//   · 上传失败 / 被准入拦下都要**说清楚是哪个文件、为什么**，绝不静默丢弃；
//   · 请求消息气泡中可查看已发送的附件。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/ai_api_client.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/state/ai_workspace_store.dart';
import 'package:viewer/widgets/workflow_blueprint_page.dart';
import 'test_helpers.dart';

/// 每次创建 Run 的请求体（按顺序）。
final List<Map<String, dynamic>> runBodies = [];

/// 上传接口收到的请求次数（断言"选一次只传一次"）。
int uploadCalls = 0;

/// 最近一次上传的 multipart 原始字节（用来断言"粘上来的图真的变成了 PNG"）。
Uint8List? lastUploadBody;

String _sse(int seq, String type, String dataJson) =>
    'id: $seq\nevent: $type\ndata: $dataJson\n\n';

http.Response _sseResponse(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: {'content-type': 'text/event-stream; charset=utf-8'},
);

/// 假后端：
///  - 上传返回 [uploadItems]（模拟后端按签名判定后的结果）；
///  - 预检返回 [preflightAllowed]；
///  - `/thumb` 回一张 1×1 PNG（真实图片解码在 widget 测试里不可靠，用例只断言 URL）。
MockClient _backend({
  required List<Map<String, dynamic>> uploadItems,
  List<Map<String, dynamic>> uploadFailed = const [],
  int uploadStatus = 201,
  String uploadError = '无法识别文件 a.bin 的真实类型',
  bool preflightAllowed = true,
  List<Map<String, dynamic>> preflightItems = const [],
}) {
  var runCount = 0;
  // 一份最小的界面格式工作流：JSON 附件点开时交给蓝图页。
  const workflowRaw = '{"nodes":[],"links":[],"version":0.4}';
  return MockClient((request) async {
    final path = request.url.path;
    // 文本附件正文（`readAttachmentText`）：JSON 工作流要从这里读原文
    if (path.startsWith('/api/ai/attachments/') && path.endsWith('/file')) {
      return http.Response.bytes(
        utf8.encode(workflowRaw),
        200,
        headers: {'content-type': 'text/plain; charset=utf-8'},
      );
    }
    if (path == '/api/workflow/blueprint') {
      return http.Response(
        jsonEncode({
          'format': 'ui',
          'objectInfo': false,
          'counts': {
            'nodes': 0,
            'edges': 0,
            'groups': 0,
            'errors': 0,
            'warnings': 0,
          },
          'nodes': <Object>[],
          'edges': <Object>[],
          'groups': <Object>[],
          'issues': <Object>[],
          'warnings': <Object>[],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    Object body;
    int status = 200;

    if (path == '/api/ai/providers') {
      body = [
        {
          'id': 'local-gw',
          'displayName': '本机网关',
          'api': 'openai-completions',
          'baseURL': 'http://127.0.0.1:11434/v1',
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
          'id': 'm-vision',
          'displayName': '看得见图的模型',
          'inputModalities': ['text', 'image'],
          'attachmentTransports': {
            'image': ['inline_base64'],
          },
          'tools': true,
          'reasoning': false,
          'capabilitySource': 'manual',
          'enabled': true,
        },
      ];
    } else if (path == '/api/ai/attachments' && request.method == 'POST') {
      uploadCalls++;
      lastUploadBody = request.bodyBytes;
      if (uploadStatus >= 400) {
        status = uploadStatus;
        body = {'code': 'UNSUPPORTED_CONTENT', 'message': uploadError};
      } else {
        body = {'items': uploadItems, 'failed': uploadFailed};
      }
    } else if (path == '/api/ai/conversations' && request.method == 'POST') {
      body = {
        'id': 'c1',
        'title': '新对话',
        'providerId': 'local-gw',
        'modelId': 'm-vision',
        'messageCount': 0,
      };
    } else if (path == '/api/ai/conversations') {
      body = <Object>[];
    } else if (path == '/api/ai/preflight') {
      body = {
        'allowed': preflightAllowed,
        'blockers': const [],
        'items': preflightItems,
      };
    } else if (path == '/api/ai/conversations/c1/runs') {
      runBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
      runCount++;
      body = {
        'runId': 'r$runCount',
        'assistantMessageId': 'a$runCount',
        'userMessageId': 'u$runCount',
      };
    } else if (path.startsWith('/api/ai/runs/') && path.endsWith('/events')) {
      final runId = path.split('/')[4];
      return _sseResponse(
        _sse(1, 'run.started', '{"runId":"$runId"}') +
            _sse(2, 'text.delta', '{"messageId":"a$runCount","text":"我看到了"}') +
            _sse(
              3,
              'message.completed',
              '{"messageId":"a$runCount","text":"我看到了"}',
            ) +
            _sse(4, 'run.completed', '{"runId":"$runId"}'),
      );
    } else if (path == '/api/ai/conversations/c1/messages') {
      // 与真实后端一致：请求消息包含 attachment 有序块（缩略图依赖它渲染）
      body = [
        {
          'id': 'u1',
          'conversationId': 'c1',
          'seq': 1,
          'role': 'user',
          'status': 'complete',
          'text': '看看这张图',
          'parts': [
            {'type': 'text', 'text': '看看这张图'},
            for (final item in uploadItems)
              {
                'type': 'attachment',
                'text': item['name'],
                'attachmentId': item['id'],
              },
          ],
        },
        {
          'id': 'a1',
          'conversationId': 'c1',
          'seq': 2,
          'role': 'assistant',
          'status': 'complete',
          'text': '我看到了',
          'parts': <Object>[],
        },
      ];
    } else {
      body = <Object>[];
    }
    return http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });
}

Future<AiWorkspaceStore> _pump(
  WidgetTester tester, {
  required MockClient client,
}) async {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = AiWorkspaceStore(
    api: AiApiClient(settings.baseUrl, client: client),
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
  return store;
}

/// 真建一个临时文件：上传走 `MultipartFile.fromPath`，路径必须真实存在。
({String name, String path}) _tempFile(String name) {
  final dir = Directory.systemTemp.createTempSync('ai-attach-test');
  addTearDown(() => dir.deleteSync(recursive: true));
  final f = File('${dir.path}${Platform.pathSeparator}$name');
  f.writeAsBytesSync(List<int>.filled(64, 7));
  return (name: name, path: f.path);
}

Map<String, dynamic> _dto(
  String id,
  String name,
  String kind, {
  int size = 2048,
}) => {
  'id': id,
  'name': name,
  'kind': kind,
  'modality': kind,
  'mimeType': kind == 'image' ? 'image/png' : 'video/mp4',
  'sizeBytes': size,
};

/// 找到托盘 / 气泡里指向某个附件的网络图片。
///
/// 注意：`Image.network(url, cacheWidth: …)` 会把 provider 包成 `ResizeImage`
/// （解码上限就是这么实现的），所以这里要先拆一层再看 URL。
Iterable<String> thumbUrls(WidgetTester tester) => tester
    .widgetList<Image>(find.byType(Image))
    .map((w) => w.image)
    .map((p) => p is ResizeImage ? p.imageProvider : p)
    .whereType<NetworkImage>()
    .map((n) => n.url);

/// `comfyhub/clipboard` 的假原生：文件与位图各一个出口（与真实通道同一组方法）。
const MethodChannel _clipboardChannel = MethodChannel('comfyhub/clipboard');

void _mockClipboard({
  List<String> files = const [],
  Map<String, Object?>? image,
}) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_clipboardChannel, (call) async {
    switch (call.method) {
      case 'hasFiles':
        return files.isNotEmpty;
      case 'readFiles':
        return files;
      case 'hasImage':
        return image != null;
      case 'readImage':
        return image;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(_clipboardChannel, null),
  );
}

/// 在输入框里按一次 Ctrl+V。
///
/// ⚠ 必须在 `runAsync` 里推：上传要读真文件 / 走真实异步，假异步跑不完；
/// 又不能用 `pumpAndSettle`（聚焦的输入框光标一直在闪，永远不收敛）。
Future<void> _pressCtrlV(WidgetTester tester) async {
  await tester.tap(find.byType(TextField));
  await tester.pump();
  await tester.runAsync(() async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  await tester.pump();
}

/// 一张 4×2、32bpp、`BITMAPV5HEADER`（124 字节头）的最小 BMP。
///
/// 这个形状不是随手挑的：本机实测（原生探针，2026-10-24）Windows 会把
/// `CF_DIB` / `CF_BITMAP` **合成成 V5 头**交给读剪贴板的一方，所以它才是
/// "截图按 Ctrl+V" 最常走的那条路；40 字节头的经典 24bpp BMP 反而少见。
/// alpha 按"原生 force_opaque 之后"的样子写成 255。
Uint8List _tinyBmp() {
  const width = 4;
  const height = 2;
  const offBits = 14 + 124;
  final header = ByteData(124);
  header.setUint32(0, 124, Endian.little); // bV5Size
  header.setInt32(4, width, Endian.little);
  header.setInt32(8, height, Endian.little);
  header.setUint16(12, 1, Endian.little);
  header.setUint16(14, 32, Endian.little);
  header.setUint32(16, 0, Endian.little); // BI_RGB
  header.setUint32(20, width * height * 4, Endian.little);

  final pixels = Uint8List(width * height * 4);
  for (var i = 0; i < pixels.length; i += 4) {
    pixels[i] = 255; // B
    pixels[i + 1] = 0; // G
    pixels[i + 2] = 0; // R
    pixels[i + 3] = 255; // A
  }

  final fileHeader = ByteData(14);
  fileHeader.setUint16(0, 0x4D42, Endian.little); // 'BM'
  fileHeader.setUint32(2, offBits + pixels.length, Endian.little);
  fileHeader.setUint32(10, offBits, Endian.little);

  return (BytesBuilder()
        ..add(fileHeader.buffer.asUint8List())
        ..add(header.buffer.asUint8List())
        ..add(pixels))
      .toBytes();
}

const List<int> _pngSignature = [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];

bool _containsSignature(Uint8List haystack) {
  for (var i = 0; i + _pngSignature.length <= haystack.length; i++) {
    var hit = true;
    for (var j = 0; j < _pngSignature.length; j++) {
      if (haystack[i + j] != _pngSignature[j]) {
        hit = false;
        break;
      }
    }
    if (hit) return true;
  }
  return false;
}

void main() {
  disableDetailWindowsForTest();
  setUp(() {
    runBodies.clear();
    uploadCalls = 0;
    lastUploadBody = null;
  });

  testWidgets('上传图片后托盘显示缩略图，发送时带上 attachmentIds', (tester) async {
    final store = await _pump(
      tester,
      client: _backend(uploadItems: [_dto('att-1', 'cat.png', 'image')]),
    );

    await tester.runAsync(() => store.attachFiles([_tempFile('cat.png')]));
    await tester.pumpAndSettle();

    expect(uploadCalls, 1);
    expect(store.attachments.single.id, 'att-1');
    // 图片：缩略图来自后端 /thumb（不是原图）
    expect(
      thumbUrls(tester)
          .any((u) => u.endsWith('/api/ai/attachments/att-1/thumb')),
      isTrue,
      reason: '图片附件在托盘里要显示缩略图',
    );

    await tester.enterText(find.byType(TextField), '看看这张图');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    expect(runBodies.single['attachmentIds'], ['att-1']);
    // 发出去之后托盘清空，但气泡里还能看到自己发了什么
    expect(store.attachments, isEmpty);
    expect(
      thumbUrls(tester)
          .any((u) => u.endsWith('/api/ai/attachments/att-1/thumb')),
      isTrue,
      reason: '用户消息气泡里也要显示附件缩略图',
    );
  });

  testWidgets('托盘的移除按钮压在缩略图里，不悬到格子外面', (tester) async {
    // 2026-12-13 用户报"附件取消按钮过于靠外"：它原来是 `top: -6 / right: -6`，
    // 整颗悬在 92 见方的格子外面 —— 相邻两格挨着时会盖到别人身上，也容易被
    // 输入区上沿裁掉一半。判据是几何：按钮的矩形必须落在缩略图矩形内。
    final store = await _pump(
      tester,
      client: _backend(uploadItems: [_dto('att-1', 'cat.png', 'image')]),
    );
    await tester.runAsync(() => store.attachFiles([_tempFile('cat.png')]));
    await tester.pumpAndSettle();

    // 缩略图是 `Image.network` + `cacheWidth`：真正的 provider 外面还包着 `ResizeImage`。
    final thumb = find.byWidgetPredicate((widget) {
      if (widget is! Image) return false;
      final provider = widget.image;
      final inner = provider is ResizeImage
          ? provider.imageProvider
          : provider;
      return inner is NetworkImage && inner.url.endsWith('/thumb');
    });
    expect(thumb, findsOneWidget, reason: '前提：托盘里真的画了缩略图');
    final thumbRect = tester.getRect(thumb);
    final removeRect = tester.getRect(find.byTooltip('移除附件'));

    expect(
      thumbRect.contains(removeRect.topLeft) &&
          thumbRect.contains(removeRect.bottomRight - const Offset(0.5, 0.5)),
      isTrue,
      reason:
          '移除按钮要压在缩略图自己的角落（缩略图 $thumbRect，按钮 $removeRect）—— '
          '悬在格子外面会盖到相邻附件',
    );
  });

  testWidgets('非图片附件：视频用预览帧 + 播放角标，音频/文档落回文件图标', (tester) async {
    final store = await _pump(
      tester,
      client: _backend(
        uploadItems: [
          _dto('vid-1', 'clip.mp4', 'video'),
          _dto('doc-1', 'brief.pdf', 'document'),
        ],
      ),
    );

    await tester.runAsync(
      () => store.attachFiles([_tempFile('clip.mp4'), _tempFile('brief.pdf')]),
    );
    await tester.pumpAndSettle();

    expect(
      thumbUrls(tester)
          .any((u) => u.endsWith('/api/ai/attachments/vid-1/thumb')),
      isTrue,
      reason: '视频要取预览帧当封面',
    );
    expect(
      find.byIcon(Icons.play_circle_fill),
      findsOneWidget,
      reason: '要有播放角标，别让人以为是静态图',
    );
    // 文档没有画面：托盘里落回文件图标
    expect(find.byIcon(Icons.description_outlined), findsOneWidget);
  });

  testWidgets('JSON 工作流附件：发送前点开进蓝图编辑，发送后是只读快照', (tester) async {
    final store = await _pump(
      tester,
      client: _backend(uploadItems: [_dto('wf-1', 'workflow.json', 'text')]),
    );

    await tester.runAsync(
      () => store.attachFiles([_tempFile('workflow.json')]),
    );
    await tester.pumpAndSettle();

    // 托盘里与普通附件区分开：写着"工作流"，点一下进蓝图
    expect(find.text('工作流'), findsOneWidget);
    expect(find.textContaining('点开编辑蓝图'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('attach-wf-1')));
    await tester.pumpAndSettle();
    expect(find.byType(WorkflowBlueprintPage), findsOneWidget);
    // 发送前是可编辑的：不挂只读锁，顶栏有保存
    expect(find.byKey(const Key('blueprint-read-only')), findsNothing);
    expect(find.byIcon(Icons.save_alt_outlined), findsOneWidget);
    Navigator.of(
      tester.element(find.byType(WorkflowBlueprintPage)),
      rootNavigator: true,
    ).pop();
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '照这份工作流出图');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    // 发送后：气泡里是一张"工作流 · xxx.json"的只读快照卡（与角色卡同一形态）
    expect(find.textContaining('工作流 · workflow.json'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('workflow-snapshot-wf-1')));
    await tester.pumpAndSettle();
    // 快照本身是**只读容器**（格式化原文 + 复制），再从里面进只读蓝图
    expect(find.text('只读快照'), findsOneWidget);
    expect(find.byType(SelectableText), findsWidgets, reason: '原文要在容器里可读可复制');
    await tester.tap(find.text('看蓝图'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkflowBlueprintPage), findsOneWidget);
    expect(
      find.byKey(const Key('blueprint-read-only')),
      findsOneWidget,
      reason: '发出去的工作流是历史，必须只读',
    );
    expect(find.byIcon(Icons.save_alt_outlined), findsNothing);
  });

  testWidgets('被准入拦下的附件：说明原因并禁用发送', (tester) async {
    final store = await _pump(
      tester,
      client: _backend(
        uploadItems: [_dto('att-9', 'huge.png', 'image')],
        preflightAllowed: false,
        preflightItems: [
          {
            'index': 0,
            'name': 'huge.png',
            'allowed': false,
            'blockers': ['文件 huge.png 超过内联发送上限（8 MB），请先压缩或换一张更小的图'],
            'attachmentId': 'att-9',
          },
        ],
      ),
    );

    await tester.runAsync(() => store.attachFiles([_tempFile('huge.png')]));
    await tester.pumpAndSettle();

    expect(store.preflight?.allowed, isFalse);
    expect(store.preflight?.blockersAt(0).single, contains('内联发送上限'));

    final send = tester.widget<FilledButton>(
      find.ancestor(of: find.text('发送'), matching: find.byType(FilledButton)),
    );
    expect(send.onPressed, isNull, reason: '准入不通过时不允许发送');

    // 点了也只是给出阻断理由，不会真的建 Run
    await tester.enterText(find.byType(TextField), '这张图');
    await store.send('这张图');
    await tester.pumpAndSettle();
    expect(runBodies, isEmpty);
    expect(store.notice, contains('已阻断发送'));
    // 提示横幅是"顺带提示"，最多三行（2026-11-19 用户报：长提示把输入区顶掉大半屏）
    final banner = find.textContaining('已阻断发送');
    expect(banner, findsOneWidget);
    expect(
      tester.widget<Text>(banner).maxLines,
      3,
      reason: '输入区上方的提示最多三行，超出用省略号，悬停看全文',
    );
  });

  testWidgets('上传失败：如实报错，附件不进托盘（也不会把文字发出去）', (tester) async {
    final store = await _pump(
      tester,
      client: _backend(uploadItems: const [], uploadStatus: 400),
    );

    await tester.runAsync(() => store.attachFiles([_tempFile('a.bin')]));
    await tester.pumpAndSettle();

    expect(store.attachments, isEmpty);
    expect(store.error, contains('附件上传失败'));
    expect(store.error, contains('无法识别文件 a.bin 的真实类型'));
  });

  testWidgets('部分成功：成功的进托盘，失败的逐个列出来', (tester) async {
    final store = await _pump(
      tester,
      client: _backend(
        uploadItems: [_dto('att-2', 'ok.png', 'image')],
        uploadFailed: [
          {'fileName': 'bad.bin', 'reason': '无法识别文件 bad.bin 的真实类型'},
        ],
      ),
    );

    await tester.runAsync(
      () => store.attachFiles([_tempFile('ok.png'), _tempFile('bad.bin')]),
    );
    await tester.pumpAndSettle();

    expect(store.attachments.single.id, 'att-2');
    expect(store.notice, contains('bad.bin'));
    expect(store.notice, contains('无法识别'));
  });

  // -------------------------------------------------------------------------
  //  Ctrl+V 粘贴附件
  // -------------------------------------------------------------------------

  testWidgets('Ctrl+V 粘截图：位图转成 PNG 后挂成附件', (tester) async {
    // 截图的真实形状：剪贴板里**没有文件**，只有一张位图。
    _mockClipboard(image: {'format': 'bmp', 'bytes': _tinyBmp()});
    final store = await _pump(
      tester,
      client: _backend(uploadItems: [_dto('att-clip', '剪贴板图片.png', 'image')]),
    );

    await _pressCtrlV(tester);

    expect(uploadCalls, 1, reason: '★ 截图必须走上传，而不是"什么都没发生"');
    // 上游只收 png/jpeg/webp/gif：BMP 必须在这里转掉（否则网关卡在签名上）
    expect(lastUploadBody, isNotNull, reason: '上传请求要真的发出去');
    expect(
      _containsSignature(lastUploadBody!),
      isTrue,
      reason: '★ 发出去的必须是 PNG，不能把剪贴板里的 BMP 原样丢给后端',
    );
    expect(store.attachments.single.id, 'att-clip');
    expect(
      thumbUrls(tester)
          .any((u) => u.endsWith('/api/ai/attachments/att-clip/thumb')),
      isTrue,
    );
  });

  testWidgets('Ctrl+V 粘文件：仍是"按路径上传"那条老路', (tester) async {
    final file = _tempFile('cat.png');
    _mockClipboard(files: [file.path]);
    final store = await _pump(
      tester,
      client: _backend(uploadItems: [_dto('att-1', 'cat.png', 'image')]),
    );

    await _pressCtrlV(tester);

    expect(uploadCalls, 1);
    expect(store.attachments.single.id, 'att-1');
    expect(store.error, isNull);
  });

  testWidgets('剪贴板里既没文件也没图：Ctrl+V 照常粘文本', (tester) async {
    _mockClipboard();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // 只拦剪贴板文本这一个方法；其余平台调用原样返回 null
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': '粘进来的字'};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final store = await _pump(
      tester,
      client: _backend(uploadItems: [_dto('att-1', 'cat.png', 'image')]),
    );

    await _pressCtrlV(tester);

    // 事件被我们吃掉了，所以"还回去"这一步是唯一让文本能进来的路
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '粘进来的字',
    );
    expect(uploadCalls, 0);
    expect(store.attachments, isEmpty);
  });

  // -------------------------------------------------------------------------
  //  附件右键菜单（与画廊详情页同一套复制动作）
  // -------------------------------------------------------------------------

  testWidgets('托盘附件右键：复制文件名、移除附件', (tester) async {
    // 桌面形态：右键菜单在真机（Windows）上才能派上用场。
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final store = await _pump(
      tester,
      client: _backend(uploadItems: [_dto('att-1', 'cat.png', 'image')]),
    );
    final copied = _captureClipboard(tester);

    await tester.runAsync(() => store.attachFiles([_tempFile('cat.png')]));
    await tester.pumpAndSettle();

    final tile = find.byKey(const ValueKey('attach-att-1'));
    expect(tile, findsOneWidget);
    await _rightClick(tester, tile);
    expect(find.text('复制文件地址'), findsOneWidget);
    expect(find.text('复制文件名'), findsOneWidget);
    expect(find.text('移除附件'), findsOneWidget);

    await tester.tap(find.text('复制文件名'));
    await tester.pumpAndSettle();
    expect(copied.last, 'cat.png');

    // 右键也能移除：不用非去点右上角那个小叉
    await _rightClick(tester, tile);
    await tester.tap(find.text('移除附件'));
    await tester.pumpAndSettle();
    expect(store.attachments, isEmpty);
  });

  testWidgets('消息气泡里的附件右键：复制文件地址', (tester) async {
    // 气泡正文外面包着 `SelectionArea`：桌面平台下右键要落在附件上，
    // 而不是被文本选择抢走 —— 这条用 Windows 平台跑才算数。
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final store = await _pump(
      tester,
      client: _backend(uploadItems: [_dto('att-1', 'cat.png', 'image')]),
    );
    final copied = _captureClipboard(tester);

    await tester.runAsync(() => store.attachFiles([_tempFile('cat.png')]));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '看看这张图');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();

    final bubble = find.byKey(const ValueKey('msg-att-att-1'));
    expect(bubble, findsOneWidget, reason: '发出去之后气泡里仍能看到附件');
    await _rightClick(tester, bubble);
    expect(find.text('复制文件地址'), findsOneWidget);
    expect(find.text('移除附件'), findsNothing, reason: '已经发出去的附件不该从这里移除');

    await tester.tap(find.text('复制文件地址'));
    await tester.pumpAndSettle();
    expect(copied.last, endsWith('/api/ai/attachments/att-1/file'));
  });
}

/// 在目标控件上按鼠标右键。
Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tapAt(tester.getCenter(finder), buttons: kSecondaryMouseButton);
  await tester.pumpAndSettle();
}

/// 拦下剪贴板写入，返回收集到的文本。
List<String> _captureClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}
