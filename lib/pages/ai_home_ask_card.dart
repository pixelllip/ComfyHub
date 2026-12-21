part of 'ai_home_page.dart';

// ---------------------------------------------------------------------------
//  提问卡
// ---------------------------------------------------------------------------

/// 一张提问卡的**历史记录形态**：AI 的提问与对应的回答。
///
/// 与 [_ToolCallCard] 刻意分开画：
///  - 工具卡是"我在干什么"（参数 + 结果预览，读的多、点的少）；
///  - 提问卡是"我需要你告诉我一件事"（问题 + 可点的选项）。
///
/// **不在此处放输入框**：AI 提问期间，输入区整块由
/// [_AskComposer] 接管，输入位置只有底部一个；卡片内再放一个会导致输入位置不明确。
/// 因此这里是"问题 + 选项按钮"，需要自行输入时点击最后一行进入底部输入框。
///
/// 回答之后卡片**不消失**，而是切换为"已回答"—— 历史中可辨认这一轮的
/// 输入信息（与工具卡一样，都属于该回复的上下文）。
class _AskCard extends StatefulWidget {
  /// **整张卡**：同一次 `ask_user_question` 问的所有题（至少一条，按题号排）。
  ///
  /// 此前此处只有一条；只渲染第一条会使其余问题在界面上
  /// 消失（否则会误认为只问了一件事，而模型在等待 N 个答案）。
  final List<AiQuestion> questions;

  /// 后端根地址（裁图 / 选项图的相对路径补它）。
  final String apiBase;

  final Future<bool> Function(
    String questionId, {
    int? optionIndex,
    String? text,
  })
  onAnswer;
  final Future<bool> Function(String questionId) onSkip;

  /// "去下面那个输入框里写"：把焦点交给输入区被接管后的那个文本框。
  final VoidCallback onFocusAnswer;

  const _AskCard({
    super.key,
    required this.questions,
    this.apiBase = '',
    required this.onAnswer,
    required this.onSkip,
    required this.onFocusAnswer,
  });

  /// 第一条：单题形态与标题都读它。
  AiQuestion get question => questions.first;

  @override
  State<_AskCard> createState() => _AskCardState();
}

class _AskCardState extends State<_AskCard> {
  bool _busy = false;

  /// 已手动展开 —— 之后**不再**随状态自动折回。
  ///
  /// "等回答 → 已回答"会让卡片从"可点选项"变为"记录答案"；若每次都自动决定
  /// 展开还是收起，他刚点开看清楚、答案一到就被折回去，很难受。
  bool _expandedByUser = false;

  /// 已手动折起 —— 已回答时**不再**自动展开。
  bool _collapsedByUser = false;

  /// 取不到的选项图地址（外链挂了、附件没了）。
  ///
  /// 记在卡上而不是行上：这张卡里两题可能贴同一张图，滚动重建时也不该再拉一次。
  final Set<String> _deadOptionImages = {};

  /// 这一帧该展开吗。
  ///
  /// 折叠是**默认**（气泡中的卡与被接管的输入区会把整组选项
  /// 渲染两遍）。回答后默认展开为"问题 + 答案"两行，即历史中需要保留的信息。
  bool get _expanded {
    if (_expandedByUser) return true;
    if (_collapsedByUser) return false;
    return widget.question.answered;
  }

  void _toggle() => setState(() {
    final next = !_expanded;
    _expandedByUser = next;
    _collapsedByUser = !next;
  });

  /// 每题一段"记录"：题号（多题时）+ 问题 + 答过的答案。
  ///
  /// 只在这一段真的该画的时候调用（已回答 + 收起时整块不画，见 [build]）。
  /// 裁图只在**展开**时贴：一卡 5 题时各贴一张图会把气泡撑成一整屏；
  /// 等待回答时看底部当前题的图即可，答完之后展开再连着答案一起看。
  List<Widget> _questionRecords(ThemeData theme, {required bool paged}) {
    return _askCardRecordWidgets(
      theme,
      widget.questions,
      widget.apiBase,
      expanded: _expanded,
      paged: paged,
      deadOptionImages: _deadOptionImages,
      onImageFailed: (url) => setState(() => _deadOptionImages.add(url)),
    );
  }

  Future<void> _send({int? optionIndex, String? text}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await widget.onAnswer(
      widget.question.questionId,
      optionIndex: optionIndex,
      text: text,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这条提问已经结束了（超时或本次回答已停止），回答没有被采纳。')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return _askCardA2uiBody(
      questions: widget.questions,
      apiBase: widget.apiBase,
      deadOptionImages: _deadOptionImages,
      expanded: _expanded,
      busy: _busy,
      onToggle: _toggle,
      onPickOption: (index) => unawaited(_send(optionIndex: index)),
      onSkip: () => unawaited(widget.onSkip(widget.question.questionId)),
      onFocusAnswer: widget.onFocusAnswer,
      onImageFailed: (url) => setState(() => _deadOptionImages.add(url)),
      fallback: _buildNative(context),
    );
  }

