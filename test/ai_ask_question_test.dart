// 回归（`ask_user_question` 的作答体验）：
//
//   ① 提问需**给出选项**，点击即答；末尾**固定**提供"自己输入答案"
//      （末尾选项固定为"由自己输入答案"）；
//   ② 提问期间**接管聊天下部的模块**（原来的输入框整块换成答题卡），
//      参考 DeepSeek Harness 的 composer takeover —— 答完 / 跳过后普通输入框自动回来。
//
// 两条均为"界面结构"级约定：结构缺失会导致无法判断如何作答，因此这里
// 走真实链路（起一次 Run + 手拼 SSE 的 `user.question` 事件），把四件事钉住：
//   · `user.question` 到达后：答题卡出现、问题与选项都在、末尾固定是"自己输入答案"；
//   · 点选项 → POST /api/ai/questions/{id}/answer（带 optionIndex、不带文字）；
//   · 自己打字 → POST 带上 answer 文本；
//   · 跳过 → POST .../skip；答完输入区**让位**（普通输入框回来）。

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
import 'package:viewer/widgets/zoomable_image_view.dart';

const _questionId = 'q-1';
const _question = '这次用哪张参考图？';
const _options = ['用附件里的那张猫', '用上一轮的图'];

/// 同一张卡里的第 2、3 题（多问改造，2026-09-22）。
const _q2 = 'q-2';
const _q3 = 'q-3';
const _q2Options = ['1024x1536', '1536x1024'];

/// 超过旧快照 6000 字上限的长正文：必须原样显示，不能带省略号。
final String _longCardPrompt =
    '${List.filled(800, '角色细节很长的自然语言描述').join('，')}。全文结尾不能丢。';

/// 按真实 SSE 格式拼事件（冒号后必须有空格）。
String _sse(int seq, String type, String dataJson) =>
    'id: $seq\nevent: $type\ndata: $dataJson\n\n';

/// 假后端收到的"答题"请求（按顺序）：用来断言界面上的动作真的打到了对的接口。
final List<Map<String, dynamic>> answered = [];

/// 假后端收到的跳过请求。
final List<String> skipped = [];

/// 提问事件（`user.question` 的 payload 就是 `PendingQuestion.toJson()`）。
///
/// ⚠️ **这里刻意长得和真后端一模一样**（2026-09-21 按 `ai_run_events` 里那条真事件抄的）：
///  - 真事件里**没有 `callId`**（不要加，加了就测不出下面那个 bug）；
///  - `question` 是**内层对象**：`PendingQuestion.toJson()` 整份塞在 `question` 键下，
///    外面只多一个 `runId`。
/// 老形状：`PendingQuestion` 的字段**平铺**在 data 顶层（`question` 是问题文字那个字符串）。
String _askPayload({
  required bool nested,
  bool withImages = false,
  bool withCards = false,
  bool withRichCard = false,
  String question = _question,
}) {
  final q = <String, dynamic>{
    'questionId': _questionId,
    'runId': 'r1',
    'conversationId': 'c1',
    'question': question,
    'header': '选择题',
    'options': _options,
    'allowFreeText': true,
    'answered': false,
    'askedAt': 1,
    // 按设定图逐部位确认（2026-11-04）：题目带裁图、选项带示意图
    if (withImages) ...{
      'imageUrl': '/api/ai/attachments/crop-1/file',
      'optionImages': ['/api/ai/attachments/opt-1/file', ''],
    },
    // 2026-12-20：选项指向本机库里已录入的记录（只读快照由后端生成）。
    if (withCards)
      'optionCards': [
        {
          'kind': 'style_card',
          'id': 5,
          'title': '灰蓝·哑光细线',
          'preview': '灰蓝色调、哑光细线与柔和逆光。',
          'sections': [
            {'label': '正面提示词', 'value': '灰蓝色调、哑光细线与柔和逆光。'},
            {'label': '负面提示词', 'value': '不要过曝'},
          ],
        },
        null,
      ],
    if (withRichCard)
      'optionCards': [
        {
          'kind': 'character_card',
          'id': 7,
          'title': '长文角色卡',
          'preview': _longCardPrompt,
          'examples': [
            {
              'id': 101,
              'kind': 'IMAGE',
              'title': '竖图示例',
              'width': 1024,
              'height': 1536,
              'thumbUrl': '/api/media/101/thumb',
              'fileUrl': '/api/media/101/file',
              'nsfw': false,
            },
            {
              'id': 102,
              'kind': 'IMAGE',
              'title': '横图示例',
              'width': 1536,
              'height': 1024,
              'thumbUrl': '/api/media/102/thumb',
              'fileUrl': '/api/media/102/file',
              'nsfw': false,
            },
          ],
          'sections': [
            {'label': '正面提示词', 'value': _longCardPrompt},
            {'label': '负面提示词', 'value': '模糊、变形'},
          ],
        },
        null,
      ],
  };
  return jsonEncode(nested ? {'runId': 'r1', 'question': q} : q);
}

