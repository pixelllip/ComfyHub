import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/backend_launcher.dart';
import '../core/backend_paths.dart';
import '../core/file_clipboard.dart';
import '../core/layout_constants.dart';
import '../core/theme.dart';
import '../core/workflow_blueprint.dart';
import '../pages/detail_window_manager.dart';
import 'app_menu.dart';
import 'markdown_view.dart';
import 'pressable.dart';
import 'workflow_blueprint_painter.dart';

/// 蓝图取数的两个入口（详情页把 `store.api` 的两个方法包一下传进来）。
///
/// 传闭包而不是 `ApiClient`：页面因此**不依赖网络**，用例可以直接喂一份假蓝图。
/// [diagnose] = false 时只要**结构**（节点 / 连线 / 坐标），不跑接线体检 ——
/// 后端据此跳过 `/object_info`（兆字节级），界面可以先秒开一张图、再补体检。
typedef BlueprintDiagnose = Future<Map<String, dynamic>> Function(
  String raw, {
  bool diagnose,
});
typedef BlueprintSave = Future<SavedWorkflow> Function(
  String raw,
  String? name,
);

/// 把当前这份 JSON 落到一个**真实文件**上、返回它的路径（复制文件的实现可分测试）。
///
/// 默认实现写进 `<运行根>\.run\workflow-copy\`：复制是"带走一份"，
/// 不该让用户的工作流库凭空多出一条。返回 `null` = 这次落不了盘（调用方降级成复制文本）。
typedef BlueprintMaterialize = Future<String?> Function(
  String raw,
  String name,
);

/// 打开工作流蓝图（整屏）。
///
/// 从「查看工作流」弹窗点「看蓝图」进入：弹窗**不关闭**，关闭蓝图后回到 JSON 原文，
/// 蓝图的「复制」复制的是**文件本身**（可以粘到文件夹，也能直接粘回 ComfyUI）。
///
/// 蓝图**不在弹窗里**：弹窗正文被 clamp 在 760×460，而库内真实工作流的坐标包围盒
/// 实测约 9600×2400 —— 塞进去初始缩放只有 8%，没法看（研究文档 §6.4）。
///
/// Windows 桌面：在**独立窗口**中打开（Flutter 3.50 Windowing API），
/// 主窗口保持当前页面不变，蓝图窗口可以独立调整大小、移动、关闭。
Future<void> showWorkflowBlueprint(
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
  if (DetailWindowManager.supported) {
    DetailWindowManager.openWorkflowBlueprint(
      context,
      title: title,
      raw: raw,
      diagnose: diagnose,
      save: save,
      readOnly: readOnly,
      readOnlyReason: readOnlyReason,
      sourcePath: sourcePath,
      materialize: materialize,
    );
    return Future.value();
  }
  return Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => WorkflowBlueprintPage(
        title: title,
        raw: raw,
        diagnose: diagnose,
        save: save,
        readOnly: readOnly,
        readOnlyReason: readOnlyReason,
        sourcePath: sourcePath,
        materialize: materialize,
      ),
    ),
  );
}

/// 工作流蓝图页：左边画布、右边（窄屏是下边）节点详情与接线体检。
class WorkflowBlueprintPage extends StatefulWidget {
  final String title;
  final String raw;
  final BlueprintDiagnose diagnose;
  final BlueprintSave? save;

  /// **只读**：绑定到画廊产物的那份工作流。画布仍可看、可选中、可复制文件，
  /// 但参数 / 节点状态 / 标题一律不可改，也不给「保存」。
  final bool readOnly;

  /// 只读的原因（界面原话）。null = 用默认那句"已绑定画廊产物"。
  final String? readOnlyReason;

  /// 这份工作流**在盘上的原文件**（从工作流库打开时就是它）。
  ///
  /// 给「复制」用：没改过时直接复制这个文件，粘出来就是原样的一份；
  /// `null`（绑定画廊产物 / AI 附件 / 库里只存了原文）时把当前 JSON 落到
  /// 运行根下的 `.run\workflow-copy\` 再复制。
  final String? sourcePath;

  /// 落盘实现（用例注入一个临时目录；生产不用传）。
  final BlueprintMaterialize? materialize;

  const WorkflowBlueprintPage({
    super.key,
    required this.title,
    required this.raw,
    required this.diagnose,
    this.save,
    this.readOnly = false,
    this.readOnlyReason,
    this.sourcePath,
    this.materialize,
  });

  @override
  State<WorkflowBlueprintPage> createState() => _WorkflowBlueprintPageState();
}

class _WorkflowBlueprintPageState extends State<WorkflowBlueprintPage> {
  final TransformationController _controller = TransformationController();

  /// 当前原文（编辑之后就是改过的那一份）
  late String _raw;
  WorkflowEditor? _editor;
  WorkflowBlueprint? _blueprint;
  BlueprintLayout? _layout;

  bool _loading = true;
  String? _error;
  bool _dirty = false;
  bool _saving = false;

  /// 只认**最后一次** `_load` 的结果：改参数会 350ms 防抖后重跑，慢的那次回来不许覆盖快的。
  int _loadSeq = 0;

  /// 同一份原文的蓝图缓存（最多 6 份，5 分钟）：
  /// "关闭蓝图 → 再次打开"是常态，第二次不应重复等待网络与体检。
  static final Map<String, ({WorkflowBlueprint blueprint, DateTime at})>
  _cache = {};
  static const int _cacheLimit = 6;
  static const Duration _cacheTtl = Duration(minutes: 5);

  String? _selectedId;
  bool _showIssues = false;

  /// 正在**就地编辑**哪一行参数（`widgets_values` 的下标）。null = 未编辑。
  ///
  /// 编辑就在蓝图节点自己的参数格子里做：点一下格子，光标直接落在格子里，
  /// 不再需要先开"编辑模式"、也不再弹出另一个输入框。
  int? _editingWidget;

  /// 正在右侧面板里编辑哪一行参数。null = 这一栏不是在编辑状态。
  ///
  /// 与 [\_editingWidget] 分开：画布上的就地编辑层与面板里的编辑互不影响，
  /// 两处可以同时各改各的（不会出现"改面板却把画布上的浮层顶掉"）。
  int? _panelWidget;

  /// 侧/下方面板是否展开。
  ///
  /// 折叠后画布变宽 —— 此时**不重新适配**：目的通常是查看更多图，
  /// 重置为"适应窗口"会改变视角。需要重新适配时使用工具栏的「适应窗口」。
  bool _panelOpen = true;

  /// 初始视角只适配一次（手动缩放后不得被重置）
  bool _fitted = false;

