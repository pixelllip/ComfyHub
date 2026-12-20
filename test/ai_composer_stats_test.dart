import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:viewer/core/theme.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/widgets/ai_composer_stats.dart';

AiUsageSummary _summary({
  int steps = 5,
  int decodeMs = 34500,
  int decodeTokens = 6260,
  int? contextTokens = 24000,
  int? contextWindow = 200000,
}) => AiUsageSummary(
  inputTokens: 861967,
  outputTokens: 6246,
  cachedTokens: 720640,
  reasoningTokens: 1200,
  replies: 1,
  turns: 1,
  steps: steps,
  llmMs: 2300,
  toolMs: 1100,
  ttftMs: 1200,
  ttftSteps: 3,
  decodeMs: decodeMs,
  decodeTokens: decodeTokens,
  contextTokens: contextTokens,
  contextWindow: contextWindow,
);

Widget _host(
  AiUsageSummary summary, {
  double width = 760,
  Brightness brightness = Brightness.dark,
}) => MaterialApp(
  theme: AppTheme.build(brightness),
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        width: width,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: AiComposerStats(summary: summary),
        ),
      ),
    ),
  ),
);

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  test('token 格式与汇总口径', () {
    expect(AiTokenUsage.exact(0), '0');
    expect(AiTokenUsage.exact(868213), '868,213');
    expect(AiTokenUsage.exact(141327), '141,327');
    expect(AiTokenUsage.cacheHitPercent(720640, 861967), '84');
    expect(AiTokenUsage.cacheHitPercent(1000, 1000), '100');
    expect(AiTokenUsage.cacheHitPercent(0, 1000), '0');
    expect(AiTokenUsage.cacheHitPercent(999, 1000), '99.9');
    expect(AiTokenUsage.cacheHitPercent(1999, 2000), '99.95');
    expect(AiTokenUsage.cacheHitPercent(1, 0), isNull);

    final summary = _summary();
    expect(summary.totalTokens, 868213);
    expect(summary.uncachedInputTokens, 141327);
    expect(summary.cacheReadTokens, 720640);
    expect(summary.cacheHitPercent, '84');
    expect(summary.tokensPerSecond, closeTo(181.45, 0.01));
    expect(summary.averageTtftMs, 400);
    expect(summary.contextPercent, 12);
  });

  test('按消息聚合轮 / 步 / 耗时，旧消息没有 stats 时至少算一步', () {
    AiMessage assistant(
      String id, {
      required AiTokenUsage usage,
      AiRunStats? stats,
    }) => AiMessage(
      id: id,
      conversationId: 'c',
      seq: 1,
      role: 'assistant',
      status: 'complete',
      text: 'ok',
      usage: usage,
      runStats: stats,
    );

    final summary = AiUsageSummary.of([
      const AiMessage(
        id: 'u1',
        conversationId: 'c',
        seq: 1,
        role: 'user',
        status: 'complete',
        text: '你好',
      ),
      assistant(
        'a1',
        usage: const AiTokenUsage(
          inputTokens: 1000,
          outputTokens: 100,
          cachedTokens: 800,
        ),
        stats: const AiRunStats(
          steps: 2,
          llmMs: 1000,
          toolMs: 200,
          ttftMs: 300,
          ttftSteps: 2,
          decodeMs: 1000,
          decodeTokens: 100,
          contextTokens: 500,
          contextWindow: 1000,
        ),
      ),
      assistant(
        'a2',
        usage: const AiTokenUsage(
          inputTokens: 500,
          outputTokens: 50,
          cachedTokens: 0,
        ),
      ),
    ]);

    expect(summary.turns, 2);
    expect(summary.steps, 3, reason: '第一条 2 步，旧消息没有节点统计时按 1 步兜底');
    expect(summary.replies, 2);
    expect(summary.inputTokens, 1500);
    expect(summary.outputTokens, 150);
    expect(summary.cachedTokens, 800);
    expect(summary.uncachedInputTokens, 700);
    expect(summary.llmMs, 1000);
    expect(summary.toolMs, 200);
    expect(summary.averageTtftMs, 150);
    expect(summary.tokensPerSecond, 100);
    expect(summary.contextTokens, 500);
    expect(summary.contextPercent, 50);
  });

  test('消息历史里的 stats 能还原节点统计', () {
    final message = AiMessage.fromJson({
      'id': 'a1',
      'conversationId': 'c',
      'seq': 2,
      'role': 'assistant',
      'status': 'complete',
      'text': '你好',
      'usage': {'inputTokens': 100, 'outputTokens': 20},
      'stats': {
        'steps': 3,
        'llmMs': 900,
        'toolMs': 400,
        'ttftMs': 300,
        'ttftSteps': 3,
        'decodeMs': 500,
        'decodeTokens': 20,
        'contextTokens': 800,
        'contextWindow': 1000,
      },
    });
    expect(message.runStats?.steps, 3);
    expect(message.runStats?.contextPercent, 80);
    expect(message.runStats?.tokensPerSecond, 40);
  });

  testWidgets('三个读数分别点开各自详情，同一时刻只开一个', (tester) async {
    final summary = _summary();
    await tester.pumpWidget(_host(summary));

    expect(find.text('1轮5步 · 181 tok/s'), findsOneWidget);
    expect(find.text('868K tok · 缓存命中 84%'), findsOneWidget);
    expect(find.text('12%'), findsOneWidget);

    // 会话统计
    await tester.tap(find.text('1轮5步 · 181 tok/s'));
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsOneWidget);
    expect(find.text('轮数'), findsOneWidget);
    expect(find.text('步数'), findsOneWidget);
    expect(find.text('模型用时'), findsOneWidget);
    expect(find.text('2.3s'), findsOneWidget);
    expect(find.text('工具调用用时'), findsOneWidget);
    expect(find.text('1.1s'), findsOneWidget);
    expect(find.text('首 token 平均（TTFT）'), findsOneWidget);
    expect(find.text('0.4s'), findsOneWidget);
    expect(find.text('输出速度（TPS）'), findsOneWidget);
    expect(find.text('181 tok/s'), findsOneWidget);

    // 切换到 Token 用量：会话统计面板必须收起
    await tester.tap(find.text('868K tok · 缓存命中 84%'));
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsNothing);
    expect(find.text('Token 用量'), findsOneWidget);
    expect(find.text('868,213 tok'), findsOneWidget);
    expect(find.text('缓存命中'), findsOneWidget);
    expect(find.text('84%'), findsOneWidget);
    expect(find.text('未缓存输入'), findsOneWidget);
    expect(find.text('141,327 tok'), findsOneWidget);
    expect(find.text('缓存读取'), findsOneWidget);
    expect(find.text('720,640 tok'), findsOneWidget);
    expect(find.text('输出'), findsOneWidget);
    expect(find.text('6,246 tok'), findsOneWidget);

    // 切换到上下文占用
    await tester.tap(find.text('12%'));
    await tester.pumpAndSettle();
    expect(find.text('Token 用量'), findsNothing);
    expect(find.text('上下文用量'), findsOneWidget);
    expect(find.text('已用'), findsOneWidget);
    expect(find.text('~24K tok'), findsOneWidget);
    expect(find.text('上下文窗口'), findsOneWidget);
    expect(find.text('200K tok'), findsOneWidget);
    expect(find.text('剩余'), findsOneWidget);
    expect(find.text('~176K tok'), findsOneWidget);

    // 点面板外收起
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text('上下文用量'), findsNothing);
  });

  testWidgets('再点同一按钮或按 Esc 关闭详情', (tester) async {
    await tester.pumpWidget(_host(_summary()));
    await tester.tap(find.text('1轮5步 · 181 tok/s'));
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsNothing);

    await tester.tap(find.text('1轮5步 · 181 tok/s'));
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsOneWidget);
    await tester.tap(find.text('1轮5步 · 181 tok/s'));
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsNothing);
  });

  testWidgets('没有上下文数据时不伪造占用环；没有耗时字段也能看轮 / 步详情', (tester) async {
    final summary = AiUsageSummary.of(const [
      AiMessage(
        id: 'a1',
        conversationId: 'c',
        seq: 2,
        role: 'assistant',
        status: 'complete',
        text: '你好',
        usage: AiTokenUsage(inputTokens: 1000, outputTokens: 100),
      ),
    ]);
    await tester.pumpWidget(_host(summary));
    expect(find.text('1轮1步'), findsOneWidget);
    expect(find.text('1.1K tok · 缓存命中 0%'), findsOneWidget);
    expect(
      find.textContaining('%'),
      findsOneWidget,
      reason: '只剩用量读数里的 0%，没有上下文环',
    );

    await tester.tap(find.text('1轮1步'));
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsOneWidget);
    expect(find.text('轮数'), findsOneWidget);
    expect(find.text('步数'), findsOneWidget);
    expect(find.text('模型用时'), findsNothing);
    expect(find.text('输出速度（TPS）'), findsNothing);
  });

  testWidgets('窄列只留图标，点击仍能看完整详情且不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final summary = _summary();
    await tester.pumpWidget(_host(summary, width: 320));
    await tester.pumpAndSettle();

    expect(find.text('1轮5步 · 181 tok/s'), findsNothing);
    expect(find.text('12%'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '320 宽也不许溢出');

    final activity = find.byIcon(Icons.speed_rounded);
    expect(activity, findsOneWidget);
    await tester.tap(activity);
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsOneWidget);
    expect(find.text('1轮5步'), findsOneWidget);
    expect(find.text('181 tok/s'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机 / 窄屏统计条按钮放大：命中区 ≥44，图标也更大', (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(_summary(), width: 320));
    await tester.pumpAndSettle();

    final targets = <Finder>[
      find.byWidgetPredicate(
        (w) => w is Tooltip && w.message == '1轮5步 · 181 tok/s',
      ),
      find.byWidgetPredicate(
        (w) => w is Tooltip && w.message == '868K tok · 缓存命中 84%',
      ),
      find.byWidgetPredicate(
        (w) => w is Tooltip && (w.message ?? '').startsWith('上下文已用 12%'),
      ),
    ];
    for (final target in targets) {
      expect(target, findsOneWidget);
      final rect = tester.getRect(target);
      expect(rect.height, greaterThanOrEqualTo(44), reason: '窄屏按钮太小难点');
      expect(rect.width, greaterThanOrEqualTo(44));
    }
    expect(
      tester.getSize(find.byIcon(Icons.speed_rounded)).width,
      greaterThanOrEqualTo(18),
      reason: '不能只放大命中区，图标本身也要跟着看得清',
    );
    expect(
      tester.getSize(find.byIcon(Icons.storage_rounded)).width,
      greaterThanOrEqualTo(18),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机宽列也保留放大的统计条按钮', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(_host(_summary(), width: 760));
    await tester.pumpAndSettle();

    expect(find.text('1轮5步 · 181 tok/s'), findsOneWidget);
    final activityTip = find.byWidgetPredicate(
      (w) => w is Tooltip && w.message == '1轮5步 · 181 tok/s',
    );
    final rect = tester.getRect(activityTip);
    expect(rect.height, greaterThanOrEqualTo(44));
    expect(
      tester.getSize(find.byIcon(Icons.speed_rounded)).width,
      greaterThanOrEqualTo(18),
    );
    await tester.tap(find.text('1轮5步 · 181 tok/s'));
    await tester.pumpAndSettle();
    expect(find.text('会话统计'), findsOneWidget);
  });

  testWidgets('浅色主题也按角色取色，面板有边框', (tester) async {
    await tester.pumpWidget(_host(_summary(), brightness: Brightness.light));
    await tester.tap(find.text('1轮5步 · 181 tok/s'));
    await tester.pumpAndSettle();
    final material = tester.widget<Material>(
      find
          .ancestor(of: find.text('会话统计'), matching: find.byType(Material))
          .first,
    );
    expect(material.color, isNotNull);
    expect(material.shape, isA<RoundedRectangleBorder>());
    final shape = material.shape! as RoundedRectangleBorder;
    expect(shape.side.style, BorderStyle.solid);
  });
}
