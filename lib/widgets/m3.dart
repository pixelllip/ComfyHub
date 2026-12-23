// MD3 的**共用小组件**：整屏页面的骨架、对话框外框、提示条、触控尺寸。
//
// 起因（2026-12-12 界面审计）：同一个"对话框"在各页各写一套 —— 有的限宽 420、
// 有的 560、有的 720；有的自带 `SingleChildScrollView`、有的不带，于是窄窗口里
// 内容把弹窗撑爆。同一个"提示条"也是各页复制一份：底色用
// `语义色.withValues(alpha: 0.08)` 叠出来，再配一条半透明描边 —— 那是
// `ui-conventions.md` §10 明令禁止的写法（叠出来的值在浅色里几乎看不出边界）。
//
// 这里只收两件事：
//   · **一份**骨架（[M3DetailScaffold]）：标题在 AppBar、内容单列限宽、底部操作栏固定；
//   · **一份**提示条（[M3Note]）：语义色容器 + 对应前景色，不叠透明度。
//
// 2026-12-12 补一条：对话框的三段（标题行 / 正文留白 / 操作行）也只收一份 ——
// [M3DialogTitleRow] / [M3DialogCloseButton] / [kM3DialogBodyPadding] /
// [M3DialogActionsBar]。自己拿 `Dialog` 拼内部的页面**不另起外壳**，只组装这三段。
//
// 视觉令牌仍然只从 `theme.dart` 取（[AppSurfaces] / [AppShapes] / [AppColors] /
// [AppMotion]），这里不另造颜色与圆角。

import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
import 'scroll_linked_title.dart' show useCollapsingPageTitle;

/// 触控目标的最小边长。
///
/// M3 的规定是 48；桌面端窗口大、鼠标精度高，40 已经够用，也不会把工具条撑高
/// 一整档。判据只看平台（与 `ui-conventions.md` §2 一致：形态由平台与宽度决定，
/// 不在这里另造一套阈值）。
double minTouchTarget({required bool touch}) => touch ? 48 : 40;

/// 整屏详情 / 编辑页的骨架。
///
/// 三件事一次给全，页面自己不写：
///   · 标题**始终在 AppBar**（电脑端与手机端同一套，不做大标题随滚动的动画）：
///     这类页面是从列表点进来的次级页，顶着一根返回键，回滚时才出现的标题只会
///     让人找不到"我在哪一页"；
///   · 正文**单列、限宽居中**：表单与阅读页不是画廊，宽窗口里把一行拉成一米长
///     只会让眼睛来回扫（与设置正文的 `kSettingsContentMaxWidth` 同一档）；
///   · 底部操作栏**固定**：保存 / 关闭这类动作不跟着内容滚走。
///
/// `bottomBar` 为空时整条不占高度（普通阅读页不需要"关闭"按钮）。
class M3DetailScaffold extends StatelessWidget {
  final String title;

  /// 是否显示返回键。次级页默认显示；作为一级导航的一页时传 false。
  final bool showBack;

  /// AppBar 右侧的动作（图标按钮 / 菜单）。
  final List<Widget> actions;

  /// 正文。**不要**再自己套一层 `Scaffold` 或第二个 `AppBar`。
  final Widget body;

  /// 固定在底部的操作栏（为空则不占高度）。
  final Widget? bottomBar;

  /// 正文的左右留白（窄屏 16、宽屏 24 由调用方决定；默认 16）。
  final double horizontalPadding;

  /// 正文最大宽度。默认与设置正文同一档。
  final double maxWidth;

  /// 正文是否自己滚动。
  ///
  /// 默认 true（普通详情页）。表格 / 画布这类"自己管滚动"的页面传 false：
  /// 此时 [body] 拿到的是 `Expanded` 的紧约束，不会被外面再包一层滚动。
  final bool scrollable;

  const M3DetailScaffold({
    super.key,
    required this.title,
    required this.body,
    this.showBack = true,
    this.actions = const [],
    this.bottomBar,
    this.horizontalPadding = 16,
    this.maxWidth = kM3ContentMaxWidth,
    this.scrollable = true,
  });

  /// 正文最大宽度：与设置正文（`SettingsScaffold` 的 `kSettingsContentMaxWidth`）
  /// 同一档，再宽按钮与字段之间就要来回找。
  static const double kM3ContentMaxWidth = 1680;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            12,
            horizontalPadding,
            24,
          ),
          child: body,
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: showBack ? const BackButton() : null,
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        actions: actions.isEmpty
            ? null
            : [...actions, const SizedBox(width: 4)],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: scrollable ? SingleChildScrollView(child: content) : content,
            ),
            if (bottomBar != null) _BottomBar(theme: theme, child: bottomBar!),
          ],
        ),
      ),
    );
  }
}

