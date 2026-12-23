# 界面规范（布局 / 列表 / 文案 / 翻页 / 标题联动）

> 这是 `AGENTS.md` 第 4 节「前端规范」的细则。全局红线见 [`../AGENTS.md`](../AGENTS.md)；现象 → 原因 → 处理见 [`pitfalls.md`](pitfalls.md)。
> 每节末尾的回归用例是防退化的最低防线，改动相关区域时必须跑。

## 1. 导航与首页

`lib/app.dart` 的 `HomeShell` 默认落在「AI 工作台」，顺序 `AI 工作台 → 画廊 → 提示词 → 标签 → 设置`；`_destinations`（图标 / 文案）与 `pages` **必须同序**（`_index` 同时索引它们）。回归 `test\home_nav_test.dart`；`test\localization_test.dart` 也用首页做锚点。

一级导航**只有 5 项**：窄屏上第 6 个图标会挤成两行，所以新功能优先做成**次级页**或挂进已有页面（角色卡 / 画风卡的「卡片库」就是这么挂在「预设库」页的）。

## 2. 两端一起设计

任何界面改动都要在**桌面端和移动端**各问一句"这好用吗"。形态由**一个数字**划开：`lib/core/layout_constants.dart` 的 `kWideLayoutMinWidth = 900`（逻辑像素）。

| | 桌面端（≥ 900） | 移动端（< 900） |
| --- | --- | --- |
| 导航 | 左侧 `NavigationRail`，**常驻** | 底部 `NavigationBar` |
| 次级页（详情 / 结果页…） | **只替换右边内容区**，侧边栏一个字不动 | **铺满整个界面**（底边栏一起盖住） |
| 卡片 | 宽了分列（见 §3） | 窄了退回单列，**360 宽不许溢出** |

- **次级页的落点按宽度分**：`_ContentNavigator` —— 宽屏套一层内容区 `Navigator`，窄屏**不套**、让 `Navigator.of(context).push` 落到 `MaterialApp` 的根 Navigator 上。回归 `test\content_navigator_test.dart`（宽窄两组都在）。
- **桌面设置的次级页落在右侧分栏自己的 `Navigator` 里**：左侧分类栏由 `SettingsDesktopShell` 持有，Provider 详情 / 逐工具权限这类页面只替换右边那一格，不许盖住分类栏。回归 `test\settings_desktop_shell_test.dart`。
- **窗口最小宽度 360 逻辑像素**（`windows\runner\win32_window.cpp` 的 `kMinWindowWidthLogical`），按 DPI 换算。
- **每个断点只有一份真源**：宽度阈值只有 `kWideLayoutMinWidth`，别再在页面里写 900 / 360。

## 3. 列表与卡片

- **列表一律用 `lib/widgets/adaptive_layout.dart` 的多列组件**，别自己写单列 `ListView`：高度接近的用 `AdaptiveColumnList`，高度差几倍的用 `AdaptiveColumns`；列数 = 可用宽度 / 550（最多 4 列）。回归 `test/adaptive_layout_test.dart`。
- **卡片宽度按"里面装了多少东西"定**，别一律 550：内容少的（标签卡：名字 + 一行说明 + 计数 + 两个按钮）用 `minColumnWidth: kColumnWidth / 2`（275）。回归 `test\tags_layout_test.dart`（宽屏分列与窄屏单列两种形态都钉了）。
- **长列表必须懒构建**，别用 `children: [for (...) ...]`：模型卡片、聊天气泡这类一律 `ListView.builder`；流式刷新（逐字回包）时每项包 `RepaintBoundary`。`header` 只放**固定几条**，要按状态拼的用 `switch` / `if` 分支 —— 拼回 `children` 懒构建就失效了。
- **聊天气泡列表（2026-12-15 加高度缓存）**：`_MessageList` 用 `ExtentCachedListView`（内部仍是 `ListView.custom` + `SliverChildBuilderDelegate` 懒构建），每项仍是 `_MessageBubbleSlot`（重建闸门 + `RepaintBoundary`）。`AiMessageExtentCache` 按 `消息 id + 内容签名 + 布局键（宽度 / 文字缩放 / 排版字体 / 渲染版本）` 缓存每条气泡的外部高度（含条目 padding）：① 总长以已建范围的真实末尾为锚点，尾部按缓存求和、未测才用已知均值，不再用"当前已建子项平均高度"重估；② 子项仍自然布局，不强制 `itemExtent`，所以第一次进缓存区就能量到真实高度；③ 已建子项高度变化且**完全在视口上方**时，帧后把偏移补上差值保持阅读锚点，用户拖动 / 惯性 / 程序动画期间不插脚。**偏移修正一律帧后做**（布局阶段 `jumpTo` 会撞 `RenderViewport was mutated`）。高度缓存是纯布局估算，按设备落盘到应用支持目录的 `ai-message-extents.json`，**不写会话库、不进跨设备同步**，文件丢了 / 坏了只影响下次收敛。首次进入某个布局条件时未测部分仍会随实测收敛。贴底跟随与 `_StickyScrollController` 不改偏移的纪律不变：贴底时内容一变就在帧后 `jumpTo(maxScrollExtent)`（`_followToEnd`），判据 `max − pixels ≤ 1.5`（`_onScroll`，只吸收亚像素误差；总长重估而**偏移没动**的通知不算用户动作）。判据见 `test\ai_chat_perf_test.dart`：贴底时流式每段增量后仍在末尾、往上翻不被拽回、换会话落到底、缓存已知后长会话拖动 `maxScrollExtent` 摆动 ≤ 1%、滑块回跳不超过 4 次、懒构建不退化为全量；`test\extent_cached_list_view_test.dart` 钉缓存齐全时总长等于各项之和与上方高度变化的锚点补偿。**别为了"精确总长"换回 `SingleChildScrollView + Column`**（800 条时同一趟滚动 990ms）。
- **高矮差大的长列表用「固定行高 + 编辑弹窗」**，别让每行自己撑高：懒构建的 `ListView` / `SliverList` 只能用平均高度估 `maxScrollExtent`，滚动条滑块会越滚越短。正解是 `CustomScrollView` + `SliverFixedExtentList(itemExtent: 常数)`，行的详细编辑搬进 `showDialog`；代价是每行高度恒定，**别在行里塞会换行的 `Wrap`**。回归 `test\model_list_scroll_test.dart`。
- **条目数有界的详情面板反过来用「精确总长」**（2026-12-13 用户报"蓝图检查器滚动时滚动条突变"，与 2026-09-20 聊天列表同一个根因）：一个节点的详情只有标题 / 设置 / 参数 / 插口几块，`SingleChildScrollView + Column` 把真高一次性量出来，`maxScrollExtent` 从第一帧起精确、滑块全程不跳；体检页那组卡片（条数由后端问题清单决定，不是上千条）同理。判据 `test/workflow_blueprint_test.dart` 的「检查器的滚动条不跳变」：滚一趟 `maxScrollExtent` 变化 0 次，且总长严格等于真实内容高度。⚠ 这条只给**条数有上界**的面板 —— 聊天记录那种无界长列表仍按上面「聊天气泡列表」走懒构建 + 高度缓存。
- **大块状态不许占页顶**（用户口径：这块占得太大）：与当前选中项无关的大块内容做成折叠项或详情内的一节，别做常驻横幅。回归 `test\phone_layout_overflow_test.dart`（384 / 320dp 两档都不许溢出）。
- **工作台的模型选择器按 Provider 分组**：`SliverToBoxAdapter(来源标注)` + `SliverPadding(SliverList(模型))` 一组一组。数据源是 `AiWorkspaceStore.catalogByProvider`（打开选择器时才拉），**不是** `store.models`；换 Provider 走 `selectModelFrom(p, m)` —— 别拆成"先 `selectProvider` 再 `selectModel`"，那两步都是 `await`，中间那次选中会被 `_loadModels()` 收尾时的"取第一个启用的"覆盖。回归 `test\ai_model_picker_test.dart`。
- **内置模型目录那张卡与它的 Dart 客户端已删**：能力预填改由 **models.dev** 在线目录负责（`capability_refresh.rs`）。后端 `server-rs\src\provider\builtin.rs` 与 `/api/ai/builtin/{status,sync}` 还在（Rust 用例盯着），但界面上**没有任何入口** —— 别再把 `AiBuiltinCatalogStatus` / `builtinStatus()` 加回来。
- **手机「从电脑同步 Provider」是"用户显式点的一次导入"，不是自动合并**（`lib/core/provider_sync.dart`，契约 [`pairing-design.md`](pairing-design.md) §14.6）：桌面有 / 手机没有 → 新建；同 id → 桌面覆盖（提交的是**本机** `revision`，两端的库各算各的）；只在手机上的 → **保留不删**；模型目录**只在真的拿到时才写**（拉取失败绝不许回落到空目录）；`api` 不在手机那三种协议里的**跳过并如实说**。按钮**只在手机上渲染**。⚠ 这一页**不要自己去读配对令牌**（`PairingTokenStore`）—— `AiApiClient` 默认取进程内缓存即可；硬读法在真机之外的宿主上会悬着不返回（表现是"点了同步永远转圈"，2026-11-01 踩过）。回归 `test\provider_sync_test.dart`。
- **手机端的落盘缓存必须有上限，而且必须看得见、清得掉**（用户 2026-11-01 问"要不要设缓存上限" → 要）。现在唯一一个是 `lib/core/media_cache.dart`：缩略图 150MB、原件默认 1.5GB（设置页「产物缓存」可调 512MB~4GB），超过按**最久未用**淘汰到 80%；打开详情时**超过 200MB 的视频 / 音频不自动下**，要存到手机是显式动作；保存进相册后大文件在离开页面时回收缓存副本。设置页那一节用 `lib/widgets/media_cache_card.dart`（独立 widget 才测得到，它只在手机上渲染），320 / 384dp 两个宽度都有用例。⚠ 落点在 `files/`（不是 `cacheDir`）：系统不会替你清，所以**预算 + 淘汰 + 清空入口**三件缺一不可；`android/app/src/main/res/xml/data_extraction_rules.xml` 把 `media-cache/` 排除出 Auto Backup（25MB 配额，注定失败）。回归 `test\media_cache_test.dart` + `test\media_cache_card_test.dart`。
- 开关行别直接 `SwitchListTile(contentPadding: EdgeInsets.zero)` 贴卡片边缘：用 `lib/widgets/settings_switch_row.dart` 的 `SettingsSwitchRow`（自带内边距 + Material 底色；底色不能用 `Container` 的 decoration，否则盖掉水波纹并触发断言）。预设编辑页的三个开关也已换成它（2026-12-12；`subtitle` 可空）。
- **共用骨架只有一份**（`lib/widgets/m3.dart`，2026-12-12）：
  - 整屏详情 / 编辑页用 `M3DetailScaffold`（标题在 AppBar、正文单列限宽、底部操作栏固定）；
  - 就地确认 / 小编辑用 `M3Dialog`（标题 + 副标题 + 可滚正文 + 动作行，尺寸按屏幕现算，**别在页面里再写 `SizedBox(width: 420/560/720)`**）；
  - 提示条用 `M3Note`（`info` / `warning` / `error` / `success` 四档，**实色容器 + 成对前景色**，不叠 alpha、不画半透明描边）；
  - 工具条上的图标动作统一 `M3IconAction`（触控区桌面 40、触屏 48）。
