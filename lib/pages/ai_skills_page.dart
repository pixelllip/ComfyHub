import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/theme.dart';
import '../models/ai_models.dart';
import '../state/ai_workspace_store.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/common.dart';
import '../widgets/m3.dart';
import 'ai_skill_bundles.dart';

/// 「Skills」管理页 —— 在**独立窗口**里打开（2026-12-08）。
///
/// 为什么不在右侧栏：Skills 是静态资料（可达数十条），常驻侧栏只会把实时进度与
/// 会话状态挤下去。右侧栏只留一张卡片，卡片右上角一个跳转按钮进这个窗口。
///
/// 2026-12-12 按 MD3 规范重排（`ui-conventions.md` §3 / §6 / §10）：
///   * 顶部工具条（搜索 + 筛选）走 `band` 角色，**不画分隔线**；
///   * 列表用 `AdaptiveColumnList`（宽屏多列、窄屏单列），长列表懒构建；
///   * 每一行是一张 `Card`（`raised` 角色），**点整行**打开详情；
///   * 触控区统一走 [M3IconAction]（桌面 40、触屏 48），不再是 28×16 的小按钮；
///   * 删除确认用 [M3Dialog]（标题 + 动作），不再各页拼 `AlertDialog`。
class AiSkillsPage extends StatefulWidget {
  const AiSkillsPage({super.key});

  @override
  State<AiSkillsPage> createState() => _AiSkillsPageState();
}

/// 列表筛选（按来源 / 状态）。
enum SkillFilter {
  all('全部 Skill', '只看有问题的'),
  builtin('只看内置', '只看内置'),
  user('只看用户安装的', '只看用户安装的'),
  warning('只看有问题的', '只看不合法或有冲突的');

  final String label;
  final String hint;
  const SkillFilter(this.label, this.hint);
}

class _AiSkillsPageState extends State<AiSkillsPage> {
  final _search = TextEditingController();
  SkillFilter _filter = SkillFilter.all;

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

