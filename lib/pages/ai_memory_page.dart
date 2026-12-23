import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../state/ai_workspace_store.dart';
import '../widgets/m3.dart';

/// 「长期记忆」管理页 —— 在**独立窗口**里打开（2026-12-08）。
///
/// 记忆是静态资料（上限 100 条），常驻侧栏只会把实时进度与会话状态挤下去；
/// 右侧栏只留一张卡片，卡片右上角一个跳转按钮进这个窗口。
///
/// 编辑粒度：
/// * **逐条编辑**（每行右侧的铅笔）：改的是原始行 `- [日期] [等级] 正文 [证据: …]`，
///   保存时把整篇（其它行原样）`PUT /api/ai/memory` —— 后端没有"按行改"的接口；
/// * **整篇编辑**：真源是 `memory.md`，用户可以整篇重写；
/// * 另有加一条、单条删、批量删、清空。
class AiMemoryPage extends StatefulWidget {
  const AiMemoryPage({super.key});

  @override
  State<AiMemoryPage> createState() => _AiMemoryPageState();
}

class _AiMemoryPageState extends State<AiMemoryPage> {
  final _search = TextEditingController();
  final _entry = TextEditingController();
  final _raw = TextEditingController();

  /// 勾选中的条目下标（指向 `memory.entries` 的**原始**顺序，不是过滤后的）。
  final Set<int> _selected = {};