/// 固定底栏：**用角色底色分界，不画分隔线**（`ui-conventions.md` §10）。
class _BottomBar extends StatelessWidget {
  final ThemeData theme;
  final Widget child;

  const _BottomBar({required this.theme, required this.child});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppSurfaces.band(theme.colorScheme),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [child],
        ),
      ),
    );
  }
}

/// MD3 对话框的**标题行**：标题 + 可选副标题 + 右上角关闭键。
///
/// 标题与正文同处左右 24 像素：自定义过 `title:` 的 `Dialog` 与 [M3Dialog] 都走这一份，
/// 免得同一个 App 里两种对话框的字号与关闭键位置不一样。
class M3DialogTitleRow extends StatelessWidget {
  final String title;

  /// 标题下面的补充说明（可选，最多两行）。
  final String? subtitle;

  const M3DialogTitleRow({super.key, required this.title, this.subtitle});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        const M3DialogCloseButton(),
      ],
    );
  }
}

/// 对话框标题行里的关闭键（48 命中区，桌面与触屏同一档）。
class M3DialogCloseButton extends StatelessWidget {
  const M3DialogCloseButton({super.key});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: M3Dialog.closeLabel,
      onPressed: () => Navigator.of(context).maybePop(),
      icon: const Icon(Icons.close),
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    );
  }
}

/// 对话框正文区的左右与上下留白（与标题行的 24 对齐）。
const EdgeInsets kM3DialogBodyPadding = EdgeInsets.fromLTRB(24, 8, 24, 8);

/// 对话框标题行自己的留白：上 20 是标题与弹窗顶边的距离，右 12 把关闭键的
/// 48 命中区收回与正文右缘同一条线上。
const EdgeInsets kM3DialogTitlePadding = EdgeInsets.fromLTRB(24, 20, 12, 0);

/// 对话框 / 底部面板的操作行容器：**用角色底色分界，不画分隔线**（§10）。
class M3DialogActionsBar extends StatelessWidget {
  final Widget child;

  const M3DialogActionsBar({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppSurfaces.band(Theme.of(context).colorScheme),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [child],
        ),
      ),
    );
  }
}

/// MD3 的**对话框**：标题行 + 可滚正文 + 可选操作行。
///
/// 与 [M3DetailScaffold] 的区别只有"占不占整屏"：对话框用于"就地确认 / 小编辑"，
/// 整屏页用于"要读完 / 要慢慢填"。两边共用同一套尺寸规则：
///   · 宽 = 屏幕宽 − 两侧留白（窄屏 16、宽屏 32），上限 [maxWidth]；
///   · 高 = 屏幕可用高 − 上下留白，上限 [maxHeight]，**正文在这里面滚**；
///   · 三段走 `AlertDialog` 自己的 `title` / `content` / `actions`，不另起壳。
///
/// 以前各页自己写 `SizedBox(width: 420/560/720)`：手机 360 宽时整块被裁，
/// 而 `AlertDialog` 的自带留白又会让它再小一圈。这里把两件事都收掉。
class M3Dialog extends StatelessWidget {
  final String title;

  /// 标题下面的补充说明（可选，最多两行）。
  final String? subtitle;

  /// 正文。内部已是滚动区（[scrollable]），调用方不要自己再套。
  final Widget child;

  /// 底部操作行（按钮）。为空则不占高度。
  final List<Widget> actions;

  /// 正文是否可滚（图片预览这类自带手势的传 false）。
  final bool scrollable;

  final double maxWidth;
  final double maxHeight;

  const M3Dialog({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.actions = const [],
    this.scrollable = true,
    this.maxWidth = 640,
    this.maxHeight = 720,
  });

  /// 两侧留白：窄屏收窄，别把正文挤成一列窄条。
  static double marginFor(double screenWidth) => screenWidth < 600 ? 16 : 32;

  /// 标题栏里关闭键的可访问名称（全局唯一的一份文案）。
  static const String closeLabel = '关闭';

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final margin = marginFor(media.size.width);
    final size = Size(
      (media.size.width - margin * 2 - 24).clamp(240.0, maxWidth).toDouble(),
      (media.size.height - 48).clamp(200.0, maxHeight).toDouble(),
    );
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      contentPadding: EdgeInsets.zero,
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 12, 0),
      title: M3DialogTitleRow(title: title, subtitle: subtitle),
      content: SizedBox(
        width: size.width,
        height: size.height,
        child: scrollable
            ? SingleChildScrollView(
                padding: kM3DialogBodyPadding,
                child: child,
              )
            : child,
      ),
      actions: actions.isEmpty
          ? null
          : [
              ...actions,
              const SizedBox(width: 4),
            ],
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    );
  }
}

/// 提示条的语义档。
enum M3NoteKind {
  /// 顺带提示（中性）。
  info,

  /// 会写数据 / 有代价的事（警告）。
  warning,

