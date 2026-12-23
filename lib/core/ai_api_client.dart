import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/ai_models.dart';
import '../models/models.dart';
import 'pairing_token.dart';
import 'workflow_blueprint.dart';

/// AI 工作台的后端客户端（AIH-006 / AIH-012 / AIH-018 / AIH-029）。
///
/// 关键约束：**没有任何读取 API Key 的方法** —— 后端也只提供状态。
/// 前端因此不可能把密钥写进状态、日志或导出。
class AiApiClient {
  final String baseUrl;
  final http.Client _client;

  /// **配对令牌**（`X-ComfyHub-Token`）的取值回调（`docs/pairing-design.md` §11）。
  ///
  /// **默认就是"每次现取进程内那一份"**（[PairingTokenCache.read]）—— 这是刻意的：
  /// 闸门一开，不带令牌的请求在局域网上一律 403，而"某个页面忘了接线"这种漏法
  /// 2026-09-24 真机验收真的发生过（「AI 模型与凭据」页自己造了个客户端，
  /// 一条红横幅 `需要配对令牌`，而同一个 App 的 AI 工作台带着令牌跑得好好的）。
  /// 做成默认值之后**新增页面什么都不用记得**；桌面侧那个缓存恒为 `null`，
  /// 所以桌面请求与以前**逐字节相同**（三条既有 e2e 一个头都不带，靠的就是这条）。
  ///
  /// 做成回调而不是构造时取一次值：配对成功那一刻令牌才出现在内存里，
  /// 缓存一份头会让它要等 client 重建才生效。
  final String? Function()? tokenProvider;

  AiApiClient(
    this.baseUrl, {
    http.Client? client,
    String? Function()? tokenProvider,
  }) : tokenProvider = tokenProvider ?? PairingTokenCache.read,
       _client = client ?? http.Client();

  void dispose() => _client.close();

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  /// 每个请求的公共头（令牌**现取**；空令牌不发这个头，理由见
  /// `InboundAuthApi._headers`：空串会被当成"带了个错的令牌"）。
  Map<String, String> get _headers {
    final token = tokenProvider?.call();
    return {
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      if (token != null && token.isNotEmpty) 'X-ComfyHub-Token': token,
    };
  }

  /// 附件上传（multipart）用的头：**只带令牌与 Accept**。
  ///
  /// 不能直接复用 [_headers]：那边写了 `Content-Type: application/json`，
  /// 会把 multipart 的 boundary 覆盖掉。而漏掉令牌是**真机上才看得见**的那种错：
  /// 桌面回环上不带令牌照样放行，手机从局域网打过去一律 403
  /// （2026-11-16 真机：手机选的图永远退成 `local-…`，电脑端那条消息只剩一个回形针）。
  Map<String, String> get _uploadHeaders {
    final token = tokenProvider?.call();
    return {
      'Accept': 'application/json',
      if (token != null && token.isNotEmpty) 'X-ComfyHub-Token': token,
    };
  }

  dynamic _decode(http.Response res) {
    final body = utf8.decode(res.bodyBytes);
    dynamic json;
    if (body.isNotEmpty) {
      try {
        json = jsonDecode(body);
      } catch (_) {
        json = null;
      }
    }
    if (res.statusCode >= 200 && res.statusCode < 300) return json;
    // 顺序是有讲究的：AI 领域错误的**人话在 `detail` 里**（`error` 是稳定码，AIH-024），
    // 普通错误的**人话在 `error` 里**（`detail` 不出现）。两条路都得能拿到人话。
    final message = (json is Map && json['detail'] != null)
        ? json['detail'].toString()
        : (json is Map && json['error'] != null
              ? json['error'].toString()
              // 最后的兜底：`message` 是老形状（Rust 侧 2026-09-24 已对齐成 {error, detail?}）
              : (json is Map && json['message'] != null
                    ? json['message'].toString()
                    : '请求失败'));
    throw AiApiException(res.statusCode, message);
  }

