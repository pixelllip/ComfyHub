// Markdown 渲染回归：
//
//   1. 常见块级 / 行内标记要解析对（标题、列表、引用、代码块、粗体、链接）；
//   2. **流式安全**：模型吐到一半时（未闭合的 `**` / 代码围栏）不能吞内容，
//      否则界面会出现"字越写越少"的诡异现象。

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/pages/ai_home_page.dart' show resolveAiMarkdownImage;
import 'package:viewer/widgets/markdown.dart';
import 'package:viewer/widgets/markdown_view.dart';

/// 把块列表压成便于断言的字符串（行内片段只取文本 + 样式标记）。
String dump(List<MdBlock> blocks) => blocks
    .map((b) {
      String spans(List<MdInline> s) => s
          .map(
            (x) =>
                '${x.bold ? 'b:' : ''}${x.italic ? 'i:' : ''}${x.code ? 'c:' : ''}'
                '${x.strike ? 's:' : ''}${x.link != null ? 'l:' : ''}${x.text}',
          )
          .join(',');
      if (b is MdParagraph) return 'P(${spans(b.spans)})';
      if (b is MdHeading) return 'H${b.level}(${spans(b.spans)})';
      if (b is MdListItem) {
        return 'LI${b.ordered ? '${b.index}.' : '•'}(${spans(b.spans)})';
      }
      if (b is MdQuote) return 'Q[${dump(b.blocks)}]';
      if (b is MdCodeBlock) return 'CODE(${b.language ?? ''}){${b.code}}';
      if (b is MdRule) return 'RULE';
      if (b is MdTable) {
        String row(List<List<MdInline>> cells) =>
            cells.map((c) => spans(c)).join('|');
        return 'TABLE[${b.alignments.map((a) => a.name).join(',')}]{'
            '${row(b.header)}${b.rows.isEmpty ? '' : ' :: ${b.rows.map(row).join(' :: ')}'}}';
      }
      return '$b';
    })
    .join(' | ');

