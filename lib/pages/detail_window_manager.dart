// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async';
import 'dart:io' show Directory, File, FileMode, Platform;

import 'package:flutter/src/widgets/_window.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../core/settings_store.dart';
import '../core/system_accent.dart';
import '../core/theme.dart';
import '../core/window_geometry.dart';
import '../models/models.dart';
import '../state/ai_workspace_store.dart';
import '../state/library_store.dart';
import '../state/nsfw_store.dart';
import 'ai_memory_page.dart';
import 'ai_skills_page.dart';
import 'media_detail_page.dart';
import 'prompt_detail_page.dart';
import 'prompt_edit_page.dart';
import '../widgets/workflow_blueprint_page.dart';

/// 桌面端多窗口管理：在独立原生窗口中打开详情页。
///
/// 利用 Flutter 3.50 的 Desktop Windowing API（`WindowController` + `Window`），
/// 详情页不再 `Navigator.push` 覆盖主窗口，而是在一个新的原生窗口中打开。
/// 主窗口保持当前页面不变，详情窗口可以独立调整大小、移动、关闭。
///
/// 所有窗口共享同一个 widget 树和状态（Provider），所以 LibraryStore /
/// NsfwStore / SettingsStore 的变更在所有窗口中都实时可见。
///
/// 支持独立窗口的页面：
///   · 产物详情（MediaDetailPage）
///   · 提示词/预设详情（PromptDetailPage）
///   · 新建/编辑预设（PromptEditPage）
///   · 工作流蓝图（WorkflowBlueprintPage）
/// AI 工作台里可以独立开窗的两份资料（各一张侧栏卡片、各一个窗口）。
enum AiResourceSection { skills, memory }

/// 用例专用：替换 `_openWindow` 里真正建原生窗口的那一步。
///
/// VM 里没有 WindowingOwner，`WindowController(...)` 建不出窗口；注入一扇假
/// controller，才能把真实的开窗流程（还原位置、监听、关窗保存）走一遍。
typedef DebugWindowControllerFactory = WindowController Function({
  required String title,
  required Size size,
  required WindowControllerDelegate delegate,
});

class DetailWindowManager {
  DetailWindowManager._();

  /// 是否强制启用多窗口（测试用）。`null` = 按平台自动判断。
  static bool? debugSupported;

  /// 用例专用：替换建窗；`null` 时走正常的 `WindowController(...)`。
  @visibleForTesting
  static DebugWindowControllerFactory? debugWindowControllerFactory;

  /// 已打开的窗口（key → controller）。
  /// key 格式：`"media:{id}"`、`"prompt:{id}"`、`"prompt-edit:{id?}"`、`"blueprint:{hash}"`。
  static final Map<String, WindowController> _windows = {};

  /// 等待写盘的位置保存定时器（按 key）：窗口移动 / 缩放时连发 WM_SIZE，不能每
  /// 条消息都写一次文件；关窗时再立即补记一次。
  static final Map<String, Timer> _geometrySaveTimers = {};

  /// 还在等原生侧回话的还原任务（按 key）。保存要等它先摆好，否则会把窗口的
  /// 默认外框当成"用户挪过的位置"写回共享记忆。
  static final Map<String, Future<void>> _geometryRestores = {};

  /// 原生侧给这扇窗摆好的外框（按 key）。保存时交给原生侧比对：和它一模一样
  /// 就说明用户没动过——只是同类型错位出来的那一档，不能写回共享记忆。
  static final Map<String, WindowBounds> _placedGeometry = {};

  /// 当前平台是否支持多窗口。
  static bool get supported => debugSupported ?? Platform.isWindows;

  // ---------------------------------------------------------------------------
  //  产物详情
  // ---------------------------------------------------------------------------

