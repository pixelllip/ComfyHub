import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../core/message_extent_cache.dart';

/// 给懒构建的 [ExtentCachedListView] 提供按条目跳转的入口。
///
/// 未测条目的高度只能估算，调用方跳到估算位置后可在目标条目建出来后用
/// `Scrollable.ensureVisible` 再精确对齐；这里不持有任何业务状态。
class ExtentCachedListViewController {
  _ExtentCachedListViewState? _state;

  bool get hasClients => _state != null;

  /// 条目顶部（含列表 padding）在当前布局下的估算偏移。
  double? offsetOfIndex(int index) => _state?._offsetForIndex(index);

  /// 直接跳到估算位置；[viewportAlignment] 与 `Scrollable.ensureVisible` 的
  /// alignment 同义（0 = 贴视口顶部，1 = 贴底部），用来给标题栏 / 顶部留一点空隙。
  void jumpToIndex(int index, {double viewportAlignment = 0}) =>
      _state?._jumpToIndex(index, viewportAlignment: viewportAlignment);
}

/// 带**外部高度缓存**的懒构建列表。
///
/// Flutter 的 `ListView.builder` 不知道屏幕外子项的真实高度，`maxScrollExtent`
/// 只能按“当前已建子项的平均高度 × 未建条数”估，滚动时这个平均值不断换，滚动条
/// 滑块于是跳。这里把每个子项的实测高度按 `消息 id + 内容签名 + 布局键` 存起来：
///
///   * 已知高度的尾部子项按缓存求和；
///   * 未测子项才用“已知项的均值”兜底；
///   * 总长以**已建范围的真实末尾**为锚点向后加，和 `SliverList` 自己的布局偏移
///     保持一致，不会因为缓存与实际偏移不一致而出现空白或提前停住；
///   * 子项仍然自然布局（不强制 `itemExtent`），所以第一次进缓存区就能量到真实高度；
///   * 已经建出来的子项高度变化时（图片加载完、折叠块展开），如果它在视口上方，
///     会在帧后把滚动偏移补上同样的差值，让正在阅读的锚点留在屏幕上原来的位置。
///
/// 首次访问某个布局条件时缓存还不全，未测部分仍会随测量收敛；这是懒构建的固有
/// 代价。缓存铺满后（或从本地缓存命中）总长就是各项实测高度之和，滚动条不再跳动。
class ExtentCachedListView extends StatefulWidget {
  const ExtentCachedListView({
    super.key,
    required this.controller,
    required this.itemCount,
    required this.itemIdAt,
    required this.itemSignatureAt,
    required this.itemBuilder,
    required this.cache,
    required this.layoutKey,
    this.listController,
    this.padding = EdgeInsets.zero,
    this.scrollCacheExtent,
  });

  final ScrollController controller;
  final int itemCount;
  final String Function(int index) itemIdAt;
  final String Function(int index) itemSignatureAt;
  final Widget Function(BuildContext context, int index) itemBuilder;
  final AiMessageExtentCache cache;
  final String layoutKey;
  final ExtentCachedListViewController? listController;
  final EdgeInsetsGeometry padding;
  final ScrollCacheExtent? scrollCacheExtent;

  @override
  State<ExtentCachedListView> createState() => _ExtentCachedListViewState();
}

class _ExtentCachedListViewState extends State<ExtentCachedListView> {
  final Map<String, _RenderExtentReporter> _reporters = {};
  final Map<String, double> _pendingCorrections = {};
  bool _correctionScheduled = false;
  _ExtentChildDelegate? _delegate;

  @override
  void initState() {
    super.initState();
    widget.listController?._state = this;
  }