  /// 失败与阻断（错误）。
  error,

  /// 跑通了（成功）。
  success,
}

/// **一张提示条**：图标 + 一段话，可选一个动作。
///
/// 底色只用 M3 的容器色（`*Container` 或 `fill`），**不叠透明度、不画半透明描边**：
/// 那样叠出来的值在浅色白卡上只差 2~5 个 tone，边界直接消失（§10）。
/// 以前 `AiNote` / `SubmitResultCard` / `AiPendingBanner` 三处各写了一套，
/// 现在只有这一份；三处改成调它。
class M3Note extends StatelessWidget {
  final String text;
  final M3NoteKind kind;

  /// 右侧动作（例如「去处理」）。为空则整行只剩文字。
  final Widget? action;

  /// 是否允许最多三行后省略（默认 true）。**必须用户自己处理的清单**传 false。
  final bool clampLines;

  const M3Note({
    super.key,
    required this.text,
    this.kind = M3NoteKind.info,
    this.action,
    this.clampLines = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = AppColors.ofTheme(theme);
    // 每一档只取两个值：底色与前景色。**不在这两个值上再做 alpha 运算。**
    final (background, foreground) = switch (kind) {
      M3NoteKind.info => (AppSurfaces.fill(scheme), scheme.onSurface),
      // 警告 / 成功两档的容器色由固定种子派生（`AppColors.from`），它们与
      // `scheme` 的 `primaryContainer` 是同一种构造：容器档底 + `onPrimaryContainer`
      // 前景。这里用 scheme 的前景色而不是 `AppColors` 自带的 on* 字段 ——
      // 那两组的对比度关系与 M3 容器 / 前景配对一致，且随明暗自动切换。
      M3NoteKind.warning => (colors.warningContainer, scheme.onPrimaryContainer),
      M3NoteKind.error => (scheme.errorContainer, scheme.onErrorContainer),
      M3NoteKind.success => (colors.successContainer, scheme.onPrimaryContainer),
    };
    return Material(
      color: background,
      borderRadius: AppShapes.of(context).mediumRadius,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(_icon, size: 18, color: foreground),
            const SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  text,
                  maxLines: clampLines ? 3 : null,
                  overflow: clampLines ? TextOverflow.ellipsis : null,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: foreground,
                  ),
                ),
              ),
            ),
            if (action != null) ...[const SizedBox(width: 4), action!],
          ],
        ),
      ),
    );
  }

  IconData get _icon => switch (kind) {
    M3NoteKind.info => Icons.info_outline,
    M3NoteKind.warning => Icons.warning_amber_outlined,
    M3NoteKind.error => Icons.error_outline,
    M3NoteKind.success => Icons.check_circle_outline,
  };
}

/// 工具条 / 列表行的**图标动作按钮**：统一 [minTouchTarget] 的命中区。
///
/// 以前各页写 `constraints: BoxConstraints(minWidth: 28, minHeight: 28)` 配 16 px 图标，
/// 触屏上几乎点不中，桌面鼠标也要反复对。尺寸只有一个真源，页面不再各写各的。
///
/// 紧凑档（[compact]）给**卡片标题行**用：命中区收到图标外面一小圈，高度正好等于
/// 标题行那一格，图标右缘与正文右缘落在同一条线上（见 [compactInset]）。

/// 侧栏卡片的**标题行**（2026-12-12）：文字 + 可选小字 + 右侧动作，**高度恒定**。
///
/// 同一个侧栏里几张卡挨着排，标题行如果一张一个高度（有的有按钮、有的没有；
/// 有的按钮 40、有的转圈 12），每张卡的第一行就落在不同高度上，下面那几张卡的
/// 刷新按钮也跟着错位（用户报的"顶部没有按钮的卡要对齐，最下面状态的刷新按钮
/// 位置不对"）。这里把标题行收成一份骨架：[M3IconAction] 的紧凑档正好是
/// `iconSize + 10`，与这一格同高，所以按钮不会把行撑高，转圈占的是同一格。
///
/// 只放**一个**右侧动作：标题行是卡片的脸面，塞两个以上就该用菜单。
class M3TitleRow extends StatelessWidget {
  /// 标题行的高度，也是右侧动作那一格的边长。
  static const double height = 34;

  /// 标题行的字号档：[M3TitleRowSize.headline] 用于卡片自己的标题（`labelLarge`），
  /// [M3TitleRowSize.detail] 用于"卡里还有一层标题"（`labelMedium`，例如资源卡）。
  final M3TitleRowSize size;

  final String title;

  /// 标题后面的小字（计数 / 摘要），最多一行，放不下用省略号。
  final String? detail;

  /// 右侧动作（[M3IconAction] 的紧凑档）。为空时右侧留白，但行高不变。
  final Widget? trailing;

