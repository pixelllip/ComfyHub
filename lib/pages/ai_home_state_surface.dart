part of 'ai_home_page.dart';

/// 受控的会话状态组件目录标识。会话状态 surface 只使用这一份目录，
/// 不引入通用按钮、输入框或可写动作。
const String _stateSurfaceCatalogId =
    'https://comfyhub.local/a2ui/state-card/v1.json';
const String _stateSurfaceId = 'state-card';

/// 把 Flutter 外壳的折叠状态、外壳动作和最大高度留给原生组件。
///
/// A2UI 的各个状态分区只读 [expanded] 决定展开与否，不自行改数据。
class _StateExpandScope extends InheritedWidget {
  const _StateExpandScope({
    required this.expanded,
    required this.allExpanded,
    required this.onToggle,
    required super.child,
  });

  final Map<String, bool> expanded;
  final bool allExpanded;
  final void Function(String section) onToggle;

  static _StateExpandScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_StateExpandScope>();

  bool isExpanded(String section) => expanded[section] ?? false;

  @override
  bool updateShouldNotify(covariant _StateExpandScope oldWidget) {
    if (oldWidget.allExpanded != allExpanded) return true;
    if (oldWidget.expanded.length != expanded.length) return true;
    for (final entry in expanded.entries) {
      if (oldWidget.expanded[entry.key] != entry.value) return true;
    }
    return false;
  }
}

TextStyle? _stateMuted(ThemeData theme) =>
    theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline);

/// 任务区：折叠态最多三行，展开全部后不再截断。
Widget _stateTaskView(
  ThemeData theme,
  String task, {
  required bool expanded,
  TextStyle? muted,
}) {
  final text = task.trim();
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 8),
      Text('任务', style: muted?.copyWith(fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      if (text.isEmpty)
        Text('还没有记录', style: muted)
      else
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: AppSurfaces.fill(theme.colorScheme),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            text,
            maxLines: expanded ? null : 3,
            overflow: expanded ? null : TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
        ),
    ],
  );
}

/// 计划区的标题、进度条与前三步预览。
List<Widget> _statePlanView(
  ThemeData theme, {
  required List<AiSessionPlanStep> plan,
  required int doneSteps,
  required bool stale,
  required bool expanded,
  required VoidCallback onToggle,
  TextStyle? muted,
}) {
  final total = plan.length;
  final progress = total == 0
      ? 0.0
      : (doneSteps / total).clamp(0.0, 1.0).toDouble();
  final visible = expanded ? plan : plan.take(3);
  return [
    const SizedBox(height: 10),
    Row(
      children: [
        Text('计划', style: muted?.copyWith(fontWeight: FontWeight.w600)),
        if (total > 0) ...[
          const SizedBox(width: 8),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 3,
                backgroundColor: theme.colorScheme.outlineVariant.withValues(
                  alpha: 0.4,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text('$doneSteps/$total', style: muted),
        ],
      ],
    ),
    const SizedBox(height: 3),
    if (total == 0)
      Text('还没有记录', style: muted)
    else ...[
      for (final step in visible) _statePlanRow(theme, step, stale),
      if (total > 3)
        InkWell(
          key: const Key('ai-session-state-plan-more'),
          borderRadius: BorderRadius.circular(6),
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  expanded ? '收起计划列表' : '展开计划列表（还有 ${total - 3} 项）',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
              ],
            ),
          ),
        ),
    ],
  ];
}

Widget _statePlanRow(ThemeData theme, AiSessionPlanStep step, bool stale) {
  final done = step.status == 'done';
  return Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 图标槽固定 16×16：`doing` 是 12 的转圈，其余是 14 的图标，
        // 不固定槽宽时每一行的文字起点会跟着状态左右跳。
        SizedBox(
          width: 16,
          height: 16,
          child: Center(child: _statePlanStatusIcon(theme, step.status, stale)),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            step.step,
            style: theme.textTheme.labelSmall?.copyWith(
              color: done ? theme.colorScheme.outline : null,
            ),
          ),
        ),
      ],
    ),
  );
}

