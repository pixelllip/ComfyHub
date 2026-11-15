// 界面外观（深色 / 浅色 / 跟随系统）的回归。
//
// 这条链路有三段，任一段中断都表现为"点击无反应"或"下次启动恢复原值"：
//   ① 偏好：`SettingsStore` 默认深色、写盘、冷启动读回来；
//   ② 脏值：认不出的值（老版本写的 / 手改过的偏好）回默认，**不许抛** ——
//      它在 App 启动路径上，抛了就是白屏；
//   ③ 接线：`MaterialApp.themeMode` 跟着 `SettingsStore` 的通知走
//      （`ComfyHubApp` 里那个 `ListenableBuilder`）。
//
// ⚠ 真源只有一处：`SettingsStore.themeMode`。别在页面里自己存一份 ——
// 那样设置页的 chip 和真正生效的主题会各说各话。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/app.dart';
import 'package:viewer/core/backend_launcher.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/core/theme.dart';
import 'package:viewer/pages/ai_home_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认深色；选了浅色会落盘，冷启动读得回来', () async {
    SharedPreferences.setMockInitialValues({});

    final first = SettingsStore();
    await first.load();
    expect(first.themeMode, AppThemeMode.dark, reason: '默认必须是深色：它是存量用户原有的外观');

    await first.setThemeMode(AppThemeMode.light);
    expect(
      (await SharedPreferences.getInstance()).getString('comfyhub.themeMode'),
      'light',
      reason: '真源要落在偏好里，否则关掉 App 就丢了',
    );

    // 模拟下次冷启动
    final second = SettingsStore();
    await second.load();
    expect(second.themeMode, AppThemeMode.light);
  });

  test('偏好里是认不出的值 → 回默认，不抛（启动路径上不许崩）', () async {
    SharedPreferences.setMockInitialValues({
      'comfyhub.themeMode': 'darkmode-v2',
    });

    final settings = SettingsStore();
    await settings.load();
    expect(settings.themeMode, AppThemeMode.dark);
  });

  // 浅色模式"看起来闷"的那类回归（2026-11-15 用户报"浅色观感不舒服"）：
  // 深色主题里"抬起来"= 比页面亮一档（surfaceContainerHigh），浅色主题照搬这条
  // 会得到一块**比页面深的灰** —— 大卡片、侧栏、对话框全变灰块。
  // 规则：浅色向白走（surfaceContainerLowest）+ 一像素描边；深色保持原样。
  test('浅色主题：卡片/对话框是白底 + 描边，侧栏不再用 High 那层灰；深色保持不变', () {
    final light = AppTheme.build(Brightness.light);
    final dark = AppTheme.build(Brightness.dark);

    expect(
      light.cardTheme.color,
      light.colorScheme.surfaceContainerLowest,
      reason: '浅色的卡片要往白走，不能是比页面更深的灰',
    );
    final lightCardSide =
        (light.cardTheme.shape! as RoundedRectangleBorder).side;
    expect(lightCardSide.color, light.colorScheme.outlineVariant);
    expect(
      lightCardSide.width,
      1,
      reason: '白卡压在白底上，边界只剩这条线',
    );
    expect(
      light.dialogTheme.backgroundColor,
      light.colorScheme.surfaceContainerLowest,
    );
    expect(
      AppSurfaces.sidebar(light.colorScheme),
      light.colorScheme.surfaceContainerLow,
      reason: '侧栏也别再压一层灰',
    );

    // 深色主题一个字都不许动（用户明确说深色观感合适）
    expect(dark.cardTheme.color, dark.colorScheme.surfaceContainerHigh);
    expect(
      (dark.cardTheme.shape! as RoundedRectangleBorder).side,
      BorderSide.none,
      reason: '深色下描边会把卡片画成表格',
    );
    expect(
      dark.dialogTheme.backgroundColor,
      dark.colorScheme.surfaceContainerHigh,
    );
    expect(
      AppSurfaces.sidebar(dark.colorScheme),
      dark.colorScheme.surfaceContainerHigh,
    );
  });

  // 设置页点一下 chip 就要立刻换肤 —— 钉住的是 `ComfyHubApp` 那层 ListenableBuilder：
  // 缺少它时，`settings` 变化但 `MaterialApp` 不重建，表现为"点击无反应"。
  testWidgets('切换外观后整个界面立刻跟着变（不需要重启 App）', (tester) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 关掉"启动时自动拉起服务"，免得测试真去连本机后端
    SharedPreferences.setMockInitialValues({
      'comfyhub.autoStartBackend': false,
      'comfyhub.themeMode': 'light',
    });
    final settings = SettingsStore();
    await settings.load();
    final launcher = BackendLauncher(settings);
    addTearDown(launcher.dispose);

    await tester.pumpWidget(
      ComfyHubApp(settings: settings, launcher: launcher),
    );
    await tester.pumpAndSettle();

    // 落地页是 AI 工作台（AIH-001）；这里只借它拿一个"在 App 里面"的 context
    final context = tester.element(find.byType(AiHomePage));
    expect(
      Theme.of(context).brightness,
      Brightness.light,
      reason: '偏好是浅色，就该装浅色主题',
    );

    await settings.setThemeMode(AppThemeMode.dark);
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(AiHomePage))).brightness,
      Brightness.dark,
      reason: '改完偏好要立刻生效（ListenableBuilder 那一层）',
    );
  });
}
