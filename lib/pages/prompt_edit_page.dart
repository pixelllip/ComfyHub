import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/file_drop.dart';
import '../core/layout_constants.dart';
import '../models/models.dart';
import '../state/library_store.dart';
import '../widgets/pressable.dart';
import '../widgets/settings_switch_row.dart';
import '../widgets/tag_editor.dart';
import '../widgets/workflow_viewer.dart';

/// 新建 / 编辑**预设**（提示词 + 生成参数 + 可选工作流）
class PromptEditPage extends StatefulWidget {
  final Prompt? prompt;

  /// 打开时预填的标签（例如从某个标签筛选里直接新建）
  final List<String> initialTags;

  const PromptEditPage({super.key, this.prompt, this.initialTags = const []});

  @override
  State<PromptEditPage> createState() => _PromptEditPageState();
}

class _PromptEditPageState extends State<PromptEditPage> {
  /// 与后端 `prompt_workflow::MAX_WORKFLOW_TEXT_BYTES` 同一条上限。
  static const int _maxWorkflowBytes = 32 * 1024 * 1024;

  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _title;
  late final TextEditingController _positive;
  late final TextEditingController _negative;
  late final TextEditingController _checkpoint;
  late final TextEditingController _sampler;
  late final TextEditingController _scheduler;
  late final TextEditingController _steps;
  late final TextEditingController _cfg;
  late final TextEditingController _seed;
  late final TextEditingController _width;
  late final TextEditingController _height;
  late final TextEditingController _batch;
  late final TextEditingController _notes;

  late PromptKind _kind;

  /// 发送模式：`keep` / `positive_only`（见 `Prompt.negativeMode` 的注释）。
  late String _negativeMode;
  late bool _favorite;

  /// AI 编辑锁：默认锁定；用户显式关掉这个开关才允许 AI 修改。
  late bool _locked;
  late List<String> _tags;
  late List<LoraRef> _loras;
  bool _saving = false;

  /// 这次要**新绑定 / 替换**的工作流原文（界面格式或 API 格式的 `.json`）。
  ///
  /// 存原文而不是路径：桌面拖进来的文件可能在「下载」目录，手机上后端则是另一台机器 ——
  /// 路径只在当前设备有意义。后端从原文认格式并按需做转换。
  String? _workflowJson;
  String? _workflowName;

  /// 用户点了「移除工作流」：保存时明确解绑（不点 = 保持原样）。
  bool _removeWorkflow = false;

  /// 页面占用期间把窗口拖放**接管**过来（见 `FileDrop.claim`）。
  Object? _dropClaim;

  bool get isNew => widget.prompt == null;

  @override
  void initState() {
    super.initState();
    final p = widget.prompt;
    _title = TextEditingController(text: p?.title ?? '');
    _positive = TextEditingController(text: p?.positivePrompt ?? '');
    _negative = TextEditingController(text: p?.negativePrompt ?? '');
    _checkpoint = TextEditingController(text: p?.checkpoint ?? '');
    _sampler = TextEditingController(text: p?.sampler ?? '');
    _scheduler = TextEditingController(text: p?.scheduler ?? '');
    _steps = TextEditingController(text: p?.steps?.toString() ?? '');
    _cfg = TextEditingController(text: p?.cfgScale?.toString() ?? '');
    _seed = TextEditingController(text: p?.seed?.toString() ?? '');
    _width = TextEditingController(text: p?.width?.toString() ?? '');
    _height = TextEditingController(text: p?.height?.toString() ?? '');
    _batch = TextEditingController(text: p?.batchSize?.toString() ?? '');
    _notes = TextEditingController(text: p?.notes ?? '');
    _kind = p?.kind ?? PromptKind.image;
    // 老后端 / 老数据没有这个字段时退回 keep（**绝不能默认成只发正面**）
    _negativeMode = p?.negativeMode ?? 'keep';
    _favorite = p?.favorite ?? false;
    // 新预设默认锁定；老后端没给这一列时也按锁定处理（只读永远比可写安全）
    _locked = p?.locked ?? true;
    _tags = [
      ...(p?.tags.map((e) => e.name) ?? const <String>[]),
      ...widget.initialTags.where(
        (t) => !(p?.tags.any((e) => e.name == t) ?? false),
      ),
    ];
    _loras = List.of(p?.loras ?? const <LoraRef>[]);
    // 拖进窗口的 JSON 只归这一页：否则 AI 工作台（常驻在 IndexedStack 里）
    // 会把同一份文件再挂成聊天附件。
    if (FileDrop.supported) {
      _dropClaim = FileDrop.claim(_acceptDropped);
    }
  }

