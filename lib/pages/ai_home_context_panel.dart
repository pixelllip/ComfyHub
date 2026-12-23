part of 'ai_home_page.dart';

class _ContextPanel extends StatefulWidget {
  final AiWorkspaceStore store;
  const _ContextPanel({required this.store});

  @override
  State<_ContextPanel> createState() => _ContextPanelState();
}

class _ContextPanelState extends State<_ContextPanel> {
  CaptureStatus? _status;
  bool _loading = false;
  String? _error;

  /// ComfyUI 状态轮询（2026-12-08 修："连通性一直不变，要手点刷新"）。
  ///
  /// 之前这张卡只在打开右侧栏时拉一次，之后连通性变了也不会更新。现在按 5 秒
  /// **静默**重拉（不闪 loading），手动刷新仍然走同一条路。
  Timer? _statusTimer;
  bool _statusInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // **冷启动先等后端**（2026-10-12）：这一栏一显示就打三处
      //（ComfyUI 状态 / 实时进度 / 待审批），而那一刻 `.run\api.json` 还没写出来、
      // `baseUrl` 还是 8080 兜底值 —— 三个请求必然失败，其中 `/api/capture/status`
      // 那个失败还会**留在界面上**（只有手点刷新才走）。等真有结论再打，失败也才如实。
      await widget.store.waitForBackend();
      if (!mounted) return;
      _refresh();
      _statusTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => _refresh(silent: true),
      );
      // 实时进度：右侧栏显示时开始轮询，
      // "AI 提交的任务 / 在 ComfyUI 中手动提交的任务"均可查看进度。
      widget.store.startWatchingComfy();
      // 跨端待审批（M5）：手机排上来的提交在桌面上要看得见、点得动。
      // 与实时进度**同一条纪律**（只在这一栏显示时轮询，dispose 里停），
      // 外加一条：**手机上不轮询也不画那张卡** —— 审批一律归桌面。
      if (!widget.store.isLocal) widget.store.startWatchingPending();
    });
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    _statusTimer = null;
    widget.store.stopWatchingComfy();
    widget.store.stopWatchingPending();
    super.dispose();
  }

  /// 拉一次 ComfyUI 状态。
  ///
  /// [silent] = 轮询触发：不显示 loading 条、不把偶发失败画成新错误（连通性本身
  /// 就写在返回体里），只有**用户手点刷新**才让失败顶到卡片上。
  Future<void> _refresh({bool silent = false}) async {
    if (_statusInFlight) return;
    _statusInFlight = true;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final base = context.read<SettingsStore>().baseUrl;
      final status = await ApiClient(base).captureStatus();
      if (mounted) {
        setState(() {
          _status = status;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted && !silent) setState(() => _error = '$e');
      if (mounted && silent) {
        debugPrint('[comfy] 自动刷新状态失败：$e');
      }
    } finally {
      _statusInFlight = false;
      if (mounted && !silent) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 这里 watch 一次：右侧栏要跟着"实时进度"（AI 提交的任务）自动刷新
    final store = context.watch<AiWorkspaceStore>();
    final order = context.select<SettingsStore, List<String>>(
      (settings) => settings.aiContextCardOrder,
    );
    final visible = <String>[
      for (final id in order)
        if (_contextCardVisible(id, store)) id,
    ];
    return ReorderableListView.builder(
      key: const Key('ai-context-card-list'),
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
      buildDefaultDragHandles: false,
      itemCount: visible.length,
      onReorderItem: _onReorderItem,
      itemBuilder: (context, index) {
        final id = visible[index];
        final handle = _SidebarDragHandle(
          key: ValueKey('ai-context-drag-$id'),
          index: index,
          label: _contextCardLabel(id),
        );
        return Padding(
          key: ValueKey('ai-context-item-$id'),
          padding: const EdgeInsets.only(bottom: 10),
          child: _contextCard(context, theme, store, id, handle),
        );
      },
    );
  }

  bool _contextCardVisible(String id, AiWorkspaceStore store) => switch (id) {
    'pending' =>
      !store.isLocal &&
          (store.pendingOverview.approvals.isNotEmpty ||
              store.pendingError != null),
    'progress' => _comfyProgressHasContent(store),
    'session-state' => !store.isLocal,
    _ => true,
  };

  String _contextCardLabel(String id) => switch (id) {
    'pending' => '待审批',
    'progress' => '实时进度',
    'session-state' => '会话状态',
    'comfy' => 'ComfyUI',
    'skills' => 'Skills',
    'memory' => '长期记忆',
    _ => id,
  };

  Widget _contextCard(
    BuildContext context,
    ThemeData theme,
    AiWorkspaceStore store,
    String id,
    Widget handle,
  ) {
    switch (id) {
      case 'pending':
        return _PendingApprovals(store: store, dragHandle: handle);
      case 'progress':
        return _ComfyProgress(store: store, dragHandle: handle);
      case 'session-state':
        return _PanelCard(
          key: const Key('ai-panel-card-session-state'),
          children: [_SessionStatePanel(store: store, dragHandle: handle)],
        );
      case 'comfy':
        return _PanelCard(
          key: const Key('ai-panel-card-comfy'),
          header: M3TitleRow(
            title: 'ComfyUI',
            leading: handle,
            trailing: M3IconAction(
              key: const Key('ai-comfy-refresh'),
              icon: Icons.refresh,
              tooltip: '刷新 ComfyUI 状态',
              onPressed: _loading ? null : _refresh,
              iconSize: 20,
              compact: true,
            ),
          ),
          children: [
            _comfyStatusA2uiBody(
              loading: _loading,
              error: _error ?? '',
              status: _status,
              fallback: _buildComfyStatusNative(theme),
            ),
          ],
        );
      case 'skills':
        return _PanelCard(
          key: const Key('ai-panel-card-skills'),
          header: M3TitleRow(
            title: 'Skills',
            leading: handle,
            detail: store.skills.isEmpty ? null : '${store.skills.length} 个',
            trailing: M3IconAction(
              key: const Key('ai-skills-open'),
              icon: Icons.open_in_new,
              tooltip: '打开 Skills 管理窗口',
              onPressed: () => _openResource(AiResourceSection.skills),
              iconSize: 20,
              compact: true,
            ),
          ),
          children: [
            if (store.skillsError != null)
              Text(
                store.skillsError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
          ],
        );
      case 'memory':
        return _PanelCard(
          key: const Key('ai-panel-card-memory'),
          header: M3TitleRow(
            title: '长期记忆',
            leading: handle,
            detail: '${store.memory.entryCount} 条',
            trailing: M3IconAction(
              key: const Key('ai-memory-open'),
              icon: Icons.open_in_new,
              tooltip: '打开长期记忆管理窗口',
              onPressed: () => _openResource(AiResourceSection.memory),
              iconSize: 20,
              compact: true,
            ),
          ),
          children: [
            if (store.memoryError != null)
              Text(
                store.memoryError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
          ],
        );
      default:
        return const SizedBox.shrink();
    }
  }

  void _onReorderItem(int oldIndex, int newIndex) {
    final store = context.read<AiWorkspaceStore>();
    final settings = context.read<SettingsStore>();
    final order = settings.aiContextCardOrder;
    final visible = <String>[
      for (final id in order)
        if (_contextCardVisible(id, store)) id,
    ];
    if (oldIndex < 0 ||
        oldIndex >= visible.length ||
        newIndex < 0 ||
        newIndex >= visible.length ||
        oldIndex == newIndex) {
      return;
    }
    final moved = visible.removeAt(oldIndex);
    visible.insert(newIndex, moved);
    final visibleSet = visible.toSet();
    var i = 0;
    final merged = <String>[
      for (final id in order) visibleSet.contains(id) ? visible[i++] : id,
    ];
    unawaited(settings.setAiContextCardOrder(merged));
  }

  Widget _buildComfyStatusNative(ThemeData theme) {
    final status = _status;
    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_loading)
            const LinearProgressIndicator(minHeight: 2)
          else if (_error != null)
            Text('查询失败，$_error', style: theme.textTheme.bodySmall)
          else if (status == null)
            Text('暂无数据', style: theme.textTheme.bodySmall)
          else ...[
            _KV('连通性', status.comfyReachable ? '可达' : '不可达'),
            _KV('运行中', '${status.queueRunning}'),
            _KV('等待中', '${status.queuePending}'),
            _KV(
              '已捕获',
              '${status.capturedRuns} 次 / ${status.capturedMedia} 个产物',
            ),
            if (status.lastError != null)
              Text(status.lastError!, style: theme.textTheme.labelSmall),
          ],
        ],
      ),
    );
  }

  /// 打开 Skills / 长期记忆的管理窗口；不支持多窗口时退回当前窗口内的页面
  ///（与详情页同一条纪律：先判 `DetailWindowManager.supported`）。
  void _openResource(AiResourceSection section) {
    if (DetailWindowManager.supported) {
      DetailWindowManager.openAiResources(
        context,
        store: widget.store,
        section: section,
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChangeNotifierProvider<AiWorkspaceStore>.value(
          value: widget.store,
          child: switch (section) {
            AiResourceSection.skills => const AiSkillsPage(),
            AiResourceSection.memory => const AiMemoryPage(),
          },
        ),
      ),
    );
  }
}

