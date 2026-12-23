import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// 界面外观的三个选项（真源在 `SettingsStore.themeMode`，偏好键 `comfyhub.themeMode`）。
///
/// 它**不持有状态**：只描述当前选择，由 [material] 转换为 `MaterialApp.themeMode`。
/// 默认 [dark]：此前 `themeMode` 固定为 dark，修改默认值会改变已安装环境的配色。
///
/// ⚠ 浅色主题不只是修改 `brightness`：压在图片 / 视频上的白字黑底（缩略图渐变、
/// 图片查看器）在两种主题下都成立，但**占位图标**"白图标画在 surface 上"的写法
/// 在浅色下会消失 —— 添加浅色主题时需同步检查这些位置
/// （`media_thumb` / `collection_thumb` 的占位已改为 `onSurfaceVariant`）。
enum AppThemeMode {
  dark('深色'),
  light('浅色'),
  system('跟随系统');

  final String label;

  const AppThemeMode(this.label);

  ThemeMode get material => switch (this) {
    AppThemeMode.dark => ThemeMode.dark,
    AppThemeMode.light => ThemeMode.light,
    AppThemeMode.system => ThemeMode.system,
  };

  /// 读偏好。无法识别的值（旧版本写入或手动修改）返回默认值，**不抛异常** ——
  /// 它在 App 启动路径上，异常会导致白屏。
  static AppThemeMode parse(String? raw) {
    for (final mode in values) {
      if (mode.name == raw) return mode;
    }
    return AppThemeMode.dark;
  }
}

/// **Material You 取色档位**（真源在 `SettingsStore.accentMode`，偏好键
/// `comfyhub.accentMode`；老版本只存了布尔 `comfyhub.followSystemAccent`，
/// 由 [parse] 迁移）。
///
/// 三档的差别在于**表面（surface）是否跟随种子色**：
///   · [off]    —— 不读取系统颜色，始终使用默认种子色；
///   · [accent] —— 系统强调色只用于**组件**（主色 / 选中态 / 进度条 / 焦点环），
///                 页面、卡片、侧栏保持中性白灰；
///   · [full]   —— 整份 `ColorScheme`（含各档 `surfaceContainer*`）由种子派生，
///                 页面带一层很淡的同色相。
///
/// ⚠ 默认 **[full]**：系统强调色同时决定组件色与表面色。可在设置中改选
/// [accent] / [off]。
enum AppAccentMode {
  off('固定配色', '不读系统颜色，始终使用默认种子色。'),
  accent('跟随强调色', '只把系统强调色用于按钮 / 选中态 / 焦点环，页面底色回到默认种子的中性色。'),
  full('完整动态', '整份配色（包含页面与卡片底色）都由系统颜色派生，即 Material You。');

  final String label;
  final String description;

  const AppAccentMode(this.label, this.description);

  /// 读偏好，认不出来的一律回 [full]（**绝不抛**：它在启动路径上）。
  static AppAccentMode parse(String? raw) {
    for (final mode in values) {
      if (mode.name == raw) return mode;
    }
    return AppAccentMode.full;
  }

  /// 旧偏好迁移：`comfyhub.followSystemAccent` 为 true → [full]，false → [off]。
  ///
  /// 旧版"自动套用系统颜色"对应完整动态取色。
  static AppAccentMode fromLegacyBool(bool? followSystemAccent) =>
      (followSystemAccent ?? true) ? AppAccentMode.full : AppAccentMode.off;

  bool get usesSystemColor => this != AppAccentMode.off;
}

/// M3 的**形状令牌**（4 / 8 / 12 / 16 / 28，外加"胶囊"）。
///
/// 以前全项目散着 11 种圆角（4/5/6/8/9/10/12/14/16/20/999），同一个角色在不同页面
/// 能差 2~4px。这里把档位收成 5 个数，页面要圆角就 `AppShapes.of(context).medium`，
/// **别再写 `BorderRadius.circular(14)`** —— 那种"看着差不多"的值就是不一致的来源。
///
/// 对应关系（M3 shape scale）：
///   · extraSmall 4  —— 菜单、SnackBar、输入框
///   · small      8  —— Chip、小徽标
///   · medium     12 —— 卡片、列表项、图片格子
///   · large      16 —— FAB、气泡
///   · extraLarge 28 —— 对话框、底部面板
///   · （按钮 / 导航指示器 / 搜索框用 `StadiumBorder`，不在这里）
@immutable
class AppShapes extends ThemeExtension<AppShapes> {
  const AppShapes({
    this.extraSmall = 4,
    this.small = 8,
    this.medium = 12,
    this.large = 16,
    this.extraLarge = 28,
  });

  final double extraSmall;
  final double small;
  final double medium;
  final double large;
  final double extraLarge;

  /// 默认档位（主题里注册的就是它）。测试 / 脱离主题的绘制可以直接用。
  static const AppShapes standard = AppShapes();

  static AppShapes of(BuildContext context) =>
      Theme.of(context).extension<AppShapes>() ?? standard;

  BorderRadius get extraSmallRadius => BorderRadius.circular(extraSmall);
  BorderRadius get smallRadius => BorderRadius.circular(small);
  BorderRadius get mediumRadius => BorderRadius.circular(medium);
  BorderRadius get largeRadius => BorderRadius.circular(large);
  BorderRadius get extraLargeRadius => BorderRadius.circular(extraLarge);

  /// 顶角是 [extraLarge] 的底部面板形状（M3 bottom sheet）。
  RoundedRectangleBorder get bottomSheet => RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(extraLarge)),
  );

  RoundedRectangleBorder rounded(double radius, {BorderSide? side}) =>
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: side ?? BorderSide.none,
      );

  @override
  AppShapes copyWith({
    double? extraSmall,
    double? small,
    double? medium,
    double? large,
    double? extraLarge,
  }) => AppShapes(
    extraSmall: extraSmall ?? this.extraSmall,
    small: small ?? this.small,
    medium: medium ?? this.medium,
    large: large ?? this.large,
    extraLarge: extraLarge ?? this.extraLarge,
  );

  @override
  AppShapes lerp(ThemeExtension<AppShapes>? other, double t) {
    if (other is! AppShapes) return this;
    double mix(double a, double b) => a + (b - a) * t;
    return AppShapes(
      extraSmall: mix(extraSmall, other.extraSmall),
      small: mix(small, other.small),
      medium: mix(medium, other.medium),
      large: mix(large, other.large),
      extraLarge: mix(extraLarge, other.extraLarge),
    );
  }
}

