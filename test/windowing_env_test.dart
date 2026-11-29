// Desktop Windowing（多窗口）的两条硬约束，2026-11-29 实测钉住。
//
// ## 为什么要扫 SDK 源码
//
// 这个功能只在 Flutter **master** 分支上可用：`features.dart` 的 `windowingFeature`
// 只写了 `master: FeatureChannelSetting(available: true)`。stable 上 `available`
// 为假，`flutter config --enable-windowing` 设成 true 也**会被静默忽略**，
// 于是 `WindowController(...)` 抛 `Unsupported operation: Windowing APIs are not
// enabled` —— 而界面表现只是"点了没反应"（2026-11-29 用 3.50.1 stable 原样踩到）。
//
// 用例跑在 VM 里、没有 WindowOwner，**建窗行为本身测不到**（只能 `flutter run -d
// windows` 上手验）。所以这里只钉两件在源码里查得到的事：
//   ① 本机 Flutter SDK 的 windowing feature 对**当前 channel** 是可用的；
//   ② 详情页四个入口都接了 `DetailWindowManager`，没有哪一处漏成了只走 Navigator。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 从 `flutter --version` 读出 channel（与 SDK 自己 `getBranchName()` 同源）。
String _flutterChannel() {
  final flutterBin = Platform.environment['FLUTTER_ROOT'] != null
      ? '${Platform.environment['FLUTTER_ROOT']}\\bin\\flutter.bat'
      : 'flutter';
  final r = Process.runSync(flutterBin, ['--version']);
  final text = '${r.stdout}${r.stderr}';
  final m = RegExp(r'channel\s+(\S+)').firstMatch(text);
  return m?.group(1) ?? '';
}

void main() {
  test('Flutter SDK 的 windowing feature 对当前 channel 可用', () {
    final root = Platform.environment['FLUTTER_ROOT'];
    if (root == null || root.isEmpty) {
      markTestSkipped('没有 FLUTTER_ROOT，跳过（只在 flutter test 里跑得起来）');
      return;
    }

    final features = File(
      '$root\\packages\\flutter_tools\\lib\\src\\features.dart',
    );
    expect(features.existsSync(), isTrue, reason: '找不到 flutter_tools 的 features.dart');

    final source = features.readAsStringSync();
    final start = source.indexOf('const windowingFeature');
    expect(start, greaterThan(0), reason: 'features.dart 里找不到 windowingFeature');
    final block = source.substring(start, start + 400);

    expect(
      block.contains("runtimeId: 'windowing'"),
      isTrue,
      reason: 'windowingFeature 的定义变了，这条用例要按新写法更新',
    );

    final channel = _flutterChannel();
    expect(
      channel,
      isNotEmpty,
      reason: '读不出 Flutter channel —— `flutter --version` 的输出格式变了',
    );

    // windowing 只有 master 分支的 FeatureChannelSetting 是 available: true。
    // 在别的 channel 上跑这条用例 = 多窗口一定开不出来（而且是静默的）。
    expect(
      channel,
      'master',
      reason:
          '当前 Flutter channel 是 "$channel"，但多窗口（Windowing API）只在 master 可用。'
          '稳定版上 windowingFeature 的 available 为假，flutter config --enable-windowing '
          '会被静默忽略，点了详情没有任何反应。切回 SDK 的 master 分支后重跑。',
    );
  });

  test('四个详情入口都接了 DetailWindowManager，没有漏网之鱼', () {
    // 入口文件 → 期望出现的调用
    final entries = <String, String>{
      'lib/pages/gallery_page.dart': 'openMediaDetail',
      'lib/pages/cards_page.dart': 'openMediaDetail',
      'lib/pages/tag_results_page.dart': 'openMediaDetail',
      'lib/pages/prompt_detail_page.dart': 'openMediaDetail',
      'lib/pages/prompts_page.dart': 'openPromptDetail',
      'lib/widgets/workflow_blueprint_page.dart': 'openWorkflowBlueprint',
    };

    for (final e in entries.entries) {
      final f = File(e.key);
      expect(f.existsSync(), isTrue, reason: '找不到入口文件 ${e.key}');
      final src = f.readAsStringSync();
      expect(
        src.contains('DetailWindowManager.supported'),
        isTrue,
        reason: '${e.key} 没有判断 DetailWindowManager.supported —— 会绕过独立窗口',
      );
      expect(
        src.contains('DetailWindowManager.${e.value}'),
        isTrue,
        reason: '${e.key} 没有调用 DetailWindowManager.${e.value}',
      );
    }
  });
}
