import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/layout_constants.dart';
import '../core/theme.dart';
import '../models/ai_models.dart';
import '../state/ai_workspace_store.dart';
import '../widgets/m3.dart';
import '../widgets/pressable.dart';

// ---------------------------------------------------------------------------
//  默认 Skill 组合：编辑器 + 「将启用的 skill」预览（2026-12-12）
// ---------------------------------------------------------------------------
//
// 三档（必载 / 默认 / 可选）的出厂名单只有一个真源：后端 `ai::skill_bundles::defaults()`，
// 界面这一侧**不再写第二份名单** —— 写两份的那天起，"界面上显示必载"与
// "提示词里真的必载"就会各自漂移，而漂移不会报错。
//
// 两个界面共用同一个判据（`AiSkillBundle.enabledFor`）：编辑器里勾上的那一刻，
// 预览里多出来的就是接下来要加载的那几份；会话状态的「本轮技能」段用的是同一个函数。
// 三处如果各算各的，"我明明勾了"就会变成一句无从核对的抱怨。

/// 打开组合编辑器（`bundleName` 为空时打开第一组）。
///
/// 用 `M3Dialog` 而不是 `AlertDialog`：三档名单可能十几行，窄窗口里正文要能滚，
/// 关闭键与底部动作要固定住 —— 这几件事 `M3Dialog` 已经替所有页面统一了。
Future<void> showSkillBundleEditor(
  BuildContext context,
  String? bundleName,
) => showDialog<void>(
  context: context,
  builder: (_) => SkillBundleEditorDialog(initialBundle: bundleName),
);

/// **组合编辑器**：左边选组合、右边三档名单 + 「将启用的 skill」预览。
///
/// 宽窗口两栏、窄窗口单栏（`kWideLayoutMinWidth` 那一份阈值，见 `adaptive_layout.dart`）；
/// 两栏都**不折行**，靠滚动分区，免得窄窗口里勾选框被挤成一条竖线。
class SkillBundleEditorDialog extends StatefulWidget {
  final String? initialBundle;

  const SkillBundleEditorDialog({super.key, this.initialBundle});

  @override
  State<SkillBundleEditorDialog> createState() =>
      _SkillBundleEditorDialogState();
}