- **对话框只套一层**（2026-12-12 返工）：对话框就用 `Dialog` / `AlertDialog` 一个容器，标题、正文、操作各占一段（`title` / `content` / `actions`）。**不要在 `Dialog` 里再自己拼顶栏、图标按钮或分区底板** —— `SkillDetailDialog` 曾把标题、关闭键、键值表都塞进正文，标题随正文滚走、关闭键跑到了最后一行，与 App 里其它对话框长得不一样。
- **弹窗自己的面就是最外层**（2026-12-13 再次返工，用户："很明显在最外层套了新的容器"）：`SkillDetailDialog` 上一版把 `Dialog(insetPadding: 0)` 当画布，里面又套 `Padding` + `ColoredBox` 换一层底色 —— 弹窗外圈于是多出一圈深色内框，标题、键值表、正文全缩在内框里，别的对话框都没有这一层。尺寸只由屏幕决定（宽 = 屏宽 − 外沿、高 = 屏高 − 外沿 − 键盘），**外沿只有 `insetPadding` 一份**。判据是几何：正文滚动区的左右边缘与弹窗面重合、标题与它同一条 24 的左缘、底栏贴着面的底边（`test\skill_detail_dialog_test.dart` 的「只有一层弹窗壳」）。
- **需要自定义对话框内部时，只组装共用三段**：`title` 用 `M3DialogTitleRow` + `M3DialogCloseButton`，正文留白用 `kM3DialogBodyPadding`，底栏用 `M3DialogActionsBar`；三段之外不许再包 `Column` / `SizedBox` 外套。
- 对话框里页面级 `SnackBar` 仍由页面的 `ScaffoldMessenger` 发（对话框自己没有 `Scaffold`），提示会落在遮罩下面 —— 需要用户看见的反馈放回文内（`M3Note`），或者关窗后再发。

## 4. 文案

适用于界面文案（标题 / 副标题 / 空状态 / tooltip / SnackBar / 错误提示，以及后端回给界面的那一句），代码注释同口径。**2026-11-05 定下的硬约束**。

措辞四条：

- **严谨**：一句只表达一个事实，条件、范围、数量、单位写全（"超过 200MB 不自动下载"，不写"大了就不下"）；不夸大、不绝对化，同一概念全篇用同一个词。
- **通俗**：非本项目的读者也能读懂，短句优先，不省略主语和条件。
- **禁止口头化**：不用语气词、网络用语与梗、夸张和比喻、反问句、颜文字；不写对话体、第一人称叙事和开发过程吐槽。
- **注释只陈述现象和约束**：写清条件与边界，不写原因和归因，注释里不出现"用户"二字；不复述代码字面，不用"这里""上面那个"这类指代。

格式与渲染再按下面几条：

