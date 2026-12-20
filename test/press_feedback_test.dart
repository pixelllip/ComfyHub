import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/widgets/pressable.dart';

void main() {
  testWidgets('AppPressable 在普通和前景两种模式都提供本地 Material 与点击反馈', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppPressable(
                  key: const Key('plain-pressable'),
                  onTap: () => taps++,
                  child: const SizedBox(width: 80, height: 32),
                ),
                AppPressable(
                  key: const Key('foreground-pressable'),
                  foreground: true,
                  onTap: () => taps++,
                  child: const ColoredBox(
                    color: Colors.blue,
                    child: SizedBox(width: 80, height: 32),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    for (final key in const ['plain-pressable', 'foreground-pressable']) {
      final target = find.byKey(Key(key));
      expect(
        find.descendant(
          of: target,
          matching: find.byWidgetPredicate(
            (w) => w is Material && w.type == MaterialType.transparency,
          ),
        ),
        findsOneWidget,
        reason: '$key 要自带透明 Material，水波纹才不会被父层底色盖住',
      );
      await tester.tap(target);
    }
    expect(taps, 2);
  });

  test('全仓可点区域统一走 AppPressable，不再裸用 InkWell 或 NoSplash', () {
    final rawInk = RegExp(r'\bInkWell\s*\(');
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('pressable.dart')) continue;
      final source = entity.readAsStringSync();
      if (rawInk.hasMatch(source) || source.contains('NoSplash')) {
        offenders.add(entity.path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '裸 InkWell 会画在外层底色下面，NoSplash 会直接取消水波纹；'
          '统一用 AppPressable（前景内容用 foreground: true）',
    );
  });
}
