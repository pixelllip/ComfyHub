part of 'ai_home_page.dart';

// ---------------------------------------------------------------------------
//  卡片示例图 / 画廊产物图（提问卡快照、@ 菜单、发送后的 mention 详情共用）
// ---------------------------------------------------------------------------
//
// 2026-12-20 用户要求：
//   * 有示例图的卡片都要把示例展示出来 —— 卡片预览里和点开的详情里都要有；
//   * 容器不能框死在 1:1：每张图按库里的真实宽高算比例，不裁掉画面。
// 这里只做「一条示例（或产物）图」的数据整形与渲染；数据来源有三处：
//   * 提问快照的 `examples`（AiAskCardExample）
//   * @ 菜单卡片 DTO 的 `examples`（MediaAsset）
//   * 画廊产物 mention 快照（Map）
// 三处最终都变成 [_AiMediaExampleData]，因此尺寸比例、NSFW 打码、破图兜底
// 走同一套实现，不会出现"详情里不裁、预览里裁掉半边脸"。

/// 一条可展示的示例图 / 产物图。
class _AiMediaExampleData {
  final int id;
  final String kind;
  final String? imageUrl;
  final String? fullUrl;
  final String? title;
  final int? width;
  final int? height;
  final bool nsfw;

  const _AiMediaExampleData({
    required this.id,
    required this.kind,
    this.imageUrl,
    this.fullUrl,
    this.title,
    this.width,
    this.height,
    this.nsfw = false,
  });

  String get _upperKind => kind.toUpperCase();
  bool get isVideo => _upperKind == 'VIDEO';
  bool get isAudio => _upperKind == 'AUDIO';

  /// 库里的真实宽高比；缺尺寸时才退回 1:1（并用 BoxFit.contain，不裁切）。
  double get aspectRatio {
    final w = width;
    final h = height;
    if (w != null && h != null && w > 0 && h > 0) return w / h;
    return 1.0;
  }
}

String _mediaPosterPath(String thumbPath) {
  if (thumbPath.endsWith('/thumb')) {
    return '${thumbPath.substring(0, thumbPath.length - '/thumb'.length)}/poster';
  }
  return thumbPath;
}

/// 提问快照里的一项示例 → 渲染数据。
_AiMediaExampleData _exampleFromAsk(
  AiAskCardExample example,
  String apiBase,
) {
  final kind = example.kind.trim().isEmpty
      ? 'IMAGE'
      : example.kind.trim().toUpperCase();
  var previewPath = (example.thumbUrl ?? '').trim();
  if (kind == 'VIDEO' && previewPath.isNotEmpty) {
    previewPath = _mediaPosterPath(previewPath);
  }
  if (previewPath.isEmpty && kind == 'IMAGE') {
    previewPath = (example.fileUrl ?? '').trim();
  }
  final filePath = (example.fileUrl ?? '').trim();
  return _AiMediaExampleData(
    id: example.id,
    kind: kind,
    imageUrl: previewPath.isEmpty ? null : absoluteBackendUrl(apiBase, previewPath),
    fullUrl: filePath.isEmpty ? null : absoluteBackendUrl(apiBase, filePath),
    title: example.title,
    width: example.width,
    height: example.height,
    nsfw: example.nsfw,
  );
}

/// 卡片 DTO 里挂着的示例产物 → 渲染数据。
_AiMediaExampleData _exampleFromMediaAsset(
  MediaAsset media,
  AiWorkspaceStore store,
) {
  final upper = media.kind.wire;
  String? imageUrl;
  if (media.kind == MediaKind.video) {
    imageUrl = store.mediaPosterUrlFor(media.id);
  } else if (media.kind == MediaKind.image) {
    final path = (media.thumbUrl ?? '').trim().isNotEmpty
        ? media.thumbUrl!.trim()
        : media.fileUrl.trim();
    imageUrl = path.isEmpty ? null : absoluteBackendUrl(store.baseUrl, path);
  }
  final filePath = media.fileUrl.trim();
  return _AiMediaExampleData(
    id: media.id,
    kind: upper,
    imageUrl: imageUrl,
    fullUrl: filePath.isEmpty
        ? null
        : absoluteBackendUrl(store.baseUrl, filePath),
    title: media.title.trim().isEmpty ? media.originalName : media.title,
    width: media.width,
    height: media.height,
    nsfw: media.nsfw,
  );
}

List<_AiMediaExampleData> _examplesFromCard(
  List<MediaAsset> examples,
  AiWorkspaceStore store,
) => [
  for (final media in examples) _exampleFromMediaAsset(media, store),
];

