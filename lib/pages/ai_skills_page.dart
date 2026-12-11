import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/ai_models.dart';
import '../state/ai_workspace_store.dart';

/// 「Skills」管理页 —— 在**独立窗口**里打开（2026-12-08）。
///
/// 为什么不在右侧栏：Skills 是静态资料（可达数十条），常驻侧栏只会把实时进度与
/// 会话状态挤下去。右侧栏只留一张卡片，卡片右上角一个跳转按钮进这个窗口。
class AiSkillsPage extends StatefulWidget {
  const AiSkillsPage({super.key});

  @override
  State<AiSkillsPage> createState() => _AiSkillsPageState();
}

class _AiSkillsPageState extends State<AiSkillsPage> {
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final store = context.read<AiWorkspaceStore>();
      // 只在还没数据时补拉：这个窗口可能被反复打开，别每次都打一遍接口。
      if (store.skills.isEmpty) unawaited(store.reloadSkills());
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<AiSkill> _visibleSkills(AiWorkspaceStore store) {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return store.skills;
    return store.skills
        .where(
          (skill) =>
              skill.name.toLowerCase().contains(q) ||
              skill.description.toLowerCase().contains(q) ||
              (skill.whenToUse ?? '').toLowerCase().contains(q),
        )
        .toList();
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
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
    final skills = _visibleSkills(store);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Skills'),
        actions: [
          IconButton(
            tooltip: '重新扫描 Skills 投放口',
            onPressed: store.skillsBusy ? null : () => _rescanSkills(store),
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '搜索 Skill（名称 / 说明）',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: () => setState(() => _search.clear()),
                            ),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 6),
                  _SkillDropIn(store: store),
                  if (store.skillsBusy)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                  if (store.skillsError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Skills 加载失败，${store.skillsError}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                  if (store.skillsLocalOnly) ...[
                    const SizedBox(height: 4),
                    Text(
                      '桌面连不上，这里只列了手机本机的 skill。',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (skills.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              sliver: SliverToBoxAdapter(
                child: Text(
                  store.skills.isEmpty
                      ? '还没有 Skill。把 skill 文件夹（或一个 .md）拷进上面的目录再点刷新，'
                            '也可以让 AI 用 register_skill 注册。'
                      : '没有匹配「${_search.text.trim()}」的 Skill。',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              sliver: SliverList.builder(
                itemCount: skills.length,
                itemBuilder: (context, i) => _SkillRow(
                  skill: skills[i],
                  onToggle: () => _toggleSkill(store, skills[i]),
                  onDelete: () => _deleteSkill(store, skills[i]),
                ),
              ),
            ),
          const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
        ],
      ),
    );
  }

  Future<void> _toggleSkill(AiWorkspaceStore store, AiSkill skill) async {
    final result = await store.setSkillEnabled(skill.name, !skill.enabled);
    if (!mounted) return;
    _snack(result.message, error: !result.ok);
  }

  Future<void> _deleteSkill(AiWorkspaceStore store, AiSkill skill) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 Skill「${skill.name}」？'),
        content: const Text('会删掉磁盘上的那份文件，不能撤销。'),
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
    if (ok != true) return;
    final result = await store.deleteSkill(skill.name);
    if (!mounted) return;
    _snack(result.message, error: !result.ok);
  }

  Future<void> _rescanSkills(AiWorkspaceStore store) async {
    final result = await store.rescanSkills();
    if (!mounted) return;
    _snack(
      result.ok ? result.message : '${result.message}，${store.skillsError}',
      error: !result.ok,
    );
  }
}

/// Skill 投放口：显示后端算出来的绝对路径，并提供「打开文件夹 / 复制路径」。
class _SkillDropIn extends StatelessWidget {
  final AiWorkspaceStore store;

  const _SkillDropIn({required this.store});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final path = store.skillRoots?.userRoot ?? '';
    if (path.isEmpty) return const SizedBox.shrink();
    final style = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(0, 28),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '把 skill 拷进下面这个目录就算装好，启动或刷新时会自动登记。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
        Tooltip(
          message: path,
          child: Text(
            path,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(fontFamily: 'Consolas'),
          ),
        ),
        Row(
          children: [
            TextButton.icon(
              onPressed: store.skillsBusy ? null : () => _openFolder(path),
              icon: const Icon(Icons.folder_open, size: 14),
              label: const Text('打开文件夹'),
              style: style,
            ),
            TextButton.icon(
              onPressed: store.skillsBusy
                  ? null
                  : () async {
                      await Clipboard.setData(ClipboardData(text: path));
                      if (context.mounted) {
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          const SnackBar(content: Text('路径已复制')),
                        );
                      }
                    },
              icon: const Icon(Icons.copy, size: 14),
              label: const Text('复制路径'),
              style: style,
            ),
          ],
        ),
      ],
    );
  }
}

class _SkillRow extends StatelessWidget {
  final AiSkill skill;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  const _SkillRow({
    required this.skill,
    required this.onToggle,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final badges = [
      skill.sourceLabel,
      if (!skill.enabled) '停用',
      if (skill.version != null && skill.version!.isNotEmpty) 'v${skill.version}',
    ];
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      title: Row(
        children: [
          Flexible(
            child: Text(
              skill.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                // 不合法的 skill 不进系统提示，界面上标红（不静默忽略）
                color: skill.validationError != null
                    ? theme.colorScheme.error
                    : null,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            badges.join(' · '),
            style: theme.textTheme.labelSmall?.copyWith(
              color: skill.validationError != null
                  ? theme.colorScheme.error
                  : theme.colorScheme.outline,
            ),
          ),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            skill.oneLine.isEmpty ? '（没有描述）' : skill.oneLine,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall,
          ),
          if (skill.hasWarning)
            Tooltip(
              message: skill.warningText,
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 13,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '有问题，${skill.validationError != null ? '格式不合法' : '有冲突'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: skill.enabled ? '停用 Skill' : '启用 Skill',
            icon: Icon(
              skill.enabled
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              size: 16,
            ),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            padding: EdgeInsets.zero,
            onPressed: onToggle,
          ),
          if (skill.isBuiltin)
            Tooltip(
              message: '内置 Skill 只读（可在磁盘上改）',
              child: Icon(
                Icons.lock_outline,
                size: 14,
                color: theme.colorScheme.outline,
              ),
            )
          else
            IconButton(
              tooltip: '删除 Skill',
              icon: const Icon(Icons.delete_outline, size: 16),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              padding: EdgeInsets.zero,
              onPressed: onDelete,
            ),
        ],
      ),
    );
  }
}

/// 在系统文件管理器里打开一个目录；打不开返回 false（由调用方显示路径）。
Future<bool> _openFolder(String path) async {
  final base = Uri.file(path, windows: true);
  for (final uri in [base, Uri.parse('${base.toString()}/')]) {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return true;
      }
    } catch (_) {
      // 试下一个形式
    }
  }
  return false;
}
