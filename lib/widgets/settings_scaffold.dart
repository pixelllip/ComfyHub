import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
import 'scroll_linked_title.dart';

/// **设置正文的宽度上限**（逻辑像素）。
///
/// 2026-11-09 起设置**正文内部不再分栏**：多列时高度差 2–4 倍的块并排，底边永远
/// 参差（就算按估算高度切得再准也一样），而设置是"读 + 改"的表单，不是画廊。
/// 2026-11-14 起桌面端多出来的横向空间交给**左侧分类栏**（[SettingsDesktopShell]），
/// 正文仍是单列；不在正文里再放第二列设置。
///
/// 超宽屏的规则是"**停在 1680、居中**"，不是继续铺满：
///   · 1495 逻辑宽时正文即为全宽（1375），与此前一致；
///   · 1920 时 1680，两侧各 76；再宽（2560 / 3440）也只到 1680，多出来的留白。
/// 理由：设置行的可读宽度由"标签 ↔ 右端控件"的距离决定，超过 ~1700 就开始
/// 来回找；而"再宽一列"正是这次要消掉的高度参差。**别再往上抬**，也别在
/// 超宽屏加第二列设置 —— 那两件事都会把问题带回来。
const double kSettingsContentMaxWidth = 1680;

/// 标记"这一棵子树位于桌面设置的右侧分栏里"。
///
/// 只用来回答一个问题：这是不是**右侧分栏的根页面**。
///   * 根页面不显示返回箭头（返回键会弹掉整个设置，不是"退回分类栏"）；
///   * 由它 `push` 出来的次级页仍然显示返回键，且只退回到根页面。
///
/// 判断必须同时看两件事：作用域在不在（[SettingsDesktopShell] 里才有）与
/// 当前路由是不是这一层 `Navigator` 的第一条。单独看 `showBack` 不够 ——
/// 那些页面在手机上、在搜索页里打开时仍然要返回键。
class SettingsPaneScope extends InheritedWidget {
  const SettingsPaneScope({super.key, required super.child});

  /// 当前页面是不是右侧分栏的根页面。
  static bool isRootOfPane(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<SettingsPaneScope>();
    if (scope == null) return false;
    final route = ModalRoute.of(context);
    return route == null || route.isFirst;
  }

  @override
  bool updateShouldNotify(covariant SettingsPaneScope oldWidget) => false;
}

/// 设置类页面的统一骨架：顶栏 + 可滚动内容。
///
/// 2026-11-05 起设置首页只放"入口"，具体配置都进了子页 —— 子页与首页共用
/// 这一套骨架，标题层级、左右留白、分列规则才不会各写各的。
///
/// **正文单列**（2026-11-09）：块（[SettingsSection]）从上到下依次排，块内是
/// 标题 + 一张卡。不再用 `AdaptiveColumns` 分栏 —— 见 [kSettingsContentMaxWidth]。
class SettingsScaffold extends StatefulWidget {
  final String title;
  final List<SettingsSection> sections;

  /// 子页顶栏默认带返回箭头；首页传 `false`（它在 `HomeShell` 的内容区里）。
  final bool showBack;

  /// 设置页顶部的搜索入口（首页用）。它属于正文，跟着内容一起滚动。
  final Widget? header;

  /// 打开时定位到哪一块（设置搜索结果跳转用）。null = 从页首开始。
  final String? initialSectionId;

  const SettingsScaffold({
    super.key,
    required this.title,
    required this.sections,
    this.showBack = true,
    this.header,
    this.initialSectionId,
  });

  @override
  State<SettingsScaffold> createState() => _SettingsScaffoldState();
}

/// 手机端大标题块的高度：原页头是「上 8 + 34 号字（约 39）+ 下 20」≈ 68。
/// 滚动时按 [ScrollTitleProgress] **收掉高度**，下面的内容才会顶上来
/// （AGENTS §6.3：标题滚走之后页首不许永远空一条）。
const double _pageTitleHeight = 68;