/// **页面底色的角色表**（2026-11-14 建立，2026-11-16 补齐深浅两套主题的判断）。
///
/// 层次**只用底色明度表达**：不画分隔线、不用 elevation（阴影是每帧都要重绘的一笔，
/// 而卡片 / 缩略图在画廊、预设、标签页里是几十上百份叠在一起）。
///
/// ## 规则，两套主题
///
/// 面上的角色只有一个**离正文的步数**，两套主题的步数**相同**；走的方向由配色方案
/// 自己的容器序列给出（浅色的 `surfaceContainer*` 比 `surface` 深，深色的比它亮）。
/// 所以这不是"照抄颜色"，也不是"镜像"：同一个角色在两套主题里都走同样的步数。
///
/// 唯一的例外是 [navigation]：它是壳层，**永远比正文暗**（见下）。
///
/// | 角色 | 离正文 | 浅色 | 深色 |
/// | --- | --- | --- | --- |
/// | [navigation] | 后面两档（永远更暗） | `High` | `Lowest` |
/// | [band] / [sidebar] | 1 步 | `Low` | `Low` |
/// | [fill] | 2 步 | `Container` | `Container` |
/// | [raised] | 最远一步（永远更亮） | `Lowest`（白） | `High`（卡片档） |
/// | [content] | 0 | `surface` | `surface` |
///
/// [navigation] 单独一条：它是**壳层**（窗口最外圈的导航栏），在观感上要退到正文
/// 后面，所以不跟着容器序列走，永远取比正文更暗的一档。浅色原先取 `Low`（96 对 98），
/// 对比度只有约 1.05，2026-12-21 用户报"浅色下导航栏与其他区域分不开"—— 改为
/// `High`（92 对 98，约 1.17），跨过 [minSeparation] 门槛，靠颜色本身就分得开。
/// 深色里比 `surface` 更暗的容器只有 `surfaceContainerLowest`（4 对 6），这是 M3 给的
/// 余量上限；深色导航栏与正文之间还有侧栏 / 卡片等更亮的面衬托，用户确认观感无问题，
/// 这里**保持深色不动**。
///
/// 浅色的 [raised] 是唯一"反着走"的一档：容器序列里没有比 `surface` 更亮的面，
/// 只有白（`surfaceContainerLowest`）。这也是它这一档只比页面亮约 1.03 的原因。
///
/// ## 描边由对比度决定，不由明暗决定
///
/// 浅色白卡对白页只差约 1.03，**必须补一条 1px 描边**；深色 `High` 对页面约 1.30，
/// **不画线**（描边会把卡片画成表格）。判断在 [raisedBorder] 里按
/// [needsBoundary] 算，不要写 `brightness == light`。
///
/// 浮层（菜单 / 下拉 / 右键菜单）是另一条规则：它可能正好压在另一张同色卡片上，
/// **两套主题都给一条线**（[floatingBorder]）。
///
/// ## 角色（页面里一律从这里取，不要再写裸 `surfaceContainerX`）
///
///   * [navigation] —— 一级导航所在的整条（`HomeShell` 侧边栏 / 手机底部导航）；
///   * [band]       —— 正文顶部的工具条 / 筛选栏（搜索、页签、筛选芯片所在的整条）；
///   * [sidebar]    —— 与正文并排的二级面板（会话列表、设置分类栏、集合面板）；
///   * [content]    —— 正文 / 页面主体；
///   * [raised]     —— 浮在页面上的面：卡片、对话框、菜单、底部面板、搜索条、横幅；
///   * [fill]       —— 嵌在面里的那一层底：分组容器、代码块、元信息小格。
///   * [inputFill]  —— 输入框自己的底：浅色取最亮一档（白），深色同 [fill]。
///
/// 判据是**分区承担什么职责**，不是"哪一块看起来更高"。同一页里相邻两块的
/// 底色必须不同；隔了一层的两块可以回到同一档。
class AppSurfaces {
  AppSurfaces._();

  /// 一级导航所在的整条（左侧 `NavigationRail` / 手机底部导航）。
  ///
  /// 壳层，**永远比正文暗**：浅色取 `High`(92)，深色取 `Lowest`(4)。
  /// 浅色从 `Low`(96) 换成 `High`(92) 是为了让导航栏与正文的对比度过 [minSeparation]
  /// （96 对 98 只有约 1.05，浅色下几乎看不出分区）；深色里它与会话列表 / 右侧面板
  /// （`Low`，10）差 6 个 tone，两块不会连成一片。
  static Color navigation(ColorScheme scheme) =>
      scheme.brightness == Brightness.light
      ? scheme.surfaceContainerHigh
      : scheme.surfaceContainerLowest;

  /// 正文顶部的工具条（搜索、页签、筛选条件）。离正文 1 步，与侧栏同档。
  static Color band(ColorScheme scheme) => scheme.surfaceContainerLow;

  /// 与正文并排的二级面板（会话列表、设置分类、集合详情）。离正文 1 步。
  ///
  /// 两套主题都取 `Low`：这一步在浅色里比页面深（96 对 98），在深色里比页面亮
  /// （10 对 6）。以前深色单独取 `High`，等于同一个"并列面板"在深色里多走了两步、
  /// 观感比正文更靠前，与浅色不是同一套规则。
  static Color sidebar(ColorScheme scheme) => scheme.surfaceContainerLow;

  /// 浮在页面上的面：卡片 / 对话框 / 菜单 / 底部面板 / 搜索条 / 横幅。
  ///
  /// 深色：`High`（M3 的卡片档），比页面亮，自然像"抬起来"。
  /// 浅色：**不能再往上取**（`surfaceContainerHigh` 是更深的灰），改取最亮一档（白），
  /// 边界交给 [raisedBorder] 那一条一像素的线。
  static Color raised(ColorScheme scheme) =>
      scheme.brightness == Brightness.light
      ? scheme.surfaceContainerLowest
      : scheme.surfaceContainerHigh;

  /// 嵌在面里的那一层底：分组容器、代码块、元信息小格。离正文 2 步。
  ///
  /// 两套主题都取 `Container`，与 [raised] 相差 5~6 个 tone：
  ///   * 浅色：`Container`(94) 比白卡(100) 深，读作凹槽；
  ///   * 深色：`Container`(12) 比卡片(17) 暗，同样读作凹槽。
  ///
  /// ⚠ 不要再用 `Highest.withValues(alpha: 0.3~0.6)` 自己去叠：叠出来的值在浅色
  /// 白卡上只差 2~5 tone，边界直接消失（2026-11-16 审计）。
  static Color fill(ColorScheme scheme) => scheme.surfaceContainer;

