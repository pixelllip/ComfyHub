import 'package:material_ui/material_ui.dart';

/// 统一的按压反馈：本地透明 `Material` + `InkWell`。
///
/// 可点区域经常直接放在 `Container` 等带底色的组件里。`InkWell` 只把水波纹
/// 画在最近的 `Material` 上；如果没有本地 `Material`，波纹会落在父层底色下面，
/// 表现就是"点了没有反馈"。这里给每个可点区域自带一层透明 `Material`，
/// 默认使用主题统一的 splash / hover / focus 反馈。
///
/// [foreground] 用于完全被不透明内容盖住的区域（图片、视频或自带实色底的面）：
/// 把反馈层叠在内容上方，否则水波纹仍会被子内容遮住。带内层可点控件的行不要
/// 打开它，避免覆盖层抢走内层点击。
class AppPressable extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final BorderRadius? borderRadius;
  final bool foreground;
  final ValueChanged<bool>? onHover;
  final ValueChanged<bool>? onFocusChange;
  final FocusNode? focusNode;
  final bool autofocus;
  final Color? hoverColor;
  final Color? highlightColor;
  final Color? splashColor;
  final Color? focusColor;
  final InteractiveInkFeatureFactory? splashFactory;

  const AppPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.borderRadius = const BorderRadius.all(Radius.circular(8)),
    this.foreground = false,
    this.onHover,
    this.onFocusChange,
    this.focusNode,
    this.autofocus = false,
    this.hoverColor,
    this.highlightColor,
    this.splashColor,
    this.focusColor,
    this.splashFactory,
  });

  InkWell _well({required Widget wellChild}) => InkWell(
    onTap: onTap,
    onLongPress: onLongPress,
    onHover: onHover,
    onFocusChange: onFocusChange,
    focusNode: focusNode,
    autofocus: autofocus,
    borderRadius: borderRadius,
    hoverColor: hoverColor,
    highlightColor: highlightColor,
    splashColor: splashColor,
    focusColor: focusColor,
    splashFactory: splashFactory,
    child: wellChild,
  );

  @override
  Widget build(BuildContext context) {
    if (!foreground) {
      return Material(
        type: MaterialType.transparency,
        child: _well(wellChild: child),
      );
    }
    if (onTap == null && onLongPress == null) return child;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        Positioned.fill(
          child: Material(
            type: MaterialType.transparency,
            borderRadius: borderRadius,
            clipBehavior: Clip.antiAlias,
            child: _well(wellChild: const SizedBox.expand()),
          ),
        ),
      ],
    );
  }
}
