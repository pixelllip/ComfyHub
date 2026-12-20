part of 'ai_home_page.dart';

const String _askSurfaceCatalogId =
    'https://comfyhub.local/a2ui/ask-cards/v1.json';

// ---------------------------------------------------------------------------
//  提问卡（气泡里的历史记录卡）
// ---------------------------------------------------------------------------

class _AskCardA2uiScope extends InheritedWidget {
  final List<AiQuestion> questions;
  final String apiBase;
  final Set<String> deadOptionImages;
  final bool expanded;
  final bool busy;
  final VoidCallback onToggle;
  final ValueChanged<int> onPickOption;
  final VoidCallback onSkip;
  final VoidCallback onFocusAnswer;
  final ValueChanged<String> onImageFailed;

  const _AskCardA2uiScope({
    required this.questions,
    required this.apiBase,
    required this.deadOptionImages,
    required this.expanded,
    required this.busy,
    required this.onToggle,
    required this.onPickOption,
    required this.onSkip,
    required this.onFocusAnswer,
    required this.onImageFailed,
    required super.child,
  });

  static _AskCardA2uiScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AskCardA2uiScope>();

  @override
  bool updateShouldNotify(covariant _AskCardA2uiScope oldWidget) =>
      oldWidget.questions != questions ||
      oldWidget.apiBase != apiBase ||
      oldWidget.expanded != expanded ||
      oldWidget.busy != busy ||
      oldWidget.onToggle != onToggle ||
      oldWidget.onPickOption != onPickOption ||
      oldWidget.onSkip != onSkip ||
      oldWidget.onFocusAnswer != onFocusAnswer ||
      oldWidget.onImageFailed != onImageFailed;
}

List<Widget> _askCardRecordWidgets(
  ThemeData theme,
  List<AiQuestion> questions,
  String apiBase, {
  required bool expanded,
  required bool paged,
  required Set<String> deadOptionImages,
  required ValueChanged<String> onImageFailed,
}) {
  final out = <Widget>[];
  for (var i = 0; i < questions.length; i++) {
    if (i > 0) out.add(const SizedBox(height: 6));
    if (paged) {
      out.add(
        Text(
          '第 ${i + 1} 题',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
      );
      out.add(const SizedBox(height: 2));
    }
    final q = questions[i];
    out.add(
      _AskQuestionHead(
        question: q.question,
        imageUrl: expanded && q.imageUrl != null
            ? absoluteBackendUrl(apiBase, q.imageUrl!)
            : null,
        imageKey: Key('ask-question-image-$i'),
      ),
    );
    if (q.answered) {
      out.add(const SizedBox(height: 2));
      out.add(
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
                (q.answer ?? '').isEmpty ? '（已跳过，没有回答）' : q.answer!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ),
          ],
        ),
      );
      final chosen = <int>{
        if (q.optionIndex != null) q.optionIndex!,
        ...q.optionIndexes,
      }.toList()..sort();
      for (final index in chosen) {
        final card = q.cardAt(index);
        if (card == null) continue;
        out.add(
          Padding(
            padding: const EdgeInsets.only(left: 19),
            child: _AskCardSnapshotPreview(snapshot: card, apiBase: apiBase),
          ),
        );
      }
    }
  }
  return out;
}

