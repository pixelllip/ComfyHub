import 'dart:async';
import 'dart:io' show File, Platform;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/file_clipboard.dart';
import '../core/formatting.dart';
import '../core/layout_constants.dart';
import '../core/media_cache.dart';
import '../core/media_saver.dart';
import '../core/media_share.dart';
import '../core/theme.dart';
import '../core/settings_store.dart';
import '../models/models.dart';
import '../state/library_store.dart';
import '../state/nsfw_store.dart';
import '../widgets/audio_player_view.dart';
import '../widgets/common.dart';
import '../widgets/export_dialog.dart';
import '../widgets/paged_swipe.dart';
import '../widgets/prompt_params.dart';
import '../widgets/tag_editor.dart';
import '../widgets/upload_sheet.dart';
import '../widgets/video_view.dart';
import '../widgets/workflow_blueprint_page.dart';
import '../widgets/workflow_viewer.dart';
import '../widgets/zoomable_image_view.dart';
import 'prompt_detail_page.dart';
import 'prompts_page.dart' show confirmDialog;
import 'tag_results_page.dart';

/// 产物详情：大图预览 + **关联的提示词** + 标签 + 元信息。
///
/// 这是整个 App 的核心闭环：点开一张生成图，就能看到当初用的提示词。
class MediaDetailPage extends StatefulWidget {
  final int mediaId;

  /// 从**自定的一组产物**里点进来时，这一组是什么（卡片上的示例产物）。
  ///
  /// 传了它，左右切换就只在这一组里走，**不再按画廊里的 `collectionId` 取成员**
  /// —— 否则点开卡片上的示例，翻出来的是它原本待在画廊哪个集合里那一批，
  /// 而不是刚刚看到的这几个示例（已报告的问题）。
  ///
  /// `null` = 普通入口（画廊 / 标签 / 提示词关联产物…），仍按集合成员切换。
  final List<MediaAsset>? siblings;

  /// 从**只有 id 的一批产物**点进来时，这一批是哪些（AI 工作台的产物卡 / 提交回执）。
  ///
  /// 与 [siblings] 是同一件事的两种入口，区别只在于调用方有没有现成的元数据：
  /// 工作台的产物卡上只有 id，所以整组元数据由详情页打开时补齐。
  /// 传了它，左右切换同样只在这一批里走，**不再按画廊里的 `collectionId` 取成员**
  /// —— 一批产物可能来自多次提交，在画廊里会落在各自的分组里。
  ///
  /// 两条不能同时传。取不到的 id 会被略去，计数与左右切换只算真正能打开的那几条。
  final List<int>? siblingIds;

  const MediaDetailPage({
    super.key,
    required this.mediaId,
    this.siblings,
    this.siblingIds,
  }) : assert(
         siblings == null || siblingIds == null,
         'siblings 与 siblingIds 只能传一个',
       );

  @override
  State<MediaDetailPage> createState() => _MediaDetailPageState();
}

class _MediaDetailPageState extends State<MediaDetailPage> {
  /// **当前正在看的那一条**（可以和 `widget.mediaId` 不同 —— 见 [`_goTo`]）。
  ///
  /// 需求原文："重新路由的实际行为是关闭旧窗口、打开新窗口。太奇怪了。
  /// 能不能改成更加舒服的过渡方式：**页面不变，但是填充内容实时改变**？"
  ///
  /// 所以左右切换**不再走 `pushReplacement`**：路由始终是同一个，
  /// 只把 `_currentId` 换掉、重新取数据，页面骨架（AppBar / 布局 / 滚动位置）原地不动。
  late int _currentId = widget.mediaId;

  MediaAsset? _media;
  Prompt? _prompt;
  bool _loading = true;
  String? _error;

  /// 当前这条的**本机缓存原件**（手机端）。`null` = 还没下完，预览继续走网络。
  File? _cachedFile;

  /// 桌面本地后端给出的原件绝对路径（视频专用）。
  ///
  /// 让 Windows 播放器直接读本地文件，而不是走 HTTP：MF 的网络源在 4K 大文件上
  /// 既掉帧、拖进度条又慢（见 `WinVideoView.localPath`）。远程后端拿不到路径时为 null。
  String? _videoPath;

  /// 这一条**没有**在打开时自动缓存（太大，见 [kAutoCacheMaxBytes]）。
  ///
  /// 界面据此把菜单项改成「保存到手机相册（下载 xx MB）」—— 显示的不是
  /// "怎么没下"，而是"点它才下、大概多大"。
  bool _autoCacheSkipped = false;

  /// 「保存到相册」成功、且原件很大时，记下"离开这一页时把缓存副本删掉"。
  ///
  /// 为什么**不立即删**：这一页可能正在用那个文件显示 / 播放（手机视频播放器
  /// 握着句柄），立即删除会显示"保存成功 → 画面变黑"。因此推迟到切换 / 返回时
  /// （见 [_flushPendingEvict]）—— 相册里已经有一份，缓存副本纯属重复占空间。
  int? _evictAfterSaveId;

  /// 当前这一条所属**集合**的成员 id（按时间升序）。
  ///
  /// 需求原文："产物对应的工作流参数大体相同、只有一点点微调，完全可以放进同一个页面…
  /// 点进详情里可以左右切换。" 判定在后端（`media/collection.rs`），这里只按 `collectionId` 列成员。
  ///
  /// ⚠ 只有 `collectionId != null` 时才拉；**空列表 / 单成员 = 不显示箭头**（已确定的
  /// "只有一份产物时禁用箭头"）。
  List<int> _siblings = const [];

  /// 同批产物的完整元数据（后端列成员时一并返回）。
  ///
  /// 翻页动画要**同时画出前后两张**，不可能等切过去再请求；这份缓存让相邻页
  /// 在拖动开始的那一帧就能建出来。
  final Map<int, MediaAsset> _siblingMedia = <int, MediaAsset>{};

  /// 图片翻页的手势桥：`ZoomableImageView` 在 1:1 时把横向拖动交给它。
  final SwipePageController _pager = SwipePageController();

  /// 相邻图片的预热计时器：翻页动画结束后再解码，避免和动画抢同一帧。
  Timer? _precacheTimer;

  /// 换页动画期间暂存的新页信息（媒体 / 提示词），动画结束后再应用。
  ///
  /// 详情页右侧的提示词面板要排版整段提示词，切换长提示词时单帧可能达到几十毫秒；
  /// 让它和翻页动画挤在同一帧，动画就会停顿。这里先只换图片，动画结束后再换面板。
  ({MediaAsset media, Prompt? prompt})? _pendingInfo;

  /// 面板更新的兜底计时器：数据在动画结束后才回来时，`onTransitionEnd` 已经错过。
  Timer? _pendingInfoTimer;

