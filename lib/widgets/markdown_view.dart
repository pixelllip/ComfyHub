// 把模型返回的 Markdown 渲染成富文本（自研，见 markdown.dart 的解析部分）。
//
// 设计取舍：
//   · **流式友好**：每次 setState 都重新解析整段文本。解析是纯函数、量级很小
//     （聊天回复单条最多几 KB），换来的好处是"半截文本也能正确显示"；
//   · **只读**：不提供编辑；
//   · **可跨段选择**：一段回复会被解析为多个块
//     （段落 / 标题 / 列表项 / 表格单元格 / 代码块），而 `SelectableText` 是**每块一个选择域** ——
//     结果就是鼠标拖到这一段的末尾就再也拉不过去了（短段落正好三行）。
//     现在整块正文包在一个 `SelectionArea` 里，内部用普通的 `Text.rich`，
//     于是选择可以跨段落、跨表格连续拉下去（外层气泡还会把它和思考 / 工具卡合并成一个域）；
//   · 链接可点，走系统浏览器（url_launcher），失败只提示不抛。

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/theme.dart';
import 'markdown.dart';

/// 渲染一段 Markdown。文本为空时返回空盒子（调用方自己决定占位）。
class MarkdownText extends StatelessWidget {
  const MarkdownText(
    this.source, {
    super.key,
    this.style,
    this.onLinkTap,
    this.selectable = true,
  });

  final String source;

  /// 正文基础样式；标题 / 代码块在此基础上放大或换色。
  final TextStyle? style;

  /// 链接点击回调；默认用系统默认程序打开。
  final Future<void> Function(String url)? onLinkTap;

  /// 是否自己包一层 [SelectionArea]。
  ///
  /// 调用方**已经**在更外层包了 `SelectionArea`（聊天气泡就是：它要把思考段、正文、
  /// 工具卡连成一个选择域）时必须传 false —— 嵌套的选择域会让拖选又只能停在当前这一块里。
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    if (source.trim().isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final base =
        style ?? theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14);
    final blocks = parseMarkdown(source);
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [for (final b in blocks) _block(context, theme, base, b)],
    );
    return selectable ? SelectionArea(child: column) : column;
  }

  Widget _block(
    BuildContext context,
    ThemeData theme,
    TextStyle base,
    MdBlock block,
  ) {
    switch (block) {
      case MdParagraph(:final spans):
        return Text.rich(
          TextSpan(children: _spans(context, theme, base, spans)),
          style: base,
        );

      case MdHeading(:final level, :final spans):
        final size = switch (level) {
          1 => 22.0,
          2 => 19.0,
          3 => 17.0,
          _ => 15.0,
        };
        final heading = base.copyWith(
          fontSize: size,
          fontWeight: FontWeight.w600,
          height: 1.35,
        );
        return Padding(
          padding: EdgeInsets.only(top: level <= 2 ? 10 : 6, bottom: 4),
          child: Text.rich(
            TextSpan(children: _spans(context, theme, heading, spans)),
            style: heading,
          ),
        );

      case MdListItem(:final spans, :final ordered, :final index):
        final marker = ordered ? '$index.' : '•';
        return Padding(
          padding: const EdgeInsets.only(left: 4, top: 2, bottom: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: ordered ? 26 : 16,
                child: Text(
                  marker,
                  style: base.copyWith(color: theme.colorScheme.outline),
                ),
              ),
              Expanded(
                child: Text.rich(
                  TextSpan(children: _spans(context, theme, base, spans)),
                  style: base,
                ),
              ),
            ],
          ),
        );

      case MdQuote(:final blocks):
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.only(left: 10),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: theme.colorScheme.outlineVariant,
                width: 3,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final inner in blocks)
                DefaultTextStyle.merge(
                  style: base.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  child: _block(
                    context,
                    theme,
                    base.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    inner,
                  ),
                ),
            ],
          ),
        );

      case MdCodeBlock(:final code, :final language):
        return _CodeBlock(
          code: code,
          language: language,
          theme: theme,
          base: base,
        );

      case MdTable(:final alignments, :final header, :final rows):
        return _MarkdownTable(
          alignments: alignments,
          header: header,
          rows: rows,
          theme: theme,
          base: base,
          cellBuilder: (spans, align, style) =>
              _cell(context, theme, style, spans, align),
        );

      case MdRule():
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Divider(height: 1, color: theme.colorScheme.outlineVariant),
        );
    }
  }

  /// 表格的一个单元格（内容照常解析行内标记，可选中复制）。
  Widget _cell(
    BuildContext context,
    ThemeData theme,
    TextStyle style,
    List<MdInline> spans,
    MdColumnAlign align,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Text.rich(
        TextSpan(children: _spans(context, theme, style, spans)),
        style: style,
        textAlign: switch (align) {
          MdColumnAlign.center => TextAlign.center,
          MdColumnAlign.right => TextAlign.right,
          _ => TextAlign.left,
        },
      ),
    );
  }

  List<InlineSpan> _spans(
    BuildContext context,
    ThemeData theme,
    TextStyle base,
    List<MdInline> spans,
  ) {
    return [
      for (final s in spans)
        TextSpan(
          text: s.text,
          style: _style(theme, base, s),
          recognizer: s.link == null
              ? null
              : (TapGestureRecognizer()..onTap = () => _open(context, s.link!)),
        ),
    ];
  }

  TextStyle _style(ThemeData theme, TextStyle base, MdInline s) {
    var out = base;
    if (s.bold) out = out.copyWith(fontWeight: FontWeight.w700);
    if (s.italic) out = out.copyWith(fontStyle: FontStyle.italic);
    if (s.strike) out = out.copyWith(decoration: TextDecoration.lineThrough);
    if (s.code) {
      out = out.copyWith(
        fontFamily: 'Consolas',
        fontFamilyFallback: const ['Courier New', 'monospace'],
        // 行内代码的底色走 `fill` 角色（**实色**）：`Highest` 叠 alpha 在浅色白卡上
        // 只差两三个 tone，等于没底；而纯色块又会盖住选中高亮 —— 所以取的是
        // "比正文远一步、又不与选中色重合"的那一档（`ui-conventions.md` §10）。
        backgroundColor: AppSurfaces.fill(theme.colorScheme),
      );
    }
    if (s.link != null) {
      out = out.copyWith(
        color: theme.colorScheme.primary,
        decoration: TextDecoration.underline,
        decorationColor: theme.colorScheme.primary,
      );
    }
    return out;
  }

  Future<void> _open(BuildContext context, String url) async {
    if (onLinkTap != null) return onLinkTap!(url);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
      if (!ok) messenger?.showSnackBar(SnackBar(content: Text('打不开链接，$url')));
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text('打不开链接，$e')));
    }
  }
}