  /// 画布**自己**的视口尺寸（不是 `_body` 的 `constraints.biggest`）。
  ///
  /// ⚠ 已知问题："打开之后默认跑到右上角"。原因是适配使用**整个 body** 的
  /// 尺寸（含右侧 380 面板与上方横幅），比画布宽，计算出的平移把内容推到右侧。
  /// 现在由 [`_canvasArea`] 的 `LayoutBuilder` 给出真实尺寸。
  Size? _viewport;

  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _raw = widget.raw;
    _editor = WorkflowEditor.parse(_raw);
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final raw = _raw;
    final seq = ++_loadSeq;
    final cached = _cachedBlueprint(raw);
    if (cached != null) {
      // 缓存命中：先绘制，不等待网络。后台仍会复检一次（文件可能在 ComfyUI 中被修改）。
      _applyBlueprint(cached, loading: false);
    } else {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    // ① 结构快照（diagnose=false）：后端不取 `/object_info`，通常几毫秒返回。
    //    先显示图；② 的体检返回后再补问题清单。
    Future<Map<String, dynamic>>? fast;
    if (cached == null) {
      fast = widget.diagnose(raw, diagnose: false);
    }
    // ② 全量体检：与快照**并发**发出，不要等快照回来再发。
    final full = widget.diagnose(raw, diagnose: true);

    if (fast != null) {
      try {
        final json = await fast;
        if (!mounted || seq != _loadSeq) return;
        // 全量已经先回来时不要再拿快照覆盖它（快照没有体检结论）。
        if (_blueprint == null || _loading) {
          _applyBlueprint(WorkflowBlueprint.fromJson(json), loading: false);
        }
      } catch (_) {
        // 快照失败不单独报错：全量那条路会给出真正的原因。
      }
    }

    try {
      final json = await full;
      if (!mounted || seq != _loadSeq) return;
      final blueprint = WorkflowBlueprint.fromJson(json);
      _rememberBlueprint(raw, blueprint);
      _applyBlueprint(blueprint, loading: false);
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        // 已经有快照可看时，别把整页变成错误页；错误留给"重试"与全量失败时展示。
        if (_blueprint == null) _error = '$e';
      });
    }
  }

  /// 把一份蓝图套到页面上。**不重置 `_fitted`**（视角不得被重置）。
  void _applyBlueprint(WorkflowBlueprint blueprint, {required bool loading}) {
    setState(() {
      _loading = loading;
      if (_blueprint == null) _error = null;
      _blueprint = blueprint;
      _layout = BlueprintLayout.of(blueprint);
      if (_selectedId != null && blueprint.nodeById(_selectedId!) == null) {
        _selectedId = null;
      }
    });
  }

  WorkflowBlueprint? _cachedBlueprint(String raw) {
    final hit = _cache[raw];
    if (hit == null) return null;
    if (DateTime.now().difference(hit.at) > _cacheTtl) {
      _cache.remove(raw);
      return null;
    }
    return hit.blueprint;
  }

  static void _rememberBlueprint(String raw, WorkflowBlueprint blueprint) {
    _cache.remove(raw);
    _cache[raw] = (blueprint: blueprint, at: DateTime.now());
    while (_cache.length > _cacheLimit) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// 改完参数**就地复检**：不落库、不改原文件，只把新的结论拿回来。
  void _rediagnose() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _load();
    });
  }

  /// 改完之后的收尾：**先把原文重新序列化**，再就地复检。
  ///
  /// ⚠ `_raw` 是唯一真源（复制、保存、复检都读它）：忘了这一步的表现是
  /// "界面上改了、复检还是旧结论、复制出来的还是旧的" —— 而**一个错都不报**。
  void _afterEdit() {
    final editor = _editor;
    if (editor != null) _raw = editor.toJson();
    setState(() => _dirty = true);
    _rediagnose();
  }

  // -------------------------------------------------------------------------
  //  工具栏动作
  // -------------------------------------------------------------------------
  /// 复制这份工作流：**复制文件本身**（Windows 剪贴板的 `CF_HDROP`），不再只写 JSON 文本。
  ///
  /// 为什么改（2026-12-13 用户要求"复制文件本身"）：拿到一份工作流之后最常见的两步是
  /// "把文件放进 ComfyUI 的 workflows 目录"与"发给别人"，纯文本这两件都做不到。
  /// 原生那一半在写文件列表时**还额外写了一份纯文本兜底**，所以"直接粘回 ComfyUI 画布"
  /// 这条老用法仍然成立（`lib/core/file_clipboard.dart` 的文件头写明了为什么两者不能混用）。
  ///
  /// 文件从哪来：① 有原文件、这一跑又没改过 → 直接复制原文件（粘出来就是原样一份）；
  /// ② 否则把**当前这份 JSON**（含改过的参数）落到 `.run\workflow-copy\` 再复制 ——
  /// 不写进用户的工作流库：复制是"带走一份"，不该让库里凭空多一条。
  Future<void> _copy() async {
    final name = '${_slug(_fileBase())}.json';
    final path = await _copyablePath(name);
    if (path != null && FileClipboard.supported) {
      final ok = await FileClipboard.writeFiles([path]);
      if (!mounted) return;
      if (ok) {
        _toast('已复制工作流文件 $name，可以在资源管理器里 Ctrl+V 粘贴，也能直接粘回 ComfyUI');
        return;
      }
    }
    // 拿不到文件（手机 / 原生通道没接上 / 盘上写不进去）→ 退回原文，而且**如实说**这是降级，
    // 不许让用户以为文件夹里已经有一份了。
    await Clipboard.setData(ClipboardData(text: _raw));
    if (!mounted) return;
    _toast(
      FileClipboard.supported
          ? '复制文件失败，已改复制 JSON 文本（粘到文件夹里会是一段文本）'
          : '这台机器不支持复制文件，已复制 JSON 文本，可以直接粘回 ComfyUI',
    );
  }

  /// 这份工作流该叫什么（优先蓝图自己的标题，其次窗口标题）。
  String _fileBase() {
    final title = _blueprint?.title?.trim();
    final base = (title == null || title.isEmpty) ? widget.title.trim() : title;
    return base.isEmpty ? 'workflow' : base;
  }

  /// 找出这次要复制的那**一个文件**：原文件（没改过）或刚落盘的那份；拿不到就 `null`。
  Future<String?> _copyablePath(String name) async {
    final source = widget.sourcePath;
    if (!_dirty && source != null && source.isNotEmpty) {
      if (await File(source).exists()) return source;
    }
    // 手机上没有"文件剪贴板"这回事（见 `FileClipboard.supported`），别白写一份盘上垃圾。
    if (!FileClipboard.supported) return null;
    final materialize = widget.materialize ?? _materializeToRunDir;
    try {
      return await materialize(_raw, name);
    } catch (_) {
      return null;
    }
  }

  /// 生产默认落点：`<运行根>\.run\workflow-copy\<名字>.json`。
  ///
  /// 放在运行根内（不是 `%TEMP%` / `%APPDATA%`）是仓库的硬规矩：内容一律留在自己的文件夹里。
  /// 每次覆盖同名文件即可 —— 剪贴板指向的始终是"这一份当前内容"。
  static Future<String?> _materializeToRunDir(String raw, String name) async {
    final root = BackendLauncher.detectProjectRoot();
    if (root == null || root.isEmpty) return null;
    final dir = Directory(
      [runDirOf(root), 'workflow-copy'].join(Platform.pathSeparator),
    );
    await dir.create(recursive: true);
    final file = File([dir.path, name].join(Platform.pathSeparator));
    await file.writeAsString(raw, flush: true);
    return file.path;
  }

  Future<void> _save() async {
    final save = widget.save;
    if (save == null) return;
    setState(() => _saving = true);
    try {
      final base = (_blueprint?.title?.trim().isNotEmpty ?? false)
          ? _blueprint!.title!.trim()
          : widget.title.trim();
      final name =
          '${_slug(base.isEmpty ? 'workflow' : base)}${_dirty ? '-edited' : ''}.json';
      final saved = await save(_raw, name);
      if (!mounted) return;
      setState(() => _saving = false);
      _toast(
        '已存到 ${saved.path}（${(saved.bytes / 1024).toStringAsFixed(0)} KB）—— ${saved.hint}',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast('保存失败，$e');
    }
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        duration: const Duration(milliseconds: 3200),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// 文件名用的短名（中文原样留，只挡掉路径分隔符与控制字符）。
  static String _slug(String text) {
    final cleaned = text
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '-')
        .replaceAll(RegExp(r'\s+'), '-')
        .trim();
    if (cleaned.isEmpty) return 'workflow';
    return cleaned.length <= 48 ? cleaned : cleaned.substring(0, 48);
  }

  // -------------------------------------------------------------------------
  //  画布
  // -------------------------------------------------------------------------

  /// 画布四周的留白（**画布坐标**，会跟着缩放一起变小/变大）。
  ///
  /// `_canvas` 与 `_fitToView` **必须用同一个数**：适配的平移量是按
  /// "图包围盒 + 这份留白"这个矩形算的，两处各写一个数就会错位。
  static const double _canvasPadding = 40.0;

  /// 把整张图**缩放对齐到窗口正中**。
  ///
  /// ⚠ 平移量必须按**画布坐标**算，不能拿 `bounds.left/top` 当参照系：
  /// `origin = _canvasPadding - bounds.left`，也就是说 `bounds.left` 已经被 `origin`
  /// 抵消过一次了，再减一次 `bounds.left * fit` 等于按"图坐标"平移到一个已经是
  /// "画布坐标"的空间里 —— 表现就是内容整体往右下推。
  /// 已知问题："打开之后默认跑到右上角"。
  void _fitToView(Size viewport) {
    final layout = _layout;
    if (layout == null || layout.bounds.isEmpty) return;
    // 屏幕上的留白（与画布留白是两件事：这个是"别贴边"，那个是画布自己的内边距）
    const margin = 24.0;
    final scaleX = ((viewport.width - margin * 2) / layout.bounds.width)
        .clamp(0.05, 1.0)
        .toDouble();
    final scaleY = ((viewport.height - margin * 2) / layout.bounds.height)
        .clamp(0.05, 1.0)
        .toDouble();
    final fit = scaleX < scaleY ? scaleX : scaleY;
    // 让"图包围盒 + 画布留白"这一块的**中心**落在视口中心
    final dx =
        viewport.width / 2 - (_canvasPadding + layout.bounds.width / 2) * fit;
    final dy =
        viewport.height / 2 - (_canvasPadding + layout.bounds.height / 2) * fit;
    _controller.value = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(fit, fit, 1, 1);
  }

  /// 画布区：**在画布自己的 LayoutBuilder 里**量视口，再交给 [`_canvas`]。
  ///
  /// 两件事只有在这里才做得对：
  /// 1. "适应窗口"要用**画布**尺寸（右/下侧面板、上方横幅都不算画布面积）；
  /// 2. 首帧时 `_layout` 刚算好、尺寸也刚确定，这时适配一次才落在正中。
  Widget _canvasArea() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size.width > 0 && size.height > 0 && size != _viewport) {
          _viewport = size;
          if (!_fitted) {
            _fitted = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              // 尺寸在这一帧里又变了就别适配了 —— 等下一次进入这个分支
              if (mounted && _viewport == size) _fitToView(size);
            });
          }
        }
        return ValueListenableBuilder<Matrix4>(
          valueListenable: _controller,
          builder: (context, matrix, _) {
            final palette = BlueprintPalette.of(Theme.of(context).brightness);
            return Stack(
              children: [
                Positioned.fill(child: _canvas(size, matrix, palette)),
                // 就地编辑层：**屏幕坐标**，盖在 `InteractiveViewer` 之上。
                // 放进 `InteractiveViewer` 里面的话控件会跟着缩放糊掉、还会跟拖动抢手势。
                ..._inlineEditor(matrix, size, palette),
              ],
            );
          },
        );
      },
    );
  }

  Widget _canvas(Size viewportSize, Matrix4 matrix, BlueprintPalette palette) {
    final blueprint = _blueprint!;
    final layout = _layout!;
    final width = layout.bounds.width + _canvasPadding * 2;
    final height = layout.bounds.height + _canvasPadding * 2;
    final origin = Offset(
      _canvasPadding - layout.bounds.left,
      _canvasPadding - layout.bounds.top,
    );

    return ClipRect(
      child: InteractiveViewer(
        transformationController: _controller,
        constrained: false,
        minScale: 0.02,
        maxScale: 6,
        boundaryMargin: const EdgeInsets.all(4000),
        child: SizedBox(
          width: width,
          height: height,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) =>
                _onCanvasTap(details.localPosition, origin, layout),
            // 跟着缩放重建：**视口剔除与 LOD 都要当前变换**（`InteractiveViewer` 只变换
            // 子节点、不会重建它，所以不监听就永远拿的是首帧那个比例）。
            child: CustomPaint(
              size: Size(width, height),
              painter: BlueprintPainter(
                BlueprintPainterSpec(
                  blueprint: blueprint,
                  layout: layout,
                  origin: origin,
                  viewport: visibleGraphRect(matrix, viewportSize, origin),
                  selectedId: _selectedId,
                  scale: blueprintScaleOf(matrix),
                  // 深浅主题各一套配色 —— 画笔里再写死一套就会重演"深色下压一片近白"
                  palette: palette,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 画布上的一次点击：先命中节点，再往下一层命中"参数行"。
  ///
  /// 参数行**点一下就进入编辑**（布尔是当场切换）：不用先点"编辑"按钮，
  /// 也不会在别处弹出另一个输入框 —— 蓝图的节点就是可操作对象本身。
  void _onCanvasTap(Offset local, Offset origin, BlueprintLayout layout) {
    final graph = local - origin;
    final hit = hitTestNode(layout, graph);
    final blueprint = _blueprint;
    final editor = _editor;
    // 只读：点节点只做选中（看参数 / 看插口），不进入任何编辑。
    final canEdit = !widget.readOnly && editor?.editable == true;

    BlueprintNode? node;
    int? row;
    if (hit != null && blueprint != null && canEdit) {
      node = blueprint.nodeById(hit);
      final box = layout.boxOf(hit);
      row = (node == null || box == null)
          ? null
          : hitTestWidgetRow(node, box, graph);
    }

    // 布尔：点一下就是切换 —— 不再弹一个"只放一个开关"的浮层。
    final target = node;
    final boolRow =
        (target != null &&
            row != null &&
            row < target.widgets.length &&
            target.widgets[row].value is bool)
        ? row
        : null;

    final changedNode = hit != _selectedId;
    setState(() {
      _selectedId = hit;
      _editingWidget = boolRow == null ? row : null;
      // 换节点时把面板里展开的编辑行收掉：那一行属于上一个节点。
      if (changedNode) _panelWidget = null;
      if (hit != null) _showIssues = false;
    });
    if (boolRow != null) {
      final next = !(target!.widgets[boolRow].value as bool);
      if (editor?.setWidgetValue(target.id, boolRow, next) == true) {
        _afterEdit();
      }
    }
  }

  /// 就地编辑层：把正在编辑的那一行参数投影到屏幕，**盖在它自己那一格上**。
  ///
  /// 投影用当前 `Matrix4`（画布坐标 → 屏幕），加 `origin` 就是"图坐标 → 画布坐标"。
  /// 格子在屏幕上够大时，输入框与格子**完全重合**（底色、字号、对齐都沿用画布上的观感）；
  /// 缩得很小时格子只有几像素高，那时才退回一个不小于 160×34 的浮层 ——
  /// 再贴着一个 4px 高的格子放输入框就没有人能打字了。
  List<Widget> _inlineEditor(
    Matrix4 matrix,
    Size viewport,
    BlueprintPalette palette,
  ) {
    final index = _editingWidget;
    final id = _selectedId;
    final layout = _layout;
    final blueprint = _blueprint;
    if (index == null ||
        id == null ||
        layout == null ||
        blueprint == null ||
        widget.readOnly ||
        _editor?.editable != true) {
      return const [];
    }
    final node = blueprint.nodeById(id);
    final box = layout.boxOf(id);
    if (node == null || box == null || index >= node.widgets.length) {
      return const [];
    }

    final origin = Offset(
      _canvasPadding - layout.bounds.left,
      _canvasPadding - layout.bounds.top,
    );
    // 与画笔、命中同一份几何：多行行高、可见性都从这里读，三处不会错位。
    BlueprintWidgetRow? row;
    for (final candidate in blueprintWidgetRows(node, box)) {
      if (candidate.index == index) {
        row = candidate;
        break;
      }
    }
    if (row == null) return const [];
    final cell = row.value;
    final target = Rect.fromPoints(
      MatrixUtils.transformPoint(matrix, cell.topLeft + origin),
      MatrixUtils.transformPoint(matrix, cell.bottomRight + origin),
    );

    final definition = node.widgets[index];
    // 选项参数（ComfyUI 的下拉框）：不给文本框，给一个"点开挑一个"的控件。
    final choice = definition.isChoice;
    final multiline =
        !choice &&
        (row.multiline ||
            (definition.value is String &&
                (definition.value as String).contains('\n')));
    final scale = blueprintScaleOf(matrix);
    void commit(Object? next) {
      if (_editor?.setWidgetValue(node.id, index, next) == true) {
        setState(() => _editingWidget = null);
        _afterEdit();
      }
    }

    void cancel() => setState(() => _editingWidget = null);

    // ① 格子够大：控件就贴在格子里，位置与画布上那一格**完全重合**。
    final exact =
        target.width >= 44 && target.height >= (multiline ? 28.0 : 14.0);
    final double width;
    final double height;
    final double left;
    final double top;
    final double fontSize;
    if (exact) {
      width = math.min(target.width, math.max(44.0, viewport.width - 8));
      height = math.min(
        target.height,
        math.max(multiline ? 28.0 : 14.0, viewport.height - 8),
      );
      left = target.left
          .clamp(4.0, math.max(4.0, viewport.width - width - 4))
          .toDouble();
      top = target.top
          .clamp(4.0, math.max(4.0, viewport.height - height - 4))
          .toDouble();
      fontSize = (kBlueprintWidgetTextSize * scale).clamp(9.0, 14.0);
    } else {
      // ② 缩得太小：退回浮层。它仍然**贴在这一格旁边**，只是尺寸按能打字 / 能点的
      //    下限兜底，并且不许超出屏幕。
      width = math.min(
        math.max(target.width + 4, choice ? 180.0 : 160.0),
        math.max(choice ? 180.0 : 160.0, viewport.width - 8),
      );
      final maxLeft = viewport.width - width - 4;
      left = (target.left - 2)
          .clamp(4.0, maxLeft < 4 ? 4.0 : maxLeft)
          .toDouble();
      height = multiline
          ? math
                .min(
                  math.max(row.lines.clamp(3, 12) * 18.0 + 32, 96.0),
                  math.max(96.0, viewport.height - 8),
                )
                .toDouble()
          : 34.0;
      top = (target.top - 2)
          .clamp(4.0, math.max(4.0, viewport.height - height - 4))
          .toDouble();
      fontSize = 12;
    }

    return [
      Positioned(
        left: left,
        top: top,
        width: width,
        height: height,
        child: choice
            ? _ChoiceField(
                key: ValueKey(
                  'inline-choice-${node.id}-$index-${definition.value}',
                ),
                value: definition.value,
                options: definition.options,
                inline: true,
                // 画布上点参数 = 直接把候选列表弹出来（一次点击就能选）
                autoOpen: true,
                fontSize: fontSize,
                background: palette.widgetBar,
                textColor: palette.widgetText,
                onCommit: (next) => commit(next),
              )
            : _InlineWidgetEditor(
                key: ValueKey(
                  'inline-widget-${node.id}-$index-${definition.value}',
                ),
                value: definition.value,
                multiline: multiline,
                inline: exact,
                fontSize: fontSize,
                background: palette.widgetBar,
                textColor: palette.widgetText,
                onCommit: commit,
                onCancel: cancel,
              ),
      ),
    ];
  }

  // -------------------------------------------------------------------------
  //  build
  // -------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final blueprint = _blueprint;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          '工作流蓝图 · ${widget.title}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (widget.readOnly)
            IconButton(
              key: const Key('blueprint-read-only'),
              tooltip: '只读：这份工作流已绑定画廊产物',
              onPressed: _showReadOnlyReason,
              icon: Icon(Icons.lock_outline, color: theme.colorScheme.tertiary),
            ),
          if (blueprint != null && blueprint.known) ...[
            _notesButton(theme, blueprint),
            if (blueprint.issues.isNotEmpty)
              TextButton.icon(
                onPressed: () => setState(() => _showIssues = true),
                icon: Icon(
                  blueprint.errorCount > 0
                      ? Icons.error_outline
                      : Icons.report_problem_outlined,
                  size: 18,
                  color: blueprint.errorCount > 0
                      ? theme.colorScheme.error
                      : null,
                ),
                label: Text(
                  '${blueprint.errorCount} 错 / ${blueprint.warnCount} 警',
                ),
              ),
            IconButton(
              key: const Key('blueprint-panel-toggle'),
              tooltip: _panelOpen ? '收起面板' : '展开面板',
              onPressed: () => setState(() => _panelOpen = !_panelOpen),
              icon: Icon(
                _panelOpen ? Icons.view_sidebar : Icons.view_sidebar_outlined,
              ),
            ),
            IconButton(
              tooltip: '适应窗口',
              onPressed: () {
                final viewport = _viewport;
                if (viewport != null) _fitToView(viewport);
              },
              icon: const Icon(Icons.fit_screen_outlined),
            ),
            IconButton(
              tooltip: '复制工作流文件',
              onPressed: _copy,
              icon: const Icon(Icons.file_copy_outlined),
            ),
            if (!widget.readOnly && widget.save != null)
              IconButton(
                tooltip: '存成文件（拖进 ComfyUI 就能打开）',
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_alt_outlined),
              ),
          ],
        ],
      ),
      body: _body(theme),
    );
  }

  Widget _body(ThemeData theme) {
    if (_loading && _blueprint == null) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 14),
            Text('正在算蓝图与接线体检…'),
          ],
        ),
      );
    }
    final error = _error;
    if (error != null && _blueprint == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_outlined,
                size: 46,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              SelectableText(
                error,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    final blueprint = _blueprint!;
    if (!blueprint.known) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.help_outline,
                size: 46,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text('这份 JSON 不是认得的工作流', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Text(
                blueprint.warnings.join('\n'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= kWideLayoutMinWidth;
        final canvas = _canvasArea();
        final panel = _panel(theme, blueprint);
        // 分栏**不画分隔线**：右侧（窄屏是下侧）是"与正文并排的二级面板"，
        // 走 `sidebar` 角色，与画布靠底色差分开（`ui-conventions.md` §10）。
        final panelSurface = Material(
          color: AppSurfaces.sidebar(theme.colorScheme),
          child: panel,
        );
        if (wide) {
          return Row(
            children: [
              Expanded(child: canvas),
              if (_panelOpen) SizedBox(width: 380, child: panelSurface),
            ],
          );
        }
        return Column(
          children: [
            Expanded(child: canvas),
            if (_panelOpen)
              SizedBox(
                height: (constraints.maxHeight * 0.42).clamp(200.0, 420.0),
                child: panelSurface,
              ),
          ],
        );
      },
    );
  }

  /// 这份蓝图"该怎么看"的说明：API 格式没有坐标、这次没连上 ComfyUI、
  /// 改过还没带走，以及后端给的原话。
  ///
  /// 这些内容以前是一条**常驻横幅**压在 AppBar 下方 —— 它天天在，画布却因此
  /// 少掉一截高度。现在只在需要时展开：AppBar 上一个信息按钮，加体检页顶部
  /// 的一张说明卡。
  List<String> _environmentNotes(WorkflowBlueprint blueprint) {
    return [
      if (widget.readOnly)
        widget.readOnlyReason ??
            '这份工作流已绑定画廊产物，蓝图只读：参数、节点状态与标题都不能改。'
                '要改的话先「复制」出去，另存成一份新的工作流。',
      if (blueprint.autoLayout)
        '这是 API 格式节点图，它没有保存画布坐标，位置是自动排出来的，'
            '与你在 ComfyUI 里看到的那张图不是同一张（它只含真正被执行的节点）。',
      if (!blueprint.objectInfo)
        '这次没连上 ComfyUI，拿不到节点定义，只做了结构检查。'
            '因此判不出"哪个插口是必填"和"这两根线的类型对不对"。',
      if (_dirty) '改完的参数会自动复检，不写回原文件。要带走请用「复制」或「保存」。',
      ...blueprint.warnings,
    ];
  }

  Widget _notesButton(ThemeData theme, WorkflowBlueprint blueprint) {
    final notes = _environmentNotes(blueprint);
    if (notes.isEmpty) return const SizedBox.shrink();
    return IconButton(
      key: const Key('blueprint-notes'),
      tooltip: '这份蓝图的说明',
      onPressed: () => _showNotes(theme, blueprint),
      icon: Icon(
        Icons.info_outline,
        // 说明里含"判不了类型 / 拿不到节点定义"这类会影响结论的话时，
        // 用主色提示一下；纯排版说明保持中性色。
        color: !blueprint.objectInfo || blueprint.warnings.isNotEmpty
            ? theme.colorScheme.primary
            : null,
      ),
    );
  }

  /// 点顶栏那把锁：把这**一份**为什么只读说清楚（不是每个入口各写一套文案）。
  Future<void> _showReadOnlyReason() {
    final reason =
        widget.readOnlyReason ??
        '这份工作流已绑定画廊产物，蓝图只读：参数、节点状态与标题都不能改。'
            '要改的话先「复制」出去，另存成一份新的工作流。';
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('这份工作流是只读的'),
        content: SizedBox(
          width: 420,
          child: Text(reason, style: Theme.of(ctx).textTheme.bodyMedium),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _showNotes(ThemeData theme, WorkflowBlueprint blueprint) {
    final notes = _environmentNotes(blueprint);
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('这份蓝图的说明'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: MarkdownText(
              notes.map((note) => '- $note').join('\n'),
              style: Theme.of(ctx).textTheme.bodyMedium,
              selectable: true,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  //  右侧 / 下侧面板
  // -------------------------------------------------------------------------
  Widget _panel(ThemeData theme, WorkflowBlueprint blueprint) {
    final node = _selectedId == null ? null : blueprint.nodeById(_selectedId!);
    final notes = _environmentNotes(blueprint);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${blueprint.isUi ? '界面格式' : 'API 格式'} · ${blueprint.nodes.length} 节点 / '
                  '${blueprint.edges.length} 连线 / ${blueprint.groups.length} 分组'
                  '${_selectedId == null ? '' : ' · 已选 #$_selectedId'}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
              if (_loading)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
          child: SegmentedButton<bool>(
            segments: [
              const ButtonSegment(
                value: false,
                label: Text('节点'),
                icon: Icon(Icons.crop_square, size: 16),
              ),
              ButtonSegment(
                value: true,
                label: Text('体检 ${blueprint.issues.length}'),
                icon: const Icon(Icons.fact_check_outlined, size: 16),
              ),
            ],
            selected: {_showIssues},
            onSelectionChanged: (value) =>
                setState(() => _showIssues = value.first),
            showSelectedIcon: false,
          ),
        ),
        // 页签与下面的内容之间**不画线**：这块面板整体是 `sidebar` 底色，
        // 分段靠留白与页签自己的选中态（`ui-conventions.md` §10）。
        const SizedBox(height: 6),
        Expanded(
          child: _showIssues
              ? _issuesList(theme, blueprint, notes)
              : (node == null
                    ? _emptySelection(theme)
                    : _nodeDetails(theme, blueprint, node)),
        ),
      ],
    );
  }

  Widget _emptySelection(ThemeData theme) => Center(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.touch_app_outlined,
            size: 36,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(height: 10),
          Text(
            '点画布上的任意节点看它的参数、插口与接线问题',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '滚轮缩放 · 拖动平移',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _issuesList(
    ThemeData theme,
    WorkflowBlueprint blueprint,
    List<String> notes,
  ) {
    // ⚠ **不用懒构建的 `ListView`**（理由与「节点」页那份一样，见 `_nodeDetails`）：
    // 体检卡的高度差很大（一条一句话 / 一条带修法 + 十几个节点胶囊），
    // 估算总长会让滚动条滑块来回跳。
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 说明卡只在真的有事要说时出现（正常情况下一条都不占）。
          if (notes.isNotEmpty) _notesCard(theme, notes),
          if (blueprint.issues.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_circle_outline,
                    size: 40,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 10),
                  Text('接线体检没发现问题', style: theme.textTheme.bodyMedium),
                ],
              ),
            )
          else
            for (final issue in blueprint.issues) _issueCard(theme, issue),
        ],
      ),
    );
  }

  /// 体检页顶部的说明卡：那些"这份图怎么看"的话都在这里，不再常驻压着画布。
  Widget _notesCard(ThemeData theme, List<String> notes) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.info_outline,
                size: 15,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(width: 6),
              Text('这份蓝图的说明', style: theme.textTheme.labelSmall),
            ],
          ),
          const SizedBox(height: 4),
          MarkdownText(
            notes.map((note) => '- $note').join('\n'),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            selectable: false,
          ),
        ],
      ),
    );
  }

  Widget _issueCard(ThemeData theme, BlueprintIssue issue) {
    final colour = issue.isError
        ? theme.colorScheme.error
        // 警告走语义色（浅色白卡上，固定琥珀只有约 2:1）
        : issue.isWarn
        ? AppColors.ofTheme(theme).warning
        : theme.colorScheme.primary;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: AppPressable(
        onTap: issue.nodes.isEmpty
            ? null
            : () => setState(() {
                _selectedId = issue.nodes.first;
                _panelWidget = null;
                _showIssues = false;
              }),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    issue.isError
                        ? Icons.error_outline
                        : issue.isWarn
                        ? Icons.warning_amber_outlined
                        : Icons.info_outline,
                    size: 15,
                    color: colour,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      issue.title,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colour,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              // ⚠ 后端这几段文案包含 markdown（`` `comfy_load_workflow` ``、`**加粗**`、
              // 以及本仓库约定的 `##强调##`）。用 `Text` 直接显示会呈现**字面的反引号和井号**
              // —— 表现为"到处都是 markdown 格式文案，但没有渲染"。
              MarkdownText(
                issue.detail,
                style: theme.textTheme.bodySmall,
                selectable: false,
              ),
              if (issue.fix != null) ...[
                const SizedBox(height: 6),
                MarkdownText(
                  '修法是 ${issue.fix}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                  selectable: false,
                ),
              ],
              if (issue.nodes.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final id in issue.nodes.take(12))
                      ActionChip(
                        label: Text('#$id', style: theme.textTheme.labelSmall),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() {
                          _selectedId = id;
                          _panelWidget = null;
                          _showIssues = false;
                        }),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _nodeDetails(
    ThemeData theme,
    WorkflowBlueprint blueprint,
    BlueprintNode node,
  ) {
    final issues = blueprint.issuesForNode(node.id);
    final note = isBlueprintNote(node);
    // ⚠ **不用懒构建的 `ListView`**（2026-12-13 用户报"滚动条滚动时突变"，与 9 月
    // 聊天列表那次同一个根因）：懒构建只对**已经布局过的**子项知道真高度，
    // 还没滚到的那几块只能按"已建部分的平均高"估总长；一段几十行的提示词
    // 与几行小标题差着两个数量级，估算一换，`pixels / maxScrollExtent` 算出来的
    // 滑块长度与位置就跟着跳。
    // 这里的内容是**一个节点**的几块详情（不是上千行的列表），
    // `SingleChildScrollView + Column` 把真高一次性量出来，
    // `maxScrollExtent` 从第一帧起精确 —— 滑块全程不变，代价可以忽略。
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            node.displayTitle,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          SelectableText(
            '${node.className} · 节点 #${node.id}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _chip(theme, _kindLabel(node)),
              if (node.frontendOnly) _chip(theme, '只在界面里'),
              if (node.bypassed)
                _chip(theme, '旁路', color: AppColors.ofTheme(theme).warning)
              else if (node.muted)
                _chip(theme, '静音', color: AppColors.ofTheme(theme).warning),
            ],
          ),
          if (issues.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
              decoration: BoxDecoration(
                color: AppSurfaces.fill(theme.colorScheme),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < issues.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    // 这几行也带 markdown，别让反引号与井号原样露出来
                    MarkdownText(
                      '${issues[i].isError
                          ? '错误'
                          : issues[i].isWarn
                          ? '警告'
                          : '提示'}，${issues[i].title}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        // 错误 / 警告 / 提示三档各自取语义色
                        color: issues[i].isError
                            ? theme.colorScheme.error
                            : issues[i].isWarn
                            ? AppColors.ofTheme(theme).warning
                            : AppColors.ofTheme(theme).info,
                      ),
                      selectable: false,
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          _sectionHeader(theme, '节点设置'),
          const SizedBox(height: 6),
          _editCard(theme, node),
          const SizedBox(height: 16),
          if (note) ...[
            _sectionHeader(
              theme,
              '内容',
              trailing: _copyButton(theme, _noteText(node), label: '注释正文'),
            ),
            const SizedBox(height: 6),
            _noteCard(theme, node),
          ] else ...[
            _sectionHeader(theme, '参数', count: node.widgets.length),
            const SizedBox(height: 6),
            _paramCard(theme, node),
          ],
          const SizedBox(height: 16),
          _sectionHeader(theme, '输入插口', count: node.inputs.length),
          const SizedBox(height: 6),
          _portCard(theme, blueprint, node, node.inputs),
          const SizedBox(height: 16),
          _sectionHeader(theme, '输出', count: node.outputs.length),
          const SizedBox(height: 6),
          _portCard(theme, blueprint, node, node.outputs),
        ],
      ),
    );
  }

  /// 分区标题（右侧可以带条数与一个动作，比如「内容」那一格的复制按钮）。
  Widget _sectionHeader(
    ThemeData theme,
    String title, {
    int? count,
    Widget? trailing,
  }) {
    return Row(
      children: [
        Text(
          title,
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (count != null) ...[
          const SizedBox(width: 6),
          Text(
            '$count',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
        if (title == '参数' && count != 0) ...[
          const Spacer(),
          Text(
            widget.readOnly ? '只读' : '点参数值就能改',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
        if (trailing != null) ...[const Spacer(), trailing],
      ],
    );
  }

  /// 文本类内容的复制按钮（注释正文 / 参数值共用）。
  ///
  /// 为什么要有它：提示词、注释这类内容本来就是"拿去别处用"的东西，
  /// 只给选中复制还得先拖一遍（长文本在检查器里拖选很容易漏首尾）。
  Widget _copyButton(ThemeData theme, String text, {required String label}) {
    return IconButton(
      tooltip: '复制$label',
      iconSize: 14,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 26, height: 26),
      onPressed: text.trim().isEmpty
          ? null
          : () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (!mounted) return;
              _toast('$label已复制');
            },
      icon: Icon(
        Icons.copy_rounded,
        size: 14,
        color: theme.colorScheme.outline,
      ),
    );
  }

  Widget _chip(ThemeData theme, String text, {Color? color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        // 节点类型胶囊：与 MetaChip 同一角色（fill）
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(color: color),
      ),
    );
  }

  String _kindLabel(BlueprintNode node) => switch (node.kind) {
    'note' => '注释',
    'reroute' => '转发',
    'variable' => '变量',
    'broadcast' => '广播',
    'display' => '显示',
    'bypasser' => '开关',
    'subgraph' => '组节点',
    'unknown' => '本机没有',
    _ => '节点',
  };

  /// 编辑区：标题 + 节点状态。只读时只如实显示，不给任何输入控件。
  Widget _editCard(ThemeData theme, BlueprintNode node) {
    if (widget.readOnly) {
      final state = node.muted
          ? '静音'
          : node.bypassed
          ? '旁路'
          : '正常';
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppSurfaces.fill(theme.colorScheme),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _readOnlyField(
              theme,
              '标题',
              node.title.trim().isEmpty ? '（用类名）' : node.title,
            ),
            const SizedBox(height: 8),
            _readOnlyField(theme, '节点状态', state),
            const SizedBox(height: 6),
            Text(
              '这份工作流已绑定画廊产物：以上内容只读，避免改掉产物当时的运行参数。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            // 换节点要重建（`initialValue` 只在首帧生效）
            key: ValueKey('title-${node.id}-${node.title}'),
            initialValue: node.title,
            decoration: const InputDecoration(
              labelText: '标题',
              hintText: '留空就显示类名',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onFieldSubmitted: (value) {
              if (_editor?.setNodeTitle(node.id, value) == true) _afterEdit();
            },
          ),
          const SizedBox(height: 12),
          Text('节点状态', style: theme.textTheme.labelSmall),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: kNodeModeNormal, label: Text('正常')),
                ButtonSegment(value: kNodeModeBypassed, label: Text('旁路')),
                ButtonSegment(value: kNodeModeMuted, label: Text('静音')),
              ],
              selected: {node.mode},
              onSelectionChanged: (value) {
                if (_editor?.setNodeMode(node.id, value.first) == true) {
                  _afterEdit();
                }
              },
              showSelectedIcon: false,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '旁路是数据穿过去但不执行这个节点，静音是它和它的下游都拿不到东西',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }

  /// 只读的一行"名称 | 值"（与参数行同一套观感，只是不可点）。
  Widget _readOnlyField(ThemeData theme, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: kBlueprintParamLabelWidth,
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SelectableText(value, style: theme.textTheme.bodySmall),
        ),
      ],
    );
  }

  /// 注释类节点的正文（`Note` / `MarkdownNote` 只有一个整段字符串）。
  Widget _noteCard(ThemeData theme, BlueprintNode node) {
    final text = _noteText(node);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(10),
      ),
      child: text.trim().isEmpty
          ? Text(
              '这张注释是空的',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            )
          // 注释正文本身就是给人读的：可选中复制，长文由外面的列表滚动承接。
          : SelectableText(text, style: theme.textTheme.bodySmall),
    );
  }

  /// 注释节点的正文（空节点给空串；复制按钮与正文卡共用这一份）。
  String _noteText(BlueprintNode node) =>
      node.widgets.isEmpty ? '' : blueprintWidgetText(node.widgets.first.value);

  Widget _paramCard(ThemeData theme, BlueprintNode node) {
    if (node.widgets.isEmpty) {
      return Text(
        '这个节点没有参数',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.outline,
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final widget in node.widgets) _widgetRow(theme, node, widget),
        ],
      ),
    );
  }

  /// 一个参数一行，**左侧名称（不变）、右侧值（可变）**。
  ///
  /// 平时是完整展示（长文本露多行、布尔是"开 / 关"胶囊），点一下才在**这一行下面**
  /// 展开编辑框；右侧面板是检查器，主编辑入口在画布上的参数格子里。
  ///
  /// ⚠ 类型是从**当前值**推的，不是从 `/object_info` 推的 —— 蓝图里没有控件声明，
  /// 所以这里只保证"改得动、改得准"，不假装知道取值范围。
  Widget _widgetRow(ThemeData theme, BlueprintNode node, BlueprintWidget item) {
    final value = item.value;
    final boolValue = value is bool ? value : null;
    // 选项参数（下拉框）与布尔一样：控件本身就是"改值"，不需要再展开一个输入框。
    final choice = item.isChoice;
    final canEdit = !widget.readOnly && _editor?.editable == true;
    final editingThis = canEdit && _panelWidget == item.index;
    final canExpand = boolValue == null && !choice;

    final row = Padding(
      padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: kBlueprintParamLabelWidth,
            child: Text(
              item.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: boolValue != null
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: _boolBadge(
                      theme,
                      boolValue,
                      onChanged: canEdit
                          ? (next) => _commitWidget(node, item, next)
                          : null,
                    ),
                  )
                : choice && canEdit
                ? _ChoiceField(
                    key: ValueKey(
                      'panel-choice-${node.id}-${item.index}-$value',
                    ),
                    value: value,
                    options: item.options,
                    inline: false,
                    autoOpen: false,
                    fontSize: 12,
                    onCommit: (next) => _commitWidget(node, item, next),
                  )
                : _valueView(theme, value, editing: editingThis),
          ),
          if (canEdit && canExpand)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Icon(
                editingThis ? Icons.expand_less : Icons.edit_outlined,
                size: 15,
                color: editingThis
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outline,
              ),
            ),
        ],
      ),
    );

    if (!canEdit) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPressable(
          borderRadius: BorderRadius.circular(8),
          onTap: canExpand
              ? () => setState(
                  () => _panelWidget = editingThis ? null : item.index,
                )
              : null,
          child: row,
        ),
        if (editingThis && canExpand)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: _PanelWidgetField(
              // 换值 / 换行要重建（`initialValue` 只在首帧生效）
              key: ValueKey('panel-widget-${node.id}-${item.index}-$value'),
              initial: value?.toString() ?? '',
              numeric: value is num,
              multiline:
                  value is String &&
                  (value.contains('\n') ||
                      value.length > 48 ||
                      isBlueprintMultilineWidget(node, item)),
              onCommit: (text) {
                _commitWidget(node, item, coerceWidgetValue(text, value));
              },
              onCancel: () => setState(() => _panelWidget = null),
            ),
          ),
      ],
    );
  }

  void _commitWidget(BlueprintNode node, BlueprintWidget widget, Object? next) {
    if (_editor?.setWidgetValue(node.id, widget.index, next) == true) {
      setState(() => _panelWidget = null);
      _afterEdit();
    }
  }

  /// 布尔值：只读时是"开 / 关"胶囊，可编辑时直接是开关。
  ///
  /// 以前这里（以及画布上的就地编辑器）把布尔当字符串改 —— 界面显示 `true`，
  /// 改完写回去的却是 `"true"` 这个字符串，转换时参数类型就不对了。
  Widget _boolBadge(
    ThemeData theme,
    bool value, {
    ValueChanged<bool>? onChanged,
  }) {
    if (onChanged != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Switch(value: value, onChanged: onChanged),
          const SizedBox(width: 2),
          Text(
            value ? '开' : '关',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: value
            ? theme.colorScheme.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        border: Border.all(
          color: value ? theme.colorScheme.primary : theme.colorScheme.outline,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        value ? '开' : '关',
        style: theme.textTheme.labelSmall?.copyWith(
          color: value
              ? theme.colorScheme.primary
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _valueView(ThemeData theme, Object? value, {required bool editing}) {
    final text = blueprintWidgetText(value);
    // 这一行正在展开编辑时，值由下面的输入框承接，这里只显示一行提示，
    // 避免和输入框重复；没展开时按完整内容显示。
    final display = editing
        ? text.replaceAll(RegExp(r'\s+'), ' ').trim()
        : text;
    if (editing) {
      return Text(
        display.isEmpty ? '—' : display,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    final empty = display.trim().isEmpty;
    // ⚠ 多行文本**不设行数上限**（2026-12-13 用户报：详情里一段提示词只能看到 6 行）。
    // 检查器本身是 `ListView`，长文由整页滚动承接；截断只会让人看不到自己写了什么。
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: SelectableText(
            empty ? '—' : display,
            style: theme.textTheme.bodySmall,
          ),
        ),
        // 文本类参数（提示词 / 反推结果 / 文件名）给一个复制按钮：
        // 这些内容本来就是拿去别处用的，在检查器里长按拖选很容易漏掉首尾。
        if (!empty && value is String) _copyButton(theme, text, label: '参数值'),
      ],
    );
  }

  /// 一组插口：统一放在一张浅底卡片里，类型用等宽小标签标出来。
  Widget _portCard(
    ThemeData theme,
    WorkflowBlueprint blueprint,
    BlueprintNode node,
    List<BlueprintPort> ports,
  ) {
    if (ports.isEmpty) {
      return Text(
        '没有',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.outline,
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final port in ports) _portRow(theme, blueprint, node, port),
        ],
      ),
    );
  }

  Widget _portRow(
    ThemeData theme,
    WorkflowBlueprint blueprint,
    BlueprintNode node,
    BlueprintPort port,
  ) {
    final issues = blueprint.issuesForSlot(node.id, port.name);
    final connected = port.link != null || port.links.isNotEmpty;
    final colour = issues.any((issue) => issue.isError)
        ? theme.colorScheme.error
        : issues.any((issue) => issue.isWarn)
        ? AppColors.ofTheme(theme).warning
        : theme.colorScheme.outline;
    final notes = <String>[if (port.widget) '控件', if (port.isOpenSocket) '空着'];
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
      child: Row(
        children: [
          Icon(
            connected ? Icons.link : Icons.link_off,
            size: 14,
            color: connected ? theme.colorScheme.outline : colour,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              port.name.isEmpty ? '(未命名)' : port.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: issues.isEmpty ? null : colour,
              ),
            ),
          ),
          if (port.type.isNotEmpty) ...[
            const SizedBox(width: 6),
            _chip(theme, port.type),
          ],
          if (notes.isNotEmpty) ...[
            const SizedBox(width: 6),
            Text(
              notes.join(' · '),
              style: theme.textTheme.labelSmall?.copyWith(color: colour),
            ),
          ],
          if (issues.isNotEmpty) ...[
            const SizedBox(width: 4),
            Tooltip(
              message: issues.map((issue) => issue.title).join('\n'),
              child: Icon(
                Icons.report_problem_outlined,
                size: 14,
                color: colour,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 面板里"参数名"那一列的宽度。
///
/// 与画布上的两列布局保持同一观感（名称窄、值宽）：
/// 显示形式为：text（不变） | xxx...（可变）。
const double kBlueprintParamLabelWidth = 96;

/// 文本框里的字符串 → 原来的类型（数字还是数字，布尔还是布尔，列表还是列表）。
///
/// ⚠ 类型是从**当前值**推的，不是从 `/object_info` 推的 —— 蓝图里没有控件声明，
/// 所以这里只保证"改得动、改得准"，不假装知道取值范围。
///
/// 布尔必须走这里：界面上曾经把布尔渲染成文本框（值显示 `true`），改完写回的是
/// `"true"` 这个字符串，ComfyUI 收到的参数类型就不对了。
Object? coerceWidgetValue(String text, Object? previous) {
  if (previous is bool) {
    final t = text.trim().toLowerCase();
    if (t == 'true' || t == '1' || t == '开' || t == '是') return true;
    if (t == 'false' || t == '0' || t == '关' || t == '否') return false;
    return previous;
  }
  if (previous is int) return int.tryParse(text.trim()) ?? previous;
  if (previous is double) return double.tryParse(text.trim()) ?? previous;
  if (previous is List) {
    final parts = text
        .split(',')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.length != previous.length) return parts;
    return [
      for (var i = 0; i < parts.length; i++)
        coerceWidgetValue(parts[i], previous[i]),
    ];
  }
  return text;
}

/// 面板里的一个参数值输入框。
///
/// 单独做成 StatefulWidget 只为一件事：**它自己持有 `TextEditingController`**，
/// 这样「保存」拿到的就是当前文本，而「取消」可以整段丢掉。
///
/// 这里**刻意不挂 `onTapOutside` 提交**：面板里的编辑框有明确的保存 / 取消按钮，
/// 点到别处只是把焦点挪走（编辑框还在），不会出现"点一下别处就替我保存了"。
class _PanelWidgetField extends StatefulWidget {
  final String initial;
  final bool numeric;

  /// 多行文本（提示词 / 注释）：按行编辑，回车是换行。
  final bool multiline;
  final ValueChanged<String> onCommit;
  final VoidCallback onCancel;

  const _PanelWidgetField({
    super.key,
    required this.initial,
    required this.numeric,
    required this.multiline,
    required this.onCommit,
    required this.onCancel,
  });

  @override
  State<_PanelWidgetField> createState() => _PanelWidgetFieldState();
}

class _PanelWidgetFieldState extends State<_PanelWidgetField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _commit() => widget.onCommit(_controller.text);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          // 面板里"参数值"那一格的稳定锚点（用例按它定位；画布上的就地编辑器另有 key）
          key: const Key('blueprint-panel-widget-field'),
          controller: _controller,
          autofocus: true,
          keyboardType: widget.numeric
              ? const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                )
              : TextInputType.multiline,
          // 多行就真的给多行：以前不管值里有没有换行都是单行框。
          // 行数**不设上限**（2026-12-13）：提示词动辄几十行，框到 10 行就只能靠框内滚动
          // 改一段看一段；框跟着内容长、整页滚动才是看得全的改法。
          minLines: widget.multiline ? 3 : 1,
          maxLines: widget.multiline ? null : 1,
          textInputAction: widget.multiline
              ? TextInputAction.newline
              : TextInputAction.done,
          style: theme.textTheme.bodySmall,
          decoration: const InputDecoration(
            isDense: true,
            border: OutlineInputBorder(),
          ),
          onSubmitted: widget.multiline ? null : (_) => _commit(),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(onPressed: widget.onCancel, child: const Text('取消')),
            const SizedBox(width: 4),
            FilledButton(onPressed: _commit, child: const Text('保存')),
          ],
        ),
      ],
    );
  }
}

