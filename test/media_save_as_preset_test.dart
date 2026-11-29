// 「从产物存为预设」必须把**源提示词的工作流**一起带过去（2026-11-19）。
//
// 以前只复制正文与生成参数：存出来的预设没有工作流，`@` 面板里的
// 「直接用它的工作流」永远是灰的。这里钉住请求体带 `workflowFromPromptId`。

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/api_client.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/pages/media_detail_page.dart';
import 'package:viewer/state/library_store.dart';
import 'package:viewer/state/nsfw_store.dart';
import 'test_helpers.dart';

Map<String, dynamic> _mediaJson() => {
  'id': 1,
  'promptId': 1,
  'kind': 'IMAGE',
  'title': '带工作流的产物',
  'originalName': 'a.png',
  'storedName': 'a.png',
  'sizeBytes': 100,
  'width': 512,
  'height': 512,
  'favorite': false,
  'nsfw': false,
  'hasWorkflow': true,
  'fileUrl': '/api/media/1/file',
  'thumbUrl': '/api/media/1/thumb',
  'promptTitle': '夜景底稿',
  'promptPositive': '1girl, cyberpunk',
  'collectionSize': 1,
  'ownTags': <String>[],
  'promptTags': <String>[],
};

Map<String, dynamic> _promptJson() => {
  'id': 1,
  'title': '夜景底稿',
  'kind': 'IMAGE',
  'positivePrompt': '1girl, cyberpunk',
  'loras': <Map<String, dynamic>>[],
  'extraParams': <String, String>{},
  'negativeMode': 'keep',
  'favorite': false,
  'hasWorkflow': true,
  'mediaCount': 1,
  'tags': <Map<String, dynamic>>[],
};

void main() {
  disableDetailWindowsForTest();
  testWidgets('存为预设：请求体带上源提示词的 id，工作流一起复制', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Map<String, dynamic>? posted;
    final client = MockClient((request) async {
      final path = request.url.path;
      Object? body;
      var status = 200;
      if (path == '/api/prompts' && request.method == 'POST') {
        posted = (jsonDecode(request.body) as Map).cast<String, dynamic>();
        body = {
          ...posted!,
          'id': 77,
          'tags': <Map<String, dynamic>>[],
          'source': 'Manual',
          'hasWorkflow': true,
          'mediaCount': 0,
        };
        status = 201;
      } else if (path == '/api/media/1') {
        body = _mediaJson();
      } else if (path == '/api/prompts/1') {
        body = _promptJson();
      } else if (path == '/api/presets/1/media') {
        body = <Map<String, dynamic>>[];
      } else if (path == '/api/media') {
        body = {
          'items': [_mediaJson()],
          'total': 1,
          'page': 1,
          'size': 200,
          'pages': 1,
        };
      } else if (path == '/api/tags') {
        body = <Map<String, dynamic>>[];
      } else if (path == '/api/tags/categories') {
        body = <String>[];
      } else if (path == '/api/stats') {
        body = {
          'prompts': 1,
          'media': 1,
          'tags': 0,
          'favoritePrompts': 0,
          'favoriteMedia': 0,
          'byKind': <String, int>{},
          'byMediaKind': <String, int>{},
        };
      } else {
        status = 404;
        body = {'error': 'not found: $path'};
      }
      return http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    SharedPreferences.setMockInitialValues({});
    final settings = SettingsStore();
    await settings.load();
    final store = LibraryStore(
      settings,
      api: ApiClient(settings.baseUrl, client: client),
    );
    addTearDown(store.dispose);
    await store.refreshAll();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
          ChangeNotifierProvider<NsfwStore>(create: (_) => NsfwStore()),
        ],
        child: const MaterialApp(home: MediaDetailPage(mediaId: 1)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('存为预设'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).last, '夜景底稿（预设）');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(posted, isNotNull, reason: '存为预设必须真的发 POST /api/prompts');
    expect(
      posted!['workflowFromPromptId'],
      1,
      reason: '要把源提示词 id 交给后端，让它带上工作流原文与可提交的 API 图',
    );
    expect(posted!['title'], '夜景底稿（预设）');
    expect(find.textContaining('工作流也一起带上了'), findsOneWidget);
  });
}
