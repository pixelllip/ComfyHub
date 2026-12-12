// 技能快照卡的**详情弹窗**：这份技能是什么、这次加载了多大的一份、正文全文。
//
// 从 `ai_home_page.dart` 拆出来的（那个文件已经八千多行）。这里只有两样东西：
//   · [SkillDetailDialog] —— 外框：标题栏固定、底部操作栏固定、中间整块都是正文；
//   · [SkillBodyView]     —— 正文：按节拆开，结构性说明那几节行内收着。
//
// 2026-12-12 按 MD3 规范重写（`ui-conventions.md` §10）：
//   · 键值表原来用 `surfaceContainerHighest.withValues(alpha: 0.35)` 叠出一块底、
//     再配一条半透明描边 —— 叠出来的值在浅色白底上只差两三个 tone，边界直接消失。
//     现在走 `AppSurfaces.fill` 的**实色**凹槽，不加 alpha、不画线；
//   · 三段之间的 `Divider` 去掉：分界由"顶栏 / 正文 / 底栏"三块各自的角色底色表达；
//   · 正文按节**懒构建**（`SliverList`）。此前是一整列 `Column`：一份技能 4–9 万字、
//     几十节，打开的那一瞬间全部解析并排版。

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/theme.dart';
import '../models/ai_models.dart';
import '../widgets/m3.dart';
import '../widgets/markdown_view.dart';

/// `load_skill` 回给模型的正文**去掉外层包裹**：`<skill_content …>` / `</skill_content>`。
///
/// 那对标签是给模型划"这是技能正文"的协议，不是内容：界面上原样印出来只会让
/// 正文看起来像一坨协议数据。只剥**最外层那一对**，正文里真的写着同样标签时不动它。
String skillBodyOf(String raw) {
  var text = raw.trim();
  final open = RegExp(r'^<skill_content\b[^>]*>').firstMatch(text);
  if (open != null) {
    text = text.substring(open.end).trimLeft();
  }
  if (text.endsWith('</skill_content>')) {
    text = text.substring(0, text.length - '</skill_content>'.length).trimRight();
  }
  return text;
}

/// 详情弹窗该显示**哪一份正文**（2026-12-06）。
///
/// 优先用快照里带回来的全文（[AiSkillSnapshot.body]，后端读到的那一份）；
/// 没有才退回工具结果的正文（历史回放的 `tool_result.text`）。
///
/// ⚠ 退回的那条路在**流式那一刻**给的是 400 字摘要（`preview`）：那时这一轮的
/// 块还没落库，界面手上只有 `tool.completed` 事件。所以后端现在把全文塞进快照
/// （`SkillBody::snapshot_card`）；这个函数只负责"有全的就用全的"，没有全的
/// 也**不假装完整** —— 弹窗会按 [AiSkillSnapshot.chars] 如实标出只拿到多少字。
String skillBodyFor(AiSkillSnapshot skill, String resultText) {
  final whole = skill.body.trim();
  if (whole.isNotEmpty) return whole;
  return skillBodyOf(resultText);
}

/// 技能正文的**节**：一个标题 + 它下面的正文（到下一个标题为止）。
class SkillSection {
  /// 标题的层级（`#` 的个数，1–6）；[preamble] 那种没有标题的算 1。
  final int level;
  final String heading;
  final String body;

  /// 正文之前没有标题的那一段（技能正文常常一上来就是"先做 X"）。
  final bool preamble;

  const SkillSection({
    required this.level,
    required this.heading,
    required this.body,
    this.preamble = false,
  });

  /// 这份会不会被默认折叠 —— **只认"结构性说明"**，不认内容长短。
  ///
  /// 用户 2026-12-05："这么显示我看什么？"：`aesthetic-direction` 这类技能的开头是
  /// "这份讲什么 / 还该看哪几份 / 索引 / 怎么用"，规则正文全在后面；读者先把这几节
  /// 从头读到尾，规则一个字都没看到。
  ///
  /// 判据必须窄：只有标题里**字面上**写着这几类词的才折 —— 正文里出现"用法"两个字不算，
  /// 一个技能里可能同时有好几节都命中，那就都折（它们本来也都在讲"怎么用这份文档"）。
  bool get structural {
    if (preamble) return false;
    if (_structuralHeadings.isEmpty) return false;
    final key = _headingKeyOf(heading);
    return key.isNotEmpty && _structuralHeadings.contains(key);
  }