/// `user.question` **之前**一定会先来这两条（工具调用是"先 requested、再 started、
/// 然后才轮到工具自己去问"）。它们的 `callId` 是**模型的调用号**，
/// 与 `user.question` 里的 `questionId` **不是同一个值** ——
/// 2026-09-21 的 bug 就出在这里：提问卡被挂在 `questionId` 这个键上，
/// 于是 `pendingQuestion` 在 `callId` 那条上找不到问题，输入区永远不接管。
/// 一卡多题（2026-09-22）：一次调用发**一题一条** `user.question`，都挂同一个 `callId`。
String _pagedPayload() {
  Map<String, dynamic> q(
    String id,
    String text, {
    required int index,
    List<String> options = const [],
    bool multi = false,
    String? header,
  }) => {
    'questionId': id,
    'runId': 'r1',
    'conversationId': 'c1',
    'question': text,
    'header': ?header,
    'options': options,
    'allowFreeText': true,
    'answered': false,
    'askedAt': 1,
    'index': index,
    'total': 3,
    'groupId': 'g-1',
    'multiSelect': multi,
  };

  return _sse(
        3,
        'user.question',
        jsonEncode({
          'runId': 'r1',
          'question': q(
            _questionId,
            _question,
            index: 0,
            options: _options,
            header: '参考图',
          ),
        }),
      ) +
      _sse(
        4,
        'user.question',
        jsonEncode({
          'runId': 'r1',
          'question': q(
            _q2,
            '出多大？',
            index: 1,
            options: _q2Options,
            multi: true,
            header: '输出尺寸',
          ),
        }),
      ) +
      _sse(
        5,
        'user.question',
        jsonEncode({
          'runId': 'r1',
          'question': q(_q3, '还有别的要交代的吗？', index: 2, header: '备注'),
        }),
      );
}

String _askToolEvents() =>
    _sse(
      1,
      'tool.requested',
      jsonEncode({
        'runId': 'r1',
        'callId': _callId,
        'name': 'ask_user_question',
        'arguments': '{"question":"$_question"}',
        'approval': 'not_required',
      }),
    ) +
    _sse(
      2,
      'tool.started',
      jsonEncode({'callId': _callId, 'name': 'ask_user_question'}),
    );

const _callId = 'call_00_w3oy2hgdwhoanKYvvw2Y8083';

/// 事件体的拼装（抽出来是为了在用例里能断言"假后端真的发了这些事件"）。
String _body({
  bool nested = true,
  bool paged = false,
  bool withImages = false,
  bool withCards = false,
  bool withRichCard = false,
  String? question,
}) =>
    _sse(0, 'run.started', '{"runId":"r1"}') +
    _sse(1, 'message.started', '{"messageId":"a1"}') +
    // 真事件的顺序：tool.requested → tool.started → user.question
    _askToolEvents() +
    (paged
        ? _pagedPayload()
        : _sse(
            3,
            'user.question',
            _askPayload(
              nested: nested,
              withImages: withImages,
              withCards: withCards,
              withRichCard: withRichCard,
              question: question ?? _question,
            ),
          )) +
    _askCompleted();

/// Run 收尾时的落库形态（parts 里那条 `tool_call` + `tool_result`）：
/// 答完之后这张卡要切成"已回答"，历史里一眼能看出这一轮基于什么做的。
String _askCompleted() =>
    _sse(
      4,
      'message.completed',
      jsonEncode({
        'messageId': 'a1',
        'text': '好的。',
        'steps': 1,
        'parts': [
          {'type': 'text', 'text': '好的。'},
          {
            'type': 'tool_call',
            'toolCallId': _questionId,
            'jsonPayload': {
              'name': 'ask_user_question',
              'arguments': '{"question":"$_question"}',
            },
          },
          {
            'type': 'tool_result',
            'toolCallId': _questionId,
            'text': '【用户回答】',
            'jsonPayload': {
              'name': 'ask_user_question',
              'ok': true,
              'question': {
                'questionId': _questionId,
                'question': _question,
                'options': _options,
                'allowFreeText': true,
                'answered': true,
              },
            },
          },
        ],
      }),
    ) +
    _sse(5, 'run.completed', '{"runId":"r1"}');

/// 假后端：SSE 里 `user.question` 之后**还跟着** `message.completed` + `run.completed`
/// —— 该收尾在"回答之后"发生。事件流是**一次性全部给出**的（客户端的
/// `runEvents` 一次性读完再逐条 yield），但客户端的 `_consumeRun` 会在
/// `user.question` 那条上挂住等回答，所以用例看到的仍然是"提问时 Run 还没结束"。
class _Fake {
  /// true = 用**老的平铺形状**发 `user.question`（回归用）。
  bool flatQuestionPayload = false;

  /// true = 一次问 **3 题**（一张卡分页；第 2 题是多选）。
  bool paged = false;

  /// true = 提问带图（题目配图 + 第一个选项的示意图）。
  bool withImages = false;

  /// true = 第一个选项指向库里的一张画风卡（带只读快照）。
  bool withCards = false;

  /// true = 第一个选项指向一张长文角色卡（全文 + 两张不同比例的示例图）。
  bool withRichCard = false;

  /// 非空 = 用这段超长正文代替默认问题（测长问题折叠）。
  String? longQuestionText;

