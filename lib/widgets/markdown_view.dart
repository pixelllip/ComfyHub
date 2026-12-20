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
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/theme.dart';
import '../state/nsfw_store.dart';
import 'markdown.dart';
import 'pressable.dart';
import 'zoomable_image_view.dart';

/// Markdown 图片经过地址解析后的可加载信息。
///
/// 解析器只认 `![说明](地址)`；地址能不能进 `Image.network`、要不要带配对令牌、
/// 哪条属于成人内容，都由调用方交给 [MarkdownImageResolver] 决定。
/// 这样模型写出来的 `media:12` 不会绕过现有的媒体接口和打码规则，
/// 外链也不会误带本机的配对令牌。
class MarkdownImageSource {
  const MarkdownImageSource({
    required this.url,
    this.fullUrl,
    this.headers = const {},
    this.nsfw = false,
    this.revealKey,
    this.nsfwCheck,
  });

  /// 气泡里预览用的地址（画廊缩略图优先，避免把大图全部解码进列表）。
  final String url;

  /// 点开大图时用的地址；为空时继续用 [url]。
  final String? fullUrl;

  /// 加载预览 / 大图时要带的请求头。只应给自有后端，不能带给任意外链。
  final Map<String, String> headers;

  /// 这一条是不是成人内容；是否显示模糊还由 [NsfwStore] 的开关决定。
  final bool nsfw;

  /// 与画廊共用的“已查看”身份，例如 `media:12`。
  final String? revealKey;

  /// 当 [nsfw] 还不够确定时，异步确认这一条是不是成人内容。
  ///
  /// 有它且 [nsfw] 为 false 时，先占位、确认完再加载图片，避免旧产物先露出
  /// 一帧未打码的图。确认失败按需要打码处理（宁可保守，不泄露）。
  final Future<bool> Function()? nsfwCheck;
}

typedef MarkdownImageResolver = MarkdownImageSource? Function(MdImage image);

/// 用户点了 Markdown 里的图片。为空时打开内置大图预览。
typedef MarkdownImageTap = void Function(
  MdImage image,
  MarkdownImageSource source,
);