final a2ui_flutter.ComponentImplementation _askCardShellComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskCardShell',
      schema: Schema.object(
        properties: {'children': a2ui.CommonSchemas.childList},
        required: ['children'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        return Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: AppSurfaces.nestedBox(
            theme,
            borderRadius: AppShapes.of(context).smallRadius,
          ),
          key: const Key('ai-ask-card'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final child in props.children('children')) buildChild(child),
            ],
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _askCardHeaderComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskCardHeader',
      schema: Schema.object(
        properties: {
          'answered': a2ui.CommonSchemasV1.dynamicBoolean,
          'paged': a2ui.CommonSchemasV1.dynamicBoolean,
          'expanded': a2ui.CommonSchemasV1.dynamicBoolean,
          'title': a2ui.CommonSchemasV1.dynamicString,
          'statusLabel': a2ui.CommonSchemasV1.dynamicString,
        },
        required: ['answered', 'paged', 'expanded', 'title', 'statusLabel'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _AskCardA2uiScope.maybeOf(context);
        final answered = props.boolean('answered') ?? false;
        final expanded = props.boolean('expanded') ?? false;
        final color = answered
            ? theme.colorScheme.primary
            : theme.colorScheme.tertiary;
        return AppPressable(
          onTap: scope?.onToggle,
          borderRadius: BorderRadius.circular(8),
          child: Row(
            children: [
              Icon(
                answered ? Icons.question_answer_outlined : Icons.help_outline,
                size: 15,
                color: color,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  props.string('title') ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(color: color),
                ),
              ),
              const SizedBox(width: 6),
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
                  props.string('statusLabel') ?? '',
                  style: theme.textTheme.labelSmall?.copyWith(color: color),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                size: 16,
                color: theme.colorScheme.outline,
              ),
            ],
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _askCardBodyComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskCardBody',
      schema: Schema.object(
        properties: {
          'showBody': a2ui.CommonSchemasV1.dynamicBoolean,
          'answered': a2ui.CommonSchemasV1.dynamicBoolean,
          'paged': a2ui.CommonSchemasV1.dynamicBoolean,
          'expanded': a2ui.CommonSchemasV1.dynamicBoolean,
          'busy': a2ui.CommonSchemasV1.dynamicBoolean,
        },
        required: ['showBody', 'answered', 'paged', 'expanded', 'busy'],
      ),
      builder: (context, node, props, buildChild) {
        final scope = _AskCardA2uiScope.maybeOf(context);
        if (scope == null || props.boolean('showBody') != true) {
          return const SizedBox.shrink();
        }
        final theme = Theme.of(context);
        final questions = scope.questions;
        if (questions.isEmpty) return const SizedBox.shrink();
        final q = questions.first;
        final answered = props.boolean('answered') ?? false;
        final paged = props.boolean('paged') ?? false;
        final expanded = props.boolean('expanded') ?? false;
        final busy = props.boolean('busy') ?? false;
        final children = <Widget>[
          const SizedBox(height: 6),
          ..._askCardRecordWidgets(
            theme,
            questions,
            scope.apiBase,
            expanded: expanded,
            paged: paged,
            deadOptionImages: scope.deadOptionImages,
            onImageFailed: scope.onImageFailed,
          ),
        ];
        if (expanded && paged && !answered) {
          children.addAll([
            const SizedBox(height: 6),
            Text(
              '在下面的答题卡里按「第 N/M 题」逐题作答，也可以逐题跳过。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ]);
        } else if (expanded) {
          for (var i = 0; i < q.options.length; i++) {
            children.addAll([
              const SizedBox(height: 6),
              _AskOptionRow(
                index: i,
                label: q.options[i],
                card: q.cardAt(i),
                imageUrl: scope.deadOptionImages.contains(q.optionImageAt(i))
                    ? null
                    : q.optionImageAt(i),
                selected: q.optionIndex == i,
                enabled: !busy && !answered,
                apiBase: scope.apiBase,
                onImageFailed: scope.onImageFailed,
                onTap: () => scope.onPickOption(i),
              ),
            ]);
          }
          children.addAll([
            const SizedBox(height: 6),
            _AskOptionRow(
              index: q.options.length,
              label: '自己输入答案',
              hint: answered ? '已经在下方输入框里回答过了' : '在下方输入框里写下你的答案',
              selected: false,
              enabled: !busy && !answered,
              trailing: Icon(
                Icons.keyboard_alt_outlined,
                size: 15,
                color: theme.colorScheme.outline,
              ),
              onTap: scope.onFocusAnswer,
            ),
            if (!answered) ...[
              const SizedBox(height: 2),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: busy ? null : scope.onSkip,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('跳过这个问题'),
                ),
              ),
            ],
          ]);
        }
        return SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children,
          ),
        );
      },
    );

final a2ui_flutter.CatalogImplementation _askSurfaceCatalog =
    a2ui_flutter.CatalogImplementation(
      id: _askSurfaceCatalogId,
      protocolVersion: a2ui.A2uiProtocolVersion.v1_0,
      title: 'ComfyHub ask cards',
      description: 'Question and follow-up cards rendered by the Flutter host.',
      definitions: BasicComponents.api.definitions,
      components: [
        _askCardShellComponent,
        _askCardHeaderComponent,
        _askCardBodyComponent,
        _askFollowUpShellComponent,
        _askFollowUpHeaderComponent,
        _askFollowUpBodyComponent,
        _askFollowUpRecordComponent,
        _askComposerSurfaceComponent,
        _askComposerCardComponent,
        _askComposerFooterComponent,
      ],
    );

final List<Map<String, Object?>> _askCardSurfaceComponents = [
  {
    'id': 'root',
    'component': 'AskCardShell',
    'children': ['header', 'body'],
  },
  {
    'id': 'header',
    'component': 'AskCardHeader',
    'answered': {'@path': '/answered'},
    'paged': {'@path': '/paged'},
    'expanded': {'@path': '/expanded'},
    'title': {'@path': '/title'},
    'statusLabel': {'@path': '/statusLabel'},
  },
  {
    'id': 'body',
    'component': 'AskCardBody',
    'showBody': {'@path': '/showBody'},
    'answered': {'@path': '/answered'},
    'paged': {'@path': '/paged'},
    'expanded': {'@path': '/expanded'},
    'busy': {'@path': '/busy'},
  },
];

Map<String, Object?> _askCardSurfaceData({
  required List<AiQuestion> questions,
  required bool expanded,
  required bool busy,
}) {
  final answered = questions.every((q) => q.answered);
  final paged = questions.length > 1;
  final first = questions.first;
  return {
    'answered': answered,
    'paged': paged,
    'expanded': expanded,
    'busy': busy,
    'showBody': !answered || expanded,
    'title': first.header?.isNotEmpty == true
        ? first.header!
        : (paged ? 'AI 想问 ${questions.length} 件事' : 'AI 想确认一件事'),
    'statusLabel': answered ? '已回答' : '等你回答 ↓',
    'signature': [
      for (final q in questions)
        '${q.questionId}|${q.answered}|${q.answer ?? ''}|'
            '${q.optionIndex}|${q.optionIndexes.join(',')}',
    ].join(';'),
  };
}

Widget _askCardA2uiBody({
  required List<AiQuestion> questions,
  required String apiBase,
  required Set<String> deadOptionImages,
  required bool expanded,
  required bool busy,
  required VoidCallback onToggle,
  required ValueChanged<int> onPickOption,
  required VoidCallback onSkip,
  required VoidCallback onFocusAnswer,
  required ValueChanged<String> onImageFailed,
  required Widget fallback,
}) {
  return _AskCardA2uiScope(
    questions: questions,
    apiBase: apiBase,
    deadOptionImages: deadOptionImages,
    expanded: expanded,
    busy: busy,
    onToggle: onToggle,
    onPickOption: onPickOption,
    onSkip: onSkip,
    onFocusAnswer: onFocusAnswer,
    onImageFailed: onImageFailed,
    child: _A2uiHost(
      surfaceId: 'ask-card',
      catalog: _askSurfaceCatalog,
      components: _askCardSurfaceComponents,
      data: _askCardSurfaceData(
        questions: questions,
        expanded: expanded,
        busy: busy,
      ),
      fallback: fallback,
      debugLabel: 'ask-a2ui:card',
      surfaceKey: const Key('ai-ask-card-a2ui-surface'),
    ),
  );
}

// ---------------------------------------------------------------------------
//  结尾提问卡（`ask_follow_up`，非阻塞）
// ---------------------------------------------------------------------------

class _AskFollowUpA2uiScope extends InheritedWidget {
  final List<AiQuestion> questions;
  final String apiBase;
  final int pageIndex;
  final bool busy;
  final bool enabled;
  final TextEditingController? answerController;
  final TextEditingController supplement;
  final Set<String> deadOptionImages;
  final VoidCallback onToggleCollapse;
  final VoidCallback onPrevPage;
  final VoidCallback onSkipPage;
  final VoidCallback onNextOrSubmit;
  final ValueChanged<int> onPickOption;
  final ValueChanged<String> onTextChanged;
  final ValueChanged<String> onImageFailed;

  const _AskFollowUpA2uiScope({
    required this.questions,
    required this.apiBase,
    required this.pageIndex,
    required this.busy,
    required this.enabled,
    required this.answerController,
    required this.supplement,
    required this.deadOptionImages,
    required this.onToggleCollapse,
    required this.onPrevPage,
    required this.onSkipPage,
    required this.onNextOrSubmit,
    required this.onPickOption,
    required this.onTextChanged,
    required this.onImageFailed,
    required super.child,
  });

  static _AskFollowUpA2uiScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AskFollowUpA2uiScope>();

  @override
  bool updateShouldNotify(covariant _AskFollowUpA2uiScope oldWidget) =>
      oldWidget.questions != questions ||
      oldWidget.apiBase != apiBase ||
      oldWidget.pageIndex != pageIndex ||
      oldWidget.busy != busy ||
      oldWidget.enabled != enabled ||
      oldWidget.answerController != answerController ||
      oldWidget.supplement != supplement ||
      oldWidget.onToggleCollapse != onToggleCollapse ||
      oldWidget.onPrevPage != onPrevPage ||
      oldWidget.onSkipPage != onSkipPage ||
      oldWidget.onNextOrSubmit != onNextOrSubmit ||
      oldWidget.onPickOption != onPickOption ||
      oldWidget.onTextChanged != onTextChanged ||
      oldWidget.onImageFailed != onImageFailed;
}

final a2ui_flutter.ComponentImplementation _askFollowUpShellComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskFollowUpShell',
      schema: Schema.object(
        properties: {'children': a2ui.CommonSchemas.childList},
        required: ['children'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final color = theme.colorScheme.tertiary;
        return Container(
          margin: const EdgeInsets.only(bottom: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withValues(alpha: 0.55)),
            color: theme.colorScheme.surface,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final child in props.children('children')) buildChild(child),
            ],
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _askFollowUpHeaderComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskFollowUpHeader',
      schema: Schema.object(
        properties: {
          'collapsed': a2ui.CommonSchemasV1.dynamicBoolean,
          'header': a2ui.CommonSchemasV1.dynamicString,
          'statusText': a2ui.CommonSchemasV1.dynamicString,
        },
        required: ['collapsed', 'header', 'statusText'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _AskFollowUpA2uiScope.maybeOf(context);
        final collapsed = props.boolean('collapsed') ?? false;
        final color = theme.colorScheme.tertiary;
        return Tooltip(
          message: collapsed ? '展开提问' : '收起提问',
          child: Material(
            type: MaterialType.transparency,
            child: AppPressable(
              key: const Key('ask-follow-up-toggle'),
              onTap: scope?.onToggleCollapse,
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
                          props.string('header') ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: color,
                          ),
                        ),
                      ),
                      Text(
                        props.string('statusText') ?? '',
                        key: const Key('ask-follow-up-page'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: color,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        collapsed ? Icons.expand_more : Icons.expand_less,
                        size: 18,
                        color: color,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _askFollowUpBodyComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskFollowUpBody',
      schema: Schema.object(
        properties: {
          'collapsed': a2ui.CommonSchemasV1.dynamicBoolean,
          'page': a2ui.CommonSchemasV1.dynamicNumber,
          'total': a2ui.CommonSchemasV1.dynamicNumber,
          'paged': a2ui.CommonSchemasV1.dynamicBoolean,
          'question': a2ui.CommonSchemasV1.dynamicString,
          'imageUrl': a2ui.CommonSchemasV1.dynamicString,
          'compact': a2ui.CommonSchemasV1.dynamicBoolean,
          'answered': a2ui.CommonSchemasV1.dynamicBoolean,
          'answer': a2ui.CommonSchemasV1.dynamicString,
          'multiSelect': a2ui.CommonSchemasV1.dynamicBoolean,
          'picked': a2ui.CommonSchemasV1.dynamicValue,
          'single': a2ui.CommonSchemasV1.dynamicNumber,
          'isLast': a2ui.CommonSchemasV1.dynamicBoolean,
          'busy': a2ui.CommonSchemasV1.dynamicBoolean,
          'enabled': a2ui.CommonSchemasV1.dynamicBoolean,
          'submitText': a2ui.CommonSchemasV1.dynamicString,
        },
        required: [
          'collapsed',
          'page',
          'total',
          'paged',
          'question',
          'answered',
          'multiSelect',
          'picked',
          'single',
          'isLast',
          'busy',
          'enabled',
        ],
      ),
      builder: (context, node, props, buildChild) {
        final scope = _AskFollowUpA2uiScope.maybeOf(context);
        if (scope == null || props.boolean('collapsed') == true) {
          return const SizedBox.shrink();
        }
        final questions = scope.questions;
        final page = (props.number('page') ?? 0).round();
        if (page < 0 || page >= questions.length) {
          return const SizedBox.shrink();
        }
        final theme = Theme.of(context);
        final q = questions[page];
        final paged = props.boolean('paged') ?? false;
        final answered = props.boolean('answered') ?? false;
        final isLast = props.boolean('isLast') ?? false;
        final busy = props.boolean('busy') ?? false;
        final enabled = props.boolean('enabled') ?? false;
        final multi = props.boolean('multiSelect') ?? false;
        final picked = <int>{
          if (props.value('picked') is List)
            for (final item in props.value('picked') as List)
              if (item is num) item.toInt(),
        };
        final single = (props.number('single') ?? -1).round();
        final imageUrl = props.string('imageUrl') ?? '';
        final compact = props.boolean('compact') ?? false;
        final answer = props.string('answer') ?? '';
        final submitText = props.string('submitText') ?? '';
        final controller = scope.answerController;

        final children = <Widget>[
          const SizedBox(height: 6),
          _AskQuestionHead(
            question: props.string('question') ?? '',
            imageUrl: imageUrl.isEmpty ? null : imageUrl,
            compact: compact,
          ),
        ];
        if (answered) {
          final chosenCard = q.optionIndex == null
              ? null
              : q.cardAt(q.optionIndex!);
          children.add(
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    answer.isEmpty
                        ? '（这一题已跳过，模型会当作"用户没有回答"）'
                        : '已作答，$answer',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  if (chosenCard != null)
                    _AskCardSnapshotPreview(
                      snapshot: chosenCard,
                      apiBase: scope.apiBase,
                    ),
                ],
              ),
            ),
          );
        } else {
          children.add(
            ConstrainedBox(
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
                            scope.deadOptionImages.contains(
                              q.optionImageAt(i),
                            )
                            ? null
                            : q.optionImageAt(i),
                        apiBase: scope.apiBase,
                        onImageFailed: scope.onImageFailed,
                        selected: multi ? picked.contains(i) : single == i,
                        enabled: !busy && !answered,
                        trailing: multi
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
                        onTap: () => scope.onPickOption(i),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
          if (controller != null) {
            children.addAll([
              const SizedBox(height: 6),
              _askFollowUpCustomAnswerRow(
                theme: theme,
                q: q,
                controller: controller,
                enabled: !busy,
                onChanged: scope.onTextChanged,
              ),
            ]);
          }
        }
        if (isLast && !answered) {
          children.addAll([
            const SizedBox(height: 8),
            TextField(
              key: const Key('ask-follow-up-supplement'),
              controller: scope.supplement,
              enabled: !busy,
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
          ]);
          if (submitText.trim().isNotEmpty) {
            children.addAll([
              const SizedBox(height: 4),
              Text(
                '提交后会把以上选择发出去，并附上：${submitText.trim()}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ]);
          }
        }
        children.addAll([
          const SizedBox(height: 4),
          Row(
            children: [
              if (paged)
                TextButton(
                  key: const Key('ask-follow-up-prev'),
                  onPressed: busy || page == 0 ? null : scope.onPrevPage,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 36),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('上一题'),
                ),
              TextButton(
                key: const Key('ask-follow-up-skip'),
                onPressed: busy ? null : scope.onSkipPage,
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
                onPressed: busy || !enabled ? null : scope.onNextOrSubmit,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  minimumSize: const Size(0, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(isLast ? '提交' : '下一题'),
              ),
            ],
          ),
        ]);
        return Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      },
    );

bool _askFollowUpWasChosen(AiQuestion q, int index) {
  if (q.optionIndex == index) return true;
  final answer = (q.answer ?? '').trim();
  if (answer.isEmpty) return false;
  final label = q.options[index];
  if (q.multiSelect) {
    return answer.split('、').map((s) => s.trim()).contains(label);
  }
  return answer == label;
}

Widget _askFollowUpCustomAnswerRow({
  required ThemeData theme,
  required AiQuestion q,
  required TextEditingController controller,
  required bool enabled,
  required ValueChanged<String> onChanged,
}) {
  return Material(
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
              enabled: enabled,
              minLines: 1,
              maxLines: 3,
              onChanged: onChanged,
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

final a2ui_flutter.ComponentImplementation _askFollowUpRecordComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskFollowUpRecord',
      schema: Schema.object(
        properties: {
          'open': a2ui.CommonSchemasV1.dynamicBoolean,
          'recordMode': a2ui.CommonSchemasV1.dynamicBoolean,
        },
        required: ['open', 'recordMode'],
      ),
      builder: (context, node, props, buildChild) {
        final scope = _AskFollowUpA2uiScope.maybeOf(context);
        if (scope == null) return const SizedBox.shrink();
        return _askFollowUpRecordView(
          context,
          Theme.of(context),
          questions: scope.questions,
          apiBase: scope.apiBase,
          deadOptionImages: scope.deadOptionImages,
          open: props.boolean('open') ?? false,
          onToggle: scope.onToggleCollapse,
          onImageFailed: scope.onImageFailed,
        );
      },
    );

Widget _askFollowUpRecordView(
  BuildContext context,
  ThemeData theme, {
  required List<AiQuestion> questions,
  required String apiBase,
  required Set<String> deadOptionImages,
  required bool open,
  required VoidCallback onToggle,
  required ValueChanged<String> onImageFailed,
}) {
  final color = theme.colorScheme.primary;
  return Container(
    margin: const EdgeInsets.only(bottom: 6),
    decoration: AppSurfaces.nestedBox(
      theme,
      borderRadius: AppShapes.of(context).smallRadius,
    ),
    key: const Key('ai-ask-follow-up-record'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: open ? '收起选项' : '展开选项',
          child: Material(
            type: MaterialType.transparency,
            child: AppPressable(
              key: const Key('ask-follow-up-record-toggle'),
              onTap: onToggle,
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
                          'AI 问过 ${questions.length} 件事',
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
                        open ? Icons.expand_less : Icons.expand_more,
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
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < questions.length; i++) ...[
                  const SizedBox(height: 8),
                  Text(
                    '第 ${i + 1} 题',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    questions[i].question,
                    style: theme.textTheme.bodyMedium,
                  ),
                  for (
                    var j = 0;
                    j < questions[i].options.length;
                    j++
                  ) ...[
                    const SizedBox(height: 6),
                    IgnorePointer(
                      child: _AskOptionRow(
                        key: Key('ask-follow-up-record-option-$i-$j'),
                        index: j,
                        label: questions[i].options[j],
                        card: questions[i].cardAt(j),
                        imageUrl:
                            deadOptionImages.contains(
                              questions[i].optionImageAt(j),
                            )
                            ? null
                            : questions[i].optionImageAt(j),
                        apiBase: apiBase,
                        onImageFailed: onImageFailed,
                        selected: _askFollowUpWasChosen(
                          questions[i],
                          j,
                        ),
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
                          (questions[i].answer ?? '').isEmpty
                              ? '（已跳过，没有回答）'
                              : questions[i].answer!,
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

Map<String, Object?> _askFollowUpSurfaceData({
  required List<AiQuestion> questions,
  required int pageIndex,
  required bool collapsed,
  required bool recordOpen,
  required bool allAnswered,
  required bool busy,
  required bool enabled,
  required List<int> picked,
  required int single,
  required String text,
  required String? submitText,
  required bool compact,
  required String imageUrl,
  required TextEditingController? answerController,
  required TextEditingController supplement,
}) {
  final q = questions[pageIndex];
  final total = questions.length;
  final paged = total > 1;
  return {
    'recordMode': allAnswered,
    'open': recordOpen,
    'collapsed': collapsed,
    'allAnswered': allAnswered,
    'page': pageIndex,
    'total': total,
    'paged': paged,
    'header': q.header?.isNotEmpty == true
        ? q.header!
        : (paged ? 'AI 想确认 $total 件事' : 'AI 想确认一件事'),
    'statusText': paged ? '第 ${pageIndex + 1}/$total 题' : '选完提交',
    'question': q.question,
    'imageUrl': imageUrl,
    'compact': compact,
    'answered': q.answered,
    'answer': q.answer ?? '',
    'multiSelect': q.multiSelect,
    'picked': picked,
    'single': single,
    'isLast': pageIndex >= total - 1,
    'busy': busy,
    'enabled': enabled,
    'submitText': submitText ?? '',
    'text': text,
    'signature': [
      for (final item in questions)
        '${item.questionId}|${item.answered}|${item.answer ?? ''}|'
            '${item.optionIndex}|${item.optionIndexes.join(',')}',
    ].join(';'),
  };
}

final List<Map<String, Object?>> _askFollowUpEditorComponents = [
  {
    'id': 'root',
    'component': 'AskFollowUpShell',
    'children': ['header', 'body'],
  },
  {
    'id': 'header',
    'component': 'AskFollowUpHeader',
    'collapsed': {'@path': '/collapsed'},
    'header': {'@path': '/header'},
    'statusText': {'@path': '/statusText'},
  },
  {
    'id': 'body',
    'component': 'AskFollowUpBody',
    'collapsed': {'@path': '/collapsed'},
    'page': {'@path': '/page'},
    'total': {'@path': '/total'},
    'paged': {'@path': '/paged'},
    'question': {'@path': '/question'},
    'imageUrl': {'@path': '/imageUrl'},
    'compact': {'@path': '/compact'},
    'answered': {'@path': '/answered'},
    'answer': {'@path': '/answer'},
    'multiSelect': {'@path': '/multiSelect'},
    'picked': {'@path': '/picked'},
    'single': {'@path': '/single'},
    'isLast': {'@path': '/isLast'},
    'busy': {'@path': '/busy'},
    'enabled': {'@path': '/enabled'},
    'submitText': {'@path': '/submitText'},
  },
];

final List<Map<String, Object?>> _askFollowUpRecordComponents = [
  {
    'id': 'root',
    'component': 'AskFollowUpRecord',
    'open': {'@path': '/open'},
    'recordMode': {'@path': '/recordMode'},
  },
];

Widget _askFollowUpA2uiBody({
  required List<AiQuestion> questions,
  required String apiBase,
  required int pageIndex,
  required bool collapsed,
  required bool recordOpen,
  required bool allAnswered,
  required bool busy,
  required bool enabled,
  required List<int> picked,
  required int single,
  required String text,
  required String? submitText,
  required bool compact,
  required String imageUrl,
  required TextEditingController? answerController,
  required TextEditingController supplement,
  required Set<String> deadOptionImages,
  required VoidCallback onToggleCollapse,
  required VoidCallback onToggleRecord,
  required VoidCallback onPrevPage,
  required VoidCallback onSkipPage,
  required VoidCallback onNextOrSubmit,
  required ValueChanged<int> onPickOption,
  required ValueChanged<String> onTextChanged,
  required ValueChanged<String> onImageFailed,
  required Widget fallback,
}) {
  return _AskFollowUpA2uiScope(
    questions: questions,
    apiBase: apiBase,
    pageIndex: pageIndex,
    busy: busy,
    enabled: enabled,
    answerController: answerController,
    supplement: supplement,
    deadOptionImages: deadOptionImages,
    onToggleCollapse: allAnswered ? onToggleRecord : onToggleCollapse,
    onPrevPage: onPrevPage,
    onSkipPage: onSkipPage,
    onNextOrSubmit: onNextOrSubmit,
    onPickOption: onPickOption,
    onTextChanged: onTextChanged,
    onImageFailed: onImageFailed,
    child: _A2uiHost(
      surfaceId: allAnswered ? 'ask-follow-up-record' : 'ask-follow-up',
      catalog: _askSurfaceCatalog,
      components: allAnswered
          ? _askFollowUpRecordComponents
          : _askFollowUpEditorComponents,
      data: _askFollowUpSurfaceData(
        questions: questions,
        pageIndex: pageIndex,
        collapsed: collapsed,
        recordOpen: recordOpen,
        allAnswered: allAnswered,
        busy: busy,
        enabled: enabled,
        picked: picked,
        single: single,
        text: text,
        submitText: submitText,
        compact: compact,
        imageUrl: imageUrl,
        answerController: answerController,
        supplement: supplement,
      ),
      fallback: fallback,
      debugLabel: 'ask-a2ui:follow-up',
      surfaceKey: const Key('ai-ask-follow-up-a2ui-surface'),
    ),
  );
}

// ---------------------------------------------------------------------------
//  阻塞式提问：接管底部输入区的答题卡
// ---------------------------------------------------------------------------

class _AskComposerA2uiScope extends InheritedWidget {
  final AiWorkspaceStore store;
  final List<AiQuestion> questions;
  final int pageIndex;
  final bool busy;
  final FocusNode focus;
  final TextEditingController controller;
  final Set<String> deadOptionImages;
  final VoidCallback onClearNotice;
  final VoidCallback onClearError;
  final VoidCallback onPrevPage;
  final VoidCallback onSkipCurrent;
  final VoidCallback onNextOrSubmit;
  final VoidCallback onStop;
  final ValueChanged<int> onPickOption;
  final ValueChanged<String> onTextChanged;
  final ValueChanged<String> onImageFailed;
  final KeyEventResult Function(FocusNode node, KeyEvent event) onKeyEvent;

  const _AskComposerA2uiScope({
    required this.store,
    required this.questions,
    required this.pageIndex,
    required this.busy,
    required this.focus,
    required this.controller,
    required this.deadOptionImages,
    required this.onClearNotice,
    required this.onClearError,
    required this.onPrevPage,
    required this.onSkipCurrent,
    required this.onNextOrSubmit,
    required this.onStop,
    required this.onPickOption,
    required this.onTextChanged,
    required this.onImageFailed,
    required this.onKeyEvent,
    required super.child,
  });

  static _AskComposerA2uiScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AskComposerA2uiScope>();

  @override
  bool updateShouldNotify(covariant _AskComposerA2uiScope oldWidget) =>
      oldWidget.store != store ||
      oldWidget.questions != questions ||
      oldWidget.pageIndex != pageIndex ||
      oldWidget.busy != busy ||
      oldWidget.focus != focus ||
      oldWidget.controller != controller ||
      oldWidget.deadOptionImages != deadOptionImages ||
      oldWidget.onKeyEvent != onKeyEvent;
}

final a2ui_flutter.ComponentImplementation _askComposerSurfaceComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskComposerSurface',
      schema: Schema.object(
        properties: {
          'notice': a2ui.CommonSchemasV1.dynamicString,
          'error': a2ui.CommonSchemasV1.dynamicString,
          'children': a2ui.CommonSchemas.childList,
        },
        required: ['notice', 'error', 'children'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _AskComposerA2uiScope.maybeOf(context);
        final notice = props.string('notice') ?? '';
        final error = props.string('error') ?? '';
        final children = [
          for (final child in props.children('children')) buildChild(child),
        ];
        return Container(
          color: AppSurfaces.fill(theme.colorScheme),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: SingleChildScrollView(
            reverse: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (notice.isNotEmpty)
                  _Banner(
                    text: notice,
                    icon: Icons.info_outline,
                    onClose: scope?.onClearNotice,
                  ),
                if (error.isNotEmpty)
                  _Banner(
                    text: error,
                    icon: Icons.error_outline,
                    onClose: scope?.onClearError,
                  ),
                if (children.isNotEmpty) children[0],
                const SizedBox(height: 8),
                if (children.length > 1) children[1],
              ],
            ),
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _askComposerCardComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskComposerCard',
      schema: Schema.object(
        properties: {
          'page': a2ui.CommonSchemasV1.dynamicNumber,
          'total': a2ui.CommonSchemasV1.dynamicNumber,
          'paged': a2ui.CommonSchemasV1.dynamicBoolean,
          'header': a2ui.CommonSchemasV1.dynamicString,
          'question': a2ui.CommonSchemasV1.dynamicString,
          'imageUrl': a2ui.CommonSchemasV1.dynamicString,
          'compact': a2ui.CommonSchemasV1.dynamicBoolean,
          'answered': a2ui.CommonSchemasV1.dynamicBoolean,
          'answer': a2ui.CommonSchemasV1.dynamicString,
          'multiSelect': a2ui.CommonSchemasV1.dynamicBoolean,
          'picked': a2ui.CommonSchemasV1.dynamicValue,
          'single': a2ui.CommonSchemasV1.dynamicNumber,
          'busy': a2ui.CommonSchemasV1.dynamicBoolean,
          'isLast': a2ui.CommonSchemasV1.dynamicBoolean,
        },
        required: [
          'page',
          'total',
          'paged',
          'question',
          'answered',
          'multiSelect',
          'picked',
          'single',
          'busy',
          'isLast',
        ],
      ),
      builder: (context, node, props, buildChild) {
        final scope = _AskComposerA2uiScope.maybeOf(context);
        if (scope == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final questions = scope.questions;
        final page = (props.number('page') ?? 0).round();
        if (page < 0 || page >= questions.length) {
          return const SizedBox.shrink();
        }
        final q = questions[page];
        final total = (props.number('total') ?? questions.length).round();
        final paged = props.boolean('paged') ?? false;
        final answered = props.boolean('answered') ?? false;
        final busy = props.boolean('busy') ?? false;
        final isLast = props.boolean('isLast') ?? false;
        final multi = props.boolean('multiSelect') ?? false;
        final picked = <int>{
          if (props.value('picked') is List)
            for (final item in props.value('picked') as List)
              if (item is num) item.toInt(),
        };
        final single = (props.number('single') ?? -1).round();
        final imageUrl = props.string('imageUrl') ?? '';
        final compact = props.boolean('compact') ?? false;
        final answer = props.string('answer') ?? '';
        return Container(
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
                  Expanded(
                    child: Text(
                      props.string('header') ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.tertiary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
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
                question: props.string('question') ?? '',
                imageUrl: imageUrl.isEmpty ? null : imageUrl,
                compact: compact,
                imageKey: const Key('ask-composer-question-image'),
              ),
              if (multi)
                Text(
                  '可多选${q.options.isEmpty ? '' : '（选完按「${paged ? (isLast ? '提交' : '下一题') : '提交'}」）'}',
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
                        answer.isEmpty
                            ? '（这一题已跳过，模型会当作"用户没有回答"）'
                            : '已作答，$answer',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      if (q.optionIndex != null &&
                          q.cardAt(q.optionIndex!) != null)
                        _AskCardSnapshotPreview(
                          snapshot: q.cardAt(q.optionIndex!)!,
                          apiBase: scope.store.baseUrl,
                        ),
                    ],
                  ),
                ),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: compact ? 130 : 240),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < q.options.length; i++) ...[
                        const SizedBox(height: 6),
                        _AskOptionRow(
                          key: Key('ask-composer-option-$i'),
                          index: i,
                          label: q.options[i],
                          card: q.cardAt(i),
                          imageUrl:
                              scope.deadOptionImages.contains(
                                q.optionImageAt(i),
                              )
                              ? null
                              : q.optionImageAt(i),
                          apiBase: scope.store.baseUrl,
                          onImageFailed: scope.onImageFailed,
                          selected: multi ? picked.contains(i) : single == i,
                          enabled: !busy && !answered,
                          trailing: multi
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
                          onTap: () => scope.onPickOption(i),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              _askComposerCustomAnswerRow(
                theme: theme,
                focus: scope.focus,
                controller: scope.controller,
                q: q,
                paged: paged,
                isLast: isLast,
                enabled: !busy && !q.answered,
                onChanged: scope.onTextChanged,
                onKeyEvent: scope.onKeyEvent,
              ),
            ],
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _askComposerFooterComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'AskComposerFooter',
      schema: Schema.object(
        properties: {
          'paged': a2ui.CommonSchemasV1.dynamicBoolean,
          'page': a2ui.CommonSchemasV1.dynamicNumber,
          'busy': a2ui.CommonSchemasV1.dynamicBoolean,
          'sending': a2ui.CommonSchemasV1.dynamicBoolean,
          'isLast': a2ui.CommonSchemasV1.dynamicBoolean,
          'canSubmit': a2ui.CommonSchemasV1.dynamicBoolean,
        },
        required: [
          'paged',
          'page',
          'busy',
          'sending',
          'isLast',
          'canSubmit',
        ],
      ),
      builder: (context, node, props, buildChild) {
        final scope = _AskComposerA2uiScope.maybeOf(context);
        if (scope == null) return const SizedBox.shrink();
        final paged = props.boolean('paged') ?? false;
        final page = (props.number('page') ?? 0).round();
        final busy = props.boolean('busy') ?? false;
        final sending = props.boolean('sending') ?? false;
        final isLast = props.boolean('isLast') ?? false;
        final canSubmit = props.boolean('canSubmit') ?? false;
        return Row(
          children: [
            if (paged)
              TextButton(
                key: const Key('ask-prev-page'),
                onPressed: busy || page == 0 ? null : scope.onPrevPage,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('上一题'),
              ),
            TextButton(
              key: const Key('ask-skip-current'),
              onPressed: busy ? null : scope.onSkipCurrent,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('跳过本题'),
            ),
            const Spacer(),
            if (sending)
              TextButton.icon(
                onPressed: scope.onStop,
                icon: const Icon(Icons.stop_circle_outlined, size: 16),
                label: const Text('停止生成'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            const SizedBox(width: 4),
            FilledButton(
              key: const Key('ask-answer-submit'),
              onPressed: busy || !canSubmit ? null : scope.onNextOrSubmit,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                minimumSize: const Size(0, 44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(isLast ? '提交' : '下一题'),
            ),
          ],
        );
      },
    );

Widget _askComposerCustomAnswerRow({
  required ThemeData theme,
  required FocusNode focus,
  required TextEditingController controller,
  required AiQuestion q,
  required bool paged,
  required bool isLast,
  required bool enabled,
  required ValueChanged<String> onChanged,
  required KeyEventResult Function(FocusNode node, KeyEvent event) onKeyEvent,
}) {
  final outline = theme.colorScheme.outline;
  return Material(
    color: AppSurfaces.fill(theme.colorScheme),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(
        color: focus.hasFocus ? theme.colorScheme.tertiary : Colors.transparent,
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
            child: Focus(
              onKeyEvent: onKeyEvent,
              child: TextField(
                key: const Key('ask-answer-field'),
                controller: controller,
                focusNode: focus,
                enabled: enabled,
                minLines: 1,
                maxLines: 4,
                onChanged: onChanged,
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: isLast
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

final List<Map<String, Object?>> _askComposerSurfaceComponents = [
  {
    'id': 'root',
    'component': 'AskComposerSurface',
    'notice': {'@path': '/notice'},
    'error': {'@path': '/error'},
    'children': ['card', 'footer'],
  },
  {
    'id': 'card',
    'component': 'AskComposerCard',
    'page': {'@path': '/page'},
    'total': {'@path': '/total'},
    'paged': {'@path': '/paged'},
    'header': {'@path': '/header'},
    'question': {'@path': '/question'},
    'imageUrl': {'@path': '/imageUrl'},
    'compact': {'@path': '/compact'},
    'answered': {'@path': '/answered'},
    'answer': {'@path': '/answer'},
    'multiSelect': {'@path': '/multiSelect'},
    'picked': {'@path': '/picked'},
    'single': {'@path': '/single'},
    'busy': {'@path': '/busy'},
    'isLast': {'@path': '/isLast'},
  },
  {
    'id': 'footer',
    'component': 'AskComposerFooter',
    'paged': {'@path': '/paged'},
    'page': {'@path': '/page'},
    'busy': {'@path': '/busy'},
    'sending': {'@path': '/sending'},
    'isLast': {'@path': '/isLast'},
    'canSubmit': {'@path': '/canSubmit'},
  },
];

Widget _askComposerA2uiBody({
  required AiWorkspaceStore store,
  required List<AiQuestion> questions,
  required int pageIndex,
  required bool busy,
  required FocusNode focus,
  required TextEditingController controller,
  required Set<String> deadOptionImages,
  required Map<String, Object?> data,
  required VoidCallback onClearNotice,
  required VoidCallback onClearError,
  required VoidCallback onPrevPage,
  required VoidCallback onSkipCurrent,
  required VoidCallback onNextOrSubmit,
  required VoidCallback onStop,
  required ValueChanged<int> onPickOption,
  required ValueChanged<String> onTextChanged,
  required ValueChanged<String> onImageFailed,
  required KeyEventResult Function(FocusNode node, KeyEvent event) onKeyEvent,
  required Widget fallback,
}) {
  return _AskComposerA2uiScope(
    store: store,
    questions: questions,
    pageIndex: pageIndex,
    busy: busy,
    focus: focus,
    controller: controller,
    deadOptionImages: deadOptionImages,
    onClearNotice: onClearNotice,
    onClearError: onClearError,
    onPrevPage: onPrevPage,
    onSkipCurrent: onSkipCurrent,
    onNextOrSubmit: onNextOrSubmit,
    onStop: onStop,
    onPickOption: onPickOption,
    onTextChanged: onTextChanged,
    onImageFailed: onImageFailed,
    onKeyEvent: onKeyEvent,
    child: _A2uiHost(
      surfaceId: 'ask-composer',
      catalog: _askSurfaceCatalog,
      components: _askComposerSurfaceComponents,
      data: data,
      fallback: fallback,
      debugLabel: 'ask-a2ui:composer',
      surfaceKey: const Key('ai-ask-composer-a2ui-surface'),
    ),
  );
}
