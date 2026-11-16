// **深浅两套主题的颜色规则**（2026-11-16，把浅色的规则同步到深色时立的防线）。
//
// 规则只有一句：**越亮 = 越靠前**。抬起面 / 浮层比它下面的面亮，面板比正文靠后。
// 深浅不是镜像 —— "深色里抬起 = 变暗"是另一套观感。两套主题的差别只在**余量**：
//
//   * 浅色页面贴顶（surface 接近白），抬起只剩白这一格，对比度约 1.03，
//     **必须补一条 1px 描边**；
//   * 深色页面贴底，抬起有四五档可用，对比度约 1.30，**不画线**。
//
// 所以这里查的是**关系**（谁比谁亮、差够不够、描边是否由差值算出来），
// 不是钉死某个 `surfaceContainerX` —— 钉死令牌会把"浅色向白走"的规则又按回深色那套。
//
// ⚠ 页面里也不许再出现裸 `surfaceContainerX` 当角色用（见 docs/ui-conventions.md §10）。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:viewer/core/theme.dart';

void main() {
  final themes = <Brightness, ThemeData>{
    Brightness.light: AppTheme.build(Brightness.light),
    Brightness.dark: AppTheme.build(Brightness.dark),
  };

  test('抬起面在两套主题里都比页面亮（同一句规则，不是镜像）', () {
    themes.forEach((brightness, theme) {
      final scheme = theme.colorScheme;
      final raised = AppSurfaces.raised(scheme);
      final content = AppSurfaces.content(scheme);
      expect(
        raised.computeLuminance(),
        greaterThan(content.computeLuminance()),
        reason: '[${brightness.name}] 抬起面必须比页面亮 —— 这才是"浮起来"',
      );
    });
  });

  test('相邻两块不能同色：导航 / 工具条 / 侧栏 / 抬起面都要和正文分开', () {
    themes.forEach((brightness, theme) {
      final scheme = theme.colorScheme;
      final content = AppSurfaces.content(scheme);
      final roles = <String, Color>{
        'navigation': AppSurfaces.navigation(scheme),
        'band': AppSurfaces.band(scheme),
        'sidebar': AppSurfaces.sidebar(scheme),
        'raised': AppSurfaces.raised(scheme),
        'fill': AppSurfaces.fill(scheme),
      };
      roles.forEach((name, color) {
        expect(
          color,
          isNot(content),
          reason: '[${brightness.name}] $name 与正文同色，分区就靠猜了',
        );
      });
      // 嵌在卡片里的底不能和卡片同一档，否则输入框 / 代码块没有边界。
      expect(
        AppSurfaces.fill(scheme),
        isNot(AppSurfaces.raised(scheme)),
        reason: '[${brightness.name}] fill 与 raised 不能同色',
      );
    });
  });

  test('描边是算出来的：对比度低于门槛才补线', () {
    themes.forEach((brightness, theme) {
      final scheme = theme.colorScheme;
      final gap = AppSurfaces.contrastRatio(
        AppSurfaces.raised(scheme),
        AppSurfaces.content(scheme),
      );
      final border = AppSurfaces.raisedBorder(scheme);
      expect(
        border == null,
        gap >= AppSurfaces.minSeparation,
        reason:
            '[${brightness.name}] 描边与"差够不够"不一致（对比度 $gap，门槛 '
            '${AppSurfaces.minSeparation}）',
      );
    });

    // 两条具体结论（规则在两套主题上的实际落点）：
    expect(
      AppSurfaces.raisedBorder(themes[Brightness.light]!.colorScheme),
      isNotNull,
      reason: '浅色白卡压白页，只差约 1.03，必须有线',
    );
    expect(
      AppSurfaces.raisedBorder(themes[Brightness.dark]!.colorScheme),
      isNull,
      reason: '深色 High 对页面约 1.30，线会把卡片画成表格',
    );
  });

  test('浮层描边两套主题都给（菜单会压在任意面上）', () {
    themes.forEach((brightness, theme) {
      expect(
        AppSurfaces.floatingBorder(theme.colorScheme),
        isNotNull,
        reason: '[${brightness.name}] 菜单没有描边时，压在卡片上就分不出边界',
      );
    });
  });

  test('输入框 / 进度条 / 滑块轨道统一走 fill，不再各取 Highest', () {
    themes.forEach((brightness, theme) {
      final scheme = theme.colorScheme;
      final fill = AppSurfaces.fill(scheme);
      final reason = '[${brightness.name}]';
      expect(theme.inputDecorationTheme.fillColor, fill, reason: '$reason 输入框');
      expect(
        theme.progressIndicatorTheme.linearTrackColor,
        fill,
        reason: '$reason 线性进度条轨道',
      );
      expect(
        theme.progressIndicatorTheme.circularTrackColor,
        fill,
        reason: '$reason 环形进度条轨道',
      );
      expect(
        theme.sliderTheme.inactiveTrackColor,
        fill,
        reason: '$reason 滑块未激活轨道',
      );
    });
  });

  test('卡片 / 对话框 / 菜单 / 底部面板是同一档"浮起来的面"', () {
    themes.forEach((brightness, theme) {
      final scheme = theme.colorScheme;
      final raised = AppSurfaces.raised(scheme);
      final menuBg = theme.menuTheme.style?.backgroundColor?.resolve({});
      final popup = theme.popupMenuTheme;
      final reason = '[${brightness.name}]';

      expect(theme.cardTheme.color, raised, reason: '$reason 卡片');
      expect(theme.dialogTheme.backgroundColor, raised, reason: '$reason 对话框');
      expect(
        theme.bottomSheetTheme.backgroundColor,
        raised,
        reason: '$reason 底部面板',
      );
      expect(
        theme.bottomSheetTheme.modalBackgroundColor,
        raised,
        reason: '$reason 模态底部面板',
      );
      expect(menuBg, raised, reason: '$reason 菜单（MenuAnchor）');
      expect(popup.color, raised, reason: '$reason 旧 PopupMenu');

      // 菜单的描边走 floatingBorder（不是 raisedBorder）：它压在任意面上。
      final floating = AppSurfaces.floatingBorder(scheme);
      final menuShape = theme.menuTheme.style?.shape?.resolve({});
      expect(
        (menuShape as RoundedRectangleBorder?)?.side.color,
        floating,
        reason: '$reason 菜单描边',
      );
      expect(
        (popup.shape as RoundedRectangleBorder?)?.side.color,
        floating,
        reason: '$reason PopupMenu 描边',
      );
    });
  });

  test('卡片的描边跟着 raisedBorder（浅色有线、深色没有）', () {
    themes.forEach((brightness, theme) {
      final expected = AppSurfaces.raisedBorder(theme.colorScheme);
      final side = (theme.cardTheme.shape! as RoundedRectangleBorder).side;
      expect(
        side,
        expected == null ? BorderSide.none : BorderSide(color: expected),
        reason: '[${brightness.name}] 卡片描边必须来自 raisedBorder',
      );
    });
  });

  test('语义色在两套主题里都注册，且前景 / 容器不与语义色相同', () {
    themes.forEach((brightness, theme) {
      final colors = theme.extension<AppColors>();
      expect(colors, isNotNull, reason: '[${brightness.name}] AppColors 未注册');
      final reason = '[${brightness.name}]';
      for (final pair in <String, (Color, Color, Color)>{
        'success': (colors!.success, colors.onSuccess, colors.successContainer),
        'warning': (colors.warning, colors.onWarning, colors.warningContainer),
        'info': (colors.info, colors.onInfo, colors.infoContainer),
      }.entries) {
        final (base, on, container) = pair.value;
        expect(on, isNot(base), reason: '$reason ${pair.key} 的 on 色不能和底色相同');
        expect(
          container,
          isNot(base),
          reason: '$reason ${pair.key} 的容器色不能和底色相同',
        );
      }
    });
  });
}
