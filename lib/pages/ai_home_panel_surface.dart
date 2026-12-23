part of 'ai_home_page.dart';

const String _panelSurfaceCatalogId =
    'https://comfyhub.local/a2ui/panel/v1.json';

class _ComfyProgressA2uiScope extends InheritedWidget {
  final VoidCallback onInterrupt;
  final Widget? dragHandle;

  const _ComfyProgressA2uiScope({
    required this.onInterrupt,
    this.dragHandle,
    required super.child,
  });

  static _ComfyProgressA2uiScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ComfyProgressA2uiScope>();

  @override
  bool updateShouldNotify(covariant _ComfyProgressA2uiScope oldWidget) =>
      oldWidget.onInterrupt != onInterrupt ||
      oldWidget.dragHandle != dragHandle;
}

class _PendingApprovalsA2uiScope extends InheritedWidget {
  final void Function(String callId, bool approve) onResolve;

  const _PendingApprovalsA2uiScope({
    required this.onResolve,
    required super.child,
  });

  static _PendingApprovalsA2uiScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PendingApprovalsA2uiScope>();

  @override
  bool updateShouldNotify(covariant _PendingApprovalsA2uiScope oldWidget) =>
      oldWidget.onResolve != onResolve;
}

Map<String, Object?> _comfySubmissionData(AiComfySubmission s) => {
  'promptId': s.promptId,
  'submittedBy': s.submittedBy,
  'title': s.title,
  'status': s.status,
  'submittedAt': s.submittedAt,
  'finishedAt': s.finishedAt,
  'elapsedMs': s.elapsedMs,
  'mediaIds': s.mediaIds,
  'capturedPromptId': s.capturedPromptId,
  'error': s.error,
  'message': s.message,
  if (s.progress != null)
    'progress': {
      'promptId': s.progress!.promptId,
      'state': s.progress!.state,
      'value': s.progress!.value,
      'max': s.progress!.max,
      'percent': s.progress!.percent,
      'nodeId': s.progress!.nodeId,
      'nodeName': s.progress!.nodeName,
      'error': s.progress!.error,
      'updatedAt': s.progress!.updatedAt,
    },
};

List<AiComfySubmission> _comfySubmissionsFrom(Object? raw) => [
  if (raw is List)
    for (final item in raw)
      if (item is Map)
        AiComfySubmission.fromJson(Map<String, dynamic>.from(item)),
];