/// 侧栏卡片的拖动把手：只包住这一小块，按钮与正文仍各自接手势。
class _SidebarDragHandle extends StatelessWidget {
  final int index;
  final String label;

  const _SidebarDragHandle({
    super.key,
    required this.index,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ReorderableDragStartListener(
      index: index,
      child: Tooltip(
        message: '拖动调整「$label」的位置',
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: Semantics(
            button: true,
            label: '拖动调整$label的位置',
            child: SizedBox(
              width: 20,
              height: 28,
              child: Center(
                child: Icon(
                  Icons.drag_indicator,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一行"名称 → 值"。
class _KV extends StatelessWidget {
  final String k;
  final String v;
  const _KV(this.k, this.v);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            k,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(width: 8),
          // 值可能很长（例如"已捕获"那一行的次数与产物数）。这里给弹性宽度并右对齐：
          // 放得下时仍贴右侧，放不下时换行显示完整内容 —— 侧栏只有 260 宽，
          // 用 `Spacer` + 不可换行的 Text 会直接画出卡片边缘。
          Expanded(
            child: Text(
              v,
              textAlign: TextAlign.right,
              style: theme.textTheme.labelSmall,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
//  Skills 投放口 + 长期记忆（右侧栏）
// ---------------------------------------------------------------------------

/// 右侧栏的「会话状态」：任务 / 计划 / 事实 / 未决问题**各自成段**，只读。
///
/// 写入口只有模型的 `session_state` 工具 —— 界面不提供编辑，否则界面与模型
/// 会各写一份、互相覆盖。手机上整张卡不出现（状态文件在桌面）。
///
/// 2026-12-08 重做：此前只把任务与计划拼成一行「计划 0/0」，**事实一条都不画**。
/// 结果自动沉淀的「最近产出」完全不可见，用户看到的是一张像是"什么都没记"的卡
/// （现场：状态里只有一条事实，卡片只剩「计划 0/0」）。现在四段各自独立，
/// 每段自己说自己的空状态；计划行首按状态给图标，`doing` 是转圈。
///
/// 2026-12-11 审计 R5 补：`doing` 的"过时"判据与"更新于"必须**随时间自己走**。
/// 以前只在 `build` 里算一次，而这张卡不会自己重建（右侧栏每 5 秒刷的只是 ComfyUI）——
/// 页面静置跨过两小时，转圈照旧转、"1 小时前"也不会前进。所以这里带一个只在
/// 有余量时才装上的一分钟重算定时器（计划里没有 `doing`、或已经过阈值时立即撤掉）。
///
/// 2026-12-20 改为「默认摘要 + 按区展开」：外壳的折叠状态、最大高度和滚动留在
/// Flutter，正文通过受控目录交给 A2UI 渲染，状态更新只发 `updateDataModel`；
/// A2UI 不可用时退回同一份数据的原生分区（见 `ai_home_state_surface.dart`）。
class _SessionStatePanel extends StatefulWidget {
  final AiWorkspaceStore store;
  final Widget? dragHandle;

  const _SessionStatePanel({required this.store, this.dragHandle});

  @override
  State<_SessionStatePanel> createState() => _SessionStatePanelState();
}

class _SessionStatePanelState extends State<_SessionStatePanel> {
  AiWorkspaceStore get store => widget.store;

  /// 状态超过这么久没更新：`doing` 不再当"正在跑"，改为"可能过时"。
  /// 两小时：一次正常的 Run 很少超过它，而用户回来时最想知道的就是"这还是不是现在的"。
  static const Duration _staleAfter = Duration(hours: 2);

  /// 「更新于」的重算间隔：分钟级展示，一分钟一次足够。
  static const Duration _tick = Duration(minutes: 1);

  Timer? _clock;

  /// 状态正文的滚动位置。折叠时不挂载滚动视图，展开后才由 [_bodyScroll] 接管。
  final ScrollController _bodyScroll = ScrollController();

  /// 每个分区自己的展开状态。顺序固定：计划 / 事实 / 技能 / 未决问题。
  final Map<String, bool> _expandedSections = <String, bool>{
    'plan': false,
    'facts': false,
    'skills': false,
    'questions': false,
  };

  /// 上一次看到的是哪个会话。切会话时收起，不把 A 会话的展开状态带到 B。
  String? _conversationId;

  bool get _allExpanded => _expandedSections.values.every((open) => open);

  bool get _anyExpanded => _expandedSections.values.any((open) => open);

  void _toggleSection(String name) {
    setState(() {
      _expandedSections[name] = !(_expandedSections[name] ?? false);
    });
  }

  void _toggleAll() {
    final expand = !_allExpanded;
    setState(() {
      for (final key in _expandedSections.keys) {
        _expandedSections[key] = expand;
      }
    });
  }

  bool _isStale(DateTime updated) =>
      DateTime.now().toUtc().difference(updated.toUtc()) > _staleAfter;

  @override
  void initState() {
    super.initState();
    _syncClock();
  }

  @override
  void dispose() {
    _clock?.cancel();
    _bodyScroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _SessionStatePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncClock();
  }

  /// 只在"还会变"的时候装定时器：计划里有 `doing`、且还没过阈值。
  ///
  /// 判据是**单调**的 —— 过了阈值（或根本没有 `doing`）之后这张卡不会再变，
  /// 定时器立刻收掉；于是它不会常驻，也不会在没有意义时每分钟重建一次侧栏。
  void _syncClock() {
    final state = store.sessionState;
    final updated = DateTime.tryParse(state.updatedAt);
    final needsClock =
        !state.isEmpty &&
        updated != null &&
        !_isStale(updated) &&
        state.plan.any((step) => step.status == 'doing');
    if (needsClock) {
      _clock ??= Timer.periodic(_tick, (_) {
        if (!mounted) return;
        setState(() {});
        _syncClock();
      });
    } else {
      _clock?.cancel();
      _clock = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = store.sessionState;
    // 标题行只报**计划进度**（事实 / 未决问题的条数各自挂在段标题上）。
    // 三个计数全塞进标题行时，窄侧栏（216 逻辑像素）会横向溢出 —— 2026-12-08 的现场。
    final summary = state.plan.isEmpty
        ? ''
        : '计划 ${state.doneSteps}/${state.plan.length}';
    final muted = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.outline,
    );
    // `updatedAt` 是**内容**时间（计数落盘刻意不刷新它，见后端 `save_keeping_time`）：
    // 它能回答"这是两小时前的状态吗"。`doing` 超过这个时长还挂着，多半是模型
    // 忘了改状态，界面上不能再装作"正在跑"（2026-12-11 审计 R5）。
    final updated = DateTime.tryParse(state.updatedAt);
    final stale = updated != null && _isStale(updated);
    final conversationId = store.conversation?.id ?? '';
    var resetScroll = false;
    if (_conversationId != conversationId) {
      _conversationId = conversationId;
      for (final key in _expandedSections.keys) {
        _expandedSections[key] = false;
      }
      resetScroll = true;
    }
    // 数据在 build 之外变了（事件流 / 手动刷新后重新拉）也要对齐定时器；
    // build 里不能 setState，排到下一帧再做（幂等：判据没变就什么都不动）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncClock();
      if (resetScroll && _bodyScroll.hasClients) {
        _bodyScroll.jumpTo(0);
      }
    });
    final maxBodyHeight = (MediaQuery.sizeOf(context).height * 0.48)
        .clamp(200.0, 440.0)
        .toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 标题行与其它卡片**同一套**（2026-12-12 用户报"最下面状态的刷新按钮
        // 标题行与其它卡片**同一套**（2026-12-12 用户报"最下面状态的刷新按钮
        // 位置不对"）：走 [M3TitleRow]，行高与右侧动作那一格由它统一给。
        // 转圈也占按钮那一格 —— 刷新期间标题行不许变矮、后面的字不许左右跳。
        M3TitleRow(
          title: '会话状态',
          detail: state.isEmpty ? '空' : summary,
          leading: widget.dragHandle,
          trailing: store.sessionStateBusy
              ? const SizedBox(
                  width: M3TitleRow.height - M3TitleRow.gap,
                  height: M3TitleRow.height - M3TitleRow.gap,
                  child: Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              : M3IconAction(
                  key: const Key('ai-session-state-refresh'),
                  icon: Icons.refresh,
                  tooltip: '刷新会话状态',
                  onPressed: () => store.loadSessionState(),
                  iconSize: 20,
                  compact: true,
                ),
        ),
        if (store.sessionStateError != null)
          // 读不了就是"读不了"：原因原样给用户，并明说后端这次没有动那份文件
          //（2026-12-11 审计 P1-2：以前这里画的是"还没开始记录"，把故障谎报成空白）。
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '会话状态不可用，${store.sessionStateError}',
                style: theme.textTheme.bodySmall,
              ),
              Text('这份状态这次没有被覆盖；处理好那个文件后点右上角刷新。', style: muted),
            ],
          )
        else if (state.isEmpty)
          Text('还没开始记录。AI 开工后会把当前任务与计划写在这里，跨轮次保留。', style: muted)
        else ...[
          if (updated != null)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: Text(
                stale
                    ? '更新于 ${relativeTime(updated)}，可能已经过时。'
                    : '更新于 ${relativeTime(updated)}。',
                style: muted,
              ),
            ),
          _buildStateBody(context, theme, state, muted, stale, maxBodyHeight),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: TextButton.icon(
              key: const Key('ai-session-state-toggle-all'),
              onPressed: _toggleAll,
              icon: Icon(
                _allExpanded ? Icons.unfold_less : Icons.unfold_more,
                size: 16,
              ),
              label: Text(_allExpanded ? '收起全部' : '展开全部'),
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.onSurfaceVariant,
                backgroundColor: AppSurfaces.fill(theme.colorScheme),
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                textStyle: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// 折叠态只露摘要，展开态再显示完整内容。
  ///
  /// 默认内容的高度有上限，展开后也只让正文在固定高度的滚动区里变长，
  /// 不能把右栏上方的待审批与实时进度挤出屏幕。
  Widget _buildStateBody(
    BuildContext context,
    ThemeData theme,
    AiSessionState state,
    TextStyle? muted,
    bool stale,
    double maxBodyHeight,
  ) {
    final roundSkills = _stateRoundSkillPlan(store, state);
    final facts = <String>[
      for (final fact in state.facts) _stateFactLabel(fact),
    ];
    final loadedSkills = <String>[
      for (final skill in state.loadedSkills)
        skill.shortDigest.isEmpty
            ? skill.name
            : '${skill.name}（${skill.shortDigest}）',
    ];
    final nativeContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _stateTaskView(theme, state.task, expanded: _allExpanded, muted: muted),
        ..._statePlanView(
          theme,
          plan: state.plan,
          doneSteps: state.doneSteps,
          stale: stale,
          expanded: _expandedSections['plan'] ?? false,
          onToggle: () => _toggleSection('plan'),
          muted: muted,
        ),
        _stateFactsView(
          theme,
          facts: facts,
          expanded: _expandedSections['facts'] ?? false,
          onToggle: () => _toggleSection('facts'),
          muted: muted,
        ),
        _stateSkillsView(
          theme,
          loadedSkills: loadedSkills,
          wanted: roundSkills.wanted,
          pending: roundSkills.pending,
          expanded: _expandedSections['skills'] ?? false,
          onToggle: () => _toggleSection('skills'),
          muted: muted,
        ),
        _stateQuestionsView(
          theme,
          questions: state.openQuestions,
          expanded: _expandedSections['questions'] ?? false,
          onToggle: () => _toggleSection('questions'),
          muted: muted,
        ),
        _stateCountersView(theme, state.countersLabel, muted: muted),
      ],
    );
    final content = _StateExpandScope(
      expanded: Map<String, bool>.unmodifiable(_expandedSections),
      allExpanded: _allExpanded,
      onToggle: _toggleSection,
      child: _A2uiStateContent(
        key: ValueKey(
          'ai-session-state-surface-${store.conversation?.id ?? ''}',
        ),
        data: _stateSurfaceData(
          state: state,
          stale: stale,
          roundSkills: roundSkills,
        ),
        fallback: nativeContent,
      ),
    );
    // 外壳的节点层级必须保持稳定：折叠 / 展开只改高度上限，不能把 content
    // 在“直接渲染”和“包一层滚动视图”之间搬动 —— 那会让 A2UI surface 被销毁重建，
    // 每次切换都要重新走一遍组件树创建。
    final body = ConstrainedBox(
      key: const Key('ai-session-state-body-limit'),
      constraints: BoxConstraints(
        maxHeight: _anyExpanded ? maxBodyHeight : double.infinity,
      ),
      child: Scrollbar(
        key: const Key('ai-session-state-scrollbar'),
        controller: _bodyScroll,
        thumbVisibility: true,
        child: SingleChildScrollView(
          key: const Key('ai-session-state-body-scroll'),
          controller: _bodyScroll,
          padding: const EdgeInsets.only(right: 4),
          child: content,
        ),
      ),
    );
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: body,
    );
  }
}

/// 会话状态里的一个折叠分区：标题行常驻，展开后才显示完整内容。
///
/// 折叠时只显示一段摘要；摘要里的数量来自真实数据，展开后的列表不截断。
class _StateFolder extends StatelessWidget {
  final Key toggleKey;
  final String label;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget? preview;
  final List<Widget> children;

  const _StateFolder({
    required this.toggleKey,
    required this.label,
    required this.expanded,
    required this.onToggle,
    this.preview,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.outline,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 4),
        AppPressable(
          key: toggleKey,
          borderRadius: BorderRadius.circular(6),
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: muted?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: theme.colorScheme.outline,
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            ),
          )
        else if (preview != null)
          Padding(
            padding: const EdgeInsets.only(left: 2, right: 2, bottom: 3),
            child: preview!,
          ),
      ],
    );
  }
}

// Skills / 长期记忆的列表与管理搬进了两个独立窗口（`AiSkillsPage` /
// `AiMemoryPage`）。侧栏只留两张卡片：标题 + 数量 + 右上角的跳转按钮。