  /// 输入框的底色。
  ///
  /// 浅色固定取最亮一档（白），不随动态取色染成种子色；白底压在白卡上时
  /// 还要靠 [inputOutline] 的描边界定输入区。深色保持和 [fill] 同档。
  static Color inputFill(ColorScheme scheme) =>
      scheme.brightness == Brightness.light
      ? scheme.surfaceContainerLowest
      : scheme.surfaceContainer;

  /// 输入框未聚焦时的描边色：浅色取 [ColorScheme.outline]，深色不画线
  /// （深色输入框的底色与承载面已有足够色差）。
  static Color? inputOutline(ColorScheme scheme) =>
      scheme.brightness == Brightness.light ? scheme.outline : null;

  /// [raised] 的描边：**算出来的**，不是"浅色才有"。
  ///
  /// 对比度低于 [minSeparation] 时补一条线；浅色白卡对白页约 1.03 → 有线，
  /// 深色 High 对页面约 1.30 → 无线。
  static Color? raisedBorder(ColorScheme scheme) =>
      needsBoundary(raised(scheme), content(scheme))
      ? scheme.outlineVariant
      : null;

  /// 浮层（菜单 / 下拉 / 右键菜单）的描边：**两套主题都给**。
  ///
  /// 它和 [raisedBorder] 不是一条规则：卡片只压在页面上，色差够就不用线；
  /// 菜单会压在**任意**面上（包括另一张同色的卡片），深色里没有投影可依靠，
  /// 边界只能靠这一条线。
  static Color floatingBorder(ColorScheme scheme) => scheme.outlineVariant;

  /// 正文 / 页面主体。
  static Color content(ColorScheme scheme) => scheme.surface;

  /// "两个面靠色差能不能分开"的门槛（WCAG 对比度）。
  ///
  /// 取值落在浅色抬起面（约 1.03）与深色抬起面（约 1.30）之间：
  /// 浅色判"不够、补线"，深色判"够了、不画线"。动态取色下这两端的值都不会
  /// 越过它 —— 深色的 surfaceContainer 系列离页面都有一段距离，浅色的白只差两档。
  static const double minSeparation = 1.15;

  /// 两色的 WCAG 对比度（1.0 = 同色）。
  static double contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final hi = la > lb ? la : lb;
    final lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  /// [surface] 压在 [backdrop] 上时，是否已经靠色差分得开。
  static bool needsBoundary(Color surface, Color backdrop) =>
      contrastRatio(surface, backdrop) < minSeparation;

  /// 画"浮起来的一块"时直接用它：颜色 + 该有的描边一次给全。
  ///
  /// 手写 `BoxDecoration(color: ...)` 的调用点十有八九会漏掉描边，
  /// 结果就是浅色下白卡压白页、只剩一圈几乎看不出的色差。
  ///
  /// [bordered] 默认 true；只有工具卡壳传 false —— 工具调用嵌在助手气泡里，
  /// 深浅两套主题都不另画边界，只保留 [raised] 底色。
  static BoxDecoration raisedBox(
    ThemeData theme, {
    BorderRadius? borderRadius,
    bool bordered = true,
  }) {
    final scheme = theme.colorScheme;
    final border = bordered ? raisedBorder(scheme) : null;
    return BoxDecoration(
      color: raised(scheme),
      borderRadius: borderRadius,
      border: border == null ? null : Border.all(color: border),
    );
  }

  /// **嵌在另一块抬起面上的卡片**（例如气泡里的提问卡 / 记录卡）。
  ///
  /// 这类卡与它的父面**同色**（都是 [raised]），[raisedBox] 的对比度判据
  /// 在这里永远得出"不用画线"—— 深色下它就真的没有边界了（2026-12-12 用户：
  /// "提问卡片需要外部边界，之前有，某次改动被删了"）。
  ///
  /// 所以这里先把底色退一档到 [fill]（比抬起面更靠近页面），再补一条
  /// [floatingBorder]：嵌套的卡片用**色差 + 描边**两件事同时说明它的边界，
  /// 不靠父面恰好与它不同色。
  static BoxDecoration nestedBox(
    ThemeData theme, {
    BorderRadius? borderRadius,
  }) {
    final scheme = theme.colorScheme;
    return BoxDecoration(
      color: fill(scheme),
      borderRadius: borderRadius,
      border: Border.all(color: floatingBorder(scheme)),
    );
  }
}

/// **语义色**（成功 / 警告 / 信息）。
///
/// `ColorScheme` 只给了 primary / secondary / tertiary / error 四组语义，
/// 而界面里"跑通了 / 要小心 / 只是提示"这三件事一直在用 `Colors.green` /
/// `Colors.amber` / `Colors.orange` 硬编码（17 + 9 + 5 处）—— 它们在浅色主题下
/// 对比度不够、在动态取色下和主色打架。
///
/// 每组都按当前 [ColorScheme.brightness] 由独立种子派生，所以深浅两套的
/// 色阶与 M3 一致（浅色 tone 40 / 深色 tone 80），不会出现"绿字在深底上发黑"。
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.success,
    required this.onSuccess,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warning,
    required this.onWarning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.info,
    required this.onInfo,
    required this.infoContainer,
    required this.onInfoContainer,
  });

  final Color success;
  final Color onSuccess;
  final Color successContainer;
  final Color onSuccessContainer;
  final Color warning;
  final Color onWarning;
  final Color warningContainer;
  final Color onWarningContainer;
  final Color info;
  final Color onInfo;
  final Color infoContainer;
  final Color onInfoContainer;

  /// 从当前方案派生三组语义色（种子只定色相，明暗跟着 [scheme] 走）。
  factory AppColors.from(ColorScheme scheme) {
    ColorScheme palette(int seed) => ColorScheme.fromSeed(
      seedColor: Color(seed),
      brightness: scheme.brightness,
    );
    final s = palette(0xFF2E7D32);
    final w = palette(0xFF8A5A00);
    final i = palette(0xFF1565C0);
    return AppColors(
      success: s.primary,
      onSuccess: s.onPrimary,
      successContainer: s.primaryContainer,
      onSuccessContainer: s.onPrimaryContainer,
      warning: w.primary,
      onWarning: w.onPrimary,
      warningContainer: w.primaryContainer,
      onWarningContainer: w.onPrimaryContainer,
      info: i.primary,
      onInfo: i.onPrimary,
      infoContainer: i.primaryContainer,
      onInfoContainer: i.onPrimaryContainer,
    );
  }

  static AppColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppColors>() ?? AppColors.from(theme.colorScheme);
  }

  /// 只有 [ThemeData]、没有 `BuildContext` 时用它（例如把 `ThemeData` 当参数传的私有方法）。
  /// 与 [of] 是同一条取值路径，只少一次 `Theme.of`。
  static AppColors ofTheme(ThemeData theme) =>
      theme.extension<AppColors>() ?? AppColors.from(theme.colorScheme);

  @override
  AppColors copyWith({
    Color? success,
    Color? onSuccess,
    Color? successContainer,
    Color? onSuccessContainer,
    Color? warning,
    Color? onWarning,
    Color? warningContainer,
    Color? onWarningContainer,
    Color? info,
    Color? onInfo,
    Color? infoContainer,
    Color? onInfoContainer,
  }) => AppColors(
    success: success ?? this.success,
    onSuccess: onSuccess ?? this.onSuccess,
    successContainer: successContainer ?? this.successContainer,
    onSuccessContainer: onSuccessContainer ?? this.onSuccessContainer,
    warning: warning ?? this.warning,
    onWarning: onWarning ?? this.onWarning,
    warningContainer: warningContainer ?? this.warningContainer,
    onWarningContainer: onWarningContainer ?? this.onWarningContainer,
    info: info ?? this.info,
    onInfo: onInfo ?? this.onInfo,
    infoContainer: infoContainer ?? this.infoContainer,
    onInfoContainer: onInfoContainer ?? this.onInfoContainer,
  );

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      success: mix(success, other.success),
      onSuccess: mix(onSuccess, other.onSuccess),
      successContainer: mix(successContainer, other.successContainer),
      onSuccessContainer: mix(onSuccessContainer, other.onSuccessContainer),
      warning: mix(warning, other.warning),
      onWarning: mix(onWarning, other.onWarning),
      warningContainer: mix(warningContainer, other.warningContainer),
      onWarningContainer: mix(onWarningContainer, other.onWarningContainer),
      info: mix(info, other.info),
      onInfo: mix(onInfo, other.onInfo),
      infoContainer: mix(infoContainer, other.infoContainer),
      onInfoContainer: mix(onInfoContainer, other.onInfoContainer),
    );
  }
}