- **一句话说完，不加从句、不套括号**：先给结论再给条件，别写"当……时，如果……则……"；也不许出现 `a:b` / `c;d` 这种话术（`集合详情：宽屏`、`当前模型：X`、`允许 = 直接执行`、`A；B` 都不行）。一句话装不下就拆成两句，别拿分号硬连。
- **用用户熟悉的名词，少用专有名词**：模型、图片、画廊、设置、服务、缓存；别把类名、字段名、内部代号（`run-kit`、`WidgetsBinding`、`AiWorkspaceStore`）直接甩到界面上。必须提的时候，先用一句人话解释它是什么。
- **错误提示同样说人话**：`保存失败，磁盘空间不够。`，不要 `保存失败：ENOSPC`；不要把异常栈 / 内部错误码当正文。
- **先确认渲染器再写格式**：只有会进 `MarkdownText`（聊天正文、蓝图详情）的字符串才能用 Markdown；进 `Text` 的按纯文本写 —— `Text` / `SelectableText` / `SnackBar` / `InputDecoration` 的 label / hint / helper 都不解析 Markdown，`**粗体**`、反引号、`# 标题`、`- 列表` 会原样显示，工具卡结果区与后端回给界面的字符串同理。要强调就用 `Text.rich` / `TextSpan`（`fontWeight: FontWeight.bold`），要排版就用 `MarkdownText`。
- **Markdown 图片只认 `![说明](地址)`**：聊天里的 `media:<画廊 id>` 走缩略图预览、原件看大图并沿用打码，`attachment:<附件 id>` 走附件接口，外链 http(s) 不携带配对令牌；本机路径与 `file:` / `javascript:` / `data:` 不加载，原样显示 Markdown 文本。说明文字同时是图注，加载失败必须保留它；表格给带图片的列至少 180px，容器再窄就让整张表横向滚动，不压扁图片。系统提示 v106 约定模型使用这套写法；改语法要同步提示词版本和 `test/markdown_test.dart`。
- **AI 工作台卡片是受控 A2UI**：`ai_home_state_surface.dart`、`ai_home_tool_surface.dart`、`ai_home_panel_surface.dart`、`ai_home_ask_surface.dart` 各自声明固定目录与组件树，数据只来自 `AiSessionState`、`AiToolCallState`、ComfyUI 轮询结果、待审批列表和提问卡状态，模型还不直接输出 A2UI。所有 surface 共用 `ai_a2ui_host.dart`：组件树只建一次，数据刷新只发 `updateDataModel`；初始化或更新失败必须退回同一份数据的原生视图，不能留空。原生视图与 A2UI 视图必须显示同一份业务数据，业务状态和可写动作只归 Flutter。
- **各卡的分工**：会话状态卡默认收起并只露摘要，标题行、展开/收起、最大高度、滚动和动画归 Flutter 外壳。普通工具卡（技能快照卡除外）由 A2UI 渲染头部、状态、耗时、批准 / 拒绝与展开后的参数、结果、说明；展开收起、审批回调、最大高度与滚动仍由 Flutter 控制。右侧栏的 ComfyUI 状态、实时进度和待审批由 A2UI 渲染卡片内容；外层 `SliverList`、轮询、待审批最多 5 条与固定行高、停止任务与审批回调不动。提问卡（气泡里的 `_AskCard`、结尾提问 `_AskFollowUpCard`、接管输入区的 `_AskComposer`）由 A2UI 组织卡片与操作区；唯一输入位、图片与库记录快照、分页、跳过、历史回放、单题即答与提交状态仍由 Flutter 掌握。提问卡的选项行和输入框保留原生控件，因为 A2UI 基础控件没有编号、选项图、快照预览和现有键位；后续若换基础控件，必须先补齐这些行为再用同一份用例验证。
- **A2UI 测试**：回归覆盖会话状态、普通工具卡、右侧栏三块和三种提问卡确实渲染 A2UI surface，`test/ai_home_test.dart` 还通过 `debugForceA2uiFailure` 验证初始化失败时各卡退回原生视图且内容不丢；「A2UI 数据更新保留本地展开状态，不重画组件树」守住 `updateDataModel` 不重建 surface。
- **可点区域统一用 `AppPressable`**（`lib/widgets/pressable.dart`，`common.dart` 转出）：它自带一层本地透明 `Material` + `InkWell`，统一走主题的 splash / hover / focus 反馈。裸 `InkWell` 的波纹会画在外层底色下面，被 `Container` 等不透明装饰挡住；图片、视频等完全被内容盖住的区域传 `foreground: true` 把反馈叠在内容上方。带内层按钮的行不要打开 `foreground`，避免覆盖层抢走内层点击。底行控件、思考过程折叠行、图片 / 视频格子、提问卡与列表行都遵守这一条；回归 `test/press_feedback_test.dart`（含全仓不再裸用 `InkWell` / `NoSplash`）与 `test/ai_home_test.dart` 的「工作台底行与思考过程的可点区域都有本地透明 Material 按压反馈」。
- **例外只有字面量**：URL、比例（`16:9`）、代码 / 路径 / 键名，按原样写。
- **改文案要同步改测试断言**（不少用例直接 `find.text('……')`），改完跑 `flutter analyze` + `flutter test`；后端回给界面的那句也要一起改，别只改前半句。

## 5. 界面语言只有一种

App 文案本来就是中文，但文本框选择菜单、返回按钮 tooltip 这类**系统文案来自 `MaterialLocalizations`** —— `lib/app.dart` 必须留着 `locale: zh_CN` + `GlobalMaterialLocalizations.delegates`（Flutter 3.50 起来自 `material_ui`，已包含 Cupertino 与 Widgets 两套），少一个就冒英文 "Copy / Select all"。用例 `test/localization_test.dart`。

## 6. 弹出菜单

统一用 `AppMenuButton`（按钮下拉）/ `showAppContextMenu`（右键），页面根部挂 `ContextMenuScope`（`lib/widgets/app_menu.dart` + `context_menu.dart`，`common.dart` 里转出）。**别改回 `PopupMenuButton` / `showMenu`**：它们铺的 `ModalBarrier` 会把整页滚轮和拖动全吃掉（上游 flutter/flutter#90223）。回归 `test/menu_scroll_test.dart`。传 `context` 要用**在 `ContextMenuScope` 里面**的那一个。**弹窗里的右键要自己再挂一个 scope**：对话框在根 Navigator 的 overlay 里，不在页面的 scope 之下（找不到宿主会直接抛）；附件详情就是这么做的（`attachment_preview.dart` + `zoomable_image_view.dart` 的图片弹窗，回归 `test/ai_attachment_preview_test.dart`）。

**筛选条里的选项收进下拉菜单**，用 `common.dart` 的 `FilterMenuButton`（MD3 `Chip` 触发器 + `AppMenuButton` 菜单）：类型 / 状态 / 用途 / 分类 / 排序都是它，选项平铺成一排 chip 会把工具条撑成好几行。单选类菜单选中即收起；「状态」这种多选传 `closeOnSelect: false`，点一项后菜单保留，可以接着点第二项（`MenuItemButton.closeOnActivate` 也必须一起关）。回归 `test/narrow_filter_row_test.dart`（320 / 1600 两档排版）、`test/gallery_pager_ui_test.dart`（类型 / 状态菜单与多选）。

## 7. 大标题与顶栏标题的滚动联动

**2026-11-05 定下的硬约束**：页面顶部有**大标题**时（设置家族、画廊、预设、标签……），这个标题属于**主体内容**；它随内容滚出可视区时，**同名标题要在顶栏里逐渐出现**，滚回顶部时再退回去。大标题滚走而顶栏什么都不显示、或顶栏标题与正文大标题同时出现，都不允许。

**按平台分两套**（用户 2026-11-05 口径）：

- 判据是 `useCollapsingPageTitle`（`scroll_linked_title.dart`：Android / iOS 为真），**不是窗口宽度** —— 电脑窗口拉窄到 900 以下仍是电脑端，不该长成手机的样子；
- **电脑端（Windows / macOS / Linux）**：标题**始终在 AppBar 里**，正文不再放大标题，滚动也不做标题动画；
- **手机端（Android / iOS）**：才用大标题 + 空白 AppBar + 滚动淡入那一套；
- **返回键一律在 AppBar 里**（用户 2026-11-05 口径），用带外圈的 40×40 圆形 `BackButton`；正文的页头不再放返回键。

组件只有一份：`lib/widgets/scroll_linked_title.dart`

- `ScrollTitleProgress`：进度的唯一真源（0 = 大标题完整可见，1 = 完全离开）；
- `ScrollTitleListener`：把**最外层**滚动（`depth == 0`）换算成进度；
- `CollapsingPageTitle`：主体里的大标题，随滚动上移 + 淡出；
- `FadingAppBarTitle`：有 `AppBar` 的页面用它；进度为 0 时**不建**（避免两个同名标题）；
- `FadingTopBar`：真正**没有 `AppBar`** 的页面才用它（浮层、不占布局高度）。

纪律：

- **设置家族（`SettingsScaffold`）必须预留一条空白 AppBar**（用户 2026-11-05 口径）：大标题在正文里滚走，同名标题在这条 AppBar 里淡入，返回键也跟着一起出现；**不要用浮层压住正文**。
- 接入新页面时**只接这一套**，不要再手写 `Opacity` / `setState` 各一套。
- 标题块高度可以按页面微调（画廊 44，其余默认 56），但**判据只能是 `ScrollTitleProgress`**，不要另算一套阈值。
- 回归：`test/scroll_linked_title_test.dart`（顶部只有大标题 / 滚动后顶栏出现 / 滚回顶部收回）。