  /// 当前筛选下的 Skill（页面与用例共用同一份判据）。
  List<AiSkill> visibleSkills(AiWorkspaceStore store) {
    final q = _search.text.trim().toLowerCase();
    return store.skills.where((skill) {
      final byFilter = switch (_filter) {
        SkillFilter.all => true,
        SkillFilter.builtin => skill.isBuiltin,
        SkillFilter.user => !skill.isBuiltin && skill.source != 'local',
        SkillFilter.warning => skill.hasWarning,
      };
      if (!byFilter) return false;
      if (q.isEmpty) return true;
      return skill.name.toLowerCase().contains(q) ||
          skill.description.toLowerCase().contains(q) ||
          (skill.whenToUse ?? '').toLowerCase().contains(q);
    }).toList();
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
        ),
      );
  }

  Future<void> _openSkill(AiSkill skill) async {
    await showDialog<void>(
      context: context,
      builder: (_) => AiSkillDetailDialog(name: skill.name),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AiWorkspaceStore>();
    final theme = Theme.of(context);
    final skills = visibleSkills(store);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Skills'),
        actions: [
          M3IconAction(
            icon: Icons.refresh,
            tooltip: '重新扫描 Skills 投放口',
            onPressed: store.skillsBusy ? null : () => _rescanSkills(store),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 工具条：搜索 + 筛选（band 角色，与正文靠底色分开，不画线）。
          Material(
            color: AppSurfaces.band(theme.colorScheme),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '搜索 Skill（名称 / 说明）',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        suffixIcon: _search.text.isEmpty
                            ? null
                            : M3IconAction(
                                icon: Icons.close,
                                iconSize: 16,
                                tooltip: '清空搜索',
                                onPressed: () =>
                                    setState(() => _search.clear()),
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilterMenuButton<SkillFilter>(
                    icon: Icons.filter_list,
                    // 按钮上显示的是**当前值**（筛选项名字），不是"筛选"两个字。
                    label: _filter.label,
                    tooltip: '筛选 Skill',
                    options: [
                      for (final f in SkillFilter.values)
                        MenuOption(
                          value: f,
                          icon: f == _filter
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          label: f.hint,
                        ),
                    ],
                    onSelected: (value) => setState(() => _filter = value),
                  ),
                  const SizedBox(width: 8),
                  // 组合编辑器：出厂组合（必载 / 默认 / 可选三档）在这里看三档，
                  // 并改"这一轮启用哪几份"。
                  TextButton.icon(
                    key: const Key('skills-open-bundles'),
                    onPressed: () => showSkillBundleEditor(
                      context,
                      store.skillBundles.isEmpty
                          ? null
                          : store.skillBundles.first.name,
                    ),
                    icon: const Icon(Icons.tune, size: 18),
                    label: const Text('默认组合'),
                  ),
                ],
              ),
            ),
          ),
          if (store.skillsBusy) const LinearProgressIndicator(minHeight: 2),
          if (store.skillsError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: M3Note(
                kind: M3NoteKind.error,
                clampLines: false,
                text: 'Skills 加载失败，${store.skillsError}',
              ),
            ),
          if (store.skillsLocalOnly)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: M3Note(
                text: '桌面连不上，这里只列了本机的 skill。',
                action: TextButton(
                  onPressed: () => unawaited(store.reloadSkills()),
                  child: const Text('重试'),
                ),
              ),
            ),
          Expanded(child: _list(theme, store, skills)),
        ],
      ),
    );
  }

  Widget _list(
    ThemeData theme,
    AiWorkspaceStore store,
    List<AiSkill> skills,
  ) {
    if (skills.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        title: store.skills.isEmpty ? '还没有 Skill' : '没有匹配的 Skill',
        subtitle: store.skills.isEmpty
            ? '把 skill 文件夹（或一个 .md）拷进投放口再点刷新，也可以让 AI 用 register_skill 注册。'
            : '换一个关键词，或者把筛选改回「全部 Skill」。',
      );
    }
    // 投放口放在列表第一格（宽屏也是卡片之一），它不是列表项所以不参与懒构建。
    final dropIn = _dropIn(theme, store);
    return CustomScrollView(
      slivers: [
        if (dropIn != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            sliver: SliverToBoxAdapter(child: dropIn),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          sliver: SliverToBoxAdapter(
            child: SizedBox(
              height: (skills.length / kMaxColumns).ceil() * 132.0 + 24,
              child: AdaptiveColumnList(
                itemCount: skills.length,
                equalizeRowHeights: false,
                itemBuilder: (context, index) {
                  final skill = skills[index];
                  return _SkillCard(
                    skill: skill,
                    onOpen: () => _openSkill(skill),
                    onToggle: () => _toggleSkill(store, skill),
                    onDelete: () => _deleteSkill(store, skill),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 投放口：显示后端算出来的绝对路径，并给「打开文件夹 / 复制路径」。
  Widget? _dropIn(ThemeData theme, AiWorkspaceStore store) {
    final path = store.skillRoots?.userRoot ?? '';
    if (path.isEmpty) return null;
    return Container(
      decoration: BoxDecoration(
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: AppShapes.of(context).mediumRadius,
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '把 skill 拷进下面这个目录就算装好，启动或刷新时会自动登记。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          SelectableText(
            path,
            maxLines: 2,
            style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'Consolas'),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: store.skillsBusy
                    ? null
                    : () async {
                        final ok = await _openInFileManager(path);
                        if (!ok && mounted) {
                          _snack('打不开文件夹，路径是 $path', error: true);
                        }
                      },
                icon: const Icon(Icons.folder_open, size: 18),
                label: const Text('打开文件夹'),
              ),
              TextButton.icon(
                onPressed: store.skillsBusy
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: path));
                        if (mounted) _snack('路径已复制');
                      },
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('复制路径'),
              ),
            ],
          ),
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
      builder: (ctx) => M3Dialog(
        title: '删除 Skill「${skill.name}」？',
        subtitle: '会删掉磁盘上的那份文件，不能撤销。',
        maxWidth: 460,
        maxHeight: 200,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
        child: const SizedBox.shrink(),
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

/// 列表里的一份 Skill：名字 + 来源 / 状态徽标 + 说明，右侧两个动作。
class _SkillCard extends StatelessWidget {
  final AiSkill skill;
  final VoidCallback onOpen;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  const _SkillCard({
    required this.skill,
    required this.onOpen,
    required this.onToggle,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final invalid = skill.validationError != null;
    return Card(
      key: ValueKey('skill-card-${skill.name}'),
      clipBehavior: Clip.antiAlias,
      child: AppPressable(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      skill.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: invalid ? scheme.error : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _Badge(text: skill.sourceLabel),
                  if (!skill.enabled) const _Badge(text: '已停用'),
                  if (skill.version != null && skill.version!.isNotEmpty)
                    _Badge(text: 'v${skill.version}'),
                  M3IconAction(
                    icon: skill.enabled
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    tooltip: skill.enabled ? '停用 Skill' : '启用 Skill',
                    onPressed: onToggle,
                  ),
                  if (skill.isBuiltin)
                    Tooltip(
                      message: '内置 Skill 只读（可在磁盘上改）',
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Icon(
                          Icons.lock_outline,
                          size: 18,
                          color: scheme.outline,
                        ),
                      ),
                    )
                  else
                    M3IconAction(
                      icon: Icons.delete_outline,
                      tooltip: '删除 Skill',
                      danger: true,
                      onPressed: onDelete,
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                skill.oneLine.isEmpty ? '（没有描述）' : skill.oneLine,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (skill.hasWarning) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 16,
                      color: scheme.error,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        skill.validationError != null
                            ? '格式不合法，不会进入对话'
                            : '与同名内置版冲突',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.error,
                        ),
                      ),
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
}

/// 行内小徽标（来源 / 状态 / 版本）。
class _Badge extends StatelessWidget {
  final String text;
  const _Badge({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(left: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: AppShapes.of(context).smallRadius,
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 在系统文件管理器里打开一个目录；打不开返回 false（由调用方显示路径）。
Future<bool> _openInFileManager(String path) async {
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

/// **单份技能**的详情：概览（元信息）与正文两个视图。
///
/// 两个视图共用一个骨架：[M3Dialog]（标题行 + 可滚正文 + 底部动作）。
/// 正文**整段**放在一个可滚区里（与聊天里那个快照阅读器的"按节折叠"刻意不同：
/// 那是"读这次加载的规则"，这里是"这份文件长什么样"）。
class AiSkillDetailDialog extends StatefulWidget {
  final String name;

  const AiSkillDetailDialog({super.key, required this.name});

  @override
  State<AiSkillDetailDialog> createState() => _AiSkillDetailDialogState();
}

class _AiSkillDetailDialogState extends State<AiSkillDetailDialog> {
  AiSkillDetail? _detail;
  String? _error;
  bool _loading = true;
  bool _showContent = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 详情要**现读磁盘**（正文不在列表里），所以这里直接问客户端
      // （工作台页面就是这么取的：`AiWorkspaceStore.api`）。
      final detail = await context
          .read<AiWorkspaceStore>()
          .skillDetail(widget.name);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final skill = detail?.skill;
    return M3Dialog(
      title: '技能 · ${widget.name}',
      subtitle: skill == null
          ? null
          : '${skill.sourceLabel}${skill.version == null ? '' : ' · v${skill.version}'}',
      maxWidth: 860,
      maxHeight: 760,
      // 只换正文：标题行、关闭键、底部动作都留在原处（分级切换不能带着整块一起滚）。
      actions: [
        if (skill != null) ...[
          SegmentedButton<bool>(
            key: const Key('skill-file-views'),
            segments: const [
              ButtonSegment(value: false, label: Text('概览')),
              ButtonSegment(value: true, label: Text('正文')),
            ],
            selected: {_showContent},
            onSelectionChanged: (v) => setState(() => _showContent = v.first),
            showSelectedIcon: false,
          ),
          const SizedBox(width: 8),
        ],
        TextButton.icon(
          onPressed: (detail?.content ?? '').isEmpty
              ? null
              : () async {
                  await Clipboard.setData(
                    ClipboardData(text: detail!.content),
                  );
                  if (context.mounted) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      const SnackBar(content: Text('已复制正文')),
                    );
                  }
                },
          icon: const Icon(Icons.copy, size: 18),
          label: const Text('复制'),
        ),
      ],
      child: _loading
          ? const SizedBox(
              height: 140,
              child: Center(child: CircularProgressIndicator()),
            )
          : _error != null
          ? M3Note(
              kind: M3NoteKind.error,
              clampLines: false,
              text: '读取失败，$_error',
              action: TextButton(onPressed: _load, child: const Text('重试')),
            )
          : _showContent
          ? SelectableText(
              detail!.content.trim().isEmpty ? '（这份正文是空的）' : detail.content,
              style: Theme.of(context).textTheme.bodyMedium,
            )
          : _overview(skill!),
    );
  }

  Widget _overview(AiSkill skill) {
    final theme = Theme.of(context);
    final rows = <(String, String)>[
      ('名称', skill.name),
      ('来源', skill.sourceLabel),
      if ((skill.sourceUrl ?? '').isNotEmpty) ('来源网页', skill.sourceUrl!),
      if (skill.version != null) ('版本', 'v${skill.version}'),
      if (skill.whenToUse != null) ('什么时候用', skill.whenToUse!),
      if (skill.description.isNotEmpty) ('用途', skill.description),
      ('体积', '${skill.sizeLabel} · ${skill.fileCount} 个文件'),
      if (skill.digest != null) ('指纹', skill.digest!),
      (
        '状态',
        skill.validationError != null
            ? '不合法，不会进入对话：${skill.validationError}'
            : (skill.enabled ? '可用' : '已停用'),
      ),
      if (skill.conflict != null) ('提示', skill.conflict!),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (skill.hasWarning) ...[
          M3Note(
            kind: M3NoteKind.warning,
            clampLines: false,
            text: skill.warningText,
          ),
          const SizedBox(height: 12),
        ],
        Container(
          decoration: BoxDecoration(
            color: AppSurfaces.fill(theme.colorScheme),
            borderRadius: AppShapes.of(context).mediumRadius,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(
            children: [
              for (final (label, value) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 92,
                        child: Text(
                          label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Expanded(
                        child: SelectableText(
                          value,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
