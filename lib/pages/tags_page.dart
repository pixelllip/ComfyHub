import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/formatting.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../state/library_store.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/common.dart';
import '../widgets/scroll_linked_title.dart';
import 'prompts_page.dart' show confirmDialog;
import 'tag_results_page.dart';

/// 标签卡的最小宽度：**360 宽的窗口下的一列**（360 减去左右各 16 的列表内边距）。
///
/// 下限：标签卡再窄则无法容纳 16 个英文字符的标签名
/// （左侧有颜色点，右侧有计数与两个操作按钮）。宽窗口按该宽度分列，
/// 因此任何一列都不窄于最小窗口下的卡片。
const double kTagCardMinWidth = 328;

class TagsPage extends StatefulWidget {
  const TagsPage({super.key});

  @override
  State<TagsPage> createState() => TagsPageState();
}

class TagsPageState extends State<TagsPage> {
  final _searchController = TextEditingController();

  /// 大标题 → AppBar 标题的联动进度（见 [ScrollTitleProgress]）。
  final _titleProgress = ScrollTitleProgress();
  String _query = '';
  String _sort = 'popular';
  String? _category;

  /// 进入标签主页时刷新一次（`HomeShell` 切到这一页时调用）。
  ///
  /// 页面在 `IndexedStack` 里**常驻**，切页不会重建、也就不会重新拉数据；
  /// 不补这一下，刚在 AI 回复里新打的标签要手动点刷新才出现。
  Future<void> refreshOnEnter() => context.read<LibraryStore>().refreshTags();

  @override
  void dispose() {
    _searchController.dispose();
    _titleProgress.dispose();
    _tagsStore?.removeDomainListener(_onTagsChanged);
    super.dispose();
  }

  /// 只订阅"标签"这一域（[LibraryDomain.tags]），不再整库 watch。
  LibraryStore? _tagsStore;

  void _onTagsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final store = context.read<LibraryStore>();
    if (identical(store, _tagsStore)) return;
    _tagsStore?.removeDomainListener(_onTagsChanged);
    _tagsStore = store..addDomainListener({LibraryDomain.tags}, _onTagsChanged);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.read<LibraryStore>();
    // 电脑端标题始终在 AppBar；手机端保留滚动联动。
    final phone = useCollapsingPageTitle;

    var tags = store.tags.where((t) {
      if (_category != null && t.category != _category) return false;
      if (_query.isEmpty) return true;
      final q = _query.toLowerCase();
      return t.name.toLowerCase().contains(q) ||
          (t.description ?? '').toLowerCase().contains(q) ||
          (t.category ?? '').toLowerCase().contains(q);
    }).toList();

    tags.sort(
      (a, b) => switch (_sort) {
        'name' => a.name.compareTo(b.name),
        'newest' => b.id.compareTo(a.id),
        _ =>
          b.useCount != a.useCount
              ? b.useCount - a.useCount
              : a.name.compareTo(b.name),
      },
    );