  /// 标题比对的规范化：压空白、去标点、转小写（`**边界**` 这种加粗标记在正文里常见）。
  static String _headingKeyOf(String heading) => heading
      .replaceAll(RegExp(r'[*_`]'), '')
      .replaceAll(RegExp(r'[\s:：·—\-]+'), '')
      .trim()
      .toLowerCase();

  /// 会被折叠的标题（规范化之后）。加之前先问一句：它是在讲"这份文档怎么用"，
  /// 还是在讲"活儿怎么做"？后者不许进这张表 —— 折掉一条真规则比多读一段导航糟得多。
  static const Set<String> _structuralHeadings = {
    '我是谁',
    '我是谁开篇',
    '开篇',
    '边界',
    '协作',
    '协作关系',
    '配套',
    '配套技能',
    '相关技能',
    '依赖技能',
    '索引',
    '目录',
    '导航',
    '使用说明',
    '怎么用',
    '如何使用',
    '用法',
    '何时使用',
    '适用条件',
    '工作流总览',
  };

  /// 把一段 Markdown 切成节。
  ///
  /// 代码围栏里的 `#` **不算标题**（那是注释 / shell 提示符），否则代码块会被切碎、
  /// 缩进全乱。切法只认行首 1–6 个 `#` 加一个空格 —— 与 [MarkdownText] 的解析口径一致。
  static List<SkillSection> split(String markdown) {
    final sections = <SkillSection>[];
    final buffer = StringBuffer();
    var level = 0;
    String? heading;
    var fenced = false;

    void flush() {
      final body = buffer.toString().trim();
      if (heading != null) {
        sections.add(SkillSection(level: level, heading: heading, body: body));
      } else if (body.isNotEmpty) {
        sections.add(
          SkillSection(level: 1, heading: '', body: body, preamble: true),
        );
      }
      buffer.clear();
    }

    for (final line in markdown.split('\n')) {
      if (line.trimLeft().startsWith('```')) fenced = !fenced;
      final match = fenced ? null : RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(line);
      if (match == null) {
        buffer.writeln(line);
        continue;
      }
      flush();
      level = match.group(1)!.length;
      heading = match.group(2)!.trim();
    }
    flush();
    return sections;
  }
}

/// 技能详情的**阅读器弹窗**。
///
/// 用户 2026-12-05 的两条口径仍然有效（别退回旧样子）：
///
/// 1. 「弹窗尽可能占满可用屏幕，标题栏固定，正文独立滚动，底部操作栏固定」；
/// 2. 元信息用**一张紧凑的键值表**摊开（名称 / 用途 / 什么时候用 / 版本），
///    正文紧跟着占满剩下的全部高度。
///
/// # 三段结构
///
/// ```text
/// 屏幕可用区 → 弹窗边界（SizedBox）→ Column
///                                    ├─ 顶栏（标题 + 关闭，固定）
///                                    ├─ 键值表（fill 底、固定、最多四成高）
///                                    ├─ Expanded → 正文懒构建、自己滚
///                                    └─ 底部操作栏（band 底、固定）
/// ```
///
/// 内容长短不参与尺寸计算：`Expanded` 拿到的高度就是「弹窗高 − 顶栏 − 表 − 底栏」，
/// 正文多长只影响它自己的滚动范围。这里没有任何测量，也没有第二根滚动条。
///
/// 分界**一律靠底色**：顶栏与正文是页面底（content）、键值表是凹槽（fill）、
/// 底部操作栏是工具条（band）。全篇没有一根 `Divider`。
class SkillDetailDialog extends StatefulWidget {
  final AiSkillSnapshot skill;

  /// 这次加载的正文（已剥掉 `<skill_content>` 包裹）。
  final String body;

  const SkillDetailDialog({super.key, required this.skill, required this.body});

  /// 左右留白：窄窗口收窄，别把正文挤成一列窄条。
  static double horizontalMarginFor(double screenWidth) =>
      screenWidth < 600 ? 16 : 32;