/// 一张代码块：`[类型]` + 一键复制 一行，分隔线，正文。
///
/// 类型行（含「复制」按钮）包在 [SelectionContainer.disabled] 里：整条回复全选复制时，
/// 不该把「复制」两个字也带进剪贴板。
class _CodeBlock extends StatefulWidget {
  const _CodeBlock({
    required this.code,
    required this.language,
    required this.theme,
    required this.base,
  });

  final String code;
  final String? language;
  final ThemeData theme;
  final TextStyle base;

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  bool _copied = false;
  Timer? _resetTimer;

  /// 横向滚动条要靠它（`thumbVisibility` 需要一个自己的 controller）。
  final ScrollController _hScroll = ScrollController();

  /// 上一次算好的正文（按 code + language 缓存）：流式期间 code 每帧都变，
  /// 但「复制成功」之类的 setState 不该把同一段正文再并一遍。
  String? _bodyCache;
  String? _bodyCacheCode;
  String? _bodyCacheLanguage;

  /// 展示 / 复制用的正文：模型硬折行的散文先并回段落，真代码原样。
  String get _body {
    if (_bodyCache != null &&
        _bodyCacheCode == widget.code &&
        _bodyCacheLanguage == widget.language) {
      return _bodyCache!;
    }
    final body =
        reflowWrappedProse(widget.code, widget.language) ?? widget.code;
    _bodyCacheCode = widget.code;
    _bodyCacheLanguage = widget.language;
    _bodyCache = body;
    return body;
  }