/// 一个参数是"从候选值里挑一个"（ComfyUI 的下拉框）：**点开列表挑**，不再让人手打。
///
/// 候选值来自后端 `/object_info`（[BlueprintWidget.options]）；拿不到时候选为空、
/// 这个控件不会被用到（界面退回文本框）。
///
/// 画布上用 [inline] 贴在参数格子里（尺寸随缩放），面板里用常规大小。
/// [autoOpen] 只在画布上开：点一下参数就把列表弹出来，一次点击就能选完。
class _ChoiceField extends StatefulWidget {
  final Object? value;
  final List<String> options;
  final bool inline;
  final bool autoOpen;
  final double fontSize;
  final Color? background;
  final Color? textColor;
  final ValueChanged<String> onCommit;

  const _ChoiceField({
    super.key,
    required this.value,
    required this.options,
    required this.inline,
    required this.autoOpen,
    required this.fontSize,
    this.background,
    this.textColor,
    required this.onCommit,
  });

  @override
  State<_ChoiceField> createState() => _ChoiceFieldState();
}

class _ChoiceFieldState extends State<_ChoiceField> {
  final MenuController _menu = MenuController();

  /// 菜单项只建一次：`ckpt_name` / `lora_name` 这类候选可能有几百上千条，
  /// 画布上拖动时每帧重建一遍会直接卡住（菜单项与当前值绑定，值变了才重建）。
  List<Widget>? _items;