## 8. 翻页

**2026-11-07 定下的硬约束**（用户："过渡动画会同时显示新旧两页的内容，动画结束后注销旧界面"）：

- 所有"上一页 / 下一页"统一用 `lib/widgets/paged_swipe.dart` 的 `SwipePageView`，**不要**再写 `AnimatedSwitcher` 那种"旧页淡出、新页淡入"的替换器；
- `SwipePageView` 是"目标页码 + `builder(page)`"：拖动时当前页和相邻页**同时在树里**平移（拖到一半就是左右各半页），松手过阈值才提交页码；**邻居页的数据要先备好**，否则 `builder` 返回 `null`，它会保持旧页并请求 `onPageNeeded`；
- 后端分页列表（画廊 / 预设）的相邻页缓存由 `LibraryStore` 负责：`mediaPageData` / `promptPageData` 取缓存，`ensureMediaPage` / `ensurePromptPage` 预取；改筛选 / 排序 / 删除后必须让缓存失效（`_invalidate*Pages`）；
- 大图查看器在 **1:1 时**把横向拖动交给 `SwipePageController`（`ZoomableImageView` 用 `Listener` 读原始指针，绕开 `InteractiveViewer` 的手势竞技场）；放大之后横向拖动只平移画面，不翻页；
- **桌面画廊关掉滑动翻页**（`SwipePageView.swipeEnabled: !_mouseFirst`）：格子本身可以直接拖去组成集合，横向拖动会被格子先抢走。桌面用 `PageBar` 的显式按钮：它是一条**紧凑的浮动胶囊**，依次是「回到第一页 / 上一页 / 第 x / y 页 / 下一页 / 回到最后一页」；页数 ≤ 1 时不占高度。**页码可编辑**：点一下「第 x / y 页」就地变成无边框输入，失焦或回车提交并跳转，平时不显示输入框。画廊的「上传产物」在 AppBar，「导出产物」在搜索栏下方，两者都不占网格与翻页条。手机长按才拖格子，滑动翻页保持开启；
- **多选底栏与翻页条是同一行**（2026-12-08 用户口径"不需要占用两行的位置"）：多选时 `_SelectionBar` 在同一高度里并排放翻页胶囊与批量操作，两态外高都等于 `kPageBarOuterHeight`，所以网格可用高度不变。**桌面窗口无论多窄都保留翻页胶囊**（桌面没有滑动手势）：放不下五个图标时批量操作收进「更多操作」菜单；手机在宽度够时才把胶囊塞进来，更窄时仍可靠左右滑动。**不要再把多选栏挂到 `Scaffold.bottomNavigationBar`**：它会让 body 矮一截，自动每页数量跟着重算，选中第一张时整页突然少一排；
- **自动每页数量按实际网格区域算**：`GalleryPage` 用 `LayoutBuilder` 量出标题栏 / 筛选栏 / 翻页条之后的网格区域，交给 `galleryGridMetricsFor` 算列数与完整行数（选能放下最多格子的列数，格宽夹在 170~230，半排不算），列 × 行同时作为每页请求条数。不要再用"窗口高度减固定值"，也不要为右下角的悬浮按钮预留格位；
- **多选状态不许改变每页数量**：网格高度、列数与请求条数都不该因为"进多选 / 勾第一张"而重算；`test/gallery_pager_ui_test.dart` 的「多选操作与翻页合并成一条底栏」同时钉住页数、底栏高度与翻页可用性；
- 详情页的同批产物必须在 `_load` 时把 `listMedia(collectionId: …)` 返回的**完整 `MediaAsset`** 收进 `_siblingMedia`，否则拖动开始时凑不出相邻那一页；
- 回归：`test/swipe_pager_test.dart`（拖到一半两页都在 / 数据没到不换页）、`test/gallery_paging_test.dart`（相邻页缓存）、`test/media_detail_narrow_test.dart`（看图器拖动翻页 / 动画中两个查看器、结束后只剩一个）。

## 9. 流畅度

改动落在"可能影响流畅度"的那几类时，必须在真跑起来的应用上量帧耗时，判据是长帧而不是平均帧率。工具、接线顺序与回落路径见 [`perf-measurement.md`](perf-measurement.md)。

## 10. 分区底色（2026-11-14 建立，2026-11-16 补齐深浅规则）

**层次用底色明度表达，不画分隔线、不用 elevation**。规则分两层：

① **壳层永远在正文后面**：`navigation`（窗口最外圈的导航栏）比正文暗 —— 浅色 `High`、深色 `Lowest`。浅色原先取 `Low`（96 对 98，对比度约 1.05），2026-12-21 用户报"浅色下导航栏与其他区域颜色分不开"，改为 `High`（92 对 98，约 1.17，跨过 `minSeparation` 门槛）。深色里比 `surface` 更暗的容器只有 `Lowest`（4 对 6），这是 M3 给的余量上限；深色观感无问题，保持不动。

② **面上的角色按"离正文的步数"**，两套主题的步数**相同**，方向由配色方案自己的容器序列给出（浅色的 `surfaceContainer*` 比 `surface` 深，深色的比它亮）：

| 角色 | 离正文 | 浅色 | 深色 |
| --- | --- | --- | --- |
| `navigation` | 后面两档（永远更暗） | `High` | `Lowest` |
| `band` / `sidebar` | 1 步 | `Low` | `Low` |
| `fill` | 2 步 | `Container` | `Container` |
| `raised` | 最远一步（永远更亮） | `Lowest`（白） | `High`（卡片档） |
| `content` | 0 | `surface` | `surface` |

浅色的 `raised` 是唯一反着走的一档：容器序列里没有比 `surface` 更亮的面，只有白，所以它只比页面亮约 1.03 —— **必须补一条 1px 描边**；深色 `High` 对页面约 1.30，**不画线**（描边会把卡片画成表格）。所以"要不要描边"是**按对比度算出来的**（`AppSurfaces.raisedBorder` / `needsBoundary`），不是按 `brightness` 写死的。

- 角色只在 `lib/core/theme.dart` 的 `AppSurfaces` 里定义，页面不要再各写 `surfaceContainerX`：
  - `navigation` —— 一级导航（`HomeShell` 侧边栏 / 手机底部导航）；
  - `band` —— 工具条（搜索、页签、筛选条的整条；贴底的多选操作带也走它；翻页条不是它，见下）；
  - `sidebar` —— 与正文并排的二级面板（会话列表、设置分类栏、集合详情）；
  - `content` —— 正文底；
  - `raised` —— 浮在页面上的面：卡片、对话框、菜单、底部面板、搜索条、横幅；
  - `fill` —— 嵌在面里的那一层底：分组容器、代码块、元信息小格、缩略图占位；
  - `inputFill` —— 输入框自己的底：浅色固定取 `Lowest`（白），深色同 `fill`。