class _SkillBundleEditorDialogState extends State<SkillBundleEditorDialog> {
  String? _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.initialBundle;
    // 打开时才拉：出厂定义在后端现算（它要拿本机目录把通配展开）
    final store = context.read<AiWorkspaceStore>();
    if (store.skillBundles.isEmpty) unawaited(store.reloadSkillBundles());
  }

  AiSkillBundle? _bundle(AiWorkspaceStore store) {
    final list = store.skillBundles;
    if (list.isEmpty) return null;
    final name = _selected;
    if (name != null) {
      for (final bundle in list) {
        if (bundle.name == name) return bundle;
      }
    }
    return list.first;
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AiWorkspaceStore>();
    final bundle = _bundle(store);
    if (bundle != null && _selected != bundle.name) {
      _selected = bundle.name;
    }
    return M3Dialog(
      title: '默认 Skill 组合',
      subtitle: '必载的取消不掉，其余按这一轮要做的任务勾。',
      maxWidth: 860,
      actions: [
        TextButton(
          onPressed: bundle == null
              ? null
              : () => store.resetBundleChoice(bundle.name),
          child: const Text('恢复出厂'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: const Text('完成'),
        ),
      ],
      child: _body(store, bundle),
    );
  }

  Widget _body(AiWorkspaceStore store, AiSkillBundle? bundle) {
    final theme = Theme.of(context);
    if (store.skillBundlesError != null) {
      return M3Note(
        kind: M3NoteKind.error,
        clampLines: false,
        text: '组合没拉到，${store.skillBundlesError}',
        action: TextButton(
          onPressed: () => unawaited(store.reloadSkillBundles()),
          child: const Text('重试'),
        ),
      );
    }
    if (store.skillBundles.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    if (bundle == null) {
      return Text('这一组已经不在了，换一组看。', style: theme.textTheme.bodyMedium);
    }
    final wide = MediaQuery.sizeOf(context).width >= kWideLayoutMinWidth;
    final picker = _bundlePicker(store, bundle);
    final detail = _bundleDetail(store, bundle);
    if (!wide) {
      // 窄窗口：组合选择在上，名单与预览在下（两段都靠滚动，不折行）
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [picker, const SizedBox(height: 12), detail],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 232, child: picker),
        const SizedBox(width: 16),
        Expanded(child: detail),
      ],
    );
  }

  /// 左边的组合列表：每组一行，点一下换到那一组。
  Widget _bundlePicker(AiWorkspaceStore store, AiSkillBundle current) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final bundle in store.skillBundles)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Material(
              color: bundle.name == current.name
                  ? AppSurfaces.fill(theme.colorScheme)
                  : const Color(0x00000000),
              borderRadius: AppShapes.of(context).mediumRadius,
              child: AppPressable(
                key: ValueKey('bundle-pick-${bundle.name}'),
                borderRadius: AppShapes.of(context).mediumRadius,
                onTap: () => setState(() => _selected = bundle.name),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        bundle.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${bundle.name} · 必载 ${bundle.requiredNames.length} 份',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 右边：三档名单 + 「将启用的 skill」预览。
  Widget _bundleDetail(AiWorkspaceStore store, AiSkillBundle bundle) {
    final chosen = store.chosenFor(bundle.name);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (bundle.triggers.isNotEmpty)
          Text(
            '触发词：${bundle.triggers.join('、')}',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
        if (bundle.missingRequired.isNotEmpty) ...[
          const SizedBox(height: 8),
          M3Note(
            kind: M3NoteKind.warning,
            clampLines: false,
            text: '必载的 ${bundle.missingLabel}。装好之后再回来，这一组才算完整。',
          ),
        ],
        const SizedBox(height: 8),
        for (final tier in AiSkillTier.values) ...[
          _tierHeader(tier),
          if (_itemsOf(bundle, tier).isEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 2, bottom: 4),
              child: Text(
                '这一档没有 skill。',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
            )
          else
            for (final item in _itemsOf(bundle, tier))
              _itemRow(store, bundle, item, chosen),
        ],
        const SizedBox(height: 12),
        SkillBundlePreview(
          bundle: bundle,
          chosen: chosen,
          installed: {
            for (final skill in store.skills) skill.name: skill.enabled,
          },
        ),
      ],
    );
  }

  List<AiSkillBundleItem> _itemsOf(AiSkillBundle bundle, AiSkillTier tier) => [
    for (final item in bundle.skills)
      if (item.tier == tier) item,
  ];

  Widget _tierHeader(AiSkillTier tier) {
    final theme = Theme.of(context);
    final hint = switch (tier) {
      AiSkillTier.required => '命中这一组就必须加载',
      AiSkillTier.defaultTier => '默认启用，可以取消',
      AiSkillTier.optional => '要用时再勾',
    };
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Row(
        children: [
          Text(
            tier.label,
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: tier == AiSkillTier.required
                  ? theme.colorScheme.primary
                  : null,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 一份 skill 的勾选行。
  ///
  /// 必载项**置灰且勾不上**（要取消只能改出厂的组合定义）：把它做成可点的复选框，
  /// 点回弹的那一下比直接置灰更让人困惑。置灰的勾选框用 `IgnorePointer` 包住：
  /// 命中区交给整行，行本身对必载项 `onTap: null`，于是它既点不动、也不会
  /// 在 `Checkbox` 上再出一条"为什么点不了"的语义。
  Widget _itemRow(
    AiWorkspaceStore store,
    AiSkillBundle bundle,
    AiSkillBundleItem item,
    List<String> chosen,
  ) {
    final theme = Theme.of(context);
    final removable = item.tier!.removable;
    final checked = !removable || chosen.contains(item.name);
    // 名字带通配的（`anima-*`）本身就是"装了的都算"，不能按名字对"本机没有"：
    // 它装没装由后端的 `missingRequired` 决定（`item.installed` 对通配恒为假）。
    final missing = !item.isPattern && !item.installed;
    return AppPressable(
      key: ValueKey('bundle-item-${bundle.name}-${item.name}'),
      borderRadius: AppShapes.of(context).smallRadius,
      onTap: removable
          ? () => store.toggleBundleSkill(bundle.name, item.name)
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
        child: Row(
          children: [
            IgnorePointer(
              child: Checkbox(
                value: checked,
                visualDensity: VisualDensity.compact,
                onChanged: removable ? (_) {} : null,
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                item.isPattern ? '${item.name}（装了的都算）' : item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: missing ? theme.colorScheme.error : null,
                ),
              ),
            ),
            if (missing)
              Text(
                '本机没有',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// **「将启用的 skill」预览**：这一组此刻按勾选算，会加载哪几份。
///
/// 单独成一个组件（而不是塞在编辑器里画）：会话状态的「本轮技能」段也读同一份名单，
/// 两边给出的顺序与条数必须一致。`installed` 传"本机装了没有"，缺的那几份用错误色标出来 ——
/// 预览说会加载、实际却加载不到，是这里最该被看见的那种不一致。
class SkillBundlePreview extends StatelessWidget {
  final AiSkillBundle bundle;
  final List<String> chosen;

  /// 本机能进对话的 skill 名 → 是否启用。
  final Map<String, bool> installed;

  const SkillBundlePreview({
    super.key,
    required this.bundle,
    required this.chosen,
    this.installed = const {},
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = bundle.enabledFor(chosen);
    return Container(
      key: const Key('skill-bundle-preview'),
      decoration: BoxDecoration(
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: AppShapes.of(context).mediumRadius,
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('将启用的 skill', style: theme.textTheme.labelMedium),
              const SizedBox(width: 6),
              Text(
                '${enabled.length} 份',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (enabled.isEmpty)
            Text(
              '这一组没有要加载的 skill。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final name in enabled)
                  _PreviewChip(
                    name: name,
                    missing: installed.isNotEmpty && installed[name] != true,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _PreviewChip extends StatelessWidget {
  final String name;
  final bool missing;

  const _PreviewChip({required this.name, required this.missing});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: missing
            ? theme.colorScheme.errorContainer
            : AppSurfaces.band(theme.colorScheme),
        borderRadius: AppShapes.of(context).smallRadius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (missing) ...[
            Icon(
              Icons.error_outline,
              size: 14,
              color: theme.colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 4),
          ],
          Text(
            missing ? '$name（本机没有）' : name,
            style: theme.textTheme.labelSmall?.copyWith(
              color: missing ? theme.colorScheme.onErrorContainer : null,
            ),
          ),
        ],
      ),
    );
  }
}
