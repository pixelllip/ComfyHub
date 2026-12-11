import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:viewer/core/page_size.dart';
import 'package:viewer/core/theme.dart';
import 'package:viewer/widgets/common.dart';
import 'package:viewer/widgets/paged_swipe.dart';

/// 安全（非 NSFW）的示例缩略图；在 `setUpAll` 里解码好，`RawImage` 同步画出来。
final List<ui.Image> _sampleImages = <ui.Image>[];

const _samplePaths = <String>[
  r'storage\ai-thumbs\00000000-000c-4010-a09a.jpg',
  r'storage\ai-thumbs\00000000-000c-4dd2-a116.jpg',
  r'storage\ai-thumbs\00000000-000c-47c1-aa7c.jpg',
  r'storage\ai-thumbs\00000000-000c-423f-a77a.jpg',
  r'storage\ai-thumbs\00000000-000c-4355-a51c.jpg',
  r'storage\ai-thumbs\00000000-000c-4017-a57b.jpg',
  r'storage\ai-thumbs\00000000-000c-4612-a58c.jpg',
  r'storage\ai-thumbs\00000000-000c-4e79-a706.jpg',
];

/// 生成设计预渲染图（只写 .tmp/，不参与 App 构建）。
void main() {
  setUpAll(() async {
    await _loadFont('Source Han Sans SC', r'C:\Windows\Fonts\msyh.ttc');
    await _loadFont(
      'MaterialIcons',
      r'C:\Users\Administrator\flutter\bin\cache\artifacts\material_fonts\materialicons-regular.otf',
    );
  });

  testWidgets('wide dark', (tester) async {
    await _render(tester, brightness: Brightness.dark, size: const Size(1440, 920), out: '.tmp/gallery_preview_wide_dark.png');
  });

  testWidgets('wide light', (tester) async {
    await _render(tester, brightness: Brightness.light, size: const Size(1440, 920), out: '.tmp/gallery_preview_wide_light.png');
  });

  testWidgets('narrow dark', (tester) async {
    await _render(tester, brightness: Brightness.dark, size: const Size(360, 800), out: '.tmp/gallery_preview_narrow_dark.png');
  });

  testWidgets('chrome', (tester) async {
    await _renderChrome(tester);
  });

  testWidgets('bar detail', (tester) async {
    await _renderBarDetail(tester);
  });
}