  /// 上下留白。
  static const double verticalMargin = 24;

  /// 弹窗宽度上限：再宽每行就长到读丢行。
  static const double maxWidth = 1100;

  /// 正文滚动区的位置标记。用例靠它把**正文**和"键值表溢出时自己那根滚动条"分开。
  static const Key bodyScrollKey = ValueKey('skill-detail-body-scroll');

  @override
  State<SkillDetailDialog> createState() => _SkillDetailDialogState();
}

class _SkillDetailDialogState extends State<SkillDetailDialog> {
  /// 正文滚动区。**只有这一个** `ScrollController`：键值表与底部栏都不滚。
  final _scroll = ScrollController();

  /// 键值表里被点开的行（长文本展开看全文）。
  final Set<String> _expandedRows = {};

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 屏幕可用区减去留白之后，弹窗实际拿到的尺寸。
  ///
  /// 高度取「可用高度」和「屏高的 96%」中较小的那个：前者让键盘弹出时弹窗跟着缩，
  /// 后者保证上下总还看得见一点页面。两者都是**屏幕**的数，与正文毫无关系。
  ///
  /// 按**整个屏幕**（连同状态栏 / 键盘）算，而不是 `media.size`：`media.size`
  /// 已经扣过系统留白，而 `Dialog` 本身又会让出键盘那一条 —— 两处都扣就少了一块。
  static Size _sizeFor(MediaQueryData media, Size viewport) {
    final margin = SkillDetailDialog.horizontalMarginFor(viewport.width);
    // `Dialog` 的 `insetPadding` 是 `DialogTheme` 下来的左右各 16、上下各 24：
    // 这里要扣掉**我们自己**再叠的那层 `margin`，还要扣掉外边距，
    // 否则整块外框会超出"屏幕宽 − 两侧留白"，被夹回来时正文跟着窄一截。
    const dialogInsets = EdgeInsets.symmetric(horizontal: 16, vertical: 24);
    final width = viewport.width - margin * 2 - dialogInsets.horizontal;
    final height =
        viewport.height -
        media.viewInsets.bottom -
        SkillDetailDialog.verticalMargin * 2 -
        dialogInsets.vertical;
    return Size(
      math.max(0, math.min(SkillDetailDialog.maxWidth, width)),
      math.max(0, math.min(height, viewport.height * 0.96)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, viewport) {
        final margin = EdgeInsets.symmetric(
          horizontal: SkillDetailDialog.horizontalMarginFor(
            viewport.maxWidth,
          ),
          vertical: SkillDetailDialog.verticalMargin,
        );
        return Dialog(
          // 四周留白只由 `margin` 负责（`Dialog` 自带的那层在这里归零，
          // 尺寸也按"扣掉 `margin` 与这层留白之后的屏幕"现算）。
          insetPadding: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Padding(
            // 尺寸按**窗口**而不是按 `MediaQuery.size` 算：窗口被缩矮时屏幕尺寸仍然那么大，
            // 写死的 `SizedBox` 会把整块内容挤出格子（下面那截被截掉）。
            padding: margin,
            child: Builder(
              builder: (_) {
                final size = _sizeFor(media, viewport.biggest);
                return SizedBox(
                  width: size.width,
                  height: size.height,
                  child: _content(context),
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _content(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // 键值表最多占四成半高度：窗口被缩得很矮、又把长说明点开时，表自己滚，
        // 而不是把正文挤成零高、整块 Column 溢出（溢出就是黄黑条 + 底部按钮看不见）。
        // 正常窗口里表远不到这个高度，这条约束不生效，也就不会出现两根滚动条。
        final maxHeader = constraints.maxHeight * 0.45;
        return ColoredBox(
          // 整个弹窗是"页"这一层：顶栏、正文共用同一个底，凹槽与工具条压在上面。
          color: AppSurfaces.content(theme.colorScheme),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ① 顶栏：标题 + 关闭。固定，不随正文滚。
              _topBar(context),

              // ② 键值表：固定（内有自己的滚动保险），底色是凹槽。
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeader),
                child: SingleChildScrollView(child: _header(context)),
              ),

              // ③ 正文：**唯一**的常规滚动区，占据剩下全部高度。
              Expanded(
                child: Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  child: SelectionArea(
                    // 整篇共用一个选择域：可以从一节一路拖到另一节。
                    // 里面的 `MarkdownText` 因此都传 `selectable: false`，
                    // 否则它自己的选择域会把拖选截在某一节里。
                    child: CustomScrollView(
                      key: SkillDetailDialog.bodyScrollKey,
                      controller: _scroll,
                      slivers: [
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                          sliver: _bodySlivers(context),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // ④ 底部操作栏：固定。整段原文一键复制（粘到别处不用先全选）。
              _bottomBar(context),
            ],
          ),
        );
      },
    );
  }

  Widget _topBar(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '技能 · ${widget.skill.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleLarge,
            ),
          ),
          M3IconAction(
            icon: Icons.close,
            tooltip: M3DialogFrame.closeLabel,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar(BuildContext context) {
    final theme = Theme.of(context);
    // 底栏走 `band`（工具条）角色：与正文、凹槽都不同档，边界不靠画线。
    return Material(
      color: AppSurfaces.band(theme.colorScheme),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton.icon(
              onPressed: () => _copyBody(context),
              icon: const Icon(Icons.copy, size: 18),
              label: const Text('复制正文'),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text(M3DialogFrame.closeLabel),
            ),
          ],
        ),
      ),
    );
  }

  /// 正文那一整块：取全了就按节排；只拿到一段（旧后端 / 摘要）就**如实标出**缺了多少。
  ///
  /// 判据只看一个数：手里这份正文比快照报的（[AiSkillSnapshot.chars]）短。
  /// 短了就是没取全 —— 不静默，也不把"前 400 字"当成整份规则摆在用户面前。
  Widget _bodySlivers(BuildContext context) {
    final theme = Theme.of(context);
    final body = widget.body.trim();
    if (body.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('（这份技能这次没有带回正文）', style: theme.textTheme.bodySmall),
        ),
      );
    }
    final total = widget.skill.chars;
    // 差这么几个字只可能是首尾空白：快照的 `chars` 数的是**未 trim** 的正文，
    // 而这里手里那份可能已经把首尾空白 trim 掉了（`skillBodyOf` / 下面这行都 trim）。
    // 真截断（流式那 400 字摘要）差的是几千上万字，不会被这条容差放过。
    const whitespaceSlack = 16;
    final whole = total <= 0 || body.length + whitespaceSlack >= total;
    return SliverMainAxisGroup(
      slivers: [
        if (!whole)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: M3Note(
                kind: M3NoteKind.warning,
                clampLines: false,
                text:
                    '这次只拿到正文的前 ${body.length} 字（全文 $total 字）。'
                    '这是一份摘要，不是整段规则；等这一轮结束后重新点开这张卡就能读到全文。',
              ),
            ),
          ),
        ...const SkillBodyView().slivers(body),
      ],
    );
  }

  /// 标题 + 元信息的键值表。
  ///
  /// 左边一列窄标签，右边一列值；整体一块**实色凹槽**（`fill`），不加 alpha、
  /// 不画半透明描边。值太长时最多两行（点一下展开全文），于是**整块高度有上限**，
  /// 正文拿到剩下的全部。
  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skill = widget.skill;
    final detailStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );

    final version = [
      if (skill.versionLabel.isNotEmpty) skill.versionLabel,
      if (skill.sourceLabel.isNotEmpty) skill.sourceLabel,
    ].join(' · ');
    final scale = [
      skill.sizeLabel,
      if (skill.filesLabel.isNotEmpty) skill.filesLabel,
      if (skill.digest.isNotEmpty) '指纹 ${skill.digest}',
    ].join(' · ');
    final files = skill.files.map((f) => f.path).join('、');

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
      child: Container(
        decoration: BoxDecoration(
          color: AppSurfaces.fill(scheme),
          borderRadius: AppShapes.of(context).mediumRadius,
        ),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (skill.description.isNotEmpty)
              _MetaRow(
                label: '用途',
                value: skill.description,
                expanded: _expandedRows.contains('description'),
                onToggle: () => _toggleRow('description'),
                labelStyle: detailStyle,
                valueStyle: theme.textTheme.bodyMedium,
              ),
            if (skill.whenToUse != null)
              _MetaRow(
                label: '什么时候用',
                value: skill.whenToUse!,
                expanded: _expandedRows.contains('whenToUse'),
                onToggle: () => _toggleRow('whenToUse'),
                labelStyle: detailStyle,
                valueStyle: theme.textTheme.bodyMedium,
              ),
            _MetaRow(
              label: '版本',
              value: version.isEmpty ? '（没写版本）' : version,
              labelStyle: detailStyle,
              valueStyle: theme.textTheme.bodySmall,
            ),
            _MetaRow(
              label: '规模',
              value: scale,
              labelStyle: detailStyle,
              valueStyle: theme.textTheme.bodySmall,
            ),
            if (files.isNotEmpty)
              _MetaRow(
                label: '附带文件',
                value: files,
                expanded: _expandedRows.contains('files'),
                onToggle: () => _toggleRow('files'),
                labelStyle: detailStyle,
                valueStyle: theme.textTheme.bodySmall,
                // 文件清单默认只占一行（长的话省略号 + 可点开），
                // 不为了七个 `.md` 把正文挤下去。
                collapsedLines: 1,
              ),
          ],
        ),
      ),
    );
  }

  void _toggleRow(String key) {
    setState(() {
      if (!_expandedRows.remove(key)) _expandedRows.add(key);
    });
  }

  /// 复制**整段正文**（不是选中的那一段）：粘到别处时不用先全选。
  ///
  /// 提示走页面那一层的 `ScaffoldMessenger`（弹窗里没有 `Scaffold`），
  /// 关掉弹窗之后仍然看得见。
  Future<void> _copyBody(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    await Clipboard.setData(ClipboardData(text: widget.body));
    messenger?.showSnackBar(const SnackBar(content: Text('已复制正文')));
  }
}