  /// 在新窗口中打开产物详情页。
  static void openMediaDetail(
    BuildContext context, {
    required int mediaId,
    List<MediaAsset>? siblings,
    List<int>? siblingIds,
  }) {
    final key = 'media:$mediaId';
    if (_focusExisting(key)) return;

    _openWindow(
      context,
      key: key,
      title: '产物详情',
      size: const Size(1200, 800),
      child: MediaDetailPage(
        mediaId: mediaId,
        siblings: siblings,
        siblingIds: siblingIds,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  //  提示词/预设详情
  // ---------------------------------------------------------------------------

  /// 在新窗口中打开提示词/预设详情页。
  static void openPromptDetail(
    BuildContext context, {
    required int promptId,
    bool showParams = false,
  }) {
    final key = 'prompt:$promptId';
    if (_focusExisting(key)) return;

    _openWindow(
      context,
      key: key,
      title: '预设详情',
      size: const Size(1000, 700),
      child: PromptDetailPage(promptId: promptId, showParams: showParams),
    );
  }

  // ---------------------------------------------------------------------------
  //  新建/编辑预设
  // ---------------------------------------------------------------------------

  /// 在新窗口中打开新建/编辑预设页。
  ///
  /// 返回一个 Future，在窗口关闭时完成（携带保存的 Prompt，取消则为 null）。
  /// 注意：与 Navigator.push 不同，这里无法直接返回结果——
  /// 调用方需要通过 LibraryStore 监听变化，或在保存后手动刷新。
  static void openPromptEdit(
    BuildContext context, {
    Prompt? prompt,
    List<String> initialTags = const [],
  }) {
    final key = prompt != null ? 'prompt-edit:${prompt.id}' : 'prompt-edit:new';
    if (_focusExisting(key)) return;

    _openWindow(
      context,
      key: key,
      title: prompt != null ? '编辑预设' : '新建预设',
      size: const Size(900, 750),
      child: PromptEditPage(prompt: prompt, initialTags: initialTags),
    );
  }

  // ---------------------------------------------------------------------------
  //  工作流蓝图
  // ---------------------------------------------------------------------------

  /// 在新窗口中打开工作流蓝图页。
  static void openWorkflowBlueprint(
    BuildContext context, {
    required String title,
    required String raw,
    required BlueprintDiagnose diagnose,
    BlueprintSave? save,
    bool readOnly = false,
    String? readOnlyReason,
    String? sourcePath,
    BlueprintMaterialize? materialize,
  }) {
    // 蓝图用 title 的 hash 做 key（同一份工作流只开一个窗口）
    final key = 'blueprint:${title.hashCode}';
    if (_focusExisting(key)) return;

    _openWindow(
      context,
      key: key,
      title: title,
      size: const Size(1400, 900),
      child: WorkflowBlueprintPage(
        title: title,
        raw: raw,
        diagnose: diagnose,
        save: save,
        readOnly: readOnly,
        readOnlyReason: readOnlyReason,
        sourcePath: sourcePath,
        materialize: materialize,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  //  AI 工作台：Skills / 长期记忆（各一个独立窗口）
  // ---------------------------------------------------------------------------

  /// 在新窗口中打开「Skills」或「长期记忆」。
  ///
  /// 右侧栏各留一张卡片、卡上一个跳转按钮（2026-12-08 用户定稿）：这两份都不是
  /// 实时信息，铺在侧栏会把实时进度与会话状态挤下去。窗口与主窗口共享同一个
  /// `AiWorkspaceStore`，在窗口里改完，侧栏的计数当场跟上。
  static void openAiResources(
    BuildContext context, {
    required AiWorkspaceStore store,
    required AiResourceSection section,
  }) {
    final (key, title, child) = switch (section) {
      AiResourceSection.skills => ('ai-skills', 'Skills', const AiSkillsPage()),
      AiResourceSection.memory => ('ai-memory', '长期记忆', const AiMemoryPage()),
    };
    if (_focusExisting(key)) return;

    _openWindow(
      context,
      key: key,
      title: title,
      size: const Size(980, 760),
      child: child,
      extraProviders: [ChangeNotifierProvider.value(value: store)],
    );
  }

  // ---------------------------------------------------------------------------
  //  通用窗口管理
  // ---------------------------------------------------------------------------

  /// 如果已有同 key 的窗口，把它叫回前台并返回 true。
  ///
  /// 用户把详情窗最小化后，应从原入口回到那扇未关闭的窗口；窗口已经在最前面时
  /// 不重复请求。Windows 上 `activate()` 固定走 `ShowWindow(SW_RESTORE)`，对
  /// **已最大化**的窗口会把最大化撤掉，所以最大化状态改用 `setMaximized(true)`
  /// （`SW_MAXIMIZE`，同样会激活窗口）；最小化 / 普通状态才走 `activate()`。
  static bool _focusExisting(String key) {
    final existing = _windows[key];
    if (existing != null && !existing.isDestroyed) {
      if (!existing.isActivated) {
        // Windows 的 WindowController.activate() 只会 SW_RESTORE，既可能把
        // 最大化的窗口还原，也可能让已可见的普通窗口继续留在后面。原生通道
        // 保留窗口状态并真正切到前台；测试 / 非 Windows 仍走 SDK 的原路。
        if (WindowGeometryStore.bringToFront(existing)) {
          return true;
        }
        if (existing.isMinimized) {
          existing.activate();
        } else if (existing.isMaximized) {
          existing.setMaximized(true);
        } else {
          existing.activate();
        }
      }
      return true;
    }
    return false;
  }

  /// 用例专用：注册一个窗口 controller，验证同 key 再次打开时的聚焦行为。
  @visibleForTesting
  static void registerWindowForTest(String key, WindowController controller) {
    _windows[key] = controller;
    _restoreGeometry(key, controller);
    _watchGeometry(key, controller);
  }

  /// 用例专用：走一遍真实的"同 key 只开一个窗口"判据。
  @visibleForTesting
  static bool focusExistingForTest(String key) => _focusExisting(key);

  /// 用例专用：清掉注册进去的窗口 controller。
  @visibleForTesting
  static void unregisterWindowForTest(String key) {
    _geometrySaveTimers.remove(key)?.cancel();
    _geometryRestores.remove(key);
    _placedGeometry.remove(key);
    _windows.remove(key);
  }

  /// 打开一个新的原生窗口。
  ///
  /// ⚠ 建窗失败时**必须说出来**，不能静默什么都不发生：
  ///   · `_WindowingOwnerUnsupported` 会在 `WindowController(...)` 里直接抛
  ///     `UnsupportedError`（多半是构建时没带 `FLUTTER_ENABLED_FEATURE_FLAGS=windowing`）；
  ///   · 异常如果没人接，界面表现就是"点了没反应" —— 用户无法判断是卡了还是坏了。
  /// 这里接住它、用 SnackBar 说清原因，并顺手退回 `Navigator` 那条老路，
  /// 至少让用户还能看到内容。
  static void _openWindow(
    BuildContext context, {
    required String key,
    required String title,
    required Size size,
    required Widget child,
    List<SingleChildWidget> extraProviders = const [],
  }) {
    final libraryStore = context.read<LibraryStore>();
    final nsfwStore = context.read<NsfwStore>();
    final settingsStore = context.read<SettingsStore>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.maybeOf(context);

    final WindowController controller;
    try {
      WindowController? created;
      final delegate = _DetailWindowDelegate(
        onDestroyed: () {
          _windows.remove(key);
          _geometrySaveTimers.remove(key)?.cancel();
          _placedGeometry.remove(key);
          // 从宿主里摘掉这个 Window：只删管理表里的 key 的话，窗口内容
          // 仍然挂载在主树里，里面的播放器 / 计时器等 State 永远不会 dispose。
          final destroyed = created;
          if (destroyed != null) {
            _DetailWindowHost.instance.removeWindow(destroyed);
          }
        },
        onCloseRequested: () {
          final current = created;
          if (current != null) return _saveGeometryNow(key, current);
          return Future<void>.value();
        },
      );
      final factory = debugWindowControllerFactory;
      controller = factory != null
          ? factory(title: title, size: size, delegate: delegate)
          : WindowController(title: title, size: size, delegate: delegate);
      created = controller;
    } catch (e, st) {
      // 建不出原生窗口：如实说出来，并退回应用内打开。
      // Release 版 `debugPrint` 会被裁掉，所以同步写一份到 `.run\dart.log`，
      // 事后能查清到底是哪一步失败的（见 `_logWindowFailure`）。
      _logWindowFailure(key, e, st);
      messenger?.showSnackBar(
        SnackBar(
          content: Text('新建窗口失败（$e），已在当前窗口内打开。'),
          duration: const Duration(seconds: 6),
        ),
      );
      navigator?.push(
        MaterialPageRoute<void>(
          builder: (_) => MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: libraryStore),
              ChangeNotifierProvider.value(value: nsfwStore),
              ChangeNotifierProvider.value(value: settingsStore),
              ...extraProviders,
            ],
            child: child,
          ),
        ),
      );
      return;
    }

    _windows[key] = controller;
    // 按窗口类型共用一份位置记忆：先请原生侧摆好（同类型已开着的窗口占着这个
    // 位置时往右下错开），之后尺寸变化 / 关窗时再写回这份记忆。
    _restoreGeometry(key, controller);
    _watchGeometry(key, controller);

    // 从主应用的主题缓存中取当前主题（与主窗口一致）
    final brightness = settingsStore.themeMode == AppThemeMode.light
        ? Brightness.light
        : Brightness.dark;
    // 直接用 AppTheme.build 而不是 ComfyHubApp.themeFor（后者是 @visibleForTesting）
    final mode = settingsStore.accentMode;
    final accent = mode.usesSystemColor ? SystemAccent.color : null;
    final seed = accent ?? AppTheme.defaultSeed;
    final theme = AppTheme.build(brightness, seedColor: seed, accentMode: mode);

    _DetailWindowHost.instance.addWindow(
      controller,
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: libraryStore),
          ChangeNotifierProvider.value(value: nsfwStore),
          ChangeNotifierProvider.value(value: settingsStore),
          ...extraProviders,
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          locale: const Locale('zh', 'CN'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
          home: child,
        ),
      ),
    );
  }

  /// 关闭所有详情窗口。
  static void closeAll() {
    for (final entry in _windows.entries.toList()) {
      final controller = entry.value;
      if (!controller.isDestroyed) {
        unawaited(() async {
          try {
            await _saveGeometryNow(
              entry.key,
              controller,
            ).timeout(const Duration(milliseconds: 800));
          } catch (_) {
            // 保存失败 / 超时照样关窗。
          }
          if (!controller.isDestroyed) controller.destroy();
        }());
      }
    }
    for (final timer in _geometrySaveTimers.values) {
      timer.cancel();
    }
    _geometrySaveTimers.clear();
    _windows.clear();
  }

  // ---------------------------------------------------------------------------
  //  窗口位置记忆：按窗口类型记普通状态外框，不按每条内容各记一套
  // ---------------------------------------------------------------------------

  /// `"media:42"` → `"media"`；`"ai-skills"` → `"ai-skills"`。
  static String _geometryType(String key) {
    final colon = key.indexOf(':');
    return colon < 0 ? key : key.substring(0, colon);
  }

  /// 还原上次记住的位置。真正"往右下错开"由原生侧按 [avoid] 的当前外框判断：
  /// 记着的位置被同类型窗口占着才让一档，没被占就直接用——按已开窗口数盲加
  /// 偏移会在前几扇被挪走时白让出空位，也会让关窗后的共享记忆越漂越远。
  static void _restoreGeometry(String key, WindowController controller) {
    final type = _geometryType(key);
    final avoid = <WindowController>[
      for (final entry in _windows.entries)
        if (entry.key != key &&
            !entry.value.isDestroyed &&
            _geometryType(entry.key) == type)
          entry.value,
    ];
    late final Future<void> task;
    task =
        WindowGeometryStore.restore(
              key: type,
              controller: controller,
              avoid: avoid,
            )
            .then((bounds) {
              // 等回话时窗口可能已经关掉 / 同 key 换了新窗口：只记当前这一扇的。
              if (bounds != null && identical(_windows[key], controller)) {
                _placedGeometry[key] = bounds;
              }
            })
            .catchError((Object error) {
              debugPrint('[window-geometry] 还原失败：$error');
            })
            .whenComplete(() {
              if (identical(_geometryRestores[key], task)) {
                _geometryRestores.remove(key);
              }
            });
    _geometryRestores[key] = task;
  }

  /// 窗口尺寸 / 激活状态变化时排队保存；移动本身不触发 Flutter 通知，所以
  /// 关窗时还会再补记一次最终外框。
  static void _watchGeometry(String key, WindowController controller) {
    controller.addListener(() {
      if (controller.isDestroyed) return;
      _geometrySaveTimers.remove(key)?.cancel();
      _geometrySaveTimers[key] = Timer(const Duration(milliseconds: 400), () {
        _geometrySaveTimers.remove(key);
        if (!controller.isDestroyed) {
          unawaited(_saveGeometryNow(key, controller));
        }
      });
    });
  }

  static Future<void> _saveGeometryNow(
    String key,
    WindowController controller,
  ) async {
    _geometrySaveTimers.remove(key)?.cancel();
    if (controller.isDestroyed) return;
    // 还原还没回话时窗口外框还是默认值：等它摆好再保存，不能拿默认外框覆盖记忆。
    final restoring = _geometryRestores[key];
    if (restoring != null) {
      try {
        await restoring;
      } catch (_) {
        // 还原失败不拦保存：没有摆位信息就按当前位置记。
      }
      if (controller.isDestroyed) return;
    }
    final saved = await WindowGeometryStore.save(
      key: _geometryType(key),
      controller: controller,
      placed: _placedGeometry[key],
    );
    if (saved != null && identical(_windows[key], controller)) {
      _placedGeometry[key] = saved;
    }
  }

  /// 用例专用：往窗口宿主的窗口表里塞一条内容（不建原生窗口）。
  @visibleForTesting
  static void addWindowForTest(Widget child) =>
      _DetailWindowHost.instance.addWindowForTest(child);

  @visibleForTesting
  static void clearWindowsForTest() =>
      _DetailWindowHost.instance.clearWindowsForTest();

  /// 把建窗失败的原因写进 `<根>\.run\dart.log`。
  ///
  /// 为什么不用 `debugPrint`：Release 版的 `debugPrint` 是空实现，
  /// 现场只剩"点了没反应"，没法判断是 Windowing 没启用还是引擎侧没响应。
  /// 这里**同步**追加一行（失败也不抛），保证原因一定能落到盘上。
  static void _logWindowFailure(String key, Object error, StackTrace stack) {
    try {
      final root = Directory.current.path;
      final dir = Directory('$root\\.run');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final line =
          '${DateTime.now().toIso8601String()} [windowing] 建窗失败 key=$key '
          'error=$error\n';
      File('${dir.path}\\dart.log')
          .writeAsStringSync(line, mode: FileMode.append, flush: true);
    } catch (_) {
      // 日志写不进去不能反过来影响主流程
    }
  }
}

/// 详情窗口的生命周期代理。
class _DetailWindowDelegate with WindowControllerDelegate {
  _DetailWindowDelegate({
    required this.onDestroyed,
    required this.onCloseRequested,
  });
  final VoidCallback onDestroyed;
  final Future<void> Function() onCloseRequested;
  bool _closing = false;

