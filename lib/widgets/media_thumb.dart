import 'dart:io' show File;
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api_client.dart';
import '../core/formatting.dart';
import '../core/media_cache.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../state/library_store.dart';
import 'common.dart';
import 'nsfw_blur.dart';

/// 缩略图解码的最大边长（**设备像素**）。
///
/// 网格里的格子最多 240 逻辑像素宽，而后端 `GET /api/media/{id}/thumb` 给的是一张
/// 512px 的 JPEG、生成失败/没有缩略图时 `thumbUrl` 还会退回原图（几 MB、4096px）。
/// 不限制解码尺寸的话，每个格子都要：
///   ① 在 IO 线程把整张位图解码出来（4096² × 4B ≈ 64MB）；
///   ② 往 GPU 上传一张同样大的纹理；
///   ③ 挤爆 ImageCache（默认 100MB / 1000 张），回头滑动只能重新解码。
/// 快速滑动时一帧要新进好几个格子，这三件事叠起来就是"卡顿"。
const int kThumbMaxDecodeEdge = 512;

/// 画廊 / 详情页里的媒体缩略格子。
class MediaThumb extends StatelessWidget {
  final MediaAsset media;
  final VoidCallback onTap;
  final bool selected;
  final bool selectionMode;
  final VoidCallback? onToggleSelect;
  final String? overlayText;