  /// 信息面板的缓存 widget：`_media` / `_prompt` 没变时复用同一个实例，
  /// 让 `_siblings` / `_cachedFile` 的更新跳过整棵面板的 build 与排版。
  Widget? _infoPanelCache;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _precacheTimer?.cancel();
    _pendingInfoTimer?.cancel();
    // 保存过的大原件在这里回收（此时播放器 / 图片都已经不再用那个文件了）。
    _flushPendingEvict();
    super.dispose();
  }

  /// 把"保存到相册之后要删的缓存副本"删掉（推迟到离开这一页时，见 [_evictAfterSaveId]）。
  void _flushPendingEvict() {
    final id = _evictAfterSaveId;
    if (id == null) return;
    _evictAfterSaveId = null;
    MediaCache.instance
        .remove(id, thumb: false)
        .then<void>((_) {}, onError: (_) {});
  }

  @override
  void didUpdateWidget(covariant MediaDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 外部（比如画廊重新 push 了同一个路由）换了 id：跟着换，别停在旧内容上
    if (oldWidget.mediaId != widget.mediaId && widget.mediaId != _currentId) {
      _currentId = widget.mediaId;
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  Future<void> _load({bool showSpinner = true, bool deferInfo = false}) async {
    if (!mounted) return;
    final store = context.read<LibraryStore>();
    // 本次要取的那一条。切换时 `_currentId` 会先变，但**旧内容要一直留到新数据回来**；
    // 若这次请求返回时已翻到别的图，其结果直接丢弃。
    final id = _currentId;
    // 打开详情 = 主动查看该条（「打开详情之后就没必要模糊了」）：
    // 详情页本身不打码，同时记录"这一条已查看" —— 回到列表时它的缩略图也不再模糊。
    // 只记在内存里（`NsfwStore`），关掉 App 再打开照旧打码。
    //
    // ⚠ 每次**切换**也要对新的那一条 reveal（`_goTo` 会再调一次 `_load`）——
    // 漏掉的表现是"看完第 1 张，第 2 张又糊上了"。
    context.read<NsfwStore?>()?.reveal('media:$id');
    setState(() {
      if (showSpinner) _loading = true;
      _error = null;
    });
    try {
      final media = await store.api.getMedia(id);
      if (!mounted || _currentId != id) return;
      Prompt? prompt;
      if (media.promptId != null) {
        try {
          prompt = await store.api.getPrompt(media.promptId!);
        } catch (_) {
          prompt = null;
        }
      }
      // 集合成员：拿到失败**不影响详情页**（没有箭头而已，不是错误）。
      //
      // ⚠ 从卡片示例进来时**只看那一组**（`widget.siblings`），不去问集合：
      // 一张示例可能本来是画廊里某个集合的成员，按集合获取会带出卡片之外
      // （已报告的问题）。示例的顺序即卡片中的挂载顺序。
      //
      // ⚠ 从工作台的产物卡进来时**只看这一批**（`widget.siblingIds`），同样不问集合：
      // 一批产物可能来自多次提交，在画廊里会落在各自的分组里；按集合取成员
      // 就会变成"点开哪一张就进它自己那个分组"（已报告的问题）。
      var siblings = const <int>[];
      var siblingMedia = <int, MediaAsset>{};
      final fixed = widget.siblings;
      final fixedIds = widget.siblingIds;
      if (fixed != null) {
        siblings = [for (final item in fixed) item.id];
        siblingMedia = {for (final item in fixed) item.id: item};
      } else if (fixedIds != null) {
        // 调用方只有 id：补齐这一批的完整元数据后再画（翻页动画要同时
        // 画出前后两条，缺一条就翻不过去）。
        final assets = await _assetsForIds(fixedIds, store, media);
        siblings = [for (final item in assets) item.id];
        siblingMedia = {for (final item in assets) item.id: item};
      } else if (media.collectionId != null) {
        try {
          final page = await store.api.listMedia(
            collectionId: media.collectionId,
            sort: 'oldest',
            size: 200,
          );
          siblings = page.items.map((e) => e.id).toList();
          siblingMedia = {for (final item in page.items) item.id: item};
        } catch (_) {
          siblings = const [];
        }
      }
      if (!mounted || _currentId != id) return;
      siblingMedia[media.id] = media;

      // 视频在桌面本地后端上直接播磁盘原件（不走 HTTP），见 [_videoPath]。
      String? videoPath;
      if (Platform.isWindows && media.kind == MediaKind.video) {
        try {
          videoPath = await store.api.mediaPath(media.id);
        } catch (_) {
          // 远程后端 / 路径接口不可用：回落到 HTTP，不打断打开详情。
          videoPath = null;
        }
        if (!mounted || _currentId != id) return;
      }
      // 图片换页：面板更新推迟到翻页动画结束（见 [_applyPendingInfo]）。
      // 视频 / 音频 / 单张没有翻页动画，立即换面板。
      final defer =
          deferInfo && media.kind == MediaKind.image && siblings.length > 1;
      setState(() {
        if (defer) {
          _pendingInfo = (media: media, prompt: prompt);
        } else {
          _media = media;
          _prompt = prompt;
          _infoPanelCache = null;
        }
        _siblings = siblings;
        _siblingMedia
          ..clear()
          ..addAll(siblingMedia);
        _cachedFile = null;
        _autoCacheSkipped = false;
        _videoPath = videoPath;
        _loading = false;
      });
      if (defer) _schedulePendingInfo();
      // 翻页动画（300ms）结束后再预热左右相邻两张：下载 / 解码 / 上传纹理
      // 不跟动画挤在同一帧。失败不打扰界面，翻到那一页时 `Image` 照常报错。
      _schedulePrecache(store, id);
      // 详情页打开 = 查看原件：默认缓存到手机，之后离线也能看 / 保存。
      // 失败不打扰界面，继续用网络图（见 MediaCache.ensure）。
      //
      // ⚠ **大的视频 / 音频不在此处自动下载**（缓存需设上限）：
      //    一条 300MB 的视频，仅滑动查看一次，不应占用 1/5 预算 ——
      //    要存到手机是显式动作（菜单「保存到手机相册」会自己 ensure）。
      final already = await MediaCache.instance.cached(media.id, thumb: false);
      if (mounted && _currentId == media.id && already != null) {
        // 之前下过（或上一步「保存到相册」下过）：直接用它，别再走网络。
        setState(() => _cachedFile = already);
      } else if (MediaCache.shouldAutoCache(
        sizeBytes: media.sizeBytes,
        streaming: media.kind != MediaKind.image,
      )) {
        final cached = await MediaCache.instance.ensure(
          media.id,
          url: media.fileUrl,
          thumb: false,
          api: store.api,
        );
        if (mounted && _currentId == media.id && cached != null) {
          setState(() => _cachedFile = cached);
        }
      } else if (mounted && _currentId == media.id) {
        setState(() => _autoCacheSkipped = true);
      }
    } catch (e) {
      if (!mounted || _currentId != id) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// 推迟到翻页动画之后再预热（600ms 足以覆盖 300ms 的过渡）。
  void _schedulePrecache(LibraryStore store, int id) {
    _precacheTimer?.cancel();
    _precacheTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted && _currentId == id) _precacheNeighbors(store);
    });
  }

  /// 面板更新的兜底：数据在动画结束之后才回来时，`onTransitionEnd` 已经错过。
  void _schedulePendingInfo() {
    _pendingInfoTimer?.cancel();
    _pendingInfoTimer = Timer(
      const Duration(milliseconds: 450),
      _applyPendingInfo,
    );
  }

  /// 把换页期间暂存的面板信息应用到界面（动画结束或兜底计时器触发）。
  void _applyPendingInfo() {
    _pendingInfoTimer?.cancel();
    final pending = _pendingInfo;
    if (pending == null || !mounted) return;
    _pendingInfo = null;
    setState(() {
      _media = pending.media;
      _prompt = pending.prompt;
      _infoPanelCache = null;
    });
  }

  /// 预解码左右相邻两张图（为**下一次**翻页提前下载 / 解码 / 上传纹理）。
  ///
  /// 不预热时，目标页的 `Image` 在动画第一帧才开始解析图片，一帧里同时做翻页与
  /// 解码，动画会明显停顿；预热之后切换只移动图层。只预热图片，视频 / 音频不碰。
  void _precacheNeighbors(LibraryStore store) {
    if (!mounted) return;
    final i = _indexInSiblings;
    if (i < 0) return;
    for (final j in [i - 1, i + 1]) {
      if (j < 0 || j >= _siblings.length) continue;
      final asset = _siblingMedia[_siblings[j]];
      if (asset == null || asset.kind != MediaKind.image) continue;
      final provider = NetworkImage(store.api.absolute(asset.fileUrl));
      // 失败（文件不在 / 网络断）不影响界面：翻到那一页时 Image 会自己报错。
      // 这里必须给 `onError`：不给的话 precache 的异常会走 `FlutterError.reportError`，
      // 用例里（HTTP 一律 400）会直接判失败。
      unawaited(precacheImage(provider, context, onError: (_, _) {}));
    }
  }

  /// 按给定顺序取出这一组产物的完整元数据。
  ///
  /// 先复用 [_siblingMedia]（左右切换时相邻几条已经取过），
  /// 只补缺的。取不到的 id 直接略去 —— 同批里有一条已经不在盘上，
  /// 不该让整组都打不开；计数与左右切换只算真正能打开的那几条。
  Future<List<MediaAsset>> _assetsForIds(
    List<int> ids,
    LibraryStore store,
    MediaAsset current,
  ) async {
    final byId = <int, MediaAsset>{
      for (final id in ids)
        if (_siblingMedia[id] != null) id: _siblingMedia[id]!,
    };
    byId[current.id] = current;
    final missing = [
      for (final id in ids)
        if (!byId.containsKey(id)) id,
    ];
    if (missing.isNotEmpty) {
      final fetched = await Future.wait(
        missing.map<Future<MediaAsset?>>((id) async {
          try {
            return await store.api.getMedia(id);
          } catch (_) {
            // 取不到就略去，见本方法的说明。
            return null;
          }
        }),
      );
      for (final asset in fetched) {
        if (asset != null) byId[asset.id] = asset;
      }
    }
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }

  /// 当前这条在集合里的下标（不在集合里 = -1）。
  int get _indexInSiblings => _siblings.indexOf(_currentId);

  /// 上一条 / 下一条的 id（没有就返回 null → 按钮禁用、快捷键不响应）。
  int? get _prevId {
    final i = _indexInSiblings;
    return (i > 0) ? _siblings[i - 1] : null;
  }

  int? get _nextId {
    final i = _indexInSiblings;
    return (i >= 0 && i + 1 < _siblings.length) ? _siblings[i + 1] : null;
  }

  /// 切到集合里的另一条：**原地替换内容，路由不变**。
  ///
  /// 为什么不 `pushReplacement`：那在 Flutter 里等于"**旧页销毁 + 新页进场**"——
  /// 表现为"窗口关闭后又打开"，且页面骨架（AppBar / 布局 / 滚动位置）全重建。
  /// 需求原文："太奇怪了。能不能改成更加舒服的过渡方式：页面不变，但是填充内容实时改变？"
  ///
  /// 所以这里只改 `_currentId` 再取一次数据：
  ///  * **路由始终是同一个**（后退一次就回画廊，不会翻十张要按十次）；
  ///  * 页面骨架原地不动，只有内容区换；
  ///  * `showSpinner: false` —— 切换时不闪加载圈，旧图一直显示到新图数据到位
  ///    （`getMedia` 是本机后端，通常几十毫秒）。
  ///
  /// ⚠ **面板更新推迟到翻页动画结束**：`_load` 先把新的 `_media` / `_prompt` 暂存
  /// 到 `_pendingInfo`，动画结束（或 450ms 兜底）后再用**同一次 setState** 应用。
  /// 图片先滑入，右侧提示词面板在动画结束后一次换好；否则长提示词的排版会和翻页
  /// 挤在同一帧，动画中途出现长帧。
  ///
  /// 旧 `_prompt` 在过渡期间保持原样，不清空 —— 清空会让面板先空一下再填上。
  void _goTo(int id) {
    if (id == _currentId) return;
    // 上一条保存过的大原件在这一刻回收（页面马上换内容，那个文件没人再用了）
    _flushPendingEvict();
    _pendingInfo = null;
    _pendingInfoTimer?.cancel();
    setState(() => _currentId = id);
    _load(showSpinner: false, deferInfo: true);
  }

  /// 「复制文件本身」：把磁盘上的原件放进系统剪贴板（资源管理器里能直接粘出文件）。
  ///
  /// 三条纪律：
  /// 1. 磁盘路径**由后端给**（`GET /api/media/{id}/path`）—— 前端不拼路径（AGENTS §7）；
  /// 2. 路径拿不到（文件不在盘上 / 产物不存在）就**如实说**，不假装成功；
  /// 3. 写剪贴板失败也**如实说**，并给出退路（「复制文件地址」）。
  Future<void> _copyFileToClipboard(
    LibraryStore store,
    int mediaId,
    ScaffoldMessengerState messenger,
  ) async {
    final String path;
    try {
      path = await store.api.mediaPath(mediaId);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('拿不到磁盘路径，$e')));
      return;
    }
    if (path.isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('这条产物的文件不在盘上')));
      return;
    }
    final ok = await FileClipboard.writeFiles([path]);
    messenger.showSnackBar(
      SnackBar(
        content: Text(ok ? '已复制文件，可以在资源管理器里 Ctrl+V 粘贴' : '复制文件失败，可以改用「复制文件地址」'),
      ),
    );
  }

  /// 「保存到手机相册」：先确保原件已缓存，再交给原生 MediaStore。
  ///
  /// 缓存**默认在打开详情时就开始下载**（见 [_load]）；这里只是兜底：
  /// 可能在下载未完成时就执行保存，或从其他入口直接进入。
  Future<void> _saveToGallery(
    LibraryStore store,
    MediaAsset media,
    ScaffoldMessengerState messenger,
  ) async {
    final file =
        _cachedFile ??
        await MediaCache.instance.ensure(
          media.id,
          url: media.fileUrl,
          thumb: false,
          api: store.api,
        );
    if (file == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('这条产物还没缓存到本机，先连上桌面再试一次')),
      );
      return;
    }
    final mime = (media.mimeType?.trim().isNotEmpty ?? false)
        ? media.mimeType!
        : _mimeForMedia(media);
    try {
      await MediaSaver.saveToGallery(
        path: file.path,
        mime: mime,
        name: media.originalName,
      );
      // 相册里已经有一份：这条要是不小，离开页面时把缓存副本收掉（见
      // [_evictAfterSaveId]）—— 不然同一条 300MB 的视频会在手机上存三份
      // （桌面一份、缓存一份、相册一份）。
      try {
        if (await file.length() >= kEvictAfterSaveMinBytes) {
          _evictAfterSaveId = media.id;
        }
      } catch (_) {
        // 拿不到大小就算了一次性的，不回收
      }
      messenger.showSnackBar(const SnackBar(content: Text('已保存到手机相册')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('保存失败，$e')));
    }
  }

  /// 「分享」：先确保原件已缓存，再交给系统分享面板（`ACTION_SEND`）。
  ///
  /// 与保存相册同一条缓存路径；分享**不删缓存**（用户可能还要再发一次）。
  Future<void> _shareMedia(
    LibraryStore store,
    MediaAsset media,
    ScaffoldMessengerState messenger,
  ) async {
    final file =
        _cachedFile ??
        await MediaCache.instance.ensure(
          media.id,
          url: media.fileUrl,
          thumb: false,
          api: store.api,
        );
    if (file == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('这条产物还没缓存到本机，先连上桌面再试一次')),
      );
      return;
    }
    final mime = (media.mimeType?.trim().isNotEmpty ?? false)
        ? media.mimeType!
        : _mimeForMedia(media);
    try {
      await MediaShare.shareFile(path: file.path, mime: mime);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('分享失败，$e')));
    }
  }

  static String _mimeForMedia(MediaAsset media) {
    final ext = media.originalName.split('.').last.toLowerCase();
    return switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'mp4' => 'video/mp4',
      'webm' => 'video/webm',
      'mov' => 'video/quicktime',
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      'ogg' => 'audio/ogg',
      _ => switch (media.kind) {
        MediaKind.video => 'video/mp4',
        MediaKind.audio => 'audio/mpeg',
        MediaKind.image => 'image/jpeg',
      },
    };
  }

  /// 「存为预设」：把这条产物当初用的提示词**复制**成一条新预设。
  ///
  /// 为什么是复制、不是就地改：自动捕获的提示词行是**运行记录**
  /// （`capture_runs.prompt_id` 指向它），改它等于篡改台账（R10 那条链）。
  /// "我想以后反复用这套词"是另一件事 —— 所以另起一条 `Manual` 来源的预设。
  ///
  /// 2026-11-19：同时把源提示词的**工作流绑定**带过来（`workflowFromPromptId`）。
  /// 以前只复制正文与参数，存出来的预设没有工作流 —— `@` 面板的
  /// 「直接用它的工作流」永远是灰的，预设只剩一堆生成参数。
  Future<void> _saveAsPreset(BuildContext context, Prompt source) async {
    final store = context.read<LibraryStore>();
    final messenger = ScaffoldMessenger.of(context);
    final name = await _promptText(
      title: '存为预设',
      label: '预设名',
      initial: source.title.isEmpty ? '未命名预设' : '${source.title}（预设）',
    );
    if (name == null || !mounted) return;
    try {
      final saved = await store.api.createPrompt(
        source.copyWith(id: 0, title: name),
        workflowFromPromptId: source.id,
      );
      await store.refreshAll();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            saved.hasWorkflow
                ? '已存为预设「$name」，工作流也一起带上了'
                : '已存为预设「$name」（这条产物没有保存工作流）',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('存为预设失败: $e')));
    }
  }

  /// 编辑产物**自身**的标签。关联提示词的标签由提示词那边维护，这里不改。
  Future<void> _editTags(MediaAsset media) async {
    if (!mounted) return;
    final store = context.read<LibraryStore>();
    final tags = await showTagEditorDialog(
      context,
      initial: media.ownTags,
      title: '编辑产物标签',
      label: '产物标签',
    );
    if (tags == null || !mounted) return;
    try {
      await store.api.updateMedia(media.id, tags: tags);
      await _load();
      if (mounted) store.refreshAll();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存标签失败: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.read<LibraryStore>();

    if (_loading && _media == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_error != null || _media == null) {
      return Scaffold(
        appBar: AppBar(),
        body: ErrorState(message: _error ?? '产物不存在', onRetry: _load),
      );
    }

    final m = _media!;
    final fileUrl = store.api.absolute(m.fileUrl);

    // ContextMenuScope：右键菜单的宿主（不铺 ModalBarrier，菜单打开时也能滚动）
    // Builder 让下面的 context 落在 Scope **之内**，showAppContextMenu 才找得到宿主。
    return ContextMenuScope(
      child: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(
            title: Text(
              m.title.isEmpty ? m.originalName : m.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              IconButton(
                tooltip: m.favorite ? '取消收藏' : '收藏',
                icon: Icon(
                  m.favorite ? Icons.star : Icons.star_border,
                  color: m.favorite
                      ? Theme.of(context).colorScheme.tertiary
                      : null,
                ),
                onPressed: () async {
                  await store.api.updateMedia(m.id, favorite: !m.favorite);
                  await _load();
                  if (mounted) store.refreshAll();
                },
              ),
              AppMenuButton<String>(
                tooltip: '更多',
                onSelected: (v) async {
                  final messenger = ScaffoldMessenger.of(context);
                  final navigator = Navigator.of(context);
                  switch (v) {
                    case 'rename':
                      final name = await _promptText(
                        title: '重命名',
                        label: '标题',
                        initial: m.title.isEmpty ? m.originalName : m.title,
                      );
                      if (name != null) {
                        await store.api.updateMedia(m.id, title: name);
                        await _load();
                      }
                      break;
                    case 'notes':
                      final notes = await _promptText(
                        title: '编辑备注',
                        label: '备注',
                        initial: m.notes ?? '',
                        multiline: true,
                      );
                      if (notes != null) {
                        await store.api.updateMedia(m.id, notes: notes);
                        await _load();
                      }
                      break;
                    case 'tags':
                      final tags = await showTagEditorDialog(
                        context,
                        initial: m.ownTags,
                        title: '编辑产物标签',
                        label: '产物标签',
                      );
                      if (tags != null) {
                        await store.api.updateMedia(m.id, tags: tags);
                        await _load();
                        if (mounted) store.refreshAll();
                      }
                      break;
                    case 'open':
                      final uri = Uri.parse(fileUrl);
                      if (await canLaunchUrl(uri)) {
                        await launchUrl(
                          uri,
                          mode: LaunchMode.externalApplication,
                        );
                      } else {
                        messenger.showSnackBar(
                          const SnackBar(content: Text('无法用系统播放器打开')),
                        );
                      }
                      break;
                    case 'copyUrl':
                      await copyToClipboard(context, fileUrl, label: '文件地址');
                      break;
                    case 'detach':
                      // 移出之后要**重新拉一遍**：`_siblings` 少一个，左右箭头跟着收起
                      await store.api.updateMedia(m.id, clearCollection: true);
                      await _load();
                      messenger.showSnackBar(
                        const SnackBar(content: Text('已移出集合')),
                      );
                      break;
                    case 'copyFile':
                      await _copyFileToClipboard(store, m.id, messenger);
                      break;
                    case 'export':
                      // 单条导出：与画廊多选 / 设置页共用同一个弹窗和后端端点。
                      await showExportDialog(context, mediaIds: [m.id]);
                      break;
                    case 'saveToGallery':
                      await _saveToGallery(store, m, messenger);
                      break;
                    case 'share':
                      await _shareMedia(store, m, messenger);
                      break;
                    case 'nsfw':
                      // 手动标记 / 取消标记：AI 未声明的内容
                      // （自己导入的、或老数据）由手动决定 —— 打码只作用于标记过的条目。
                      // 先把 store 取出来：后面有 await，再碰 `context` 就是跨异步间隙用 BuildContext。
                      final nsfwStore = context.read<NsfwStore?>();
                      await store.api.updateMedia(m.id, nsfw: !m.nsfw);
                      await _load();
                      if (mounted) store.refreshAll();
                      // 标记成功 ≠ 一定会打码：模糊是第二个开关。详情页本身不打码，
                      // 回列表看到的才是结论，这里必须把条件说清楚。
                      final blurOn = nsfwStore?.blurEnabled ?? false;
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text(
                            m.nsfw
                                ? '已取消 NSFW 标记'
                                : (blurOn
                                      ? '已标记为 NSFW，回到列表后预览图会打码'
                                      : '已标记为 NSFW；「NSFW 内容模糊显示」没开，预览图不会打码'),
                          ),
                        ),
                      );
                      break;
                    case 'delete':
                      final ok = await confirmDialog(
                        context,
                        title: '删除产物',
                        message: '确定删除「${m.originalName}」吗？磁盘上的文件也会被删除。',
                      );
                      if (ok) {
                        await store.deleteMedia(m.id);
                        navigator.pop();
                      }
                      break;
                  }
                },
                options: [
                  const MenuOption(
                    value: 'rename',
                    icon: Icons.drive_file_rename_outline,
                    label: '重命名',
                  ),
                  const MenuOption(
                    value: 'notes',
                    icon: Icons.notes,
                    label: '编辑备注',
                  ),
                  const MenuOption(
                    value: 'tags',
                    icon: Icons.sell_outlined,
                    label: '编辑标签',
                  ),
                  MenuOption(
                    value: 'nsfw',
                    icon: m.nsfw
                        ? Icons.visibility
                        : Icons.visibility_off_outlined,
                    label: m.nsfw ? '取消 NSFW 标记' : '标记为 NSFW',
                  ),
                  const MenuOption(
                    value: 'open',
                    icon: Icons.open_in_new,
                    label: '用系统播放器打开',
                  ),
                  // 归类纠错（2026-10-18）：只有真在某个集合里才给这一项。
                  // 后端会同时记录"已移出"，因此拆分后回填不会再归回。
                  if (m.isCollection)
                    MenuOption(
                      value: 'detach',
                      icon: Icons.call_split,
                      label: '移出集合（共 ${m.collectionSize} 张里的这一张）',
                      dividerBefore: true,
                    ),
                  const MenuOption(
                    value: 'copyUrl',
                    icon: Icons.link,
                    label: '复制文件地址',
                    dividerBefore: true,
                  ),
                  // 「复制文件本身」（2026-10-18）：写 CF_HDROP，资源管理器里能直接粘出文件。
                  // 只有 Windows 有这条路（见 `lib/core/file_clipboard.dart`）。
                  if (FileClipboard.supported)
                    const MenuOption(
                      value: 'copyFile',
                      icon: Icons.file_copy_outlined,
                      label: '复制文件（可在资源管理器粘贴）',
                    ),
                  if (Platform.isWindows)
                    const MenuOption(
                      value: 'export',
                      icon: Icons.save_alt,
                      label: '导出这一条…',
                      dividerBefore: true,
                    ),
                  // 手机端：把**这一条**存进系统相册（与桌面「导出产物」不是同一件事）。
                  // 大文件在打开详情时没有自动缓存（见 `_autoCacheSkipped`），所以这里
                  // 把"点它才会下载、大概多大"直接写在菜单上 —— 避免被误认为已下载完成。
                  if (MediaSaver.supported)
                    MenuOption(
                      value: 'saveToGallery',
                      icon: Icons.download_outlined,
                      label: _autoCacheSkipped && m.sizeBytes > 0
                          ? '保存到手机相册（下载 ${formatSize(m.sizeBytes)}）'
                          : '保存到手机相册',
                      dividerBefore: true,
                    ),
                  // 手机：直接调系统分享面板（保存到相册之后通常还要再发一次，
                  // 两步并一步；桌面没有这套语义，只有 Windows 的「导出」）。
                  if (MediaShare.supported)
                    const MenuOption(
                      value: 'share',
                      icon: Icons.share_outlined,
                      label: '分享…',
                    ),
                  const MenuOption(
                    value: 'delete',
                    icon: Icons.delete_outline,
                    label: '删除',
                    danger: true,
                    dividerBefore: true,
                  ),
                ],
                button: (context, controller, isOpen) => IconButton(
                  tooltip: '更多',
                  onPressed: () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
                  icon: const Icon(Icons.more_vert),
                ),
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _load,
            // 左右方向键切换同批产物（已报告的问题："方向键在切换按钮选中状态"）。
            //
            // 为什么要 `CallbackShortcuts` + `Focus`（而不是靠按钮自带的焦点遍历）：
            // 方向键默认是 Flutter 的**焦点遍历**快捷键 —— 一按就在页面上的按钮之间跳，
            // 按左键显示的是"某个按钮被选中"，而不是"上一张图"。
            // 这里用一个**自动获得焦点**的 `Focus` 把 ←/→ 接管掉：
            //   · 只在有上一条/下一条时响应（边界上按了什么都不做，不会误触发别的）；
            //   · 其他键（Tab / Enter / 空格）**原样放行**，不影响键盘操作按钮。
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
                  final id = _prevId;
                  if (id != null) _goTo(id);
                },
                const SingleActivator(LogicalKeyboardKey.arrowRight): () {
                  final id = _nextId;
                  if (id != null) _goTo(id);
                },
              },
              child: Focus(
                autofocus: true,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= kWideLayoutMinWidth;
                    // 面板只在 `_media` / `_prompt` 真的换了时重建。`_siblings`、
                    // `_cachedFile` 这些更新复用同一个 widget 实例，整棵面板的
                    // build 与长提示词排版都跳过。
                    final info = _infoPanelCache ??= _InfoPanel(
                      media: m,
                      prompt: _prompt,
                      onChanged: _load,
                      onSaveAsPreset: (p) => _saveAsPreset(context, p),
                      onEditTags: () => _editTags(m),
                    );
                    // ⚠ **不要在这里包 `AnimatedSwitcher`**（已报告的问题："切换时整个界面闪烁"）。
                    //
                    // 曾经把整页（`Row` / `ListView`）包进一个 key 跟着 `_currentId` 变的
                    // `AnimatedSwitcher`：那样每切一张图，**整页骨架**都要重建一遍
                    // （`LayoutBuilder` → `Row` → 两个 `Expanded` → 滚动容器…），
                    // 而旧的那份在 `layoutBuilder` 里还占着位置 —— 于是整块闪。
                    //
                    // 正确做法：**布局原地不动，只让真正变的那块（图片）自己淡入**。
                    // 过渡在 `_previewArea` 里做（见那里的 `AnimatedSwitcher`）。
                    if (wide) {
                      return Row(
                        // stretch：左栏的大图查看器要铺满整屏高度（自己处理拖动 / 缩放）
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 3,
                            child: _previewArea(
                              m,
                              fileUrl,
                              wide: true,
                              file: _cachedFile,
                            ),
                          ),
                          // 右侧信息面板是"与正文并排的二级面板"：走 `sidebar` 角色，
                          // 与左边的大图靠**底色差**分界，不画分隔线（`ui-conventions.md` §10）。
                          Expanded(
                            flex: 2,
                            child: Material(
                              color: AppSurfaces.sidebar(
                                Theme.of(context).colorScheme,
                              ),
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  16,
                                  20,
                                  48,
                                ),
                                child: info,
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    // 窄屏：图片查看器给一块固定的高度，剩下的空间留给提示词
                    final previewHeight = (constraints.maxHeight * 0.62).clamp(
                      240.0,
                      620.0,
                    );
                    return ListView(
                      children: [
                        _previewArea(
                          m,
                          fileUrl,
                          wide: false,
                          height: previewHeight,
                          file: _cachedFile,
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
                          child: info,
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 预览区。
  ///
  /// 图片自带「拖动 + 滚轮缩放 + 缩略图」，必须拿到一块完整、有界的高度，
  /// 所以它不跟外层一起滚；视频 / 音频还是普通内容，交给外层滚动。
  ///
  /// 整块都能**右键**：弹出复制相关的快捷项（地址 / 文件名 / 提示词），
  /// 不用先划选文字再复制。
  Widget _previewArea(
    MediaAsset m,
    String url, {
    required bool wide,
    double? height,
    File? file,
  }) {
    // Builder 取一个**在 ContextMenuScope 里面**的 context 传给右键菜单：
    // 页面自己的 `State.context` 在 Scope 外面，用它找不到菜单宿主。
    return Builder(
      builder: (menuContext) {
        final store = context.read<LibraryStore>();
        final paged =
            m.kind == MediaKind.image &&
            _siblings.length > 1 &&
            _indexInSiblings >= 0;

        // 图片翻页：**两页同时在树里**，拖动到一半就是左右各半张。
        // 页面数据来自 `_siblingMedia`（列成员时后端已经带回来了），所以
        // 不需要等下一次网络请求，拖起来就能看到相邻那张。
        final content = paged
            ? SwipePageView(
                // 这一组成员变了（外部换了一条产物 / 换了集合）才重置翻页器：
                // 不同的成员顺序不同，沿用旧页码会指到别人。
                // ⚠ 别拿 `m.collectionId` 当 key：卡片示例可能来自不同的集合，
                // 每翻一页都会重建整台翻页器、把过渡动画硬切掉。
                key: ValueKey<String>(_siblings.join(',')),
                page: _indexInSiblings + 1,
                pages: _siblings.length,
                controller: _pager,
                builder: (page) {
                  final id = _siblings[page - 1];
                  final asset = id == m.id ? m : _siblingMedia[id];
                  if (asset == null) return null;
                  return _Preview(
                    media: asset,
                    url: id == m.id ? url : store.api.absolute(asset.fileUrl),
                    posterUrl: null,
                    file: id == m.id ? file : null,
                    pager: _pager,
                  );
                },
                onPageChanged: (page) {
                  final id = _siblings[page - 1];
                  _goTo(id);
                },
                // 换页动画结束后：应用推迟的面板信息，再预热左右相邻两张。
                onTransitionEnd: () {
                  _applyPendingInfo();
                  _schedulePrecache(store, _currentId);
                },
              )
            : _Preview(
                media: m,
                url: url,
                posterUrl: _posterUrl(m),
                localPath: _videoPath,
                file: file,
              );

        final preview = GestureDetector(
          // translucent：视频/音频四周的留白也要右键
          behavior: HitTestBehavior.translucent,
          onSecondaryTapDown: (d) =>
              _showPreviewMenu(menuContext, m, url, d.globalPosition),
          // ⚠ **滚轮冲突**（"窄屏下滚轮同时滚动界面与缩放图片"）：
          //
          // 窄屏时详情页是 `ListView`，而大图查看器的滚轮缩放（`InteractiveViewer` 自带）
          // 与列表滚动**同时响应同一个事件** —— 结果滚一下既翻页又缩放。
          //
          // 修法：在预览区外面包一层 `Listener`，把滚轮事件**登记进手势竞技场**，
          // 外层 `Scrollable` 的处理器就会跳过它（这正是 Flutter 自己的
          // `Scrollable` 处理滚轮的方式：`GestureBinding.instance.pointerSignalResolver`，
          // 谁先注册谁赢，而命中测试是**自下而上**的 —— `InteractiveViewer` 在里层先拿到）。
          //
          // 代价（刻意接受）：鼠标停在图上时**不能**用滚轮翻页，得把鼠标移开图再滚。
          // 这是"图上的滚轮 = 缩放"这条通用约定的必然结果 —— 看图工具都这么做。
          child: Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent) {
                GestureBinding.instance.pointerSignalResolver.register(
                  event,
                  (_) {},
                );
              }
            },
            child: content,
          ),
        );

        // 同批产物：左右箭头 + "第几张 / 共几张"。
        //
        // **只给图片**：视频 / 音频的"上一个 / 下一个"在**播放控件那一行**
        // （两者明确分开），因此那两种 kind 直接就是 `preview`。
        // 只有**多于一张**时才叠 —— 单张（或没进组）时连位置都不占
        // （已确定的"只有一份产物时禁用箭头"）。
        final withNav = (m.kind == MediaKind.image && _siblings.length > 1)
            ? Stack(
                fit: StackFit.expand,
                children: [
                  preview,
                  Positioned(
                    left: 4,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _NavArrow(
                        icon: Icons.chevron_left,
                        tooltip: '上一张（←）',
                        onPressed: _prevId == null
                            ? null
                            : () => _goTo(_prevId!),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 4,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: _NavArrow(
                        icon: Icons.chevron_right,
                        tooltip: '下一张（→）',
                        onPressed: _nextId == null
                            ? null
                            : () => _goTo(_nextId!),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: _NavCounter(
                        index: _indexInSiblings + 1,
                        total: _siblings.length,
                      ),
                    ),
                  ),
                ],
              )
            : preview;

        if (m.kind == MediaKind.image) {
          return SizedBox(
            width: double.infinity,
            height: wide ? null : height, // 宽屏时高度由 Row 的 stretch 给
            child: withNav,
          );
        }
        if (m.kind == MediaKind.audio) {
          // 音频没有画面，不需要占满整栏：限宽 + 居中，剩下的空间留给提示词
          final centered = Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: withNav,
            ),
          );
          return wide ? centered : withNav;
        }
        // 视频：宽屏铺满整栏（长边铺满靠播放器自己算），窄屏给固定高度、
        // 不放进滚动容器 —— 播放器的控制条和全屏按钮需要一块稳定可见的区域。
        return SizedBox(
          width: double.infinity,
          height: wide ? null : (height ?? 420),
          child: withNav,
        );
      },
    );
  }

  /// 视频封面（预览图）：后端用 ffmpeg 抽的第一帧；拿不到就返回 null，
  /// 播放器会退化成转圈，不影响播放。
  String? _posterUrl(MediaAsset m) {
    if (m.kind != MediaKind.video) return null;
    final base = context.read<SettingsStore>().baseUrl;
    return '$base/api/media/${m.id}/poster';
  }

  /// 详情页里对媒体本身右键：只列"复制"相关的操作。
  ///
  /// [source] 必须是**在 `ContextMenuScope` 里面**的 context（`_previewArea` 里用
  /// `Builder` 取的那一个），否则找不到右键菜单宿主。
  Future<void> _showPreviewMenu(
    BuildContext source,
    MediaAsset m,
    String url,
    Offset globalPosition,
  ) async {
    final positive = (_prompt?.positivePrompt ?? m.promptPositive ?? '').trim();
    final negative = (_prompt?.negativePrompt ?? m.promptNegative ?? '').trim();

    final action = await showContextMenuAt<String>(
      source,
      globalPosition: globalPosition,
      items: (_) => [
        const MenuOption(value: 'copyUrl', icon: Icons.link, label: '复制文件地址'),
        // 复制**文件本身**（写 CF_HDROP）：资源管理器里能直接粘出文件
        if (FileClipboard.supported)
          const MenuOption(
            value: 'copyFile',
            icon: Icons.file_copy_outlined,
            label: '复制文件',
          ),
        const MenuOption(
          value: 'copyName',
          icon: Icons.description_outlined,
          label: '复制文件名',
        ),
        MenuOption(
          value: 'copyPositive',
          icon: Icons.article_outlined,
          label: '复制正向提示词',
          enabled: positive.isNotEmpty,
          dividerBefore: true,
        ),
        MenuOption(
          value: 'copyNegative',
          icon: Icons.block_outlined,
          label: '复制负向提示词',
          enabled: negative.isNotEmpty,
        ),
      ],
    );
    if (action == null || !mounted) return;

    switch (action) {
      case 'copyUrl':
        await copyToClipboard(context, url, label: '文件地址');
        break;
      case 'copyFile':
        await _copyFileToClipboard(
          context.read<LibraryStore>(),
          m.id,
          ScaffoldMessenger.of(context),
        );
        break;
      case 'copyName':
        await copyToClipboard(context, m.originalName, label: '文件名');
        break;
      case 'copyPositive':
        await copyToClipboard(context, positive, label: '正向提示词');
        break;
      case 'copyNegative':
        await copyToClipboard(context, negative, label: '负向提示词');
        break;
    }
  }

  Future<String?> _promptText({
    required String title,
    required String label,
    required String initial,
    bool multiline = false,
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => _PromptTextDialog(
        title: title,
        label: label,
        initial: initial,
        multiline: multiline,
      ),
    );
  }
}

/// 一行 / 多行文本输入弹窗。
///
/// 控制器由这个 StatefulWidget 自己持有：`showDialog` 的 future 在**退场动画开始前**
/// 就完成了，在调用方 `dispose()` 会让退场期间的重建用到已销毁的控制器
/// （"A TextEditingController was used after being disposed"）。
class _PromptTextDialog extends StatefulWidget {
  final String title;
  final String label;
  final String initial;
  final bool multiline;

  const _PromptTextDialog({
    required this.title,
    required this.label,
    required this.initial,
    required this.multiline,
  });

  @override
  State<_PromptTextDialog> createState() => _PromptTextDialogState();
}

class _PromptTextDialogState extends State<_PromptTextDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: _controller,
          autofocus: true,
          maxLines: widget.multiline ? 5 : 1,
          decoration: InputDecoration(labelText: widget.label),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: const Text('确定'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
//  预览区
// ---------------------------------------------------------------------------

class _Preview extends StatelessWidget {
  final MediaAsset media;
  final String url;
  final String? posterUrl;

  /// 桌面本地后端给出的原件绝对路径（视频专用，见 `_videoPath`）。
  final String? localPath;

  /// 本机缓存原件；有它就不走网络（手机端离线看已缓存的图）。
  final File? file;

  /// 图片在 1:1 时把横向拖动交给它（详情页的翻页控制器）。
  final SwipePageController? pager;

  const _Preview({
    required this.media,
    required this.url,
    this.posterUrl,
    this.localPath,
    this.file,
    this.pager,
  });

  @override
  Widget build(BuildContext context) {
    switch (media.kind) {
      case MediaKind.image:
        // 鼠标拖动平移、滚轮以指针为中心缩放，右下角缩略图指示当前视野
        return ZoomableImageView(
          url: url,
          imageProvider: file == null ? null : FileImage(file!),
          imageSize: (media.width != null && media.height != null)
              ? Size(media.width!.toDouble(), media.height!.toDouble())
              : null,
          onPageDragStart: pager?.beginDrag,
          onPageDragUpdate: pager?.dragBy,
          onPageDragEnd: (velocity) => pager?.endDrag(velocity: velocity),
          onPageDragCancel: pager?.cancelDrag,
        );

      case MediaKind.video:
        return Container(
          color: Colors.black,
          width: double.infinity,
          child: PlatformVideoView.supported
              ? PlatformVideoView(
                  url: url,
                  localPath: localPath,
                  file: file,
                  posterUrl: posterUrl,
                )
              : _Unsupported(
                  icon: Icons.movie_outlined,
                  message: '当前平台不支持内嵌视频播放',
                  hint: '可以用右上角菜单里的「用系统播放器打开」',
                ),
        );

      case MediaKind.audio:
        return Padding(
          padding: const EdgeInsets.all(12),
          child: AudioPlayerView(
            url: url,
            file: file,
            title: media.title.isEmpty ? media.originalName : media.title,
          ),
        );
    }
  }
}

/// 同批产物之间切换的左右箭头。
///
/// `onPressed == null` = **禁用**（不是隐藏）—— 要求的是
/// "只有一份产物时禁用箭头"，所以边界上那个箭头仍在，只是按不动。
class _NavArrow extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  const _NavArrow({required this.icon, required this.tooltip, this.onPressed});

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withValues(alpha: enabled ? 0.45 : 0.18),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: AppPressable(
          borderRadius: BorderRadius.circular(24),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(
              icon,
              size: 26,
              color: enabled ? Colors.white : Colors.white38,
            ),
          ),
        ),
      ),
    );
  }
}

