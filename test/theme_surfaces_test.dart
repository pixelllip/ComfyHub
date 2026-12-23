// **深浅两套主题的颜色规则**（2026-11-16，把浅色的规则同步到深色时立的防线）。
//
// 规则分两层：
//
// ① **壳层永远在正文后面**：navigation 比正文暗（浅色 High / 深色 Lowest），
//    且浅色也要跨过 minSeparation（原先 Low 对 surface 只有约 1.05，几乎分不开）。
//    它是窗口最外圈的导航栏，要"退到后面"，不跟容器序列走。
// ② **面上的角色按"离正文的步数"**，两套主题步数相同，方向由配色序列给出：
//      0 步  content = surface
//      1 步  band / sidebar = Low
//      2 步  fill = Container
//      最远  raised = 浅色 Lowest（白）/ 深色 High
//
// 浅色的 raised 是唯一反着走的一档 —— 序列里没有比 surface 更亮的面。
//
// 描边由**对比度**决定：浅色白卡对白页约 1.03（补线），深色 High 对页面约 1.30
// （不画线）。浮层另有一条规则：它可能压在任意面上，两套主题都给线。
//
// ⚠ 这里查的是"角色 ↔ 序列档位"和"角色之间的关系"，不是某个绝对颜色值。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:viewer/core/theme.dart';

