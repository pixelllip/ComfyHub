// AI 工作台底部的会话统计条（DSH composer dock 样式）。
//
// 左侧两个胶囊按「会话统计 / Token 用量」分开，右侧是上下文占用环；每个读数
// 都可以单独点开自己的详情面板。数据全部取 [AiUsageSummary]（按消息 + 实时
// `stats.updated` 聚合），本组件不自行估算 token，也不在每帧重新计时。
library;

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
import '../models/ai_models.dart';

enum _StatsPanel { activity, usage, context }

/// 会话统计条：两个可点开的药丸读数 + 可点开的上下文占用环。
class AiComposerStats extends StatefulWidget {
  const AiComposerStats({super.key, required this.summary});

  final AiUsageSummary summary;

  @override
  State<AiComposerStats> createState() => _AiComposerStatsState();
}

class _AiComposerStatsState extends State<AiComposerStats> {
  final _overlay = OverlayPortalController();
  final _tapGroup = Object();
  final _activityKey = GlobalKey();
  final _usageKey = GlobalKey();
  final _contextKey = GlobalKey();
  final _panelFocus = FocusNode(debugLabel: 'ai-composer-stats-panel');

  _StatsPanel? _panel;
  Rect? _anchor;

  @override
  void didUpdateWidget(covariant AiComposerStats oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.summary.isEmpty && _panel != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _close();
      });
    }
  }

  @override
  void dispose() {
    _panelFocus.dispose();
    super.dispose();
  }

  GlobalKey _keyFor(_StatsPanel panel) => switch (panel) {
    _StatsPanel.activity => _activityKey,
    _StatsPanel.usage => _usageKey,
    _StatsPanel.context => _contextKey,
  };

  void _toggle(_StatsPanel panel) {
    if (_panel == panel) {
      _close();
      return;
    }
    final box = _keyFor(panel).currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final anchor = box.localToGlobal(Offset.zero) & box.size;
    final wasOpen = _panel != null;
    setState(() {
      _panel = panel;
      _anchor = anchor;
    });
    if (!wasOpen) _overlay.show();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _panel != null) _panelFocus.requestFocus();
    });
  }

  void _close() {
    if (_panel == null) return;
    _overlay.hide();
    setState(() {
      _panel = null;
      _anchor = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    if (summary.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final percent = summary.contextPercent;
    return SizedBox(
      width: double.infinity,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // DSH 在窄列里把药丸收成只剩图标（详情面板里仍然有完整文字），
          // 避免 320/360 宽时读数被挤成省略号或把上下文环顶出屏幕。
          final compact = constraints.maxWidth < 480;
          // 手机 / 窄屏上统计条的按钮不能只有 30px 高的视觉命中区：
          // 这里把可点区域和图标一并放大到接近 Material 的 44 可达标尺寸。
          final touchPlatform =
              theme.platform == TargetPlatform.android ||
              theme.platform == TargetPlatform.iOS;
          final large = compact || touchPlatform;
          final counts = _countsLabel(summary);
          final speed = summary.tokensPerSecond;
          final activityText = speed == null
              ? counts
              : '$counts · ${_formatTps(speed)} tok/s';
          final totalText = AiTokenUsage.compact(summary.totalTokens);
          final cacheHit = summary.cacheHitPercent;
          final usageText = cacheHit == null
              ? '$totalText tok'
              : '$totalText tok · 缓存命中 $cacheHit%';
          final hasUsage =
              summary.inputTokens > 0 ||
              summary.outputTokens > 0 ||
              summary.cachedTokens > 0 ||
              summary.reasoningTokens > 0;
          return OverlayPortal(
            controller: _overlay,
            overlayChildBuilder: _buildOverlay,
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: SizedBox(
                          key: _activityKey,
                          child: _pill(
                            context,
                            panel: _StatsPanel.activity,
                            icon: Icons.speed_rounded,
                            label: compact ? null : activityText,
                            fullText: activityText,
                            compact: compact,
                            large: large,
                          ),
                        ),
                      ),
                      if (hasUsage) ...[
                        const SizedBox(width: 2),
                        Flexible(
                          child: SizedBox(
                            key: _usageKey,
                            child: _pill(
                              context,
                              panel: _StatsPanel.usage,
                              icon: Icons.storage_rounded,
                              label: compact ? null : usageText,
                              fullText: usageText,
                              compact: compact,
                              large: large,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (percent != null) ...[
                  const SizedBox(width: 8),
                  SizedBox(
                    key: _contextKey,
                    child: _control(
                      context,
                      panel: _StatsPanel.context,
                      fullText:
                          '上下文已用 $percent% · ~${AiTokenUsage.compact(summary.contextTokens ?? 0)} / ${AiTokenUsage.compact(summary.contextWindow ?? 0)}',
                      compact: compact,
                      large: large,
                      label: '$percent%',
                      leading: _ContextRing(
                        fraction: percent / 100,
                        size: large ? 20 : 14,
                        color: _restingColor(
                          theme,
                          _panel == _StatsPanel.context,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _pill(
    BuildContext context, {
    required _StatsPanel panel,
    required IconData icon,
    required String? label,
    required String fullText,
    required bool compact,
    required bool large,
  }) {
    final theme = Theme.of(context);
    return _control(
      context,
      panel: panel,
      fullText: fullText,
      compact: compact,
      large: large,
      label: label,
      leading: Icon(
        icon,
        size: large ? 19 : 15,
        color: _restingColor(theme, _panel == panel),
      ),
    );
  }

  Color _restingColor(ThemeData theme, bool open) =>
      open ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.outline;

  Widget _control(
    BuildContext context, {
    required _StatsPanel panel,
    required String fullText,
    required bool compact,
    required bool large,
    required String? label,
    required Widget leading,
  }) {
    final theme = Theme.of(context);
    final open = _panel == panel;
    final color = _restingColor(theme, open);
    final style = theme.textTheme.labelSmall?.copyWith(
      color: color,
      fontSize: large ? 13 : 12,
      height: 1.25,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final shapes = AppShapes.of(context);
    final body = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _toggle(panel),
        borderRadius: shapes.smallRadius,
        hoverColor: theme.colorScheme.onSurface.withValues(alpha: 0.06),
        splashFactory: NoSplash.splashFactory,
        highlightColor: theme.colorScheme.onSurface.withValues(alpha: 0.06),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: large ? 44 : 30,
            minWidth: large ? 44 : 0,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                leading,
                if (label != null) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                      style: style,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    final semantics = Semantics(
      button: true,
      label: fullText,
      child: TapRegion(groupId: _tapGroup, child: body),
    );
    if (open) return semantics;
    return Tooltip(
      message: fullText,
      waitDuration: const Duration(milliseconds: 350),
      excludeFromSemantics: true,
      child: semantics,
    );
  }

  Widget _buildOverlay(BuildContext context) {
    final panel = _panel;
    final anchor = _anchor;
    if (panel == null || anchor == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final screen = MediaQuery.sizeOf(context);
    final width = math.min(328.0, screen.width - 24);
    final maxLeft = math.max(12.0, screen.width - width - 12);
    final left =
        (panel == _StatsPanel.context ? anchor.right - width : anchor.left)
            .clamp(12.0, maxLeft);
    final bottom = math.max(12.0, screen.height - anchor.top + 8);
    final maxHeight = math.max(
      48.0,
      math.min(anchor.top - 20, screen.height - 24),
    );
    final shapes = AppShapes.of(context);
    return TapRegion(
      groupId: _tapGroup,
      onTapOutside: (_) => _close(),
      child: Stack(
        children: [
          Positioned(
            left: left,
            bottom: bottom,
            width: width,
            child: Focus(
              focusNode: _panelFocus,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  _close();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: Material(
                  color: AppSurfaces.raised(theme.colorScheme),
                  elevation: 3,
                  shadowColor: theme.shadowColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: shapes.largeRadius,
                    side: BorderSide(
                      color: AppSurfaces.floatingBorder(theme.colorScheme),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: _StatsPanelBody(
                      panel: panel,
                      summary: widget.summary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatsPanelBody extends StatelessWidget {
  const _StatsPanelBody({required this.panel, required this.summary});

  final _StatsPanel panel;
  final AiUsageSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final numStyle = theme.textTheme.labelMedium?.copyWith(
      color: scheme.onSurface,
      fontSize: 12,
      height: 1.5,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
      color: scheme.onSurfaceVariant,
      fontSize: 12,
      height: 1.5,
    );
    final titleStyle = theme.textTheme.titleSmall?.copyWith(
      color: scheme.onSurface,
      fontSize: 13,
      fontWeight: FontWeight.w600,
      height: 1.4,
    );
    final (title, icon, titleValue, rows) = switch (panel) {
      _StatsPanel.activity => (
        '会话统计',
        Icons.speed_rounded,
        _countsLabel(summary),
        _activityRows(summary),
      ),
      _StatsPanel.usage => (
        'Token 用量',
        Icons.storage_rounded,
        '${AiTokenUsage.exact(summary.totalTokens)} tok',
        _usageRows(summary),
      ),
      _StatsPanel.context => (
        '上下文用量',
        Icons.donut_large_rounded,
        '${summary.contextPercent ?? 0}%',
        _contextRows(summary),
      ),
    };
    final percent = summary.contextPercent;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: title,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Icon(icon, size: 15, color: scheme.onSurface),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text(
                titleValue,
                style: titleStyle?.copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Divider(height: 1, thickness: 0.5, color: scheme.outlineVariant),
          const SizedBox(height: 10),
          if (panel == _StatsPanel.context && percent != null) ...[
            _ContextBar(percent: percent),
            const SizedBox(height: 12),
          ],
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: Text(row.label, style: labelStyle)),
                  const SizedBox(width: 16),
                  Text(row.value, style: numStyle, textAlign: TextAlign.right),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ContextBar extends StatelessWidget {
  const _ContextBar({required this.percent});

  final int percent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shapes = AppShapes.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: SizedBox(
        height: 4,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: AppSurfaces.fill(theme.colorScheme)),
            Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: percent.clamp(0, 100) / 100,
                heightFactor: 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.outline,
                    borderRadius: shapes.smallRadius,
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

class _ContextRing extends StatelessWidget {
  const _ContextRing({
    required this.fraction,
    required this.color,
    this.size = 14,
  });

  final double fraction;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size),
      painter: _ContextRingPainter(
        fraction: fraction,
        color: color,
        track: Theme.of(context).colorScheme.outlineVariant,
      ),
    );
  }
}

class _ContextRingPainter extends CustomPainter {
  const _ContextRingPainter({
    required this.fraction,
    required this.color,
    required this.track,
  });

  final double fraction;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 2.0;
    final radius = math.min(size.width, size.height) / 2 - stroke / 2;
    final center = Offset(size.width / 2, size.height / 2);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track;
    canvas.drawCircle(center, radius, base);
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = color;
    final sweep = 2 * math.pi * fraction.clamp(0.0, 1.0);
    if (sweep > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        sweep,
        false,
        arc,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ContextRingPainter oldDelegate) =>
      oldDelegate.fraction != fraction ||
      oldDelegate.color != color ||
      oldDelegate.track != track;
}

String _countsLabel(AiUsageSummary summary) =>
    '${summary.turns}轮${summary.steps}步';

String _formatTps(double tps) {
  final value = tps < 0 ? 0.0 : tps;
  if (value >= 10) return value.round().toString();
  final rounded = (value * 10).round() / 10;
  return rounded == rounded.roundToDouble()
      ? rounded.round().toString()
      : rounded.toStringAsFixed(1);
}

String _formatDuration(int ms) {
  if (ms <= 0) return '0.0s';
  final seconds = ms / 1000;
  if (seconds < 60) {
    final rounded = (seconds * 10).round() / 10;
    final text = rounded == rounded.roundToDouble()
        ? rounded.round().toString()
        : rounded.toStringAsFixed(1);
    return '${text}s';
  }
  final whole = seconds.round();
  return '${whole ~/ 60}m${whole % 60}s';
}

List<({String label, String value})> _activityRows(AiUsageSummary summary) {
  final rows = <({String label, String value})>[
    (label: '轮数', value: '${summary.turns}'),
    (label: '步数', value: '${summary.steps}'),
  ];
  if (summary.llmMs > 0) {
    rows.add((label: '模型用时', value: _formatDuration(summary.llmMs)));
  }
  if (summary.toolMs > 0) {
    rows.add((label: '工具调用用时', value: _formatDuration(summary.toolMs)));
  }
  final ttft = summary.averageTtftMs;
  if (ttft != null) {
    rows.add((label: '首 token 平均（TTFT）', value: _formatDuration(ttft)));
  }
  final tps = summary.tokensPerSecond;
  if (tps != null) {
    rows.add((label: '输出速度（TPS）', value: '${_formatTps(tps)} tok/s'));
  }
  return rows;
}

List<({String label, String value})> _usageRows(AiUsageSummary summary) {
  final rows = <({String label, String value})>[];
  final hit = summary.cacheHitPercent;
  if (hit != null) {
    rows.add((label: '缓存命中', value: '$hit%'));
  }
  if (summary.inputTokens > 0) {
    rows.add((
      label: '未缓存输入',
      value: '${AiTokenUsage.exact(summary.uncachedInputTokens)} tok',
    ));
    rows.add((
      label: '缓存读取',
      value: '${AiTokenUsage.exact(summary.cacheReadTokens)} tok',
    ));
  }
  rows.add((
    label: '输出',
    value: '${AiTokenUsage.exact(summary.outputTokens)} tok',
  ));
  return rows;
}

List<({String label, String value})> _contextRows(AiUsageSummary summary) {
  final used = summary.contextTokens ?? 0;
  final window = summary.contextWindow ?? 0;
  final remaining = math.max(0, window - used);
  return [
    (label: '已用', value: '~${AiTokenUsage.compact(used)} tok'),
    (label: '上下文窗口', value: '${AiTokenUsage.compact(window)} tok'),
    (label: '剩余', value: '~${AiTokenUsage.compact(remaining)} tok'),
  ];
}