/// 画廊产物 mention 快照（发送时 / 消息里存的只读 Map）→ 渲染数据。
_AiMediaExampleData? _exampleFromGallerySnapshot(
  Map<String, dynamic> snapshot,
  AiWorkspaceStore store,
) {
  final id = (snapshot['id'] as num?)?.toInt();
  if (id == null || id <= 0) return null;
  final upper = (snapshot['kind'] as String? ?? 'IMAGE').trim().toUpperCase();
  final width = (snapshot['width'] as num?)?.toInt();
  final height = (snapshot['height'] as num?)?.toInt();
  final nsfw = snapshot['nsfw'] == true;
  final title = [
    (snapshot['title'] as String? ?? '').trim(),
    (snapshot['originalName'] as String? ?? '').trim(),
  ].firstWhere((s) => s.isNotEmpty, orElse: () => '');
  return _AiMediaExampleData(
    id: id,
    kind: upper.isEmpty ? 'IMAGE' : upper,
    imageUrl: switch (upper) {
      'IMAGE' => store.mediaThumbUrlFor(id),
      'VIDEO' => store.mediaPosterUrlFor(id),
      _ => null,
    },
    fullUrl: upper == 'AUDIO' ? null : '${store.baseUrl}/api/media/$id/file',
    title: title,
    width: width,
    height: height,
    nsfw: nsfw,
  );
}

/// 一条示例图：按真实宽高比放进 [maxWidth] × [maxHeight] 的可用区域，不裁切。
///
/// 外层 `AspectRatio` 的 key（[frameKey]）留给回归用例量几何：宽高比必须等于
/// 库里的 `width / height`，不能是 1:1。
class _AiMediaExampleTile extends StatelessWidget {
  final _AiMediaExampleData data;

  /// 可用区域上限；图按自身比例缩进这个区域。
  final double maxWidth;
  final double maxHeight;

  /// 详情弹窗里的大图（圆角更大、解码更宽、允许点开看大图）。
  final bool large;
  final Key? frameKey;
  final VoidCallback? onTap;

  const _AiMediaExampleTile({
    super.key,
    required this.data,
    required this.maxWidth,
    required this.maxHeight,
    this.large = false,
    this.frameKey,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(large ? 10 : 6);
    final fallback = Container(
      color: AppSurfaces.fill(theme.colorScheme),
      alignment: Alignment.center,
      child: Icon(
        data.isAudio
            ? Icons.graphic_eq
            : (data.isVideo
                  ? Icons.movie_outlined
                  : Icons.image_not_supported_outlined),
        size: large ? 42 : 20,
        color: theme.colorScheme.outline,
      ),
    );
    final url = data.imageUrl;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeWidth = large
        ? (maxWidth * dpr).round().clamp(1, 1600)
        : (maxHeight * dpr * 2).round().clamp(1, 512);
    final Widget image = url == null || url.isEmpty
        ? fallback
        : Image.network(
            url,
            headers: attachmentPreviewHeaders(),
            fit: BoxFit.contain,
            cacheWidth: decodeWidth,
            filterQuality: large ? FilterQuality.medium : FilterQuality.low,
            errorBuilder: (_, _, _) => fallback,
          );
    final Widget tile = Stack(
      fit: StackFit.expand,
      children: [
        NsfwBlur(
          nsfw: data.nsfw,
          revealKey: 'media:${data.id}',
          borderRadius: radius,
          child: ClipRRect(borderRadius: radius, child: image),
        ),
        if (data.isVideo)
          Center(
            child: IgnorePointer(
              child: Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: large ? 44 : 22,
                shadows: const [
                  Shadow(blurRadius: 3, color: Colors.black87),
                ],
              ),
            ),
          ),
      ],
    );
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
      child: AspectRatio(
        key: frameKey,
        aspectRatio: data.aspectRatio,
        child: Material(
          color: AppSurfaces.fill(theme.colorScheme),
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: onTap == null
              ? tile
              : InkWell(onTap: onTap, child: tile),
        ),
      ),
    );
  }
}

/// 一组示例图（示例多张时按行折排；每张仍按自己的真实宽高比）。
class _AiMediaExampleWrap extends StatelessWidget {
  final List<_AiMediaExampleData> examples;
  final double maxWidth;
  final double maxHeight;
  final bool large;

  /// 每个格子 key 的前缀：`<prefix>-<mediaId>-<下标>`。
  final String keyPrefix;
  final bool openPreviewOnTap;

  const _AiMediaExampleWrap({
    required this.examples,
    required this.maxWidth,
    required this.maxHeight,
    required this.keyPrefix,
    this.large = false,
    this.openPreviewOnTap = false,
  });

  @override
  Widget build(BuildContext context) {
    if (examples.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: large ? 8 : 6,
      runSpacing: large ? 8 : 6,
      crossAxisAlignment: WrapCrossAlignment.start,
      children: [
        for (var i = 0; i < examples.length; i++)
          Builder(
            builder: (context) {
              final data = examples[i];
              final canOpen =
                  openPreviewOnTap &&
                  !data.isAudio &&
                  !data.isVideo &&
                  (data.fullUrl ?? data.imageUrl) != null;
              final url = data.fullUrl ?? data.imageUrl;
              return _AiMediaExampleTile(
                key: ValueKey('$keyPrefix-${data.id}-$i'),
                frameKey: ValueKey('$keyPrefix-frame-${data.id}-$i'),
                data: data,
                maxWidth: maxWidth,
                maxHeight: maxHeight,
                large: large,
                onTap: canOpen && url != null
                    ? () => showImagePreview(
                        context,
                        url: url,
                        headers: attachmentPreviewHeaders(),
                      )
                    : null,
              );
            },
          ),
      ],
    );
  }
}