  /// 类型标签：代码块的语言标记；没有就写「文本」。
  String get _typeLabel {
    final lang = (widget.language ?? '').trim();
    return lang.isEmpty ? '文本' : lang;
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    _hScroll.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _body));
    if (!mounted) return;
    setState(() => _copied = true);
    // 只在原位闪一下「已复制」：不弹 SnackBar，免得每复制一次都挡一下正文。
    // 用可取消的 Timer（不是 Future.delayed）：代码块随流式文本反复重建 / 被滚出
    // 屏幕时，不能留一个 1.4 秒后还在跑的定时器。
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final base = widget.base;
    final body = _body;
    final reflowed = body != widget.code;
    // 单行代码 / 硬折行散文 / 纯文本块：软换行（超过容器宽度就折）；
    // 真·多行代码：横向滚动（缩进 / 对齐本身有意义，自动折行反而更难读），
    // 并且**常驻横向滚动条** —— 否则无法判断右侧还有内容。
    final softWrap = codeBlockWraps(
      widget.code,
      widget.language,
      reflowed: reflowed,
    );
    // ⚠ 代码块底色必须是**半透明**、而且要把 `selectionColor` 显式交给
    // `DefaultSelectionStyle`：外层 `SelectionArea` 的高亮由每个 `RenderParagraph`
    // 自己画，纯色块 + 主题里没给选择色时，选中区域会和底色糊在一起，看起来像"没选中"。
    final codeText = DefaultSelectionStyle(
      selectionColor: theme.colorScheme.primary.withValues(alpha: 0.45),
      child: Text(
        body,
        style: base.copyWith(
          fontFamily: 'Consolas',
          fontFamilyFallback: const ['Courier New', 'monospace'],
          fontSize: (base.fontSize ?? 14) - 0.5,
          height: 1.4,
        ),
        softWrap: softWrap,
      ),
    );
    const codePadding = EdgeInsets.fromLTRB(10, 6, 10, 8);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        // 代码块 = 文本块，走 fill 角色。以前是 `Highest@0.42`：
        // 浅色下叠在气泡上只差不到 1 tone，块边界直接消失。
        // 选择高亮由 `SelectionArea` 的 overlay 画在内容之上，实色底不吃掉它。
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectionContainer.disabled(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 4, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _typeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                        fontFamily: 'Consolas',
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _copy,
                    icon: Icon(_copied ? Icons.check : Icons.copy, size: 14),
                    label: Text(_copied ? '已复制' : '复制'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: theme.textTheme.labelSmall,
                      foregroundColor: _copied
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
          // 单行 / 折行散文 / 纯文本：直接放进有界宽度里（软换行，必要时连超长单词也会被拆开）；
          // 多行代码：横向滚动，保持原始排版，并配一条看得见的滚动条。
          if (softWrap)
            Padding(padding: codePadding, child: codeText)
          else
            Scrollbar(
              controller: _hScroll,
              // 常驻：**可看见**右侧还有内容（默认仅在滚动时短暂显示，桌面端容易错过）。
              // 内容不超宽时 Flutter 自己不会画（`maxScrollExtent == 0`），不会白占一条。
              thumbVisibility: true,
              scrollbarOrientation: ScrollbarOrientation.bottom,
              child: SingleChildScrollView(
                controller: _hScroll,
                scrollDirection: Axis.horizontal,
                // 底部留出滚动条的位置，别让它压住最后一行
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 16),
                child: codeText,
              ),
            ),
        ],
      ),
    );
  }
}

/// 一个单元格左右内边距之和，必须与 [_cell] 的
/// `EdgeInsets.symmetric(horizontal: 10)` 保持一致。
///
/// 列宽分配时**必须**把它算进去：以前只按"内容宽度"分，短列分到的那点宽度
/// 被两边各 10px 吃光，于是「底稿」这种两字标签被压成一列一个字。
const double _cellInsetX = 20;

/// 一个"字宽单位"的宽度估计：中文按两单位、拉丁按一单位。
///
/// 中文实际字形约等于字号，这里按 2 × 0.58em = 1.16em 估算，偏保守（宁可算宽）。
double _unitWidth(TextStyle base) => (base.fontSize ?? 14) * 0.58;

/// 一段文字排成一行需要的宽度。
double _textWidth(String text, double unit) {
  var units = 0;
  for (final rune in text.runes) {
    units += rune >= 0x2E80 ? 2 : 1;
  }
  return units * unit;
}

double _cellWidth(List<MdInline> cell, double unit) {
  var width = 0.0;
  for (final span in cell) {
    width += _textWidth(span.text, unit);
  }
  return width;
}