void main() {
  final themes = <Brightness, ThemeData>{
    Brightness.light: AppTheme.build(Brightness.light),
    Brightness.dark: AppTheme.build(Brightness.dark),
  };

  test('壳层（导航栏）永远比正文暗 —— 深色里也不会浮到正文前面', () {
    themes.forEach((brightness, theme) {
      final s = theme.colorScheme;
      expect(
        AppSurfaces.navigation(s).computeLuminance(),
        lessThan(AppSurfaces.content(s).computeLuminance()),
        reason: '[${brightness.name}] 导航栏要退到正文后面，不能比正文亮',
      );
    });
    expect(
      AppSurfaces.navigation(themes[Brightness.light]!.colorScheme),
      themes[Brightness.light]!.colorScheme.surfaceContainerHigh,
      reason: '浅色导航栏要取比正文深两档的 High，才和正文分得开',
    );
    expect(
      AppSurfaces.navigation(themes[Brightness.dark]!.colorScheme),
      themes[Brightness.dark]!.colorScheme.surfaceContainerLowest,
      reason: '深色里唯一比 surface 更暗的容器档就是 Lowest',
    );
  });

  test('浅色导航栏靠颜色本身与正文分开（跨过对比度门槛）', () {
    final light = themes[Brightness.light]!.colorScheme;
    final gap = AppSurfaces.contrastRatio(
      AppSurfaces.navigation(light),
      AppSurfaces.content(light),
    );
    expect(
      gap,
      greaterThanOrEqualTo(AppSurfaces.minSeparation),
      reason: '导航栏与正文的对比度 $gap 低于门槛，浅色下又会糊成一片',
    );
    // 浅色导航栏也要和并列的二级面板（Low）分开，不能同色连成一片。
    expect(
      AppSurfaces.navigation(light),
      isNot(AppSurfaces.sidebar(light)),
      reason: '导航栏与侧栏同色时，两块相邻区域会连成一片',
    );
  });

  test('同一角色在两套主题里走同样的步数（方向由配色序列决定）', () {
    themes.forEach((brightness, theme) {
      final s = theme.colorScheme;
      final reason = '[${brightness.name}]';
      expect(AppSurfaces.content(s), s.surface, reason: '$reason 正文 = surface');
      for (final role in <String, Color>{
        'band': AppSurfaces.band(s),
        'sidebar': AppSurfaces.sidebar(s),
      }.entries) {
        expect(
          role.value,
          s.surfaceContainerLow,
          reason: '$reason ${role.key} 是离正文 1 步',
        );
      }
      expect(
        AppSurfaces.fill(s),
        s.surfaceContainer,
        reason: '$reason fill 是离正文 2 步',
      );
    });

    // raised 是最远一步：浅色的序列里没有比 surface 更亮的面，只能取白。
    expect(
      AppSurfaces.raised(themes[Brightness.light]!.colorScheme),
      themes[Brightness.light]!.colorScheme.surfaceContainerLowest,
    );
    expect(
      AppSurfaces.raised(themes[Brightness.dark]!.colorScheme),
      themes[Brightness.dark]!.colorScheme.surfaceContainerHigh,
    );
  });

  test('抬起面在两套主题里都比页面亮（"抬起来"这个方向不变）', () {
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

  test('凹槽比并列面板离正文更远（2 步 > 1 步）', () {
    themes.forEach((brightness, theme) {
      final s = theme.colorScheme;
      final content = AppSurfaces.content(s);
      final fillGap = AppSurfaces.contrastRatio(AppSurfaces.fill(s), content);
      final bandGap = AppSurfaces.contrastRatio(AppSurfaces.band(s), content);
      expect(
        fillGap,
        greaterThan(bandGap),
        reason: '[${brightness.name}] fill 应比 band 更远离正文（$fillGap 对 $bandGap）',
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

  test('raisedBox 默认描边，bordered:false 两套主题都不画线', () {
    themes.forEach((brightness, theme) {
      final border = AppSurfaces.raisedBorder(theme.colorScheme);
      final defaultBox = AppSurfaces.raisedBox(theme);
      if (border == null) {
        expect(defaultBox.border, isNull);
      } else {
        expect(
          (defaultBox.border! as Border).top.color,
          border,
          reason: '[${brightness.name}] 默认仍按对比度补线',
        );
      }

      final toolBox = AppSurfaces.raisedBox(theme, bordered: false);
      expect(toolBox.border, isNull, reason: '[${brightness.name}] 工具卡壳不画边界');
      expect(toolBox.color, AppSurfaces.raised(theme.colorScheme));
    });
  });

  test('浅色输入框是白底 + outline 描边，深色沿用 fill；进度条 / 滑块轨道走 fill', () {
    themes.forEach((brightness, theme) {
      final scheme = theme.colorScheme;
      final fill = AppSurfaces.fill(scheme);
      final reason = '[${brightness.name}]';
      expect(
        theme.inputDecorationTheme.fillColor,
        AppSurfaces.inputFill(scheme),
        reason: '$reason 输入框底色',
      );
      final enabledBorder =
          theme.inputDecorationTheme.enabledBorder! as OutlineInputBorder;
      if (brightness == Brightness.light) {
        expect(
          AppSurfaces.inputFill(scheme),
          scheme.surfaceContainerLowest,
          reason: '$reason 输入框取最亮一档（白），不跟随动态取色染色',
        );
        expect(
          AppSurfaces.inputFill(scheme),
          const Color(0xFFFFFFFF),
          reason: '$reason 输入框内是白色',
        );
        expect(
          enabledBorder.borderSide.style,
          isNot(BorderStyle.none),
          reason: '$reason 白底压在白卡上必须有描边',
        );
        expect(enabledBorder.borderSide.color, scheme.outline);
        final gap = AppSurfaces.contrastRatio(
          scheme.outline,
          AppSurfaces.inputFill(scheme),
        );
        expect(gap, greaterThan(2.5), reason: '$reason 输入框描边对白底要看得清（当前 $gap）');
      } else {
        expect(
          AppSurfaces.inputFill(scheme),
          fill,
          reason: '$reason 深色输入框保持 fill',
        );
        expect(
          enabledBorder.borderSide.style,
          BorderStyle.none,
          reason: '$reason 深色输入框靠底色差，不画线',
        );
      }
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

  test('系统强调色把浅色容器染成粉色时，输入框内仍是纯白', () {
    final theme = AppTheme.build(
      Brightness.light,
      seedColor: const Color(0xFFB3261E),
    );
    expect(
      theme.colorScheme.surfaceContainer,
      isNot(const Color(0xFFFFFFFF)),
      reason: '这个种子下容器色带明显色相，用于复现浅色输入框被染色的现场',
    );
    expect(theme.inputDecorationTheme.fillColor, const Color(0xFFFFFFFF));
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