  @override
  void didUpdateWidget(covariant ExtentCachedListView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listController != widget.listController) {
      if (oldWidget.listController?._state == this) {
        oldWidget.listController?._state = null;
      }
      widget.listController?._state = this;
    }
  }

  @override
  void dispose() {
    if (widget.listController?._state == this) {
      widget.listController?._state = null;
    }
    super.dispose();
  }

  double? _offsetForIndex(int index) {
    final delegate = _delegate;
    if (delegate == null || index < 0 || index >= widget.itemCount) return null;
    final padding = widget.padding.resolve(Directionality.of(context));
    final average = delegate._knownCount > 0
        ? delegate._knownTotal / delegate._knownCount
        : 160.0;
    final prefix = delegate._sums.prefix(index);
    final before = prefix.sum + (index - prefix.count) * average;
    return padding.top + before;
  }

  void _jumpToIndex(int index, {double viewportAlignment = 0}) {
    if (!widget.controller.hasClients) return;
    final offset = _offsetForIndex(index);
    if (offset == null) return;
    final position = widget.controller.position;
    final target = (offset - position.viewportDimension * viewportAlignment)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    widget.controller.jumpTo(target);
  }

  void _onChildHeightChanged(String id, double delta) {
    if (!delta.isFinite || delta.abs() < 0.5) return;
    if (!widget.controller.hasClients) return;
    final position = widget.controller.position;
    // 用户正在拖动 / 惯性滑动时不插一脚：布局期间改偏移会打断手势，这是以前
    // “自动补偿”翻车的原路。等静止后内容高度自己再变化的场合（图片加载、折叠展开）
    // 才需要保持阅读锚点。
    if (position.isScrollingNotifier.value) return;
    _pendingCorrections[id] = (_pendingCorrections[id] ?? 0) + delta;
    if (_correctionScheduled) return;
    _correctionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyCorrections());
  }

  void _applyCorrections() {
    _correctionScheduled = false;
    final pending = Map<String, double>.of(_pendingCorrections);
    _pendingCorrections.clear();
    if (!mounted || pending.isEmpty || !widget.controller.hasClients) return;
    final position = widget.controller.position;
    if (position.isScrollingNotifier.value) return;
    final viewport = context.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    var correction = 0.0;
    for (final entry in pending.entries) {
      final reporter = _reporters[entry.key];
      if (reporter == null || !reporter.attached || !reporter.hasSize) continue;
      final top = reporter.localToGlobal(Offset.zero).dy - viewportTop;
      // 只有完全在视口上方的子项，高度变化才会推动下面正在看的内容；
      // 自己就跨在视口上沿的子项，顶边不动，不需要补偿。
      if (top + reporter.size.height <= 0.5) correction += entry.value;
    }
    if (correction.abs() < 0.5) return;
    // 已经在最底：上方内容变矮时框架会把 pixels 夹到新的末尾（否则会滚进空白），
    // 那一下已经“贴底”了，不能再按同一个差值往上补偿一次。变高时仍要补，
    // 才能继续停在新的末尾。
    if (correction < 0 &&
        position.maxScrollExtent - position.pixels <= 0.5) {
      return;
    }
    final next = (position.pixels + correction)
        .clamp(0.0, position.maxScrollExtent)
        .toDouble();
    if ((next - position.pixels).abs() < 0.5) return;
    // 帧后执行：此时没有布局阶段，`jumpTo` 不会撞上 RenderViewport 正在更新。
    position.jumpTo(next);
  }

  @override
  Widget build(BuildContext context) {
    final ids = <String>[];
    final signatures = <String>[];
    final heights = <double?>[];
    for (var i = 0; i < widget.itemCount; i++) {
      final id = widget.itemIdAt(i);
      final signature = widget.itemSignatureAt(i);
      ids.add(id);
      signatures.add(signature);
      heights.add(
        widget.cache.lookup(
          layoutKey: widget.layoutKey,
          messageId: id,
          signature: signature,
        ),
      );
    }

    late final _ExtentChildDelegate delegate;
    delegate = _ExtentChildDelegate(
      layoutKey: widget.layoutKey,
      ids: ids,
      signatures: signatures,
      heights: heights,
      cache: widget.cache,
      itemCount: widget.itemCount,
      builder: (BuildContext context, int index) {
        final id = ids[index];
        return _ExtentReporter(
          key: ValueKey('extent-reporter-$id'),
          id: id,
          signature: signatures[index],
          layoutKey: widget.layoutKey,
          onAttach: (RenderObject render) {
            if (render is _RenderExtentReporter) _reporters[id] = render;
          },
          onDetach: (RenderObject render) {
            if (identical(_reporters[id], render)) _reporters.remove(id);
          },
          onMeasured: (double height) => delegate.record(id, height),
          onHeightChanged: (double delta) => _onChildHeightChanged(id, delta),
          child: widget.itemBuilder(context, index),
        );
      },
    );
    _delegate = delegate;
    return ListView.custom(
      controller: widget.controller,
      padding: widget.padding,
      scrollCacheExtent: widget.scrollCacheExtent,
      childrenDelegate: delegate,
    );
  }
}

