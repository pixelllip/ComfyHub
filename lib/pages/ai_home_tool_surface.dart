part of 'ai_home_page.dart';

const String _toolCardSurfaceCatalogId =
    'https://comfyhub.local/a2ui/tool-card/v1.json';
const String _toolCardSurfaceId = 'tool-card';

class _ToolCardA2uiScope extends InheritedWidget {
  final VoidCallback onToggle;
  final VoidCallback onApprove;
  final VoidCallback onDeny;

  const _ToolCardA2uiScope({
    required this.onToggle,
    required this.onApprove,
    required this.onDeny,
    required super.child,
  });

  static _ToolCardA2uiScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ToolCardA2uiScope>();

  @override
  bool updateShouldNotify(covariant _ToolCardA2uiScope oldWidget) =>
      oldWidget.onToggle != onToggle ||
      oldWidget.onApprove != onApprove ||
      oldWidget.onDeny != onDeny;
}

Map<String, Object?> _toolCardSurfaceData(
  AiToolCallState call, {
  required String category,
  required bool expanded,
  required bool busy,
}) {
  final args = call.arguments.trim();
  String arguments;
  if (args.isEmpty) {
    arguments = '（没有参数）';
  } else {
    try {
      arguments = const JsonEncoder.withIndent(
        '  ',
      ).convert(jsonDecode(args));
    } catch (_) {
      arguments = args;
    }
  }
  var result = call.resultText;
  if (result.isEmpty) {
    result = switch (call.status) {
      AiToolCallStatus.running => '（还在执行…）',
      AiToolCallStatus.pendingApproval => '（等你批准后才会执行）',
      AiToolCallStatus.denied => '（已拒绝，没有执行）',
      AiToolCallStatus.failed => '（失败，没有输出）',
      AiToolCallStatus.ok => '（没有输出）',
    };
  }
  final rawNote = call.noteText;
  final note =
      rawNote.isEmpty ||
          (call.resultText.isNotEmpty && call.resultText.contains(rawNote))
      ? ''
      : rawNote;
  return {
    'title': call.name.isEmpty ? '未知工具' : call.displayTitle,
    'subtitle': call.displaySubtitle,
    'category': category,
    'status': call.status.name,
    'statusLabel': call.status.label,
    'elapsed': call.elapsedLabel,
    'running': call.isRunning,
    'hasDetail': call.hasDetail,
    'needsApproval': call.needsApproval,
    'expanded': expanded,
    'busy': busy,
    'arguments': arguments,
    'result': result,
    'note': note,
  };
}

final a2ui_flutter.ComponentImplementation _toolCardShellComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'ToolCardShell',
      schema: Schema.object(
        properties: {'children': a2ui.CommonSchemas.childList},
        required: ['children'],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        return Container(
          key: const Key('ai-tool-card-shell'),
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          decoration: AppSurfaces.raisedBox(
            theme,
            borderRadius: AppShapes.of(context).smallRadius,
            bordered: false,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final child in props.children('children')) buildChild(child),
            ],
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _toolCardHeaderComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'ToolCardHeader',
      schema: Schema.object(
        properties: {
          'title': a2ui.CommonSchemasV1.dynamicString,
          'subtitle': a2ui.CommonSchemasV1.dynamicString,
          'category': a2ui.CommonSchemasV1.dynamicString,
          'status': a2ui.CommonSchemasV1.dynamicString,
          'statusLabel': a2ui.CommonSchemasV1.dynamicString,
          'elapsed': a2ui.CommonSchemasV1.dynamicString,
          'running': a2ui.CommonSchemasV1.dynamicBoolean,
          'hasDetail': a2ui.CommonSchemasV1.dynamicBoolean,
          'expanded': a2ui.CommonSchemasV1.dynamicBoolean,
        },
        required: [
          'title',
          'status',
          'statusLabel',
          'expanded',
          'hasDetail',
        ],
      ),
      builder: (context, node, props, buildChild) {
        final theme = Theme.of(context);
        final scope = _ToolCardA2uiScope.maybeOf(context);
        final title = props.string('title') ?? '未知工具';
        final subtitle = props.string('subtitle') ?? '';
        final category = props.string('category') ?? '';
        final status = switch (props.string('status')) {
          'ok' => AiToolCallStatus.ok,
          'pendingApproval' => AiToolCallStatus.pendingApproval,
          'failed' => AiToolCallStatus.failed,
          'denied' => AiToolCallStatus.denied,
          _ => AiToolCallStatus.running,
        };
        final statusLabel = props.string('statusLabel') ?? '';
        final elapsed = props.string('elapsed') ?? '';
        final running = props.boolean('running') ?? false;
        final hasDetail = props.boolean('hasDetail') ?? false;
        final expanded = props.boolean('expanded') ?? false;
        final color = switch (status) {
          AiToolCallStatus.ok => AppColors.ofTheme(theme).success,
          AiToolCallStatus.pendingApproval => theme.colorScheme.tertiary,
          AiToolCallStatus.failed ||
          AiToolCallStatus.denied => theme.colorScheme.error,
          AiToolCallStatus.running => theme.colorScheme.outline,
        };
        final icon = switch (category) {
          'skill' => Icons.auto_awesome_outlined,
          'files' => Icons.folder_outlined,
          'memory' => Icons.push_pin_outlined,
          _ => Icons.dns_outlined,
        };
        final header = Tooltip(
          message: '${expanded ? '收起' : '展开'} $title 的结果',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 14, color: color),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
                  const SizedBox(width: 6),
                  _StatusChip(label: statusLabel, color: color),
                  if (elapsed.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Text(
                      elapsed,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                  if (running) ...[
                    const SizedBox(width: 6),
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ],
                  if (hasDetail) ...[
                    const SizedBox(width: 4),
                    Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        size: 16,
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ],
              ),
              if (subtitle.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 20, top: 1),
                  child: Text(
                    subtitle,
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
        if (!hasDetail || scope == null) return header;
        return Material(
          type: MaterialType.transparency,
          child: AppPressable(
            onTap: scope.onToggle,
            borderRadius: BorderRadius.circular(6),
            child: header,
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _toolCardApprovalComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'ToolCardApproval',
      schema: Schema.object(
        properties: {
          'needsApproval': a2ui.CommonSchemasV1.dynamicBoolean,
          'busy': a2ui.CommonSchemasV1.dynamicBoolean,
        },
        required: ['needsApproval', 'busy'],
      ),
      builder: (context, node, props, buildChild) {
        final scope = _ToolCardA2uiScope.maybeOf(context);
        if ((props.boolean('needsApproval') ?? false) == false || scope == null) {
          return const SizedBox.shrink();
        }
        final busy = props.boolean('busy') ?? false;
        const buttonStylePadding = EdgeInsets.symmetric(horizontal: 12);
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            children: [
              FilledButton(
                onPressed: busy ? null : scope.onApprove,
                style: FilledButton.styleFrom(
                  padding: buttonStylePadding,
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('批准'),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: busy ? null : scope.onDeny,
                style: OutlinedButton.styleFrom(
                  padding: buttonStylePadding,
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('拒绝'),
              ),
            ],
          ),
        );
      },
    );

final a2ui_flutter.ComponentImplementation _toolCardDetailComponent =
    a2ui_flutter.ComponentImplementation(
      name: 'ToolCardDetail',
      schema: Schema.object(
        properties: {
          'expanded': a2ui.CommonSchemasV1.dynamicBoolean,
          'arguments': a2ui.CommonSchemasV1.dynamicString,
          'result': a2ui.CommonSchemasV1.dynamicString,
          'note': a2ui.CommonSchemasV1.dynamicString,
        },
        required: ['expanded', 'arguments', 'result', 'note'],
      ),
      builder: (context, node, props, buildChild) {
        if (props.boolean('expanded') != true) return const SizedBox.shrink();
        final note = props.string('note') ?? '';
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ToolSection(
                    title: '调用参数',
                    text: props.string('arguments') ?? '',
                  ),
                  _ToolSection(
                    title: '调用结果',
                    text: props.string('result') ?? '',
                  ),
                  if (note.isNotEmpty) _ToolSection(title: '说明', text: note),
                ],
              ),
            ),
          ),
        );
      },
    );