Future<void> _renderChrome(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1440, 500);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final theme = AppTheme.build(Brightness.dark);
  await tester.pumpWidget(
    RepaintBoundary(
      key: const Key('preview-root'),
      child: MaterialApp(
        theme: theme,
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          appBar: AppBar(
            title: const Text('画廊'),
            actions: [
              IconButton(tooltip: '多选', icon: const Icon(Icons.checklist), onPressed: () {}),
              IconButton(tooltip: '重新自动整理', icon: const Icon(Icons.auto_awesome_motion), onPressed: () {}),
              IconButton(tooltip: '上传产物', icon: const Icon(Icons.add_photo_alternate_outlined), onPressed: () {}),
              IconButton(tooltip: '刷新', icon: const Icon(Icons.refresh), onPressed: () {}),
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              const _PreviewToolbar(),
              Expanded(
                child: ColoredBox(
                  color: AppSurfaces.content(theme.colorScheme),
                  child: Center(
                    child: Text(
                      '网格区域（预渲染省略）',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ),
                ),
              ),
              PageBar(
                page: 1,
                pages: 3,
                onChanged: (_) {},
                showSwipeHint: true,
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _capture(tester, '.tmp/gallery_preview_chrome_dark.png');
}

Future<void> _loadFont(String family, String path) async {
  final bytes = File(path).readAsBytesSync();
  final loader = FontLoader(family)
    ..addFont(Future<ByteData>.value(ByteData.sublistView(Uint8List.fromList(bytes))));
  await loader.load();
}

Future<void> _render(
  WidgetTester tester, {
  required Brightness brightness,
  required Size size,
  required String out,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    RepaintBoundary(
      key: const Key('preview-root'),
      child: _GalleryPreview(brightness: brightness),
    ),
  );
  await tester.pumpAndSettle();
  await _capture(tester, out);
}

Future<void> _renderBarDetail(WidgetTester tester) async {
  tester.view.physicalSize = const Size(980, 300);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final dark = AppTheme.build(Brightness.dark);
  final light = AppTheme.build(Brightness.light);
  await tester.pumpWidget(
    RepaintBoundary(
      key: const Key('preview-root'),
      child: MaterialApp(
        theme: dark,
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: const Color(0xFF141218),
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _DetailLabel('深色：浮起的紧凑胶囊，只放上一页 / 当前页数 / 下一页'),
                const SizedBox(height: 8),
                SizedBox(
                  width: 900,
                  child: Theme(
                    data: dark,
                    child: const _PreviewPageBar(),
                  ),
                ),
                const SizedBox(height: 22),
                const _DetailLabel('浅色：同样的形状，靠描边而不是阴影浮起来'),
                const SizedBox(height: 8),
                Container(
                  width: 900,
                  color: light.colorScheme.surface,
                  child: Theme(
                    data: light,
                    child: const _PreviewPageBar(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _capture(tester, '.tmp/gallery_preview_bar_detail_dark.png');
}

Future<void> _capture(WidgetTester tester, String path) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const Key('preview-root')),
  );
  final image = await boundary.toImage(pixelRatio: 1);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  File(path).writeAsBytesSync(data!.buffer.asUint8List());
  image.dispose();
}

class _GalleryPreview extends StatelessWidget {
  final Brightness brightness;

  const _GalleryPreview({required this.brightness});

  @override
  Widget build(BuildContext context) {
    final theme = AppTheme.build(brightness);
    return MaterialApp(
      theme: theme,
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Row(
          children: [
            _PreviewRail(theme: theme),
            Expanded(
              child: Scaffold(
                appBar: AppBar(
                  title: const Text('画廊'),
                  actions: [
                    IconButton(tooltip: '多选', icon: const Icon(Icons.checklist), onPressed: () {}),
                    IconButton(tooltip: '重新自动整理', icon: const Icon(Icons.auto_awesome_motion), onPressed: () {}),
                    IconButton(tooltip: '上传产物', icon: const Icon(Icons.add_photo_alternate_outlined), onPressed: () {}),
                    IconButton(tooltip: '刷新', icon: const Icon(Icons.refresh), onPressed: () {}),
                    const SizedBox(width: 4),
                  ],
                ),
                body: Column(
                  children: [
                    const _PreviewToolbar(),
                    Expanded(child: _PreviewGridAndBar()),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewRail extends StatelessWidget {
  final ThemeData theme;

  const _PreviewRail({required this.theme});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppSurfaces.navigation(theme.colorScheme),
      child: SizedBox(
        width: 80,
        child: Column(
          children: [
            const SizedBox(height: 18),
            Icon(Icons.auto_awesome, color: theme.colorScheme.primary, size: 26),
            const SizedBox(height: 22),
            _RailItem(theme, Icons.chat_bubble_outline, 'AI 工作台', false),
            _RailItem(theme, Icons.photo_library, '画廊', true),
            _RailItem(theme, Icons.article_outlined, '提示词库', false),
            _RailItem(theme, Icons.sell_outlined, '标签', false),
            _RailItem(theme, Icons.settings_outlined, '设置', false),
          ],
        ),
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  final ThemeData theme;
  final IconData icon;
  final String label;
  final bool selected;

  const _RailItem(this.theme, this.icon, this.label, this.selected);

  @override
  Widget build(BuildContext context) {
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 32,
            decoration: BoxDecoration(
              color: selected ? scheme.secondaryContainer : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(
              icon,
              size: 20,
              color: selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewToolbar extends StatelessWidget {
  const _PreviewToolbar();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: AppSurfaces.band(theme.colorScheme),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: '搜索产物 / 关联提示词内容…',
                      prefixIcon: const Icon(Icons.search),
                      filled: true,
                      fillColor: AppSurfaces.raised(theme.colorScheme),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(28),
                        borderSide: BorderSide.none,
                      ),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: '收起筛选',
                  icon: const Icon(Icons.expand_less),
                  onPressed: () {},
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 640) {
                  return Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: AppSurfaces.fill(theme.colorScheme),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '全部 · 最新加入',
                              style: theme.textTheme.labelMedium,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      const _ExportButton(),
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: FilterGroupRow(
                        groups: [
                          FilterGroup(
                            title: '类型',
                            children: [
                              ChoiceChip(
                                label: const Text('全部'),
                                selected: true,
                                onSelected: (_) {},
                              ),
                              ChoiceChip(
                                label: const Text('图片'),
                                selected: false,
                                onSelected: (_) {},
                              ),
                              ChoiceChip(
                                label: const Text('视频'),
                                selected: false,
                                onSelected: (_) {},
                              ),
                              ChoiceChip(
                                label: const Text('音频'),
                                selected: false,
                                onSelected: (_) {},
                              ),
                            ],
                          ),
                          FilterGroup(
                            title: '状态',
                            children: [
                              FilterChip(
                                label: const Text('仅收藏'),
                                avatar: const Icon(Icons.star_border, size: 16),
                                selected: false,
                                onSelected: (_) {},
                              ),
                              FilterChip(
                                label: const Text('未关联'),
                                selected: false,
                                onSelected: (_) {},
                              ),
                            ],
                          ),
                          FilterGroup(
                            title: '排序',
                            children: [
                              Chip(
                                avatar: const Icon(Icons.sort, size: 16),
                                label: const Text('最新加入'),
                              ),
                              Text(
                                '共 60 个',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.outline,
                                ),
                              ),
                            ],
                          ),
                          FilterGroup(
                            title: '清理',
                            children: [
                              TextButton.icon(
                                onPressed: () {},
                                icon: const Icon(
                                  Icons.cleaning_services_outlined,
                                  size: 16,
                                ),
                                label: const Text('清除未关联产物'),
                                style: TextButton.styleFrom(
                                  foregroundColor: theme.colorScheme.error,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    const _ExportButton(),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ExportButton extends StatelessWidget {
  const _ExportButton();

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: () {},
      icon: const Icon(Icons.save_alt, size: 16),
      label: const Text('导出产物'),
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(0, 40),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

class _PreviewGridAndBar extends StatelessWidget {
  const _PreviewGridAndBar();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final gridArea = Size(
          constraints.maxWidth,
          constraints.maxHeight - kPageBarOuterHeight,
        );
        final metrics = galleryGridMetricsFor(gridArea);
        return Column(
          children: [
            Expanded(
              child: GridView.builder(
                padding: const EdgeInsets.fromLTRB(
                  16,
                  kGalleryGridTopPadding,
                  16,
                  kGalleryGridBottomPadding,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: metrics.columns,
                  crossAxisSpacing: kGalleryCellSpacing,
                  mainAxisSpacing: kGalleryCellSpacing,
                  childAspectRatio: 1,
                ),
                itemCount: metrics.pageSize,
                itemBuilder: (context, i) => _MockThumb(index: i),
              ),
            ),
            PageBar(
              page: 1,
              pages: 3,
              onChanged: (_) {},
              showSwipeHint: true,
            ),
          ],
        );
      },
    );
  }
}

class _PreviewPageBar extends StatelessWidget {
  const _PreviewPageBar();

  @override
  Widget build(BuildContext context) {
    return PageBar(
      page: 1,
      pages: 3,
      onChanged: (_) {},
      showSwipeHint: true,
    );
  }
}

class _MockThumb extends StatelessWidget {
  final int index;

  const _MockThumb({required this.index});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: AppSurfaces.fill(theme.colorScheme),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_sampleImages.isNotEmpty)
            RawImage(
              image: _sampleImages[index % _sampleImages.length],
              fit: BoxFit.cover,
              filterQuality: FilterQuality.low,
            )
          else
            CustomPaint(
              painter: _AbstractThumbPainter(
                seed: index,
                scheme: theme.colorScheme,
              ),
            ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 46,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black.withValues(alpha: 0.42), Colors.transparent],
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: 56,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Colors.black.withValues(alpha: 0.68), Colors.transparent],
                ),
              ),
            ),
          ),
          Positioned(
            top: 8,
            left: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.48),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Text(
                '图片',
                style: TextStyle(
                  fontFamily: 'Source Han Sans SC',
                  fontSize: 10,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          Positioned(
            left: 10,
            right: 10,
            bottom: 8,
            child: Text(
              'shot-${(index + 1).toString().padLeft(2, '0')}.png',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }
}

class _AbstractThumbPainter extends CustomPainter {
  final int seed;
  final ColorScheme scheme;

  const _AbstractThumbPainter({required this.seed, required this.scheme});

  double _r(int i) {
    final v = math.sin((seed + 1) * 12.9898 + i * 78.233) * 43758.5453;
    return v - v.floorToDouble();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [scheme.surfaceContainerHigh, scheme.surfaceContainerLow],
        ).createShader(rect),
    );
    final palette = [scheme.primary, scheme.secondary, scheme.tertiary];
    for (var i = 0; i < 3; i++) {
      final color = palette[(seed + i) % palette.length];
      final center = Offset(
        size.width * (0.18 + 0.64 * _r(i * 3)),
        size.height * (0.18 + 0.64 * _r(i * 3 + 1)),
      );
      final radius = size.shortestSide * (0.30 + 0.28 * _r(i * 3 + 2));
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [color.withValues(alpha: 0.55), color.withValues(alpha: 0)],
        ).createShader(Rect.fromCircle(center: center, radius: radius))
        ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 16);
      canvas.drawCircle(center, radius, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _AbstractThumbPainter oldDelegate) =>
      oldDelegate.seed != seed || oldDelegate.scheme != scheme;
}

class _DetailLabel extends StatelessWidget {
  final String text;

  const _DetailLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(color: Colors.white70, fontSize: 13),
    );
  }
}