/// 一行文字里**不能再断**的片段。
///
/// 中文（含全角标点）逐字可断，所以每个字自成一个片段；拉丁单词只能断在空格上，
/// 所以连成一片。一列的"最小宽"就是由这里最长的那个片段决定的。
Iterable<String> _unbreakableTokens(String text) sync* {
  final word = StringBuffer();
  for (final rune in text.runes) {
    if (rune >= 0x2E80) {
      if (word.isNotEmpty) {
        yield word.toString();
        word.clear();
      }
      yield String.fromCharCode(rune);
    } else if (rune == 0x20 || rune == 0x09 || rune == 0x0A) {
      if (word.isNotEmpty) {
        yield word.toString();
        word.clear();
      }
    } else {
      word.writeCharCode(rune);
    }
  }
  if (word.isNotEmpty) yield word.toString();
}

/// 一列的两个宽度（都含 [_cellInsetX]）：
/// - `natural`：最长单元格排一行所需的宽度，即这一列"不该被压"的理想宽；
/// - `floor`：最长不可断片段 + 内边距，再窄就必然出现"一个字一行"。
({double natural, double floor}) _columnMetrics(
  List<List<MdInline>> cells,
  double unit,
) {
  var natural = 0.0;
  var floor = 0.0;
  for (final cell in cells) {
    final width = _cellWidth(cell, unit);
    if (width > natural) natural = width;
    for (final span in cell) {
      for (final token in _unbreakableTokens(span.text)) {
        final tokenWidth = _textWidth(token, unit);
        if (tokenWidth > floor) floor = tokenWidth;
      }
    }
  }
  return (natural: natural + _cellInsetX, floor: floor + _cellInsetX);
}

/// 一列的"内容权重"：决定它在容器里分到多少宽度。
///
/// 为什么按内容算而不按列数均分：说明表里「参数名」列只有几个字、「说明」列有几十个字，
/// 均分会让短列空一大片、长列被压成一字一行。权重取整列最长的那个单元格，
/// 因为换行只由最长的那一格决定；表头也参与，避免「名称」这种超短表头把列压得太窄。
///
/// 单位是"字符数 × 一个字符的宽度估计"。中文按两格算、拉丁字母按一格算，
/// 这样 `promptText` 和「提示词正文」在视觉上占的宽度差不多，比例才准。
double _columnWeight(List<List<MdInline>> cells, TextStyle base) {
  final unit = _unitWidth(base);
  var longest = 0.0;
  for (final cell in cells) {
    final width = _cellWidth(cell, unit);
    if (width > longest) longest = width;
  }
  // 下限保底：空列 / 极短列也留得住眼睛，不至于被挤成一条竖线。
  // 取 2 个字符而不是 4 个：表头「数量」这种两字短列本来就该窄，
  // 保底一宽，按比例分配给它的空间反而会超过长文本列。
  return longest.clamp(unit * 2, double.infinity);
}

/// 两列的宽度分配：总和严格等于 [available]，两列永不横向滚动。
///
/// 三条规则按顺序命中：
/// 1. 两列都排得下（自然宽之和 ≤ 容器宽）：按自然宽等比放大铺满 —— 保持原有观感；
/// 2. 一列是短标签列（自然宽 ≤ 容器 45%）、另一列是长文本列：短列**直接拿自然宽**，
///    长列吸收剩余。这是"两个字不许拆成两行"的保证点 —— 按字符数比例分时，
///    短列只拿到自己那点份额，扣掉内边距后就装不下一个字；
/// 3. 两列都需要很多宽度：把缺口按"可压缩余量"（自然宽 − 最小宽）分摊，
///    谁都不会被压到自己最长不可断片段以下。
List<double> _twoColumnWidths({
  required List<double> natural,
  required List<double> floor,
  required double available,
}) {
  final total = natural[0] + natural[1];
  if (total <= 0) return [available / 2, available / 2];

  if (total <= available) {
    final first = available * natural[0] / total;
    return [first, available - first];
  }

  // 规则 2：谁是"短标签列"，谁就拿自己的自然宽。另一列必须还装得下自己的最小宽，
  // 否则短列也得让一让（极窄容器）。
  final cap = available * 0.45;
  for (var short = 0; short < 2; short++) {
    final long = 1 - short;
    if (natural[short] <= cap && available - natural[short] >= floor[long]) {
      return short == 0
          ? [natural[0], available - natural[0]]
          : [available - natural[1], natural[1]];
    }
  }

  // 规则 3（以及极窄容器的兜底）：按最小宽收，余量按可压缩比例发。
  final floorTotal = floor[0] + floor[1];
  if (floorTotal >= available) {
    final first = available * floor[0] / floorTotal;
    return [first, available - first];
  }
  final slackTotal = total - floorTotal;
  if (slackTotal <= 0) {
    final first = available * floor[0] / floorTotal;
    return [first, available - first];
  }
  final give = available - floorTotal;
  final first = floor[0] + give * (natural[0] - floor[0]) / slackTotal;
  return [first, available - first];
}