/// 计划状态的图标：已完成打勾、执行中**转圈**（整张卡里唯一会动的元素）、
/// 被卡住是错误标、待办是空心圈。
///
/// `stale`（状态超过两小时没更新）时，`doing` 不再转圈：一个两小时前的
/// "进行中"多半是模型忘了改，转圈会让人以为它还在跑。
Widget _statePlanStatusIcon(ThemeData theme, String status, bool stale) {
  switch (status) {
    case 'done':
      return Icon(
        Icons.check_circle,
        size: 14,
        color: theme.colorScheme.primary,
      );
    case 'doing':
      if (stale) {
        return Tooltip(
          message: '进行中，但状态已经很久没更新，可能过时',
          child: Icon(
            Icons.schedule,
            size: 14,
            color: theme.colorScheme.outline,
          ),
        );
      }
      // 卡片会随事件流整块重建，用 RepaintBoundary 把转圈的重绘限制在这一小块里。
      return const RepaintBoundary(
        child: SizedBox(
          width: 12,
          height: 12,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    case 'blocked':
      return Icon(
        Icons.error_outline,
        size: 14,
        color: theme.colorScheme.error,
      );
    default:
      return Icon(
        Icons.radio_button_unchecked,
        size: 14,
        color: theme.colorScheme.outline,
      );
  }
}

String _stateFactLabel(AiSessionFact fact) {
  // 来源与时间只在这条事实真的带的时候才拼上（旧状态文件没有）。
  return '${fact.key}：${fact.value}'
      '${fact.metaLabel.isEmpty ? '' : '（${fact.metaLabel}）'}';
}

Widget _stateFactsView(
  ThemeData theme, {
  required List<String> facts,
  required bool expanded,
  required VoidCallback onToggle,
  TextStyle? muted,
}) {
  return _StateFolder(
    toggleKey: const Key('ai-session-state-section-facts'),
    label: '事实（${facts.length}）',
    expanded: expanded,
    onToggle: onToggle,
    preview: facts.isEmpty
        ? null
        : Text(
            facts.first,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: muted,
          ),
    children: facts.isEmpty
        ? [Text('还没有记录', style: muted)]
        : [
            for (final fact in facts)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(fact, style: muted),
              ),
          ],
  );
}

/// 这一轮要用的技能与还缺的份数。
///
/// 判据与「将启用的 skill」预览同源（`AiSkillBundle.enabledFor`）：同一个勾选
/// 在编辑器、预览和会话里必须给出同一份名单，否则"我明明勾了"无从核对。
({List<String> wanted, List<String> pending}) _stateRoundSkillPlan(
  AiWorkspaceStore store,
  AiSessionState state,
) {
  final loaded = state.loadedSkills.map((s) => s.name).toSet();
  final wanted = <String>[];
  for (final bundle in store.skillBundles) {
    for (final name
        in bundle.enabledFor(store.chosenFor(bundle.name)).followedBy(loaded)) {
      if (!wanted.contains(name)) wanted.add(name);
    }
  }
  final pending = [
    for (final name in wanted)
      if (!loaded.contains(name)) name,
  ];
  return (wanted: wanted, pending: pending);
}

Widget _stateSkillsView(
  ThemeData theme, {
  required List<String> loadedSkills,
  required List<String> wanted,
  required List<String> pending,
  required bool expanded,
  required VoidCallback onToggle,
  TextStyle? muted,
}) {
  String previewName(String label) =>
      label.replaceFirst(RegExp(r'（[0-9a-fA-F]{8}）$'), '');
  final preview = loadedSkills.isEmpty && pending.isEmpty
      ? null
      : Text(
          pending.isNotEmpty
              ? (loadedSkills.isEmpty
                    ? '还没加载：${pending.take(2).join('、')}'
                          '${pending.length > 2 ? ' 等 ${pending.length} 份' : ''}'
                    : '已加载 ${loadedSkills.length} 份，还差 ${pending.length} 份')
              : (loadedSkills.length == 1
                    ? previewName(loadedSkills.first)
                    : '${previewName(loadedSkills.first)} 等 ${loadedSkills.length} 份'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: muted,
        );
  final scheme = theme.colorScheme;
  final children = <Widget>[
    if (loadedSkills.isEmpty && pending.isEmpty && wanted.isEmpty)
      Text('还没有记录', style: muted)
    else ...[
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.check_circle_outline, size: 12, color: scheme.primary),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              wanted.isEmpty
                  ? '这一轮已经加载 ${loadedSkills.length} 份。'
                  : '这一轮要用 ${wanted.length} 份，已到手 ${wanted.length - pending.length} 份。',
              style: muted,
            ),
          ),
        ],
      ),
      if (pending.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(left: 16, top: 2, bottom: 2),
          child: Text(
            '还没加载：${pending.join('、')}。'
            '模型按任务判断要不要加载，读到正文才算到手。',
            style: muted,
          ),
        ),
      for (final skill in loadedSkills)
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Text(skill, style: muted),
        ),
    ],
  ];
  return _StateFolder(
    toggleKey: const Key('ai-session-state-section-skills'),
    label: '技能（${loadedSkills.length}）',
    expanded: expanded,
    onToggle: onToggle,
    preview: preview,
    children: children,
  );
}

