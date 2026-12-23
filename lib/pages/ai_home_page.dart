import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:a2ui_core/a2ui_core.dart' as a2ui;
import 'package:a2ui_flutter/a2ui_flutter.dart' as a2ui_flutter;
import 'package:a2ui_flutter/basic_catalog.dart' show BasicComponents;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderBox, ScrollDirection;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:json_schema_builder/json_schema_builder.dart' show Schema;
import 'package:provider/provider.dart';

import '../core/api_client.dart';
import '../core/file_clipboard.dart';
import '../core/file_drop.dart';
import '../core/formatting.dart';
import '../core/layout_constants.dart';
import '../core/message_extent_cache.dart';
import '../core/pairing_token.dart';
import '../core/photo_capture.dart';
import '../core/settings_store.dart';
import '../core/system_notifications.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../models/ai_models.dart';
import '../state/ai_workspace_store.dart';
import '../widgets/ai_composer_stats.dart';
import '../widgets/ai_pending_banner.dart';
import '../widgets/app_menu.dart';
import '../widgets/attachment_menu.dart';
import '../widgets/attachment_preview.dart';
import '../widgets/common.dart' show FilterChipRow;
import '../widgets/context_menu.dart' show ContextMenuScope;
import '../widgets/edge_swipe_detector.dart';
import '../widgets/extent_cached_list_view.dart';
import '../widgets/m3.dart';
import '../widgets/markdown.dart' show MdImage;
import '../widgets/markdown_view.dart';
import '../widgets/nsfw_blur.dart';
import '../widgets/pressable.dart';
import '../widgets/submit_result_card.dart';
import '../widgets/workflow_blueprint_page.dart';
import '../widgets/workflow_picker.dart';
import '../widgets/workflow_viewer.dart';
import '../widgets/zoomable_image_view.dart';
import 'media_detail_page.dart';
import 'ai_memory_page.dart';
import 'ai_skills_page.dart';
import 'detail_window_manager.dart';
import 'skill_detail_dialog.dart';

// 详情弹窗与正文拆节从这个文件搬到了 `skill_detail_dialog.dart`（这里已经八千多行）。
// 再导出一次，老的引用方（用例、别的页面）不用跟着改 import。
export 'skill_detail_dialog.dart'
    show
        SkillBodyView,
        SkillDetailDialog,
        SkillSection,
        skillBodyFor,
        skillBodyOf;

part 'ai_a2ui_host.dart';
part 'ai_home_ask_card.dart';
part 'ai_home_ask_surface.dart';
part 'ai_home_context_panel.dart';
part 'ai_home_media_examples.dart';
part 'ai_home_panel_surface.dart';
part 'ai_home_model_picker.dart';
part 'ai_home_state_surface.dart';
part 'ai_home_tool_surface.dart';

/// 后端给的相对地址（`/api/ai/attachments/...`）→ 可直接给 `Image.network` 的绝对地址。
///
/// 提问卡的裁图 / 选项示意图都是后端存的相对路径：前端**只补 baseUrl**，
/// 不自己拼第二套附件路径（那种拼法在换端口 / 换机器时一定 404）。
String absoluteBackendUrl(String base, String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return trimmed;
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  return '$base$trimmed';
}

/// 把 AI 正文里的图片地址解析成可加载的来源。
///
/// 只认四种写法：
///  · `media:<id>` —— 画廊产物，缩略图预览、原件看大图；本轮 AI 声明过 `nsfw`
///    的立即打码，引用旧产物时再由 [mediaNsfwLookup] 向后端确认；
///  · `attachment:<id>` —— 用户发的图片附件（沿用附件接口和配对令牌）；
///  · 后端算好的 `/api/media/…`、`/api/ai/attachments/…` 相对地址；
///  · http(s) 外链。
///
/// 外链**绝不能**收到配对令牌；本机文件路径、`file:`、`javascript:` 等一律不认，
/// 由渲染器保留原始 Markdown 文本，不能偷偷变成文件读取入口。
/// `mediaNsfwLookup` 用于确认不在当前消息 `nsfwMediaIds` 里的旧产物是否要打码。
MarkdownImageSource? resolveAiMarkdownImage(
  MdImage image, {
  required String baseUrl,
  required Map<String, String> headers,
  required String Function(int mediaId) mediaThumbUrlOf,
  required String Function(int mediaId) mediaFileUrlOf,
  required String? Function(String? attachmentId) attachmentThumbUrlOf,
  required String? Function(String? attachmentId) attachmentFileUrlOf,
  required Set<int> nsfwMediaIds,
  Future<bool> Function(int mediaId)? mediaNsfwLookup,
}) {
  final raw = image.source.trim();
  if (raw.isEmpty) return null;

  if (raw.startsWith('media:')) {
    final id = int.tryParse(raw.substring('media:'.length));
    if (id == null || id <= 0) return null;
    final alreadyFlagged = nsfwMediaIds.contains(id);
    return MarkdownImageSource(
      url: mediaThumbUrlOf(id),
      fullUrl: mediaFileUrlOf(id),
      headers: headers,
      nsfw: alreadyFlagged,
      revealKey: 'media:$id',
      nsfwCheck: alreadyFlagged || mediaNsfwLookup == null
          ? null
          : () => mediaNsfwLookup(id),
    );
  }

  if (raw.startsWith('attachment:')) {
    final id = raw.substring('attachment:'.length).trim();
    if (id.isEmpty || !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(id)) return null;
    final thumb = attachmentThumbUrlOf(id);
    final full = attachmentFileUrlOf(id);
    if (thumb == null || thumb.isEmpty || full == null || full.isEmpty) {
      return null;
    }
    return MarkdownImageSource(url: thumb, fullUrl: full, headers: headers);
  }

  if (raw.startsWith('/api/media/') || raw.startsWith('/api/ai/attachments/')) {
    final url = absoluteBackendUrl(baseUrl, raw);
    return MarkdownImageSource(url: url, fullUrl: url, headers: headers);
  }

  final uri = Uri.tryParse(raw);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  final backend = Uri.tryParse(baseUrl);
  final isOwnBackend =
      backend != null &&
      backend.scheme == uri.scheme &&
      backend.authority == uri.authority &&
      (uri.path.startsWith('/api/media/') ||
          uri.path.startsWith('/api/ai/attachments/'));
  return MarkdownImageSource(
    url: raw,
    fullUrl: raw,
    headers: isOwnBackend ? headers : const {},
  );
}

/// 程序自己发起的滚动（贴底跟随 / 回到最新消息 / 换会话的落位）有几层在跑。
///
/// 2026-12-12 路线 A 之后，`_StickyScrollController` **不再按锚点修正偏移**，
/// 所以这个计数器不再参与任何判断；保留它只为记录"现在有几层程序滚动在跑"，
/// 以后要按它做判断（例如暂停跟随）时有据可查。
// ignore: unused_element
int _programmaticScrolls = 0;

/// 记一次程序性滚动：它同步派发的那次通知不要被当成总长重估。
///
/// `jumpTo` 在同一次调用里就把偏移改完并同步派发通知，所以包一层调用点就够；
/// 动画之后的每一帧由 `_StickyScrollPosition` 活动类型继续认出来（见
/// `_StickyScrollController._stabilize` 里"视口不在用户手上"那一段）。
void _runProgrammaticScroll(VoidCallback move) {
  _programmaticScrolls++;
  try {
    move();
  } finally {
    _programmaticScrolls--;
  }
}

/// 附件预览取文本时带的头（配对令牌**现取**：空串不发，理由同 `AiApiClient._headers`）。
Map<String, String> attachmentPreviewHeaders() {
  final token = PairingTokenCache.read();
  return {if (token != null && token.isNotEmpty) 'X-ComfyHub-Token': token};
}

/// 历史附件块没有原始文件名时，界面上拿什么称呼它。
///
/// `parts[].text` 为空时调用方会退回 `attachmentId`（一串 UUID）。把 UUID 原样当
/// 标题既难读、又会让"按扩展名判类型"的兜底彻底失效 —— 所以这里换成"图片附件 / 附件"。
String attachmentDisplayName(String raw, {required bool hasPreview}) {
  final name = raw.trim();
  final looksLikeId = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  ).hasMatch(name);
  if (name.isEmpty || looksLikeId) {
    return hasPreview ? '图片附件' : '附件';
  }
  return name;
}

/// 已选画廊产物的只读快照：看缩略图、原文件名 / 类型 / 尺寸，不在这里改产物。
Future<void> showGalleryMediaMentionDialog(
  BuildContext context, {
  required AiWorkspaceStore store,
  required Map<String, dynamic> snapshot,
}) {
  final id = (snapshot['id'] as num?)?.toInt();
  final title = (snapshot['title'] as String? ?? '').trim();
  final original = (snapshot['originalName'] as String? ?? '').trim();
  final fallback = id == null ? '画廊产物' : '#$id';
  final name = title.isNotEmpty
      ? title
      : (original.isNotEmpty ? original : fallback);
  final kind = (snapshot['kind'] as String? ?? '').toUpperCase();
  final kindLabel = switch (kind) {
    'IMAGE' => '图片',
    'VIDEO' => '视频',
    'AUDIO' => '音频',
    _ => '产物',
  };
  final width = (snapshot['width'] as num?)?.toInt();
  final height = (snapshot['height'] as num?)?.toInt();
  final size = width != null && height != null ? '$width×$height' : '';
  final preview = _exampleFromGallerySnapshot(snapshot, store);

  Widget info(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 84,
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );

  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('画廊产物 · $name'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (preview != null) ...[
                _AiMediaExampleTile(
                  key: ValueKey('gallery-mention-image-$id'),
                  frameKey: ValueKey('gallery-mention-image-frame-$id'),
                  data: preview,
                  maxWidth: 520,
                  maxHeight: 360,
                  large: true,
                  onTap:
                      preview.isVideo ||
                          preview.isAudio ||
                          preview.imageUrl == null
                      ? null
                      : () => showImagePreview(
                          ctx,
                          url: preview.fullUrl ?? preview.imageUrl!,
                          imageSize: preview.pixelSize,
                          headers: attachmentPreviewHeaders(),
                        ),
                ),
                const SizedBox(height: 12),
              ],
              info('类型', kindLabel),
              if (original.isNotEmpty) info('原文件名', original),
              if (size.isNotEmpty) info('尺寸', size),
              if (id != null) info('编号', '#$id'),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

/// 一张 `.json` 附件 → 工作流蓝图（发送前可编辑 / 发送后只读）。
///
/// 两处入口共用这一条：
///  * 输入区附件托盘：点一下直接进蓝图**编辑**（与 `@` 卡片点开详情同一个直觉）；
///  * 消息气泡：点开的是**发送时那份文件的只读快照**（历史不能改）。
///
/// 不是工作流的普通 JSON 退回文本预览 —— 不假装每份 `.json` 都能画成节点图。
Future<void> openAttachmentWorkflow(
  BuildContext context,
  AiWorkspaceStore store, {
  required String? attachmentId,
  required String name,
  required String? fileUrl,
  bool readOnly = false,
  String? readOnlyReason,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (attachmentId == null || attachmentId.isEmpty) {
    messenger?.showSnackBar(
      const SnackBar(content: Text('这个附件还没上传完，暂时打不开它的内容。')),
    );
    return;
  }
  final String raw;
  try {
    raw = await store.readAttachmentText(attachmentId);
  } catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text('打不开这个附件，$e')));
    return;
  }
  if (!context.mounted) return;

  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    decoded = null;
  }
  final isWorkflow =
      (decoded is Map && decoded['nodes'] is List) ||
      (decoded != null && looksLikeApiGraph(decoded));
  if (!isWorkflow) {
    if (fileUrl == null) {
      messenger?.showSnackBar(const SnackBar(content: Text('这个附件没有可预览的地址。')));
      return;
    }
    await showAttachmentPreview(
      context,
      url: fileUrl,
      name: name,
      attachmentId: attachmentId,
      modality: 'text',
      headers: attachmentPreviewHeaders(),
    );
    return;
  }

  await showWorkflowBlueprint(
    context,
    title: readOnly ? '$name（只读）' : name,
    raw: raw,
    diagnose: store.workflowBlueprint,
    save: readOnly
        ? null
        : (raw, fileName) => store.saveWorkflow(raw: raw, name: fileName),
    readOnly: readOnly,
    readOnlyReason: readOnlyReason,
  );
}

/// 「从设定图生成角色卡」的固定起手流程。
///
/// 这句话只负责**把意图与顺序说清**：先逐部位问、带裁图、问完再写卡。
/// 具体规则（怎么裁、选项要不要配图、哪些不许问）在系统提示第 26 条里。
const _characterSheetPrompt =
    '这是一张角色设定图。请从上到下逐部位分析，先别急着写卡：'
    '凡是光看图会判错的地方（发型分缝 / 刘海、发饰、领口与服装分层、裙片、袜鞋、手上道具），'
    '都用 ask_user_question 一次问清 —— 每题带一块从这张图上裁下来的局部图，'
    '给几个具体候选项（有可靠示例图就贴在选项前面）；我答完你再按答案写成角色卡。'
    '能看死的颜色和明显款式不要问。';

/// AI 工作台（AIH-001 / AIH-002 / AIK-002）。
///
/// 宽屏三栏：会话列表 | 消息 + 输入 | 工作台信息。
/// 窄屏：会话列表进抽屉，工作台信息进右侧栏抽屉（入口在标题栏，**不用 FAB** ——
/// FAB 会盖住输入区的「发送」按钮），输入区**始终可见**。两侧栏还可以从
/// 屏幕左右 16% 的边缘向内滑出（见 [EdgeSwipeDetector]）。
class AiHomePage extends StatefulWidget {
  const AiHomePage({super.key, this.extentCache});

  /// 消息高度缓存；不传就走全局实例。测试可注入独立实例，避免相互污染。
  final AiMessageExtentCache? extentCache;

  @override
  State<AiHomePage> createState() => _AiHomePageState();
}

class _AiHomePageState extends State<AiHomePage> {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();

  /// 窄屏 Scaffold 的 key：边缘手势要从 State 里调 `openDrawer()`。
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  // 懒构建下也保持滑块稳定：见 `_StickyScrollController` 的注释。
  final _scroll = _StickyScrollController();
  bool _loaded = false;

  /// 消息区的高度缓存（跨滚动 / 换页 / 重启复用，纯布局估算）。
  late final AiMessageExtentCache _extentCache;

  /// 当前输入框内容挂在哪条会话上（用来把草稿写进本地存储）。
  String? _draftConversationId;

  /// 缓存 store：`dispose()` 里不能再碰 `context`
  late AiWorkspaceStore _store;

  /// 左侧会话列表（宽屏左栏 / 窄屏抽屉共用同一个实例）。
  ///
  /// **必须是常驻字段，不能在 `build()` 里新建**：页面在流式回包 / 进度轮询时
  /// 每通知一次就重建一次，若每次都 `_ConversationList(...)` 造一个新 widget，
  /// Flutter 的 `canUpdate` 会认下来并调 `State.build()` —— 侧栏（几十个
  /// ListTile + 每个一个菜单锚点 + Tooltip）就跟着重排，正是 DevTools 里
  /// 那一帧 24.7ms Build 的来源。实例不变时整棵子树被跳过。
  late final Widget _conversationList;

  /// 正在把草稿写回输入框。此时**必须屏蔽** `_onInputChanged` ——
  /// 否则"清空输入框"会被当作"删光文字"，把刚取回的草稿覆盖为空串
  /// （切走再切回后文字丢失）。
  bool _applyingDraft = false;

  /// 第几次切换会话：异步取草稿回来时用它判断"还是不是同一次切换"。
  int _draftEpoch = 0;

  /// 视口是否贴底：**贴底才自动跟随**，翻旧消息时不跟随。
  bool _atBottom = true;

  /// 刚点了发送、正在等**新的提问 / 回答气泡**出现。
  ///
  /// 这段时间里**不做任何"滚到底"动作**：发送请求要等后端建 Run 才返回，
  /// 提前滚到底只会停在**上一轮的末尾**（用户看到的就是"新对话跳到了上一轮尾部"）。
  /// 等到消息条数真的变了，再把视口移到新气泡下方（见 [_onStoreChanged]）。
  bool _awaitingNewRound = false;

  /// 上一次通知时消息区里有多少条消息（配合 [_awaitingNewRound] 识别"新气泡已插入"）。
  int _lastMessageCount = 0;

  /// 是否已经问过系统通知权限。
  ///
  /// Android 13+ 的权限弹窗只在**真正要发通知**之前问一次（不在冷启动弹）；
  /// 用户拒绝后不反复骚扰 —— 设置页的开关随时可以再触发一次请求。
  bool _notificationPermissionAsked = false;

  /// 上一次通知时**消息区里装的是哪条会话**。
  ///
  /// 用来识别"内容整批被换掉"这个时机（换会话 / 重新加载）——
  /// 见 [_resetScrollForConversation]：换会话要把滚动位置重置到最新一条。
  String? _shownConversationId;

  /// 左栏（会话列表）的宽度（逻辑像素）。可拖动，下限 / 上限见
  /// `layout_constants.dart` 的 `kAiConversationPaneWidth` / `kAiSidePaneMaxWidth`。
  ///
  /// 初值来自偏好（上次松手时的宽度），拖动过程中只改这个字段，**松手才落盘**。
  double _conversationPaneWidth = kAiConversationPaneWidth;

  /// 右栏（工作台信息）的宽度，约束同 [_conversationPaneWidth]。
  double _contextPaneWidth = kAiContextPaneWidth;

  /// "已经贴底"的容差，单位像素：**只吸收亚像素误差**，不是"接近底部"。
  ///
  /// 与展开的思考详情（`_StreamingReasoningState._bottomEpsilon`）同一个值、同一条
  /// 纪律：偏一像素就算离开底部，跟随立刻停 —— 用户往上翻一小段（30px）也不该被
  /// 拽回去。判据由 `test/ai_chat_perf_test.dart` 钉着，别把它放大成"接近底部就算贴底"。
  ///
  /// 懒构建的消息区另有**一种**干扰：`maxScrollExtent` 是"已建子项平均高度 × 未建
  /// 条数"估出来的，内容窗口一变（子项建出来 / 回收）总长就会重估并发一次滚动通知，
  /// 而**偏移没动**。那不是用户动作 —— 由 [_onScroll] 的"偏移没变就当没发生"挡掉，
  /// 不靠放大这个容差兜底（容差一旦放大，往上翻一小段又会被拽回底部）。
  static const double _bottomEpsilon = 1.5;

  /// 视口上一次被通知时的偏移。
  ///
  /// 只用来区分"用户动了视口"与"总长在重估"（懒构建下后者也会发滚动通知）。
  double? _lastScrollPixels;

  /// 「回到最新消息」自己那段滑动还在路上。
  ///
  /// 在场期间不按动画帧判贴底：动画起点本来就不在末尾，中途判一次就会把跟随关掉，
  /// 剩下的动画跑完之前新内容不再跟随。
  bool _scrollingToEnd = false;

  /// 帧后跟随重排了几次（等布局用，最多几帧，见 [_followToEnd]）。
  int _followRetries = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _store = context.read<AiWorkspaceStore>();
    _extentCache = widget.extentCache ?? AiMessageExtentCache.instance;
    // 侧栏宽度是"上次松手时"的值；越界 / 坏值在 SettingsStore.load 里已回默认，
    // 这里只负责取用（真正夹到当前窗口能容纳多少由 build 现算）。
    final settings = context.read<SettingsStore>();
    _conversationPaneWidth = settings.aiConversationPaneWidth;
    _contextPaneWidth = settings.aiContextPaneWidth;
    _conversationList = _ConversationList(onRename: _rename);
    _input.addListener(_onInputChanged);
    _scroll.addListener(_onScroll);
    _store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // `load()` 自己是幂等的：切到别的页再回来（页面会被重建）不会重新加载、
      // 更不会再新建一条会话。
      if (mounted) _store.load();
      // 预设页可能在**这个页面挂上来之前**就把文本交过来了（先设文本、再切页），
      // 那时监听器还没挂上 —— 所以这里补一次取用。
      if (mounted) _applyHandoffIfAny();
      // 回到聊天页 = 可能刚从「AI 模型与凭据」改完模型的能力声明回来：
      // 目录重读一次，改动立即生效（此前模型声明需重启客户端才生效）。
      // 冷启动那一次不用：load() 自己会读目录（loaded 还没翻真，正好跳过）。
      if (mounted && _store.loaded) _store.refreshModels();
      // 会话清单同样对齐一次：在别的页（设置 → 从桌面拉取）或另一台设备上
      // 改过库之后，这一页此前只能靠"拉取成功且 applied>0"才刷新 ——
      // 于是出现过"同步成功了，对话记录却要重启 App 才刷新"（2026-11-15 真机）。
      if (mounted && _store.loaded) unawaited(_store.refreshConversations());
    });
    _startConversationRefreshTimer();
  }

  /// 会话列表的**周期对齐**（本页可见时才有）。
  ///
  /// 桌面是唯一真源，它没有"从桌面拉取"这回事 —— 但它不会知道**手机刚把会话推上来**
  /// （`POST /api/sync/push` 写的是后端库，不经过界面）。于是用户坐在 AI 工作台时，
  /// 手机上新建 / 改过的会话要重启电脑端才看得见（2026-11-15 用户报）。
  ///
  /// 判据只读一次清单（桌面是一次本地 GET，手机是一次本地库读）；内容没变时
  /// [AiWorkspaceStore.refreshConversations] **不通知**，所以不会把侧栏变成定时重建。
  Timer? _conversationRefreshTimer;

  void _startConversationRefreshTimer() {
    _conversationRefreshTimer?.cancel();
    _conversationRefreshTimer = Timer.periodic(const Duration(seconds: 20), (
      _,
    ) {
      if (!mounted) return;
      unawaited(_store.refreshConversations());
    });
  }

  /// 输入变化就落草稿：切会话 / 关掉 App 都不会把没发出去的文字丢掉。
  void _onInputChanged() {
    if (_applyingDraft) return;
    // 页面刚挂上来时 `_draftConversationId` 还是空的（要等第一次通知才同步）：
    // 这里就地认领当前会话 —— 否则这段字既不会存进草稿，发送时也不会被清掉，
    // 下一次"取回草稿"就会把它灌回输入框（等于同一条消息发两遍）。
    final id = _draftConversationId ??= _store.conversation?.id;
    if (id == null || !mounted) return;
    _store.saveDraft(id, _input.text);
  }

  /// 会话切换时把上一条的草稿存好、把新一条的草稿取回来。
  void _onStoreChanged() {
    if (!mounted) return;
    _applyHandoffIfAny();
    final id = _store.conversation?.id;
    final count = _store.messages.length;
    // 这一次通知"变了什么"要在动手之前量：下面的换会话重置会把条数基准换掉。
    final switched = id != _shownConversationId;
    final countGrew = count > _lastMessageCount;
    // "新消息"只认**消息 id 里出现了新的那条**：气泡条数与具体是哪几条都算。
    // 生成中同一轮的消息实例会换（正文落库、`parts` 补全），条数也可能在一次
    // 通知里涨了又落回去 —— 只有"多了没见过的 id"才是真的插了新气泡。
    // ⚠ 不要用 `store.sending` 判：思考增量不改消息实例，那一刻 `sending` 可能
    // 正好是 false，于是"思考缩略刷新"被当成"来了新消息"，一路直接拽到最底部。
    final knownIds = _knownMessageIds;
    final newIds = knownIds != null && count > knownIds.length
        ? _store.messages
              .where((m) => !knownIds.contains(m.id))
              .map((m) => m.id)
              .toList()
        : const <String>[];
    _knownMessageIds = {for (final m in _store.messages) m.id};
    // 刚发出去、还没等到新气泡：这一位的用途就是"新气泡出现时跳过去"。
    final messagesChanged =
        switched || newIds.isNotEmpty || (_awaitingNewRound && countGrew);
    _afterContentChanged(switched: switched, messagesChanged: messagesChanged);
    _resetScrollForConversation(id);
    if (_awaitingNewRound && countGrew) {
      // 只认"消息真的变多了"：发送过程中的建会话 / 清草稿也会通知，
      // 那时滚到底只会停在上一轮末尾（正是要修的那个现象）。
      _awaitingNewRound = false;
      _lastMessageCount = count;
    } else if (!_awaitingNewRound) {
      _lastMessageCount = count;
    }
    if (id == _draftConversationId) return;

    final previous = _draftConversationId;
    _draftConversationId = id;
    if (previous != null) {
      // 附件托盘由 Store 随会话存走（`AiWorkspaceStore._stashAttachments`），
      // 这里只保住输入框里的文字
      _store.saveDraft(previous, _input.text);
      // **确实更换会话**时才清空输入框（随后取回新会话草稿）。
      // 页面首次挂载（previous == null）不算切换：此时可能已有输入文字，
      // 清空会丢失输入。
      _setInputText('');
    } else if (id != null && _input.text.isNotEmpty) {
      // 首次通知之前已有输入：该文本属于当前会话，需保存，不能被草稿覆盖。
      // ⚠ **发完第一条消息时输入框已经被清空**（发送那一刻 `_input.clear()`）：
      // 所以这里只有在真的还有字时才存 —— 否则把刚发出的那句话又当草稿存回去，
      // 下一次通知再取回来，表现就是"发送之后输入框里那行字又回来了"。
      _store.saveDraft(id, _input.text);
    }
    if (id == null) return;

    final epoch = ++_draftEpoch;
    _store.loadDraft(id).then((draft) {
      if (!mounted || _draftEpoch != epoch) return;
      // 取草稿期间已开始输入：以当前输入为准，不回退为旧草稿
      if (_input.text.isEmpty) _setInputText(draft.text);
    });
  }

  /// 程序性地修改输入框内容：**不**触发草稿保存（仅手动输入才保存草稿）。
  void _setInputText(String text) {
    _applyingDraft = true;
    _input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _applyingDraft = false;
  }

  /// 取走预设页交过来的文本（`▶️运行`），填进输入框并聚焦。
  ///
  /// 三条别踩：
  ///  1. **取走即清空**（`takeHandoff`）—— 否则每次切回工作台都会再次填入，
  ///     使已清空的输入框重新出现上一段文本；
  ///  2. **仅在输入框为空时填入**：已有输入时直接覆盖会丢失内容；
  ///     有内容时改为"追加到末尾"，保留原输入；
  ///  3. **不触发草稿保存**（走 [_setInputText]）—— 该文本由程序填入，
  ///     不作为手动草稿落盘。
  void _applyHandoffIfAny() {
    if (!_store.hasHandoff) return;
    final text = _store.takeHandoff();
    if (text == null || text.isEmpty) return;
    final existing = _input.text.trim();
    _setInputText(existing.isEmpty ? text : '$existing\n$text');
    _inputFocus.requestFocus();
  }

  @override
  void dispose() {
    _conversationRefreshTimer?.cancel();
    _conversationRefreshTimer = null;
    _input.removeListener(_onInputChanged);
    _scroll.removeListener(_onScroll);
    _store.removeListener(_onStoreChanged);
    // 页面销毁（比如切到别的功能页、关窗口）之前把当前草稿落一次
    final id = _draftConversationId;
    if (id != null) {
      _store.saveDraft(id, _input.text);
    }
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 手动滚到底 / 翻上去时更新"贴底"状态。
  ///
  /// 判据与展开的思考详情（`_StreamingReasoningState._onScroll`）**完全一致**：
  /// 离末尾超过 [_bottomEpsilon] 就算离开底部，贴底才跟随。滚动一像素即脱离"贴底"，
  /// 所以"往上翻一小段又被拽回底部"不会发生。
  ///
  /// 消息区比思考详情多一种干扰：列表是懒构建的，`maxScrollExtent` 由已建子项估算，
  /// 内容窗口一变总长就会重估并发一次滚动通知，而**偏移没动**。那不是用户动作，
  /// 不能拿它把跟随关掉 —— 所以"偏移没变"直接返回。
  ///
  /// 另外**不要**在这里去动 `position`（比如"把在飞的动画按停"）：`UserScrollNotification`
  /// 是在 `ScrollDragController.update` 的中间派发的，此刻 `applyUserOffset` 正等着
  /// `setPixels`，任何 `jumpTo` / `hold` 都会把 `activity` 换成 Idle ——
  /// 结果是**拖动立即失效**，且 Flutter 会直接抛出
  /// `'activity!.isScrolling': is not true`（本机实测过）。
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final pixels = position.pixels;
    final previous = _lastScrollPixels;
    _lastScrollPixels = pixels;
    // 「回到最新消息」自己那段滑动：起点不在末尾，中途每一步都判成"离开底部"就会
    // 把跟随关掉，剩下的动画跑完之前新内容不再跟随。滑动结束（见 [_jumpToBottom]）
    // 再把判据交还给它。
    if (_scrollingToEnd) return;
    if (previous != null && (pixels - previous).abs() <= 0.5) return;
    final next = position.maxScrollExtent - pixels <= _bottomEpsilon;
    if (next != _atBottom && mounted) setState(() => _atBottom = next);
  }

  /// 内容变过之后要不要跟着这条消息往下走 —— **跟随的唯一判据**。
  ///
  /// 与展开的思考详情同一条纪律：**贴底才跟**。判断不出内容有没有变时，最稳妥的
  /// 做法是"不跟"：多跟一次会把用户往上拉过的位置拽回去，少跟一次只是这一帧停在原处。
  ///
  /// 两个例外，都是"去看新的"，与流式增量不是一回事：
  ///   · 换了会话 —— 由 [_resetScrollForConversation] 直接落到最新一条；
  ///   · 插进了新气泡（用户刚发的那条 / 上一轮刚落库的回复）—— 即使视口被翻上去过，
  ///     也回到最新一条。
  void _afterContentChanged({
    bool switched = false,
    bool messagesChanged = false,
  }) {
    if (switched) return;
    if (!messagesChanged && !_atBottom) return;
    // 每一次通知都重新给"等布局"的帧数（上一次那几帧的余额不带过来）。
    _followRetries = 0;
    _followToEnd(force: messagesChanged);
  }

  /// 上一次通知时消息区里有哪些消息 id（判"是不是插了新气泡"）。
  Set<String>? _knownMessageIds;

  /// 换了会话（消息内容**整批被换掉**）时，把滚动位置重置到最新一条。
  ///
  /// 已知现象："总长变小、`pixels` 仍停留在按旧总长计算的位置 ——
  /// 内容被顶到视口外，第一条消息在界面上消失"。触发时机正是这里：
  /// `openConversation` 会把 `messages` 整批换掉，而本页只是重新 `build`，
  /// **滚动位置不会自己重置** —— `pixels` 被原样带到新会话上：
  ///   · 新会话内容更短 → 被夹回/顶出视口；
  ///   · 新会话内容一样长 → 直接落在半路（连夹取都不会发生，用例里实测差 256px）。
  ///
  /// 所以"换会话落在最新一条"这条产品纪律由界面**显式**负责，不靠框架的夹取去猜。
  /// 换会话的目的是查看最新进展，停留在中间位置没有意义。
  ///
  /// 必须放在**帧后**：这一刻新会话的内容还没布局，`maxScrollExtent` 还是旧的，
  /// 当场 `jumpTo` 会跳到一个马上就不成立的偏移上。这里用 `jumpTo`（不是动画）：
  /// 内容整批换掉是"切换"，不是"滚一段"，中间那几帧滑过旧位置没有意义。
  void _resetScrollForConversation(String? id) {
    if (id == _shownConversationId) return;
    _shownConversationId = id;
    // 换会话：消息条数的基准也跟着换。否则"上一轮有 20 条、新会话 0 条"会被
    // 误判成"消息变多"，在还没出现新气泡时就滚一次。
    _lastMessageCount = _store.messages.length;
    if (id == null) return;
    if (mounted) setState(() => _atBottom = true);
    // **懒构建下要落到底部两帧**：第一帧 `jumpTo(max)` 时总长还是"按已建子项估的"，
    // 跳到那一处之后新的子项才被建出来、总长再往上长一截；第二帧再补一次，
    // 才真的落在最后一条上。两帧都是 `jumpTo`（切换不是"滚一段"，中间过程不该被看见）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _settleToEnd(_scroll.position);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _settleToEnd(_scroll.position);
      });
    });
  }

  /// 换会话时**把视口落到底**（`jumpTo`，不是动画：切换不该看见中间过程）。
  ///
  /// 路线 A 之后控制器不再按锚点补偿，落底这一步不需要再额外"打招呼"。
  void _settleToEnd(ScrollPosition position) {
    _runProgrammaticScroll(() => position.jumpTo(position.maxScrollExtent));
  }

  /// 回到最新消息（右下角按钮）。
  void _jumpToBottom() {
    if (mounted) setState(() => _atBottom = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      // 这一路都不按动画帧判贴底（见 [_onScroll]），滑完把判据交还给它。
      _scrollingToEnd = true;
      _runProgrammaticScroll(() {
        final future = _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          // M3 动效令牌（AppMotion）：同一类"回到位置"的动作全 App 用同一档。
          duration: AppMotion.medium,
          curve: AppMotion.emphasized,
        );
        unawaited(
          future.whenComplete(() {
            _scrollingToEnd = false;
            // 下一次通知按真实偏移重新判一次（落点就是末尾，通常判为贴底）。
            _lastScrollPixels = null;
          }),
        );
      });
    });
  }

  /// 贴底时把视口落到**最新一行**（帧后执行，`jumpTo` 不是动画）。
  ///
  /// 这就是展开的思考详情（`_StreamingReasoningState._followIfAtBottom`）的做法：
  /// 内容一变就在帧后直接贴到新的末尾，中间没有"追动画"的过程。消息区同样适用，
  /// 差别只有两点：
  ///
  ///  ① **列表这一帧可能还没挂上**（`hasClients` 为 false）：从空会话发出第一条时，
  ///     树上还是 `_EmptyThread`。不能把请求丢掉 —— 丢掉之后整段回复都不跟随。
  ///     等一帧再看。
  ///  ② **这一帧的总长可能还是 0**（新气泡刚插进树里，还没布局出可滚内容）：
  ///     同样等一帧，别停在原地。
  ///
  /// `force` 只给"插进了新气泡"那一档用：那一次与"用户正在看哪儿"无关。
  void _followToEnd({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_scroll.hasClients) {
        if (_followRetries++ < 4) _followToEnd(force: force);
        return;
      }
      // 用户在这几帧里往上翻了：这一次跟随作废（跟着翻就是把他刚拉走的那一屏推回去）。
      if (!force && !_atBottom) return;
      final position = _scroll.position;
      final max = position.maxScrollExtent;
      if (max <= 0) {
        if (_followRetries++ < 4) _followToEnd(force: force);
        return;
      }
      _followRetries = 0;
      if (position.pixels < max - 0.5) {
        _runProgrammaticScroll(() => position.jumpTo(max));
      } else if (!_atBottom && mounted) {
        // 已经在这一帧的末尾上（新气泡那一次可能刚从上面叫回来）：贴底状态对齐。
        setState(() => _atBottom = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AiWorkspaceStore>();
    final width = MediaQuery.sizeOf(context).width;
    // 宽度阈值只有一份真源（`layout_constants.dart` 的 `kWideLayoutMinWidth`）：
    // 以前这里写死 900，改阈值时这一页会跟壳层脱节。
    final wide = width >= kWideLayoutMinWidth;
    // 第三栏（ComfyUI 状态）只在够宽时才铺开。
    //
    // **900~1199px 区间缺少入口**：该区间内 `wide` 成立 → 无窄屏 FAB，
    // 但 `showPanel` 不成立 → 也无第三栏，
    // 因此「ComfyUI 状态」在界面上**没有入口**。
    // 仅在 900~1199px 将入口放入 AppBar 时，**窄屏仍依赖 FAB** ——
    // 而 FAB 位于 `Scaffold` 右下角，与输入区「发送」按钮重叠：
    // 窗口变窄时会覆盖发送按钮。现在入口只在**一个地方**：
    // 第三栏铺不开时，一律进 AppBar（`onShowStatus`），窄屏不再有 FAB。
    final showPanel = wide && width >= 1200;

    final conversationList = _conversationList;
    // AppBar 显示**当前对话标题**：标题自动生成，
    // 需要常驻可见，以便确认当前会话并可随时改名。
    //
    // **对话主体单独抽成一个会 `watch` 的 widget**（[_Thread]）：流式回包 /
    // ComfyUI 进度轮询每秒会通知好几次，以前是整页（含左侧 240px 会话列表）
    // 跟着重建 —— DevTools 实测一帧 Build 24.7ms、侧栏每个会话行一次重建
    // （Tooltip 12 / MenuAnchor 12 / ListTile 10）。现在只有这棵树重建。
    Future<void> submit(AiWorkspaceStore store, OutgoingMessage message) async {
      // 空输入 + 没有附件：没什么可发的，静默返回（也别弹提示）。
      if (message.text.trim().isEmpty && store.attachments.isEmpty) return;

      // **只有"真的会被发出去"才清空输入框**。
      //
      // 准入判断是同步的、和 `send()` 共用同一份（`store.sendBlockReason()`）：
      // 被拒时（最常见的是"还在生成中又按了一次回车"）一个字节都不动 ——
      // 旧实现为"先清空、再由 send() 拒绝"，输入文字被静默丢弃，
      // 只能手动复制上一条后重发。
      //
      // 清空仍然发生在等待之前：`store.send()` 要一直 await 到整轮结束，
      // 放到后面就会出现"点了发送输入框里的话还在"，看起来像没反应。
      if (store.sendBlockReason() == null) {
        _input.clear();
        // 第一次真的发消息时问一次系统通知权限（Android 13+）。
        // 放到这里而不是冷启动：用户刚做了"要拿回复"的动作，弹窗才有上下文。
        if (!_notificationPermissionAsked &&
            SystemNotifications.supported &&
            context.read<SettingsStore>().aiReplyNotifications) {
          _notificationPermissionAsked = true;
          unawaited(SystemNotifications.requestPermission());
        }
        // **不在这里滚到底**：这一刻新的提问 / 回答气泡还没出现，
        // 滚下去只会停在上一轮的末尾。等 Store 通知"消息变多了"，再由
        // `_onStoreChanged` 在帧后滚到新气泡下方。
        _lastMessageCount = store.messages.length;
        _awaitingNewRound = true;
        // 发送后无论此前翻到哪里，都准备回到底部看新回复
        if (mounted) setState(() => _atBottom = true);
      }
      await store.sendMessage(message);
      // 没有出现新气泡（启动失败 / 被拒）：不要把等待状态留给下一轮
      _awaitingNewRound = false;
    }

    final thread = _Thread(
      controller: _scroll,
      extentCache: _extentCache,
      atBottom: _atBottom,
      input: _input,
      inputFocus: _inputFocus,
      onShowStatus: showPanel ? null : _openContextSidebar,
      onJumpToBottom: _jumpToBottom,
      onSubmitted: submit,
    );

    if (wide) {
      // 三栏之间**不画分隔线**：层次由底色差表达，中间的消息区保持 `surface`。
      //
      // 会话列表与右侧栏都是"离正文 1 步"的并列面板，走同一个 `sidebar` 角色；
      // 右侧栏里的卡片再走 `raised`（[panelCardDecoration]：深色 High、浅色白 + 描边）。
      // `navigation` 是壳层（窗口最外圈的导航栏），不拿来当栏底 —— 它永远比正文暗，
      // 用在这里会让右侧栏平白比左侧栏深一截。
      final scheme = Theme.of(context).colorScheme;
      final conversationPaneColor = AppSurfaces.sidebar(scheme);
      final contextPaneColor = AppSurfaces.sidebar(scheme);
      return Scaffold(
        key: _scaffoldKey,
        // 右侧栏由 EdgeSwipeDetector 的 16% 起手带统一唤出；关掉 Flutter 自带的
        // 20px 边缘拖动，避免它抢走手势后因位移不足而把抽屉又收回去。
        endDrawerEnableOpenDragGesture: false,
        endDrawer: showPanel
            ? null
            : _buildContextSidebar(context, store, width),
        body: LayoutBuilder(
          builder: (context, constraints) {
            final bodyWidth = constraints.maxWidth;
            // 两栏宽度都是"记住的值 + 当前窗口能容纳多少"的现算结果：
            //   · 下限 = 拖动出现之前的固定宽度（240 / 260）；
            //   · 上限 = 480，并且两栏加起来要给中栏留下 kAiCenterMinWidth。
            // 先取右栏、再算左栏上限、最后回夹右栏 —— 后拖的那一栏让位给中栏，
            // 否则窗口一窄中栏就会被压成一条缝。
            final rightBase = _contextPaneWidth
                .clamp(kAiContextPaneWidth, kAiSidePaneMaxWidth)
                .toDouble();
            final leftMax = math.max(
              kAiConversationPaneWidth,
              math.min(
                kAiSidePaneMaxWidth,
                bodyWidth - (showPanel ? rightBase : 0) - kAiCenterMinWidth,
              ),
            );
            final leftWidth = _conversationPaneWidth
                .clamp(kAiConversationPaneWidth, leftMax)
                .toDouble();
            final rightMax = math.max(
              kAiContextPaneWidth,
              math.min(
                kAiSidePaneMaxWidth,
                bodyWidth - leftWidth - kAiCenterMinWidth,
              ),
            );
            final rightWidth = rightBase
                .clamp(kAiContextPaneWidth, rightMax)
                .toDouble();
            return Row(
              // 两栏与拖动条都铺满整列高度，底色才不会只盖住内容那一截。
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  key: const Key('ai-conversation-pane'),
                  width: leftWidth,
                  // 用 `Material` 而不是 `ColoredBox`：会话行是 `ListTile`，
                  // 它的选中底色与水波纹要画在最近的 Material 上；中间插一层
                  // ColoredBox 会把那些效果盖掉（框架会直接断言）。
                  child: Material(
                    color: conversationPaneColor,
                    child: conversationList,
                  ),
                ),
                _PaneResizeHandle(
                  key: const Key('ai-conversation-resize'),
                  background: conversationPaneColor,
                  semanticLabel: '拖动调整会话列表宽度',
                  onDragStart: () {
                    // 从"当前实际显示宽度"开始累加：窗口变窄时显示宽度会被夹小，
                    // 直接拿记住的值累加会出现一段拖不动的死区。
                    setState(() => _conversationPaneWidth = leftWidth);
                  },
                  onDelta: (dx) {
                    setState(() {
                      _conversationPaneWidth = (_conversationPaneWidth + dx)
                          .clamp(kAiConversationPaneWidth, leftMax)
                          .toDouble();
                    });
                  },
                  onDragEnd: _savePaneWidths,
                ),
                Expanded(
                  child: EdgeSwipeDetector(
                    onSwipeFromRight: showPanel ? null : _openContextSidebar,
                    child: ContextMenuScope(child: thread),
                  ),
                ),
                if (showPanel) ...[
                  _PaneResizeHandle(
                    key: const Key('ai-context-resize'),
                    background: contextPaneColor,
                    semanticLabel: '拖动调整工作台信息宽度',
                    onDragStart: () {
                      setState(() => _contextPaneWidth = rightWidth);
                    },
                    onDelta: (dx) {
                      // 拖动条在右栏左侧：往左拖（dx 为负）= 右栏变宽。
                      setState(() {
                        _contextPaneWidth = (_contextPaneWidth - dx)
                            .clamp(kAiContextPaneWidth, rightMax)
                            .toDouble();
                      });
                    },
                    onDragEnd: _savePaneWidths,
                  ),
                  SizedBox(
                    key: const Key('ai-context-pane'),
                    width: rightWidth,
                    child: Material(
                      color: contextPaneColor,
                      child: _ContextSidebar(store: store),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      );
    }

    return Scaffold(
      key: _scaffoldKey,
      endDrawerEnableOpenDragGesture: false,
      drawer: Drawer(
        key: const Key('ai-conversation-drawer'),
        width: aiHistoryDrawerWidth(MediaQuery.sizeOf(context).width),
        child: SafeArea(child: conversationList),
      ),
      endDrawer: _buildContextSidebar(context, store, width),
      body: EdgeSwipeDetector(
        onSwipeFromLeft: _openConversationDrawer,
        onSwipeFromRight: _openContextSidebar,
        child: ContextMenuScope(child: thread),
      ),
    );
  }

  /// 拖动结束后把两栏宽度落盘（拖动过程中不写偏好，避免每帧一次磁盘写）。
  void _savePaneWidths() {
    final settings = context.read<SettingsStore>();
    settings.setAiConversationPaneWidth(_conversationPaneWidth);
    settings.setAiContextPaneWidth(_contextPaneWidth);
  }

  /// 从屏幕左缘横滑时打开会话抽屉（手机布局才有抽屉）。
  void _openConversationDrawer() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold == null || scaffold.isDrawerOpen) return;
    scaffold.openDrawer();
  }

  /// 从右侧滑出「工作台信息」抽屉（第三栏铺不开时）。
  ///
  /// 与左侧会话抽屉对称，也从标题栏入口与屏幕右缘手势进入。
  void _openContextSidebar() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold == null || scaffold.isEndDrawerOpen) return;
    scaffold.openEndDrawer();
  }

  /// 第三栏铺不开时的右侧栏抽屉。
  ///
  /// 宽度沿用拖动记住的右栏宽度，并给左侧遮罩留出可点击的关闭区。
  /// 关闭时 Flutter 不构建抽屉正文，面板不会在后台继续轮询。
  Widget _buildContextSidebar(
    BuildContext context,
    AiWorkspaceStore store,
    double windowWidth,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Drawer(
      key: const Key('ai-context-drawer'),
      width: aiContextDrawerWidth(windowWidth, _contextPaneWidth),
      backgroundColor: AppSurfaces.sidebar(scheme),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: _ContextSidebar(
          key: const Key('ai-context-pane'),
          store: store,
          onClose: () => _scaffoldKey.currentState?.closeEndDrawer(),
        ),
      ),
    );
  }

  /// 重命名一条会话（侧栏那行的「重命名」菜单递过来的动作）。
  Future<void> _rename(BuildContext context, AiConversation c) async {
    // 页面自己的 State 不再 `watch` store（见 build 的注释）：
    // 这里按需取，改完由 store 通知侧栏自己重建。
    final store = context.read<AiWorkspaceStore>();
    final controller = TextEditingController(text: c.title);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名会话'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result != null && result.trim().isNotEmpty) {
      if (store.conversation?.id == c.id) {
        await store.renameConversation(result.trim());
      } else {
        await store.openConversation(c.id);
        await store.renameConversation(result.trim());
      }
    }
  }
}

/// 工作台信息：固定标题 + 右侧栏卡片正文。
///
/// 宽屏常驻第三栏与窄屏右侧栏抽屉共用这一份，卡片、轮询与卡片拖拽行为同源。
/// 抽屉里的标题行带关闭按钮，常驻时只显示标题。
class _ContextSidebar extends StatelessWidget {
  final AiWorkspaceStore store;
  final VoidCallback? onClose;

  const _ContextSidebar({super.key, required this.store, this.onClose});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, 8, onClose == null ? 20 : 8, 0),
          child: SizedBox(
            height: 48,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '工作台信息',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                if (onClose != null)
                  IconButton(
                    key: const Key('ai-context-sidebar-close'),
                    tooltip: '关闭工作台信息',
                    onPressed: onClose,
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
          ),
        ),
        Expanded(child: _ContextPanel(store: store)),
      ],
    );
  }
}

/// 两栏之间的拖动条（宽屏才有）。
///
/// 平时与相邻栏同色、不画分隔线；鼠标移上去才出现一条主色短棒，拖动时保持显示。
/// 这样"可以拖"有一处可见的提示，同时又没有用户不喜欢的常驻竖线。
///
/// 命中区域就是 [kAiResizeHandleWidth] 宽的一整列，横向拖动交给它；
/// 左右方向由调用方决定（左栏往右拖变宽，右栏往左拖变宽）。
class _PaneResizeHandle extends StatefulWidget {
  const _PaneResizeHandle({
    super.key,
    required this.background,
    required this.semanticLabel,
    required this.onDragStart,
    required this.onDelta,
    required this.onDragEnd,
  });

  /// 与相邻栏相同的底色：拖动条看起来是那一栏的边缘，而不是另一块区域。
  final Color background;

  /// 读屏软件念出来的名字（例如"拖动调整会话列表宽度"）。
  final String semanticLabel;

  /// 按下并开始拖动：调用方用它把"当前显示宽度"写回状态。
  final VoidCallback onDragStart;

  /// 本次水平位移（向右为正），由调用方换算成宽度并夹在上下限内。
  final ValueChanged<double> onDelta;

  /// 松手 / 取消：调用方落盘。
  final VoidCallback onDragEnd;

  @override
  State<_PaneResizeHandle> createState() => _PaneResizeHandleState();
}

class _PaneResizeHandleState extends State<_PaneResizeHandle> {
  bool _hovering = false;
  bool _dragging = false;

  void _end() {
    if (_dragging && mounted) setState(() => _dragging = false);
    widget.onDragEnd();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = _hovering || _dragging;
    return Semantics(
      label: widget.semanticLabel,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Listener(
          // 用原始指针事件而不是 `GestureDetector`：拖动条只需要"按住后横向跟手"，
          // 不参与手势竞技场，所以没有 slop —— 按下即可拖动，边界与指针 1:1。
          onPointerDown: (_) {
            setState(() => _dragging = true);
            widget.onDragStart();
          },
          onPointerMove: (event) {
            if (_dragging) widget.onDelta(event.delta.dx);
          },
          onPointerUp: (_) {
            if (_dragging) _end();
          },
          onPointerCancel: (_) {
            if (_dragging) _end();
          },
          child: Container(
            width: kAiResizeHandleWidth,
            color: widget.background,
            alignment: Alignment.center,
            child: AnimatedOpacity(
              opacity: active ? 1 : 0,
              duration: AppMotion.short,
              child: Container(
                width: 2,
                height: 32,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
//  对话主体：AppBar + 消息列表 + 输入区
// ---------------------------------------------------------------------------/// 会话主体整棵树。
///
/// **单独抽出来是为了把 `watch` 关在这棵子树里**：流式回包（约 60 次/秒的增量、
/// 攒到一帧仍有一二十次）与 ComfyUI 进度轮询（1.5 秒一次）都会
/// `notifyListeners()`，以前整页（含左侧 240px 会话列表）跟着重建 ——
/// DevTools 实测一帧 Build 24.7ms（UI Jank），侧栏每个会话行重建 10~12 次
/// （Tooltip / MenuAnchor / ListTile 全在表上）。
/// 侧栏与消息区本来就不相关，不该被对面的刷新拖着重建。
///
/// 回调都从外面传进来（滚动位置、输入框控制器、提交动作），
/// 这样这棵树刷新时上面的页面 State 不必跟着动。
class _Thread extends StatelessWidget {
  const _Thread({
    required this.controller,
    required this.extentCache,
    required this.atBottom,
    required this.input,
    required this.inputFocus,
    required this.onShowStatus,
    required this.onJumpToBottom,
    required this.onSubmitted,
  });

  final ScrollController controller;
  final AiMessageExtentCache extentCache;
  final bool atBottom;
  final TextEditingController input;
  final FocusNode inputFocus;
  final VoidCallback? onShowStatus;
  final VoidCallback onJumpToBottom;
  final Future<void> Function(AiWorkspaceStore store, OutgoingMessage message)
  onSubmitted;

  /// 输入框 `+` 菜单里的「选择现有工作流」：把路径写进输入框，让 AI 照着这一份出图。
  ///
  /// 不直接发送：还需要补充"想生成什么"。路径写入后，AI 的第一动作必然是
  /// `comfy_load_workflow(path=…)`（系统提示第 23 条 + `comfy-workflow-guide`），
  /// 不会自己编一份新的。
  Future<void> _pickWorkflow(BuildContext context) async {
    final store = context.read<AiWorkspaceStore>();
    // 选择器里有「看蓝图」：已绑定画廊产物的那份只读（在 picker 里判）。
    final file = await showWorkflowPicker(
      context,
      loadList: store.listWorkflowFiles,
      readRaw: store.readWorkflowFile,
      diagnose: store.workflowBlueprint,
      save: (raw, name) => store.saveWorkflow(raw: raw, name: name),
    );
    if (file == null || !context.mounted) return;
    final existing = input.text.trimRight();
    final hint = existing.isEmpty ? '' : '\n';
    final insert = '用这份工作流生成 ${file.path}\n';
    final next = '$existing$hint$insert';
    input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AiWorkspaceStore>();
    final questions = store.pendingQuestions;
    return LayoutBuilder(
      builder: (context, constraints) {
        // ★ 输入区**有上限**（治本）：面板 / 已选卡片 / 多行输入加起来若超过
        //   页面剩下的高度，Colum 会直接 `BOTTOM OVERFLOWED`。给它一个上限，
        //   里面的弹层用 `Flexible` 自己收 —— 面板永远不会把输入框和底行顶出去。
        //
        // ⚠ 上限**不能**写成"整页的 85%"（2026-11-16 真机：横屏 + 键盘时
        // `BOTTOM OVERFLOWED BY 43 PIXELS`，底行被压到导航栏后面点不到）：
        //   横屏 / 键盘弹起时整页只剩两三百逻辑像素，15% 留不出顶栏那 56 +
        //   状态栏内边距的高度。也不能再 `clamp(180.0, …)`：可用高度比 180 还小时
        //   lower > upper，`clamp` 直接抛 `Invalid argument(s): 180.0`。
        //   所以按"**顶栏 + 手机上那条连接横幅**实际占掉的高度"扣，剩下的才给输入区。
        final view = View.of(context);
        final keyboardOpen = view.viewInsets.bottom > 0;
        // 横屏 + 键盘：整页只剩一百多像素，连顶栏都放不下。这时**收起顶栏与横幅**，
        // 把整页让给输入区（与聊天软件横屏打字时的做法一致）—— 否则输入区只剩
        // 十几像素，底行（附件 / 权限 / 模型 / 发送）被裁掉一半
        //（2026-11-16 真机："弹出键盘后下方控件区显示不完全"）。
        // 阈值按**逻辑像素**算：手机竖屏弹键盘后还有 500+，不会进这一档。
        final tightTyping = keyboardOpen && constraints.maxHeight < 360;
        final topPadding = MediaQuery.paddingOf(context).top;
        final topChrome = tightTyping
            ? topPadding + 8.0
            : topPadding +
                  kToolbarHeight +
                  (store.desktopUnreachable ? 64.0 : 0.0) +
                  8.0;
        final composerMax = math.max(0.0, constraints.maxHeight - topChrome);
        final body = Column(
          // `stretch` 不能省略（否则聊天主体与两侧边栏之间出现大片空白）。
          //
          // Column 的默认 `crossAxisAlignment` 是 **center**：子项拿到的是**松约束**，
          // 于是消息区（`SingleChildScrollView`）会缩到"最宽那条气泡 + 内边距"的宽度
          // （气泡上限 720 → 752），再**居中**摆在栏里 —— 实测 1600 逻辑像素的窗口下
          // 消息区只有 752 宽、两侧各空 173，滚动条也画在那条 752 的右边缘上，
          // 离边栏老远（theme 里把 `crossAxisMargin` 调成 0 治不了这个：滚动视图本身就没铺满）。
          // 输入区同理：它跟着缩成一条窄条、居中。
          // 铺开之后：消息区 = 栏宽、滚动条贴右侧边栏、输入区也是整栏宽。
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!tightTyping)
              _ConversationAppBar(
                store: store,
                onShowStatus: onShowStatus,
                // 工作流库只在桌面后端有：手机上不给这个入口（给了也只会弹"读不到"）。
                onPickWorkflow: store.isLocal
                    ? null
                    : () => _pickWorkflow(context),
              ),
            // 「有人等你点批准」的全局提示：钉在对话顶部，只有桌面画
            // （手机上审批归桌面）。没有待办时它自己返回空，不占位。
            if (!tightTyping && !store.isLocal)
              _PendingApprovalBanner(store: store),
            // 手机：连续两次拉不到桌面时给一句状态，不拦发送，也不假装同步成功。
            // ⚠ 键盘占满屏幕的紧凑态下不画：它会把仅剩的输入区再挤掉一行。
            if (!tightTyping && store.desktopUnreachable)
              Container(
                width: double.infinity,
                color: Theme.of(context).colorScheme.errorContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(
                  '桌面暂时连不上，消息会先留在本机；恢复后自动重试。',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onErrorContainer,
                  ),
                ),
              ),
            Expanded(
              child: _MessageArea(
                controller: controller,
                extentCache: extentCache,
                atBottom: atBottom,
                onJumpToBottom: onJumpToBottom,
              ),
            ),
            // 输入区**由提问接管**：AI 等待回答时，
            // 该区域整体替换为提问卡（选项 + 自由输入 + 跳过），不在普通输入框
            // 上叠加卡片，以避免输入位置不明确。
            // 答完（或跳过）`pendingQuestion` 变 null，普通输入框自动回来。
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: composerMax),
              // 输入区内部自己在放不下时向上滚（见 `_Composer` 根部那个
              // `SingleChildScrollView`）：拖动落在哪个控件上由那个控件先处理，
              // 输入框里的长文本仍然由输入框自己滚动。
              child: questions.isNotEmpty
                  ? _AskComposer(
                      store: store,
                      questions: questions,
                      onSubmit: (text) =>
                          onSubmitted(store, OutgoingMessage.plain(text)),
                    )
                  : _Composer(
                      store: store,
                      controller: input,
                      focusNode: inputFocus,
                      onSubmit: (message) => onSubmitted(store, message),
                      maxHeight: composerMax,
                      // 顶栏精简后，工作流选择从输入框的 `+` 菜单进（功能不丢）。
                      onPickWorkflow: store.isLocal
                          ? null
                          : () => _pickWorkflow(context),
                    ),
            ),
          ],
        );
        // 紧凑打字态没有 AppBar，自己补状态栏的安全区
        //（不然输入框会画到时间 / 电量那一行底下）。
        return tightTyping ? SafeArea(bottom: false, child: body) : body;
      },
    );
  }
}

/// 对话消息区 + 「回到最新消息」按钮。
///
/// **键盘高度变化不重建这一段**：手机弹出 / 收回虚拟键盘时，`Scaffold` 的
/// body 高度逐帧变化，`_Thread` 里那个算输入区上限的 `LayoutBuilder` 每帧都要
/// 重跑。消息区如果直接跟着重建，一屏几十条气泡的包装 widget（以及每条气泡
/// 里对实时版本的检查）就每帧重建一遍 —— 手机上就是"弹键盘卡一下、
/// 收键盘再卡一下"。
///
/// 这里把消息区缓存在自己的 State 里：
///   * **store 通知**（新消息 / 流式增量 / 工具卡）→ 主动作废缓存，照常重建；
///   * **父级重建但没有 store 通知**（键盘动画、窗口改高）→ 原样交回上一次
///     建好的子树，Flutter 整棵跳过。
///
/// 判据只有三个：消息列表实例、是否贴底、是否仍在生成。前两个变了就要重画；
/// 第三个影响气泡里的转圈，也在缓存键里。
class _MessageArea extends StatefulWidget {
  final ScrollController controller;
  final AiMessageExtentCache extentCache;

  /// 视口是否贴底（决定「回到最新消息」按钮出不出现）。
  final bool atBottom;

  final VoidCallback onJumpToBottom;

  const _MessageArea({
    required this.controller,
    required this.extentCache,
    required this.atBottom,
    required this.onJumpToBottom,
  });

  @override
  State<_MessageArea> createState() => _MessageAreaState();
}

class _MessageAreaState extends State<_MessageArea> {
  late final AiWorkspaceStore _store = context.read<AiWorkspaceStore>();

  Widget? _cached;
  List<AiMessage>? _cachedMessages;
  bool? _cachedAtBottom;
  String? _cachedStreamingId;
  final ExtentCachedListViewController _listController =
      ExtentCachedListViewController();
  final Map<String, GlobalKey> _turnKeys = {};
  int _jumpEpoch = 0;
  static const double _jumpAlignment = 0.05;

  @override
  void initState() {
    super.initState();
    _store.addListener(_invalidate);
  }

  @override
  void dispose() {
    _store.removeListener(_invalidate);
    super.dispose();
  }

  /// store 的任何通知都可能改变气泡内容（正文 / 思考 / 工具卡 / 权限档），
  /// 不能只看消息列表实例。通知进来就作废，下一次 build 重建。
  void _invalidate() {
    if (mounted) setState(() => _cached = null);
  }

  /// 快速导航按「一条用户消息开启一轮」切分；开头若直接是助手消息，
  /// 把最前面的助手段也作为第 1 轮，避免它没有入口。
  List<_AiTurn> _turnsOf(List<AiMessage> messages) {
    if (messages.isEmpty) return const [];
    final starts = <int>[
      for (var i = 0; i < messages.length; i++)
        if (messages[i].isUser) i,
    ];
    if (starts.isEmpty) {
      starts.add(0);
    } else if (starts.first > 0) {
      starts.insert(0, 0);
    }
    final out = <_AiTurn>[];
    for (var t = 0; t < starts.length; t++) {
      final start = starts[t];
      final end = t + 1 < starts.length ? starts[t + 1] : messages.length;
      final prompt = StringBuffer();
      final response = StringBuffer();
      for (var i = start; i < end; i++) {
        final m = messages[i];
        final text = _messageNavigationText(m);
        if (text.isEmpty) continue;
        if (m.isUser) {
          if (prompt.isNotEmpty) prompt.write(' ');
          prompt.write(text);
        } else {
          if (response.isNotEmpty) response.write('\n');
          response.write(text);
        }
      }
      out.add(
        _AiTurn(
          number: t + 1,
          startIndex: start,
          startMessageId: messages[start].id,
          prompt: _oneLineNavigationText(prompt.toString(), 140),
          response: _oneLineNavigationText(response.toString(), 220),
        ),
      );
    }
    return out;
  }

  String _messageNavigationText(AiMessage m) {
    final partText = m.parts
        .where((p) => p.type == 'text' && (p.text ?? '').trim().isNotEmpty)
        .map((p) => p.text!.trim())
        .join('\n');
    final raw = partText.isNotEmpty ? partText : m.text.trim();
    if (raw.isEmpty) return '';
    return m.isUser ? raw : stripStepMarkers(raw).trim();
  }

  static String _oneLineNavigationText(String raw, int maxRunes) {
    final flat = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.isEmpty) return '';
    final runes = flat.runes.toList(growable: false);
    if (runes.length <= maxRunes) return flat;
    return '${String.fromCharCodes(runes.take(maxRunes))}…';
  }

  /// 跳到某一轮：未测条目较多时按实测逐帧收敛，目标建出来后对齐。
  ///
  /// 长对话里只靠固定几帧的偏移估算会落在邻轮；旧回复在跳转后补全正文还会
  /// 再次撑高列表。这里一直等到目标稳定在视口上方，不把一次估算当成最终位置。
  Future<void> _jumpToTurn(_AiTurn turn) async {
    final epoch = ++_jumpEpoch;
    if (widget.controller.hasClients) {
      final position = widget.controller.position;
      // 上一次拖动 / 惯性还没结束时，先停住旧滚动并清掉手势方向；
      // 否则刚点导航就会被误判成手动接管而直接退出。
      if (position is ScrollPositionWithSingleContext &&
          position.userScrollDirection != ScrollDirection.idle) {
        widget.controller.jumpTo(position.pixels);
      }
    }
    final maxFrames = math.max(32, _store.messages.length + 8);
    double? lastEstimate;
    double? lastPixels;
    var stalled = 0;

    // 第一步：目标还在懒构建列表的未建区时，跳到当前估算处并等下一帧用新实测
    // 重算。每次位置和估算都不再变化才算停滞，避免无界等待。
    for (var frame = 0; frame < maxFrames; frame++) {
      if (!mounted || epoch != _jumpEpoch || !_canKeepJumping) return;
      final target = _turnKeys[turn.startMessageId]?.currentContext;
      if (target != null && target.mounted) break;
      final estimate = _listController.offsetOfIndex(turn.startIndex);
      final pixels = widget.controller.hasClients
          ? widget.controller.position.pixels
          : null;
      final noChange =
          estimate != null &&
          lastEstimate != null &&
          (estimate - lastEstimate).abs() < 0.5 &&
          pixels != null &&
          lastPixels != null &&
          (pixels - lastPixels).abs() < 0.5;
      if (estimate != null) {
        _listController.jumpToIndex(
          turn.startIndex,
          viewportAlignment: _jumpAlignment,
        );
      }
      await _nextJumpFrame();
      if (!mounted || epoch != _jumpEpoch) return;
      lastEstimate = estimate;
      lastPixels = pixels;
      stalled = noChange && !_hasLoadingBody ? stalled + 1 : 0;
      if (stalled >= 8) break;
    }
    if (!mounted || epoch != _jumpEpoch || !_canKeepJumping) return;

    // 第二步：目标建出来后对齐并盯住它。附近旧回复补全正文会改变上方高度；
    // 高度变稳且目标连续几帧仍在视口上方，才算真正到位。
    var stableFrames = 0;
    for (var frame = 0; frame < maxFrames; frame++) {
      if (!mounted || epoch != _jumpEpoch || !_canKeepJumping) return;
      final target = _turnKeys[turn.startMessageId]?.currentContext;
      if (target == null || !target.mounted) {
        stableFrames = 0;
        final estimate = _listController.offsetOfIndex(turn.startIndex);
        if (estimate == null) return;
        final pixels = widget.controller.hasClients
            ? widget.controller.position.pixels
            : null;
        final noChange =
            lastEstimate != null &&
            (estimate - lastEstimate).abs() < 0.5 &&
            pixels != null &&
            lastPixels != null &&
            (pixels - lastPixels).abs() < 0.5;
        lastEstimate = estimate;
        lastPixels = pixels;
        stalled = noChange && !_hasLoadingBody ? stalled + 1 : 0;
        if (stalled >= 8) return;
        _listController.jumpToIndex(
          turn.startIndex,
          viewportAlignment: _jumpAlignment,
        );
        await _nextJumpFrame();
        continue;
      }
      if (!_turnIsAligned(target)) {
        stableFrames = 0;
        await Scrollable.ensureVisible(
          target,
          alignment: _jumpAlignment,
          duration: AppMotion.medium,
          curve: AppMotion.emphasized,
        );
        if (!mounted || epoch != _jumpEpoch) return;
        await _nextJumpFrame();
        continue;
      }
      if (_hasLoadingBody) {
        stableFrames = 0;
        await _nextJumpFrame();
        continue;
      }
      stableFrames++;
      if (stableFrames >= 3) return;
      await _nextJumpFrame();
    }
  }

  bool get _canKeepJumping {
    if (!widget.controller.hasClients) return false;
    final position = widget.controller.position;
    // 手动拖动 / 滚动接管后不再抢回位置；程序触发的跳转和对齐不会被当成手动滚动。
    return position is! ScrollPositionWithSingleContext ||
        position.userScrollDirection == ScrollDirection.idle;
  }

  bool get _hasLoadingBody =>
      _store.messages.any((m) => _store.isLoadingBody(m.id));

  Future<void> _nextJumpFrame() async {
    WidgetsBinding.instance.scheduleFrame();
    await WidgetsBinding.instance.endOfFrame;
  }

  bool _turnIsAligned(BuildContext target) {
    if (!widget.controller.hasClients) return false;
    final box = target.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return false;
    final position = widget.controller.position;
    final top = viewport.getOffsetToReveal(box, 0).offset - position.pixels;
    return top >= -1.0 && top <= position.viewportDimension * 0.12;
  }

  @override
  Widget build(BuildContext context) {
    final messages = _store.messages;
    final streamingId = _store.streamingMessage?.id;
    final cacheHit =
        _cached != null &&
        identical(messages, _cachedMessages) &&
        widget.atBottom == _cachedAtBottom &&
        streamingId == _cachedStreamingId;
    if (cacheHit) return _cached!;

    _cachedMessages = messages;
    _cachedAtBottom = widget.atBottom;
    _cachedStreamingId = streamingId;
    final turns = _turnsOf(messages);
    final liveTurnIds = {for (final turn in turns) turn.startMessageId};
    _turnKeys.removeWhere((id, _) => !liveTurnIds.contains(id));
    final turnKeys = <int, GlobalKey>{
      for (final turn in turns)
        turn.startIndex: _turnKeys.putIfAbsent(
          turn.startMessageId,
          () => GlobalKey(debugLabel: 'ai-turn-${turn.startMessageId}'),
        ),
    };
    _cached = Stack(
      children: [
        _MessageList(
          store: _store,
          controller: widget.controller,
          extentCache: widget.extentCache,
          listController: _listController,
          turnKeys: turnKeys,
        ),
        if (turns.length >= 2)
          Positioned.fill(
            child: _MessageQuickNavigator(
              key: const Key('ai-quick-nav'),
              turns: turns,
              controller: widget.controller,
              listController: _listController,
              onJump: _jumpToTurn,
            ),
          ),
        // 回到聊天底部：**仅在向上滚动之后**才出现，
        // 贴在对话主体右下角，不挡输入区。
        if (!widget.atBottom)
          Positioned(
            right: 16,
            bottom: 56,
            child: Tooltip(
              message: '回到最新消息',
              child: FloatingActionButton.small(
                heroTag: 'ai-jump-bottom',
                onPressed: widget.onJumpToBottom,
                child: const Icon(Icons.arrow_downward),
              ),
            ),
          ),
      ],
    );
    return _cached!;
  }
}

class _AiTurn {
  final int number;
  final int startIndex;
  final String startMessageId;
  final String prompt;
  final String response;

  const _AiTurn({
    required this.number,
    required this.startIndex,
    required this.startMessageId,
    required this.prompt,
    required this.response,
  });
}

/// 会话主体的快速轮次导航：固定间距的刻度轨道 + 悬停 / 聚焦预览。
///
/// 轨道只占左侧留白里的 28 宽命中区；消息区左右各留 [kAiQuickNavGutter]，
/// 左右对称。少于两轮时不画轨道，但留白保留，避免第二条消息出现时正文宽度跳动。
class _MessageQuickNavigator extends StatefulWidget {
  final List<_AiTurn> turns;
  final ScrollController controller;
  final ExtentCachedListViewController listController;
  final Future<void> Function(_AiTurn turn) onJump;

  const _MessageQuickNavigator({
    super.key,
    required this.turns,
    required this.controller,
    required this.listController,
    required this.onJump,
  });

  @override
  State<_MessageQuickNavigator> createState() => _MessageQuickNavigatorState();
}

class _MessageQuickNavigatorState extends State<_MessageQuickNavigator> {
  final _railScroll = ScrollController();
  int _active = 0;
  int? _preview;
  int? _focused;

  @override
  void initState() {
    super.initState();
    _active = widget.turns.length - 1;
    widget.controller.addListener(_onScroll);
    _railScroll.addListener(_onRailScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncActive());
  }

  @override
  void didUpdateWidget(covariant _MessageQuickNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onScroll);
      widget.controller.addListener(_onScroll);
    }
    if (_active >= widget.turns.length) _active = widget.turns.length - 1;
    if (_preview != null && _preview! >= widget.turns.length) _preview = null;
    if (_focused != null && _focused! >= widget.turns.length) _focused = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncActive());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onScroll);
    _railScroll.removeListener(_onRailScroll);
    _railScroll.dispose();
    super.dispose();
  }

  void _onRailScroll() {
    if (_preview != null || _focused != null) setState(() {});
  }

  void _onScroll() => _syncActive();

  void _syncActive() {
    if (!mounted || !widget.controller.hasClients) return;
    final position = widget.controller.position;
    final turns = widget.turns;
    if (turns.isEmpty) return;
    var next = 0;
    if (position.maxScrollExtent - position.pixels <= 1.5) {
      next = turns.length - 1;
    } else {
      final threshold = position.pixels + position.viewportDimension * 0.22;
      for (var i = 0; i < turns.length; i++) {
        final offset = widget.listController.offsetOfIndex(turns[i].startIndex);
        if (offset == null) continue;
        if (offset > threshold) break;
        next = i;
      }
    }
    if (next != _active) setState(() => _active = next);
  }

  void _hoverMark(int index, bool hovering) {
    if (hovering) {
      if (_preview != index) setState(() => _preview = index);
    } else if (_preview == index) {
      setState(() => _preview = null);
    }
  }

  void _focusMark(int index, bool focused) {
    if (focused) {
      if (_focused != index) setState(() => _focused = index);
    } else if (_focused == index) {
      setState(() => _focused = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final turns = widget.turns;
    if (turns.length < 2) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxRailHeight = math.min(
          kAiQuickNavRailMaxHeight,
          math.max(0.0, constraints.maxHeight - 64),
        );
        if (maxRailHeight < kAiQuickNavPitch * 2 + 12) {
          return const SizedBox.shrink();
        }
        final contentHeight = turns.length * kAiQuickNavPitch + 12;
        final railHeight = math.min(maxRailHeight, contentHeight);
        final scrollable = contentHeight > railHeight + 0.5;
        final railTop = (constraints.maxHeight - railHeight) / 2;
        final previewIndex = _preview ?? _focused;
        final showPreview =
            previewIndex != null &&
            previewIndex >= 0 &&
            previewIndex < turns.length;

        Widget marks = ListView.builder(
          key: const Key('ai-quick-nav-rail'),
          controller: _railScroll,
          primary: false,
          padding: const EdgeInsets.symmetric(vertical: 6),
          physics: scrollable
              ? const ClampingScrollPhysics()
              : const NeverScrollableScrollPhysics(),
          itemExtent: kAiQuickNavPitch,
          itemCount: turns.length,
          itemBuilder: (context, index) {
            final turn = turns[index];
            return _QuickNavMark(
              key: ValueKey('ai-quick-nav-mark-${turn.number}'),
              turn: turn,
              active: index == _active,
              previewed: index == previewIndex,
              onTap: () => unawaited(widget.onJump(turn)),
              onHover: (hovering) => _hoverMark(index, hovering),
              onFocusChange: (focused) => _focusMark(index, focused),
            );
          },
        );
        if (scrollable) {
          final fade = math.min(24.0, railHeight * 0.25);
          marks = ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
              stops: [0, fade / railHeight, 1 - fade / railHeight, 1],
            ).createShader(rect),
            child: marks,
          );
        }

        final previewLeft = kAiQuickNavRailInset + kAiQuickNavRailWidth + 6;
        final previewWidth = math.max(
          120.0,
          math.min(300.0, constraints.maxWidth - previewLeft - 12),
        );
        const previewHeight = 96.0;
        final railOffset = _railScroll.hasClients ? _railScroll.offset : 0.0;
        final markCenterY = showPreview
            ? railTop +
                  6 -
                  railOffset +
                  previewIndex * kAiQuickNavPitch +
                  kAiQuickNavPitch / 2
            : railTop;
        final previewTop = (markCenterY - previewHeight / 2)
            .clamp(
              8.0,
              math.max(8.0, constraints.maxHeight - previewHeight - 8),
            )
            .toDouble();

        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              key: const Key('ai-quick-nav-rail-frame'),
              left: kAiQuickNavRailInset,
              top: railTop,
              width: kAiQuickNavRailWidth,
              height: railHeight,
              child: marks,
            ),
            if (showPreview)
              Positioned(
                left: previewLeft,
                top: previewTop,
                width: previewWidth,
                height: previewHeight,
                child: IgnorePointer(
                  child: _QuickNavPreview(
                    key: const Key('ai-quick-nav-preview'),
                    turn: turns[previewIndex],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _QuickNavMark extends StatelessWidget {
  final _AiTurn turn;
  final bool active;
  final bool previewed;
  final VoidCallback onTap;
  final ValueChanged<bool> onHover;
  final ValueChanged<bool> onFocusChange;

  const _QuickNavMark({
    super.key,
    required this.turn,
    required this.active,
    required this.previewed,
    required this.onTap,
    required this.onHover,
    required this.onFocusChange,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = active
        ? scheme.onSurface
        : previewed
        ? scheme.onSurfaceVariant
        : scheme.outlineVariant;
    final width = active ? 20.0 : (previewed ? 16.0 : 12.0);
    final label = turn.prompt.isEmpty
        ? '跳到第 ${turn.number} 轮'
        : '跳到第 ${turn.number} 轮：${turn.prompt}';
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: AppPressable(
        onTap: onTap,
        onHover: onHover,
        onFocusChange: onFocusChange,
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          height: kAiQuickNavPitch,
          width: double.infinity,
          child: Align(
            alignment: Alignment.centerLeft,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              width: width,
              height: 2,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 悬停 / 键盘聚焦某条刻度时显示的预览卡：用户提问 + 助手回复摘要。
class _QuickNavPreview extends StatelessWidget {
  final _AiTurn turn;

  const _QuickNavPreview({super.key, required this.turn});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final prompt = turn.prompt.isEmpty ? '第 ${turn.number} 轮' : turn.prompt;
    return Material(
      color: AppSurfaces.raised(scheme),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: AppSurfaces.floatingBorder(scheme)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '第 ${turn.number} 轮 · $prompt',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (turn.response.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                turn.response,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.3,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
//  会话列表
// ---------------------------------------------------------------------------

class _ConversationList extends StatefulWidget {
  /// 重命名一条会话（对话框在页面那边，这里只负责把动作递过去）。
  final Future<void> Function(BuildContext context, AiConversation conversation)
  onRename;

  const _ConversationList({required this.onRename});

  @override
  State<_ConversationList> createState() => _ConversationListState();
}

/// 这一栏**仅在"会话列表实际变化"时重建**。
///
/// 为什么不直接 `context.watch`：Provider 的 watch 是"通知一次就重建一次"，
/// 而流式回包（攒到一帧也有十几次/秒）与 ComfyUI 进度轮询（1.5 秒一次）都会
/// `notifyListeners()` —— DevTools 实测那些通知把左侧 240px 里每个 ListTile +
/// 菜单锚点 + Tooltip 全重建了一遍（Rebuild Count 10~12，一帧 Build 24.7ms）。
/// 会话列表跟"消息在长"没有关系，不该跟着刷。
///
/// 这里自己 `addListener`，比较**真正影响这一栏的两样东西**：会话列表本身
/// 与"当前选中哪一条"。都没变就什么都不做。
class _ConversationListState extends State<_ConversationList> {
  late AiWorkspaceStore _store;
  List<AiConversation> _conversations = const [];
  String? _selectedId;

  @override
  void initState() {
    super.initState();
    _store = context.read<AiWorkspaceStore>();
    _snapshot();
    _store.addListener(_onStoreChanged);
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _snapshot() {
    _conversations = _store.conversations;
    _selectedId = _store.conversation?.id;
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final next = _store.conversations;
    final nextSelected = _store.conversation?.id;
    if (identical(next, _conversations) && nextSelected == _selectedId) return;
    setState(_snapshot);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final store = _store;
    sidebarBuilds++;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => store.newConversation(),
                  icon: const Icon(Icons.add_comment_outlined, size: 18),
                  label: const Text('新建对话'),
                ),
              ),
              const SizedBox(width: 6),
              // 手动对齐一次：另一台设备（手机）刚推上来的会话，本页最多等 20 秒；
              // 想立刻看到就点这里（2026-11-15 用户："电脑端也是重启才刷新"）。
              IconButton(
                onPressed: () => unawaited(store.refreshConversations()),
                icon: const Icon(Icons.refresh, size: 20),
                tooltip: '刷新会话列表',
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
        // 按钮与列表之间**不画横线**：这里留白本身就够分开，
        // 一条贯穿整栏的线只会把侧栏切成两块。
        Expanded(
          child: store.conversations.isEmpty
              ? Center(
                  child: Text(
                    '还没有对话',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                )
              // 「选中」与「鼠标按下 / 悬停」必须可区分（次新会话曾显示亮灰底，
              // 比当前会话更接近选中态）。
              // Material 默认的**按下高亮**是 ~38% 白，比选中态的存在感强得多；而且窗口在
              // 收到 mouse-up 之前失去焦点 / 被最小化时，这个按下高亮会**卡在屏幕上不动**。
              // 所以：按下 / 水波纹 / 悬停一律压到很淡，选中态改用明确底色（见下面的 selectedTileColor）。
              : Theme(
                  data: theme.copyWith(
                    highlightColor: theme.colorScheme.primary.withValues(
                      alpha: 0.10,
                    ),
                    splashColor: theme.colorScheme.primary.withValues(
                      alpha: 0.10,
                    ),
                    hoverColor: theme.colorScheme.onSurface.withValues(
                      alpha: 0.06,
                    ),
                  ),
                  child: ListView.builder(
                    // 列表整体保留内边距：此前 ListTile **紧贴**左右边缘，
                    // 选中底色从窗口边缘铺到底，呈现为整条横幅而非单行会话。
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    itemCount: store.conversations.length,
                    itemBuilder: (context, i) {
                      final c = store.conversations[i];
                      final selected = store.conversation?.id == c.id;
                      return ListTile(
                        dense: true,
                        selected: selected,
                        // 有了外边距之后配圆角才像"一行一条"
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        // M3 的 ListTile 选中态**默认只把文字染成主题色、没有底色**，
                        // 于是"鼠标压过的那一行"看着比真选中的还显眼。这里给当前会话一个明确的底色。
                        // M3 的选中角色是 `secondaryContainer`，不是"primary 叠 16%"。
                        selectedTileColor: theme.colorScheme.secondaryContainer,
                        selectedColor: theme.colorScheme.onSecondaryContainer,
                        title: Text(
                          c.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        // 条数 + **最近一次对话时间**：
                        // 光有"N 条消息"看不出哪条是刚聊过的，得切进去才知道。
                        subtitle: Text(
                          '${c.messageCount} 条消息 · ${relativeTime(c.updatedAt)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                        onTap: () {
                          store.openConversation(c.id);
                          if (Scaffold.maybeOf(context)?.isDrawerOpen == true) {
                            Navigator.of(context).pop();
                          }
                        },
                        trailing: AppMenuButton<String>(
                          tooltip: '更多',
                          onSelected: (v) {
                            if (v == 'rename') widget.onRename(context, c);
                            if (v == 'archive') store.archiveConversation(c.id);
                            if (v == 'delete') store.deleteConversation(c.id);
                          },
                          options: const [
                            MenuOption(
                              value: 'rename',
                              icon: Icons.edit_outlined,
                              label: '重命名',
                            ),
                            MenuOption(
                              value: 'archive',
                              icon: Icons.archive_outlined,
                              label: '归档',
                            ),
                            MenuOption(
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
                            icon: const Icon(Icons.more_vert, size: 18),
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}

/// 顶部条：显示**当前对话标题**，可以直接改名，也能看到当前模型与消息数。
///
/// 对话标题在首次提问时由 AI 自动生成，
/// 如需修改可在此处（或会话列表的「重命名」）编辑。
class _ConversationAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  final AiWorkspaceStore store;

  /// 给「工作台信息」面板用的入口（可空）。
  ///
  /// **只在第三栏铺不开时给**（< 1200px）：那个宽度下右侧栏不存在，不补这个按钮
  /// 时 Comfy 状态整块内容在界面上无法访问。
  /// 窄屏此前使用右下角 FAB，而 FAB 会覆盖输入区的发送按钮，
  /// 所以现在无论宽窄都走这一个入口。
  final VoidCallback? onShowStatus;

  /// 「选择现有工作流」入口。
  ///
  /// 放在顶栏而不是输入区底行：320 宽下底行已经排满 4 枚图标 + 发送，
  /// 再塞一枚会溢出；顶栏这里空间稳定，且"选素材"本来就不是发送动作。
  final Future<void> Function()? onPickWorkflow;

  const _ConversationAppBar({
    required this.store,
    this.onShowStatus,
    this.onPickWorkflow,
  });

  @override
  Size get preferredSize => const Size.fromHeight(56);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final conv = store.conversation;
    final title = (conv?.title ?? '').trim();
    final model = store.selectedModel?.displayName ?? store.selectedModel?.id;
    final showTitle = title.isNotEmpty && title != '新对话';

    // 条数：优先取**会话列表里那一条**（它是真源，会随着新消息更新）；
    // `conv`（正在显示的那条）只是兜底 —— 两者平时一致，但并发之后
    // "列表里那条"与"屏幕上这条"可能不是同一个对象，读错了标题栏就停在旧数字上。
    final countOf =
        store.conversations
            .where((c) => c.id == conv?.id)
            .map((c) => c.messageCount)
            .firstOrNull ??
        conv?.messageCount;
    return AppBar(
      toolbarHeight: 56,
      // 窄屏时左上角是抽屉入口（会话列表）
      automaticallyImplyLeading: MediaQuery.sizeOf(context).width < 900,
      titleSpacing: 8,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            showTitle ? title : '新对话',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium,
          ),
          Text(
            [?model, if (countOf != null) '$countOf 条消息'].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ),
      // **一个主操作 + 一个 overflow**（AppBar 按钮数量过多）。
      //
      // 以前这里平铺 5 枚图标（工作流 / ComfyUI 状态 / 训练台 / 重命名 / 新建），
      // 窄屏挤、宽屏也在抢标题宽度。M3 的做法是主操作留在外面、其余收进菜单：
      //   · 「新建对话」是这一页唯一的主动作 → `IconButton.filledTonal`；
      //   · 工作流 / 状态 / 重命名 / 训练台 → 「更多」菜单。
      //
      // ⚠ 「选择现有工作流（可看蓝图）」**从顶栏移除**；
      //   工作流选择改从输入框的 `+` 菜单进入。
      actions: [
        AppMenuButton<String>(
          tooltip: '更多操作',
          onSelected: (v) {
            if (v == 'rename') _renameCurrent(context);
            if (v == 'context') onShowStatus?.call();
            if (v == 'workflow') onPickWorkflow?.call();
          },
          options: [
            if (conv != null)
              const MenuOption(
                value: 'rename',
                icon: Icons.edit_outlined,
                label: '重命名本对话',
              ),
            if (onShowStatus != null)
              const MenuOption(
                value: 'context',
                icon: Icons.info_outline,
                label: '工作台信息',
              ),
            if (onPickWorkflow != null)
              const MenuOption(
                value: 'workflow',
                icon: Icons.account_tree_outlined,
                label: '选择现有工作流…',
              ),
          ],
          // 不再给按钮单独的 tooltip：`AppMenuButton` 已经用 `tooltip` 包了一层，
          // 两处都给会让 `find.byTooltip('更多操作')` 命中两个节点。
          button: (context, controller, isOpen) => IconButton(
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
            icon: const Icon(Icons.more_vert),
          ),
        ),
        const SizedBox(width: 4),
        IconButton.filledTonal(
          tooltip: '新建对话',
          onPressed: () => store.newConversation(),
          icon: const Icon(Icons.add_comment_outlined, size: 20),
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  Future<void> _renameCurrent(BuildContext context) async {
    final conv = store.conversation;
    if (conv == null) return;
    final controller = TextEditingController(text: conv.title);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名会话'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result != null && result.trim().isNotEmpty) {
      await store.renameConversation(result.trim());
    }
  }
}

// ---------------------------------------------------------------------------
//  消息区
// ---------------------------------------------------------------------------

/// 消息区（**懒构建 + 外部高度缓存**）。
///
/// 上一版为了让滚动条不跳换成了 `SingleChildScrollView + Column`，内容高就是真高，
/// 但 800 条气泡时同一趟滚动 990ms，也违反"长列表必须懒构建"。现在的拆法：
///
///   ① 仍然用 `ListView.custom` 懒构建（只建视口附近那几条）；
///   ② 每个气泡外面套一层测量代理，把实测外部高度按
///      `消息 id + 内容签名 + 布局键（宽度/文字缩放/排版/渲染版本）` 存进
///      [`AiMessageExtentCache`]（见 `lib/widgets/extent_cached_list_view.dart`）；
///   ③ 列表总长以已建范围的真实末尾为锚点，尾部按缓存求和、未测才用已知均值，
///      不再用"当前已建子项平均高度"估算；
///   ④ 已建子项高度变化且完全在视口上方时，帧后把偏移补上差值，保持阅读锚点；
///      用户拖动 / 惯性 / 程序动画期间不插脚。
///
/// 高度缓存是纯布局估算：按设备落盘到应用支持目录的 `ai-message-extents.json`，
/// 不写会话库、不进跨设备同步。首次进入某个布局条件时未测部分仍会随实测收敛；
/// 缓存命中后长会话拖动总长不再变化。判据见 `test/ai_chat_perf_test.dart`与
/// `test/extent_cached_list_view_test.dart`。
class _MessageList extends StatelessWidget {
  final AiWorkspaceStore store;
  final ScrollController controller;
  final AiMessageExtentCache extentCache;
  final ExtentCachedListViewController? listController;
  final Map<int, GlobalKey> turnKeys;

  const _MessageList({
    required this.store,
    required this.controller,
    required this.extentCache,
    this.listController,
    this.turnKeys = const {},
  });

  /// 每一条气泡的外边距。
  ///
  /// 取 24：气泡铺满整栏宽度（不再有 `maxWidth` 上限），左右各留 24 ——
  /// 请求气泡靠右栏、助手气泡靠左栏，中间为可读行宽。
  static const EdgeInsets itemPadding = EdgeInsets.symmetric(
    horizontal: kAiQuickNavGutter,
    vertical: 6,
  );

  @override
  Widget build(BuildContext context) {
    if (store.messages.isEmpty) return _EmptyThread(store: store);
    aiMessageListBuilds++;

    // 最后一条用户消息的位置：它**之后**的助手消息还"有效"，之前的助手消息
    // 已经被用户的新提问顶掉 —— 结尾提问卡要据此自动收起（见 `_AskFollowUpCard`）。
    final messages = store.messages;
    var lastUser = -1;
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].isUser) {
        lastUser = i;
        break;
      }
    }

    // 每条消息在某个布局条件下量出来的高度：按“消息 id + 内容签名 + 布局键”存。
    // 键里带上宽度 / 文字缩放 / 排版与渲染版本，换窗口 / 换字号后自然不复用旧高度。
    final signatures = <String>[
      for (final message in messages) _messageExtentSignature(message),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final layoutKey = _messageLayoutKeyFor(context, constraints.maxWidth);
        return ExtentCachedListView(
          // 聊天气泡列表：界面里还有别的可滚动区域（会话列表、气泡里的清单），
          // 回归用例要能精确点到**这一个**（滚动跟随 / 贴底那几条断言都靠它）。
          key: const Key('ai-message-list'),
          controller: controller,
          listController: listController,
          cache: extentCache,
          layoutKey: layoutKey,
          padding: const EdgeInsets.symmetric(vertical: 6),
          // 只建视口附近这几屏（逻辑像素）：再大就等于回到全量构建。
          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
          // 只建视口附近那几条：`_MessageBubbleSlot` 的缓存是 per-item 的，
          // 回收再建出来会重新走一遍门控（实例没变时仍会重建一次缓存，但不重解析 Markdown）。
          itemCount: messages.length,
          itemIdAt: (i) => messages[i].id,
          itemSignatureAt: (i) => signatures[i],
          itemBuilder: (context, i) {
            final message = messages[i];
            final itemKey = turnKeys[i] ?? ValueKey(message.id);
            return Padding(
              key: itemKey,
              padding: itemPadding,
              // RepaintBoundary / 重建闸门都在 `_MessageBubbleSlot` 里：见它的注释
              // （流式输出时只有**真的变了**的那一条会重建，历史气泡整棵跳过）。
              child: _MessageBubbleSlot(
                store: store,
                message: message,
                superseded: !message.isUser && i < lastUser,
              ),
            );
          },
        );
      },
    );
  }
}

/// 消息高度缓存的布局键：宽度 / 文字缩放 / 当前排版字体 / 语言 / 渲染版本。
///
/// 高度是“在这个宽度、这个字号下”的结果；只要其中一项变了，旧高度就不能再用。
/// [messageExtentLayoutKey] 里再带上 `kMessageExtentRenderVersion`（气泡结构变化
/// 时改那个常量），所以改 padding / 默认折叠状态后不会命中旧高度。
String _messageLayoutKeyFor(BuildContext context, double width) {
  final scaler = MediaQuery.textScalerOf(context);
  final theme = Theme.of(context);
  String styleKey(TextStyle? style) =>
      '${style?.fontFamily ?? ''}:${style?.fontSize ?? ''}:'
      '${style?.height ?? ''}:${style?.fontWeight?.value ?? ''}:'
      '${style?.letterSpacing ?? ''}';
  final typography = [
    styleKey(theme.textTheme.bodyMedium),
    styleKey(theme.textTheme.bodySmall),
    styleKey(theme.textTheme.labelSmall),
    styleKey(theme.textTheme.titleSmall),
  ].join('/');
  final locale = Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? '';
  return messageExtentLayoutKey(
    width: width,
    textScale: scaler.scale(1.0),
    // 非线性缩放时 scale(1) 不够代表 16 号正文；把两个采样点都放进去。
    typography:
        '$typography|s16=${scaler.scale(16.0).toStringAsFixed(3)}|$locale',
  );
}

/// 一条消息的**内容签名**：只求便宜、能区分高度会变的情况，不做完整哈希。
///
/// 缓存命中要求签名一致；正文长度、块数量 / 内容长度、状态、失败信息、思考档位
/// 任一变化就失配。局部展开 / 收起（思考块、工具卡）不在消息数据里，但它们变化时
/// 子项会重建，测量回调会把真实高度写回同一个键。
String _messageExtentSignature(AiMessage message) {
  final out = StringBuffer()
    ..write(message.role)
    ..write('|')
    ..write(message.status)
    ..write('|')
    ..write(message.text.length)
    ..write('|')
    ..write(message.parts.length)
    ..write('|')
    ..write(message.partsTotal ?? -1)
    ..write('|')
    ..write(message.bodyTruncated ? 1 : 0)
    ..write('|')
    ..write(message.failure?.code ?? '')
    ..write('|')
    ..write(message.reasoningEffort ?? '')
    ..write('|');
  for (final part in message.parts) {
    out
      ..write(part.type)
      ..write(':')
      ..write(part.text?.length ?? 0)
      ..write(':')
      ..write(part.truncated ? 1 : 0)
      ..write(':')
      ..write(part.attachmentId ?? '')
      ..write(':')
      ..write(part.toolCallId ?? '')
      ..write(';');
  }
  return out.toString();
}

/// 消息区的滚动控制器：把偏移通知转给贴底判据，**不改偏移**。
///
/// 2026-12-12 路线 A 之后它不再做按锚点的自动补偿；2026-12-15 起总长稳定性交给
/// [`ExtentCachedListView`] 的外部高度缓存（见 `_MessageList`），这里不再承担
/// “补偏移”的职责。
///
/// * **贴底**：新内容进来时跟随到末尾（帧后 `jumpTo`，判据在 `_onScroll` /
///   `_followToEnd`，与展开的思考详情同一套做法）；
/// * **其它任何位置**：视口放哪儿就是哪儿 —— 用户往上拉一段之后，总长重估
///   不会再把他拉回去。阅读锚点只在“已建子项自己变高 / 变矮且位于视口上方”
///   时补偿，见 `ExtentCachedListView._applyCorrections`。
class _StickyScrollController extends ScrollController {
  /// 偏移通知只转发给监听方（贴底判据），**不改偏移**：
  /// `position.pixels` 在回调里读到的必须是"用户滚到的那个值"。
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _StickyScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    onStabilize: _stabilize,
    onLock: () {},
    onUnlock: () {},
  );

  /// position 侧说"总长变了"：路线 A 之后**什么都不做**，不碰用户位置。
  void _stabilize() {}
}

/// [_StickyScrollController] 用的 position：把"总长变了"这件事也交给控制器。
///
/// `ScrollPosition` 在**每次布局后**都会走一遍 `applyContentDimensions`，
/// 懒构建的列表正是靠这一次重估总长。控制器侧拿不到这个时机，所以在 position 上截一下。
///
/// ⚠ 这里只在**布局期间**回调（`applyContentDimensions`）。`notifyListeners` 那一路
/// 已经在控制器自己的 `notifyListeners` 里接过了，不重复接 —— 在通知分发里再
/// `jumpTo` 会撞上 `RenderViewport was mutated`。
class _StickyScrollPosition extends ScrollPositionWithSingleContext {
  final void Function() onStabilize;

  /// 偏移变了、但布局还没按新总长重排：这期间"偏移没动"不能当成重估。
  final void Function() onLock;

  /// 布局已经把新总长吸收进来了：可以按锚点修正。
  final void Function() onUnlock;

  _StickyScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    required this.onStabilize,
    required this.onLock,
    required this.onUnlock,
  });

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final applied = super.applyContentDimensions(
      minScrollExtent,
      maxScrollExtent,
    );
    // 布局刚"吸收"了一次总长：解锁并修正（修正本身推迟到帧后，见 `_adjustTo`）。
    onUnlock();
    onStabilize();
    return applied;
  }

  /// 视口尺寸（含上下缓存区）变了：滚过一屏之后，回收旧条目会让估算总长缩一截。
  @override
  bool applyViewportDimension(double viewportDimension) {
    final applied = super.applyViewportDimension(viewportDimension);
    onUnlock();
    onStabilize();
    return applied;
  }

  @override
  void notifyListeners() {
    // 布局还没吸收这次总长变化：锁住，等 `applyContentDimensions` 之后再修正。
    onLock();
    super.notifyListeners();
  }

  /// 这一段现在只用来**记账**：路线 A 之后控制器不再改偏移（见
  /// [_StickyScrollController]），总长变了既不修正也不锁定。
  bool get idleActivity => activity is IdleScrollActivity;
}

/// 聊天气泡**真正被重建**的次数（回归用例用它证明"没变化的气泡不会跟着重建"）。
///
/// 生产路径上只加一次自增，不参与任何逻辑判断。
@visibleForTesting
int aiChatBubbleBuilds = 0;

/// 消息区整棵树 build 的次数（回归用例用它证明"键盘弹起 / 收回不会重建整段对话"）。
@visibleForTesting
int aiMessageListBuilds = 0;

/// 侧栏整栏 build 的次数（回归用例用它证明"与侧栏无关的通知不会重建侧栏"）。
///
/// 生产路径上只加一次自增，不参与任何逻辑判断。
@visibleForTesting
int sidebarBuilds = 0;

/// 一条气泡的「重建闸门」（避免快速滑动 / 展开流式思考时卡顿）。
///
/// 为什么需要它：列表的 `itemBuilder` 每次刷新都会重跑，如果直接建 `_MessageBubble`，
/// 一屏里的**每一条历史气泡**都会跟着重新解析 Markdown、重新排版 —— 逐字回包时
/// 一秒几十次，长对话越聊越卡，滑块也跟着抖。
///
/// 可行的前提是 Store 那边的两件事：
///  1. `_replaceMessage()` 只替换**变化的那一条** `AiMessage` 实例，其余原样复用；
///  2. 实时状态（思考增量 / 工具卡）按消息记版本号（`store.liveRevisionOf`）。
///
/// 所以"实例没变 + 发送状态没变 + 这条的实时版本没变"就等于"这条没有变化"，
/// 把上一次建好的子树原样交回去 —— Flutter 见到 identical 的 widget 会整棵跳过
/// （`Element.updateChild` 里的 `child.widget == newWidget` 快速路径）。
/// 主题 / 语言这类 InheritedWidget 依赖**不受影响**：它们走依赖通知，各自标脏。
class _MessageBubbleSlot extends StatefulWidget {
  final AiWorkspaceStore store;
  final AiMessage message;

  /// 这条助手消息是否已被**后来的用户消息**顶掉（见 `_MessageList.build`）。
  ///
  /// 只影响结尾提问卡的默认折叠状态；但它必须进重建闸门 —— 用户发出新提问时
  /// 消息实例本身没变，只看实例会一直用缓存，卡片就不会自动收起。
  final bool superseded;

  const _MessageBubbleSlot({
    required this.store,
    required this.message,
    this.superseded = false,
  });

  @override
  State<_MessageBubbleSlot> createState() => _MessageBubbleSlotState();
}

class _MessageBubbleSlotState extends State<_MessageBubbleSlot> {
  Widget? _cached;
  AiMessage? _cachedMessage;
  bool? _cachedSending;
  int? _cachedLive;
  String? _cachedStreamingId;
  String? _cachedPermission;
  bool? _cachedSuperseded;
  String? _cachedFailure;

  /// 「展开全文」那一行的状态：取不回的原因 / 正在取 / 已经展开。
  ///
  /// 三者都不改 `AiMessage` 实例、也不是实时版本号，漏进门控就会**点了没反应**：
  /// 正文换进来了（实例变了，这一项本来就对），但"要点的那一行"自己不重画 —
  /// 失败时既不显示原因、重试按钮也点不出来（2026-11-29 调试时撞到）。
  String? _cachedBodyState;

  /// 这条气泡正在看的滚动位置：正文补全要看它有没有真的进视口。
  ScrollPosition? _scrollPosition;

  /// 一次滚动里只排一个"帧后再看"的回调，别每个滚动像素都排。
  bool _bodyVisibilityCheckScheduled = false;

  @override
  void initState() {
    super.initState();
    _scheduleBodyVisibilityCheck();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachScrollListener();
  }

  @override
  void didUpdateWidget(covariant _MessageBubbleSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.message.bodyTruncated) {
      _detachScrollListener();
    } else {
      _attachScrollListener();
      _scheduleBodyVisibilityCheck();
    }
  }

  @override
  void dispose() {
    _scrollPosition?.removeListener(_onScrollForBody);
    _scrollPosition = null;
    super.dispose();
  }

  /// 挂上滚动监听：懒列表里这条气泡可能早就建好了（在缓存区里）、
  /// 等用户往上翻才真正进入视口 —— 那时不会有新的 build，只能靠滚动通知。
  void _attachScrollListener() {
    if (!mounted || !widget.message.bodyTruncated) return;
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _scrollPosition)) return;
    _scrollPosition?.removeListener(_onScrollForBody);
    _scrollPosition = position;
    _scrollPosition?.addListener(_onScrollForBody);
  }

  void _detachScrollListener() {
    _scrollPosition?.removeListener(_onScrollForBody);
    _scrollPosition = null;
  }

  void _onScrollForBody() => _scheduleBodyVisibilityCheck();

  void _scheduleBodyVisibilityCheck() {
    if (_bodyVisibilityCheckScheduled || !mounted) return;
    if (!widget.message.bodyTruncated) return;
    _bodyVisibilityCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bodyVisibilityCheckScheduled = false;
      if (!mounted) return;
      _autoLoadBodyIfVisible();
    });
  }

  /// 这条气泡**真的进入视口**时自动补全正文。
  ///
  /// 打开会话时后端只把最后几条消息给全，更早的只给"位置占位"；以前要用户自己点
  /// 「展开全文」，于是往上翻历史时看到的是被折叠过的内容（2026-12-15 用户报：
  /// "划到早期对话记录发现被强行折叠"）。上翻本来就是为了看那一条，不应该再要求
  /// 一次点击。列表是懒构建的，只有真的翻到的这几条才会建出来；还在缓存区里的
  /// 不算"正在看"，靠 [_onScrollForBody] 等它进视口再取，所以也不会回到
  /// "打开会话就把全文全取一遍"。
  ///
  /// 放在帧后做：`loadFullBody` 会立刻 `notifyListeners`，在 build / layout 期间
  /// 通知上层重建会撞上框架的断言；取不回时由 `_TruncatedBodyRow` 显示原因与重试，
  /// 这里不重复自动重试，免得后端不配合时每帧都发一次请求。
  void _autoLoadBodyIfVisible() {
    final message = widget.message;
    final store = widget.store;
    if (!message.bodyTruncated ||
        store.bodyLoaded(message.id) ||
        store.isLoadingBody(message.id) ||
        store.bodyErrorOf(message.id) != null) {
      // 已经取全 / 正在取 / 取回失败（等用户点重试）：不用再听滚动了。
      _detachScrollListener();
      return;
    }
    if (!_bodyIsInViewport()) return;
    unawaited(store.loadFullBody(message.id));
  }

  /// 这一条气泡的矩形有没有和消息区的视口相交（差一像素也算，和"贴底"同一条口径）。
  bool _bodyIsInViewport() {
    final box = context.findRenderObject();
    final position = _scrollPosition;
    if (box is! RenderBox || !box.hasSize || !box.attached) return false;
    if (position == null ||
        !position.hasPixels ||
        !position.hasViewportDimension) {
      return false;
    }
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return false;
    final top = viewport.getOffsetToReveal(box, 0).offset;
    final bottom = top + box.size.height;
    final visibleTop = position.pixels;
    final visibleBottom = visibleTop + position.viewportDimension;
    return top < visibleBottom && bottom > visibleTop;
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final live = store.liveRevisionOf(widget.message.id);
    // 「是不是正在生成的那一条」也要进闸门：不然"这一轮换了哪条消息在流"
    // 时，旧气泡上的转圈动画会留在原地（父级重建了、缓存却没失效）。
    final streamingId = store.streamingMessage?.id;
    final generating =
        !widget.message.isUser &&
        streamingId != null &&
        streamingId == widget.message.id;
    // 权限档同样纳入闸门：**生成过程中切换档位**需立即反映到气泡中，
    // 它不在 `message` 实例里、也不是 `liveRevision`，漏掉就会"切了但字没变"。
    final permission = generating ? store.permissionMode : '';
    // 失败原因（内存里刚收到的那份 / 库里挂上来的）也要进闸门：它不改变消息实例，
    // 只看实例会让"事件到了但气泡没更新"。
    final failure = widget.message.isUser
        ? null
        : store.replyFailureOf(widget.message);
    final failureKey = failure?.display ?? '';
    final bodyState = widget.message.isUser
        ? ''
        : '${store.bodyErrorOf(widget.message.id) ?? ''}'
              '|${store.isLoadingBody(widget.message.id)}'
              '|${store.bodyLoaded(widget.message.id)}';
    final unchanged =
        _cached != null &&
        identical(_cachedMessage, widget.message) &&
        _cachedSending == store.sending &&
        _cachedLive == live &&
        _cachedStreamingId == streamingId &&
        _cachedPermission == permission &&
        _cachedSuperseded == widget.superseded &&
        _cachedFailure == failureKey &&
        _cachedBodyState == bodyState;
    if (unchanged) return _cached!;

    final message = widget.message;
    _cachedMessage = message;
    _cachedSending = store.sending;
    _cachedLive = live;
    _cachedStreamingId = streamingId;
    _cachedPermission = permission;
    _cachedSuperseded = widget.superseded;
    _cachedFailure = failureKey;
    _cachedBodyState = bodyState;
    aiChatBubbleBuilds++;
    _cached = RepaintBoundary(
      child: _MessageBubble(
        message: message,
        store: store,
        sending: store.sending,
        // 结尾提问卡：被后来的用户消息顶掉时默认收起
        superseded: widget.superseded,
        // 「AI 正在生成」的转圈动画只绘制在**正在流式生成的那一条**上
        generating: generating,
        // 本轮权限档：**实时**读取 store，显示在正在生成的气泡中。
        // 只在流式期间给值 —— 历史气泡上挂"现在的档位"是错的（后端没按轮存过权限档）。
        permissionLabel: generating ? store.permissionLabel : '',
        // 这一轮失败的原因（与「重试」同一行画在气泡里）
        failure: failure,
        // 该回复使用的模型
        modelLabel: message.isUser ? '' : store.modelLabelOf(message.modelId),
        onRetry: store.retry,
        // 工具卡 / 思考都只属于助手消息
        toolCalls: message.isUser ? const [] : store.toolCallsFor(message),
        // 思考 / 正文按**流顺序**还原为段（按到达顺序显示）
        segments: message.isUser ? const [] : store.segmentsFor(message),
        // 这条回复真正产出的产物（回复末尾的「画廊入口卡」）
        producedMediaIds: message.isUser
            ? const []
            : store.producedMediaIds(message),
        // 其中被 AI 声明为成人内容的：产物卡仅对这些打码
        producedNsfwMediaIds: message.isUser
            ? const []
            : store.producedNsfwMediaIds(message),
        // 产出这些图的工作流也属于"生成的产物"
        producedPromptIds: message.isUser
            ? const []
            : store.producedPromptIds(message),
        toolCategoryOf: store.toolCategoryOf,
        onApprove: store.approveToolCall,
        onDeny: store.denyToolCall,
        // 提问：回答后同一 Run 继续执行，不新建消息
        onAnswerQuestion:
            (questionId, {int? optionIndex, String? text}) async =>
                (await store.answerQuestion(
                  questionId,
                  optionIndex: optionIndex,
                  text: text,
                )).ok,
        onSkipQuestion: (questionId) async =>
            (await store.skipQuestion(questionId)).ok,
        // 卡片中"自己输入答案"→ 焦点交给底部被接管的答案框
        onFocusAskAnswer: () => store.pendingQuestionFocus.requestFocus(),
        // 提问卡里的裁图是后端给的相对路径（`/api/ai/attachments/{id}/file`）
        apiBase: store.baseUrl,
        // 消息中的附件块：按 id 获取缩略图 / 视频预览帧（M3）
        thumbUrlOf: store.thumbUrlFor,
        fileUrlOf: store.fileUrlFor,
        // 画廊产物（媒体 id）走画廊接口，别再喂给附件接口
        mediaThumbUrlOf: store.mediaThumbUrlFor,
        mediaPosterUrlOf: store.mediaPosterUrlFor,
      ),
    );
    return _cached!;
  }
}

/// 一条消息气泡。
///
/// 拆成独立组件（而不是塞在 `_MessageList` 的 itemBuilder 里）是为了让
/// Markdown 渲染只在**这一条**变化时重建：长回复逐字流式刷新时，
/// 早就不变的历史气泡不会被重新解析。
class _MessageBubble extends StatelessWidget {
  final AiMessage message;

  /// 会话状态：结尾提问卡要在这里记录作答并发出下一条消息。
  final AiWorkspaceStore store;
  final bool sending;

  /// 表示**正在流式生成**的那一条：
  /// 「AI 正在生成」只在它的底部画一个转圈动画。
  final bool generating;

  /// 生成期间显示的本轮权限档。
  ///
  /// 该值取**当前时刻**的档位（实时读取 `store.permissionMode`），因此生成过程中
  /// 切换档位时，气泡中的文字会立即更新。
  /// 非流式期间为空：后端未按轮保存权限档，在历史气泡上显示"当前档位"不准确。
  final String permissionLabel;

  /// 该回复**当时**使用的模型名。
  ///
  /// 取的是消息自己记的 `modelId`（后端逐条落库），不是"当前选中的模型"——
  /// 所以往上翻历史时看到的是每轮各自的模型，切换模型那轮一眼就能看出来。
  /// 请求消息不需要该字段（显示的是"谁问的"，不是"谁答的"）。
  final String modelLabel;

  /// 这一轮**为什么失败**（只有失败 / 中断的回复才有）。
  ///
  /// 画在气泡里、与「重试」按钮同一行：原因与被重试的对象在同一处，
  /// 不需要抬头去输入框上方找一条关不掉的横幅（2026-11-18 用户要求）。
  final AiReplyFailure? failure;

  final Future<void> Function(String assistantMessageId) onRetry;

  /// 这条消息的有序工具调用（M4）。
  final List<AiToolCallState> toolCalls;

  /// 这条助手消息是否已经被**后来的用户消息**顶掉（见 `_MessageList.build`）。
  ///
  /// 只用于结尾提问卡的默认折叠：用户已经往下问了，旧提问不该继续摊开占版面。
  final bool superseded;

  /// 这条消息按流顺序排好的段：思考段 + 正文段（`reasoning` / `text`）。
  final List<AiMessageSegment> segments;

  /// 这次回复真正产出的画廊产物 id（`comfy_submit` 的 mediaIds）。
  final List<int> producedMediaIds;

  /// 其中被 AI 声明为成人内容的那些（`comfy_submit` 的 `nsfwMediaIds`）。
  final List<int> producedNsfwMediaIds;

  /// 这次回复入库的提示词 id（`comfy_submit` 的 capturedPromptId）。
  ///
  /// "生成的产物"包括生成的工作流 —— 借助该字段，回复末尾的卡片
  /// 可以直接打开本次实际运行的工作流（也可拖回 ComfyUI 复现）。
  final List<int> producedPromptIds;

  final String Function(String toolName) toolCategoryOf;
  final Future<void> Function(String callId) onApprove;
  final Future<void> Function(String callId) onDeny;

  /// 回答 / 跳过 AI 的提问。
  final Future<bool> Function(
    String questionId, {
    int? optionIndex,
    String? text,
  })
  onAnswerQuestion;
  final Future<bool> Function(String questionId) onSkipQuestion;

  /// "自己输入答案"：将焦点交给**底部被提问接管的输入区**。
  ///
  /// 气泡里的提问卡刻意**不带输入框**（否则一屏两个框，不知道往哪儿写），
  /// 所以这一行只做一件事：把光标送到下面那个唯一的答案框里。
  final VoidCallback onFocusAskAnswer;

  /// 后端根地址（提问卡里的裁图是相对路径，显示前补它）。
  final String apiBase;

  /// 附件 id → 缩略图 / 预览帧地址（M3）。
  final String? Function(String? attachmentId) thumbUrlOf;
  final String? Function(String? attachmentId) fileUrlOf;

  /// 画廊产物（媒体 id）→ 缩略图 / 视频封面地址。
  ///
  /// 与上面那两条**必须分开**：附件接口的 id 空间和画廊 media id 完全不同。
  final String Function(int mediaId) mediaThumbUrlOf;
  final String Function(int mediaId) mediaPosterUrlOf;

  const _MessageBubble({
    required this.message,
    required this.store,
    required this.sending,
    this.generating = false,
    this.permissionLabel = '',
    this.modelLabel = '',
    this.failure,
    required this.onRetry,
    this.toolCalls = const [],
    this.superseded = false,
    this.segments = const [],
    this.producedMediaIds = const [],
    this.producedNsfwMediaIds = const [],
    this.producedPromptIds = const [],
    required this.toolCategoryOf,
    required this.onApprove,
    required this.onDeny,
    required this.onAnswerQuestion,
    required this.onSkipQuestion,
    required this.onFocusAskAnswer,
    this.apiBase = '',
    required this.thumbUrlOf,
    required this.fileUrlOf,
    required this.mediaThumbUrlOf,
    required this.mediaPosterUrlOf,
  });

  /// 助手正文里的 `![说明](media:<id>)` / `attachment:<id>` / 外链图片走这里。
  ///
  /// 本轮的画廊产物先用与下方入口卡同一份 `nsfwMediaIds`；引用旧产物时
  /// 由 Store 向后端确认是否要打码。外链不携带配对令牌，避免把本机凭据发给任意图床。
  MarkdownImageSource? _resolveMarkdownImage(MdImage image) {
    return resolveAiMarkdownImage(
      image,
      baseUrl: store.baseUrl,
      headers: attachmentPreviewHeaders(),
      mediaThumbUrlOf: mediaThumbUrlOf,
      mediaFileUrlOf: store.mediaFileUrlFor,
      attachmentThumbUrlOf: thumbUrlOf,
      attachmentFileUrlOf: fileUrlOf,
      nsfwMediaIds: producedNsfwMediaIds.toSet(),
      mediaNsfwLookup: store.mediaIsNsfw,
    );
  }

  /// 气泡正文的有序块：思考 / 正文 / 工具卡 / **环节组**，顺序 = `parts` 的顺序（= 消息获取顺序）。
  ///
  /// **严格按照消息到达顺序**排列，不将最终回复放在最终思考之前：
  /// 早先这里是"所有思考与正文段先铺完、工具卡统统一坨挂在最下面"，
  /// 一轮回复里工具卡就跑到最终正文后面去了 —— 那也是重排。
  ///
  /// `parts` 还没到的流式阶段退回 `segments`：实时段里除了思考 / 正文 / 环节，还有
  /// **工具卡到达时的位置**（`type == 'tool_call'`，`text` 是 callId，见
  /// `AiWorkspaceStore._appendLiveToolCall`）。少了后者，流式期间工具卡就只能补在末尾，
  /// "思考 → 工具 → 正文"被画成"思考 → 正文 → 工具"，直到最终答复落库才跳回正确位置
  /// （曾出现顺序错位）。
  ///
  /// **关键步骤（环节）折叠**：`step` 块开一组，把**紧接着**的
  /// 工具卡收进那一组（默认折叠，见 [`_StepGroup`]）。两条纪律：
  ///  ① **只收连续的工具卡** —— 中间夹了正文 / 思考（或下一个环节）就先把这一组交出去
  ///     （宁可同一个环节名多一个组头，也不把正文挪到工具卡后面去：正文与工具卡的先后
  ///     为固定行为，不能修改）；
  ///  ② 同一环节名再次开组时标「续」，让人一眼看出这是同一个环节的第二段操作。
  List<Widget> _orderedBody(BuildContext context, ThemeData theme) {
    final m = message;
    // 手机排队提交的回执（后端 id 形如 `submit-reply-<queueId>`）：
    // 画成**独立的提交结果卡**（成功带产物缩略图、失败带原因原文），
    // 不再按普通 Markdown 正文混在聊天里 —— 否则失败和一句解释长得一样，
    // 已批准但界面显示为"没有反应"（2026-11-08 真机）。
    if (m.id.startsWith('submit-reply-')) {
      return [
        SubmitResultCard(
          message: m,
          mediaThumbUrlOf: mediaThumbUrlOf,
          // 同 `_ProducedMediaCard`：手机上的缩略图要靠这个头才不是破图
          mediaHeaders: attachmentPreviewHeaders(),
          onOpenMedia: (mediaId, mediaIds) {
            if (DetailWindowManager.supported) {
              DetailWindowManager.openMediaDetail(
                context,
                mediaId: mediaId,
                siblingIds: mediaIds,
              );
            } else {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      MediaDetailPage(mediaId: mediaId, siblingIds: mediaIds),
                ),
              );
            }
          },
        ),
      ];
    }
    final streaming = m.status == 'streaming';
    final blocks = <Widget>[];
    final placed = <String>{};
    final steps = _StepCollector(out: blocks, buildCard: _toolCard);

    void addSeg(String type, String text) {
      if (text.isEmpty) return;
      if (type == 'reasoning') {
        // 思考段打断"连续工具卡"这一串：它自己也是内容，必须按流顺序留在原位
        steps.breakRun();
        blocks.add(_ReasoningPanel(text: text, streaming: streaming));
      } else if (type == 'step') {
        steps.open(text);
      } else if (type == 'text' && text.trim().isNotEmpty) {
        steps.breakRun();
        // 环节标记的兜底（手机 harness 是本地跑模型的，后端那条摘取链路不在它前面；
        // 桌面这边后端已经摘过，这里是幂等的 no-op）
        final visible = stripStepMarkers(text);
        if (visible.trim().isEmpty) return;
        // 请求消息是**纯文本**，不走 Markdown（按输入原样显示）。
        if (m.isUser) {
          blocks.add(Text(visible));
        } else {
          blocks.add(
            MarkdownText(
              visible,
              style: theme.textTheme.bodyMedium,
              selectable: false,
              imageResolver: _resolveMarkdownImage,
            ),
          );
        }
      }
    }

    if (m.parts.isNotEmpty) {
      // 相邻同类块合并成一段（免得一个气泡里冒出十几个碎段），但**不跨工具卡合并**
      var type = '';
      var buffer = StringBuffer();
      void flush() {
        if (buffer.isEmpty) {
          type = '';
          return;
        }
        addSeg(type, buffer.toString());
        buffer = StringBuffer();
        type = '';
      }

      // 后端现在对旧的助手回复也**原样全给**正文块（2026-12-15 改，见
      // `conversations::placeholder_part`）；这里仍留着兼容：老后端 / 同步副本里
      // 正文块还可能被截成"开头 + 省略号"（见 `AiMessage.bodyTruncated`）。
      // 因此只要 `bodyTruncated && !bodyLoaded`，就不渲染那些可能残缺的正文块，
      // 整段正文交给下面"用完整 m.text 兜底"那条路 —— 否则同一个气泡里会出现
      // "开头一半 + 下面再来一遍全文"，或者只见工具卡不见终稿。
      //
      // ⚠ 点过「展开全文」之后正文块就是真的了（`store.bodyLoaded`），
      // 这时要按块渲染 —— 否则按流顺序插在正文之间的工具卡 / 思考段会整体错位。
      final skipText = m.bodyTruncated && !store.bodyLoaded(m.id);

      for (final part in m.parts) {
        // 环节块**不参与合并**（哪怕相邻同名）：合并了就把两个环节粘成一个名字
        if (part.type == 'step') {
          flush();
          addSeg('step', part.text ?? '');
          continue;
        }
        if (part.type == 'reasoning' || part.type == 'text') {
          // 思考块在展开之前是占位（没有正文），直接跳过
          if (part.type == 'reasoning' && part.text == null) continue;
          if (part.type == 'text' && skipText) {
            flush();
            continue;
          }
          if (part.type != type) {
            flush();
            type = part.type;
          }
          buffer.write(part.text ?? '');
          continue;
        }
        if (part.type == 'mention') {
          flush();
          final chip = _mentionChip(context, part);
          if (chip != null) blocks.add(chip);
          continue;
        }
        if (part.type != 'tool_call') continue;
        flush();
        final call = toolCalls
            .where((c) => c.callId == part.toolCallId)
            .firstOrNull;
        if (call == null) continue;
        placed.add(call.callId);
        steps.addCall(call);
      }
      flush();
    } else {
      for (final seg in segments) {
        // 实时段里的工具卡位置占位（`text` 是 callId）：插回它到达时的位置，
        // 而不是等所有正文铺完再补在末尾
        if (seg.type == 'tool_call') {
          final call = toolCalls.where((c) => c.callId == seg.text).firstOrNull;
          if (call == null) continue;
          placed.add(call.callId);
          steps.addCall(call);
          continue;
        }
        addSeg(seg.type, seg.text);
      }
    }

    // 还没归位的工具卡（流式过程中 parts 尚未到达 / parts 里没记的）追加在末尾
    for (final call in toolCalls) {
      if (placed.contains(call.callId)) continue;
      steps.addCall(call);
    }
    steps.flush();
    return blocks;
  }

  /// 消息中的 `@` 卡片 / `/技能`：一个小卡片，点开查看**发送那一刻**的快照。
  Widget? _mentionChip(BuildContext context, AiMessagePart part) {
    final payload = part.payload;
    if (payload == null) return null;
    final kind = payload['kind'] as String? ?? '';
    final name = payload['name'] as String? ?? '';
    if (name.isEmpty) return null;
    late final String label;
    late final IconData icon;
    if (kind == 'style_card') {
      label = '画风卡';
      icon = Icons.palette_outlined;
    } else if (kind == 'character_card') {
      label = '角色卡';
      icon = Icons.person_outline;
    } else if (kind == 'regular_preset') {
      label = '常规预设';
      icon = Icons.text_snippet_outlined;
    } else if (kind == 'gallery_media') {
      label = '画廊产物';
      icon = Icons.photo_library_outlined;
    } else if (kind == 'skill') {
      label = '技能';
      icon = Icons.auto_awesome_outlined;
    } else {
      label = '引用';
      icon = Icons.link;
    }
    final snapshot = payload['snapshot'];
    final keyPart =
        kind == 'gallery_media' && snapshot is Map && snapshot['id'] != null
        ? '${snapshot['id']}'
        : name;
    return Align(
      alignment: Alignment.centerLeft,
      child: InputChip(
        key: ValueKey('mention-$kind-$keyPart'),
        avatar: Icon(icon, size: 16),
        label: Text('$label · $name'),
        visualDensity: VisualDensity.compact,
        onPressed: () => _showMentionSnapshot(context, kind, name, payload),
      ),
    );
  }

  /// 快照弹窗：卡看正面 / 负面提示词，技能看这次调用时的正文与版本。
  void _showMentionSnapshot(
    BuildContext context,
    String kind,
    String name,
    Map<String, dynamic> payload,
  ) {
    final snapshot = payload['snapshot'] is Map
        ? Map<String, dynamic>.from(payload['snapshot'] as Map)
        : const <String, dynamic>{};
    if (kind == 'gallery_media') {
      unawaited(
        showGalleryMediaMentionDialog(
          context,
          store: store,
          snapshot: snapshot,
        ),
      );
      return;
    }
    final examples = <_AiMediaExampleData>[
      if (kind != 'skill' && snapshot['examples'] is List)
        for (final item in snapshot['examples'] as List)
          if (item is Map)
            _exampleFromAsk(
              AiAskCardExample.fromJson(Map<String, dynamic>.from(item)),
              apiBase.isNotEmpty ? apiBase : store.baseUrl,
            ),
    ];
    final title = kind == 'skill'
        ? '技能 · $name'
        : kind == 'style_card'
        ? '画风卡 · $name'
        : kind == 'regular_preset'
        ? '常规预设 · $name'
        : '角色卡 · $name';
    Widget section(String label, String? value) {
      if (value == null || value.trim().isEmpty) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            SelectableText(
              value,
              style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),
            ),
          ],
        ),
      );
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (examples.isNotEmpty) ...[
                  _AiMediaExampleWrap(
                    examples: examples,
                    maxWidth: 500,
                    maxHeight: 300,
                    large: true,
                    openPreviewOnTap: true,
                    keyPrefix: 'mention-detail-example-$kind-$name',
                  ),
                  const SizedBox(height: 12),
                ],
                if (kind == 'skill') ...[
                  if ((payload['version'] as String?)?.isNotEmpty ?? false)
                    Text('版本 ${payload['version']}'),
                  const SizedBox(height: 8),
                  section(
                    '调用时的技能正文',
                    payload['body'] as String? ?? '（这条消息发送时没有留下正文快照）',
                  ),
                ] else if (kind == 'regular_preset') ...[
                  section('用法', snapshot['mode'] as String? ?? '（发送时没有记录用法）'),
                  section(
                    'AI 编辑权限',
                    (snapshot['locked'] as bool?) ?? true
                        ? '锁定（只读）'
                        : '已解锁（可以修改）',
                  ),
                  section('正面提示词', snapshot['prompt'] as String?),
                  section('负面提示词', snapshot['negative'] as String?),
                  section(
                    '是否保存工作流',
                    (snapshot['hasWorkflow'] as bool?) ?? false ? '是' : '否',
                  ),
                ] else ...[
                  section('正面提示词', snapshot['prompt'] as String?),
                  section('负面提示词', snapshot['negative'] as String?),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  // 提问渲染为**提问卡而非工具卡**：一个是"等待批准"，
  // 一个是"等待回答"，混在一起会被理解为点击即批准。
  Widget _toolCard(AiToolCallState call) => call.allQuestions.isNotEmpty
      // 结尾提问（`ask_follow_up`）：非阻塞的变种 —— 问题贴在这一轮末尾，
      // 卡片自己就是作答入口；提交后拼一条用户消息、开下一轮。
      ? (call.name == 'ask_follow_up'
            ? _AskFollowUpCard(
                key: ValueKey('ask-follow-up-${message.id}-${call.callId}'),
                questions: call.allQuestions,
                apiBase: apiBase,
                store: store,
                submitText: call.submitText,
                // 这一轮还在生成 / 还在发送时不能提交（要等它结束）
                enabled: !sending,
                // 用户已经往下问了：旧提问默认收成一行
                superseded: superseded,
              )
            : _AskCard(
                key: ValueKey('${message.id}-${call.callId}'),
                // 整张卡（同组的所有题）——多问改造后只给一题会让别的题在界面上消失
                questions: call.allQuestions,
                apiBase: apiBase,
                onAnswer: onAnswerQuestion,
                onSkip: onSkipQuestion,
                // "自己输入答案"一行将焦点交给底部被接管的输入框
                onFocusAnswer: onFocusAskAnswer,
              ))
      : _ToolCallCard(
          key: ValueKey('${message.id}-${call.callId}'),
          call: call,
          category: toolCategoryOf(call.name),
          onApprove: onApprove,
          onDeny: onDeny,
        );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final m = message;
    final align = m.isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    // 请求气泡 = primaryContainer（M3 的"我"侧）；助手气泡 = [AppSurfaces.raised]
    // （实色，不再叠 alpha：叠色在深色下会发灰、在动态取色下还会串色）。
    // 助手气泡是"浮在页面上的一块"，不能直接取 `surfaceContainerHigh`：那一档在
    // 深色里是抬起、在浅色里却是比页面更深的灰，同一条消息两套主题观感相反。
    final scheme = theme.colorScheme;
    final bg = m.isUser ? scheme.primaryContainer : AppSurfaces.raised(scheme);
    final bgBorder = m.isUser ? null : AppSurfaces.raisedBorder(scheme);
    // M3 表达性气泡：大圆角 + 靠近说话人的一角收小（请求消息靠右、助手靠左）。
    final bubbleShape = BorderRadius.only(
      topLeft: const Radius.circular(16),
      topRight: const Radius.circular(16),
      bottomLeft: Radius.circular(m.isUser ? 16 : 4),
      bottomRight: Radius.circular(m.isUser ? 4 : 16),
    );
    // 失败/取消的助手消息可以重试：新建一个 Run，用 retryOfRunId 关联回去（AIH-024）。
    // 判据按**这条会话**在不在跑（别的会话仍在回答不该挡住这里）；「继续」只在
    // 已经留下正文或工具结果时出现 —— 后端会把这些已完成的部分当历史喂回去。
    final hasPartialReply =
        m.text.trim().isNotEmpty ||
        m.parts.any(
          (p) =>
              (p.type == 'text' && (p.text ?? '').trim().isNotEmpty) ||
              p.type == 'tool_call' ||
              p.type == 'tool_result',
        );
    final retryActionLabel = hasPartialReply ? '继续' : '重试';
    final canRetry =
        !m.isUser &&
        (m.status == 'failed' || m.status == 'cancelled') &&
        !store.isConversationBusy(m.conversationId);
    // 待批准的工具调用（M4）：气泡里要能点「批准 / 拒绝」。
    // ⚠ 提问卡也用 `pendingApproval` 这个状态（"等你回答"），但它**不是审批**：
    // 混入后顶部会多出"有 1 个工具调用等待批准"，而找不到批准按钮。
    final pending = toolCalls
        .where((c) => c.needsApproval && c.allQuestions.isEmpty)
        .toList();
    // 正文块只算一次：下面"退回整段正文"的兜底要用它判断"有序块与段是不是都没产出内容"
    final body = _orderedBody(context, theme);

    return Column(
      crossAxisAlignment: align,
      children: [
        Container(
          // 气泡本体（内含底色那一块）在用例里要能精确取到矩形 ——
          // "转圈动画贴在正在生成的那条气泡底部"这条断言就靠它。
          key: ValueKey('ai-bubble-${m.id}'),
          // **助手气泡铺满整行，请求气泡按内容收缩**。
          //
          // 助手这一侧是"内容面板"（正文 / 工具卡 / 产物卡 / 思考过程…），宽度
          // 只能由版面决定：一旦让 `Container` 收缩到内容宽度，流式期间气泡宽度
          // 就会跟着"当前最后一行有多长"一抽一抽地跳 —— 思考过程最明显，它折叠时
          // 显示的是**最后一行**，换行时气泡右边缘随之变化。
          // 请求侧为"消息气泡"：按内容收缩并靠右。
          //
          // 此前依赖外层 `stretch` 撑满（空间利用率低），
          // 但 `stretch` 只作用到"每条消息占满整行"那一层：这一层 Column 的
          // `crossAxisAlignment` 是 start/end，气泡拿到的是**松约束**、又缩回内容
          // 宽度了（这也是 057c47b 那句"气泡由 stretch 撑满整行"没兑现的原因）。
          // 所以 `width: double.infinity` 不能省：它把助手气泡钉在整行宽上。
          width: m.isUser ? null : double.infinity,
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: bubbleShape,
            border: bgBorder == null ? null : Border.all(color: bgBorder),
          ),
          // 整条气泡为一个选择域：
          // 一段回复被解析成很多个块（段落 / 标题 / 列表 / 表格 / 代码块），
          // 每块一个 SelectableText 的话，鼠标拖到当前块末尾就拉不动了。
          // 包一层 SelectionArea、内部一律用 Text，选择就能跨段连续拉下去。
          child: SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 思考 / 正文 / 工具卡**按 parts 的真实顺序**交错渲染
                // （严格按消息到达顺序排列，不重排）。
                // 后端给的 parts 就是权威的有序块；`segments` 是它的降级版本（只有思考与正文段），
                // 流式过程中 parts 还没到，就用它 + 末尾追加还没归位的工具卡。
                ...body,
                // 打开会话时只给最后几条的完整正文（更早的只给"位置占位"，
                // 见 `AiMessage.partsTotal`）。这条气泡一进视口就会自动补全正文
                // （`_MessageBubbleSlotState._autoLoadBody`）；这一行只剩"正在取 /
                // 取不回来时给出原因与重试"的作用，不再要求用户先点一下。
                if (m.bodyTruncated && !store.bodyLoaded(m.id))
                  _TruncatedBodyRow(
                    messageId: m.id,
                    partsTotal: m.partsTotal ?? m.parts.length,
                    store: store,
                    theme: theme,
                  ),
                // 附件块（只出现在请求轮）
                for (final part in m.parts)
                  if (part.type == 'attachment')
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _MessageAttachment(
                        key: ValueKey('msg-att-${part.attachmentId}'),
                        attachmentId: part.attachmentId,
                        name: part.text ?? part.attachmentId ?? '附件',
                        thumbUrl: thumbUrlOf(part.attachmentId),
                        fileUrl: fileUrlOf(part.attachmentId),
                        store: store,
                      ),
                    ),
                // 上面两条路**都没产出内容**时才退回整段正文（老数据 / 只有纯文本），
                // 请求消息为纯文本，不走 Markdown。
                //
                // 另一种必须走这里的情况：这条回复的 `text` 块被截断过（`bodyTruncated`
                // 且还没取回完整块），`_orderedBody` 已把截断的 `text` 块跳过。此时即使
                // 气泡里还有工具卡 / 思考占位（`body` 非空），也必须用 `message.text`
                // 把**完整正文**补回来 —— 以前判据只看 `body.isEmpty`，于是有工具卡的
                // 旧回复在取回前**整段终稿都不见了**；而取回失败的场景更会只剩工具卡。
                // （2026-12-15：用户看到的就是截断成 400 字 + 省略号的那一版。）
                //
                // ⚠️ 判据必须是"正文块为空"，**不能**写成 `segments.isEmpty`：
                // 请求消息的 `segments` 刻意传空（走 parts 路径），该条件对它**始终成立**，
                // 导致正文被渲染两遍 —— 带附件的消息中
                // 同一句话上下各一份、图片正好夹在中间（`_orderedBody` 一份 + 这里一份）。
                if ((body.isEmpty ||
                        (m.bodyTruncated && !store.bodyLoaded(m.id))) &&
                    m.text.isNotEmpty)
                  m.isUser
                      ? Text(m.text)
                      : MarkdownText(
                          m.text,
                          style: theme.textTheme.bodyMedium,
                          selectable: false,
                          imageResolver: _resolveMarkdownImage,
                        ),
                // 「AI 正在生成」：**显示在该气泡自身的底部**，且只有一个转圈动画
                // （不放在页面底部，只显示在正在生成的气泡底部）。
                //
                // 判据是"这条就是正在流的那一条"（`generating`），不是 `status == 'streaming'`：
                // 后者在流中断 / 被打断的历史消息上也可能留着，那会让旧气泡一直转圈。
                // 不再配文字 —— 转圈本身就是"正在生成"的通用语义，多一行字只是噪声；
                // 底部浮层那条也因此整个删掉了（它还会改内容总长、把滑块顶得乱跳）。
                if (generating)
                  Padding(
                    padding: EdgeInsets.only(
                      // 首字还没来时它就是气泡里唯一的内容，不加顶部间距；
                      // 已经有内容时贴在末尾，留一点呼吸位。
                      top: (body.isEmpty && m.text.isEmpty && toolCalls.isEmpty)
                          ? 0
                          : 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        // 本轮权限档：显示在转圈动画旁。
                        // 生成过程中切换档位时，该行文字**立即**更新 ——
                        // 不用等这一轮结束，也不用去输入区低头找那个按钮。
                        if (permissionLabel.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Icon(
                            permissionLabel == AiToolPolicy.modeFullLabel
                                ? Icons.gpp_maybe_outlined
                                : Icons.how_to_reg_outlined,
                            size: 13,
                            color: permissionLabel == AiToolPolicy.modeFullLabel
                                ? theme.colorScheme.error
                                : theme.colorScheme.outline,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            '本轮权限是 $permissionLabel',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color:
                                  permissionLabel == AiToolPolicy.modeFullLabel
                                  ? theme.colorScheme.error
                                  : theme.colorScheme.outline,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                // 工具卡已经在 [_orderedBody] 里按 parts 的真实顺序插好了 ——
                // 这里**不能再统一补一坨**，否则又变回"工具卡全排到最后"。
                if (pending.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '有 ${pending.length} 个工具调用在等你的批准（写盘 / 改动类操作）。',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ),
                // 画廊入口卡：本次回复**实际生成产物**时，
                // 在末尾提供可打开详情的入口，不需要到画廊中查找。
                // 该卡也包含"生成它的工作流"（一次运行产生的图 + 该工作流
                // 本来就是同一批产物），所以多一个「查看工作流」按钮。
                if (producedMediaIds.isNotEmpty || producedPromptIds.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: _ProducedMediaCard(
                      mediaIds: producedMediaIds,
                      nsfwMediaIds: producedNsfwMediaIds,
                      promptIds: producedPromptIds,
                      mediaThumbUrlOf: mediaThumbUrlOf,
                      mediaPosterUrlOf: mediaPosterUrlOf,
                      // 手机读的是电脑的后端：缩略图地址里没有令牌，得靠这个头
                      mediaHeaders: attachmentPreviewHeaders(),
                    ),
                  ),
                if (m.status == 'cancelled')
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Icon(
                          Icons.stop_circle_outlined,
                          size: 15,
                          color: theme.colorScheme.outline,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            hasPartialReply ? '已停止。已完成的部分还在，可以继续。' : '已停止。',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ),
                        if (canRetry) ...[
                          const SizedBox(width: 4),
                          _retryButton(label: retryActionLabel),
                        ],
                      ],
                    ),
                  ),
                // 失败：**原因与「重试」在同一行**（都在气泡里）。
                // 以前原因写在 store.error 上、画成输入框上方一条关不掉的横幅，
                // 而气泡里只有一句"（生成失败）"—— 看原因和点重试要来回找（2026-11-18）。
                if (m.status == 'failed')
                  _failureRow(
                    theme,
                    canRetry: canRetry,
                    actionLabel: retryActionLabel,
                  ),
                // 元信息（模型 / 思考 / token）在气泡**外面**渲染 —— 见下面 `_metaRow`。
              ],
            ),
          ),
        ),
        // 本轮的生成信息：模型 + 思考强度 + token 用量。
        //
        // 放在气泡**外面**：它属于元信息，不属于回复内容 ——
        // 放入气泡会被 `SelectionArea` 一并复制（选中的文本中会混入非正文内容），
        // 放在外面不可选中，也能看出属于哪一条。
        ?_metaRow(theme),
      ],
    );
  }

  /// 失败那一行：**原因 + 「重试」同一行**（都在气泡里）。
  ///
  /// 以前原因写在 `store.error` 上、画成输入框上方一条**关不掉**的横幅，
  /// 气泡里只剩一句"（生成失败）" —— 要看清原因、再点重试得眼睛来回跑。
  /// 现在原因跟在失败气泡本体后面，按钮紧挨着它；原因再长也只占这一行的左半边。
  Widget _failureRow(
    ThemeData theme, {
    required bool canRetry,
    String actionLabel = '重试',
  }) {
    final reason = (failure?.display ?? '').trim();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 15, color: theme.colorScheme.error),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              reason.isEmpty ? '生成失败：这一轮没有上报原因。' : '生成失败：$reason',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
          if (canRetry) ...[
            const SizedBox(width: 4),
            _retryButton(label: actionLabel),
          ],
        ],
      ),
    );
  }

  /// 「继续」/「重试」：新建一个 Run，用 `retryOfRunId` 关联回这一条（AIH-024）。
  Widget _retryButton({String label = '重试'}) => TextButton.icon(
    onPressed: () => onRetry(message.id),
    icon: Icon(
      label == '继续' ? Icons.play_arrow_rounded : Icons.refresh,
      size: 16,
    ),
    label: Text(label),
    style: TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      // M3 的最小触控高度是 48；聊天里的次要按钮压到 44，
      // 既不再出现"28~32 高、点不准"的小按钮，也不把气泡撑得太胖。
      minimumSize: const Size(0, 44),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
  );

  /// 元信息行：模型 + 思考强度 + token 用量。
  ///
  /// 三者挤一行是有意的：说的都是"这一轮是怎么答出来的"。分成两行会让每条回复
  /// 底下挂两排小字，长对话读起来全是噪声。
  Widget? _metaRow(ThemeData theme) {
    final m = message;
    if (m.isUser) return null;
    final dim = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.outline,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 2, left: 2, right: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 本轮使用的模型：切换模型的那一轮可直接辨认。
          // 取的是**这条消息自己记的** modelId，所以翻历史时看到的是各轮真实的模型。
          if (modelLabel.isNotEmpty) ...[
            Icon(
              Icons.smart_toy_outlined,
              size: 13,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(width: 3),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Tooltip(
                // 短名可能被截断，完整 id 放 tooltip 里可查
                message: (m.modelId ?? '').isEmpty ? modelLabel : m.modelId!,
                child: Text(
                  modelLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: dim,
                ),
              ),
            ),
            if ((m.reasoningEffort ?? 'off') != 'off' ||
                m.usage?.isEmpty == false)
              const SizedBox(width: 10),
          ],
          if ((m.reasoningEffort ?? 'off') != 'off') ...[
            Icon(
              Icons.psychology_outlined,
              size: 13,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(width: 3),
            Text(
              '思考 ${AiReasoningEffort.parse(m.reasoningEffort)?.label ?? m.reasoningEffort}',
              style: dim,
            ),
            if (m.usage?.isEmpty == false) const SizedBox(width: 10),
          ],
          if (m.usage?.isEmpty == false) ...[
            Icon(Icons.data_usage, size: 13, color: theme.colorScheme.outline),
            const SizedBox(width: 3),
            Tooltip(
              message: m.usage!.detailLabel,
              child: Text(m.usage!.shortLabel, style: dim),
            ),
          ],
        ],
      ),
    );
  }
}

//  工具卡与思考（M4）
// ---------------------------------------------------------------------------

/// 一张工具卡：图标 + 工具名 + 状态徽标 + 耗时，详情默认折叠。
///
/// 只渲染后端给的内容（后端已经把凭据脱敏、结果截断到 MAX_RESULT_CHARS），前端不改写、不补全。
class _ToolCallCard extends StatefulWidget {
  final AiToolCallState call;
  final String category;
  final Future<void> Function(String callId) onApprove;
  final Future<void> Function(String callId) onDeny;

  const _ToolCallCard({
    super.key,
    required this.call,
    required this.category,
    required this.onApprove,
    required this.onDeny,
  });

  @override
  State<_ToolCallCard> createState() => _ToolCallCardState();
}

class _ToolCallCardState extends State<_ToolCallCard> {
  bool _expanded = false;
  bool _busy = false;

  IconData get _icon => switch (widget.category) {
    'skill' => Icons.auto_awesome_outlined,
    'files' => Icons.folder_outlined,
    // 长期记忆（M6）：记住一条事实用的是「便签」这个意象
    'memory' => Icons.push_pin_outlined,
    _ => Icons.dns_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final call = widget.call;
    // 状态色是**语义色**，不跟主色走：主色随系统强调色变（A 档连表面一起染），
    // 拿它画"已完成"会让同一件事在别人机器上是粉的、换台机器又是蓝的。
    // 完成固定用 `AppColors.success`（由固定绿色种子派生，深浅两套各自取色阶），
    // 失败 / 拒绝固定用 error 角色（M3 的 error 不从种子色派生，换强调色也不变）。
    //
    // 2026-12-12：工具卡 / 提问卡原来是"`surface` 底 + 语义色 50%~55% 的半透明描边"，
    // 那是 `ui-conventions.md` §10 明令禁止的写法（透明描边在浅色里几乎看不见）。
    // 现在整张卡走 `raised` 角色（卡片 / 浮层的同一档），状态只体现在
    // 首行图标与文字的颜色上；深浅两套主题都不另画边界 —— 浅色下也不沿用
    // `raisedBox` 默认的描边。
    final color = switch (call.status) {
      AiToolCallStatus.ok => AppColors.ofTheme(theme).success,
      AiToolCallStatus.pendingApproval => theme.colorScheme.tertiary,
      AiToolCallStatus.failed ||
      AiToolCallStatus.denied => theme.colorScheme.error,
      AiToolCallStatus.running => theme.colorScheme.outline,
    };

    final nativeBody = _buildToolBody(context, theme, call, color);
    Widget shell(Widget child) => Container(
      key: const Key('ai-tool-card-shell'),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: AppSurfaces.raisedBox(
        theme,
        borderRadius: AppShapes.of(context).smallRadius,
        bordered: false,
      ),
      child: child,
    );
    if (call.hasSkillSnapshot) {
      return shell(_buildSkillSnapshotBody(context, theme, call, color));
    }
    // A2UI 的 ToolCardShell 自己就是卡壳（padding + 底色）；只有退回原生
    // fallback 时才需要 `shell`。再包一层会把同一张卡垫两遍，卡片之间凭空
    // 多出二十多像素的「块间空档」。
    return _toolCardA2uiBody(
      call: call,
      category: widget.category,
      expanded: _expanded,
      busy: _busy,
      onToggle: _toggleDetail,
      onApprove: () => unawaited(_resolve(approve: true)),
      onDeny: () => unawaited(_resolve(approve: false)),
      fallback: shell(nativeBody),
    );
  }

  void _toggleDetail() {
    if (!widget.call.hasDetail) return;
    setState(() => _expanded = !_expanded);
  }

  /// 点快照卡 → **只读**详情弹窗：说明、规模、附带文件、这次加载的整段正文。
  ///
  /// 只给看、不给改：技能正文的真源在磁盘上（`skills/`），改它要走技能编辑，不在这里。
  ///
  /// 正文按 Markdown 排、按节折叠（见 [SkillBodyView]）：一份技能 4–9 万字，整段铺开
  /// 既读不完也看不出版面；去掉 `<skill_content>` 包裹后，结构性的那几节默认收起，
  /// 打开先看到规则本身。
  ///
  /// 弹窗的尺寸与内部排版见 [SkillDetailDialog]：它是一个**阅读器**，尺寸只由屏幕决定，
  /// 正文多长都不影响标题栏和底部按钮的位置。
  void _openSnapshotDetail() {
    final skill = widget.call.skillSnapshot!;
    // 正文取**快照里带回来的全文**（后端 `skillSnapshot.body`）；没有才退回工具回包的
    // 原文（历史回放的 `tool_result.text`），再去掉 `<skill_content>` 包裹。
    // ⚠ 不能直接用 `call.resultText`：流式那一刻它就是 400 字的摘要（`preview`），
    //   点开详情永远是半句话（2026-12-06 用户："为什么老给我截断？"）。
    final body = skillBodyFor(skill, widget.call.resultText);
    showDialog<void>(
      context: context,
      builder: (_) => SkillDetailDialog(skill: skill, body: body),
    );
  }

  /// **skill 快照卡片**（`load_skill` 的结果，2026-12-01）。
  ///
  /// 头一行与普通工具卡一样（图标 + 标题 + 状态 + 耗时），第二行是 `技能名 · 来源 · 版本`。
  /// 点它打开只读详情（[_openSnapshotDetail]）：正文不进卡片，卡片只是**入口**。
  Widget _buildSkillSnapshotBody(
    BuildContext context,
    ThemeData theme,
    AiToolCallState call,
    Color color,
  ) {
    final skill = call.skillSnapshot!;
    final scheme = theme.colorScheme;
    final detailStyle = theme.textTheme.labelSmall?.copyWith(
      color: scheme.outline,
    );
    // 摘要是"为什么加载这一份"；副标题里再把技能名点出来（标题可能被摘要占着）
    final headline = call.displayTitle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 整个标题块（两行）都是命中区：点了就打开详情。
        Material(
          type: MaterialType.transparency,
          child: AppPressable(
            onTap: _openSnapshotDetail,
            borderRadius: BorderRadius.circular(6),
            child: Tooltip(
              message: '查看 ${skill.name} 的详情',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.auto_awesome_outlined, size: 14, color: color),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          headline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _StatusChip(label: call.status.label, color: color),
                      if (call.elapsedLabel.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Text(call.elapsedLabel, style: detailStyle),
                      ],
                      if (call.isRunning) ...[
                        const SizedBox(width: 6),
                        const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ],
                      // 展开键只表明"点得开"：真正的内容在弹窗里，不在这里往下长
                      const SizedBox(width: 4),
                      Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: scheme.outline,
                        ),
                      ),
                    ],
                  ),
                  // 名字一行：`技能名 · 来源 · 版本`。技能名永远在，来源与版本有才画。
                  Padding(
                    padding: const EdgeInsets.only(left: 20, top: 1),
                    child: Text(
                      [
                        skill.name,
                        if (skill.sourceLabel.isNotEmpty) skill.sourceLabel,
                        if (skill.versionLabel.isNotEmpty) skill.versionLabel,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: detailStyle,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 普通工具卡：状态头 + 需要时给「批准 / 拒绝」+ 展开后的参数 / 结果 / 说明。
  Widget _buildToolBody(
    BuildContext context,
    ThemeData theme,
    AiToolCallState call,
    Color color,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 展开判定区：**整条标题行 + 副标题**都能点。
        //
        // 以前只有箭头那个 16px 图标接手势，命中区小到"点了没反应"；
        // 现在标题 / 状态 / 耗时 / 副标题整块都是同一块命中区。
        // 没有明细的卡不接手势：点了也不会展开，比不能点更让人困惑。
        _expandTarget(
          Tooltip(
            // 带工具名的 tooltip：便于定位"展开哪一个工具的结果"
            message: '${_expanded ? '收起' : '展开'} ${call.displayTitle} 的结果',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(_icon, size: 14, color: color),
                    const SizedBox(width: 6),
                    // 标题独占"扣掉状态、耗时、展开键之后"的整行宽度。
                    // 标题与 `Spacer` 同为 flex 1 时，剩余空间按 1:1 分给两者，
                    // 长标题只能用到一半就被省略号截断，右边却空着一大片；
                    // 去掉 `Spacer` 后展开键也回到耗时旁边，不再被推到行的另一端。
                    Expanded(
                      child: Text(
                        // 主标题是"这次在干什么"（模型写的 reason，或用途名），不是机器名。
                        call.name.isEmpty ? '未知工具' : call.displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium,
                      ),
                    ),
                    const SizedBox(width: 6),
                    _StatusChip(label: call.status.label, color: color),
                    if (call.elapsedLabel.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        call.elapsedLabel,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                    if (call.isRunning) ...[
                      const SizedBox(width: 6),
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ],
                    if (call.hasDetail) ...[
                      const SizedBox(width: 4),
                      Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          _expanded ? Icons.expand_less : Icons.expand_more,
                          size: 16,
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                  ],
                ),
                // 副标题：`用途 · 机器名`。机器名保留在界面上，但不是首要信息。
                if (call.displaySubtitle.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 20, top: 1),
                    child: Text(
                      call.displaySubtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        // 待批准：气泡里直接给按钮（后端 ToolApprovalGate 已经开着，点了才算数）
        if (call.needsApproval)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: [
                FilledButton(
                  onPressed: _busy ? null : () => _resolve(approve: true),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    minimumSize: const Size(0, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('批准'),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _busy ? null : () => _resolve(approve: false),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    minimumSize: const Size(0, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('拒绝'),
                ),
              ],
            ),
          ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(
                // 三块**各自一个容器**（参数 / 结果分开显示，
                // 有说明时放第三块）。一块展开即三块一起展开。
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _ToolSection(title: '调用参数', text: _argumentsText),
                    _ToolSection(title: '调用结果', text: _resultText),
                    if (_noteText.isNotEmpty)
                      _ToolSection(title: '说明', text: _noteText),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 把"可展开的头部"包成整块可点：命中区从 16px 的箭头扩大到整行。
  ///
  /// 只有真有明细（`hasDetail`）时才接手势：没有明细的卡点了也不会展开，
  /// 那比不能点更让人困惑。
  Widget _expandTarget(Widget child) {
    if (!widget.call.hasDetail) return child;
    return Material(
      type: MaterialType.transparency,
      child: AppPressable(
        onTap: () => setState(() => _expanded = !_expanded),
        borderRadius: BorderRadius.circular(6),
        child: child,
      ),
    );
  }

  /// 参数：能解析就缩进成多行（长 JSON 一行根本读不了）；解析不了就原样。
  String get _argumentsText {
    final raw = widget.call.arguments.trim();
    if (raw.isEmpty) return '（没有参数）';
    try {
      return const JsonEncoder.withIndent('  ').convert(jsonDecode(raw));
    } catch (_) {
      return raw;
    }
  }

  /// 结果：工具的输出；还没结果时给一句**如实**的状态（不拿失败原因冒充结果）。
  String get _resultText {
    final text = widget.call.resultText;
    if (text.isNotEmpty) return text;
    return switch (widget.call.status) {
      AiToolCallStatus.running => '（还在执行…）',
      AiToolCallStatus.pendingApproval => '（等你批准后才会执行）',
      AiToolCallStatus.denied => '（已拒绝，没有执行）',
      AiToolCallStatus.failed => '（失败，没有输出）',
      AiToolCallStatus.ok => '（没有输出）',
    };
  }

  /// 说明：失败 / 拒绝的原因（稳定错误码或消息）。
  ///
  /// 结果正文里已经原样带着的那句就不再重复（`tool_result.text` 常常就是整段错误）。
  String get _noteText {
    final note = widget.call.noteText;
    if (note.isEmpty) return '';
    final result = widget.call.resultText;
    if (result.isNotEmpty && result.contains(note)) return '';
    return note;
  }

  Future<void> _resolve({required bool approve}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await (approve
          ? widget.onApprove(widget.call.callId)
          : widget.onDeny(widget.call.callId));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class _ToolSection extends StatelessWidget {
  final String title;
  final String text;

  const _ToolSection({required this.title, required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        // 工具卡里的分组块：嵌在卡片里的那一层底，走 fill 角色。
        // 以前用 `Highest` + 一圈 divider 色描边 —— 浅色下是最重的灰，
        // 深色下却比卡片还亮，"凹槽"和"抬起"两套观感。
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(height: 2),
          Text(text, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String label;
  final Color color;
  const _StatusChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(color: color),
      ),
    );
  }
}

/// 回复末尾的**画廊入口卡**：
/// "如果让 AI 调用 comfy 生成了产物，可以在回复末尾贴上一个类似画廊项目的入口，点开即查看对应详情"。
///
/// 只显示**后端确认入库**的产物（媒体 id 来自工具的结构化结果），
/// 所以这里不会出现"AI 说生成了但其实没有"的假入口。
///
/// 缩略图走**画廊**的 `/api/media/{id}/thumb`（视频退到 `/poster`）：
/// 早先这里复用了附件那两条接口（`thumbUrlOf(id)`），id 空间不同，必然 404 ——
/// 表现为"生成产物后预览图不可用"。
class _ProducedMediaCard extends StatelessWidget {
  final List<int> mediaIds;

  /// 这一批里**被标记为成人内容**的那些（`comfy_submit` 声明了 `nsfw=true`）。
  ///
  /// 模糊开关开启时，回复中的产物卡曾把所有图打码 ——
  /// 只有 AI 明说过"这次是成人内容"的那几张才该糊。
  final List<int> nsfwMediaIds;

  /// 产出这些图的提示词 / 工作流。
  final List<int> promptIds;

  final String Function(int mediaId) mediaThumbUrlOf;
  final String Function(int mediaId) mediaPosterUrlOf;

  /// 拉缩略图 / 封面时带的请求头（配对令牌；桌面上恒为空）。
  ///
  /// 媒体地址里不带令牌，而手机读的是电脑的后端 —— 闸门开着时没有这个头一律 403，
  /// 表现是"产物卡是破图"（2026-11-09 真机）。与 `SubmitResultCard` 同一个来源。
  final Map<String, String> mediaHeaders;

  const _ProducedMediaCard({
    required this.mediaIds,
    this.nsfwMediaIds = const [],
    this.promptIds = const [],
    required this.mediaThumbUrlOf,
    required this.mediaPosterUrlOf,
    this.mediaHeaders = const {},
  });

  /// 标题：图 + 工作流属于同一批产物，按数量分别说明。
  ///
  /// 只有图时保持原来的写法，别为了多一个维度把常见情况的标题变啰嗦。
  String get _title {
    if (promptIds.isEmpty) return '生成的产物（${mediaIds.length}）';
    if (mediaIds.isEmpty) return '生成的产物（工作流 ${promptIds.length} 份）';
    return '生成的产物（${mediaIds.length} 个 · 含 ${promptIds.length} 份工作流）';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 全部列出。此前使用 `take(6)`，一批 10 张时
    // 后 4 张在卡上根本看不到；这里是横向懒构建，列多少都不会一次全解码。
    final shown = mediaIds;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        // 产物条：气泡里的分组块，走 fill 角色（浅色深一档、深色亮一档）。
        // 以前是 `Highest@0.45` + 一圈 divider 色：浅色下叠完几乎和气泡同色，
        // 只能靠描边撑边界。
        color: AppSurfaces.fill(theme.colorScheme),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                mediaIds.isEmpty
                    ? Icons.account_tree_outlined
                    : Icons.photo_library_outlined,
                size: 15,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Text(_title, style: theme.textTheme.labelMedium),
            ],
          ),
          if (shown.isNotEmpty) ...[
            const SizedBox(height: 8),
            // 横向缩略图条：懒构建，产物多的时候也不会一次全解码
            SizedBox(
              height: 72,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: shown.length,
                itemBuilder: (context, i) {
                  final id = shown[i];
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: AppPressable(
                      key: ValueKey('produced-media-$id'),
                      foreground: true,
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _openDetail(context, id),
                      child: NsfwBlur(
                        nsfw: nsfwMediaIds.contains(id),
                        revealKey: 'media:$id',
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 72,
                          height: 72,
                          child: Image.network(
                            mediaThumbUrlOf(id),
                            headers: mediaHeaders,
                            fit: BoxFit.cover,
                            // 图片有 thumb；视频的 thumb 会回 204，退到后端抽的第一帧封面
                            errorBuilder: (_, _, _) => Image.network(
                              mediaPosterUrlOf(id),
                              headers: mediaHeaders,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Container(
                                // 破图占位：fill 角色（与周围分组块同一档）
                                color: AppSurfaces.fill(theme.colorScheme),
                                child: Icon(
                                  Icons.image_not_supported_outlined,
                                  size: 18,
                                  color: theme.colorScheme.outline,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (mediaIds.isNotEmpty)
                TextButton.icon(
                  onPressed: () => _openDetail(context, mediaIds.first),
                  icon: const Icon(Icons.open_in_new, size: 15),
                  label: const Text('查看详情'),
                  style: _buttonStyle,
                ),
              if (promptIds.isNotEmpty)
                // "生成的产物"包括生成的工作流：
                // 直接打开本次实际运行的工作流，不需要到画廊中查找
                TextButton.icon(
                  onPressed: () => _openWorkflow(context),
                  icon: const Icon(Icons.account_tree_outlined, size: 15),
                  label: const Text('查看工作流'),
                  style: _buttonStyle,
                ),
              if (mediaIds.length > 1)
                Text(
                  '点缩略图可以逐个看',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  static final ButtonStyle _buttonStyle = TextButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    minimumSize: const Size(0, 44),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  void _openDetail(BuildContext context, int mediaId) {
    if (DetailWindowManager.supported) {
      DetailWindowManager.openMediaDetail(
        context,
        mediaId: mediaId,
        siblingIds: mediaIds,
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaDetailPage(mediaId: mediaId, siblingIds: mediaIds),
      ),
    );
  }

  /// 打开"生成这些图的那份工作流"。
  ///
  /// 用 `AiApiClient`（而不是 `ApiClient(base)` 现造一个）是为了**走注入的 http client** ——
  /// 仓库里现造客户端的写法在 widget 测试里会真的发 HTTP（一定 400），这条路径就测不到了。
  void _openWorkflow(BuildContext context) {
    final store = context.read<AiWorkspaceStore>();
    showWorkflowDialog(
      context,
      title: '本次生成的工作流（提示词 #${promptIds.first}）',
      load: () => store.promptWorkflow(promptIds.first),
      blueprint: store.workflowBlueprint,
      // 这次生成的产物就在画廊里 → 工作流是历史，蓝图只读。
      readOnly: true,
      saveBlueprint: (raw, name) => store.saveWorkflow(raw: raw, name: name),
    );
  }
}

/// 正文补全入口：这条回复的思考过程 / 工具输出**还没随会话一起取回来**。
///
/// 打开一次会话会把最近几条消息的完整正文取回来，更早的只取回"位置占位"
/// （几十条消息里，思考好几万字、工具结果两三万字，全取等于一次读近 1MB ——
/// 2026-11-29 用户报"打开历史会话卡数百毫秒"）。所幸**终稿正文、工具卡的名字与参数
/// 本来就随会话一起回来了**，所以取回前也能读懂这段对话。
///
/// 气泡一进视口（被列表懒构建出来）就会自动走 [`AiWorkspaceStore.loadFullBody`]
/// 补齐全文；这里显示的是**取回过程中 / 取不回来**的状态，只有失败后才需要用户点
/// 「重试」。以前要求用户每一条都手动点「展开全文」，于是往上翻历史时看到的是被
/// 折叠过的内容（2026-12-15 用户报："划到早期对话记录发现被强行折叠"）。
class _TruncatedBodyRow extends StatelessWidget {
  final String messageId;

  /// 这一条真实的有序块条数（摘要上说清"还有多少没取回来"）。
  final int partsTotal;
  final AiWorkspaceStore store;
  final ThemeData theme;

  const _TruncatedBodyRow({
    required this.messageId,
    required this.partsTotal,
    required this.store,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    final style = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.outline,
    );
    final failure = store.bodyErrorOf(messageId);
    final busy = store.isLoadingBody(messageId);
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 6),
      child: Row(
        children: [
          Icon(
            failure == null ? Icons.unfold_more : Icons.error_outline,
            size: 14,
            color: failure == null
                ? theme.colorScheme.outline
                : theme.colorScheme.error,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              // 失败要如实说原因，但不再喊「展开全文」—— 那一行点了也不会变。
              failure ?? '这条回复的思考过程与工具输出还没有取回，先显示摘要（共 $partsTotal 块）。',
              style: failure == null
                  ? style
                  : style?.copyWith(color: theme.colorScheme.error),
            ),
          ),
          if (failure != null)
            TextButton(
              // ⚠ 必须走 `reloadBody`：`loadFullBody` 见"这一条已经展开过"就当场返回，
              // 失败之后原样再点一次只会什么也不发生（看着像按钮坏了）。
              onPressed: busy ? null : () => store.reloadBody(messageId),
              child: Text(busy ? '正在读取…' : '重试'),
            )
          else
            TextButton(
              onPressed: busy ? null : () => store.loadFullBody(messageId),
              child: Text(busy ? '正在读取…' : '展开全文'),
            ),
        ],
      ),
    );
  }
}

/// 把"环节 + 它里面的工具卡"攒成组（[`_MessageBubble._orderedBody`] 内部用）。
///
/// 为什么要它：可折叠容器必须是**连续**的一块，而流是交错的（思考 / 正文 / 工具卡轮流来）。
/// 所以攒的是"**连续**到达的工具卡"这一串：
///  * 中间夹了正文 / 思考 → 先把已经攒下的交出去，**环节仍然开着**，后面再来的工具卡
///    另起一组并标「续」—— 这样"正文与工具卡的先后"永远等于它们到达的先后
///    （固定行为），同时该环节的操作**不会遗漏在外**；
///  * 遇到下一个环节 → 关掉上一组，开新的一组。
class _StepCollector {
  _StepCollector({required this.out, required this.buildCard});

  /// 已经排好的块（环节组按它开组的**位置**插进来）。
  final List<Widget> out;

  /// 一张工具卡怎么画（由气泡提供，工具卡自己有批准 / 拒绝的回调）。
  final Widget Function(AiToolCallState call) buildCard;

  /// 当前环节名（`null` = 没有环节，工具卡按老样子直接排在正文里）。
  String? _phase;

  /// 下一组是不是"同一环节的续"（中途夹过正文 / 思考就会是）。
  bool _continued = false;

  final List<AiToolCallState> _calls = [];

  /// 正文 / 思考段之前要调：把已经攒下的工具卡先交出去（否则它们会被排到正文后面）。
  void breakRun() {
    flush();
    if (_phase != null) _continued = true;
  }

  /// 一个环节开始（`step` 块 / `step.started` 事件）。
  void open(String phase) {
    flush();
    _phase = phase;
    _continued = false;
  }

  /// 一张工具卡：有开着的环节就收进去，否则直接排在正文里（老样子）。
  ///
  /// **提问卡（阻塞式 / 结尾提问）永远不进环节组**。它是"等你作答"的入口，
  /// 不是这一环节里的一次操作；折进默认收起的组里，用户在界面上根本看不到问题
  /// （2026-11-14 现场：模型在一个环节里先调工具、最后 `ask_follow_up`，
  /// 提问卡被收进「正在出图 · N 个操作」那一组里，用户以为 AI 没问）。
  /// 顺序仍然是到达顺序：先把已经攒下的工具卡交出去，提问卡自己排在正文里，
  /// 环节继续开着（后面再来工具卡会另起一组，标「续」）。
  void addCall(AiToolCallState call) {
    if (call.allQuestions.isNotEmpty) {
      flush();
      if (_phase != null) _continued = true;
      out.add(buildCard(call));
      return;
    }
    if (_phase == null) {
      out.add(buildCard(call));
      return;
    }
    _calls.add(call);
  }

  /// 把攒着的那一组交出去（**没有工具卡的环节不画组** ——
  /// 一个空组头只会白占一行，模型"说完环节名就去写正文"是正常用法）。
  void flush() {
    final phase = _phase;
    if (phase == null || _calls.isEmpty) {
      _calls.clear();
      return;
    }
    out.add(
      _StepGroup(
        phase: phase,
        continued: _continued,
        calls: List<AiToolCallState>.of(_calls),
        buildCard: buildCard,
      ),
    );
    _calls.clear();
  }
}

/// 一个**关键步骤（环节）组**：环节头 + 这一环节里的操作（工具卡），默认折叠。
///
/// 关键步骤之间的操作可折叠，环节名用于说明当前步骤。
/// 环节名由**后端**从 `[步骤]…[/步骤]` 中提取，
/// 只可能是那六个固定名字（见 `server-rs/src/step_mark.rs`）—— 前端这里不再做任何猜名。
///
/// 三条约束：
///  ① **默认折叠**（与"思考过程"同一条：过程让位给正文），但收起时**不是藏起来** ——
///     标题上带"N 个操作"，一眼能看出这里做过几件事；
///  ② **有待处理项时不得折叠**（待批准 / 失败 / 被拒）：批准按钮位于折叠区时，
///     无法确定点击位置（呈现为"AI 卡住"）；
///  ③ 同一环节名的第二次开组标「续」，让人看出这是同一个环节的第二段操作（见 [`_StepCollector`]）。
///
/// ⚠ **提问卡（`ask_user_question` / `ask_follow_up`）不在这组里**：它是作答入口，
/// 不是一次操作 —— 见 [`_StepCollector.addCall`]。
class _StepGroup extends StatefulWidget {
  final String phase;
  final bool continued;
  final List<AiToolCallState> calls;
  final Widget Function(AiToolCallState call) buildCard;

  const _StepGroup({
    required this.phase,
    required this.continued,
    required this.calls,
    required this.buildCard,
  });

  @override
  State<_StepGroup> createState() => _StepGroupState();
}

class _StepGroupState extends State<_StepGroup> {
  /// 是否由手动展开（默认 false = 折叠）。
  bool _userExpanded = false;

  /// 该组是否包含"待处理"项（处置见类注释第 ② 条）。
  bool get _hasPendingWork => widget.calls.any(
    (c) =>
        c.needsApproval ||
        c.status == AiToolCallStatus.failed ||
        c.status == AiToolCallStatus.denied,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.outline,
    );
    final expanded = _hasPendingWork || _userExpanded;
    final header = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          _hasPendingWork
              ? Icons.priority_high
              : (_userExpanded ? Icons.expand_less : Icons.expand_more),
          size: 16,
          color: _hasPendingWork
              ? theme.colorScheme.error
              : theme.colorScheme.outline,
        ),
        Icon(Icons.route_outlined, size: 14, color: theme.colorScheme.outline),
        const SizedBox(width: 4),
        Text(widget.phase, style: label),
        if (widget.continued) Text('（续）', style: label),
        const SizedBox(width: 6),
        Text(
          _hasPendingWork
              ? '${widget.calls.length} 个操作 · 有等你处理的'
              : '${widget.calls.length} 个操作',
          style: label?.copyWith(
            color: _hasPendingWork
                ? theme.colorScheme.error
                : theme.colorScheme.outline,
          ),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 有东西等处理时**不给点**：点也只会立刻弹回来，反而让人以为按钮坏了
        _hasPendingWork
            ? Tooltip(message: '这一组里有等你处理的调用，不能折叠', child: header)
            : AppPressable(
                borderRadius: BorderRadius.circular(6),
                onTap: () => setState(() => _userExpanded = !_userExpanded),
                child: header,
              ),
        if (expanded)
          // 收起时**整块不建**（与"思考过程"同一条：展开的 20 张工具卡不该留在树里）
          Padding(
            padding: const EdgeInsets.only(left: 15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final call in widget.calls) widget.buildCard(call),
              ],
            ),
          ),
      ],
    );
  }
}

/// 思考过程：**默认折叠**。
///
/// 收起时**不是简单藏起来** —— 显示模型思考的摘要（始终一行）：
/// **生成中取末尾一行**（看"现在想到哪了"），**结束后取开头**（看"这段在讲什么"）。
/// 展开后给完整正文，可滚动、可选中复制。
/// 流式生成中也**不自动展开**：思考是过程，正文才是结果，
/// 一屏里几条长思考会把真正的回答顶到看不见的地方；想看的点一下就展开。
class _ReasoningPanel extends StatefulWidget {
  final String text;

  /// 这一轮还在生成：标题栏上显示"思考中…"。
  final bool streaming;

  const _ReasoningPanel({required this.text, this.streaming = false});

  @override
  State<_ReasoningPanel> createState() => _ReasoningPanelState();
}

class _ReasoningPanelState extends State<_ReasoningPanel> {
  /// 默认收起。**组件重建（切会话 / 刷新消息）后依然收起**：
  /// 状态只活在这一个 State 里，不写全局偏好，折叠与否本来就是"临时看一眼"的动作。
  bool _expanded = false;

  /// 收起时的摘要：压掉换行，取**开头**一段；末尾还有内容就加省略号。
  ///
  /// **只扫一小段**：思考正文可能是几万字，而收起时只显示一行 ——
  /// 全文过一遍正则（还每帧一次）纯属白花钱，流式期间这就是"卡顿"的一部分。
  ///
  /// [fromEnd] = true 时取**末尾一行**（流式生成中显示当前进度）；
  /// 生成结束后回到开头（显示思考内容）。取末尾同样只看最后
  /// `limit * 4` 个字符，不扫全文。
  static String summaryOf(
    String text, {
    int limit = 160,
    bool fromEnd = false,
  }) {
    const lookahead = 4; // 多扫几倍，保证压掉换行后仍够 limit 个字符
    final cut = limit * lookahead;
    if (fromEnd) {
      var tail = text;
      if (text.length > cut) {
        var start = text.length - cut;
        // 别把代理对（emoji）切成半个
        if (start > 0 && _isLowSurrogate(text.codeUnitAt(start))) start += 1;
        tail = text.substring(start);
      }
      // 只认最后一条**非空**行（流式时常见末尾就是一个还没写完的换行）
      final lines = tail
          .split('\n')
          .where((line) => line.trim().isNotEmpty)
          .toList();
      var flat = (lines.isEmpty ? tail : lines.last)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (flat.length <= limit) return flat;
      var start = flat.length - limit;
      if (_isLowSurrogate(flat.codeUnitAt(start))) start += 1;
      return '…${flat.substring(start)}';
    }
    var head = text;
    if (text.length > cut) {
      var end = cut;
      // 别把代理对（emoji）切成半个
      if (end > 0 && _isLowSurrogate(text.codeUnitAt(end))) end -= 1;
      head = text.substring(0, end);
    }
    // 生成结束后要的是"这段在讲什么"：取**第一行**（跳过开头的空行）。
    final lines = head
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .toList();
    final first = (lines.isEmpty ? head : lines.first)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (first.length <= limit) return first;
    var end = limit;
    if (_isLowSurrogate(first.codeUnitAt(end))) end -= 1;
    return '${first.substring(0, end)}…';
  }

  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.outline,
    );
    final summary = widget.text.trim().isEmpty
        ? ''
        // 生成中看"末尾一行"（现在想到哪了）；结束后看开头（这段在讲什么）。
        : summaryOf(widget.text, fromEnd: widget.streaming);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 整行可点：命中区从"思考过程 思考中…"这几个字扩大到整行 + 摘要。
        // 以前只有那一小截文字接手势，下面写着"点击展开完整思考过程"却点不动。
        AppPressable(
          key: const Key('ai-reasoning-toggle'),
          onTap: () => setState(() => _expanded = !_expanded),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.max,
                  children: [
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: theme.colorScheme.outline,
                    ),
                    Icon(
                      Icons.psychology_outlined,
                      size: 14,
                      color: theme.colorScheme.outline,
                    ),
                    const SizedBox(width: 4),
                    Text('思考过程', style: label),
                    if (widget.streaming) ...[
                      const SizedBox(width: 6),
                      // 这里**不用** CircularProgressIndicator：无限动画会让
                      // `pumpAndSettle` 永远等下去，而且一屏好几个转圈也很吵。
                      Text('思考中…', style: label),
                    ],
                  ],
                ),
                if (!_expanded && summary.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 20, top: 2),
                    child: Text(
                      summary,
                      // 固定一行：流式时摘要长短一直在变，两行会在一 /
                      // 两行之间跳，气泡高度也跟着每次刷新起伏。
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.outline.withValues(
                          alpha: 0.85,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (_expanded)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            // 收起时**整段不建**（不是 Opacity/Offstage）：长思考的文本量不小，
            // 折叠状态不该还把它留在 widget 树里。
            child: _StreamingReasoning(
              text: widget.text,
              streaming: widget.streaming,
            ),
          ),
      ],
    );
  }
}

/// 展开后的完整思考正文：可选中复制（长度不受摘要限制）、流式期间贴底跟随。
///
/// 单独包一层是为了让"折叠时完全不构建它"这个行为一眼可见（见 `_ReasoningPanel`）。
///
/// 用普通 `Text` 而不是 `SelectableText`：思考与正文同在一个 `SelectionArea` 里，
/// 内层再开一个选择域时，拖选到思考段末尾无法继续选中下方正文。
///
/// 这里解决两个问题：
///
///  ① **展开正在持续流式输出的思考过程后卡顿**：以前整段思考是一个 `Text`，
///     每来一个字都要把**几万字**重新排版一遍（一帧几十毫秒，直接掉帧）。
///     现在按固定行数切成小块、**没变过的块复用上一次的 widget**
///     （widget 相同 → Flutter 整棵子树跳过，`RenderParagraph` 连布局都不重做），
///     于是每帧只重排"最后那一块"。
///  ② **展开后无法及时刷新**：内层滚动条停在自己原来的位置，新思考长在可视区下面，
///     看起来像"不刷新"。现在流式期间和聊天列表同一套纪律 —— **贴底才跟随**，
///     主动向上滚动时不打扰。
class _StreamingReasoning extends StatefulWidget {
  final String text;

  /// 这一轮还在生成：贴着底就跟，不贴底就不动。
  final bool streaming;

  const _StreamingReasoning({required this.text, this.streaming = false});

  /// 每多少行合成一块。
  ///
  /// 块越大 → widget 越少，但"最后一块"越长、每帧重排越多；块越小 → 复用率越高，
  /// 但一棵几十万字符的思考会碎成上千个 `RenderParagraph`。8 行是折中值。
  static const int linesPerBlock = 8;

  /// 把思考正文切成小块（按行分组，最后一块可能还在长）。
  static List<String> splitBlocks(String text) {
    if (text.isEmpty) return const [];
    final lines = text.split('\n');
    final blocks = <String>[];
    for (var i = 0; i < lines.length; i += linesPerBlock) {
      final end = (i + linesPerBlock).clamp(0, lines.length);
      blocks.add(lines.sublist(i, end).join('\n'));
    }
    return blocks;
  }

  @override
  State<_StreamingReasoning> createState() => _StreamingReasoningState();
}

class _StreamingReasoningState extends State<_StreamingReasoning> {
  final _scroll = ScrollController();

  /// 上一帧的块划分与它们的 widget：逐块比较，只重建变过的那块。
  List<String> _blocks = const [];
  List<Widget> _rendered = const [];

  /// 上一次渲染的正文：判断"这一帧文本真的变了吗"（没变就不必再跟一次底）。
  String _lastText = '';

  /// 视口是不是贴着底部：**只有贴底才跟随**（和聊天列表同一条纪律）。
  bool _atBottom = true;

  /// 贴底容差：只吸收亚像素误差，不是"接近底部"（聊天列表中也出现过同类问题，
  /// 见 `_AiHomePageState._bottomEpsilon` 的注释）。
  static const double _bottomEpsilon = 1.5;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    _atBottom =
        _scroll.position.maxScrollExtent - _scroll.position.pixels <=
        _bottomEpsilon;
  }

  /// 贴底时把内层视口拉到最新一行（`jumpTo` 而不是动画：这是"跟上"不是"滚一段"）。
  void _followIfAtBottom() {
    if (!mounted || !_atBottom || !_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.outline,
    );

    // 逐块复用：内容一样的块直接把上一帧的 widget 交回去（见类注释 ①）
    final next = _StreamingReasoning.splitBlocks(widget.text);
    final rendered = <Widget>[];
    for (var i = 0; i < next.length; i++) {
      if (i < _blocks.length && _blocks[i] == next[i] && i < _rendered.length) {
        rendered.add(_rendered[i]);
      } else {
        rendered.add(Text(next[i], style: style));
      }
    }
    _blocks = next;
    _rendered = rendered;

    if (widget.streaming && _lastText != widget.text) {
      _lastText = widget.text;
      // 布局完成后才知道新的 maxScrollExtent，所以跟随放在帧后
      WidgetsBinding.instance.addPostFrameCallback((_) => _followIfAtBottom());
    }

    return SingleChildScrollView(
      controller: _scroll,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: rendered,
      ),
    );
  }
}

class _EmptyThread extends StatelessWidget {
  final AiWorkspaceStore store;
  const _EmptyThread({required this.store});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 键盘弹起时可用高度会缩到一半 —— 直接 `Center` 一个固定内容会
    // `BOTTOM OVERFLOWED`（真机 2026-11-08 实测 55px）。放不下就让它滚。
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      size: 40,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 12),
                    Text('AI 工作台', style: theme.textTheme.titleLarge),
                    const SizedBox(height: 6),
                    Text(
                      '生图 / 生视频需求的澄清、提示词设计与进度跟进。\n'
                      '输入 / 可以调出 Skills 目录，也可以把文件拖进来当附件。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                    if (!store.hasProvider) ...[
                      const SizedBox(height: 16),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            '还没有配置 Provider。请到「设置 → AI 模型」添加协议、Base URL 和模型目录，'
                            'API Key 只写不读，不会出现在界面或日志里。',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
//  输入区
// ---------------------------------------------------------------------------

/// `@` 点名常规预设时的三种用法。
///
/// 三条路的区别只在于**模型拿这条预设做什么**：
///   * [workflow]：直接按预设保存的工作流提交，不改提示词 / 参数；
///   * [promptOnly]：只取提示词正文，工作流由 AI 按自己的常规流程挑；
///   * [revise]：以原提示词为底稿修改（不直接覆盖原预设）。
enum RegularPresetUse {
  workflow('workflow', '直接用它的工作流', '按这条预设保存的工作流提交，提示词与参数都不改'),
  promptOnly('prompt_only', '只跑提示词', '只用提示词内容，工作流由 AI 按常规流程挑'),
  revise('revise', '基于它修改提示词', '以原提示词为底稿改写，不直接覆盖原预设');

  /// 写进消息块与快照的稳定值（不随界面文案变）。
  final String wire;

  /// 选择器上的标题。
  final String label;

  /// 选择器上的说明。
  final String hint;

  const RegularPresetUse(this.wire, this.label, this.hint);
}

class _Composer extends StatefulWidget {
  final AiWorkspaceStore store;
  final TextEditingController controller;
  final FocusNode focusNode;
  final Future<void> Function(OutgoingMessage message) onSubmit;

  /// 「选择现有工作流…」（从顶栏搬到 `+` 菜单）。null = 这个端没有工作流库。
  final Future<void> Function()? onPickWorkflow;

  /// 输入区**能用的最大高度**（页面按"body 高度 × 0.85"算好传进来）。
  ///
  /// 输入框行数就按它减去卡片 / 底行来算，保证任何键盘高度下都不会顶到 AppBar。
  final double maxHeight;

  const _Composer({
    required this.store,
    required this.controller,
    required this.focusNode,
    required this.onSubmit,
    this.onPickWorkflow,
    required this.maxHeight,
  });

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  /// 中文输入法正在组字（拼音还没上屏）。
  ///
  /// 以前这里是个**永远是 false** 的布尔字段（只在 `onChanged` 里被赋 false），
  /// 等于没有这道闸：组字期间按回车会把半截拼音当消息发出，并同时清空输入框 ——
  /// 在 Windows 上"清空时输入法还在组字"正是引擎把旧文本回灌/复制的触发条件
  /// （flutter/flutter#191196）。现在直接读控制器里的 composing range，是真的。
  bool get _composing => widget.controller.value.composing.isValid;

  /// `/` 后面的查询词；null = 不显示 Skill 菜单。
  String? _slashQuery;

  /// 拖进窗口的文件（原生 `WM_DROPFILES` → `comfyhub/file_drop`）。取消订阅用。
  StreamSubscription<List<String>>? _dropSub;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    // 拖入的文件**作为附件**挂载。
    //
    // ⚠ 听的是**全局广播流**，不是"输入框上的拖放区域"：Flutter 框架没有
    // "外部文件拖进窗口"的 API（`Draggable`/`DragTarget` 只传应用内的数据），
    // 真正收到文件的是**顶层窗口**的 `WM_DROPFILES`（原生那半边）。
    // 所以"拖到哪里"这件事在原生侧根本不区分 —— 拖进窗口任意位置都算，
    // 这正好也符合直觉（整个工作台都是投放区）。
    if (FileDrop.supported) {
      _dropSub = FileDrop.stream.listen(_attachDropped);
    }
  }

  @override
  void dispose() {
    _dropSub?.cancel();
    _gallerySearchTimer?.cancel();
    _cardSearch.dispose();
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  /// 一批拖进来的路径 → 挂成附件。
  ///
  /// 与 `Ctrl+V` 走的是**同一个** `attachFiles`，所以"拖进来"和"粘进来"的
  /// 附件形状、去重、上限完全一致 —— 不为拖放另开一条准入路径。
  void _attachDropped(List<String> paths) {
    if (!mounted || paths.isEmpty) return;
    unawaited(
      widget.store.attachFiles([
        for (final path in paths) (name: _fileNameOf(path), path: path),
      ]),
    );
  }

  /// `/` 菜单：输入区里最后一段要是 `/xxx`（行首或空格后）才弹出来。
  void _onControllerChanged() {
    final text = widget.controller.text;
    final match = RegExp(r'(?:^|\s)/([^\s/]*)$').firstMatch(text);
    final next = match?.group(1);
    // 键盘路径：行末输入 `@` 直接开卡片面板（按钮收在 "+" 菜单里；直接打字也该有入口）。
    //
    // ⚠ 只处理**文本确实变化**的那一次：关闭弹层后焦点回到输入框，
    // controller 的 selection 变化同样会触发监听；仅判断"行末为 @"时会
    // **再次弹出**，需要取消两次才能继续输入。用 `_atHandled` 记录该次 @ 已处理。
    final atEnd = RegExp(r'(?:^|\s)@$').hasMatch(text);
    if (!_cardsOpen && atEnd && text != _atHandled) {
      _atHandled = text;
      _openCards();
    } else if (!atEnd) {
      _atHandled = null;
    }
    // ★ 两个弹层**互斥**（同时开启会叠加并溢出）。
    //   输入 `/` 表示需要 skill 菜单，卡片面板立即收起。
    if (next != null && _cardsOpen) {
      _cardsOpen = false;
    }
    // 组字状态也参与"发送按钮可不可用"，所以它一变就得重建（见 build 里的 `composing`）
    final composing = _composing;
    if (next != _slashQuery || composing != _wasComposing) {
      setState(() {
        _slashQuery = next;
        _wasComposing = composing;
      });
    }
  }

  /// 上一次重建时的组字状态：只在**变化**时 setState，免得每次按键都重建。
  bool _wasComposing = false;

  // -----------------------------------------------------------------------
  //  卡片（角色卡 / 画风卡）：输入区的 `@` 菜单
  // -----------------------------------------------------------------------

  /// 这一条消息要带上的卡：**角色卡可以多张**（多角色同框），画风卡最多一张。
  ///
  /// 发送时每张卡各拼一段固定标记的文本（`[STYLE SPEC]` / `[CHARACTER CARD]`），
  /// 正文**逐字**带上 —— skill `r2i-prompt` 认的就是这些槽位。
  /// 角色卡按**选择顺序**排列（从 @ 面板逐个点选）。
  final List<CharacterCard> _characterCards = [];
  StyleCard? _styleCard;

  /// 点名的**常规预设**（一条消息最多一条：多条预设的"用哪套工作流 / 改哪条"
  /// 会互相矛盾，模型只能猜）。
  Prompt? _regularPreset;
  RegularPresetUse? _regularPresetUse;

  /// 常规预设页签的数据（懒加载：只有真的点开这个页签才拉，老用例的假后端
  /// 没有 `/api/prompts` 也不会因为打开卡片面板就报错）。
  List<Prompt> _presets = const [];
  bool _presetsLoaded = false;
  bool _presetsLoading = false;
  String? _presetsError;
  bool _presetsTab = false;

  /// 卡片面板是否展开。
  ///
  /// 选择一张后收起；选择多张时再次输入 `@`。
  /// 面板高度也按可用高度收（键盘弹起时不顶出屏幕）。
  bool _cardsOpen = false;

  /// 已经处理过的"行末 `@`"文本。用来防止焦点回到输入框时**重复弹层**。
  String? _atHandled;

  /// 当前页签：false = 角色卡，true = 画风卡。
  bool _cardsStyled = false;

  /// 「画廊产物」页签与已选的画廊产物（发送时成为 `gallery_media` mention）。
  bool _galleryTab = false;
  List<MediaAsset> _galleryResults = const [];
  final List<MediaAsset> _galleryPicks = [];
  bool _galleryLoading = false;
  String? _galleryError;
  Timer? _gallerySearchTimer;
  int _galleryRequestSeq = 0;

  bool _cardsLoading = false;
  String? _cardsError;
  String _cardQuery = '';
  final _cardSearch = TextEditingController();
  List<CharacterCard> _characters = const [];
  List<StyleCard> _styles = const [];

  /// 打开面板并（第一次）拉卡片库：**一次拉两类**，页签切换不再打请求。
  ///
  /// 失败不冒充"没有卡"：面板里如实显示错误（[`_cardsError`]）。
  Future<void> _openCards({
    bool style = false,
    bool preset = false,
    bool gallery = false,
  }) async {
    final phone =
        Theme.of(context).platform == TargetPlatform.android ||
        Theme.of(context).platform == TargetPlatform.iOS;
    if (phone) {
      // 手机：**底部弹层**。面板不参与输入区排版，键盘弹起也不会把
      // 元素挤压成一条（窗口高度不足时难以操作）。
      FocusManager.instance.primaryFocus?.unfocus();
      await Future.wait([
        _ensureCards(refresh: true),
        // 手机没有内嵌面板，页签的数据要在弹层打开前就准备好。
        _ensurePresets(refresh: true),
      ]);
      if (!mounted) return;
      var picked = false;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) {
          final media = MediaQuery.of(ctx);
          final height = ((media.size.height - media.viewInsets.bottom) * 0.66)
              .clamp(280.0, media.size.height * 0.82)
              .toDouble();
          return Padding(
            padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
            child: SizedBox(
              height: height,
              child: _CardPickerSheet(
                store: widget.store,
                characters: _characters,
                styles: _styles,
                presets: _presets,
                selectedCharacterIds: _characterCards.map((c) => c.id).toSet(),
                selectedStyleId: _styleCard?.id,
                selectedPresetId: _regularPreset?.id,
                selectedGalleryIds: _galleryPicks.map((m) => m.id).toSet(),
                initialStyleTab: style,
                initialPresetTab: preset,
                initialGalleryTab: gallery,
                loading: _cardsLoading,
                error: _cardsError,
                presetError: _presetsError,
                onPickCharacter: (card) {
                  picked = true;
                  _chooseCard(card);
                  Navigator.of(ctx).pop();
                },
                onPickStyle: (card) {
                  picked = true;
                  _chooseCard(card);
                  Navigator.of(ctx).pop();
                },
                onPickPreset: (preset) {
                  picked = true;
                  Navigator.of(ctx).pop();
                  unawaited(_chooseRegularPreset(preset));
                },
                onPickGallery: (media) {
                  picked = true;
                  _chooseGallery(media);
                  Navigator.of(ctx).pop();
                },
              ),
            ),
          );
        },
      );
      if (!mounted) return;
      if (!picked) {
        // 取消选择：把行末那个 `@` 摘掉，再把焦点还给输入框。
        // 不摘除时继续输入会变成"@ 后接正文"，且下次点击会再次弹出面板
        //（取消后需再次取消才能输入）。
        final text = widget.controller.text;
        final match = RegExp(r'(?:^|\s)@$').firstMatch(text);
        if (match != null) {
          final next = text.substring(0, match.end - 1);
          widget.controller.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          );
        }
      }
      widget.focusNode.requestFocus();
      return;
    }

    if (gallery) {
      _gallerySearchTimer?.cancel();
      _cardQuery = '';
      _cardSearch.clear();
    }
    setState(() {
      _cardsOpen = true;
      // 与 `/` 菜单互斥：同一时刻只留一个弹层（否则两个叠在一起必溢出）
      _slashQuery = null;
      _presetsTab = preset;
      _cardsStyled = style && !preset && !gallery;
      _galleryTab = gallery;
      _cardsError = null;
    });
    await Future.wait([
      _ensureCards(refresh: true),
      if (preset) _ensurePresets(refresh: true),
      if (gallery) _loadGallery(),
    ]);
  }

  /// 拉一次卡片库（两类一起）。失败把原因写进 [\_cardsError]，不抛。
  ///
  /// **每次打开面板都重拉**（[refresh]）：卡片可能在「预设库」里刚改过，
  /// 也可能刚被 AI 的 `save_*_card` 覆盖过。只拉一次会让「`@` 面板里的卡」
  /// 和「卡片库里的卡」不是同一版 —— 用户看到的正文与模型拿到的正文不一致。
  Future<void> _ensureCards({bool refresh = false}) async {
    if (_cardsLoading) return;
    if (!refresh && (_characters.isNotEmpty || _styles.isNotEmpty)) return;
    setState(() => _cardsLoading = true);
    try {
      final characters = await widget.store.listCharacterCards();
      final styles = await widget.store.listStyleCards();
      if (!mounted) return;
      setState(() {
        _characters = characters;
        _styles = styles;
        // 已选中的卡按 id 换成刚拉到的那一份：卡被改过时，下一次发送用新正文，
        // 不再拿打开面板之前的旧对象（同一张卡的对象可能已经换了）。
        final style = _styleCard;
        if (style != null) {
          _styleCard = styles.firstWhere(
            (c) => c.id == style.id,
            orElse: () => style,
          );
        }
        for (var i = 0; i < _characterCards.length; i++) {
          final card = _characterCards[i];
          _characterCards[i] = characters.firstWhere(
            (c) => c.id == card.id,
            orElse: () => card,
          );
        }
        _cardsLoading = false;
        _cardsError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cardsLoading = false;
        _cardsError = '读不到卡片库，$e';
      });
    }
  }

  /// 拉一次常规预设清单（只有切到「常规预设」页签才调用）。
  Future<void> _ensurePresets({bool refresh = false}) async {
    if (_presetsLoading) return;
    if (!refresh && _presetsLoaded) return;
    setState(() {
      _presetsLoading = true;
      _presetsError = null;
    });
    try {
      final presets = await widget.store.listRegularPresets();
      if (!mounted) return;
      setState(() {
        _presets = presets;
        _presetsLoaded = true;
        _presetsLoading = false;
      });
      // 已选中的预设按 id 换成刚拉到的那一份（正文 / 锁状态可能刚在预设库改过）
      final picked = _regularPreset;
      if (picked != null) {
        setState(() {
          _regularPreset = presets.firstWhere(
            (p) => p.id == picked.id,
            orElse: () => picked,
          );
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _presetsLoading = false;
        _presetsError = '读不到预设库，$e';
      });
    }
  }

  /// 拉一次画廊产物（最近 80 条；有关键词时由后端按标题 / 文件名 / 提示词搜全部）。
  ///
  /// 每次切换或打开「画廊产物」页签都重拉：可能刚有新产物入库，或旧条目被改过名。
  Future<void> _loadGallery({String? query}) async {
    final request = ++_galleryRequestSeq;
    final keyword = (query ?? _cardQuery).trim();
    setState(() {
      _galleryLoading = true;
      _galleryError = null;
    });
    try {
      final media = await widget.store.listGalleryMedia(query: keyword);
      if (!mounted || request != _galleryRequestSeq) return;
      setState(() {
        _galleryResults = media;
        _galleryLoading = false;
        // 已选条目换成刚拉到的新对象，标题 / 标记变化后下一次发送用最新版。
        final byId = {for (final item in media) item.id: item};
        for (var i = 0; i < _galleryPicks.length; i++) {
          final fresh = byId[_galleryPicks[i].id];
          if (fresh != null) _galleryPicks[i] = fresh;
        }
      });
    } catch (e) {
      if (!mounted || request != _galleryRequestSeq) return;
      setState(() {
        _galleryLoading = false;
        _galleryError = '读不到画廊产物，$e';
      });
    }
  }

  void _onCardQueryChanged(String value) {
    setState(() => _cardQuery = value);
    if (!_galleryTab) return;
    _gallerySearchTimer?.cancel();
    _gallerySearchTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) unawaited(_loadGallery());
    });
  }

  void _closeCards() {
    _gallerySearchTimer?.cancel();
    setState(() {
      _cardsOpen = false;
      _cardQuery = '';
      _cardSearch.clear();
    });
  }

  /// 点一张卡 = **切换选中**；面板不收起，方便接着选第二、第三张。
  ///
  /// 角色卡为多选（同框 / 对话均依赖它），再次点击同一张即取消。
  /// 画风卡只有一张（一张图只有一套渲染规格），选择新的替换旧的，再次点击取消。
  void _chooseCard(CharacterCard card) {
    if ((card.prompt ?? '').trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这张卡的正面提示词还空着，先去「预设库 → 卡片库」补上再用。')),
      );
      return;
    }
    setState(() {
      if (card is StyleCard) {
        _styleCard = identical(_styleCard, card) ? null : card;
      } else {
        final index = _characterCards.indexWhere((c) => c.id == card.id);
        if (index >= 0) {
          _characterCards.removeAt(index);
        } else {
          _characterCards.add(card);
        }
      }
      // 选完清掉搜索词：下一张常常是另一个名字，不用先手动删一遍。
      _cardQuery = '';
      _cardSearch.clear();
      // ★ 选择后收起。
      //   要再选一张就再打 `@` 或点 `+`；面板常驻会把输入区顶出屏幕。
      _cardsOpen = false;
    });
    // 面板收起、键盘已收起（打开时），将焦点还给输入框，以便继续输入正文。
    widget.focusNode.requestFocus();
    // 从键盘 `@` 进入的路径：移除行末查询词，只保留已输入的正文。
    final text = widget.controller.text;
    final trigger = RegExp(r'(?:^|\s)@[^\s@]*$').firstMatch(text);
    if (trigger != null) {
      final next = text.substring(0, trigger.start).trimRight();
      widget.controller.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    }
    // 焦点交回输入框：选完就能直接写要求（老手感），面板留着 —— 想再加一张点一下就行。
    widget.focusNode.requestFocus();
  }

  /// 点一条画廊产物：切换选中并收起面板（再引用一条时重新打开 `@`）。
  void _chooseGallery(MediaAsset media) {
    _gallerySearchTimer?.cancel();
    setState(() {
      final index = _galleryPicks.indexWhere((item) => item.id == media.id);
      if (index >= 0) {
        _galleryPicks.removeAt(index);
      } else {
        _galleryPicks.add(media);
      }
      _cardQuery = '';
      _cardSearch.clear();
      _cardsOpen = false;
      _galleryTab = false;
    });
    widget.focusNode.requestFocus();
    // 从键盘 `@` 进入的路径：移除行末查询词，只保留已输入的正文。
    final text = widget.controller.text;
    final trigger = RegExp(r'(?:^|\s)@[^\s@]*$').firstMatch(text);
    if (trigger != null) {
      final next = text.substring(0, trigger.start).trimRight();
      widget.controller.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    }
    widget.focusNode.requestFocus();
  }

  /// 点一条常规预设：先选**怎么用**，再把它挂成这条消息的预设。
  ///
  /// 三种用法写在同一处：直接按预设的工作流提交 / 只取提示词 / 以原提示词为底稿修改。
  /// 没有保存工作流的预设不能选"直接用工作流"（选项置灰并说明原因）。
  Future<void> _chooseRegularPreset(Prompt preset) async {
    final mode = await showDialog<RegularPresetUse>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: Text(
            preset.title.isEmpty ? '怎么用这条预设？' : '怎么用「${preset.title}」？',
          ),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final option in RegularPresetUse.values)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    enabled:
                        option != RegularPresetUse.workflow ||
                        preset.hasWorkflow,
                    leading: Icon(switch (option) {
                      RegularPresetUse.workflow => Icons.play_circle_outline,
                      RegularPresetUse.promptOnly =>
                        Icons.text_snippet_outlined,
                      RegularPresetUse.revise => Icons.edit_note,
                    }),
                    title: Text(option.label),
                    subtitle: Text(
                      option == RegularPresetUse.workflow && !preset.hasWorkflow
                          ? '这条预设没有保存工作流，只能只跑提示词或基于它修改。'
                          : option.hint,
                      style: theme.textTheme.bodySmall,
                    ),
                    onTap:
                        option == RegularPresetUse.workflow &&
                            !preset.hasWorkflow
                        ? null
                        : () => Navigator.of(ctx).pop(option),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
    if (mode == null || !mounted) return;
    setState(() {
      _regularPreset = preset;
      _regularPresetUse = mode;
      _cardsOpen = false;
    });
    widget.focusNode.requestFocus();
    // 从键盘 `@` 进入的路径：移除行末查询词，只保留已输入的正文。
    final text = widget.controller.text;
    final trigger = RegExp(r'(?:^|\s)@[^\s@]*$').firstMatch(text);
    if (trigger != null) {
      final next = text.substring(0, trigger.start).trimRight();
      widget.controller.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    }
    widget.focusNode.requestFocus();
  }

  /// 点已选中的常规预设 chip：只看它发送时的正文与参数（只读）。
  void _showPresetMentionDetail(Prompt preset, RegularPresetUse mode) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(preset.title.isEmpty ? '常规预设' : '常规预设 · ${preset.title}'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('用法：${mode.label}'),
                Text(preset.locked ? 'AI 编辑：只读（已锁定）' : 'AI 编辑：允许'),
                const SizedBox(height: 8),
                SelectableText(_regularPresetBlock(preset, mode)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 一条常规预设投给模型的文本：正文 / 负面 / 参数 / 工作流与锁状态 + 用法要求。
  String _regularPresetBlock(Prompt preset, RegularPresetUse mode) {
    final buffer = StringBuffer('[REGULAR PRESET]\n');
    buffer.writeln(
      '${preset.title.isEmpty ? '未命名预设' : preset.title}（id=${preset.id}）',
    );
    buffer.writeln('用法：${mode.label}');
    buffer.writeln('正面提示词：${preset.positivePrompt}');
    final negative = (preset.negativePrompt ?? '').trim();
    if (negative.isNotEmpty) {
      buffer.writeln('负面提示词：$negative');
    }
    final params = <String>[
      if ((preset.checkpoint ?? '').trim().isNotEmpty)
        '底模=${preset.checkpoint}',
      if ((preset.sampler ?? '').trim().isNotEmpty) '采样器=${preset.sampler}',
      if ((preset.scheduler ?? '').trim().isNotEmpty) '调度器=${preset.scheduler}',
      if (preset.steps != null) 'steps=${preset.steps}',
      if (preset.cfgScale != null) 'cfg=${preset.cfgScale}',
      if (preset.width != null && preset.height != null)
        '尺寸=${preset.width}x${preset.height}',
      if (preset.seed != null) 'seed=${preset.seed}',
      if (preset.batchSize != null) '批量=${preset.batchSize}',
    ];
    if (params.isNotEmpty) {
      buffer.writeln('参数：${params.join(' / ')}');
    }
    buffer.writeln('是否保存工作流：${preset.hasWorkflow ? '是' : '否'}');
    buffer.writeln('AI 编辑权限：${preset.locked ? '锁定（只读）' : '已解锁（可以修改）'}');
    buffer.write('[预设来源] 应用内常规预设 · 发送时快照\n[使用要求] ');
    switch (mode) {
      case RegularPresetUse.workflow:
        buffer.write(
          '直接按本预设保存的工作流（promptId=${preset.id}）提交，不要改写上面的提示词与参数。'
          '如果工作流不可用或当前没有提交工具，如实说明，不要另搭一份。',
        );
      case RegularPresetUse.promptOnly:
        buffer.write('只使用上面的提示词内容；不要使用本预设绑定的工作流，按你的常规流程选一条合适的工作流。');
      case RegularPresetUse.revise:
        buffer.write(
          '以上面的原提示词为底稿修改。不要直接覆盖这条预设：它${preset.locked ? '是锁定的，' : ''}'
          '需要保存就调用 save_prompt 另存为一条新预设，并把改后的完整版本给用户看。',
        );
    }
    return buffer.toString();
  }

  static final RegExp _skillPrefix = RegExp(
    r'^\s*/([a-z0-9][a-z0-9-]{0,63})(?:\s+|$)',
  );

  /// 把选中的卡拼到消息前面（画风卡一段；角色卡**一张一段**，按选中顺序）。
  ///
  /// 槽位名与 skill `r2i-prompt` 的输入约定逐字一致；卡正文**一个字符都不改**。
  /// 多段 `[CHARACTER CARD]` = 多角色同框，skill 里写清了怎么处理。
  ///
  /// 每段末尾再带一行 `[卡片来源]`：这段正文取自**应用内卡片库的发送时快照**。
  /// 少了它模型会把卡正文当成"用户随手贴的一段文本"，先去 `search_style_cards`
  /// 核对本机有没有存过这张卡（2026-11-13 现场），白跑一次工具、多等几秒。
  ///
  /// 同时把每张卡的**发送时快照**与 `/技能` 一起交给后端：界面气泡按 mention 块画小卡片，
  /// 模型仍拿到同样顺序的卡正文。
  OutgoingMessage _composeOutgoingMessage(String raw) {
    var bodyText = raw;
    AiSkill? invoked;
    final match = _skillPrefix.firstMatch(raw);
    if (match != null) {
      final name = match.group(1)!;
      for (final skill in widget.store.skills) {
        if (skill.name == name &&
            skill.enabled &&
            skill.userInvocable &&
            skill.validationError == null) {
          invoked = skill;
          bodyText = raw.substring(match.end);
          break;
        }
      }
    }

    final blocks = <String>[];
    final mentions = <OutgoingMention>[];
    final style = _styleCard;
    if (style != null) {
      final block = _cardBlock(
        marker: '[STYLE SPEC]',
        negativeMarker: '[STYLE NEGATIVE]',
        name: style.name,
        prompt: style.prompt,
        negative: style.negative,
        style: true,
      );
      blocks.add(block);
      mentions.add(
        OutgoingMention(
          kind: 'style_card',
          name: style.name,
          modelText: block,
          snapshot: _cardSnapshot(style),
        ),
      );
    }
    for (final character in _characterCards) {
      final block = _cardBlock(
        marker: '[CHARACTER CARD]',
        negativeMarker: '[CHARACTER NEGATIVE]',
        name: character.name,
        prompt: character.prompt,
        negative: character.negative,
        style: false,
      );
      blocks.add(block);
      mentions.add(
        OutgoingMention(
          kind: 'character_card',
          name: character.name,
          modelText: block,
          snapshot: _cardSnapshot(character),
        ),
      );
    }
    if (_regularPreset != null && _regularPresetUse != null) {
      final preset = _regularPreset!;
      final mode = _regularPresetUse!;
      final block = _regularPresetBlock(preset, mode);
      blocks.add(block);
      mentions.add(
        OutgoingMention(
          kind: 'regular_preset',
          name: preset.title.isEmpty ? '未命名预设' : preset.title,
          modelText: block,
          snapshot: {
            'id': preset.id,
            'title': preset.title,
            'mode': mode.wire,
            'locked': preset.locked,
            'hasWorkflow': preset.hasWorkflow,
            'prompt': preset.positivePrompt,
            'negative': preset.negativePrompt,
            'params': {
              'checkpoint': preset.checkpoint,
              'sampler': preset.sampler,
              'scheduler': preset.scheduler,
              'steps': preset.steps,
              'cfgScale': preset.cfgScale,
              'width': preset.width,
              'height': preset.height,
              'seed': preset.seed,
              'batchSize': preset.batchSize,
            },
          },
        ),
      );
    }
    for (final media in _galleryPicks) {
      final block = galleryMediaMentionModelText(media);
      blocks.add(block);
      mentions.add(
        OutgoingMention(
          kind: 'gallery_media',
          name: galleryMediaMentionName(media),
          modelText: block,
          snapshot: galleryMediaMentionSnapshot(media),
        ),
      );
    }
    if (invoked != null) {
      mentions.add(OutgoingMention(kind: 'skill', name: invoked.name));
    }

    final displayText = bodyText.trim();
    if (blocks.isEmpty && invoked == null) {
      return OutgoingMessage.plain(raw);
    }
    final String full;
    if (blocks.isEmpty) {
      // 只点了技能、没写正文：还要给标题 / 审计留一行东西（模型看到的是技能正文）
      full = displayText.isEmpty ? '/${invoked!.name}' : displayText;
    } else if (displayText.isEmpty) {
      full = blocks.join('\n\n');
    } else {
      full = '${blocks.join('\n\n')}\n\n$displayText';
    }
    return OutgoingMessage(
      text: full,
      displayText: displayText,
      mentions: mentions,
    );
  }

  /// 一张卡投给模型的文本：正文逐字，负面单独一段，末尾一行来源标记。
  ///
  /// 负面**不拼进正文**：skill 要求 `[STYLE SPEC]` / `[CHARACTER CARD]` 的正文
  /// 当固定规格逐字读，混进去会被当成规格的一部分。单独一段，模型才分得清
  /// "要什么"和"不要什么"；空负面不写这一段（与没有负面时的旧文本逐字一致）。
  ///
  /// 末尾的 `[卡片来源]` 说明这张卡取自应用内卡片库的发送时快照 —— 模型据此知道
  /// 不必再 `search_*` 核对"本机有没有存过这张卡"（见 [_composeOutgoingMessage]）。
  String _cardBlock({
    required String marker,
    required String negativeMarker,
    required String name,
    required String? prompt,
    required String? negative,
    required bool style,
  }) {
    final buffer = StringBuffer('$marker\n$name\n${prompt ?? ''}');
    final neg = (negative ?? '').trim();
    if (neg.isNotEmpty) {
      buffer.write('\n\n$negativeMarker\n$neg');
    }
    // 来源标记放在整段卡之后：卡正文（含负面）逐字不动，模型读到的是"这段从哪来的"。
    final kind = style ? '应用内画风卡' : '应用内角色卡';
    final search = style ? 'search_style_cards' : 'search_character_cards';
    buffer.write(
      '\n\n[卡片来源] $kind · 发送时快照'
      '（正文即卡片库里的当前版本，核对内容不必再调 $search）',
    );
    return buffer.toString();
  }

  /// 发送时把卡的可读字段抄一份（之后卡被改 / 删，弹窗里仍是当时那一版）。
  Map<String, dynamic> _cardSnapshot(CharacterCard card) => {
    'id': card.id,
    'name': card.name,
    'prompt': card.prompt,
    'negative': card.negative,
    'updatedAt': card.updatedAt,
    'examples': [
      for (final example in card.examples)
        {
          'id': example.id,
          'kind': example.kind.wire,
          'title': example.title,
          'originalName': example.originalName,
          'width': example.width,
          'height': example.height,
          'nsfw': example.nsfw,
          'fileUrl': example.fileUrl,
          'thumbUrl': example.thumbUrl,
        },
    ],
  };

  /// 菜单中列出的 skills：只列**可调用**且已启用的（`/` 表示显式调用）。
  List<AiSkill> get _slashMatches {
    final query = _slashQuery;
    if (query == null) return const [];
    final all = widget.store.skills
        .where((s) => s.enabled && s.userInvocable && s.validationError == null)
        .toList();
    if (query.isEmpty) return all;
    final q = query.toLowerCase();
    return all
        .where(
          (s) =>
              s.name.toLowerCase().contains(q) ||
              s.description.toLowerCase().contains(q),
        )
        .toList();
  }

  /// 把 `/xxx` 换成 `/skill 名 `，模型看到的就是这个 skill 名。
  void _insertSlash(AiSkill skill) {
    final text = widget.controller.text;
    final match = RegExp(r'(?:^|\s)/([^\s/]*)$').firstMatch(text);
    if (match == null) return;
    final slash = text.lastIndexOf('/');
    final next = '${text.substring(0, slash)}/${skill.name} ';
    widget.controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    setState(() {
      _slashQuery = null;
      // 与卡片面板互斥；插入 skill 之后也收起卡片面板（只留输入框）
      _cardsOpen = false;
    });
    widget.focusNode.requestFocus();
  }

  /// 键盘实际占的高度（逻辑像素）。
  ///
  /// ⚠ 不能用 `MediaQuery.viewInsetsOf(context).bottom`：`Scaffold` 的
  /// `resizeToAvoidBottomInset` 会把它消费掉，body 里读出来是 0 —— 真机实测
  /// 弹层仍按"全屏高度"排版，于是 `BOTTOM OVERFLOWED`。`View.viewInsets` 是
  /// 原始物理像素，不会被 Scaffold 改。
  double _keyboardInset(BuildContext context) {
    final view = View.of(context);
    final dpr = view.devicePixelRatio;
    if (dpr <= 0) return 0;
    return view.viewInsets.bottom / dpr;
  }

  /// 输入框最多能长几行：**输入区上限 - 已选卡片 - 底行**剩下多少算多少。
  ///
  /// 超过该行数时文本在输入框**内部**滚动。上方那些可以滚动的块（提示横幅 /
  /// 附件 / Skill 菜单 / 卡片面板）不占这里的预算 —— 它们由输入区外层的
  /// `SingleChildScrollView` 吸收，放不下时向上滚，不会把输入框和底行挤出去。
  int get _inputMaxLines {
    final cards =
        _characterCards.length +
        (_styleCard != null ? 1 : 0) +
        (_regularPreset != null ? 1 : 0) +
        (_galleryPicks.isNotEmpty ? 1 : 0);
    // 已选卡片改成**一行横向滚动**，所以只占一行的高度。
    final chips = cards == 0 ? 0.0 : 52.0;
    // 底行 76 + 卡片行 52 + 输入区上下留白 20 + 余量 20
    final reserved = 76.0 + chips + 20.0 + 20.0;
    final available = widget.maxHeight - reserved;
    final lines = (available / 32).floor();
    if (lines < 1) return 1;
    if (lines > 8) return 8;
    return lines;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final store = widget.store;
    final blockers = store.preflight?.blockers ?? const <String>[];
    final slashMatches = _slashMatches;
    // 输入框最多能长几行：**屏幕 - 键盘 - 已选卡片 - 底行** 里剩下的高度。
    // 这样键盘高度怎么变，输入区都不会顶到 AppBar 上；超出这个行数时
    // 文本在**输入框内部**滚动。
    final inputMax = _inputMaxLines;
    // 输入区的底盘取 [AppSurfaces.fill]，输入框自己取 [AppSurfaces.inputFill]：
    // 浅色下输入框是白底，描边沿用主题的 outline；深色下两者同档、主题不画线，
    // 所以这里补一条 `dividerColor`（与同一排 44 高的描边控件同一个色号）。
    final inputBorder = OutlineInputBorder(
      borderRadius: AppShapes.of(context).extraSmallRadius,
      borderSide: BorderSide(
        color:
            AppSurfaces.inputOutline(theme.colorScheme) ?? theme.dividerColor,
      ),
    );

    return Container(
      // 输入区是嵌在页面里的"底盘"（不是浮起来的卡片），走 fill 角色：
      // 浅色比页面深一档、深色比页面亮一档。
      // 不再直接写 `surfaceContainer`（那样浅色/深色各说各话）。
      color: AppSurfaces.fill(theme.colorScheme),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      // 内容超出上限时**整块向上滚**（`reverse` = 停在底部）：
      // 附件 / 提示横幅 / Skill 菜单 / 已选卡片再多，输入框与底行也始终贴着底部，
      // 不会被挤出屏外，也不会把外面的消息区顶掉。超过上限时向上拖才能看到附件，
      // 这是"内容真的放不下"时的兜底；正常数量下不会出现滚动。
      child: SingleChildScrollView(
        reverse: true,
        child: Column(
          // 输入区按内容取高（上限由页面那层 ConstrainedBox 给）：写成 max 会把
          // 上限当成实际高度，桌面端输入区一下吃掉 960px、消息区只剩一条缝。
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (store.notice != null)
              _Banner(
                text: store.notice!,
                icon: Icons.info_outline,
                onClose: store.clearNotice,
              ),
            if (store.error != null)
              _Banner(
                text: store.error!,
                icon: Icons.error_outline,
                // 操作类错误（启动 / 停止失败…）没有对应气泡，给一个关闭按钮：
                // 不许一条错误一直挂在输入框上方直到下次发送才消失。
                onClose: store.clearError,
              ),
            if (blockers.isNotEmpty)
              _Banner(
                text:
                    '附件未通过准入，发送会被阻断。\n${blockers.map((b) => '· $b').join('\n')}',
                icon: Icons.block,
                error: true,
                // 每一条都要用户自己处理，不能省略。
                maxLines: null,
              ),
            if (store.attachments.isNotEmpty || store.uploadingAttachments)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < store.attachments.length; i++)
                      _AttachmentTile(
                        key: ValueKey('attach-${store.attachments[i].id ?? i}'),
                        attachment: store.attachments[i],
                        // 图片给缩略图、视频给预览帧（后端同一张 /thumb 接口，抽不出来回 204）
                        thumbUrl: store.thumbUrlFor(store.attachments[i].id),
                        fileUrl: store.fileUrlFor(store.attachments[i].id),
                        blockers: store.preflight?.blockersAt(i) ?? const [],
                        onRemove: () => store.removeAttachmentAt(i),
                        // 工作流 JSON：像卡片一样点开就能进蓝图编辑。
                        onOpenWorkflow: store.attachments[i].isJson
                            ? () => openAttachmentWorkflow(
                                context,
                                widget.store,
                                attachmentId: store.attachments[i].id,
                                name: store.attachments[i].name,
                                fileUrl: store.fileUrlFor(
                                  store.attachments[i].id,
                                ),
                              )
                            : null,
                      ),
                    if (store.uploadingAttachments)
                      const SizedBox(
                        width: 92,
                        height: 92,
                        child: Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            // Skills 的 `/` 菜单（M5）：只列可见的几条，懒构建，点一条就写进输入框
            if (slashMatches.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: ConstrainedBox(
                  // 键盘弹起时窗口只剩一半：固定 180 会把输入区顶出屏幕
                  //（真机 2026-11-08 实测 `BOTTOM OVERFLOWED BY 17 PIXELS`）。
                  // 跟着可用高度收一收，最多仍是 180。
                  constraints: BoxConstraints(
                    maxHeight:
                        ((MediaQuery.sizeOf(context).height -
                                    _keyboardInset(context)) *
                                0.28)
                            .clamp(110.0, 180.0)
                            .toDouble(),
                  ),
                  // 底色必须由 Material 给：用 Container 的 decoration 会盖掉
                  // ListTile 的水波纹（Flutter 会直接抛断言）
                  child: Material(
                    // `/` 技能弹层：浮在输入区之上、可能压住任意内容，
                    // 与菜单同一档（raised + floatingBorder），不要自己叠 alpha。
                    color: AppSurfaces.raised(theme.colorScheme),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                      side: BorderSide(
                        color: AppSurfaces.floatingBorder(theme.colorScheme),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListView.builder(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      itemCount: slashMatches.length,
                      itemBuilder: (context, i) {
                        final skill = slashMatches[i];
                        return ListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          title: Text(
                            '/${skill.name}',
                            style: theme.textTheme.labelMedium,
                          ),
                          subtitle: Text(
                            skill.oneLine.isEmpty
                                ? skill.sourceLabel
                                : skill.oneLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall,
                          ),
                          trailing: _Badge(skill.sourceLabel),
                          onTap: () => _insertSlash(skill),
                        );
                      },
                    ),
                  ),
                ),
              ),
            // 卡片面板（角色卡 / 画风卡）：在输入框上方，和 `/` 菜单同一套位置。
            // 手机走底部弹层（见 `_openCards`），这里只剩电脑端的内嵌面板。
            if (_cardsOpen) _cardsPanel(theme),
            // 排队中的提问：生成时提交的问题在这里按顺序等，可以逐条「立即推送」。
            if (store.queuedMessages.isNotEmpty) _queuePanel(theme),
            // 排版：上一行整宽输入框，下一行 [附件] [模型选择] …… [发送]
            Shortcuts(
              // 回车 = 发送只在**电脑端**。手机软键盘的回车为 `TextInputAction.newline`，
              // 但个别输入法会将其作为原始 Enter 键事件上报 —— 在此绑定会直接发送。
              // 手机端不绑定，回车一律走输入框自身的换行行为。
              shortcuts:
                  (theme.platform == TargetPlatform.android ||
                      theme.platform == TargetPlatform.iOS)
                  ? const <ShortcutActivator, Intent>{}
                  : const {
                      SingleActivator(LogicalKeyboardKey.enter): _SendIntent(),
                    },
              child: Actions(
                actions: {
                  _SendIntent: CallbackAction<_SendIntent>(
                    onInvoke: (_) {
                      // `/` 菜单开着时回车不发送（否则会把半截 skill 名发出去）
                      if (_slashMatches.isNotEmpty) return null;
                      // 组字期间的判断在 `_submit()` 里（按钮也走同一条路）
                      _submit();
                      return null;
                    },
                  ),
                },
                child: Focus(
                  // Ctrl+V 粘贴附件。
                  //
                  // ⚠ 为什么把 handler 放在**这里**（紧贴 TextField 外面）：
                  // 按键是从焦点节点**往上冒泡**的，而"粘文本"是 `DefaultTextEditingShortcuts`
                  // 挂在很上面的 `Shortcuts` 里处理的。我的节点只要比它更靠近 TextField，
                  // 就一定能先看到 Ctrl+V。
                  //
                  // `canRequestFocus: false`：它只当"按键监听器"用，**不许抢文本框的焦点**。
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: _onComposerKey,
                  child: TextField(
                    controller: widget.controller,
                    focusNode: widget.focusNode,
                    // 行数上限按"屏幕 - 键盘 - 卡片 - 底行"现算（见 build 里的
                    // `inputMax`）；超出时文本在输入框**内部**滚动，不顶 AppBar。
                    minLines: inputMax >= 2 ? 2 : 1,
                    maxLines: inputMax,
                    textInputAction: TextInputAction.newline,
                    // ⚠ 右键「粘贴」必须换成我们自己的那条，否则它只读文本、
                    // 会把"文件路径"当内容贴进来（见 `_composerContextMenu`）
                    contextMenuBuilder: _composerContextMenu,
                    decoration: InputDecoration(
                      // 手机键盘的 Enter 就是换行，没有"Shift+Enter"这一说；
                      // 桌面才提示这套快捷键。
                      hintText: switch (defaultTargetPlatform) {
                        TargetPlatform.android || TargetPlatform.iOS =>
                          '描述你的生图需求。/ 可以调用 Skill，@ 可以插入角色卡（可多张）、画风卡、常规预设或画廊产物。',
                        _ => '描述你的生图需求。/ 可以调用 Skill，@ 可以插入角色卡（可多张）、画风卡、常规预设或画廊产物。Enter 发送，Shift+Enter 换行。',
                      },
                      border: inputBorder,
                      // 未聚焦时的边界：主题里的 `enabledBorder` 是 `BorderSide.none`
                      // （filled 变体靠底色分边界），在这个底盘上等于没有边界。
                      enabledBorder: inputBorder,
                      isDense: true,
                    ),
                  ),
                ),
              ),
            ),
            // 已选卡片放在**输入框下面**：输入区为"底部锚定 + 内部滚动"（reverse），
            // 放在输入框上方的 chip 会被长文本顶出可视区；放在下方则始终贴着
            // 底行，长文本只在输入框内部滚动。
            if (_characterCards.isNotEmpty ||
                _styleCard != null ||
                _regularPreset != null ||
                _galleryPicks.isNotEmpty)
              _cardChips(theme),
            const SizedBox(height: 8),
            // 底行排版约束：
            //   · **一行放不下时折行**，不使用横向滚动；
            //   · **操作控件靠左，发送靠右**；token 汇总**不在这排**（见下方 footer）。
            //
            //   ① token 汇总被挤没 + 发送按钮不贴右（2026-09-20）：汇总当时是 loose 的
            //      `Flexible`，用不满的那截空白落在**按钮右边**，按钮就不贴右；它和
            //      `Spacer` 还各占 1 flex，窗口一窄先被省略。→ 汇总固定占位（≤220，
            //      只因为自己太长才省略），发送放最后、不参与压缩。
            //   ② 控件显示不全（2026-09-20）：操作组曾经是"唯一的 `Expanded` + 横向
            //      滚动"，窄窗口下视口只剩 21px（内容 847px），权限档 / 模型选择被从
            //      **左边缘**裁掉。→ 换成折行。
            //   ③ 折行后的排版：将"附件(40) / 权限档(187) / 模型(296 撑满) / 思考(70)"直接折行，
            //      结果为**三行**、每行右侧大片空白、权限档单独位于第一行。
            //      原因是各控件的固有宽度相差一个数量级。→ 窄屏时这四项统一退为
            //      **等宽图标按钮**（各约 48px）：一行放得下则一行，放不下再折行，
            //      每行均为整齐的等宽图标。
            //
            //   ④ 整排靠右：窄屏该排此前为**一个 `Wrap(alignment: end)`**（四项控件 + 发送），
            //      整排一起靠右，"附件"左侧留出大片空白。→ 窄屏同样拆为 `Row`：
            //      左侧 `Expanded`（start 对齐）、右侧发送，见下方分支注释。
            //
            //   ⑤ token 汇总挪到输入区最底部（2026-11-19 用户定稿）：它夹在"操作控件"和
            //      "发送"中间时，既像操作项、又把按钮往左挤；统计是**纯展示信息**，
            //      放在这一块的最底部单独一行（见 [\_composerFooterSummary]）。
            //
            // 三档文字密度（按钮过小时难以点击，且不显示关键信息）：
            LayoutBuilder(
              builder: (context, rowConstraints) {
                final sending = store.sending;
                // 判档必须拿**整行**的宽度一起算：生成中右侧「停止 / 排队发送」
                // 也要按同一套压缩顺序参与（排在模型选择之后），不能先按文字
                // 宽度把它们摆上再让左侧挤到折行。
                final densities = _composerDensities(
                  rowConstraints.maxWidth,
                  badges: store.selectedModel?.modalities.length ?? 0,
                  modelName: store.selectedModel?.displayName ?? '未选择模型',
                  sending: sending,
                );
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // 操作组自己折行（宽裕时只占一行，不会把右边的发送顶出去）
                    Expanded(
                      child: sending
                          ? _composerSendingActions(densities)
                          : FilterChipRow(
                              key: const Key('ai-composer-actions'),
                              alignment: WrapAlignment.start,
                              // 四枚按钮的间距**只由这一个值决定**（各按钮自己不再带
                              // 左右 padding，见 `_PermissionPicker` 与 "+" 的注释）。
                              spacing: 6,
                              runSpacing: 6,
                              children: _composerActions(densities),
                            ),
                    ),
                    _sendButton(store, densities: densities),
                  ],
                );
              },
            ),
            // 本对话的 token 汇总：输入区**最底部**单独一行、贴右（见上面 ⑤）。
            ..._composerFooterSummary(store),
          ],
        ),
      ),
    );
  }

  /// 按**整行可用宽度**给底行各控件逐枚选档位；附件是固定的 44×44 方块，永远不压。
  ///
  /// # 为什么逐控件判、不再整组降一档
  ///
  /// 以前是**整组同时降档**：一个门限（645）卡住就把可压控件一起从全称压到短标签，
  /// 再窄一点一起退成图标。问题在于三枚操作控件的宽度差一个数量级 —— 权限档 189、
  /// 模型项 310、思考强度 70 —— 整组降档等于让最宽的那枚替其余两枚做决定：
  /// 窗口只是模型名那几十像素放不下，权限档就跟着丢了"（无需批准）"这半句，
  /// 思考强度也从"默认"变成一枚不带字的图标。
  ///
  /// 现在按**压缩顺序**逐枚判：
  ///
  ///   **权限项 → 思考强度 → 模型选择 → 排队发送 → 停止**
  ///
  /// 顺序的依据是"压掉之后还看得懂多少"：权限档的两档在 tooltip 与图标颜色里
  /// 还分得清；模型项一旦压成图标，界面上就再也看不出现在用的是哪个模型，
  /// 所以排在发送组之前。生成中的两枚发送按钮也参与同一套循环：
  /// 「排队发送」先走 `排队发送 → 排队 → 图标`，然后才轮到「停止」走 `停止 → 图标`；
  /// 它们都排在模型选择后面，信息能留则留。
  ///
  /// # 宽度怎么估
  ///
  /// 判档用的是**真实字形**估出来的宽度（各个 `_*Width` 常量里写明了加法），
  /// 不是 `flutter test` 的 Ahem 宽度：Ahem 每个字符都是 1em，中文比真实字体宽近一半。
  /// 拿 Ahem 当判据会让"放不下"提前半个窗口出现 —— 960 宽就判成放不下，
  /// 而用户屏幕上明明还空着一大截。
  ///
  /// 判档用**整行**的宽度：生成中右侧「停止 / 排队发送」也是变量，
  /// 必须先和左侧一起算完再摆，否则一侧收窄只会把另一侧挤到折行。
  /// 固定占位（附件、操作组内间距、未生成时的「发送」按钮 / 生成中发送组内的间距）
  /// 先扣掉，剩下的宽度由各步骤按压缩顺序分。
  /// ⚠ 常量要跟着**实测**走：判据错一点，表现就是"某个宽度下界面突然换了个样子"，
  /// 而单测只看一个宽度时抓不到。
  static _ComposerDensities _composerDensities(
    double rowWidth, {
    required int badges,
    required String modelName,
    bool sending = false,
  }) {
    // 各控件"三种密度 → 宽度"，按**压缩顺序**排：权限 → 思考 → 模型 →
    // 排队发送 → 停止。后两枚只在生成中出现。
    final modelShort = _modelShortWidth(modelName);
    final steps = <(double, double, double)>[
      (_permissionFullWidth, _permissionShortWidth, _iconOnlyWidth),
      (_effortFullWidth, _effortShortWidth, _iconOnlyWidth),
      (modelShort + _badgeWidth * badges, modelShort, _iconOnlyWidth),
      if (sending)
        (_queueSendFullWidth, _queueSendShortWidth, _sendIconOnlyWidth),
      if (sending) (_stopFullWidth, _stopFullWidth, _sendIconOnlyWidth),
    ];
    final densities = <_ComposerDensity>[
      for (var i = 0; i < steps.length; i++) _ComposerDensity.full,
    ];
    // 固定占位先扣掉，剩下的才是各步骤能分的。
    final fixed =
        _composerFixedWidth + (sending ? _sendGroupGap : _idleSendButtonWidth);
    final budget = rowWidth - fixed;

    // 从第一枚开始，逐枚问"现在这排整体放得下吗"。放不下就把**当前最靠前还能降的
    // 那一枚**降一档，然后整体重算 —— 它一降，后面几枚可能又放得下了（连锁效应）。
    // 一直降到某一刻整体放得下，或所有步骤都到了图标档（那就折行，`Wrap` 兜底）。
    // 降档只会变窄，所以一定收敛。
    double usedBy(_ComposerDensity density, (double, double, double) step) =>
        density == _ComposerDensity.full
        ? step.$1
        : density == _ComposerDensity.short
        ? step.$2
        : step.$3;
    while (true) {
      var total = 0.0;
      for (var j = 0; j < steps.length; j++) {
        total += usedBy(densities[j], steps[j]);
      }
      if (total <= budget) break;
      final demotable = densities.indexWhere((d) => d != _ComposerDensity.icon);
      if (demotable < 0) break; // 所有步骤都到图标档了：只能折行
      densities[demotable] = densities[demotable] == _ComposerDensity.full
          ? _ComposerDensity.short
          : _ComposerDensity.icon;
    }
    return _ComposerDensities(
      permission: densities[0],
      effort: densities[1],
      model: densities[2],
      queueSend: sending ? densities[3] : _ComposerDensity.icon,
      stop: sending ? densities[4] : _ComposerDensity.icon,
    );
  }

  /// 纯图标档一枚控件的估算宽度（判密度时用）。
  ///
  /// 只用于**判档**，不用于排版：实测图标档的三枚是 40（模型、思考强度）到 42（权限档，
  /// 它比另两枚多一条描边、图标也宽两像素）。这里取 48 是为了让 320 宽那一档有富余 ——
  /// 这一档本来就是"窗口已经窄到不能再窄"的形态，估宽宁可偏大。
  static const double _iconOnlyWidth = 48;

  /// 底行里**不随左右控件密度变**的固定占位：附件 44 + 操作组内三枚之间的间距
  /// 3×6 = 18。未生成时的「发送」按钮宽度、生成中发送组里的间距在判档时另外扣。
  ///
  /// 判密度时先把它从可用宽度里扣掉，剩下的才是各步骤**文字本身**能分的。
  /// 以前按"三枚内容的总宽"直接比可用宽度，等于把间距与附件当成空气：
  /// 320 宽时可用只有 201，却判成"放得下 189 的全称"，四枚当场挤成两行
  /// （2026-12-12 改逐控件判宽时测出来的）。余量不在这里加，各自加在
  /// 对应的 `_*Width` 里 —— 混在一处就分不清是谁把那一行撑出去的。
  static const double _composerFixedWidth = 44 + 6 * 3;

  /// 未生成时右侧「发送」按钮的估算宽度（与「停止」同为两个字 + 图标）。
  static const double _idleSendButtonWidth = 94;

  /// 生成中「停止」与「排队发送」之间的间距。
  static const double _sendGroupGap = 8;

  /// 发送组纯图标档（44×44）的宽度。
  static const double _sendIconOnlyWidth = 44;

  /// 「排队发送」全称 /「排队」短标签的估算宽度：
  /// 内边距约 40 + 图标 18 + 间距 8 + 四个 / 两个汉字。
  static const double _queueSendFullWidth = 122;
  static const double _queueSendShortWidth = 94;

  /// 「停止」的宽度（两个字；再压就只剩图标，没有更短的词）。
  static const double _stopFullWidth = 94;

  /// 权限档全称「自动允许（无需批准）」。
  ///
  /// 按**真实字形**估：内外边距 20 + 图标 18 + 间距 6 + 9 个字（108）+ 箭头 18 + 描边 2。
  /// Ahem 那种"每个汉字 1em"的上界量出来是 189，比真实字形宽一半 —— 用它做判据，
  /// 960 缩到 460 都还判成"全称放得下"，把该让的位置全占着（2026-12-12 实测）。
  static const double _permissionFullWidth = 172;

  /// 权限档短标签「自动」/「询问」：内外边距 20 + 图标 18 + 间距 6 + 2 个字 24
  /// + 箭头 18 + 描边 2。
  ///
  /// 真实字体里两个汉字约 24 宽；Ahem 下是 36（实测整枚 93）。判档按真实字形，
  /// 因为它要回答的是"用户屏幕上排不排得下"，不是"测试字体里排不排得下"。
  static const double _permissionShortWidth = 88;

  /// 模型名一个宽度单元的实测值（12 号字，逻辑像素）。
  ///
  /// 一个单元 = 一个拉丁字符的宽度。按 12 号无衬线体的实测量校准：
  /// 「DeepSeek V4.1 Flash」20 个单元；字间距 0.5 已含在这个值里。
  /// 换字体或换字号要重新量：判档错 10%，底行就会多折一行。
  static const double _nameUnit = 6.2;

  /// 思考强度全称（`思考强度` / `不支持思考` 这类最长的那一档）。
  ///
  /// 按真实字形估：内外边距 20 + 图标 18 + 间距 5 + 4 个字（48）+ 箭头 6 ≈ 97，
  /// 取 89（三到四个汉字在 12 号字下约 36~48，箭头与描边占掉其余）。
  /// ⚠ `不支持思考` 与短标签 `不支持` 在这一档几乎一样宽 —— 压掉的是 tooltip 里
  /// 的解释，不是按钮。真放不下时这一枚只能直接落到图标档。
  static const double _effortFullWidth = 89;

  /// 思考强度短标签（`思考` / `不支持`）。
  ///
  /// ⚠ 它**不比全称窄**：`不支持` 与 `不支持思考` 量主句只差两个字，而代出的档位名
  /// 也在按钮上，所以这一档压掉的是 tooltip 里的说明，不是按钮宽度。
  /// 判档逻辑要求 `short < full`（否则"短标签档"会被当成更省的一档，反而先被选中），
  /// 所以这里取比全称小 1；真放不下时它仍会落到图标档。
  static const double _effortShortWidth = _effortFullWidth - 1;

  /// 模型项短标签：图标 18 + 间距 6 + 名字 + 箭头 18 + 内边距 20。
  ///
  /// 名字宽度**按字符类型估**（见 [_modelNameWidth]），不按上限 [maxNameWidth] 估：
  /// 上限估法会让最坏情况（20 个汉字）永远判成"放不下"，模型名在正常宽度下也被压成图标。
  /// 能不能排下要看这个名字本身，不是看最长的那个可能存在的名字。
  static double _modelShortWidth(String name) {
    const chrome = 18 + 6 + 2 + 18 + 20; // 图标 + 间距 + 左右各 1 的描边 + 箭头 + 内边距
    // 再加 10 的余量：估宽与真实排版会差几个像素（字体、字距、四舍五入），
    // 差 1 像素就是一行折成两行。
    return chrome + 10 + _modelNameWidth(name);
  }

  /// 模型名的估算宽度（逻辑像素，12 号字），**最多 160**。
  ///
  /// 每个拉丁字符算 [_nameUnit] 个单元，汉字与全角字符算 1.875 个（≈ 12 像素）。
  /// （Ahem 那种"每字符 1em"的上界会把「DeepSeek V4.1 Flash」量成 237，
  /// 实际只有约 125 —— 用上界做判据，模型名永远被判成放不下。）
  ///
  /// 上限 160 是个经验值：再长的名字在底行上本来就会被省略号截断，
  /// 按名字全长去估，一个 20 字的模型名就能把底行判成"放不下"。
  ///
  /// 不在这里 `TextPainter` 现量：判档在 `LayoutBuilder` 里跑，而字体在首帧可能还没
  /// 就绪 —— 量出来的值会随加载时机跳变（实测同一个名字一会儿 125、一会儿 300），
  /// 界面就在"模型名在"与"模型名没了"之间闪。
  static double _modelNameWidth(String name) {
    var units = 0.0;
    for (final rune in name.runes) {
      units += _isWideRune(rune) ? 1.875 : 1.0;
    }
    return (units * _nameUnit).clamp(0, 160);
  }

  /// 是不是东亚全角字符（汉字、假名、全角标点）。判据与字体无关，只看码位区间。
  static bool _isWideRune(int code) =>
      (code >= 0x1100 && code <= 0x115F) || // 谚文字母
      (code >= 0x2E80 && code <= 0xA4CF) || // 中日韩部首、假名、汉字
      (code >= 0xAC00 && code <= 0xD7A3) || // 谚文音节
      (code >= 0xF900 && code <= 0xFAFF) || // 兼容汉字
      (code >= 0xFE30 && code <= 0xFE4F) || // 兼容形式
      (code >= 0xFF00 && code <= 0xFF60) || // 全角 ASCII
      (code >= 0xFFE0 && code <= 0xFFE6);

  /// 每枚能力徽标占的宽度（实测 39，取 40 留余量）。
  ///
  /// 徽标只在模型项给全称档时画；位置不够时先不画徽标 —— 它只是"能力缩写"，
  /// tooltip 里一直有全称。
  static const double _badgeWidth = 40;

  /// 输入区底行的操作控件（不含发送）。
  ///
  /// 顺序：附件 → 权限档 → 模型选择 → 思考强度。
  ///
  /// [densities] 是**每枚控件各自的**文字密度（见 [_composerDensities]）：
  /// 窗口变窄时按 权限 → 思考 → 模型 → 排队发送 → 停止 的顺序压。
  List<Widget> _composerActions(
    _ComposerDensities densities, {
    bool shrinkModel = false,
  }) {
    return [
      // 附件 + 卡片合并为一个 "+" 菜单（320~720 宽时底行已有 4 个状态控件 + 发送，
      // 增加第 5 个会导致折行 / 挤压）。
      // 合并后底行仍为 4 个，入口位于最左；键盘路径另保留直接输入 `@`。
      AppMenuButton<String>(
        onSelected: (v) {
          if (v == 'attach') _pickFiles();
          if (v == 'camera') _takePhoto();
          if (v == 'cards') _openCards();
          if (v == 'presets') _openCards(preset: true);
          if (v == 'gallery') _openCards(gallery: true);
          if (v == 'sheet') _startCardFromSheet();
          if (v == 'workflow') widget.onPickWorkflow?.call();
        },
        options: [
          const MenuOption(
            value: 'attach',
            icon: Icons.attach_file,
            label: '添加附件',
          ),
          // 手机：直接拍一张（相机 → 缓存 → 同名上传链路；桌面没有这条）。
          if (PhotoCapture.supported)
            const MenuOption(
              value: 'camera',
              icon: Icons.photo_camera_outlined,
              label: '拍一张照片',
            ),
          // 「选择现有工作流」从顶栏搬到这里（2026-11-05 顶栏精简）。
          // 只有桌面后端才有 ComfyUI 工作流库；手机上给了也没东西可选。
          if (widget.onPickWorkflow != null)
            const MenuOption(
              value: 'workflow',
              icon: Icons.account_tree_outlined,
              label: '选择现有工作流…',
              dividerBefore: true,
            ),
          // 卡片库走桌面后端的表：**手机也能用**（连的就是桌面，`listCharacterCards`
          // 本来就是 HTTP）—— 以前这里按 `isLocal` 藏掉，手机上 `+` 菜单里根本没有
          // 卡片入口，只有打 `@` 才进得去（2026-11-08 真机发现）。
          const MenuOption(
            value: 'cards',
            icon: Icons.alternate_email,
            label: '角色卡 / 画风卡…',
            dividerBefore: true,
          ),
          const MenuOption(
            value: 'presets',
            icon: Icons.text_snippet_outlined,
            label: '常规预设…',
          ),
          const MenuOption(
            value: 'gallery',
            icon: Icons.photo_library_outlined,
            label: '画廊产物…',
          ),
          // 从设定图建卡（2026-11-04）：选图 → 新会话 → AI 逐部位带图来问。
          // 2026-11-15 起手机也能走：本地模型问完后用 `save_character_card` 写桌面卡片库。
          const MenuOption(
            value: 'sheet',
            icon: Icons.badge_outlined,
            label: '从设定图生成角色卡…',
          ),
        ],
        // 与右边三枚一样是 44×44 的描边方块：图标按钮光秃秃地待在一排
        // 描边按钮最左边时，它自带的 10px 内边距会让"+"离下一枚明显更远
        // （尺寸不统一）。统一外形后，间距只由
        // `FilterChipRow.spacing` 一个值决定。
        button: (context, controller, isOpen) => Tooltip(
          message: '添加附件 / 插入卡片、预设或画廊产物（@）',
          child: AppPressable(
            key: const Key('ai-composer-attach'),
            borderRadius: BorderRadius.circular(8),
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                border: Border.all(color: Theme.of(context).dividerColor),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.add, size: 22),
            ),
          ),
        ),
      ),
      // 权限档：位于附件按钮与模型选择之间
      _PermissionPicker(store: widget.store, density: densities.permission),
      // 模型项是操作控件里**最后被压**的那一枚：它给全称档时才画能力徽标；
      // 生成中的「排队发送 / 停止」排在它后面（见 [_composerDensities] 的压缩顺序）。
      _ModelPicker(
        store: widget.store,
        density: densities.model,
        showBadges: densities.model == _ComposerDensity.full,
        shrinkToFit: shrinkModel,
      ),
      _EffortPicker(store: widget.store, density: densities.effort),
    ];
  }

  /// 生成中底行操作组：**固定一行，不再使用 `Wrap`**。
  ///
  /// 密度由 [_composerDensities] 按整行宽度统一判好；但如果运行时字体的模型名
  /// 比估算略宽，`Wrap` 会先折成两行。这里把模型选择设为可收缩的一枚：
  /// 放不下时先省略模型名的后半段（仍比「排队 / 停止」先让位），保证整排不折行。
  Widget _composerSendingActions(_ComposerDensities densities) {
    final actions = _composerActions(densities, shrinkModel: true);
    const gap = SizedBox(width: 6);
    return Row(
      key: const Key('ai-composer-actions'),
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        actions[0],
        gap,
        actions[1],
        gap,
        Flexible(child: actions[2]),
        gap,
        actions[3],
      ],
    );
  }

  /// 卡片面板：搜索 + 角色卡 / 画风卡 / 常规预设 / 画廊产物页签 + 列表。
  ///
  /// 位置与 `/` 菜单一致（输入框上方），不铺遮罩：同一条理由 —— 弹出层不该吃掉
  /// 整页的滚轮 / 拖动（`AppMenuButton` 那条约定的同源问题）。
  Widget _cardsPanel(ThemeData theme) {
    final presetsTab = _presetsTab;
    final galleryTab = _galleryTab;
    final cardsStyled = _cardsStyled;
    final cards = cardsStyled ? _styles : _characters;
    final query = _cardQuery.trim().toLowerCase();
    // 按空白分词：输入 "波普 平涂" 时两段都要命中，而不是拿整串去 contains
    //（整串 contains 在词之间隔了空格时永远查不到）。
    final tokens = query.isEmpty
        ? const <String>[]
        : query.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final shown = tokens.isEmpty
        ? cards
        : cards.where((c) {
            final haystack = '${c.name} ${c.prompt ?? ''} ${c.negative ?? ''}'
                .toLowerCase();
            return tokens.every((token) => haystack.contains(token));
          }).toList();
    final shownPresets = tokens.isEmpty
        ? _presets
        : _presets.where((p) {
            final haystack =
                '${p.title} ${p.positivePrompt} ${p.negativePrompt ?? ''} '
                        '${p.checkpoint ?? ''}'
                    .toLowerCase();
            return tokens.every((token) => haystack.contains(token));
          }).toList();
    final shownGallery = tokens.isEmpty
        ? _galleryResults
        : _galleryResults.where((media) {
            final haystack =
                '${media.title} ${media.originalName} ${media.notes ?? ''} '
                        '${media.promptTitle ?? ''} '
                        '${media.promptPositive ?? ''} '
                        '${media.promptNegative ?? ''}'
                    .toLowerCase();
            return tokens.every((token) => haystack.contains(token));
          }).toList();
    final panelBorder = AppSurfaces.raisedBorder(theme.colorScheme);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        // 浮在输入区上方的预设 / 技能面板：与卡片、对话框同一档（raised）。
        // 以前写死 `High` + 一圈描边 —— 浅色下 High 比输入区底盘还深，
        // "浮起来"反了；描边在深色下又与"色差够就不画线"的规则相抵。
        color: AppSurfaces.raised(theme.colorScheme),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: panelBorder == null
              ? BorderSide.none
              : BorderSide(color: panelBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          // 手机上按"可用高度"给（键盘弹起时收、收起时放大；打开面板时我们
          // 已经把键盘收掉了，所以这里通常拿到的是整屏）；电脑端没有虚拟键盘
          // 那套问题，固定给一个舒服的高度。
          height:
              (theme.platform == TargetPlatform.android ||
                  theme.platform == TargetPlatform.iOS)
              ? ((MediaQuery.sizeOf(context).height - _keyboardInset(context)) *
                        0.46)
                    .clamp(220.0, 360.0)
                    .toDouble()
              : 260.0,
          child: Column(
            children: [
              Row(
                children: [
                  _cardsTab(
                    theme,
                    '角色卡',
                    !presetsTab && !galleryTab && !cardsStyled,
                    () {
                      setState(() {
                        _presetsTab = false;
                        _galleryTab = false;
                        _cardsStyled = false;
                        _cardQuery = '';
                        _cardSearch.clear();
                      });
                    },
                  ),
                  _cardsTab(
                    theme,
                    '画风卡',
                    !presetsTab && !galleryTab && cardsStyled,
                    () {
                      setState(() {
                        _presetsTab = false;
                        _galleryTab = false;
                        _cardsStyled = true;
                        _cardQuery = '';
                        _cardSearch.clear();
                      });
                    },
                  ),
                  _cardsTab(theme, '常规预设', presetsTab, () {
                    setState(() {
                      _presetsTab = true;
                      _galleryTab = false;
                      _cardsStyled = false;
                      _cardQuery = '';
                      _cardSearch.clear();
                    });
                    unawaited(_ensurePresets(refresh: true));
                  }),
                  _cardsTab(theme, '画廊产物', galleryTab, () {
                    setState(() {
                      _presetsTab = false;
                      _galleryTab = true;
                      _cardsStyled = false;
                      _cardQuery = '';
                      _cardSearch.clear();
                    });
                    unawaited(_loadGallery(query: ''));
                  }),
                  const Spacer(),
                  // 多选时把"已经选了几张"说清楚（面板不会自动收起）。
                  if (presetsTab && _regularPreset != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        '预设 1 条',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    )
                  else if (galleryTab && _galleryPicks.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        '画廊产物 ${_galleryPicks.length} 条',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    )
                  else if (!presetsTab &&
                      !galleryTab &&
                      _characterCards.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        '角色卡 ${_characterCards.length} 张',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                  if (_cardsLoading || _presetsLoading || _galleryLoading)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  IconButton(
                    tooltip: '收起卡片面板',
                    onPressed: _closeCards,
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                child: TextField(
                  controller: _cardSearch,
                  style: theme.textTheme.bodySmall,
                  decoration: InputDecoration(
                    isDense: true,
                    // 手机上这个框原来又高又宽，把整个面板吃掉一大截
                    //（搜索框占用空间过大）。
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    prefixIcon: const Icon(Icons.search, size: 16),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    hintText: galleryTab
                        ? '搜画廊产物标题 / 文件名 / 提示词'
                        : presetsTab
                        ? '搜预设标题 / 正文 / 底模'
                        : '搜卡片名 / 正文',
                    hintStyle: theme.textTheme.bodySmall,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: _onCardQueryChanged,
                ),
              ),
              Expanded(
                child: galleryTab
                    ? _galleryBody(theme, shownGallery)
                    : presetsTab
                    ? _presetsBody(theme, shownPresets)
                    : _cardsBody(theme, shown),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 常规预设列表（`@` 面板第三页签）。
  Widget _presetsBody(ThemeData theme, List<Prompt> shown) {
    if (_presetsError != null) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          _presetsError!,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      );
    }
    if (_presetsLoading) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (shown.isEmpty) {
      return Center(
        child: Text(
          _cardQuery.trim().isEmpty ? '还没有常规预设，去「预设库 → 常规预设」新建一条。' : '没有匹配的预设',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: shown.length,
      itemBuilder: (context, i) {
        final preset = shown[i];
        final selected = _regularPreset?.id == preset.id;
        return ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          leading: Icon(
            preset.locked ? Icons.lock_outline : Icons.lock_open_outlined,
            size: 18,
          ),
          title: Text(
            preset.title.isEmpty ? '未命名预设' : preset.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium,
          ),
          subtitle: Text(
            [
              preset.kind.label,
              if (preset.hasWorkflow) '有工作流',
              if (preset.locked) 'AI 只读' else 'AI 可编辑',
              preset.positivePrompt,
            ].join(' · ').replaceAll('\n', ' '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall,
          ),
          trailing: selected
              ? Icon(Icons.check, size: 18, color: theme.colorScheme.primary)
              : null,
          onTap: () => _chooseRegularPreset(preset),
        );
      },
    );
  }

  /// 画廊产物列表（`@` 面板第四页签）。
  Widget _galleryBody(ThemeData theme, List<MediaAsset> shown) {
    if (_galleryError != null) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          _galleryError!,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      );
    }
    if (_galleryLoading) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (shown.isEmpty) {
      return Center(
        child: Text(
          _cardQuery.trim().isEmpty ? '画廊里还没有已登记的产物。' : '没有匹配的画廊产物',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: shown.length,
      itemBuilder: (context, i) {
        final media = shown[i];
        final selected = _galleryPicks.any((item) => item.id == media.id);
        final size = media.width != null && media.height != null
            ? ' · ${media.width}×${media.height}'
            : '';
        final original = media.originalName.trim();
        final subtitle = [
          '${media.kind.label}$size',
          if (original.isNotEmpty) original,
        ].join(' · ');
        final preview = _exampleFromMediaAsset(media, widget.store);
        return _AiPickerListRow(
          title: galleryMediaMentionName(media),
          subtitle: subtitle,
          titleStyle: theme.textTheme.labelMedium,
          subtitleStyle: theme.textTheme.labelSmall,
          examples: [preview],
          examplesKey: 'gallery-preview-${media.id}',
          previewKeyOf: (data, _) => ValueKey('gallery-preview-${data.id}'),
          previewFrameKeyOf: (data, _) =>
              ValueKey('gallery-preview-frame-${data.id}'),
          previewMaxWidth: 88,
          previewMaxHeight: 44,
          padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          selected: selected,
          onTap: () => _chooseGallery(media),
        );
      },
    );
  }

  Widget _cardsTab(
    ThemeData theme,
    String label,
    bool selected,
    VoidCallback onTap,
  ) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      foregroundColor: selected
          ? theme.colorScheme.primary
          : theme.colorScheme.outline,
      textStyle: theme.textTheme.labelMedium,
    ),
    child: Text(label),
  );

  Widget _cardsBody(ThemeData theme, List<CharacterCard> shown) {
    if (_cardsError != null) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          _cardsError!,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      );
    }
    if (_cardsLoading) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (shown.isEmpty) {
      return Center(
        child: Text(
          _cardQuery.trim().isEmpty
              ? '还没有${_cardsStyled ? '画风卡' : '角色卡'}，去「预设库 → 卡片库」新建一张。'
              : '没有匹配的卡片',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: shown.length,
      itemBuilder: (context, i) {
        final card = shown[i];
        // 角色卡是多选：只要在选中列表里就算选中（不按对象身份，按 id —— 同一次
        // 打开面板里列表可能重建过）。
        final selected = _cardsStyled
            ? identical(card, _styleCard)
            : _characterCards.any((c) => c.id == card.id);
        final examples = _examplesFromCard(card.examples, widget.store);
        final icon = Icon(
          _cardsStyled ? Icons.palette_outlined : Icons.badge_outlined,
          size: 18,
        );
        if (examples.isNotEmpty) {
          // 有示例图的卡：列表项本身就把示例图铺出来（不是只有点进详情才看得到）。
          return _AiPickerListRow(
            key: ValueKey('card-picker-row-${card.id}'),
            leading: icon,
            title: card.name,
            subtitle: (card.prompt ?? '（正面提示词还空着）').replaceAll('\n', ' '),
            titleStyle: theme.textTheme.labelMedium,
            subtitleStyle: theme.textTheme.labelSmall,
            examples: examples,
            examplesKey: 'card-example-${card.id}',
            selected: selected,
            onTap: () => _chooseCard(card),
            padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
            previewMaxWidth: 120,
            previewMaxHeight: 56,
          );
        }
        return ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          leading: icon,
          title: Text(
            card.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium,
          ),
          subtitle: Text(
            (card.prompt ?? '（正面提示词还空着）').replaceAll('\n', ' '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall,
          ),
          trailing: selected
              ? Icon(Icons.check, size: 18, color: theme.colorScheme.primary)
              : null,
          onTap: () => _chooseCard(card),
        );
      },
    );
  }

  /// 已选中的卡：输入框下方一排 chip，点 × 取消（角色卡一张一个 chip）。
  ///
  /// **一行横向滚动**，不折行：卡片多、名字长时，折行会把输入框往上顶掉；
  /// 横向滚动下它永远只占一行，行高预算（见 `_inputMaxLines`）也就是定值。
  Widget _cardChips(ThemeData theme) {
    final chips = <Widget>[
      if (_regularPreset != null)
        InputChip(
          key: ValueKey('regular-preset-chip-${_regularPreset!.id}'),
          avatar: Icon(
            _regularPreset!.locked
                ? Icons.lock_outline
                : Icons.lock_open_outlined,
            size: 16,
            color: theme.colorScheme.primary,
          ),
          label: Text(
            '预设 · ${_regularPreset!.title.isEmpty ? '未命名' : _regularPreset!.title}'
            '（${_regularPresetUse?.label ?? ''}）',
            style: theme.textTheme.labelSmall,
          ),
          visualDensity: VisualDensity.compact,
          onPressed: () => _showPresetMentionDetail(
            _regularPreset!,
            _regularPresetUse ?? RegularPresetUse.promptOnly,
          ),
          onDeleted: () => setState(() {
            _regularPreset = null;
            _regularPresetUse = null;
          }),
        ),
      if (_styleCard != null)
        InputChip(
          avatar: Icon(
            Icons.palette_outlined,
            size: 16,
            color: theme.colorScheme.primary,
          ),
          label: Text(
            '画风卡 · ${_styleCard!.name}',
            style: theme.textTheme.labelSmall,
          ),
          visualDensity: VisualDensity.compact,
          // 点 chip 看这张卡的正文（只读）—— 选中的卡是"发出去的样子"，
          // 改它要去卡片库，所以这里只给看。
          onPressed: () => _showCardDetail(
            title: '画风卡 · ${_styleCard!.name}',
            prompt: _styleCard!.prompt ?? '',
            negative: _styleCard!.negative,
            examples: _styleCard!.examples,
          ),
          onDeleted: () => setState(() => _styleCard = null),
        ),
      for (final card in _characterCards)
        InputChip(
          key: ValueKey('character-card-chip-${card.id}'),
          avatar: Icon(
            Icons.badge_outlined,
            size: 16,
            color: theme.colorScheme.primary,
          ),
          label: Text('角色卡 · ${card.name}', style: theme.textTheme.labelSmall),
          visualDensity: VisualDensity.compact,
          onPressed: () => _showCardDetail(
            title: '角色卡 · ${card.name}',
            prompt: card.prompt ?? '',
            negative: card.negative,
            examples: card.examples,
          ),
          onDeleted: () => setState(
            () => _characterCards.removeWhere((c) => c.id == card.id),
          ),
        ),
      for (final media in _galleryPicks)
        InputChip(
          key: ValueKey('gallery-media-chip-${media.id}'),
          avatar: Icon(
            Icons.photo_library_outlined,
            size: 16,
            color: theme.colorScheme.primary,
          ),
          label: Text(
            '画廊产物 · ${galleryMediaMentionName(media)}',
            style: theme.textTheme.labelSmall,
          ),
          visualDensity: VisualDensity.compact,
          onPressed: () => unawaited(
            showGalleryMediaMentionDialog(
              context,
              store: widget.store,
              snapshot: galleryMediaMentionSnapshot(media),
            ),
          ),
          onDeleted: () => setState(
            () => _galleryPicks.removeWhere((m) => m.id == media.id),
          ),
        ),
    ];
    if (chips.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < chips.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              chips[i],
            ],
          ],
        ),
      ),
    );
  }

  /// 点已选卡片 → **只读**详情弹窗（正面 / 负面提示词原样，可选中复制）。
  void _showCardDetail({
    required String title,
    required String prompt,
    String? negative,
    List<MediaAsset> examples = const [],
  }) {
    final previews = _examplesFromCard(examples, widget.store);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (previews.isNotEmpty) ...[
                  _AiMediaExampleWrap(
                    examples: previews,
                    maxWidth: 500,
                    maxHeight: 300,
                    large: true,
                    openPreviewOnTap: true,
                    keyPrefix: 'card-detail-example',
                  ),
                  const SizedBox(height: 12),
                ],
                Text('正面提示词', style: Theme.of(ctx).textTheme.labelMedium),
                const SizedBox(height: 4),
                SelectableText(prompt),
                if ((negative ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('负面提示词', style: Theme.of(ctx).textTheme.labelMedium),
                  const SizedBox(height: 4),
                  SelectableText(negative!),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 本对话的统计条：输入区最底部独立一行，不参与底行排版。
  ///
  /// 形态照 DSH composer dock：左边是「轮/步 + tok/s」与「总 token + 缓存命中」
  /// 两枚可点开的读数，右边是上下文占用环；每个按钮各自弹出详情面板。
  List<Widget> _composerFooterSummary(AiWorkspaceStore store) {
    if (store.usageSummary.isEmpty) return const [];
    return [
      const SizedBox(height: 4),
      AiComposerStats(
        key: const Key('ai-composer-stats'),
        summary: store.usageSummary,
      ),
    ];
  }

  /// 排队中的提问：一条一行，右侧「立即推送」/「移出队列」。
  ///
  /// 生成中提交的问题**不丢**、也不打断当前回答：它们按提交顺序排队，
  /// **它所属那条会话**的这一轮结束后自动接上。点「立即推送」会把那一条挪到队首，
  /// 并让那条会话的这一轮在**这一步结束**时收尾（还没执行的工具不执行，已经说完的话不截断）。
  Widget _queuePanel(ThemeData theme) {
    final store = widget.store;
    final items = store.queuedMessages;
    final railBorder = AppSurfaces.raisedBorder(theme.colorScheme);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: AppSurfaces.raised(theme.colorScheme),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: railBorder == null
              ? BorderSide.none
              : BorderSide(color: railBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 4, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.playlist_add_check_circle_outlined,
                    size: 16,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      // 只列**这条会话**排着的：别的会话正忙不该继续压着它（Run 按会话并发）。
                      '排队 ${items.length} 条'
                      '${store.sending ? '，当前这一轮结束后按顺序发送' : '，马上按顺序发送'}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const Key('ai-queue-clear'),
                    onPressed: store.clearQueue,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      minimumSize: const Size(0, 28),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('清空'),
                  ),
                ],
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 150),
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final item = items[index];
                    return Row(
                      key: ValueKey('ai-queue-${item.id}'),
                      children: [
                        SizedBox(
                          width: 18,
                          child: Text(
                            '${index + 1}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            item.preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        TextButton(
                          key: Key('ai-queue-edit-${item.id}'),
                          onPressed: () => _editQueued(item),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            minimumSize: const Size(0, 28),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('编辑'),
                        ),
                        TextButton(
                          key: Key('ai-queue-push-${item.id}'),
                          onPressed: () => store.pushQueuedNow(item.id),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            minimumSize: const Size(0, 28),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('立即推送'),
                        ),
                        IconButton(
                          tooltip: '移出队列',
                          iconSize: 16,
                          visualDensity: VisualDensity.compact,
                          onPressed: () => store.removeQueued(item.id),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 编辑一条还没发出去的排队提问：只改用户看得见的那段正文，
  /// 卡片块 / 技能标记原样保留（它们也参与"模型看到什么"，不能在编辑里丢）。
  Future<void> _editQueued(AiQueuedMessage item) async {
    final edited = await showDialog<String>(
      context: context,
      builder: (_) => _EditQueuedDialog(initial: item.message.displayText),
    );
    if (edited == null || !mounted) return;
    widget.store.editQueuedMessage(
      item.id,
      _queuedMessageWithText(item, edited),
    );
  }

  /// 用编辑框里的正文重建一条排队提问，**保留原来的附件与卡片块**。
  static OutgoingMessage _queuedMessageWithText(
    AiQueuedMessage item,
    String edited,
  ) {
    final original = item.message;
    final blocks = original.mentions
        .map((mention) => mention.modelText)
        .whereType<String>()
        .toList();
    final skillOnly =
        blocks.isEmpty && original.mentions.any((m) => m.kind == 'skill');
    if (blocks.isEmpty && !skillOnly) {
      // 纯文本消息：输入框里是什么就是什么，不 trim（保留换行与首尾缩进）
      return OutgoingMessage(text: edited, displayText: edited);
    }
    final display = edited.trim();
    final text = blocks.isEmpty
        ? display
        : (display.isEmpty
              ? blocks.join('\n\n')
              : '${blocks.join('\n\n')}\n\n$display');
    return OutgoingMessage(
      text: text,
      displayText: display,
      mentions: original.mentions,
    );
  }

  static ButtonStyle _compactSendButtonStyle() => ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
    maximumSize: const WidgetStatePropertyAll(Size(44, 44)),
    padding: const WidgetStatePropertyAll(EdgeInsets.zero),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  Widget _sendButton(
    AiWorkspaceStore store, {
    required _ComposerDensities densities,
  }) {
    final sending = store.sending;
    final stopIconOnly = sending && densities.stop == _ComposerDensity.icon;
    final queueIconOnly =
        sending && densities.queueSend == _ComposerDensity.icon;
    // 短标签档：`排队发送` → `排队`；`停止` 没有更短的词（下一档就是图标）。
    final queueLabel = densities.queueSend == _ComposerDensity.full
        ? '排队发送'
        : '排队';
    final submitOnPressed = (store.canSend && !_wasComposing) ? _submit : null;
    final submitIcon = Icon(
      sending ? Icons.playlist_add : Icons.send,
      size: 18,
    );
    final submitLabel = queueIconOnly
        ? const SizedBox.shrink()
        : Text(sending ? queueLabel : '发送');
    // 组字（拼音还没上屏）期间不给发：这时候发出去的是半截拼音，
    // 而且"清空输入框"正好踩在 Windows 输入法回灌旧文本的触发点上。
    final submitTooltip = Tooltip(
      message: sending ? '这条会话正在回答：按发送会把它排进队列，等这一轮结束再发' : '发送这条提问',
      child: sending
          ? OutlinedButton.icon(
              key: const Key('ai-composer-submit'),
              onPressed: submitOnPressed,
              style: queueIconOnly ? _compactSendButtonStyle() : null,
              icon: submitIcon,
              label: submitLabel,
            )
          : FilledButton.icon(
              key: const Key('ai-composer-submit'),
              onPressed: submitOnPressed,
              icon: submitIcon,
              label: submitLabel,
            ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 生成中从左到右：排队发送（描边，次要动作）→ 停止（实心主色）。
        // 颜色与位置由用户 2026-12-20 定稿：两枚按钮交换位置的同时交换颜色。
        if (sending) ...[
          // 生成中也保留发送入口：它与「停止」是两件事，以前合并成一个按钮，
          // 于是"边生成边把新问题排上队"根本没有入口。
          //
          // ⚠ 判据是**当前这条会话**在不在跑（`store.sending` 只看当前会话）：
          // 别的会话在跑时，这一条会话照样能直接发送，不该把发送按钮变成"排队发送"。
          submitTooltip,
          const SizedBox(width: _sendGroupGap),
          Tooltip(
            message: '停止这一轮回答',
            child: FilledButton.icon(
              key: const Key('ai-composer-stop'),
              onPressed: () => store.stop(),
              style: stopIconOnly ? _compactSendButtonStyle() : null,
              icon: const Icon(Icons.stop, size: 18),
              label: stopIconOnly ? const SizedBox.shrink() : const Text('停止'),
            ),
          ),
        ] else
          submitTooltip,
      ],
    );
  }

  void _submit() {
    // 组字（拼音还没上屏）期间的回车是"选词 / 上屏"，不是发送（AIH-053）；
    // 按钮走同一条路，所以闸放在这里，两条入口都拦得住。
    if (_composing) return;
    // 选中的卡 / `/技能` 拼在正文前面（槽位标记逐字固定，卡正文不改）。
    final message = _composeOutgoingMessage(widget.controller.text);
    final sendable = widget.store.sendBlockReason() == null;
    widget.onSubmit(message);
    // 只有"真的会被发出去"才清掉卡片：被拒时（正在生成 / 附件还在上传）卡片要留着，
    // 不能因为按了一次回车就没了。
    if (sendable &&
        (_characterCards.isNotEmpty ||
            _styleCard != null ||
            _regularPreset != null ||
            _galleryPicks.isNotEmpty)) {
      _gallerySearchTimer?.cancel();
      setState(() {
        _characterCards.clear();
        _styleCard = null;
        _regularPreset = null;
        _regularPresetUse = null;
        _galleryPicks.clear();
        _cardsOpen = false;
      });
    }
  }

  /// 拍一张照片，走与相册**同一条**上传链路（类型识别、缩略图、准入都不另写）。
  Future<void> _takePhoto() async {
    try {
      final path = await PhotoCapture.capture();
      if (path == null || path.isEmpty) return;
      final prepared = await PhotoCapture.compressForUpload(path);
      await widget.store.attachFiles([
        (
          name: '照片-${DateTime.now().millisecondsSinceEpoch}.jpg',
          path: prepared,
        ),
      ]);
    } catch (e) {
      widget.store.notice = '拍照失败，$e';
    }
  }

  /// 大图上传前压一份副本；压缩失败 / 非图片原样返回（不因为压缩丢掉附件）。
  static Future<String> _preparedUploadPath(String name, String path) async {
    final lower = name.toLowerCase();
    final image =
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.heic') ||
        lower.endsWith('.heif');
    if (!image) return path;
    return PhotoCapture.compressForUpload(path);
  }

  Future<void> _pickFiles() async {
    // file_picker 12.x 起 pickFiles 是静态方法，直接返回 List<PlatformFile>
    final files = await FilePicker.pickFiles(dialogTitle: '选择要发给 AI 的附件');
    if (files.isEmpty) return;
    // 上传走"路径"：不让几十 MB 的图片进 Dart 堆；类型判定、缩略图与准入都在后端做（M3）
    final picked = <({String name, String path})>[];
    final missing = <String>[];
    for (final f in files) {
      final path = f.path;
      if (path == null || path.isEmpty) {
        missing.add(f.name);
      } else {
        picked.add((
          name: f.name,
          path: await _preparedUploadPath(f.name, path),
        ));
      }
    }
    if (missing.isNotEmpty) {
      widget.store.noteAttachmentsUnreadable(missing);
    }
    await widget.store.attachFiles(picked);
  }

  /// 「从设定图生成角色卡」：选一张设定图 → 开一条新会话 → 附上它并直接发问。
  ///
  /// 流程：不直接生成角色卡，而是**自上而下逐项确认不确定的部位**
  /// （题目带裁图、选项带候选 / 示例图）。此处只负责送入图片并发起，
  /// 具体提问方式由系统提示第 26 条约束。
  ///
  /// 手机本地 Run 也走这条：卡片由本地模型逐项问、最后经
  /// `save_character_card` 写到桌面卡片库；题目裁图仍用桌面的附件端点，
  /// 所以这条流程本身要求桌面在线（离线时选完图会在上传处如实失败）。
  Future<void> _startCardFromSheet() async {
    final files = await FilePicker.pickFiles(
      type: FileType.image,
      dialogTitle: '选择角色设定图',
    );
    if (files.isEmpty) return;
    final file = files.first;
    final path = file.path;
    if (path == null || path.isEmpty) {
      widget.store.noteAttachmentsUnreadable([file.name]);
      return;
    }
    // 设定图不该接在上一段聊天后面：当前会话非空就新开一条
    if (widget.store.messages.isNotEmpty) {
      await widget.store.newConversation();
    }
    await widget.store.attachFiles([(name: file.name, path: path)]);
    if (!mounted) return;
    // 上传失败时 store 已经写过 error / notice；这里不再发一条"没有图"的消息
    if (widget.store.attachments.isEmpty) return;
    await widget.onSubmit(OutgoingMessage.plain(_characterSheetPrompt));
  }

  /// `Ctrl+V`：剪贴板里是**文件**或**一张图**就吃成附件，都不是就把这次粘贴还回去。
  ///
  /// 输入框的右键菜单：把内置的「粘贴」换成**我们自己的**那条。
  ///
  /// ⚠ 为什么必须有它 —— **Ctrl+V 与右键「粘贴」是两条完全不同的路**：
  ///
  /// * `Ctrl+V` 被 [`_onComposerKey`] 拦下来，读剪贴板里的 `CF_HDROP` → 挂成附件；
  /// * 右键那条走 `EditableText` 内置的粘贴动作，**只读 `CF_UNICODETEXT`**。
  ///
  /// 偏偏 [`FileClipboard.writeFiles`] 为了让记事本 / 聊天框之类也能粘，
  /// **故意**额外写了一份文本兜底 —— 而那份文本就是**路径串本身**。
  /// 因此"复制文件后右键粘贴"得到的是文件路径。
  /// 换掉这一项之后，两条路都走同一个 `_pasteFilesOrText`：有文件 / 图挂附件、都没有才粘文本。
  Widget _composerContextMenu(BuildContext context, EditableTextState state) {
    final items = withReplacedPaste(state.contextMenuButtonItems, () {
      state.hideToolbar();
      unawaited(_pasteFilesOrText());
    });
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: items,
    );
  }

  /// 那条"原生通道没接上"的提示**只说一次**（别每次 Ctrl+V 都弹）。
  bool _clipboardNoticeShown = false;

  /// Ctrl+V 粘贴附件（含"截图 / 复制图片"两种来源）。
  ///
  /// # 为什么这里必须异步 + 自己兜底
  ///
  /// "剪贴板里有没有文件 / 图"要问原生（`FileClipboard`），而按键回调**是同步的**
  /// —— 没法 `await` 了再决定吃不吃这个事件。所以这里的做法是：
  /// **先把事件吃掉**，然后异步判；都不是就自己把文本粘进输入框。
  ///
  /// ⚠ 兜底步骤不可省略：不归还事件时，按 Ctrl+V 会**无法粘贴任何内容**
  /// （事件已被拦截，`DefaultTextEditingShortcuts` 无法处理）。
  KeyEventResult _onComposerKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (!FileClipboard.supported) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.keyV) {
      return KeyEventResult.ignored;
    }
    if (!HardwareKeyboard.instance.isControlPressed) {
      return KeyEventResult.ignored;
    }
    // 只认"纯 Ctrl+V"：Ctrl+Shift+V / Alt+V 有别的含义，别抢
    if (HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    unawaited(_pasteFilesOrText());
    return KeyEventResult.handled;
  }

  Future<void> _pasteFilesOrText() async {
    final paths = await FileClipboard.readFiles();
    if (!mounted) return;
    if (paths.isNotEmpty) {
      // 与"拖进来"共用同一条路（形状、去重、上限都一致）
      _attachDropped(paths);
      return;
    }
    // 不是文件 —— 再看是不是**一张图**（截图工具 / 浏览器里复制图片）。
    //
    // Ctrl+V 粘贴附件：截图此前无法粘贴，
    // Flutter 的 `Clipboard` 只读文本，而截图位于 `CF_DIB` / `CF_BITMAP` 中。
    final image = await FileClipboard.readImage();
    if (!mounted) return;
    if (image != null && await _attachClipboardImage(image)) return;
    if (!mounted) return;
    // 没有文件 → 先看是不是**原生那一半未接通**："通道没编进产物"与"剪贴板里
    // 确实没有文件"表现完全一样，静默降级的话这一档永远查不出来（只说一次）。
    if (FileClipboard.channelAlive == false && !_clipboardNoticeShown) {
      _clipboardNoticeShown = true;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('读剪贴板（文件 / 图片）的原生通道没接上，Ctrl+V 现在只能粘文本')),
      );
    }
    // 这是一次**普通文本粘贴**，原样实现一遍交给输入框
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.isEmpty) return;
    final controller = widget.controller;
    final value = controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    controller.value = value.copyWith(
      text: value.text.replaceRange(start, end, text),
      selection: TextSelection.collapsed(offset: start + text.length),
      composing: TextRange.empty,
    );
  }

  /// 剪贴板里的位图 → PNG → 挂成附件（与"选文件"同一条上传链路）。
  ///
  /// 原生给 `bmp`（来自 `CF_DIB` / `CF_BITMAP`）时在这里解码再编码成 PNG：
  /// 三家上游都只收 png / jpeg / webp / gif，BMP 直接发出去会被网关拒绝。
  /// 解码走 `dart:ui`（Skia 的 BMP 解码器），不为这件事引新依赖。
  ///
  /// 返回 `false` = 这张图用不了（调用方继续走文本粘贴，别把这次 Ctrl+V 吞掉）。
  Future<bool> _attachClipboardImage(ClipboardImage image) async {
    var bytes = image.bytes;
    if (!image.isPng) {
      try {
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        final png = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        codec.dispose();
        if (png == null) return false;
        bytes = png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
      } catch (_) {
        // 解不出来（剪贴板里是别的位图变体）—— 如实忽略，退回文本粘贴
        return false;
      }
    }
    if (!mounted) return false;
    final now = DateTime.now();
    final name =
        '剪贴板图片-${now.year}${_two(now.month)}${_two(now.day)}-'
        '${_two(now.hour)}${_two(now.minute)}${_two(now.second)}.png';
    await widget.store.attachImageBytes(bytes, name: name);
    return true;
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  /// 从磁盘路径取文件名（附件显示用）。取不到就退回整条路径 —— 界面上总得有个名字。
  static String _fileNameOf(String path) {
    final normalized = path.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    final name = index < 0 ? normalized : normalized.substring(index + 1);
    return name.isEmpty ? path : name;
  }
}

class _SendIntent extends Intent {
  const _SendIntent();
}

/// 把右键菜单里的「粘贴」换成 `onPaste`（**位置不变**；内置项里没有就补在末尾）。
///
/// 抽成公开的纯函数只为一件事：**让它可测**。它是"右键粘贴别把文件路径当文本贴进来"
/// 的**唯一**防线，而这种"换掉一个内置菜单项"的改动一旦被谁改回去，
/// 界面上不会报任何错、只会安安静静粘出一串 `D:\...`（见 `_composerContextMenu`）。
///
/// 补充末尾项的用途：光标落在只读位置等场景下，内置项里**没有**「粘贴」，
/// 不补充时该档位没有任何粘贴入口。
@visibleForTesting
List<ContextMenuButtonItem> withReplacedPaste(
  List<ContextMenuButtonItem> items,
  VoidCallback onPaste,
) {
  // ⚠ `type` 必须显式写回 `paste`：`ContextMenuButtonItem` 不传 `type` 时默认是
  // `custom`，而平台相关的**排序与文案**是看 `type` 的 —— 丢了类型会变成
  // "菜单位置对但样式/排序跟别处不一样"，且不报错。
  final paste = ContextMenuButtonItem(
    type: ContextMenuButtonType.paste,
    label: '粘贴',
    onPressed: onPaste,
  );
  final out = <ContextMenuButtonItem>[];
  var replaced = false;
  for (final item in items) {
    if (item.type == ContextMenuButtonType.paste) {
      out.add(paste);
      replaced = true;
    } else {
      out.add(item);
    }
  }
  if (!replaced) out.add(paste);
  return out;
}

class _Banner extends StatelessWidget {
  final String text;
  final IconData icon;
  final bool error;
  final VoidCallback? onClose;

  /// 最多显示几行，超出用省略号（悬停看全文）。
  ///
  /// 横幅是"顺带提示"，不该抢界面：正文里带一整段生图提示词时（排队提示、
  /// 跳过提示），以前会一路把输入区顶掉大半屏（2026-11-19 用户报）。
  /// 传 null = 不截断，只给"每条都要看"的准入阻断清单用。
  final int? maxLines;

  const _Banner({
    required this.text,
    required this.icon,
    this.error = false,
    this.onClose,
    this.maxLines = 3,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = error ? theme.colorScheme.error : theme.colorScheme.primary;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message: text,
              // 短提示不必悬停才看得到全文，只有真的被截断了才提示。
              waitDuration: const Duration(milliseconds: 600),
              child: Text(
                text,
                maxLines: maxLines,
                overflow: maxLines == null
                    ? TextOverflow.clip
                    : TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
          if (onClose != null)
            AppPressable(
              onTap: onClose,
              borderRadius: BorderRadius.circular(4),
              child: const Icon(Icons.close, size: 14),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
//  输入区底行的文字密度（2026-10-11）
// ---------------------------------------------------------------------------

/// 输入区底行控件的**三种文字密度**。
///
/// 按钮过小时难以点击，且不显示关键信息；特定宽度下控件变为两行排列。
///
/// 旧版只有两档（全称 / 纯图标），中间宽度没有对应档位 —— 文字被压缩，
/// 或退化为四个无信息的图标。现在增加中间的**短标签**档：
/// 关键信息（权限档、思考强度、模型）**在任何宽度都可见**。
///
/// ⚠ 密度是**每枚控件各自**算的，不是整排一个值：压缩顺序见 [_composerDensities]
/// —— 窗口变窄时先压权限项、再思考强度、再模型选择，生成中最后才轮到
/// 排队发送与停止（排队发送先于停止）。
enum _ComposerDensity {
  /// 全称：`自动允许（无需批准）`、模型名 + 能力徽标、思考强度全名。
  full,

  /// 短标签：`自动` / `询问`、`默认` / `高` + 模型名。**关键信息仍在**。
  short,

  /// 纯图标：文字进 tooltip（信息一个都不丢，只是要点开/悬停才看见）。
  icon,
}

/// 底行各可压控件的**各自密度**（附件固定 44×44，不参与压缩）。
class _ComposerDensities {
  final _ComposerDensity permission;
  final _ComposerDensity model;
  final _ComposerDensity effort;

  /// 生成中两枚发送按钮的密度（不生成时不会渲染，取 icon 占位）。
  final _ComposerDensity queueSend;
  final _ComposerDensity stop;

  const _ComposerDensities({
    required this.permission,
    required this.model,
    required this.effort,
    required this.queueSend,
    required this.stop,
  });
}

// ---------------------------------------------------------------------------
//  权限档
// ---------------------------------------------------------------------------

/// 权限两档：**询问**（默认）/ **自动允许（无需批准）**。
///
/// 位置：输入区底部、附件按钮与模型选择之间。
/// 真源在后端（`ai.tools.policy.permissionMode`），切档写回后端 ——
/// 后端每次 Run 现读策略，于是"切到自动允许"会**即时**把那段规则注入系统提示，
/// 并且 AI 调工具不再走审批闸门。路径白名单不受影响，越界写照样被拒。
///
/// 「完全权限」这一名称不准确：它只免除审批，
/// 文件夹白名单没有任何放宽 —— 因此改为「自动允许（无需批准）」。
class _PermissionPicker extends StatelessWidget {
  final AiWorkspaceStore store;

  /// 文字密度（见 [`_ComposerDensity`]）。
  final _ComposerDensity density;

  const _PermissionPicker({
    required this.store,
    this.density = _ComposerDensity.full,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final full = store.fullPermission;
    final color = full ? theme.colorScheme.error : theme.colorScheme.outline;
    final text = full ? AiToolPolicy.modeFullLabel : AiToolPolicy.modeAskLabel;
    // 短标签档：`自动允许（无需批准）` → `自动`；`询问` 本来就短，原样用。
    // ⚠ 短标签**必须仍然能区分两档**（"自动" vs "询问"）——
    // 退回纯图标后点击精度不足，也无法判断当前档位。
    final shortText = full ? '自动' : AiToolPolicy.modeAskLabel;
    // ⚠ 不要在这里再包一层 `Padding(horizontal: 4)`：那会让"附件 → 权限"
    // 的间距变成 4（行间距）+4（这里）+4（权限自己）＝ 12，而"模型 → 思考"
    // 只有 4。整排间距只由 `FilterChipRow.spacing` 决定
    // （此前各控件尺寸不统一）。
    return AppMenuButton<String>(
      tooltip: full
          ? '当前是$text，AI 调用工具不会等你批准。可读 / 可写目录范围不变，越界仍会被拒。点一下改回「${AiToolPolicy.modeAskLabel}」。'
          : '当前是$text，写盘 / 提交任务这类改动操作会先弹批准。点一下切到「${AiToolPolicy.modeFullLabel}」。',
      onSelected: store.setPermissionMode,
      options: [
        MenuOption(
          value: AiToolPolicy.modeAsk,
          icon: Icons.how_to_reg_outlined,
          label: AiToolPolicy.modeAskLabel,
          subtitle: '改动类工具先等你批准',
          trailingIcon: full ? null : Icons.check,
        ),
        MenuOption(
          value: AiToolPolicy.modeFull,
          icon: Icons.gpp_maybe_outlined,
          label: AiToolPolicy.modeFullLabel,
          subtitle: 'AI 无需批准，直接动手（目录白名单不变）',
          trailingIcon: full ? Icons.check : null,
        ),
      ],
      // 两种档位的选择放在菜单里：按钮本身体积小，不会把输入区挤爆
      button: (context, controller, isOpen) => Opacity(
        opacity: store.permissionBusy ? 0.5 : 1,
        child: AppPressable(
          key: const Key('ai-composer-permission'),
          borderRadius: BorderRadius.circular(8),
          onTap: store.permissionBusy
              ? null
              : () =>
                    controller.isOpen ? controller.close() : controller.open(),
          child: Container(
            // 三档均保证 ≥44 高。判密度时假设主人把宽度记在**文字本身**上
            // （见 [_composerDensities] 的 `_composerFixedWidth`），所以这里不能
            // 再按"图标 + 内边距"给一个最小宽度：那样短标签档实际宽出 16~20、
            // 320 宽时四枚就折成两行。命中区由外层那 6px 的 `Wrap` 间距与 44 的高度撑住。
            constraints: const BoxConstraints(minHeight: 44),
            padding: EdgeInsets.symmetric(
              horizontal: density == _ComposerDensity.full ? 10 : 12,
              vertical: 8,
            ),
            decoration: BoxDecoration(
              border: Border.all(color: full ? color : theme.dividerColor),
              borderRadius: BorderRadius.circular(8),
              color: full ? color.withValues(alpha: 0.08) : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  full ? Icons.gpp_maybe_outlined : Icons.how_to_reg_outlined,
                  size: 18,
                  color: color,
                ),
                if (density != _ComposerDensity.icon) ...[
                  const SizedBox(width: 6),
                  Text(
                    density == _ComposerDensity.full ? text : shortText,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: full ? color : null,
                    ),
                  ),
                ],
                // 纯图标档不画箭头（那是展开暗示；图标按钮 + tooltip 已经够）。
                if (density != _ComposerDensity.icon)
                  Icon(
                    Icons.arrow_drop_down,
                    size: 18,
                    color: theme.colorScheme.outline,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 思考强度选择器（AIH-056）。
///
/// 只显示**当前模型声明过**的档位；两个例外总是可选或按声明出现：
/// · 「默认」—— 不发任何思考参数、任何网关都成立，所以永远可选
///   （默认不指定思考强度，且无需修改模型声明）；
/// · 「关闭」—— **实际发送关闭参数**，
///   只在模型目录里声明了关闭取值（`off` / `disabled`）时出现。
/// **「默认」不承诺"不会思考"**（2026-09-20 改名的原因，见 [AiReasoningEffort.off]：
/// 本机在用的聚合网关关不掉思考，叫「关闭」就是撒谎）—— 所以两档必须分开列。
/// 模型完全没声明推理能力时整块置灰并说明原因，而不是给一堆选了会被后端拒绝的选项。
class _EffortPicker extends StatelessWidget {
  final AiWorkspaceStore store;

  /// 文字密度（见 [`_ComposerDensity`]）。
  final _ComposerDensity density;

  const _EffortPicker({
    required this.store,
    this.density = _ComposerDensity.full,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final model = store.selectedModel;
    final options = model?.selectableEfforts ?? const <AiReasoningEffort>[];
    final enabled = options.isNotEmpty;

    final text = enabled
        ? store.reasoningEffort.label
        : (model == null ? '思考强度' : '不支持思考');
    // 短标签档：`默认` 本来就短；`高` / `中` / `低` 也短。
    // 只有 `不支持思考` 那种长文案需要压 —— 压成"无"并让 tooltip 说清原因。
    final shortText = enabled
        ? store.reasoningEffort.label
        : (model == null ? '思考' : '不支持');

    // 纯图标档用 tooltip 兜住信息（tooltip 里带着档位说明与"为什么置灰"）
    final tooltip = enabled
        ? '思考强度（当前是 ${store.reasoningEffort.label}）。「默认」不发思考参数，由网关决定。'
              '「关闭」会真的发关闭参数，模型不思考。'
              '模型声明的档位有 ${options.where((e) => e.isThinking).map((e) => e.label).join(' / ')}'
        : (model == null ? '还没选模型' : '$text。该模型未声明推理能力，请到「设置 → AI 模型」声明。');

    return AppMenuButton<AiReasoningEffort>(
      tooltip: tooltip,
      onSelected: store.selectReasoningEffort,
      options: [
        for (final e in options)
          MenuOption(
            value: e,
            label: e.label,
            icon: e == store.reasoningEffort
                ? Icons.radio_button_checked
                : Icons.radio_button_off,
            // 线上表达（例如 "→ high"）放第二行，别跟标题挤在一行。
            // 「默认」没有"线上表达"（我们什么都不发），就把它的真实含义写在那儿 ——
            // 该行用于说明"选择关闭即不思考"这一行为。
            subtitle:
                e.hint ??
                (model?.effortWireValue(e) == null
                    ? null
                    : '→ ${model!.effortWireValue(e)}'),
          ),
      ],
      button: (context, controller, isOpen) => Opacity(
        opacity: enabled ? 1 : 0.6,
        child: AppPressable(
          key: const Key('ai-composer-effort'),
          borderRadius: BorderRadius.circular(8),
          onTap: enabled
              ? () => controller.isOpen ? controller.close() : controller.open()
              : null,
          child: Container(
            // 三档均保证 ≥44 高；不再另加最小宽度（同 `_PermissionPicker` 的理由）。
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              border: Border.all(
                color: enabled && store.reasoningEffort.isThinking
                    ? theme.colorScheme.primary
                    : theme.dividerColor,
              ),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.psychology_outlined,
                  size: 18,
                  color: store.reasoningEffort.isThinking && enabled
                      ? theme.colorScheme.primary
                      : null,
                ),
                // 纯图标档才把文字收进 tooltip（短标签档**保留档位名** ——
                // "当前思考强度"属于关键信息）
                if (density != _ComposerDensity.icon) ...[
                  const SizedBox(width: 5),
                  Text(
                    density == _ComposerDensity.full ? text : shortText,
                    style: theme.textTheme.labelMedium,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 附件托盘里的一格：**图片显示缩略图、视频显示预览帧**（M3）。
///
/// 缩略图 / 预览帧都来自后端的 `GET /api/ai/attachments/{id}/thumb`：
/// 图片是 JPEG 缩略图，视频是 Windows 缩略图管线抽的第一帧。抽不出来（或音频 / 文档）
/// 后端回 204，这里退化成文件图标 —— 不是破图。
///
/// 与画廊同一条性能规矩：**按实际绘制像素解码**（`cacheWidth`），
/// 否则一张 4096² 的原图会以全尺寸进 ImageCache。
class _AttachmentTile extends StatelessWidget {
  final AiAttachment attachment;
  final String? thumbUrl;
  final String? fileUrl;

  /// 这张附件在当前模型下的准入问题（非空 = 打红框并说明）
  final List<String> blockers;
  final VoidCallback onRemove;

  /// `.json` 工作流：点一下进蓝图编辑（null = 普通附件走预览弹窗）。
  final VoidCallback? onOpenWorkflow;

  static const double _size = 92;

  const _AttachmentTile({
    super.key,
    required this.attachment,
    required this.thumbUrl,
    required this.fileUrl,
    required this.blockers,
    required this.onRemove,
    this.onOpenWorkflow,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final blocked = blockers.isNotEmpty;
    final borderColor = blocked ? theme.colorScheme.error : theme.dividerColor;

    return GestureDetector(
      // 与消息气泡里的附件同一套右键菜单（外加「移除附件」）。
      onSecondaryTapDown: (d) => showAttachmentContextMenu(
        context,
        globalPosition: d.globalPosition,
        name: attachment.name,
        attachmentId: attachment.id,
        fileUrl: fileUrl,
        onRemove: onRemove,
      ),
      child: Tooltip(
        message: blocked
            ? '这张附件发不出去。\n${blockers.map((b) => '· $b').join('\n')}'
            : onOpenWorkflow != null
            ? '${attachment.name} · ${attachment.sizeLabel}'
                  '\n点一下进工作流蓝图（可以直接改参数）'
                  '\n右键复制文件 / 地址 / 文件名'
            : '${attachment.name} · ${attachment.sizeLabel}${attachment.isVideo ? '（已取预览帧）' : ''}'
                  '\n点击在应用内预览（弹窗）'
                  '\n右键复制文件 / 地址 / 文件名',
        child: SizedBox(
          width: _size,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: _size,
                height: _size,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: AppPressable(
                        foreground: true,
                        borderRadius: BorderRadius.circular(8),
                        onTap: () {
                          final open = onOpenWorkflow;
                          if (open != null) {
                            open();
                            return;
                          }
                          if (fileUrl == null) return;
                          showAttachmentPreview(
                            context,
                            url: fileUrl!,
                            name: attachment.name,
                            attachmentId: attachment.id,
                            modality: attachment.modality,
                            headers: attachmentPreviewHeaders(),
                          );
                        },
                        child: Container(
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: borderColor,
                              width: blocked ? 2 : 1,
                            ),
                          ),
                          child: _preview(context),
                        ),
                      ),
                    ),
                    // 视频：盖一个播放角标，一眼看出这是"预览帧"而不是一张图片
                    if (attachment.isVideo && thumbUrl != null)
                      const Positioned.fill(
                        child: IgnorePointer(
                          child: Center(
                            child: Icon(
                              Icons.play_circle_fill,
                              size: 28,
                              color: Colors.white70,
                            ),
                          ),
                        ),
                      ),
                    if (blocked)
                      Positioned(
                        left: 3,
                        bottom: 3,
                        // 压在缩略图上 → 必须自带深底：没图时下面是 fill 占位块，
                        // 白图标在浅色主题里会消失。
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: const BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.block,
                            size: 13,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    // 工作流 JSON：与别的附件一眼区分开（点它是"进蓝图"不是"看图"）
                    if (onOpenWorkflow != null)
                      Positioned(
                        left: 3,
                        top: 3,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            '工作流',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onPrimary,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ),
                    // 移除按钮**压在缩略图自己的右上角**（2026-12-13 用户报"过于靠外"）：
                    // 以前是 `-6 / -6`，整颗悬在格子外面 —— 相邻两格挨着时会盖到别人身上，
                    // 也容易被输入区上沿裁掉一半。压在图上必须自带深底：白图标在浅色照片上会消失。
                    Positioned(
                      top: 3,
                      right: 3,
                      child: Material(
                        color: Colors.black54,
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: IconButton(
                          tooltip: '移除附件',
                          iconSize: 14,
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 24,
                            height: 24,
                          ),
                          onPressed: onRemove,
                          icon: const Icon(Icons.cancel, color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                attachment.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall,
              ),
              Text(
                onOpenWorkflow != null
                    ? '${attachment.sizeLabel} · 点开编辑蓝图'
                    : attachment.sizeLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _preview(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // 手机：本机有原件的图片直接读本地文件 —— 桌面离线时也能看见自己选的图，
    // 而且不用为了缩略图再走一次网络。
    final localPath = attachment.localPath;
    if (attachment.isImage &&
        AiWorkspaceStore.isLocalOnlyAttachmentId(attachment.id) &&
        localPath != null &&
        localPath.isNotEmpty &&
        File(localPath).existsSync()) {
      return Image.file(
        File(localPath),
        width: _size,
        height: _size,
        fit: BoxFit.cover,
        cacheWidth: (_size * dpr).round().clamp(1, 512),
        filterQuality: FilterQuality.low,
        errorBuilder: (_, _, _) => _iconFallback(context),
      );
    }
    if (thumbUrl == null) return _iconFallback(context);
    // **附件不打码**：附件是主动选择上传的文件，
    // 库里没有、也不该有"这条是不是 NSFW"的标记 —— 按"没标记就不糊"的判据，
    // 这里不添加打码层（此前无条件打码，上传的参考图会整体打码）。
    return Image.network(
      thumbUrl!,
      width: _size,
      height: _size,
      fit: BoxFit.cover,
      // 附件缩略图同样是后端给的地址（地址里不带令牌）：手机走局域网时必须带头，
      // 否则自己的参考图也是破图（与下面那条 `attachmentPreviewHeaders()` 一致）。
      headers: attachmentPreviewHeaders(),
      // 与画廊缩略图同一条规矩：解码宽度跟着绘制尺寸 × DPR，上限 512（见 media_thumb.dart）
      cacheWidth: (_size * dpr).round().clamp(1, 512),
      // 缩略图用不上 mipmap（medium 会为每张纹理生成 mipmap）
      filterQuality: FilterQuality.low,
      errorBuilder: (_, _, _) => _iconFallback(context),
      loadingBuilder: (context, child, progress) =>
          progress == null ? child : _iconFallback(context, dim: true),
    );
  }

  Widget _iconFallback(BuildContext context, {bool dim = false}) {
    final theme = Theme.of(context);
    return Container(
      // 附件缩略图的占位底：与输入框、分组块同一档（fill）。
      color: AppSurfaces.fill(theme.colorScheme)
          .withValues(alpha: dim ? 0.3 : 0.6),
      child: Center(
        child: Icon(
          attachmentIcon(attachment.modality),
          size: 28,
          color: theme.colorScheme.outline,
        ),
      ),
    );
  }
}

/// 消息气泡里的附件：只读的小缩略图（发送后仍可回看）。
///
/// `.json` 工作流例外：它显示成一张**只读快照卡**（与 `@` 角色卡同一个形态），
/// 点开是发送那一刻那份工作流的蓝图 —— 历史不可改。
class _MessageAttachment extends StatelessWidget {
  final String? attachmentId;
  final String name;
  final String? thumbUrl;
  final String? fileUrl;
  final AiWorkspaceStore? store;

  const _MessageAttachment({
    super.key,
    required this.attachmentId,
    required this.name,
    required this.thumbUrl,
    required this.fileUrl,
    this.store,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 历史消息里的附件块**只有 attachmentId**（没有原始文件名 / modality），
    // 所以 `name` 经常就是一串 UUID。别把它当扩展名判据（那会把图片判成"其它"，
    // 会被转到浏览器打开）。
    // 有缩略图 = 后端认得出这是图片，直接按图片预览。
    final isImage = thumbUrl != null;
    // 桌面**拿不到这个文件**：`local-…` 是手机上的本机附件（选图时桌面不在线，
    // 内联给模型只用了手机那份），其余情况多半是附件被清掉了。两种情况都要说人话。
    final fromPhone = (attachmentId ?? '').startsWith('local-');
    final missingHere = thumbUrl == null && fileUrl == null;
    final label = attachmentDisplayName(name, hasPreview: isImage);

    if (name.toLowerCase().endsWith('.json')) {
      final canOpen = store != null && attachmentId != null && fileUrl != null;
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Tooltip(
            message: canOpen
                ? '$label\n点开看发送时那份工作流的只读快照（绑定画廊产物，不能改）'
                : '$label\n这台机器上找不到这个附件（可能已被删除）',
            child: InputChip(
              key: ValueKey('workflow-snapshot-$attachmentId'),
              avatar: const Icon(Icons.account_tree_outlined, size: 16),
              label: Text('工作流 · $label'),
              visualDensity: VisualDensity.compact,
              onPressed: canOpen
                  ? () => showWorkflowDialog(
                      context,
                      title: '工作流 · $label',
                      load: () => store!.readAttachmentText(attachmentId!),
                      blueprint: store!.workflowBlueprint,
                      readOnly: true,
                      readOnlyReason:
                          '这是发送时那份工作流的只读快照：它已经产出过画廊产物，'
                          '参数与节点状态都不能改。要调整请复制出去另存一份新的工作流。',
                    )
                  : null,
            ),
          ),
        ),
      );
    }

    return GestureDetector(
      // 右键与画廊详情页同一套：复制文件 / 复制文件地址 / 复制文件名。
      onSecondaryTapDown: (d) => showAttachmentContextMenu(
        context,
        globalPosition: d.globalPosition,
        name: name,
        attachmentId: attachmentId,
        fileUrl: fileUrl,
      ),
      child: Tooltip(
        message: missingHere
            ? '$label\n${fromPhone ? '这个附件在本机，桌面没有它的文件' : '这台机器上找不到这个附件（可能已被删除）'}'
            : '$label\n点击在应用内预览（弹窗）\n右键复制文件 / 地址 / 文件名',
        child: AppPressable(
          foreground: true,
          borderRadius: BorderRadius.circular(8),
          onTap: fileUrl == null
              ? null
              : () => showAttachmentPreview(
                  context,
                  url: fileUrl!,
                  name: name,
                  attachmentId: attachmentId,
                  // 缩略图存在就是图片：别让"没有扩展名"把它判成未知类型
                  modality: isImage ? 'image' : null,
                  headers: attachmentPreviewHeaders(),
                ),
          child: Container(
            width: 96,
            height: 96,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: theme.dividerColor),
            ),
            child: thumbUrl == null
                ? Center(
                    child: Icon(
                      // 桌面认不出这个附件时**说明原因**，别只画一个回形针让人以为界面坏了：
                      // 手机上选的本机附件（`local-…`）从来没上传到这台机器，文件在手机那边。
                      (attachmentId ?? '').startsWith('local-')
                          ? Icons.phone_android
                          : Icons.attach_file,
                      size: 22,
                      color: theme.colorScheme.outline,
                    ),
                  )
                : Image.network(
                    thumbUrl!,
                    headers: attachmentPreviewHeaders(),
                    fit: BoxFit.cover,
                    cacheWidth: (96 * MediaQuery.devicePixelRatioOf(context))
                        .round()
                        .clamp(1, 512),
                    filterQuality: FilterQuality.low,
                    errorBuilder: (_, _, _) => Center(
                      child: Icon(
                        Icons.attach_file,
                        size: 22,
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 附件模态 → 图标（音频 / 文档 / 未知类型没有缩略图可看）。
IconData attachmentIcon(String? modality) => switch (modality) {
  'image' => Icons.image_outlined,
  'video' => Icons.movie_outlined,
  'audio' => Icons.audiotrack_outlined,
  'document' => Icons.description_outlined,
  'text' => Icons.article_outlined,
  _ => Icons.attach_file,
};

class _Badge extends StatelessWidget {
  final String text;
  const _Badge(this.text);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(text, style: theme.textTheme.labelSmall),
    );
  }
}

// ---------------------------------------------------------------------------
//  右侧上下文：待审批 / 实时进度 / 会话状态 / ComfyUI / Skills / 长期记忆
// ---------------------------------------------------------------------------

/// 右侧栏顶部的**实时进度**。
///
/// 显示两件事：
///  - ComfyUI 队列（运行中 / 等待中 + 正在跑的那个任务名）；
///  - 最近提交的任务（状态、耗时、产物数）。
///
/// 没有活动时**整块不占位** —— 右侧栏本来就窄，闲着的时候不该被一张空卡片吃掉高度。
bool _comfyProgressHasContent(AiWorkspaceStore store) {
  final jobs = store.comfyJobs;
  return jobs.hasActivity ||
      jobs.submissions.any((s) => !s.isActive) ||
      !jobs.comfyReachable ||
      store.comfyJobsError != null;
}

class _ComfyProgress extends StatelessWidget {
  final AiWorkspaceStore store;
  final Widget? dragHandle;
  const _ComfyProgress({required this.store, this.dragHandle});

  @override
  Widget build(BuildContext context) {
    if (!_comfyProgressHasContent(store)) return const SizedBox.shrink();
    return _comfyProgressA2uiBody(
      store: store,
      onInterrupt: () => unawaited(_interrupt(context)),
      fallback: _buildNative(context),
      dragHandle: dragHandle,
    );
  }

  Future<void> _interrupt(BuildContext context) async {
    final result = await store.interruptComfyJob();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        duration: const Duration(milliseconds: 3200),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _buildNative(BuildContext context) {
    final theme = Theme.of(context);
    final jobs = store.comfyJobs;
    final jobsError = store.comfyJobsError;
    final active = jobs.submissions.where((s) => s.isActive).toList();
    final recent = jobs.submissions.where((s) => !s.isActive).take(2).toList();
    // 队列里没人、也没有最近提交过（或最近只是"不可达"）：不显示这一块。
    // ⚠ 拉取失败时**照样占一块**：否则"拉不到进度"看起来就是"没有任务"。
    if (!jobs.hasActivity &&
        recent.isEmpty &&
        jobs.comfyReachable &&
        jobsError == null) {
      return const SizedBox.shrink();
    }

    return DecoratedBox(
      decoration: panelCardDecoration(theme),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (dragHandle != null) ...[
                  dragHandle!,
                  const SizedBox(width: 2),
                ],
                Icon(
                  jobs.hasActivity
                      ? Icons.play_circle_outline
                      : Icons.dns_outlined,
                  size: 16,
                  color: jobs.hasActivity
                      ? theme.colorScheme.primary
                      : theme.colorScheme.outline,
                ),
                const SizedBox(width: 6),
                Flexible(
                  flex: 0,
                  child: Text(
                    '实时进度',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                const Spacer(),
                if (jobs.queuePending > 0)
                  Text(
                    '队列 ${jobs.queuePending}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                // 停掉 ComfyUI 里正在执行的那个任务：以前只能切回 ComfyUI，
                // 在它自己的队列面板里点「中断」。
                // 判据是"**真的有东西在跑**"：只有排队任务时点停止没有意义。
                if (jobs.queueRunning > 0 || active.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  _comfyStopAction(
                    interrupting: store.comfyInterrupting,
                    onPressed: () => unawaited(_interrupt(context)),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            if (jobsError != null)
              Text(
                '拉不到实时进度，本地服务没有回话。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              )
            else if (!jobs.comfyReachable)
              Text(
                'ComfyUI 连不上，进度拿不到（它没在跑？）',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              )
            else if (jobs.queueRunning > 0)
              Text(
                '正在生成「${jobs.runningLabel ?? '未知工作流'}」'
                '${jobs.queuePending > 0 ? '（还有 ${jobs.queuePending} 个排队）' : ''}',
                style: theme.textTheme.bodySmall,
              ),
            for (final s in active)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: _SubmissionRow(submission: s, highlight: true),
              ),
            if (active.isEmpty &&
                jobs.queueRunning == 0 &&
                jobs.comfyReachable &&
                jobsError == null)
              Text(
                '当前没有正在生成的任务',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            if (recent.isNotEmpty) ...[
              // 同一张卡里分"正在跑"与"最近提交"两组：用留白分开，
              // 不画横线（卡片本身已经是独立的一块）。
              const SizedBox(height: 10),
              Text(
                '最近提交',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
              for (final s in recent)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: _SubmissionRow(submission: s, highlight: false),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 实时进度卡标题行右侧的「停止」：与其它卡片同一个紧凑图标按钮，贴右缘。
///
/// 以前这里是带「停止」文字的 `TextButton.icon`，比其它卡的刷新 / 跳转按钮高、
/// 宽，图标也小一号。正在停止时换成同尺寸的转圈，那一格宽度不变，标题不会左右跳。
Widget _comfyStopAction({
  required bool interrupting,
  required VoidCallback? onPressed,
}) {
  // 与其它卡标题行的动作同一格：紧凑档宽 30（20 图标 + 两侧各 5），
  // 高 28（M3TitleRow.height - M3TitleRow.gap），标题行因此和别的卡一样高。
  return SizedBox(
    width: 30,
    height: M3TitleRow.height - M3TitleRow.gap,
    child: interrupting
        ? const Center(
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : M3IconAction(
            key: const Key('comfy-stop-button'),
            icon: Icons.stop_circle_outlined,
            tooltip: '停止当前任务',
            onPressed: onPressed,
            iconSize: 20,
            compact: true,
          ),
  );
}

/// 右侧栏卡片的统一外观。
/// 刻意**手写**而不是直接 `Card`：Skills 那一块要罩住"标题 + 懒构建的条目列表"，
/// 只能用 `DecoratedSliver`（它只吃 `Decoration`，给不了 `Card`）。
/// 两处共用这一个函数，就不会出现"只有实时进度有卡片"或者几张卡长得不一样。
///
/// 底色与描边走主题里的卡片角色（[AppSurfaces.raisedBox]）：深色 High、浅色白 + 描边。
/// 以前固定写 `surfaceContainerHigh`，浅色下右侧栏每张卡都是一块比页面深的灰
/// （用户报的"浅色模式观感不舒服"就包括这里）。
BoxDecoration panelCardDecoration(ThemeData theme) =>
    AppSurfaces.raisedBox(theme, borderRadius: BorderRadius.circular(24));

/// 右侧栏里的一块：统一的卡片容器 + 一行标题（[M3TitleRow]）+ 内容。
///
/// 外观与标题行都走 `m3.dart`（[M3PanelCard] / [M3TitleRow]）：同一个侧栏里几张卡
/// 挨着排，标题行高度必须一样，否则有按钮的卡和没按钮的卡第一行落在不同高度上，
/// 下面那几张卡的按钮也跟着错位（2026-12-12 用户报）。
///
/// 这里是侧栏自己的薄壳：保留"卡片"这个名字与既有的调用写法，尺寸仍由侧栏决定
/// （内边距 10 比资料页紧凑一档，侧栏本来就窄）。
class _PanelCard extends StatelessWidget {
  /// 标题行（通常是 [M3TitleRow]）。为空则只画 [children]。
  final Widget? header;

  final List<Widget> children;

  const _PanelCard({super.key, this.header, required this.children});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: panelCardDecoration(theme),
      child: Padding(
        // 左右 10 与上下一致：标题文字、正文、按钮所在的那一列都从这 10 开始，
        // 按钮再自己抵掉图标外面那一圈，于是三者的边线落在同一条竖线上。
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [?header, ...children],
        ),
      ),
    );
  }
}

class _SubmissionRow extends StatelessWidget {
  final AiComfySubmission submission;
  final bool highlight;
  const _SubmissionRow({required this.submission, required this.highlight});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = submission.isFailed
        ? theme.colorScheme.error
        : (highlight ? theme.colorScheme.primary : theme.colorScheme.outline);
    final p = submission.progress;
    // 进度条只在"**正在跑** + 后端真的给了这一条的进度"时出现。
    // 拿不到进度就不画（不画一条 0% 的假进度 —— 那会让人以为卡住了）。
    final showProgress = highlight && submission.isActive && p != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 名字独占一行（最多两行）。右侧栏只有三百来像素宽，
        // 名字与"状态 · 耗时 · 产物数"挤在同一行时，长名字只剩半截（`test · …`）。
        Text(
          submission.label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(color: color),
        ),
        const SizedBox(height: 1),
        Text(
          [
            submission.statusLabel,
            if (submission.elapsedLabel.isNotEmpty) submission.elapsedLabel,
            if (submission.mediaIds.isNotEmpty)
              '${submission.mediaIds.length} 个产物',
          ].join(' · '),
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
        if (showProgress) ...[
          const SizedBox(height: 3),
          // `percent` 为空 = **进度未知**（ComfyUI 没发 value/max）→ 不确定态进度条。
          // 绝不拿"已执行节点数/总节点数"自己凑一个比例（后端也刻意不这么做）。
          LinearProgressIndicator(
            value: p.percent == null ? null : (p.percent!.clamp(0, 100)) / 100,
            minHeight: 3,
          ),
          const SizedBox(height: 2),
          Text(
            [p.stepLabel, if (p.percent != null) '${p.percent}%'].join(' · '),
            // 步骤名本身不短（"正在执行 自定义采样器（高级）（7/8）"），
            // 一行装不下就折到第二行，别把括号里的步数和百分比一起截掉。
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ],
    );
  }
}

/// 跨端待审批（M5）：**手机排上来的提交**在桌面上长出来的那张卡。
///
/// # 为什么要有它
///
/// 桌面上那张"等你批准"的卡平时是跟着 **Run 的 SSE** 长的，而手机排上来的提交
/// （契约 §4.1 的 `submit_job`，`callId` 形如 `submit:<queueId>`）**不在任何本机 Run
/// 的事件流里** —— 没有这张卡，"手机排的队"在桌面上既看不见也点不了，只能等它超时。
/// 数据源只有 `GET /api/ai/pending` 一个（`asks` 那一份不在这里画：提问卡跟着会话走，
/// 由消息列表里的 `_AskCard` 管）。
///
/// # 几条纪律
///
///  * **只有桌面画它**（手机上审批归桌面 —— 给一个点了没用的按钮不如不给）；
///  * 一屏最多 [_PendingApprovals.maxVisible] 条 + 一行"还有 N 条"（右侧栏本来就窄，
///    排队多了不能撑爆它）；
///  * **列表为空时整块不占位**（与 [_ComfyProgress] 同一条纪律，连下面那道间距都不留）；
///  * 拉不到列表**如实说一句**（一行小字），但别把整页搞得像坏了；
///  * 点完**按返回值如实更新**：`accepted=false` 时那行不许消失，还要说清"桌面没接受"。
class _PendingApprovals extends StatefulWidget {
  final AiWorkspaceStore store;
  final Widget? dragHandle;

  /// 一屏最多画几条（剩下的折成一行"还有 N 条"）。
  static const maxVisible = 5;

  const _PendingApprovals({required this.store, this.dragHandle});

  @override
  State<_PendingApprovals> createState() => _PendingApprovalsState();
}

class _PendingApprovalsState extends State<_PendingApprovals> {
  /// 正在处理的那一条（处理期间按钮禁用，防重复点）。
  String? _busyCallId;

  /// 上一次动作的结果（人话）。`accepted=false` 时用错误色显示 —— 不许悄悄吞掉。
  String? _message;
  bool _failed = false;

  /// 成功回执停留多久（用户 2026-11-18："已经批准的请求，相关显示应该立即或者
  /// 显示 2 到 3 秒自动消失"）。
  ///
  /// 那一行本身**点完就摘掉**（`AiPendingApproval` 从此不在列表里）；这句
  /// "已批准…"只是回执，没有必要一直挂着 —— 挂着还会在下一条新待办排上来时
  /// 冒充成"这一条也批过了"。失败原因则不设时限：它解释的是"为什么没批成"，
  /// 人还没看到就消失等于没说。
  static const _messageLinger = Duration(milliseconds: 2500);

  Timer? _messageTimer;

  @override
  void dispose() {
    _messageTimer?.cancel();
    super.dispose();
  }

  /// 换一条回执并（成功时）安排它自己消失。
  void _showMessage(String message, {required bool failed}) {
    _messageTimer?.cancel();
    _messageTimer = null;
    _message = message;
    _failed = failed;
    if (failed) return;
    _messageTimer = Timer(_messageLinger, () {
      if (!mounted) return;
      setState(() => _message = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final approvals = widget.store.pendingOverview.approvals;
    final error = widget.store.pendingError;

    // 没有待办、也没出错：整块不占位。
    if (approvals.isEmpty && error == null) return const SizedBox.shrink();

    final visible = approvals.take(_PendingApprovals.maxVisible).toList();
    final hidden = approvals.length - visible.length;
    final fallback = _buildNative(context, visible, hidden, error);

    return _PanelCard(
      key: const Key('ai-panel-card-pending'),
      // 条数只在**真有**待办时显示：列表空着的时候这一行整块只因"拉不到"而存在，
      // 那时写一个"0 条"既没意义，又和右侧栏别处的条数（长期记忆的"N 条"）撞脸。
      header: M3TitleRow(
        title: '待审批',
        detail: approvals.isEmpty ? null : '${approvals.length} 项待批',
        leading: widget.dragHandle,
      ),
      children: [
        _pendingApprovalsA2uiBody(
          error: error,
          approvals: visible,
          hidden: hidden,
          message: _message,
          failed: _failed,
          busyCallId: _busyCallId,
          onResolve: _resolveFromA2ui,
          fallback: fallback,
        ),
      ],
    );
  }

  Widget _buildNative(
    BuildContext context,
    List<AiPendingApproval> visible,
    int hidden,
    String? error,
  ) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (error != null)
          Text(
            '待审批列表取不到，$error',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        for (final a in visible)
          _pendingApprovalRow(
            theme,
            a,
            busy: _busyCallId != null,
            onResolve: (approve) => unawaited(_resolve(a, approve: approve)),
          ),
        if (hidden > 0)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '还有 $hidden 条（先处理上面这几条）',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ),
        if (visible.any((a) => a.isQueuedSubmit))
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              // 卡片说明：手机点过提交**不算**批准
              '设备上点「提交」只是排队，真正提交要在这里点「批准」。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              _message!,
              style: theme.textTheme.labelSmall?.copyWith(
                color: _failed
                    ? theme.colorScheme.error
                    // 回执与工具卡同一条：成功固定用语义绿，不跟强调色走
                    : AppColors.ofTheme(theme).success,
              ),
            ),
          ),
      ],
    );
  }

  void _resolveFromA2ui(String callId, bool approve) {
    final approvals = widget.store.pendingOverview.approvals;
    final index = approvals.indexWhere((a) => a.callId == callId);
    if (index < 0) return;
    unawaited(_resolve(approvals[index], approve: approve));
  }

  /// 点「批准 / 拒绝」：立刻发出去，**按返回值如实更新界面**。
  Future<void> _resolve(AiPendingApproval a, {required bool approve}) async {
    if (_busyCallId != null) return;
    setState(() {
      _busyCallId = a.callId;
      _message = null;
      _failed = false;
    });
    final result = await widget.store.resolvePendingApproval(
      a.callId,
      approve: approve,
    );
    if (!mounted) return;
    setState(() {
      _busyCallId = null;
      _showMessage(result.message, failed: !result.accepted);
    });
  }
}

/// 手机上的卡片选择器（**底部弹层**）。
///
/// 放回输入区会与键盘争用高度，只能二选一。弹层是独立路由：自有高度（约 2/3 屏）、
/// 独立滚动，键盘弹起时整体上移，列表始终可见、可点击。
class _CardPickerSheet extends StatefulWidget {
  final AiWorkspaceStore store;
  final List<CharacterCard> characters;
  final List<StyleCard> styles;
  final List<Prompt> presets;
  final Set<int> selectedCharacterIds;
  final int? selectedStyleId;
  final int? selectedPresetId;
  final Set<int> selectedGalleryIds;
  final bool initialStyleTab;
  final bool initialPresetTab;
  final bool initialGalleryTab;
  final bool loading;
  final String? error;
  final String? presetError;
  final ValueChanged<CharacterCard> onPickCharacter;
  final ValueChanged<StyleCard> onPickStyle;
  final ValueChanged<Prompt> onPickPreset;
  final ValueChanged<MediaAsset> onPickGallery;

  const _CardPickerSheet({
    required this.store,
    required this.characters,
    required this.styles,
    required this.presets,
    required this.selectedCharacterIds,
    required this.selectedStyleId,
    required this.selectedPresetId,
    required this.selectedGalleryIds,
    required this.initialStyleTab,
    required this.initialPresetTab,
    required this.initialGalleryTab,
    required this.loading,
    required this.error,
    required this.presetError,
    required this.onPickCharacter,
    required this.onPickStyle,
    required this.onPickPreset,
    required this.onPickGallery,
  });

  @override
  State<_CardPickerSheet> createState() => _CardPickerSheetState();
}

class _CardPickerSheetState extends State<_CardPickerSheet> {
  late int _tabIndex = widget.initialGalleryTab
      ? 3
      : widget.initialPresetTab
      ? 2
      : (widget.initialStyleTab ? 1 : 0);
  final TextEditingController _search = TextEditingController();
  String _query = '';
  List<MediaAsset> _gallery = const [];
  bool _galleryLoading = false;
  String? _galleryError;
  Timer? _gallerySearchTimer;
  int _gallerySearchSeq = 0;

  @override
  void initState() {
    super.initState();
    if (_tabIndex == 3) unawaited(_loadGallery());
  }

  @override
  void dispose() {
    _gallerySearchTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  /// 按空白分词；每段都要命中（与桌面 `@` 面板的过滤同一套规则）。
  ///
  /// 整串 `contains` 在词之间隔了空格时永远查不到（"波普 平涂" 就是一个例子）。
  List<T> _filter<T extends CharacterCard>(List<T> cards) {
    final tokens = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return cards;
    return cards.where((c) {
      final haystack = '${c.name} ${c.prompt ?? ''} ${c.negative ?? ''}'
          .toLowerCase();
      return tokens.every((token) => haystack.contains(token));
    }).toList();
  }

  List<CharacterCard> get _characters => _filter(widget.characters);

  List<StyleCard> get _styles => _filter(widget.styles);

  List<Prompt> get _presets {
    final tokens = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return widget.presets;
    return widget.presets.where((p) {
      final haystack =
          '${p.title} ${p.positivePrompt} ${p.negativePrompt ?? ''} '
                  '${p.checkpoint ?? ''}'
              .toLowerCase();
      return tokens.every((token) => haystack.contains(token));
    }).toList();
  }

  List<MediaAsset> get _filteredGallery {
    final tokens = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return _gallery;
    return _gallery.where((media) {
      final haystack =
          '${media.title} ${media.originalName} ${media.notes ?? ''} '
                  '${media.promptTitle ?? ''} '
                  '${media.promptPositive ?? ''} '
                  '${media.promptNegative ?? ''}'
              .toLowerCase();
      return tokens.every((token) => haystack.contains(token));
    }).toList();
  }

  Future<void> _loadGallery() async {
    final seq = ++_gallerySearchSeq;
    setState(() {
      _galleryLoading = true;
      _galleryError = null;
    });
    try {
      final items = await widget.store.listGalleryMedia(query: _query.trim());
      if (!mounted || seq != _gallerySearchSeq) return;
      setState(() {
        _gallery = items;
        _galleryLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _gallerySearchSeq) return;
      setState(() {
        _galleryLoading = false;
        _galleryError = '读不到画廊产物，$e';
      });
    }
  }

  void _switchTab(int index) {
    if (_tabIndex != index) {
      _gallerySearchTimer?.cancel();
      setState(() => _tabIndex = index);
    }
    if (index == 3 && !_galleryLoading) unawaited(_loadGallery());
  }

  void _onSearchChanged(String value) {
    setState(() => _query = value);
    if (_tabIndex != 3) return;
    _gallerySearchTimer?.cancel();
    _gallerySearchTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted && _tabIndex == 3) unawaited(_loadGallery());
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = _tabIndex == 3
        ? widget.selectedGalleryIds.length
        : widget.selectedCharacterIds.length;
    final shown = _tabIndex == 1
        ? _styles.length
        : (_tabIndex == 2
              ? _presets.length
              : (_tabIndex == 3
                    ? _filteredGallery.length
                    : _characters.length));
    final border = AppSurfaces.raisedBorder(theme.colorScheme);
    return Material(
      // 这是"卡片选择"面板（弹在输入区上方），与底部面板同属"浮在页面上的面"，
      // 走 raised 角色：深色 High，浅色白 + 描边。
      color: AppSurfaces.raised(theme.colorScheme),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        side: border == null ? BorderSide.none : BorderSide(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _tab(theme, '角色卡', _tabIndex == 0, () => _switchTab(0)),
                        _tab(theme, '画风卡', _tabIndex == 1, () => _switchTab(1)),
                        _tab(
                          theme,
                          '常规预设',
                          _tabIndex == 2,
                          () => _switchTab(2),
                        ),
                        _tab(
                          theme,
                          '画廊产物',
                          _tabIndex == 3,
                          () => _switchTab(3),
                        ),
                      ],
                    ),
                  ),
                ),
                if (count > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Text(
                      _tabIndex == 3 ? '已选 $count 条' : '已选 $count 张',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                IconButton(
                  tooltip: '收起卡片面板',
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: TextField(
              controller: _search,
              style: theme.textTheme.bodySmall,
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 8,
                ),
                prefixIcon: const Icon(Icons.search, size: 16),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 30,
                  minHeight: 30,
                ),
                hintText: _tabIndex == 3
                    ? '搜画廊产物标题 / 文件名 / 提示词'
                    : _tabIndex == 2
                    ? '搜预设标题 / 正文 / 底模'
                    : '搜卡片名 / 正文',
                hintStyle: theme.textTheme.bodySmall,
                border: const OutlineInputBorder(),
              ),
              onChanged: _onSearchChanged,
            ),
          ),
          Expanded(child: _body(theme, shown)),
        ],
      ),
    );
  }

  Widget _tab(ThemeData theme, String label, bool active, VoidCallback onTap) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        foregroundColor: active
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant,
      ),
      child: Text(label),
    );
  }

  Widget _body(ThemeData theme, int shown) {
    if (_tabIndex == 3) return _galleryBody(theme);
    final presetTab = _tabIndex == 2;
    if (widget.loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = presetTab ? widget.presetError : widget.error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            error,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
      );
    }
    if (shown == 0) {
      return Center(
        child: Text(
          _query.trim().isEmpty
              ? (presetTab ? '预设库还是空的' : '卡片库还是空的')
              : (presetTab ? '没有匹配的预设' : '没有匹配的卡片'),
          style: theme.textTheme.bodySmall,
        ),
      );
    }
    if (presetTab) {
      final items = _presets;
      return ListView.builder(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
        itemCount: items.length,
        itemBuilder: (context, i) {
          final preset = items[i];
          return _tile(
            theme,
            name: preset.title.isEmpty ? '未命名预设' : preset.title,
            subtitle:
                '${preset.locked ? 'AI 只读' : 'AI 可编辑'} · '
                '${preset.hasWorkflow ? '有工作流 · ' : ''}${preset.positivePrompt}',
            selected: widget.selectedPresetId == preset.id,
            icon: preset.locked ? Icons.lock_outline : Icons.lock_open_outlined,
            onTap: () => widget.onPickPreset(preset),
          );
        },
      );
    }
    if (_tabIndex == 1) {
      final items = _styles;
      return ListView.builder(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
        itemCount: items.length,
        itemBuilder: (context, i) {
          final card = items[i];
          return _tile(
            theme,
            name: card.name,
            subtitle: card.prompt ?? '',
            selected: widget.selectedStyleId == card.id,
            icon: Icons.palette_outlined,
            examples: _examplesFromCard(card.examples, widget.store),
            examplesKey: 'card-example-${card.id}',
            onTap: () => widget.onPickStyle(card),
          );
        },
      );
    }
    final items = _characters;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final card = items[i];
        return _tile(
          theme,
          name: card.name,
          subtitle: card.prompt ?? '',
          selected: widget.selectedCharacterIds.contains(card.id),
          icon: Icons.badge_outlined,
          examples: _examplesFromCard(card.examples, widget.store),
          examplesKey: 'card-example-${card.id}',
          onTap: () => widget.onPickCharacter(card),
        );
      },
    );
  }

  Widget _galleryBody(ThemeData theme) {
    if (_galleryLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_galleryError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            _galleryError!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
      );
    }
    final items = _filteredGallery;
    if (items.isEmpty) {
      return Center(
        child: Text(
          _query.trim().isEmpty ? '画廊里还没有已登记的产物' : '没有匹配的画廊产物',
          style: theme.textTheme.bodySmall,
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final media = items[i];
        final size = media.width != null && media.height != null
            ? ' · ${media.width}×${media.height}'
            : '';
        final original = media.originalName.trim();
        final subtitle = [
          '${media.kind.label}$size',
          if (original.isNotEmpty) original,
        ].join(' · ');
        final preview = _exampleFromMediaAsset(media, widget.store);
        return _AiPickerListRow(
          title: galleryMediaMentionName(media),
          subtitle: subtitle,
          titleStyle: theme.textTheme.bodyLarge,
          subtitleStyle: theme.textTheme.bodySmall,
          examples: [preview],
          examplesKey: 'gallery-preview-${media.id}',
          previewKeyOf: (data, _) => ValueKey('gallery-preview-${data.id}'),
          previewFrameKeyOf: (data, _) =>
              ValueKey('gallery-preview-frame-${data.id}'),
          previewMaxWidth: 88,
          previewMaxHeight: 48,
          selected: widget.selectedGalleryIds.contains(media.id),
          onTap: () => widget.onPickGallery(media),
        );
      },
    );
  }

  Widget _tile(
    ThemeData theme, {
    required String name,
    required String subtitle,
    required bool selected,
    required IconData icon,
    List<_AiMediaExampleData> examples = const [],
    String examplesKey = 'card-example',
    required VoidCallback onTap,
  }) {
    if (examples.isNotEmpty) {
      return _AiPickerListRow(
        leading: Icon(icon, size: 20),
        title: name,
        subtitle: subtitle,
        titleStyle: theme.textTheme.bodyLarge,
        subtitleStyle: theme.textTheme.bodySmall,
        examples: examples,
        examplesKey: examplesKey,
        selected: selected,
        onTap: onTap,
        previewMaxWidth: 104,
        previewMaxHeight: 52,
      );
    }
    final subtitleText = Text(
      subtitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodySmall,
    );
    return ListTile(
      leading: Icon(icon, size: 20),
      title: Text(name),
      subtitle: subtitleText,
      trailing: selected
          ? Icon(Icons.check, color: theme.colorScheme.primary)
          : null,
      onTap: onTap,
    );
  }
}

/// 「待审批」横幅的**轮询壳**：自己每 5 秒拉一次 `GET /api/ai/pending`。
///
/// 不依赖右侧栏的 watcher：窄屏 / 上下文面板收起时它不会启动，
/// 因此看不到"有待审批项"（该情况下会错过 300 秒等待，提交超时被拒）。
///
/// 只读 store 的公开字段（`pendingOverview` / `refreshPending`），
/// **不改 store**（另一个子代理正在改它的会话列表）。
class _PendingApprovalBanner extends StatefulWidget {
  final AiWorkspaceStore store;

  const _PendingApprovalBanner({required this.store});

  @override
  State<_PendingApprovalBanner> createState() => _PendingApprovalBannerState();
}

class _PendingApprovalBannerState extends State<_PendingApprovalBanner> {
  /// 这一帧是不是已经把轮询挂上了（`initState` 里要等后端，不是同步完成）。
  bool _watching = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  /// 与右侧栏**同一条冷启动纪律**（`_ContextPanel.initState`）：先等后端有个结论，
  /// 再去问待批清单。冷启动那一刻 `baseUrl` 还是 8080 兜底值，这一问必然失败，
  /// 而失败会**留在界面上**（`pendingError` 只有手点刷新才走）—— 横幅比那张卡还显眼。
  Future<void> _start() async {
    await widget.store.waitForBackend();
    if (!mounted) return;
    _watching = true;
    // 轮询交给 store（与右侧栏那张卡**共用一份** 5 秒定时器）：
    // 两边各起一个就是每 5 秒问后端两遍（2026-11-09 抓到的重复拉取）。
    widget.store.startWatchingPending();
  }

  @override
  void dispose() {
    if (_watching) widget.store.stopWatchingPending();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AiWorkspaceStore>();
    return AiPendingBanner(
      approvals: store.pendingOverview.approvals,
      onOpen: (a) => unawaited(store.openConversation(a.conversationId)),
    );
  }
}

/// 编辑一条排队提问的弹窗。
///
/// 单独做成 StatefulWidget 只为让 `TextEditingController` 跟着**弹窗自己**销毁：
/// 在 `showDialog` 返回后立刻 dispose，退场动画里那个 TextField 还会读它 ——
/// 运行期是 "A TextEditingController was used after being disposed"，
/// 而在用例里这一条会污染同一文件后面所有气泡测试。
class _EditQueuedDialog extends StatefulWidget {
  final String initial;

  const _EditQueuedDialog({required this.initial});

  @override
  State<_EditQueuedDialog> createState() => _EditQueuedDialogState();
}

class _EditQueuedDialogState extends State<_EditQueuedDialog> {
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
      title: const Text('编辑排队的问题'),
      content: SizedBox(
        width: 560,
        child: TextField(
          key: const Key('ai-queue-edit-field'),
          controller: _controller,
          autofocus: true,
          minLines: 4,
          maxLines: 10,
          keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(
            hintText: '改完点保存，这条仍排在原来的位置。',
            border: OutlineInputBorder(),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