/// 键值表的一行：左标签、右值。值超过 [collapsedLines] 行时给出省略号，点一下展开。
class _MetaRow extends StatelessWidget {
  final String label;
  final String value;
  final bool expanded;
  final VoidCallback? onToggle;
  final TextStyle? labelStyle;
  final TextStyle? valueStyle;

  /// 收起时最多几行。默认两行：说明类文字一般两三行就够看清讲什么了。
  final int collapsedLines;

  const _MetaRow({
    required this.label,
    required this.value,
    required this.labelStyle,
    required this.valueStyle,
    this.expanded = false,
    this.onToggle,
    this.collapsedLines = 2,
  });

  @override
  Widget build(BuildContext context) {
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 76,
          child: Padding(
            padding: const EdgeInsets.only(top: 1, right: 8),
            child: Text(label, style: labelStyle),
          ),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: expanded ? null : collapsedLines,
            overflow: expanded ? null : TextOverflow.ellipsis,
            style: valueStyle,
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: onToggle == null
          ? row
          : Tooltip(
              // 收起时得让人知道"这行点得开"，否则省略号会被当成内容本身就这么短
              message: expanded ? '点一下收起' : '点一下看全文',
              waitDuration: const Duration(milliseconds: 500),
              child: InkWell(
                onTap: onToggle,
                borderRadius: AppShapes.of(context).extraSmallRadius,
                child: row,
              ),
            ),
    );
  }
}