  @override
  void onWindowCloseRequested(WindowController controller) {
    if (_closing) return;
    _closing = true;
    // 关窗前这一刻句柄还有效：等保存请求被原生侧处理完再销毁窗口。
    // 保存最多等 800ms，超时也照常关闭（记忆位置不能反过来卡住关窗）。
    unawaited(() async {
      try {
        await onCloseRequested().timeout(const Duration(milliseconds: 800));
      } catch (_) {
        // 保存失败 / 超时照样销毁窗口，下次用默认位置即可。
      }
      if (!controller.isDestroyed) controller.destroy();
    }());
  }

  @override
  void onWindowDestroyed() {
    onDestroyed();
  }
}

/// 窗口宿主：在主 widget 树中持有所有详情窗口的 Window widget。
class _DetailWindowHost {
  _DetailWindowHost._();
  static final instance = _DetailWindowHost._();

  final _windows = <WindowController, Widget>{};
  final _listeners = <VoidCallback>[];

  /// 用例用：不建原生窗口，直接把"窗口内容"放进窗口表。
  ///
  /// 建窗要 `WindowingOwner`（VM 里没有），但"窗口宿主把窗口挂在哪"是纯 widget 树
  /// 的判据 —— 不测它的话，宿主一旦退回 `Stack`，只有 debug 版真机上才会崩。
  final _testWindows = <Widget>[];

