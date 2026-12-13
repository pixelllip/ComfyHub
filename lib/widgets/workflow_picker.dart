import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/models.dart';
import 'workflow_blueprint_page.dart';

/// 「选择现有工作流」对话框：列出本机 ComfyUI 中已保存的工作流。
///
/// - 提供选择现有工作流的入口，不生成新的工作流；
/// - 每份都写明**修改日期**与**从哪个目录读到的**（用户 2026-11-18 要求）；
/// - 选中的路径写回输入框，明确指定使用该份工作流；
/// - 行尾的「看蓝图」进整屏蓝图详情。**已绑定画廊产物的那份只读** ——
///   产物是历史，改参数会让"那张图当时怎么跑的"对不上。
///
/// 只读列表：走 `GET /api/capture/workflows`（路径准入在后端，前端不拼盘路径）。
Future<ComfyWorkflowFile?> showWorkflowPicker(
  BuildContext context, {
  required Future<ComfyWorkflowList> Function({String? q}) loadList,
  Future<String> Function(String path)? readRaw,
  BlueprintDiagnose? diagnose,
  BlueprintSave? save,
}) {
  return showDialog<ComfyWorkflowFile>(
    context: context,
    builder: (_) => _WorkflowPickerDialog(
      loadList: loadList,
      readRaw: readRaw,
      diagnose: diagnose,
      save: save,
    ),
  );
}

class _WorkflowPickerDialog extends StatefulWidget {
  final Future<ComfyWorkflowList> Function({String? q}) loadList;

  /// 读原文 / 算蓝图 / 另存：三者任一缺失就**不显示**「看蓝图」（不假装能看）。
  final Future<String> Function(String path)? readRaw;
  final BlueprintDiagnose? diagnose;
  final BlueprintSave? save;

  const _WorkflowPickerDialog({
    required this.loadList,
    this.readRaw,
    this.diagnose,
    this.save,
  });

  @override
  State<_WorkflowPickerDialog> createState() => _WorkflowPickerDialogState();
}

class _WorkflowPickerDialogState extends State<_WorkflowPickerDialog> {
  final _query = TextEditingController();
  Timer? _debounce;

  bool _loading = true;
  String? _error;
  ComfyWorkflowList? _list;

  /// 正在读哪一份的原文（同一时间只允许一份，避免连点开出一叠蓝图页）。
  String? _opening;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.loadList(
        q: _query.text.trim().isEmpty ? null : _query.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _list = list;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  void _onQueryChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 280), () {
      if (mounted) _load();
    });
  }

  /// 打开这份工作流的蓝图详情。
  ///
  /// **绑定过画廊产物的只读**（[ComfyWorkflowFile.galleryBound]）：也不传保存回调，
  /// 所以顶栏连保存按钮都不出现 —— 只读不是"点了编辑再报错"。
  Future<void> _openBlueprint(ComfyWorkflowFile file) async {
    final readRaw = widget.readRaw;
    final diagnose = widget.diagnose;
    if (readRaw == null || diagnose == null || _opening != null) return;
    setState(() => _opening = file.path);
    try {
      final raw = await readRaw(file.path);
      if (!mounted) return;
      await showWorkflowBlueprint(
        context,
        title: file.galleryBound ? '${file.name}（只读）' : file.name,
        raw: raw,
        diagnose: diagnose,
        save: file.galleryBound ? null : widget.save,
        readOnly: file.galleryBound,
        // 「复制」优先复制**这个文件本身**（粘出来就是原样一份）。
        sourcePath: file.path,
      );
      // 非只读的那份可能刚存过新文件：回来刷新一下修改时间与路径。
      if (mounted && !file.galleryBound) await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('打不开这份工作流的蓝图，$e')));
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final width = (size.width - 64).clamp(320.0, 820.0).toDouble();
    final height = (size.height - 150).clamp(320.0, 620.0).toDouble();
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.account_tree_outlined, size: 20),
          const SizedBox(width: 8),
          const Expanded(child: Text('选择现有工作流')),
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh, size: 19),
          ),
        ],
      ),
      content: SizedBox(
        width: width,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _query,
              onChanged: _onQueryChanged,
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 19),
                hintText: '按文件名筛选（例如 krea2 / moss / anima）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(child: _body(theme)),
            const SizedBox(height: 6),
            Text(
              '这些是 ComfyUI 里已经保存的工作流。选一份后会把路径写进输入框 —— '
              '补一句「想生成什么」再发送，AI 就会基于这一份出图（不会改你的原文件）。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }

  Widget _body(ThemeData theme) {
    if (_loading && _list == null) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('正在读本机工作流列表…'),
          ],
        ),
      );
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 42,
              color: theme.colorScheme.error,
            ),
            const SizedBox(height: 10),
            SelectableText(error, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final list = _list;
    if (list == null) return const SizedBox.shrink();
    if (list.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_off_outlined,
              size: 42,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 10),
            Text(
              list.message ??
                  '没找到本机 ComfyUI 的工作流。可以先去「设置 → ComfyUI 自动捕获 → 导入本机工作流」。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      );
    }
    return ListView.separated(
      itemCount: list.files.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final file = list.files[index];
        return _fileTile(theme, file);
      },
    );
  }

  Widget _fileTile(ThemeData theme, ComfyWorkflowFile file) {
    final canPreview = widget.readRaw != null && widget.diagnose != null;
    final source = file.sourceDirShort;
    final bound = file.galleryBound;
    return Tooltip(
      message: file.path,
      waitDuration: const Duration(milliseconds: 700),
      child: ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        leading: Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(
              file.format == 'api'
                  ? Icons.data_object
                  : Icons.account_tree_outlined,
              size: 19,
              color: theme.colorScheme.primary,
            ),
            if (bound)
              Positioned(
                right: -4,
                bottom: -4,
                child: Icon(
                  Icons.lock,
                  size: 12,
                  color: theme.colorScheme.tertiary,
                ),
              ),
          ],
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                file.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelLarge,
              ),
            ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${file.modifiedLabel} · ${file.formatLabel} · ${file.sizeLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall,
            ),
            Text(
              '来源：${file.sourceLabel}${source.isEmpty ? '' : ' · $source'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            Text(
              '${file.lockLabel}${file.inLibrary ? ' · 已入库' : ' · 未入库'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: bound
                    ? theme.colorScheme.tertiary
                    : theme.colorScheme.outline,
              ),
            ),
          ],
        ),
        isThreeLine: true,
        onTap: () => Navigator.of(context).pop(file),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canPreview)
              IconButton(
                key: ValueKey('workflow-blueprint-${file.path}'),
                tooltip: bound ? '预览蓝图（只读）' : '预览蓝图（可改参数）',
                visualDensity: VisualDensity.compact,
                onPressed: _opening == null ? () => _openBlueprint(file) : null,
                icon: _opening == file.path
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        bound
                            ? Icons.lock_outline
                            : Icons.account_tree_outlined,
                        size: 19,
                      ),
              ),
            const Icon(Icons.chevron_right, size: 20),
          ],
        ),
      ),
    );
  }
}
