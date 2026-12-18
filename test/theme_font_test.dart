// 英文字体默认值 + 斜体等变种的防线。
//
// 英文统一用随包的 Google Sans；中文仍由 AppTheme.cjkFallback 接手。
// 主题里每个样式、以及直接覆盖 M3 默认值的组件级样式，都要带上它俩，
// 漏一处就会在那个角落退回系统默认字体。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:viewer/core/theme.dart';

void _expectGoogleSans(TextStyle? style, String where) {
  expect(style, isNotNull, reason: '$where 不该是空的');
  expect(
    style!.fontFamily,
    AppTheme.latinFontFamily,
    reason: '$where 没有使用 Google Sans',
  );
  expect(
    style.fontFamilyFallback,
    AppTheme.cjkFallback,
    reason: '$where 丢了中文兜底链',
  );
}

void main() {
  test('英文默认字体是随包的 Google Sans，中文仍首选思源黑体', () {
    expect(AppTheme.latinFontFamily, 'Google Sans');
    expect(AppTheme.primaryFontFamily(), AppTheme.latinFontFamily);
    expect(AppTheme.cjkFallback.first, 'Source Han Sans SC');
  });

  test('两套主题的全部文字样式都用 Google Sans 并保留中文兜底', () {
    for (final brightness in Brightness.values) {
      final theme = AppTheme.build(brightness);
      for (final entry in <String, TextTheme>{
        'textTheme': theme.textTheme,
        'primaryTextTheme': theme.primaryTextTheme,
      }.entries) {
        final styles = <String, TextStyle?>{
          'displayLarge': entry.value.displayLarge,
          'displayMedium': entry.value.displayMedium,
          'displaySmall': entry.value.displaySmall,
          'headlineLarge': entry.value.headlineLarge,
          'headlineMedium': entry.value.headlineMedium,
          'headlineSmall': entry.value.headlineSmall,
          'titleLarge': entry.value.titleLarge,
          'titleMedium': entry.value.titleMedium,
          'titleSmall': entry.value.titleSmall,
          'bodyLarge': entry.value.bodyLarge,
          'bodyMedium': entry.value.bodyMedium,
          'bodySmall': entry.value.bodySmall,
          'labelLarge': entry.value.labelLarge,
          'labelMedium': entry.value.labelMedium,
          'labelSmall': entry.value.labelSmall,
        };
        styles.forEach((name, style) {
          _expectGoogleSans(style, '[${brightness.name}] ${entry.key}.$name');
        });
      }
    }
  });

  test('覆盖 M3 默认值的组件级文案同样用 Google Sans', () {
    for (final brightness in Brightness.values) {
      final theme = AppTheme.build(brightness);
      final label = brightness.name;
      final styles = <String, TextStyle?>{
        'appBarTheme.titleTextStyle': theme.appBarTheme.titleTextStyle,
        'tabBarTheme.labelStyle': theme.tabBarTheme.labelStyle,
        'tabBarTheme.unselectedLabelStyle':
            theme.tabBarTheme.unselectedLabelStyle,
        'inputDecorationTheme.hintStyle': theme.inputDecorationTheme.hintStyle,
        'bannerTheme.contentTextStyle': theme.bannerTheme.contentTextStyle,
        'chipTheme.labelStyle': theme.chipTheme.labelStyle,
        'chipTheme.secondaryLabelStyle': theme.chipTheme.secondaryLabelStyle,
        'navigationRailTheme.selectedLabelTextStyle':
            theme.navigationRailTheme.selectedLabelTextStyle,
        'navigationRailTheme.unselectedLabelTextStyle':
            theme.navigationRailTheme.unselectedLabelTextStyle,
        'tooltipTheme.textStyle': theme.tooltipTheme.textStyle,
      };
      styles.forEach(
        (name, style) => _expectGoogleSans(style, '[$label] $name'),
      );
      for (final states in const [
        {WidgetState.selected},
        <WidgetState>{},
        {WidgetState.disabled},
      ]) {
        _expectGoogleSans(
          theme.navigationBarTheme.labelTextStyle?.resolve(states),
          '[$label] navigationBarTheme.labelTextStyle$states',
        );
      }
    }
  });

  test('pubspec 登记了 Google Sans 的 400~700 字重及对应斜体文件', () {
    final raw = File('pubspec.yaml').readAsStringSync();
    expect(raw, contains('family: Google Sans'));

    // asset → (weight, italic)
    const variants = <String, (String, bool)>{
      'GoogleSans-Regular.ttf': ('400', false),
      'GoogleSans-Italic.ttf': ('400', true),
      'GoogleSans-Medium.ttf': ('500', false),
      'GoogleSans-MediumItalic.ttf': ('500', true),
      'GoogleSans-SemiBold.ttf': ('600', false),
      'GoogleSans-SemiBoldItalic.ttf': ('600', true),
      'GoogleSans-Bold.ttf': ('700', false),
      'GoogleSans-BoldItalic.ttf': ('700', true),
    };
    variants.forEach((file, spec) {
      final asset = 'assets/fonts/$file';
      final fontFile = File(asset);
      expect(fontFile.existsSync(), isTrue, reason: '$asset 不存在');
      expect(fontFile.lengthSync(), greaterThan(1024), reason: '$asset 不是有效字体');

      final start = raw.indexOf('- asset: $asset');
      expect(start, greaterThanOrEqualTo(0), reason: 'pubspec 没有登记 $asset');
      final next = raw.indexOf('- asset:', start + 1);
      final block = raw.substring(start, next == -1 ? raw.length : next);
      expect(block, contains('weight: ${spec.$1}'), reason: '$asset 字重不对');
      if (spec.$2) {
        expect(
          block,
          contains('style: italic'),
          reason: '$asset 缺少 style: italic',
        );
      } else {
        expect(block, isNot(contains('style: italic')), reason: '$asset 不是斜体');
      }
    });
  });
}