  /// 已经选中过一项：此时菜单关闭是"选完了"，不是"点外面取消"。
  bool _selected = false;
  bool _autoOpened = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _items = null;
  }

  @override
  void didUpdateWidget(covariant _ChoiceField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value ||
        !listEquals(oldWidget.options, widget.options)) {
      _items = null;
    }
  }

  List<Widget> _menuItems(BuildContext context) {
    final current = widget.value?.toString();
    return _items ??= menuChildrenOf<String>(
      context,
      spec: [
        for (final option in widget.options)
          MenuOption(
            value: option,
            label: option,
            trailingIcon: option == current ? Icons.check : null,
          ),
      ],
      onSelected: (selected) {
        _selected = true;
        _menu.close();
        if (selected != current) widget.onCommit(selected);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.autoOpen && !_autoOpened) {
      _autoOpened = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_selected) _menu.open();
      });
    }
    final current = widget.value?.toString();
    final label = (current == null || current.isEmpty) ? '—' : current;
    final colour = widget.inline
        ? (widget.textColor ?? theme.colorScheme.onSurface)
        : theme.colorScheme.onSurface;

    final button = Container(
      padding: widget.inline
          ? const EdgeInsets.only(left: 4, right: 0)
          : const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      constraints: widget.inline ? null : const BoxConstraints(minHeight: 30),
      decoration: widget.inline
          ? BoxDecoration(
              color: widget.background,
              borderRadius: BorderRadius.circular(3),
              border: Border.all(
                color: theme.colorScheme.primary.withValues(alpha: 0.9),
                width: 1,
              ),
            )
          : BoxDecoration(
              border: Border.all(
                color:
                    AppSurfaces.raisedBorder(theme.colorScheme) ??
                    theme.colorScheme.outlineVariant,
              ),
              borderRadius: BorderRadius.circular(6),
            ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: widget.fontSize,
                height: 1.1,
                color: colour,
              ),
            ),
          ),
          Icon(
            Icons.arrow_drop_down,
            size: widget.fontSize + 5,
            color: theme.colorScheme.outline,
          ),
        ],
      ),
    );

    return MenuAnchor(
      controller: _menu,
      style: appMenuStyle(theme),
      menuChildren: _menuItems(context),
      builder: (context, controller, _) => AppPressable(
        borderRadius: BorderRadius.circular(widget.inline ? 3 : 6),
        onTap: () => controller.isOpen ? controller.close() : controller.open(),
        child: button,
      ),
    );
  }
}