/// 渲染一段 Markdown。文本为空时返回空盒子（调用方自己决定占位）。
class MarkdownText extends StatelessWidget {
  const MarkdownText(
    this.source, {
    super.key,
    this.style,
    this.onLinkTap,
    this.selectable = true,
    this.imageResolver,
    this.onImageTap,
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

  /// 把 `![说明](地址)` 解析成可加载的图片；为空时只接受 http(s) 外链。
  final MarkdownImageResolver? imageResolver;

  /// 图片点击回调；为空时用应用内大图预览打开。
  final MarkdownImageTap? onImageTap;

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
        return _richContent(context, theme, base, spans);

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
          child: _richContent(context, theme, heading, spans),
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
              Expanded(child: _richContent(context, theme, base, spans)),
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
    final crossAxisAlignment = switch (align) {
      MdColumnAlign.center => CrossAxisAlignment.center,
      MdColumnAlign.right => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.start,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: _richContent(
        context,
        theme,
        style,
        spans,
        compactImages: true,
        crossAxisAlignment: crossAxisAlignment,
        textAlign: switch (align) {
          MdColumnAlign.center => TextAlign.center,
          MdColumnAlign.right => TextAlign.right,
          _ => TextAlign.left,
        },
      ),
    );
  }

  /// 一段行内内容。纯文本走原来的单个 `Text.rich`；带图片时按原顺序拆成
  /// 文字段和图片组（同一组图片并排），这样图片能按容器宽度自适应，不会被
  /// `TextSpan` 当成一张固定大小的字符图，也不会撑破表格单元格。
  Widget _richContent(
    BuildContext context,
    ThemeData theme,
    TextStyle base,
    List<MdInline> spans, {
    bool compactImages = false,
    CrossAxisAlignment crossAxisAlignment = CrossAxisAlignment.start,
    TextAlign? textAlign,
  }) {
    if (!spans.any((span) => span.image != null)) {
      return Text.rich(
        TextSpan(children: _spans(context, theme, base, spans)),
        style: base,
        textAlign: textAlign,
      );
    }

    final children = <Widget>[];
    var text = <MdInline>[];
    final images = <Widget>[];

    void flushText() {
      if (text.isEmpty) return;
      final hasVisibleText = text.any((span) => span.text.trim().isNotEmpty);
      if (hasVisibleText) {
        children.add(
          Text.rich(
            TextSpan(children: _spans(context, theme, base, text)),
            style: base,
            textAlign: textAlign,
          ),
        );
      }
      text = <MdInline>[];
    }

    void flushImages() {
      if (images.isEmpty) return;
      children.add(
        Wrap(
          spacing: compactImages ? 4 : 8,
          runSpacing: compactImages ? 4 : 8,
          alignment: switch (crossAxisAlignment) {
            CrossAxisAlignment.center => WrapAlignment.center,
            CrossAxisAlignment.end => WrapAlignment.end,
            _ => WrapAlignment.start,
          },
          crossAxisAlignment: WrapCrossAlignment.start,
          // 必须把当前这一组复制出来：images 是循环继续复用的缓冲表，
          // 直接传引用会在 flushImages 清空后把刚建好的 Wrap 变成空列表。
          children: List<Widget>.of(images),
        ),
      );
      images.clear();
    }

    for (final span in spans) {
      final image = span.image;
      if (image == null) {
        if (images.isNotEmpty) flushImages();
        text.add(span);
        continue;
      }
      flushText();
      final source = _resolveImage(image);
      if (source == null) {
        // 不认识的地址不能凭空消失：把原始 Markdown 原样留给用户。
        flushImages();
        final title = image.title == null ? '' : ' "${image.title}"';
        text.add(MdInline('![${image.alt}](${image.source}$title)'));
        continue;
      }
      images.add(
        _MarkdownImage(
          media: image,
          source: source,
          compact: compactImages,
          onTap: onImageTap,
        ),
      );
    }
    flushText();
    flushImages();

    return Column(
      crossAxisAlignment: crossAxisAlignment,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  MarkdownImageSource? _resolveImage(MdImage image) {
    final resolver = imageResolver;
    if (resolver != null) return resolver(image);
    final uri = Uri.tryParse(image.source);
    if (uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty) {
      return MarkdownImageSource(url: image.source);
    }
    return null;
  }

  List<InlineSpan> _spans(
    BuildContext context,
    ThemeData theme,
    TextStyle base,
    List<MdInline> spans,
  ) {
    return [
      for (final s in spans)
        if (s.image != null)
          const TextSpan(text: '')
        else
          TextSpan(
            text: s.text,
            style: _style(theme, base, s),
            recognizer: s.link == null
                ? null
                : (TapGestureRecognizer()
                    ..onTap = () => _open(context, s.link!)),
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

/// 气泡正文里一张图片的最大显示尺寸。比图片原始尺寸只收不放，避免小图被拉糊。
const double _chatImageMaxWidth = 520;
const double _chatImageMaxHeight = 360;

/// 表格单元格里的图片尺寸。列宽估算（[_cellWidth] / [_columnMetrics]）
/// 也按这两个常量算，改显示上限时必须一起改，否则列宽又会挤成一条线。
const double _tableImagePreferredWidth = 160;
const double _tableImageFloorWidth = 96;
const double _tableImageMaxHeight = 140;

/// Markdown 里的一张图片：预览、加载失败兜底、点开大图和 NSFW 打码。
class _MarkdownImage extends StatefulWidget {
  const _MarkdownImage({
    required this.media,
    required this.source,
    required this.compact,
    this.onTap,
  });

  final MdImage media;
  final MarkdownImageSource source;
  final bool compact;
  final MarkdownImageTap? onTap;

  @override
  State<_MarkdownImage> createState() => _MarkdownImageState();
}

class _MarkdownImageState extends State<_MarkdownImage> {
  bool? _nsfwFromCheck;
  bool _checkingNsfw = false;

  @override
  void initState() {
    super.initState();
    _syncNsfwCheck();
  }

  @override
  void didUpdateWidget(covariant _MarkdownImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldSource = oldWidget.source;
    final source = widget.source;
    if (oldSource.url != source.url ||
        oldSource.nsfw != source.nsfw ||
        oldSource.nsfwCheck != source.nsfwCheck) {
      _syncNsfwCheck();
    }
  }

  /// 旧产物不在当前消息的 `nsfwMediaIds` 里时，先问后端再决定打不打码。
  ///
  /// 确认完之前只显示占位图，不能先露出未打码的图片再补模糊。
  void _syncNsfwCheck() {
    final source = widget.source;
    if (source.nsfw || source.nsfwCheck == null) {
      _nsfwFromCheck = null;
      _checkingNsfw = false;
      return;
    }
    final check = source.nsfwCheck!;
    _nsfwFromCheck = null;
    _checkingNsfw = true;
    check().then(
      (value) {
        if (!mounted || widget.source.url != source.url) return;
        setState(() {
          _checkingNsfw = false;
          _nsfwFromCheck = value;
        });
      },
      onError: (Object _, StackTrace _) {
        if (!mounted || widget.source.url != source.url) return;
        // 后端没给出结论时按需要打码处理：宁可让用户点开看，也不先泄露。
        setState(() {
          _checkingNsfw = false;
          _nsfwFromCheck = true;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final media = widget.media;
    final source = widget.source;
    final compact = widget.compact;
    final borderRadius = BorderRadius.circular(compact ? 6 : 10);
    final nsfwStore = context.watch<NsfwStore?>();
    final nsfw = source.nsfw || _nsfwFromCheck == true;
    final blurred = nsfw && (nsfwStore?.shouldBlur(source.revealKey) ?? false);

    return LayoutBuilder(
      builder: (context, constraints) {
        final preferredWidth = compact
            ? _tableImagePreferredWidth
            : _chatImageMaxWidth;
        final maxWidth = constraints.hasBoundedWidth
            ? math.min(preferredWidth, constraints.maxWidth)
            : preferredWidth;
        final maxHeight = compact ? _tableImageMaxHeight : _chatImageMaxHeight;
        final pixelRatio = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.0;
        // 缩略图本身通常不超过 512px；外链原图可能很大，按显示宽度解码，
        // 防止聊天里一张 4K 图直接吃掉几十 MB 的位图内存。
        final decodeWidth = (maxWidth * pixelRatio).round().clamp(64, 1600);

        Widget image = _checkingNsfw
            ? SizedBox(
                width: maxWidth,
                height: compact ? 84 : 140,
                child: Center(
                  child: Icon(
                    Icons.image_outlined,
                    size: compact ? 24 : 32,
                    color: theme.colorScheme.outline,
                  ),
                ),
              )
            : Image.network(
                source.url,
                headers: source.headers.isEmpty ? null : source.headers,
                cacheWidth: decodeWidth,
                fit: BoxFit.contain,
                loadingBuilder: (context, child, progress) {
                  if (progress == null) return child;
                  return SizedBox(
                    width: maxWidth,
                    height: compact ? 84 : 140,
                    child: Center(
                      child: Icon(
                        Icons.image_outlined,
                        size: compact ? 24 : 32,
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  );
                },
                errorBuilder: (context, error, stackTrace) =>
                    _MarkdownImageUnavailable(media: media, compact: compact),
              );

        if (blurred) {
          final sigma = compact ? 12.0 : 18.0;
          image = Stack(
            children: [
              ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                child: image,
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.28),
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.visibility_off_outlined,
                            size: compact ? 18 : 26,
                            color: Colors.white.withValues(alpha: 0.92),
                          ),
                          if (!compact) ...[
                            const SizedBox(height: 4),
                            Text(
                              '已模糊 · 点击查看',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.92),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                shadows: const [
                                  Shadow(blurRadius: 3, color: Colors.black87),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        final card = Container(
          constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
          decoration: BoxDecoration(
            color: AppSurfaces.fill(theme.colorScheme),
            borderRadius: borderRadius,
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: image,
        );
        final alt = media.alt.trim();
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MouseRegion(
              cursor: _checkingNsfw
                  ? MouseCursor.defer
                  : SystemMouseCursors.click,
              child: AppPressable(
                foreground: true,
                borderRadius: borderRadius,
                onTap: _checkingNsfw ? null : () => _open(context),
                child: card,
              ),
            ),
            if (alt.isNotEmpty)
              Padding(
                padding: EdgeInsets.fromLTRB(2, compact ? 3 : 6, 2, 0),
                child: Text(
                  alt,
                  maxLines: compact ? 2 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _open(BuildContext context) async {
    final source = widget.source;
    if (source.nsfw || _nsfwFromCheck == true) {
      context.read<NsfwStore?>()?.reveal(source.revealKey);
    }
    final handler = widget.onTap;
    if (handler != null) {
      handler(widget.media, source);
      return;
    }
    await showImagePreview(
      context,
      url: source.fullUrl ?? source.url,
      headers: source.headers,
    );
  }
}

/// 图片加载失败时**保留说明文字**，不能把整张图连同它代表的内容一起吞掉。
class _MarkdownImageUnavailable extends StatelessWidget {
  const _MarkdownImageUnavailable({required this.media, required this.compact});

  final MdImage media;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final alt = media.alt.trim();
    return Container(
      constraints: BoxConstraints(minWidth: compact ? 96 : 200),
      padding: EdgeInsets.all(compact ? 8 : 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.image_not_supported_outlined,
            size: compact ? 16 : 20,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              alt.isEmpty ? '图片加载失败' : '$alt（图片加载失败）',
              maxLines: compact ? 3 : 4,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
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
    // 图片的说明文字会显示在下方，但决定这一列自然宽的主要是图片本身：
    // 按 [_tableImagePreferredWidth] 给一列足够位置，不能只量 `![说明]` 那几个字。
    width += span.image != null
        ? _tableImagePreferredWidth
        : _textWidth(span.text, unit);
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
      if (span.image != null) {
        if (_tableImageFloorWidth > floor) floor = _tableImageFloorWidth;
        continue;
      }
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
  // 带图片的列要给够一个缩略图的宽度，不然别的长文本列一多，
  // 图片列按权重只能分到几十像素，图会缩成看不清的小块。
  final minimums = <double>[
    for (final cells in columns)
      cells.any((cell) => cell.any((span) => span.image != null))
          ? _tableImagePreferredWidth + _cellInsetX
          : 72.0,
  ];
  var overflow = 0.0;
  for (var i = 0; i < widths.length; i++) {
    final minComfort = minimums[i];
    if (widths[i] < minComfort) {
      overflow += minComfort - widths[i];
      widths[i] = minComfort;
    }
  }
  if (overflow > 0) {
    // 从还有余量的宽列里扣回来，扣到各自的 minComfort 为止；扣不够就让表横向溢出。
    for (var i = 0; i < widths.length && overflow > 0; i++) {
      final minComfort = minimums[i];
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
