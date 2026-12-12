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
    final model = store.selectedModel;

    // 右侧栏每一块**各自一个卡片容器**。此前只有"实时进度"是 Card，其余几块为
    // 直接铺在背景上的文字与列表，无法区分各块归属与边界。
    //
    // 不使用 `Card`+`Column` 整体包裹：skills 数量可达数十个，**必须懒构建**
    // （`ListView(children: [...])` 会一次性全部构建）。因此 Skills 卡使用
    // `DecoratedSliver` + `SliverMainAxisGroup`：卡片背景覆盖"标题 + 懒构建条目"，
    // 行数再多也只构建可见部分。外观与 [_PanelCard] 共用 [panelCardDecoration]。
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
          sliver: SliverList.list(
            children: [
              // 跨端待审批（M5）：**有人等你点批准**放在最上面（比进度更需要动手），
              // 手机排上来的提交就在这里露面。只有桌面画它：手机上审批归桌面，
              // 给一个点了没用的按钮不如不给。
              // 它自己负责"没有待办时整块不占位"（含下面那道间距），所以这里不另加 SizedBox。
              if (!store.isLocal) _PendingApprovals(store: store),
              // 实时进度：AI 提交的任务 / ComfyUI 队列，
              // 提交后无需切换到 ComfyUI 即可查看运行进度。
              _ComfyProgress(store: store),
              const SizedBox(height: 10),
              _PanelCard(
                key: const Key('ai-panel-card-model'),
                title: '模型能力',
                children: [
                  if (model == null)
                    Text('未选择模型', style: theme.textTheme.bodySmall)
                  else ...[
                    Text(model.displayName, style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        for (final m in AiModality.values)
                          _CapabilityChip(
                            label: m.label,
                            // 未声明的能力一律显示为不支持（AIH-011：不猜）
                            supported: model.supports(m),
                          ),
                        _CapabilityChip(label: '工具', supported: model.tools),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '来源是 ${model.capabilitySourceLabel}'
                      '${model.contextWindow != null ? ' · 上下文 ${model.contextWindow}' : ''}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              // 「ComfyUI」右边就是刷新按钮：它刷新的是 ComfyUI 状态，
              // 此前位于"上下文"标题右侧，显示为刷新整个面板。
              _PanelCard(
                key: const Key('ai-panel-card-comfy'),
                title: 'ComfyUI',
                trailing: M3IconAction(
                  icon: Icons.refresh,
                  tooltip: '刷新 ComfyUI 状态',
                  onPressed: _loading ? null : _refresh,
                ),
                children: [
                  if (_loading)
                    const LinearProgressIndicator(minHeight: 2)
                  else if (_error != null)
                    Text('查询失败，$_error', style: theme.textTheme.bodySmall)
                  else if (_status == null)
                    Text('暂无数据', style: theme.textTheme.bodySmall)
                  else ...[
                    _KV('连通性', _status!.comfyReachable ? '可达' : '不可达'),
                    _KV('运行中', '${_status!.queueRunning}'),
                    _KV('等待中', '${_status!.queuePending}'),
                    _KV(
                      '已捕获',
                      '${_status!.capturedRuns} 次 / ${_status!.capturedMedia} 个产物',
                    ),
                    if (_status!.lastError != null)
                      Text(
                        _status!.lastError!,
                        style: theme.textTheme.labelSmall,
                      ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
            ],
          ),
        ),
        // 「Skills 与长期记忆」只留一个**折叠入口**（2026-12-08）。
        // 这两份都不是实时信息：Skills 可数十条、长期记忆上限 100 条，常驻侧栏会把
        // 实时进度与会话状态挤到看不见的地方。列表与编辑搬进独立窗口
        // （`AiResourcesPage`，走 `DetailWindowManager.openAiResources`）。
        // Skills / 长期记忆：各一张卡片，**不展开**，右上角一个跳转按钮进独立窗口
        //（2026-12-08 用户定稿：列表与编辑都在窗口里，侧栏只留入口）。
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          sliver: SliverToBoxAdapter(
            child: _PanelCard(
              key: const Key('ai-panel-card-skills'),
              children: [
                _ResourceCard(
                  title: 'Skills',
                  count: store.skills.isEmpty ? '' : '${store.skills.length} 个',
                  error: store.skillsError,
                  tooltip: '打开 Skills 管理窗口',
                  buttonKey: const Key('ai-skills-open'),
                  onOpen: () => _openResource(AiResourceSection.skills),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          sliver: SliverToBoxAdapter(
            child: _PanelCard(
              key: const Key('ai-panel-card-memory'),
              children: [
                _ResourceCard(
                  title: '长期记忆',
                  count: '${store.memory.entryCount} 条',
                  error: store.memoryError,
                  tooltip: '打开长期记忆管理窗口',
                  buttonKey: const Key('ai-memory-open'),
                  onOpen: () => _openResource(AiResourceSection.memory),
                ),
              ],
            ),
          ),
        ),
        // 会话状态（S2）：AI 跨轮次保留的当前任务 / 计划，只读。
        // 手机上不画：状态文件在桌面，这条端点也只服务桌面会话。
        if (!store.isLocal)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
            sliver: SliverToBoxAdapter(
              child: _PanelCard(
                key: const Key('ai-panel-card-session-state'),
                children: [_SessionStatePanel(store: store)],
              ),
            ),
          ),
      ],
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

/// 侧栏上的一张「资料入口」卡片：标题 + 数量 + 右上角的跳转按钮。
///
/// **不展开、不铺列表**（2026-12-08 用户定稿）：Skills 可达数十条、长期记忆上限
/// 100 条，铺在侧栏会把实时进度与会话状态挤下去；跳转按钮进独立窗口看全文。
class _ResourceCard extends StatelessWidget {
  final String title;
  final String count;
  final String? error;
  final String tooltip;
  final Key buttonKey;
  final VoidCallback onOpen;

  const _ResourceCard({
    required this.title,
    required this.count,
    required this.error,
    required this.tooltip,
    required this.buttonKey,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Text(title, style: theme.textTheme.labelLarge),
        if (count.isNotEmpty) ...[
          const SizedBox(width: 6),
          Text(
            count,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
        if (error != null)
          Tooltip(
            message: error!,
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Icon(
                Icons.warning_amber_rounded,
                size: 14,
                color: theme.colorScheme.error,
              ),
            ),
          ),
        const Spacer(),
        M3IconAction(
          key: buttonKey,
          icon: Icons.open_in_new,
          tooltip: tooltip,
          onPressed: onOpen,
        ),
      ],
    );
  }
}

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

class _CapabilityChip extends StatelessWidget {
  final String label;
  final bool supported;
  const _CapabilityChip({required this.label, required this.supported});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = supported
        ? theme.colorScheme.primary
        : theme.colorScheme.outline;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(supported ? Icons.check : Icons.close, size: 11, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(color: color),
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
class _SessionStatePanel extends StatefulWidget {
  final AiWorkspaceStore store;

  const _SessionStatePanel({required this.store});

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
    final needsClock = !state.isEmpty &&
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
    // 数据在 build 之外变了（事件流 / 手动刷新后重新拉）也要对齐定时器；
    // build 里不能 setState，排到下一帧再做（幂等：判据没变就什么都不动）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncClock();
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('会话状态', style: theme.textTheme.labelLarge),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                state.isEmpty ? '空' : summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ),
            const Spacer(),
            if (store.sessionStateBusy)
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              M3IconAction(
                icon: Icons.refresh,
                tooltip: '刷新会话状态',
                onPressed: () => store.loadSessionState(),
              ),
          ],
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
              Text(
                '这份状态这次没有被覆盖；处理好那个文件后点右上角刷新。',
                style: muted,
              ),
            ],
          )
        else if (state.isEmpty)
          Text(
            '还没开始记录。AI 开工后会把当前任务与计划写在这里，跨轮次保留。',
            style: muted,
          )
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
          _StateSection(
            label: '任务',
            empty: state.task.trim().isEmpty,
            children: [
              Text(state.task.trim(), style: theme.textTheme.bodyMedium),
            ],
          ),
          _StateSection(
            label: '计划',
            empty: state.plan.isEmpty,
            children: [
              for (final step in state.plan) _planRow(theme, step, stale),
            ],
          ),
          _StateSection(
            label: '事实',
            count: state.facts.length,
            empty: state.facts.isEmpty,
            children: [
              for (final fact in state.facts.take(_maxFactsShown))
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    // 来源与时间只在这条事实真的带的时候才拼上（旧状态文件没有）。
                    '${fact.key}：${fact.value}'
                    '${fact.metaLabel.isEmpty ? '' : '（${fact.metaLabel}）'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: muted,
                  ),
                ),
              if (state.facts.length > _maxFactsShown)
                Text(
                  '还有 ${state.facts.length - _maxFactsShown} 条事实没有显示。',
                  style: muted,
                ),
            ],
          ),
          // 「本轮技能」：这一会话已经加载过的那几份（`load_skill` 成功时记的），
          // 与「已加载 Skill」是同一份数据的两种读法 —— 后者是清单，这里是
          // "这一轮任务上已经到手的是哪几份"：带着必载的组合如果还没全到，
          // 这里要当场说缺的是哪一份，否则"读没读骨架"只能靠人翻工具卡去数。
          _StateSection(
            label: '本轮技能',
            empty: state.loadedSkills.isEmpty,
            children: _roundSkills(theme, state, muted),
          ),
          // 已加载 Skill 与累计计数是**辅助信息**：没有内容时整段不出现，
          // 不像任务 / 计划 / 事实 / 未决问题那样各占一个"还没有记录"。
          if (state.loadedSkills.isNotEmpty)
            _StateSection(
              label: '已加载 Skill',
              count: state.loadedSkills.length,
              empty: false,
              children: [
                for (final skill in state.loadedSkills.take(_maxSkillsShown))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      skill.shortDigest.isEmpty
                          ? skill.name
                          : '${skill.name}（${skill.shortDigest}）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                  ),
                if (state.loadedSkills.length > _maxSkillsShown)
                  Text(
                    '还有 ${state.loadedSkills.length - _maxSkillsShown} 份没有显示。',
                    style: muted,
                  ),
              ],
            ),
          _StateSection(
            label: '未决问题',
            empty: state.openQuestions.isEmpty,
            children: [
              for (final question in state.openQuestions)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(question, style: muted),
                ),
            ],
          ),
          if (state.countersLabel.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('本会话累计：${state.countersLabel}。', style: muted),
          ],
        ],
      ],
    );
  }

  /// 事实最多画几条：值可达 500 字，50 条全画会把右侧栏顶到几百像素以外。
  /// 截断必须**说出来**（上面那行"还有 N 条"），不许静默省略。
  static const int _maxFactsShown = 6;

  /// 「本轮技能」那一小段：这一轮任务上已经到手的 + 还没到手的。
  ///
  /// 与上面「已加载 Skill」分开，是因为两者回答的不是同一个问题：那一份是**清单**
  /// （这个会话读过哪几版），这一份是**进度**（这一轮要用到的，还差哪几份）。
  /// 所以这里只列"还没到手的"与"这一轮会用到几份"，不重复列已加载的名字 ——
  /// 同一串名字在侧栏里出现两遍，读起来像是两批不同的 skill。
  ///
  /// 判据与「将启用的 skill」预览同源（`AiSkillBundle.enabledFor`）：同一个勾选
  /// 在编辑器、预览和会话里必须给出同一份名单，否则"我明明勾了"无从核对。
  List<Widget> _roundSkills(
    ThemeData theme,
    AiSessionState state,
    TextStyle? muted,
  ) {
    final loaded = state.loadedSkills.map((s) => s.name).toSet();
    // 这一轮会启用的名单 = 按当前勾选算出来的 + 用户临时加载过的（可能不在这组里）。
    final wanted = <String>[];
    for (final bundle in store.skillBundles) {
      for (final name in bundle
          .enabledFor(store.chosenFor(bundle.name))
          .followedBy(loaded)) {
        if (!wanted.contains(name)) wanted.add(name);
      }
    }
    final pending = [
      for (final name in wanted)
        if (!loaded.contains(name)) name,
    ];
    final scheme = theme.colorScheme;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, size: 12, color: scheme.primary),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                wanted.isEmpty
                    ? '这一轮已经加载 ${loaded.length} 份。'
                    : '这一轮要用 ${wanted.length} 份，已到手 ${wanted.length - pending.length} 份。',
                maxLines: 2,
                style: muted,
              ),
            ),
          ],
        ),
      ),
      // 还没到手的那几份**如实列出来**：必载的没到手是这一组跑不全，
      // 不能显示成"这一轮没有要用的 skill"。
      if (pending.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(left: 16, bottom: 2),
          child: Text(
            '还没加载：${pending.take(_maxRoundSkillsShown).join('、')}'
            '${pending.length > _maxRoundSkillsShown ? ' 等 ${pending.length} 份' : ''}。'
            '模型按任务判断要不要加载，读到正文才算到手。',
            style: muted,
          ),
        ),
    ];
  }

  /// 「本轮技能」最多列几份（与 `已加载 Skill` 同一档；截断照例说明）。
  static const int _maxRoundSkillsShown = 6;

  /// 已加载 Skill 最多画几条（同上：截断要说明）。
  static const int _maxSkillsShown = 6;

  Widget _planRow(ThemeData theme, AiSessionPlanStep step, bool stale) {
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
            child: Center(child: _planStatusIcon(theme, step.status, stale)),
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
  /// `stale`（状态超过 [_staleAfter] 没更新）时，`doing` 不再转圈：一个两小时前
  /// 的"进行中"多半是模型忘了改，转圈会让人以为它还在跑。
  Widget _planStatusIcon(ThemeData theme, String status, bool stale) {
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
}

/// 会话状态里的一段：小标题 + 内容；**空段自己说"还没有记录"**，
/// 不借别的段的句子代替（"只记了事实、没记计划"这种合并说法就此不再出现）。
class _StateSection extends StatelessWidget {
  final String label;
  final int? count;
  final bool empty;
  final List<Widget> children;

  const _StateSection({
    required this.label,
    this.count,
    required this.empty,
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
        const SizedBox(height: 8),
        Text(
          count == null ? label : '$label（$count）',
          style: muted?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 2),
        if (empty) Text('还没有记录', style: muted) else ...children,
      ],
    );
  }
}

// Skills / 长期记忆的列表与管理搬进了两个独立窗口（`AiSkillsPage` /
// `AiMemoryPage`）。侧栏只留两张卡片：标题 + 数量 + 右上角的跳转按钮。

