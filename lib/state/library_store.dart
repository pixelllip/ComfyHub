import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../core/api_client.dart';
import '../core/page_size.dart';
import '../core/settings_store.dart';
import '../models/models.dart';

/// `LibraryStore` 的数据域：一次刷新只影响其中一域，页面只订阅自己那几域。
///
/// 为什么需要：整库一个 `ChangeNotifier` 时，切到预设页触发刷新会让**画廊页与标签页
/// 一起重建**（它们的数据根本没变），实测每页 100ms 上下，两页叠成一帧 200ms。
/// 分域之后，只有数据真变了的那一页重建。
enum LibraryDomain {
  /// 产物列表 / 分页缓存。
  media,

  /// 预设（提示词）列表 / 分页缓存。
  prompts,

  /// 标签词表与分类。
  tags,

  /// 顶部统计数字。
  stats,

  /// 全部（老调用方：`notifyListeners()` 一样会通知到所有域）。
  all,
}

/// 按数据域分发通知。没注册的域就是没人关心，不必遍历所有监听者。
class _DomainNotifier {
  final Map<LibraryDomain, List<VoidCallback>> _listeners =
      <LibraryDomain, List<VoidCallback>>{};

  void add(Set<LibraryDomain> domains, VoidCallback listener) {
    for (final d in domains) {
      _listeners.putIfAbsent(d, () => <VoidCallback>[]).add(listener);
    }
  }

  void remove(VoidCallback listener) {
    for (final list in _listeners.values) {
      list.remove(listener);
    }
  }

  void notify(Set<LibraryDomain> domains) {
    // 去重：一个页面同时订阅了两域、两域都变了时只重建一次。
    final seen = <VoidCallback>{};
    for (final d in domains) {
      for (final l in _listeners[d] ?? const <VoidCallback>[]) {
        if (seen.add(l)) l();
      }
    }
  }
}

/// 全局数据仓库：提示词库 / 媒体画廊 / 标签词表 的搜索状态与缓存。
class LibraryStore extends ChangeNotifier {
  /// [api] 只用于测试时注入假的 HTTP 客户端；生产代码传 null 即可。
  LibraryStore(this._settings, {ApiClient? api}) {
    _apiInjected = api != null;
    this.api = api ?? _libraryClient(_settings.baseUrl);
    _apiBaseUrl = _settings.baseUrl;
    _lastPageSizeMode = _settings.pageSizeMode;
    _settings.addListener(_onSettingsChanged);
  }

  /// 库这一侧（画廊 / 提示词 / 标签）的 HTTP 客户端。
  ///
  /// 令牌**不用在这里接**：`ApiClient` 默认就去读进程内那一份配对令牌
  /// （[PairingTokenCache]）。手机连桌面时它是真值，桌面侧恒为 `null` ⇒ 桌面行为不变。
  static ApiClient _libraryClient(String baseUrl) => ApiClient(baseUrl);

  final SettingsStore _settings;

  /// 这一份 store 用的设置对象（**同一个实例**，不是新造的）。
  ///
  /// 给测试夹具用：界面上有些组件（筛选栏的折叠状态）从 `context` 读 `SettingsStore`，
  /// 而测试是手工搭 `Provider` 的 —— 有了它就不用把 `SettingsStore` 再穿一层参数
  /// （穿错一次就变成"测试里改了设置、界面读的是另一份"，那种 bug 很难看出来）。
  SettingsStore get settings => _settings;

  late ApiClient api;
  String _apiBaseUrl = '';

  /// 测试注入的客户端不允许被 baseUrl 变化替换掉
  bool _apiInjected = false;

  // -------------------------------------------------------------------------
  //  提示词
  // -------------------------------------------------------------------------

  Paged<Prompt> prompts = Paged.empty<Prompt>();
  bool loadingPrompts = false;
  String? promptsError;

  String promptQuery = '';
  final Set<String> selectedTags = <String>{};
  String tagMode = 'any';
  String? promptKind;
  bool onlyFavorite = false;