  @override
  void dispose() {
    final claim = _dropClaim;
    if (claim != null) FileDrop.release(claim);
    for (final c in [
      _title,
      _positive,
      _negative,
      _checkpoint,
      _sampler,
      _scheduler,
      _steps,
      _cfg,
      _seed,
      _width,
      _height,
      _batch,
      _notes,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  int? _intOf(TextEditingController c) => int.tryParse(c.text.trim());
  double? _doubleOf(TextEditingController c) => double.tryParse(c.text.trim());

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// 一批拖进来的路径：只收 `.json`，一次只取第一份（预设只绑一条工作流）。
  void _acceptDropped(List<String> paths) {
    final jsonPaths = paths
        .where((path) => path.toLowerCase().endsWith('.json'))
        .toList(growable: false);
    if (jsonPaths.isEmpty) {
      _toast('这里只接受 ComfyUI 的工作流 .json 文件');
      return;
    }
    unawaited(_loadWorkflowFile(jsonPaths.first));
  }

  /// 点选工作流文件（桌面与手机同一个入口；桌面还支持直接拖进来）。
  Future<void> _pickWorkflow() async {
    final picked = await FilePicker.pickFiles(
      dialogTitle: '选择 ComfyUI 工作流 JSON',
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (picked.isEmpty) return;
    final path = picked.first.path;
    if (path == null || path.isEmpty) {
      _toast('读不到这个文件的路径，换一个文件再试');
      return;
    }
    await _loadWorkflowFile(path);
  }

  /// 读原文进内存（上限与后端一致）；真正认格式 / 转换在保存时由后端做。
  Future<void> _loadWorkflowFile(String path) async {
    try {
      final file = File(path);
      final size = await file.length();
      if (size == 0) {
        _toast('这个工作流文件是空的');
        return;
      }
      if (size > _maxWorkflowBytes) {
        _toast('工作流文件太大（${size ~/ 1024 ~/ 1024} MB，上限 32 MB）');
        return;
      }
      final text = await file.readAsString();
      if (!mounted) return;
      setState(() {
        _workflowJson = text;
        _workflowName = path.split(RegExp(r'[\\/]')).last;
        _removeWorkflow = false;
      });
    } catch (e) {
      _toast('读取工作流失败：$e');
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_positive.text.trim().isEmpty && _title.text.trim().isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('正向提示词和标题至少填一个')));
      return;
    }

    setState(() => _saving = true);
    final store = context.read<LibraryStore>();
    final draft = Prompt(
      id: widget.prompt?.id ?? 0,
      title: _title.text.trim(),
      kind: _kind,
      positivePrompt: _positive.text.trim(),
      negativePrompt: _negative.text.trim().isEmpty
          ? null
          : _negative.text.trim(),
      checkpoint: _checkpoint.text.trim().isEmpty
          ? null
          : _checkpoint.text.trim(),
      loras: _loras,
      sampler: _sampler.text.trim().isEmpty ? null : _sampler.text.trim(),
      scheduler: _scheduler.text.trim().isEmpty ? null : _scheduler.text.trim(),
      steps: _intOf(_steps),
      cfgScale: _doubleOf(_cfg),
      seed: _intOf(_seed),
      width: _intOf(_width),
      height: _intOf(_height),
      batchSize: _intOf(_batch),
      extraParams: widget.prompt?.extraParams ?? const {},
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
      negativeMode: _negativeMode,
      favorite: _favorite,
      locked: _locked,
      tags: _tags.map((e) => Tag(id: 0, name: e)).toList(),
    );

    try {
      final saved = isNew
          ? await store.api.createPrompt(draft, workflowJson: _workflowJson)
          : await store.api.updatePrompt(
              draft,
              workflowJson: _workflowJson,
              // 只有"明确移除且没有再选新文件"才解绑：
              // 普通编辑不带任何工作流字段，后端会保持原绑定。
              clearWorkflow: _removeWorkflow && _workflowJson == null,
            );
      if (!mounted) return;
      await store.refreshAll();
      if (!mounted) return;
      Navigator.of(context).pop(saved);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存失败: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(isNew ? '新建预设' : '编辑预设'),
        actions: [
          TextButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check),
            label: const Text('保存'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
          children: [
            TextFormField(
              controller: _title,
              decoration: const InputDecoration(
                labelText: '标题',
                hintText: '留空时会自动取正向提示词的开头',
              ),
            ),
            const SizedBox(height: 16),

            Text('生成类型', style: theme.textTheme.labelLarge),
            const SizedBox(height: 6),
            SegmentedButton<PromptKind>(
              segments: const [
                ButtonSegment(
                  value: PromptKind.image,
                  label: Text('生图'),
                  icon: Icon(Icons.image_outlined),
                ),
                ButtonSegment(
                  value: PromptKind.video,
                  label: Text('生视频'),
                  icon: Icon(Icons.movie_outlined),
                ),
                ButtonSegment(
                  value: PromptKind.audio,
                  label: Text('生音频'),
                  icon: Icon(Icons.music_note_outlined),
                ),
                ButtonSegment(
                  value: PromptKind.mixed,
                  label: Text('混合'),
                  icon: Icon(Icons.auto_awesome_mosaic_outlined),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() => _kind = s.first),
            ),
            const SizedBox(height: 18),

            TextFormField(
              controller: _positive,
              maxLines: 6,
              minLines: 4,
              decoration: const InputDecoration(
                labelText: '正向提示词 *',
                alignLabelWithHint: true,
                hintText: 'masterpiece, best quality, ...',
              ),
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _negative,
              maxLines: 4,
              minLines: 2,
              decoration: const InputDecoration(
                labelText: '负向提示词',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 10),
            // 发送模式：**部分 turbo 模型不支持负面提示词**，
            // 因此需要表达"只发正面"。这是**预设自身的属性**（写提示词时的意图）——
            // "目标工作流是否接受负面"属于另一件事，提交路径另有兜底检查。
            //
            // 2026-12-12：换成 `SettingsSwitchRow`（自带内边距与 Material 底色）：
            // `SwitchListTile(contentPadding: EdgeInsets.zero)` 贴边既难看、水波纹也出格
            // （`ui-conventions.md` §3）。
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SettingsSwitchRow(
                title: '只发正面提示词',
                subtitle:
                    '目标模型不认负面提示词时打开。发给 Comfy 执行时会去掉下面的负向提示词，'
                    '内容本身不受影响。',
                value: _negativeMode == 'positive_only',
                onChanged: (v) => setState(
                  () => _negativeMode = v ? 'positive_only' : 'keep',
                ),
              ),
            ),
            const SizedBox(height: 12),

            _section(theme, '工作流（可选）'),
            const SizedBox(height: 8),
            _buildWorkflowSection(theme),
            const SizedBox(height: 20),

            _section(theme, '生成参数'),
            const SizedBox(height: 10),
            TextFormField(
              controller: _checkpoint,
              decoration: const InputDecoration(labelText: '模型 / Checkpoint'),
            ),
            const SizedBox(height: 12),
            // 参数格按**本页可用宽度**排：窄窗口（360~899）两列、宽窗口三列。
            // 以前是固定的三列 Row，320/360 宽下三个输入框各只剩 ~90px，
            // 标签直接压到边框上（`ui-conventions.md` §2：窄了退回单列 / 两列）。
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = constraints.maxWidth >= kWideLayoutMinWidth
                    ? 3
                    : (constraints.maxWidth >= 520 ? 2 : 1);
                return _paramGrid(columns);
              },
            ),
            const SizedBox(height: 20),

            _section(theme, 'LoRA'),
            const SizedBox(height: 6),
            ..._buildLoras(theme),
            const SizedBox(height: 20),

            _section(theme, '标签'),
            const SizedBox(height: 6),
            TagEditor(
              value: _tags,
              onChanged: (v) => setState(() => _tags = v),
            ),
            const SizedBox(height: 20),

            TextFormField(
              controller: _notes,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: '备注',
                alignLabelWithHint: true,
                hintText: '记录踩坑 / 参数心得',
              ),
            ),
            const SizedBox(height: 12),
            SettingsSwitchRow(
              title: '允许 AI 编辑',
              subtitle: _locked
                  ? '已锁定：AI 只能读取这条预设。需要它在对话里改这一条时再打开。'
                  : '已解锁：AI 可以在对话里修改这条预设。',
              value: !_locked,
              onChanged: (v) => setState(() => _locked = !v),
            ),
            const SizedBox(height: 8),
            SettingsSwitchRow(
              title: '加入收藏',
              value: _favorite,
              onChanged: (v) => setState(() => _favorite = v),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(isNew ? '创建' : '保存修改'),
            ),
          ],
        ),
      ),
    );
  }

  /// 工作流：已有的话能看 / 能移除；新选一份则在保存时一起绑定。
  Widget _buildWorkflowSection(ThemeData theme) {
    final store = context.read<LibraryStore>();
    final existing = widget.prompt;
    final selectedName = _workflowName;
    final hasSelection = _workflowJson != null;
    final keepExisting =
        existing != null &&
        existing.hasWorkflow &&
        !hasSelection &&
        !_removeWorkflow;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasSelection)
          Row(
            children: [
              const Icon(Icons.check_circle_outline, size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '保存时绑定：${selectedName ?? '工作流'}',
                  style: theme.textTheme.bodyMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                        _workflowJson = null;
                        _workflowName = null;
                      }),
                child: const Text('取消选择'),
              ),
            ],
          )
        else if (keepExisting)
          Row(
            children: [
              const Icon(Icons.account_tree_outlined, size: 18),
              const SizedBox(width: 6),
              const Expanded(child: Text('已绑定工作流')),
              WorkflowButton(
                title: existing.title.isEmpty ? '未命名预设' : existing.title,
                load: () => store.api.promptWorkflow(existing.id),
                blueprint: store.api.workflowBlueprint,
                saveBlueprint: (raw, name) =>
                    store.api.saveWorkflow(raw: raw, name: name),
              ),
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(() => _removeWorkflow = true),
                child: const Text('移除'),
              ),
            ],
          )
        else if (_removeWorkflow)
          Row(
            children: [
              Icon(Icons.link_off, size: 18, color: theme.colorScheme.error),
              const SizedBox(width: 6),
              const Expanded(child: Text('保存后会移除这条预设的工作流')),
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(() => _removeWorkflow = false),
                child: const Text('撤销'),
              ),
            ],
          ),
        if (hasSelection || keepExisting || _removeWorkflow)
          const SizedBox(height: 8),
        AppPressable(
          onTap: _saving ? null : _pickWorkflow,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: hasSelection
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outlineVariant,
              ),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.upload_file_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 8),
                Text(
                  hasSelection
                      ? '拖入另一个 JSON 可替换'
                      : FileDrop.supported
                      ? '把工作流 JSON 拖到这里'
                      : '选择工作流 JSON 文件',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  FileDrop.supported
                      ? '也可以点击选择文件。支持 ComfyUI 保存的工作流（界面格式需要 ComfyUI 在线）'
                            '与「导出（API）」的节点图。'
                      : '支持 ComfyUI 保存的工作流（界面格式需要 ComfyUI 在线）与「导出（API）」的节点图。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _section(ThemeData theme, String title) => Row(
    children: [
      Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
      const SizedBox(width: 8),
      Expanded(child: Divider(color: theme.dividerColor)),
    ],
  );

  /// 生成参数的格子：按 [columns] 列铺开，放不下就整格换行。
  ///
  /// 每一格都是 `Expanded` 的等宽单元（`Wrap` 里用固定宽度会让最后一行参差），
  /// 所以这里用手工分行而不是 `Wrap`：列数由调用方按可用宽度算好。
  Widget _paramGrid(int columns) {
    final fields = <Widget>[
      TextFormField(
        controller: _sampler,
        decoration: const InputDecoration(labelText: '采样器 Sampler'),
      ),
      TextFormField(
        controller: _scheduler,
        decoration: const InputDecoration(labelText: '调度器 Scheduler'),
      ),
      _numField(_steps, '步数 Steps', integer: true),
      _numField(_cfg, 'CFG'),
      _numField(_seed, 'Seed', integer: true),
      _numField(_width, '宽', integer: true),
      _numField(_height, '高', integer: true),
      _numField(_batch, '批量', integer: true),
    ];
    final rows = <Widget>[];
    for (var i = 0; i < fields.length; i += columns) {
      final end = (i + columns).clamp(0, fields.length);
      final row = fields.sublist(i, end);
      if (rows.isNotEmpty) rows.add(const SizedBox(height: 12));
      rows.add(
        Row(
          children: [
            for (var j = 0; j < columns; j++) ...[
              if (j > 0) const SizedBox(width: 12),
              Expanded(
                child: j < row.length ? row[j] : const SizedBox.shrink(),
              ),
            ],
          ],
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  Widget _numField(
    TextEditingController controller,
    String label, {
    bool integer = false,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.allow(
          integer ? RegExp(r'[0-9\-]') : RegExp(r'[0-9\.\-]'),
        ),
      ],
      decoration: InputDecoration(labelText: label),
    );
  }

  List<Widget> _buildLoras(ThemeData theme) {
    final widgets = <Widget>[];
    for (var i = 0; i < _loras.length; i++) {
      final lora = _loras[i];
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: TextFormField(
                  initialValue: lora.name,
                  decoration: const InputDecoration(labelText: 'LoRA 名称'),
                  onChanged: (v) =>
                      _loras[i] = LoraRef(name: v, weight: lora.weight),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  initialValue: lora.weight.toString(),
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '权重'),
                  onChanged: (v) => _loras[i] = LoraRef(
                    name: lora.name,
                    weight: double.tryParse(v) ?? 1.0,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: () => setState(() => _loras.removeAt(i)),
              ),
            ],
          ),
        ),
      );
    }
    widgets.add(
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () =>
              setState(() => _loras.add(const LoraRef(name: '', weight: 1.0))),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('添加 LoRA'),
        ),
      ),
    );
    return widgets;
  }
}
