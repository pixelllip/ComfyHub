import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, FocusNode;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/ai_api_client.dart';
import '../core/credential_store.dart';
import '../core/inbound_auth_api.dart';
import '../core/pairing_token.dart';
import '../core/provider_store.dart';
import '../core/run_event_source.dart';
import '../core/workflow_blueprint.dart';
import '../models/ai_models.dart';
import '../models/models.dart' show ComfyWorkflowList, MediaAsset, Prompt;

/// 一条「AI 回复结束」通知的内容。
///
/// Store 只负责**组装**它（标题用触发的那条会话名，摘要用这一轮的正文 / 错误），
/// 发不发、发到哪个平台由界面层决定（见 `core/system_notifications.dart`）。
/// 这样单元测试可以直接断言"该发什么"，不需要真的碰系统通道。
class AiReplyNotice {
  const AiReplyNotice({
    required this.conversationTitle,
    required this.body,
    required this.failed,
  });

  /// 触发这次回复的会话标题（通知主标题）。
  final String conversationTitle;

  /// 通知摘要（成功 = 回复的第一句，失败 = 原因）。
  final String body;

  /// true = 这一轮没答成功。
  final bool failed;
}

/// 一条「有条操作在等你确认」通知的内容。
///
/// 与 [AiReplyNotice] 同一条分工：Store 只负责**组装**（说清"等几项、在等什么"），
/// 发不发、发到哪个平台由界面层决定（见 `core/system_notifications.dart`）。
class AiApprovalNotice {
  const AiApprovalNotice({required this.title, required this.body});

  /// 主标题：固定一句。待批清单里可能是工具调用，也可能是手机排队的提交，
  /// 而"有一件事停下来等你点头"对两者是同一件事。
  final String title;

  /// 摘要：条数 + 最该知道的那一句（批准后会发生什么）。
  final String body;

  static const String defaultTitle = '有条操作在等你确认';

  /// 从**这一次新出现**的待批项组装。
  ///
  /// [fresh] 里不含已经在清单里挂过的那些：5 秒一轮的轮询会把同一条反复拿回来，
  /// 每次都弹等于每 5 秒骚扰一次（见 `AiWorkspaceStore._notifyNewApprovals`）。
  factory AiApprovalNotice.forNewApprovals(List<AiPendingApproval> fresh) {
    assert(fresh.isNotEmpty, '没有新出现的待批项就不该组装通知');
    final queued = fresh.where((a) => a.isQueuedSubmit).length;
    if (fresh.length > 1) {
      final extra = queued > 0 ? '，其中 $queued 项是设备排队的提交' : '';
      return AiApprovalNotice(
        title: defaultTitle,
        body: '有 ${fresh.length} 项操作等你确认$extra。批准后才会执行，没人处理会按拒绝处理。',
      );
    }
    final one = fresh.first;
    return AiApprovalNotice(
      title: defaultTitle,
      body: one.isQueuedSubmit
          ? '设备排队的提交等你确认，批准后才会开始生成。'
          : 'AI 想执行「${one.name}」，批准后才会继续。',
    );
  }
}

/// 排队中的一条提问。
///
/// 生成过程中提交的新问题**不再被拒绝**：正文与附件在提交那一刻定下来
/// （附件已经上传完），排进 [AiWorkspaceStore.queuedMessages]，等当前这一轮结束后
/// 按提交顺序发出。「立即推送」把它挪到队首，并让当前这一轮在动作边界收尾。
class AiQueuedMessage {
  AiQueuedMessage({
    required this.id,
    required this.message,
    required this.attachments,
    this.conversationId,
  });

  final String id;
  final OutgoingMessage message;

  /// 提交时那条会话的 id：排队之后用户可能切走，回答必须落回提问的那一条。
  final String? conversationId;

  /// 提交时已经挂好的附件快照。排队期间用户再选文件不会改到这一条。
  final List<AiAttachment> attachments;

  /// 列表里给人看的一行摘要。
  String get preview {
    final text = message.displayText.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text.isNotEmpty) return text;
    if (attachments.isNotEmpty) return '（${attachments.length} 个附件）';
    return '（空消息）';
  }

  /// 输入区上方那条**提示横幅**用的短摘要（最多 [maxRunes] 个字符）。
  ///
  /// 提问正文可能是一整段生图提示词（几百上千字），而横幅只是一句"这条在排队"。
  /// 直接拿 [preview] 拼进去会把输入区顶掉大半屏（2026-11-19 用户报的"提示信息占用过长"）。
  /// 横幅只需要认出是哪一条，完整正文在下面的队列里看得到。
  String shortPreview({int maxRunes = 46}) {
    final text = preview;
    final runes = text.runes.toList();
    if (runes.length <= maxRunes) return text;
    return '${String.fromCharCodes(runes.take(maxRunes))}…';
  }
}

/// AI 工作台状态。
///
/// 单独一个 Store，**不塞进 LibraryStore**：画廊 / 提示词的刷新不应该让聊天页整体 rebuild。
class AiWorkspaceStore extends ChangeNotifier {
  /// [baseUrl] 每次取当前后端地址（设置里改地址后无需重建 store）；
  /// [api] 仅供测试注入；[prefs] 仅供测试注入（默认走 SharedPreferences）；
  /// [source] 仅供测试注入（默认按平台选：Android → 本地 harness，其余 → 远端 HTTP）；
  /// [credentials] 仅供测试注入（默认按平台选：Android → 本机密钥库，其余 → 后端托管）；
  /// [providers] 仅供测试注入（默认按平台选：Android → **本机库**，其余 → 后端库）；
  /// [authApiFactory] 仅供测试注入（`syncCredentialsFromDesktop` 用的那个客户端）；
  /// [backendReady] **冷启动闸门**：等本地服务有个结论再发第一批请求
  /// （`BackendLauncher.settled`；不注入 = 不等）。
  /// [notifyReply] 一轮答复结束（成功 / 失败）时的通知出口；不注入 = 只组装不发。
  AiWorkspaceStore({
    this.baseUrlProvider,
    AiApiClient? api,
    SharedPreferences? prefs,
    RunEventSource? source,
    CredentialStore? credentials,
    ProviderStore? providers,
    InboundAuthApi Function(String baseUrl)? authApiFactory,
    this.backendReady,
    this.notifyReply,
    this.notifyApproval,
  }) : _injected = api,
       _injectedPrefs = prefs,
       _injectedSource = source,
       _injectedCredentials = credentials,
       _injectedProviders = providers,
       _injectedAuthApi = authApiFactory;

  final String Function()? baseUrlProvider;

  /// 冷启动时"后端能不能开始干活"的闸门（见 [AiWorkspaceStore] 构造参数注释）。
  ///
  /// 不注入 = 不等（测试与手机那几条路本来就不需要）。
  final Future<void> Function()? backendReady;

  /// 一轮答复结束后的通知出口（见 [AiReplyNotice]）。
  ///
  /// **只在一轮真的结束（成功 / 失败）时调用**：用户主动停止不算失败，不发通知。
  final void Function(AiReplyNotice notice)? notifyReply;

  /// 出现"需要你确认的操作"时的通知出口（见 [AiApprovalNotice]）。
  ///
  /// **只对这次新出现的待批项调用**：轮询把同一条反复拿回来时不重复提醒。
  /// 不注入 = 只组装不发（用例直接断言"该发什么"）。
  final void Function(AiApprovalNotice notice)? notifyApproval;

  /// 页面在**打后端的初始化动作**之前先 `await` 它（转发 [backendReady]）。
  ///
  /// 为什么要暴露出来而不是让页面自己去读 `BackendLauncher`：AI 页里那些
  /// "一显示就去拉"的地方（右侧栏的 ComfyUI 状态 / 实时进度 / 待审批）拿到的
  /// `baseUrl` 在冷启动那一秒还是 8080 兜底值，请求注定失败 —— 而其中
  /// `/api/capture/status` 那个失败是**会显示出来且不会自己消失**的（只能手动刷新）。
  /// 经 store 处理的好处：测试中未注入闸门时它是空操作，不会因缺少 provider 而失败。
  Future<void> waitForBackend() => backendReady?.call() ?? Future<void>.value();

  final AiApiClient? _injected;
  final SharedPreferences? _injectedPrefs;
  final RunEventSource? _injectedSource;
  final CredentialStore? _injectedCredentials;
  final ProviderStore? _injectedProviders;
  final InboundAuthApi Function(String baseUrl)? _injectedAuthApi;
  SharedPreferences? _prefs;
  AiApiClient? _cached;
  String? _cachedFor;
  RunEventSource? _cachedSource;
  AiApiClient? _cachedSourceFor;
  CredentialStore? _cachedCredentials;
  AiApiClient? _cachedCredentialsFor;
  ProviderStore? _cachedProviders;
  AiApiClient? _cachedProvidersFor;

  // --- 本地记忆（只用 SharedPreferences，绝不碰密钥） ---
  static const _kLastProvider = 'comfyhub.ai.lastProviderId';
  static const _kLastModel = 'comfyhub.ai.lastModelId';
  static const _kLastEffort = 'comfyhub.ai.lastReasoningEffort';
  static const _kDraftTextPrefix = 'comfyhub.ai.draft.';
  static const _kDraftAttachPrefix = 'comfyhub.ai.draftAttachments.';

  /// Provider 清单与模型目录的来源（M6 的另一半）：**手机 = 本机库**、桌面 = 后端库。
  ///
  /// ⚠ `forceLocal` 用的是**事件源**那一位（`_source.isLocal`）—— 它与
  /// `openRunEventSource` / `openCredentialStore` / `openProviderStore` 是**同一套平台判据**
  /// （生产里都是 `Platform.isAndroid`；测试里注入本地源时它就是 true）。
  /// 不这么接的话会出现一种很难查的错：**"手机"的用例偷偷去打 HTTP**
  /// （测试进程里 `Platform.isAndroid` 恒为 false）。
  ProviderStore get _providerStore {
    final api = _api;
    if (_cachedProviders == null || _cachedProvidersFor != api) {
      _cachedProviders =
          _injectedProviders ??
          openProviderStore(api: api, forceLocal: _source.isLocal);
      _cachedProvidersFor = api;
    }
    return _cachedProviders!;
  }

  /// 这一台是不是**手机**（清单、模型目录、密钥都归本机管）。
  bool get _isPhone => _source.isLocal;

  Future<SharedPreferences> get _store async =>
      _injectedPrefs ?? (_prefs ??= await SharedPreferences.getInstance());

  /// 记住"上一次用的模型"：下次开 App 或者新建对话直接选中它，
  /// 不用每次都在聊天框里重新挑一遍。
  Future<void> _rememberModel() async {
    final prefs = await _store;
    final p = selectedProvider?.id;
    final m = selectedModel?.id;
    if (p == null || m == null) return;
    await prefs.setString(_kLastProvider, p);
    await prefs.setString(_kLastModel, m);
    await prefs.setString(_kLastEffort, reasoningEffort.wire);
  }

  /// 只把**Provider 清单**重新读一次（不重启会话、不碰草稿、不动正在跑的 Run）。
  ///
  /// 为什么需要它（总纲 §27.2 第 12 条）：手机上 Provider 的真源是**本机库**，
  /// 而「AI 模型与凭据」页新建 / 改完一个 Provider 之后，聊天页手里那份 `providers`
  /// 仍是进入页面时读取的旧清单 —— 需要切走再切回（重新执行 [load]）才能看到，
  /// 于是看起来就像"我明明建好了它却说没有"。
  ///
  /// 触发点是**打开模型选择器那一刻**（`_ModelPickerDialog.initState`）：要挑模型的时候
  /// 清单必须是最新的，而这一次重读只是本机库的一次查询（手机上一条网络请求都不打）。
  /// 仅在清单确实变化时重读模型目录 —— 未变化时调用 `_loadModels` 会使选择器无谓刷新。
  Future<void> refreshProviders() async {
    try {
      final fresh = await _overlayDeviceCredentials(
        await _providerStore.listProviders(),
      );
      final changed =
          fresh.length != providers.length ||
          !List.generate(
            fresh.length,
            (i) =>
                fresh[i].id == providers[i].id &&
                fresh[i].revision == providers[i].revision,
          ).every((same) => same);
      providers = fresh;
      if (providers.isEmpty) {
        error ??= _emptyLocalProvidersNotice;
      } else if (error == _emptyLocalProvidersNotice) {
        error = null;
      }
      if (changed) await _loadModels();
      // 跨 Provider 的完整目录：选择器按来源分组显示要的就是它（见 [catalogByProvider]）。
      // 放在"清单变没变"判据**之外** —— 模型的增删改不会动 provider 那一行，
      // 而需求是"刚添加的模型立即可选"。
      await _loadCatalog();
    } catch (e) {
      error = "读本机那份 Provider 清单失败，$e";
    }
    notifyListeners();
  }

  /// 把**每条** Provider 的模型目录各读一次（选择器按来源分组显示的数据源）。
  ///
  /// 三条纪律：
  ///  1. **逐条独立**：一条读失败只记进 [catalogIssues]，其余照常显示
  ///     —— 少一个 Provider 的模型不该让整个选择器空掉；
  ///  2. **来源与 [models] 一样**（本机库 / 后端库，见 [_modelsOf]），不许在这里另立一套；
  ///  3. **不抛**：调用方（[refreshProviders]）不该因为一条 Provider 的目录读不到而失败。
  Future<void> _loadCatalog() async {
    final modelsByProvider = <String, List<AiModel>>{};
    final issues = <String, String>{};
    for (final p in providers) {
      try {
        modelsByProvider[p.id] = await _modelsOf(p);
      } catch (e) {
        issues[p.id] = '$e';
      }
    }
    catalogByProvider = modelsByProvider;
    catalogIssues = issues;
  }

  /// 某条 Provider 的模型目录 —— **真源与 [AiWorkspaceStore._loadModels] 同一个**。
  ///
  /// 单独写一遍就会出"聊天页看得到、选择器看不到"这种自相矛盾（同一个 provider
  /// 的目录在同一台机器上只有一个真源）。
  Future<List<AiModel>> _modelsOf(AiProvider p) async =>
      _isPhone ? _providerStore.listModels(p.id) : _api.listModels(p.id);

  /// 只把**当前 Provider 的模型目录**重新读一次（与 [refreshProviders] 同一个触发点）。
  ///
  /// 与 [refreshProviders] 分开处理：否则模型声明需要重启客户端才能生效。
  /// 改的是**模型**的能力声明（补图片输入 / 勾工具 / 调思考档位），provider 行一个字节都不动
  /// —— 那边的"清单变没变"判不出来，于是聊天页手里这份旧目录一直用到重启：
  /// 发消息才被后端拒绝"模型未声明支持图片输入"。
  ///
  /// 代价是一次目录查询（手机本机库 / 桌面一个 GET），换来"打开选择器时目录也是最新的"。
  /// 原来选中的模型按 id 找回来 —— 目录重读后对象是新的，不找回来选择器会显示成空。
  Future<void> refreshModels() async {
    try {
      final rememberedId = selectedModel?.id;
      await _loadModels();
      if (rememberedId != null) {
        selectedModel =
            models.where((m) => m.id == rememberedId).firstOrNull ??
            selectedModel;
        _clampReasoningEffort();
      }
    } catch (e) {
      error = '重读模型目录失败，$e';
    }
    notifyListeners();
  }

  Future<void> _restoreRememberedModel() async {
    final prefs = await _store;
    final providerId = prefs.getString(_kLastProvider);
    final modelId = prefs.getString(_kLastModel);
    final effort = prefs.getString(_kLastEffort);
    if (providerId != null) {
      for (final p in providers) {
        if (p.id == providerId) selectedProvider = p;
      }
    }
    selectedProvider ??= providers.where((p) => p.enabled).firstOrNull;
    await _loadModels();
    if (modelId != null) {
      for (final m in models) {
        if (m.id == modelId) selectedModel = m;
      }
    }
    if (effort != null) {
      final parsed = AiReasoningEffort.parse(effort);
      if (parsed != null) reasoningEffort = parsed;
      _clampReasoningEffort();
    }
  }

  /// **预设页 → 工作台**的交接文本（「▶️运行」表示送到聊天框并跳转）。
  ///
  /// 为什么用"待取用的一格"而不是给 `AiHomePage` 加构造参数：
  /// 那个页面是 `const AiHomePage()`（导航列表里的一项，`pages[_index]` 复用同一个实例），
  /// 加参数就得把它改成非 const、还要宿主往下穿回调 —— 而它本来就不该知道"预设"这回事。
  ///
  /// 用法：预设页 `store.handoffToComposer(text)` → 宿主切到工作台 → 工作台挂载后
  /// 在 [`takeHandoff`] 里取走并填进输入框。**取走即清空**（只能被消费一次）。
  String? _pendingComposerText;

  /// 有没有等着被填进输入框的文本（工作台据此决定要不要切过去）。
  bool get hasHandoff => (_pendingComposerText ?? '').isNotEmpty;

  /// 把一段文本交给工作台的输入框。
  void handoffToComposer(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _pendingComposerText = trimmed;
    notifyListeners();
  }

  /// 取走交接文本（**取走即清空**：只能消费一次，否则每次切回工作台都会再填一遍）。
  String? takeHandoff() {
    final text = _pendingComposerText;
    _pendingComposerText = null;
    return text;
  }

  /// 输入区草稿：按会话保存。切换会话（以及把空会话删掉）都不会丢没发出去的文字。
  ///
  /// [attachments] **不传**表示"只动文字，附件那半边保持原样"：附件托盘归 Store 管
  /// （切换会话时 [_stashAttachments] 存走、进入时按草稿恢复），页面只负责把输入框
  /// 里的文字落盘。传 `const []` 才是"明确清空附件"。
  Future<void> saveDraft(
    String conversationId,
    String text, {
    List<AiAttachment>? attachments,
  }) async {
    final prefs = await _store;
    final next =
        attachments ??
        _decodeAttachments(
          prefs.getString('$_kDraftAttachPrefix$conversationId'),
        );
    if (text.trim().isEmpty && next.isEmpty) {
      await prefs.remove('$_kDraftTextPrefix$conversationId');
      await prefs.remove('$_kDraftAttachPrefix$conversationId');
      return;
    }
    await prefs.setString('$_kDraftTextPrefix$conversationId', text);
    await prefs.setString(
      '$_kDraftAttachPrefix$conversationId',
      jsonEncode(next.map((a) => a.toJson()).toList()),
    );
  }

  /// 取回草稿；没有就返回空。
  Future<({String text, List<AiAttachment> attachments})> loadDraft(
    String conversationId,
  ) async {
    final prefs = await _store;
    return (
      text: prefs.getString('$_kDraftTextPrefix$conversationId') ?? '',
      attachments: _decodeAttachments(
        prefs.getString('$_kDraftAttachPrefix$conversationId'),
      ),
    );
  }