- **输入框浅色一律白底，深色保持 `fill`**（2026-12-22 用户反馈"浅色模式下输入框内应该是白色"）：主题的 `inputDecorationTheme.fillColor` 走 `AppSurfaces.inputFill`；浅色未聚焦的 `border` / `enabledBorder` 走 `AppSurfaces.inputOutline`（`outline` 一像素），深色不画线。白底压在白卡上只能靠描边看出输入区，所以浅色既不能再沿用 `fill` 的染色底，也不能省掉这条线。页面里的 `TextField` 不再各写 `fillColor` 或边框色；嵌在 `fill` 选项行里的无边框自答输入（提问卡与接管输入区）把外层 `Material` 改取 `inputFill` 并补 `inputOutline` 描边，`TextField` 本身设 `filled: false` 与 `enabledBorder: InputBorder.none`，避免内层被主题填成白块。AI 工作台底盘仍取 `fill`：浅色白输入框在染色底盘上沿用 `inputOutline`；深色两者同为 `fill`，那一处改用 `dividerColor` 描边（与同一排 44 高的描边控件同色），否则未聚焦时整块平板、看不出输入框从哪开始。
- **相邻两块必须不同档**；隔了一层的两块可以回到同一档。
- 浮层（菜单 / 下拉 / 右键菜单）另有 `floatingBorder`：它可能正好压在另一张同色卡片上，**两套主题都给描边**，不走"差够就不画线"。
- 页面上画"浮起来的一块"用 `AppSurfaces.raisedBox(theme, borderRadius: …)`，一次把颜色和该有的描边给全；`BoxDecoration(color: …)` 手写十有八九会漏描边。
- **工具卡不画边界**（2026-12-23 用户要求"浅色模式下工具调用不应加边界"）：工具调用嵌在助手气泡里，A2UI 的 `ToolCardShell` 与 A2UI 不可用时的原生壳都调 `AppSurfaces.raisedBox(theme, borderRadius: …, bordered: false)`，底色仍是 `raised`（与助手气泡同档），深浅两套都不画线。浅色下气泡自身仍保留 `raisedBorder`，气泡里的工具调用只是同底色的内容块。回归：`test/ai_home_test.dart` 的「工具卡在浅色与深色下都不画边界」与「A2UI 退回原生工具卡时同样不画边界」、`test/theme_surfaces_test.dart` 的「raisedBox 默认描边，bordered:false 两套主题都不画线」。
- **嵌在 `raised` 面里的提问卡用 `AppSurfaces.nestedBox`**（2026-12-12）：`raisedBox` 的描边是按"卡对页面"的对比度算的，卡片与父面同色（例如提问卡嵌在助手气泡里，气泡也是 `raised`）时它永远算出"不用画线"，深色下就真的没有边界 —— 用户报"提问卡片需要外部边界，之前有，某次改动被删了"就是这一条被删之后的现场。`nestedBox` 是**底色退到 `fill` + 一定画一条 `floatingBorder`**，不靠父面碰巧不同色。提问卡与结尾提问的记录卡都用它（工具卡按上一条处理，不走 `nestedBox`）；回归 `test/ai_ask_question_test.dart`（"提问卡自带外部边界：底色与气泡不同 + 有描边"）。
- **桌面设置**（`SettingsDesktopShell`）：左侧 264 宽的分类栏只有大项主标题（图标 + 一行字，没有副标题），用 `sidebar` 档；右侧正文 `content` 档。分类项高 44，比右侧 56 的 AppBar 矮一档；左栏顶部的「设置」直接复用 `appBarTheme.titleTextStyle`，与右侧页标题同字号。点分类只换右边；**设置搜索页也 push 进当前分类的右侧 Navigator**，不盖住分类栏，搜索结果同样只替换右边。次级页由右侧自己的 `Navigator` 承接。右侧正文按**自己这一格的宽度**排版（`MediaQuery` 改成 pane 宽度），窗口 900 宽时正文按窄版排，不硬撑宽版。
- **NSFW 与产物缓存归「偏好」**：概览只回答"库里有什么"（库统计、导出），内容策略不在概览里摊开。
- **画廊 / 预设 / 标签**的搜索 + 筛选条是 `band` 档；列表与网格回到 `content` 档；卡片 / 集合面板用 `raised`。`PageBar` 是**一条浮起的紧凑胶囊**（`raised` 档 + 大圆角），只占它自己的宽度，不再是一条铺满的 `band` 工具带；不要再改回整条底色。
- 画廊的主操作分工：**上传产物在 AppBar**（加内容进来，属于全局动作），**导出产物在搜索栏下方**（把内容带出去，和筛选 / 排序同一区）。两者都不进网格、不进翻页条。
- 回归：`test/theme_surfaces_test.dart`（角色 ↔ 步数、凹槽比面板更远、描边按对比度算、菜单 / 底部面板都走同一角色、浅色输入框纯白且带 outline、深色沿用 fill 且不画线）、`test/ai_home_test.dart`（AI 工作台深浅输入框底色与可见边框）、`test/settings_layout_test.dart`（分类栏与正文两档底色、900 宽逐项不溢出）、`test/settings_desktop_shell_test.dart`（次级页留在右侧、切分类保留各自路由栈）。

## 11. 多窗口（2026-11-29 建立）

**桌面端把"看内容"的页面放进独立原生窗口，主窗口留在列表上不动**。用户原话："可以调用 flutter 的新特性独立打开窗口，然后拆分桌面端的预览详情页到新窗口。"

- 唯一入口是 `lib/pages/detail_window_manager.dart` 的 `DetailWindowManager`，页面里**不要**自己 `WindowController(...)`：
  - `openMediaDetail` / `openPromptDetail` / `openPromptEdit` / `openWorkflowBlueprint` 四个口子；
  - 同一个 key（如 `media:2074`）只开一个窗口，重复点不会叠窗口；窗口已打开但被压在后面、最小化或最大化时，再次点同一入口会把它叫回前台且不改变最大化状态，不是新开一扇、也不是没反应。Windows 上走 `comfyhub/window` 的 `bringToFront`（可选 `handle`，原生 `BringWindowToTop` + `SetForegroundWindow`，仍被前台锁拒绝时沿用标题栏点击兜底）；不使用 SDK 的 `WindowController.activate()`，它只发 `SW_RESTORE`，对已可见普通窗未必取得前台且会把最大化窗还原；
  - 调用方一律写成"支持就开窗、否则退回 `Navigator.push`"（模板见 `gallery_page.dart` 的 `_openDetail`）。**手机端永远走 `Navigator`**：`supported` 判据只在 Windows 为真。
- 窗口里的页面是**全新 widget 子树**（自带 `MaterialApp`），主题由 `AppTheme.build` 按当前偏好现算，所以外观与主窗口一致；共享状态（`LibraryStore` / `NsfwStore` / `SettingsStore`）通过 `MultiProvider.value` 传进去，两个窗口看到的是同一份数据。
- `DetailWindowHost` 必须挂在 `MaterialApp.builder` 里（见 `app.dart`）：它把每个 `Window` widget 渲染到各自的原生窗口，在**主窗口里不可见**。删掉它，窗口会建出来但永远空白。
- **建窗失败必须说出来，并退回应用内打开**：`WindowController` 在 Windowing 未启用时抛 `UnsupportedError`，异常没人接的表现就是"点了没反应"。`_openWindow` 已经接住它，弹 `SnackBar` 并把原因追加到 `<根>\.run\dart.log`（Release 下 `debugPrint` 是空的，只能靠这个文件查）。
- **窗口位置默认按窗口类型共用一份记忆**（不需要也不能在设置里开关）：主窗口和每类详情窗口（`media` 画廊详情 / `prompt` 预设详情 / `prompt-edit` 新建·编辑预设 / `blueprint` 蓝图详情 / `ai-skills` / `ai-memory`）各记一份普通状态下的位置与大小，不按每条内容各记一套，落在 `<工作区根>\app-support\window-geometry.txt`，不占 `SettingsStore`。主窗口启动时在建窗后、`Show` 前还原；详情窗口由 `DetailWindowManager` 在真实的 `_openWindow` 流程里（建出 controller 之后、加入窗口宿主之前）通知原生侧还原并开始监听，有记录就还原、没有记录就居中到主窗口所在显示器。**候选位置已经被同类型窗口占着**时（比左上角，2 物理像素容差）才按 40 逻辑像素一档往右下错开，直到空位；没被占就不让（不是按已开窗口数盲加偏移）。只是这样错位摆放、用户没拖过也没缩过的窗口，保存时不写回共享记忆，所以反复开关窗口不会让记忆一路往右下漂。类内某扇被用户拖动 / 缩放后，它的外框成为该类新的共享记忆。还原 / 摆放时夹到当前显示器工作区（防换屏 / 改分辨率后窗口跑到屏幕外），最小 360 逻辑像素；保存的是 `GetWindowPlacement` 的还原外框，不会把最大化 / 最小化时的矩形记下来。原生实现：`windows/runner/window_geometry.cpp`、`window_channel.cpp`（`restoreWindow` 收 `stepX/stepY/avoid` 并返回摆好的 `{x,y,width,height}`，`saveWindow` 收可选 `placed` 并返回此刻外框）；Dart 入口：`lib/core/window_geometry.dart`（`WindowGeometryStore.restore/save` 返回 `WindowBounds?`）。
- ⚠ **这个功能要求 Flutter `master` 分支**：stable 上 `windowingFeature` 的 `available` 为假，`flutter config --enable-windowing` 会被静默忽略。排查顺序写在 [`environment.md`](environment.md) §1 的"Flutter 必须用 master"一行。
- 回归：`test/detail_window_manager_test.dart`（平台判据、`closeAll` 幂等、最小化 / 普通 / 最大化 / 已在前台四种状态下再次打开的聚焦行为，以及已打开但不在前台的窗口走原生通道且保留最大化）。**真正的建窗只能在 `flutter run -d windows` 上手验**：用例跑在 VM 里没有 `WindowOwner`，测试全绿不代表窗口弹得出来 —— 2026-11-29 就是这么在 stable 上"测过了、其实开不出窗口"。