/// M3 的**动效令牌**（时长 + 强调缓动）。
///
/// 以前页面里散着 150 / 180 / 200 / 220 / 250 / 260 / 280 / 300 / 1400ms 与两种曲线。
/// 时长本身不是重点，"同一类动作时长一致"才是 —— 换页、展开、淡入各用各的会显得散。
class AppMotion {
  AppMotion._();

  /// 小状态切换（图标、选中态、淡入）。
  static const Duration short = Duration(milliseconds: 150);

  /// 常规过渡（展开 / 收起、进度）。
  static const Duration medium = Duration(milliseconds: 250);

  /// 大块内容（页面切换、面板）。
  static const Duration long = Duration(milliseconds: 400);

  /// M3 的 emphasized decelerate 近似值（进场）。
  static const Curve emphasized = Cubic(0.2, 0.0, 0.0, 1.0);

  /// M3 的 emphasized accelerate 近似值（退场）。
  static const Curve emphasizedAccelerate = Cubic(0.3, 0.0, 0.8, 0.15);
}

/// ComfyHub 主题。
///
/// ## 为什么要单独定制字体
///
/// 英文 / 拉丁文字统一使用随包内置的 **Google Sans**（[latinFontFamily]，
/// 含 400~700 四档字重与对应斜体，见 `pubspec.yaml` 的 `fonts`）。中文仍走
/// [cjkFallback]，桌面端首选思源黑体。这样做的原因：
///   1. Flutter 在 Windows 上的默认字体族是 **Segoe UI**，它**不含中文字形**，
///      中文只能靠引擎的系统兜底去挑一个字体，中英混排时字形风格不统一；
///   2. Material 3 的默认字号 / 字距是按 Roboto（拉丁字体）调的
///      （bodyMedium 14px + letterSpacing 0.25），套到方块字上会显得又小又挤。
///      换用 Google Sans 后仍沿用原来的中文字号、行高与字重补偿。
///
/// 所以这里做三件事：
///   · 英文显式指定 [latinFontFamily]，中文按 [cjkFallback] 给一串兜底；
///   · 把字距归零、行高放到 1.5~1.6（中文需要更大的行距才不挤）；
///   · 小字号统一提高一档字重，让笔画在低分屏上也立得住。
class AppTheme {
  AppTheme._();

  /// 英文 / 拉丁文字默认字体族。
  ///
  /// 字体文件随包内置（`assets/fonts/`），不依赖系统是否安装；常规与斜体、
  /// 400~700 字重都已在 `pubspec.yaml` 登记。Google Sans 不含中文字形，
  /// 中文必须由 [cjkFallback] 接手，不要再把兜底链删掉。
  static const String latinFontFamily = 'Google Sans';

  /// 默认种子色（深紫）。系统拿不到强调色时用它；**存量外观就是这一套**。
  ///
  /// 别随手改它：`SettingsStore.accentMode` 为 `off`、或平台没有可读的
  /// 系统强调色时，界面会回到这里 —— 这个值等于"以前所有人看到的那套配色"。
  static const Color defaultSeed = Color(0xFF7C5CFF);

  /// 中文兜底字体链。按优先级排列，缺哪个会自动往后找。
  ///
  /// [latinFontFamily] 只覆盖拉丁等非中文字形，中文由这里接手。第一位是
  /// **思源黑体**（Source Han Sans / Noto Sans SC 是同一套字形的两个名字）：
  /// 桌面端装上就用它；没装则退到系统自带的 YaHei / PingFang，行为与以前一致。
  static const List<String> cjkFallback = <String>[
    'Source Han Sans SC', // 思源黑体（Adobe 名）
    'Noto Sans SC', // 思源黑体的 Google 名（Windows 10/11 常见）
    'Microsoft YaHei UI', // Windows 11 默认中文 UI 字体
    'Microsoft YaHei', // Windows 中文正文字体
    'PingFang SC', // macOS / iOS
    'Hiragino Sans GB', // 老版本 macOS
    'Noto Sans CJK SC', // Linux / Android 常见
    'Source Han Sans CN', // 思源黑体（简体中文的另一个家族名）
    'WenQuanYi Micro Hei', // Linux
    'SimHei',
    'sans-serif',
  ];

  /// 各平台首选字体：英文 / 拉丁文字一律使用随包的 [latinFontFamily]。
  ///
  /// 中文由 [cjkFallback] 接手，所以移动端 / Web 也不再返回 null 交给系统默认，
  /// 各端看到的英文是同一套 Google Sans。
  static String primaryFontFamily() => latinFontFamily;