/// 技能正文的阅读视图：每节一个可折叠的小块，正文按 Markdown 排。
///
/// 为什么不直接把整段丢给 [MarkdownText]：一份技能 4–9 万字，整段解析 + 整列渲染
/// 既慢又读不完。这里按节拆开，结构性那几节默认收起 —— 打开就看到规则本身，
/// 想知道"这份还配合谁"再点开。**收起不是删掉**：满份正文仍在，标题行也都在。
///
/// 2026-12-12 起两处变化：
///   · 正文由 `Column` 改成 **sliver 懒构建**（[slivers]）：打开一份 40 节的技能时
///     只建视口里那几节；
///   · [build] 仍然保留（供不在滚动区的场景，例如设置页里的短正文预览）。
class SkillBodyView extends StatefulWidget {
  final String text;

  const SkillBodyView({super.key, this.text = ''});

  /// 把正文拆成可放进 `CustomScrollView` 的 sliver。
  ///
  /// 每一节单独一个 `SliverToBoxAdapter`：展开 / 收起只重建那一节，
  /// 滚动时只建视口附近那几节。
  List<Widget> slivers(String markdown) {
    final sections = SkillSection.split(markdown);
    if (sections.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: _EmptyBody(),
        ),
      ];
    }
    return [
      for (var i = 0; i < sections.length; i++)
        SliverToBoxAdapter(
          child: SkillSectionView(
            key: ValueKey('skill-section-$i'),
            section: sections[i],
            last: i == sections.length - 1,
          ),
        ),
    ];
  }

  @override
  State<SkillBodyView> createState() => _SkillBodyViewState();
}