## 12. AI 工作台输入区

- **底行只放能操作的控件**（附件 / 权限档 / 模型 / 思考强度 + 发送）。纯展示的统计走**输入区最底部独立的 DSH 风格统计条**（`lib/widgets/ai_composer_stats.dart`）：左边是「轮 / 步 · tok/s」与「总 token · 缓存命中」两枚按钮，右边是上下文占用环；每个按钮各自点开详情面板，同一时刻只开一个，点外面或 Esc 关闭。可用宽度 < 480 时两枚胶囊只留图标（详情仍完整），320 宽不许溢出。**手机端 / 窄屏（`compact`）要把统计条按钮放大到 ≥44 的命中区，图标和上下文环同步放大**，不能再留 30px 的小目标；手机宽屏（可用宽度 ≥480）也保留放大的命中区（2026-12-20 用户要求）。统计按节点实时刷新：模型节点结束发 `usage.updated` + `stats.updated`，工具节点结束再发 `stats.updated`，不等整轮收尾；上下文占用取最近一步的输入 token，不拿多轮累计值冒充。
- **底行的文字密度按「整行可用宽度」统一判定**（2026-12-20 改用统一顺序）：生成中右侧的「停止 / 排队发送」也是同一套压缩步骤，不能按窗口阈值另切或先扣除固定文字宽。压缩顺序（先压谁）是 **权限档 → 思考强度 → 模型选择 → 排队发送 → 停止**：「排队发送」先走 `排队发送 → 排队 → 图标`，然后才轮到「停止」走 `停止 → 图标`；两枚的优先级都排在模型选择之后。生成中两枚按钮从左到右是 **排队发送（描边，次要动作）→ 停止（实心主色）**；未生成时「发送」按钮宽度固定，不参与压缩。默认启动分辨率 1440×920 的实测：整行 900，不生成与生成中**都必须排成一行**（2026-11-19 用户截图：生成中折成两行，根因就是判据拿整行 900 比门限）。
- **位置不够时先让徽标、不让文字**：能力徽标只是"能力缩写"（tooltip 里一直有全称），而「自动允许（无需批准）」这类限定词丢了就看不出档位的范围。所以徽标单独一个门槛（全称档门限 + 每枚 40 × 枚数）。
- **控件宽度要有上界**：模型名 240 封顶（`_ModelPicker.maxNameWidth`，超出省略号，三档都挂 tooltip 看全文），否则一个 `…-preview-2026-01` 级别的名字就能把整排顶到折行。生成中的操作组不再用 `Wrap`，而是单行 `Row` + 可收缩省略的模型名（`shrinkToFit`），保证「停止 / 排队发送」已按上一条压缩后不会因为运行时字体略宽就折成多行；未生成时的 `FilterChipRow`（`Wrap`）只留作"窗口小到连图标档都放不下"的最后一道保险。
- **输入区上方的提示横幅最多三行**：超出用省略号，悬停（tooltip）看全文。横幅是"顺带提示"，正文里可能带着一整段生图提示词（排队提示 / 跳过提示），照抄进来会一路把输入区顶掉大半屏（2026-11-19 用户报）。唯一例外是**附件准入阻断清单**：每条都要用户自己处理，不截断。
- **附件托盘里的移除按钮压在缩略图自己的角落**（2026-12-13 用户报"取消按钮过于靠外"）：它是 92 见方格子里的一枚 24 见方按钮，`top/right` 取 **3**，不许再用负偏移悬到格子外面（会盖到相邻附件，也容易被输入区上沿裁掉）；压在图上必须自带深色圆底，否则白图标在浅色照片上消失。判据是几何：按钮矩形必须落在缩略图矩形内（`test/ai_attachment_test.dart` 的「托盘的移除按钮压在缩略图里」）。
- **检查器里的多行文本不设行数上限，文本类内容给复制按钮**（2026-12-13 用户要求）：蓝图详情的参数值、注释正文、面板里展开的编辑框（`maxLines: null`）都按完整内容显示，长文由整页滚动承接 —— 截成 3 / 6 / 10 行等于让人看不到自己写了什么。提示词、注释这类"拿去别处用"的内容在分区标题或值右侧给一枚 `Icons.copy_rounded`（tooltip「复制参数值 / 复制注释正文」，点完 SnackBar 回执 `已复制`），只对字符串参数出现，布尔与下拉候选不长按钮。
- **提问卡选项里的库记录快照只露一行入口**（2026-12-23）：选项指向本机库记录（角色卡 / 画风卡 / 常规预设 / 工作流配方 / 画廊产物）时，`_AskCardSnapshotPreview` 只显示种类图标、`种类 · 名字`（单行，超长省略并在悬停提示里给全名）和打开详情图标。正文和示例图不进选项行，点入口在只读详情弹窗里查看；详情里的正文不截断，示例图按真实宽高比显示（`AspectRatio(width / height)`，缺尺寸才用 `BoxFit.contain` 的 1:1 兜底）。回归：`test/ai_ask_question_test.dart` 的「选项指向库记录：只露一行入口，点入口看详情不算作答」与「选项库记录快照：入口卡不铺正文和示例图，详情里完整展示」。
- **`@` 菜单等卡片入口的示例图**（2026-12-20 用户要求）：`@` 菜单（桌面内嵌面板与手机底部弹层）的卡片列表项直接展示示例图，点选的 chip 详情与发送后的 mention 详情也展示同一份示例，每张按库里的真实宽高比放进容器，**不许框死成 1:1 裁切**；`@` 菜单的画廊产物预览及详情（`showGalleryMediaMentionDialog`）同样按真实比例显示，详情图片不再固定 `200×200`。回归：`test/ai_home_test.dart` 的「@ 菜单有示例图的卡片…」与「@ 画廊产物…」。
- **`@` 菜单的示例预览默认放在列表项右侧，最多 3 张**（2026-12-20 用户要求）：列表项左边是图标 / 标题 / 摘要，示例缩略图默认在右侧；只有分给正文的空间不足 160（窄界面或预览太宽）时才落到文字下方。列表最多显示 3 张，超出的在第三张右侧放 `+n` 提示，不再把所有示例堆在列表里。每张缩略图点一下直接打开工作台的大图查看器（`showImagePreview`），不能顺带触发选中卡片 / 画廊产物；点标题才选中。展开详情与发送后的 mention 详情仍展示全部示例，不受列表 3 张上限影响。桌面内嵌面板与手机底部弹层共用 `_AiPickerListRow`。回归：`test/ai_picker_preview_test.dart`。
- **大图查看器弹窗按图片真实比例收紧**（2026-12-20 用户要求）：旧实现把高度固定为窗口 86%、宽度跟着窗口宽度，竖屏里看横图上下留下大片黑边。现在 `imagePreviewViewportSize` 把图片按自身宽高比放进可用框：宽图按可用高度换算出对应宽度，高图先吃满高度，超宽图宽度到 86% 上限后高度按比例缩；查看器视口与图片同比例，`BoxFit.contain` 正好铺满、没有黑边。没传 `imageSize` 的入口（附件、Markdown 图片等）在解码回调拿到真实尺寸后自动收紧，回调里的 `setState` 挪到帧后，避免 build 期间标脏。回归：`test/image_preview_dialog_test.dart`。
- **窄窗口历史记录抽屉最多占窗口宽度 75%**（2026-12-20 用户要求）：宽度由 `aiHistoryDrawerWidth` 现算，不超过 304（M3 默认）也不超过窗口的 `kAiHistoryDrawerMaxWidthFraction = 0.75`；最小窗口 360 宽时抽屉 270，右侧留出 90 宽的遮罩区供点击关闭，不能再用默认 304 把出口挤到只剩 56。抽屉限宽后内容仍不能溢出。回归：`test/ai_home_test.dart` 的「窄窗口历史抽屉按窗口 75% 限宽…」与「360 宽历史抽屉最多 270…」。
- **超长提问默认收起 3 行**（2026-12-21）：后端已把新提问限在 500 字以内并拒绝退化重复；界面 `_AskQuestionHead` 对超过 180 字的问题默认只显示 3 行 + 「展开全文 / 收起」，防止旧数据 / 其他客户端写进来的超长问题（真库出现过 1996 字）铺满屏幕。普通问题不多画按钮。回归：`test/ai_ask_question_test.dart` 的「超长问题默认收起 3 行，点「展开全文」能看全」。
- **会话主体有显式的快速轮次导航**（2026-12-20，参考 DSH 的 turn rail）：按「一条用户消息开启一轮」分段（开头直接是助手消息也作为第 1 轮），消息区左右各留 `kAiQuickNavGutter = 44`，左侧 `12 + 28 + 4` 放固定间距（12）刻度轨道，右侧留同样 44 保持左右对称；少于两轮时不画轨道但留白不撤销，避免第二条消息出现时正文宽度跳变。轨道可点击 / Tab 聚焦跳转，悬停或聚焦显示该轮提问与回复摘要预览，当前轮按视口上方 22% 判定并加粗；轮次太多时在限高 420 内独立滚动，两端渐隐。跳转先由 `ExtentCachedListViewController.jumpToIndex` 按高度缓存估算偏移直接跳，目标条目建出来后用 `Scrollable.ensureVisible` 对齐到视口上方 5%，未测条目较多时逐帧随实测收敛。回归：`test/ai_home_test.dart` 的「会话主体快速导航…」。
- **音频播放器的音量控件与播放进度同一行**（2026-12-20 用户要求）：音量静音按钮 + 小滑块排在进度条右侧，不另起一整行；窄宽度下再收紧时间文字与滑块宽度，但 320 / 360 宽仍保持同一行、不溢出，进度条仍保留可拖动宽度。回归：`test/audio_player_view_test.dart`（「播放图标用 onPrimary…」与「360 / 320 窄屏：音量与进度条仍在一行，不溢出」）。
- 回归：`test/ai_home_test.dart`（三档密度 / **默认 1440×920 生成中仍是一行** / 360 与 320 宽不溢出 / 统计条在底行下面单独一行、左右与输入区对齐）、`test/ai_composer_stats_test.dart`（三个读数各自弹详情 / 互斥 / 点外与 Esc / 窄列图标 / 手机与窄屏 44 命中区 / 无数据不伪造）、`test/ai_composer_sending_layout_test.dart`（生成中 `排队发送 → 排队 → 图标`、`停止 → 图标` 的压缩顺序与整排单行）、`test/ai_usage_realtime_test.dart`（`usage.updated` / `stats.updated` 先于 `message.completed` 刷新，切会话不丢）、`test/ai_queue_test.dart`（排队提示只取短摘要，队列里的完整正文一个字都不少）、`test/ai_attachment_test.dart`（提示横幅 `maxLines == 3`）。