  @visibleForTesting
  void addWindowForTest(Widget child) {
    _testWindows.add(child);
    _notify();
  }

  @visibleForTesting
  void clearWindowsForTest() {
    _testWindows.clear();
    _notify();
  }

  void addWindow(WindowController controller, Widget child) {
    _windows[controller] = Window(controller: controller, child: child);
    _notify();
  }

  void removeWindow(WindowController controller) {
    _windows.remove(controller);
    _notify();
  }

  void addListener(VoidCallback listener) => _listeners.add(listener);
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void _notify() {
    for (final listener in _listeners) {
      listener();
    }
  }

  List<Widget> buildWindows() => [..._windows.values, ..._testWindows];
}

/// 主应用需要挂载的 widget：持有所有详情窗口。
///
/// # 为什么是 `ViewAnchor` 的 `view` 槽，而不是 `Stack`
///
/// `Window` 底下是一个 `View`（`_window.dart` 的 `Window.build`）—— 它在渲染树里
/// **自成一棵树**（自带 `PipelineOwner` / `RenderView`），只能从**非渲染区**挂起。
/// 以前这里是 `Stack(children: [windows...])`，`Stack` 是渲染组件：debug 版
/// `RenderTreeRootElement` 会当场抛
///
///   The RenderObject for _RawViewInternal-[…] cannot maintain an independent
///   render tree at its current location.
///
/// 建窗时注入的那层 Listener 把异常接走，界面只说一句「无法新建多窗口」；
/// Release 版没有这条断言，所以这个缺陷只在 debug 版上看得见。
/// `ViewAnchor` 的 `view` 槽正是「在一棵渲染树里为另一个视图留出口」的官方写法
/// （`view.dart` 的 `ViewAnchor` 文档：它必须位于渲染区，而 `view` 槽开始一个
/// 非渲染区）。
///
/// 位置：`view` 槽挂在 `MaterialApp` 之上，不能被 `HomeShell` 里那层启动覆盖物
/// 挡住 —— 后端还在启动时点开一张产物，窗口照样要出来。
class DetailWindowHost extends StatefulWidget {
  const DetailWindowHost({super.key, this.child});