/// "第几张 / 共几张"的小胶囊。
class _NavCounter extends StatelessWidget {
  final int index;
  final int total;

  const _NavCounter({required this.index, required this.total});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '$index / $total',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _Unsupported extends StatelessWidget {
  final IconData icon;
  final String message;
  final String? hint;

  const _Unsupported({required this.icon, required this.message, this.hint});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 46, color: Colors.white54),
          const SizedBox(height: 10),
          Text(message, style: const TextStyle(color: Colors.white70)),
          if (hint != null) ...[
            const SizedBox(height: 4),
            Text(
              hint!,
              style: const TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
//  信息面板：提示词 + 标签 + 元信息
// ---------------------------------------------------------------------------

class _InfoPanel extends StatelessWidget {
  final MediaAsset media;
  final Prompt? prompt;
  final Future<void> Function() onChanged;

  /// 「存为预设」：由页面状态实现（它要拿 LibraryStore 与弹窗）。
  /// `null` = 不显示这个按钮（用例里直接起这个面板时）。
  final void Function(Prompt prompt)? onSaveAsPreset;

  /// 打开标签编辑框（由页面状态实现：它要拿 LibraryStore 并重新加载）。
  final Future<void> Function()? onEditTags;

  const _InfoPanel({
    required this.media,
    required this.prompt,
    required this.onChanged,
    this.onSaveAsPreset,
    this.onEditTags,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final store = context.read<LibraryStore>();
    final p = prompt;
    // `promptTags` 是合并集合；这里把"只在提示词上"的那部分单独标出来，
    // 免得误以为它们也是产物的标签、删了却没反应。
    final promptOnly = media.promptTags
        .where((t) => !media.ownTags.contains(t))
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ---------------- 关联的提示词 ----------------
        // 这里只放"提示词本身"（标题 + 正向 / 负向全文）；
        // 模型 / Seed 这些生成参数归下面单独的卡片，两类信息别混在一张卡里。
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ⚠ 用 `Wrap` 而不是 `Row`（窄屏 pixel overflow）：
                // 这一行是"图标 + 固定宽标题 + 两个按钮"，窄屏（320/384dp）下
                // 固定部分加起来就超过卡片宽度 → `RenderFlex overflowed`。
                // `Wrap` 放不下就把按钮整组换到下一行，**一个控件都不会被裁**。
                Wrap(
                  spacing: 6,
                  runSpacing: 0,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(
                      Icons.link,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    Text('关联的提示词', style: theme.textTheme.titleSmall),
                    TextButton.icon(
                      onPressed: () => _changeLink(context),
                      icon: const Icon(Icons.sync_alt, size: 16),
                      label: Text(media.hasPrompt ? '更换' : '关联'),
                    ),
                    if (media.hasPrompt)
                      TextButton.icon(
                        onPressed: () => _unlink(context),
                        icon: const Icon(Icons.link_off, size: 16),
                        label: const Text('解除'),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                if (p == null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '这条产物还没有关联提示词。可以从它自带的工作流里补录；'
                        '补录不到时，打开工作流蓝图能手动复制提示词。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => _backfillPrompt(context),
                            icon: const Icon(Icons.auto_fix_high, size: 16),
                            label: const Text('从工作流补录'),
                          ),
                          if (media.hasWorkflow)
                            TextButton.icon(
                              onPressed: () => _openWorkflow(context),
                              icon: const Icon(
                                Icons.account_tree_outlined,
                                size: 16,
                              ),
                              label: const Text('打开工作流蓝图'),
                            ),
                        ],
                      ),
                    ],
                  )
                else ...[
                  AppPressable(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => PromptDetailPage(
                            promptId: p.id,
                            showParams: true,
                          ),
                        ),
                      );
                      await onChanged();
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          KindBadge(kind: p.kind),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              p.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const Icon(Icons.chevron_right, size: 18),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  // 「存为预设」：把这条产物当初用的提示词
                  // **复制**成一条新预设，而不是就地改这条自动捕获的提示词。
                  //
                  // 为什么是复制：自动捕获的提示词行是**运行记录**（`capture_runs.prompt_id`
                  // 指向它），改它等于篡改台账；而"我想以后反复用这套词"是另一件事。
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => onSaveAsPreset?.call(p),
                      icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                      label: const Text('存为预设'),
                    ),
                  ),
                  CopyableText(label: '正向提示词', text: p.positivePrompt),
                  if ((p.negativePrompt ?? '').isNotEmpty) ...[
                    const SizedBox(height: 10),
                    CopyableText(label: '负向提示词', text: p.negativePrompt),
                  ],
                ],
              ],
            ),
          ),
        ),

        // ---------------- 生成参数 ----------------
        // 单独一张卡：模型 / 采样器 / Seed / LoRA 这些是"当时怎么跑的"，
        // 和提示词正文是两类东西，混在一个卡片里既难扫也容易看漏。
        if (p != null && PromptParams.hasAny(p)) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 同上一处：`Wrap` 而不是 `Row` —— 窄屏下"生成参数"与右边那句说明
                  // 相加会超过卡片宽度（已报告的 overflow 之一）。
                  Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Icon(
                        Icons.tune,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                      Text('生成参数', style: theme.textTheme.titleSmall),
                      Text(
                        '来自关联的提示词',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  PromptParams(prompt: p),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),

        // ---------------- 标签 ----------------
        Row(
          children: [
            Text('标签', style: theme.textTheme.titleSmall),
            const Spacer(),
            if (onEditTags != null)
              TextButton.icon(
                onPressed: onEditTags,
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('编辑'),
              ),
          ],
        ),
        const SizedBox(height: 4),
        if (media.ownTags.isEmpty && promptOnly.isEmpty)
          Text(
            '暂无标签',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          )
        else ...[
          if (media.ownTags.isNotEmpty) ...[
            Text(
              '产物标签',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              children: [
                for (final t in media.ownTags)
                  TagChip(
                    label: t,
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => TagResultsPage(tag: t),
                        ),
                      );
                    },
                  ),
              ],
            ),
            const SizedBox(height: 4),
          ],
          if (promptOnly.isNotEmpty) ...[
            Text(
              '来自提示词',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              children: [
                for (final t in promptOnly)
                  TagChip(
                    label: t,
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => TagResultsPage(tag: t),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ],
        ],
        const SizedBox(height: 6),
        Text(
          '点击标签可以查看该标签下的全部提示词与产物',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
        const SizedBox(height: 20),

        // ---------------- 元信息 ----------------
        Text('文件信息', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 面板够宽就排成两列，键值对铺满整张卡片；窄了退回单列
                final half = (constraints.maxWidth - 18) / 2;
                final twoColumns = constraints.maxWidth >= 460;
                return Wrap(
                  spacing: 18,
                  children: [
                    for (final item in _fileInfo(media))
                      SizedBox(
                        width: (twoColumns && !item.wide)
                            ? half
                            : constraints.maxWidth,
                        child: _kv(
                          theme,
                          item.key,
                          item.value,
                          full: item.full,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 16),

        // 和「继续上传」「刷新」放在同一行；窄屏用 Wrap 换行，避免挤出边界
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (media.hasWorkflow)
              WorkflowButton(
                title: media.title.isEmpty ? media.originalName : media.title,
                load: () => store.api.mediaWorkflow(media.id),
                blueprint: store.api.workflowBlueprint,
                // 画廊产物绑定的工作流是**历史**：蓝图只读，改参数会让
                // "这张图当时怎么跑的"对不上（用户 2026-11-18 要求）。
                readOnly: true,
                saveBlueprint: (raw, name) =>
                    store.api.saveWorkflow(raw: raw, name: name),
              ),
            OutlinedButton.icon(
              onPressed: () async {
                final ok = await showUploadSheet(
                  context,
                  promptId: media.promptId,
                );
                if (ok) await onChanged();
              },
              icon: const Icon(Icons.upload_file, size: 18),
              label: const Text('继续上传'),
            ),
            TextButton.icon(
              onPressed: () => store.refreshAll(),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('刷新'),
            ),
          ],
        ),
      ],
    );
  }

  /// 文件信息的一行。`wide` 表示这一行的值通常很长（文件名 / 备注），
  /// 让它自己占一整行，而不是挤进半列里折行。
  static List<_FileInfoItem> _fileInfo(MediaAsset media) => [
    _FileInfoItem('文件名', media.originalName, wide: true),
    _FileInfoItem(
      '类型',
      '${media.kind.label}${media.mimeType != null ? ' · ${media.mimeType}' : ''}',
    ),
    _FileInfoItem('大小', formatSize(media.sizeBytes)),
    if (media.width != null && media.height != null)
      _FileInfoItem('尺寸', '${media.width} × ${media.height}'),
    _FileInfoItem('来源', media.source ?? ''),
    _FileInfoItem('加入时间', formatDateTime(media.createdAt)),
    if ((media.sha256 ?? '').isNotEmpty)
      // 显示前 16 位，完整值放到 tooltip 里（鼠标停上去就能看全）
      _FileInfoItem(
        'SHA-256',
        '${media.sha256!.substring(0, 16)}…',
        full: media.sha256,
      ),
    if ((media.notes ?? '').isNotEmpty)
      _FileInfoItem('备注', media.notes!, wide: true),
  ].where((e) => e.value.isNotEmpty).toList();

  Widget _kv(ThemeData theme, String key, String? value, {String? full}) {
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    // 显示值可能是被截断的（SHA-256 只留前 16 位），鼠标停到文字上给完整内容
    final complete = (full == null || full.isEmpty) ? value : full;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 78,
            child: Text(
              key,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ),
          Expanded(
            child: Tooltip(
              message: complete,
              waitDuration: const Duration(milliseconds: 250),
              child: SelectableText(value, style: theme.textTheme.bodySmall),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _changeLink(BuildContext context) async {
    final store = context.read<LibraryStore>();
    final picked = await showPromptPicker(context);
    if (picked == null) return;
    await store.api.updateMedia(media.id, promptId: picked.id);
    await onChanged();
    if (context.mounted) context.read<LibraryStore>().refreshAll();
  }

  Future<void> _unlink(BuildContext context) async {
    final store = context.read<LibraryStore>();
    await store.api.updateMedia(media.id, clearPrompt: true);
    await onChanged();
    if (context.mounted) context.read<LibraryStore>().refreshAll();
  }

  /// 从产物自带的工作流（PNG 内嵌 / 库里保存的那份）补一条提示词。
  Future<void> _backfillPrompt(BuildContext context) async {
    final store = context.read<LibraryStore>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await store.api.backfillMediaPrompt(media.id);
      final promptId = (result['promptId'] as num?)?.toInt();
      final message = result['message'] as String?;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            promptId != null ? (message ?? '已补录提示词') : (message ?? '没有找到提示词正文'),
          ),
        ),
      );
      await onChanged();
      if (context.mounted) await store.refreshAll();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('补录失败：$e')));
    }
  }

  /// 打开这条产物绑定的工作流蓝图（只读）。
  Future<void> _openWorkflow(BuildContext context) async {
    final store = context.read<LibraryStore>();
    final messenger = ScaffoldMessenger.of(context);
    final raw = await store.api.mediaWorkflow(media.id);
    if (raw == null || raw.trim().isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('这条产物没有保存工作流，先补录一次再看蓝图。')),
      );
      return;
    }
    if (!context.mounted) return;
    await showWorkflowBlueprint(
      context,
      title: media.title.isEmpty ? media.originalName : media.title,
      raw: raw,
      diagnose: (raw, {diagnose = true}) =>
          store.api.workflowBlueprint(raw, diagnose: diagnose),
      readOnly: true,
      save: (raw, name) => store.api.saveWorkflow(raw: raw, name: name),
    );
  }
}

/// 「文件信息」里的一行键值对
class _FileInfoItem {
  final String key;

  /// 面板里显示的值（可能会被截断）
  final String value;

  /// 完整值；和 [value] 不同时，鼠标悬停展示这个
  final String? full;

  final bool wide;

  const _FileInfoItem(this.key, this.value, {this.full, this.wide = false});
}
