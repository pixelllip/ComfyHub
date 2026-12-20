// 生成中底行的压缩顺序（2026-12-20 用户要求）：
//
//   权限 → 思考强度 → 模型选择 → 排队发送 → 停止
//
// 「排队发送」先走 `排队发送 → 排队 → 图标`，然后才轮到「停止」走 `停止 → 图标`；
// 两枚都排在模型选择后面。窄窗口里整排不许折成多行。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'ai_home_test.dart' show buildAiHomePage;

typedef _Case = ({
  double width,
  bool stopLabel,
  String? queueLabel,
  bool modelText,
});

Future<void> _startSending(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    await buildAiHomePage(
      modelName: 'DeepSeek V4.1 Flash',
      modalities: const ['text', 'image'],
      usage: {'inputTokens': 12167, 'outputTokens': 28},
      hangRuns: true,
    ),
  );
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).first, '你好');
  await tester.tap(find.byKey(const Key('ai-composer-submit')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  const cases = <_Case>[
    (width: 320, stopLabel: false, queueLabel: null, modelText: false),
    (width: 340, stopLabel: false, queueLabel: null, modelText: false),
    (width: 360, stopLabel: false, queueLabel: null, modelText: false),
    (width: 400, stopLabel: true, queueLabel: null, modelText: false),
    (width: 440, stopLabel: true, queueLabel: '排队', modelText: false),
    (width: 480, stopLabel: true, queueLabel: '排队发送', modelText: false),
    (width: 560, stopLabel: true, queueLabel: '排队发送', modelText: false),
    (width: 640, stopLabel: true, queueLabel: '排队发送', modelText: true),
    (width: 1440, stopLabel: true, queueLabel: '排队发送', modelText: true),
  ];

  for (final c in cases) {
    testWidgets('生成中 ${c.width.toInt()}px：整排单行，按顺序收缩停止 / 排队发送', (tester) async {
      await _startSending(tester, c.width);

      final actions = find.byKey(const Key('ai-composer-actions'));
      final attach = find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）');
      final stop = find.byKey(const Key('ai-composer-stop'));
      final submit = find.byKey(const Key('ai-composer-submit'));
      expect(actions, findsOneWidget);
      expect(stop, findsOneWidget);
      expect(submit, findsOneWidget);

      final actionsRect = tester.getRect(actions);
      final stopRect = tester.getRect(stop);
      final submitRect = tester.getRect(submit);
      expect(actionsRect.height, lessThanOrEqualTo(48), reason: '生成中底行不能折成多行');
      expect(
        submitRect.right,
        lessThanOrEqualTo(stopRect.left),
        reason: '生成中从左到右：排队发送 → 停止',
      );
      expect(tester.widget(submit), isA<OutlinedButton>(), reason: '排队发送是描边按钮');
      expect(tester.widget(stop), isA<FilledButton>(), reason: '停止是实心主按钮');
      for (final f in [stop, submit, attach]) {
        expect(
          (tester.getRect(f).center.dy - actionsRect.center.dy).abs(),
          lessThan(10),
          reason: '操作组与发送组必须在同一行',
        );
        expect(
          tester.getRect(f).height,
          greaterThanOrEqualTo(44),
          reason: '收起后仍是可点中的 44 高',
        );
      }

      final stopTexts = find
          .descendant(of: stop, matching: find.byType(Text))
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .whereType<String>()
          .toList();
      final submitTexts = find
          .descendant(of: submit, matching: find.byType(Text))
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .whereType<String>()
          .toList();
      expect(stopTexts, c.stopLabel ? ['停止'] : isEmpty);
      expect(submitTexts, c.queueLabel == null ? isEmpty : [c.queueLabel]);

      final modelText = find.descendant(
        of: actions,
        matching: find.text('DeepSeek V4.1 Flash'),
      );
      expect(
        modelText,
        c.modelText ? findsOneWidget : findsNothing,
        reason: '模型选择先于发送按钮压缩，模型名留到最后一档之前',
      );
      // 图标档也要能认出是哪枚按钮。
      expect(
        find.descendant(of: stop, matching: find.byIcon(Icons.stop)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: submit, matching: find.byIcon(Icons.playlist_add)),
        findsOneWidget,
      );
      expect(
        tester.takeException(),
        isNull,
        reason: '${c.width} 宽下不许 overflow',
      );
    });
  }
}