void main() {
  test('粗体 / 斜体 / 删除线 / 行内代码', () {
    expect(parseInline('这是**粗体**结束'), [
      const MdInline('这是'),
      const MdInline('粗体', bold: true),
      const MdInline('结束'),
    ]);

    expect(parseInline('*斜体*'), [const MdInline('斜体', italic: true)]);
    expect(parseInline('~~删掉~~'), [const MdInline('删掉', strike: true)]);
    expect(parseInline('`a*b`'), [const MdInline('a*b', code: true)]);

    // 粗体里的斜体要生效
    final nested = parseInline('**a *b* c**');
    expect(nested.map((s) => s.text).join(), 'a b c');
    expect(nested.every((s) => s.bold), isTrue);
    expect(nested.firstWhere((s) => s.text == 'b').italic, isTrue);
  });

  test('链接：显式链接与裸链接', () {
    expect(parseInline('看[这里](https://a.example/x)吧'), [
      const MdInline('看'),
      const MdInline('这里', link: 'https://a.example/x'),
      const MdInline('吧'),
    ]);

    // 裸链接自动识别，末尾句号不算地址的一部分
    final auto = parseInline('见 https://a.example/x。');
    expect(auto.firstWhere((s) => s.link != null).text, 'https://a.example/x');
    expect(auto.last.text, '。');
  });

  group('图片语法', () {
    test('`![说明](地址)` 成为图片节点，不再被当成文字链接', () {
      final spans = parseInline(
        '看图：![第一版](https://img.example/a.png "对比图") 结束',
      );
      final image = spans.singleWhere((span) => span.image != null);
      expect(image.image, isNotNull);
      expect(image.image!.source, 'https://img.example/a.png');
      expect(image.image!.alt, '第一版');
      expect(image.image!.title, '对比图');
      expect(image.text, '第一版', reason: '说明文字还要留给说明 / 加载失败兜底');
      expect(image.link, isNull);
      expect(spans.map((span) => span.text).join(), '看图：第一版 结束');
      expect(
        spans.where((span) => span.link != null),
        isEmpty,
        reason: '图片不是链接，否则点了只会跳浏览器',
      );
    });

    test('媒体引用和表格里的图片都能解析', () {
      final media = parseInline('![第一版](media:12)').single;
      expect(media.image!.source, 'media:12');

      final table =
          parseMarkdown(
                '| 版本 | 产物 |\n'
                '|---|---|\n'
                '| 第 1 版 | ![第一版](media:12) |\n',
              ).single
              as MdTable;
      final cell = table.rows.single[1];
      expect(cell.single.image!.source, 'media:12');
    });

    test('流式安全：未闭合的图片语法按字面量显示，闭合后才变成图片', () {
      final open = parseInline('![第一版](https://img.example/a.png');
      expect(open.every((span) => span.image == null), isTrue);
      expect(
        open.map((span) => span.text).join(),
        '![第一版](https://img.example/a.png',
      );

      final closed = parseInline('![第一版](https://img.example/a.png)');
      expect(closed.single.image!.source, 'https://img.example/a.png');
    });

    test('行内代码 / 代码块里的图片语法不生效', () {
      final inline = parseInline('`![第一版](https://img.example/a.png)`').single;
      expect(inline.code, isTrue);
      expect(inline.image, isNull);
      expect(inline.text, '![第一版](https://img.example/a.png)');

      final block =
          parseMarkdown('```markdown\n![第一版](https://img.example/a.png)\n```')
                  .single
              as MdCodeBlock;
      expect(block.code, '![第一版](https://img.example/a.png)');
    });
  });

  group('图片渲染', () {
    testWidgets('段落里的图片渲染成 Image，点击回调能拿到原始来源', (tester) async {
      MdImage? tapped;
      MarkdownImageSource? tappedSource;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: SingleChildScrollView(
                  child: MarkdownText(
                    '前文\n\n![第一版](media:12)\n\n后文',
                    imageResolver: (image) => MarkdownImageSource(
                      url: 'https://img.example/${image.source}.png',
                      headers: const {'X-Only-Test': '1'},
                    ),
                    onImageTap: (image, source) {
                      tapped = image;
                      tappedSource = source;
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsOneWidget);
      expect(find.textContaining('前文', findRichText: true), findsOneWidget);
      expect(find.textContaining('后文', findRichText: true), findsOneWidget);
      expect(find.text('第一版'), findsWidgets, reason: 'alt 要作为图片说明显示');
      expect(
        find.textContaining('![第一版]', findRichText: true),
        findsNothing,
        reason: '已识别的图片不能再把 Markdown 原文吐在界面上',
      );

      await tester.tap(find.byType(Image));
      await tester.pump();
      expect(tapped?.source, 'media:12');
      expect(tappedSource?.headers, const {'X-Only-Test': '1'});
    });

    testWidgets('表格单元格里的图片有宽度上限，不会把三列表格撑破', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 600,
                child: SingleChildScrollView(
                  child: MarkdownText(
                    '| 版本 | 产物 | 说明 |\n'
                    '|---|---|---|\n'
                    '| 第 1 版 | ![第一版](media:1) | 冷色雪地 |\n'
                    '| 第 2 版 | ![第二版](media:2) | 暖色轮廓 |\n',
                    imageResolver: (image) => MarkdownImageSource(
                      url: 'https://img.example/${image.source}.png',
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Table), findsOneWidget);
      expect(find.byType(Image), findsNWidgets(2));
      expect(find.text('第一版'), findsWidgets);
      expect(find.text('第二版'), findsWidgets);
      final table = tester.widget<Table>(find.byType(Table));
      final tableWidth = tester.getSize(find.byType(Table)).width;
      expect(tableWidth, lessThanOrEqualTo(600.5));
      final imageColumnWidth =
          (table.columnWidths![1]! as FlexColumnWidth).value * tableWidth;
      expect(
        imageColumnWidth,
        greaterThanOrEqualTo(180),
        reason: '带图片的列不能被长文本列挤到看不清',
      );
    });

    testWidgets('旧产物在确认是否打码之前只显示占位，不先露出一帧', (tester) async {
      final pending = Completer<bool>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: MarkdownText(
                '![旧产物](media:7)',
                imageResolver: (image) => MarkdownImageSource(
                  url: 'https://img.example/old.png',
                  nsfwCheck: () => pending.future,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Image), findsNothing);
      expect(find.text('旧产物'), findsWidgets);

      pending.complete(false);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('解析不了的本机路径保留原文，不会偷偷读文件', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: MarkdownText('![本机路径](file:///C:/secret.png)')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(
        find.textContaining(
          '![本机路径](file:///C:/secret.png)',
          findRichText: true,
        ),
        findsOneWidget,
      );
    });
  });

  group('AI 正文图片地址解析', () {
    const headers = {'X-ComfyHub-Token': 'test-token'};
    const base = 'http://127.0.0.1:8080';

    MarkdownImageSource? resolve(
      String source, {
      Future<bool> Function(int mediaId)? lookupNsfw,
    }) => resolveAiMarkdownImage(
      MdImage(source, alt: '图'),
      baseUrl: base,
      headers: headers,
      mediaThumbUrlOf: (id) => '$base/api/media/$id/thumb',
      mediaFileUrlOf: (id) => '$base/api/media/$id/file',
      attachmentThumbUrlOf: (id) =>
          id == 'att-1' ? '$base/api/ai/attachments/$id/thumb' : null,
      attachmentFileUrlOf: (id) =>
          id == 'att-1' ? '$base/api/ai/attachments/$id/file' : null,
      nsfwMediaIds: const {7},
      mediaNsfwLookup: lookupNsfw,
    );

    test('画廊产物走 thumb 预览、file 看大图，并沿用本轮打码标记', () {
      final media = resolve('media:7')!;
      expect(media.url, '$base/api/media/7/thumb');
      expect(media.fullUrl, '$base/api/media/7/file');
      expect(media.headers, headers);
      expect(media.nsfw, isTrue);
      expect(media.revealKey, 'media:7');
      expect(resolve('media:8')!.nsfw, isFalse);
    });

    test('没有本轮标记的旧产物要异步向后端确认是否打码', () async {
      final checked = <int>[];
      final source = resolve(
        'media:8',
        lookupNsfw: (id) async {
          checked.add(id);
          return true;
        },
      )!;
      expect(source.nsfw, isFalse);
      expect(source.nsfwCheck, isNotNull);
      expect(await source.nsfwCheck!(), isTrue);
      expect(checked, [8]);
    });

    test('附件引用沿用附件接口；坏 id / 不存在的附件退回原文', () {
      final attachment = resolve('attachment:att-1')!;
      expect(attachment.url, '$base/api/ai/attachments/att-1/thumb');
      expect(attachment.fullUrl, '$base/api/ai/attachments/att-1/file');
      expect(attachment.headers, headers);
      expect(resolve('attachment:../secret'), isNull);
      expect(resolve('attachment:missing'), isNull);
      expect(resolve('media:0'), isNull);
      expect(resolve('media:abc'), isNull);
    });

    test('外链绝不带配对令牌；自有后端的绝对地址才带', () {
      final external = resolve('https://img.example/a.png')!;
      expect(external.headers, isEmpty);
      expect(external.url, 'https://img.example/a.png');

      final own = resolve('$base/api/media/7/file')!;
      expect(own.headers, headers);
      expect(resolve('$base/api/ai/attachments/att-1/thumb')!.headers, headers);
      expect(
        resolve('$base/other/a.png')!.headers,
        isEmpty,
        reason: '自有后端的非媒体路径不带令牌',
      );
    });

    test('本机路径 / file / javascript / 相对路径不认', () {
      for (final bad in [
        'file:///C:/secret.png',
        'C:/secret.png',
        '/etc/passwd',
        'javascript:alert(1)',
        'data:image/png;base64,AAAA',
      ]) {
        expect(resolve(bad), isNull, reason: bad);
      }
    });
  });

  test('块级：标题 / 列表 / 引用 / 分隔线', () {
    final blocks = parseMarkdown('''
# 标题

- 第一项
- 第二项

1. 甲
2. 乙

> 引用内容

---
''');
    expect(dump(blocks), contains('H1(标题)'));
    expect(dump(blocks), contains('LI•(第一项)'));
    expect(dump(blocks), contains('LI1.(甲)'));
    expect(dump(blocks), contains('LI2.(乙)'));
    expect(dump(blocks), contains('Q[P(引用内容)]'));
    expect(dump(blocks), contains('RULE'));
  });

  test('围栏代码块保留原文，不被行内规则拆开', () {
    final blocks = parseMarkdown('说明：\n\n```dart\nfinal a = **b**;\n```\n');
    expect(dump(blocks), contains('CODE(dart){final a = **b**;}'));
  });

  test('流式安全：未闭合的粗体按字面量显示，不吞内容', () {
    // 模型刚吐到 "**生" 的时候，界面必须还能看到 "**生"
    expect(parseInline('**生'), [const MdInline('**生')]);
    expect(parseInline('**生图'), [const MdInline('**生图')]);
    // 闭合之后才变成粗体
    expect(parseInline('**生图**'), [const MdInline('生图', bold: true)]);
  });

  test('流式安全：未闭合的代码围栏把余下内容当代码', () {
    final blocks = parseMarkdown('看这个：\n\n```python\nprint(1)\n');
    expect(dump(blocks), contains('CODE(python){print(1)}'));
  });

  test('裸星号与下划线不会被误判', () {
    // 3 * 4 = 12 里的星号不能变成斜体
    expect(parseInline('3 * 4 = 12').every((s) => !s.italic), isTrue);
    // snake_case 里的下划线不能变成斜体
    expect(parseInline('snake_case_name').every((s) => !s.italic), isTrue);
  });

  test('真实助手回复的渲染（截图里那段）', () {
    const reply = '''
你好！ 👋

我是 ComfyHub AI 工台的创作顾问，可以帮你完成以下工作：

- **生图** —— 根据文字描述生成图片
- **生视频** —— 制作动态视频内容
- **音乐创作** —— 生成配乐或音效
- **内容生产** —— 相关的提示词设计、方案拆解等

请问你今天想做什么创作？
''';
    final blocks = parseMarkdown(reply);
    final li = blocks.whereType<MdListItem>().toList();
    expect(li, hasLength(4));
    expect(li.first.spans.first.text, '生图');
    expect(li.first.spans.first.bold, isTrue);
    // 列表项里的破折号说明要跟着走，不能丢
    expect(li.first.spans.map((s) => s.text).join(), contains('根据文字描述生成图片'));
  });

  group('粗体里嵌行内代码（用户报的"粗体渲染不正常"）', () {
    test('粗体从行内代码**前面**开始时也要生效', () {
      final spans = parseInline('**Anima 生图体系（冲突以 `anima-prompt` 为准）**');
      // 以前这里会吐成 "**Anima…以 " + code + " 为准）**"，两头的 `**` 原样显示
      expect(spans.first.text, startsWith('Anima'));
      expect(spans.first.bold, isTrue);
      expect(
        spans.any((s) => s.text == '**'),
        isFalse,
        reason: '不能有裸露的 ** 字面量',
      );
      final code = spans.firstWhere((s) => s.code);
      expect(code.text, 'anima-prompt');
      expect(code.bold, isTrue, reason: '代码片段还在粗体里面，样式要继承');
      expect(spans.last.text, ' 为准）');
      expect(spans.last.bold, isTrue, reason: '结尾的说明文字还在粗体里');
    });

    test('行内代码在粗体前面时，后面的粗体照样解析', () {
      final spans = parseInline('用 `read_file` 读，**只读**是默认');
      expect(spans.firstWhere((s) => s.code).text, 'read_file');
      expect(spans.firstWhere((s) => s.text == '只读').bold, isTrue);
    });

    test('标点夹在中间也成立（中文场景最常见）', () {
      final spans = parseInline('**重点：`a`、`b` 都要过**。');
      // 收尾的句号在 `**` 外面，按 Markdown 规则不该加粗；里面的部分全都要粗体
      expect(spans.last.text, '。');
      expect(spans.last.bold, isFalse);
      expect(spans.take(spans.length - 1).every((s) => s.bold), isTrue);
    });
  });

  group('##强调##（本仓库约定的标记，与 **粗体** 同义）', () {
    test('成对的 ##文字## 渲染成粗体，界面上不留 # 字符', () {
      expect(parseInline('##模拟用户行为##'), [const MdInline('模拟用户行为', bold: true)]);

      // 仓库里的真实写法（workflow_blueprint.rs）：夹在正文与行内代码中间
      final spans = parseInline('② 提交时开 ##模拟用户行为##（`comfy_load_workflow`）');
      expect(spans.firstWhere((s) => s.text == '模拟用户行为').bold, isTrue);
      expect(
        spans.any((s) => s.text.contains('#')),
        isFalse,
        reason: '不能有裸露的 #',
      );
      expect(
        spans.where((s) => s.bold && !s.code),
        hasLength(1),
        reason: '一段粗体就够了',
      );

      // 系统提示 / 工具描述里的写法：分隔符内侧带空格，空格不算内容
      expect(parseInline('## 模拟用户行为 ##'), [
        const MdInline('模拟用户行为', bold: true),
      ]);

      // 段落走一遍：界面上看到的确实是粗体，不是字面量
      final d = dump(parseMarkdown('提交时开 ##模拟用户行为##（默认开着）'));
      expect(d, contains('b:模拟用户行为'));
      expect(d, isNot(contains('#')));
    });

    test('成对才认：收尾缺失 / 空内容一律原样保留', () {
      // 流式吐到一半时不能吞内容，也不能凭空多出粗体
      expect(parseInline('## 没有收尾'), [const MdInline('## 没有收尾')]);
      expect(parseInline('##模拟用户行为'), [const MdInline('##模拟用户行为')]);
      // `####` 是空内容，不能产出一个空的粗体 span
      expect(parseInline('####'), [const MdInline('####')]);
      expect(parseInline('## ##'), [const MdInline('## ##')]);
    });

    test('与既有规则不打架：**粗体** 照旧，单个 # 不被吃掉', () {
      expect(parseInline('**a**'), [const MdInline('a', bold: true)]);
      expect(parseInline('# 一行注释'), [const MdInline('# 一行注释')]);
      // 标题仍然是标题（行为一个字没改）
      expect(dump(parseMarkdown('# 标题')), 'H1(标题)');

      final spans = parseInline('##A## 和 **B** 以及 `##C##`');
      expect(spans.firstWhere((s) => s.text == 'A').bold, isTrue);
      expect(spans.firstWhere((s) => s.text == 'B').bold, isTrue);
      expect(spans.map((s) => s.text).join(), 'A 和 B 以及 ##C##');
    });

    test('行内代码里的 ## 不生效（与 ** 的处理一致）', () {
      expect(parseInline('`##x##`'), [const MdInline('##x##', code: true)]);

      final spans = parseInline('用 `##模拟用户行为##` 打开');
      expect(spans.firstWhere((s) => s.code).text, '##模拟用户行为##');
      expect(spans.any((s) => s.bold), isFalse);
      // 代码段后面的正文照常是正文
      expect(spans.last.text, ' 打开');
    });
  });

  group('表格（GFM）', () {
    test('表头 + 分隔行 + 数据行解析成 MdTable', () {
      final blocks = parseMarkdown('''
| 工具 | 说明 | 备注 |
|---|---|---|
| `list_skills` | 列出已安装 **Skills** | 只读 |
| `load_skill` | 按需加载 | 只读 |
''');
      final t = blocks.whereType<MdTable>().toList();
      expect(t, hasLength(1), reason: '不能退化成一堆带竖线的段落');
      expect(t.first.alignments, [
        MdColumnAlign.none,
        MdColumnAlign.none,
        MdColumnAlign.none,
      ]);
      expect(t.first.header.map((c) => c.first.text).toList(), [
        '工具',
        '说明',
        '备注',
      ]);
      expect(t.first.rows, hasLength(2));
      // 单元格里的行内标记照常解析
      expect(t.first.rows.first[0].first.code, isTrue);
      expect(
        t.first.rows.first[1].firstWhere((s) => s.text == 'Skills').bold,
        isTrue,
      );
      expect(dump(blocks), contains('TABLE['), reason: 'dump 也要能表示表格');
    });

    test('对齐标记被识别', () {
      final blocks = parseMarkdown(
        '| a | b | c |\n|:--|:-:|--:|\n| 1 | 2 | 3 |\n',
      );
      final t = blocks.single as MdTable;
      expect(t.alignments, [
        MdColumnAlign.left,
        MdColumnAlign.center,
        MdColumnAlign.right,
      ]);
    });

    test('没有分隔行就不是表格（普通段落里的竖线不能变形）', () {
      final blocks = parseMarkdown('这里 A | B 只是普通文字\n第二行也一样\n');
      expect(blocks.whereType<MdTable>(), isEmpty);
      expect(blocks.single, isA<MdParagraph>());
    });

    test('流式安全：只吐了表头、分隔行还没来 → 仍然按段落显示', () {
      final blocks = parseMarkdown('| 工具 | 说明 |\n');
      expect(blocks.whereType<MdTable>(), isEmpty);
      expect(blocks.single, isA<MdParagraph>());
    });

    test('列数不齐的表格不会崩：以分隔行为准，多的丢、少的补空', () {
      final blocks = parseMarkdown(
        '| a | b |\n|---|---|\n| 1 | 2 | 3 |\n| 9 |\n',
      );
      final t = blocks.single as MdTable;
      expect(t.header, hasLength(2));
      expect(t.rows.first, hasLength(2));
      expect(t.rows.last.map((c) => c.map((s) => s.text).join()).toList(), [
        '9',
        '',
      ]);
    });

    test('表格后面紧跟的正文不会被吃进表格', () {
      final blocks = parseMarkdown('| a |\n|---|\n| 1 |\n\n后面这段话是正文\n');
      expect(blocks.whereType<MdTable>(), hasLength(1));
      final p = blocks.whereType<MdParagraph>().toList();
      expect(
        p.map((x) => x.spans.map((s) => s.text).join()).join(),
        contains('后面这段话是正文'),
      );
    });
  });

  group('真正渲染出来（气泡里的宽度约束下不能崩）', () {
    testWidgets('表格渲染成 Table，单元格里的行内代码不再是反引号', (tester) async {
      // 助手回复的真实形态：表格 + 单元格里的 `工具名` 与 **粗体**
      const reply = '''
**Skill 类**
| 工具 | 说明 | 备注 |
|---|---|---|
| `list_skills` | 列出已安装 **Skills** | 只读 |
| `load_skill` | 按需加载 | 只读 |

看完这张表就知道有哪些工具了。
''';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 560, // 聊天气泡的实际可用宽度量级
                child: SingleChildScrollView(child: MarkdownText(reply)),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Table), findsOneWidget);
      expect(
        find.textContaining('list_skills', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('`', findRichText: true),
        findsNothing,
        reason: '反引号不该出现在界面上',
      );
      expect(
        find.textContaining('**', findRichText: true),
        findsNothing,
        reason: '星号不该出现在界面上',
      );
    });

    testWidgets('宽 4 列的表格在窄气泡里也不会溢出', (tester) async {
      const reply =
          '| 一 | 二 | 三 | 四 |\n|---|---|---|---|\n'
          '| 很长的中文内容会自己换行 | 内容 | 内容 | 内容 |\n';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(width: 320, child: MarkdownText(reply)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: 'RenderFlex overflow 会在这里冒出来',
      );
    });
  });

  group('超宽表格：横向滚动 + 常驻滚动条', () {
    testWidgets('7 列表格不再把每列压成一个字，出现横向滚动条', (tester) async {
      const reply =
          '| 模型 | 用途 | 节点 | 输入 | 输出 | 备注 | 来源 |\n'
          '|---|---|---|---|---|---|---|\n'
          '| MOSS-Image | 文生图 / 布局 | 36 KSampler | 提示词 / 分辨率 | 图片 | 8 步 DMD | 官方模板 |\n'
          '| Krea 2 | 文生图 / 参考图 | 40 SamplerCustom | 提示词 / 参考图 | 图片 | Turbo 8 步 | 本机模板 |\n';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(width: 360, child: MarkdownText(reply)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(Scrollbar), findsOneWidget, reason: '超宽表要能横向滚动');
      expect(find.byType(Table), findsOneWidget);
    });
  });

  group('代码块：单行超宽要换行，多行保持横向滚动', () {
    const oneLine =
        'curl -X POST http://127.0.0.1:8080/api/ai/conversations/xxx/runs '
        '-H "Content-Type: application/json" -d @body.json';

    Future<void> pump(WidgetTester tester, String reply) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(width: 320, child: MarkdownText(reply)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('单行代码块超过容器宽度时折行（不再横向滚动）', (tester) async {
      await pump(tester, '```\n$oneLine\n```');

      expect(tester.takeException(), isNull);
      // 不再有横向滚动容器
      expect(
        find.byType(SingleChildScrollView),
        findsNothing,
        reason: '单行代码块该折行显示，而不是让人横向拖着看',
      );
      final size = tester.getSize(find.text(oneLine));
      expect(size.width, lessThanOrEqualTo(320), reason: '不能超出容器宽度');
      // 一行的高度约 13.5 × 1.4 ≈ 19；折行之后一定明显更高
      expect(
        size.height,
        greaterThan(30),
        reason: '要真的折成多行（实际高 ${size.height}）',
      );
    });

    testWidgets('多行代码块仍然横向滚动（缩进与对齐不能被自动折行破坏）', (tester) async {
      const multi =
          'line-one-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n'
          'line-two-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      await pump(tester, '```\n$multi\n```');

      expect(tester.takeException(), isNull);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      // 横向滚动的块**必须配一条可见的滚动条**，
      // 否则右边被裁掉的内容根本不知道能拖。
      expect(find.byType(Scrollbar), findsOneWidget);
      expect(find.text(multi), findsOneWidget);
    });

    testWidgets('多行纯文本（text 块）改成换行显示，不再横向拖', (tester) async {
      // 现场（2026-10-29）：模型把提示词按字段写成 ```text 里的多行长文本 ——
      // 每行是一个完整字段（所以不是"硬折行"、不会被 reflow 合并），但行宽远超气泡。
      const prose =
          'Anime character design sheet of Sagisawa Arisa, a petite girl with a bright face.\n'
          'Hair: pure ash-grey-and-silver, very long, falling well past the waist, softly wavy.\n'
          'Clothing: a deep navy sailor school uniform with a close-fitting blouse and long sleeves.\n'
          'Rendering: reference-sheet layout of the same character in three views, strict profile.';
      await pump(tester, '```text\n$prose\n```');

      expect(tester.takeException(), isNull);
      expect(
        find.byType(SingleChildScrollView),
        findsNothing,
        reason: '纯文本块该折行显示，而不是让人横向拖着看',
      );
      final size = tester.getSize(find.text(prose));
      expect(size.width, lessThanOrEqualTo(320), reason: '不能超出容器宽度');
      expect(
        size.height,
        greaterThan(60),
        reason: '四行长文本折行之后一定明显变高（实际高 ${size.height}）',
      );
    });

    testWidgets('text 块里真是代码 / 表格时仍然横滚（有滚动条）', (tester) async {
      // 判据是"内容像不像排版"，不是语言标记本身：对齐 / 缩进折了就废了。
      const table = '+------+------+\n| a    | b    |\n+------+------+';
      await pump(tester, '```text\n$table\n```');
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(find.byType(Scrollbar), findsOneWidget);
    });

    testWidgets('代码块显式给 SelectionArea 一个选择色（否则选中态会被底色糊掉）', (tester) async {
      await pump(tester, '```\ncode block\n```');
      final styles = tester
          .widgetList<DefaultSelectionStyle>(find.byType(DefaultSelectionStyle))
          .where((style) => style.selectionColor != null)
          .toList();
      expect(
        styles,
        isNotEmpty,
        reason: '代码块必须显式给 selectionColor：外层 SelectionArea 靠它画高亮',
      );
    });
  });

  group('代码块：类型行 + 一键复制', () {
    const code = 'final a = 1;\nfinal b = 2;';

    Future<String?> Function() mockClipboard(WidgetTester tester) {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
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
      return () async => copied;
    }

    testWidgets('类型行 / 分隔线 / 复制按钮都在，复制的是原文', (tester) async {
      final clipboard = mockClipboard(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                // 与聊天气泡同构：外层 SelectionArea，按钮必须仍然点得动。
                child: SelectionArea(
                  child: MarkdownText('```dart\n$code\n```', selectable: false),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('dart'), findsOneWidget, reason: '类型行要显示代码类型');
      expect(find.text('复制'), findsOneWidget);
      expect(find.byType(Divider), findsOneWidget, reason: '类型行与正文之间要有分隔线');

      await tester.tap(find.text('复制'));
      await tester.pump();
      expect(await clipboard(), code, reason: '复制按钮要复制代码原文');
      expect(find.text('已复制'), findsOneWidget, reason: '复制后原位给一次反馈');

      await tester.pump(const Duration(milliseconds: 1500));
      expect(find.text('复制'), findsOneWidget, reason: '反馈要自己恢复');
    });

    testWidgets('类型行（含「复制」）不进选择域：全选复制不会把它带走', (tester) async {
      final clipboard = mockClipboard(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                // 与聊天气泡同构：外层一个 SelectionArea，MarkdownText 不再自己包一层。
                child: SelectionArea(
                  child: MarkdownText(
                    '说明\n\n```\n$code\n```',
                    selectable: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final region = tester.state<SelectableRegionState>(
        find.byType(SelectableRegion),
      );
      region.selectAll();
      await tester.pump();
      // 使用「复制」菜单项自身的 onPressed（等价于右键 → 复制），
      // 不直接调已废弃的 copySelection。
      final copy = region.contextMenuButtonItems.firstWhere(
        (item) => item.type == ContextMenuButtonType.copy,
      );
      copy.onPressed!();
      await tester.pumpAndSettle();

      final copied = await clipboard();
      expect(copied, contains('说明'));
      expect(copied, contains(code));
      expect(copied, isNot(contains('复制')), reason: '按钮文案不该被选中复制');
      expect(copied, isNot(contains('文本')), reason: '类型行不该被选中复制');
    });
  });

  group('硬折行的散文（模型按 ~80 列折行的提示词）', () {
    // 真实数据：DeepSeek 把一整段提示词按 80 列折行（行里是真实的 \n）。
    // 显示 / 复制都要并回一段，否则粘到别处会一行一断。
    const wrapped =
        'A chest-up shot cropped at the waist, camera at her shoulder height set\n'
        'behind and to her right, Sakuragi Mizuha standing with her back half turned to\n'
        'the lens and her waist twisted, looking back over her right shoulder into the\n'
        'cold air with her chin lifted.\n'
        '\n'
        'Her face is an oval with a soft, smoothly flowing contour, cheeks easing down\n'
        'into a narrow chin, both pointed elf ears clear of the hair at her temples.';
    const joined =
        'A chest-up shot cropped at the waist, camera at her shoulder height set '
        'behind and to her right, Sakuragi Mizuha standing with her back half turned to '
        'the lens and her waist twisted, looking back over her right shoulder into the '
        'cold air with her chin lifted.\n\n'
        'Her face is an oval with a soft, smoothly flowing contour, cheeks easing down '
        'into a narrow chin, both pointed elf ears clear of the hair at her temples.';

    test('英文硬折行并回段落，空行保留为段落分隔', () {
      expect(reflowWrappedProse(wrapped, null), joined);
      expect(reflowWrappedProse(wrapped, 'text'), joined);
    });

    test('真代码 / 短行排版原样保留（返回 null）', () {
      // 有缩进
      expect(reflowWrappedProse('def f(x):\n    return x\n', 'python'), isNull);
      // 没有语言标记，但行首是缩进
      expect(reflowWrappedProse('def f(x):\n    return x\n', null), isNull);
      // 一行一句（每行都以句末标点收尾，不是从句子中间断开的）
      expect(
        reflowWrappedProse(
          '这是一句很长很长的话，长到已经超过六十个字符了所以看起来像被折过一样但其实是故意分行的。\n'
              '这是第二句同样很长的话，也超过六十个字符了而且同样是以句号收尾的。\n'
              '这是第三句，同样超过六十个字符，用来证明整段都是这种一行一句的排版。\n',
          'text',
        ),
        isNull,
      );
      // 模板 / 列表 / 表格
      expect(
        reflowWrappedProse('<|im_start|>system\n[系统提示]\n<|im_end|>\n', 'text'),
        isNull,
      );
      expect(reflowWrappedProse('- 第一项\n- 第二项\n', 'text'), isNull);
      // 短行列表（一行一个标签）也不动
      expect(
        reflowWrappedProse(
          'masterpiece, best quality,\nultra detailed, 8k,\n',
          'text',
        ),
        isNull,
      );
    });

    test('中日韩硬折行之间不插空格', () {
      final first = List.filled(32, '中文').join(); // 64 字
      final second = List.filled(32, '提示').join();
      final out = reflowWrappedProse('$first\n$second\n', 'text');
      expect(out, '$first$second');
    });

    test('硬折行正好落在句号后面也照样合并', () {
      // 只有**个别**行以句末标点收尾（硬折行正好断在句尾）时不能误判成"一行一句"。
      const first =
          'The first wrapped line happens to end with a full stop right at the margin.';
      const second =
          'The next line continues the same paragraph and does not end with punctuation';
      const tail = 'and this is the short tail.';
      expect(
        reflowWrappedProse('$first\n$second\n$tail', 'text'),
        '$first $second $tail',
      );
    });

    testWidgets('显示与复制都并回一段，不再带硬折行', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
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

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: MarkdownText('```\n$wrapped\n```'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(joined), findsOneWidget, reason: '显示要并回一段');
      expect(find.text(wrapped), findsNothing, reason: '不能还按硬折行显示');

      await tester.tap(find.text('复制'));
      await tester.pump();
      expect(copied, joined, reason: '复制出来的提示词必须没有硬折行');
    });
  });

  group('代码块换行判据', () {
    test('纯文本多行折行；代码 / 表格 / 空语言不折', () {
      expect(
        codeBlockWraps(
          'Hair: very long ash-grey hair, falling past the waist.\n'
              'Clothing: a deep navy sailor uniform with long sleeves.',
          'text',
        ),
        isTrue,
      );
      expect(
        codeBlockWraps('def f():\n    return 1', 'text'),
        isFalse,
        reason: '缩进是代码',
      );
      expect(
        codeBlockWraps('| a | b |\n|---|---|', 'text'),
        isFalse,
        reason: '表格折了就废了',
      );
      expect(
        codeBlockWraps('+---+\n| a |', 'text'),
        isFalse,
        reason: 'ASCII 框线',
      );
      expect(
        codeBlockWraps('line one\nline two', null),
        isFalse,
        reason: '空语言按原来的"多行=代码"',
      );
      expect(codeBlockWraps('one line', null), isTrue, reason: '单行照旧折行');
      expect(
        codeBlockWraps('a\nb', 'dart', reflowed: true),
        isTrue,
        reason: '并回一段的硬折行散文',
      );
    });
  });

  group('两列表格：铺满容器、自动换行', () {
    testWidgets('两列长单元格不横向滚动，宽度铺满容器', (tester) async {
      const reply =
          '| 参数 | 说明 |\n'
          '|---|---|\n'
          '| prompt | 这里是一段很长的说明文字，用来把两列表格撑宽；'
          '它应该自动换行铺满容器，而不是让整张表向右延伸。 |\n';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(width: 320, child: MarkdownText(reply)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byType(SingleChildScrollView),
        findsNothing,
        reason: '两列表格不许横向滚动',
      );
      expect(find.byType(Scrollbar), findsNothing);
      expect(
        tester.getSize(find.byType(Table)).width,
        320,
        reason: '两列表格要铺满对话容器',
      );
    });

    /// 从 `Table.columnWidths` 读回每列宽（同"三列"组的做法：FlexColumnWidth 给的是比例）。
    List<double> columnWidths(WidgetTester tester) {
      final view = tester.widget<Table>(find.byType(Table));
      final total = tester.getSize(find.byType(Table)).width;
      return [
        for (final w in view.columnWidths!.values)
          w is FlexColumnWidth ? w.value * total : double.nan,
      ];
    }

    // 用户截图里的真实形态：左列每格只有两个汉字，右列是整段说明。
    // 旧实现按字符数比例分，左列拿到约 32px，扣掉左右各 10px 内边距后
    // 连一个汉字都放不下，于是「底稿」被拆成两行。
    testWidgets('短标签列拿到自己的自然宽，两个字不拆成两行', (tester) async {
      const reply =
          '| 项 | 取值 |\n'
          '|---|---|\n'
          '| 底稿 | test_01531_.png (#1320) → 提示词 #1571；保留媒介句、线句、'
          '头发句、衣物折法句和光的收尾句，场景块整段重写成田径场 |\n'
          '| 构图 | 3:2 横幅，宽幅全景；终点线在画面右三分之一，跑道横贯画面，'
          '看台铺满上半部 |\n';
      // 默认测试画布只有 800 宽，SizedBox(990) 会被压回去；先撑开画布再放这张表。
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(width: 990, child: MarkdownText(reply)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final widths = columnWidths(tester);
      expect(
        widths[0],
        greaterThanOrEqualTo(48),
        reason: '两个汉字 + 左右各 10px 内边距至少要 48',
      );
      expect(widths[0] + widths[1], closeTo(990, 0.5), reason: '两列仍然要正好铺满容器');

      final cell = tester.getSize(find.text('底稿', findRichText: true));
      expect(
        cell.height,
        lessThan(34),
        reason: '一行 14px 字约 20 高；到 40 就说明又变成了一字一行',
      );
    });
  });

  group('三列及以上：列宽按内容动态分配', () {
    // 规范（用户 2026-12-05）：动态列宽、单列 ≤ 容器 45%、长文本换行、
    // 实在装不下才横向滚动；两列必须总宽 100% 且永不滚动。
    Future<void> pumpTable(
      WidgetTester tester,
      String reply, {
      double width = 600,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(width: width, child: MarkdownText(reply)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// 从 `Table.columnWidths` 读回每列宽。
    ///
    /// 实现用 `FlexColumnWidth(比例)` —— 实测 `Table` 会把 `FixedColumnWidth` 的值
    /// 当成相对权重重新换算，给不了精确像素（见 `markdown_view.dart` 里的注释）。
    /// 所以这里把比例乘回表格实际宽度，得到每列的真实像素宽度。
    List<double> columnWidths(WidgetTester tester) {
      final view = tester.widget<Table>(find.byType(Table));
      final total = tester.getSize(find.byType(Table)).width;
      final widths = view.columnWidths!;
      return [
        for (var i = 0; i < widths.length; i++)
          widths[i] is FlexColumnWidth
              ? (widths[i]! as FlexColumnWidth).value * total
              : double.nan,
      ];
    }

    testWidgets('短列不比长列宽：内容长的列拿到最多宽度', (tester) async {
      const reply =
          '| 项目 | 数量 | 说明 |\n'
          '|---|---|---|\n'
          '| 头灯 | 2 | 一盏悬挂在左上方，光线落在她的头发与肩线上，'
          '形成暖色描边，另一盏作为补光。 |\n';
      await pumpTable(tester, reply, width: 600);
      expect(tester.takeException(), isNull);

      final widths = columnWidths(tester);
      expect(widths.length, 3);
      // 长列被封顶到 45%（270）后，多出来的余量必须分给其余列 ——
      // 于是两个短列会被喂到 165，这是规范「到顶后余量二次分配」的直接结果，
      // 不是 bug。这里守住的是不可破的两条：长列仍然最宽、总和铺满。
      expect(widths[2], greaterThan(widths[0]), reason: '内容最多的列必须最宽');
      expect(widths[0], equals(widths[1]), reason: '内容等长的两列要分到一样宽');
      expect(
        widths.reduce((a, b) => a + b),
        closeTo(600, 1),
        reason: '余量要分完，总宽铺满容器',
      );
    });

    testWidgets('任意单列不超过容器宽度的 45%', (tester) async {
      const reply =
          '| 名称 | 描述 | 备注 |\n'
          '|---|---|---|\n'
          '| a | '
          '这是一段非常长的描述文字，长到单独一列按内容比例会吃掉半张表甚至更多，'
          '必须被 45% 的上限拦住，剩下的宽度分给别的列而不是让这一列无限扩张。'
          '再补一句让它彻底成为最长的那一列。 | b |\n';
      await pumpTable(tester, reply, width: 600);
      expect(tester.takeException(), isNull);

      final widths = columnWidths(tester);
      for (var i = 0; i < widths.length; i++) {
        expect(
          widths[i],
          lessThanOrEqualTo(600 * 0.45 + 0.5),
          reason: '第 $i 列超过 45% 上限',
        );
      }
      expect(
        widths.reduce((a, b) => a + b),
        closeTo(600, 1),
        reason: '封顶后余量要二次分给其他列，总宽仍应铺满',
      );
    });

    testWidgets('装得下时不滚动；列宽之和铺满容器', (tester) async {
      const reply =
          '| 段 | 内容 | 字数 |\n'
          '|---|---|---|\n'
          '| 1 | 介质与线条契约，一句 | 40–70 |\n'
          '| 2 | 取景与场景锚点 | 140–200 |\n';
      await pumpTable(tester, reply, width: 600);
      expect(tester.takeException(), isNull);
      expect(
        find.byType(SingleChildScrollView),
        findsNothing,
        reason: '装得下就不该出现横向滚动',
      );
      final widths = columnWidths(tester);
      expect(widths.reduce((a, b) => a + b), closeTo(600, 1));
    });

    testWidgets('两列：总宽正好 100%，永不滚动', (tester) async {
      const reply =
          '| 键 | 值 |\n'
          '|---|---|\n'
          '| headHeight | 一个非常长的值，长到按内容比例会超出容器宽度，'
          '但它必须靠换行装下来，而不是把表撑宽去滚动。 |\n';
      await pumpTable(tester, reply, width: 300);
      expect(tester.takeException(), isNull);
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(tester.getSize(find.byType(Table)).width, 300);
    });
  });
}