  Widget _buildNative(BuildContext context) {
    final theme = Theme.of(context);
    final q = widget.question;
    // 整张卡都答完了才算"已回答"（一卡多题时逐题答，只答一题还写着已回答会误导）
    final answered = widget.questions.every((x) => x.answered);
    final color = answered
        ? theme.colorScheme.primary
        : theme.colorScheme.tertiary;
    // 一卡多题：气泡里这张卡只当**记录**（题目 + 答案），作答入口是底部那块。
    final paged = widget.questions.length > 1;
    // 已回答 + 收起 = 只剩标题行（见下面那段注释）。
    final showBody = !answered || _expanded;

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      // 提问卡嵌在**助手气泡里**，而气泡本身就是 `raised` 面，[raisedBox] 会算出
      // "同色、不用画线"—— 2026-12-12 用户报"提问卡片需要外部边界，之前有，某次
      // 改动被删了"说的就是这里。改用 [nestedBox]：底色退一档 + 明确一条描边，
      // "等你回答"仍由首行图标与标题颜色表达，边界不再靠父面碰巧不同色。
      decoration: AppSurfaces.nestedBox(
        theme,
        borderRadius: AppShapes.of(context).smallRadius,
      ),
      key: const Key('ai-ask-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 头部整行可点 = 折叠 / 展开。刻意**不**用 InkWell 包整张卡：
          // 展开时选项行自己就是按钮，套在一起会互相抢点击。
          AppPressable(
            onTap: _toggle,
            borderRadius: BorderRadius.circular(8),
            child: Row(
              children: [
                Icon(
                  answered
                      ? Icons.question_answer_outlined
                      : Icons.help_outline,
                  size: 15,
                  color: color,
                ),
                const SizedBox(width: 6),
                // 标题用满"扣掉状态徽标与展开键"之后的整行宽度：
                // 标题与 `Spacer` 同为 flex 1 时，剩余空间按 1:1 分给两者，
                // 长标题只能用到一半就被省略号截断。
                Expanded(
                  child: Text(
                    q.header?.isNotEmpty == true
                        ? q.header!
                        : (paged
                              ? 'AI 想问 ${widget.questions.length} 件事'
                              : 'AI 想确认一件事'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(color: color),
                  ),
                ),
                const SizedBox(width: 6),
                // 状态徽标：**等你回答**与**已回答**一眼分得开。
                // 等回答时它顺便当"去下面作答"的指标（真正能点的选项在输入区里）。
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    answered ? '已回答' : '等你回答 ↓',
                    style: theme.textTheme.labelSmall?.copyWith(color: color),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  _expanded ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: theme.colorScheme.outline,
                ),
              ],
            ),
          ),
          // 折叠态 = 图二那种"一条记录"：头部 + 问题（+ 答案）就够，
          // **不再把选项画一遍** —— 提问期间能点的那份在底部被接管的输入区里。
          // 一卡多题时**逐题**列出来（题号 + 文字，答过的把答案跟在后面）：
          // 折起后也不能让某一题消失，否则无法知道模型问了 N 件事。
          //
          // ⚠ 已回答 + 收起 = **只留标题行**（2026-12-06 用户："折叠了跟没折叠一样"）：
          // 以前收起后照样把这一段整段摊着，而多题卡的展开态只多出一行"去下面答题卡"
          // 的提示（答完之后那句话已经不成立了）—— 点箭头看起来毫无变化。现在与结尾
          // 提问那张记录卡同一套：收起只剩标题 +「已回答」，展开才看问题与答案。
          if (showBody) const SizedBox(height: 6),
          if (showBody) ..._questionRecords(theme, paged: paged),
          if (_expanded && paged && !answered) ...[
            const SizedBox(height: 6),
            // 多题卡不在气泡里再画一遍选项：作答入口只有底部那一块（一张卡分页），
            // 两处都放会导致点击位置不明确。
            Text(
              '在下面的答题卡里按「第 N/M 题」逐题作答，也可以逐题跳过。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ] else if (_expanded) ...[
            // 展开态（只放**慢答案**：选项按钮 + 跳过）。
            // 打字那条路永远在底部输入区，这里不重复放输入框。
            for (var i = 0; i < q.options.length; i++) ...[
              const SizedBox(height: 6),
              _AskOptionRow(
                index: i,
                label: q.options[i],
                card: q.cardAt(i),
                imageUrl: _deadOptionImages.contains(q.optionImageAt(i))
                    ? null
                    : q.optionImageAt(i),
                selected: q.optionIndex == i,
                enabled: !_busy && !answered,
                apiBase: widget.apiBase,
                onImageFailed: (url) =>
                    setState(() => _deadOptionImages.add(url)),
                onTap: () => _send(optionIndex: i),
              ),
            ],
            const SizedBox(height: 6),
            // --- 最后一行：固定留给"自己决定" ---
            // 末尾选项固定为"由自己输入答案"。
            _AskOptionRow(
              index: q.options.length,
              label: '自己输入答案',
              hint: answered ? '已经在下方输入框里回答过了' : '在下方输入框里写下你的答案',
              selected: false,
              enabled: !_busy && !answered,
              trailing: Icon(
                Icons.keyboard_alt_outlined,
                size: 15,
                color: theme.colorScheme.outline,
              ),
              onTap: widget.onFocusAnswer,
            ),
            if (!answered) ...[
              const SizedBox(height: 2),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  // 跳过 = 如实告知模型"未回答"，模型基于已有信息继续
                  onPressed: _busy ? null : () => widget.onSkip(q.questionId),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('跳过这个问题'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
//  结尾提问卡（`ask_follow_up`，非阻塞的变种）
// ---------------------------------------------------------------------------

/// 回复末尾的**分页提问卡**：问题贴在这一轮最后，提交后把选择拼成一条用户消息发出。
///
/// 与 [`_AskCard`]（阻塞式 `ask_user_question`）的区别：
///  · 这里是**作答入口本身**（气泡里那张卡直接点选），不接管底部输入框；
///  · 提交 = 记录答案 + **发出一条用户消息**（新一轮），不依赖模型原地等待；
///  · 每题都可以不选，最后一页的「提交」始终可点（没选的按"没有选择"发回去）。
class _AskFollowUpCard extends StatefulWidget {
  /// 整张卡（同一 `groupId` 的所有题，按题号排）。
  final List<AiQuestion> questions;

  /// 后端根地址（题目 / 选项图是相对路径）。
  final String apiBase;

  final AiWorkspaceStore store;

  /// 模型写的"提交后我会……"（可空）。
  final String? submitText;

  /// 本轮还在生成 / 正在发送时禁用（提交要在这一轮结束之后）。
  final bool enabled;

  /// 这张卡是否已经被**后来的用户消息**顶掉。
  ///
  /// 判据由 `_MessageBubble` 按会话消息顺序算：这张卡所在的那条助手消息之后
  /// 又出现了用户消息（无论用户是直接打字发的，还是点了这张卡提交的），
  /// 这张卡就只是历史记录 —— 默认收起，不占地方。
  final bool superseded;

  const _AskFollowUpCard({
    super.key,
    required this.questions,
    required this.apiBase,
    required this.store,
    this.submitText,
    this.enabled = true,
    this.superseded = false,
  });

  @override
  State<_AskFollowUpCard> createState() => _AskFollowUpCardState();
}

class _AskFollowUpCardState extends State<_AskFollowUpCard> {
  int _page = 0;
  bool _busy = false;

  /// 是否收起（只保留标题行）。**默认展开**；这张卡已经被后来的用户消息顶掉时
  /// 默认收起 —— 用户已经往下问了，旧提问不该继续占着版面。
  ///
  /// 用户手动点箭头展开 / 收起之后以手动状态为准：自动收起只在
  /// `superseded` **由假变真**的那一次发生（`didUpdateWidget`）。
  bool _collapsed = false;

  /// 回答记录卡是否展开（默认收起，展示"当时有哪些选项"时展开）。
  bool _recordOpen = false;

  /// 单选选了第几个 / 多选勾了哪几个 / 自己写的字（都按 questionId）。
  final Map<String, int> _single = {};
  final Map<String, Set<int>> _multi = {};
  final Map<String, TextEditingController> _texts = {};
  final TextEditingController _supplement = TextEditingController();

  /// 取不到的选项图地址：本卡里不再画它们（等同没有图）。
  final Set<String> _deadOptionImages = {};

  @override
  void initState() {
    super.initState();
    _collapsed = widget.superseded;
  }

  @override
  void didUpdateWidget(covariant _AskFollowUpCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 用户发起了新提问（打字发的或点卡片提交的，两种情况都会多出一条用户消息）：
    // 这张旧提问自动收起。已经收起 / 用户刚手动展开过都不再重复处理 ——
    // 判据是"由假变真"这一次。
    if (!oldWidget.superseded && widget.superseded) {
      _collapsed = true;
    }
  }

  @override
  void dispose() {
    for (final controller in _texts.values) {
      controller.dispose();
    }
    _supplement.dispose();
    super.dispose();
  }

  TextEditingController _textOf(AiQuestion q) =>
      _texts.putIfAbsent(q.questionId, TextEditingController.new);

  int get _pageIndex => _page.clamp(0, widget.questions.length - 1);

  bool get _isLast => _pageIndex >= widget.questions.length - 1;

  bool get _allAnswered => widget.questions.every((q) => q.answered);

  /// 当前这份本地选择（每题一条；`null` = 这题之前已经答过）。
  List<AiFollowUpChoice?> _choices() => [
    for (final q in widget.questions)
      if (q.answered)
        null
      else
        AiFollowUpChoice(
          optionIndex: _single[q.questionId],
          optionIndexes: _multi[q.questionId] ?? const {},
          text: _texts[q.questionId]?.text ?? '',
        ),
  ];

  void _go(int delta) {
    final next = (_pageIndex + delta).clamp(0, widget.questions.length - 1);
    if (next != _pageIndex) setState(() => _page = next);
  }

  /// 跳过本题：清掉这一页的选择，翻到下一题（最后一页就停在原地）。
  void _skipPage() {
    final q = widget.questions[_pageIndex];
    _single.remove(q.questionId);
    _multi.remove(q.questionId);
    _textOf(q).clear();
    setState(() {
      if (!_isLast) _page = _pageIndex + 1;
    });
  }

  Future<void> _submit() async {
    if (_busy || !widget.enabled) return;
    setState(() => _busy = true);
    final r = await widget.store.submitFollowUp(
      widget.questions,
      _choices(),
      supplement: _supplement.text,
      submitText: widget.submitText ?? '',
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(r.message)));
    }
  }

  void _pickOption(AiQuestion q, int index) {
    setState(() {
      if (q.multiSelect) {
        final set = _multi.putIfAbsent(q.questionId, () => <int>{});
        set.contains(index) ? set.remove(index) : set.add(index);
      } else {
        _single[q.questionId] = index;
      }
      // 两条路只能走一条：选了项就把手打的字清掉
      _textOf(q).clear();
    });
  }

  void _onAnswerTextChanged(AiQuestion q) {
    setState(() {
      // 手打答案与勾选项互斥
      _single.remove(q.questionId);
      _multi.remove(q.questionId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.questions[_pageIndex];
    final controller = _textOf(q);
    final picked = (_multi[q.questionId] ?? const <int>{}).toList()..sort();
    return _askFollowUpA2uiBody(
      questions: widget.questions,
      apiBase: widget.apiBase,
      pageIndex: _pageIndex,
      collapsed: _collapsed,
      recordOpen: _recordOpen,
      allAnswered: _allAnswered,
      busy: _busy,
      enabled: widget.enabled,
      picked: picked,
      single: _single[q.questionId] ?? -1,
      text: controller.text,
      submitText: widget.submitText,
      compact: MediaQuery.sizeOf(context).height < 700,
      imageUrl: q.imageUrl == null
          ? ''
          : absoluteBackendUrl(widget.apiBase, q.imageUrl!),
      answerController: controller,
      supplement: _supplement,
      deadOptionImages: _deadOptionImages,
      onToggleCollapse: () => setState(() => _collapsed = !_collapsed),
      onToggleRecord: () => setState(() => _recordOpen = !_recordOpen),
      onPrevPage: () => _go(-1),
      onSkipPage: _skipPage,
      onNextOrSubmit: () {
        if (_isLast) {
          unawaited(_submit());
        } else {
          _go(1);
        }
      },
      onPickOption: (index) => _pickOption(q, index),
      onTextChanged: (_) => _onAnswerTextChanged(q),
      onImageFailed: (url) =>
          setState(() => _deadOptionImages.add(url)),
      fallback: _buildNative(context),
    );
  }

  Widget _buildNative(BuildContext context) {
    final theme = Theme.of(context);
    if (_allAnswered) return _recordCard(theme);
    final q = widget.questions[_pageIndex];
    final total = widget.questions.length;
    final paged = total > 1;
    final answered = q.answered;
    final chosenCard = q.optionIndex == null ? null : q.cardAt(q.optionIndex!);
    final picked = _multi[q.questionId] ?? const <int>{};
    final single = _single[q.questionId];
    final controller = _textOf(q);
    final color = theme.colorScheme.tertiary;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.55)),
        color: theme.colorScheme.surface,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 整条标题行都是收起 / 展开的命中区（与工具卡同一套）：
          // 以前只有最右边那个 28px 的箭头能点，收起后点标题毫无反应。
          Tooltip(
            message: _collapsed ? '展开提问' : '收起提问',
            child: Material(
              type: MaterialType.transparency,
              child: AppPressable(
                key: const Key('ask-follow-up-toggle'),
                onTap: () => setState(() => _collapsed = !_collapsed),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 32),
                    child: Row(
                      children: [
                        Icon(Icons.help_outline, size: 15, color: color),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            q.header?.isNotEmpty == true
                                ? q.header!
                                : (paged ? 'AI 想确认 $total 件事' : 'AI 想确认一件事'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: color,
                            ),
                          ),
                        ),
                        Text(
                          paged ? '第 ${_pageIndex + 1}/$total 题' : '选完提交',
                          key: const Key('ask-follow-up-page'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: color,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          _collapsed ? Icons.expand_more : Icons.expand_less,
                          size: 18,
                          color: color,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!_collapsed)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 6),
                  _AskQuestionHead(
                    question: q.question,
                    imageUrl: q.imageUrl == null
                        ? null
                        : absoluteBackendUrl(widget.apiBase, q.imageUrl!),
                    compact: MediaQuery.sizeOf(context).height < 700,
                  ),
                  if (answered)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            (q.answer ?? '').isEmpty
                                ? '（这一题已跳过，模型会当作"用户没有回答"）'
                                : '已作答，${q.answer}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          if (chosenCard != null)
                            _AskCardSnapshotPreview(
                              snapshot: chosenCard,
                              apiBase: widget.apiBase,
                            ),
                        ],
                      ),
                    )
                  else
                    ConstrainedBox(
                      // 选项多时**只有选项区**内部滚动；下面的"自己输入答案"永远看得见。
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.sizeOf(context).height < 700
                            ? 130
                            : 240,
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (var i = 0; i < q.options.length; i++) ...[
                              const SizedBox(height: 6),
                              _AskOptionRow(
                                key: Key('ask-follow-up-option-$i'),
                                index: i,
                                label: q.options[i],
                                card: q.cardAt(i),
                                imageUrl:
                                    _deadOptionImages.contains(
                                      q.optionImageAt(i),
                                    )
                                    ? null
                                    : q.optionImageAt(i),
                                apiBase: widget.apiBase,
                                onImageFailed: (url) =>
                                    setState(() => _deadOptionImages.add(url)),
                                selected: q.multiSelect
                                    ? picked.contains(i)
                                    : single == i,
                                enabled: !_busy && !answered,
                                trailing: q.multiSelect
                                    ? Icon(
                                        picked.contains(i)
                                            ? Icons.check_box
                                            : Icons.check_box_outline_blank,
                                        size: 18,
                                        color: picked.contains(i)
                                            ? theme.colorScheme.primary
                                            : theme.colorScheme.outline,
                                      )
                                    : null,
                                onTap: () {
                                  setState(() {
                                    if (q.multiSelect) {
                                      final set = _multi.putIfAbsent(
                                        q.questionId,
                                        () => <int>{},
                                      );
                                      set.contains(i)
                                          ? set.remove(i)
                                          : set.add(i);
                                    } else {
                                      _single[q.questionId] = i;
                                    }
                                    // 两条路只能走一条：选了项就把手打的字清掉
                                    controller.clear();
                                  });
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  // --- 自己输入答案（固定最后一行） ---
                  if (!answered) ...[
                    const SizedBox(height: 6),
                    _customAnswerRow(theme, q, controller),
                  ],
                  // --- 最后一页：补充一句 + 模型写的"提交后我会……" ---
                  if (_isLast && !answered) ...[
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('ask-follow-up-supplement'),
                      controller: _supplement,
                      enabled: !_busy,
                      minLines: 1,
                      maxLines: 2,
                      decoration: InputDecoration(
                        isDense: true,
                        border: const OutlineInputBorder(),
                        labelText: '还要交代什么（可选）',
                        hintText: '例如：给我具体的 YAML 配置',
                        hintStyle: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ),
                    if ((widget.submitText ?? '').trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        '提交后会把以上选择发出去，并附上：${widget.submitText!.trim()}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (paged)
                        TextButton(
                          key: const Key('ask-follow-up-prev'),
                          onPressed: (_busy || _pageIndex == 0)
                              ? null
                              : () => _go(-1),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 36),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('上一题'),
                        ),
                      TextButton(
                        key: const Key('ask-follow-up-skip'),
                        onPressed: _busy ? null : _skipPage,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('跳过本题'),
                      ),
                      const Spacer(),
                      FilledButton(
                        key: const Key('ask-follow-up-submit'),
                        onPressed: (_busy || !widget.enabled)
                            ? null
                            : () {
                                if (_isLast) {
                                  unawaited(_submit());
                                } else {
                                  _go(1);
                                }
                              },
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          minimumSize: const Size(0, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(_isLast ? '提交' : '下一题'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 已回答：收成一行标题，展开后**连同当时给的选项**一起回看。
  ///
  /// 默认收起：答完的结尾提问不该继续摊开占版面（用户 2026-11-13）。
  /// 展开时把每题当时的选项都列出来、并标出选中的那一个 ——
  /// 只回放答案文字的话，用户没法确认"当时到底还有哪些选项"。
  Widget _recordCard(ThemeData theme) {
    final color = theme.colorScheme.primary;
    return Container(
      // 记录卡也在助手气泡里：与提问卡同一套嵌套边界（见 [AppSurfaces.nestedBox]），
      // 同色的 `raised` 在深色下会让它和气泡糊成一片。
      decoration: AppSurfaces.nestedBox(
        theme,
        borderRadius: AppShapes.of(context).smallRadius,
      ),
      key: const Key('ai-ask-follow-up-record'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 整条标题行（图标 / 标题 / 「已回答」徽标 / 箭头）都是展开 / 收起的
          // 命中区，和工具卡一样的规矩。此前只有最右边那个 28px 的箭头能点，
          // 卡片收起后几乎整张卡都是"死"的，点标题没有任何反应。
          Tooltip(
            message: _recordOpen ? '收起选项' : '展开选项',
            child: Material(
              type: MaterialType.transparency,
              child: AppPressable(
                key: const Key('ask-follow-up-record-toggle'),
                onTap: () => setState(() => _recordOpen = !_recordOpen),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 32),
                    child: Row(
                      children: [
                        Icon(
                          Icons.question_answer_outlined,
                          size: 15,
                          color: color,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'AI 问过 ${widget.questions.length} 件事',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: color,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '已回答',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: color,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          _recordOpen ? Icons.expand_less : Icons.expand_more,
                          size: 18,
                          color: color,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_recordOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < widget.questions.length; i++) ...[
                    const SizedBox(height: 8),
                    Text(
                      '第 ${i + 1} 题',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.questions[i].question,
                      style: theme.textTheme.bodyMedium,
                    ),
                    // 当时的选项（只读）：选中的那个仍然用主色高亮。
                    for (
                      var j = 0;
                      j < widget.questions[i].options.length;
                      j++
                    ) ...[
                      const SizedBox(height: 6),
                      IgnorePointer(
                        child: _AskOptionRow(
                          key: Key('ask-follow-up-record-option-$i-$j'),
                          index: j,
                          label: widget.questions[i].options[j],
                          card: widget.questions[i].cardAt(j),
                          imageUrl:
                              _deadOptionImages.contains(
                                widget.questions[i].optionImageAt(j),
                              )
                              ? null
                              : widget.questions[i].optionImageAt(j),
                          apiBase: widget.apiBase,
                          onImageFailed: (url) =>
                              setState(() => _deadOptionImages.add(url)),
                          selected: _wasChosen(widget.questions[i], j),
                          enabled: true,
                          onTap: () {},
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.subdirectory_arrow_right,
                          size: 15,
                          color: theme.colorScheme.outline,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            (widget.questions[i].answer ?? '').isEmpty
                                ? '（已跳过，没有回答）'
                                : widget.questions[i].answer!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 回看时判断某个选项当时是否被选中。
  ///
  /// 两条来源都认：结构化下标（`optionIndex`，本地作答时记的）与答案文字
  /// （后端回传的历史记录只有文字；多选是「A、B」拼接的）。
  bool _wasChosen(AiQuestion q, int index) {
    if (q.optionIndex == index) return true;
    final answer = (q.answer ?? '').trim();
    if (answer.isEmpty) return false;
    final label = q.options[index];
    if (q.multiSelect) {
      return answer.split('、').map((s) => s.trim()).contains(label);
    }
    return answer == label;
  }

  /// "自己输入答案"：序号接着选项走，输入框就在卡片里（不接管底部）。
  Widget _customAnswerRow(
    ThemeData theme,
    AiQuestion q,
    TextEditingController controller,
  ) {
    return Material(
      // 选项行 / 自答行是"嵌在提问卡里的底"，走 fill 角色（浅色深一档、深色亮一档）；
      // 序号徽标反过来取页面色，才不会被同色的 fill 吞掉。
      color: AppSurfaces.fill(theme.colorScheme),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 20,
              height: 20,
              margin: const EdgeInsets.only(top: 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '${q.options.length + 1}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: Key('ask-follow-up-text-${q.questionId}'),
                controller: controller,
                enabled: !_busy,
                minLines: 1,
                maxLines: 3,
                onChanged: (_) => setState(() {
                  // 手打答案与勾选项互斥
                  _single.remove(q.questionId);
                  _multi.remove(q.questionId);
                }),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: '自己输入答案（可选）',
                  hintStyle: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 选项指向的库记录预览卡上那个种类图标。
IconData _askCardKindIcon(String kind) => switch (kind) {
  'character_card' => Icons.person_outline,
  'style_card' => Icons.palette_outlined,
  'regular_preset' => Icons.text_snippet_outlined,
  'workflow' => Icons.account_tree_outlined,
  'gallery_media' => Icons.photo_library_outlined,
  _ => Icons.link,
};

/// 选项 / 历史答案里指向的一条库记录的**只读快照预览**。
///
/// 外观是一张嵌在选项里的小卡片：种类 + 名字 + **完整正文** + 全部示例图。
/// 正文和标题都不设 `maxLines` / 省略号：库里记了什么就显示什么（2026-12-20 用户：
/// “需要展示全文，像这样粗暴地用省略号截断是极其不负责任的”）。
/// 点它打开详情弹窗，**不当作作答**（自己这一层吃掉点击，与 `_AskOptionThumb` 同一套）；
/// 点选项其余地方照旧即答。行变成禁用（已回答 / 回看）时仍可点开看详情。
class _AskCardSnapshotPreview extends StatelessWidget {
  final AiAskCardSnapshot snapshot;

  /// 后端根地址（示例图是相对路径）。
  final String apiBase;

  const _AskCardSnapshotPreview({
    required this.snapshot,
    required this.apiBase,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(8);
    final examples = [
      for (final example in snapshot.examples)
        _exampleFromAsk(example, apiBase),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Material(
        color: AppSurfaces.raised(theme.colorScheme),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: AppPressable(
          key: ValueKey('ask-card-snapshot-${snapshot.kind}-${snapshot.id}'),
          onTap: () =>
              _showAskCardSnapshotDialog(context, snapshot, apiBase: apiBase),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        _askCardKindIcon(snapshot.kind),
                        size: 15,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        '${snapshot.kindLabel} · ${snapshot.title}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.open_in_new,
                      size: 13,
                      color: theme.colorScheme.outline,
                    ),
                  ],
                ),
                if (examples.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  _AiMediaExampleWrap(
                    examples: examples,
                    maxWidth: 160,
                    maxHeight: 64,
                    keyPrefix:
                        'ask-card-example-${snapshot.kind}-${snapshot.id}',
                  ),
                ],
                if (snapshot.preview.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  // 全文照录、不设行数上限也不用省略号。选项区本身只有 240 高，
                  // 这里再限一个可滚动的阅读窗口：长文可以滚着读完，但不会把
                  // 后面几个选项顶到几屏之外。
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 180),
                    child: SingleChildScrollView(
                      primary: false,
                      child: Text(
                        snapshot.preview,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 快照详情弹窗：只读展示提问那一刻记录的内容（卡正文 / 预设 / 工作流结构 / 产物信息）。
///
/// 正文按 `sections` 完整显示（后端不再截断；前端也不设行数上限）；示例图按真实
/// 宽高比展示，不压进 1:1 方块。`preview` 只在没有分段时兜底 —— 它和正文同源，
/// 有分段时再画一遍既重复又容易让人误以为那是"被截断的全文"。
Future<void> _showAskCardSnapshotDialog(
  BuildContext context,
  AiAskCardSnapshot snapshot, {
  String apiBase = '',
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final examples = [
        for (final example in snapshot.examples)
          _exampleFromAsk(example, apiBase),
      ];
      return AlertDialog(
        title: Text('${snapshot.kindLabel} · ${snapshot.title}'),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 560,
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
          ),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (examples.isNotEmpty) ...[
                  _AiMediaExampleWrap(
                    examples: examples,
                    maxWidth: 500,
                    maxHeight: 320,
                    large: true,
                    openPreviewOnTap: true,
                    keyPrefix:
                        'ask-card-detail-example-${snapshot.kind}-${snapshot.id}',
                  ),
                  const SizedBox(height: 12),
                ],
                if (snapshot.sections.isEmpty && snapshot.preview.isNotEmpty) ...[
                  SelectableText(
                    snapshot.preview,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                  ),
                  const SizedBox(height: 12),
                ],
                for (final section in snapshot.sections) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (section.label.isNotEmpty) ...[
                          Text(
                            section.label,
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 3),
                        ],
                        SelectableText(
                          section.value,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 13,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (snapshot.sections.isEmpty && snapshot.preview.isEmpty)
                  Text(
                    '这条记录没有可展示的正文。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

/// 提问卡 / 提问输入区里的一行选项。
///
/// 抽出来是为了两处（气泡里的卡片、底部被接管的输入区）**长得一样**：
/// 序号徽标 + 标签，点一下即答；最后一行固定是"自己输入答案"。
class _AskOptionRow extends StatelessWidget {
  final int index;
  final String label;
  final String? hint;

  /// 选项示意图（示例款式 / 从设定图裁的局部）；没有就是纯文字。
  ///
  /// 传的是**后端给的原样地址**（可能是 `/api/ai/attachments/…` 这样的相对路径），
  /// 补 baseUrl 是 [_AskOptionThumb] 的事：这样失败时回调的地址与卡里存的地址
  /// 是同一个字符串，可以直接拿来比对"这一项已经确认取不到了"。
  final String? imageUrl;

  /// 这一项指向的库记录只读快照；没有就是普通选项。
  final AiAskCardSnapshot? card;
  final bool selected;
  final bool enabled;
  final Widget? trailing;
  final VoidCallback onTap;

  /// 这张提问卡用来补齐相对地址的后端根地址。
  final String apiBase;

  /// 选项图取不到时，由提问卡自己记下这个地址。
  ///
  /// 不记的话每次重建（滚动、切页、父层刷新）都会重新拉一遍、再灰一下 ——
  /// 外链挂了就是永远灰着的破图。记在卡上，这一轮里只灰一次。
  final void Function(String url)? onImageFailed;

  const _AskOptionRow({
    super.key,
    required this.index,
    required this.label,
    this.hint,
    this.imageUrl,
    this.card,
    this.selected = false,
    this.enabled = true,
    this.trailing,
    this.apiBase = '',
    this.onImageFailed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = selected
        ? theme.colorScheme.primary
        : theme.colorScheme.outline;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Material(
        // 底色必须由 Material 给（用 Container 的 decoration 会盖掉水波纹，
        // Flutter 会直接抛断言，见 AGENTS.md 第 6 节）
        color: selected
            ? color.withValues(alpha: 0.10)
            : AppSurfaces.fill(theme.colorScheme),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: selected ? color.withValues(alpha: 0.6) : theme.dividerColor,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: AppPressable(
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 10, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 20,
                  height: 20,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${index + 1}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 图片位于**选项文字前面**。
                      if (imageUrl != null) ...[
                        _AskOptionThumb(
                          key: Key('ask-option-image-$index'),
                          url: imageUrl!,
                          apiBase: apiBase,
                          onFailed: onImageFailed,
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label, style: theme.textTheme.bodyMedium),
                            if (hint != null)
                              Text(
                                hint!,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.outline,
                                ),
                              ),
                            if (card != null)
                              _AskCardSnapshotPreview(
                                snapshot: card!,
                                apiBase: apiBase,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailing != null) ...[const SizedBox(width: 6), trailing!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 提问卡的**题干 + 配图**：问题在左（占大部宽度）、部位截图在右。
///
/// 图铺满整行时上下出现黑边，鼠标停留时「点击放大」会遮挡内容；
/// 改为"左侧问题、右侧截图"后，图只占一条窄栏，问题可完整阅读。
/// 窄窗口（< 560）放不下两栏，退回上下排。
class _AskQuestionHead extends StatelessWidget {
  final String question;

  /// 已补好 baseUrl 的图片地址；null = 这一题没有配图。
  final String? imageUrl;

  /// 矮窗口里再收一档（配图 110 高）。
  final bool compact;

  /// 配图那一块的 key（用例要能精确找到"当前题的图"）。
  final Key? imageKey;

  const _AskQuestionHead({
    required this.question,
    required this.imageUrl,
    this.compact = false,
    this.imageKey,
  });

  @override
  Widget build(BuildContext context) {
    final text = _CollapsibleQuestionText(
      key: ValueKey(question),
      text: question,
    );
    final imageUrl = this.imageUrl;
    if (imageUrl == null) return text;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 560) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              text,
              const SizedBox(height: 5),
              _AskQuestionImage(
                key: imageKey,
                url: imageUrl,
                height: compact ? 120 : 160,
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: text),
            const SizedBox(width: 14),
            _AskQuestionImage(
              key: imageKey,
              url: imageUrl,
              width: compact ? 150 : 220,
              height: compact ? 110 : 150,
            ),
          ],
        );
      },
    );
  }
}

/// 长问题默认收起成 3 行，点「展开全文」再看（2026-12-21）。
///
/// 后端已经把新提问的正文限制在 500 字以内并拒绝退化重复；这里防的是旧数据 /
/// 其他客户端写进来的超长问题（真库里出现过 1996 字的退化问题，整段铺满屏幕）。
class _CollapsibleQuestionText extends StatefulWidget {
  final String text;

  const _CollapsibleQuestionText({super.key, required this.text});

  /// 超过这个字数才提供折叠；普通问题一个按钮都不多画。
  static const int foldThreshold = 180;

  @override
  State<_CollapsibleQuestionText> createState() =>
      _CollapsibleQuestionTextState();
}

class _CollapsibleQuestionTextState extends State<_CollapsibleQuestionText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium;
    if (widget.text.length <= _CollapsibleQuestionText.foldThreshold) {
      return Text(widget.text, style: style);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.text,
          style: style,
          maxLines: _expanded ? null : 3,
          overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
        ),
        TextButton(
          key: const Key('ask-question-toggle'),
          onPressed: () => setState(() => _expanded = !_expanded),
          style: TextButton.styleFrom(
            minimumSize: Size.zero,
            padding: const EdgeInsets.symmetric(vertical: 2),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
          ),
          child: Text(_expanded ? '收起' : '展开全文'),
        ),
      ],
    );
  }
}

/// 提问卡里的**题目配图**：AI 从设定图上裁下来的那一块。
///
/// 点一下走应用内大图（与聊天里的附件同一条路）。**刻意不加 Tooltip**：
/// 鼠标停在图上时「点击放大」会遮挡细节；
/// 只在右下角放一个很小的放大镜图标。
class _AskQuestionImage extends StatelessWidget {
  final String url;

  /// 展示宽度 / 高度。宽度 `double.infinity` = 占满一行（窄屏上下排时用）。
  final double width;
  final double height;

  const _AskQuestionImage({
    super.key,
    required this.url,
    this.width = double.infinity,
    this.height = 180,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      // 题图占位底：与输入框、分组块同一档（fill），不再写 `Highest`
      color: AppSurfaces.fill(theme.colorScheme),
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: AppPressable(
        foreground: true,
        borderRadius: BorderRadius.circular(8),
        onTap: () => showImagePreview(
          context,
          url: url,
          headers: attachmentPreviewHeaders(),
        ),
        child: SizedBox(
          width: width,
          height: height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.network(
                url,
                // 手机读的是桌面上的附件：闸门开着时没有令牌一律 403（同聊天气泡）
                headers: attachmentPreviewHeaders(),
                fit: BoxFit.contain,
                // 裁图是局部放大图：按 960 解码足够看清楚细节，又不至于把原图整张拉进内存
                cacheWidth: 960,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => Center(
                  child: Icon(
                    Icons.broken_image_outlined,
                    size: 22,
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
              Positioned(
                right: 5,
                bottom: 5,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: const Icon(
                      Icons.zoom_in,
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选项前面的小示意图（示例款式 / 局部裁图）。
///
/// 只有 56 见方，脸和款式细节都看不清，所以**点图看大图**（与题目配图同一条路）。
/// 这一层自己吃掉点击：选项行那层收不到，**看大图不会被当成作答**。
/// 右下角那个小放大镜就是"图能点"的唯一提示 —— 不加 Tooltip，悬浮提示会盖住图。
///
/// **图取不到就退回纯文字**（用户 2026-12-05 现场：AI 给选项贴了一张图床外链，
/// 那个图床回 403，界面上只剩一个灰方块 + 放大镜 —— 用户不知道这一项是什么，
/// 还会以为附件坏了）。取不到时这一项只剩文字与序号，和"没有图"的选项长得一样。
class _AskOptionThumb extends StatefulWidget {
  final String url;

  /// 后端根地址：相对地址（附件）先补成绝对地址再请求。
  final String apiBase;

  /// 取图失败时通知提问卡（它记下来，重建时就不再画这一行了）。
  final void Function(String url)? onFailed;

  const _AskOptionThumb({
    super.key,
    required this.url,
    this.apiBase = '',
    this.onFailed,
  });

  @override
  State<_AskOptionThumb> createState() => _AskOptionThumbState();
}

class _AskOptionThumbState extends State<_AskOptionThumb> {
  /// 这张图已经确认取不到：本行不再画它（等同没有图）。
  bool _failed = false;

  String get _url => absoluteBackendUrl(widget.apiBase, widget.url);

  @override
  void didUpdateWidget(covariant _AskOptionThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.apiBase != widget.apiBase) {
      _failed = false;
    }
  }

  void _markFailed() {
    if (_failed) return;
    // 父层重建本行会直接去掉这张图；自己也要收起 —— 父层记下的是"这个地址"，
    // 而同一张卡里别的题可能贴的是同一个地址，各自收起才不会留下一个空位。
    setState(() => _failed = true);
    widget.onFailed?.call(widget.url);
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Material(
      // 与题目配图同一档底色：加载中是 fill，不闪白
      color: AppSurfaces.fill(theme.colorScheme),
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: AppPressable(
        foreground: true,
        borderRadius: BorderRadius.circular(6),
        onTap: () => showImagePreview(
          context,
          url: _url,
          headers: attachmentPreviewHeaders(),
        ),
        child: SizedBox(
          width: 56,
          height: 56,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.network(
                _url,
                // 与题目配图同一条纪律：手机从局域网取桌面附件要带配对令牌
                headers: attachmentPreviewHeaders(),
                fit: BoxFit.cover,
                cacheWidth: 168,
                filterQuality: FilterQuality.low,
                errorBuilder: (_, _, _) {
                  // 加载失败要通知父层，不能在这一帧里直接 setState；
                  // 记到下一帧，界面这次先留空，重建后整行退回纯文字。
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _markFailed();
                  });
                  return const SizedBox.shrink();
                },
              ),
              Positioned(
                right: 2,
                bottom: 2,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Icon(
                      Icons.zoom_in,
                      size: 10,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
//  提问输入区（AI 提问时**接管**聊天下部的输入模块）
// ---------------------------------------------------------------------------

/// AI 提问期间**替换掉普通输入框**的那一块。
///
/// 参考 DeepSeek Harness 的做法（`dsh-client-ui-user-questions` 的 composer takeover）：
/// 提问时编辑器整块变成答题卡 —— 选项点一下就答，要自己写的写在最后那一行，
/// 底下给"跳过 / 停止"。它是**唯一的**作答入口，所以不会出现
/// "气泡里一个输入框、底下又一个输入框，不知道往哪儿写"。
///
/// 多问形态：一次 `ask_user_question` 可以问**最多 5 题**，
/// 界面是**一张卡分页**：
///  · 顶上一行写「第 N/M 题」；
///  · 底行是「上一题 / 跳过本题 / 下一题」，**最后一页**那个按钮变成「提交」；
///  · `multiSelect` 的题画复选框（选项上限 5），每题都保留"自己输入"；
///  · **答案可以为空**：整卡提交时未作答的题按"跳过"发送（= 告知模型"未回答"，
///    而非"未提问"）。需逐题答完后才收起卡片 —— 只答一题会使模型继续等待其余问题。
///
/// 与气泡里那张提问卡的分工：
///  · 卡片 = 记录（问过什么、答了什么，跟着这条回复走）；
///  · 这里 = 作答（现在就要做的决定，问完自动让位给普通输入框）。
class _AskComposer extends StatefulWidget {
  final AiWorkspaceStore store;

  /// 整张卡：同一组（同 `groupId`）的**所有**题，按题号排。至少一条。
  final List<AiQuestion> questions;

  /// 答完之后把这句当普通消息发出去（可选题外补充）；返回是否真的发出去了。
  final Future<void> Function(String text) onSubmit;

  const _AskComposer({
    required this.store,
    required this.questions,
    required this.onSubmit,
  });

  @override
  State<_AskComposer> createState() => _AskComposerState();
}

class _AskComposerState extends State<_AskComposer> {
  /// 每一题一个文本框（翻页来回切也不丢已打的字）。
  final Map<String, TextEditingController> _texts = {};

  /// 单选题选了第几个（按 questionId）。
  final Map<String, int> _single = {};

  /// 多选题勾了哪几个（按 questionId）。
  final Map<String, Set<int>> _multi = {};

  /// 当前第几页（0 基）。
  int _page = 0;
  bool _busy = false;

  /// **本地**这一轮已经处理过的题（跳过 / 提交过的）。
  ///
  /// 父层拿新状态重建本组件要到下一帧；`_skipCurrent` 里立刻问 `widget.questions`
  /// 会读到**还没更新**的那份（刚跳过的那题还写着"没答"），于是"下一道没作答的题"
  /// 又算回它自己 —— 实测就是这个：跳完停在原页不动。所以自己记一份。
  final Set<String> _done = {};

  /// 取不到的选项图地址：本卡里不再画它们（等同没有图）。
  final Set<String> _deadOptionImages = {};

  @override
  void dispose() {
    for (final c in _texts.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _controllerOf(AiQuestion q) =>
      _texts.putIfAbsent(q.questionId, TextEditingController.new);

  /// 当前页（自动夹在当前题数里：跳过的题会让整卡变短，`_page` 可能越界）。
  int get _pageIndex => _page.clamp(0, widget.questions.length - 1);

  bool get _isLast => _pageIndex >= widget.questions.length - 1;

  /// 多选题的答案拼成一段文字发回去。
  ///
  /// 后端那条回答接口只收**一个** `optionIndex`（多选的 `optionIndexes` 还没开在 HTTP 上），
  /// 而模型收到的是回答文字 —— 因此多选拼接为「A、B」发送，
  /// 不为了一个结构化字段去改已经跑通的后端合同。
  String _joinedOptions(AiQuestion q, Set<int> picked) {
    final idx = picked.toList()..sort();
    return idx
        .where((i) => i >= 0 && i < q.options.length)
        .map((i) => q.options[i])
        .join('、');
  }

  /// 单问时点选项**当场作答**（保持 2026-09-21 定下的手感，也是老用例钉住的）。
  Future<void> _answerNow(
    AiQuestion q, {
    int? optionIndex,
    String? text,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    final r = await widget.store.answerQuestion(
      q.questionId,
      optionIndex: optionIndex,
      text: text,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(r.message)));
      return;
    }
    widget.store.pendingQuestionFocus.unfocus();
  }

  /// 跳过**当前这一题**（后端按"未回答"放行，模型基于已有信息继续）。
  Future<void> _skipCurrent() async {
    if (_busy) return;
    final q = widget.questions[_pageIndex];
    setState(() => _busy = true);
    final r = await widget.store.skipQuestion(q.questionId);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!r.ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(r.message)));
      return;
    }
    // 跳到下一道**还没作答**的题；没有了就停在原地（整卡答完时这块会被收起）
    _done.add(q.questionId);
    final next = widget.questions.indexWhere(
      (x) => !x.answered && !_done.contains(x.questionId),
    );
    if (next >= 0) setState(() => _page = next);
  }

  /// 翻页。
  void _go(int delta) {
    final next = (_pageIndex + delta).clamp(0, widget.questions.length - 1);
    if (next != _pageIndex) setState(() => _page = next);
  }

  /// 提交整张卡：逐题把答案发回去；**没作答的题按"跳过"发**（答案可以为空）。
  ///
  /// 顺序发（不并发）：后端那几题的等待是同一组，逐条发才有"已答 / 已跳过"的确定顺序，
  /// 出了错也知道停在哪一题。
  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    final store = widget.store;
    String? failed;
    for (final q in widget.questions) {
      if (q.answered) continue; // 之前已经跳过 / 答过的题不再发一遍
      final text = (_texts[q.questionId]?.text ?? '').trim();
      final picked = _multi[q.questionId] ?? const <int>{};
      final single = _single[q.questionId];
      final bool ok;
      if (text.isNotEmpty) {
        ok = (await store.answerQuestion(q.questionId, text: text)).ok;
      } else if (q.multiSelect && picked.isNotEmpty) {
        ok = (await store.answerQuestion(
          q.questionId,
          text: _joinedOptions(q, picked),
        )).ok;
      } else if (single != null) {
        ok = (await store.answerQuestion(q.questionId, optionIndex: single)).ok;
      } else {
        // 该题未选择：按"跳过"发送 —— 模型会说明缺失信息，不显示为已回答
        ok = (await store.skipQuestion(q.questionId)).ok;
      }
      if (!ok) {
        failed ??= '有一条回答没有被采纳（超时或本次回答已停止）。';
      } else {
        _done.add(q.questionId);
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (failed != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(failed)));
      return;
    }
    store.pendingQuestionFocus.unfocus();
  }

  /// Enter：**最后一页**提交整卡，中间页翻到下一题；Shift+Enter 换行。
  ///
  /// 必须拦在**文本字段外面**：多行 `TextField` 自己没有"Enter 提交"这个动作
  /// （`onSubmitted` 在 `maxLines > 1` 时不触发），而答题框的常见操作
  /// 是"输入后按回车发送"（DSH 的提问框同样如此）。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (shift) return KeyEventResult.ignored; // Shift+Enter：交给文本框换行
    if (_isLast) {
      unawaited(_submit());
    } else {
      _go(1);
    }
    return KeyEventResult.handled;
  }

  void _pickComposerOption(AiQuestion q, int index, bool paged) {
    // 单问单选的老手感：点一下即答，不再要求按提交。
    if (!paged && !q.multiSelect) {
      unawaited(_answerNow(q, optionIndex: index));
      return;
    }
    setState(() {
      if (q.multiSelect) {
        final set = _multi.putIfAbsent(q.questionId, () => <int>{});
        set.contains(index) ? set.remove(index) : set.add(index);
        _controllerOf(q).clear();
      } else {
        _single[q.questionId] = index;
        _controllerOf(q).clear();
      }
    });
  }

  void _onComposerTextChanged() {
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final qs = widget.questions;
    final page = _pageIndex;
    final q = qs[page];
    final total = qs.length;
    final paged = total > 1;
    final view = View.of(context);
    final keyboardInset = view.devicePixelRatio > 0
        ? view.viewInsets.bottom / view.devicePixelRatio
        : 0.0;
    final compact = MediaQuery.sizeOf(context).height - keyboardInset < 700;
    final picked = (_multi[q.questionId] ?? const <int>{}).toList()..sort();
    final single = _single[q.questionId];
    final controller = _controllerOf(q);
    final hasText = controller.text.trim().isNotEmpty;
    final canSubmit = paged
        ? true
        : (hasText || (q.multiSelect && picked.isNotEmpty));
    final focus = store.pendingQuestionFocus;
    final imageUrl = q.imageUrl == null
        ? ''
        : absoluteBackendUrl(store.baseUrl, q.imageUrl!);
    return _askComposerA2uiBody(
      store: store,
      questions: qs,
      pageIndex: page,
      busy: _busy,
      focus: focus,
      controller: controller,
      deadOptionImages: _deadOptionImages,
      data: {
        'notice': store.notice ?? '',
        'error': store.error ?? '',
        'page': page,
        'total': total,
        'paged': paged,
        'header': q.header?.isNotEmpty == true
            ? q.header!
            : 'AI 想确认一件事',
        'question': q.question,
        'imageUrl': imageUrl,
        'compact': compact,
        'answered': q.answered,
        'answer': q.answer ?? '',
        'multiSelect': q.multiSelect,
        'picked': picked,
        'single': single ?? -1,
        'busy': _busy,
        'isLast': _isLast,
        'sending': store.sending,
        'canSubmit': canSubmit,
        'text': controller.text,
        'signature': [
          for (final item in qs)
            '${item.questionId}|${item.answered}|${item.answer ?? ''}|'
                '${item.optionIndex}|${item.optionIndexes.join(',')}',
        ].join(';'),
      },
      onClearNotice: store.clearNotice,
      onClearError: store.clearError,
      onPrevPage: () => _go(-1),
      onSkipCurrent: () => unawaited(_skipCurrent()),
      onNextOrSubmit: () {
        if (_busy || !canSubmit) return;
        if (_isLast) {
          unawaited(_submit());
        } else {
          _go(1);
        }
      },
      onStop: () => store.stop(),
      onPickOption: (index) => _pickComposerOption(q, index, paged),
      onTextChanged: (_) => _onComposerTextChanged(),
      onImageFailed: (url) => setState(() => _deadOptionImages.add(url)),
      onKeyEvent: _onKey,
      fallback: _buildNative(context),
    );
  }

  Widget _buildNative(BuildContext context) {
    final theme = Theme.of(context);
    final store = widget.store;
    final qs = widget.questions;
    final page = _pageIndex;
    final q = qs[page];
    final total = qs.length;
    final paged = total > 1;
    // 矮窗口（< 700）里把配图与选项区一起收一收：180 的图 + 240 的选项 +
    // 输入行 + 底行会把 500 高的窗口撑破（Flutter 会直接画黄黑条纹）。
    // ⚠ 必须把虚拟键盘占掉的高度也扣掉：`MediaQuery.sizeOf` 是整窗高度，
    //   键盘弹起后 body 只剩一半，只看 size 会让"矮窗口"那一档永远不触发
    //   （2026-11-16 真机：手机上弹键盘后提问卡底行显示不全）。
    final view = View.of(context);
    final keyboardInset = view.devicePixelRatio > 0
        ? view.viewInsets.bottom / view.devicePixelRatio
        : 0.0;
    final compact = MediaQuery.sizeOf(context).height - keyboardInset < 700;
    final answered = q.answered;
    final picked = _multi[q.questionId] ?? const <int>{};
    final single = _single[q.questionId];
    final controller = _controllerOf(q);
    final hasText = controller.text.trim().isNotEmpty;
    // 最后一页那个按钮：多题卡**随时可交**（没作答的题按跳过发，答案可以为空）；
    // 单题卡保持老手感 —— 得先打点字 / 勾一个才让它变亮。
    final canSubmit = paged
        ? true
        : (hasText || (q.multiSelect && picked.isNotEmpty));
    // "自己输入答案"那一行本身就是个输入框：点它 = 把焦点给它。
    final focus = store.pendingQuestionFocus;

    return Container(
      // 提问接管时的输入区底盘：与普通输入区同一条规则（fill 角色），
      // 不再写死 `surfaceContainer`。
      color: AppSurfaces.fill(theme.colorScheme),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      // 整块放不下时**向上滚**（与普通输入区同一条纪律）：键盘弹起后提问卡
      // 里"题目 + 选项 + 自己输入答案 + 底行"会超过上限，不滚的话最后一行
      // （跳过本题 / 提交）就被挤出可视区 —— 用户看到的是"下方控件区显示不完全"。
      // `reverse` = 停在底部，所以底行永远先看得见；往上看才是题目与选项。
      child: SingleChildScrollView(
        reverse: true,
        child: Column(
          // 与普通输入区同一条：写在页面那层 `ConstrainedBox` 里的上限（页面高度的 85%）
          // 只是**上限**。写成 max 会把它当成实际高度，提问一出现输入区就吃掉大半屏，
          // 消息区只剩一条缝，底行下面拖着一大片空白。
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (store.notice != null)
              _Banner(
                text: store.notice!,
                icon: Icons.info_outline,
                onClose: store.clearNotice,
              ),
            if (store.error != null)
              _Banner(
                text: store.error!,
                icon: Icons.error_outline,
                onClose: store.clearError,
              ),
            // 卡片高度**由内容决定**（不给它设上限）：里面的选项区自己有 240 上限、
            // 内部滚动，"自己输入答案"那行始终排在它下面、永远看得见。
            // 试过给整张卡设"可用高度的 60%"再让选项区 Flexible —— 矮窗口下那张卡会缩到
            // 只剩一行（Flexible 在紧高度里先被压扁），反而把作答入口挤没了，所以退回这个。
            Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: theme.colorScheme.tertiary.withValues(alpha: 0.55),
                ),
                color: theme.colorScheme.surface,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.help_outline,
                        size: 15,
                        color: theme.colorScheme.tertiary,
                      ),
                      const SizedBox(width: 6),
                      // 与上面的折叠头一样：标题独占整行剩余宽度，不再与 `Spacer` 平分。
                      Expanded(
                        child: Text(
                          q.header?.isNotEmpty == true
                              ? q.header!
                              : 'AI 想确认一件事',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.tertiary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      // 多题卡需显示"还有几题"（参照 DSH 的「第 N/M 题」）
                      Text(
                        paged ? '第 ${page + 1}/$total 题' : '等你回答',
                        key: const Key('ask-page-indicator'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.tertiary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  _AskQuestionHead(
                    question: q.question,
                    imageUrl: q.imageUrl == null
                        ? null
                        : absoluteBackendUrl(store.baseUrl, q.imageUrl!),
                    compact: compact,
                    imageKey: const Key('ask-composer-question-image'),
                  ),
                  if (q.multiSelect)
                    Text(
                      '可多选${q.options.isEmpty ? '' : '（选完按「${paged ? (_isLast ? '提交' : '下一题') : '提交'}」）'}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  if (answered)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            (q.answer ?? '').isEmpty
                                ? '（这一题已跳过，模型会当作"用户没有回答"）'
                                : '已作答，${q.answer}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          if (q.optionIndex != null &&
                              q.cardAt(q.optionIndex!) != null)
                            _AskCardSnapshotPreview(
                              snapshot: q.cardAt(q.optionIndex!)!,
                              apiBase: store.baseUrl,
                            ),
                        ],
                      ),
                    ),
                  // 选项多 / 问题长时**只有选项那段**内部滚动（240 上限），
                  // "自己输入答案"排在它下面、永远看得见
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: compact ? 130 : 240),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (var i = 0; i < q.options.length; i++) ...[
                            const SizedBox(height: 6),
                            _AskOptionRow(
                              // 带 key：气泡里那张提问卡**折叠时不该有**这些行，
                              // 测试用例依靠 key 区分"选项渲染份数"
                              key: Key('ask-composer-option-$i'),
                              index: i,
                              label: q.options[i],
                              card: q.cardAt(i),
                              imageUrl:
                                  _deadOptionImages.contains(q.optionImageAt(i))
                                  ? null
                                  : q.optionImageAt(i),
                              apiBase: store.baseUrl,
                              onImageFailed: (url) =>
                                  setState(() => _deadOptionImages.add(url)),
                              // 多选题画复选框（勾了哪几个），单选画单选高亮
                              selected: q.multiSelect
                                  ? picked.contains(i)
                                  : single == i,
                              enabled: !_busy && !answered,
                              trailing: q.multiSelect
                                  ? Icon(
                                      picked.contains(i)
                                          ? Icons.check_box
                                          : Icons.check_box_outline_blank,
                                      size: 18,
                                      color: picked.contains(i)
                                          ? theme.colorScheme.primary
                                          : theme.colorScheme.outline,
                                    )
                                  : null,
                              onTap: () {
                                // 单问单选的**老手感**：点一下即答，不再要求按提交
                                if (!paged && !q.multiSelect) {
                                  unawaited(_answerNow(q, optionIndex: i));
                                  return;
                                }
                                setState(() {
                                  if (q.multiSelect) {
                                    final set = _multi.putIfAbsent(
                                      q.questionId,
                                      () => <int>{},
                                    );
                                    set.contains(i)
                                        ? set.remove(i)
                                        : set.add(i);
                                    // 多选题：勾了选项就把手打的字清掉（两条路只能走一条）
                                    _controllerOf(q).clear();
                                  } else {
                                    _single[q.questionId] = i;
                                    _controllerOf(q).clear();
                                  }
                                });
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  // --- 最后一行：固定"自己输入答案" ---
                  const SizedBox(height: 6),
                  _customAnswerRow(theme, focus, controller, q, paged),
                ],
              ),
            ),
            const SizedBox(height: 8),
            // 底行：左"跳过本题"（多题卡再加"上一题"），右"下一题 / 提交" + "停止生成"。
            // 两条退路都必须有：跳过让模型带着已有信息继续；停止则直接收掉这一轮。
            Row(
              children: [
                if (paged)
                  TextButton(
                    key: const Key('ask-prev-page'),
                    onPressed: (_busy || page == 0) ? null : () => _go(-1),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 44),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('上一题'),
                  ),
                TextButton(
                  key: const Key('ask-skip-current'),
                  onPressed: _busy ? null : _skipCurrent,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('跳过本题'),
                ),
                const Spacer(),
                // 停止按钮跟着**当前这条会话**走：别的会话正在跑不该在这里给一个停止入口。
                if (store.sending)
                  TextButton.icon(
                    onPressed: () => store.stop(),
                    icon: const Icon(Icons.stop_circle_outlined, size: 16),
                    label: const Text('停止生成'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 44),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                const SizedBox(width: 4),
                // 最后一页为「提交」；中间页为「下一题」。
                // ⚠ key 固定为 `ask-answer-submit`：它在单题卡上仍然就是"提交"那个按钮。
                FilledButton(
                  key: const Key('ask-answer-submit'),
                  onPressed: (_busy || !canSubmit)
                      ? null
                      : () {
                          if (_isLast) {
                            unawaited(_submit());
                          } else {
                            _go(1);
                          }
                        },
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    minimumSize: const Size(0, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(_isLast ? '提交' : '下一题'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 最后一行：序号接着选项往下数，标签固定"自己输入答案"。
  Widget _customAnswerRow(
    ThemeData theme,
    FocusNode focus,
    TextEditingController controller,
    AiQuestion q,
    bool paged,
  ) {
    final outline = theme.colorScheme.outline;
    return Material(
      // 自答行与选项行是同一角色（嵌在提问卡里的底）：fill + 焦点色描边。
      color: AppSurfaces.fill(theme.colorScheme),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: focus.hasFocus
              ? theme.colorScheme.tertiary
              : Colors.transparent,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 20,
              height: 20,
              margin: const EdgeInsets.only(top: 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '${q.options.length + 1}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              // 焦点事件拦在文本框外面（见 [_onKey]：Enter 提交、Shift+Enter 换行）
              child: Focus(
                onKeyEvent: _onKey,
                child: TextField(
                  key: const Key('ask-answer-field'),
                  controller: controller,
                  focusNode: focus,
                  enabled: !_busy && !q.answered,
                  minLines: 1,
                  maxLines: 4,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    // 单题卡与最后一页都是"Enter 提交"；中间页是"Enter 下一题"
                    hintText: _isLast
                        ? '自己输入答案（Enter 提交）'
                        : '自己输入答案（Enter 下一题）',
                    hintStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: outline,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