  /// 标题左侧的窄动作（例如侧栏卡片的拖动把手）。不影响行高与右侧对齐。
  final Widget? leading;

  /// 标题行下面与正文之间的距离，算在高度里（不另加 `SizedBox`）。
  static const double gap = 6;

  const M3TitleRow({
    super.key,
    required this.title,
    this.size = M3TitleRowSize.headline,
    this.detail,
    this.trailing,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textStyle = size == M3TitleRowSize.headline
        ? theme.textTheme.labelLarge
        : theme.textTheme.labelMedium;
    final detailStyle = theme.textTheme.labelSmall?.copyWith(
      color: scheme.outline,
    );
    return SizedBox(
      height: height,
      child: Padding(
        // 上下留出 [gap] 给标题与正文之间呼吸；**左右不留** —— 卡片自己的内边距
        // 已经给过，标题文字、正文、右侧按钮才会落在同一条竖线上。
        // 右侧按钮比图标多出来的那一圈由 [M3IconAction] 的紧凑档抵掉。
        padding: const EdgeInsets.only(bottom: gap),
        child: Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 2)],
            // 标题与小字都按**内容宽度**排，不许吃掉弹性空间 —— 否则它们会从
            // [Spacer] 那里分走一份，右侧动作就贴不到卡片右缘（2026-12-12：
            // `detail` 有多宽，按钮就比别的卡往左缩多少，实测缩了 10.4）。
            // 放不下时由 [Spacer] 归零、`Text` 自己省略。
            Flexible(
              flex: 0,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle,
              ),
            ),
            if (detail != null && detail!.isNotEmpty) ...[
              const SizedBox(width: 4),
              Flexible(
                flex: 0,
                child: Text(
                  detail!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: detailStyle,
                ),
              ),
            ],
            const Spacer(),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// [M3TitleRow] 的字号档：卡片标题 / 卡内小标题。
enum M3TitleRowSize { headline, detail }

/// 侧栏 / 面板**卡片的外框**（2026-12-12）：底色与描边走主题里的卡片角色。
///
/// 以前各页各写一套 `Card` / `Container`：有的固定 `surfaceContainerHigh`（浅色下
/// 每张卡比页面还深），有的自带留白、有的不带，于是同一栏里卡片的内边距都对不上。
/// 这里只收"外壳"（底色、圆角、内边距），内容由调用方给。
class M3PanelCard extends StatelessWidget {
  /// 卡片标题行（通常是 [M3TitleRow]）。为空时整张卡只有内容。
  final Widget? header;

  final List<Widget> children;

  /// 内边距。默认四周 16：侧栏卡片与设置页卡片同一档。
  final EdgeInsetsGeometry padding;

  const M3PanelCard({
    super.key,
    this.header,
    required this.children,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 14),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: AppSurfaces.raisedBox(
        theme,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ?header,
            ...children,
          ],
        ),
      ),
    );
  }
}
class M3IconAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 是否危险动作（删除类）：危险动作的前景色走 `error`。
  final bool danger;

  /// 图标本身的尺寸（命中区不跟着缩）。
  final double iconSize;

  /// 卡片标题行里的小号按钮（2026-12-12）：命中区收到比 [iconSize] 稍大一点的
  /// 一圈，不再吃满 [minTouchTarget]。侧栏卡片的标题行只有一张卡那么高，
  /// 40 的按钮贴在标题右边会把标题挤得比别处矮一截。
  ///
  /// 只给**标题行 / 行内**用：工具条与列表行的动作仍然走默认尺寸。
  final bool compact;

  /// 紧凑档那一圈留白的宽度（[iconSize] + 10 再减掉图标本身）。
  ///
  /// 卡片标题行里的动作默认贴右：图标右缘与正文右缘同一条线，IconButton 自带的
  /// 8 个水平留白由 [M3IconAction] 自己抵掉（见 [build]）。
  static const double compactInset = 5;

  const M3IconAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.danger = false,
    this.iconSize = 20,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final touch = useCollapsingPageTitle;
    final size = compact
        ? iconSize + 10
        : minTouchTarget(touch: touch);
    return SizedBox(
      width: size,
      height: size,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: iconSize),
        // 紧凑档：命中区就是这一格（[iconSize] + 10），图标居中；不再套
        // `VisualDensity.compact` —— 它会让按钮在窄父级里按 40 的默认下限重排，
        // 结果比同排的按钮少缩 10，右缘对不齐（2026-12-12 侧栏按钮错位）。
        visualDensity: compact ? VisualDensity.standard : VisualDensity.standard,
        constraints: BoxConstraints.tightFor(width: size, height: size),
        padding: EdgeInsets.zero,
        // 紧凑档是行内的小按钮：图标右缘与正文右缘对齐（见 compactInset）。
        style: compact
            ? IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap)
            : null,
        color: danger ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }
}
