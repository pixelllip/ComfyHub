// `@` 菜单列表里的示例预览（2026-12-20 用户要求）：
//
//   · 默认放在列表项右侧，只有正文宽度不够（窄界面 / 预览太宽）才落到下方；
//   · 列表最多显示 3 张，超过的在右侧补 `+n`；
//   · 点缩略图打开完整图片查看器，不触发选中这张卡。
//
// 复用 ai_home_test.dart 的假后端页面，避免抄第二份会飘的 fixture。

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:viewer/widgets/zoomable_image_view.dart';

import 'ai_home_test.dart' show buildAiHomePage;

Map<String, Object?> _example(
  int id, {
  int width = 600,
  int height = 900,
}) => {
  'id': id,
  'kind': 'IMAGE',
  'title': '示例 $id',
  'originalName': '$id.png',
  'storedName': '$id.png',
  'sizeBytes': 1,
  'width': width,
  'height': height,
  'fileUrl': '/api/media/$id/file',
  'thumbUrl': '/api/media/$id/thumb',
  'nsfw': false,
};

List<Map<String, Object?>> _styleCards(
  List<Map<String, Object?>> examples,
) => [
  {
    'id': 9,
    'name': '带示例画风',
    'prompt': '完整画风提示词',
    'negative': '不要模糊',
    'examples': examples,
  },
];

