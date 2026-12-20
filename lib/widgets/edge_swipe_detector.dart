// 窄屏的侧栏边缘唤醒手势。
//
// 用 RawGestureDetector 参与手势竞技场，而不是在页面上盖一层透明的点击区：
// 后者会把边缘 16% 里的按钮、滚动、文字选择统统吃掉。这里只有在带内起手、
// 向内横滑够远的一根手指才会触发回调；点击、纵向滚动与横向滚动列表仍由
// 原来的控件赢得手势。

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../core/layout_constants.dart';

/// 从屏幕左右边缘向内横滑时调用对应回调。
///
/// 起手范围是屏宽的 [kAiEdgeSwipeZoneFraction]；从外缘往屏幕中间滑，
/// 滑过的距离至少 [kAiEdgeSwipeMinDistance] 才触发。只认触摸 / 手写笔，
/// 鼠标拖动留给桌面交互。
class EdgeSwipeDetector extends StatelessWidget {
  final Widget child;

  /// 从左 16% 带内起手、向右滑。
  final VoidCallback? onSwipeFromLeft;

  /// 从右 16% 带内起手、向左滑。
  final VoidCallback? onSwipeFromRight;

  const EdgeSwipeDetector({
    super.key,
    required this.child,
    this.onSwipeFromLeft,
    this.onSwipeFromRight,
  });

  @override
  Widget build(BuildContext context) {
    if (onSwipeFromLeft == null && onSwipeFromRight == null) return child;
    final width = MediaQuery.sizeOf(context).width;
    final zone = width * kAiEdgeSwipeZoneFraction;
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      gestures: {
        _EdgeSwipeGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<_EdgeSwipeGestureRecognizer>(
              () => _EdgeSwipeGestureRecognizer(debugOwner: this),
              (recognizer) {
                recognizer
                  ..leftZoneRight = onSwipeFromLeft == null ? -1 : zone
                  ..rightZoneLeft = onSwipeFromRight == null
                      ? double.infinity
                      : width - zone
                  ..minDistance = kAiEdgeSwipeMinDistance
                  ..onSwipeRight = onSwipeFromLeft
                  ..onSwipeLeft = onSwipeFromRight;
              },
            ),
      },
      child: child,
    );
  }
}

class _EdgeSwipeGestureRecognizer extends HorizontalDragGestureRecognizer {
  _EdgeSwipeGestureRecognizer({super.debugOwner}) {
    dragStartBehavior = DragStartBehavior.down;
    onUpdate = _handleUpdate;
    onEnd = _handleEnd;
    onCancel = _handleCancel;
  }

  double leftZoneRight = -1;
  double rightZoneLeft = double.infinity;
  double minDistance = kAiEdgeSwipeMinDistance;

  /// 从左缘起手、向右滑。
  VoidCallback? onSwipeRight;

  /// 从右缘起手、向左滑。
  VoidCallback? onSwipeLeft;

  int? _pointer;
  bool _fromLeft = false;
  VoidCallback? _action;
  double _excursion = 0;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_pointer != null) return;
    final kind = event.kind;
    if (kind != PointerDeviceKind.touch &&
        kind != PointerDeviceKind.stylus &&
        kind != PointerDeviceKind.invertedStylus) {
      return;
    }
    final x = event.position.dx;
    final fromLeft = x <= leftZoneRight && onSwipeRight != null;
    final fromRight = x >= rightZoneLeft && onSwipeLeft != null;
    if (!fromLeft && !fromRight) return;
    _pointer = event.pointer;
    _fromLeft = fromLeft;
    _action = fromLeft ? onSwipeRight : onSwipeLeft;
    _excursion = 0;
    super.addAllowedPointer(event);
  }

  void _handleUpdate(DragUpdateDetails details) {
    final dx = details.primaryDelta ?? 0;
    final towardCenter = _fromLeft ? dx : -dx;
    if (towardCenter > 0) _excursion += towardCenter;
  }

  void _handleEnd(DragEndDetails details) {
    final action = _action;
    final shouldOpen = _excursion >= minDistance;
    _reset();
    if (shouldOpen) action?.call();
  }

  void _handleCancel() => _reset();

  void _reset() {
    _pointer = null;
    _action = null;
    _excursion = 0;
  }
}
