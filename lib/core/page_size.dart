import 'dart:math' as math;
import 'dart:ui' show Size;

import 'layout_constants.dart';

/// 画廊网格一格的宽度区间与格间距（与 `gallery_page.dart` 的 `SliverGridDelegate`
/// 保持一致）。
///
/// 上限决定"一行最多放多宽的一张图"，下限决定"再挤也不能小于多大的图"。
/// 自动排版在这个区间里挑列数：列数一变，格宽、可见行数与每页数量一起变。
const double kGalleryCellMaxExtent = 230;
const double kGalleryCellMinExtent = 170;
const double kGalleryCellSpacing = 10;

/// 画廊网格自身的左右 / 上下内边距。
const double kGalleryGridHorizontalPadding = 32;
const double kGalleryGridTopPadding = 8;
const double kGalleryGridBottomPadding = 16;

/// 一页最多的格子数（与设置里固定数量的滑杆上限同档）。
const int kGalleryPageSizeMax = 120;

/// 侧边导航栏占用的宽度（`NavigationRail` 的默认宽度）。
const double kNavRailWidth = 80;

/// 画廊自动排版的一次计算结果。
///
/// 它同时给三件事用：网格用 [columns] 排列、[cellExtent] 作为格宽上限、
/// [pageSize] 作为后端每页请求条数。三者必须来自同一次计算，否则会出现
/// "排了 7 列但每页只请求 12 张"这种半页空着的情况。
class GalleryGridMetrics {
  const GalleryGridMetrics({
    required this.columns,
    required this.rows,
    required this.cellExtent,
  });

  /// 一行放几格。
  final int columns;

  /// 一个完整可见的行数。
  final int rows;

  /// 这一列数下每格的实际宽度（逻辑像素，正方形格子即格高）。
  final double cellExtent;

  /// 这一页能完整放下的格子数。
  int get pageSize => columns * rows;
}

/// 按画廊网格的**实际可用区域**排出"铺满一页"的列数与行数。
///
/// [gridArea] 是网格自己拿到的空间（已经扣掉标题栏、筛选栏与翻页栏），不是窗口
/// 尺寸；这样筛选栏展开 / 收起、翻页栏变高变矮都不需要另写估算值。
///
/// 规则：
///   1. 列数在 [kGalleryCellMinExtent, kGalleryCellMaxExtent] 之间试，格宽必须落
///      在这个区间；
///   2. 每个列数按实际格宽算出**完整可见**的行数（半排不算，用户在页底看到半
///      排格子会以为页面被切了）；
///   3. 取"格子总数最多"的那一档；总数相同取格宽更大的一档，缩略图别为了凑数
///      变得太小；
///   4. 一页最多 [kGalleryPageSizeMax] 格，避免超大窗口一页解码上百张缩略图。
GalleryGridMetrics galleryGridMetricsFor(Size gridArea) {
  if (gridArea.width <= 0 || gridArea.height <= 0) {
    return const GalleryGridMetrics(
      columns: 1,
      rows: 1,
      cellExtent: kGalleryCellMaxExtent,
    );
  }

  final width = (gridArea.width - kGalleryGridHorizontalPadding).clamp(
    1.0,
    double.infinity,
  );
  final height =
      (gridArea.height -
              kGalleryGridTopPadding -
              kGalleryGridBottomPadding)
          .clamp(1.0, double.infinity);

  GalleryGridMetrics? best;
  for (var columns = 1; columns <= 12; columns++) {
    final cell = (width - (columns - 1) * kGalleryCellSpacing) / columns;
    if (cell < kGalleryCellMinExtent || cell > kGalleryCellMaxExtent) continue;

    var rows = ((height + kGalleryCellSpacing) /
            (cell + kGalleryCellSpacing))
        .floor();
    if (rows < 1) continue;
    // 一页最多 kGalleryPageSizeMax 格：行数受列数限制，不是所有列数都能用满
    // 12 行。
    final maxRows = math.max(1, kGalleryPageSizeMax ~/ columns);
    rows = math.min(rows, maxRows);

    final candidate = GalleryGridMetrics(
      columns: columns,
      rows: rows,
      cellExtent: cell,
    );
    if (best == null ||
        candidate.pageSize > best.pageSize ||
        (candidate.pageSize == best.pageSize &&
            candidate.cellExtent > best.cellExtent)) {
      best = candidate;
    }
  }
  if (best != null) return best;

  // 窗口窄到没有一档格宽能落在区间里（例如桌上把窗口拉到 500 宽）：退回
  // "按最大格宽分列"，一列放不下两格时至少保证还有一列一行，数量不会变成 0。
  final columns = (width / (kGalleryCellMaxExtent + kGalleryCellSpacing))
      .ceil()
      .clamp(1, 12);
  final cell = math.max(
    1.0,
    (width - (columns - 1) * kGalleryCellSpacing) / columns,
  );
  final rows = math
      .max(
        1,
        ((height + kGalleryCellSpacing) / (cell + kGalleryCellSpacing)).floor(),
      )
      .clamp(1, math.max(1, kGalleryPageSizeMax ~/ columns))
      .toInt();
  return GalleryGridMetrics(columns: columns, rows: rows, cellExtent: cell);
}

/// 画廊自动每页数量：只取 [galleryGridMetricsFor] 的格子数。
int autoGalleryPageSizeFor(Size gridArea) =>
    galleryGridMetricsFor(gridArea).pageSize;

/// 电脑端"排满一页"的每页数量（**提示词 / 标签列表**用）。
///
/// 画廊已经改成按自己的实际可用区域算（见 [galleryGridMetricsFor]）；这个函数
/// 保留给形态不是等宽网格的列表：它们的行高随内容变，按窗口尺寸估一个数量即可。
///
/// 判据是**窗口逻辑尺寸**。算法：
///   1. 扣掉侧边栏与左右内边距，按 240 一格算出列数；
///   2. 按实际格宽（列数定了之后会摊开）算出可见行数；
///   3. 列数 × 行数就是"排满一页"的条数，夹在 8~120（与设置里的滑杆同档）。
///
/// 高度扣掉的部分是标题栏、筛选栏、翻页条与网格上下内边距的估算值；它是
/// "排满一页"的近似，不要求逐像素精确。
int autoPageSizeFor(Size windowSize) {
  final rail = windowSize.width >= kWideLayoutMinWidth ? kNavRailWidth : 0.0;
  final width = (windowSize.width - rail - 32).clamp(1.0, double.infinity);
  final columns = (width / (kGalleryCellMaxExtent + kGalleryCellSpacing))
      .ceil()
      .clamp(1, 12);
  final cellWidth = (width - (columns - 1) * kGalleryCellSpacing) / columns;
  final height = (windowSize.height - 170).clamp(1.0, double.infinity);
  // 只算**完整可见**的行：多算一行会在窗口底部露出半排格子，用户看到的是
  // "这个窗口明明只放得下三排，却排了四排"。
  final rows = (height / (cellWidth + kGalleryCellSpacing))
      .floor()
      .clamp(1, 12);
  return (columns * rows).clamp(8, 120);
}