Future<void> _openStyleTab(WidgetTester tester) async {
  await tester.tap(find.byTooltip('添加附件 / 插入卡片、预设或画廊产物（@）'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('角色卡 / 画风卡…'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('画风卡'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('宽窗口 @ 菜单：示例在正文右侧，最多 3 张，+2 在第三张右边', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        styleCards: _styleCards([for (var i = 0; i < 5; i++) _example(101 + i)]),
      ),
    );
    await tester.pumpAndSettle();
    await _openStyleTab(tester);

    final first = find.byKey(const ValueKey('card-example-9-101-0'));
    final second = find.byKey(const ValueKey('card-example-9-102-1'));
    final third = find.byKey(const ValueKey('card-example-9-103-2'));
    final more = find.byKey(const ValueKey('card-example-9-more'));
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(third, findsOneWidget);
    expect(more, findsOneWidget);
    expect(find.byKey(const ValueKey('card-example-9-104-3')), findsNothing);
    expect(find.byKey(const ValueKey('card-example-9-105-4')), findsNothing);
    expect(
      find.descendant(of: more, matching: find.text('+2')),
      findsOneWidget,
      reason: '5 张里显示 3 张，多出来的 2 张用 +2 提示',
    );

    final titleRect = tester.getRect(find.text('带示例画风'));
    final subtitleRect = tester.getRect(find.text('完整画风提示词'));
    final firstRect = tester.getRect(first);
    final secondRect = tester.getRect(second);
    final thirdRect = tester.getRect(third);
    final moreRect = tester.getRect(more);
    expect(
      firstRect.left,
      greaterThanOrEqualTo(subtitleRect.right),
      reason: '默认在正文右侧，而不是文字下方',
    );
    expect(
      firstRect.top,
      lessThan(subtitleRect.bottom),
      reason: '默认与标题 / 摘要同一行',
    );
    expect(
      (firstRect.center.dy - secondRect.center.dy).abs(),
      lessThan(2),
    );
    expect((firstRect.center.dy - thirdRect.center.dy).abs(), lessThan(2));
    expect(
      moreRect.left,
      greaterThanOrEqualTo(thirdRect.right - 0.5),
      reason: '+n 提示放在预览的右边',
    );
    expect((moreRect.center.dy - thirdRect.center.dy).abs(), lessThan(2));
    expect(titleRect.width, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄窗口 @ 菜单：正文放不下时示例落到文字下方，仍只显示 3 张 +n', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        styleCards: _styleCards([for (var i = 0; i < 5; i++) _example(101 + i)]),
      ),
    );
    await tester.pumpAndSettle();
    await _openStyleTab(tester);

    final first = find.byKey(const ValueKey('card-example-9-101-0'));
    final third = find.byKey(const ValueKey('card-example-9-103-2'));
    final more = find.byKey(const ValueKey('card-example-9-more'));
    expect(first, findsOneWidget);
    expect(third, findsOneWidget);
    expect(more, findsOneWidget);
    expect(find.byKey(const ValueKey('card-example-9-104-3')), findsNothing);

    final subtitleRect = tester.getRect(find.text('完整画风提示词'));
    final firstRect = tester.getRect(first);
    final thirdRect = tester.getRect(third);
    final moreRect = tester.getRect(more);
    expect(
      firstRect.top,
      greaterThanOrEqualTo(subtitleRect.bottom + 2),
      reason: '窄界面里放不下右侧预览，改为落在文字下方',
    );
    expect(firstRect.left, closeTo(subtitleRect.left, 0.5));
    expect(
      moreRect.left,
      greaterThanOrEqualTo(thirdRect.right - 0.5),
      reason: '+n 仍在第三张预览的右边',
    );
    expect((moreRect.center.dy - thirdRect.center.dy).abs(), lessThan(2));
    expect(tester.takeException(), isNull, reason: '360 宽不许溢出');
  });

  testWidgets('点 @ 菜单缩略图打开完整图片查看器，不选中卡片', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        styleCards: _styleCards([
          _example(101),
          _example(102, width: 1200, height: 600),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    await _openStyleTab(tester);

    final preview = find.byKey(const ValueKey('card-example-9-101-0'));
    expect(preview, findsOneWidget);
    await tester.tap(preview);
    await tester.pumpAndSettle();

    expect(find.byType(ZoomableImageView), findsOneWidget);
    final viewerRect = tester.getRect(find.byType(ZoomableImageView));
    expect(
      viewerRect.width / viewerRect.height,
      closeTo(600 / 900, 0.001),
      reason: '查看器的容器比例跟着图片走，不再固定窗口框',
    );
    expect(
      find.text('画风卡 · 带示例画风'),
      findsNothing,
      reason: '点缩略图只打开大图，不应把卡片选中',
    );

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageView), findsNothing);
    expect(find.text('带示例画风'), findsOneWidget, reason: '@ 菜单仍然开着');
    expect(find.text('画风卡 · 带示例画风'), findsNothing);

    // 点正文仍然正常选中。
    await tester.tap(find.text('带示例画风'));
    await tester.pumpAndSettle();
    expect(find.text('画风卡 · 带示例画风'), findsOneWidget);
  });

  testWidgets('@ 菜单画廊产物缩略图也能点开大图，不触发选中', (tester) async {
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
    await tester.enterText(find.byType(TextField).first, '@');
    await tester.pumpAndSettle();
    await tester.tap(find.text('画廊产物'));
    await tester.pumpAndSettle();

    final preview = find.byKey(const ValueKey('gallery-preview-41'));
    expect(preview, findsOneWidget);
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageView), findsOneWidget);
    final viewerRect = tester.getRect(find.byType(ZoomableImageView));
    expect(
      viewerRect.width / viewerRect.height,
      closeTo(1024 / 768, 0.001),
    );
    expect(find.text('画廊产物 · 红狐参考'), findsNothing);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('画廊产物 · 红狐参考'), findsNothing);
    await tester.tap(find.text('红狐参考'));
    await tester.pumpAndSettle();
    expect(find.text('画廊产物 · 红狐参考'), findsOneWidget);
  });

  testWidgets('手机底部弹层 @ 菜单：宽预览落到下方、点缩略图能看大图', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await buildAiHomePage(
        styleCards: _styleCards([
          for (var i = 0; i < 5; i++)
            _example(101 + i, width: 1200, height: 600),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    await _openStyleTab(tester);

    final first = find.byKey(const ValueKey('card-example-9-101-0'));
    final third = find.byKey(const ValueKey('card-example-9-103-2'));
    final more = find.byKey(const ValueKey('card-example-9-more'));
    expect(first, findsOneWidget);
    expect(third, findsOneWidget);
    expect(more, findsOneWidget);
    expect(find.byKey(const ValueKey('card-example-9-104-3')), findsNothing);
    final subtitleRect = tester.getRect(find.text('完整画风提示词'));
    final firstRect = tester.getRect(first);
    final thirdRect = tester.getRect(third);
    final moreRect = tester.getRect(more);
    expect(firstRect.top, greaterThanOrEqualTo(subtitleRect.bottom + 2));
    expect(moreRect.left, greaterThanOrEqualTo(thirdRect.right - 0.5));
    expect(tester.takeException(), isNull, reason: '390 宽底部弹层不许溢出');

    await tester.tap(first);
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageView), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageView), findsNothing);
    expect(find.text('画风卡 · 带示例画风'), findsNothing);
  });
}