  static ThemeData build(
    Brightness brightness, {
    Color seedColor = defaultSeed,
    AppAccentMode accentMode = AppAccentMode.full,
  }) {
    final seed = accentMode.usesSystemColor ? seedColor : defaultSeed;

    // -------------------------------------------------------------------------
    //  取色档位（Material You 的"个人化"那一半）
    //
    //  · full   —— 整份方案（含 surface / surfaceContainer*）由种子派生；
    //  · accent —— 只把强调角色从种子里取过来，表面角色仍来自默认种子；
    //  · off    —— accent 的 seed 已经被钉成默认紫，等同老外观。
    //
    //  ⚠ 默认档为 [full]；"底色保持不变"的要求对应 [accent] 档。
    //    **保留该分支**：它是"只染组件"的唯一实现。
    // -------------------------------------------------------------------------
    final ColorScheme scheme;
    if (accentMode == AppAccentMode.full || seed == defaultSeed) {
      scheme = ColorScheme.fromSeed(
        seedColor: seed,
        brightness: brightness,
        // tonalSpot 就是 Material You（壁纸取色）的默认方案。
        dynamicSchemeVariant: DynamicSchemeVariant.tonalSpot,
      );
    } else {
      final accentScheme = ColorScheme.fromSeed(
        seedColor: seed,
        brightness: brightness,
      );
      scheme =
          ColorScheme.fromSeed(
            seedColor: defaultSeed,
            brightness: brightness,
          ).copyWith(
            primary: accentScheme.primary,
            onPrimary: accentScheme.onPrimary,
            primaryContainer: accentScheme.primaryContainer,
            onPrimaryContainer: accentScheme.onPrimaryContainer,
            secondary: accentScheme.secondary,
            onSecondary: accentScheme.onSecondary,
            secondaryContainer: accentScheme.secondaryContainer,
            onSecondaryContainer: accentScheme.onSecondaryContainer,
            tertiary: accentScheme.tertiary,
            onTertiary: accentScheme.onTertiary,
            tertiaryContainer: accentScheme.tertiaryContainer,
            onTertiaryContainer: accentScheme.onTertiaryContainer,
            inversePrimary: accentScheme.inversePrimary,
          );
    }

    // 背景保持白 / 灰：页面、卡片、侧边栏、手机底部导航使用中性 surface；
    // 强调色只作用于**组件**（按钮、开关、选中胶囊、焦点、进度条等），
    // 不用于底色 / 卡片。
    final navBackground = AppSurfaces.navigation(scheme);

    final family = primaryFontFamily();
    // 把字体族也写进 base：[_tune] 没有逐个列出的那三档大标题
    // （displayLarge / displayMedium / headlineLarge）同样落到 Google Sans。
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: family,
      fontFamilyFallback: cjkFallback,
    );

    // 移动端才用 sparkle 水波纹（Android 12+ 的 M3 手感）；桌面上它是没必要的
    // shader 开销，保持 ripple。
    var mobile = false;
    if (!kIsWeb) {
      try {
        mobile = Platform.isAndroid || Platform.isIOS;
      } catch (_) {
        // 忽略：当成桌面
      }
    }

