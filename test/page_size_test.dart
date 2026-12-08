import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:viewer/core/page_size.dart';
import 'package:viewer/core/settings_store.dart';

void main() {
  test('画廊自动排版：按网格实际区域排满一页，半排不算', () {
    // 1440 宽的窗口：扣掉侧栏与网格左右内边距后，7 列每格约 192.6 宽；
    // 664 高的网格能放下 3 整排（第 4 排会露半截），所以一页是 21 张。
    final metrics = galleryGridMetricsFor(const Size(1440, 664));
    expect(metrics.columns, 7);
    expect(metrics.rows, 3);
    expect(metrics.pageSize, 21);
    expect(
      metrics.cellExtent,
      inInclusiveRange(kGalleryCellMinExtent, kGalleryCellMaxExtent),
    );

    // 网格变高，多一整排；不是"多露半排"。
    final taller = galleryGridMetricsFor(const Size(1440, 900));
    expect(taller.rows, 4);
    expect(taller.pageSize, 28);
  });

  test('画廊自动排版：窄窗口仍给出一页，不会变成 0 张', () {
    for (final size in [
      const Size(360, 600),
      const Size(900, 600),
      const Size(400, 300),
    ]) {
      final metrics = galleryGridMetricsFor(size);
      expect(metrics.columns, greaterThanOrEqualTo(1));
      expect(metrics.rows, greaterThanOrEqualTo(1));
      expect(metrics.pageSize, greaterThanOrEqualTo(1));
      expect(metrics.pageSize, lessThanOrEqualTo(kGalleryPageSizeMax));
    }
  });

  test('画廊自动排版：每页不超过 120 格', () {
    final metrics = galleryGridMetricsFor(const Size(2400, 3000));
    expect(metrics.pageSize, lessThanOrEqualTo(kGalleryPageSizeMax));
  });

  test('提示词列表的自动每页数量：窗口越大排得越多，且夹在 8~120', () {
    final small = autoPageSizeFor(const Size(1000, 800));
    final large = autoPageSizeFor(const Size(2200, 1400));
    expect(large, greaterThan(small));
    for (final value in [small, large]) {
      expect(value, inInclusiveRange(8, 120));
    }
  });

  test('提示词列表的自动每页数量：窄窗口不扣侧边栏，极小窗口兜底 8 条', () {
    // 800 宽在 900 以下，是底部导航形态，内容区不扣 80 的侧栏。
    // 高度只够放 3 整排（第 4 排会被窗口底部切掉），所以是 4×3=12。
    expect(autoPageSizeFor(const Size(800, 800)), 12);
    expect(autoPageSizeFor(const Size(360, 360)), 8);
  });

  test('每页数量模式默认自动，认不出来的值也回自动', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsStore();
    await settings.load();
    expect(settings.pageSizeMode, PageSizeMode.auto);
    expect(PageSizeMode.parse('bogus'), PageSizeMode.auto);
    expect(PageSizeMode.parse('fixed'), PageSizeMode.fixed);
  });

  test('每页数量模式写进偏好，重启后仍是固定', () async {
    SharedPreferences.setMockInitialValues({
      'comfyhub.pageSizeMode': 'fixed',
      'comfyhub.pageSize': 40,
    });
    final settings = SettingsStore();
    await settings.load();
    expect(settings.pageSizeMode, PageSizeMode.fixed);
    expect(settings.pageSize, 40);
  });
}