/// 负责“拿实测高度、并把这个高度写回缓存”的列表 delegate。
///
/// 总数只在**已建范围之后**按缓存 / 均值补齐；已建范围之前由 `SliverList` 自己的
/// 真实布局偏移负责，不能用另一份估计去覆盖，否则会跟框架的布局位置打架。
class _ExtentChildDelegate extends SliverChildBuilderDelegate {
  _ExtentChildDelegate({
    required this.layoutKey,
    required this.ids,
    required this.signatures,
    required this.heights,
    required this.cache,
    required int itemCount,
    required Widget Function(BuildContext, int) builder,
  }) : super(builder, childCount: itemCount) {
    _sums.ensure(ids.length);
    for (var i = 0; i < ids.length; i++) {
      _indexById[ids[i]] = i;
    }
    for (var i = 0; i < ids.length; i++) {
      final height = heights[i];
      if (height == null) continue;
      _knownCount++;
      _knownTotal += height;
      _sums.add(i, height, 1);
    }
  }

  final String layoutKey;
  final List<String> ids;
  final List<String> signatures;

  /// 与 [ids] 对齐的已知高度；测量后原地更新。
  final List<double?> heights;

  final AiMessageExtentCache cache;

  final _Fenwick _sums = _Fenwick();
  final Map<String, int> _indexById = {};
  int _knownCount = 0;
  double _knownTotal = 0;

  void record(String id, double height) {
    if (!height.isFinite || height <= 0) return;
    final index = _indexById[id];
    if (index == null) return;
    final old = heights[index];
    if (old != null && (old - height).abs() <= 0.01) return;
    heights[index] = height;
    if (old == null) {
      _knownCount++;
      _knownTotal += height;
      _sums.ensure(ids.length);
      _sums.add(index, height, 1);
    } else {
      final delta = height - old;
      _knownTotal += delta;
      _sums.ensure(ids.length);
      _sums.add(index, delta, 0);
    }
    cache.put(
      layoutKey: layoutKey,
      messageId: id,
      signature: signatures[index],
      height: height,
    );
  }

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) {
    if (_knownCount == 0 || heights.isEmpty) return null;
    final n = heights.length;
    final last = lastIndex.clamp(-1, n - 1);
    final tailStart = last + 1;
    _sums.ensure(n);
    final prefix = _sums.prefix(tailStart);
    final tailKnownSum = _knownTotal - prefix.sum;
    final tailKnownCount = _knownCount - prefix.count;
    final tailCount = n - tailStart;
    final average = _knownTotal / _knownCount;
    final tail = tailKnownSum + (tailCount - tailKnownCount) * average;
    // 已建范围的真实末尾为准；缓存只在它后面往后补。返回 null 会让框架退回到
    // “当前已建子项平均高度”，那样又回到老问题，所以有已知高度就一定要给出值。
    final total = trailingScrollOffset + tail;
    return total < trailingScrollOffset ? trailingScrollOffset : total;
  }
}

/// 只有少量数据的 Fenwick 树：点更新、前缀和都是 O(log n)。
///
/// 这里存的总数并不大，但列表每帧都可能重算尾部高度；如果每次都遍历未建条数，
/// 几千条消息的长会话里滚动就会变成 O(n) 的额外开销。数组按需扩容，第一次就能装下。
class _Fenwick {
  final List<double> _sum = <double>[0];
  final List<int> _count = <int>[0];
  int _n = 0;

