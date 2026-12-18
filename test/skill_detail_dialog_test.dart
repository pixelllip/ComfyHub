import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/models/ai_models.dart';
import 'package:viewer/pages/ai_home_page.dart';
import 'package:viewer/widgets/m3.dart';

/// 长正文：40 节，远超任何屏幕高度。
String _longBody() {
  final b = StringBuffer();
  for (var i = 1; i <= 40; i++) {
    b.writeln('# 第 $i 部分内容');
    b.writeln('长篇提示词、规则说明和示例文本在这里连续排列。' * 6);
    b.writeln();
  }
  return b.toString();
}

const _shortBody = '# 规则\n只一句话。';

const _skill = AiSkillSnapshot(
  name: 'r2i-prompt',
  description: '把需求转成生图提示词',
  version: '2.2.0',
  source: 'builtin',
  digest: '0123456789abcdef',
  chars: 23145,
  files: [AiSkillFile(path: 'references/tags.md', size: 4096)],
);

Future<void> _open(WidgetTester tester, Size size, String body) async {
  await _openSkill(tester, size, body, _skill);
}

Future<void> _openSkill(
  WidgetTester tester,
  Size size,
  String body,
  AiSkillSnapshot skill,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => SkillDetailDialog(skill: skill, body: body),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

Finder get _dialog => find.byType(Dialog);
Finder get _title => find.text('技能 · r2i-prompt');
Finder get _footer => find.text('关闭').last;

/// 弹窗**自己那一层**面（`AlertDialog` 建的 `Material`：标题 / 正文 / 底栏都铺在它上面）。
///
/// 不用 `find.byType(Dialog)` 量：`Dialog` 的渲染盒是整个 `insetPadding` 之外的屏幕。
Rect _surface(WidgetTester tester) => tester.getRect(
  find.descendant(of: _dialog, matching: find.byType(Material)).first,
);

/// 正文那个滚动区：按 key 定位（键值表溢出时自己也有一个，不能按类型数）。
ScrollableState _bodyScroll(WidgetTester tester) =>
    tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(SkillDetailDialog.bodyScrollKey),
        matching: find.byType(Scrollable),
      ),
    );