  bool _rawMode = false;
  /// 列表视图的筛选：false = 全部记忆；true = 待复核（2026-12-23）。
  bool _reviewOnly = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final store = context.read<AiWorkspaceStore>();
      // 整篇编辑框的初值是打开那一刻的正文；进入「整篇编辑」时还会再同步一次。
      _raw.text = store.memory.content;
      if (store.memory.path.isEmpty) store.loadMemory(silent: true);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _entry.dispose();
    _raw.dispose();
    super.dispose();
  }

  /// 记忆列表 + 关键词过滤：返回 (原始下标, 展示正文)。
  List<(int, String)> get _visible {
    final all = context.read<AiWorkspaceStore>().memory.entries;
    final q = _search.text.trim().toLowerCase();
    final out = <(int, String)>[];
    for (var i = 0; i < all.length; i++) {
      if (q.isEmpty || all[i].toLowerCase().contains(q)) out.add((i, all[i]));
    }
    return out;
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          // 页面底部是「再加一条 + 添加」这一行：浮起的提示条要抬到它上面，
          // 否则保存后的提示会挡住下一次点击（2026-12-08 实测）。
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 72),
          duration: Duration(seconds: error ? 8 : 3),
          backgroundColor: error
              ? Theme.of(context).colorScheme.errorContainer
              : null,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AiWorkspaceStore>();
    final theme = Theme.of(context);
    final memory = store.memory;
    final muted = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.outline,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('长期记忆'),
        actions: [
          TextButton.icon(
            onPressed: () => setState(() {
              _rawMode = !_rawMode;
              if (_rawMode) _raw.text = store.memory.content;
            }),
            icon: Icon(
              _rawMode ? Icons.list_alt_outlined : Icons.edit_note,
              size: 18,
            ),
            label: Text(_rawMode ? '列表视图' : '整篇编辑'),
          ),
          // 「清空」放顶栏：底部那一行会被浮起的 SnackBar 遮住（2026-12-08 实测）。
          TextButton(
            onPressed: store.memoryBusy || memory.entryCount == 0
                ? null
                : () => _clear(store),
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.error,
            ),
            child: const Text('清空'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    memory.path.isEmpty
                        ? '一行一条，AI 的 remember 工具会追加到这里。'
                        : '真源是 ${memory.path}（也可以直接改那个文件）。',
                    style: muted,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${memory.entryCount} / ${memory.maxEntries} 条',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: memory.entryCount >= memory.maxEntries
                        ? theme.colorScheme.error
                        : theme.colorScheme.outline,
                  ),
                ),
              ],
            ),
          ),
          if (store.memoryError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Text(
                '长期记忆不可用，${store.memoryError}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),

          if (_rawMode)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  controller: _raw,
                  expands: true,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'Consolas',
                  ),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: '- [2026-12-08] [偏好] 用户偏好 4:3 画幅',
                    alignLabelWithHint: true,
                  ),
                ),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search, size: 18),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () => setState(() => _search.clear()),
                        ),
                  hintText: '搜索记忆（按关键词过滤）',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SegmentedButton<bool>(
                  key: const Key('ai-memory-review-toggle'),
                  segments: const [
                    ButtonSegment(value: false, label: Text('全部')),
                    ButtonSegment(value: true, label: Text('待复核')),
                  ],
                  selected: {_reviewOnly},
                  onSelectionChanged: (values) =>
                      setState(() => _reviewOnly = values.first),
                  showSelectedIcon: false,
                ),
              ),
            ),
            Expanded(
              child: _reviewOnly
                  ? _buildReviewList(store, theme)
                  : _buildList(store, theme),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _entry,
                      decoration: const InputDecoration(
                        labelText: '再加一条',
                        hintText: '例如 交付一律 16:9、带字幕',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onSubmitted: (_) => _add(store),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: store.memoryBusy ? null : () => _add(store),
                    child: const Text('添加'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                children: [
                  if (_selected.isNotEmpty)
                    TextButton.icon(
                      onPressed: store.memoryBusy
                          ? null
                          : () => _deleteSelected(store),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: Text('删除选中（${_selected.length}）'),
                      style: TextButton.styleFrom(
                        foregroundColor: theme.colorScheme.error,
                      ),
                    ),
                  const Spacer(),
                ],
              ),
            ),
          ],

          if (_rawMode)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => setState(() => _rawMode = false),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: store.memoryBusy
                        ? null
                        : () async {
                            final result = await store.saveMemory(_raw.text);
                            if (!mounted) return;
                            _snack(result.message, error: !result.ok);
                            if (result.ok) setState(() => _rawMode = false);
                          },
                    child: const Text('保存'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildList(AiWorkspaceStore store, ThemeData theme) {
    final entries = _visible;
    if (entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
        child: Text(
          store.memory.entryCount == 0
              ? '还没有记忆。AI 在你说出跨对话的偏好时会用 remember 记一条。'
              : '没有匹配「${_search.text.trim()}」的记忆。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
      );
    }
    // 懒构建：上限 100 条，一次全建没必要。
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      itemCount: entries.length,
      itemBuilder: (context, i) {
        final (index, text) = entries[i];
        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          leading: Checkbox(
            value: _selected.contains(index),
            onChanged: store.memoryBusy
                ? null
                : (_) => setState(() {
                    if (!_selected.remove(index)) _selected.add(index);
                  }),
          ),
          title: Text(text, style: theme.textTheme.bodySmall),
          onTap: store.memoryBusy
              ? null
              : () => setState(() {
                  if (!_selected.remove(index)) _selected.add(index);
                }),
          // 触控区按平台给足（桌面 40、触屏 48）：以前是 28×16 的小图标按钮，
          // 触屏上几乎点不中（`ui-conventions.md` §3）。
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              M3IconAction(
                icon: Icons.edit_outlined,
                iconSize: 18,
                tooltip: '编辑这条记忆',
                onPressed: store.memoryBusy
                    ? null
                    : () => _edit(store, index),
              ),
              M3IconAction(
                icon: Icons.delete_outline,
                iconSize: 18,
                danger: true,
                tooltip: '删掉这一条',
                onPressed: store.memoryBusy
                    ? null
                    : () => _deleteOne(store, index),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 「待复核」：只列日期、内容、证据与两个动作（确认 / 删掉）。
  ///
  /// 不显示"这是 AI 记的、还没核过"这类解释文字 —— 标题与动作本身已经说清。
  Widget _buildReviewList(AiWorkspaceStore store, ThemeData theme) {
    final q = _search.text.trim().toLowerCase();
    final rows = store.memory.review
        .where(
          (row) =>
              q.isEmpty ||
              row.date.toLowerCase().contains(q) ||
              row.content.toLowerCase().contains(q) ||
              row.evidence.toLowerCase().contains(q),
        )
        .toList(growable: false);
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
        child: Text(
          store.memory.review.isEmpty
              ? '没有待复核的记忆。'
              : '没有匹配「${_search.text.trim()}」的待复核记忆。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      itemCount: rows.length,
      itemBuilder: (context, i) {
        final row = rows[i];
        final muted = theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.outline,
        );
        return Padding(
          key: Key('ai-memory-review-${row.index}'),
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(row.content, style: theme.textTheme.bodySmall),
                      const SizedBox(height: 2),
                      Text(row.date, style: muted),
                      if (row.evidence.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text('证据：${row.evidence}', style: muted),
                      ],
                    ],
                  ),
                ),
              ),
              TextButton(
                onPressed: store.memoryBusy
                    ? null
                    : () => _confirmOne(store, row.index),
                child: const Text('确认'),
              ),
              TextButton(
                onPressed: store.memoryBusy
                    ? null
                    : () => _deleteOne(store, row.index),
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
                child: const Text('删掉'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmOne(AiWorkspaceStore store, int index) async {
    final result = await store.confirmMemoryEntries([index]);
    if (!mounted) return;
    _snack(result.message, error: !result.ok);
  }

  Future<void> _add(AiWorkspaceStore store) async {
    final text = _entry.text.trim();
    if (text.isEmpty) return;
    final result = await store.addMemory(text);
    if (!mounted) return;
    if (result.ok) _entry.clear();
    _snack(result.message, error: !result.ok);
  }

  /// 逐条编辑：改原始行（含日期 / 等级 / 证据），其余行原样写回去。
  Future<void> _edit(AiWorkspaceStore store, int index) async {
    final lines = store.memory.rawLines;
    if (index < 0 || index >= lines.length) return;
    final next = await showDialog<String>(
      context: context,
      builder: (_) => _EditMemoryDialog(initial: lines[index]),
    );
    if (next == null || !mounted) return;
    final text = next.trim();
    if (text.isEmpty) {
      _snack('记忆不能为空；要删掉这条请用右侧的删除。', error: true);
      return;
    }
    if (text == lines[index]) return;
    final updated = [...lines]..[index] = text;
    final result = await store.saveMemory('${updated.join('\n')}\n');
    if (!mounted) return;
    _snack(result.message, error: !result.ok);
  }

  Future<void> _deleteOne(AiWorkspaceStore store, int index) async {
    final result = await store.deleteMemoryEntries([index]);
    if (!mounted) return;
    // 删掉一行之后，后面所有勾选的下标都要往前挪一位
    if (result.ok) {
      setState(() {
        final shifted = {
          for (final i in _selected)
            if (i < index) i else if (i > index) i - 1,
        };
        _selected
          ..clear()
          ..addAll(shifted);
      });
    }
    _snack(result.message, error: !result.ok);
  }

  Future<void> _deleteSelected(AiWorkspaceStore store) async {
    final indices = _selected.toList()..sort();
    if (indices.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除这 ${indices.length} 条记忆？'),
        content: const Text('删掉之后就找不回来了。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final result = await store.deleteMemoryEntries(indices);
    if (!mounted) return;
    if (result.ok) setState(_selected.clear);
    _snack(result.message, error: !result.ok);
  }

  Future<void> _clear(AiWorkspaceStore store) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空长期记忆？'),
        content: const Text('会把 memory.md 里的内容全部删掉，不能撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final result = await store.clearMemory();
    if (!mounted) return;
    if (result.ok) setState(_selected.clear);
    _snack(result.message, error: !result.ok);
  }
}

/// 单条记忆的编辑弹窗：自己持有 controller（关窗动画期间还要用它）。
class _EditMemoryDialog extends StatefulWidget {
  final String initial;

  const _EditMemoryDialog({required this.initial});

  @override
  State<_EditMemoryDialog> createState() => _EditMemoryDialogState();
}

class _EditMemoryDialogState extends State<_EditMemoryDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑这条记忆'),
      content: SizedBox(
        width: 560,
        child: TextField(
          controller: _controller,
          autofocus: true,
          minLines: 3,
          maxLines: 8,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            helperText: '格式：- [日期] [实测|偏好] 正文 [证据: …]',
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