## 12.1 AI 工作台消息区滚动（2026-12-12 用户定稿）

- **不做按锚点的自动补偿**：用户在哪儿停下来，视口就在哪儿。懒构建的 `maxScrollExtent` 是估出来的，"把 `pixels` 补到 `新 max − 锚点`"就是在跟用户抢位置（现场：往上拉 40px 后离末尾 68px，一次重估补回 48px）。`_StickyScrollController` 只负责把偏移通知转给贴底判据，**不改偏移**。
- 程序只会做两件事：贴底时跟随新内容（帧后 `jumpTo`，见下一条）、换会话时落到底（`_settleToEnd`）。
- **收起的思考过程预览固定只占一行**（2026-12-19 用户要求）：`maxLines: 1` + `TextOverflow.ellipsis`，生成中仍取末尾、结束后取开头。两行折行会让容器高度随流式增量在 1 / 2 行之间跳，看起来像预览一直在抖动；回归 `test\ai_chat_perf_test.dart` 的「收起的思考摘要：始终一行，装不下用省略号」与 `test\ai_tools_ui_test.dart` 的 `(b2)`。
- **消息内相邻内容块之间不叠加外部间距**（2026-12-20 用户要求先收紧最后一段思考，2026-12-21 用户要求取消不同内容之间的大空档）：`_ReasoningPanel`、工具卡、提问卡、正文、引用条、环节组之间不再用外层 `Padding` / `margin` 叠出块间空档，只保留各自内部的按压区与卡片内边距；工具卡的 A2UI 外壳是唯一卡壳，`_ToolCallCard` 不再在它外面重复包一层 padding / margin。例外：会话末尾的追加式提问卡（`ask_follow_up`）是正文后的独立作答入口，顶部保留 6px 间距，避免卡片描边贴住最后一行正文（2026-12-22 用户反馈）。`kMessageExtentRenderVersion` 同步加一，避免复用旧高度。回归 `test\ai_reasoning_final_spacing_test.dart`、`test\ai_follow_up_test.dart`。
- **贴底跟随用帧后 `jumpTo`，不用动画**（2026-12-14 用户报"对话触底，内容刷新时没有自动保持触底"）：旧实现帧后 `animateTo(末尾附近)`，而 `_onScroll` 靠"偏移往哪边走"补方向 —— 跟随动画每走一帧 `pixels` 都在变大，被当成"用户往上拉"，**跟随在动画第一帧就把自己关掉**，之后每段增量都不再跟。现在与展开的思考详情（`_StreamingReasoningState._followIfAtBottom`）同一套：贴底只认 `max − pixels ≤ 1.5`，跟随是帧后 `jumpTo(maxScrollExtent)`，没有动画帧可以误判；懒构建的估算抖动靠"偏移没变就不算用户动作"挡掉。回归 `test\ai_chat_perf_test.dart` 的「贴底时流式不断刷新」。
- 例外只有两个，都是"去看新的"：**换了会话**（`_resetScrollForConversation` 直接落底）与**插进了新气泡**（用户刚发的那条 / 上一轮刚落库的回复，即使视口被翻上去过也回到底部）。
- 高度缓存防跳（2026-12-15）：`ExtentCachedListView` 不再让总长随"当前已建子项平均高度"跳；缓存命中后长会话拖动总长不变。第一次进入新的宽度 / 字号 / 渲染版本时，未测消息仍按已知均值兜底，会在滚动中随实测收敛 —— 这是懒构建不能同时拿到"精确总长"的固有限制。高度缓存是每台设备本地的纯布局估算，落应用支持目录的可丢弃文件，不进会话库、不进跨设备同步；阅读锚点补偿只在静止时、针对完全位于视口上方的已建子项做。

## 13. AI 工作台右侧栏（2026-12-08 建立）

