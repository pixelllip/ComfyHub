/// **宽屏 / 窄屏的分界**（逻辑像素）—— 全 App 只有这一个数字。
///
/// 它同时决定三件事，改它之前先想清楚这三件都要一起动：
///   1. 导航形态：≥ 它用左侧 `NavigationRail`（常驻），< 它用底部 `NavigationBar`；
///   2. 次级页的落点：≥ 它只替换内容区（侧边栏还在），< 它落在根 Navigator 上**铺满整屏**
///      （见 `app.dart` 的 `_ContentNavigator`）；
///   3. 窗口最小宽度是 360（`windows\runner\win32_window.cpp`），所以 360~900 这一段
///      就是"手机形态"要扛住的全部宽度。
const double kWideLayoutMinWidth = 900;

/// AI 工作台左右两栏的**默认宽度**（逻辑像素，也就是可拖动的最小宽度）。
///
/// 这两个值就是"拖动出现之前"的固定宽度，作为下限使用；上限见
/// [kAiSidePaneMaxWidth]，中栏保底见 [kAiCenterMinWidth]。
const double kAiConversationPaneWidth = 240;
const double kAiContextPaneWidth = 260;

/// 左右两栏拖动后能到的最宽宽度。
const double kAiSidePaneMaxWidth = 480;

/// 拖动时中栏（消息 + 输入）必须保留下来的宽度。
///
/// 没有这条，两栏都拖到最宽时中栏会被压成一条缝 —— 窗口本身没有这个限制，
/// 只能在这里挡住。
const double kAiCenterMinWidth = 420;

/// AI 工作台右侧栏卡片的默认顺序。
///
/// 用户拖动后的顺序存在 `SettingsStore.aiContextCardOrder`；这里只定默认值。
/// `pending` / `progress` 这类按状态出现的卡片排在前面，静态资料入口沉底。
const List<String> kAiContextCardOrderDefault = <String>[
  'pending',
  'progress',
  'session-state',
  'comfy',
  'skills',
  'memory',
];

/// 左右两栏拖动边界的命中宽度（逻辑像素）。
const double kAiResizeHandleWidth = 8;

/// 窄屏从屏幕左右边缘向内横滑唤出侧栏时，起手必须落在屏宽的这个比例内。
///
/// 16% 是**起手带**的宽度，不是要滑满的距离；左右对称。只用于没有常驻
/// 侧栏的那一侧（手机左边是会话抽屉、右边是上下文面板；900~1199px 只有右边）。
const double kAiEdgeSwipeZoneFraction = 0.16;

/// 边缘起手后至少要向内横滑这么远（逻辑像素）才算唤出，防误触。
const double kAiEdgeSwipeMinDistance = 32;

/// 窄窗口里从左侧滑出的历史会话抽屉宽度上限（占窗口宽度的比例）。
///
/// 360 宽的最小窗口里抽屉最多 270，右侧留下 90 的遮罩区域供点击关闭；
/// 否则 Material 默认的 304 宽抽屉只留下 56，手指很难准确点在外面。
const double kAiHistoryDrawerMaxWidthFraction = 0.75;

/// Material 3 `Drawer` 的默认宽度；窗口够宽时不超过它，不因比例上限反而加宽。
const double kAiHistoryDrawerDefaultMaxWidth = 304;

/// 窄窗口历史会话抽屉的现算宽度：不超过窗口的 75%，也不超过默认 304。
double aiHistoryDrawerWidth(double windowWidth) {
  final cap = windowWidth * kAiHistoryDrawerMaxWidthFraction;
  return cap < kAiHistoryDrawerDefaultMaxWidth
      ? cap
      : kAiHistoryDrawerDefaultMaxWidth;
}

/// 窄窗口里从右侧滑出的工作台信息抽屉最多占窗口宽度的比例。
///
/// 与左侧会话抽屉同一档：360 宽最多 270，右侧仍留出可点击的遮罩区。
const double kAiContextDrawerMaxWidthFraction = 0.75;

/// 窄窗口右侧栏抽屉的现算宽度。
///
/// 优先沿用拖动记住的右侧栏宽度，同时不超过窗口的
/// [kAiContextDrawerMaxWidthFraction]，给左侧遮罩留出可点击的关闭区。
double aiContextDrawerWidth(double windowWidth, double preferredWidth) {
  final preferred = preferredWidth
      .clamp(kAiContextPaneWidth, kAiSidePaneMaxWidth)
      .toDouble();
  final cap = windowWidth * kAiContextDrawerMaxWidthFraction;
  return preferred < cap ? preferred : cap;
}

/// AI 会话主体两侧对称预留的导航留白（逻辑像素）。
///
/// 左侧放快速导航轨道，右侧保留同样宽度，消息与输入区始终左右对称；
/// 44 = 12 边距 + 28 轨道命中区 + 4 与正文的间隔。
const double kAiQuickNavGutter = 44;

const double kAiQuickNavRailInset = 12;
const double kAiQuickNavRailWidth = 28;
const double kAiQuickNavRailMaxHeight = 420;
const double kAiQuickNavPitch = 12;