/// 按内容权重把 [available] 分给各列，单列不超过 45%，两列必须正好铺满、不滚动。
///
/// 规则（用户 2026-12-05 定的界面规范）：
/// - 三列及以上：动态列宽，按内容长度分配，不用平均分配、不用固定宽度；
/// - 任意单列不超过容器宽度的 45%，到顶后的余量二次分给其余列；
/// - 内容实在装不下时允许横向滚动，**不为了塞进容器而把列压得过窄**；
/// - 两列：总宽正好 100%，永不滚动；短标签列先拿自然宽（见 [_twoColumnWidths]）。
///
/// 返回值是同 Table 一致的 `widths`（绝对值）。
List<double> _tableColumnWidths({
  required List<List<List<MdInline>>> matrix,
  required List<MdColumnAlign> alignments,
  required double available,
  required TextStyle base,
}) {
  final columns = <List<List<MdInline>>>[];
  for (var c = 0; c < alignments.length; c++) {
    columns.add([
      for (final row in matrix)
        if (c < row.length) row[c] else const <MdInline>[],
    ]);
  }
  final weights = [for (final cells in columns) _columnWeight(cells, base)];

  // 两列：保留"总和严格等于容器宽度、永不横向滚动"，但分配方式见 [_twoColumnWidths]。
  if (columns.length <= 2) {
    if (columns.length == 1) return [available];
    final unit = _unitWidth(base);
    final metrics = [for (final cells in columns) _columnMetrics(cells, unit)];
    return _twoColumnWidths(
      natural: [for (final m in metrics) m.natural],
      floor: [for (final m in metrics) m.floor],
      available: available,
    );
  }

  // 两段式分配：
  //   第一段：按权重把整张表一次分完（这就是"动态列宽、不平均分配"）；
  //   第二段：把因 45% 封顶而多出来的余量，**按同样的权重比例**补回所有未封顶的列。
  // 关键：余量的分母用"未封顶列的权重之和"，而且只在**第一轮**取一次。
  // 每轮重算分母会让短列的相对占比被放大（只剩 4 : 4 时它俩平分余量，
  // 于是 2 字列被撑到 165px）——分母固定就不会出现这种灌胖。
  final cap = available * 0.45;
  final totalWeight = weights.fold<double>(0, (a, b) => a + b);
  final widths = List<double>.filled(columns.length, 0);
  final open = [for (var i = 0; i < columns.length; i++) i];

  // 第一段：按内容权重分。
  for (var i = 0; i < columns.length; i++) {
    widths[i] = totalWeight <= 0
        ? available / columns.length
        : available * weights[i] / totalWeight;
  }

  // 第二段：封顶，余量按同一套权重比例补给未封顶的列，直到没人再被封顶。
  while (true) {
    final over = <int>[
      for (final i in open)
        if (widths[i] > cap) i,
    ];
    if (over.isEmpty) break;
    var freed = 0.0;
    for (final i in over) {
      freed += widths[i] - cap;
      widths[i] = cap;
      open.remove(i);
    }
    final openWeight = open.fold<double>(0, (a, i) => a + weights[i]);
    if (open.isNotEmpty && openWeight > 0) {
      for (final i in open) {
        widths[i] += freed * weights[i] / openWeight;
      }
    }
  }

  // 挤压下限：长文本列在窄容器里不该被压成一字一行。
  // 触发后允许整表超宽、走横向滚动——宁可滚，也不把内容压扁。
  const minComfort = 72.0;
  var overflow = 0.0;
  for (var i = 0; i < widths.length; i++) {
    if (widths[i] < minComfort) {
      overflow += minComfort - widths[i];
      widths[i] = minComfort;
    }
  }
  if (overflow > 0) {
    // 从还有余量的宽列里扣回来，扣到 minComfort 为止；扣不够就让表横向溢出。
    for (var i = 0; i < widths.length && overflow > 0; i++) {
      if (widths[i] <= minComfort) continue;
      final give = (widths[i] - minComfort).clamp(0.0, overflow);
      widths[i] -= give;
      overflow -= give;
    }
  }
  return widths;
}