  /// 只看「未关联产物」的提示词：产物被删除后，
  /// 对应提示词的 mediaCount 会变成 0，用这个筛出来一键清理。
  bool onlyUnlinked = false;
  String promptSort = 'newest';
  int promptPage = 1;

  /// 请求代次：快速连点翻页时只让**最新**那次请求改状态。
  int _promptSeq = 0;

  /// 筛选 / 排序代次：筛选变了以后，旧的预取结果一律不认。
  int _promptGen = 0;

  /// 相邻页缓存（翻页时要在拖动过程中同时画出前后两页）。
  final Map<int, Paged<Prompt>> _promptPages = <int, Paged<Prompt>>{};
  final Map<int, Future<void>> _promptPrefetching = <int, Future<void>>{};

  // -------------------------------------------------------------------------
  //  媒体
  // -------------------------------------------------------------------------

  Paged<MediaAsset> media = Paged.empty<MediaAsset>();
  bool loadingMedia = false;
  String? mediaError;

  String mediaQuery = '';
  final Set<String> mediaTags = <String>{};
  String mediaTagMode = 'any';
  String? mediaKind;
  bool mediaOnlyFavorite = false;
  bool mediaUntagged = false;
  String mediaSort = 'newest';
  int mediaPage = 1;

  /// 请求代次：快速连点翻页时只让**最新**那次请求改状态。
  int _mediaSeq = 0;

  /// 筛选 / 排序代次：筛选变了以后，旧的预取结果一律不认。
  int _mediaGen = 0;

  /// 相邻页缓存（翻页时要在拖动过程中同时画出前后两页）。
  final Map<int, Paged<MediaAsset>> _mediaPages = <int, Paged<MediaAsset>>{};
  final Map<int, Future<void>> _mediaPrefetching = <int, Future<void>>{};

  // -------------------------------------------------------------------------
  //  标签 / 统计
  // -------------------------------------------------------------------------

  List<Tag> tags = const [];
  List<String> tagCategories = const [];
  bool loadingTags = false;
  String? tagsError;

  LibraryStats stats = const LibraryStats();

  bool _disposed = false;

  /// 窗口逻辑尺寸（由 `HomeShell` 每次 build 更新）。它是**提示词列表**自动每页
  /// 数量的依据；画廊不看窗口，改看下面 [_galleryViewport] 量到的实际网格区域。
  /// 测试里直接起画廊页时它是 null，仍用设置里的固定值。
  Size? _viewport;

  /// 窗口尺寸变化后的合并刷新计时器（拖动改窗口时不要每个像素都发一次请求）。
  Timer? _viewportRefresh;

  /// 画廊网格实际拿到的区域（由 `GalleryPage` 在 `LayoutBuilder` 里报告）。
  ///
  /// 它已经扣掉了标题栏、筛选栏与翻页栏，只差网格自己的内边距；所以按它算出来的
  /// 列 × 完整行就是这一页真正放得下的预览数量，不再用"窗口高度减 170"那种估算。
  Size? _galleryViewport;

  /// 画廊区域变化后的合并刷新计时器。
  Timer? _galleryViewportRefresh;

  /// 上一次看到的每页数量模式：模式切换要重新分页，滑杆只改固定值（由设置页刷新）。
  late PageSizeMode _lastPageSizeMode;

  String get baseUrl => _settings.baseUrl;

  /// 提示词列表当前这一轮分页实际用的每页数量。
  ///
  /// [PageSizeMode.auto] 在电脑端按窗口大小算（见 [autoPageSizeFor]），手机端仍用
  /// 设置里的固定值；[PageSizeMode.fixed] 两端都用固定值。
  ///
  /// 画廊的每页数量**不走这里**：它按自己的实际网格区域算，见 [mediaPageSize]。
  int get pageSize {
    final viewport = _viewport;
    if (_settings.pageSizeMode == PageSizeMode.auto &&
        _isDesktop &&
        viewport != null) {
      return autoPageSizeFor(viewport);
    }
    return _settings.pageSize;
  }

