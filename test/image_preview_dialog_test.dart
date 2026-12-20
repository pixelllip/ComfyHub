// 大图查看弹窗的尺寸（2026-12-20 用户要求）：
//
//   · 旧实现是"窗口高度固定 + 宽度跟着窗口宽度" → 横图在竖屏里上下大片黑边；
//   · 现在按图片真实宽高比放进可用框，宽图以高度为界换算宽度、高图以宽度为界
//     换算高度，让查看器视口和图片同比例，画面刚好铺满、不再出现黑边；
//   · 没有传 imageSize 时，等解码回调拿到真实尺寸后也要自动收紧。

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:viewer/widgets/zoomable_image_view.dart';

/// 直接回传已建好 `ui.Image` 的测试图：绕开真实解码的异步，专注验证尺寸回调。
class _FixedImageProvider extends ImageProvider<_FixedImageProvider> {
  final ui.Image image;

  const _FixedImageProvider(this.image);

  @override
  Future<_FixedImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_FixedImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _FixedImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      SynchronousFuture<ImageInfo>(ImageInfo(image: image)),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _FixedImageProvider && identical(other.image, image);

  @override
  int get hashCode => identityHashCode(image);
}

Future<void> _openPreview(
  WidgetTester tester, {
  Size? imageSize,
  ImageProvider? imageProvider,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => showImagePreview(
                context,
                url: 'http://127.0.0.1:1/never.png',
                imageSize: imageSize,
                imageProvider: imageProvider,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  group('imagePreviewViewportSize：按图片比例适配可用框', () {
    test('竖屏里的横图：宽度吃满可用宽度，高度按比例缩，不再撑满窗口高度', () {
      const screen = Size(518, 1323);
      final viewport = imagePreviewViewportSize(screen, const Size(1095, 563));
      expect(viewport.width, closeTo(518 * 0.86, 0.01));
      expect(viewport.height, closeTo(viewport.width / (1095 / 563), 0.01));
      expect(viewport.height, lessThan(300), reason: '旧实现这里会被固定成 1000 高');
      expect(viewport.width / viewport.height, closeTo(1095 / 563, 1e-9));
    });

    test('高图：高度吃满可用高度，宽度按比例收窄', () {
      const screen = Size(1440, 920);
      final viewport = imagePreviewViewportSize(screen, const Size(600, 900));
      expect(viewport.height, closeTo(920 * 0.86, 0.01));
      expect(viewport.width, closeTo(viewport.height * (600 / 900), 0.01));
      expect(viewport.width / viewport.height, closeTo(600 / 900, 1e-9));
    });

    test('超宽图：宽度到上限后，高度跟着比例缩', () {
      const screen = Size(1440, 920);
      final viewport = imagePreviewViewportSize(screen, const Size(4000, 1000));
      expect(viewport.width, closeTo(1440 * 0.86, 0.01));
      expect(viewport.height, closeTo(viewport.width / 4, 0.01));
      expect(viewport.height, lessThan(920 * 0.86));
    });

    test('没有图片尺寸时先沿用最大可用框', () {
      const screen = Size(800, 600);
      final viewport = imagePreviewViewportSize(screen, null);
      expect(viewport.width, closeTo(800 * 0.86, 0.01));
      expect(viewport.height, closeTo(600 * 0.86, 0.01));
    });
  });

  testWidgets('竖屏里打开横图：弹窗容器变成横图比例，上下不再留黑边', (tester) async {
    tester.view.physicalSize = const Size(518, 1323);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await _openPreview(tester, imageSize: const Size(1095, 563));
    final viewer = find.byType(ZoomableImageView);
    expect(viewer, findsOneWidget);
    final rect = tester.getRect(viewer);
    expect(rect.width / rect.height, closeTo(1095 / 563, 0.001));
    expect(rect.height, lessThan(300), reason: '横图不该把高度撑成窗口高度');
    final fitted = fittedImageRect(const Size(1095, 563), rect.size);
    expect(fitted.width, closeTo(rect.width, 0.01));
    expect(fitted.height, closeTo(rect.height, 0.01));
    expect(fitted.left, closeTo(0, 0.01));
    expect(fitted.top, closeTo(0, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖图弹窗按自身比例收窄，不把左右撑满成黑边', (tester) async {
    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await _openPreview(tester, imageSize: const Size(600, 900));
    final rect = tester.getRect(find.byType(ZoomableImageView));
    expect(rect.width / rect.height, closeTo(600 / 900, 0.001));
    expect(rect.height, closeTo(920 * 0.86, 0.5));
    expect(rect.width, closeTo(rect.height * (600 / 900), 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('没传 imageSize：解码拿到尺寸后自动收紧弹窗', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // createTestImage 需要真实异步（FakeAsync 下直接 await 会卡住）。
    final image = await tester.runAsync(
      () => createTestImage(width: 512, height: 256),
    );
    expect(image, isNotNull);
    final testImage = image!;
    addTearDown(testImage.dispose);
    await _openPreview(tester, imageProvider: _FixedImageProvider(testImage));
    await tester.pumpAndSettle();

    final rect = tester.getRect(find.byType(ZoomableImageView));
    // 解码得到 2:1 后，从旧的 688×516 固定框收紧成 688×344 的 2:1 视口。
    expect(rect.width / rect.height, closeTo(2.0, 0.01));
    expect(rect.width, closeTo(800 * 0.86, 0.5));
    expect(rect.height, closeTo(rect.width / 2, 0.5));
    expect(tester.takeException(), isNull);
  });
}
