// 消息内相邻内容块之间不叠加外部间距（2026-12-20 用户要求收紧最后一段思考，
// 2026-12-21 用户要求把不同内容之间的大空档一并取消）：
// 正文、思考、工具卡、提问卡按内容顺序紧贴；只保留每个控件自己的按压 / 卡片留白。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/state/ai_workspace_store.dart';

import 'ai_home_test.dart' show buildAiHomePage;

const _replyText = '已生成：ace_music_flash_00007.mp3。\n\n请到画廊里查看。';
const _lastReasoning = '先看运行结果，再整理最终回复。';

List<Map<String, dynamic>> _historyWith(List<Map<String, dynamic>> parts) => [
  {
    'id': 'u1',
    'conversationId': 'c1',
    'seq': 1,
    'role': 'user',
    'status': 'complete',
    'text': '帮我生成一首音乐',
    'parts': [
      {'type': 'text', 'text': '帮我生成一首音乐'},
    ],
  },
  {
    'id': 'a1',
    'conversationId': 'c1',
    'seq': 2,
    'role': 'assistant',
    'status': 'complete',
    'text': _replyText,
    'parts': parts,
  },
];

List<Map<String, dynamic>> _conversations() => [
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

/// 打开历史会话 c1（首次加载落在空会话上，切出去再切回来才会真正读消息）。
Future<void> _pumpHistory(
  WidgetTester tester,
  List<Map<String, dynamic>> parts,
) async {
  tester.view.physicalSize = const Size(1200, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    await buildAiHomePage(
      conversations: _conversations(),
      historyMessages: _historyWith(parts),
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

void main() {
  testWidgets('最后一段思考与最终回复紧贴：收起只留按压留白，展开也不留块间距', (tester) async {
    await _pumpHistory(tester, [
      {'type': 'reasoning', 'text': _lastReasoning},
      {'type': 'text', 'text': _replyText},
    ]);

    final toggle = find.byKey(const Key('ai-reasoning-toggle'));
    final summary = find.textContaining('先看运行结果');
    final reply = find.textContaining('已生成：');
    expect(toggle, findsOneWidget);
    expect(summary, findsOneWidget);
    expect(reply, findsOneWidget);

    final toggleRect = tester.getRect(toggle);
    expect(toggleRect.height, greaterThanOrEqualTo(40), reason: '按压命中区不能因此缩小');
    expect(
      tester.getRect(reply).top - tester.getRect(summary).bottom,
      closeTo(4, 0.5),
      reason: '收起时摘要与最终回复之间只保留思考自身的 4px 按压留白，不再叠加 6px 块间距',
    );
    expect(
      tester.getRect(reply).top - toggleRect.bottom,
      closeTo(0, 0.5),
      reason: '思考面板底部不再额外占一截空白',
    );

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final expandedText = find.textContaining(_lastReasoning);
    expect(expandedText, findsOneWidget);
    expect(
      tester.getRect(reply).top - tester.getRect(expandedText).bottom,
      closeTo(0, 0.5),
      reason: '展开后最后一行思考与最终回复也不叠加块间距',
    );
  });

  testWidgets('相邻内容块不叠加外部间距：正文、思考与工具卡依次紧贴', (tester) async {
    Map<String, dynamic> call(String id, String reason) => {
      'type': 'tool_call',
      'toolCallId': id,
      'jsonPayload': {
        'name': 'comfy_get_run',
        'arguments': '{}',
        'reason': reason,
      },
    };
    Map<String, dynamic> result(String id) => {
      'type': 'tool_result',
      'toolCallId': id,
      'text': '{"status":"success"}',
      'jsonPayload': {'ok': true, 'name': 'comfy_get_run'},
    };
    await _pumpHistory(tester, [
      {'type': 'text', 'text': 'Let us recall.'},
      {'type': 'reasoning', 'text': '先查运行状态，避免重复。'},
      call('call-1', '查看这次运行'),
      result('call-1'),
      call('call-2', '再查一次运行'),
      result('call-2'),
      {'type': 'reasoning', 'text': '整理结果，准备回答。'},
      call('call-3', '确认运行结果'),
      result('call-3'),
      {'type': 'text', 'text': _replyText},
    ]);

    final text = find.textContaining('Let us recall.');
    final toggles = find.byKey(const Key('ai-reasoning-toggle'));
    final cards = [
      for (var i = 1; i <= 3; i++) find.byKey(ValueKey('a1-call-$i')),
    ];
    final reply = find.textContaining('已生成：');
    expect(toggles, findsNWidgets(2));
    for (final card in cards) {
      expect(card, findsOneWidget);
    }

    final textRect = tester.getRect(text);
    final toggleRects = [
      for (var i = 0; i < toggles.evaluate().length; i++)
        tester.getRect(toggles.at(i)),
    ];
    final cardRects = [for (final card in cards) tester.getRect(card)];
    final replyRect = tester.getRect(reply);

    expect(
      toggleRects[0].top - textRect.bottom,
      closeTo(0, 0.5),
      reason: '正文与思考之间不再叠加外部块间距',
    );
    expect(
      cardRects[0].top - toggleRects[0].bottom,
      closeTo(0, 0.5),
      reason: '思考与工具卡之间不再叠加外部块间距',
    );
    expect(
      cardRects[1].top - cardRects[0].bottom,
      closeTo(0, 0.5),
      reason: '连续工具卡之间不再叠加外层 wrapper 间距',
    );
    expect(
      toggleRects[1].top - cardRects[1].bottom,
      closeTo(0, 0.5),
      reason: '工具卡与下一段思考之间不再叠加外部块间距',
    );
    expect(
      cardRects[2].top - toggleRects[1].bottom,
      closeTo(0, 0.5),
      reason: '思考与后续工具卡之间不再叠加外部块间距',
    );
    expect(
      replyRect.top - cardRects[2].bottom,
      closeTo(0, 0.5),
      reason: '最后一张工具卡与最终回复之间不再叠加外部块间距',
    );
    expect(
      toggleRects[1].bottom -
          tester.getRect(find.textContaining('整理结果')).bottom,
      closeTo(4, 0.5),
      reason: '思考摘要只保留自身的 4px 按压留白',
    );
    final titleOffset =
        tester.getRect(find.text('查看这次运行')).top - cardRects[0].top;
    expect(
      titleOffset,
      inInclusiveRange(6, 11),
      reason: '工具卡只保留 A2UI 卡壳的一层内边距（约 9），不能再被外层容器垫到 15',
    );
  });
}