    return Scaffold(
      appBar: AppBar(
        // 电脑端标题始终在 AppBar；手机端大标题滚出视野后才淡入。
        title: phone
            ? FadingAppBarTitle(title: '标签', progress: _titleProgress)
            : const Text('标签'),
        actions: [
          IconButton(
            tooltip: '为已有内容补工作流标签',
            icon: const Icon(Icons.auto_awesome_outlined),
            onPressed: () => _autoTag(context, store),
          ),
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: store.refreshTags,
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editTag(context, null),
        icon: const Icon(Icons.add),
        label: const Text('新建标签'),
      ),
      body: Column(
        children: [
          if (phone) CollapsingPageTitle(title: '标签', progress: _titleProgress),
          // 搜索与分类筛选是一条**操作带**：与卡片列表（正文 surface）分开一档，
          // 不画分隔线；卡片本身再高两档，三层靠底色深浅区分。
          Material(
            color: AppSurfaces.band(Theme.of(context).colorScheme),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Column(
                children: [
                  TextField(
                    controller: _searchController,
                    decoration: const InputDecoration(
                      hintText: '搜索标签…',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onChanged: (v) => setState(() => _query = v.trim()),
                  ),
                  const SizedBox(height: 10),
                  // 分类筛选用可展开菜单（与排序同一个控件）：分类一多 / 名字一长，
                  // 平铺成 chip 会把这一行撑成好几排。
                  FilterChipRow(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      FilterMenuButton<String?>(
                        tooltip: '按分类筛选',
                        icon: Icons.sell_outlined,
                        label: _category ?? '全部分类',
                        onSelected: (value) =>
                            setState(() => _category = value),
                        options: [
                          MenuOption(
                            value: null,
                            icon: Icons.apps,
                            label: '全部分类',
                            trailingIcon: _category == null
                                ? Icons.check
                                : null,
                          ),
                          for (final c in store.tagCategories)
                            MenuOption(
                              value: c,
                              icon: Icons.label_outline,
                              label: c,
                              trailingIcon: _category == c ? Icons.check : null,
                            ),
                        ],
                      ),
                      FilterMenuButton<String>(
                        tooltip: '排序',
                        icon: Icons.sort,
                        label: switch (_sort) {
                          'name' => '按名称',
                          'newest' => '按创建时间',
                          _ => '按使用频率',
                        },
                        onSelected: (v) => setState(() => _sort = v),
                        options: [
                          MenuOption(
                            value: 'popular',
                            icon: Icons.trending_up,
                            label: '按使用频率',
                            trailingIcon: _sort == 'popular'
                                ? Icons.check
                                : null,
                          ),
                          MenuOption(
                            value: 'name',
                            icon: Icons.sort_by_alpha,
                            label: '按名称',
                            trailingIcon: _sort == 'name' ? Icons.check : null,
                          ),
                          MenuOption(
                            value: 'newest',
                            icon: Icons.schedule,
                            label: '按创建时间',
                            trailingIcon: _sort == 'newest'
                                ? Icons.check
                                : null,
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: ScrollTitleListener(
              progress: _titleProgress,
              child: store.loadingTags && store.tags.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : tags.isEmpty
                  ? EmptyState(
                      icon: Icons.sell_outlined,
                      title: _query.isEmpty ? '还没有标签' : '没有匹配的标签',
                      subtitle: '标签只记录工作流实际用到的模型、LoRA 和产物类型。',
                      action: FilledButton.icon(
                        onPressed: () => _editTag(context, null),
                        icon: const Icon(Icons.add),
                        label: const Text('新建标签'),
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        // 列数 = 可用宽度 / [kTagCardMinWidth]（328 = 360 窗口的一列）。
                        //
                        // ⚠ **不使用**通用的 550：标签卡只包含
                        // 名称 + 一行分类/说明 + 计数 + 两个按钮，
                        // 按 550 分列时在 1440 窗口上每张约 656 宽，名称只占左侧
                        // 一小部分、右侧为空。现在以"360 窗口下完整显示
                        // 16 个英文字符"为下限，宽窗口按该下限分列。
                        //
                        // 卡片高度固定，所以直接用 GridView（`mainAxisExtent`），
                        // 不用 `AdaptiveColumnList` —— 那个是给"每行等高"的卡片用的。
                        final columns = adaptiveColumnCount(
                          constraints.maxWidth,
                          // **下限为 360 宽窗口下的一列**：
                          // 再窄卡片就放不下 16 个英文字符的标签名了。
                          minColumnWidth: kTagCardMinWidth,
                        );
                        return GridView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                          // 卡片外层 RepaintBoundary 由 delegate 自动加；
                          // keep-alive 对标签卡没用，关掉省一层包装
                          addAutomaticKeepAlives: false,
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: columns,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 8,
                                mainAxisExtent: 78,
                              ),
                          itemCount: tags.length,
                          itemBuilder: (context, i) {
                            final tag = tags[i];
                            final color =
                                parseHexColor(tag.color) ?? tagColor(tag.name);
                            return Card(
                              child: ListTile(
                                // 左右内边距收一点：标题要多留出一个 16 字符英文名
                                // 的位置（两枚按钮 + 计数在右边很占地方）。
                                contentPadding: const EdgeInsets.only(
                                  left: 10,
                                  right: 2,
                                ),
                                horizontalTitleGap: 8,
                                leading: Container(
                                  width: 12,
                                  height: 12,
                                  decoration: BoxDecoration(
                                    color: color,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                title: Text(
                                  tag.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  [
                                    if ((tag.category ?? '').isNotEmpty)
                                      tag.category!,
                                    if ((tag.description ?? '').isNotEmpty)
                                      tag.description!,
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    // 计数用紧凑胶囊而不是 Chip：Chip 的左右内边距
                                    // 会把标题宽度吃掉一截（16 字符标签名就是这么被挤掉的）。
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        // 计数小胶囊：与 MetaChip、来源标签同属
                                        // "嵌在卡片里的小格子"，走 fill 角色。
                                        color: AppSurfaces.fill(
                                          Theme.of(context).colorScheme,
                                        ),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        '${tag.useCount}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall,
                                      ),
                                    ),
                                    // 按钮**不得为节省宽度而缩小命中区**。
                                    // 44 是视觉尺寸，默认的 padded 会把命中区补到 48；
                                    // 省下来的宽度靠"计数不用 Chip + 卡片留白收紧"。
                                    IconButton(
                                      tooltip: '编辑',
                                      icon: const Icon(
                                        Icons.edit_outlined,
                                        size: 20,
                                      ),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 44,
                                        minHeight: 44,
                                      ),
                                      onPressed: () => _editTag(context, tag),
                                    ),
                                    IconButton(
                                      tooltip: '删除',
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        size: 20,
                                      ),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 44,
                                        minHeight: 44,
                                      ),
                                      onPressed: () async {
                                        final ok = await confirmDialog(
                                          context,
                                          title: '删除标签',
                                          message:
                                              '删除「${tag.name}」会同时解除它在所有提示词和产物上的关联。',
                                        );
                                        if (!ok) return;
                                        await store.api.deleteTag(tag.id);
                                        await store.refreshAll();
                                      },
                                    ),
                                  ],
                                ),
                                onTap: () async {
                                  await Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          TagResultsPage(tag: tag.name),
                                    ),
                                  );
                                  if (context.mounted) {
                                    context.read<LibraryStore>().refreshAll();
                                  }
                                },
                              ),
                            );
                          },
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  /// 给库里已有的提示词与产物补一遍工作流标签。
  ///
  /// 只追加、不删除：手动加 / 删过的标签不会因为点这一下被覆盖。
  Future<void> _autoTag(BuildContext context, LibraryStore store) async {
    final ok = await confirmDialog(
      context,
      title: '为已有内容补工作流标签',
      message: '会根据底模、实际启用的 LoRA 和产物类型给已有内容补上标签。已有的标签不会删除。',
      confirmText: '开始补标签',
    );
    if (!ok || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final report = await store.api.autoApplyTags();
      await store.refreshAll();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '已为 ${report.media} 条产物和 ${report.prompts} 条提示词补上标签，新增 ${report.tags} 条关联',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('补工作流标签失败: $e')));
    }
  }

  Future<void> _editTag(BuildContext context, Tag? tag) async {
    final store = context.read<LibraryStore>();
    final nameController = TextEditingController(text: tag?.name ?? '');
    final categoryController = TextEditingController(text: tag?.category ?? '');
    final descController = TextEditingController(text: tag?.description ?? '');
    String colorHex = tag?.color ?? '#7C5CFF';

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text(tag == null ? '新建标签' : '编辑标签'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: '标签名'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: categoryController,
                  decoration: const InputDecoration(
                    labelText: '分类',
                    hintText: '模型 / LoRA / 类型',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: descController,
                  decoration: const InputDecoration(labelText: '说明（可选）'),
                ),
                const SizedBox(height: 12),
                // 颜色选择：每个色点都是 **48×48 的命中区**（图标只占 24）。
                // 以前是 8 个 22px 的 `GestureDetector` 挤在 `Row` 里 ——
                // 触屏点不中、360 宽还容易溢出（`ui-conventions.md` §3）。
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final c in const [
                        '#7C5CFF',
                        '#4CAF50',
                        '#2196F3',
                        '#E91E63',
                        '#FF9800',
                        '#00BCD4',
                        '#F44336',
                        '#795548',
                      ])
                        Semantics(
                          label: '颜色 $c',
                          selected: colorHex == c,
                          button: true,
                          child: InkResponse(
                            radius: 24,
                            onTap: () => setState(() => colorHex = c),
                            child: SizedBox(
                              width: 48,
                              height: 48,
                              child: Center(
                                child: Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: parseHexColor(c),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      // 选中圈不能用白色：它画在白弹窗上，
                                      // 浅色主题里正好和底色一样，等于没有选中提示。
                                      color: colorHex == c
                                          ? Theme.of(context)
                                                .colorScheme
                                                .onSurface
                                          : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && nameController.text.trim().isNotEmpty) {
      try {
        if (tag == null) {
          await store.api.createTag(
            nameController.text.trim(),
            category: categoryController.text.trim().isEmpty
                ? null
                : categoryController.text.trim(),
            color: colorHex,
            description: descController.text.trim().isEmpty
                ? null
                : descController.text.trim(),
          );
        } else {
          await store.api.updateTag(
            tag.id,
            nameController.text.trim(),
            category: categoryController.text.trim().isEmpty
                ? null
                : categoryController.text.trim(),
            color: colorHex,
            description: descController.text.trim().isEmpty
                ? null
                : descController.text.trim(),
          );
        }
        await store.refreshAll();
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('保存失败: $e')));
        }
      }
    }

    nameController.dispose();
    categoryController.dispose();
    descController.dispose();
  }
}