Widget _stateQuestionsView(
  ThemeData theme, {
  required List<String> questions,
  required bool expanded,
  required VoidCallback onToggle,
  TextStyle? muted,
}) {
  return _StateFolder(
    toggleKey: const Key('ai-session-state-section-questions'),
    label: '未决问题（${questions.length}）',
    expanded: expanded,
    onToggle: onToggle,
    preview: questions.isEmpty
        ? null
        : Text(
            questions.first,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: muted,
          ),
    children: questions.isEmpty
        ? [Text('还没有记录', style: muted)]
        : [
            for (final question in questions)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(question, style: muted),
              ),
          ],
  );
}

Widget _stateCountersView(
  ThemeData theme,
  String counters, {
  TextStyle? muted,
}) {
  if (counters.isEmpty) return const SizedBox.shrink();
  return Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text('本会话累计：$counters。', style: muted),
  );
}

/// 规范状态 → A2UI 数据模型。这里只有**数据**，没有组件定义；
/// 组件树只在 surface 创建时发一次，后续 `session_state` 更新只改这份数据。
Map<String, Object?> _stateSurfaceData({
  required AiSessionState state,
  required bool stale,
  required ({List<String> wanted, List<String> pending}) roundSkills,
}) {
  return {
    'task': state.task.trim(),
    'plan': [
      for (final step in state.plan) {'step': step.step, 'status': step.status},
    ],
    'doneSteps': state.doneSteps,
    'stale': stale,
    'facts': [for (final fact in state.facts) _stateFactLabel(fact)],
    'loadedSkills': [
      for (final skill in state.loadedSkills)
        skill.shortDigest.isEmpty
            ? skill.name
            : '${skill.name}（${skill.shortDigest}）',
    ],
    'wantedSkills': roundSkills.wanted,
    'pendingSkills': roundSkills.pending,
    'questions': state.openQuestions,
    'counters': state.countersLabel,
  };
}

final a2ui_flutter.ComponentImplementation _stateColumnComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'Column',
      schema: BasicComponents.api.components['Column']!.schema,
      builder: (context, node, props, buildChild) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final child in props.children('children')) buildChild(child),
        ],
      ),
    );