  /// 草稿里的附件是 JSON 里的一段，解坏了就当没有（不能影响主流程）。
  static List<AiAttachment> _decodeAttachments(String? raw) {
    final out = <AiAttachment>[];
    if (raw == null || raw.isEmpty) return out;
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        for (final e in list.whereType<Map>()) {
          final m = Map<String, dynamic>.from(e);
          out.add(
            AiAttachment(
              // id 要一起存：草稿恢复出来的附件已经在后端了，重发时直接引用，不必再传一次
              id: m['id']?.toString(),
              name: (m['name'] ?? '').toString(),
              modality: m['modality']?.toString(),
              mimeType: (m['mimeType'] ?? 'application/octet-stream')
                  .toString(),
              sizeBytes: (m['sizeBytes'] as num?)?.toInt() ?? 0,
              width: (m['width'] as num?)?.toInt(),
              height: (m['height'] as num?)?.toInt(),
              localPath: m['localPath']?.toString(),
            ),
          );
        }
      }
    } catch (_) {
      // 坏草稿不抛异常
    }
    return out;
  }

  Future<void> _clearDraft(String conversationId) async {
    final prefs = await _store;
    await prefs.remove('$_kDraftTextPrefix$conversationId');
    await prefs.remove('$_kDraftAttachPrefix$conversationId');
  }

  /// 某个 Skill 的**详情**（元数据 + 正文）。
  ///
  /// 列表只给元数据、正文不在里面（磁盘是真源、刻意不缓存），所以"点开一份技能"
  /// 必须现读一次。这里只做转发，路径与令牌都跟着 [_api] 那一份走 ——
  /// 页面不要自己 new 一个客户端（换后端地址后旧实例会打到旧端口）。
  Future<AiSkillDetail> skillDetail(String name) => _api.skillDetail(name);

  AiApiClient get _api {
    final injected = _injected;
    if (injected != null) return injected;
    final base = baseUrlProvider!();
    if (_cached == null || _cachedFor != base) {
      _cached?.dispose();
      // 令牌**不用显式接**：`AiApiClient` 默认就读进程内那一份（[PairingTokenCache]），
      // 于是"某个页面忘了带令牌"这类漏法从根上没有了 —— 2026-09-24 真机验收真踩过
      _cached = AiApiClient(base);
      _cachedFor = base;
    }
    return _cached!;
  }

  /// **Run 与持久化的来源**（M3.2 ②）。
  ///
  /// 手机（Android）上它指向**本地 Kotlin harness**：会话、消息、事件全在手机本地库，
  /// 桌面不在线也照样能聊；其余平台转发给 HTTP 后端。
  ///
  /// ⚠ 分叉只在这一处：`send()` / `_consumeRun()` / `openConversation()` 等**一律走 `_source`**，
  /// 不许再直接调 `_api.startRun` / `_api.runEvents` —— 只换事件流、持久化仍打远端的话，
  /// 离线时是"事件有、会话查不到"，界面一个字都不长，两端还都不报错。
  RunEventSource get _source {
    final injected = _injectedSource;
    if (injected != null) return injected;
    final api = _api;
    // 与 `_api` 一样按后端地址缓存：设置里改了地址要换一个新的来源
    if (_cachedSource == null || !identical(_cachedSourceFor, api)) {
      _cachedSource = openRunEventSource(api: api);
      _cachedSourceFor = api;
    }
    return _cachedSource!;
  }

  /// **凭据的来源**（M6）。
  ///
  /// 与 [_source] 同一个判据、同一个理由：手机上 Run 由本地 harness 执行、会话落在本地库，
  /// 那"这把 key 在不在手上"也必须问**本机** —— 桌面的 key 不下行（总纲 §3.3），
  /// 用桌面的状态显示"已配置"会导致发送时返回 401。
  CredentialStore get credentials {
    final injected = _injectedCredentials;
    if (injected != null) return injected;
    final api = _api;
    if (_cachedCredentials == null || !identical(_cachedCredentialsFor, api)) {
      _cachedCredentials = openCredentialStore(api: api);
      _cachedCredentialsFor = api;
    }
    return _cachedCredentials!;
  }

  // --- Provider / 模型 ---
  List<AiProvider> providers = const [];
  List<AiModel> models = const [];
  AiProvider? selectedProvider;
  AiModel? selectedModel;

  /// **每条 Provider 各自的模型目录**（`providerId → 模型`）。
  ///
  /// 为什么不能只留 [models]：它只是**当前选中那条**的目录，于是工作台里
  /// "换 Provider"无处可去 —— 新建的 Provider 永远无法选中（表现为：
  /// 「新加入的 provider 无法在工作台中选用」）。选择器改成按来源分组列出之后，
  /// 这里就是那一组一组的数据源。
  ///
  /// ⚠ 它是**打开选择器那一刻**才拉的（[refreshProviders]），不是冷启动就拉：
  /// 冷启动就为每条 Provider 挨个发一次目录请求，启动会无谓地慢下来。
  Map<String, List<AiModel>> catalogByProvider = const {};

  /// 某条 Provider 的目录读失败时的原因（`providerId → 人话`）。
  ///
  /// 单独一个字段而不是并进 [error]：一条 Provider 挂了不该让整页都变成错误态，
  /// 但界面上必须**如实标出是哪一条**（否则会被理解为"它没有模型"）。
  Map<String, String> catalogIssues = const {};

  // --- 会话 / 消息 ---
  List<AiConversation> conversations = const [];
  AiConversation? conversation;
  List<AiMessage> messages = const [];

  // --- Skills（M5） ------------------------------------------------------
  /// 后端扫出来的 skills（磁盘是真源，**不做本地缓存**：改完立刻重拉）。
  List<AiSkill> skills = const [];
  String? skillsError;

  /// 这份 [skills] 是不是**手机本机投放口**里的（桌面连不上时的回落）。
  ///
  /// 界面据此显示"只列了手机本机的"：数量少是正常的，不能误认为
  /// 桌面上的 skill 被删了。
  bool skillsLocalOnly = false;

  /// skills 投放口的位置（把 skill 拷进这个文件夹就算装好）。
  AiSkillRoots? skillRoots;

  /// 刷新 / 删除 / 导入进行中：界面据此显示进度并防重复点击。
  bool skillsBusy = false;

  /// 默认 Skill 组合（必载 / 默认 / 可选三档）的出厂定义 + 本机落地情况。
  ///
  /// 出厂名单只在后端有一份；这里只是它的一次快照。为空有两种情况：
  /// 还没拉到（[skillBundlesError] 为空）与拉失败（[skillBundlesError] 非空）。
  List<AiSkillBundle> skillBundles = const [];
  String? skillBundlesError;

  /// 组合编辑器里**用户当前勾上**的名字（按组合名分组）。
  ///
  /// 只存内存：这是"这一轮想用哪几份"的临时选择，退出应用不该惦记着上次的勾选 ——
  /// 出厂默认是可预期的，记住上次的勾选反而会让下一轮悄悄少加载一份。
  final Map<String, Set<String>> _bundleChosen = {};

  /// 某个组合当前勾上的名字；还没动过时就是它的出厂默认。
  List<String> chosenFor(String bundleName) {
    final chosen = _bundleChosen[bundleName];
    if (chosen != null) return chosen.toList();
    final bundle = bundleNamed(bundleName);
    return bundle?.defaultNames ?? const [];
  }

  /// 按组合名找一组（找不到返回 null；界面据此显示"这一组不在了"）。
  AiSkillBundle? bundleNamed(String bundleName) {
    for (final bundle in skillBundles) {
      if (bundle.name == bundleName) return bundle;
    }
    return null;
  }

  /// 勾选 / 取消一份 skill。必载项**改不动**（返回 false，界面据此保持勾上）。
  bool toggleBundleSkill(String bundleName, String skillName) {
    final bundle = bundleNamed(bundleName);
    if (bundle == null) return false;
    if (bundle.requiredNames.contains(skillName)) return false;
    final chosen = _bundleChosen.putIfAbsent(
      bundleName,
      () => bundle.defaultNames.toSet(),
    );
    if (!chosen.remove(skillName)) chosen.add(skillName);
    notifyListeners();
    return true;
  }

  /// 恢复某个组合的出厂默认勾选。
  void resetBundleChoice(String bundleName) {
    _bundleChosen.remove(bundleName);
    notifyListeners();
  }

  /// 这次 Run 要随请求带走的组合勾选（组合名 → 已勾上的名字）。
  ///
  /// 出厂组合还没拉到时返回空表，由后端按出厂默认判定；拉到了就带全量勾选，
  /// 连"把默认项全部取消"也能如实传到后端，不会退化成默认启用。
  Map<String, List<String>> bundleChoicesForRun() => {
    for (final bundle in skillBundles) bundle.name: chosenFor(bundle.name),
  };

  // --- 长期记忆（M6） ----------------------------------------------------
  /// 跨对话保留的偏好 / 约定；每次 Run 由后端注入系统提示。
  AiMemory memory = const AiMemory();
  String? memoryError;
  bool memoryBusy = false;

  // --- 会话状态（S2） ----------------------------------------------------
  /// 跨轮次保留的当前任务 / 计划 / 事实 / 未决问题（只读，桌面）。
  AiSessionState sessionState = const AiSessionState();
  String? sessionStateError;
  bool sessionStateBusy = false;

  // --- 工具清单（M4） ----------------------------------------------------
  /// 只用来在工具卡上显示分类图标；拿不到不影响聊天。
  List<AiToolInfo> tools = const [];

  // --- 权限档 -------------------------------------------------------------
  /// `ask`（默认，需要审批的工具需手动批准）/ `full`（自动允许，AI 无需批准）。
  ///
  /// 真源在后端（`ai.tools.policy`，每次 Run 现读），这里只是界面上的镜像：
  /// 切档写回后端后，**下一次回复立刻生效**（后端会把那段规则即时注入系统提示）。
  String permissionMode = AiToolPolicy.modeAsk;

  bool get fullPermission => permissionMode == AiToolPolicy.modeFull;

  /// 当前权限档的界面名称（生成中的回复气泡需显示它）。
  String get permissionLabel =>
      fullPermission ? AiToolPolicy.modeFullLabel : AiToolPolicy.modeAskLabel;

  /// 正在切换权限档：按钮据此禁用，避免连点。
  bool permissionBusy = false;

  // --- 输入区 ---
  final List<AiAttachment> attachments = [];

  /// 附件正在上传（M3）：期间禁止发送，托盘显示进度。
  bool uploadingAttachments = false;

  /// 思考强度（AIH-056）：只有当前模型声明了可选档位时才有意义。
  AiReasoningEffort reasoningEffort = AiReasoningEffort.off;

  AiPreflightResult? preflight;

  /// **当前会话**是否有一轮在飞（输入区上方的"正在生成"归它管）。
  ///
  /// 自 2026-11-27 起它**只表示这一条会话**：不同会话各自跑自己的 Run，互不阻塞
  /// （以前的全局 `sending` 让"在 A 里等回复"变成"在 B 里也发不出去、只能排队"）。
  /// 真源是 [_activeRuns] 里当前会话那一条；其它会话的在飞状态看 [isConversationBusy]。
  bool get sending => isConversationBusy(conversation?.id);

  bool loading = false;
  String? error;

  /// 排队等待发送的提问，**按提交顺序**。
  ///
  /// 生成中再提交不会再被拒绝（以前 `sendBlockReason` 直接挡掉），而是排到这里；
  /// 当前这一轮结束后自动按顺序发出。「立即推送」把某一条挪到队首，
  /// 并让当前这一轮在**动作边界**收尾（见 [pushQueuedNow]）。
  final List<AiQueuedMessage> queuedMessages = [];

  /// 队列表里每条的唯一 id（防重复点、给界面做 key）。
  int _queuedSeq = 0;

  /// 队列正在被泵出（防重入：收尾处与 `sendMessage` 两处都会触发下一次发送）。
  bool _pumping = false;

  /// 当前会话的 token 汇总（AIH-057），由消息里的 usage 聚合而来。
  AiUsageSummary get usageSummary => AiUsageSummary.of(messages);

  /// 正在执行的 Run（用于"停止"按钮，AIH-022）。
  ///
  /// **按会话记**（2026-11-27 起）：`conversationId → runId`。一个 App 里可以同时跑
  /// 好几条（不同会话各一轮），同一会话仍然只有一轮 —— 那一条的后续提问进队列。
  /// 这里存的是**用户自己的预期**（哪条会话在跑），不是后端的事实，所以切会话时不清空。
  final Map<String, String> _activeRuns = {};

  /// 这条会话有没有一轮在飞。
  ///
  /// ⚠ 收尾顺序：`_consumeRun` 的 `finally` 里**先删 [_activeRuns] 再 `await`**（对齐库、
  /// 同步推拉）。否则"最后几行 await 期间发下一条"会看到旧状态，被当成"正忙"而进队列，
  /// 而队列泵只在这个 Run 真正结束时才跑一次 —— 那条提问就一直等到下一条消息才发。
  bool isConversationBusy(String? conversationId) =>
      conversationId != null && _activeRuns.containsKey(conversationId);

  /// 全部空闲（没有任何会话在跑）。
  bool get anyRunning => _activeRuns.isNotEmpty;

  /// 用户点了「停止」的会话集合。取消**不是**失败：收尾时据此跳过失败通知。
  ///
  /// 每次发起新一轮时把**这条会话**清掉（`_sendNow` / `retry`），`_consumeRun` 收尾时
  /// 消费掉自己那一条。按会话记，是因为同时可能有好几条在跑：在 A 点停止，
  /// 不能让 B 那一轮的收尾也当成"用户停止"而漏掉失败通知。
  final Set<String> _stopRequested = {};

  /// **正在流式生成的那条助手消息**：
  /// 「AI 正在生成」的转圈动画要画在**它自己那个气泡的底部**，而不是页脚浮层。
  ///
  /// 三条件缺一不可：
  ///   · 这条消息所属的会话在飞（[_activeRuns]）—— **这一轮还活着**。
  ///     光看消息状态是不够的：库里可能留着一条 `streaming` 的旧回复（流中断、App 被杀），
  ///     只按状态画就会让那条老气泡永远转圈，而它其实早就没人推了；
  ///     也不能只看"当前会话在飞"：同时跑着两条会话时，B 的那条流式气泡
  ///     会被画到 A 的头上（转圈挂在不该转的那一格）；
  ///   · 列表里最后一条助手消息状态是 `streaming` —— 正在写的就是它。
  ///
  /// 不另存一个 id 字段：那样就多了一份可能与 `messages` 不一致的状态，
  /// 而重试（助手消息 id 会换一条）正好是容易忘记同步的地方。
  AiMessage? get streamingMessage {
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      if (m.isUser) continue;
      if (m.status != 'streaming') {
        // 末尾的助手消息已经是终态，说明这一轮没有在飞的了
        return null;
      }
      // 这条消息不属于任何在飞的会话：要么是别的会话的旧流式气泡，要么它那一轮
      // 早就不推了（App 被杀 / 流中断），两种情况都不该再转圈。
      return _activeRuns.containsKey(m.conversationId) ? m : null;
    }
    return null;
  }

  // -----------------------------------------------------------------------
  //  「AI 正在等待回答」的提问
  // -----------------------------------------------------------------------

  /// 提问接管输入区时那个"自己输入答案"文本框的焦点。
  ///
  /// 放在 Store 上是为了让**气泡里的提问卡**能说"去下面那个框里打字"：
  /// 卡片与输入区隔着好几层组件，回调传下去会污染一大串构造参数，
  /// 而焦点本身是"这一轮提问"的状态，本来就属于 Store。
  final FocusNode pendingQuestionFocus = FocusNode(
    debugLabel: 'ask-user-question',
  );

  /// **当前等待回答的提问**（没有则返回 null）。
  ///
  /// 输入区据此决定"由提问接管，还是显示普通输入框"（表现为：
  /// "在调用 ask_user_question 时，将原来聊天详情下部的模块替换（输入框等）"）。
  ///
  /// "还在等"的判据 = 有提问 && 还没 `answered`。**不看 Run 状态**：
  /// 提问闸门是挂在 Run 里的（Run 还没结束），而 `sending` 只表示这次 Run 活着。
  AiQuestion? get pendingQuestion {
    AiQuestion? best;
    void consider(AiToolCallState call, {required bool byName}) {
      // 结尾提问（`ask_follow_up`）**不接管输入区**：它属于"这一轮已经结束、等用户
      // 下一条消息"，不是"模型原地等答案"。接管了就会把普通输入框占掉。
      if (call.name == 'ask_follow_up') return;
      // 名字只在流式那一条路上可靠（`tool.requested` 给的名字），历史消息里可能缺失 ——
      // 所以第二遍兜底时**不看名字**，只看"有没有一条还没回答的提问"。
      if (byName && call.name != 'ask_user_question') return;
      for (final q in call.allQuestions) {
        if (q.answered) continue;
        // 同一张卡里取**题号最大**的那条（= 最后收到的一题）
        if (best == null || q.index >= best!.index) best = q;
      }
    }

    // 只有**属于当前会话**的那几条才算：并发之后别的会话的实时工具调用也挂在这里，
    // 不按会话分开的话，A 在等回答时切到 B，输入区也会被 A 那张卡接管。
    final current = conversation?.id;
    bool onThisPage(String messageId) {
      final owner = _ownerOfMessage(messageId);
      // 没有归属记录的（历史消息 / 老路径）按"就在这一页上"处理，不能因为缺一条
      // 记录就把提问吞掉 —— 那会让加载出来的老会话里已有的提问卡突然消失。
      return owner == null || owner == current;
    }

    for (final entry in _liveToolCalls.entries) {
      if (!onThisPage(entry.key)) continue;
      for (final call in entry.value) {
        consider(call, byName: true);
      }
    }
    if (best != null) return best;
    for (final m in messages) {
      for (final call in AiToolCallState.listFromParts(m.parts)) {
        consider(call, byName: true);
      }
    }
    if (best != null) return best;
    // 兜底：**不看名字**，只看"有没有一条还没回答的提问"。
    // 而"是否存在提问"这一事实已足够（否则输入区不会接管）。
    for (final entry in _liveToolCalls.entries) {
      if (!onThisPage(entry.key)) continue;
      for (final call in entry.value) {
        consider(call, byName: false);
      }
    }
    if (best != null) return best;
    for (final m in messages) {
      for (final call in AiToolCallState.listFromParts(m.parts)) {
        consider(call, byName: false);
      }
    }
    return null;
  }

  /// 这条消息属于哪条会话（先看"作为某轮助手消息开跑"的记录，再看插气泡时的记录）。
  String? _ownerOfMessage(String messageId) =>
      _activeRunOwners[messageId] ?? _messageOwners[messageId];

  /// **整张提问卡**：与 [pendingQuestion] 同一组（同 `groupId`）的所有题，按题号排。
  ///
  /// 多问改造（2026-09-22）之后，一次 `ask_user_question` 会生成 N 条同组的提问，
  /// 后端的 `user.question` 也是**一题一条事件** —— 界面必须把这几条一起画成
  /// "一张卡分 N 页"，否则第 2 题起就看不见，而模型那边要等**整组**答完（Run 挂到超时）。
  List<AiQuestion> get pendingQuestions {
    final one = pendingQuestion;
    if (one == null) return const [];
    List<AiQuestion> groupOf(AiToolCallState call) =>
        call.allQuestions.where((q) => q.key == one.key).toList();
    final current = conversation?.id;
    for (final entry in _liveToolCalls.entries) {
      final owner = _ownerOfMessage(entry.key);
      if (owner != null && owner != current) continue;
      for (final call in entry.value) {
        final g = groupOf(call);
        if (g.isNotEmpty) return g;
      }
    }
    for (final m in messages) {
      for (final call in AiToolCallState.listFromParts(m.parts)) {
        final g = groupOf(call);
        if (g.isNotEmpty) return g;
      }
    }
    return [one];
  }

  // -----------------------------------------------------------------------
  //  流式期间的刷新节流（避免快速滑动 / 展开流式思考时卡顿）
  // -----------------------------------------------------------------------

  /// 流式增量攒下的"待通知"标记与定时器（见 [_notifyStreaming]）。
  bool _streamDirty = false;
  Timer? _streamFlush;

  /// 一帧最多通知一次（约 16ms）。
  ///
  /// 上游逐字回包时**每一个字**都会触发一次状态变化，直接 `notifyListeners()` 等于
  /// 每秒重建几十次界面：滚动条跟着跳、Markdown 跟着重排、长回复越流越卡。
  /// 攒到下一帧再通知，肉眼完全看不出差别（60fps 就是 16ms），
  /// 但重建次数从"每个字一次"降到"每帧一次"。
  void _notifyStreaming() {
    _streamDirty = true;
    _streamFlush ??= Timer(const Duration(milliseconds: 16), () {
      _streamFlush = null;
      if (!_streamDirty) return;
      _streamDirty = false;
      // **后台会话的逐字回包不通知界面**（并发之后这条尤其重要）：
      // A 在后台长正文、用户正在看 B，若照常通知，B 那边每一帧都会跟着重建，
      // 长回复 + 长对话就会在"别的会话正在生成"时卡顿。
      // 正文本身照旧攒在 `_liveText` / 实时段里，切回 A 时由 `_overlayInflight`
      // 一次性盖回去，一个字都不丢。
      if (!_activeRunOwners.containsValue(conversation?.id)) return;
      notifyListeners();
    });
  }

  /// 把攒着的通知丢掉、立刻通知一次。
  ///
  /// 用在"必须当场看到"的时刻（消息完成、工具卡状态变化、Run 结束）：
  /// 既不能让这些变化等下一个 16ms，也不能让攒着的那次通知再补发一次。
  void _notifyNow() {
    _streamFlush?.cancel();
    _streamFlush = null;
    _streamDirty = false;
    notifyListeners();
  }

  /// 每条消息**流式实时状态**的版本号（思考增量 / 工具卡状态）。
  ///
  /// 消息列表按"这条 `AiMessage` 实例有没有变"来跳过重建（见 `_MessageBubbleSlot`），
  /// 而思考增量、工具卡状态**不改 `AiMessage` 实例**（它们挂在实时状态上）。
  /// 有这个版本号，那两类变化才不会被误判成"没变"。
  ///
  /// 刻意做成**按消息**的：全局计数器会让"正在流式的那一条"每来一个字就把
  /// 一屏历史气泡全部标脏 —— 那就等于没省。`_liveRevisionOf()` 只看这一条。
  final Map<String, int> _liveRevisions = {};

  /// 这条消息的实时状态版本（没有实时状态就是 0）。
  int liveRevisionOf(String messageId) => _liveRevisions[messageId] ?? 0;

  void _bumpLiveRevision(String messageId) {
    _liveRevisions[messageId] = (_liveRevisions[messageId] ?? 0) + 1;
  }

  /// 当前未接通的能力，用**明确文案**说明，不得显示成功。
  String? notice;

  bool get hasProvider => selectedProvider != null;

  /// 发送按钮是否可用（只看"状态"，不看正文）。
  ///
  /// 生成中同样可用：按下去会把这条提问排进队列（见 [queuedMessages]）。
  bool get canSend => sendBlockReason() == null;

  /// 这一次发送会不会被拒：可以发返回 `null`，否则返回**为什么不能发**。
  ///
  /// 这是准入判断的**唯一真源**（[send] 自己也用它），而且必须是**同步**的：
  /// 页面得在"清空输入框"之前就知道能不能发 —— 以前是"先清空、再由 send() 拒绝"，
  /// 因此"生成中再次按回车"会把刚输入的文本**静默丢弃**
  /// （只能手动复制上一条重发）。被拒时输入内容不得改动。
  ///
  /// ⚠ **生成中不算被拒**：那时 [sendMessage] 会把提问排进队列，页面照常清空输入框。
  String? sendBlockReason() {
    if (uploadingAttachments) return '附件还在上传，等它传完再发（免得只发出去一半）。';
    // 手机：规则工件（系统提示 / 工具描述 / 安全横幅）只有桌面能产出（R13）。
    // 一份都没有时**不许开跑** —— 否则模型会拿着一套瞎编的规则回答（R13 的另一面）。
    if (_source.isLocal && kitIssue != null) {
      return '本机还没有可用的规则工件（run-kit）。$kitIssue';
    }
    if (!(preflight?.allowed ?? true)) {
      return '有附件未通过准入，已阻断发送。${preflight!.blockers.join('。')}';
    }
    if (selectedProvider == null || selectedModel == null) {
      return '请先选择 Provider 与模型（设置 → AI 模型）';
    }
    // 有未上传成功的附件时禁止发送：否则会误认为图片已发送，实际只发送了文字
    if (!attachments.every((a) => a.hasId || isLocalOnlyAttachmentId(a.id))) {
      return '有附件还没上传成功，已阻断发送。请移除它们或重新选择文件。';
    }
    // 手机上的 Run 由本机 harness 执行，模型只认**本机文件**。上传成功不等于
    // 本机那份还在（草稿跨重启 / 系统清过缓存 / 上一次同名文件已删）——
    // 没有路径就必须拦住：否则界面显示"带了图"，模型收到的却只有文字（R9）。
    if (_source.isLocal) {
      final missing = attachments
          .where((a) {
            final path = a.localPath;
            return path == null || path.isEmpty || !File(path).existsSync();
          })
          .map((a) => a.name)
          .toList();
      if (missing.isNotEmpty) {
        return '这些附件在本机找不到原件：${missing.join('、')}。'
            '请移除后重新选择文件再发（模型读不到图，发出去只会按文字回答）。';
      }
    }
    return null;
  }

  // -----------------------------------------------------------------------
  //  Skills（M5 / AIH-037 ~ AIH-045）
  // -----------------------------------------------------------------------

  /// 拉一次 skills 列表。失败**不抛异常**（右侧栏不该因为 skills 挂了就整页报错），
  /// 只把原因记进 [skillsError]。
  ///
  /// 桌面连不上时**回落本机投放口**（手机专有）：随包种进来的那几份提示词 skill
  /// 本来就在手机上，`/技能` 与右侧栏不该因此变空。回落成功就置
  /// [skillsLocalOnly]，界面据此如实说明"只列了本机的"；本机也空才报错。
  Future<void> reloadSkills() async {
    skillsBusy = true;
    skillsError = null;
    notifyListeners();
    try {
      // 投放口路径只问一次（它是后端算出来的绝对路径，运行期不会变）
      skillRoots ??= await _api.skillRoots();
      skills = await _api.listSkills();
      skillsLocalOnly = false;
      // 组合的落地情况按同一份清单算（必载装没装），所以跟列表一起拉。
      await reloadSkillBundles();
    } catch (e) {
      final local = await _localSkillsOrEmpty();
      if (local.isNotEmpty) {
        skills = local;
        skillsLocalOnly = true;
      } else {
        skillsError = '$e';
      }
    } finally {
      skillsBusy = false;
      notifyListeners();
    }
  }

  /// 数据目录换过之后，把定位跟着数据目录走的界面数据全部重读一遍。
  ///
  /// 后端进程用 `--db` / `--storage` 固定了库与产物目录，所以换目录必须重启后端；
  /// 但只重启后端还不够 —— 前端手里缓存的 Skills 投放口路径、技能列表、长期记忆、
  /// 工具清单、Provider 和会话仍是旧目录那一份，要当场作废重拉，否则看起来像
  /// "换了数据目录却没生效"。
  Future<void> reloadAfterDataDirChange() async {
    // 投放口路径跟着数据目录走：它是后端算出来的绝对路径，不能沿用旧目录那份。
    skillRoots = null;
    await reloadSkills();
    await reloadTools();
    await loadMemory();
    await loadPermissionMode();
    await refreshProviders();
    if (_source.isLocal) {
      notifyListeners();
      return;
    }
    try {
      final next = await _source.listConversations();
      conversations = next;
      final current = conversation;
      final stillHere = current != null && next.any((c) => c.id == current.id);
      if (!stillHere) {
        // 当前会话属于旧库：在新库里按冷启动的规则落到一条可用会话。
        await _startFreshConversation();
      } else {
        await _reloadMessages(current.id);
        await loadSessionState(silent: true);
      }
      error = null;
    } catch (e) {
      error = '读取新位置的对话失败，$e';
    }
    notifyListeners();
  }

  /// 拉默认 Skill 组合（必载 / 默认 / 可选三档）。
  ///
  /// 失败**不抛异常**，原因记进 [skillBundlesError]：组合是辅助信息，
  /// 拉不到不该让 Skills 页整页报错 —— 但编辑器里要如实说"这份没拉到"，
  /// 不能显示成"这一组一个 skill 都没有"（那两句读起来是两回事）。
  Future<void> reloadSkillBundles() async {
    try {
      skillBundles = await _api.skillBundles();
      skillBundlesError = null;
    } catch (e) {
      skillBundlesError = '$e';
    } finally {
      notifyListeners();
    }
  }

  /// 本机投放口（桌面离线时的回落）：非本地源 / 桥没答都返回空表。
  Future<List<AiSkill>> _localSkillsOrEmpty() async {
    final local = _source;
    // 注意：`RunEventSource` 与 `LocalSkillSource` **互不继承**（远端源没有本机 skill 这回事），
    // 所以这里必须显式转型 —— `is` 只会把变量收窄到"声明类型的子类型"，收不到无关接口。
    if (local is! LocalSkillSource) return const [];
    try {
      return await (local as LocalSkillSource).localSkills();
    } catch (e) {
      // 桥接同样失败：把回落失败记入日志，界面上仍显示"拉取失败"的原文，
      // 而不是假装"本机一个 skill 都没有"。
      debugPrint('[M5] 本机 skill 列表也读不出来：$e');
      return const [];
    }
  }

  /// 重新扫描投放口：**给"拷进来但没写 frontmatter"的 skill 自动补上并登记**，
  /// 然后刷新列表。无需重启应用或点击"导入"。
  Future<({bool ok, String message})> rescanSkills() async {
    skillsBusy = true;
    notifyListeners();
    try {
      final result = await _api.rescanSkills();
      skills = result.skills;
      skillsError = null;
      return (ok: result.errors.isEmpty, message: result.summary);
    } catch (e) {
      return (ok: false, message: '重新扫描失败，$e');
    } finally {
      skillsBusy = false;
      notifyListeners();
    }
  }

  /// 删除自定义 skill；成功后重拉列表（磁盘是真源）。内置 skill 会被后端拒绝，
  /// 这里把后端的原话返回给调用方去弹提示。
  Future<({bool ok, String message})> deleteSkill(String name) async {
    skillsBusy = true;
    notifyListeners();
    try {
      final deleted = await _api.deleteSkill(name);
      if (!deleted) {
        return (ok: false, message: '没有删掉「$name」，它可能已经不在了');
      }
      skills = await _api.listSkills();
      skillsError = null;
      return (ok: true, message: '已删除 skill「$name」');
    } catch (e) {
      return (ok: false, message: '删除「$name」失败，$e');
    } finally {
      skillsBusy = false;
      notifyListeners();
    }
  }

  /// 停用 / 启用一个 skill（内置与自定义均允许）。停用只影响对话，不改动文件。
  Future<({bool ok, String message})> setSkillEnabled(
    String name,
    bool enabled,
  ) async {
    skillsBusy = true;
    notifyListeners();
    try {
      final updated = await _api.setSkillEnabled(name, enabled);
      skills = [
        for (final skill in skills)
          skill.name == updated.name ? updated : skill,
      ];
      skillsError = null;
      return (
        ok: true,
        message: enabled ? '已启用 skill「$name」' : '已停用 skill「$name」',
      );
    } catch (e) {
      return (ok: false, message: '${enabled ? "启用" : "停用"}「$name」失败，$e');
    } finally {
      skillsBusy = false;
      notifyListeners();
    }
  }

  /// 长期记忆（M6）：读回来给右侧栏显示 / 编辑。
  ///
  /// [silent] 供"AI 调用 `remember`"路径使用：
  /// 它发生在一次 Run 的中间，右侧栏的「长期记忆」面板必须当场跟上条数，
  /// 但**不得**把编辑按钮改为加载状态（该反馈仅用于手动编辑，见 [memoryBusy]）。
  /// 失败同样静默 —— 这条路径是"顺带对齐一下"，失败不该盖掉面板上原有的错误说明。
  Future<void> loadMemory({bool silent = false}) async {
    if (!silent) {
      memoryBusy = true;
      notifyListeners();
    }
    try {
      memory = await _api.memory();
      memoryError = null;
      if (silent) notifyListeners();
    } catch (e) {
      if (!silent) memoryError = '$e';
    } finally {
      if (!silent) {
        memoryBusy = false;
        notifyListeners();
      }
    }
  }

  /// 会话状态（S2）：当前任务 / 计划 / 事实 / 未决问题。
  ///
  /// **桌面只读**：手机上没有这条端点（状态文件在桌面），所以手机端直接跳过 ——
  /// 不去打一个注定失败的请求，也不在右侧栏画一张只能显示错误的卡。
  /// [silent] 给"`session_state` 工具刚写完"那条路径用：不闪加载态，成功才刷新。
  Future<void> loadSessionState({bool silent = false}) async {
    final id = conversation?.id;
    if (id == null || id.isEmpty || _isPhone) return;
    if (!silent) {
      sessionStateBusy = true;
      notifyListeners();
    }
    try {
      sessionState = await _api.sessionState(id);
      sessionStateError = null;
      notifyListeners();
    } catch (e) {
      // 静默路径不覆盖已有的错误说明（顺带对齐失败不该抹掉上一次的真错误）。
      //
      // ⚠ 例外：**状态文件读不了**（`AiSessionStateUnreadable`）必须报出来 ——
      // 它不是"这次没拉到"，而是"磁盘上那份读不出来"。静默吞掉的话，右侧栏那张卡
      // 会停在上一次的数据上，看起来一切正常（2026-12-11 审计 P1-2）。
      final mustReport = !silent || e is AiSessionStateUnreadable;
      if (mustReport) {
        sessionStateError = '$e';
        notifyListeners();
      }
    } finally {
      if (!silent) {
        sessionStateBusy = false;
        notifyListeners();
      }
    }
  }

  /// 整篇保存（编辑器修改完成后）。
  Future<({bool ok, String message})> saveMemory(String content) async {
    memoryBusy = true;
    notifyListeners();
    try {
      memory = await _api.saveMemory(content);
      memoryError = null;
      return (ok: true, message: '长期记忆已保存（${memory.entryCount} 条）');
    } catch (e) {
      memoryError = '$e';
      return (ok: false, message: '保存失败，$e');
    } finally {
      memoryBusy = false;
      notifyListeners();
    }
  }

  /// 追加一条。
  Future<({bool ok, String message})> addMemory(String content) async {
    memoryBusy = true;
    notifyListeners();
    try {
      memory = await _api.appendMemory(content);
      memoryError = null;
      return (ok: true, message: '已添加（共 ${memory.entryCount} 条）');
    } catch (e) {
      memoryError = '$e';
      return (ok: false, message: '添加失败，$e');
    } finally {
      memoryBusy = false;
      notifyListeners();
    }
  }

  /// 按下标删除几条（界面的单条 / 批量删除）。
  ///
  /// 下标由界面从 `memory.entries` 里选中给出，与后端的行序同源。
  Future<({bool ok, String message})> deleteMemoryEntries(
    List<int> indices,
  ) async {
    if (indices.isEmpty) return (ok: true, message: '没有选中任何一条');
    memoryBusy = true;
    notifyListeners();
    try {
      memory = await _api.deleteMemoryEntries(indices);
      memoryError = null;
      return (
        ok: true,
        message: '已删除 ${indices.length} 条（剩 ${memory.entryCount} 条）',
      );
    } catch (e) {
      memoryError = '$e';
      return (ok: false, message: '删除失败，$e');
    } finally {
      memoryBusy = false;
      notifyListeners();
    }
  }

  /// 「待复核」里点「确认」（2026-12-23）：用户看过了、留着。
  ///
  /// 确认过的条目从此受保护，AI 的 supersedes 不能再替换它。
  Future<({bool ok, String message})> confirmMemoryEntries(
    List<int> indices,
  ) async {
    if (indices.isEmpty) return (ok: true, message: '没有选中任何一条');
    memoryBusy = true;
    notifyListeners();
    try {
      memory = await _api.confirmMemoryEntries(indices);
      memoryError = null;
      return (ok: true, message: '已确认 ${indices.length} 条（剩 ${memory.review.length} 条待复核）');
    } catch (e) {
      memoryError = '$e';
      return (ok: false, message: '确认失败，$e');
    } finally {
      memoryBusy = false;
      notifyListeners();
    }
  }

  /// 清空（不可逆，界面必须先确认）。
  Future<({bool ok, String message})> clearMemory() async {
    memoryBusy = true;
    notifyListeners();
    try {
      memory = await _api.clearMemory();
      memoryError = null;
      return (ok: true, message: '长期记忆已清空');
    } catch (e) {
      memoryError = '$e';
      return (ok: false, message: '清空失败，$e');
    } finally {
      memoryBusy = false;
      notifyListeners();
    }
  }

  /// 注册 / 覆盖一个自定义 skill（AI 或界面登记）。
  Future<({bool ok, String message})> registerSkill({
    required String name,
    required String description,
    String? whenToUse,
    required String content,
  }) async {
    try {
      final saved = await _api.createSkill(
        name: name,
        description: description,
        whenToUse: whenToUse,
        content: content,
      );
      skills = await _api.listSkills();
      skillsError = null;
      notifyListeners();
      return (ok: true, message: '已注册 skill「${saved.name}」');
    } catch (e) {
      notifyListeners();
      return (ok: false, message: '注册失败，$e');
    }
  }

  /// 工具清单：气泡上的分类图标要用。失败静默（非关键路径）。
  Future<void> reloadTools() async {
    try {
      tools = await _api.listTools();
    } catch (_) {
      // 旧后端 / 临时不可用：图标按名称推断，不提示
    }
    notifyListeners();
  }

  /// 读一次权限档（真源在后端策略里）。失败静默：拿不到就按最保守的「询问」显示。
  Future<void> loadPermissionMode() async {
    try {
      final policy = await _api.toolPolicy();
      permissionMode = policy.permissionMode;
      notifyListeners();
    } catch (_) {
      // 后端不可用：保持当前显示，发送时后端自己还有一道判定
    }
  }

  /// 切换权限档（询问 / 自动允许（无需批准））。
  ///
  /// **先写后端再改界面**：这是权限，不能"界面看着切了、后端其实没切"。
  /// 是**全局**设置（存在 `ai.tools.policy` 里），切一次对之后所有对话都有效；
  /// 后端每次 Run 现读策略，所以下一次回复立刻按新档位走（系统提示也即时注入）。
  Future<void> setPermissionMode(String mode) async {
    if (mode == permissionMode || permissionBusy) return;
    permissionBusy = true;
    notifyListeners();
    try {
      final policy = await _api.updateToolPolicy({'permissionMode': mode});
      permissionMode = policy.permissionMode;
      if (policy.permissionMode != mode) {
        // 后端没接受这一档：旧后端（响应里根本没有 permissionMode 字段）会静默回落
        // 为「询问」，界面表现为"点击无反应"。这里如实报告，
        // 避免重复点击。
        notice =
            '切换权限失败，后端没有接受「${mode == AiToolPolicy.modeFull ? AiToolPolicy.modeFullLabel : AiToolPolicy.modeAskLabel}」'
            '（当前仍是「${policy.permissionMode == AiToolPolicy.modeFull ? AiToolPolicy.modeFullLabel : AiToolPolicy.modeAskLabel}」）。'
            '多半是后端还是旧构建 —— 在「设置 → 本地服务」里重启一次本地服务即可。';
        return;
      }
      notice = policy.permissionMode == AiToolPolicy.modeFull
          ? '已切换到「${AiToolPolicy.modeFullLabel}」，AI 调用工具不再等你批准（可读 / 可写目录范围不变，越界仍会被拒）。'
          : '已切换到「${AiToolPolicy.modeAskLabel}」，写盘 / 提交这类改动操作会先等你批准。';
    } catch (e) {
      notice = '切换权限失败，$e';
    } finally {
      permissionBusy = false;
      notifyListeners();
    }
  }

  /// 工具名 → 分类（skill / files / comfy / memory）。先查后端给的清单，查不到按名字兜底。
  String toolCategoryOf(String name) {
    for (final t in tools) {
      if (t.name == name) return t.category;
    }
    if (name.contains('skill')) return 'skill';
    if (name == 'remember' || name.contains('memory')) return 'memory';
    if (name.startsWith('read_') ||
        name.startsWith('write_') ||
        name.startsWith('list_dir') ||
        name.contains('file') ||
        name.contains('dir')) {
      return 'files';
    }
    return 'comfy';
  }

  // -----------------------------------------------------------------------
  //  工具调用（M4）：批准 / 拒绝
  // -----------------------------------------------------------------------

  /// 批准一次待批准的工具调用（AIH-035 / AIH-049）。
  Future<void> approveToolCall(String callId) =>
      _resolveToolCall(callId, approve: true);

  // -----------------------------------------------------------------------
  //  ComfyUI 实时进度
  // -----------------------------------------------------------------------

  /// 最近一次拿到的 ComfyUI 实时进度。右侧栏显示它。
  AiComfyJobs comfyJobs = AiComfyJobs.empty;

  /// 最近一次拉实时进度**失败**的原因（成功为 null）。
  ///
  /// 右侧栏靠它区分两件事：**ComfyUI 没开**（`comfyJobs.comfyReachable == false`，
  /// 是后端连得上、ComfyUI 连不上）与**连后端都拉不到**（这里是非 null）。
  /// 以前失败被 `catch (_)` 吞掉，界面只剩"不可达 / 当前没有任务"，两种毛病看起来一样。
  String? comfyJobsError;

  Timer? _jobsTimer;
  bool _jobsInFlight = false;

  // ---- 主动提交超时后的迟到产物：界面自己等，不让 AI 轮询 ----
  //
  // 后端在 `tool_result.jsonPayload` 里留下 `pendingArtifacts: true`；后台捕获
  // 完成之后会把 `mediaIds` / `nsfwMediaIds` / `capturedPromptId` 补进同一块并去掉
  // 这个标记。这里只转「等产物」的那一会儿，不转 AI 的查询额度。
  Timer? _artifactTimer;
  bool _artifactPollInFlight = false;

  /// 正在请求 ComfyUI 停止当前任务：按钮据此显示转圈并防重复点。
  bool comfyInterrupting = false;

  /// 停掉 ComfyUI 里**正在执行**的那个任务（界面进度卡上的「停止」）。
  ///
  /// 只管当前执行，队列里排着的照旧。返回一句人话给界面弹提示 ——
  /// 失败**不许**静默：用户点了停止却没停，与"什么都没发生"看起来一模一样。
  Future<({bool ok, String message})> interruptComfyJob() async {
    if (comfyInterrupting) {
      return (ok: false, message: '正在停止，请稍等。');
    }
    comfyInterrupting = true;
    notifyListeners();
    try {
      await _api.interruptComfy();
      // 停完立刻刷一次：卡片上的"正在生成 / 当前没有任务"要当场对上。
      await refreshComfyJobs();
      return (ok: true, message: '已让 ComfyUI 停止当前任务。');
    } catch (e) {
      return (ok: false, message: '停止失败，$e');
    } finally {
      comfyInterrupting = false;
      notifyListeners();
    }
  }

  /// 开始轮询实时进度（页面开始显示时调）。
  ///
  /// 节奏是"有活动时 1.5 秒一次、闲着时 6 秒一次"：闲着还勤问 ComfyUI，
  /// 既费电又会让 ComfyUI 的请求日志刷屏；但没有活动时**不能完全停**，
  /// 否则在 ComfyUI 中手动提交任务后无法看到进度。
  void startWatchingComfy() {
    _jobsTimer?.cancel();
    _jobsTimer = Timer.periodic(
      comfyJobs.hasActivity
          ? const Duration(milliseconds: 1500)
          : const Duration(seconds: 6),
      (_) => unawaited(refreshComfyJobs()),
    );
    unawaited(refreshComfyJobs());
  }

  void stopWatchingComfy() {
    _jobsTimer?.cancel();
    _jobsTimer = null;
  }

  bool _hasPendingArtifacts() {
    for (final message in messages) {
      if (message.isUser) continue;
      for (final part in message.parts) {
        if (part.type == 'tool_result' &&
            part.payload?['pendingArtifacts'] == true) {
          return true;
        }
      }
    }
    return false;
  }

  /// 当前会话有没有还没挂上来的超时产物；有就让界面每 5 秒对齐一次消息。
  ///
  /// 只在**这一条会话没在跑**时轮询：超时之后 AI 还会在本轮里把话说完，等它收尾
  /// 再由 [_reloadMessages] 接上；否则重读可能把流式中的块盖回旧检查点。
  void _syncPendingArtifactWatch() {
    final conv = conversation;
    if (conv == null ||
        _activeRuns.containsKey(conv.id) ||
        !_hasPendingArtifacts()) {
      _stopWatchingArtifacts();
      return;
    }
    if (_artifactTimer != null) return;
    _artifactTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_pollPendingArtifacts(conv.id)),
    );
  }

  void _stopWatchingArtifacts() {
    _artifactTimer?.cancel();
    _artifactTimer = null;
  }

  Future<void> _pollPendingArtifacts(String conversationId) async {
    if (_artifactPollInFlight) return;
    _artifactPollInFlight = true;
    try {
      await _reloadMessages(conversationId);
      if (conversation?.id == conversationId) notifyListeners();
    } finally {
      _artifactPollInFlight = false;
    }
  }

  /// 回归用例：界面有没有在等一条超时提交的迟到产物。
  @visibleForTesting
  bool get artifactWaitArmed => _artifactTimer != null;

  /// 拉一次实时进度。失败**不弹错**（进度是辅助信息，ComfyUI 未启动时不提示），
  /// 但原因要留在 [comfyJobsError] 里 —— 界面据此说"拉不到"，不许装成"没有任务"。
  Future<void> refreshComfyJobs() async {
    if (_jobsInFlight) return;
    _jobsInFlight = true;
    try {
      final next = await _api.comfyJobs();
      // 活动状态变了就重建定时器（空闲 ↔ 有任务 的节奏不一样）
      final wasActive = comfyJobs.hasActivity;
      comfyJobs = next;
      comfyJobsError = null;
      notifyListeners();
      if (wasActive != next.hasActivity) startWatchingComfy();
    } catch (e) {
      // 静默不弹错，但**不能把"拉不到"当成"没有活动"**：原因记下来给界面用。
      final message = '$e';
      if (comfyJobsError != message) {
        comfyJobsError = message;
        debugPrint('[comfy] 拉实时进度失败：$message');
        notifyListeners();
      }
    } finally {
      _jobsInFlight = false;
    }
  }

  // -----------------------------------------------------------------------
  //  跨端待审批（M5）：手机排上来的提交也在这一张卡上等桌面点批准
  // -----------------------------------------------------------------------

  /// 最近一次拿到的待批总览（`GET /api/ai/pending`）。
  ///
  /// 里面装的是**两类同形的东西**：桌面 Run 的待批工具调用，以及**手机排队的提交**
  /// （`callId` 形如 `submit:<queueId>`，契约 §4.1）。后者不在任何本机 Run 的事件流里，
  /// 所以只能靠这个接口让它露面 —— 否则"手机排的队"在桌面上看不见、点不了。
  AiPendingOverview pendingOverview = AiPendingOverview.empty;

  /// 拉待批清单失败的原因（成功为 null）。
  ///
  /// 界面**如实显示一行**，不得把"拉取失败"显示为"没有待批"——两者含义相反。
  String? pendingError;

  Timer? _pendingTimer;
  bool _pendingInFlight = false;

  /// 本机刚点过、后端也给过 `accepted=true` 的那几条审批号。
  ///
  /// 为什么不能只靠"拉回来的是新清单"：5 秒轮询里随时可能有一次
  /// `GET /api/ai/pending` **在途**（它的快照是点批准之前拍的），或者后端落库
  /// 比界面慢半拍 —— 那一份回来时若原样覆盖 [pendingOverview]，刚消失的那一行
  /// 就会**复活**，且要等下一轮（最多 5 秒）才收回去。用户看到的就是
  /// "已经批准了，这一条还赖在待审批里"（2026-11-18 报的）。
  ///
  /// 遮蔽**不是永久**的：拉回来的清单里一旦没有它，这个号当场丢掉
  /// （见 [refreshPending]），别的设备之后真再排上同号也不会被吞。
  final Set<String> _resolvedPending = {};

  /// 已经为哪些待批号发过「等你确认」通知。**同一个号只提醒一次** ——
  /// 5 秒一轮的轮询会把同一条一直拿回来，每次都弹等于每 5 秒骚扰一次。
  ///
  /// 从清单里消失（被批准 / 拒绝 / 超时）时丢掉：一个号只对应一次调用，
  /// 丢掉只是为了不让它随使用时长无界增长。
  final Set<String> _notifiedApprovals = {};

  /// 这台设备是不是"手机那一端"（本机 harness + 本机密钥库）。
  ///
  /// 审批一律归桌面，界面据此决定
  /// **画不画那张待批卡**、要不要白轮询。
  bool get isLocal => _source.isLocal;

  /// 开始轮询待批清单（右侧栏开始显示时调；与 [startWatchingComfy] 同一条纪律）。
  ///
  /// 节奏是固定的 5 秒一次：这里没有"活动与否"可看，而"有人等你点批准"这件事
  /// 慢一秒发现都算慢 —— 但也不能更勤，右侧栏一开着就每秒问后端一次是纯浪费。
  ///
  /// ⚠ **多个观察者共用一份轮询**（2026-11-09）：待批卡（右侧栏）与顶部横幅
  /// （`_PendingApprovalBanner`）都关心同一份清单，各自起一个 5 秒定时器就是
  /// 每 5 秒问后端两遍。这里按"谁在看"计数，只有第一个观察者真正起定时器与
  /// 立刻拉一次；最后一个走掉才停。
  void startWatchingPending() {
    _pendingWatchers++;
    // 已经有人开着轮询：**不再补拉一次**（那条路会变成"挂一个观察者就打一次请求"）
    if (_pendingTimer != null) return;
    _pendingTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(refreshPending()),
    );
    unawaited(refreshPending());
  }

  /// 还有几个观察者在等这份清单（`0` = 定时器已停）。
  int _pendingWatchers = 0;

  void stopWatchingPending() {
    if (_pendingWatchers > 0) _pendingWatchers--;
    // 还剩观察者：轮询继续（横幅收起、右侧栏还在看的时候就是这一种）
    if (_pendingWatchers > 0) return;
    _pendingTimer?.cancel();
    _pendingTimer = null;
  }

  /// 拉一次待批清单。失败**只记在 [pendingError]**：不弹错、也不清空上一次拿到的列表
  /// （清空会显示"没有等待项"，与事实不符）。
  Future<void> refreshPending() async {
    if (_pendingInFlight) return;
    _pendingInFlight = true;
    try {
      final fresh = await _api.pending();
      // 后端已经不再列它 → 遮蔽到期，把这个号丢掉（别让它永久挡住同名 callId）
      _resolvedPending.removeWhere(
        (id) => !fresh.approvals.any((a) => a.callId == id),
      );
      pendingOverview = AiPendingOverview(
        asks: fresh.asks,
        // 刚点过的那几条，即使这一份快照还带着也不画：它们已经有人处理了
        approvals: fresh.approvals
            .where((a) => !_resolvedPending.contains(a.callId))
            .toList(),
      );
      pendingError = null;
      // 有新出现的待批项 → 提醒一次（"只在软件不在前台时弹"的判据在
      // `SystemNotifications.showApproval` 里，不在这一层）。
      _notifyNewApprovals(pendingOverview.approvals);
    } catch (e) {
      pendingError = '$e';
    } finally {
      _pendingInFlight = false;
      notifyListeners();
    }
  }

  /// 待批清单刷新之后的提醒：**只认这一次新出现的号**。
  ///
  /// 轮询是 5 秒一轮，同一项会一直躺在清单里 —— 每次都弹等于每 5 秒骚扰一次，
  /// 而"有人等你点一下"这件事只该在它**第一次出现**时提醒。
  /// 已经离开清单的号当场丢掉：一个号只对应一次调用，不会"同一个号再来一次"。
  void _notifyNewApprovals(List<AiPendingApproval> approvals) {
    final notify = notifyApproval;
    if (notify == null) return;
    _notifiedApprovals.removeWhere(
      (id) => !approvals.any((a) => a.callId == id),
    );
    final fresh = <AiPendingApproval>[];
    for (final a in approvals) {
      // 没有号就没法去重（也会让"摘掉它"永远对不上）：宁可不提醒
      if (a.callId.isEmpty) continue;
      if (_notifiedApprovals.add(a.callId)) fresh.add(a);
    }
    if (fresh.isEmpty) return;
    notify(AiApprovalNotice.forNewApprovals(fresh));
  }

  /// 批准 / 拒绝一条待批（工具调用与手机排队的提交**同一条通道**）。
  ///
  /// 返回的 `accepted` 是后端给的实话：`false` = 这一条已经结束 / 超时 / 早被人点过，
  /// 界面**不许假装成功**（更不许把那行去掉）。
  ///
  /// 与 [approveToolCall] 的差别只在"这条不在本机任何 Run 的事件流里"：
  /// 所以这里不 patch 气泡里的工具卡，而是**就地更新这张跨端列表**。
  Future<({bool accepted, String message})> resolvePendingApproval(
    String callId, {
    required bool approve,
  }) async {
    try {
      final accepted = approve
          ? await _api.approveToolCall(callId)
          : await _api.denyToolCall(callId);
      if (!accepted) {
        return (
          accepted: false,
          message: '桌面没有接受这一条${approve ? '批准' : '拒绝'}，它可能已经结束或超时了，可以等下一次刷新确认。',
        );
      }
      // 被接受了：后端那一刻确实把它移出了待办，就地摘掉（不靠下一次轮询刚好拉回来）。
      _resolvedPending.add(callId);
      pendingOverview = pendingOverview.withoutApproval(callId);
      notifyListeners();
      // 再拉一次与后端对齐：成功也要拉 —— 别的设备可能同时又排了新的。
      unawaited(refreshPending());
      // 说人话要分两类（同一张卡上两类的"批准"含义不同）：
      // 排队提交走 R10 那条全链路，**跑完的产物不在这一句里许诺**（结果回发起那条会话）；
      // 别的工具调用则是"模型接着往下做"。
      final queued = callId.startsWith('submit:');
      return (
        accepted: true,
        message: approve
            ? (queued
                  ? '已批准，桌面会走 comfy_submit 那条链路真提交，跑完产物进画廊、结果回那条会话。'
                  : '已批准这次工具调用，模型会继续执行。')
            : (queued ? '已拒绝这一条排队提交，桌面不会提交它。' : '已拒绝这次工具调用。'),
      );
    } catch (e) {
      return (accepted: false, message: '${approve ? '批准' : '拒绝'}失败，$e');
    }
  }

  @override
  void dispose() {
    stopWatchingComfy();
    _stopWatchingArtifacts();
    // 直接归零：见 `startWatchingPending` 里那个观察者计数
    _pendingWatchers = 0;
    stopWatchingPending();
    // 攒着的流式通知定时器要一起收掉，否则页面都销毁了还会被回调
    _streamFlush?.cancel();
    _streamFlush = null;
    // 上行重试、前台周期拉取与生命周期钩子同理：Store 都没了就不该再往外发东西
    _cancelOutboxRetry();
    _stopPullTimer();
    _lifecycle?.dispose();
    _lifecycle = null;
    pendingQuestionFocus.dispose();
    super.dispose();
  }

  /// 一条助手消息里**真正产出的画廊产物**（用于回复末尾的「画廊入口卡」）。
  ///
  /// 只认工具结构化结果里的 `mediaIds`：别的路径（比如模型在正文里说"生成了 id=7"）
  /// 一律不信 —— 产物入口必须来自后端确认入库的事实。
  List<int> producedMediaIds(AiMessage message) {
    final seen = <int>{};
    for (final call in toolCallsFor(message)) {
      for (final id in call.mediaIds) {
        if (id > 0) seen.add(id);
      }
    }
    return seen.toList();
  }

  /// 一条助手消息里**真正入库的提示词**（= 生成这些产物用的那份工作流）。
  ///
  /// "生成的产物"包括生成的工作流 —— 回复末尾那张卡除缩略图外，
  /// 还要能直接打开这次真正跑过的工作流（而不是只给几张结果图）。
  /// 同样只认后端确认的 `capturedPromptId`，不解析正文。
  List<int> producedPromptIds(AiMessage message) {
    final seen = <int>{};
    for (final call in toolCallsFor(message)) {
      final id = call.promptId;
      if (id != null && id > 0) seen.add(id);
    }
    return seen.toList();
  }

  /// 一条助手消息里**被标记为成人内容**的产物。
  ///
  /// 与 [producedMediaIds] 同源（工具结构化结果），只是这一份只含
  /// `comfy_submit` 明说过 `nsfw=true` 的那几张：回复里的产物卡只糊这些，
  /// 其余正常内容一张都不糊 —— 以前是"开关一开全糊"。
  List<int> producedNsfwMediaIds(AiMessage message) {
    final seen = <int>{};
    for (final call in toolCallsFor(message)) {
      for (final id in call.nsfwMediaIds) {
        if (id > 0) seen.add(id);
      }
    }
    return seen.toList();
  }

  Future<void> denyToolCall(String callId) =>
      _resolveToolCall(callId, approve: false);

  /// 回答 AI 的提问。
  ///
  /// **不新建消息、也不改 Run 状态**：后端把这段文字当工具结果喂回模型，
  /// 同一 Run 继续执行 —— 回答结束后不中断当前对话。
  ///
  /// [optionIndex] 与 [text] 至少给一个；点了按钮就用前者（后端会把它翻成选项文字）。
  Future<({bool ok, String message})> answerQuestion(
    String questionId, {
    int? optionIndex,
    String? text,
  }) async {
    try {
      final accepted = await _source.answerQuestion(
        questionId,
        text,
        optionIndex: optionIndex,
      );
      if (!accepted) {
        // 提问已经结束（超时 / Run 停了）：如实说，不能假装收到
        return (ok: false, message: '这条提问已经结束了（超时或本次回答已停止），这次回答没有被采纳。');
      }
      // 本地立即切换为"已回答"：不等 SSE 返回（点击后应即时反馈）。
      // 按 **callId** 定位（提问卡挂在模型那条调用上，见 `user.question` 的注释）；
      // 拿不到 callId（历史消息里答过了）就退回 questionId。
      //
      // ⚠ 选项文字必须从**这一题自己的** `options` 里取（不是 `call.question` ——
      // 那是卡片第一题）。以前按第一题的选项解析下标，多题卡里第 2~4 题的本地
      // 答案会显示成第 1 题的选项（2026-12-20 用户截图：第 2/3/4 题答案串成
      // 第一题的那几个角色）。这里先按 questionId 找题，再在 patch 里兜底。
      final optionLabel = _optionLabelOf(questionId, optionIndex);
      _patchToolCall(
        _callIdForQuestion(questionId) ?? _liveAskCallIdHere() ?? questionId,
        (call) => _applyLocalAnswer(
          call,
          questionId,
          // 题目还没进这张卡时先记 null，等 `user.question.answered` 带回原文。
          answer: text ?? optionLabel,
          optionIndex: optionIndex,
        ),
      );
      // 结尾提问卡的数据来自定稿后的 `parts`，上面那次 patch 只改实时列表 ——
      // 这里补一份本地答案，让卡片当场切成"已回答"（见 [_questionAnswers]）。
      _rememberQuestionAnswer(
        questionId,
        answer: text ?? optionLabel,
        optionIndex: optionIndex,
      );
      notifyListeners();
      return (ok: true, message: '已回答');
    } catch (e) {
      return (ok: false, message: '回答失败，$e');
    }
  }

  /// 跳过提问：后端按"未回答"放行，模型基于已有信息继续。
  ///
  /// 走**事件源**（不是直接调桌面 HTTP）：手机上的提问在本机闸门里，
  /// 打桌面只会得到"提问不存在或已过期"（2026-11-16 真机）。
  Future<({bool ok, String message})> skipQuestion(String questionId) async {
    try {
      final accepted = await _source.skipQuestion(questionId);
      if (!accepted) {
        // 已经结束的提问跳过也没意义：如实说，不假装生效
        return (ok: false, message: '这条提问已经结束了（超时或本次回答已停止），这次跳过没有生效。');
      }
      _patchToolCall(
        _callIdForQuestion(questionId) ?? _liveAskCallIdHere() ?? questionId,
        (call) => _applyLocalAnswer(call, questionId, answer: ''),
      );
      // 同 [answerQuestion]：让结尾提问卡立刻显示"已跳过"。
      _rememberQuestionAnswer(questionId, answer: '');
      notifyListeners();
      return (ok: true, message: '已跳过');
    } catch (e) {
      return (ok: false, message: '跳过失败，$e');
    }
  }

  /// 本地把某**一题**标成"已回答"（同一张卡里别的题不动）。
  ///
  /// 多问改造（2026-09-22）：一张卡有 N 题，必须先全部答完 / 跳过才收卡片 ——
  /// 所以整卡的 `status` 只在**最后一题**落定后才变 `ok`；提前变会让输入区
  /// 在还剩几题没答的时候就让位给普通输入框（模型那边可还在等）。
  static AiToolCallState _applyLocalAnswer(
    AiToolCallState call,
    String questionId, {
    required String? answer,
    int? optionIndex,
  }) {
    final group = call.allQuestions;
    if (group.isEmpty) return call;
    AiQuestion mark(AiQuestion q) => q.questionId == questionId
        ? q.copyWith(answered: true, answer: answer, optionIndex: optionIndex)
        : q;
    final next = group.map(mark).toList();
    final allDone = next.every((q) => q.answered);
    return call.copyWith(
      questions: next,
      question: mark(call.question ?? next.first),
      status: allDone ? AiToolCallStatus.ok : call.status,
    );
  }

  /// 提交**结尾提问**（`ask_follow_up`）：逐题记录答案，再把选择拼成一条用户消息发出去。
  ///
  /// 与 [answerQuestion] 的区别：那个是阻塞式提问（模型在**同一个 Run** 里等答案）；
  /// 这一条是回复末尾的选择题 —— 提交就开启**下一轮**，模型在下一条消息里看到答案。
  /// 没选的题按"跳过"记录，拼进消息时写「没有选择」（不许替他补一个答案）。
  Future<({bool ok, String message})> submitFollowUp(
    List<AiQuestion> questions,
    List<AiFollowUpChoice?> choices, {
    String supplement = '',
    String submitText = '',
  }) async {
    final blocked = sendBlockReason();
    if (blocked != null) return (ok: false, message: blocked);
    final pending = <Future<bool>>[];
    for (var i = 0; i < questions.length; i++) {
      final q = questions[i];
      if (q.answered) continue;
      final choice = i < choices.length ? choices[i] : null;
      final answer = choice?.answerFor(q);
      if (answer == null || answer.isEmpty) {
        pending.add(skipQuestion(q.questionId).then((r) => r.ok));
      } else {
        pending.add(answerQuestion(q.questionId, text: answer).then((r) => r.ok));
      }
    }
    final results = await Future.wait(pending);
    final failed = results.where((ok) => !ok).length;
    final text = composeFollowUpMessage(
      questions,
      choices,
      supplement: supplement,
      submitText: submitText,
    );
    if (text.trim().isEmpty) {
      return (ok: false, message: '没有可以发送的内容。');
    }
    // 发送会一直等到整轮结束；这里不能 await（卡片要立刻收起来）。
    unawaited(sendMessage(OutgoingMessage.plain(text)));
    return (
      ok: true,
      message: failed == 0 ? '已发送' : '有 $failed 题没有记录成功，但选择已经发出。',
    );
  }

  /// 把结尾提问的选择拼成一条**用户消息**（`题目标签：答案`，一行一题）。
  ///
  /// 没作答的题写「没有选择」：模型据此知道那几条**不是**它以为的默认值。
  /// `supplement` 是用户在卡片里补的一句；`submitText` 是模型写在卡片上的
  /// "提交后我会……"（附在最后）。
  String composeFollowUpMessage(
    List<AiQuestion> questions,
    List<AiFollowUpChoice?> choices, {
    String supplement = '',
    String submitText = '',
  }) {
    final lines = <String>[];
    for (var i = 0; i < questions.length; i++) {
      final q = questions[i];
      final header = q.header?.trim() ?? '';
      final label = header.isNotEmpty ? header : q.question.trim();
      final choice = i < choices.length ? choices[i] : null;
      final String? answer = q.answered
          ? ((q.answer ?? '').trim().isEmpty ? null : q.answer)
          : choice?.answerFor(q);
      lines.add('$label：${answer ?? '没有选择'}');
    }
    if (supplement.trim().isNotEmpty) lines.add(supplement.trim());
    if (submitText.trim().isNotEmpty) lines.add(submitText.trim());
    return lines.join('\n');
  }

  /// 这个 `ask_user_question` 调用**是否仍在等待回答**。
  ///
  /// ⚠ 空 `questions` 也算"还在等"：`tool.requested` 先到、问题后到，那段窗口里
  /// 卡片上还没有任何题 —— 把它算成"答完了"会让提问卡挂到 `questionId` 上另开一条
  /// （该问题由此复发）。
  static bool _askPending(AiToolCallState call) {
    if (call.name != 'ask_user_question') return false;
    final qs = call.allQuestions;
    return qs.isEmpty || qs.any((q) => !q.answered);
  }

  /// 当前所有消息里那个"还在等回答"的 `ask_user_question` 调用号。
  ///
  /// [answerQuestion] / [skipQuestion] 直接按它给气泡里那张卡切状态：
  /// 提问事件带的 `questionId` 与工具调用的 `callId` 是两个值，混用会切不中。
  String? _liveAskCallIdHere() {
    for (final list in _liveToolCalls.values) {
      for (final call in list) {
        if (_askPending(call)) return call.callId;
      }
    }
    return null;
  }

  /// 这个 `questionId` 挂在**哪条工具调用**上（阻塞式 / 结尾提问都认）。
  ///
  /// 结尾提问（`ask_follow_up`）不在 [pendingQuestion] 里（它不接管输入区），
  /// 所以不能只靠 `_liveAskCallIdHere`：按问题号反查，才能让那张卡在答完后
  /// 立刻切成"已回答"。
  String? _callIdForQuestion(String questionId) {
    bool has(AiToolCallState call) =>
        call.allQuestions.any((q) => q.questionId == questionId);
    for (final list in _liveToolCalls.values) {
      for (final call in list) {
        if (has(call)) return call.callId;
      }
    }
    for (final m in messages) {
      for (final call in AiToolCallState.listFromParts(m.parts)) {
        if (has(call)) return call.callId;
      }
    }
    return null;
  }

  Future<void> _resolveToolCall(String callId, {required bool approve}) async {
    try {
      // 本机 Run 的审批在 Kotlin 闸门里（桌面那套接口够不着它）；远端仍走桌面。
      final accepted = _source.isLocal
          ? await _source.answerToolApproval(callId, approve)
          : (approve
                ? await _api.approveToolCall(callId)
                : await _api.denyToolCall(callId));
      if (!accepted) {
        // 点晚了：这次调用已经结束 / 超时，**如实说**，不要假装批准成功
        notice = '这次工具调用已经结束或超时，${approve ? '批准' : '拒绝'}没有生效。';
      } else {
        _patchToolCall(
          callId,
          (c) => c.copyWith(
            status: approve
                ? AiToolCallStatus.running
                : AiToolCallStatus.denied,
            approval: approve ? 'approved' : 'denied',
          ),
        );
        // 顶部「待审批」横幅与右侧栏那张卡读的是**另一个接口**（`GET /api/ai/pending`）：
        // 不在这里顺手摘掉并刷一次，点完聊天里的卡之后横幅还要挂到下一轮轮询
        // （最多 5 秒）—— 用户看到的就是"批了，上面还写着有一项待审批"。
        _resolvedPending.add(callId);
        pendingOverview = pendingOverview.withoutApproval(callId);
        if (_pendingWatchers > 0) unawaited(refreshPending());
        notice = approve ? '已批准这次工具调用，模型会继续执行。' : '已拒绝这次工具调用。';
      }
    } catch (e) {
      notice = '${approve ? '批准' : '拒绝'}失败，$e';
    }
    notifyListeners();
  }

  // -----------------------------------------------------------------------
  //  加载
  // -----------------------------------------------------------------------

  /// 冷启动加载：**一个 Store 只跑一次**（重复调用直接返回同一个 Future）。
  ///
  /// 为什么必须去重：`HomeShell` 每次切页都会重建 `AiHomePage`（不是 IndexedStack），
  /// 页面 `didChangeDependencies` 里那句 `load()` 于是会跟着跑第二遍 —— 而加载流程里
  /// 会新建会话，表现为"打开 ComfyHub 后出现多条新对话"。
  bool _loaded = false;
  Future<void>? _loading;

  /// 是否已经成功加载过一次。
  bool get loaded => _loaded;

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _doLoad();
  }

  Future<void> _doLoad() async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      // **先等本地服务有个结论**（见 [backendReady] / `BackendLauncher.settled`）：
      // 冷启动时 `.run\api.json` 还没写出来，这一刻 `baseUrl` 是 8080 兜底值，
      // 发出去的请求必然失败 —— 而后端 1 秒后就绪，界面只显示一条无法理解的
      // "连接后端失败，ClientException … 127.0.0.1:8080/api/ai/providers"。
      await backendReady?.call();
      // 先尽力把配对令牌读进内存（手机专有）：下面 ensureRunKit / syncOutbox 都要带它。
      // ⚠ 必须 **await**：不等它回来就往下走，`ensureRunKit` / `syncOutbox` 拿到的还是
      // null —— 那就等于这个洞没补（真的踩过：`unawaited` 与"令牌恒 null"是同一个现象）。
      // 它内部吞掉所有异常，所以这一步绝不会拦住启动。
      await _loadPairingToken();
      // 冷启动的"东西从哪来"分两种（M3.2 ③）：
      //   桌面：会话在**后端库**里 → 后端连不上就如实报"连接后端失败"（不能自己编数据）；
      //   手机：会话在**本地库**里 → 桌面不在线也必须能进聊天页。
      // 以前这里不分叉，第一条就是 `GET /api/ai/providers`，于是手机上桌面一离线
      // 整页就是"连接后端失败" —— 手里明明有历史会话，却一个字都看不到。
      if (_source.isLocal) {
        await _loadLocalStartup();
      } else {
        providers = await _api.listProviders();
        await _restoreRememberedModel();
        conversations = await _api.listConversations();
        await _startFreshConversation();
      }
      _loaded = true;
    } catch (e) {
      error = '连接后端失败，$e';
      // 失败不算"加载过"：下次进页面还能重试
      _loading = null;
    } finally {
      loading = false;
      notifyListeners();
    }
    if (!_loaded) return;
    // skills / 工具清单 / 长期记忆走"尽力而为"：拉不到不影响聊天（各自把失败记在自己的字段里）
    await reloadSkills();
    await reloadTools();
    await loadMemory();
    // 会话状态（S2）与长期记忆同一档：拉不到只影响右侧栏那张卡，不影响聊天。
    await loadSessionState(silent: true);
    await loadPermissionMode();
  }

  /// 手机（本地 harness）的冷启动。
  ///
  /// **会话与消息只认本地库**，所以这一段不需要桌面在场；provider / 模型清单是
  /// 桌面版本化下发的工件（M6 才真正下行），拿不到时**只把这件事说出来**，
  /// 不让整页无法加载 —— 至少还能浏览历史会话。
  Future<void> _loadLocalStartup() async {
    // 装上"回到前台补推一次上行"的钩子（M4 补全）：只装一次，只装在手机上
    _installLifecycleHook();
    // 先给上一轮"没跑完"的 Run 收尾（被系统杀掉是手机的常态）：
    // 必须在拉会话/消息**之前**做，否则界面上会先出现一个永远转圈的幽灵气泡。
    // 收尾只改状态与错误说明，已经说出去的话一个字不动（R6）。
    try {
      recoveredRuns = await _source.recoverUnfinishedRuns();
    } catch (e) {
      // 收尾失败不该拦住整个聊天页。但界面上会留下"永远转圈的幽灵气泡"，
      // 所以留一行日志 —— "上一轮没跑完"与"收尾失败"是两种毛病。
      debugPrint('[M3] 上一轮 Run 收尾失败，界面上可能留着转圈的旧气泡：$e');
      recoveredRuns = 0;
    }
    conversations = await _source.listConversations();

    // **清单只读本机库**（手机端独立配置 provider）。
    //
    // 在这之前这里打的是 `GET /api/ai/providers`（桌面 HTTP），离线时回落到
    // SharedPreferences 中的缓存 —— 而**手机上新建的 provider 只写本机库**，
    // 于是它永远不出现在聊天页的选择器里（"独立配置 provider"就还差这一段）。
    //
    // ## 那份 SharedPreferences 缓存**退役了**（不是"留着不用"）
    //
    // 它当年的用途是"桌面清单在离线时可读"，而那个位置现在由**本机库**占着
    // （`ai_providers` / `ai_models` 本来就是本机表，离线可用，而且能写）。
    // 两份都读就会出现同一个 provider 两套 baseURL / 能力声明 —— 谁赢看不出来，
    // 而它决定"这条消息发得出去吗"。**一个端只留一份清单**（§14.4：两端各一份、
    // 不做自动合并）；缓存代码与那两个键一并删除，避免日后被重新读回。
    try {
      providers = await _providerStore.listProviders();
      // 空清单要**如实说明**：否则只会显示空选择器，无法判断"模型是否被删除"。
      // 也顺带说清手机与桌面是两份清单（否则他会以为桌面配过就够了）。
      error = providers.isEmpty ? _emptyLocalProvidersNotice : null;
    } catch (e) {
      providers = const [];
      error = '读本机那份 Provider 清单失败，$e';
    }
    // "这台手机有没有 key"只有本机密钥库知道：本机库那几行里**没有**凭据状态，
    // 所以要现问一次（桌面路径由后端随清单下发，不需要这一步）。
    providers = await _overlayDeviceCredentials(providers);
    await _restoreRememberedModel();
    // 模型目录同样是本机库：本机还没为这条 Provider 配过时要如实说（见 [_loadModels]）
    await _loadModels();
    if (modelsIssue != null) error = modelsIssue;
    // 规则工件（run-kit）：手机必须先拿到它才能开跑（R13）。
    // 这一步以前根本没被调用过，所以手机上第一条消息必然 `NO_RUN_KIT`。
    await ensureRunKit();
    await _startFreshConversation();
    // 上行（M4）：把本机攒的会话/消息推给桌面。**放在最后**且失败不抛 ——
    // 离线是手机的常态，同步不上去绝不该让聊天页起不来。
    await syncOutbox();
    // 下行（M4 的另一半）：把桌面那份投影下来（首次会走全量 + 建游标）。
    // 同一套纪律：失败只记一句提示，绝不拦聊天页。
    await pullChanges();
  }

  /// 本机库里一条 Provider 都没有时那句**人话**（手机上第一件事就是去建一条）——
  /// 或者走「从电脑同步 Provider」把桌面那份直接搬过来（`docs/pairing-design.md` §14.6）。
  static const _emptyLocalProvidersNotice =
      '这台设备上还没有配置任何 Provider —— 本机与桌面各有一份清单，不会自动合并。'
      '去「AI 模型与凭据」新建一条（填 Base URL 与 API Key），或点那里的'
      '「从电脑同步 Provider」把桌面那份清单和模型目录搬过来（API Key 要单独取回），它就会出现在这里。';

  /// **配对令牌**（`X-ComfyHub-Token`，`docs/pairing-design.md` §11）。
  ///
  /// 手机上它是"这台手机等于这台桌面的主人"的凭据：没有它，上面那些要连桌面的路
  /// （取规则工件 / 上行同步 / 取密钥）在闸门打开后一律 403 —— 这正是"手机侧看起来
  /// 全都接好了、却一条都跑不通"的原因（以前这里根本没有这个字段，`token` 恒 null）。
  ///
  /// ⚠ **只在内存里、且只有一份**：真源是 Android Keystore（[PairingTokenStore]），
  /// 这份读的是进程内缓存 [`PairingTokenCache`]（**HTTP 客户端也默认读它**，见
  /// `ApiClient` 的构造函数）。
  /// 真机验收时出现过"两份令牌"的问题：AI 工作台这一路带令牌运行正常，
  /// 而「AI 模型与凭据」页自己造的客户端没带 → 那边一条红横幅 `需要配对令牌`。
  /// 所以这里**只留一个来源**，别再加第二个字段。
  String? get pairingToken => PairingTokenCache.value;

  /// 冷启动时**尽力**把令牌读进内存。
  ///
  /// 三条纪律：只在手机（本地 harness）上问、失败**绝不拦启动**、读不到就当没配对。
  Future<void> _loadPairingToken() async {
    if (!_source.isLocal) return; // 桌面没有密钥库：配对令牌只存在于手机
    try {
      // 读出来的值由 `PairingTokenStore.read()` 写进进程内缓存（上面那个 getter 读的就是它）
      await PairingTokenStore().read();
    } catch (_) {
      // 桥不可用 / 密钥库读取失败：按"未配对"处理，到设置页配置一次即可
      PairingTokenCache.set(null);
    }
  }

  /// 配对成功（或「忘记这台电脑」）之后调一次：重新读令牌，再把要带令牌的两条路各走一遍。
  ///
  /// 为什么必须当场重取 run-kit：冷启动时 `ensureRunKit` 很可能正是**因为没有令牌**
  /// 才失败的（闸门开着时匿名取规则工件会被挡下），而"没有规则就不许发"是硬闸门
  /// （[sendBlockReason]）—— 不重试时，配对完成后需重启 App 才能聊天。
  Future<void> reloadPairingToken() async {
    await _loadPairingToken();
    notifyListeners();
    await ensureRunKit();
    await syncOutbox();
  }

  /// **规则工件（run-kit）**：当前是否可用（不可用时是给人看的原因）。
  ///
  /// 它同时是界面的准入依据（[sendBlockReason]）：没有规则就不能开跑 ——
  /// 系统提示 / 工具描述 / 安全横幅只有这一份来源（R13）。
  String? kitIssue;

  /// 当前缓存的 kit 版本（可追溯性，契约 §3.4）。
  String? kitVersion;

  /// 上一次冷启动给几条"没跑完的 Run"收了尾（0 = 没有）。
  ///
  /// 界面据此显示"上次那条回复被中断"，避免面对一个
  /// 永远转圈的助手气泡猜（手机被系统杀掉是常态，见总纲 §7 风险表）。
  int recoveredRuns = 0;

  /// 取/刷新一次规则工件。桌面源恒成功（规则在后端手上）。
  Future<void> ensureRunKit() async {
    try {
      final r = await _source.ensureRunKit(
        baseUrl: baseUrlProvider?.call(),
        // 手机要连的桌面在闸门打开后只认这个头；不传的话这里必然 403
        token: pairingToken,
      );
      kitVersion = r.kitVersion;
      kitIssue = r.ok ? null : (r.reason ?? '本机还没有规则工件（run-kit）');
    } catch (e) {
      // 即使通道异常也要如实说明，不能让"没有规则"变成静默失败
      kitIssue = '取规则工件失败，$e';
    }
    // 拿不到规则 = **发不出去**（按钮会一直是灰的）。这条日志是给排查用的：
    // 手机上"按钮点了没反应"最常见的原因就是它，而界面上没有别的地方会说。
    if (kitIssue != null) debugPrint('[M3] run-kit 不可用，已拦住发送：$kitIssue');
  }

  /// 把本机产生的会话 / 消息推到桌面（**M4**）。
  ///
  /// 桌面在线才有意义，所以**失败不抛**（离线是常态）—— 但成功推上去几条要**说出来**，
  /// 否则无法判断"手机上聊的内容桌面是否可见"。返回推上去的条数。
  Future<int> syncOutbox() async {
    if (!_source.isLocal) return 0;
    // 防重入：定时器到点时上一拍还没跑完就**跳过这一拍**，别把请求堆起来
    if (_outboxPushing) return 0;
    _outboxPushing = true;
    try {
      final r = await _source.syncNow(
        baseUrl: baseUrlProvider?.call(),
        // 同 ensureRunKit：上行也是连桌面，闸门开着时没有这个头就是 403
        token: pairingToken,
      );
      if (r.ok && r.applied > 0) {
        syncedToDesktop += r.applied;
        pushNotice =
            '已把本机 ${r.applied} 条记录同步到桌面'
            '${r.pending > 0 ? '（还有 ${r.pending} 条待同步）' : ''}。';
      } else if (!r.ok && r.error != null && r.pending > 0) {
        // 离线时不吵人：只在**确实有东西没推上去**时记一句
        pushNotice = '本机还有 ${r.pending} 条没同步到桌面，${r.error}';
      }
      // M4 补全：队列里还有东西就**挂着定时重试**，推空了立刻停 ——
      // 既不能"只在冷启动与 Run 收尾各推一次"（停留在聊天页时不会再推），
      // 也不能空转（队列为空仍每 45 秒发一次请求会浪费资源）。
      if (r.pending > 0) {
        _armOutboxRetry();
      } else {
        _cancelOutboxRetry();
      }
      return r.applied;
    } catch (e) {
      // 通道异常：pending 状态未知，**不改动**已挂载的定时器（保留仍会重试）
      pushNotice = '同步到桌面失败，$e';
      return 0;
    } finally {
      _outboxPushing = false;
      // 上行是"看不见的"那条路（离线时本来就会失败）：只留一条可查的日志
      debugPrint('[M4] 上行：$pushNotice');
    }
  }

  bool _outboxPushing = false;

  /// 从桌面**拉一次**（**M4 的下行半边**，契约 §1~§3）。
  ///
  /// 与 [syncOutbox] 并排、同一套纪律：
  ///  - 只有手机走这条路（桌面自己就是真源，`_source.pullChanges` 恒 `upToDate`）；
  ///  - **失败不抛**（桌面不在线是常态）：只写 [pushNotice] 那条既有通道，
  ///    **绝不拦聊天页**；
  ///  - 防重入：冷启动 / 回前台 / Run 收尾可能挨得很近，上一趟没跑完就跳过这一趟
  ///    （与上行那条 `_outboxPushing` 同一个理由）。
  ///
  /// 返回值是**落库的行数**（给人看的"这次同步下来几条"）。
  Future<int> pullChanges() async {
    if (!_source.isLocal) return 0;
    if (_pullingChanges) return 0;
    _pullingChanges = true;
    try {
      final r = await _source.pullChanges(
        baseUrl: baseUrlProvider?.call(),
        // 同 ensureRunKit / syncNow：下行也是连桌面，闸门开着时没有这个头就是 403
        token: pairingToken,
      );
      if (r.ok) {
        _pullFailures = 0;
        if (r.applied > 0) {
          syncedFromDesktop += r.applied;
          // 全量重建与增量补录是**两件事**，提示文案不能相同（全量重建可能刚经历 410）
          pushNotice = r.mode == 'bootstrap'
              ? '已从桌面全量重建本机镜像（${r.applied} 行）。'
              : '已从桌面同步 ${r.applied} 条记录。';
        }
        // ★ **不管这一趟落了几行，成功之后都把会话清单与库对齐一次**（2026-11-15 真机）：
        // 库可能在**之前的某一趟**里被换掉了（全量重建 / 410 / 另一台设备改过），那一趟
        // 可能正赶上 Run 在跑而跳过了刷新；之后每趟都是 `applied == 0`，于是界面上的
        // 会话列表就永远停在旧的那一份 —— 表现是"同步成功了，可 AI 工作台的对话记录
        // 要重启 App 才刷新"。读一次本机清单很便宜（桌面是一次本地 GET），
        // 而且 [_refreshConversations] 只在**内容真的变了**时才通知，
        // 不会把"每 25 秒一次"变成侧栏每 25 秒重建一次。
        // ⚠ 判据是"**任何**会话在跑"，不是当前会话：手机上的同步会整行改写本机库，
        // 任何一条会话还在流式时拉下来都会把 Live 状态搅乱。按会话并发之后
        // 用 `sending`（只看当前会话）判断，就会出现"B 在跑、A 页面上做了一次拉取"，
        // 正好把 B 那一轮正在长的那条消息冲掉。
        if (!anyRunning) {
          final listChanged = await _refreshConversations();
          if (listChanged || r.applied > 0) {
            // **库变了，界面得跟着变**（2026-11-09 真机）：
            // 以前这里只记一句"同步了几条"，打开着的会话一个像素都不动 ——
            // 桌面的回执（`submit-reply-<queueId>`）已落入本机库，却需要
            // 手点一次刷新才看得见。
            final open = conversation?.id;
            if (open != null && r.applied > 0) await _reloadMessages(open);
            _notifyNow();
          }
        }
        debugPrint(
          '[M4] 下行：mode=${r.mode} applied=${r.applied} cursor=${r.cursor}',
        );
      } else {
        _pullFailures++;
        debugPrint(
          '[M4] 下行：ok=false mode=${r.mode} cursor=${r.cursor} error=${r.error}',
        );
        if (r.error != null) {
          // 失败要如实说，但不吵人：游标一个字都没动，下次接着拉
          pushNotice = '从桌面拉取失败，${r.error}';
        }
      }
      return r.applied;
    } catch (e) {
      _pullFailures++;
      // 通道异常（桥未启动 / 库损坏）：与上行同一处置 —— 只记录一句
      pushNotice = '从桌面拉取失败，$e';
      debugPrint('[M4] 下行：异常 $e');
      return 0;
    } finally {
      _pullingChanges = false;
    }
  }

  bool _pullingChanges = false;

  /// 把**会话清单**与库对齐一次（拉取成功之后、界面回到聊天页时都用它）。
  ///
  /// 为什么不能拿"`applied > 0`"当作"列表要刷新"的判据：镜像被全量重建的那一趟可能
  /// 正好赶上 Run 在跑（那一趟有意跳过刷新），之后每一趟都是 `applied == 0` ——
  /// 于是界面上永远是重建前的那份列表，只有重启 App 才会重新读（2026-11-15 真机：
  /// "同步成功了，但 AI 工作台的对话记录重启才刷新"）。
  ///
  /// ⚠ 只在**内容有差别**时通知：手机每 25 秒拉一次，无条件通知等于让侧栏每 25 秒
  /// 重建一次（`_ConversationList` 就是按"列表实例变了"来判断要不要重绘的）。
  /// 内容没变就什么都不做，所以调用方可以放心地"每次回到这一页都对齐一次"。
  Future<void> refreshConversations() async {
    await _refreshConversations();
  }

  /// [refreshConversations] 的实现：内容真的变了才写回并通知，返回"变了没有"。
  Future<bool> _refreshConversations() async {
    final next = await _safeListConversations();
    // 当前会话要不要补回列表：判据见 [_keepCurrentWhenMissing]（一行空壳幽灵的代价
    // 是"点开就报对话不存在"，所以这里不是无条件补）。
    final current = conversation;
    if (current != null &&
        !next.any((c) => c.id == current.id) &&
        _keepCurrentWhenMissing(current)) {
      next.insert(0, current);
    }
    // 顺序以后端那份为准（`updated_at DESC`），只把"新对话"提到第一条
    final placed = _placeNewConversation(next);
    if (_sameConversationList(conversations, placed)) return false;
    conversations = placed;
    notifyListeners();
    return true;
  }

  // -----------------------------------------------------------------------
  //  列表顺序：**只有"新对话"在第一条**，其余一条都不动
  // -----------------------------------------------------------------------

  /// 正在编辑、且允许"置顶"的那条会话（**只有空的新对话**，见 [newConversation]）。
  ///
  /// 规则（2026-11-29 用户两次纠正后定稿）：
  ///   * **只有"新对话"（一条消息都没有）排第一** —— 冷启动落在的那条 / 点「新建对话」
  ///     建出来的那条；
  ///   * **点一条历史会话，什么都不挪**：用户是去看它，不是要把它从原位置揪出来
  ///     （前一版"点哪条哪条到最前"被用户否掉了）；
  ///   * 冷启动复用哪条空壳，就把它放到第一条 —— 这样第一条**永远就是当前打开的那条**，
  ///     否则会出现"正在聊的和列表第一条是两个东西"。
  ///
  /// 除这一条之外，顺序完全交给后端的 `updated_at DESC`（以及后端刷新时带回来的
  /// 那一份），前端不按时间重排 —— 整体重排曾经把两条记录"对调"（见 docs/pitfalls.md）。
  AiConversation? _topNewConversation;

  /// 把 [items] 里的 [_topNewConversation] 挪到第一条，其余相对顺序原样。
  List<AiConversation> _placeNewConversation(List<AiConversation> items) {
    final top = _topNewConversation;
    if (top == null) return List.of(items);
    final rest = <AiConversation>[];
    AiConversation? hit;
    for (final c in items) {
      if (c.id == top.id) {
        hit ??= c;
        continue;
      }
      if (rest.any((x) => x.id == c.id)) continue;
      rest.add(c);
    }
    return [hit ?? top, ...rest];
  }

  /// 就地把"新对话"挪到最前（其余顺序不变）。
  ///
  /// 内容没变时连列表实例都不换：`_ConversationList` 是"实例变了才重绘"的。
  void _moveNewConversationToTop() {
    if (conversations.isEmpty) return;
    final placed = _placeNewConversation(conversations);
    var same = placed.length == conversations.length;
    for (var i = 0; same && i < placed.length; i++) {
      if (!identical(placed[i], conversations[i])) same = false;
    }
    if (!same) conversations = placed;
  }

  /// 两份会话清单是不是"看上去一样"（顺序、id、标题、条数、归档、更新时间都比）。
  ///
  /// `AiConversation` 没重写 `==`，所以只能逐字段比；这里比的正好是**列表上会显示**
  /// 的那几样 —— 别的字段变了不影响这一栏。
  static bool _sameConversationList(
    List<AiConversation> a,
    List<AiConversation> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.id != y.id ||
          x.title != y.title ||
          x.messageCount != y.messageCount ||
          x.archived != y.archived ||
          x.updatedAt != y.updatedAt) {
        return false;
      }
    }
    return true;
  }

  /// 本次会话累计**从桌面拉下来**的行数（界面上与 [syncedToDesktop] 对称）。
  int syncedFromDesktop = 0;

  /// 上行重试的定时器（只在**队列里真有待办**时存在）。
  Timer? _outboxRetry;

  /// 定时重试的间隔。故意不短：上行是后台补课，不是实时通道；
  /// 真正"内容定稿"的时刻（每轮 Run 收尾）本来就会各推一次。
  static const _kOutboxRetryInterval = Duration(seconds: 45);

  /// 现在有没有挂着上行重试（回归用例据此证明"空队列不空转"）。
  @visibleForTesting
  bool get outboxRetryArmed => _outboxRetry != null;

  void _armOutboxRetry() {
    if (!_source.isLocal) return;
    // 已经挂着就不叠第二个（`periodic` 会一直拍到队列被推空）
    _outboxRetry ??= Timer.periodic(
      _kOutboxRetryInterval,
      (_) => unawaited(syncOutbox()),
    );
  }

  void _cancelOutboxRetry() {
    _outboxRetry?.cancel();
    _outboxRetry = null;
  }

  /// 回到前台（很可能刚恢复网络）补推一次（**M4 补全**）。
  ///
  /// 为什么是"回到前台"而不是"网络恢复"：Android 的连接状态回调要新引一个依赖
  /// （`connectivity_plus`），而这个工程里**已有的**生命周期钩子是 `AppLifecycleListener`
  /// （`lib/app.dart` 用它做退出的收尾），所以这条就落在"回到前台"上 ——
  /// 从其他 App / 锁屏返回时补推一次，对应"刚恢复网络"的常见时机。
  ///
  /// 两条纪律：**先看本地队列**（没有待办就一条网络请求都不打），以及
  /// 失败只记 [pushNotice]、**绝不拦聊天页**（离线是手机的常态）。
  Future<void> onAppResumed() async {
    if (!_source.isLocal) return;
    // ① 上行：**先问本地队列**，没有待办就不推（绝不空转烧电）
    if (await _pendingOutbox() > 0) await syncOutbox();
    // ② 下行：**不管本机队列空不空都要拉一次** —— 桌面那边可能刚改过东西
    //    （桌面上刚删除会话 / 另一台设备正在聊天），而本机队列为空。
    //    上限是"每次回前台一次"，不是轮询；失败只记提示。
    await pullChanges();
  }

  /// 问**本地库**还有几条待推（不出网）。
  ///
  /// 读不动时当作"没有待办"：这条通道坏了是另一件事（比上行失败严重得多），
  /// 不该让"回到前台"变成一次崩溃；下次 Run 收尾 / 冷启动照旧会推。
  Future<int> _pendingOutbox() async {
    try {
      return await _source.pendingOutbox();
    } catch (e) {
      // 读不动当作"没有待办"（这条通道坏了是另一件事，不该让"回到前台"变成崩溃）。
      // 但**别静默**：真机上"消息一直没上桌面"时就靠这一行日志区分是网络还是本机库。
      debugPrint('[M4] 读不到本地待推队列，这一拍先不推：$e');
      return 0;
    }
  }

  /// 设置页「本机数据与同步」要显示的那个数：本机还有几条没推到桌面。
  ///
  /// 与内部那一份是同一条查询（只读本地库、不出网）；桌面（非本地源）恒 0。
  Future<int> pendingOutboxCount() => _pendingOutbox();

  /// 生命周期钩子（只在手机上，且只装一次）：回到前台补推一次上行。
  AppLifecycleListener? _lifecycle;

  void _installLifecycleHook() {
    if (_lifecycle != null || !_source.isLocal) return;
    try {
      _lifecycle = AppLifecycleListener(
        onResume: () {
          _startPullTimer();
          unawaited(onAppResumed());
        },
        // 切后台 / 被遮住就停：不在后台轮询（省电，也不跟系统的网络休眠打架）
        onInactive: _stopPullTimer,
        onHide: _stopPullTimer,
        onPause: _stopPullTimer,
      );
      // 启动时本来就在前台：配对信息此时已读进内存，直接开始周期拉取
      _startPullTimer();
    } catch (_) {
      // 极少数宿主（纯 Dart 单测）没有 WidgetsBinding：没有这个钩子不影响其它路 ——
      // 冷启动与 Run 收尾那两处触发照旧在
    }
  }

  /// 前台周期拉取（桌面回执 / 桌面改动）的定时器。
  ///
  /// 为什么要有它：桌面的回执（`submit-reply-<queueId>`）就是一条普通 `ai_messages`，
  /// 而 [pullChanges] 原来只在冷启动 / 回前台 / 手动下拉时触发 —— 停留在会话中
  /// 盯着等，回执永远不来（2026-11-08 真机）。手机回到前台后补一条周期通道，
  /// 不追求实时，只要求"坐着等也能等到"。
  Timer? _pullTimer;

  /// 25 秒一次：回执不是实时通道，但不应当等到重开 App；
  /// 比上行重试（45s）密一点，两者撞在一起也无妨（拉本身有防重入）。
  static const _kPullInterval = Duration(seconds: 25);

  /// 连续失败几次（成功一次清零）。桌面离线是手机常态：**退避**比每 25 秒
  /// 撞一次 15 秒超时省电得多（真机实测离线时会一直这么打）。
  int _pullFailures = 0;

  /// 暂停标志：`_pullTimer` 为 null 也可能是"正等着结果"，不能据此重排。
  bool _pullPaused = false;

  /// 下一次拉取的间隔：25s → 50s → 100s → 200s → 300s（上限 5 分钟）。
  Duration get _pullDelay {
    final factor = 1 << _pullFailures.clamp(0, 4);
    final ms = _kPullInterval.inMilliseconds * factor;
    return Duration(
      milliseconds: ms.clamp(_kPullInterval.inMilliseconds, 300000),
    );
  }

  /// 周期拉取的前置：手机 + 已配对（地址与令牌都在）。
  bool get _canAutoPull {
    if (!_source.isLocal) return false;
    final url = baseUrlProvider?.call().trim() ?? '';
    final token = pairingToken?.trim() ?? '';
    return url.isNotEmpty && token.isNotEmpty;
  }

  void _startPullTimer() {
    if (!_canAutoPull) return;
    _pullPaused = false;
    _pullTimer?.cancel();
    _pullTimer = Timer(_pullDelay, () async {
      _pullTimer = null;
      // 任何一条会话在跑 Run（流式回包）时不拉：别把 Live 状态搅乱；
      // 等 Run 收尾 / 回前台再拉。按会话并发之后这里必须看 `anyRunning` ——
      // 只看当前会话的话，A 页面上的一次自动拉取会落到正在跑的 B 那一轮身上。
      if (_pullPaused || !_canAutoPull || anyRunning) {
        if (!_pullPaused) _startPullTimer();
        return;
      }
      await pullChanges();
      // 失败已经在 `pullChanges` 里累计，下一次按退避间隔排；
      // 切后台 / dispose 之后绝不再排（`_pullPaused`）。
      if (!_pullPaused && _canAutoPull && !anyRunning) _startPullTimer();
    });
  }

  void _stopPullTimer() {
    _pullPaused = true;
    _pullTimer?.cancel();
    _pullTimer = null;
  }

  /// 现在有没有挂着前台周期拉取（回归用例据此证明"配对后才会挂、dispose 会收"）。
  @visibleForTesting
  bool get pullTimerArmed => _pullTimer != null;

  @visibleForTesting
  void debugStartPullTimer() => _startPullTimer();

  @visibleForTesting
  void debugStopPullTimer() => _stopPullTimer();

  /// 回归用例用：手动触发一次"与库对齐"（私有方法 [`_reloadMessages`]）。
  ///
  /// 正常路径由 Run 收尾 / 同步 / 回前台触发；测试里没有这些外部事件，直接调它。
  @visibleForTesting
  Future<void> debugReloadMessages(String conversationId) =>
      _reloadMessages(conversationId);

  /// 本次会话累计推上桌面的条数（界面可以据此显示"已同步"）。
  int syncedToDesktop = 0;

  /// 上行的如实说明（推成功 / 还有几条没上去 / 为什么没上去）。
  String? pushNotice;

  /// 连续几次从桌面拉取都失败 → 界面上给一句"桌面暂时连不上"。
  ///
  /// 手机离线是常态，**不拦发送**；这条只解释"为什么回执还没来"，
  /// 并让用户知道消息仍在本地队列里。连续失败两次才亮，避免一次抖动就报警。
  bool get desktopUnreachable => _source.isLocal && _pullFailures >= 2;

  /// **从桌面取密钥**（`GET /api/ai/credentials?refs=…`，`docs/pairing-design.md` §11.2）。
  ///
  /// 返回的是**给人看的一句话**（拿到几把、哪几把没拿到），不是异常也不是布尔 ——
  /// 这件事的失败方式是"一部分拿到、一部分没有"，只回 ok/失败 就没法如实说。
  ///
  /// 四条纪律：
  ///  ① 只在手机（本地 harness）上做：桌面自己就是密钥的真源，没有"从别处取"这回事；
  ///  ② ref 只从 provider 的 `credentialRef` 来（"这把密钥叫什么名字"只有它有）；
  ///  ③ 值只经手一次：从响应直接写进**本机密钥库**，**绝不**进返回句、日志或界面状态
  ///     （AIH-012：值不回读、不回显）；
  ///  ④ 未授权的 ref **后端不返回也不报错**，所以"没拿到"要由调用方按差集如实说出来。
  Future<String> syncCredentialsFromDesktop() async {
    if (!_source.isLocal) {
      return '这台设备上的密钥就在本机后端，不需要从桌面同步。';
    }
    final token = pairingToken?.trim() ?? '';
    if (token.isEmpty) {
      return '还没有配对令牌，先在设置 →「远程访问与配对」里和桌面配一次对，再来取密钥。';
    }
    final base = baseUrlProvider?.call().trim() ?? '';
    if (base.isEmpty) return '还不知道桌面地址，先在设置里填上桌面的地址。';

    final refs = <String>{};
    for (final p in providers) {
      final ref = p.credentialRef?.trim();
      if (ref != null && ref.isNotEmpty) refs.add(ref);
    }
    if (refs.isEmpty) return '模型清单里没有任何需要密钥的 Provider，没有可同步的东西。';

    final api = _injectedAuthApi?.call(base) ?? InboundAuthApi(base);
    try {
      final got = await api.fetchCredentials(refs.toList(), token: token);
      // 空值等于没拿到：后端对"桌面没配过"与"没授权"都不给这个 ref
      final delivered = <String, String>{
        for (final e in got.entries)
          if (e.value.trim().isNotEmpty) e.key: e.value,
      };
      final missing = refs.where((r) => !delivered.containsKey(r)).toList();
      final written = <String>[];
      final failed = <String>[];
      for (final entry in delivered.entries) {
        final provider = _providerForRef(entry.key);
        if (provider == null || !credentials.isLocal) {
          failed.add(entry.key);
          continue;
        }
        try {
          // 值在这里**只出现这一次**（写进 Keystore 之后本进程不再持有它）
          await credentials.save(provider, entry.value);
          written.add(entry.key);
        } catch (_) {
          failed.add(entry.key);
        }
      }
      if (written.isNotEmpty) await _refreshCredentialStatus();
      final parts = <String>[
        written.isEmpty
            ? '桌面没有下发任何密钥'
            : '已从桌面取得并写入本机密钥库 ${written.length} 把（${written.join('、')}）',
      ];
      if (missing.isNotEmpty) {
        parts.add(
          '${missing.length} 把没拿到（桌面没配过，或这台设备还没被允许下行密钥），分别是'
          '${missing.join('、')}',
        );
      }
      if (failed.isNotEmpty) {
        parts.add('${failed.length} 把写不进本机密钥库（${failed.join('、')}）');
      }
      return '${parts.join('。')}。';
    } catch (e) {
      return '从桌面同步密钥失败，$e';
    } finally {
      api.dispose();
    }
  }

  /// 找这个 ref 属于哪条 provider（密钥下行只回 ref，"怎么存"要按 provider 走）。
  AiProvider? _providerForRef(String ref) {
    for (final p in providers) {
      if ((p.credentialRef ?? '').trim() == ref) return p;
    }
    return null;
  }

  /// 取完密钥把清单上的"有没有 key"重新对齐到**本机**（不然界面上还是"未配置"）。
  Future<void> _refreshCredentialStatus() async {
    try {
      providers = await _overlayDeviceCredentials(providers);
      notifyListeners();
    } catch (_) {
      // 只是显示没跟上，不改变"已经写进密钥库"这个事实
    }
  }

  /// 把每条 provider 的凭据状态换成**本机**的（手机专有）。
  ///
  /// 拿不到就原样保留桌面那份，并且**不抛** —— 这里失败不该让整个列表消失
  /// （至少还能查看 provider 与模型）。
  Future<List<AiProvider>> _overlayDeviceCredentials(
    List<AiProvider> list,
  ) async {
    if (!credentials.isLocal) return list;
    final out = <AiProvider>[];
    for (final p in list) {
      try {
        out.add(p.withCredential(await credentials.statusOf(p)));
      } catch (_) {
        out.add(p);
      }
    }
    return out;
  }

  // 手机侧那份 SharedPreferences **清单缓存已退役**（2026-09-27）。
  //
  // 它当年的用途是"桌面下发的清单在离线时可读"，而那个位置现在由**本机库**
  // （`ai_providers` / `ai_models`，见 `lib/core/provider_store.dart`）占着：
  // 本机表离线可读**又可写**，可在手机上独立配置 provider。
  // 两份都读就会出现同一个 provider 两套 baseURL / 能力声明 —— 谁赢看不出来，
  // 而它决定"这条消息发得出去吗"。所以**一个端只留一份清单**（§14.4：两端各一份、
  // 不做自动合并），缓存代码连同那两个键一并删除，避免日后被重新读回。
  //
  // ⚠ 与 AIH-012 的关系：那条纪律是"清单里不许有密钥"，它现在由**本机库**那份承载 ——
  // `ai_providers` 表里只有 `credential_ref`（名字），值在本机密钥库；
  // DTO 的键集合由 harness 的 `ProviderStoreTest` 盯着（`credential` 键都不许写）。

  /// 挑一条现成的空会话接着用；一条都没有才真的新建。
  ///
  /// "空"要**同时**满足三件事：会话里一条消息都没有、本地草稿里也没有打了一半的字
  /// 或挂着的附件、并且它**还在左侧列表里**（判据见 [_shellIsUsable]）。
  /// 只看 `messageCount` 会把未发送的内容当成垃圾删除。
  ///
  /// ⚠ **一条都不删**（2026-11-08/11-15 两次事故之后定的）：以前这里会"只留最新的一条、
  /// 其余清掉"，而清掉走的是带**本机删除标记**的删除 —— 一旦判空判错（镜像还没同步全，
  /// 每条会话都看起来是空的），几十条真会话就被永久隐藏了（标记只增不删）。
  /// 空壳多点只是列表里多几行"新对话"，删错一条就是数据没了 —— 这个取舍不值得赌。
  Future<void> _startFreshConversation() async {
    final reusable = <AiConversation>[];
    for (final c in conversations) {
      if (c.archived || c.messageCount != 0) continue;
      final draft = await loadDraft(c.id);
      if (_shellIsUsable(c, draft)) reusable.add(c);
    }
    // 复用**最新**的那一条空壳（与下面 `newConversation` 的"复用本次运行自己建的空壳"
    // 同一个判据）：以前这里直接拿第一条，而"第一条"取决于后端的 `updated_at DESC`，
    // 每次冷启动可能挑中不同的空壳 —— 左侧列表里那条被打开的"新对话"因此来回跳。
    // 这里数的是**空壳之间**的新旧，所以用 `lastTouched`（它只在空壳之间比较）。
    reusable.sort((a, b) {
      final at = a.lastTouched;
      final bt = b.lastTouched;
      if (at == null && bt == null) return 0;
      if (at == null) return 1;
      if (bt == null) return -1;
      return bt.compareTo(at);
    });
    if (reusable.isEmpty) {
      await _createConversation();
      return;
    }
    // 冷启动落在哪条空壳上，那条就是"新对话"，排在第一条（其余一条都不动）——
    // 否则会出现"正在聊的那条在列表中间、第一条却是另一条空壳"。
    _topNewConversation = reusable.first;
    _openEmptyConversation(reusable.first);
  }

  /// 这条会话能不能当"新对话"用（自己看见的判据）。
  ///
  /// 三条：一条消息都没有、草稿里也没有待发送的内容、**界面上真的还有它**。
  ///
  /// ⚠ 最后一条不是多余的（2026-12-01 用户报）：后端列表只回最新 200 条，
  /// 自己刚建的空壳一旦掉到窗口外，界面上就再也点不到它。拿它当"新对话"时，
  /// 发送走的是 `POST /api/ai/conversations/{id}/runs` —— 后端回 400 `会话不存在`，
  /// 用户看到的就是"说了几句话，再发就提示对话不存在"。
  bool _shellIsUsable(
    AiConversation c,
    ({String text, List<AiAttachment> attachments}) draft,
  ) =>
      !c.archived &&
      c.messageCount == 0 &&
      draft.text.trim().isEmpty &&
      draft.attachments.isEmpty &&
      conversations.any((x) => x.id == c.id && x.messageCount == 0);

  /// 刷新时后端那份里已经没有**当前会话**了：还要不要把它补回列表？
  ///
  /// 补回来的那一行是界面上唯一能点回它的东西，所以判据只看"它还是不是一个能用的会话"：
  ///   * 还在跑的那条**必须**补 —— 后端那份里它还是旧记录（整轮跑完才落库），
  ///     拿后端那份盖掉，切回来那份正文就找不到了；
  ///   * 已经有消息的那条也补（多窗口下后端只回自己库那份时就是这种）；
  ///   * **一条消息都没有的空壳不补**：它出了后端的 200 条窗口就该从列表里消失，
  ///     补着它只会留下一条"点开就报对话不存在"的幽灵（2026-12-01 用户报）。
  bool _keepCurrentWhenMissing(AiConversation current) =>
      isConversationBusy(current.id) ||
      current.messageCount != 0 ||
      _sessionShells.contains(current.id);

  /// 把输入区托盘换成这条会话草稿里挂着的附件（附件按会话归属，不跨会话搬运）。
  Future<void> _applyDraftAttachments(String conversationId) async {
    final draft = await loadDraft(conversationId);
    attachments
      ..clear()
      ..addAll(draft.attachments);
    if (attachments.isEmpty) {
      preflight = null;
      notifyListeners();
    } else {
      await refreshPreflight();
    }
  }

  /// 离开当前会话之前，把输入区的附件托盘存回它的草稿。
  Future<void> _stashAttachments() async {
    final conv = conversation;
    if (conv == null || conv.id.startsWith('local-')) return;
    final prefs = await _store;
    final text = prefs.getString('$_kDraftTextPrefix${conv.id}') ?? '';
    await saveDraft(conv.id, text, attachments: attachments);
  }

  /// 模型目录当前的**如实说明**（离线且本机没缓存过这个 Provider 时非 null）。
  ///
  /// 为什么要单独一个字段：[providers] 从缓存来时界面已经有清单可用了，但
  /// "**这个** Provider 的模型目录本机还没缓存过"是另一件事 —— 不说清楚，
  /// 只会显示空选择器，无法判断"模型是否被删除"。
  String? modelsIssue;

  Future<void> _loadModels() async {
    final p = selectedProvider;
    modelsIssue = null;
    if (p == null) {
      models = const [];
      selectedModel = null;
      return;
    }
    if (_isPhone) {
      // 手机：模型目录也来自**本机库**（离线可用的真源）。
      //
      // 空目录要如实说：能力声明是"发得出去"的前提（附件与工具在准入那一步看它），
      // 而这里为空时只会显示空选择器 —— 需要说明在哪里添加。
      try {
        models = await _providerStore.listModels(p.id);
        if (models.isEmpty) {
          modelsIssue =
              '本机还没为「${p.displayName}」配过模型清单，'
              '去「AI 模型与凭据」里加一个模型（能力要显式声明，别指望它按名字猜），'
              '加完这里就能选它了。';
        }
      } catch (e) {
        models = const [];
        modelsIssue = '读本机那份模型清单失败，$e';
      }
    } else {
      // 桌面：后端是唯一真源，拿不到就**如实抛**（界面显示"连接后端失败"）——
      // 给一个空目录会让人以为"模型都被删了"。
      models = await _api.listModels(p.id);
    }
    if (selectedModel != null &&
        !models.any((m) => m.id == selectedModel!.id)) {
      selectedModel = null;
    }
    selectedModel ??= models.where((m) => m.enabled).firstOrNull;
    _clampReasoningEffort();
  }

  Future<void> selectProvider(AiProvider? p) async {
    selectedProvider = p;
    selectedModel = null;
    await _loadModels();
    // 离线且本机未缓存该 Provider 的目录：**立即说明**（否则只显示空选择器，
    // 只能猜"是不是模型全被删了"）。成功 / 有缓存时不动 error —— 别把别的错误盖掉。
    if (modelsIssue != null) error = modelsIssue;
    await refreshPreflight();
    notifyListeners();
  }

  /// 选用**另一条 Provider** 下的模型（工作台的模型选择器按来源分组之后走的就是这条路）。
  ///
  /// 为什么不直接 "先 [selectProvider] 再 [selectModel]"：那两步都是 `await` 的，
  /// 而 `_loadModels()` 收尾会把 `selectedModel` 收敛成"目录里第一个启用的"——
  /// 夹在中间的那次选中于是**被覆盖掉**（选到别的模型，或者干脆空着）。
  /// 这里把"换 Provider"和"选模型"合成一步，顺序才定得下来。
  Future<void> selectModelFrom(AiProvider p, AiModel m) async {
    if (selectedProvider?.id != p.id) {
      selectedProvider = p;
      selectedModel = null;
      try {
        await _loadModels();
      } catch (e) {
        // 目录读取失败**不应导致无法选中**：该模型已显示在界面中。
        error = '读「${p.displayName}」的模型目录失败，$e';
        models = catalogByProvider[p.id] ?? const [];
      }
      if (!models.any((e) => e.id == m.id)) {
        models = catalogByProvider[p.id] ?? models;
      }
    }
    await selectModel(m);
  }

  /// 切换模型必须立刻重算准入（AIH-029），不能等到发送时才提示。
  Future<void> selectModel(AiModel? m) async {
    selectedModel = m;
    _clampReasoningEffort();
    await refreshPreflight();
    await _rememberModel();
    notifyListeners();
  }

  /// 把消息中记录的 `modelId` 转换为界面可读名称（  /// "如果本轮对话使用模型与上轮不同，需要在回复气泡显示出来"）。
  ///
  /// 后端给每条助手消息都落了 `model_id`（`ai_messages.model_id`），所以**历史气泡**
  /// 也能如实显示当时用的是哪个模型 —— 不是"当前选中的模型"。
  /// 目录中查不到（更换 Provider / 删除模型）时返回 id 本身，不显示空白。
  String modelLabelOf(String? modelId) {
    final id = (modelId ?? '').trim();
    if (id.isEmpty) return '';
    for (final m in models) {
      if (m.id == id) return m.displayName.isEmpty ? id : m.displayName;
    }
    return id;
  }

  /// 选择思考强度。模型没声明这个档位时直接忽略（真源在模型目录，AIH-056）。
  void selectReasoningEffort(AiReasoningEffort effort) {
    final allowed =
        selectedModel?.selectableEfforts ?? const <AiReasoningEffort>[];
    if (!allowed.contains(effort)) return;
    reasoningEffort = effort;
    _rememberModel();
    notifyListeners();
  }

  /// 换模型后把档位收敛回合法集合：新模型没有这个档位就退回「默认」（什么都不发）。
  void _clampReasoningEffort() {
    final allowed =
        selectedModel?.selectableEfforts ?? const <AiReasoningEffort>[];
    if (!allowed.contains(reasoningEffort)) {
      reasoningEffort = AiReasoningEffort.off;
    }
  }

  // -----------------------------------------------------------------------
  //  会话
  // -----------------------------------------------------------------------

  Future<void> newConversation() async {
    // 新会话还没有状态：别把上一条的任务 / 计划留在右侧栏。
    sessionState = const AiSessionState();
    sessionStateError = null;
    try {
      // 换新对话之前，把当前这条的附件存回它的草稿（切会话不丢东西）。
      await _stashAttachments();
      // ★ **能复用就复用，绝不"建一条新的、删掉旧的"**：
      // 删除会写本机删除标记（只增不删），判空判错一次那条会话就永远回不来了
      // （2026-11-08 一次清掉 50 条；2026-11-15 又踩了一次，见 docs/pitfalls.md）。
      // 复用的对象只认**本次运行里自己新建的**空壳，桌面下来的会话一行都不碰。
      final shell = await _reusableShell();
      if (shell != null) {
        // 眼前这条本来就是空的（刚开的"新对话"，输入区也没东西）：不必重开一遍，
        // 否则"点新建什么都没发生"，还会把它的草稿清掉。
        if (conversation?.id == shell.id) {
          _topNewConversation = shell;
          _moveNewConversationToTop();
        } else {
          _topNewConversation = shell;
          _openEmptyConversation(shell);
        }
        await _clearDraft(shell.id);
      } else {
        await _createConversation();
      }
    } catch (e) {
      error = '新建会话失败，$e';
    }
    notifyListeners();
  }

  /// 本次 App 运行里**自己新建**的会话（"新建对话"点出来的空壳）。
  ///
  /// 只有它们允许被"新建对话"复用：桌面上下来的一条空会话可能只是"手机上还没同步到
  /// 它的消息"，拿它当新会话会把用户的话写进别人的历史里。
  final Set<String> _sessionShells = {};

  /// 找一条可以当"新对话"用的空壳（没有就回 null，由调用方真的新建一条）。
  ///
  /// 判据是 [_shellIsUsable] 那三条，再加上**本次运行建的**：
  /// 否则桌面上下来的一条空会话（可能只是消息还没同步过来）会被当成新对话，
  /// 用户的话就写进了别人的历史里。
  Future<AiConversation?> _reusableShell() async {
    for (final c in conversations) {
      if (!_sessionShells.contains(c.id)) continue;
      if (c.archived || c.messageCount != 0) continue;
      final draft = await loadDraft(c.id);
      if (_shellIsUsable(c, draft)) return c;
    }
    return null;
  }

  /// 真正落库一条新会话，并切过去（新建 / 冷启动都走这里）。
  ///
  /// 落库的地点由 [_source] 决定：桌面落后端库，手机落**本地库**（桌面离线也能开新对话）。
  Future<void> _createConversation() async {
    final conv = await _source.createConversation(
      providerId: selectedProvider?.id,
      modelId: selectedModel?.id,
    );
    _sessionShells.add(conv.id);
    conversations = [conv, ...conversations];
    _topNewConversation = conv;
    _openEmptyConversation(conv);
  }

  /// 切到一条空会话：消息、附件托盘、流式状态一起清干净。
  ///
  /// ⚠ **只把"新对话"挪到第一条**（[_topNewConversation] 已由调用方设好），
  /// 不拿"当前会话"去置顶：用户点开一条历史会话只是去看它，不代表它要换位置。
  void _openEmptyConversation(AiConversation conv) {
    conversation = conv;
    _moveNewConversationToTop();
    messages = const [];
    // 按需取回的正文只属于**上一页那一份** `messages`：不带过去
    _loadedBodies.clear();
    _bodyErrors.clear();
    attachments.clear();
    preflight = null;
    _liveReasoning.clear();
    _liveToolCalls.clear();
    _stopWatchingArtifacts();
    notice = null;
    _syncConversationStats();
  }

  /// 打开历史会话。切走时**不删**上一条（哪怕它看着是空的）。
  ///
  /// ⚠ **列表顺序一条都不动**（2026-11-29 用户明确要求）：只有"新对话"在第一条，
  /// 点开哪条历史会话都只是在原地打开它 —— 上一版"点哪条哪条到最前"被否掉了。
  Future<void> openConversation(String id) async {
    if (conversation?.id == id) return;
    try {
      await _stashAttachments();
      conversation = conversations.firstWhere((c) => c.id == id);
      // 按需取回的正文只属于**上一页那一份** `messages`：换会话就作废
      _loadedBodies.clear();
      _bodyErrors.clear();
      // 库里那条流式助手的 text 是空的（整轮跑完才落库）——切回来时用内存里
      // 那份正在生成的正文覆盖回去，否则界面显示为"前面的答复全部消失"
      messages = _overlayInflight(await _source.listMessages(id));
      _syncConversationStats();
      _syncPendingArtifactWatch();
      await _applyDraftAttachments(id);
      _pruneLiveState();
      // 会话状态跟着会话走：先清掉上一条的，再拉这一条的（失败只记在自己的字段里）。
      sessionState = const AiSessionState();
      sessionStateError = null;
      unawaited(loadSessionState(silent: true));
      notice = null;
    } catch (e) {
      error = '打开会话失败，$e';
    }
    notifyListeners();
  }

  /// 当前会话是不是"空壳"：一条消息都没有，输入区也没有待发送的内容。
  bool get isEmptyConversation =>
      (conversation?.id ?? '').isNotEmpty &&
      messages.isEmpty &&
      attachments.isEmpty;

  /// 后端把会话标题总结出来了（`conversation.updated`）：本地就地更新，**不再拉一次接口**。
  ///
  /// 标题在首次提问后自动生成，不应为此增加一次网络往返；
  /// 但**只改标题**这一个字段，不整条覆盖 —— 事件里的会话对象没有 messageCount 之类的新鲜数据。
  void _applyConversationTitle(String conversationId, String title) {
    conversations = [
      for (final c in conversations)
        if (c.id == conversationId) c.copyWith(title: title) else c,
    ];
    final current = conversation;
    if (current != null && current.id == conversationId) {
      conversation = current.copyWith(title: title);
    }
  }

  Future<void> renameConversation(String title) async {
    final conv = conversation;
    if (conv == null) return;
    try {
      final updated = await _api.patchConversation(conv.id, {'title': title});
      conversations = conversations
          .map((c) => c.id == updated.id ? updated : c)
          .toList();
      conversation = updated;
    } catch (e) {
      error = '重命名失败，$e';
    }
    notifyListeners();
  }

  Future<void> archiveConversation(String id, {bool archived = true}) async {
    try {
      await _api.patchConversation(id, {'archived': archived});
      conversations = await _api.listConversations(includeArchived: archived);
      if (conversation?.id == id && archived) {
        conversation = null;
        messages = const [];
        _stopWatchingArtifacts();
      }
    } catch (e) {
      error = '归档失败，$e';
    }
    notifyListeners();
  }

  /// 主动删除一条会话（会话列表菜单）。
  ///
  /// ## 两半都要删，而且**如实**说清哪一半成了
  ///
  /// 手机上这条会话有两份：**本机镜像**（本地库 —— 界面上看到的就是它）与**桌面那份**
  /// （桌面是唯一真源）。所以：
  ///
  ///  - **本机**：走 [_source] 的**本地实现**（Kotlin `HarnessStore.deleteConversation`）——
  ///    删掉本地行（消息 / 块 / Run / 工具明细靠外键级联，R1）**并写一个本机删除标记**
  ///    （`local_deletions`）。标记是必需的：上行**没有 delete op**，桌面那份不知道本机删过它，
  ///    下一次下行同步就会把它整行覆盖回来、会话**当场复活**（总纲 §25.1 第三条的欠账）。
  ///    在这之前这一步打的是**远端** `DELETE` —— 那条请求够不着本地镜像，
  ///    于是"看起来删了、其实还在"，而本地那份还会在下一次同步时把界面上的行补齐；
  ///  - **桌面**：远端删除**仍然调**（桌面是唯一真源，桌面那份也该删）。
  ///    ⚠ 红线 R3 一个字没改：上行**只有 upsert**，这里没有、也不许有"叫桌面删掉它"的上行 op ——
  ///    下面那句 DELETE 是界面直接打的**远端请求**，与 `_outbox` 无关。
  ///
  /// 两半可能**单独**失败（桌面离线是常态），所以不假装"两边都删了"：
  /// 本机没删掉就把那条留在列表里并说清；桌面没删掉就明说"桌面那份还在"。
  Future<void> deleteConversation(String id) async {
    // 桌面源：只有远端那一半（与改动前完全一致 —— 桌面就是它自己的真源）
    if (!_source.isLocal) {
      try {
        await _api.deleteConversation(id);
        conversations = conversations.where((c) => c.id != id).toList();
        if (conversation?.id == id) {
          conversation = null;
          messages = const [];
          _stopWatchingArtifacts();
        }
      } catch (e) {
        error = '删除失败，$e';
      }
      notifyListeners();
      return;
    }

    String? localFailure;
    try {
      await _source.deleteConversation(id);
    } catch (e) {
      localFailure = '$e';
    }
    String? remoteFailure;
    try {
      await _api.deleteConversation(id);
    } catch (e) {
      remoteFailure = '$e';
    }

    // 界面按**本机**那一半更新（手机上会话的真源是本地库）：本机删掉了才从列表里拿掉
    if (localFailure == null) {
      conversations = conversations.where((c) => c.id != id).toList();
      if (conversation?.id == id) {
        conversation = null;
        messages = const [];
        _stopWatchingArtifacts();
      }
    }

    if (localFailure != null && remoteFailure != null) {
      error = '删除失败，本机 $localFailure，桌面 $remoteFailure';
    } else if (localFailure != null) {
      error = '桌面那份已删除，但本机没删掉，$localFailure';
    } else if (remoteFailure != null) {
      error = '已从本机删除，但桌面上那份还在（$remoteFailure）—— 桌面不在线时就是这样';
    }
    notifyListeners();
  }

  // -----------------------------------------------------------------------
  //  附件
  // -----------------------------------------------------------------------

  void addAttachment(AiAttachment a) {
    attachments.add(a);
    unawaited(_stashAttachments());
    refreshPreflight();
  }

  /// 选好文件后先**试着上传到后端**再进托盘（M3）。
  ///
  /// 上传的目的：准入判定、严格类型识别、缩略图 / 视频预览帧都在后端做，
  /// 前端只拿到一个 id 和客观事实，不把字节留在内存里。
  /// **手机**上桌面不在线时不能因此丢掉用户选的图：上传失败会退成
  /// `local-` 本机附件（本地 Run 可直接内联），并如实提示"只在本机用"。
  Future<void> attachFiles(List<({String name, String path})> files) async {
    if (files.isEmpty) return;
    // 上传结果是后端 DTO（没有本机路径），但手机上的 Run 由本机 harness 执行：
    // 把"名字 → 本机路径"一起交给 _runUpload，回填到 AiAttachment.localPath。
    final localPaths = {for (final file in files) file.name: file.path};
    await _runUpload(
      () => _api.uploadAttachments(files),
      localPaths: localPaths,
    );
  }

  /// 手机本地 Run 的附件可以**不上传桌面**：图片只要本机有原件，就能内联给模型
  /// （r2i 提示词设计是手机上的主力场景，不该被"桌面没开"卡住）。
  ///
  /// 这种附件用 `local-` 前缀的临时 id 标记；它**不能**直接用于排队提交
  /// （desktop 不认识这个 id），但本地 Run / 预览 / 草稿都可用。
  static bool isLocalOnlyAttachmentId(String? id) =>
      id != null && id.startsWith('local-');

  AiAttachment _localOnlyAttachment(String name, String path) {
    final lower = name.toLowerCase();
    final dot = lower.lastIndexOf('.');
    final ext = dot >= 0 ? lower.substring(dot + 1) : '';
    final (mime, modality) = switch (ext) {
      'jpg' || 'jpeg' => ('image/jpeg', 'image'),
      'png' => ('image/png', 'image'),
      'webp' => ('image/webp', 'image'),
      'gif' => ('image/gif', 'image'),
      'heic' => ('image/heic', 'image'),
      'heif' => ('image/heif', 'image'),
      'mp4' => ('video/mp4', 'video'),
      'webm' => ('video/webm', 'video'),
      'mov' => ('video/quicktime', 'video'),
      'mp3' => ('audio/mpeg', 'audio'),
      'wav' => ('audio/wav', 'audio'),
      'ogg' => ('audio/ogg', 'audio'),
      _ => ('application/octet-stream', 'file'),
    };
    var size = 0;
    try {
      size = File(path).lengthSync();
    } catch (_) {
      // 拿不到大小不影响"本机可用"；发送前的 existsSync 会再拦一次
    }
    return AiAttachment(
      id: 'local-${DateTime.now().microsecondsSinceEpoch}-${name.hashCode.abs()}',
      name: name,
      modality: modality,
      mimeType: mime,
      sizeBytes: size,
      localPath: path,
    );
  }

  /// 手机本地 Run 的附件如果还是**本机 id**（选图时桌面不在线），发之前补传一次。
  ///
  /// 消息块上行时带的是 `attachment_id`，而桌面只认自己库里的 id：`local-…` 在那边
  /// 只能画一个回形针占位 —— 文件永远到不了桌面（2026-11-15 真机：手机上那张 5MB 的
  /// 截图，电脑端那条消息只剩一个夹子）。所以**发送前**只要桌面在线就把它们换成桌面 id；
  /// 换不成（还是离线）就保持本机 id：消息照常在手机上跑（内联给模型用的是本机路径），
  /// 只是桌面那份没有文件 —— 界面会如实标出来。
  ///
  /// 返回 `false` = 有附件**没能**换成桌面 id（调用方要如实提示，不能让它悄悄发生）。
  Future<bool> _promoteLocalAttachments() async {
    if (!_source.isLocal) return true;
    final pending = attachments
        .where(
          (a) =>
              isLocalOnlyAttachmentId(a.id) && (a.localPath ?? '').isNotEmpty,
        )
        .toList();
    if (pending.isEmpty) return true;
    try {
      final result = await _api.uploadAttachments([
        for (final a in pending) (name: a.name, path: a.localPath!),
      ]);
      var promoted = 0;
      for (final item in result.items) {
        final id = item.id;
        if (id == null) continue;
        final index = attachments.indexWhere(
          (a) => a.name == item.name && isLocalOnlyAttachmentId(a.id),
        );
        if (index < 0) continue;
        final prev = attachments[index];
        attachments[index] = AiAttachment(
          id: id,
          name: item.name,
          modality: item.modality,
          mimeType: item.mimeType,
          sizeBytes: item.sizeBytes,
          width: item.width,
          height: item.height,
          // 本机路径留着：手机本地 Run 仍要靠它把图内联给模型
          localPath: prev.localPath,
        );
        promoted++;
      }
      if (promoted > 0) {
        await _stashAttachments();
        notifyListeners();
      }
      // 桌面回了别的条目 / 漏回这一条：没换成的仍然是本机 id，要如实说
      return promoted == pending.length;
    } catch (e) {
      // 桌面还是连不上：保持本机 id，消息照常发（这条不是错误，但留一行可查的日志）
      debugPrint('[M4] 附件补传失败（继续保持本机 id）：$e');
      return false;
    }
  }

  /// 把上传失败（或桌面离线）的文件收成**本机附件**；返回真正加进去的条数。
  int _addLocalFallback(Map<String, String> localPaths) {
    if (!_source.isLocal || localPaths.isEmpty) return 0;
    var added = 0;
    localPaths.forEach((name, path) {
      final exists = attachments.any(
        (a) => a.name == name && a.localPath == path,
      );
      if (exists || !File(path).existsSync()) return;
      attachments.add(_localOnlyAttachment(name, path));
      added++;
    });
    return added;
  }

  /// 剪贴板里的**一张图**（截图 / 浏览器复制图片按 Ctrl+V）—— 直接传字节。
  ///
  /// 与 [attachFiles] 是**同一条上传链路、同一套准入**：类型识别、缩略图、
  /// 预检都在后端做；这里只多了一个"字节从哪来"的差别。
  Future<void> attachImageBytes(Uint8List bytes, {required String name}) async {
    if (bytes.isEmpty) return;
    await _runUpload(
      () => _api.uploadAttachmentBytes(name: name, bytes: bytes),
    );
  }

  /// 上传的共同尾巴：置忙 → 收结果（逐条失败也要如实说）→ 存草稿 → 重跑预检。
  ///
  /// 抽出来是为了让"选文件"与"粘图片"不会长成两份逐渐走样的实现
  /// （尤其是 `notice` / `error` / `uploadingAttachments` 这三件事）。
  Future<void> _runUpload(
    Future<AiAttachmentUploadResult> Function() upload, {
    Map<String, String> localPaths = const {},
  }) async {
    uploadingAttachments = true;
    error = null;
    notice = null;
    notifyListeners();
    try {
      final result = await upload();
      // 后端只回 id / 类型 / 尺寸；本机路径按**同一个文件名**回填。
      // 没对上（同名冲突 / 后端改过名）时保留 null，发送前会拦住并让用户重选，
      // 绝不出现"界面上有图、模型没收到"的静默丢失。
      for (final item in result.items) {
        final path = localPaths[item.name];
        final id = item.id;
        if (path == null || id == null) {
          // 粘贴图片字节（没有本机路径）或名字没对上：原样收下，发送前会如实拦住。
          attachments.add(item);
        } else {
          attachments.add(
            AiAttachment(
              id: id,
              name: item.name,
              modality: item.modality,
              mimeType: item.mimeType,
              sizeBytes: item.sizeBytes,
              width: item.width,
              height: item.height,
              localPath: path,
            ),
          );
        }
      }
      if (result.failed.isNotEmpty) {
        // 手机：上传失败的文件仍可只在本机用（本地 Run 不需要桌面 id）。
        final fallback = _addLocalFallback({
          for (final f in result.failed)
            if (localPaths[f.fileName] != null)
              f.fileName: localPaths[f.fileName]!,
        });
        notice = fallback > 0
            ? '有 ${result.failed.length} 个附件没上传到桌面，先只在本机用；排队提交前要重新上传。'
            : '有 ${result.failed.length} 个附件没能上传，${result.failedLabel}';
      }
      // 桌面没回这一条（上传被忽略 / 旧后端只回空表）也要在本机留住 ——
      // 不能因为后端"没报错"就把用户选的附件静默吞掉。
      final accounted = <String>{
        ...result.items.map((e) => e.name),
        ...result.failed.map((e) => e.fileName),
      };
      final missing = <String, String>{
        for (final e in localPaths.entries)
          if (!accounted.contains(e.key)) e.key: e.value,
      };
      if (_source.isLocal && missing.isNotEmpty) {
        final added = _addLocalFallback(missing);
        if (added > 0) {
          notice = '有 $added 个附件没上传到桌面，先只在本机用；排队提交前要重新上传。';
        }
      }
      await _stashAttachments();
      await refreshPreflight();
    } catch (e) {
      // 桌面离线是手机常态：文件只要本机有原件，就先收进托盘，本地 Run 仍可读图。
      final fallback = _addLocalFallback(localPaths);
      if (fallback > 0) {
        notice = '桌面暂时连不上，这些附件先只在本机用；要排队出图时再连桌面重新上传。';
        await _stashAttachments();
        await refreshPreflight();
      } else {
        error = '附件上传失败，$e';
      }
    } finally {
      uploadingAttachments = false;
      notifyListeners();
    }
  }

  void removeAttachmentAt(int index) {
    if (index < 0 || index >= attachments.length) return;
    final removed = attachments.removeAt(index);
    // 同时删除后端那份：尚未用于聊天记录的附件只会占用磁盘。
    // 已被聊天记录引用的会被后端拒绝（历史消息还要显示它的缩略图），这里忽略即可。
    final id = removed.id;
    if (id != null) unawaited(_api.deleteAttachment(id).catchError((_) {}));
    unawaited(_stashAttachments());
    refreshPreflight();
  }

  void clearAttachments() {
    attachments.clear();
    unawaited(_stashAttachments());
    preflight = null;
    notifyListeners();
  }

  /// 预检由**后端**判定（AIH-029/030）；前端只展示结论，不自行放行。
  ///
  /// 已经有后端 id 的附件只发 id：后端以库里的事实为准（前端自称的 MIME / 模态只是线索）。
  Future<void> refreshPreflight() async {
    final p = selectedProvider;
    final m = selectedModel;
    if (p == null || m == null || attachments.isEmpty) {
      preflight = null;
      notifyListeners();
      return;
    }
    try {
      final localOnly = attachments
          .where((a) => isLocalOnlyAttachmentId(a.id))
          .toList();
      if (localOnly.isNotEmpty) {
        // 桌面离线时没有后端的准入事实；用模型声明做**本地**准入：
        // 缺哪种模态就明确拦下，不能"界面有图、模型没收到"。
        final declared = m.inputModalities;
        final blockers = <String>[];
        for (final a in localOnly) {
          final modality = a.modality;
          if (modality != null &&
              modality != 'file' &&
              !declared.contains(modality)) {
            blockers.add('${a.name} 是$modality，当前模型没有声明支持这种输入');
          }
          if (modality == 'image' && a.sizeBytes > 8 * 1024 * 1024) {
            blockers.add('${a.name} 超过 8 MB，本机内联会跳过它；请压缩后再选');
          }
        }
        preflight = AiPreflightResult(
          allowed: blockers.isEmpty,
          blockers: blockers,
        );
        notifyListeners();
        return;
      }
      final ids = attachments.map((a) => a.id).whereType<String>().toList();
      preflight = await _api.preflight(
        providerId: p.id,
        modelId: m.id,
        attachments: ids.length == attachments.length ? const [] : attachments,
        attachmentIds: ids,
      );
    } catch (e) {
      preflight = AiPreflightResult(allowed: false, blockers: ['预检请求失败，$e']);
    }
    notifyListeners();
  }

  /// 部分文件无法获取本地路径（file_picker 偶发）：需如实提示，
  /// 而不是"选了却什么都没发生"。
  void noteAttachmentsUnreadable(List<String> names) {
    if (names.isEmpty) return;
    notice = '这些文件读不到本地路径，已跳过 ${names.join('、')}';
    notifyListeners();
  }

  /// 某个附件在当前模型下的缩略图 / 预览帧地址（界面用）。
  String? thumbUrlFor(String? attachmentId) =>
      attachmentId == null ||
          attachmentId.isEmpty ||
          isLocalOnlyAttachmentId(attachmentId)
      ? null
      : _api.attachmentThumbUrl(attachmentId);

  /// 后端根地址。**只给界面拼图片地址用**（提问卡里的裁图是后端给的相对路径）。
  String get baseUrl => _api.baseUrl;

  /// 原件的地址（点开看大图 / 播视频）。
  String? fileUrlFor(String? attachmentId) =>
      attachmentId == null ||
          attachmentId.isEmpty ||
          isLocalOnlyAttachmentId(attachmentId)
      ? null
      : _api.attachmentFileUrl(attachmentId);

  /// 原件在磁盘上的绝对路径（右键「复制文件」写 `CF_HDROP` 用）。
  ///
  /// 失败**原样抛**（附件不存在 / 文件不在盘上）：调用方把那句话显示出来，
  /// 别假装复制成功。只对**本机后端**有意义 —— 菜单项按 `FileClipboard.supported`
  /// 决定是否出现（手机 / 连别的桌面时不给这一项）。
  Future<String> attachmentPath(String attachmentId) =>
      _api.attachmentPath(attachmentId);

  /// **画廊产物**（媒体 id）的缩略图 / 视频封面地址。
  ///
  /// 必须与附件那两条分开：`/api/ai/attachments/{id}/...` 和 `/api/media/{id}/...`
  /// 是两套 id 空间，混用必然 404（表现为"生成产物后预览图不可用"）。
  String mediaThumbUrlFor(int mediaId) => _api.mediaThumbUrl(mediaId);
  String mediaPosterUrlFor(int mediaId) => _api.mediaPosterUrl(mediaId);
  String mediaFileUrlFor(int mediaId) => _api.mediaFileUrl(mediaId);

  final Map<int, bool> _mediaNsfwCache = {};
  final Map<int, Future<bool>> _mediaNsfwPending = {};

  /// 查询一条画廊产物是不是成人内容（Markdown 里用 `media:<id>` 嵌图时用）。
  ///
  /// 模型正文可能引用较早的产物，不能只按本轮 `comfy_submit` 的 `nsfwMediaIds`
  /// 判断，否则旧产物会绕过「预览图模糊」。同一条只请求一次，并发调用共用同一个 Future。
  Future<bool> mediaIsNsfw(int mediaId) {
    final cached = _mediaNsfwCache[mediaId];
    if (cached != null) return Future<bool>.value(cached);
    final pending = _mediaNsfwPending[mediaId];
    if (pending != null) return pending;
    final future = _api.getMedia(mediaId).then((media) {
      _mediaNsfwCache[mediaId] = media.nsfw;
      return media.nsfw;
    });
    _mediaNsfwPending[mediaId] = future;
    future.then<void>(
      (_) => _mediaNsfwPending.remove(mediaId),
      onError: (_) => _mediaNsfwPending.remove(mediaId),
    );
    return future;
  }

  /// 常规预设清单（`@` 菜单「常规预设」页签用）。
  ///
  /// 失败**原样抛**：面板要把"读不到预设库"如实显示出来，不能伪装成"一条预设都没有"。
  Future<List<Prompt>> listRegularPresets({
    String? query,
    int limit = 200,
  }) async => (await _api.listPrompts(q: query, size: limit)).items;

  /// 一条提示词的工作流原文（画廊接口，但走 AI 的 http client 以便测试能拦到）。
  ///
  /// "生成的产物"包括生成的工作流 —— 回复末尾卡片的「查看工作流」使用它。
  Future<String?> promptWorkflow(int promptId) => _api.promptWorkflow(promptId);

  /// 工作流蓝图 + 接线体检（那条卡上的「看蓝图」用它；同样走注入的 http client）。
  Future<Map<String, dynamic>> workflowBlueprint(
    String raw, {
    bool diagnose = true,
  }) => _api.workflowBlueprint(raw, diagnose: diagnose);

  /// 本机已保存的工作流清单（输入区「选择现有工作流」用；只读）。
  Future<ComfyWorkflowList> listWorkflowFiles({String? q, int limit = 50}) =>
      _api.listWorkflowFiles(q: q, limit: limit);

  /// 读一份本机工作流原文（路径准入在后端）。
  Future<String> readWorkflowFile(String path) => _api.readWorkflowFile(path);

  /// 读一个**文本附件**（工作流 JSON）的正文：输入区 / 气泡点开蓝图编辑用。
  ///
  /// 失败**原样抛**：调用方要把"这个附件打不开"如实说出来，不能退成空白页。
  Future<String> readAttachmentText(String attachmentId) =>
      _api.readAttachmentText(attachmentId);

  /// 把改过的工作流存成文件（落点由后端白名单决定）。
  Future<SavedWorkflow> saveWorkflow({required String raw, String? name}) =>
      _api.saveWorkflow(raw: raw, name: name);

  /// 卡片库（角色卡 / 画风卡）—— 工作台输入区的 `@` 菜单用。
  ///
  /// **只有桌面后端有这两张表**：手机侧没有卡片库，`store.isLocal` 时界面不显示入口。
  /// 失败不在这里吞（调用方要显示"读不到卡片库"），也绝不返回空列表冒充"一张卡都没有"。
  Future<List<CharacterCard>> listCharacterCards({String? query}) =>
      _api.listCharacterCards(query: query);

  Future<List<StyleCard>> listStyleCards({String? query}) =>
      _api.listStyleCards(query: query);

  /// 画廊产物（`@` 菜单「画廊产物」页签用）：最近一批，或按关键词搜全部。
  ///
  /// 与卡片库同一条纪律：失败原样抛，由面板显示"读不到画廊产物"，不伪装成空列表。
  Future<List<MediaAsset>> listGalleryMedia({String? query, int size = 80}) =>
      _api.searchGalleryMedia(query: query, size: size);

  // -----------------------------------------------------------------------
  //  发送
  // -----------------------------------------------------------------------

  /// 发送当前输入。
  ///
  /// 准入判断是**同步**的（[sendBlockReason]，页面用它决定要不要清空输入框）；这里再挡一次，
  /// 因为 `send()` 也可能被别处直接调用 —— 被拒时**只**写 [notice]，绝不动调用方的输入框。
  /// 通过之后：先把这条会话的草稿作废（顺序见下面那段注释），再创建 Run，
  /// 并一直 await 到整轮结束（流式收完 → 落库 → 与服务端对齐）。
  ///
  /// **正在生成时**：这条提问排进 [queuedMessages]，当前这一轮结束后按顺序发出。
  Future<void> send(String text) => sendMessage(OutgoingMessage.plain(text));

  Future<void> sendMessage(OutgoingMessage message) async {
    final body = message.text.trim();
    // 没什么可发的（空正文 + 没附件）：静默返回，不弹任何提示
    if (body.isEmpty && attachments.isEmpty) return;
    // 准入判断与页面共用同一份（[sendBlockReason]）：不通过就**只**写提示，
    // 不先清空输入框 —— 已输入的文字必须原样保留。
    final blocked = sendBlockReason();
    if (blocked != null) {
      notice = blocked;
      notifyListeners();
      return;
    }
    if (sending) {
      _enqueue(message);
      return;
    }
    await _sendNow(message, conversationId: conversation?.id);
    // 这一轮结束后，把排队里的下一条接上（若这是队列泵出来的调用，循环在 `_pumpQueue` 里）。
    await _pumpQueue();
  }

  /// 把一条提问放进队列：**附件跟着快照一起排队**，输入区当场清空。
  void _enqueue(OutgoingMessage message) {
    queuedMessages.add(
      AiQueuedMessage(
        id: 'q${++_queuedSeq}',
        message: message,
        attachments: List<AiAttachment>.of(attachments),
        conversationId: conversation?.id,
      ),
    );
    attachments.clear();
    preflight = null;
    notice = '已加入排队（第 ${queuedMessages.length} 条），当前回答结束后按顺序发送。';
    notifyListeners();
  }

  /// 按顺序把队列里的提问发出去（自动接续 / 立即推送都走这里）。
  ///
  /// 判据是"**那条会话**不在发送中"：Run 现在按会话各跑各的，一条会话里排队的
  /// 提问只等它自己的那一轮结束 —— 别的会话还在跑不该继续压着它。
  ///
  /// 队列按提交顺序扫：跳过"那条会话还在跑"的，发出第一条能发的。
  Future<void> _pumpQueue() async {
    if (_pumping) return;
    _pumping = true;
    try {
      var sentAny = true;
      while (sentAny) {
        sentAny = false;
        for (var i = 0; i < queuedMessages.length; i++) {
          final next = queuedMessages[i];
          if (isConversationBusy(next.conversationId)) continue;
          queuedMessages.removeAt(i);
          await _sendQueued(next);
          sentAny = true;
          break;
        }
      }
    } finally {
      _pumping = false;
    }
  }

  /// 发一条排队的提问：把提交时那份附件放回输入区，走与普通发送同一条路。
  Future<void> _sendQueued(AiQueuedMessage item) async {
    // 这条提问属于哪条会话，回答就落在哪条：用户排队后切走了也不许发错地方。
    final target = item.conversationId;
    if (target != null) {
      if (conversation?.id != target) {
        await openConversation(target);
        if (conversation?.id != target) {
          // 会话打不开（被删 / 库里没有）：如实说并跳过，别把问题发到别的会话里。
          notice = '排队的问题发不出去，已跳过：${item.shortPreview()}（打开原来的会话失败）';
          notifyListeners();
          return;
        }
      } else if (isConversationBusy(target)) {
        // 兜底：调用方（`_pumpQueue`）已经按会话跳过了，走到这里说明状态在扫完之后
        // 又变了（同一条会话刚开了新一轮）。放回队首，等它那一轮结束再接。
        queuedMessages.insert(0, item);
        return;
      }
    }
    attachments
      ..clear()
      ..addAll(item.attachments);
    // 准入结论必须按这一条自己的附件重算（排队期间文件可能被删、模型可能被停用）。
    preflight = null;
    try {
      await refreshPreflight();
    } catch (_) {
      // 准入拉不到不在这里拦：`sendBlockReason` 会用默认值放行，后端还会再验一次。
    }
    final blocked = sendBlockReason();
    if (blocked != null) {
      // 排队的这条**发不出去**：如实说并跳过，不能悄悄消失。
      attachments.clear();
      notice = '排队的问题发不出去，已跳过：${item.shortPreview()}（$blocked）';
      notifyListeners();
      return;
    }
    notice = '正在回答排队的问题：${item.shortPreview()}';
    // 落进**它自己那条会话**：上面那次 `openConversation` 里还夹着 await，
    // 这期间用户可能已经切走，不能拿"此刻屏幕上那条"当代替。
    await _sendNow(item.message, conversationId: target ?? conversation?.id);
  }

  /// 立刻推送排队里的一条：挪到队首；**那条会话**正在回答时让这一轮在这步结束后收尾。
  ///
  /// "这一步"由后端执行器的软取消实现（`?mode=after_action`）：模型这一轮说完就收尾；
  /// 模型刚决定要调工具、还没开始执行时拦在工具之前，已经开始的工具则等它跑完。
  /// 已经生成的正文不会被截断。手机本机 harness 还不认这个语义，那边会立即取消。
  ///
  /// ⚠ 只等**它自己那条会话**（`item.conversationId`）的那一轮：别的会话还在跑时
  /// 本就不挡它，没必要为此停掉一条无关的回复。
  Future<void> pushQueuedNow(String id) async {
    final index = queuedMessages.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final item = queuedMessages.removeAt(index);
    queuedMessages.insert(0, item);
    if (isConversationBusy(item.conversationId)) {
      await _stopConversation(item.conversationId, atActionEnd: true);
      notice = '当前这一步结束就回答：${item.shortPreview()}';
      notifyListeners();
      return;
    }
    notice = '正在回答：${item.shortPreview()}';
    notifyListeners();
    unawaited(_pumpQueue());
  }

  /// 从队列里删掉一条（还没发出去的）。
  void removeQueued(String id) {
    final before = queuedMessages.length;
    queuedMessages.removeWhere((item) => item.id == id);
    if (queuedMessages.length != before) notifyListeners();
  }

  /// 改一条排队中的提问：正文换掉，附件与它所属的会话不变。
  void editQueuedMessage(String id, OutgoingMessage message) {
    final index = queuedMessages.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final old = queuedMessages[index];
    queuedMessages[index] = AiQueuedMessage(
      id: old.id,
      message: message,
      attachments: old.attachments,
      conversationId: old.conversationId,
    );
    notifyListeners();
  }

  /// 清空队列（用户主动放弃所有排队的问题）。
  void clearQueue() {
    if (queuedMessages.isEmpty) return;
    queuedMessages.clear();
    notice = '已清空排队的提问。';
    notifyListeners();
  }

  /// 真正的发送动作（准入已通过、队列已让路）。
  ///
  /// [conversationId] 是这条提问**要落进哪条会话**。必须由调用方定死，不许在这里
  /// 现读 `conversation`：排队接续（[_sendQueued]）会先切到目标会话，而它前面那次
  /// `openConversation` 里还夹着 await —— 这期间用户再切走一次，就会把 A 排着的
  /// 问题发进用户正在看的 B 里（并发之后这条路径天天走）。
  Future<void> _sendNow(
    OutgoingMessage message, {
    required String? conversationId,
  }) async {
    final text = message.text;
    final body = text.trim();
    final visible = message.displayText.trim();
    final provider = selectedProvider!;
    final model = selectedModel!;
    // 手机：附件若还是"本机独有"的 id（选图时桌面不在线），发之前补传一次 ——
    // 否则这条消息推上去，桌面那条气泡里只有一个认不出的回形针（2026-11-15 真机）。
    final attachmentsOnDesktop = await _promoteLocalAttachments();
    // 上传失败的附件没有 id：上面已经挡过了，这里拿到的都是能发的
    final ids = attachments.map((a) => a.id).whereType<String>().toList();
    // 手机本地 Run 的模型只认本机文件；远端（桌面）按 id 查库，不需要这些路径。
    final localAttachments = _source.isLocal
        ? [
            for (final a in attachments)
              if (a.id != null && a.localPath != null)
                <String, Object?>{
                  'id': a.id,
                  'path': a.localPath,
                  'name': a.name,
                  'mimeType': a.mimeType,
                  'sizeBytes': a.sizeBytes,
                  if (a.modality != null) 'modality': a.modality,
                },
          ]
        : const <Map<String, Object?>>[];

    error = null;
    // 附件没换成桌面 id = 桌面拿不到那几个文件：必须说出来，不能只在日志里留一行
    // （2026-11-16 真机：一边说"发出去了"，一边电脑端只有一个回形针）。
    notice = attachmentsOnDesktop
        ? null
        : '有附件没能传到电脑上：这条消息里的图只发给了本机的模型，电脑端看不到这几个文件。';

    // 这一次落库的是**哪条**会话：就是调用方指定的那一条（见参数注释），
    // 只有"还没建出会话"时才现建一条。
    var convId = conversationId ?? '';
    try {
      if (convId.isEmpty) {
        final titleSource = visible.isNotEmpty ? visible : body;
        final conv = await _source.createConversation(
          title: titleSource.length > 20
              ? titleSource.substring(0, 20)
              : titleSource,
          providerId: provider.id,
          modelId: model.id,
        );
        conversations = [conv, ...conversations];
        // 新会话是**刚刚为眼前这条提问建的**：切到它一定是对的（哪怕期间用户点过别处，
        // 那一下也只是"打开了别的会话"，新的这条本来就该出现在屏幕上）。
        // 它建出来就带着眼前这条提问，所以**不是**"新对话"—— 不置顶，让后端排序说了算。
        conversation = conv;
        convId = conv.id;
      }
      // 到这里这条会话就算"在跑"了：再发下一条要排队（[isConversationBusy]）。
      // 登记放在 `startRun` 之前，是为了让"等了半天还没回来"的那一格立刻显示在生成，
      // 也让同一会话的第二次提交当场进队列而不是开出第二个 Run。
      _activeRuns[convId] = '';
      _stopWatchingArtifacts();
      // 新一轮开始：上一次的「停止」不能影响这一轮的通知判断
      _stopRequested.remove(convId);
      // **顺序是这条 bug 的关键**：这条会话的草稿（文字 + 附件）必须在任何
      // `notifyListeners()` **之前**清掉。页面收到通知会去"取回草稿"，
      // 此时草稿若仍存在，会把刚发送的内容重新写回输入框
      // （表现为"特定情况下一条消息会复制后再次发送"）。
      // 以前这一步在 `startRun` 之后才做（几十毫秒以后），中间那次通知正好落在这个空档。
      //
      // ⚠ 所以这里**先清草稿、再通知**：并发之后"这一格开始跑了"要立刻显示出来，
      // 但那次通知必须落在清完之后（顺序反过来就是把上面那条 bug 原样请回来）。
      await _clearDraft(convId);
      notifyListeners();
      // 模型没声明推理能力时不带这个字段（后端也会再挡一次，AIH-056）
      final effort =
          (model.supportsReasoningEffort && reasoningEffort.sendsParameter)
          ? reasoningEffort.wire
          : null;
      final start = await _source.startRun(
        RunStartRequest(
          conversationId: convId,
          text: text,
          displayText: message.displayText,
          mentions: message.mentions,
          providerId: provider.id,
          modelId: model.id,
          reasoningEffort: effort,
          // 手机本地 harness 要用这三样自己发上游请求（桌面那侧由后端查库，传了也不用）
          api: provider.api,
          baseUrl: provider.baseURL,
          // 桌面后端地址与 provider 端点**不是一回事**：长期记忆写在桌面上。
          desktopBaseUrl: _api.baseUrl,
          token: pairingToken,
          credentialRef: provider.credentialRef,
          headers: provider.headers,
          query: provider.query,
          attachmentIds: ids,
          localAttachments: localAttachments,
          skillBundles: bundleChoicesForRun(),
        ),
      );
      _activeRuns[convId] = start.runId;
      // 事件源必须把**库里那条**助手消息的 id 给回来：界面靠它认自己插的流式气泡。
      // 拿不到就当场失败 —— 悄悄兜一个本地 id 会让"事件一条不少、界面一个字都不长"，
      // 而那正是最难查的一类故障（M3.2 ① 修的就是它）。
      final assistantId = start.assistantMessageId;
      if (assistantId == null || assistantId.isEmpty) {
        throw StateError(
          '事件源没有回传助手消息 id（${_source.isLocal ? "本地 harness" : "远端后端"}）',
        );
      }
      // 同理，"这一轮还在跑"要靠它认出来 —— 没有这一项，`streamingMessage` 就找不到
      // 正在写的那条气泡，转圈动画不会出现。切回来那份正文也靠它（见 `_overlayInflight`）。
      _liveText[assistantId] = '';
      _settledStatuses.remove(assistantId);
      // 它属于**哪条会话**：必须在插气泡之前就记上，否则这一轮在 `messages`
      // 里是一条"没有归属"的流式气泡，重试 / 提问都会被当成不属于任何会话。
      _activeRunOwners[assistantId] = convId;
      // 屏幕上这两条气泡各属于哪条会话同样记下：并发之后"标着别人的 id 的实时工具卡"
      // 与"这一页的气泡"是两件事，提问卡、实时段都要按会话分开。
      _messageOwners[assistantId] = convId;
      final askMessageId = start.userMessageId;
      if (askMessageId != null && askMessageId.isNotEmpty) {
        _runUserMessageIds[assistantId] = askMessageId;
        _runAskTexts[assistantId] = visible.isNotEmpty
            ? message.displayText
            : text;
        _messageOwners[askMessageId] = convId;
      }
      // 记下"助手消息 → Run"的关联：失败后的「重试」要把它作为 retryOfRunId 带回去（AIH-024）。
      // 在请求返回时就记，而不是等 `run.started` 事件 —— 后者在流中断时根本收不到。
      _runIds[assistantId] = start.runId;
      // 这条就是"正在流式"的那条：切走会话再切回来，靠它认出内存里那份正文（_liveText）
      _activeAssistantId = assistantId;

      // 乐观插入：请求消息 + 空的助手流式消息，收到 delta 后就地增长。
      // 请求消息也附带 attachment 块：气泡中立即显示缩略图，无需重新拉取历史。
      //
      // 只有"还停在这条会话上"才就地追加：`startRun` 是异步的，期间用户切到了别的
      // 会话时整页归那条会话所有（切回来时由 [_reloadMessages] + [_overlayInflight]
      // 把这一轮如实补上），这里不去改别人的页面。
      if (conversation?.id == convId) {
        messages = [
          ...messages,
          AiMessage(
            id: start.userMessageId ?? 'local-user',
            conversationId: convId,
            seq: messages.length + 1,
            role: 'user',
            status: 'complete',
            text: text,
            parts: [
              // 卡片 / 技能引用放在正文前面，与后端落库顺序一致：
              // 界面按 parts 顺序画，模型按同一顺序读。
              for (final mention in message.mentions)
                AiMessagePart(
                  type: 'mention',
                  payload: {
                    'kind': mention.kind,
                    'name': mention.name,
                    if (mention.modelText != null)
                      'modelText': mention.modelText,
                    if (mention.snapshot != null) 'snapshot': mention.snapshot,
                  },
                ),
              if (visible.isNotEmpty)
                AiMessagePart(type: 'text', text: message.displayText),
              for (final a in attachments)
                AiMessagePart(
                  type: 'attachment',
                  text: a.name,
                  attachmentId: a.id,
                ),
            ],
          ),
          AiMessage(
            id: assistantId,
            conversationId: convId,
            seq: messages.length + 2,
            role: 'assistant',
            status: 'streaming',
            text: '',
            modelId: model.id,
            reasoningEffort: effort,
          ),
        ];
        attachments.clear();
        preflight = null;
        // 乐观插入的两条也要计入"当前会话消息数"
        _syncConversationStats();
      }
      // 草稿在上面（第一次 notify 之前）就已经清掉了 —— 这里补一次没有意义，
      // 但也绝不能省掉上面那次：顺序错了就会把刚发出去的话灌回输入框。
      notifyListeners();

      await _consumeRun(start.runId, assistantId, convId);
    } on AiApiException catch (e) {
      _activeRuns.remove(convId);
      error = '启动失败，${e.message}';
      notifyListeners();
      _notifyReplyFailure(convId.isEmpty ? null : convId, error!);
    } catch (e) {
      _activeRuns.remove(convId);
      error = '发送失败，$e';
      notifyListeners();
      _notifyReplyFailure(convId.isEmpty ? null : convId, error!);
    }
  }

  Future<void> _consumeRun(
    String runId,
    String assistantMessageId,
    String conversationId,
  ) async {
    var streamed = '';
    // 这一轮的终态：成功 / 失败 / 用户停止。收尾时据此决定要不要发通知。
    var completed = false;
    var cancelled = false;
    var failure = '';
    // 这一条助手消息的实时思考 / 工具调用（气泡边流边渲染）
    _liveReasoning.remove(assistantMessageId);
    _liveSegments.remove(assistantMessageId);
    _liveToolCalls.remove(assistantMessageId);
    _liveText.remove(assistantMessageId);
    _liveUsage.remove(assistantMessageId);
    _liveRunStats.remove(assistantMessageId);
    _statsFromEvent.remove(assistantMessageId);
    // 一开始就登记一条空串：此时用户马上切走再切回来，`_overlayInflight` 靠它
    // 在库里那份还没这条记录时补出"正在生成的占位"，否则整条回复要等到
    // 第一个字到达才重新出现。
    _liveText[assistantMessageId] = '';
    // 若这个 id 是重试**就地复用**的旧气泡：上一条的终态记录必须作废
    _settledStatuses.remove(assistantMessageId);
    try {
      await for (final event in _source.events(runId)) {
        switch (event.type) {
          case 'text.delta':
            streamed += event.text ?? '';
            // 已到达的正文单独记一份：切走会话再切回来时，`messages` 会被库里那份
            // （整轮跑完才落库）替换，这里就是唯一能救回正文的来源（_overlayInflight）
            _liveText[assistantMessageId] = streamed;
            _appendLiveSegment(assistantMessageId, 'text', event.text ?? '');
            _replaceMessage(
              assistantMessageId,
              text: streamed,
              status: 'streaming',
            );
            // 逐字回包只攒着，交给下一帧统一刷新（见 _notifyStreaming）
            _notifyStreaming();
          // 思考增量（M4）：按消息累加，气泡里折叠展示
          case 'reasoning.delta':
            final delta = event.text ?? '';
            if (delta.isEmpty) break;
            _liveReasoning.update(
              assistantMessageId,
              (v) => v + delta,
              ifAbsent: () => delta,
            );
            _appendLiveSegment(assistantMessageId, 'reasoning', delta);
            _notifyStreaming();
          // 关键步骤（环节）开始：`[步骤]正在查资料[/步骤]` 被后端摘掉后
          // 发出来的是**环节名**。界面拿它在**这个环节的第一张工具卡之前**画出环节头 ——
          // 与工具卡同一个道理：位置必须**当场**记进实时段，否则流式期间分组只能事后补，
          // 又变成"工具卡先出现、分组后到"（同类错位）。
          case 'step.started':
            final phase = event.data['phase']?.toString() ?? '';
            if (phase.isEmpty) break;
            _appendLiveStep(assistantMessageId, phase);
            _notifyNow();
          // 工具调用请求：approval=pending 的需在气泡上等待「批准 / 拒绝」
          case 'tool.requested':
            final approval = event.approval ?? 'not_required';
            final added = _upsertToolCall(
              assistantMessageId,
              event.callId ?? '',
              (prev) =>
                  (prev ??
                          AiToolCallState(
                            callId: event.callId ?? '',
                            name: event.toolName ?? '',
                          ))
                      .copyWith(
                        name: event.toolName ?? prev?.name,
                        arguments: event.arguments ?? prev?.arguments,
                        reason: event.reason ?? prev?.reason,
                        approval: approval,
                        status: approval == 'pending'
                            ? AiToolCallStatus.pendingApproval
                            : AiToolCallStatus.running,
                      ),
            );
            // 第一次见到这个调用号：把工具卡的**位置**也记进实时段，
            // 流式期间才能呈现"思考 → 工具 → 正文"的真实交错
            if (added) {
              _appendLiveToolCall(assistantMessageId, event.callId ?? '');
            }
            _notifyNow();
          case 'tool.started':
            _upsertToolCall(
              assistantMessageId,
              event.callId ?? '',
              (prev) =>
                  (prev ??
                          AiToolCallState(
                            callId: event.callId ?? '',
                            name: event.toolName ?? '',
                          ))
                      .copyWith(
                        name: event.toolName ?? prev?.name,
                        status: AiToolCallStatus.running,
                      ),
            );
            _notifyNow();
          // 提问：AI 当场提问，**本次回答不会结束**。
          // 与"等待批准"分开处理：这里要画的是一张带选项 / 输入框的卡片。
          case 'user.question':
            final q = _questionFrom(event.data);
            if (q == null) {
              debugPrint('user.question 事件没有带 question 字段：${event.data}');
              break;
            }
            // ⚠️ 提问事件**不带 `callId`**（真事件里只有 `questionId`，两者不是一回事：
            // 前者是模型的调用号 `call_00_…`，后者是后端生成的 UUID）。所以这里必须
            // 把问题**贴到那条已经存在的 `ask_user_question` 调用上**，不能按 `questionId`
            // 另开一条 —— 同类问题由此产生：
            // 提问卡被挂在另一个键上，于是 `pendingQuestion` 在 `callId` 那条上找不到问题，
            // 输入区永远不接管（而 `tool.completed` / `tool.failed` 也按 `callId` 更新，
            // 结果就是"工具卡一直在运行中、提问卡根本不出现"）。
            final askCallId =
                _liveQuestionCallId(assistantMessageId) ??
                event.callId ??
                q.questionId;
            _upsertToolCall(
              assistantMessageId,
              askCallId,
              (prev) =>
                  (prev ??
                          AiToolCallState(
                            callId: askCallId,
                            name: 'ask_user_question',
                          ))
                      .copyWith(
                        // 保留 `tool.requested` 给的名字：结尾提问叫 `ask_follow_up`，
                        // 写成 `ask_user_question` 会让卡片画成阻塞式那张（输入区还会被接管）。
                        name: prev?.name ?? 'ask_user_question',
                        status: AiToolCallStatus.pendingApproval,
                        // 把调用号一起记进问题里：答题 / 切状态都要按它定位
                        // 多问（2026-09-22）：一题一条事件、都挂同一个 `callId`，
                        // 必须**并进同一张卡**；只留最后一条会把前面的题顶掉。
                        questions: AiToolCallState.mergeQuestions(
                          prev?.questions ?? const [],
                          q.copyWith(callId: askCallId),
                        ),
                        // `question` 仍是**第一条**（历史回放与旧用例照旧读它）
                        question:
                            prev?.question ?? q.copyWith(callId: askCallId),
                        // 卡片要画在正确的位置：与工具卡一样，第一次见到就记进实时段
                        arguments: (prev?.arguments ?? '').isEmpty
                            ? '{"question":"${q.question}"}'
                            : prev?.arguments,
                      ),
            );
            _notifyNow();
          case 'user.question.answered':
            final qid = event.data['questionId']?.toString() ?? '';
            if (qid.isEmpty) break;
            final ans = event.data['answer']?.toString() ?? '';
            final idx = (event.data['optionIndex'] as num?)?.toInt();
            // 提问卡按 **callId**（拿不到才退回 questionId）更新：答完 → 卡片切成"已回答"。
            // 多问时只标**这一题**：整张卡要等最后一题答完才收（否则输入区会提前让位）。
            //
            // 先反查这道题挂在哪条调用上：本地刚把最后一题标成已回答时状态已变 ok，
            // `_liveAskCallId` 找不到"还在等"的调用了 —— 以前这时回退到 questionId，
            // 那条 SSE 就改不到卡（最后一题留下本地那份临时答案）。
            _patchToolCall(
              _callIdForQuestion(qid) ??
                  _liveAskCallId(assistantMessageId) ??
                  qid,
              (call) =>
                  _applyLocalAnswer(call, qid, answer: ans, optionIndex: idx),
            );
            _rememberQuestionAnswer(qid, answer: ans, optionIndex: idx);
            _notifyNow();
          case 'tool.completed':
            _upsertToolCall(
              assistantMessageId,
              event.callId ?? '',
              (prev) =>
                  (prev ??
                          AiToolCallState(
                            callId: event.callId ?? '',
                            name: event.toolName ?? '',
                          ))
                      .copyWith(
                        name: event.toolName ?? prev?.name,
                        status: AiToolCallStatus.ok,
                        preview: event.preview ?? prev?.preview,
                        elapsedMs: event.elapsedMs ?? prev?.elapsedMs,
                        // 结构化结果中的产物 id：回复末尾的「画廊入口卡」使用它
                        mediaIds: AiToolCallState.mediaIdsOf(
                          event.data['result'],
                        ),
                        // 模型声明为成人内容的产物 id：产物卡只糊这几张。
                        // 缺了这一句时 `producedNsfwMediaIds` 永远为空 ——
                        // 模糊开关开着也一张都不糊（AI 说过 nsfw=true 也不生效）。
                        nsfwMediaIds: AiToolCallState.nsfwMediaIdsOf(
                          event.data['result'],
                        ),
                        // 入库的提示词 id：该卡还需能打开"生成这些图的工作流"
                        promptId: AiToolCallState.promptIdOf(
                          event.data['result'],
                        ),
                        // 结尾提问的"提交后我会……"：卡片上显示为提示，提交时附在消息末尾
                        submitText: event.data['result'] is Map
                            ? (event.data['result'] as Map)['submitText']
                                  ?.toString()
                            : prev?.submitText,
                        // `load_skill` 的快照：卡片当场画成"这次加载的是哪一份 skill"
                        skillSnapshot:
                            AiSkillSnapshot.of(event.data['result']) ??
                            prev?.skillSnapshot,
                      ),
            );
            // 提交任务后：立即刷新进度，右侧栏马上显示"排队中 / 正在生成"
            unawaited(refreshComfyJobs());
            // AI 用 `remember` 写了长期记忆：右侧栏的条数 / 预览必须当场跟上
            // （长期记忆写入后侧边栏不刷新，需切换页面才更新）。
            // 后端改的是 memory.md，这边只有重新拉一次才知道新条数。
            if (event.toolName == 'remember') {
              unawaited(loadMemory(silent: true));
            }
            // AI 用 `session_state` 改了当前任务 / 计划：右侧栏当场跟上
            //（写的是会话文件，界面只有重拉一次才知道新计划）。
            if (event.toolName == 'session_state') {
              unawaited(loadSessionState(silent: true));
            }
            _notifyNow();
          case 'tool.failed':
            final denied = (event.approval ?? '') == 'denied';
            _upsertToolCall(
              assistantMessageId,
              event.callId ?? '',
              (prev) =>
                  (prev ??
                          AiToolCallState(
                            callId: event.callId ?? '',
                            name: event.toolName ?? '',
                          ))
                      .copyWith(
                        name: event.toolName ?? prev?.name,
                        // 被拒绝不是"出错"：状态要分开显示
                        status: denied
                            ? AiToolCallStatus.denied
                            : AiToolCallStatus.failed,
                        error: event.message ?? event.code,
                        approval: event.approval ?? prev?.approval,
                        elapsedMs: event.elapsedMs ?? prev?.elapsedMs,
                      ),
            );
            _notifyNow();
          // 每个模型节点完成都会发一次（累计值）—— 立即刷新底栏，不等整轮 message.completed。
          // 载荷就是 AiTokenUsage 的四个字段（平铺，契约 §2）。
          case 'usage.updated':
            final usage = AiTokenUsage.fromJson(
              Map<String, dynamic>.from(event.data),
            );
            _liveUsage[assistantMessageId] = usage;
            final previous = _liveRunStats[assistantMessageId];
            final nextStats = _statsFromEvent.contains(assistantMessageId)
                ? (previous ?? AiRunStats.empty)
                : AiRunStats(
                    steps: (previous?.steps ?? 0) + 1,
                    llmMs: previous?.llmMs ?? 0,
                    toolMs: previous?.toolMs ?? 0,
                    ttftMs: previous?.ttftMs ?? 0,
                    ttftSteps: previous?.ttftSteps ?? 0,
                    decodeMs: previous?.decodeMs ?? 0,
                    decodeTokens: previous?.decodeTokens ?? 0,
                    elapsedMs: previous?.elapsedMs ?? 0,
                    contextTokens: previous?.contextTokens,
                    contextWindow: previous?.contextWindow,
                  );
            _liveRunStats[assistantMessageId] = nextStats;
            _replaceMessage(
              assistantMessageId,
              usage: usage,
              runStats: nextStats,
            );
            if (_ownerOfMessage(assistantMessageId) == conversation?.id) {
              _notifyNow();
            }
          // 节点累计统计（步数 / 耗时 / 上下文占用）；工具完成也会刷新一次耗时。
          case 'stats.updated':
            final stats = AiRunStats.fromJson(
              Map<String, dynamic>.from(event.data),
            );
            _statsFromEvent.add(assistantMessageId);
            _liveRunStats[assistantMessageId] = stats;
            _replaceMessage(
              assistantMessageId,
              usage: _liveUsage[assistantMessageId],
              runStats: stats,
            );
            if (_ownerOfMessage(assistantMessageId) == conversation?.id) {
              _notifyNow();
            }
          case 'message.completed':
            completed = true;
            streamed = event.text ?? streamed;
            _settledStatuses[assistantMessageId] = 'complete';
            // parts 是**权威的有序块**（正文 / 思考 / 工具调用 / 工具结果交错）；
            // 老后端不给 parts 时退回实时累积，二者取其一，不混用。
            final parts = event.parts;
            final reasoning = event.reasoning;
            if (parts == null && (reasoning ?? '').isNotEmpty) {
              _liveReasoning[assistantMessageId] = reasoning!;
            }
            _replaceMessage(
              assistantMessageId,
              text: streamed,
              status: 'complete',
              parts: parts,
              // token 统计（AIH-057）：后端已在事件里给了归一化 usage
              usage: event.data['usage'] is Map
                  ? AiTokenUsage.fromJson(
                      Map<String, dynamic>.from(event.data['usage'] as Map),
                    )
                  : null,
              runStats: _liveRunStats[assistantMessageId],
              reasoningEffort: event.data['reasoningEffort']?.toString(),
            );
            _notifyNow();
          case 'run.failed':
            _settledStatuses[assistantMessageId] = 'failed';
            _replaceMessage(
              assistantMessageId,
              text: streamed,
              status: 'failed',
            );
            failure = event.message ?? '运行失败';
            // 原因挂在**这条气泡**上（与「重试」同一行），不再往输入框上方那条
            // 关不掉的横幅里塞一份 —— 那是两处显示同一件事，而且那处关不掉。
            _replyFailures[assistantMessageId] = AiReplyFailure(
              code: event.code,
              message: failure,
            );
          case 'run.cancelled':
            cancelled = true;
            _settledStatuses[assistantMessageId] = 'cancelled';
            _replaceMessage(
              assistantMessageId,
              text: streamed,
              status: 'cancelled',
            );
            notice = '已停止本次生成。';
          // 会话标题由后端自动生成：立即刷新标题与对话列表，
          // 不等待本次 Run 结束 —— AppBar 上立即可见会话名称。
          case 'conversation.updated':
            final newTitle = event.data['title']?.toString();
            // 兜底用**这一次的**会话，不是"此刻屏幕上的那条"：并发时那可能是别人。
            final convId =
                event.data['conversationId']?.toString() ?? conversationId;
            if (newTitle != null && newTitle.isNotEmpty) {
              _applyConversationTitle(convId, newTitle);
              _notifyNow();
            }
          // 这些事件不需要额外动作：
          //  - run.started 带 tools 清单（留给后续"本次可用工具"展示）
          //  - message.started / run.completed 只标示阶段
          case 'run.started':
          case 'message.started':
          case 'run.completed':
            break;
          default:
            // 未知事件（后端加了新的）不能悄悄丢：至少留一条可查的日志
            debugPrint('AI 事件流收到未处理事件：${event.type}');
        }
      }
    } catch (e) {
      // 事件流断了也是"这条回复失败"：原因同样挂在气泡上（同 run.failed 一处）
      if (failure.isEmpty) failure = '事件流中断，$e';
      _replyFailures[assistantMessageId] = AiReplyFailure(message: failure);
    } finally {
      // ⚠ **先把这条会话从"在跑"里摘掉，再 await 任何东西**。
      //
      // 后面几步（对齐库、同步推拉）可能拖好几秒；若等到它们做完才摘，期间：
      //   · 用户在这条会话里发下一条 → 被当成"正忙"排进队列；
      //   · 而队列泵只认"某条会话空出来"才接续，这一刻的 `_pumpQueue` 已经错过 ——
      //     那条提问会一直干等到下次发消息。
      // 摘掉之后"这一轮真的结束了"立刻生效，库里那几条按 id 对，不依赖它是否还在跑。
      _activeRuns.remove(conversationId);
      // 与服务端对齐一次（seq、状态、usage 都以库为准）
      await _reloadMessages(conversationId);
      // 会话状态可能刚被这一轮的 `session_state` 改过；只在"还停在这条会话"时刷新，
      // 否则会把 A 的状态画到 B 的右侧栏上。
      if (conversation?.id == conversationId) {
        unawaited(loadSessionState(silent: true));
      }
      // 会话列表是全工作台的：别的会话还在流式时也会走到这里，
      // 合并时不能把它们在本机乐观长出来的条数 / 时间戳冲回后端的旧值。
      _mergeConversationList(await _safeListConversations());
      // 通知要在"对齐会话列表之后、推拉同步之前"发：标题可能刚被后端自动生成，
      // 而手机离线时的上行 / 下行可能拖好几秒，不能把提醒拖到那时候。
      final wasStopped = cancelled || _stopRequested.remove(conversationId);
      // 这一轮是"答成了"还是"没答成"，按**事件流**判定。
      //
      // ⚠ `completed` 只看事件到达，不看屏幕上那条气泡的状态：并发时这一轮可能
      // 正在给用户看**别的会话**，本页的 `messages` 里没有它，`_replaceMessage`
      // 找不到就什么也不改（那是正确的）。结论命中"没答完"的分支也要如实上报，
      // 不能因为"气泡不在屏幕上"就当成成功 —— 那等于静默吞掉一次失败。
      final unfinished = !completed || failure.isNotEmpty;
      if (!wasStopped) {
        if (!unfinished) {
          _notifyReplySuccess(conversationId, streamed);
        } else {
          _notifyReplyFailure(
            conversationId,
            failure.isEmpty ? '这一轮没有收到完成信号，结果可能不完整。' : failure,
          );
        }
      }
      if (unfinished) {
        // 这一轮没答完：内存里那份"正在长"的正文**也要一起清掉**。
        // 留着它会被 `_overlayInflight` 当成"仍在生成"，在气泡上一直转圈；
        // 而库里已经如实记下了失败与已输出的部分，切回来以库为准。
        // 只清这一条 —— 另外几条会话还在长的那些各有各的 id，不受影响。
        _liveText.remove(assistantMessageId);
      }
      // 这一刻库里已经是权威（正文 / parts 都落库了）：内存里那份"正在长"的正文功成身退。
      // ⚠ 必须在 _reloadMessages **之后**清 —— 对齐时还要靠它兜"库里没落全"的底。
      _liveText.remove(assistantMessageId);
      // 当前页面的重读已完成，统计已经合并进 `messages`；后台结束的那条保留到
      // 下次打开它（[_overlayInflight]）或 [_pruneLiveState] 清孤儿时再收走。
      if (conversation?.id == conversationId) {
        _liveUsage.remove(assistantMessageId);
        _liveRunStats.remove(assistantMessageId);
        _statsFromEvent.remove(assistantMessageId);
      }
      _activeRunOwners.remove(assistantMessageId);
      _runUserMessageIds.remove(assistantMessageId);
      _runAskTexts.remove(assistantMessageId);
      _messageOwners.remove(assistantMessageId);
      // 只在它还是"当前这条流式消息"时才清：并发下另一条会话可能已经把它顶掉了。
      if (_activeAssistantId == assistantMessageId) {
        // 顶上一条**还在跑**的会话的流式消息（取最后到达的那一条）
        _activeAssistantId = _liveText.keys.isEmpty
            ? null
            : _liveText.keys.last;
      }
      // 一轮结束即"内容定稿"时刻：同时把本机会话/消息推给桌面（M4）。
      // 桌面不在线时它只记一句"还有几条没上去"，不拦任何东西。
      await syncOutbox();
      // 同时把桌面那份的变化拉下来（同一个理由：这是"内容定稿"的时刻，
      // 接下来可能查看 / 继续该对话，两边的镜像需要对齐）。
      await pullChanges();
      // 这条会话空出来了：它排着队的提问现在可以接（别的会话在跑不影响它）。
      unawaited(_pumpQueue());
      _notifyNow();
    }
  }

  /// 这一轮答完了：通知摘要取**回复的第一句**（去掉 Markdown 记号、折叠空白）。
  ///
  /// 为什么不直接把整段正文塞进去：系统通知的可视区域只有一两行，整段正文会被
  /// 截成一句没头没尾的话；取开头一句足够判断"这是不是我要等的那条"，
  /// 想知道全文点开 App 就行。
  void _notifyReplySuccess(String conversationId, String reply) {
    final notify = notifyReply;
    if (notify == null) return;
    final preview = _plainReplyPreview(reply);
    notify(
      AiReplyNotice(
        conversationTitle: _conversationTitleOf(conversationId),
        body: preview.isEmpty ? '已答完，点开查看回复。' : '已答完：$preview',
        failed: false,
      ),
    );
  }

  /// 这一轮没答成功（启动失败 / 运行失败 / 流中断）。
  ///
  /// **用户主动停止不走这里**：停止是用户的决定，不是"失败"，再弹一条只会像报错。
  void _notifyReplyFailure(String? conversationId, String reason) {
    final notify = notifyReply;
    if (notify == null) return;
    notify(
      AiReplyNotice(
        conversationTitle: conversationId == null
            ? 'AI 工作台'
            : _conversationTitleOf(conversationId),
        body: '没答成功：${_plainReplyPreview(reason, maxRunes: 80)}',
        failed: true,
      ),
    );
  }

  /// 会话标题：先看当前会话，再从会话列表里找；都找不到才回退到「AI 工作台」。
  ///
  /// 不能只读 `conversation`：用户可能在等回复时切到别的会话，通知的标题仍应是
  /// **触发这次回复的那条会话**。
  String _conversationTitleOf(String id) {
    final current = conversation;
    if (current != null && current.id == id) {
      final title = current.title.trim();
      if (title.isNotEmpty) return title;
    }
    for (final c in conversations) {
      if (c.id != id) continue;
      final title = c.title.trim();
      if (title.isNotEmpty) return title;
    }
    return 'AI 工作台';
  }

  /// 把一段 Markdown / 错误文本压成一行可读摘要（不改变原文语义）。
  ///
  /// 只去掉**纯排版记号**：代码围栏、图片、链接目标、标题 / 强调符号。
  /// 链接保留可见文字；代码块整体省略 —— 通知里放一段代码没有意义。
  static String _plainReplyPreview(String text, {int maxRunes = 60}) {
    var value = text;
    value = value.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
    value = value.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), ' ');
    value = value.replaceAllMapped(
      RegExp(r'\[([^\]]*)\]\([^)]*\)'),
      (m) => m.group(1) ?? '',
    );
    value = value.replaceAll(RegExp(r'[#>*_`~]+'), ' ');
    value = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (value.isEmpty) return '';
    final runes = value.runes.toList();
    if (runes.length <= maxRunes) return value;
    return '${String.fromCharCodes(runes.take(maxRunes))}…';
  }

  /// 停止：取消上游请求（AIH-022）。
  ///
  /// [atActionEnd] = true 时是**软取消**：模型这一轮说完就收尾，还没执行的工具调用
  /// 不再执行，已经说出去的话一个字都不丢。界面用它实现"立即推送排队的提问"。
  ///
  /// 只停**当前这条会话**那一轮：别的会话正在跑的那一轮与这里无关。
  Future<void> stop({bool atActionEnd = false}) =>
      _stopConversation(conversation?.id, atActionEnd: atActionEnd);

  /// 停掉某条会话正在跑的那一轮（[stop] 与「立即推送」共用）。
  Future<void> _stopConversation(
    String? conversationId, {
    required bool atActionEnd,
  }) async {
    if (conversationId == null) return;
    final runId = _activeRuns[conversationId];
    if (runId == null) return;
    // 取消不是失败：收尾时据此跳过失败通知（见 `_consumeRun`）。
    _stopRequested.add(conversationId);
    try {
      await _source.cancelRun(runId, afterAction: atActionEnd);
      // 登记那一刻 Run 还没建出来（`_activeRuns` 里是空串）：这期间点停止，
      // 请求到不了任何一条 Run —— 如实说，别让用户以为停了而那一轮还在跑。
      notice = runId.isEmpty
          ? '这一轮还在启动，停止请求可能来不及生效；它启动后再点一次停止。'
          : (atActionEnd ? '当前这一步结束后停止这一轮，然后回答排队的问题…' : '已请求停止…');
    } catch (e) {
      error = '停止失败，$e';
    }
    notifyListeners();
  }

  /// 重试（AIH-024）：**新建一个 Run**，用原来的问题、同一个 Provider/模型与思考强度，
  /// 通过 `retryOfRunId` 关联回去，便于事后看出这是哪次失败的重放。
  ///
  /// 不重放工具调用（后端会把已经跑完的那段半截回复 + 工具结果当历史喂回上游，模型自己接着做）。
  /// 失败/取消的助手消息**有内容就留着**、重试另起一条气泡；只有空壳才就地换掉
  /// （判据在后端 `AiMessageDto.isEmptyReply()`，本机靠返回的 `assistantMessageId` 是否变化来分辨）。
  Future<void> retry(String assistantMessageId) async {
    final conv = conversation;
    final p = selectedProvider;
    final m = selectedModel;
    if (conv == null || p == null || m == null) {
      error = '无法重试，请先选择 Provider 与模型';
      notifyListeners();
      return;
    }
    // 判据是**这条会话**在不在跑：别的会话还在跑时，照样可以重试当前这条。
    if (isConversationBusy(conv.id)) return;
    final index = messages.indexWhere((x) => x.id == assistantMessageId);
    if (index <= 0) {
      error = '无法重试，找不到这条回复对应的提问';
      notifyListeners();
      return;
    }
    // 助手消息之前最近的一条请求消息就是本次要重放的提问
    final ask = messages
        .sublist(0, index)
        .lastWhere((x) => x.isUser, orElse: () => messages[index]);
    if (!ask.isUser) {
      error = '无法重试，找不到这条回复对应的提问';
      notifyListeners();
      return;
    }

    _activeRuns[conv.id] = '';
    _stopWatchingArtifacts();
    error = null;
    notice = null;
    _stopRequested.remove(conv.id);
    notifyListeners();

    try {
      final effort =
          (m.supportsReasoningEffort && reasoningEffort.sendsParameter)
          ? reasoningEffort.wire
          : null;
      final start = await _source.startRun(
        RunStartRequest(
          conversationId: conv.id,
          text: ask.text,
          providerId: p.id,
          modelId: m.id,
          reasoningEffort: effort,
          api: p.api,
          baseUrl: p.baseURL,
          credentialRef: p.credentialRef,
          headers: p.headers,
          query: p.query,
          retryOfRunId: _runIdOf(assistantMessageId),
          skillBundles: bundleChoicesForRun(),
        ),
      );
      _activeRuns[conv.id] = start.runId;
      // 理由同 `send()`：拿不到就当场失败，不悄悄兜底
      final freshAssistantId = start.assistantMessageId;
      if (freshAssistantId == null || freshAssistantId.isEmpty) {
        throw StateError(
          '事件源没有回传助手消息 id（${_source.isLocal ? "本地 harness" : "远端后端"}）',
        );
      }
      // 这次 Run 与助手消息的关联就地记下（不依赖事件流，刷新消息也不会丢）
      _runIds[freshAssistantId] = start.runId;
      // 这条就是"正在流式"的那条（与 send() 同：切走会话再切回来要靠它找回正文）
      _activeAssistantId = freshAssistantId;
      _activeRunOwners[freshAssistantId] = conv.id;

      AiMessage streamingPlaceholder(int seq) => AiMessage(
        id: freshAssistantId,
        conversationId: conv.id,
        seq: seq,
        role: 'assistant',
        status: 'streaming',
        text: '',
        modelId: m.id,
        reasoningEffort: effort,
      );

      // 重试的这条会话也可能在 `startRun` 期间被切走：只有还停在它上面才能就地换气泡
      // （原因与 `_sendNow` 里那次判断相同 —— 否则会把这次的流式占位塞进别人的对话）。
      final onThisConversation = conversation?.id == conv.id;
      if (freshAssistantId == assistantMessageId) {
        // 后端**就地复用**了那条失败气泡（它是空的）→ 同样就地换成流式占位，不新增气泡
        _replyFailures.remove(assistantMessageId);
        if (onThisConversation) {
          messages = [
            for (final msg in messages)
              if (msg.id == assistantMessageId)
                streamingPlaceholder(msg.seq)
              else
                msg,
          ];
        }
      } else {
        // 后端**另起**了一条：原来那条失败回复里有内容（正文 / 思考 / 工具卡 / 产物入口卡），
        // 必须原样保留 —— 此前无条件就地替换，点一次「重试」会把 AI 已输出的内容
        // 全部清除（429 截断后"看不到已经完成的内容"）。
        // 新的流式占位追加在末尾（后端取的 seq 就是 max+1）。
        if (onThisConversation) {
          messages = [...messages, streamingPlaceholder(messages.length + 1)];
        }
      }
      _syncConversationStats();
      notifyListeners();
      await _consumeRun(start.runId, freshAssistantId, conv.id);
    } on AiApiException catch (e) {
      _activeRuns.remove(conv.id);
      error = '重试失败，${e.message}';
      notifyListeners();
      _notifyReplyFailure(conv.id, error!);
    } catch (e) {
      _activeRuns.remove(conv.id);
      error = '重试失败，$e';
      notifyListeners();
      _notifyReplyFailure(conv.id, error!);
    }
    // 重试这一轮结束后，排队里的下一条照常接上（与 sendMessage 同一条纪律）。
    await _pumpQueue();
  }

  /// 这次 Run 的 id（由 `run.started` 事件记下），重试时作为 `retryOfRunId` 带回去。
  final Map<String, String> _runIds = {};
  String? _runIdOf(String assistantMessageId) => _runIds[assistantMessageId];

  /// 本轮**刚拿到的**失败原因（助手消息 id → 原因）。
  ///
  /// 为什么不只靠消息里的 `failure`：`run.failed` 事件先发、Run 的终态后落库
  /// （见 `run_lifecycle::finish_run` 的注释），所以事件到达后紧跟着的那次
  /// `_reloadMessages` 可能还读不到 `ai_runs.error_message`。这份内存副本保证
  /// **失败的那一帧**气泡里就有原因；下一次从库里读到了同样的字段，两边说法一致。
  ///
  /// 界面从这里取，不再把它写进 `error`（那是输入框上方的横幅 —— 用户明确说
  /// 回复失败的原因要和「重试」一起放在气泡里，2026-11-18）。
  final Map<String, AiReplyFailure> _replyFailures = {};

  /// 一条助手消息**该显示**的失败原因：内存里刚收到的那份优先，其次用库里挂上来的。
  AiReplyFailure? replyFailureOf(AiMessage message) =>
      _replyFailures[message.id] ?? message.failure;

  /// **正在流式**的那条助手消息 id（`send()` / `retry()` 记下，整轮收尾时清掉）。
  String? _activeAssistantId;

  /// 正在流式的那条助手**已到达的正文**（按助手消息 id 记）。
  ///
  /// 为什么不直接读 `messages` 里那条：切走会话时 `messages` 会被库里那份替换，
  /// 而库里这条要等**整轮跑完**才有正文 —— 这张表是"切走再切回来"时唯一能救回
  /// 正文的来源（见 [_overlayInflight]）。
  final Map<String, String> _liveText = {};

  /// 正在跑的那条助手消息的实时 token 用量（`usage.updated`）。
  ///
  /// 存一份独立于 `messages` 的表：并发会话切走再切回来时，库里那条还没有
  /// 本轮 usage，[_overlayInflight] 要凭它把底栏统计恢复出来。
  final Map<String, AiTokenUsage> _liveUsage = {};

  /// 正在跑的那条助手消息的实时节点统计（`stats.updated`）。
  final Map<String, AiRunStats> _liveRunStats = {};

  /// 这次 Run 已经收到过后端权威的 `stats.updated`（区分老手机 harness 只有 usage 的情况）。
  final Set<String> _statsFromEvent = {};

  // --- 流式实时状态（工具卡 / 思考）---------------------------------------

  /// 助手消息 id → 实时工具调用（有序）。
  final Map<String, List<AiToolCallState>> _liveToolCalls = {};

  /// 本地刚答过、但后端那份 `parts` 里还是"未回答"的提问（key = questionId）。
  ///
  /// 为什么需要它：消息定稿之后，气泡里的工具调用**优先从 `parts` 还原**（权威），
  /// 而 [answerQuestion] 只改流式阶段的 [_liveToolCalls] —— 于是答完结尾提问卡
  /// 界面不会立刻变成"已回答"，要退出重进 / 切走再切回才看得到（用户 2026-11-13
  /// 反馈）。这里把本地答案叠在 parts 之上，读到后端的新状态后自动作废。
  final Map<String, ({String? answer, int? optionIndex})> _questionAnswers = {};

  /// 助手消息 id → 实时思考正文。
  final Map<String, String> _liveReasoning = {};

  /// 助手消息 id → **按流顺序**排好的段（思考 / 正文 / 工具卡的位置）。
  ///
  /// 思考过程按流顺序如实显示：正文与思考交错，
  /// 只把思考单独堆在气泡顶上就不是"如实"了。流式过程中按到达顺序追加，
  /// `message.completed` 之后以 parts 还原的段为准。
  ///
  /// 段里还会出现 `type == 'tool_call'`、`text == callId` 的"占位段"：
  /// 它记的是**工具卡到达时插在哪个位置**（见 [_appendLiveToolCall]）。
  final Map<String, List<AiMessageSegment>> _liveSegments = {};

  /// 一条助手消息按流顺序排好的段（思考 / 正文）。
  ///
  /// 优先用 `parts`（权威有序块）；流式过程中 parts 还没到，就用事件累积的实时段。
  List<AiMessageSegment> segmentsFor(AiMessage message) {
    final fromParts = AiMessageSegment.fromParts(message.parts);
    if (fromParts.isNotEmpty) return fromParts;
    final live = _liveSegments[message.id];
    if (live != null && live.isNotEmpty) return live;
    // 兜底：老后端只给一段汇总的 reasoning（没有 parts）
    final legacy = _liveReasoning[message.id];
    if (legacy != null && legacy.isNotEmpty) {
      return [AiMessageSegment('reasoning', legacy)];
    }
    return const [];
  }

  /// 往实时段列表里追加一片增量：与上一段同类型就并进去，否则新开一段。
  void _appendLiveSegment(String messageId, String type, String delta) {
    if (delta.isEmpty) return;
    _bumpLiveRevision(messageId);
    final list = _liveSegments.putIfAbsent(
      messageId,
      () => <AiMessageSegment>[],
    );
    if (list.isNotEmpty && list.last.type == type) {
      list[list.length - 1] = AiMessageSegment(type, list.last.text + delta);
    } else {
      list.add(AiMessageSegment(type, delta));
    }
  }

  /// 把一个**环节**记进实时段（关键步骤折叠）。
  ///
  /// 与 [`_appendLiveSegment`] 的区别：**每个环节都新开一段**（同名的相邻环节合并的话，
  /// 界面就分不清"一个环节里两段操作"与"两个环节"了 —— 与工具卡那条同一个理由）。
  void _appendLiveStep(String messageId, String phase) {
    if (phase.isEmpty) return;
    _bumpLiveRevision(messageId);
    _liveSegments
        .putIfAbsent(messageId, () => <AiMessageSegment>[])
        .add(AiMessageSegment('step', phase));
  }

  /// 把一个工具调用的**位置**记进实时段（流式时工具卡会集中到最后）。
  ///
  /// 为什么必须记位置：`message.parts` 是**整条消息结束时**才到的（后端在
  /// `message.completed` 里一次给全），所以流式阶段气泡只能靠实时段还原顺序。
  /// 早先这里只记思考与正文，工具卡就只能在末尾统一补一坨 —— 一轮
  /// "思考 → 工具 → 正文" 被画成 "思考 → 正文 → 工具"，直到最终答复落库才跳回正确位置。
  ///
  /// 与 [_appendLiveSegment] 的区别：**每个工具调用都新开一段**，
  /// 相邻两个工具调用合并会把两个 callId 粘成一个字符串。
  void _appendLiveToolCall(String messageId, String callId) {
    if (callId.isEmpty) return;
    _bumpLiveRevision(messageId);
    _liveSegments
        .putIfAbsent(messageId, () => <AiMessageSegment>[])
        .add(AiMessageSegment('tool_call', callId));
  }

  /// 一条消息要渲染的工具调用（有序）。
  ///
  /// 优先用 `parts`（`message.completed` 给的权威有序块 / 历史消息）；
  /// 流式过程中 parts 还没有，就用事件累积的实时列表。
  ///
  /// 最后把**本地刚答过**的结尾提问叠上去（见 [_questionAnswers]）：后端那份
  /// `parts` 还没刷新时，卡片也要当场显示"已回答"，不用退出重进。
  List<AiToolCallState> toolCallsFor(AiMessage message) {
    final fromParts = AiToolCallState.listFromParts(message.parts);
    final base = fromParts.isNotEmpty
        ? fromParts
        : (_liveToolCalls[message.id] ?? const <AiToolCallState>[]);
    if (_questionAnswers.isEmpty) return base;
    var changed = false;
    final out = <AiToolCallState>[];
    for (final call in base) {
      // 只叠结尾提问：阻塞式提问在同一个 Run 里回答，实时列表已经是准的。
      if (call.name != 'ask_follow_up') {
        out.add(call);
        continue;
      }
      final questions = call.allQuestions;
      final pendingLocal = questions.any(
        (q) => !q.answered && _questionAnswers.containsKey(q.questionId),
      );
      if (!pendingLocal) {
        out.add(call);
        continue;
      }
      changed = true;
      final next = [
        for (final q in questions)
          if (!q.answered && _questionAnswers.containsKey(q.questionId))
            q.copyWith(
              answered: true,
              answer: _questionAnswers[q.questionId]!.answer,
              optionIndex: _questionAnswers[q.questionId]!.optionIndex,
            )
          else
            q,
      ];
      final original = call.question;
      AiQuestion? current = original;
      if (original != null) {
        current = next.firstWhere(
          (q) => q.questionId == original.questionId,
          orElse: () => original,
        );
      }
      out.add(call.copyWith(questions: next, question: current));
    }
    return changed ? out : base;
  }

  /// 记下本地刚答过的提问（见 [_questionAnswers]），并让对方那条气泡重建。
  ///
  /// 为什么必须 bump 版本：消息定稿后气泡走的是"实例没变就复用"的重建闸门，
  /// 只改这张表不会让 `_MessageBubbleSlot` 失效 —— 表现就是"答了但界面没动"。
  void _rememberQuestionAnswer(
    String questionId, {
    String? answer,
    int? optionIndex,
  }) {
    _questionAnswers[questionId] = (answer: answer, optionIndex: optionIndex);
    final messageId = _messageIdForQuestion(questionId);
    if (messageId != null) _bumpLiveRevision(messageId);
  }

  /// 这个 `questionId` 挂在**哪条助手消息**上（先实时、再历史 parts）。
  String? _messageIdForQuestion(String questionId) {
    bool has(AiToolCallState call) =>
        call.allQuestions.any((q) => q.questionId == questionId);
    for (final entry in _liveToolCalls.entries) {
      if (entry.value.any(has)) return entry.key;
    }
    for (final m in messages) {
      if (AiToolCallState.listFromParts(m.parts).any(has)) return m.id;
    }
    return null;
  }

  /// 选项下标 → 选项文字（拿不到就返回 null）。
  ///
  /// 只用于把"点了第几个"记成可读的答案；题目本身仍以选项下标为准。
  String? _optionLabelOf(String questionId, int? optionIndex) {
    if (optionIndex == null) return null;
    final q = _questionOf(questionId);
    if (q == null || optionIndex < 0 || optionIndex >= q.options.length) {
      return null;
    }
    return q.options[optionIndex];
  }

  /// 按 `questionId` 找**这一题**（先实时列表、再历史消息里的 parts）。
  AiQuestion? _questionOf(String questionId) {
    for (final list in _liveToolCalls.values) {
      for (final call in list) {
        for (final q in call.allQuestions) {
          if (q.questionId == questionId) return q;
        }
      }
    }
    for (final m in messages) {
      for (final call in AiToolCallState.listFromParts(m.parts)) {
        for (final q in call.allQuestions) {
          if (q.questionId == questionId) return q;
        }
      }
    }
    return null;
  }

  /// 后端已经回传"已回答"的题：本地那份临时答案随之作废。
  void _pruneQuestionAnswers() {
    if (_questionAnswers.isEmpty) return;
    final answered = <String>{};
    for (final m in messages) {
      for (final call in AiToolCallState.listFromParts(m.parts)) {
        for (final q in call.allQuestions) {
          if (q.answered) answered.add(q.questionId);
        }
      }
    }
    _questionAnswers.removeWhere((id, _) => answered.contains(id));
  }

  /// 一条消息的思考正文（`reasoning.delta` 累积 / parts 里的 reasoning 块）。
  String reasoningFor(AiMessage message) {
    final fromParts = message.parts
        .where((p) => p.type == 'reasoning')
        .map((p) => p.text ?? '')
        .where((t) => t.isNotEmpty)
        .join('\n\n');
    if (fromParts.isNotEmpty) return fromParts;
    return _liveReasoning[message.id] ?? '';
  }

  // -----------------------------------------------------------------------
  //  按需取回旧消息的完整正文（打开会话时只取回了最后几条）
  // -----------------------------------------------------------------------

  /// 正在取正文的消息 id（冷启动 / 打开会话后用户点开某条旧回复时才有）。
  final Set<String> _loadingBodies = {};

  /// 取不回来的消息 id → 人话原因（气泡里据此显示"展开失败"与原因，**不静默**）。
  final Map<String, String> _bodyErrors = {};

  /// 这条消息的正文是不是正在取。
  bool isLoadingBody(String messageId) => _loadingBodies.contains(messageId);

  /// 取这条消息正文失败的原因（没失败就是 null）。
  String? bodyErrorOf(String messageId) => _bodyErrors[messageId];

  /// 这条消息的完整正文是不是**已经取回来了**。
  ///
  /// 与 `message.bodyTruncated` 不是一回事：打开一条会话之后，被精简的那些回复
  /// 一律显示"摘要 + 展开全文"，点过的那一条才换成全文。
  bool bodyLoaded(String messageId) => _loadedBodies.contains(messageId);

  /// 已经取回完整正文的消息 id。**换会话时清空**：它对应的只是当前 `messages`
  /// 里那一份（正文没有单独落盘，下次打开会话要从库里重新取）。
  final Set<String> _loadedBodies = {};

  /// 把一条**被精简过**的消息的有序块取全，并换进 [messages] 里那一份。
  ///
  /// 为什么放在 store 而不是气泡里：正文是 `messages` 的一部分，换进去之后
  /// 气泡的重建闸门（比对实例）才会让它重画；放在 State 里则切走再切回来就丢了，
  /// 而且同一个 id 万一有两处显示会出现两套内容。
  ///
  /// 纪律：
  ///  - 同一条只发一次请求（重复点击 / 两处同时展开都只会打到一次）；
  ///  - **不带内容的两条路都不许假装成功**：取回来是空的、块数对不上、或者一条
  ///    带正文的块都没有，都落一句人话到 [bodyErrorOf] 并**保留原状**；
  ///  - 成功之后**仍保留 `partsTotal`**（= 这一条"本来是精简的"这件事不翻面），
  ///    由 [_loadedBodies] 记住"已经展开" —— 否则列表上的标题栏 / 之后一次
  ///    `_reloadMessages` 都要重新算一遍"要不要给展开入口"。
  Future<bool> loadFullBody(String messageId) async {
    final i = messages.indexWhere((m) => m.id == messageId);
    if (i < 0) return false;
    final message = messages[i];
    if (!message.bodyTruncated || _loadedBodies.contains(messageId)) {
      return true;
    }
    if (_loadingBodies.contains(messageId)) return false;
    _loadingBodies.add(messageId);
    _bodyErrors.remove(messageId);
    notifyListeners();
    var ok = false;
    try {
      final parts = await _source.messageBodyParts(messageId);
      // 取回来的是**占位**（后端没接这条路由、或者被反向代理解成了别的东西）：
      // 当成失败，而不是拿一片空正文把原来的摘要冲掉。
      // 两条判据缺一不可：
      //   ① 块数不能比手里少（少了就是"缺了一块"，不是"补全了"）；
      //   ② 至少要有**一块真的带内容** —— 一条被思考 / 工具输出撑重的回复，
      //      取回完一定有几段长正文（`reasoning` / `tool_result` 在占位里是空的）。
      //      只看块数的话，"后端把请求当成了别的路由、照样回了同样多的空块"
      //      会被当成成功，用户点开就只看到一片空白。
      final hasContent = parts.any(
        (p) => (p.text ?? '').trim().isNotEmpty || p.payload != null,
      );
      // 取回来的 `text` 块仍然比 `message.text` 短：说明 full 接口回的也是截断版
      // （反向代理缓存 / 后端还挂着旧逻辑）。同样当失败，不能拿"开头 + 省略号"
      // 把屏幕上已经完整的终稿换掉（2026-12-15）。
      final textInParts = parts
          .where((p) => p.type == 'text')
          .fold<int>(0, (sum, p) => sum + (p.text?.length ?? 0));
      final textStillCut =
          parts.any((p) => p.type == 'text') &&
          message.text.isNotEmpty &&
          textInParts < message.text.length;
      if (parts.isEmpty ||
          parts.length < message.parts.length ||
          !hasContent ||
          textStillCut) {
        _bodyErrors[messageId] = '后端没有返回这条回复的完整内容，先显示摘要。';
      } else {
        final now = messages.indexWhere((m) => m.id == messageId);
        if (now >= 0) {
          final next = [...messages];
          // ⚠ 不动 `partsTotal`：它记的是"这一条本来是精简过的"，
          // "已经展开"由 [_loadedBodies] 记 —— 两个事实分开存，才不会互相冲掉。
          next[now] = messages[now].copyWith(parts: parts);
          messages = next;
        }
        _loadedBodies.add(messageId);
        ok = true;
      }
    } catch (e) {
      _bodyErrors[messageId] = '读取这条回复的完整内容失败，$e';
    } finally {
      _loadingBodies.remove(messageId);
      notifyListeners();
    }
    return ok;
  }

  /// 重新取一次：用户点了「重试」。
  ///
  /// 与 [loadFullBody] 的唯一区别在**开头**：这里允许对"已经取回过 / 正在取"的这一条
  /// 再发一次（用户明确点了重试），并且先清掉上一次失败的原因。
  Future<bool> reloadBody(String messageId) async {
    _bodyErrors.remove(messageId);
    _loadedBodies.remove(messageId);
    return loadFullBody(messageId);
  }

  /// 插入 / 更新一条实时工具调用。
  ///
  /// 返回 `true` 表示这是**新出现**的一个调用号（调用方要靠它在实时段里记下位置）。
  bool _upsertToolCall(
    String messageId,
    String callId,
    AiToolCallState Function(AiToolCallState? previous) update,
  ) {
    if (callId.isEmpty) return false;
    _bumpLiveRevision(messageId);
    final list = _liveToolCalls.putIfAbsent(
      messageId,
      () => <AiToolCallState>[],
    );
    final i = list.indexWhere((c) => c.callId == callId);
    final next = update(i < 0 ? null : list[i]);
    if (i < 0) {
      list.add(next);
      return true;
    }
    list[i] = next;
    return false;
  }

  void _patchToolCall(
    String callId,
    AiToolCallState Function(AiToolCallState call) update,
  ) {
    for (final entry in _liveToolCalls.entries) {
      final list = entry.value;
      final i = list.indexWhere((c) => c.callId == callId);
      if (i >= 0) {
        list[i] = update(list[i]);
        // 只有**真的动过**的那条消息才算变了
        _bumpLiveRevision(entry.key);
      }
    }
  }

  /// 一个 `user.question` 事件里解出提问。
  ///
  /// **两种形状都要识别**：
  ///  - 后端现在发的是**嵌套**的 `{runId, question: {…PendingQuestion…}}`（与
  ///    `message.completed` 里的 `asked` 同一个形状）；
  ///  - 但历史上后端把整份 `PendingQuestion` **平铺**在 data 顶层 —— 那时
  ///    `data['question']` 是**问题文字那个字符串**，`is Map` 判假，
  ///    于是界面永远解不出提问（输入区不接管、工具卡一直"运行中"）。
  ///
  /// 平铺形状怎么认：`data['question']` 是字符串 **且** data 里有 `questionId`
  /// —— 那 data 本身就是一份 `PendingQuestion`。刻意**不**猜别的可能，
  /// 免得把某条未来事件的字段误当成提问。
  static AiQuestion? _questionFrom(Map<String, dynamic> data) {
    final nested = data['question'];
    if (nested is Map) {
      return AiQuestion.fromJson(Map<String, dynamic>.from(nested));
    }
    if (nested is String &&
        (data['questionId']?.toString().isNotEmpty ?? false)) {
      return AiQuestion.fromJson(data);
    }
    return null;
  }

  /// 这条助手消息里**正在等回答**的那个 `ask_user_question` 调用的 `callId`。  ///
  /// 提问事件落在哪条调用上，答案与状态就要回到哪条上（见 `user.question` 那段注释）：
  /// 两个 id 不是一回事，混用就会出现"工具卡一直运行中、输入区不接管"。
  String? _liveAskCallId(String messageId) {
    for (final call in _liveToolCalls[messageId] ?? const <AiToolCallState>[]) {
      if (_askPending(call)) {
        return call.callId;
      }
    }
    return null;
  }

  /// 这条助手消息里**哪条工具调用在等提问**（阻塞式与结尾提问都算）。
  ///
  /// `user.question` 事件**不带 `callId`**，必须贴回 `tool.requested` 那条调用；
  /// 只认 `ask_user_question` 时，结尾提问会另开一条名为 `ask_user_question` 的假调用，
  /// 于是卡片画错、`tool.completed` 也对不上。
  String? _liveQuestionCallId(String messageId) {
    AiToolCallState? fallback;
    for (final call in _liveToolCalls[messageId] ?? const <AiToolCallState>[]) {
      if (call.name != 'ask_user_question' && call.name != 'ask_follow_up') {
        continue;
      }
      // 优先挑"还没有题 / 正在等回答"的那条：它才是 `user.question` 要找的调用。
      if (call.status == AiToolCallStatus.pendingApproval ||
          call.allQuestions.isEmpty) {
        return call.callId;
      }
      fallback ??= call;
    }
    return fallback?.callId;
  }

  /// 流式状态只对"还在列表里的消息"有意义：换会话 / 刷新后清掉孤儿，避免内存只增不减。
  ///
  /// ⚠ **正在流式的那条不算孤儿**（生成答复时切换会话再切回，
  /// 前面已显示的部分答复全部消失）：它还不在这份 `messages` 里（或者被库里那份
  /// 空壳顶掉了），但内存里的实时段 / 思考 / 工具卡是切回来时唯一的还原来源 ——
  /// 清了它，切回来的就是一条空气泡。
  void _pruneLiveState() {
    final ids = messages.map((m) => m.id).toSet();
    // **所有在跑的会话**的那一条都不算孤儿（不是只认最后到的那个）：
    // A 和 B 同时生成时，B 页面上的一次刷新若只保住 B 那一条，
    // A 的思考 / 工具卡就会被当成孤儿清掉 —— 切回 A 时只剩一条空气泡。
    ids.addAll(_activeRunOwners.keys);
    final active = _activeAssistantId;
    if (active != null) ids.add(active);
    // 实时段与工具卡按**消息**记，只有属于当前页面的那些才需要留：
    // 别的会话的那几条留在内存里也无害（切回来还要用），所以这里不误删。
    _liveReasoning.removeWhere((k, _) => !ids.contains(k));
    _liveSegments.removeWhere((k, _) => !ids.contains(k));
    _liveToolCalls.removeWhere((k, _) => !ids.contains(k));
    _liveRevisions.removeWhere((k, _) => !ids.contains(k));
    _liveUsage.removeWhere((k, _) => !ids.contains(k));
    _liveRunStats.removeWhere((k, _) => !ids.contains(k));
    _statsFromEvent.removeWhere((k) => !ids.contains(k));
  }

  /// 把内存里"正在长"的那份流式正文盖回刚从库里读出来的清单上（**纯前端合并**）。
  ///
  /// 已知问题：生成答复时切换会话再切回，前面已显示的部分答复全部消失。
  /// 根因：流式正文只在**整轮跑完**才落库，期间库里那条助手消息的 text 是空的 ——
  /// 任何一次"从库里重读"（[openConversation] / [_reloadMessages]）都会把内存里
  /// 正在长的那份抹掉。修法：重读之后把还活着的那条盖回去（正文取更长的那份，
  /// 状态仍是 streaming）；思考与工具卡由 [_pruneLiveState] 的"活跃条目不清理"保住。
  List<AiMessage> _overlayInflight(List<AiMessage> fresh) {
    // 并发之后可能有好几条会话同时在长：把**每一条**还在跑的流式消息都盖回去，
    // 并且按它自己属于的那条会话判断该不该出现在这一页上。
    // 早先只认 `_activeAssistantId`（"最后到达的那一条"）：切回 A 时 A 那份就被漏掉，
    // 看起来像"在别处聊天之后，A 正在写的回复没了"。
    final inflight = <String, String>{
      for (final id in _liveText.keys)
        if (_activeRunOwners[id] != null) id: _liveText[id] ?? '',
    };
    final hasLiveStats = _liveUsage.isNotEmpty || _liveRunStats.isNotEmpty;
    if (inflight.isEmpty && !hasLiveStats) return fresh;
    final out = [
      for (final m in fresh)
        if (inflight.containsKey(m.id) && m.status != 'complete')
          // 库里那条要等整轮跑完才有正文，所以还在跑的这一条**不论内容谁长**
          // 都要以内存里那份为准（早先按"内存更长"判断，用户一发出提问、
          // 库里连这条都没落时段里那份是空串，切走再切回来正文就没了）。
          m.copyWith(
            text: inflight[m.id]!,
            status: 'streaming',
            usage: _liveUsage[m.id] ?? m.usage,
            runStats: _liveRunStats[m.id] ?? m.runStats,
          )
        else if (_liveUsage.containsKey(m.id) ||
            _liveRunStats.containsKey(m.id))
          // 手机本地库不保存 `stats.updated`：本轮刚结束、库里那条已是终态时，
          // 仍要把内存里的节点统计和用量盖回去，底栏不能一闪后又消失。
          m.copyWith(usage: _liveUsage[m.id], runStats: _liveRunStats[m.id])
        else
          m,
    ];
    // 库里连这条都没读回来（刚发出、还没落库）：按**本轮真正插进去的**两条补占位，
    // 否则"切走再切回来"这一轮**整条**消失（提问 + 回复都不见了），只能等它跑完才再冒出来。
    //
    // ⚠ 补的这两条用的是开跑时记下的**真实消息 id**（不是 `local-user` 这种假 id）：
    // 屏幕上那条真正的用户消息还在时，按真 id 才认得出来、不会重复补一条。
    final current = conversation?.id;
    final present = {for (final m in out) m.id};
    for (final entry in inflight.entries) {
      final owner = _activeRunOwners[entry.key];
      if (owner == null || owner != current || present.contains(entry.key)) {
        continue;
      }
      final askId = _runUserMessageIds[entry.key] ?? '';
      // 提问已经在这份里了 → 这一轮已完整落库（只是助手那条被算成终态了），不必补。
      if (askId.isNotEmpty && present.contains(askId)) continue;
      if (askId.isNotEmpty) {
        out.add(
          AiMessage(
            id: askId,
            conversationId: owner,
            seq: out.length + 1,
            role: 'user',
            status: 'complete',
            text: _runAskTexts[entry.key] ?? '',
          ),
        );
        present.add(askId);
      }
      out.add(
        AiMessage(
          id: entry.key,
          conversationId: owner,
          seq: out.length + 1,
          role: 'assistant',
          status: 'streaming',
          text: entry.value,
          usage: _liveUsage[entry.key],
          runStats: _liveRunStats[entry.key],
        ),
      );
      present.add(entry.key);
    }
    return out;
  }

  /// 正在流传的助手消息 → 它属于哪条会话。
  ///
  /// 为什么需要它：并发之后 `_activeAssistantId` 只说"最后一次到达的是哪条"，
  /// 切回另一条会话时得知道**这一条**该不该盖回屏幕上。
  final Map<String, String> _activeRunOwners = {};

  /// 开跑时记下的**请求消息 id**（助手消息 id → 请求消息 id）。
  ///
  /// 为什么要它：[`_overlayInflight`] 在库里还没落进这一轮的提问时，要凭它认出
  /// "屏幕上那条用户消息已经是这次提问了" —— 认不出就会再补一条占位，
  /// 同一条提问在气泡里出现两次。
  final Map<String, String> _runUserMessageIds = {};

  /// 屏幕上的消息 id → 它属于哪条会话。
  ///
  /// 为什么不能只看"当前会话"：提问卡与实时段是按**消息 id** 记的，而并发之后
  /// `messages` 里可能混着刚切走那条会话的尾巴、实时工具卡也可能属于别的会话。
  /// 有了这份"消息 → 会话"，判断就能精确到"这条属于本条会话吗"。
  final Map<String, String> _messageOwners = {};

  /// 这次提问的正文（助手消息 id → 提问正文）：占位补出来时要显示它。
  final Map<String, String> _runAskTexts = {};

  /// 这一轮**已经收到终态事件**的助手消息 → 终态（`failed` / `cancelled` / `complete`）。
  ///
  /// 收尾时"与服务端对齐"读的是库，而库里那条的终态**可能比事件晚到**
  /// （`run.failed` 先发、Run 终态后落库）。用户此刻若正看着这条会话，
  /// 覆盖成库里的 `streaming` 就会让失败的气泡一直转圈、连「重试」都不给。
  /// 所以：终态以事件为准，库里的内容（正文 / parts）照用，**只把状态钉成终态**。
  ///
  /// 什么时候失效：命中一次对齐之后即消费掉；用户重试（同一条 id 重新开始流式）
  /// 时也会清掉（见 `_consumeRun` 开头）。
  final Map<String, String> _settledStatuses = {};

  /// 把 [_settledStatuses] 里记下的终态盖到当前消息清单上（正文 / parts 仍是库里那份）。
  void _applySettledStatuses() {
    if (_settledStatuses.isEmpty) return;
    messages = [
      for (final m in messages)
        if (_settledStatuses.containsKey(m.id))
          m.copyWith(
            status: _settledStatuses[m.id],
            // 复用 old 的其余字段；状态用事件判定的那个
          )
        else
          m,
    ];
  }

  /// 就地改一条消息。
  ///
  /// **性能**：逐字回包时每次 delta 都会走到这里，所以只复制列表本身
  /// （O(n) 指针拷贝），**不再重建其它 `AiMessage`**——之前 `map().toList()`
  /// 会把整段历史的每个气泡都重造一遍，长对话越聊越卡。
  void _replaceMessage(
    String id, {
    String? text,
    String? status,
    AiTokenUsage? usage,
    AiRunStats? runStats,
    String? reasoningEffort,
    List<AiMessagePart>? parts,
  }) {
    final index = messages.indexWhere((m) => m.id == id);
    // 这一条不在**屏幕上的那一页**（并发时用户正在看别的会话）：不改屏，但要把
    // 终态记下来 —— 之后对齐库时，库里那条可能还停在 `streaming`（后端状态落库
    // 晚于事件），不记的话屏幕会一直转圈，而它其实早就失败了。
    if (index < 0) {
      if (status != null) _settledStatuses[id] = status;
      return;
    }
    final next = List<AiMessage>.of(messages);
    next[index] = messages[index].copyWith(
      text: text,
      status: status,
      usage: usage,
      runStats: runStats,
      reasoningEffort: reasoningEffort,
      parts: parts,
    );
    messages = next;
    _syncConversationStats();
  }

  /// 把"当前会话有多少条消息 / 最近一次对话是什么时候"对齐到本机已发生的事实，
  /// 并把有新消息的那条顶到会话列表最前面。
  ///
  /// AppBar 上的"N 条消息"读的是 `conversation.messageCount`，
  /// 而那个数字**只有拉会话列表时后端才会给**。发出去的消息是本机乐观插进去的、
  /// 流式回复也是本机长出来的，所以不同步的话，标题栏那个数字会一直停在"打开这条会话时"的值，
  /// 要切走再切回来才变。
  ///
  /// 时间戳同理：左侧会话列表的"最近一次对话"如果也读后端旧值，
  /// 刚聊完看着还是"3 天前"。所以这里在**消息数真的变了**的时候把它改成当前时间 ——
  /// 只是打开旧会话看看不改，否则"翻一下就变成刚刚"。
  ///
  /// 后端列表按 `updated_at DESC` 排；本机既然长了新消息，就同样把它顶到最前，
  /// 不然会出现"列表最后一条写着刚刚"这种自相矛盾的画面。
  void _syncConversationStats() {
    final conv = conversation;
    if (conv == null) return;
    final count = messages.length;
    if (conv.messageCount == count) return;
    final updated = conv.copyWith(
      messageCount: count,
      updatedAt: DateTime.now(),
    );
    conversation = updated;
    // ⚠ 只就地替换**这一条**，不要把它挪到列表最前面：`conversation` 反映的是
    // "这一页显示的那条会话在跑"，并发之后它完全可能是**后台**的那一条 ——
    // 用户正在看的 B 并没有新长消息，把 A 顶到最前会让同一条标题出现两次
    // （AppBar 一次、列表一次）。列表顺序由后端的 `updated_at DESC` 与
    // `_mergeConversationList` 决定。
    conversations = [
      for (final c in conversations)
        if (c.id == conv.id) updated else c,
    ];
  }

  /// 与库对齐时，这一条要不要保留界面上已有的完整块（缺省返回 fresh 那份）。
  ///
  /// 后端给界面的历史消息只把最后几条给全，更早的会精简成"位置占位"
  /// （`conversations::truncate_older_bodies`）。但屏幕上的这一份可能**本来是全的**：
  ///   * 它之前还属于"最后几条"，用户已经看过它的思考与工具输出；
  ///   * 或者用户（或这次自动补全）已经把它取全过（见 [_loadedBodies]）。
  ///
  /// 每次 Run 收尾 / 同步都会走一次 [_reloadMessages]，如果直接拿 fresh 覆盖，
  /// 这些刚看过／刚展开过的正文就会在下一次对齐时被压回占位 —— 用户看到的就是
  /// "划到早期对话记录，内容被强行折叠了"。所以这里只在 fresh **确实更残缺**时
  /// 保留旧块；fresh 给全了就一律以库为准，旧消息后来在库里补了新块也照常更新。
  bool _keepKnownParts(AiMessage fresh, AiMessage? previous) {
    if (previous == null || previous.parts.isEmpty) return false;
    // fresh 一块都没给（后端还没落盘）：沿用内存里的形状，与下面那条兜底同一条纪律。
    if (fresh.parts.isEmpty) return true;
    // fresh 没有被精简，或者旧的那份并不比它完整：以库为准。
    if (!fresh.bodyTruncated) return false;
    if (previous.parts.length < fresh.parts.length) return false;
    // 旧的那份是真的完整：没被精简过，或者已经取全过一次。
    return !previous.bodyTruncated || _loadedBodies.contains(previous.id);
  }

  /// 保留屏幕上那份完整块时，仍要把后台刚补上的产物键从新读到的精简块里叠过来。
  ///
  /// `list_messages_for_ui` 只给最后几条完整块；更早的助手消息会变成"位置占位"，
  /// 占位里只留 `mediaIds` 等几个键。`_keepKnownParts` 为了不把用户看过的正文压回
  /// 占位，会保留旧块 —— 但旧块可能还是超时那一刻的形状（没有 `mediaIds`）。
  /// 这里只合并「这只块上的产物字段」，旧块里的全文、参数、思考一个字都不动。
  List<AiMessagePart> _mergeArtifactPayloads(
    List<AiMessagePart> previous,
    List<AiMessagePart> fresh,
  ) {
    final freshByCall = <String, Map<String, dynamic>>{
      for (final part in fresh)
        if (part.type == 'tool_result' &&
            part.toolCallId != null &&
            part.payload != null)
          part.toolCallId!: part.payload!,
    };
    if (freshByCall.isEmpty) return previous;
    const keys = [
      'mediaIds',
      'nsfwMediaIds',
      'capturedPromptId',
      'runKey',
      'status',
      'pendingArtifacts',
    ];
    var changed = false;
    final out = <AiMessagePart>[];
    for (final part in previous) {
      final next = part.type == 'tool_result'
          ? freshByCall[part.toolCallId]
          : null;
      final old = part.payload;
      if (next == null || old == null) {
        out.add(part);
        continue;
      }
      final merged = Map<String, dynamic>.from(old);
      var differs = false;
      for (final key in keys) {
        if (jsonEncode(old[key]) != jsonEncode(next[key])) {
          differs = true;
        }
        if (next.containsKey(key)) {
          merged[key] = next[key];
        } else {
          merged.remove(key);
        }
      }
      if (!differs) {
        out.add(part);
        continue;
      }
      changed = true;
      out.add(
        AiMessagePart(
          type: part.type,
          text: part.text,
          attachmentId: part.attachmentId,
          toolCallId: part.toolCallId,
          payload: merged,
          rawPayload: merged,
          truncated: part.truncated,
        ),
      );
    }
    return changed ? out : previous;
  }

  Future<void> _reloadMessages(String conversationId) async {
    try {
      final fresh = await _source.listMessages(conversationId);
      // ⚠ 这一句必须在 **await 之后**再判断一次（取回消息是需要时间的）。
      //
      // 并发之后"切到别的会话"是常态：A 跑完时用户可能正在看 B，这时 A 那一份
      // 从库里读回来的消息**绝不能盖到 B 的屏幕上**（表现为 B 里突然冒出 A 的对话）。
      // 注释一直这么写，但早先把它放在 await 之前 —— 检查的是"发起时"，
      // 而真正会出错的是"回来时"。
      if (conversation?.id != conversationId) return;
      // 后端可能还没落 parts（消息仍在写库）：保留事件里拿到的那些，别把工具卡擦掉
      final known = {for (final m in messages) m.id: m.parts};
      final knownMessages = {for (final m in messages) m.id: m};
      // 正文同理：库里那条整轮跑完才落库，用户点回这条会话时屏幕上那条**已经有内容**，
      // 这一次对齐读回来的却是空的 —— 不能拿空串把已经显示的答复冲掉。
      final knownText = {
        for (final m in messages)
          if (m.text.isNotEmpty) m.id: m,
      };
      // 同理，正文 / 状态以"内存里正在长的那份"兜底（库里要等整轮跑完才有）
      messages = _overlayInflight([
        for (final m in fresh)
          if (_keepKnownParts(m, knownMessages[m.id]))
            m.copyWith(
              parts: _mergeArtifactPayloads(
                knownMessages[m.id]!.parts,
                m.parts,
              ),
            )
          else if (m.parts.isEmpty && (known[m.id]?.isNotEmpty ?? false))
            m.copyWith(parts: known[m.id])
          else
            m,
      ]);
      // 同一条消息：库里那份更空（正文丢了 / 还没写）就保留本页这份
      messages = [
        for (final m in messages)
          if (knownText.containsKey(m.id) &&
              m.text.isEmpty &&
              m.status != 'failed')
            knownText[m.id]!.copyWith(
              status: _settledStatuses[m.id] ?? knownText[m.id]!.status,
              parts: m.parts.isNotEmpty ? m.parts : knownText[m.id]!.parts,
            )
          else
            m,
      ];
      // 事件已判定的终态优先于库里那份（库里可能还停在 running / streaming）
      _applySettledStatuses();
      _pruneLiveState();
      _pruneQuestionAnswers();
      // 失败原因只跟着"仍然失败"的那条：重试成功 / 状态被改写之后，
      // 内存里那份原因必须一起丢掉（否则气泡上会挂着上一次的原因）。
      _replyFailures.removeWhere(
        (id, _) => !messages.any((m) => m.id == id && m.status == 'failed'),
      );
      _syncConversationStats();
      _syncPendingArtifactWatch();
    } catch (_) {
      // 保留本地已有的流式内容，别因为一次刷新失败把回复擦掉
      _syncPendingArtifactWatch();
    }
  }

  Future<List<AiConversation>> _safeListConversations() async {
    try {
      return await _source.listConversations();
    } catch (_) {
      return conversations;
    }
  }

  /// 用后端那份会话列表刷新本机列表，但**不冲掉还在跑的那几条会话**。
  ///
  /// 并发下这条路径不再只属于"当前会话"，而是每条跑完的会话各走一次；后端那份里
  /// 正在生成的助手消息**还没落库**（整轮跑完才写），于是它的 `messageCount` 仍是
  /// 旧值。直接整表覆盖，列表上那条会话的消息数会从"刚发出的 N 条"跳回 N-1，
  /// 看起来像消息丢了。所以：在跑的会话，条数与时间戳保留本机乐观值；
  /// 列表的**顺序**仍以后端为准（最近有动静的排前面），后端漏掉的会话追加在后。
  void _mergeConversationList(List<AiConversation> fresh) {
    final local = {for (final c in conversations) c.id: c};
    // 正在显示的那条：它在本机的乐观值同样要保住（后端那份在整轮跑完前是旧值，
    // 整表覆盖会让标题栏的"N 条消息"跳回 N-1，看起来像消息丢了）。
    // 别的会话跑完时也会走到这里，而此刻用户看着的可能是**另一条**会话。
    final viewing = conversation?.id;
    final merged = <AiConversation>[];
    for (final c in fresh) {
      final mine = local[c.id];
      final keepMine = _activeRuns.containsKey(c.id) || c.id == viewing;
      if (mine != null && keepMine) {
        if (mine.messageCount <= c.messageCount) {
          merged.add(c);
          continue;
        }
        final mineAt = mine.updatedAt;
        final serverAt = c.updatedAt;
        final later = mineAt == null
            ? serverAt
            : (serverAt == null || mineAt.isAfter(serverAt)
                  ? mineAt
                  : serverAt);
        merged.add(
          c.copyWith(messageCount: mine.messageCount, updatedAt: later),
        );
      } else {
        merged.add(c);
      }
    }
    final seen = {for (final c in merged) c.id};
    merged.addAll([
      for (final c in conversations)
        if (!seen.contains(c.id)) c,
    ]);
    // 合并保住了"本机乐观值"；顺序仍以**合并前这份列表**为准（别再按时间重排一遍，
    // 否则用户眼前这几行的位置会在一次同步之后整体跳一下），只把"新对话"留在第一条
    final byId = {for (final c in merged) c.id: c};
    final placed = <AiConversation>[
      for (final c in conversations)
        if (byId[c.id] != null) byId[c.id]!,
      for (final c in merged)
        if (!conversations.any((x) => x.id == c.id)) c,
    ];
    conversations = _placeNewConversation(placed);
  }

  void clearNotice() {
    notice = null;
    notifyListeners();
  }

  /// 关掉输入区上方那条错误提示。
  ///
  /// 以前它没有关闭按钮：一旦发生"启动失败 / 停止失败"这类**没有对应气泡**的错误，
  /// 那一行就一直挂在输入框上方直到下一次发送。回复本身失败的原因已经改到气泡里
  /// （与「重试」同一行），这里只剩操作类错误，能自己关掉才对。
  void clearError() {
    error = null;
    notifyListeners();
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