final a2ui_flutter.ComponentImplementation _comfyStatusBodyComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'ComfyStatusBody',
      schema: Schema.object(
        properties: {
          'loading': a2ui.CommonSchemasV1.dynamicBoolean,
          'error': a2ui.CommonSchemasV1.dynamicString,
          'hasStatus': a2ui.CommonSchemasV1.dynamicBoolean,
          'reachable': a2ui.CommonSchemasV1.dynamicBoolean,
          'queueRunning': a2ui.CommonSchemasV1.dynamicNumber,
          'queuePending': a2ui.CommonSchemasV1.dynamicNumber,
          'capturedRuns': a2ui.CommonSchemasV1.dynamicNumber,
          'capturedMedia': a2ui.CommonSchemasV1.dynamicNumber,
          'lastError': a2ui.CommonSchemasV1.dynamicString,
        },
        required: ['loading', 'hasStatus'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final error = props.string('error') ?? '';
        if (props.boolean('loading') == true) {
          return const LinearProgressIndicator(minHeight: 2);
        }
        if (error.isNotEmpty) {
          return SizedBox(
            width: double.infinity,
            child: Text(
              '查询失败，$error',
              style: theme.textTheme.bodySmall,
            ),
          );
        }
        if (props.boolean('hasStatus') != true) {
          return SizedBox(
            width: double.infinity,
            child: Text('暂无数据', style: theme.textTheme.bodySmall),
          );
        }
        final lastError = props.string('lastError') ?? '';
        return SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _KV(
                '连通性',
                props.boolean('reachable') == true ? '可达' : '不可达',
              ),
              _KV('运行中', '${(props.number('queueRunning') ?? 0).round()}'),
              _KV('等待中', '${(props.number('queuePending') ?? 0).round()}'),
              _KV(
                '已捕获',
                '${(props.number('capturedRuns') ?? 0).round()} 次 / '
                    '${(props.number('capturedMedia') ?? 0).round()} 个产物',
              ),
              if (lastError.isNotEmpty)
                Text(lastError, style: theme.textTheme.labelSmall),
            ],
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _comfyProgressCardComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'ComfyProgressCard',
      schema: Schema.object(
        properties: {
          'jobsError': a2ui.CommonSchemasV1.dynamicBoolean,
          'comfyReachable': a2ui.CommonSchemasV1.dynamicBoolean,
          'queueRunning': a2ui.CommonSchemasV1.dynamicNumber,
          'queuePending': a2ui.CommonSchemasV1.dynamicNumber,
          'runningLabel': a2ui.CommonSchemasV1.dynamicString,
          'active': a2ui.CommonSchemasV1.dynamicValue,
          'recent': a2ui.CommonSchemasV1.dynamicValue,
          'interrupting': a2ui.CommonSchemasV1.dynamicBoolean,
        },
        required: [
          'jobsError',
          'comfyReachable',
          'queueRunning',
          'queuePending',
          'active',
          'recent',
          'interrupting',
        ],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _ComfyProgressA2uiScope.maybeOf(context);
        final jobsError = props.boolean('jobsError') == true;
        final reachable = props.boolean('comfyReachable') == true;
        final queueRunning = (props.number('queueRunning') ?? 0).round();
        final queuePending = (props.number('queuePending') ?? 0).round();
        final runningLabel = props.string('runningLabel') ?? '';
        final active = _comfySubmissionsFrom(props.value('active'));
        final recent = _comfySubmissionsFrom(props.value('recent'));
        final interrupting = props.boolean('interrupting') == true;
        final moving = queueRunning > 0 || active.isNotEmpty;
        return DecoratedBox(
          decoration: panelCardDecoration(theme),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (scope?.dragHandle != null) ...[
                      scope!.dragHandle!,
                      const SizedBox(width: 2),
                    ],
                    Icon(
                      moving
                          ? Icons.play_circle_outline
                          : Icons.dns_outlined,
                      size: 16,
                      color: moving
                          ? theme.colorScheme.primary
                          : theme.colorScheme.outline,
                    ),
                    const SizedBox(width: 6),
                    // 卡片可拖动后标题行多了把手；窄侧栏里让标题让位并省略，
                    // 右侧的状态与「停止」按钮不能被挤出卡片。
                    Flexible(
                      child: Text(
                        '实时进度',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge,
                      ),
                    ),
                    if (queuePending > 0)
                      Text(
                        '队列 $queuePending',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    if (queueRunning > 0 || active.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      TextButton.icon(
                        key: const Key('comfy-stop-button'),
                        onPressed: interrupting || scope == null
                            ? null
                            : scope.onInterrupt,
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 30),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: interrupting
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.stop_circle_outlined, size: 17),
                        label: Text(
                          interrupting ? '正在停止' : '停止',
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                if (jobsError)
                  Text(
                    '拉不到实时进度，本地服务没有回话。',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  )
                else if (!reachable)
                  Text(
                    'ComfyUI 连不上，进度拿不到（它没在跑？）',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  )
                else if (queueRunning > 0)
                  Text(
                    '正在生成「${runningLabel.isEmpty ? '未知工作流' : runningLabel}」'
                    '${queuePending > 0 ? '（还有 $queuePending 个排队）' : ''}',
                    style: theme.textTheme.bodySmall,
                  ),
                for (final s in active)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: _SubmissionRow(submission: s, highlight: true),
                  ),
                if (active.isEmpty &&
                    queueRunning == 0 &&
                    reachable &&
                    !jobsError)
                  Text(
                    '当前没有正在生成的任务',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                if (recent.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    '最近提交',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                  for (final s in recent)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: _SubmissionRow(submission: s, highlight: false),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );

Map<String, Object?> _pendingApprovalData(AiPendingApproval a) => {
  'callId': a.callId,
  'name': a.name,
  'argumentsJson': a.argumentsJson,
};

final a2ui_flutter.ComponentImplementation _pendingApprovalsBodyComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'PendingApprovalsBody',
      schema: Schema.object(
        properties: {
          'error': a2ui.CommonSchemasV1.dynamicString,
          'approvals': a2ui.CommonSchemasV1.dynamicValue,
          'hidden': a2ui.CommonSchemasV1.dynamicNumber,
          'hasQueuedSubmit': a2ui.CommonSchemasV1.dynamicBoolean,
          'message': a2ui.CommonSchemasV1.dynamicString,
          'failed': a2ui.CommonSchemasV1.dynamicBoolean,
          'busyCallId': a2ui.CommonSchemasV1.dynamicString,
        },
        required: ['approvals'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _PendingApprovalsA2uiScope.maybeOf(context);
        final error = props.string('error') ?? '';
        final rawApprovals = props.value('approvals');
        final approvals = <AiPendingApproval>[
          if (rawApprovals is List)
            for (final item in rawApprovals)
              if (item is Map)
                AiPendingApproval.fromJson(Map<String, dynamic>.from(item)),
        ];
        final hidden = (props.number('hidden') ?? 0).round();
        final message = props.string('message') ?? '';
        final failed = props.boolean('failed') == true;
        final busy = (props.string('busyCallId') ?? '').isNotEmpty;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (error.isNotEmpty)
              Text(
                '待审批列表取不到，$error',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            for (final a in approvals)
              _pendingApprovalRow(
                theme,
                a,
                busy: busy,
                onResolve: (approve) => scope?.onResolve(a.callId, approve),
              ),
            if (hidden > 0)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '还有 $hidden 条（先处理上面这几条）',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
            if (props.boolean('hasQueuedSubmit') == true)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '设备上点「提交」只是排队，真正提交要在这里点「批准」。',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
            if (message.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  message,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: failed
                        ? theme.colorScheme.error
                        : AppColors.ofTheme(theme).success,
                  ),
                ),
              ),
          ],
        );
      },
    );

final a2ui_flutter.CatalogImplementation _panelSurfaceCatalog =
    a2ui_flutter.CatalogImplementation(
      id: _panelSurfaceCatalogId,
      protocolVersion: a2ui.A2uiProtocolVersion.v1_0,
      title: 'ComfyHub workbench panels',
      description: 'Workbench panel content rendered by the Flutter host.',
      definitions: BasicComponents.api.definitions,
      components: [
        _comfyStatusBodyComponent,
        _comfyProgressCardComponent,
        _pendingApprovalsBodyComponent,
      ],
    );

final List<Map<String, Object?>> _comfyStatusSurfaceComponents = [
  {
    'id': 'root',
    'component': 'ComfyStatusBody',
    'loading': {'@path': '/loading'},
    'error': {'@path': '/error'},
    'hasStatus': {'@path': '/hasStatus'},
    'reachable': {'@path': '/reachable'},
    'queueRunning': {'@path': '/queueRunning'},
    'queuePending': {'@path': '/queuePending'},
    'capturedRuns': {'@path': '/capturedRuns'},
    'capturedMedia': {'@path': '/capturedMedia'},
    'lastError': {'@path': '/lastError'},
  },
];

final List<Map<String, Object?>> _comfyProgressSurfaceComponents = [
  {
    'id': 'root',
    'component': 'ComfyProgressCard',
    'jobsError': {'@path': '/jobsError'},
    'comfyReachable': {'@path': '/comfyReachable'},
    'queueRunning': {'@path': '/queueRunning'},
    'queuePending': {'@path': '/queuePending'},
    'runningLabel': {'@path': '/runningLabel'},
    'active': {'@path': '/active'},
    'recent': {'@path': '/recent'},
    'interrupting': {'@path': '/interrupting'},
  },
];

final List<Map<String, Object?>> _pendingApprovalsSurfaceComponents = [
  {
    'id': 'root',
    'component': 'PendingApprovalsBody',
    'error': {'@path': '/error'},
    'approvals': {'@path': '/approvals'},
    'hidden': {'@path': '/hidden'},
    'hasQueuedSubmit': {'@path': '/hasQueuedSubmit'},
    'message': {'@path': '/message'},
    'failed': {'@path': '/failed'},
    'busyCallId': {'@path': '/busyCallId'},
  },
];

Widget _comfyStatusA2uiBody({
  required bool loading,
  required String error,
  required CaptureStatus? status,
  required Widget fallback,
}) {
  return _A2uiHost(
    surfaceId: 'comfy-status',
    catalog: _panelSurfaceCatalog,
    components: _comfyStatusSurfaceComponents,
    data: {
      'loading': loading,
      'error': error,
      'hasStatus': status != null,
      'reachable': status?.comfyReachable ?? false,
      'queueRunning': status?.queueRunning ?? 0,
      'queuePending': status?.queuePending ?? 0,
      'capturedRuns': status?.capturedRuns ?? 0,
      'capturedMedia': status?.capturedMedia ?? 0,
      'lastError': status?.lastError ?? '',
    },
    fallback: fallback,
    debugLabel: 'panel-a2ui:comfy-status',
    surfaceKey: const Key('ai-comfy-status-a2ui-surface'),
  );
}

Widget _comfyProgressA2uiBody({
  required AiWorkspaceStore store,
  required VoidCallback onInterrupt,
  required Widget fallback,
  Widget? dragHandle,
}) {
  final jobs = store.comfyJobs;
  return _ComfyProgressA2uiScope(
    onInterrupt: onInterrupt,
    dragHandle: dragHandle,
    child: _A2uiHost(
      surfaceId: 'comfy-progress',
      catalog: _panelSurfaceCatalog,
      components: _comfyProgressSurfaceComponents,
      data: {
        'jobsError': store.comfyJobsError != null,
        'comfyReachable': jobs.comfyReachable,
        'queueRunning': jobs.queueRunning,
        'queuePending': jobs.queuePending,
        'runningLabel': jobs.runningLabel ?? '',
        'active': [
          for (final s in jobs.submissions)
            if (s.isActive) _comfySubmissionData(s),
        ],
        'recent': [
          for (final s in jobs.submissions.where((s) => !s.isActive).take(2))
            _comfySubmissionData(s),
        ],
        'interrupting': store.comfyInterrupting,
      },
      fallback: fallback,
      debugLabel: 'panel-a2ui:comfy-progress',
      surfaceKey: const Key('ai-comfy-progress-a2ui-surface'),
    ),
  );
}

Widget _pendingApprovalsA2uiBody({
  required String? error,
  required List<AiPendingApproval> approvals,
  required int hidden,
  required String? message,
  required bool failed,
  required String? busyCallId,
  required void Function(String callId, bool approve) onResolve,
  required Widget fallback,
}) {
  return _PendingApprovalsA2uiScope(
    onResolve: onResolve,
    child: _A2uiHost(
      surfaceId: 'pending-approvals',
      catalog: _panelSurfaceCatalog,
      components: _pendingApprovalsSurfaceComponents,
      data: {
        'error': error ?? '',
        'approvals': [for (final a in approvals) _pendingApprovalData(a)],
        'hidden': hidden,
        'hasQueuedSubmit': approvals.any((a) => a.isQueuedSubmit),
        'message': message ?? '',
        'failed': failed,
        'busyCallId': busyCallId ?? '',
      },
      fallback: fallback,
      debugLabel: 'panel-a2ui:pending-approvals',
      surfaceKey: const Key('ai-pending-approvals-a2ui-surface'),
    ),
  );
}

/// 待审批列表的一行：固定行高（右侧栏是懒构建的滚动区）。
Widget _pendingApprovalRow(
  ThemeData theme,
  AiPendingApproval a, {
  required bool busy,
  required void Function(bool approve) onResolve,
}) {
  final label = a.isQueuedSubmit
      ? '设备排队的提交'
      : (a.name.isEmpty ? '未知工具' : a.name);
  final detail = a.argumentsJson.replaceAll(RegExp(r'\s+'), ' ').trim();
  const padding = EdgeInsets.symmetric(horizontal: 10);
  const minSize = Size(0, 28);
  const tapTarget = MaterialTapTargetSize.shrinkWrap;
  return SizedBox(
    height: 38,
    child: Row(
      children: [
        Expanded(
          child: Text(
            detail.isEmpty ? label : '$label · $detail',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall,
          ),
        ),
        const SizedBox(width: 4),
        FilledButton(
          key: Key('ai-pending-approve-${a.callId}'),
          onPressed: busy ? null : () => onResolve(true),
          style: FilledButton.styleFrom(
            padding: padding,
            minimumSize: minSize,
            tapTargetSize: tapTarget,
          ),
          child: const Text('批准'),
        ),
        const SizedBox(width: 4),
        OutlinedButton(
          key: Key('ai-pending-deny-${a.callId}'),
          onPressed: busy ? null : () => onResolve(false),
          style: OutlinedButton.styleFrom(
            padding: padding,
            minimumSize: minSize,
            tapTargetSize: tapTarget,
          ),
          child: const Text('拒绝'),
        ),
      ],
    ),
  );
}