void main() {
  // 2026-12-13 用户："很明显在最外层套了新的容器"：旧版 `Dialog(insetPadding: 0)`
  // 里再套 `Padding` + `ColoredBox`，于是弹窗外圈多出一圈深色内框。
  // 判据是**几何关系**：正文滚动区从弹窗面的左右边缘起算、标题与它同一条 24 的左缘、
  // 底栏贴着面的底边 —— 任何一层内框都会把正文挤得比面窄。
  testWidgets('只有一层弹窗壳：正文铺满面宽，标题与底栏都对齐同一层', (tester) async {
    const screen = Size(1400, 900);
    await _open(tester, screen, _longBody());

    final surface = _surface(tester);
    expect(surface.width, lessThanOrEqualTo(SkillDetailDialog.maxWidth));
    expect(surface.left, greaterThanOrEqualTo(16 - 0.5), reason: '外沿只有一层 16');
    expect(surface.right, lessThanOrEqualTo(screen.width - 16 + 0.5));
    expect(surface.bottom - surface.top, lessThanOrEqualTo(screen.height));

    final body = tester.getRect(find.byKey(SkillDetailDialog.bodyScrollKey));
    expect(body.left, closeTo(surface.left, 0.5), reason: '正文不再被内框挤窄');
    expect(body.right, closeTo(surface.right, 0.5));
    expect(tester.getRect(_title).left, closeTo(surface.left + 24, 0.5));

    final bar = tester.getRect(find.byType(M3DialogActionsBar));
    expect(bar.left, closeTo(surface.left, 0.5), reason: '底栏是整条，不是缩在角上');
    expect(bar.right, closeTo(surface.right, 0.5));
    expect(bar.bottom, closeTo(surface.bottom, 0.5));
  });

  testWidgets('面板尺寸只由屏幕决定：宽到 1100 封顶、高吃掉上下 24 之外的全部', (tester) async {
    await _open(tester, const Size(1400, 900), _longBody());

    final surface = _surface(tester);
    // 宽屏 1400 时先撞上限：1100（两侧各剩 150）
    expect(surface.width, closeTo(SkillDetailDialog.maxWidth, 0.5));
    expect(surface.height, closeTo(900 - 24 * 2, 0.5));
  });

  testWidgets('点弹窗外面能关掉', (tester) async {
    await _open(tester, const Size(1400, 900), _longBody());
    expect(_dialog, findsOneWidget);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    expect(_dialog, findsNothing, reason: '点外面应当关闭技能详情');
  });

  testWidgets('长正文能滚，滚到「第 40 部分」；标题栏与底部按钮不动', (tester) async {
    await _open(tester, const Size(1400, 900), _longBody());

    final scroll = _bodyScroll(tester);
    expect(
      scroll.position.maxScrollExtent,
      greaterThan(0),
      reason: '正文必须能滚（旧方案这里恒为 0）',
    );

    final titleBefore = tester.getRect(_title);
    final footerBefore = tester.getRect(_footer);

    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();

    expect(
      scroll.position.pixels,
      closeTo(scroll.position.maxScrollExtent, 0.5),
      reason: '能一路滚到底',
    );
    expect(
      find.text('第 40 部分内容', skipOffstage: false),
      findsOneWidget,
      reason: '最后一段真的被滚到了视野里',
    );
    expect(tester.getRect(_title), titleBefore, reason: '标题栏是固定的，不随正文滚');
    expect(tester.getRect(_footer), footerBefore, reason: '底部操作栏是固定的，不随正文滚');
    // 最后一段的底边不能落到操作栏下面（不被遮挡）
    final last = tester.getRect(find.text('第 40 部分内容'));
    expect(last.bottom, lessThanOrEqualTo(footerBefore.top));
  });

  testWidgets('短正文不出现滚动条', (tester) async {
    await _open(tester, const Size(1400, 900), _shortBody);
    expect(_bodyScroll(tester).position.maxScrollExtent, 0);
    expect(find.text('规则'), findsOneWidget);
  });

  testWidgets('窗口变小后弹窗跟着缩，正文仍然可以滚', (tester) async {
    await _open(tester, const Size(1400, 900), _longBody());
    final big = tester.getRect(_dialog).height;

    tester.view.physicalSize = const Size(700, 500);
    await tester.pumpAndSettle();

    final small = tester.getRect(_dialog);
    expect(small.height, lessThan(big), reason: '弹窗跟着窗口缩');
    expect(small.width, lessThanOrEqualTo(700 + 0.5));
    expect(
      _bodyScroll(tester).position.maxScrollExtent,
      greaterThan(0),
      reason: '缩完之后正文仍然可以滚',
    );
  });

  test('去掉 <skill_content> 包裹只剥最外层那一对', () {
    expect(
      skillBodyOf('<skill_content name="a" version="2">\n正文\n</skill_content>'),
      '正文',
    );
    expect(skillBodyOf('没有包裹的正文'), '没有包裹的正文');
  });

  // 2026-12-05 用户："正文只占下方一小半地方……我还得滑动那一小块地方看下面"。
  // 判据就是**面积比**：正文那个滚动区至少拿到弹窗高度的一半以上。
  testWidgets('正文拿到弹窗的大半高度，元信息表不抢位置', (tester) async {
    await _open(tester, const Size(1400, 900), _longBody());

    final dialog = tester.getRect(_dialog);
    final scroller = tester.getRect(
      find.byKey(SkillDetailDialog.bodyScrollKey),
    );
    expect(
      scroller.height,
      greaterThan(dialog.height * 0.6),
      reason: '标题 + 元信息表合计不该超过弹窗的四成',
    );
  });

  testWidgets('用途超过两行时收起，点一下摊开全文', (tester) async {
    const longDescription =
        '把角色卡、画风卡与参考图写成英文成品提示词；七段固定骨架，景别只写裁切边界，'
        '不写米数与头高百分比；人物段任何景别都不超过场景段；场景段承担记忆点、'
        '视觉重心、三层景与色彩描点。这是故意写得很长的一段用途说明，用来验证收起与展开，'
        '所以再多写几句：先定介质，再定构图，然后定光与色；卡片里的身份特征只许引用、'
        '不许改写；参考图只取风格，不取脸；每一段的字段顺序固定，缺一项就退回去补。';
    final skill = AiSkillSnapshot(
      name: _skill.name,
      description: longDescription,
      version: _skill.version,
      source: _skill.source,
      digest: _skill.digest,
      chars: _skill.chars,
      files: _skill.files,
    );
    await _openSkill(tester, const Size(1400, 900), _shortBody, skill);

    final value = find.text(longDescription);
    expect(value, findsOneWidget);
    // 收起时是两行的高度，展开后明显变高
    final collapsed = tester.getRect(value).height;
    await tester.tap(value);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(value).height,
      greaterThan(collapsed),
      reason: '点一下就该给全文，而不是永远截断',
    );
  });

  // 2026-12-06 用户："为什么老给我截断？"：点开 skill 详情只有开头 400 字。
  // 根因不在渲染，在**取哪一份正文**：弹窗读的是工具卡摘要（`resultText` 就是
  // `preview`，上限 400 字），而流式那一刻消息块还没落库 —— 事件里只有摘要。
  // 后端现在把全文放进 `skillSnapshot.body`；这里钉住"有全的用全的、没全的不装全"。
  test('正文优先取快照里带回来的全文，其次才是工具结果', () {
    const full = AiSkillSnapshot(name: 'x', chars: 900, body: '整份正文');
    expect(skillBodyFor(full, '前 400 字…'), '整份正文');
    // 老数据没有 `body`：退回工具结果，并剥掉协议包裹
    expect(
      skillBodyFor(
        const AiSkillSnapshot(name: 'y'),
        '<skill_content name="y">\n正文\n</skill_content>',
      ),
      '正文',
    );
  });

  test('快照解析 body：没有这个键就是空串（老后端）', () {
    final withBody = AiSkillSnapshot.fromJson({
      'name': 'x',
      'body': '全文',
      'excerpt': '摘要',
    });
    expect(withBody.body, '全文');
    expect(AiSkillSnapshot.fromJson({'name': 'x'}).body, '');
  });

  testWidgets('只拿到摘要时如实标出字数（不假装完整）', (tester) async {
    const skill = AiSkillSnapshot(name: 'x', chars: 900);
    await _openSkill(tester, const Size(1400, 900), '前 400 字…', skill);
    expect(find.textContaining('只拿到正文的前'), findsOneWidget);
    expect(find.textContaining('全文 900 字'), findsOneWidget);
  });

  testWidgets('取到全文时不出现"只拿到"的提示', (tester) async {
    const skill = AiSkillSnapshot(name: 'x', chars: 5);
    await _openSkill(tester, const Size(1400, 900), '# 规则\n只一句话。', skill);
    expect(find.textContaining('只拿到正文的前'), findsNothing);
  });
}