    // -------------------------------------------------------------------------
    //  两枚"全局色"—— 后面每个组件都用它们，别再各写各的 alpha
    //
    //   · [line] —— 分隔线 / 卡片描边 / 菜单描边。直接用 `outlineVariant`，
    //     与 M3 的 divider 角色一致（以前压到 0.55 是为了深色下不抢戏，
    //     M3 的 outlineVariant 本来就是按主题调好的低对比色）。
    //   · [fill] —— 分组容器那种"嵌在面里的底"，见 [AppSurfaces.fill]；
    //     输入框单独走 [AppSurfaces.inputFill]（浅色白底，深色同 fill）。
    //
    //  ⚠ **层次一律用色彩表达，不用 `elevation`**：阴影是每帧都要重绘的一笔，
    //    而卡片 / 缩略图在画廊、预设、标签页里是几十上百份叠在一起。
    //    M3 的 `surfaceContainer*` 系列就是为这件事准备的 —— 本文件里所有
    //    elevation 都归零、并配 `surfaceTintColor: transparent`（M3 默认会按
    //    elevation 把 primary 叠上去，那才是"越浮越紫"的来源）。
    // -------------------------------------------------------------------------
    final line = scheme.outlineVariant;
    // 嵌在面里的那一层底（分组容器 / 代码块），两套主题各取自己那一档。
    final fill = AppSurfaces.fill(scheme);
    // 输入框自己的底：浅色白底 + outline 描边，深色沿用 fill、不画线。
    final inputOutline = AppSurfaces.inputOutline(scheme);
    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppShapes.standard.extraSmall),
      borderSide: inputOutline == null
          ? BorderSide.none
          : BorderSide(color: inputOutline),
    );
    // 浮起来的面的底色 / 描边：浅色白卡要一条线，深色色差够、不画线。
    // 判断在 [AppSurfaces.raisedBorder] 里按对比度算，这里只取结果。
    final raised = AppSurfaces.raised(scheme);
    final raisedBorder = AppSurfaces.raisedBorder(scheme);
    // 菜单 / 下拉的描边：它们会压在任意面上（包括同色卡片），两套主题都给。
    final floatingBorder = AppSurfaces.floatingBorder(scheme);

    return base.copyWith(
      textTheme: _tune(base.textTheme, family, scheme.onSurface),
      // `primaryTextTheme` 是"画在主色底上"的那一套（AppBar 反过来的时候用它），
      // 所以兜底色是 `onPrimary` 而不是 `onSurface`。
      primaryTextTheme: _tune(base.primaryTextTheme, family, scheme.onPrimary),
      visualDensity: VisualDensity.standard,

      // **形状 / 语义色令牌**：页面里要用圆角或"成功/警告"色，一律从这里取。
      extensions: <ThemeExtension<dynamic>>[
        AppShapes.standard,
        AppColors.from(scheme),
      ],

      // M3 的触摸反馈：移动端 sparkle、桌面 ripple。
      splashFactory: mobile
          ? InkSparkle.splashFactory
          : InkRipple.splashFactory,

      // 页面切换统一走 M3 的 fade-forwards（桌面端也不再用平台默认的"无动画"）。
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.iOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.fuchsia: FadeForwardsPageTransitionsBuilder(),
        },
      ),

      // -------------------------------------------------------------------------
      //  顶栏：**唯一一处"页面骨架"级的样式**
      //
      //  M3 的 AppBar 默认**没有底边线**，滚动时也不变色（`scrolledUnderElevation`
      //  在桌面长列表上是一条会跟着滚的"脏带"，这里保持 0）。内容区与顶栏的分界
      //  交给 `surface` 与页面本身 —— 以前那 5 页手写的 `bottom: Divider` 与主题里
      //  的 `shape` 已一并去掉。
      // -------------------------------------------------------------------------
      appBarTheme: AppBarThemeData(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        // 页面标题比正文大一档（参照的 Material You 设置页是很醒目的大标题；
        // 这里不做整条 LargeAppBar 重构，只把字号提上去，高度仍是 56，窄屏不挤）。
        titleTextStyle: _ui(
          22,
          FontWeight.w700,
          family,
          height: 1.3,
          color: scheme.onSurface,
        ),
      ),

      // 分隔线：给一个默认色，页面里的 `Divider()` 不用再逐个传 color。
      // ⚠ 不设 `space`：各处都显式写了 `height: 1 / 20`，设了反而把显式的顶掉。
      dividerTheme: DividerThemeData(color: line, thickness: 1),

      tabBarTheme: TabBarThemeData(
        labelStyle: _ui(14, FontWeight.w700, family, color: scheme.onSurface),
        unselectedLabelStyle: _ui(
          14,
          FontWeight.w500,
          family,
          color: scheme.onSurfaceVariant,
        ),
        labelColor: scheme.onSurface,
        unselectedLabelColor: scheme.onSurfaceVariant,
        indicatorColor: scheme.primary,
        dividerColor: line,
      ),

      // 卡片：M3 表达性的「填充卡」—— 24 圆角、无阴影。
      //
      // 底色走 [AppSurfaces.raised]，描边走 [AppSurfaces.raisedBorder]：
      //   · 深色 —— `surfaceContainerHigh`，比页面亮一档，色差约 1.30，不画线；
      //   · 浅色 —— 最亮一档（白）+ **一像素描边**（与页面只差约 1.03，
      //     不补线就糊成一片）。浅色里再往上取是更深的灰，大白卡压白底会闷。
      // 网格中的缩略图不属于卡片（使用 12 圆角），不受此条影响。
      cardTheme: CardThemeData(
        color: raised,
        elevation: 0,
        margin: EdgeInsets.zero,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: raisedBorder == null
              ? BorderSide.none
              : BorderSide(color: raisedBorder),
        ),
      ),

      // 输入框：M3 的 filled 变体（4 圆角）+ **可见的焦点环**。
      // 浅色底取白，未聚焦时补一条 outline 描边，白底压在白卡上也能看出输入区；
      // 深色沿用 fill 且不画线。键盘 Tab 进入时除光标外需要有焦点提示。
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppSurfaces.inputFill(scheme),
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppShapes.standard.extraSmall),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        hintStyle: TextStyle(
          fontFamily: family,
          fontFamilyFallback: cjkFallback,
          color: scheme.onSurfaceVariant,
        ),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
      ),

      // 按钮：M3 的形状是**胶囊**（StadiumBorder）。
      // ⚠ 仍然**不动尺寸**（`minimumSize` / `padding` 一动，320dp 那几页的
      //   `Wrap` 折行位置就变了，属于"为了好看把布局改坏"）。
      // 文字样式不用管：M3 的按钮走 `labelLarge`，已经在 [_tune] 里调过。
      filledButtonTheme: FilledButtonThemeData(style: _buttonStyle()),
      outlinedButtonTheme: OutlinedButtonThemeData(style: _buttonStyle()),
      textButtonTheme: TextButtonThemeData(style: _buttonStyle()),

      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppShapes.standard.extraSmall),
        ),
        elevation: 0,
        // ⚠ 别设 `insetPadding`：`copyToClipboard` 那类定点提示传了 `width`，
        // 而 SnackBar 对"width + 主题里的 insetPadding"有断言（见 SDK 的
        // `assert(width == null || margin == null)`）。默认值本来就是对称的。
      ),

      // 对话框：28 圆角，底色与卡片同一档（深色 High / 浅色白 + 描边）。
      dialogTheme: DialogThemeData(
        backgroundColor: raised,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppShapes.standard.extraLarge),
          side: raisedBorder == null
              ? BorderSide.none
              : BorderSide(color: raisedBorder),
        ),
      ),

      // 弹出菜单：与卡片同一档底色（[AppSurfaces.raised]）+ 4 圆角 + elevation 3。
      // `AppMenuButton` / 右键菜单都走 `MenuAnchor`（见 widgets/app_menu.dart），
      // 所以这里是**唯一**管到它们的入口；`app_menu.dart` 与 `context_menu.dart`
      // 不要再自己写底色、圆角或 elevation。
      //
      // ⚠ 菜单的描边用 [AppSurfaces.floatingBorder]（两套主题都给）：卡片只压在
      //   页面上，菜单却会压在任意面上 —— 深色里一张菜单正好落在一张同色的卡片上时，
      //   没有投影可依靠，只剩这条线。
      menuTheme: MenuThemeData(style: _menuStyle(scheme)),
      // 下拉选择框（Provider 详情页那两处 `DropdownButtonFormField`）
      dropdownMenuTheme: DropdownMenuThemeData(menuStyle: _menuStyle(scheme)),
      // 旧的 `PopupMenuButton` 还剩一处（训练台），形状/底色必须与 MenuAnchor 一致，
      // 否则同一个 App 里两套菜单。
      popupMenuTheme: PopupMenuThemeData(
        color: raised,
        surfaceTintColor: Colors.transparent,
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppShapes.standard.extraSmall),
          side: BorderSide(color: floatingBorder),
        ),
      ),

      // 底部面板：也是"浮在页面上的面"，走 [AppSurfaces.raised] 而不是 Low ——
      // 它和卡片 / 对话框是同一层级，不能因为"面板"两个字就取成更暗的一档。
      // 顶角 28 圆角 + 拖拽把手。
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: raised,
        modalBackgroundColor: raised,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        showDragHandle: true,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppShapes.standard.extraLarge),
          ),
          side: raisedBorder == null
              ? BorderSide.none
              : BorderSide(color: raisedBorder),
        ),
      ),

      // 搜索框（设置页 / 卡片面板将来换 SearchBar 时用得到）
      searchBarTheme: SearchBarThemeData(
        backgroundColor: WidgetStatePropertyAll(raised),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(0),
        shape: const WidgetStatePropertyAll(StadiumBorder()),
      ),

      bannerTheme: MaterialBannerThemeData(
        backgroundColor: raised,
        surfaceTintColor: Colors.transparent,
        dividerColor: line,
        contentTextStyle: TextStyle(
          fontFamily: family,
          fontFamilyFallback: cjkFallback,
          color: scheme.onSurface,
        ),
      ),

      // 进度条 / 转圈：与主色一致，轨道用 [AppSurfaces.fill] ——
      // 与输入框、分组容器同一档，不再单独写 `surfaceContainerHighest`。
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: fill,
        circularTrackColor: fill,
      ),

      // 文本框里的选中色：默认是 primary@0.4，方块字上偏重
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: scheme.primary,
        selectionColor: scheme.primary.withValues(alpha: 0.3),
        selectionHandleColor: scheme.primary,
      ),

      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppShapes.standard.medium),
        ),
      ),

      chipTheme: base.chipTheme.copyWith(
        // ⚠ 这两条**必须带颜色**：`ChipThemeData.labelStyle` 一旦非空就会**整个**
        // 顶掉 M3 的默认（默认里带着 onSurfaceVariant / onSecondaryContainer）。
        // 原来只写了字体没写颜色 —— 深色主题下白字看着正常，浅色主题下就是
        // "未选中的 chip 只剩一个空框、字看不见"（就是那种"只有小字有问题"的表象）。
        labelStyle: TextStyle(
          fontFamily: family,
          fontFamilyFallback: cjkFallback,
          fontSize: 13,
          fontWeight: FontWeight.w500,
          letterSpacing: 0,
          color: scheme.onSurfaceVariant,
        ),
        // 选中态（ChoiceChip / FilterChip）用的是 secondaryLabelStyle
        secondaryLabelStyle: TextStyle(
          fontFamily: family,
          fontFamilyFallback: cjkFallback,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
          color: scheme.onSecondaryContainer,
        ),
      ),

      // -------------------------------------------------------------------------
      //  导航：侧边栏与内容区**分层**（侧边栏低一档 / 选中的那一项实心胶囊）
      //
      //  M3 的指示器是**胶囊**（StadiumBorder），不是圆角矩形；与按钮同一套语言。
      //  ⚠ 宽度 / 高度一个字都不动：`home_nav_test` 拿 `NavigationRail` 的矩形
      //  当"换页不重建"的判据（逐像素相同），改尺寸会让那条用例失去意义。
      // -------------------------------------------------------------------------
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: navBackground,
        labelType: NavigationRailLabelType.all,
        useIndicator: true,
        indicatorColor: scheme.secondaryContainer,
        indicatorShape: const StadiumBorder(),
        selectedIconTheme: IconThemeData(
          color: scheme.onSecondaryContainer,
          size: 24,
        ),
        unselectedIconTheme: IconThemeData(
          color: scheme.onSurfaceVariant,
          size: 24,
        ),
        selectedLabelTextStyle: TextStyle(
          fontFamily: family,
          fontFamilyFallback: cjkFallback,
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0,
          color: scheme.onSurface,
        ),
        unselectedLabelTextStyle: TextStyle(
          fontFamily: family,
          fontFamilyFallback: cjkFallback,
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          letterSpacing: 0,
          color: scheme.onSurfaceVariant,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: navBackground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        indicatorColor: scheme.secondaryContainer,
        indicatorShape: const StadiumBorder(),
        // ⚠ 用 `resolveWith` 而不是 `WidgetStatePropertyAll`：M3 的默认值本来就是
        // "选中 onSurface / 未选中 onSurfaceVariant"，而**只要我们给了
        // `labelTextStyle`，默认值就整个不生效** —— 给一个不分状态、又没有颜色的
        // 样式，等于把底部导航的文案一起变成白色（浅色主题下直接看不见）。
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final disabled = states.contains(WidgetState.disabled);
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: family,
            fontFamilyFallback: cjkFallback,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0,
            color: disabled
                ? scheme.onSurfaceVariant.withValues(alpha: 0.38)
                : (selected ? scheme.onSurface : scheme.onSurfaceVariant),
          );
        }),
      ),

      // 滚动条**贴边**。
      //
      // M3 默认为滚动条保留内边距（轨道距视口右侧约 8px，滑块本身也有留白），
      // 在内容铺到边缘的聊天页面上会显示为滑块**远离边缘**。
      // 这里把两处留白都收掉：
      //   · `thickness` 是滑块本体宽度；
      //   · `crossAxisMargin` 是轨道与视口边缘的距离（默认非 0，就是"没贴边"的元凶）。
      // 全局设一次，聊天 / 画廊 / 提示词列表一起对齐，不用逐个页面写 `Scrollbar`。
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(10.0),
        radius: const Radius.circular(5),
        crossAxisMargin: 0,
      ),

      iconTheme: IconThemeData(color: scheme.onSurfaceVariant, size: 24),

      // 开关：M3 表达性的"带图标拇指"（开 = 勾、关 = 叉）。
      // 参照的 Material You 主题就是这一种；纯色圆点在小尺寸下分不清开没开。
      switchTheme: SwitchThemeData(
        thumbIcon: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return Icon(
            selected ? Icons.check : Icons.close,
            size: 16,
            // 选中时拇指是 `onPrimary`（深色），图标必须用 `primary` 才看得见；
            // 未选中时拇指是 `onSurfaceVariant` 的浅色块，图标用同色系深一档。
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          );
        }),
      ),

      // 滑块：M3 2025 的"条形拇指 + 粗轨道"（参照图里的样式）。
      // 默认的圆形拇指在老版 M3 里是 20px 圆，和这份参照差别很大。
      sliderTheme: SliderThemeData(
        trackHeight: 8,
        activeTrackColor: scheme.primary,
        // 未激活轨道与输入框、进度条同一档（[AppSurfaces.fill]），
        // 不要单独写 `surfaceContainerHighest`：浅色下那是最重的一层灰。
        inactiveTrackColor: fill,
        thumbColor: scheme.primary,
        overlayColor: scheme.primary.withValues(alpha: 0.12),
        thumbShape: const _BarSliderThumbShape(),
        trackShape: const RoundedRectSliderTrackShape(),
      ),

      tooltipTheme: base.tooltipTheme.copyWith(
        textStyle: TextStyle(
          fontFamily: family,
          fontFamilyFallback: cjkFallback,
          fontSize: 12.5,
          letterSpacing: 0,
          color: scheme.onInverseSurface,
        ),
      ),
    );
  }

  /// **主题里任何一处"组件级文案"都用它**（AppBar 标题 / Tab 标签 / 菜单…）。
  ///
  /// 与 [_tune] 里那个局部 `style` 是同一套写法，区别只是它要能被别的组件
  /// 复用：**中文字体链 + 字距归零**这两件事必须处处一致，漏一处就是
  /// "某个角落的字看着和别处不是一个字体"。
  /// ⚠ [color] 是**必填**的：这里的样式都是拿去**替换 M3 默认值**的，不给颜色
  /// 就等于把默认值里那个颜色覆盖成"没有"，而"没有颜色"会被引擎画成白色
  /// （见 [_tune] 的说明）。写成必填，是为了让"漏给颜色"变成编译错误。
  static TextStyle _ui(
    double size,
    FontWeight weight,
    String? family, {
    required Color color,
    double height = 1.4,
  }) => TextStyle(
    fontFamily: family,
    fontFamilyFallback: cjkFallback,
    fontSize: size,
    fontWeight: weight,
    height: height,
    letterSpacing: 0,
    color: color,
  );

  /// 按钮样式：**只统一形状**（M3 胶囊）。
  ///
  /// ⚠ 刻意不碰 `minimumSize` / `padding` / `tapTargetSize`：那些一动，
  /// 窄屏页面里 `Wrap` 的折行位置就变了（设置页「保存并测试连接」那一排
  /// 在 320dp 上本来就是贴着实测溢出 7.1px 的边缘修的）。
  /// 也不碰 `side`：M3 的描边色本来就来自 `outlineVariant`，而"禁用态要淡化"
  /// 那件事只有默认实现做对了 —— 用 `WidgetStatePropertyAll` 覆盖会把禁用态
  /// 也画成实边。
  static ButtonStyle _buttonStyle() =>
      const ButtonStyle(shape: WidgetStatePropertyAll(StadiumBorder()));

  /// 弹出菜单样式（`AppMenuButton` / 右键菜单 / `DropdownButtonFormField` 共用）。
  ///
  /// 底色 / 描边 / 形状与卡片、对话框同一套角色：底色 [AppSurfaces.raised]，
  /// 描边 [AppSurfaces.floatingBorder]（菜单会压在任意面上，两套主题都给），
  /// 4 圆角（`AppShapes.extraSmall`）。
  ///
  /// 一层很轻的投影是**故意留的**：菜单必须"浮"在内容之上，而它同时只会存在
  /// 一个 —— 与列表项那种每帧 N 份的阴影不是一回事。elevation 用 M3 菜单的 3，
  /// 不要在 `app_menu.dart` / `context_menu.dart` 里另写一个 8。
  static MenuStyle _menuStyle(ColorScheme scheme) => MenuStyle(
    backgroundColor: WidgetStatePropertyAll(AppSurfaces.raised(scheme)),
    surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
    shadowColor: WidgetStatePropertyAll(scheme.shadow.withValues(alpha: 0.3)),
    elevation: const WidgetStatePropertyAll(3),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppShapes.standard.extraSmall),
        side: BorderSide(color: AppSurfaces.floatingBorder(scheme)),
      ),
    ),
  );

  /// 把 Material 3 的默认排版改成"中文友好"版本。
  ///
  /// ## ⚠ 每个样式**都必须落到一个具体颜色**（[fallback]）
  ///
  /// 浅色主题引入后暴露的问题，改动时需注意：
  ///
  /// 这一版以前是 `color: color`（调用点不传 = `null`）。**`TextStyle.color` 为空
  /// 不等于"继承"** —— Flutter 到 Skia 那一段没有颜色可用时**按白色画**。深色主题
  /// 下这看着完全正常（白字），所以它藏了很久；一切到浅色，凡是"直接用
  /// `theme.textTheme.xxx` 当 style"的文字就变成**白底白字**（区块小标题、AppBar
  /// 标题、未选中的 chip 文案…），而 `ListTile` / 按钮这些**由 M3 默认值补了颜色**
  /// 的地方又一切正常 —— 现象非常像"只有小字有问题"。
  ///
  /// 同理，主题里凡是**覆盖掉 M3 默认样式**的项（`appBarTheme.titleTextStyle`、
  /// `tabBarTheme.labelStyle`、`chipTheme.labelStyle`、`navigationBarTheme.labelTextStyle`）
  /// 也必须自己带上颜色，否则等于把默认值里那个颜色一起覆盖成"没有"。
  /// 防线：`test/theme_text_color_test.dart`（逐个样式查颜色 + 查解析后的实际颜色）。
  ///
  /// 降级表达（次要文字用 `outline` / `onSurfaceVariant`）由**调用点**自己
  /// `copyWith`，不在这里分档 —— 这样"某个样式到底什么颜色"只有一个答案。
  // ⚠ 滑块拇指的绘制在文件末尾的 [_BarSliderThumbShape]（需要 `PaintingContext`）。

  static TextTheme _tune(TextTheme base, String? family, Color fallback) {
    TextStyle style(
      double size,
      FontWeight weight, {
      double height = 1.55,
      Color? color,
    }) => TextStyle(
      fontFamily: family,
      fontFamilyFallback: cjkFallback,
      fontSize: size,
      fontWeight: weight,
      height: height,
      // 拉丁字体的字距放到中文上会显得散，统一归零
      letterSpacing: 0,
      color: color ?? fallback,
    );

    return base.copyWith(
      // 大标题：字重拉满，中文才有分量
      displaySmall: style(30, FontWeight.w700, height: 1.3),
      headlineMedium: style(24, FontWeight.w700, height: 1.3),
      headlineSmall: style(21, FontWeight.w700, height: 1.35),
      titleLarge: style(19, FontWeight.w700, height: 1.35),
      titleMedium: style(16, FontWeight.w600, height: 1.4),
      titleSmall: style(14.5, FontWeight.w600, height: 1.4),
      // 正文：字号 +0.5、行高 1.6，长时间读提示词不累
      bodyLarge: style(15.5, FontWeight.w400, height: 1.6),
      bodyMedium: style(14.5, FontWeight.w400, height: 1.6),
      bodySmall: style(13, FontWeight.w400, height: 1.55),
      // 标签 / 元信息：小字号必须加字重，否则笔画发虚
      labelLarge: style(14, FontWeight.w600, height: 1.4),
      labelMedium: style(12.5, FontWeight.w500, height: 1.4),
      labelSmall: style(12, FontWeight.w500, height: 1.4),
    );
  }
}

/// M3 2025 的滑块拇指：一根竖直的圆角短棒（不是圆点）。
///
/// 参照主题（KernelSU 的 Material You 设置页）就是这一种：轨道更粗、拇指是
/// 一根 4~8px 的竖棒，拖动时不会像圆点那样"浮"在轨道外面。
class _BarSliderThumbShape extends SliderComponentShape {
  const _BarSliderThumbShape();

  static const Size _size = Size(8, 28);

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => _size;

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final paint = Paint()..color = sliderTheme.thumbColor ?? Colors.white;
    final rect = Rect.fromCenter(
      center: center,
      width: _size.width,
      height: _size.height,
    );
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      paint,
    );
  }
}
