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

/// MD3 的**对话框外框**：标题行 + 可滚正文 + 可选操作行。
///
/// 与 [M3DetailScaffold] 的区别只有"占不占整屏"：对话框用于"就地确认 / 小编辑"，
/// 整屏页用于"要读完 / 要慢慢填"。两边共用同一套尺寸规则：
///   · 宽 = 屏幕宽 − 两侧留白（窄屏 16、宽屏 32），上限 [maxWidth]；
///   · 高 = 屏幕可用高 − 上下留白，上限 [maxHeight]，**正文在这里面滚**。
///
/// 以前各页自己写 `SizedBox(width: 420/560/720)`：手机 360 宽时整块被裁，
/// 而 `AlertDialog` 的自带留白又会让它再小一圈。这里把两件事都收掉。
class M3DialogFrame extends StatelessWidget {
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

  const M3DialogFrame({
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
    final theme = Theme.of(context);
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
      title: Row(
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
          IconButton(
            tooltip: closeLabel,
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: SizedBox(
        width: size.width,
        height: size.height,
        child: scrollable
            ? SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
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
class M3IconAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 是否危险动作（删除类）：危险动作的前景色走 `error`。
  final bool danger;

  /// 图标本身的尺寸（命中区不跟着缩）。
  final double iconSize;

  const M3IconAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.danger = false,
    this.iconSize = 20,
  });

  @override
  Widget build(BuildContext context) {
    final touch = useCollapsingPageTitle;
    final size = minTouchTarget(touch: touch);
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: iconSize),
      visualDensity: VisualDensity.standard,
      constraints: BoxConstraints(minWidth: size, minHeight: size),
      color: danger ? Theme.of(context).colorScheme.error : null,
    );
  }
}