/// 画布上的**就地参数编辑器**：一个贴在那行参数格子上的输入框。
///
/// 编辑就在蓝图上做：点一下节点里的参数格子，光标直接落进格子里 ——
/// 不用先开编辑模式，也不会在别处弹出另一个输入框。
///
/// [inline] = true 时输入框与格子**完全重合**（底色、字号、对齐都沿用画布上的那一格）；
/// 缩得太小时由调用方改成浮层（[inline] = false），只有这一种情况才有卡片外观。
///
/// ⚠ 它**不能**放进 `InteractiveViewer` 里面：那样控件会跟着缩放一起糊，
/// 内嵌的 `TextField` 还会跟画布的拖动抢手势。这里是由调用方按当前矩阵投影出来的
/// **屏幕坐标**位置（见 `_inlineEditor`）。
class _InlineWidgetEditor extends StatefulWidget {
  final Object? value;
  final bool multiline;

  /// 贴在参数格子里（而不是浮层卡片）。
  final bool inline;
  final double fontSize;

  /// [inline] 时与画布一致的格子底色 / 字色。
  final Color? background;
  final Color? textColor;

  final ValueChanged<Object?> onCommit;
  final VoidCallback onCancel;

  const _InlineWidgetEditor({
    super.key,
    required this.value,
    required this.multiline,
    required this.inline,
    required this.fontSize,
    this.background,
    this.textColor,
    required this.onCommit,
    required this.onCancel,
  });