**只有"会自己变"的块常驻右侧栏**；静态资料各占一张卡片，卡上只放计数与跳转按钮。

- **名称是「工作台信息」**（2026-12-22）：顶栏菜单入口、侧栏标题与文档统一用这个名字。内容含待审批、实时进度、会话状态、ComfyUI、Skills 与长期记忆，不再用含糊的「上下文与状态」。
- **侧栏标题字号比正文标题大一档**（2026-12-23 用户要求"字号稍微改大"）：`_ContextSidebar` 的「工作台信息」用 `titleLarge`（19、w700），原来的 `titleMedium` 是 16、w600；常驻右栏与窄屏抽屉共用这一个标题，标题行仍高 48，关闭按钮位置不变。回归：`test/ai_home_test.dart` 的「右侧栏标题「工作台信息」比正文标题大一档」。
- **窄屏下仍表现为右边栏**（2026-12-22）：第三栏铺不开时（< 1200px）用 `Scaffold.endDrawer` 从右侧滑出，不再用底部 Sheet —— 铺满整屏高度、贴右、用 `sidebar` 底色，与常驻右栏共用 `_ContextSidebar` / `_ContextPanel`，标题行在抽屉里带关闭按钮，卡片、轮询与已有 / 新增的卡片拖拽行为只有一份。抽屉宽度沿用拖动记住的宽度，并不超过窗口的 75%（`aiContextDrawerWidth`），给左侧遮罩留出可点击的关闭区；关闭时 Flutter 不构建正文，面板不轮询。900~1199px 与手机同一形态。回归：`test/ai_home_test.dart` 的「900~1199px：第三栏铺不开，但 Comfy 状态仍然可达」「窄屏：从屏幕右 16% 带内向左滑，唤出「工作台信息」」「窄屏：工作台信息抽屉在 320 宽不溢出，关闭按钮收起后不再构建」。
- 常驻：跨端待审批、实时进度、会话状态、ComfyUI 状态（**5 秒静默轮询** —— 连通性会自己变，此前只在打开时拉一次，用户报"状态不更新"）。模型能力不重复占右侧栏：模型选择器里已显示当前模型的能力徽标，设置里可查看完整声明（2026-12-20 用户定稿）。
- **卡片按重要性自上而下排**（2026-12-20 用户要求"把重要的东西放在上面"）：跨端待审批（要人立刻动手）→ 实时进度（有活动才出现）→ 会话状态（当前任务 / 计划）→ ComfyUI 状态 → `Skills` → `长期记忆`。回归：`test/ai_home_test.dart` 的「右侧栏按重要性排序」。
- **卡片可以拖动改顺序**（2026-12-22 用户要求）：每张卡标题左侧有拖动把手（`ReorderableDragStartListener`），只由把手接手势，刷新 / 跳转按钮与正文不被拖拽抢走；顺序存进 `SettingsStore.aiContextCardOrder`（`comfyhub.aiContextCardOrder`）。按状态才出现的卡片（待审批 / 实时进度）隐藏时保留它在完整顺序里的位置，不会因为一次拖动被挤到列表末尾；未知 id、重复 id 在 `SettingsStore.load` 时清掉，新卡片补在默认位置。回归：`test/ai_home_test.dart` 的「右侧栏卡片可拖动改顺序并写入偏好」「右侧栏卡片顺序从偏好恢复，未知 / 重复项会被清掉」。
- **窄屏两侧栏都能从屏幕边缘滑出来**（2026-12-20 用户定稿）：在屏幕左 / 右 **16%**（`kAiEdgeSwipeZoneFraction`）带内起手，向内横滑至少 32 逻辑像素（`kAiEdgeSwipeMinDistance`）就唤出对应侧栏 —— 左边是会话列表抽屉（`openDrawer`），右边是「工作台信息」右侧栏抽屉（`openEndDrawer`）；900~1199px 只有右边可滑（左侧常驻），≥1200px 两侧常驻、不挂手势。菜单 / 抽屉按钮入口照旧保留。实现走 `EdgeSwipeDetector`（`RawGestureDetector` + 只对带内起手注册的 `HorizontalDragGestureRecognizer`），**不盖透明点击层**：边缘里的点击、纵向滚动、文字选择与横向滚动列表仍由原来的控件赢得手势；只认触摸 / 手写笔，鼠标拖动不算。回归：`test/ai_home_test.dart` 的「窄屏：从屏幕右 16% 带内向左滑…」「窄屏：右缘带外、反方向、竖向滑动…」「窄屏：从屏幕左 16% 带内向右滑…」「窄屏：左 16% 带外起手不打开抽屉；抽屉按钮的点击仍然有效」「900~1199px：右侧栏没铺开时，右缘横滑…」。
- **两张资料卡片，各开各的窗口**：`Skills` 与 `长期记忆` 各一张卡（`ai-panel-card-skills` / `ai-panel-card-memory`），右侧一个 `open_in_new` 跳转按钮（key `ai-skills-open` / `ai-memory-open`）。**卡片不展开、不铺列表**（2026-12-08 用户定稿）；窗口走 `DetailWindowManager.openAiResources(context, section: …)`（`AiSkillsPage` / `AiMemoryPage`），与主窗口共享同一个 `AiWorkspaceStore`；不支持多窗口时退回 `Navigator.push`。
- 为什么不在侧栏铺列表：Skills 可达数十条、长期记忆上限 100 条，铺开会把实时块挤下去。
- 长期记忆页支持**逐条编辑**：列表按展示口径剥掉 `- ` 与日期前缀；编辑框里给的是**原始行**（`- [日期] [等级] 正文 [证据: …]`），保存走整篇 `PUT /api/ai/memory`（后端没有"按行改"的接口），所以其它条目必须原样带回去。另有搜索、批量删、加一条、整篇编辑。
- **「待复核」**（2026-12-23）：列表上方一枚 `SegmentedButton`（key `ai-memory-review-toggle`），「全部 / 待复核」。待复核页列 AI 写过、用户还没确认的条目：每行是**日期、内容、证据**与「确认」「删掉」两个动作；**不写**"这是 AI 记的、还没核过"这类话，也不显示来源 / 确认字段。确认走 `POST /api/ai/memory/confirm`（下标与 entries 同序），确认后条目离列并从此受 AI 不可 `supersedes` 保护。老 `[推测]` 条目也在这里等用户决定（不自动删）。回归：`test/ai_tools_ui_test.dart` 的 `(a3d)`。
- 页内提示条（SnackBar）要抬到「再加一条 + 添加」那一行上面（`margin.bottom = 72`），否则保存后的提示会挡住下一次点击。
- **每张卡的标题行走同一套 `M3TitleRow`**（2026-12-12 用户报"顶部没有按钮的卡要对齐，最下面状态的刷新按钮位置不对"）：行高恒定 34，右侧动作占同一格（`M3IconAction.compact` = `iconSize + 10`），所以没按钮的卡也一样高，会话状态的刷新按钮与上面几张落在同一条右边缘。
  - `M3TitleRow` 里标题与小字都按**内容宽度**排（`Flexible(flex: 0)`）：给它们弹性，`Spacer` 只能拿到剩余的一部分，右侧按钮就贴不到卡片右缘（实测缩了 10.4）；放不下时 `Spacer` 归零、`Text` 自己省略。
  - 回归：`test/ai_home_test.dart`（"右侧栏卡片标题行等高，刷新与跳转按钮同一列"：四张卡的标题离卡顶偏移相同、四个按钮右缘相同）。
- 回归：`test/ai_home_test.dart`（两张资料卡与其它卡同底色、自上而下不重叠）、`test/ai_tools_ui_test.dart`（a / a2 / a3 / a3b / a3c / a3d：卡片只显示计数、窗口页里的搜索删除、逐条编辑保留日期与证据、待复核确认与删掉）、`test/windowing_env_test.dart`（入口判 `DetailWindowManager.supported`）。
