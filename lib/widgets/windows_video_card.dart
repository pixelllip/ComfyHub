import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'pressable.dart';

/// Windows 的视频预览卡片：**封面图 + 播放按钮**，点击调系统播放器。
///
/// 为什么不用内嵌播放（media_kit / libmpv）：
///   · libmpv 占 28MB，且在部分机器上 4K 高码率文件掉帧、拖进度慢；
///   · 系统播放器（PotPlayer / VLC / 电影和电视）有完整的硬解管线，
///     性能永远比内嵌方案好；
///   · 去掉 libmpv 后发布包省 ~30MB。
///
/// 手机端不走这里（`AndroidVideoView` 用官方 video_player 内嵌播放）。
class WindowsVideoCard extends StatelessWidget {
  const WindowsVideoCard({
    super.key,
    required this.url,
    this.localPath,
    this.posterUrl,
    this.title,
  });

  /// 视频的网络 URL（后端 `/api/media/{id}/file`）。
  final String url;

  /// 本机原件的绝对路径：有它就直接 `file://` 打开，不走 HTTP。
  final String? localPath;

  /// 封面图 URL（后端 ffmpeg 抽帧）。
  final String? posterUrl;

  /// 标题（显示在底部信息栏）。
  final String? title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // ── 封面图 ──────────────────────────────────────────────
          if (posterUrl != null)
            Image.network(
              posterUrl!,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),

          // ── 半透明渐变遮罩（底部信息栏可读性） ──────────────────
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 120,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.7),
                  ],
                ),
              ),
            ),
          ),

          // ── 中央播放按钮 ────────────────────────────────────────
          Center(
            child: _PlayButton(onTap: () => _openWithSystem(context)),
          ),

          // ── 底部信息栏 ──────────────────────────────────────────
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: Row(
              children: [
                Icon(
                  Icons.movie_outlined,
                  color: Colors.white.withValues(alpha: 0.7),
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title ?? '视频',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: Colors.white.withValues(alpha: 0.85),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '点击用系统播放器打开',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: Colors.white.withValues(alpha: 0.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openWithSystem(BuildContext context) async {
    // 优先用本地文件路径（桌面本地后端），避免走 HTTP 下载。
    final path = localPath;
    final uri = (path != null && path.isNotEmpty)
        ? Uri.file(path)
        : Uri.parse(url);

    final messenger = ScaffoldMessenger.of(context);
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok) {
        messenger.showSnackBar(
          const SnackBar(content: Text('无法用系统播放器打开，请检查是否安装了视频播放器')),
        );
      }
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(content: Text('打开失败，请检查文件是否存在')),
      );
    }
  }
}

/// 居中的大播放按钮：半透明圆形背景 + 三角形图标，带 hover 放大效果。
class _PlayButton extends StatefulWidget {
  const _PlayButton({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_PlayButton> createState() => _PlayButtonState();
}

class _PlayButtonState extends State<_PlayButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scaleCtrl;
  bool _hovering = false;

  @override
  void initState() {
    super.initState();
    _scaleCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
      lowerBound: 1.0,
      upperBound: 1.12,
    );
  }

  @override
  void dispose() {
    _scaleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovering = true);
        _scaleCtrl.forward();
      },
      onExit: (_) {
        setState(() => _hovering = false);
        _scaleCtrl.reverse();
      },
      child: AppPressable(
        foreground: true,
        borderRadius: BorderRadius.circular(40),
        onTap: widget.onTap,
        child: AnimatedBuilder(
          animation: _scaleCtrl,
          builder: (context, child) => Transform.scale(
            scale: _scaleCtrl.value,
            child: child,
          ),
          child: Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _hovering
                  ? Colors.white.withValues(alpha: 0.25)
                  : Colors.white.withValues(alpha: 0.15),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.4),
                width: 1.5,
              ),
            ),
            child: const Icon(
              Icons.play_arrow_rounded,
              size: 48,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}