final a2ui_flutter.CatalogImplementation _toolCardSurfaceCatalog =
    a2ui_flutter.CatalogImplementation(
      id: _toolCardSurfaceCatalogId,
      protocolVersion: a2ui.A2uiProtocolVersion.v1_0,
      title: 'ComfyHub tool card',
      description: 'Read-only tool call card rendered by the Flutter host.',
      definitions: BasicComponents.api.definitions,
      components: [
        _toolCardShellComponent,
        _toolCardHeaderComponent,
        _toolCardApprovalComponent,
        _toolCardDetailComponent,
      ],
    );

final List<Map<String, Object?>> _toolCardSurfaceComponents = [
  {
    'id': 'root',
    'component': 'ToolCardShell',
    'children': ['header', 'approval', 'detail'],
  },
  {
    'id': 'header',
    'component': 'ToolCardHeader',
    'title': {'@path': '/title'},
    'subtitle': {'@path': '/subtitle'},
    'category': {'@path': '/category'},
    'status': {'@path': '/status'},
    'statusLabel': {'@path': '/statusLabel'},
    'elapsed': {'@path': '/elapsed'},
    'running': {'@path': '/running'},
    'hasDetail': {'@path': '/hasDetail'},
    'expanded': {'@path': '/expanded'},
  },
  {
    'id': 'approval',
    'component': 'ToolCardApproval',
    'needsApproval': {'@path': '/needsApproval'},
    'busy': {'@path': '/busy'},
  },
  {
    'id': 'detail',
    'component': 'ToolCardDetail',
    'expanded': {'@path': '/expanded'},
    'arguments': {'@path': '/arguments'},
    'result': {'@path': '/result'},
    'note': {'@path': '/note'},
  },
];

Widget _toolCardA2uiBody({
  required AiToolCallState call,
  required String category,
  required bool expanded,
  required bool busy,
  required VoidCallback onToggle,
  required VoidCallback onApprove,
  required VoidCallback onDeny,
  required Widget fallback,
}) {
  return _ToolCardA2uiScope(
    onToggle: onToggle,
    onApprove: onApprove,
    onDeny: onDeny,
    child: _A2uiHost(
      surfaceId: _toolCardSurfaceId,
      catalog: _toolCardSurfaceCatalog,
      components: _toolCardSurfaceComponents,
      data: _toolCardSurfaceData(
        call,
        category: category,
        expanded: expanded,
        busy: busy,
      ),
      fallback: fallback,
      debugLabel: 'tool-card-a2ui',
      surfaceKey: const Key('ai-tool-card-a2ui-surface'),
    ),
  );
}