/// 大标题左边距：正文左右各 16，块内标题再缩进 4，所以是 20。
const double _pageTitleLeft = 20;

class _SettingsScaffoldState extends State<SettingsScaffold> {
  /// 大标题 → 顶栏标题的联动进度（见 [ScrollTitleProgress]）。
  final _progress = ScrollTitleProgress();

  /// 每块一个稳定 key：设置搜索跳转靠它定位到具体区块。
  final Map<String, GlobalKey> _sectionKeys = {};

  GlobalKey _keyFor(String id) =>
      _sectionKeys.putIfAbsent(id, () => GlobalKey(debugLabel: id));

  @override
  void initState() {
    super.initState();
    _scrollToInitial();
  }

  @override
  void didUpdateWidget(covariant SettingsScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSectionId != widget.initialSectionId) {
      _scrollToInitial();
    }
  }

  /// 首帧之后把目标区块滚进可视区。
  ///
  /// 有些子页要等数据读回来才建出目标区块，所以多等几帧而不是只试一次。
  Future<void> _scrollToInitial() async {
    final id = widget.initialSectionId;
    if (id == null) return;
    for (var attempt = 0; attempt < 20; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!mounted) return;
      final target = _sectionKeys[id]?.currentContext;
      if (target == null || !target.mounted) continue;
      await Scrollable.ensureVisible(
        target,
        alignment: 0.04,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
      return;
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  /// 区块之间统一留 24 的间距；有 id 的块包一层 key，供搜索跳转定位。
  List<Widget> _sectionsWithGaps() {
    final children = <Widget>[];
    for (var i = 0; i < widget.sections.length; i++) {
      if (i > 0) children.add(const SizedBox(height: _sectionGap));
      final section = widget.sections[i];
      final id = section.id;
      children.add(
        id == null ? section : KeyedSubtree(key: _keyFor(id), child: section),
      );
    }
    return children;
  }

  @override
  Widget build(BuildContext context) {
    final phone = useCollapsingPageTitle;
    return LayoutBuilder(
      builder: (context, constraints) {
        // 首页没有返回键，标题就当成"内容区的页头"：把它挪到正文那一列的左边缘，
        // 免得宽窗口下标题贴在最左边、正文却居中，中间空出一大截。
        // 有返回键的子页保持"返回键 + 标题"贴左（那是系统级的页头，不跟着正文走）。
        // 右侧分栏的根页面同理：它的返回箭头会被隐藏，标题要和正文对齐。
        final paneRoot = SettingsPaneScope.isRootOfPane(context);
        final indent = (phone || (widget.showBack && !paneRoot))
            ? 0.0
            : math.max(
                0.0,
                (constraints.maxWidth - kSettingsContentMaxWidth - 32) / 2,
              );
        return Scaffold(
          appBar: SettingsAppBar(
            title: widget.title,
            showBack: widget.showBack,
            progress: _progress,
            titleIndent: indent,
          ),
          body: SafeArea(
            top: false,
            child: Column(
              children: [
                // 手机端：大标题属于正文，随滚动**上移 + 淡出、高度收掉**，
                // 同一个标题在 AppBar 里按同一个进度淡入（AGENTS §6.3）；
                // 电脑端：标题始终在 AppBar 上，正文里不再重复一个大标题。
                if (phone)
                  CollapsingPageTitle(
                    title: widget.title,
                    progress: _progress,
                    height: _pageTitleHeight,
                    leftPadding: _pageTitleLeft,
                  ),
                Expanded(
                  child: ScrollTitleListener(
                    progress: _progress,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: kSettingsContentMaxWidth,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (widget.header != null) ...[
                                widget.header!,
                                const SizedBox(height: _sectionGap),
                              ],
                              ..._sectionsWithGaps(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 设置家族的**统一顶栏**（首页 / 子页 / 桌面分栏的根页面 / 两个自定义正文的页面共用）。
///
/// * 返回键**始终在 AppBar 里**，带外圈、40×40 的圆形 `BackButton`
///   （返回按钮位于 AppBar）；右侧分栏的根页面没有上一页，不显示返回键；
/// * 电脑端标题**始终在 AppBar 里**；
/// * 手机端这条 AppBar 是透明的，标题按 [progress] 淡入 —— 大标题在正文里
///   滚走之后，这里才出现同一个名字（AGENTS §6.3）。
class SettingsAppBar extends StatelessWidget implements PreferredSizeWidget {
  final String title;
  final bool showBack;

  /// 自定义返回动作（默认 `Navigator.maybePop`）。
  final VoidCallback? onBack;

  final List<Widget> actions;

  /// 大标题 → 顶栏标题的联动进度（手机端用；电脑端忽略）。
  final ScrollTitleProgress progress;

  /// 标题额外向右缩进（逻辑像素）。
  ///
  /// 只给"没有返回键的首页 / 右侧分栏根页面"用：宽窗口下正文是居中的一列，
  /// 标题若仍贴在左边就会和正文差出一大截。子页保持 0 —— 返回键与标题是
  /// 一个整体，不跟着正文的列走。
  final double titleIndent;

  const SettingsAppBar({
    super.key,
    required this.title,
    required this.progress,
    this.showBack = true,
    this.onBack,
    this.actions = const [],
    this.titleIndent = 0,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final phone = useCollapsingPageTitle;
    // 右侧分栏的根页面没有返回箭头：它上面没有"上一页"可退。
    // 传入 `onBack` 的页面例外 —— 那是页内虚拟返回（Provider 详情退回列表）。
    final paneRoot = SettingsPaneScope.isRootOfPane(context);
    final showLeading = onBack != null || (showBack && !paneRoot);
    return AppBar(
      backgroundColor: phone ? Colors.transparent : null,
      surfaceTintColor: phone ? Colors.transparent : null,
      elevation: phone ? 0 : null,
      scrolledUnderElevation: phone ? 0 : null,
      automaticallyImplyLeading: false,
      leading: showLeading ? _circleBackButton(theme, onPressed: onBack) : null,
      // 返回键在 leading 槽里时，标题从槽后开始；首页没有返回键时与正文的左边缘对齐
      // （正文是一列限宽居中的卡片，`titleIndent` 由 SettingsScaffold 按同一个宽度算）。
      titleSpacing: showLeading ? 0 : 16 + titleIndent,
      title: phone
          ? FadingAppBarTitle(title: title, progress: progress)
          : Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: actions.isEmpty ? null : [...actions, const SizedBox(width: 4)],
    );
  }
}

/// AppBar 里的返回键：**带外圈的圆形按钮**。
///
/// 用 `BackButton` 而不是裸 `IconButton`：`tester.pageBack()` 与系统返回都
/// 认这个类型；外圈靠 40×40 的按钮背景画，不会撑满 56 的 leading 槽。
Widget _circleBackButton(ThemeData theme, {VoidCallback? onPressed}) => Center(
  child: BackButton(
    onPressed: onPressed,
    style: IconButton.styleFrom(
      // 圆钮的底色走 fill 角色（与输入框、搜索入口同一档）：
      // 以前写 `High`，另一个返回键写 `Highest`，同一个控件两种灰。
      backgroundColor: AppSurfaces.fill(theme.colorScheme),
      foregroundColor: theme.colorScheme.onSurface,
      minimumSize: const Size(40, 40),
      maximumSize: const Size(40, 40),
      padding: EdgeInsets.zero,
      shape: const CircleBorder(),
    ),
  ),
);

/// **正文自己排版**的设置页骨架（AI 模型与凭据 / AI 工具权限 / 逐工具权限）。
///
/// 这两类页面的正文是列表、双栏或子面板，塞不进 [SettingsScaffold] 的
/// [SettingsSection] 结构；但顶栏、返回键与大标题联动必须和其它设置子页**一模一样**
/// —— 以前它们各自 `Scaffold(body: Column[SettingsPageHeader…])`，手机上既没有
/// AppBar（页头顶进状态栏），大标题也不会随滚动淡出。
///
/// [child] 自己负责滚动（页内 `ListView` / `CustomScrollView` 都行），
/// 这里只把它的**最外层纵向滚动**换算成标题进度。
class SettingsPageScaffold extends StatefulWidget {
  final String title;

  /// 正文。它自己是一块能撑满剩余高度的内容（列表 / 分栏 / 面板）。
  final Widget child;

  final bool showBack;

  /// 自定义返回动作（例如详情面板退回列表，而不是弹出整个路由）。
  final VoidCallback? onBack;

  final List<Widget> actions;

  const SettingsPageScaffold({
    super.key,
    required this.title,
    required this.child,
    this.showBack = true,
    this.onBack,
    this.actions = const [],
  });

  @override
  State<SettingsPageScaffold> createState() => _SettingsPageScaffoldState();
}

class _SettingsPageScaffoldState extends State<SettingsPageScaffold> {
  final _progress = ScrollTitleProgress();

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final phone = useCollapsingPageTitle;
    return Scaffold(
      appBar: SettingsAppBar(
        title: widget.title,
        showBack: widget.showBack,
        onBack: widget.onBack,
        actions: widget.actions,
        progress: _progress,
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (phone)
              CollapsingPageTitle(
                title: widget.title,
                progress: _progress,
                height: _pageTitleHeight,
                leftPadding: _pageTitleLeft,
              ),
            // 只有手机端才需要换算进度；电脑端标题常驻 AppBar，不挂监听。
            Expanded(
              child: phone
                  ? ScrollTitleListener(
                      progress: _progress,
                      child: widget.child,
                    )
                  : widget.child,
            ),
          ],
        ),
      ),
    );
  }
}

/// 设置页的一块 = 小标题 + 卡片。
///
/// [estimatedHeight] **已经不参与布局**（正文单列后没有"把下一块放进最矮的
/// 那一列"这件事了）。字段保留是因为不少子页还在传它；将来要恢复分栏时
/// 它仍然是均衡的输入。
class SettingsSection extends StatelessWidget {
  final String title;
  final Widget child;
  final double estimatedHeight;

  /// 搜索跳转用的稳定标识（同一页内唯一）。null = 不能被定位。
  final String? id;

  /// 放在**等高的并排行**里时置 true：卡片撑满这一行剩下的高度。
  ///
  /// 设置首页的状态区是 4:6 的 NSFW / 库统计两栏，
  /// 两张卡的下边缘必须齐平。平时纵向排布时保持 false —— `Expanded` 在没有
  /// 高度约束的 `Column` 里会直接断言失败。
  final bool fill;

  const SettingsSection({
    super.key,
    required this.title,
    required this.child,
    this.estimatedHeight = 280,
    this.fill = false,
    this.id,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final header = title.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
          );
    // 不需要小标题的块（概览状态区）传空串即可 —— 不渲染空标题行。
    if (header == null && !fill) return child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?header,
        if (fill) Expanded(child: child) else child,
      ],
    );
  }
}

/// 相邻两块之间的间距（与旧分栏里的 `runSpacing` 一致）。
const double _sectionGap = 24;

/// 设置首页（以及子页里的跳转项）的**入口行**：图标 + 标题 + 一句说明 + 箭头。
///
/// 一张卡里超过两项的配置不放在首页，收进子界面；
/// 首页只留这种"能点进去"的行。
///
/// ⚠ **手机 / 窄窗口仍然使用它**（手机端排版保持不变、
/// 电脑端窄屏恢复为手机排版）。桌面宽屏改用 [SettingsDesktopShell] 的左侧分类栏，
/// 入口行不再铺在正文里 —— 两套并存的判据在 `settings_page.dart`
/// （平台 + 宽度 ≥ `kWideLayoutMinWidth`）。
class SettingsEntryTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  const SettingsEntryTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Icon(icon, color: theme.colorScheme.primary),
        title: Text(title, style: theme.textTheme.titleMedium),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            subtitle,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        trailing: trailing ?? const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}