  Future<dynamic> _get(String path) async =>
      _decode(await _client.get(_uri(path), headers: _headers));

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final req = http.Request(method, _uri(path))
      ..headers.addAll(_headers)
      ..body = body == null ? '' : jsonEncode(body);
    final streamed = await _client.send(req);
    return _decode(await http.Response.fromStream(streamed));
  }

  // --- Provider ---------------------------------------------------------

  Future<List<AiProvider>> listProviders() async {
    final raw = await _get('/api/ai/providers');
    return (raw as List)
        .whereType<Map>()
        .map((e) => AiProvider.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AiProvider> createProvider(Map<String, dynamic> body) async =>
      AiProvider.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/providers', body) as Map,
        ),
      );

  Future<AiProvider> updateProvider(
    String id,
    Map<String, dynamic> body,
  ) async => AiProvider.fromJson(
    Map<String, dynamic>.from(
      await _send('PUT', '/api/ai/providers/$id', body) as Map,
    ),
  );

  Future<void> deleteProvider(String id) async =>
      _send('DELETE', '/api/ai/providers/$id');

  /// 连接测试：只拿回状态与稳定错误码，**不会拿回密钥**（AIH-008）。
  Future<AiProviderTestResult> testProvider(String id) async =>
      AiProviderTestResult.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/providers/$id/test') as Map,
        ),
      );

  /// 模型发现：返回候选，**不落库**；勾选后由 [saveModels] 保存（AIH-009）。
  Future<AiDiscoverResult> discoverModels(String id) async =>
      AiDiscoverResult.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/providers/$id/discover-models') as Map,
        ),
      );

  Future<AiCredentialStatus> credentialStatus(String providerId) async =>
      AiCredentialStatus.fromJson(
        Map<String, dynamic>.from(
          await _get('/api/ai/providers/$providerId/credentials') as Map,
        ),
      );

  /// 只写：值传出去之后前端不再持有，也不回读（留空表示不修改）。
  Future<AiCredentialStatus> setCredential(
    String providerId,
    String value,
  ) async => AiCredentialStatus.fromJson(
    Map<String, dynamic>.from(
      await _send('PUT', '/api/ai/providers/$providerId/credentials', {
        'value': value,
      }) as Map,
    ),
  );

  Future<AiCredentialStatus> removeCredential(String providerId) async =>
      AiCredentialStatus.fromJson(
        Map<String, dynamic>.from(
          await _send('DELETE', '/api/ai/providers/$providerId/credentials')
              as Map,
        ),
      );

  // --- 联网搜索（Keenable）的可选密钥 -------------------------------------
  //
  // 与 Provider 凭据同一套纪律（AIH-012）：只写不读、状态里没有值、
  // env 来源只读。出厂配置免密钥即可使用；此入口用于配置额度更高的密钥。

  Future<AiCredentialStatus> webSearchCredentialStatus() async =>
      AiCredentialStatus.fromJson(
        Map<String, dynamic>.from(
          await _get('/api/ai/web-search/credential') as Map,
        ),
      );

  /// 只写：值传出去之后前端不再持有，也不回读（留空表示不修改）。
  Future<AiCredentialStatus> setWebSearchCredential(String value) async =>
      AiCredentialStatus.fromJson(
        Map<String, dynamic>.from(
          await _send('PUT', '/api/ai/web-search/credential', {'value': value})
              as Map,
        ),
      );

  Future<AiCredentialStatus> removeWebSearchCredential() async =>
      AiCredentialStatus.fromJson(
        Map<String, dynamic>.from(
          await _send('DELETE', '/api/ai/web-search/credential') as Map,
        ),
      );

  // --- 模型目录 ----------------------------------------------------------

  Future<List<AiModel>> listModels(String providerId) async {
    final raw = await _get('/api/ai/providers/$providerId/models');
    return (raw as List)
        .whereType<Map>()
        .map((e) => AiModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<AiModel>> saveModels(
    String providerId,
    List<Map<String, dynamic>> models,
  ) async {
    final raw = await _send('PUT', '/api/ai/providers/$providerId/models', {
      'models': models,
    });
    return (raw as List)
        .whereType<Map>()
        .map((e) => AiModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  // --- Skills（M5） ------------------------------------------------------

  /// Skills 列表：只给元数据，**不读正文**（磁盘是真源，后端刻意不缓存）。
  Future<List<AiSkill>> listSkills() async {
    final raw = await _get('/api/ai/skills');
    return (raw as List)
        .whereType<Map>()
        .map((e) => AiSkill.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AiSkillDetail> skillDetail(String name) async =>
      AiSkillDetail.fromJson(
        Map<String, dynamic>.from(
          await _get('/api/ai/skills/${Uri.encodeComponent(name)}') as Map,
        ),
      );

  /// 注册（或覆盖）自定义 skill；后端 201 + SkillDto。
  Future<AiSkill> createSkill({
    required String name,
    required String description,
    String? whenToUse,
    required String content,
  }) async => AiSkill.fromJson(
    Map<String, dynamic>.from(
      await _send('POST', '/api/ai/skills', {
        'name': name,
        'description': description,
        'whenToUse': ?whenToUse,
        'content': content,
      }) as Map,
    ),
  );

  /// 删除自定义 skill。内置 skill 会被后端拒绝（错误消息原样展示）。
  ///
  /// 返回**真的删掉了没有**：后端对"名字不存在"回 200 + `{deleted:false}`，
  /// 只按 2xx 判成功会让界面弹一句"已删除"而文件还在。
  Future<bool> deleteSkill(String name) async {
    final body = await _send(
      'DELETE',
      '/api/ai/skills/${Uri.encodeComponent(name)}',
    );
    if (body is Map && body['deleted'] == false) return false;
    return true;
  }

  /// 停用 / 启用一个 skill（内置与自定义 skill 都允许；只影响对话，不改动文件）。
  Future<AiSkill> setSkillEnabled(String name, bool enabled) async =>
      AiSkill.fromJson(
        Map<String, dynamic>.from(
          await _send(
            'PUT',
            '/api/ai/skills/${Uri.encodeComponent(name)}/enabled',
            {'enabled': enabled},
          ) as Map,
        ),
      );

  /// skills 投放口位置（界面显示绝对路径，用于说明应复制到哪个文件夹）。
  Future<AiSkillRoots> skillRoots() async => AiSkillRoots.fromJson(
    Map<String, dynamic>.from(await _get('/api/ai/skills/roots') as Map),
  );

  /// 默认 Skill 组合（必载 / 默认 / 可选三档）的出厂定义 + 本机落地情况。
  ///
  /// 出厂名单只在后端有一份（`ai::skill_bundles::defaults()`）；前端不再另写一份。
  Future<List<AiSkillBundle>> skillBundles() async {
    final raw = await _get('/api/ai/skills/bundles') as Map;
    return (raw['bundles'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => AiSkillBundle.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 重新扫描投放口：给"拷进来但没写 frontmatter"的 skill 自动登记，并返回最新清单。
  /// 应用开着的时候往文件夹里拷东西，点一下就生效，不用重启（启动时后端也会扫一次）。
  Future<AiSkillRescanResult> rescanSkills() async =>
      AiSkillRescanResult.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/skills/rescan') as Map,
        ),
      );

  // --- 长期记忆（M6） ----------------------------------------------------

  Future<AiMemory> memory() async => AiMemory.fromJson(
    Map<String, dynamic>.from(await _get('/api/ai/memory') as Map),
  );

  /// 整篇替换（界面的「保存」）。
  Future<AiMemory> saveMemory(String content) async => AiMemory.fromJson(
    Map<String, dynamic>.from(
      await _send('PUT', '/api/ai/memory', {'content': content}) as Map,
    ),
  );

  /// 追加一条（界面的「添加一条」）。
  Future<AiMemory> appendMemory(String content) async => AiMemory.fromJson(
    Map<String, dynamic>.from(
      await _send('POST', '/api/ai/memory/entries', {'content': content})
          as Map,
    ),
  );

  /// 按下标删几条（界面的单条 / 批量删除）。下标与 `AiMemory.entries` 同源。
  Future<AiMemory> deleteMemoryEntries(List<int> indices) async =>
      AiMemory.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/memory/delete', {'indices': indices})
              as Map,
        ),
      );

  /// 「待复核」里的「确认」：下标与 [AiMemory.entries] 同源。
  /// 确认过的条目从此受保护，AI 的 supersedes 不能再替换它。
  Future<AiMemory> confirmMemoryEntries(List<int> indices) async =>
      AiMemory.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/memory/confirm', {'indices': indices})
              as Map,
        ),
      );

  Future<AiMemory> clearMemory() async => AiMemory.fromJson(
    Map<String, dynamic>.from(await _send('DELETE', '/api/ai/memory') as Map),
  );

  // --- 会话状态（S2） ----------------------------------------------------
  //
  // **只读**：写入只走模型的 `session_state` 工具（两条写路径一定会打架）。
  // 后端把"这条会话不存在"回成 400 CONFIG_ERROR —— 界面照常把它显示成错误，
  // 不能悄悄当成"还没有状态"。
  //
  // "状态文件在、但读不了"走的是**同一个出口**：后端会如实回 `readError`，
  // 这里把它抛成异常，让右侧栏画"不可用 + 原因"，而不是一条假空状态
  // （2026-12-11 审计 P1-2：读不出来被画成"还没开始记录"）。
  Future<AiSessionState> sessionState(String conversationId) async {
    final json = Map<String, dynamic>.from(
      await _get(
        '/api/ai/conversations/${Uri.encodeComponent(conversationId)}/state',
      ) as Map,
    );
    final readError = (json['readError'] ?? '').toString().trim();
    if (readError.isNotEmpty) {
      throw AiSessionStateUnreadable(readError);
    }
    return AiSessionState.fromJson(json);
  }

  // --- 卡片库：角色卡 / 画风卡（2026-10-21）------------------------------
  //
  // 两种卡**同等地位**、字段同形：名称 / 一版自然语言正面提示词 /
  // 负面提示词 / 示例产物。AI 用同一批表（`save_character_card` /
  // `save_style_card` / `search_character_cards` / `search_style_cards`），
  // 所以界面上看到的就是模型查到的那一份。
  //
  // `PUT` 一律是**全量替换卡的文本字段**（清空一个字段就真的清掉）；
  // 示例产物有独立端点（界面"管理示例"用 `PUT .../examples` 全量替换）。

  Future<List<CharacterCard>> listCharacterCards({String? query}) async {
    final raw = await _get(_cardsPath('character-cards', query));
    return (raw as List)
        .whereType<Map>()
        .map((e) => CharacterCard.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<List<StyleCard>> listStyleCards({String? query}) async {
    final raw = await _get(_cardsPath('style-cards', query));
    return (raw as List)
        .whereType<Map>()
        .map((e) => StyleCard.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  String _cardsPath(String kind, String? query) {
    final q = (query ?? '').trim();
    return q.isEmpty
        ? '/api/ai/$kind'
        : '/api/ai/$kind?q=${Uri.encodeQueryComponent(q)}';
  }

  Future<CharacterCard> createCharacterCard(Map<String, dynamic> body) async =>
      CharacterCard.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/character-cards', body) as Map,
        ),
      );

  Future<StyleCard> createStyleCard(Map<String, dynamic> body) async =>
      StyleCard.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/style-cards', body) as Map,
        ),
      );

  /// 全量替换（弹窗里所有字段都在 —— 清空一个字段就真的清掉）。
  Future<CharacterCard> updateCharacterCard(
    int id,
    Map<String, dynamic> body,
  ) async => CharacterCard.fromJson(
    Map<String, dynamic>.from(
      await _send('PUT', '/api/ai/character-cards/$id', body) as Map,
    ),
  );

  Future<StyleCard> updateStyleCard(int id, Map<String, dynamic> body) async =>
      StyleCard.fromJson(
        Map<String, dynamic>.from(
          await _send('PUT', '/api/ai/style-cards/$id', body) as Map,
        ),
      );

  Future<void> deleteCharacterCard(int id) async =>
      _send('DELETE', '/api/ai/character-cards/$id');

  Future<void> deleteStyleCard(int id) async =>
      _send('DELETE', '/api/ai/style-cards/$id');

  /// **全量替换**一张卡的示例产物（界面的"管理示例"用它）。
  Future<CharacterCard> replaceCharacterCardExamples(
    int id,
    List<int> mediaIds,
  ) async => CharacterCard.fromJson(
    Map<String, dynamic>.from(
      await _send('PUT', '/api/ai/character-cards/$id/examples', {
        'mediaIds': mediaIds,
      }) as Map,
    ),
  );

  Future<StyleCard> replaceStyleCardExamples(
    int id,
    List<int> mediaIds,
  ) async => StyleCard.fromJson(
    Map<String, dynamic>.from(
      await _send('PUT', '/api/ai/style-cards/$id/examples', {
        'mediaIds': mediaIds,
      }) as Map,
    ),
  );

  /// 追加一条示例（"快速加一条"用；重复 id 后端会忽略）。
  Future<CharacterCard> addCharacterCardExample(int id, int mediaId) async =>
      CharacterCard.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/character-cards/$id/examples', {
            'mediaIds': [mediaId],
          }) as Map,
        ),
      );

  Future<StyleCard> addStyleCardExample(int id, int mediaId) async =>
      StyleCard.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/style-cards/$id/examples', {
            'mediaIds': [mediaId],
          }) as Map,
        ),
      );

  Future<void> deleteCharacterCardExample(int id, int mediaId) async =>
      _send('DELETE', '/api/ai/character-cards/$id/examples/$mediaId');

  Future<void> deleteStyleCardExample(int id, int mediaId) async =>
      _send('DELETE', '/api/ai/style-cards/$id/examples/$mediaId');

  /// 画廊产物的只读搜索（`@` 菜单引用 / 卡片管理示例共用）。
  ///
  /// 这不是第二个画廊：只读、不带画廊筛选状态；有关键词时由后端搜全部，
  /// 默认只取最近 `size` 条。
  Future<List<MediaAsset>> searchGalleryMedia({
    String? query,
    int size = 60,
  }) async {
    final params = <String, String>{'size': '$size', 'sort': 'newest'};
    final q = (query ?? '').trim();
    if (q.isNotEmpty) params['q'] = q;
    final path = Uri(path: '/api/media', queryParameters: params).toString();
    final raw = await _get(path);
    return Paged.fromJson(
      Map<String, dynamic>.from(raw as Map),
      MediaAsset.fromJson,
    ).items;
  }

  /// 后端算好的相对路径 → 可加载的绝对 URL（卡片缩略图用）。
  ///
  /// 与 `ApiClient.absolute` 同一条规则，**不要在页面里手拼**。
  String absolute(String path) {
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    return path.startsWith('/') ? '$baseUrl$path' : '$baseUrl/$path';
  }

  // --- 工具与权限（M4） --------------------------------------------------

  Future<List<AiToolInfo>> listTools() async {
    final raw = await _get('/api/ai/tools');
    return (raw as List)
        .whereType<Map>()
        .map((e) => AiToolInfo.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AiToolPolicy> toolPolicy() async => AiToolPolicy.fromJson(
    Map<String, dynamic>.from(await _get('/api/ai/tools/policy') as Map),
  );

  /// 只发要改的字段（`any subset`），返回生效后的完整策略。
  Future<AiToolPolicy> updateToolPolicy(Map<String, dynamic> patch) async =>
      AiToolPolicy.fromJson(
        Map<String, dynamic>.from(
          await _send('PUT', '/api/ai/tools/policy', patch) as Map,
        ),
      );

  /// 批准 / 拒绝一次工具调用。返回 `accepted`：false 表示这次调用已经结束或超时，
  /// 按钮点晚了 —— 界面要把这个如实说出来，不能假装成功。
  Future<bool> approveToolCall(String callId) async => _approvalAccepted(
    await _send(
      'POST',
      '/api/ai/tool-calls/${Uri.encodeComponent(callId)}/approve',
    ),
  );

  Future<bool> denyToolCall(String callId) async => _approvalAccepted(
    await _send(
      'POST',
      '/api/ai/tool-calls/${Uri.encodeComponent(callId)}/deny',
    ),
  );

  bool _approvalAccepted(dynamic raw) => raw is Map && raw['accepted'] == true;

  // --- 跨端待办总览（M1 契约；M5 起 approvals 里并进手机排队的提交） ----------

  /// `GET /api/ai/pending`：**别的设备刚连上来**时一次补齐"正在等人"的清单
  /// （AI 的提问 + 待批准的调用）。
  ///
  /// 为什么桌面也需要它：桌面的审批卡平时是跟着 **Run 的 SSE** 长的，而手机排上来的
  /// 提交（契约 §4.1 的 `submit_job`）**不在任何本机 Run 的事件流里** ——
  /// 没有这个接口，"手机排的队"在桌面上就看不见、点不了，只能等超时。
  /// 批准 / 拒绝仍然走同一条通道（[approveToolCall] / [denyToolCall]）。
  Future<AiPendingOverview> pending() async => AiPendingOverview.fromJson(
    Map<String, dynamic>.from(await _get('/api/ai/pending') as Map),
  );

  // --- 提问 -------------------------------------------------------------

  /// 当前 Run 等待回答的问题（没有则返回 null）。
  ///
  /// 给"界面重开 / 断线重连"用：SSE 里那条 `user.question` 事件可能是在界面
  /// 没挂着的时候发出的，靠这个接口把那张卡片补回来。
  Future<AiQuestion?> pendingQuestion(String runId) async {
    final raw = Map<String, dynamic>.from(
      await _get('/api/ai/runs/${Uri.encodeComponent(runId)}/question') as Map,
    );
    if (raw['pending'] != true) return null;
    final q = raw['question'];
    return q is Map ? AiQuestion.fromJson(Map<String, dynamic>.from(q)) : null;
  }

  /// 回答一条提问。[optionIndex] 与 [answer] 至少给一个。
  ///
  /// 返回 `accepted`：false 表示这条提问已经结束了（超时 / Run 已停），
  /// 界面需显示"这次回答未被采纳"，不得显示成功。
  Future<bool> answerQuestion(
    String questionId, {
    int? optionIndex,
    String? answer,
  }) async {
    final raw = await _send(
      'POST',
      '/api/ai/questions/${Uri.encodeComponent(questionId)}/answer',
      {'optionIndex': ?optionIndex, 'answer': ?answer},
    );
    return raw is Map && raw['accepted'] == true;
  }

  /// 跳过一条提问：按"未回答"放行（模型据此基于已有信息继续）。
  Future<bool> skipQuestion(String questionId) async {
    final raw = await _send(
      'POST',
      '/api/ai/questions/${Uri.encodeComponent(questionId)}/skip',
    );
    return raw is Map && raw['accepted'] == true;
  }

  // --- NSFW 内容开关（2026-09-20） ----------------------------------------

  /// 读 NSFW 设置（是否注入那段越狱提示词 + 预览图要不要打码）。
  ///
  /// 真源在后端（`app_settings` 的 `ai.nsfw`）：`enabled` 决定系统提示词里注不注入那一段，
  /// 所以前端**不能**自己存一份 —— 否则会出现"界面说开着、后端其实没注入"。
  Future<AiNsfwSettings> nsfwSettings() async => AiNsfwSettings.fromJson(
    Map<String, dynamic>.from(await _get('/api/ai/nsfw') as Map),
  );

  /// 写 NSFW 设置，返回**生效后**的那份（`effectiveBlur` 由后端算好）。
  Future<AiNsfwSettings> updateNsfwSettings({
    required bool enabled,
    required bool blur,
  }) async => AiNsfwSettings.fromJson(
    Map<String, dynamic>.from(
      await _send('PUT', '/api/ai/nsfw', {'enabled': enabled, 'blur': blur})
          as Map,
    ),
  );

  // --- 模型能力目录（在线更新 / 实测校准，2026-09-23） ----------------------
  //
  // ⚠ **内置模型目录（`/api/ai/builtin/*`）的客户端已删除**：能力预填不再依赖内置目录。
  // 那份冻结副本抄自 `%USERPROFILE%\.dsh\settings.yaml`，而 AGENTS §10 规定
  // "运行期不许依赖 `.dsh`"。后端那两条端点仍在（`server-rs/src/builtin.rs`），
  // 但界面上**没有任何入口**调用它们 —— 能力预填来源是**在线目录 models.dev**（下面三条）。

  /// 能力目录状态（在线目录的新鲜度 + 手工目录条数 + 校准开关）。
  Future<AiCapabilityStatus> capabilityStatus() async =>
      AiCapabilityStatus.fromJson(
        Map<String, dynamic>.from(
          await _get('/api/ai/capabilities/status') as Map,
        ),
      );

  /// 立即从在线数据集（models.dev）刷新能力目录。失败不抛错：返回体里
  /// `lastMessage` 带着如实的原因（旧目录原样保留），界面照常显示。
  Future<AiCapabilityStatus> refreshCapabilityCatalog() async =>
      AiCapabilityStatus.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/capabilities/refresh', const {}) as Map,
        ),
      );

  /// 开/关「实测校准」（校准会发真实请求，默认关）。
  Future<AiCapabilityStatus> setProbeEnabled({required bool enabled}) async =>
      AiCapabilityStatus.fromJson(
        Map<String, dynamic>.from(
          await _send('PUT', '/api/ai/capabilities/probe-toggle', {
            'enabled': enabled,
          }) as Map,
        ),
      );

  /// 校准思考档位：真发极小请求从最高档往下试，把网关实际接受的档位写回。
  /// `providerId` 缺省 = 所有启用的 Provider；`modelId` 缺省 = 该 Provider 全部推理模型。
  Future<AiCapabilityProbeResponse> probeCapabilities({
    String? providerId,
    String? modelId,
  }) async => AiCapabilityProbeResponse.fromJson(
    Map<String, dynamic>.from(
      await _send('POST', '/api/ai/capabilities/probe', {
        'providerId': ?providerId,
        'modelId': ?modelId,
      }) as Map,
    ),
  );

  // --- 附件（M3） --------------------------------------------------------

  /// 上传附件（multipart，字段名 `files`）。
  ///
  /// 传的是**磁盘路径**而不是字节：桌面端 `file_picker` 给的就是路径，
  /// 让 `http` 直接流式读文件，避免把几十 MB 读进 Dart 堆。
  /// 类型由后端按签名判定（AIH-027）：认不出来会被拒，错误消息原样带回界面。
  Future<AiAttachmentUploadResult> uploadAttachments(
    List<({String name, String path})> files,
  ) async {
    final req = http.MultipartRequest('POST', _uri('/api/ai/attachments'))
      ..headers.addAll(_uploadHeaders);
    for (final f in files) {
      req.files.add(
        await http.MultipartFile.fromPath('files', f.path, filename: f.name),
      );
    }
    final streamed = await _client.send(req);
    final res = await http.Response.fromStream(streamed);
    return AiAttachmentUploadResult.fromJson(
      Map<String, dynamic>.from(_decode(res) as Map),
    );
  }

  /// 上传**内存里的字节**（剪贴板里的截图走这条）。
  ///
  /// 剪贴板图片没有对应的已选文件；构造临时路径会多一处清理责任，并违反
  /// AGENTS §13 的落盘约定（内容只存在自身文件夹里）。字节直接进入 multipart，
  /// 落盘由后端负责。
  ///
  /// ⚠ **不传 contentType**：后端以文件签名判定类型（`file_kind`），前端声明的
  /// MIME 只是线索；声明错了反而会撞上"签名与声明不符"那条拒绝。
  Future<AiAttachmentUploadResult> uploadAttachmentBytes({
    required String name,
    required Uint8List bytes,
  }) async {
    final req = http.MultipartRequest('POST', _uri('/api/ai/attachments'))
      ..headers.addAll(_uploadHeaders);
    req.files.add(http.MultipartFile.fromBytes('files', bytes, filename: name));
    final streamed = await _client.send(req);
    final res = await http.Response.fromStream(streamed);
    return AiAttachmentUploadResult.fromJson(
      Map<String, dynamic>.from(_decode(res) as Map),
    );
  }

  /// 缩略图 / 视频预览帧（**同一张接口**）：图片给缩略图，视频给第一帧预览图。
  /// 没有可看的图时后端回 204，界面要退化成文件图标（用 `errorBuilder`）。
  String attachmentThumbUrl(String attachmentId) =>
      '$baseUrl/api/ai/attachments/$attachmentId/thumb';

  /// 原件（点开看大图 / 播视频）。
  String attachmentFileUrl(String attachmentId) =>
      '$baseUrl/api/ai/attachments/$attachmentId/file';

  /// 原件在**磁盘上的绝对路径**（「复制文件」写 `CF_HDROP` 用）。
  ///
  /// 只对**本机后端**有意义（手机 / 连别人的桌面时那条路径不在本机）：
  /// 调用方按 `FileClipboard.supported` 决定要不要给这个菜单项。
  /// 后端分得清两种失败：附件不存在 / 文件不在盘上，`detail` 原样带回来给人看。
  Future<String> attachmentPath(String attachmentId) async {
    final json = await _get('/api/ai/attachments/$attachmentId/path');
    return (Map<String, dynamic>.from(json as Map)['path'] ?? '').toString();
  }

  /// **画廊产物**（不是附件）的缩略图 / 封面地址。
  ///
  /// 这两个必须走画廊的 `/api/media/{id}/...`：附件那两条接口的 id 空间完全不同，
  /// 把媒体 id 塞进附件接口只会 404 —— 界面上就是"生成的产物预览图不可用"。图片走 `thumb`，视频走 `poster`（后端抽第一帧）。
  String mediaThumbUrl(int mediaId) => '$baseUrl/api/media/$mediaId/thumb';
  String mediaPosterUrl(int mediaId) => '$baseUrl/api/media/$mediaId/poster';
  String mediaFileUrl(int mediaId) => '$baseUrl/api/media/$mediaId/file';

  /// 一条画廊产物的元信息。目前用于 Markdown 图片的成人内容标记：
  /// 模型可以在正文里引用旧产物，不能只凭本轮工具结果猜它是否要打码。
  Future<MediaAsset> getMedia(int mediaId) async => MediaAsset.fromJson(
    Map<String, dynamic>.from(await _get('/api/media/$mediaId') as Map),
  );

  /// `Image.network` 拉**媒体缩略图 / 封面**时要带的头。
  ///
  /// 上面那两个地址不带令牌（令牌不进 URL：它会进日志、进截图、进浏览记录），
  /// 所以这两个地址只有在**回环**上能直接打开。手机读的是电脑的后端，闸门开着时
  /// 从局域网上来的请求没有这个头一律 403 —— 2026-11-09 真机上的表现正是
  /// 「回执卡 / 产物卡的缩略图全是破图」，而画廊里的同一张图好好的
  /// （画廊走 `MediaCache` 带令牌下载）。
  Map<String, String> get imageHeaders {
    final token = tokenProvider?.call();
    return {if (token != null && token.isNotEmpty) 'X-ComfyHub-Token': token};
  }

  /// 常规预设（提示词库）—— `@` 菜单点名用。
  ///
  /// 与 `ApiClient.listPrompts` 打同一个端点，但**默认不包含自动捕获的行**：
  /// 预设库只放"手动保存的"，自动捕获的提示词在画廊详情里看得到，不该混进
  /// `@` 菜单让用户以为那是自己的预设。
  Future<Paged<Prompt>> listPrompts({String? q, int size = 50}) async {
    final query = <String, String>{
      'size': '$size',
      'sort': 'newest',
      if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
    };
    final raw = await _get('/api/prompts?${Uri(queryParameters: query).query}');
    return Paged.fromJson(
      Map<String, dynamic>.from(raw as Map),
      (m) => Prompt.fromJson(m),
    );
  }

  /// 本次生成真正入库的提示词 / 工作流原文（"生成的产物"包括生成的工作流）。
  ///
  /// 后端没存过工作流时返回 null（HTTP 204），界面据此说"这次没有工作流"。
  /// 走画廊的 `/api/prompts/{id}/workflow`：与上面那两个媒体地址同一个道理，
  /// **必须用注入进来的 http client**，否则测试里换了假后端这条就测不到
  /// （真实客户端在 widget 测试里一律 400）。
  Future<String?> promptWorkflow(int promptId) async {
    final res = await _client.get(
      _uri('/api/prompts/$promptId/workflow'),
      headers: _headers,
    );
    if (res.statusCode == 204 || res.statusCode == 404) return null;
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AiApiException(res.statusCode, '读取工作流失败（HTTP ${res.statusCode}）');
    }
    return res.body.isEmpty ? null : res.body;
  }

  /// 工作流蓝图 + 接线体检（`POST /api/workflow/blueprint`）。
  ///
  /// 与 `ApiClient.workflowBlueprint` 同一条端点：判据只有后端那一份
  /// （要 ComfyUI 的 `/object_info` 才判得出必填与类型）。
  Future<Map<String, dynamic>> workflowBlueprint(
    String raw, {
    bool diagnose = true,
  }) async => Map<String, dynamic>.from(
    await _send('POST', '/api/workflow/blueprint', {
      'raw': raw,
      'diagnose': diagnose,
    }) as Map,
  );

  /// 读一个**文本附件**（`.json` 工作流）的正文。
  ///
  /// 与 `readWorkflowFile` 的区别：那条走的是**本机 ComfyUI 路径**，这条走附件 id。
  /// 工作台里"点 JSON 附件 → 进蓝图编辑"必须有它 —— 否则只能预览文本。
  Future<String> readAttachmentText(String attachmentId) async {
    final token = tokenProvider?.call();
    final res = await _client.get(
      _uri('/api/ai/attachments/$attachmentId/file'),
      headers: {
        'Accept': 'text/plain, application/json',
        if (token != null && token.isNotEmpty) 'X-ComfyHub-Token': token,
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AiApiException(res.statusCode, '读取附件正文失败（HTTP ${res.statusCode}）');
    }
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  /// 本机 ComfyUI 已保存的工作流文件（「选择现有工作流」用，只读）。
  Future<ComfyWorkflowList> listWorkflowFiles({
    String? q,
    int limit = 50,
  }) async {
    final query = <String, String>{
      'limit': '$limit',
      if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
    };
    final path = '/api/capture/workflows?${Uri(queryParameters: query).query}';
    return ComfyWorkflowList.fromJson(
      Map<String, dynamic>.from(await _get(path) as Map),
    );
  }

  /// 读一份本机工作流的原文（路径准入在后端；前端不拼盘路径）。
  Future<String> readWorkflowFile(String path) async {
    final raw = await _get(
      '/api/capture/workflow?path=${Uri.encodeQueryComponent(path)}',
    );
    final text = (raw is Map) ? raw['raw'] : null;
    if (text is! String) {
      throw AiApiException(0, '后端没有返回工作流原文，$path');
    }
    return text;
  }

  /// 把（改过的）工作流存成一份文件（落点由后端白名单决定）。
  Future<SavedWorkflow> saveWorkflow({
    required String raw,
    String? name,
  }) async => SavedWorkflow.fromJson(
    Map<String, dynamic>.from(
      await _send('POST', '/api/workflow/save', {
        'raw': raw,
        if (name != null && name.isNotEmpty) 'name': name,
      }) as Map,
    ),
  );

  /// 删除还没用进聊天记录的附件（已被引用的会报错，调用方可以忽略）。
  Future<void> deleteAttachment(String attachmentId) async =>
      _send('DELETE', '/api/ai/attachments/$attachmentId');

  /// 附件缓存统计（裁图 / 搜图 / 上传各自占多少）。
  Future<AiAttachmentCacheStats> attachmentCacheStats() async =>
      AiAttachmentCacheStats.fromJson(
        Map<String, dynamic>.from(
          await _get('/api/ai/attachments/stats') as Map,
        ),
      );

  /// 清一次**没被历史引用**的旧附件（被引用的一个都不删；规则在后端）。
  Future<AiAttachmentGcResult> gcAttachmentCache() async =>
      AiAttachmentGcResult.fromJson(
        Map<String, dynamic>.from(
          await _send('POST', '/api/ai/attachments/gc') as Map,
        ),
      );

  // --- 附件预检 ----------------------------------------------------------

  /// 准入预检（**纯计算**，不产生上游请求）。
  ///
  /// 有新式 `attachmentIds` 就只发它 —— 后端以**库里的事实**为准，前端声明只是线索；
  /// 老式 `attachments`（只有名字 / MIME / 文件头）保留给直接构造附件的场景。
  Future<AiPreflightResult> preflight({
    required String providerId,
    required String modelId,
    List<AiAttachment> attachments = const [],
    List<String> attachmentIds = const [],
  }) async => AiPreflightResult.fromJson(
    Map<String, dynamic>.from(
      await _send('POST', '/api/ai/preflight', {
        'providerId': providerId,
        'modelId': modelId,
        if (attachmentIds.isNotEmpty)
          'attachmentIds': attachmentIds
        else
          'attachments': attachments.map((a) => a.toJson()).toList(),
      }) as Map,
    ),
  );

  // --- 会话与消息 --------------------------------------------------------

  Future<List<AiConversation>> listConversations({
    bool includeArchived = false,
  }) async {
    final raw = await _get(
      '/api/ai/conversations${includeArchived ? '?includeArchived=1' : ''}',
    );
    return (raw as List)
        .whereType<Map>()
        .map((e) => AiConversation.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AiConversation> createConversation({
    String? title,
    String? providerId,
    String? modelId,
  }) async => AiConversation.fromJson(
    Map<String, dynamic>.from(
      await _send('POST', '/api/ai/conversations', {
        'title': ?title,
        'providerId': ?providerId,
        'modelId': ?modelId,
      }) as Map,
    ),
  );

  Future<AiConversation> patchConversation(
    String id,
    Map<String, dynamic> body,
  ) async => AiConversation.fromJson(
    Map<String, dynamic>.from(
      await _send('PATCH', '/api/ai/conversations/$id', body) as Map,
    ),
  );

  Future<void> deleteConversation(String id) async =>
      _send('DELETE', '/api/ai/conversations/$id');

  Future<List<AiMessage>> listMessages(String conversationId) async {
    final raw = await _get('/api/ai/conversations/$conversationId/messages');
    return (raw as List)
        .whereType<Map>()
        .map((e) => AiMessage.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 单条消息的**完整**有序块（打开会话时是精简过的，见 `listMessages`）。
  ///
  /// 参数叫 `bodyParts` 而不是"另一个端点"：它就是同一条 GET 的一个视图，
  /// 用户点开某一条旧回复的思考 / 工具结果时才打一次。没被精简的后端会忽略它、
  /// 照样回完整的 parts —— 两边形状因此完全一致。
  Future<List<AiMessagePart>> messageBodyParts(String messageId) async {
    final raw = await _get(
      '/api/ai/messages/${Uri.encodeComponent(messageId)}/body-parts',
    );
    return (raw as List)
        .whereType<Map>()
        .map((e) => AiMessagePart.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AiMessage> appendMessage(
    String conversationId, {
    required String role,
    String text = '',
    String status = 'complete',
    String? modelId,
    List<Map<String, dynamic>> parts = const [],
  }) async => AiMessage.fromJson(
    Map<String, dynamic>.from(
      await _send('POST', '/api/ai/conversations/$conversationId/messages', {
        'role': role,
        'text': text,
        'status': status,
        'modelId': ?modelId,
        'parts': parts,
      }) as Map,
    ),
  );

  // --- Run（AIH-020 / AIH-021 / AIH-022） --------------------------------

  /// 创建 Run：立即返回 runId（后端 202），真正的执行在后台。
  ///
  /// [reasoningEffort] 是思考强度的**等级名**（AIH-056）：`off/minimal/low/medium/high/xhigh/max`
  /// （界面上的「默认」就是 `off`，wire 名保持不动），后端会按模型目录复核——
  /// 模型没声明推理能力、或没声明这一档，就直接拒绝，不会悄悄忽略。
  /// ⚠ 这里传的是**等级名**，不是线上值：真正发给上游的值取模型的 `thinkingEfforts[等级名]`
  /// （`{"max": "4096"}` 这类改名 / 预算就靠这张表）。**传 `null` = 默认**：一个思考字段都不发。
  ///
  /// [attachmentIds] 是这次要发给模型的附件（M3）：**准入判定在创建 Run 之前完成**，
  /// 不通过会直接 400，不会产生任何上游请求（AIH-030）。
  Future<AiRunStart> startRun(
    String conversationId, {
    required String text,
    required String providerId,
    required String modelId,
    String? reasoningEffort,
    List<String> attachmentIds = const [],
    String? retryOfRunId,
    String? displayText,
    List<OutgoingMention> mentions = const [],
    Map<String, List<String>> skillBundles = const {},
  }) async => AiRunStart.fromJson(
    Map<String, dynamic>.from(
      await _send('POST', '/api/ai/conversations/$conversationId/runs', {
        'text': text,
        'providerId': providerId,
        'modelId': modelId,
        'reasoningEffort': ?reasoningEffort,
        if (attachmentIds.isNotEmpty) 'attachmentIds': attachmentIds,
        'retryOfRunId': ?retryOfRunId,
        'displayText': ?displayText,
        if (mentions.isNotEmpty)
          'mentions': [for (final mention in mentions) mention.toJson()],
        if (skillBundles.isNotEmpty)
          'skillBundles': {
            for (final entry in skillBundles.entries)
              entry.key: List<String>.from(entry.value),
          },
      }) as Map,
    ),
  );

  /// 取消一次 Run。
  ///
  /// [afterAction] = true 是**软取消**：模型这一轮说完就收尾，还没执行的工具调用
  /// 不再执行，已经生成的正文不会被截断。界面上的「立即推送排队的提问」用它；
  /// 手机本机 harness 还不认这个参数，那边会退化成立即取消。
  Future<void> cancelRun(String runId, {bool afterAction = false}) async =>
      _send(
        'POST',
        '/api/ai/runs/$runId/cancel${afterAction ? '?mode=after_action' : ''}',
      );

  /// ComfyUI 实时进度：队列状态与最近提交的任务。
  ///
  /// 走的是同一个后端的 `/api/capture/jobs`（不是 `/api/ai/*`），所以用同一个客户端实例、
  /// 同一套错误处理；**不接受任意 URL**，和工具层一样只认应用配置里的 ComfyUI 地址。
  Future<AiComfyJobs> comfyJobs() async => AiComfyJobs.fromJson(
    Map<String, dynamic>.from(await _get('/api/capture/jobs') as Map),
  );

  /// 让 ComfyUI 停掉**正在执行**的那个任务（界面进度卡上的「停止」）。
  ///
  /// 走 `/api/capture/interrupt`，与进度查询同一个后端、同一套地址配置；
  /// 队列里排着的任务不受影响。
  Future<void> interruptComfy() async =>
      _send('POST', '/api/capture/interrupt');

  /// 订阅统一事件流（SSE）。`after` 用于断线续传。
  Stream<AiRunEvent> runEvents(String runId, {int after = 0}) async* {
    final req = http.Request(
      'GET',
      _uri('/api/ai/runs/$runId/events?after=$after'),
    )..headers['Accept'] = 'text/event-stream';
    // 事件流也是这个后端的一个请求：手机带令牌连桌面时才不会被闸门挡在 403
    // （不传 tokenProvider 时这里与以前完全一样，只有 Accept 一个头）
    final token = tokenProvider?.call();
    if (token != null && token.isNotEmpty) {
      req.headers['X-ComfyHub-Token'] = token;
    }
    final res = await _client.send(req);
    if (res.statusCode != 200) {
      final body = await res.stream.bytesToString();
      throw AiApiException(res.statusCode, body.isEmpty ? '事件流连接失败' : body);
    }
    String? event;
    final data = StringBuffer();
    await for (final line
        in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) {
        if (event != null || data.isNotEmpty) {
          Map<String, dynamic> parsed = const {};
          final raw = data.toString().trim();
          if (raw.isNotEmpty && raw != '{}') {
            try {
              final decoded = jsonDecode(raw);
              if (decoded is Map) parsed = Map<String, dynamic>.from(decoded);
            } catch (_) {
              parsed = const {};
            }
          }
          yield AiRunEvent(event ?? 'message', parsed);
        }
        event = null;
        data.clear();
        continue;
      }
      if (line.startsWith(':')) continue;
      if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        if (data.isNotEmpty) data.write('\n');
        data.write(line.substring(5).trimLeft());
      }
    }
  }
}

class AiApiException implements Exception {
  final int statusCode;
  final String message;

  AiApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

/// 状态文件在、但**读不了**（权限 / I/O / JSON 坏）。
///
/// 与"这条会话还没有状态"是两句话：后端回 200 但带 `readError`，这里把它变成异常，
/// 界面画"不可用 + 原因"，绝不画成"还没开始记录"（2026-12-11 审计 P1-2）。
/// `message` 末句会明说"这次没有覆盖它" —— 后端没动那份文件，直接把原话给用户。
class AiSessionStateUnreadable implements Exception {
  final String detail;

  AiSessionStateUnreadable(this.detail);

  @override
  String toString() => detail;
}