  /// 画廊网格这一轮自动排版的列 / 行 / 格宽；非自动模式或还不知道实际区域时
  /// 返回 null（画廊退回固定数量与 230 的最大格宽）。
  GalleryGridMetrics? get galleryGridMetrics {
    final viewport = _galleryViewport;
    if (_settings.pageSizeMode != PageSizeMode.auto ||
        !_isDesktop ||
        viewport == null) {
      return null;
    }
    return galleryGridMetricsFor(viewport);
  }

  /// 画廊当前这一轮分页实际用的每页数量。
  ///
  /// 自动模式用 [galleryGridMetrics] 算出的"列 × 完整行"；其余情况与提示词共用
  /// [pageSize]。它**不再看窗口高度减去固定值的估算**，也不为底部的「上传产物」
  /// 按钮留格位。
  int get mediaPageSize => galleryGridMetrics?.pageSize ?? pageSize;

  bool get _isDesktop {
    if (kIsWeb) return false;
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
      case TargetPlatform.macOS:
      case TargetPlatform.linux:
        return true;
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return false;
    }
  }

  /// 更新窗口尺寸。`HomeShell` 在 build 里调用；它只记尺寸，不通知界面 ——
  /// 提示词列表的每页数量变了才清缓存并合并刷新一次。
  ///
  /// 画廊不在这一路里：它按 [updateGalleryViewport] 量到的实际网格区域算，
  /// 窗口变化会先反映为画廊自己那次布局，再由那一侧触发刷新。
  void updateViewport(Size size) {
    if (_viewport == size) return;
    final before = pageSize;
    _viewport = size;
    final after = pageSize;
    if (before == after) return;
    _invalidatePromptPages();
    _viewportRefresh?.cancel();
    // 首次进入：页面还没发过请求，直接用新数量发即可，不再多刷一次。
    if (prompts.items.isEmpty && prompts.total == 0 && !loadingPrompts) {
      return;
    }
    _viewportRefresh = Timer(const Duration(milliseconds: 250), () {
      if (!_disposed) unawaited(refreshPrompts());
    });
  }

  /// 更新画廊网格**实际可用**的区域（由 `GalleryPage` 在 `LayoutBuilder` 里报告）。
  ///
  /// 只影响产物分页：列 × 完整行变了才清缓存并合并刷新一次。保存区域时**不通知**
  /// 界面 —— 它是在画廊 build 过程中调用的，同步通知会撞上"build 期间 setState"。
  void updateGalleryViewport(Size size) {
    if (_galleryViewport == size) return;
    final before = mediaPageSize;
    _galleryViewport = size;
    final after = mediaPageSize;
    if (before == after) return;
    _invalidateMediaPages();
    _galleryViewportRefresh?.cancel();
    // 首次进入 / 当前筛选没有结果：没有旧页码需要纠正，直接等下一次正常拉取。
    if (media.items.isEmpty && media.total == 0 && !loadingMedia) return;
    _galleryViewportRefresh = Timer(const Duration(milliseconds: 250), () {
      if (!_disposed) unawaited(refreshMedia());
    });
  }

  void _onSettingsChanged() {
    if (_settings.pageSizeMode != _lastPageSizeMode) {
      _lastPageSizeMode = _settings.pageSizeMode;
      _invalidateMediaPages();
      _invalidatePromptPages();
      unawaited(refreshAll());
    }
    if (_apiInjected) return;
    if (_settings.baseUrl != _apiBaseUrl) {
      api.dispose();
      api = _libraryClient(_settings.baseUrl);
      _apiBaseUrl = _settings.baseUrl;
      refreshAll();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _viewportRefresh?.cancel();
    _galleryViewportRefresh?.cancel();
    _settings.removeListener(_onSettingsChanged);
    api.dispose();
    super.dispose();
  }

  /// 同一帧内的多次变更**合并成一次通知**，并且**按数据域分开**。
  ///
  /// # 为什么合并
  ///
  /// `refreshAll()` 会同时发四路（产物 / 预设 / 标签 / 统计），每一路回来都通知一次；
  /// 而画廊、预设页、标签页都 `watch<LibraryStore>()`，于是**同一屏内被重建 4 次**。
  /// 每一页的 build 都要几十到上百毫秒，叠加起来就是切页时动辄 200ms+ 的长帧
  /// （2026-11-29 实测：切到画廊那一帧 build=238ms，画廊页自己重建了 4 回）。
  ///
  /// # 为什么分域
  ///
  /// 合并之后仍然是"整库一有变化，所有页一起重建"：切到预设页刷新时，画廊与标签页
  /// 明明什么都没变，也要重建一遍（实测每页 100ms 上下，两页就是一帧 200ms）。
  /// 现在每路刷新声明自己的域，页面只订阅自己那份（见 [LibraryDomain]）。
  ///
  /// 用帧末回调而不是 `Timer(0)`：它和 Flutter 的绘制节奏对齐，不会在一帧里漏通知。
  final Set<LibraryDomain> _pendingDomains = <LibraryDomain>{};
  bool _notifyScheduled = false;

  void _safeNotify([LibraryDomain domain = LibraryDomain.all]) {
    if (_disposed) return;
    _pendingDomains.add(domain);
    // **没有 binding 时（纯 Dart 用例 / 命令行）不能排帧**：直接同步通知。
    // 这里不能抛 —— 以前只用 `notifyListeners()`，用例里不初始化 binding 也能跑，
    // 合并通知不该改变这个前提（2026-11-29 `gallery_paging_test` 全红即此）。
    if (!_hasBinding) {
      _flushDomains();
      return;
    }
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (_disposed) {
        _pendingDomains.clear();
        return;
      }
      _flushDomains();
    });
    binding.scheduleFrame();
  }

  /// 把这一帧攒下的域一次性发出去。
  void _flushDomains() {
    if (_pendingDomains.isEmpty) return;
    final domains = _pendingDomains.toList(growable: false);
    _pendingDomains.clear();
    // 全部域都变 = 整库变化，走无参 `notifyListeners`（老调用方不用改）。
    if (domains.contains(LibraryDomain.all)) {
      super.notifyListeners();
    } else {
      _domainNotifier.notify(domains.toSet());
    }
  }

  /// 是否已经初始化过 Flutter binding（决定"排帧合并"还是"同步通知"）。
  bool get _hasBinding {
    try {
      SchedulerBinding.instance;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 分域通知器（页面通过 [addDomainListener] 订阅）。
  final _DomainNotifier _domainNotifier = _DomainNotifier();

  /// 订阅**某一域**的通知（而不是整库）。
  ///
  /// 页面用它替换 `context.watch<LibraryStore>()`：切页 / 刷新时只有数据真变了的
  /// 那一页会重建。返回的监听可以 `removeDomainListener` 摘掉。
  void addDomainListener(Set<LibraryDomain> domains, VoidCallback listener) =>
      _domainNotifier.add(domains, listener);

  void removeDomainListener(VoidCallback listener) =>
      _domainNotifier.remove(listener);

  // -------------------------------------------------------------------------
  //  加载
  // -------------------------------------------------------------------------

  Future<void> refreshAll() async {
    // 整库刷新通常意味着"外面有东西变了"（上传 / 删除 / 关联）：相邻页缓存
    // 可能已经过期，别再拿它去拼翻页动画。
    _invalidateMediaPages();
    _invalidatePromptPages();
    await Future.wait([
      refreshPrompts(),
      refreshMedia(),
      refreshTags(),
      refreshStats(),
    ]);
  }

  Future<void> refreshStats() async {
    try {
      stats = await api.stats();
      _safeNotify(LibraryDomain.stats);
    } catch (_) {
      // 统计失败不影响主流程
    }
  }

  /// 同 [refreshMedia]：批量删除后当前页可能已经不存在，自动回到最后一页，
  /// 避免"删了几个却显示整个库空了"。
  Future<void> refreshPrompts() async {
    final seq = ++_promptSeq;
    final gen = _promptGen;
    final requested = promptPage;
    loadingPrompts = true;
    promptsError = null;
        _safeNotify(LibraryDomain.prompts);
    try {
      var result = await _listPrompts(page: requested);
      if (seq != _promptSeq || gen != _promptGen) return;
      if (result.items.isEmpty &&
          result.total > 0 &&
          requested > result.pages) {
        promptPage = result.pages < 1 ? 1 : result.pages;
        result = await _listPrompts(page: promptPage);
        if (seq != _promptSeq || gen != _promptGen) return;
      }
      prompts = result;
      _promptPages[result.page] = result;
      _prefetchPromptNeighbours(result.page);
    } on ApiException catch (e) {
      if (seq != _promptSeq || gen != _promptGen) return;
      promptsError = e.toString();
      prompts = Paged.empty<Prompt>();
    } catch (e) {
      if (seq != _promptSeq || gen != _promptGen) return;
      promptsError = '$e';
      prompts = Paged.empty<Prompt>();
    } finally {
      // 快速连点翻页时会有多个请求在飞：只有**最新那一个**能收尾，
      // 否则旧请求回来会把 loading 提前关掉、把页码改回旧页。
      if (seq == _promptSeq) {
        loadingPrompts = false;
        _safeNotify(LibraryDomain.prompts);
      }
    }
  }

  /// 第 [page] 页的缓存（当前页永远以 [prompts] 为准）。
  Paged<Prompt>? promptPageData(int page) =>
      prompts.page == page ? prompts : _promptPages[page];

  /// 预取某一页（翻页动画需要同时画出前后两页）。
  ///
  /// 失败**不报错**：真正翻到那一页时 [refreshPrompts] 会再试，并照常把错误
  /// 显示在界面上；这里只是"提前拿一份"。
  Future<void> ensurePromptPage(int page) {
    if (page < 1) return Future<void>.value();
    final known = prompts.pages;
    if (known > 0 && page > known) return Future<void>.value();
    if (promptPageData(page) != null) return Future<void>.value();
    return _promptPrefetching[page] ??= _loadPromptPage(page);
  }

  Future<void> _loadPromptPage(int page) async {
    final gen = _promptGen;
    try {
      final result = await _listPrompts(page: page);
      if (_disposed || gen != _promptGen) return;
      _promptPages[page] = result;
      _safeNotify(LibraryDomain.prompts);
    } catch (_) {
      // 预取是 best-effort，见 [ensurePromptPage]
    } finally {
      _promptPrefetching.remove(page);
    }
  }

  void _prefetchPromptNeighbours(int page) {
    if (page > 1) unawaited(ensurePromptPage(page - 1));
    if (page < prompts.pages) unawaited(ensurePromptPage(page + 1));
  }

  void _invalidatePromptPages() {
    _promptGen++;
    _promptPages.clear();
  }

  Future<Paged<Prompt>> _listPrompts({required int page}) => api.listPrompts(
    q: promptQuery.isEmpty ? null : promptQuery,
    tags: selectedTags.toList(),
    tagMode: tagMode,
    kind: promptKind,
    favorite: onlyFavorite ? true : null,
    hasMedia: onlyUnlinked ? false : null,
    sort: promptSort,
    page: page,
    size: pageSize,
  );

  /// 未关联产物的提示词条数（一键清除入口需要显示将删除的数量）。
  Future<int> countUnlinkedPrompts() async {
    try {
      final page = await api.listPrompts(hasMedia: false, page: 1, size: 1);
      return page.total;
    } catch (_) {
      return 0;
    }
  }

  /// 未关联任何提示词的产物条数（画廊那边的「清除未关联产物」）。
  Future<int> countUnlinkedMedia() async {
    try {
      final page = await api.listMedia(untagged: true, page: 1, size: 1);
      return page.total;
    } catch (_) {
      return 0;
    }
  }

  /// 拉当前这一页产物。
  ///
  /// **页码超出总页数时要回到最后一页**：在"只有一页多"的画廊里多选删除后，
  /// 原来的页码可能已经不存在了 —— 后端对越界页码返回空数组，界面就会显示
  /// "画廊还是空的"，其实库里还有东西，刷新一下才恢复（bug 清单第 2 条）。
  /// 这里额外发一次请求纠正，界面上不会察觉。
  Future<void> refreshMedia() async {
    final seq = ++_mediaSeq;
    final gen = _mediaGen;
    final requested = mediaPage;
    loadingMedia = true;
    mediaError = null;
        _safeNotify(LibraryDomain.media);
    try {
      var result = await _listMedia(page: requested);
      if (seq != _mediaSeq || gen != _mediaGen) return;
      if (result.items.isEmpty &&
          result.total > 0 &&
          requested > result.pages) {
        mediaPage = result.pages < 1 ? 1 : result.pages;
        result = await _listMedia(page: mediaPage);
        if (seq != _mediaSeq || gen != _mediaGen) return;
      }
      media = result;
      _mediaPages[result.page] = result;
      _prefetchMediaNeighbours(result.page);
    } on ApiException catch (e) {
      if (seq != _mediaSeq || gen != _mediaGen) return;
      mediaError = e.toString();
      media = Paged.empty<MediaAsset>();
    } catch (e) {
      if (seq != _mediaSeq || gen != _mediaGen) return;
      mediaError = '$e';
      media = Paged.empty<MediaAsset>();
    } finally {
      if (seq == _mediaSeq) {
        loadingMedia = false;
        _safeNotify(LibraryDomain.media);
      }
    }
  }

  /// 第 [page] 页的缓存（当前页永远以 [media] 为准）。
  Paged<MediaAsset>? mediaPageData(int page) =>
      media.page == page ? media : _mediaPages[page];

  /// 预取某一页（翻页动画需要同时画出前后两页）。
  ///
  /// 失败**不报错**：真正翻到那一页时 [refreshMedia] 会再试，并照常把错误
  /// 显示在界面上；这里只是"提前拿一份"。
  Future<void> ensureMediaPage(int page) {
    if (page < 1) return Future<void>.value();
    final known = media.pages;
    if (known > 0 && page > known) return Future<void>.value();
    if (mediaPageData(page) != null) return Future<void>.value();
    return _mediaPrefetching[page] ??= _loadMediaPage(page);
  }

  Future<void> _loadMediaPage(int page) async {
    final gen = _mediaGen;
    try {
      final result = await _listMedia(page: page);
      if (_disposed || gen != _mediaGen) return;
      _mediaPages[page] = result;
      _safeNotify(LibraryDomain.media);
    } catch (_) {
      // 预取是 best-effort，见 [ensureMediaPage]
    } finally {
      _mediaPrefetching.remove(page);
    }
  }

  void _prefetchMediaNeighbours(int page) {
    if (page > 1) unawaited(ensureMediaPage(page - 1));
    if (page < media.pages) unawaited(ensureMediaPage(page + 1));
  }

  void _invalidateMediaPages() {
    _mediaGen++;
    _mediaPages.clear();
  }

  /// 「仅收藏」时画廊**无视集合**：每张被收藏的图按单张列出（不折叠、也不展开成组）。
  ///
  /// 约束：折叠视图里一个集合只保留**最早那张**作为代表。
  /// 收藏的是其他成员时，它不会出现在「仅收藏」中；代表未被收藏时整组消失。
  /// 所以这一档请求 `collapse=0`（见 [_listMedia]），界面也把 `isCollection` 的格子
  /// 当单图渲染（`gallery_page.dart` 里所有 `isCollection` 判据都过这个开关）。
  bool get mediaFavoritesFlat => mediaOnlyFavorite;

  Future<Paged<MediaAsset>> _listMedia({required int page}) => api.listMedia(
    q: mediaQuery.isEmpty ? null : mediaQuery,
    tags: mediaTags.toList(),
    tagMode: mediaTagMode,
    kind: mediaKind,
    favorite: mediaOnlyFavorite ? true : null,
    untagged: mediaUntagged,
    sort: mediaSort,
    // 画廊默认**折叠集合**：同一批微调的产物显示成一个格子（叠放封面 + 角标）。
    // 详情页/工具要的是"这一个集合的全部成员"，那时传 collectionId 自己列（不走折叠）。
    //
    // ⚠ 但「仅收藏」时**不许折叠**：折叠只认每个集合的代表（最早那张），
    // 代表没被收藏就整组消失、收藏了非代表的那张也永远看不到 ——
    // 这一档需要展示"收藏过的图片"，见 [mediaFavoritesFlat]。
    collapse: !mediaFavoritesFlat,
    page: page,
    size: mediaPageSize,
  );

  Future<void> refreshTags() async {
    loadingTags = true;
    tagsError = null;
      _safeNotify(LibraryDomain.tags);
    try {
      final results = await Future.wait([
        api.listTags(sort: 'popular'),
        api.tagCategories(),
      ]);
      tags = results[0] as List<Tag>;
      tagCategories = results[1] as List<String>;
    } on ApiException catch (e) {
      tagsError = e.toString();
    } catch (e) {
      tagsError = '$e';
    } finally {
      loadingTags = false;
      _safeNotify(LibraryDomain.tags);
    }
  }

  // -------------------------------------------------------------------------
  //  提示词筛选
  // -------------------------------------------------------------------------

  void setPromptQuery(String value) {
    promptQuery = value;
    promptPage = 1;
    _invalidatePromptPages();
    refreshPrompts();
  }

  void toggleTag(String name) {
    if (selectedTags.contains(name)) {
      selectedTags.remove(name);
    } else {
      selectedTags.add(name);
    }
    promptPage = 1;
    _invalidatePromptPages();
    refreshPrompts();
  }

  void clearTags() {
    selectedTags.clear();
    promptPage = 1;
    _invalidatePromptPages();
    refreshPrompts();
  }

  void setTagMode(String mode) {
    tagMode = mode;
    promptPage = 1;
    _invalidatePromptPages();
    refreshPrompts();
  }

  void setPromptKind(String? kind) {
    promptKind = kind;
    promptPage = 1;
    _invalidatePromptPages();
    refreshPrompts();
  }

  void setOnlyFavorite(bool value) {
    onlyFavorite = value;
    promptPage = 1;
    _invalidatePromptPages();
    refreshPrompts();
  }

  void setOnlyUnlinked(bool value) {
    onlyUnlinked = value;
    promptPage = 1;
    _invalidatePromptPages();
    refreshPrompts();
  }

  void setPromptSort(String sort) {
    promptSort = sort;
    promptPage = 1;
    _invalidatePromptPages();
    refreshPrompts();
  }

  void setPromptPage(int page) {
    promptPage = page;
    final cached = _promptPages[page];
    if (cached != null) {
      // 相邻页已经预取好了：**立刻**把内容换过去，翻页动画不用等网络。
      // 顺带作废还在飞的那次请求（否则它回来会把页码/内容改回旧的一页）。
      _promptSeq++;
      promptsError = null;
      loadingPrompts = false;
      prompts = cached;
    _safeNotify(LibraryDomain.prompts);
      _prefetchPromptNeighbours(page);
      return;
    }
    refreshPrompts();
  }

  bool get hasPromptFilter =>
      promptQuery.isNotEmpty ||
      selectedTags.isNotEmpty ||
      promptKind != null ||
      onlyFavorite ||
      onlyUnlinked;

  // -------------------------------------------------------------------------
  //  媒体筛选
  // -------------------------------------------------------------------------

  void setMediaQuery(String value) {
    mediaQuery = value;
    mediaPage = 1;
    _invalidateMediaPages();
    refreshMedia();
  }

  void toggleMediaTag(String name) {
    if (mediaTags.contains(name)) {
      mediaTags.remove(name);
    } else {
      mediaTags.add(name);
    }
    mediaPage = 1;
    _invalidateMediaPages();
    refreshMedia();
  }

  void clearMediaTags() {
    mediaTags.clear();
    mediaPage = 1;
    _invalidateMediaPages();
    refreshMedia();
  }

  void setMediaTagMode(String mode) {
    mediaTagMode = mode;
    mediaPage = 1;
    _invalidateMediaPages();
    refreshMedia();
  }

  void setMediaKind(String? kind) {
    mediaKind = kind;
    mediaPage = 1;
    _invalidateMediaPages();
    refreshMedia();
  }

  void setMediaOnlyFavorite(bool value) {
    mediaOnlyFavorite = value;
    mediaPage = 1;
    _invalidateMediaPages();
    refreshMedia();
  }

  void setMediaUntagged(bool value) {
    mediaUntagged = value;
    mediaPage = 1;
    _invalidateMediaPages();
    refreshMedia();
  }

  void setMediaSort(String sort) {
    mediaSort = sort;
    mediaPage = 1;
    _invalidateMediaPages();
    refreshMedia();
  }

  void setMediaPage(int page) {
    mediaPage = page;
    final cached = _mediaPages[page];
    if (cached != null) {
      // 相邻页已经预取好了：**立刻**把内容换过去，翻页动画不用等网络。
      // 顺带作废还在飞的那次请求（否则它回来会把页码/内容改回旧的一页）。
      _mediaSeq++;
      mediaError = null;
      loadingMedia = false;
      media = cached;
    _safeNotify(LibraryDomain.media);
      _prefetchMediaNeighbours(page);
      return;
    }
    refreshMedia();
  }

  bool get hasMediaFilter =>
      mediaQuery.isNotEmpty ||
      mediaTags.isNotEmpty ||
      mediaKind != null ||
      mediaOnlyFavorite ||
      mediaUntagged;

  // -------------------------------------------------------------------------
  //  变更
  // -------------------------------------------------------------------------

  Future<void> deletePrompt(int id) async {
    await api.deletePrompt(id);
    _invalidatePromptPages();
    await Future.wait([refreshPrompts(), refreshTags(), refreshStats()]);
  }

  // 批量操作走的是后端已有的单条接口（本地库，几条到几十条的循环开销可以忽略），
  // 好处是 App 和后端不需要为"批量"再各维护一套语义。

  Future<void> setPromptsFavorite(Iterable<int> ids, bool favorite) async {
    for (final id in ids) {
      await api.setPromptFavorite(id, favorite);
    }
    _invalidatePromptPages();
    await Future.wait([refreshPrompts(), refreshStats()]);
  }

  Future<void> addTagsToPrompts(Iterable<int> ids, List<String> tags) async {
    for (final id in ids) {
      await api.addPromptTags(id, tags);
    }
    _invalidatePromptPages();
    await Future.wait([refreshPrompts(), refreshTags(), refreshStats()]);
  }

  Future<void> deletePrompts(Iterable<int> ids) async {
    for (final id in ids) {
      await api.deletePrompt(id);
    }
    _invalidatePromptPages();
    await Future.wait([refreshPrompts(), refreshTags(), refreshStats()]);
  }

  /// 批量删除未关联产物的提示词，返回实际删掉的条数。
  ///
  /// 循环按批拉取再删：**不能边删边翻页**（页码会因为前面的记录被删而整体前移，
  /// 漏掉一部分）；每次都重新取第一页，直到取不到为止。
  /// 后端单页上限 200，所以超出部分靠这个循环兜住。
  Future<int> deleteUnlinkedPrompts({int max = 1000}) async {
    var deleted = 0;
    while (deleted < max) {
      final page = await api.listPrompts(hasMedia: false, page: 1, size: 200);
      if (page.items.isEmpty) break;
      for (final p in page.items) {
        await api.deletePrompt(p.id);
        deleted++;
      }
    }
    _invalidatePromptPages();
    await Future.wait([refreshPrompts(), refreshTags(), refreshStats()]);
    return deleted;
  }

  Future<void> deleteMedia(int id) async {
    await api.deleteMedia(id);
    _invalidateMediaPages();
    await Future.wait([refreshMedia(), refreshTags(), refreshStats()]);
  }

  Future<void> togglePromptFavorite(Prompt p) async {
    await api.setPromptFavorite(p.id, !p.favorite);
    _invalidatePromptPages();
    await Future.wait([refreshPrompts(), refreshStats()]);
  }

  Future<void> toggleMediaFavorite(MediaAsset m) async {
    await api.updateMedia(m.id, favorite: !m.favorite);
    _invalidateMediaPages();
    await refreshMedia();
  }
}