class _EmptyBody extends StatelessWidget {
  @override
  Widget build(BuildContext context) =>
      Text('（这份正文是空的）', style: Theme.of(context).textTheme.bodySmall);
}

class _SkillBodyViewState extends State<SkillBodyView> {
  @override
  Widget build(BuildContext context) {
    final sections = SkillSection.split(widget.text);
    if (sections.isEmpty) return _EmptyBody();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < sections.length; i++)
          SkillSectionView(
            key: ValueKey('skill-section-$i'),
            section: sections[i],
            last: i == sections.length - 1,
          ),
      ],
    );
  }
}

/// **一节**：标题行（可点开 / 收起）+ 正文。
///
/// 独立成 `StatefulWidget` 是为了让收起状态跟着这一节走：以前整份正文共用一个
/// `Map<int, bool>`，懒构建下某一节被回收再建出来时状态就丢了。
class SkillSectionView extends StatefulWidget {
  final SkillSection section;

  /// 是不是最后一节（最后一节后面不加段间距）。
  final bool last;

  const SkillSectionView({
    super.key,
    required this.section,
    this.last = false,
  });

  @override
  State<SkillSectionView> createState() => _SkillSectionViewState();
}

class _SkillSectionViewState extends State<SkillSectionView> {
  /// 用户手动改过没有。null = 按 [SkillSection.structural] 的默认值走。
  bool? _toggled;

  @override
  void didUpdateWidget(SkillSectionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了另一份正文 / 另一节：手动状态不该带过来
    if (oldWidget.section != widget.section) _toggled = null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final section = widget.section;
    final expanded = _toggled ?? !section.structural;

    if (section.preamble) {
      // 开头没有标题的那一段：不折、不加壳，按正文排
      return Padding(
        padding: EdgeInsets.only(bottom: widget.last ? 10 : 22),
        child: MarkdownText(
          section.body,
          style: theme.textTheme.bodyMedium,
          // 外层弹窗已经有一个 `SelectionArea`：再包一层会把拖选截在这里
          selectable: false,
        ),
      );
    }

    // 阶梯字号：一级最大，三级以下统一按正文排，别让标题比规则还抢眼
    final headingStyle = switch (section.level) {
      1 => theme.textTheme.titleMedium,
      2 => theme.textTheme.titleSmall,
      _ => theme.textTheme.labelLarge,
    }?.copyWith(fontWeight: FontWeight.w600);

    final header = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            expanded ? Icons.expand_more : Icons.chevron_right,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Text(
              section.heading.isEmpty ? '（开头）' : section.heading,
              style: headingStyle,
            ),
          ),
          if (section.structural)
            Padding(
              padding: const EdgeInsets.only(left: 8, top: 2),
              child: Text(
                '怎么用这份',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );

    return Padding(
      // 非最后一节留一段间距：靠留白分节，不画分隔线（§10）。
      padding: EdgeInsets.only(bottom: widget.last ? 0 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => setState(() => _toggled = !expanded),
              borderRadius: AppShapes.of(context).smallRadius,
              child: header,
            ),
          ),
          if (expanded)
            Padding(
              // 标题行有展开箭头，正文缩进对齐文字（不是对齐箭头）
              padding: const EdgeInsets.only(left: 22, bottom: 10),
              child: MarkdownText(
                section.body,
                style: theme.textTheme.bodyMedium,
                selectable: false,
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(left: 22, bottom: 8),
              child: Text(
                '已收起（点标题展开）',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