final a2ui_flutter.ComponentImplementation _stateTaskComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'StateTask',
      schema: Schema.object(
        properties: {'task': a2ui.CommonSchemasV1.dynamicString},
        required: ['task'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _StateExpandScope.maybeOf(context);
        return _stateTaskView(
          theme,
          props.string('task') ?? '',
          expanded: scope?.allExpanded ?? false,
          muted: _stateMuted(theme),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _statePlanComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'StatePlan',
      schema: Schema.object(
        properties: {
          'plan': a2ui.CommonSchemasV1.dynamicValue,
          'doneSteps': a2ui.CommonSchemasV1.dynamicNumber,
          'stale': a2ui.CommonSchemasV1.dynamicBoolean,
        },
        required: ['plan'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _StateExpandScope.maybeOf(context);
        final rawPlan = props.value('plan');
        final plan = <AiSessionPlanStep>[
          if (rawPlan is List)
            for (final item in rawPlan)
              if (item is Map)
                AiSessionPlanStep.fromJson(Map<String, dynamic>.from(item)),
        ];
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: _statePlanView(
            theme,
            plan: plan,
            doneSteps: (props.number('doneSteps') ?? 0).round(),
            stale: props.boolean('stale') ?? false,
            expanded: scope?.isExpanded('plan') ?? false,
            onToggle: () => scope?.onToggle('plan'),
            muted: _stateMuted(theme),
          ),
        );
      },
    );

List<String> _stateStringList(Object? raw) => [
  if (raw is List)
    for (final item in raw) item?.toString() ?? '',
];

final a2ui_flutter.ComponentImplementation _stateFactsComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'StateFacts',
      schema: Schema.object(
        properties: {'facts': a2ui.CommonSchemasV1.dynamicStringList},
        required: ['facts'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _StateExpandScope.maybeOf(context);
        return _stateFactsView(
          theme,
          facts: _stateStringList(props.value('facts')),
          expanded: scope?.isExpanded('facts') ?? false,
          onToggle: () => scope?.onToggle('facts'),
          muted: _stateMuted(theme),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _stateSkillsComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'StateSkills',
      schema: Schema.object(
        properties: {
          'loadedSkills': a2ui.CommonSchemasV1.dynamicStringList,
          'wantedSkills': a2ui.CommonSchemasV1.dynamicStringList,
          'pendingSkills': a2ui.CommonSchemasV1.dynamicStringList,
        },
        required: ['loadedSkills', 'wantedSkills', 'pendingSkills'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _StateExpandScope.maybeOf(context);
        return _stateSkillsView(
          theme,
          loadedSkills: _stateStringList(props.value('loadedSkills')),
          wanted: _stateStringList(props.value('wantedSkills')),
          pending: _stateStringList(props.value('pendingSkills')),
          expanded: scope?.isExpanded('skills') ?? false,
          onToggle: () => scope?.onToggle('skills'),
          muted: _stateMuted(theme),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _stateQuestionsComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'StateQuestions',
      schema: Schema.object(
        properties: {'questions': a2ui.CommonSchemasV1.dynamicStringList},
        required: ['questions'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _StateExpandScope.maybeOf(context);
        return _stateQuestionsView(
          theme,
          questions: _stateStringList(props.value('questions')),
          expanded: scope?.isExpanded('questions') ?? false,
          onToggle: () => scope?.onToggle('questions'),
          muted: _stateMuted(theme),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _stateCountersComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'StateCounters',
      schema: Schema.object(
        properties: {'counters': a2ui.CommonSchemasV1.dynamicString},
        required: ['counters'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        return _stateCountersView(
          theme,
          props.string('counters') ?? '',
          muted: _stateMuted(theme),
        );
      },
    );

final a2ui_flutter.CatalogImplementation _stateSurfaceCatalog =
    a2ui_flutter.CatalogImplementation(
      id: _stateSurfaceCatalogId,
      protocolVersion: a2ui.A2uiProtocolVersion.v1_0,
      title: 'ComfyHub state card',
      description: 'Read-only state sections rendered by the Flutter host.',
      definitions: BasicComponents.api.definitions,
      components: [
        _stateColumnComponent,
        _stateTaskComponent,
        _statePlanComponent,
        _stateFactsComponent,
        _stateSkillsComponent,
        _stateQuestionsComponent,
        _stateCountersComponent,
      ],
    );

/// A2UI 组件定义。只在创建 surface 时发一次；后续内容更新走 `updateDataModel`。
final List<Map<String, Object?>> _stateSurfaceComponents = [
  {
    'id': 'root',
    'component': 'Column',
    'children': ['task', 'plan', 'facts', 'skills', 'questions', 'counters'],
  },
  {
    'id': 'task',
    'component': 'StateTask',
    'task': {'@path': '/task'},
  },
  {
    'id': 'plan',
    'component': 'StatePlan',
    'plan': {'@path': '/plan'},
    'doneSteps': {'@path': '/doneSteps'},
    'stale': {'@path': '/stale'},
  },
  {
    'id': 'facts',
    'component': 'StateFacts',
    'facts': {'@path': '/facts'},
  },
  {
    'id': 'skills',
    'component': 'StateSkills',
    'loadedSkills': {'@path': '/loadedSkills'},
    'wantedSkills': {'@path': '/wantedSkills'},
    'pendingSkills': {'@path': '/pendingSkills'},
  },
  {
    'id': 'questions',
    'component': 'StateQuestions',
    'questions': {'@path': '/questions'},
  },
  {
    'id': 'counters',
    'component': 'StateCounters',
    'counters': {'@path': '/counters'},
  },
];

/// 用 A2UI 的受控目录组织状态分区。数据更新只发 `updateDataModel`。
///
/// 初始化或校验失败时直接退回 [fallback]（同一份 `AiSessionState` 的原生渲染），
/// 不把空卡片留给用户，也不再尝试用出错的 surface。
class _A2uiStateContent extends StatefulWidget {
  final Map<String, Object?> data;
  final Widget fallback;

  const _A2uiStateContent({
    super.key,
    required this.data,
    required this.fallback,
  });

  @override
  State<_A2uiStateContent> createState() => _A2uiStateContentState();
}

class _A2uiStateContentState extends State<_A2uiStateContent> {
  a2ui.MessageProcessor<a2ui_flutter.ComponentImplementation>? _processor;
  a2ui.SurfaceModel<a2ui_flutter.ComponentImplementation>? _surface;
  String? _lastData;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    a2ui.MessageProcessor<a2ui_flutter.ComponentImplementation>? processor;
    try {
      processor = a2ui.MessageProcessor<a2ui_flutter.ComponentImplementation>(
        catalogs: [_stateSurfaceCatalog],
        defaultVersion: a2ui.A2uiProtocolVersion.v1_0,
      );
      processor.processMessages([
        {
          'version': '1.0',
          'createSurface': {
            'surfaceId': _stateSurfaceId,
            'catalogId': _stateSurfaceCatalogId,
            'components': _stateSurfaceComponents,
            'dataModel': widget.data,
          },
        },
      ]);
      final surface = processor.model.getSurface(_stateSurfaceId);
      if (surface == null) throw StateError('状态卡片 surface 没有创建成功');
      _processor = processor;
      _surface = surface;
      _lastData = jsonEncode(widget.data);
    } catch (error) {
      processor?.dispose();
      _failed = true;
      debugPrint('[state-a2ui] 初始化失败，退回原生状态卡：$error');
    }
  }

  @override
  void didUpdateWidget(covariant _A2uiStateContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_failed || _processor == null) return;
    final next = jsonEncode(widget.data);
    if (next == _lastData) return;
    try {
      _processor!.processMessages([
        {
          'version': '1.0',
          'updateDataModel': {
            'surfaceId': _stateSurfaceId,
            'path': '/',
            'value': widget.data,
          },
        },
      ]);
      _lastData = next;
    } catch (error) {
      debugPrint('[state-a2ui] 更新失败，退回原生状态卡：$error');
      setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _processor?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surface = _surface;
    if (_failed || surface == null) return widget.fallback;
    return a2ui_flutter.A2uiSurface(
      key: const Key('ai-session-state-a2ui-surface'),
      surface: surface,
    );
  }
}