  @override
  State<_InlineWidgetEditor> createState() => _InlineWidgetEditorState();
}

class _InlineWidgetEditorState extends State<_InlineWidgetEditor> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value?.toString() ?? '',
  );
  final FocusNode _focus = FocusNode();

  /// 只结算一次：提交之后控件会被父级收掉，此时焦点变化会再来一次。
  bool _settled = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    // 点到别处 = **提交**（不是丢弃）：把刚打的字丢掉比"多改一次"更气人。
    if (!_focus.hasFocus) _commit();
  }

  void _commit() {
    if (_settled) return;
    _settled = true;
    widget.onCommit(coerceWidgetValue(_controller.text, widget.value));
  }

  void _cancel() {
    if (_settled) return;
    _settled = true;
    widget.onCancel();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _cancel();
      return KeyEventResult.handled;
    }
    // 多行里回车是换行；提交用 Ctrl+Enter（与常见编辑器一致）。
    if (widget.multiline &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        HardwareKeyboard.instance.isControlPressed) {
      _commit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colour = widget.inline
        ? (widget.textColor ?? theme.colorScheme.onSurface)
        : theme.colorScheme.onSurface;
    final field = Focus(
      // 不抢焦点，只借焦点链接住 TextField 没处理的键（Esc / Ctrl+Enter）。
      canRequestFocus: false,
      onKeyEvent: _onKey,
      child: TextField(
        key: const Key('blueprint-inline-widget-field'),
        controller: _controller,
        focusNode: _focus,
        autofocus: true,
        // `expands` + `maxLines: null`：高度交给外面那一格，
        // 多行内容在格子里滚动，不把输入框撑出屏幕。
        expands: widget.multiline,
        minLines: widget.multiline ? null : 1,
        maxLines: widget.multiline ? null : 1,
        // 与画布一致：单行值右对齐，多行块左对齐。
        textAlign: widget.multiline ? TextAlign.left : TextAlign.right,
        textAlignVertical: TextAlignVertical.center,
        keyboardType: widget.multiline
            ? TextInputType.multiline
            : widget.value is num
            ? const TextInputType.numberWithOptions(decimal: true, signed: true)
            : TextInputType.text,
        textInputAction: widget.multiline
            ? TextInputAction.newline
            : TextInputAction.done,
        style: TextStyle(fontSize: widget.fontSize, height: 1.1, color: colour),
        cursorColor: theme.colorScheme.primary,
        decoration: InputDecoration(
          isCollapsed: true,
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: widget.multiline
              ? const EdgeInsets.fromLTRB(6, 4, 6, 4)
              : const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        ),
        onSubmitted: widget.multiline ? null : (_) => _commit(),
        // 点到别处 = 提交（与失焦同一条路；`onTapOutside` 让它不依赖平台差异）
        onTapOutside: (_) => _commit(),
      ),
    );

    if (widget.inline) {
      // 贴合格子：圆角与画布上那一格一致（右侧圆角），描边用主色表明"正在编辑"。
      return Container(
        decoration: BoxDecoration(
          color: widget.background,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(
            color: theme.colorScheme.primary.withValues(alpha: 0.9),
            width: 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: field,
      );
    }

    // 浮层（只在缩放得很小、格子放不下输入框时出现）：仍然贴在这一格旁边。
    final border = AppSurfaces.raisedBorder(theme.colorScheme);
    return Material(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: border == null ? BorderSide.none : BorderSide(color: border),
      ),
      color: AppSurfaces.raised(theme.colorScheme),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: field,
      ),
    );
  }
}