  /// true = 回答 / 跳过请求先不返回，等用例逐题放行（测提交并发与等待态）。
  bool holdQuestionResponses = false;
  final List<Completer<void>> questionResponseGates = [];

  List<Map<String, dynamic>> _messages() => [
    {
      'id': 'u1',
      'conversationId': 'c1',
      'seq': 1,
      'role': 'user',
      'status': 'complete',
      'text': '帮我生一张图',
      'parts': [
        {'type': 'text', 'text': '帮我生一张图'},
      ],
    },
    {
      'id': 'a1',
      'conversationId': 'c1',
      'seq': 2,
      'role': 'assistant',
      // 还在等回答：这一轮没收尾（真后端此时也还是 streaming）
      'status': 'streaming',
      'text': '好的。',
      'parts': [
        {'type': 'text', 'text': '好的。'},
      ],
    },
  ];

  MockClient client() => MockClient((request) async {
    final path = request.url.path;
    Object body;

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
          'id': 'm-text',
          'displayName': '纯文本模型',
          'inputModalities': ['text'],
          'tools': true,
          'reasoning': false,
          'thinkingEfforts': <String, String>{},
          'capabilitySource': 'manual',
          'enabled': true,
        },
      ];
    } else if (path == '/api/ai/conversations' && request.method == 'POST') {
      body = {
        'id': 'c1',
        'title': '新对话',
        'providerId': 'local-gw',
        'modelId': 'm-text',
        'messageCount': 0,
      };
    } else if (path == '/api/ai/conversations') {
      body = [
        {'id': 'c1', 'title': '新对话', 'messageCount': 2, 'archived': false},
      ];
    } else if (path == '/api/ai/conversations/c1/messages') {
      body = _messages();
    } else if (path == '/api/ai/conversations/c1/runs') {
      body = {'runId': 'r1', 'assistantMessageId': 'a1', 'userMessageId': 'u1'};
    } else if (path == '/api/ai/runs/r1/events') {
      // 客户端 `runEvents` 会把整条流读完再逐条 yield，所以这里**一次性**
      // 把"提问 + 收尾"都给出去。用例看到的仍然是"提问时 Run 还没结束"：
      // `_consumeRun` 在 `user.question` 事件上等待回答。
      return http.Response.bytes(
        utf8.encode(
          _body(
            nested: !flatQuestionPayload,
            paged: paged,
            withImages: withImages,
            withCards: withCards,
            withRichCard: withRichCard,
            question: longQuestionText ?? _question,
          ),
        ),
        200,
        headers: {'content-type': 'text/event-stream; charset=utf-8'},
      );
    } else if (path.startsWith('/api/ai/questions/') &&
        path.endsWith('/answer')) {
      answered.add({
        'id': path.split('/')[4],
        ...jsonDecode(request.body) as Map<String, dynamic>,
      });
      if (holdQuestionResponses) {
        final gate = Completer<void>();
        questionResponseGates.add(gate);
        await gate.future;
      }
      body = {'accepted': true};
    } else if (path.startsWith('/api/ai/questions/') &&
        path.endsWith('/skip')) {
      skipped.add(path.split('/')[4]);
      if (holdQuestionResponses) {
        final gate = Completer<void>();
        questionResponseGates.add(gate);
        await gate.future;
      }
      body = {'accepted': true};
    } else if (path == '/api/ai/runs/r1/question') {
      body = {'pending': false};
    } else if (path == '/api/ai/comfy/jobs') {
      body = {'running': 0, 'pending': 0, 'jobs': <Object>[]};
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

/// 起一次 Run 并等到提问卡出现（事件流挂在提问上，Run 不会结束）。
Future<AiWorkspaceStore> _openAsk(
  WidgetTester tester,
  _Fake fake, {
  Size size = const Size(1400, 1200),
  String expectedQuestionId = _questionId,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = AiWorkspaceStore(
    api: AiApiClient(settings.baseUrl, client: fake.client()),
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

  unawaited(store.send('帮我生一张图'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  expect(
    store.pendingQuestion?.questionId,
    expectedQuestionId,
    reason: '事件到了就该进"等你回答"状态',
  );
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    answered.clear();
    skipped.clear();
  });

  testWidgets('提问接管输入区：选项 + 末尾固定「自己输入答案」', (tester) async {
    // 窗口给大一点：答题卡里那段选项在窄/矮窗口下是**内部滚动**的，
    // "末尾固定项"会被滚出可视区（那是设计使然，不是 bug），这里要看到它就得有地方放。
    await _openAsk(tester, _Fake(), size: const Size(1400, 1200));

    // 选项与末尾固定项都在**底部被接管的输入区**里（气泡里那张卡是折叠的）
    expect(find.text(_question), findsWidgets, reason: '问题要显示出来');
    expect(
      find.byKey(const Key('ai-ask-composer-a2ui-surface')),
      findsOneWidget,
      reason: '提问接管输入区的答题卡要走 A2UI 受控目录',
    );
    expect(
      find.byKey(const Key('ai-ask-card-a2ui-surface')),
      findsOneWidget,
      reason: '气泡里的提问记录卡要走 A2UI 受控目录',
    );
    expect(find.byKey(const Key('ask-composer-option-0')), findsOneWidget);
    expect(find.byKey(const Key('ask-composer-option-1')), findsOneWidget);
    expect(find.byKey(const Key('ask-answer-field')), findsOneWidget);
    expect(find.text('跳过本题'), findsOneWidget);
    // 注意：这里**不**断言「停止生成」——那条只在 Run 还活着时画，
    // 而这个假后端的流已经把它后面的 run.completed 一起给了（见 `_Fake` 的注释）。
  });

  // 现象（截图）：提问一出现，输入区占据大半屏，消息区仅剩一条窄缝，
  // 底行（跳过本题 / 提交）下面拖着一大片空白。
  // 根因：`_AskComposer` 根 `Column` 用默认的 `mainAxisSize.max`，
  // 把页面给输入区设的**上限**（窗口高度的 85%）当成了实际高度。
  // 普通输入区那条 `Column` 早就写成 min 了，接管时丢了这一条。
  testWidgets('提问接管输入区时按内容取高：底行贴着窗口底部，不吃掉消息区', (tester) async {
    const size = Size(1400, 900);
    await _openAsk(tester, _Fake(), size: size);

    final skip = tester.getRect(find.byKey(const Key('ask-skip-current')));
    expect(
      size.height - skip.bottom,
      lessThan(40),
      reason: '输入区要贴着窗口底部；在半空结束就是"下面拖着一大片空白"',
    );
  });

  // 2026-11-16 真机：手机弹出键盘后提问卡的底行（跳过本题 / 提交）显示不全。
  // 根因：`_AskComposer` 根 Column 没有滚动容器，键盘把 body 压矮后内容直接
  // 溢出（底行被裁掉）。现在整块向上滚，底行永远先看得见。
  testWidgets('手机 + 键盘：提问卡底行完整可见、不溢出', (tester) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 150);
    await _openAsk(tester, _Fake(), size: const Size(817, 384));

    expect(tester.takeException(), isNull, reason: '提问卡 + 键盘不许 overflow');
    const limit = 384.0 - 150.0;
    for (final key in [
      const Key('ask-skip-current'),
      const Key('ask-answer-submit'),
    ]) {
      final rect = tester.getRect(find.byKey(key));
      expect(rect.bottom, lessThanOrEqualTo(limit), reason: '$key 必须完整落在键盘上方');
      expect(rect.top, greaterThanOrEqualTo(0));
    }
  });

  // **根因回归**：`user.question` 事件中没有 `callId`，
  // 提问卡必须贴到 `tool.requested` 那条已经存在的调用上，不能按 `questionId` 另开一条。
  // 另开一条的后果：工具卡一直显示"运行中"，提问卡不出现、输入区不接管。
  testWidgets('提问卡贴在模型那条调用上：只有一张卡、callId 不被 questionId 顶掉', (tester) async {
    final store = await _openAsk(tester, _Fake());
    final message = store.messages.firstWhere((m) => !m.isUser);

    final calls = store.toolCallsFor(message);
    expect(calls, hasLength(1), reason: '一次提问只能有一条调用，别按 questionId 再开一条');
    expect(
      calls.single.callId,
      _callId,
      reason: '模型那条调用的 callId 不能被 questionId 顶掉',
    );
    expect(calls.single.question?.questionId, _questionId);
    expect(calls.single.question?.callId, _callId, reason: '问题里也要记着它挂在哪个调用上');

    // 界面上：一张**折叠的**提问卡（不要和底部输入区的选项重复一遍），
    // 外加底部被接管的答题区
    expect(find.text('参数'), findsNothing, reason: '提问卡不该画成工具卡（那张卡会摊出参数 JSON）');
    expect(find.text('ask_user_question'), findsNothing, reason: '提问卡不显示工具名');
    expect(find.text(_question), findsWidgets);
    // 折叠态：**只此一份**选项（气泡那张卡里没有），状态写着"等你回答 ↓"
    expect(find.text('等你回答 ↓'), findsOneWidget);
    expect(find.byKey(const Key('ask-composer-option-0')), findsOneWidget);
    expect(find.byKey(const Key('ask-answer-field')), findsOneWidget);
  });

  // 2026-12-12 用户报："提问卡片需要外部边界，之前有，某次改动被删了。"
  //
  // 根因：提问卡嵌在**助手气泡**里，而气泡本身就是 `AppSurfaces.raised` 面；
  // `raisedBox` 的描边是按"卡对页面"的对比度算出来的，同色时算出"不用画线"，
  // 于是深色下这张卡和气泡糊成一片、只剩一块什么都没有的空白区。
  //
  // 判据是**看得见的两件事**：底色与父气泡不同（不再同色），且有一条描边。
  testWidgets('提问卡自带外部边界：底色与气泡不同 + 有描边', (tester) async {
    final store = await _openAsk(tester, _Fake());

    final card = find.byKey(const Key('ai-ask-card'));
    expect(card, findsOneWidget, reason: '提问卡要带自己的 key，才量得着边界');

    final decoration =
        tester.widget<Container>(card).decoration as BoxDecoration;
    expect(decoration.border, isNotNull, reason: '提问卡必须有描边（之前被删的就是它）');
    expect((decoration.border! as Border).top.width, greaterThan(0));

    // 卡片的底色不能和它所在的气泡同色：同色时描边之外没有任何区分。
    final bubbleColor = tester
        .widget<Container>(
          find.byKey(ValueKey('ai-bubble-${store.messages.last.id}')),
        )
        .decoration;
    expect(
      decoration.color,
      isNot((bubbleColor as BoxDecoration).color),
      reason: '提问卡与气泡要能靠色差分得开，否则深色下就是"没有边界"',
    );
  });

  // 头部那个折叠/展开按钮这里**不点**：卡片与底部答题区各有一个"选择题"标题，
  // `tap` 的目标稳定不下来；而它的行为只改本地展示状态。要守住的是**默认值**：
  //   · 提问中 → 折叠，选项只在底部那一份（本用例）；
  //   · 已回答 → 展开成"问题 + 答案"两行。
  testWidgets('提问中的卡默认折叠：选项不重复画', (tester) async {
    final store = await _openAsk(tester, _Fake(), size: const Size(1400, 1200));

    expect(find.byKey(const Key('ask-composer-option-0')), findsOneWidget);
    // 折叠态下气泡里那张卡没有选项行（`ask-composer-*` 这套 key 只给底部那一份）
    expect(find.text('等你回答 ↓'), findsOneWidget);
    expect(store.pendingQuestion?.questionId, _questionId);
  });

  testWidgets('矮窗口下选项再多，"自己输入答案"那行也永远在（内部滚动只滚选项）', (tester) async {
    // 6 个选项 + 只有 500 高：选项区内部滚动，"自己输入答案"与提交按钮必须照旧可见
    await _openAsk(tester, _Fake(), size: const Size(1000, 500));

    expect(find.text('自己输入答案（Enter 提交）'), findsOneWidget);
    expect(find.byKey(const Key('ask-answer-submit')), findsOneWidget);
    expect(find.text('跳过本题'), findsOneWidget);
  });

  testWidgets('点选项即答：POST 带 optionIndex，答完输入区让位', (tester) async {
    final store = await _openAsk(tester, _Fake());

    // 点底部输入区里的第一个选项（key 能精确定到那一份；气泡里那张卡是折叠的）
    await tester.tap(find.byKey(const Key('ask-composer-option-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(answered.single['optionIndex'], 0);
    expect(
      answered.single['answer'],
      isNull,
      reason: '点选项走 optionIndex，别再带一段文字',
    );
    expect(store.pendingQuestion, isNull, reason: '答完就该退回普通输入区');
    expect(find.byKey(const Key('ask-answer-field')), findsNothing);
  });

  testWidgets('自己输入答案：POST 带文本', (tester) async {
    await _openAsk(tester, _Fake());

    await tester.enterText(
      find.byKey(const Key('ask-answer-field')),
      '用我自己传的那张',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(answered.single['answer'], '用我自己传的那张');
    expect(answered.single['optionIndex'], isNull);
  });

  // **第二个根因**：后端此前把 `PendingQuestion` **平铺**在事件
  // data 顶层（`data['question']` 于是是**问题文字**，不是对象），客户端按嵌套形状解，
  // 解出来 null → 界面永远不解出提问。现在两边都认，这里把老形状也钉住。
  testWidgets('老的平铺形状也认：question 是字符串 + 有 questionId 就当成一份 PendingQuestion', (
    tester,
  ) async {
    final fake = _Fake()..flatQuestionPayload = true;
    final store = await _openAsk(tester, fake);

    expect(store.pendingQuestion?.questionId, _questionId);
    expect(find.byKey(const Key('ask-composer-option-0')), findsOneWidget);
    expect(find.byKey(const Key('ask-answer-field')), findsOneWidget);
  });

  testWidgets('跳过本题：POST .../skip', (tester) async {
    final store = await _openAsk(tester, _Fake());

    await tester.tap(find.byKey(const Key('ask-skip-current')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(skipped, [_questionId]);
    expect(store.pendingQuestion, isNull);
  });

  testWidgets('窄窗口下答题卡排得下：输入框与提交按钮都在，不溢出', (tester) async {
    // 窗口窄到 360（App 的最小宽度是 320）：答题卡里的选项行 / 输入行 / 底行都要自己折，
    // 不能横向溢出 —— 溢出在 `flutter test` 里会直接抛异常，这个用例就是那道闸。
    await _openAsk(tester, _Fake(), size: const Size(360, 900));

    expect(find.byKey(const Key('ask-answer-field')), findsOneWidget);
    expect(find.byKey(const Key('ask-answer-submit')), findsOneWidget);
    expect(find.text('跳过本题'), findsWidgets);
  });

  testWidgets('矮窗口 + 带图：配图与选项一起收紧，作答入口不被挤没', (tester) async {
    // 500 高：180 的配图 + 240 的选项区会把整块撑破；这里钉住"收一收之后仍在"。
    await _openAsk(
      tester,
      _Fake()..withImages = true,
      size: const Size(1000, 500),
    );

    expect(
      find.byKey(const Key('ask-composer-question-image')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('ask-answer-field')), findsOneWidget);
    expect(find.byKey(const Key('ask-answer-submit')), findsOneWidget);
  });

  // ---- 多问形态（参照 DSH）--------------------------------
  // 一张卡装多题、分页、「最后一页按钮变提交」、多选题画复选框、
  // 答案可为空（未作答的题按"跳过"发送 = 告知模型"未回答"）。

  testWidgets('一卡三题：分页「第 N/M 题」，最后一页按钮变「提交」，逐题作答', (tester) async {
    final store = await _openAsk(
      tester,
      _Fake()..paged = true,
      size: const Size(1400, 1400),
      expectedQuestionId: _q3,
    );

    // 第 1 题（单选）
    expect(find.text('第 1/3 题'), findsOneWidget);
    expect(find.text('下一题'), findsOneWidget, reason: '中间页的按钮是「下一题」，不是「提交」');
    await tester.tap(find.byKey(const Key('ask-composer-option-1')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();

    // 第 2 题（多选）
    expect(find.text('第 2/3 题'), findsOneWidget);
    expect(find.text('可多选（选完按「下一题」）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('ask-composer-option-0')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('ask-composer-option-1')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();

    // 第 3 题（没有选项、什么都不填）→ 最后一页
    expect(find.text('第 3/3 题'), findsOneWidget);
    expect(find.text('提交'), findsOneWidget);
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 逐题发回：第 1 题 optionIndex、第 2 题多选拼成文字、第 3 题空答案 → skip
    expect(answered.map((e) => e['id']).toList(), [_questionId, _q2]);
    expect(answered[0]['optionIndex'], 1);
    expect(answered[1]['answer'], '1024x1536、1536x1024');
    expect(skipped, [_q3], reason: '空答案按"跳过"发 —— 模型要知道"用户没回答"，不是"没问过"');
    expect(store.pendingQuestion, isNull, reason: '整卡答完才收起；只答一题就收会让模型白等');
  });

  // 2026-12-06 用户："折叠了跟没折叠一样"（截了一张已回答的多题卡）。
  // 根因：收起态照样把每题的问题与答案整段摊着，而多题卡的展开态只多出一行
  // "去下面答题卡"的提示（答完之后那句话已经不成立）—— 点箭头看起来毫无变化。
  // 现在与结尾提问那张记录卡同一套：收起只剩标题 +「已回答」，展开才看问题与答案。
  testWidgets('已回答的多题卡：收起只剩一行，展开才看问题与答案', (tester) async {
    await _openAsk(
      tester,
      _Fake()..paged = true,
      size: const Size(1400, 1400),
      expectedQuestionId: _q3,
    );

    // 逐题答完（第 1 题选选项，第 2、3 题直接往下一题 = 跳过）
    await tester.tap(find.byKey(const Key('ask-composer-option-1')));
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const Key('ask-answer-submit')));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 50));

    // 答完默认展开：问题与答案都在
    expect(find.text(_question), findsOneWidget, reason: '答完默认展开，历史里要看得见问了什么');
    expect(find.text('已回答'), findsOneWidget);
    expect(
      find.text(_options[0]),
      findsNothing,
      reason: '答完后只留问题与答案，不能还挂着第一题的选项',
    );
    expect(find.text('自己输入答案'), findsNothing, reason: '答完后不再出现答案输入入口');

    // 收起：只剩标题行，问题整块消失
    await tester.tap(find.text('已回答'));
    await tester.pump();
    expect(find.text(_question), findsNothing, reason: '收起后不该还摊着问题与答案');
    expect(find.text('已回答'), findsOneWidget, reason: '收起后标题与徽标仍在');

    // 再展开：问题回来
    await tester.tap(find.text('已回答'));
    await tester.pump();
    expect(find.text(_question), findsOneWidget);
  });

  testWidgets('提交整张卡：各题同时发出，等待时按钮显示提交中', (tester) async {
    final fake = _Fake()
      ..paged = true
      ..holdQuestionResponses = true;
    final store = await _openAsk(
      tester,
      fake,
      size: const Size(1400, 1400),
      expectedQuestionId: _q3,
    );

    // 三道题都不选，直接翻到最后一页提交（未作答的题按"跳过"发）。
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();
    expect(find.text('第 3/3 题'), findsOneWidget);

    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();
    expect(
      fake.questionResponseGates.length,
      3,
      reason: '三题一起发，不能等前一题返回才发下一题',
    );
    expect(find.text('提交中…'), findsOneWidget, reason: '等待期间按钮要说明正在提交');

    for (final gate in fake.questionResponseGates) {
      gate.complete();
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(skipped.toSet(), {_questionId, _q2, _q3});
    expect(store.pendingQuestion, isNull, reason: '全部题收尾后答题卡让位给普通输入框');
    expect(find.text('提交中…'), findsNothing);
  });

  testWidgets('上一题：翻回去还能改，答案跟着题走', (tester) async {
    await _openAsk(
      tester,
      _Fake()..paged = true,
      size: const Size(1400, 1400),
      expectedQuestionId: _q3,
    );

    await tester.tap(find.byKey(const Key('ask-answer-submit'))); // 到第 2 题
    await tester.pump();
    expect(find.text('第 2/3 题'), findsOneWidget);

    await tester.tap(find.byKey(const Key('ask-prev-page')));
    await tester.pump();
    expect(find.text('第 1/3 题'), findsOneWidget);

    // 第 1 题选一个再往前走：第 1 题答的是选项、第 2 题什么都不选
    await tester.tap(find.byKey(const Key('ask-composer-option-0')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();
    expect(find.text('第 3/3 题'), findsOneWidget);
    await tester.tap(find.byKey(const Key('ask-answer-submit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(answered.single['id'], _questionId);
    expect(answered.single['optionIndex'], 0);
    // 第 2 题没作答 → 跳过
    expect(skipped, contains(_q2));
    expect(skipped, contains(_q3));
  });

  testWidgets('逐题跳过：跳过本题只收当前那一题，卡片继续等下一题', (tester) async {
    final store = await _openAsk(
      tester,
      _Fake()..paged = true,
      size: const Size(1400, 1400),
      expectedQuestionId: _q3,
    );

    expect(find.text('第 1/3 题'), findsOneWidget);
    await tester.tap(find.byKey(const Key('ask-skip-current')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(skipped, [_questionId]);
    expect(store.pendingQuestion, isNotNull, reason: '还有两题没答，卡片不能收');
    expect(find.text('第 2/3 题'), findsOneWidget, reason: '跳完自动翻到下一道没作答的题');
  });

  // 按设定图逐部位确认（2026-11-04）：AI 问细节时要**带上该部位的图**，
  // 选项前面也能贴示例图；没有图的那一项保持纯文字（不许画破图占位）。
  testWidgets('带图提问：题目配图与选项示意图都画出来', (tester) async {
    await _openAsk(
      tester,
      _Fake()..withImages = true,
      size: const Size(1400, 1200),
    );

    expect(
      find.byKey(const Key('ask-composer-question-image')),
      findsOneWidget,
      reason: '题目要带裁图，否则用户不知道问的是哪个部位',
    );
    // 图铺满整行时上下出现黑边，鼠标停留时「点击放大」
    // 还会把脸挡住。现在图是右侧一条窄栏、问题在左，而且不再有悬浮提示。
    final imageRect = tester.getRect(
      find.byKey(const Key('ask-composer-question-image')),
    );
    expect(imageRect.width, lessThan(320), reason: '配图是右侧窄栏，不再铺满整行');
    expect(find.byTooltip('点击放大'), findsNothing);
    expect(find.byKey(const Key('ask-option-image-0')), findsOneWidget);
    expect(
      find.byKey(const Key('ask-option-image-1')),
      findsNothing,
      reason: '没有图的那一项保持纯文字',
    );
  });

  // 现象（用户 2026-12-05 截图）：第 1 个选项前面是一个灰方块 + 放大镜，
  // 看不出这一项是什么，像是"附件坏了"。真因不是附件损坏：AI 给这一项贴了
  // **外链**（`imageUrl` 指向图床），那个图床对不带浏览器挑战的请求回 403，
  // 界面把这个地址当 `<img>` 拉，自然只剩破图。
  //
  // 现在只要图标取不到，这一项就**退回纯文字**：不留灰方块、不留放大镜 ——
  // 有文字就能作答，比一个让人怀疑附件坏了的占位强。
  testWidgets('选项图取不到：退回纯文字，不留破图占位', (tester) async {
    await _openAsk(
      tester,
      _Fake()..withImages = true,
      size: const Size(1400, 1200),
    );

    // 测试环境里网络图一定取不到（`flutter_test` 的 HttpClient 一律回 400）。
    // 给足两帧：第一帧失败落到 errorBuilder，第二帧父层把这一项换成纯文字。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.byKey(const Key('ask-option-image-0')),
      findsNothing,
      reason: '取不到的图不该继续占一个 56 见方的灰方块',
    );
    expect(
      find.byIcon(Icons.image_not_supported_outlined),
      findsNothing,
      reason: '破图图标会让用户以为附件坏了',
    );
    expect(find.text(_options[0]), findsOneWidget, reason: '文字与序号照旧，作答不受影响');
    expect(find.byKey(const Key('ask-answer-field')), findsOneWidget);
  });

  // 现象（用户 2026-11-19）：选项参考图只有 56 见方，看不清；想凑近看却只能点行 = 作答。
  // 现在点图走应用内大图，且**不落到作答那一层**。
  testWidgets('点选项参考图：弹应用内大图，题目仍在等你回答', (tester) async {
    final store = await _openAsk(
      tester,
      _Fake()..withImages = true,
      size: const Size(1400, 1200),
    );

    await tester.tap(find.byKey(const Key('ask-option-image-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      find.byType(ZoomableImageView),
      findsOneWidget,
      reason: '参考图要在应用内放大，不是跳浏览器',
    );
    expect(answered, isEmpty, reason: '看大图不能被当成选了这一项');
    expect(
      store.pendingQuestion?.questionId,
      _questionId,
      reason: '放大了不等于回答了，题目还得等',
    );

    await tester.tap(find.byTooltip('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(ZoomableImageView), findsNothing);
  });

  // 加了"点图放大"之后，选项行本身必须照旧一点即答（点图以外的地方）。
  testWidgets('带图提问：点选项文字仍然一点即答', (tester) async {
    await _openAsk(
      tester,
      _Fake()..withImages = true,
      size: const Size(1400, 1200),
    );

    await tester.tap(find.text(_options[0]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(answered.single['optionIndex'], 0, reason: '点文字这一带还是作答');
  });

  // 2026-12-23：问"本机库里已录入的东西"时，选项可指向那条记录的只读快照。
  // 选项上只露卡名入口；点入口看详情不算作答，点选项文字才作答。
  testWidgets('选项指向库记录：只露一行入口，点入口看详情不算作答', (tester) async {
    final store = await _openAsk(
      tester,
      _Fake()..withCards = true,
      size: const Size(1400, 1200),
    );

    final preview = find.byKey(
      const ValueKey('ask-card-snapshot-style_card-5'),
    );
    expect(preview, findsOneWidget, reason: '选项里要画那张画风卡的只读快照预览');
    expect(find.text('画风卡 · 灰蓝·哑光细线'), findsOneWidget);
    expect(
      find.text('灰蓝色调、哑光细线与柔和逆光。'),
      findsNothing,
      reason: '正文留到详情弹窗里展示，选项里不再铺开',
    );
    expect(find.byKey(const Key('ask-option-image-0')), findsNothing);

    await tester.ensureVisible(preview);
    await tester.pumpAndSettle();
    await tester.tap(preview);
    await tester.pumpAndSettle();

    expect(find.text('负面提示词'), findsOneWidget, reason: '点开能看快照详情');
    expect(find.text('不要过曝'), findsOneWidget);
    expect(answered, isEmpty, reason: '看预览不能被当成选了这一项');
    expect(store.pendingQuestion, isNotNull, reason: '题目还在等回答');

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('不要过曝'), findsNothing);

    await tester.tap(find.text(_options[0]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(answered.single['optionIndex'], 0, reason: '点文字这一带仍然作答');
  });

  testWidgets('选项库记录快照：入口卡不铺正文和示例图，详情里完整展示', (
    tester,
  ) async {
    await _openAsk(
      tester,
      _Fake()..withRichCard = true,
      size: const Size(1400, 1400),
    );

    final preview = find.byKey(
      const ValueKey('ask-card-snapshot-character_card-7'),
    );
    expect(preview, findsOneWidget, reason: '选项里要画那张角色卡的只读快照预览');
    expect(find.text('角色卡 · 长文角色卡'), findsOneWidget);
    expect(
      find.text(_longCardPrompt),
      findsNothing,
      reason: '正文只在点开的详情里展示，入口卡里不能铺全文',
    );

    expect(
      find.byKey(const ValueKey('ask-card-example-character_card-7-101-0')),
      findsNothing,
      reason: '示例图只在详情里展示，入口卡不再铺图',
    );
    expect(
      find.byKey(const ValueKey('ask-card-example-character_card-7-102-1')),
      findsNothing,
      reason: '示例图只在详情里展示，入口卡不再铺图',
    );

    await tester.ensureVisible(preview);
    await tester.pumpAndSettle();
    await tester.tap(find.text('角色卡 · 长文角色卡'));
    await tester.pumpAndSettle();

    expect(find.text('负面提示词'), findsOneWidget);
    expect(find.text('模糊、变形'), findsOneWidget);
    expect(
      find.text(_longCardPrompt),
      findsOneWidget,
      reason: '详情弹窗里要展示全文',
    );
    final detailVertical = find.byKey(
      const ValueKey('ask-card-detail-example-character_card-7-101-0'),
    );
    final detailHorizontal = find.byKey(
      const ValueKey('ask-card-detail-example-character_card-7-102-1'),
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
      closeTo(1024 / 1536, 1e-6),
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
      closeTo(1536 / 1024, 1e-6),
    );

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('负面提示词'), findsNothing);
  });

  testWidgets('超长问题默认收起 3 行，点「展开全文」能看全（2026-12-21）', (tester) async {
    // 真库里出现过 1996 字的退化问题，整段铺满屏幕。后端已经限长 + 拒绝重复；
    // 界面这边对旧数据 / 其他客户端写进来的超长问题也要默认收起。
    final longQuestion = List.filled(
      20,
      '这 36 条提示词接下来怎么用，你选一项或几项都行',
    ).join('；');
    expect(longQuestion.length, greaterThan(180));
    final fake = _Fake()..longQuestionText = longQuestion;
    await _openAsk(tester, fake);

    final toggle = find.byKey(const Key('ask-question-toggle'));
    expect(toggle, findsWidgets, reason: '超长问题要给出展开入口');
    final collapsed = tester
        .widgetList<Text>(find.text(longQuestion))
        .where((text) => text.maxLines == 3)
        .toList();
    expect(collapsed, isNotEmpty, reason: '默认只显示 3 行');
    expect(collapsed.first.overflow, TextOverflow.ellipsis);

    await tester.tap(toggle.first);
    await tester.pump();
    final expanded = tester
        .widgetList<Text>(find.text(longQuestion))
        .where((text) => text.maxLines == null)
        .toList();
    expect(expanded, isNotEmpty, reason: '展开后要能看全');
    expect(find.text('收起'), findsWidgets);
  });
}