  /// 主界面。详情窗口挂在它外面（`ViewAnchor` 的 `child` 仍然画在主窗口里）。
  final Widget? child;

  @override
  State<DetailWindowHost> createState() => _DetailWindowHostState();
}

class _DetailWindowHostState extends State<DetailWindowHost> {
  @override
  void initState() {
    super.initState();
    _DetailWindowHost.instance.addListener(_rebuild);
  }

  @override
  void dispose() {
    _DetailWindowHost.instance.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final windows = _DetailWindowHost.instance.buildWindows();
    // 结构恒定：`ViewAnchor` 一直都在，只有 `view` 槽有窗口时才填内容。
    //
    // 无窗口时 `view` 传 `null`：`ViewAnchor` 的 `view` 是可选参数，空着就等于
    // 不额外挂任何视图。
    //
    // ⚠ 但**别指望这样做就保住主界面的状态**：`ViewAnchor` 的 `view` 一有变化，
    // 框架会 `rebuild(force: true)`，锚点下面那棵子树照样重建（2026-11-29 用最小
    // 复现逐条验过）。所以"第一次点开详情跳回 AI 工作台"是靠把导航状态挪到
    // `NavStateHolder`（runApp 那一层）解决的，见 `ShellNavState` 的说明。
    return ViewAnchor(
      view: windows.isEmpty ? null : ViewCollection(views: windows),
      child: widget.child ?? const SizedBox.shrink(),
    );
  }
}