  void ensure(int n) {
    if (n <= _n) return;
    while (_sum.length <= n) {
      _sum.add(0);
      _count.add(0);
    }
    _n = n;
  }

  void add(int index, double sumDelta, int countDelta) {
    final n = _n;
    if (index < 0 || index >= n) return;
    for (var i = index + 1; i <= n; i += i & -i) {
      _sum[i] += sumDelta;
      _count[i] += countDelta;
    }
  }

  ({double sum, int count}) prefix(int end) {
    var sum = 0.0;
    var count = 0;
    final n = _n;
    var i = end.clamp(0, n);
    while (i > 0) {
      sum += _sum[i];
      count += _count[i];
      i -= i & -i;
    }
    return (sum: sum, count: count);
  }
}

/// 子项外面的一层“量高度”代理。
class _ExtentReporter extends SingleChildRenderObjectWidget {
  const _ExtentReporter({
    super.key,
    required this.id,
    required this.signature,
    required this.layoutKey,
    required this.onAttach,
    required this.onDetach,
    required this.onMeasured,
    required this.onHeightChanged,
    required Widget super.child,
  });

  final String id;
  final String signature;
  final String layoutKey;
  final ValueChanged<RenderObject> onAttach;
  final ValueChanged<RenderObject> onDetach;
  final ValueChanged<double> onMeasured;
  final ValueChanged<double> onHeightChanged;

  @override
  _RenderExtentReporter createRenderObject(BuildContext context) =>
      _RenderExtentReporter(
        id: id,
        signature: signature,
        layoutKey: layoutKey,
        onAttach: onAttach,
        onDetach: onDetach,
        onMeasured: onMeasured,
        onHeightChanged: onHeightChanged,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderExtentReporter renderObject,
  ) {
    renderObject.update(
      id: id,
      signature: signature,
      layoutKey: layoutKey,
      onAttach: onAttach,
      onDetach: onDetach,
      onMeasured: onMeasured,
      onHeightChanged: onHeightChanged,
    );
  }
}

class _RenderExtentReporter extends RenderProxyBox {
  _RenderExtentReporter({
    required this.id,
    required this.signature,
    required this.layoutKey,
    required this.onAttach,
    required this.onDetach,
    required this.onMeasured,
    required this.onHeightChanged,
  });

  String id;
  String signature;
  String layoutKey;
  ValueChanged<RenderObject> onAttach;
  ValueChanged<RenderObject> onDetach;
  ValueChanged<double> onMeasured;
  ValueChanged<double> onHeightChanged;

  double? _lastHeight;

  void update({
    required String id,
    required String signature,
    required String layoutKey,
    required ValueChanged<RenderObject> onAttach,
    required ValueChanged<RenderObject> onDetach,
    required ValueChanged<double> onMeasured,
    required ValueChanged<double> onHeightChanged,
  }) {
    this.id = id;
    if (this.signature != signature) {
      this.signature = signature;
      // 消息内容变了但块高恰好没变：仍要让下一趟布局重新报一次，否则新签名
      // 在缓存里没有记录，总长会一直按均值兜底。
      _lastHeight = null;
      markNeedsLayout();
    }
    if (this.layoutKey != layoutKey) {
      this.layoutKey = layoutKey;
      // 宽度 / 字号 / 渲染版本变了：新布局下的高度不是“内容变高”，不能拿来补偿阅读位置。
      _lastHeight = null;
      markNeedsLayout();
    }
    this.onAttach = onAttach;
    this.onDetach = onDetach;
    this.onMeasured = onMeasured;
    this.onHeightChanged = onHeightChanged;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    onAttach(this);
  }

  @override
  void detach() {
    onDetach(this);
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    final last = _lastHeight;
    if (last == null || (height - last).abs() > 0.01) {
      _lastHeight = height;
      onMeasured(height);
      if (last != null) onHeightChanged(height - last);
    }
  }
}
