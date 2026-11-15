// 标签胶囊的**长名字截断**：
//
// 常规预设 / 画廊 / 详情里的标签名可能被 AI 生成得很长。卡片 / 筛选栏比名字窄时
// 必须截成省略号，不能把胶囊撑出容器（用户 2026-11-15 报"长 tag 会超出区域"）。
//
// 修复点：`TagChip` 的 label 是 `Flexible(Text(maxLines:1, ellipsis))`。
// 这里直接断言 `RenderParagraph.didExceedMaxLines` —— 只裁掉不算，要真的走省略号。

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:viewer/widgets/common.dart';

const _longTag = '这是一个非常非常长而且还会继续变长的标签名字用来验证省略号是否生效并且继续加长';

void main() {
  testWidgets('标签比容器宽：截成省略号，胶囊不超出容器', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 200, child: TagChip(label: _longTag)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final paragraph = tester.renderObject<RenderParagraph>(find.text(_longTag));
    expect(paragraph.didExceedMaxLines, isTrue, reason: '必须真的截断');
    expect(paragraph.size.width, lessThan(200));
    expect(tester.getSize(find.byType(TagChip)).width, lessThanOrEqualTo(200));
  });

  testWidgets('在 Wrap（卡片里就是这么排的）里同样截断', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: Wrap(children: [TagChip(label: _longTag)]),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final paragraph = tester.renderObject<RenderParagraph>(find.text(_longTag));
    expect(paragraph.didExceedMaxLines, isTrue);
    expect(
      tester.takeException(),
      isNull,
      reason: 'Wrap 里不许出现 RenderFlex overflow',
    );
  });
}