/// 表格：列宽按内容动态分配，单列封顶 45%，装不下才横向滚动。
///
/// 为什么不做"永远横向滚动"：ComfyUI 相关的回复里 3 列小表很常见，
/// 永远滚动会让它们右边空一大片、左边还要拖，反而难读。
class _MarkdownTable extends StatefulWidget {
  final List<MdColumnAlign> alignments;
  final List<List<MdInline>> header;
  final List<List<List<MdInline>>> rows;
  final ThemeData theme;
  final TextStyle base;
  final Widget Function(List<MdInline>, MdColumnAlign, TextStyle) cellBuilder;

  const _MarkdownTable({
    required this.alignments,
    required this.header,
    required this.rows,
    required this.theme,
    required this.base,
    required this.cellBuilder,
  });

  @override
  State<_MarkdownTable> createState() => _MarkdownTableState();
}

class _MarkdownTableState extends State<_MarkdownTable> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final twoColumns = widget.alignments.length <= 2;
    final matrix = <List<List<MdInline>>>[
      widget.header,
      for (final row in widget.rows) row,
    ];

    return Padding(
      padding: EdgeInsets.only(top: 6, bottom: twoColumns ? 6 : 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final widths = _tableColumnWidths(
            matrix: matrix,
            alignments: widget.alignments,
            available: constraints.maxWidth,
            base: widget.base,
          );
          final totalWidth = widths.fold<double>(0, (a, b) => a + b);

          // ⚠ 这里必须用 FlexColumnWidth 传"比例"，不能用 FixedColumnWidth。
          // 实测（`.tmp/dbg2_test.dart`）：Table 会把 FixedColumnWidth 的值当成
          // **相对权重**再按行宽重算一遍——传 29/29/541 进去，600 宽时渲染成 165/165/270。
          // 也就是 FixedColumnWidth 给的是比例而不是像素，想精确控制列宽只能走 Flex。
          // 所以 widths 返回的是像素，这里除掉总宽换成比例再交给 Flex。
          final weights = totalWidth <= 0
              ? [for (final _ in widths) 1.0]
              : [for (final w in widths) w / totalWidth];
          final table = Table(
            defaultVerticalAlignment: TableCellVerticalAlignment.top,
            border: TableBorder.symmetric(
              inside: BorderSide(
                color: theme.colorScheme.outlineVariant,
                width: 0.8,
              ),
              outside: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
            columnWidths: {
              for (var c = 0; c < weights.length; c++)
                c: FlexColumnWidth(weights[c]),
            },
            children: [
              TableRow(
                decoration: BoxDecoration(
                  // 表头行 = 分组/表头，走 fill 角色（不再叠 70% alpha）
                  color: AppSurfaces.fill(theme.colorScheme),
                ),
                children: [
                  for (var c = 0; c < widget.alignments.length; c++)
                    widget.cellBuilder(
                      widget.header[c],
                      widget.alignments[c],
                      widget.base.copyWith(fontWeight: FontWeight.w600),
                    ),
                ],
              ),
              for (final row in widget.rows)
                TableRow(
                  children: [
                    for (var c = 0; c < widget.alignments.length; c++)
                      widget.cellBuilder(
                        row[c],
                        widget.alignments[c],
                        widget.base,
                      ),
                  ],
                ),
            ],
          );

          final clipped = ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(width: totalWidth, child: table),
          );

          // 两列：总和正好铺满容器，不滚动（用户定的界面规范）。
          if (twoColumns || totalWidth <= constraints.maxWidth + 0.5) {
            return clipped;
          }

          // 压不下去才滚动，并给一条常驻滚动条 —— 让人看见右边还有内容。
          return Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            scrollbarOrientation: ScrollbarOrientation.bottom,
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              child: clipped,
            ),
          );
        },
      ),
    );
  }
}