  const MediaThumb({
    super.key,
    required this.media,
    required this.onTap,
    this.selected = false,
    this.selectionMode = false,
    this.onToggleSelect,
    this.overlayText,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final store = context.read<LibraryStore>();
    // 图片走 /thumb；**视频走 /poster**（视频格子此前没有预览图）。
    //
    // `/api/media/{id}/thumb` 对非图片直接回 204，所以以前视频格子只能显示一个
    // 电影图标占位。后端其实有 `/api/media/{id}/poster`：用 Windows 缩略图管线抽第一帧
    // 并缓存在 `storage/thumbs/<id>.poster.png`（详情页的封面预览一直用的就是它）。
    // 抽不出来（缺解码器）回 204 —— 那时仍退化成占位图标，不是破图。
    final image = media.kind == MediaKind.image
        ? store.api.absolute(media.thumbUrl ?? media.fileUrl)
        : null;
    final thumb =
        image ??
        (media.kind == MediaKind.video
            ? store.api.mediaPosterUrl(media.id)
            : null);

    return Material(
      // 占位底色走 fill 角色（与输入框、分组块同一档）。
      // 不再用 `surfaceContainerHighest`：那一档在深色里是"抬起"、在浅色里
      // 却是整屏最重的一层灰，格子会一块块压在页面上。
      color: AppSurfaces.fill(theme.colorScheme),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: AppPressable(
        foreground: true,
        borderRadius: BorderRadius.circular(12),
        onTap: selectionMode ? (onToggleSelect ?? onTap) : onTap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (thumb != null)
              // 缩略图单独占一层 RepaintBoundary：解码完成 / 加载进度变化时只重绘这一层，
              // 格子上的渐变和带投影的文字不会跟着重新栅格化
              // （文字阴影是每层最贵的一笔，现在每张图只会白付一次）
              //
              // NSFW 打码层位于**最里面**：
              // 仅对图片打码，角标 / 时长 / 文件名仍然可见 —— 需要先识别
              // 内容，再决定是否打开。
              //
              // ⚠ `nsfw: media.nsfw` 是**必须传入的**：
              // 不传会退回"开关开启后全部打码"，连风景图也会打码。打码层不拦截点击，
              // 点击即**打开详情**（详情页不打码）。
              RepaintBoundary(
                child: NsfwBlur(
                  nsfw: media.nsfw,
                  revealKey: 'media:${media.id}',
                  borderRadius: BorderRadius.circular(12),
                  child: _networkThumb(context, thumb, theme),
                ),
              )
            else
              _placeholder(theme),

            // 顶部渐变，保证角标可读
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
                    colors: [
                      Colors.black.withValues(alpha: 0.55),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
            // 底部渐变，放文件名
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
                    colors: [
                      Colors.black.withValues(alpha: 0.72),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),

            Positioned(
              top: 6,
              left: 6,
              child: MediaKindBadge(kind: media.kind),
            ),
            if (media.favorite)
              Positioned(
                top: 6,
                right: 6,
                child: Icon(
                  Icons.star,
                  size: 16,
                  // 收藏是"状态"不是"警告"：用 tertiary（M3 的强调变体），
                  // 不再写死 amber —— 深浅主题与动态取色下都能读清。
                  color: theme.colorScheme.tertiary,
                  shadows: const [Shadow(blurRadius: 3, color: Colors.black54)],
                ),
              ),
            if (media.durationMs != null)
              Positioned(
                bottom: 8,
                right: 8,
                child: Text(
                  formatDuration(media.durationMs),
                  style: const TextStyle(color: Colors.white, fontSize: 11),
                ),
              ),
            Positioned(
              left: 8,
              right: 8,
              bottom: 8,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    overlayText ?? media.title.ifEmpty(media.originalName),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0,
                      // 缩略图底色深浅不定，加个投影保证文字始终可读
                      shadows: [Shadow(blurRadius: 3, color: Colors.black87)],
                    ),
                  ),
                  if (media.hasPrompt && overlayText == null)
                    Text(
                      media.promptTitle ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.9),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        letterSpacing: 0,
                        shadows: const [
                          Shadow(blurRadius: 3, color: Colors.black87),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (media.kind != MediaKind.image)
              Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.black.withValues(alpha: 0.42),
                  ),
                  child: Icon(
                    media.kind == MediaKind.video
                        ? Icons.play_arrow_rounded
                        : Icons.graphic_eq,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
              ),
            if (selectionMode)
              Positioned(
                top: 6,
                left: 6,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? theme.colorScheme.primary
                        : Colors.black45,
                    border: Border.all(
                      color: selected
                          ? theme.colorScheme.onPrimary
                          : theme.colorScheme.onInverseSurface,
                      width: 1.5,
                    ),
                  ),
                  child: selected
                      ? Icon(
                          Icons.check,
                          size: 14,
                          color: theme.colorScheme.onPrimary,
                        )
                      : null,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 网络缩略图：**按实际绘制出来的像素解码**，而不是按后端那张图的原始分辨率。
  ///
  /// 只给 `cacheWidth`（不给 `cacheHeight`）——引擎会按原比例缩放，非正方形的图不会
  /// 被拉变形；宽度按 `BoxFit.cover` 反推：源图要盖满格子，所以
  /// `解码宽度 = 源图宽 × max(格宽/源图宽, 格高/源图高)`，再乘 devicePixelRatio，
  /// 最后夹到 [kThumbMaxDecodeEdge]。没有原始尺寸信息时退化成"格子的长边"。
  Widget _networkThumb(BuildContext context, String url, ThemeData theme) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        return CachedThumbImage(
          mediaId: media.id,
          url: url,
          api: context.read<LibraryStore>().api,
          cacheWidth: _decodeWidth(constraints, dpr),
          theme: theme,
          loading: () => _loadingPlaceholder(theme),
          failed: () => _placeholder(theme),
        );
      },
    );
  }

  /// 需要解码成多少设备像素宽（长宽比由引擎保持）。抽出来是为了能被测试直接钉住。
  int _decodeWidth(BoxConstraints constraints, double dpr) {
    final fallbackEdge = kThumbMaxDecodeEdge.toDouble();
    final cellW = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : fallbackEdge;
    final cellH = constraints.hasBoundedHeight
        ? constraints.maxHeight
        : fallbackEdge;
    final naturalW = media.width;
    final naturalH = media.height;

    double needed;
    if (naturalW != null && naturalH != null && naturalW > 0 && naturalH > 0) {
      final scale = math.max(cellW / naturalW, cellH / naturalH);
      needed = naturalW * scale;
    } else {
      needed = math.max(cellW, cellH);
    }
    if (!needed.isFinite || needed <= 0) return kThumbMaxDecodeEdge;
    return (needed * dpr).round().clamp(1, kThumbMaxDecodeEdge);
  }

  /// 加载中的静置占位。
  ///
  /// 这里以前放的是 `CircularProgressIndicator`：它内部是一个无限循环的
  /// AnimationController，**每个还在加载的格子都会挂一个 ticker**，
  /// 快速滑动时几十个格子同时在加载 = 每帧几十个 ticker + 几十次图层重绘。
  /// 缩略图走本机后端、通常几十毫秒就好，换个不会动的骨架完全够用
  /// （详情页大图查看器仍保留转圈进度）。
  ///
  /// ⚠ 颜色**必须从主题取**，不能写死 `white24`：它是全 App 唯一一处
  /// "压在 surface 底色上（而不是压在图片上）的白图标" —— 浅色主题下
  /// 白底白图标 = 什么都看不见（2026-10-13 加浅色主题时抓到的）。
  Widget _loadingPlaceholder(ThemeData theme) => Center(
    child: Icon(
      Icons.image_outlined,
      size: 30,
      color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
    ),
  );

  Widget _placeholder(ThemeData theme) {
    if (media.kind == MediaKind.audio) {
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              theme.colorScheme.tertiary.withValues(alpha: 0.35),
              theme.colorScheme.primary.withValues(alpha: 0.25),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Center(
          // 同上：音频那层渐变是"主色系压在 surface 上"，浅色下会变很亮 ——
          // 图标跟着 `onSurfaceVariant` 走，两套主题都读得清。
          child: Icon(
            Icons.graphic_eq,
            size: 40,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        // 视频格子的占位底：两端都从 fill 出发，只做很小的明度差，
        // 不再拿 Highest/High 当"格子底"（浅色下那是两层更深的灰）。
        gradient: LinearGradient(
          colors: [
            AppSurfaces.fill(theme.colorScheme),
            AppSurfaces.fill(theme.colorScheme).withValues(alpha: 0.82),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          size: 34,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 缩略图：**有磁盘缓存时第一帧就用磁盘图**，没有才走网络。
///
/// "看过的格子"在桌面离线时仍然有图；网络图只用于还没缓存过的格子。
///
/// ⚠ **网络图加载完成后不切换成磁盘图**：同一个格子中途换 provider 会让它先
/// 空白一帧（新 provider 要重新解码），手机上换页 / 重进画廊时每张图闪一下。
/// 下一次创建这个格子时由 [MediaCache.cachedSync] 直接命中磁盘，不经过网络。
class CachedThumbImage extends StatefulWidget {
  const CachedThumbImage({
    super.key,
    required this.mediaId,
    required this.url,
    required this.api,
    required this.cacheWidth,
    required this.theme,
    required this.loading,
    required this.failed,
    this.cache,
  });

  final int mediaId;
  final String url;
  final ApiClient api;
  final int cacheWidth;
  final ThemeData theme;
  final Widget Function() loading;
  final Widget Function() failed;

  /// 仅供测试注入；生产为 `null` = [MediaCache.instance]。
  final MediaCache? cache;

  @override
  State<CachedThumbImage> createState() => CachedThumbImageState();
}

class CachedThumbImageState extends State<CachedThumbImage> {
  late final MediaCache _cache = widget.cache ?? MediaCache.instance;
  File? _file;

  /// 网络图已经真的画出来了（不是占位图）。
  ///
  /// 异步查到磁盘文件时用它判断"现在换 provider 会不会闪"：已经画出来的网络图
  /// 不换；还没画出来（离线 / 慢网）才换成磁盘图，此时切换看不出闪烁。
  bool _networkReady = false;

  @override
  void initState() {
    super.initState();
    _file = _cache.cachedSync(widget.mediaId, thumb: true);
    _resolve();
  }

  @override
  void didUpdateWidget(covariant CachedThumbImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaId != widget.mediaId || oldWidget.url != widget.url) {
      _networkReady = false;
      _file = _cache.cachedSync(widget.mediaId, thumb: true);
      _resolve();
    }
  }

  Future<void> _resolve() async {
    if (!_cache.enabled) return;
    // 即使 `cachedSync` 已经命中，也要走一次 `cached`：它负责把这条缓存的
    // 访问时间推到现在（LRU 的唯一依据），否则常看的图反而先被淘汰。
    final cached = await _cache.cached(widget.mediaId, thumb: true);
    if (!mounted) return;
    final hadFile = _file != null;
    if (cached != null) {
      // 网络图已经显示出来：保持不动，避免换 provider 闪一帧。
      // 网络没出来（离线 / 慢网）：切到磁盘图，用户看到的是"终于出图"。
      if (!hadFile && !_networkReady) setState(() => _file = cached);
      return;
    }
    if (hadFile) {
      // 索引里还在、磁盘上已经被删掉了（外部清理）：退回网络图。
      setState(() => _file = null);
    }
    // 还没缓存：先落盘，下一次创建这个格子时 cachedSync 会直接命中。
    // **不**在这里 setState 换成磁盘图：当前这一格继续显示网络图。
    await _cache.ensure(
      widget.mediaId,
      url: widget.url,
      thumb: true,
      api: widget.api,
    );
  }

  @override
  Widget build(BuildContext context) {
    final file = _file;
    if (file != null) {
      return Image.file(
        file,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
        cacheWidth: widget.cacheWidth,
        errorBuilder: (context, error, stack) => widget.failed(),
      );
    }
    return Image.network(
      widget.url,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      cacheWidth: widget.cacheWidth,
      loadingBuilder: (context, child, progress) {
        if (progress == null) {
          _networkReady = true;
          return child;
        }
        return widget.loading();
      },
      errorBuilder: (context, error, stack) => widget.failed(),
    );
  }
}

extension _IfEmpty on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
