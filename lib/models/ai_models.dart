/// AI 工作台的前端模型（AIH-006 / AIH-010 / AIH-012 / AIH-018 / AIH-019）。
///
/// 注意：这里**没有**任何保存 API Key 的字段 —— 密钥只写不读（AIH-012），
/// 前端能拿到的只有 [AiCredentialStatus]。
library;

import 'dart:convert';

import 'models.dart';

/// 凭据状态：只有"有没有 / 从哪来 / 能不能改"，没有值。
class AiCredentialStatus {
  final bool configured;

  /// `env` / `managed` / `none`（桌面）与 `keystore`（手机本机密钥库）。
  ///
  /// ⚠ `keystore` **只在手机上出现**，而且它绝不能与 `managed` 混为一谈：
  /// 桌面的密钥**不下行**（总纲 §3.3：`ai_providers` 不同步），
  /// 混用会让"桌面配过、手机也能用"的假设成立，而手机上实际没有任何密钥。
  final String source;
  final bool writable;

  const AiCredentialStatus({
    required this.configured,
    required this.source,
    required this.writable,
  });

  static const none = AiCredentialStatus(
    configured: false,
    source: 'none',
    writable: false,
  );

  factory AiCredentialStatus.fromJson(Map<String, dynamic> json) =>
      AiCredentialStatus(
        configured: json['configured'] == true,
        source: (json['source'] ?? 'none').toString(),
        writable: json['writable'] == true,
      );

  String get label => switch (source) {
    'env' => configured ? '已配置（环境变量，只读）' : '未配置（环境变量）',
    'managed' => '已配置',
    'keystore' => '已配置（本机密钥库）',
    _ => '未配置',
  };
}

/// 输入模态。未知即不支持，不猜（AIH-011）。
enum AiModality {
  text('text', '文本'),
  image('image', '图片'),
  video('video', '视频'),
  audio('audio', '音频'),
  document('document', '文档');

  const AiModality(this.wire, this.label);
  final String wire;
  final String label;

  static AiModality? parse(String? wire) {
    for (final m in values) {
      if (m.wire == wire) return m;
    }
    return null;
  }
}

/// 协议：首期三种，不含已淘汰的旧 `/completions`（DEC-002）。
enum AiApi {
  openaiCompletions('openai-completions', 'OpenAI Chat Completions'),
  openaiResponses('openai-responses', 'OpenAI Responses'),
  anthropicMessages('anthropic-messages', 'Anthropic Messages');

  const AiApi(this.wire, this.label);
  final String wire;
  final String label;

  static AiApi? parse(String? wire) {
    for (final a in values) {
      if (a.wire == wire) return a;
    }
    return null;
  }
}

/// 思考强度（AIH-056）。
///
/// "等级"用于界面显示；**可选范围与发送值由模型目录决定**：
/// 模型声明了 `thinkingEfforts` 就只显示其中的等级；没声明推理能力就完全不给选。
///
/// 等级表与 pi-ai / DSH 对齐：`默认 → 极低 → 低 → 中 → 高 → 极高 → 最大`。
/// 前沿模型常常只声明到"极高"（没有 `max`），缺少该档位时选择会被压回"高"。
enum AiReasoningEffort {
  /// 最低档：**不指定思考等级**，交给网关自己决定。
  ///
  /// 由「关闭」改名而来：原名会误示不思考，实际仍取决于网关默认。
  /// 真机核对（本机在用的 command-code-goat 网关）表明这个前提是错的：
  ///
  ///  · 它的 `reasoning_effort` 只认 `low|medium|high|xhigh|max`（报错原文），**没有 off**；
  ///  · `thinking{type:disabled}` / `enable_thinking:false` / `reasoning{enabled:false}` /
  ///    `thinking_budget:0` / `/no_think` / JSON null **全被忽略**，照样返回 reasoning；
  ///  · 不止 DeepSeek：MiMo V2.5、Kimi K2.6、Qwen3.7-Flash、MiniMax M2.5 也在思考。
  ///
  /// 也就是说"关掉思考"在这类网关上**做不到**，叫「关闭」就是承诺一件做不到的事。
  /// 叫「默认」才是真话 —— 我们不发任何思考参数，思考与否由网关决定
  /// （DSH 同一个档位也叫 `Default`）。要真正不思考，只能换一个不思考的模型/网关。
  ///
  /// ⚠ 2026-11-09：真正能关掉的那一类网关现在有单独一档 [disabled]（关闭）。
  /// 这一档仍然是"不发任何参数"，两档不是一回事：**默认 = 让网关决定，关闭 = 发关闭参数**。
  off('off', '默认', hint: '不发思考参数，由网关决定，有的网关（如聚合站）仍会思考'),

  /// 关闭思考：**真的发一个关闭取值**，不是"什么都不发"。
  ///
  /// 此前只有 [off]（空参数），对默认开启思考的网关无法关闭。
  /// 对默认开思考的网关（DeepSeek）等于关不掉。取值来自模型目录里声明的 `off`
  /// （内置规则与老库都这么存）或 `disabled` 键：DeepSeek 是 `none`，落到
  /// `thinking.type=disabled`（completions）或 `reasoning.effort=none`（Responses）。
  /// **模型没声明就不显示**：宁可不给选，也不要发出去被上游 400。
  disabled('disabled', '关闭', hint: '发关闭参数，模型不思考；网关不认时仍可能思考'),
  minimal('minimal', '极低'),
  low('low', '低'),
  medium('medium', '中'),
  high('high', '高'),
  xhigh('xhigh', '极高'),
  max('max', '最大');

  const AiReasoningEffort(this.wire, this.label, {this.hint});

  /// 线上 / 入库用的值。**`off` 这个名字保留**：它是数据库与 API 里的既有取值，
  /// 改它要动历史 Run 与各地图里的 `off` 键，而界面显示的是 [label]「默认」。
  final String wire;
  final String label;

  /// 一档的补充说明（可选）：菜单里当副标题、按钮上当 tooltip。
  final String? hint;

  static AiReasoningEffort? parse(String? wire) {
    for (final e in values) {
      if (e.wire == wire) return e;
    }
    return null;
  }

  /// 默认以外的等级（模型可选的"真的在指定思考强度"的档位）
  bool get isThinking =>
      this != AiReasoningEffort.off && this != AiReasoningEffort.disabled;

  /// 这一档要不要**真的往请求里带值**。
  ///
  /// 只有「默认」不带（什么都不发，由网关决定）；「关闭」是**要带**的 ——
  /// 2026-11-09 之前用 `isThinking` 当这个判据，于是"关闭"永远被当成 null，关不掉。
  bool get sendsParameter => this != AiReasoningEffort.off;
}

/// 网关的思考方言：同一个"高"在 DeepSeek / Qwen / OpenRouter / Z.AI 上落到的字段不同。
enum AiThinkingFormat {
  openai('openai', 'OpenAI 风格（reasoning_effort）'),
  deepseek('deepseek', 'DeepSeek（thinking + reasoning_effort）'),
  qwen('qwen', 'Qwen（enable_thinking + reasoning_effort）'),
  openrouter('openrouter', 'OpenRouter（reasoning.effort）'),
  zai('zai', 'Z.AI（thinking + reasoning_effort）');

  const AiThinkingFormat(this.wire, this.label);
  final String wire;
  final String label;

  static AiThinkingFormat? parse(String? wire) {
    if (wire == null || wire.isEmpty) return null;
    for (final f in values) {
      if (f.wire == wire) return f;
    }
    return null;
  }
}

/// 端点信任级别（AIH-017）。
enum AiEndpointTrust {
  public_('public', '公网（仅 https）'),
  loopback('loopback', '仅本机'),
  privateNetwork('private-network', '局域网'),
  unsafeAny('unsafe-any', '不限制（慎用）');

  const AiEndpointTrust(this.wire, this.label);
  final String wire;
  final String label;

  static AiEndpointTrust parse(String? wire) => values.firstWhere(
    (t) => t.wire == wire,
    orElse: () => AiEndpointTrust.public_,
  );
}

class AiProvider {
  final String id;
  final String displayName;
  final String api;
  final String baseURL;
  final String? credentialRef;
  final String endpointTrust;
  final bool enabled;
  final int revision;
  final AiCredentialStatus credential;

  /// 额外请求头（名称 → 值）：**每一次**向上游发请求都会带上。
  ///
  /// 有的网关在标准鉴权之外还要求固定请求头（OpenCode Go / Zen 的
  /// `x-opencode-session` 就是一例）；这些要求随网关而异，所以名称与值都由用户填。
  final Map<String, String> headers;

  /// 额外查询参数（名称 → 值）：追加在每一次请求的 URL 上。
  ///
  /// Azure OpenAI 的 `api-version` 是这一类；与 [headers] 分开存，互不覆盖。
  final Map<String, String> query;

  const AiProvider({
    required this.id,
    required this.displayName,
    required this.api,
    required this.baseURL,
    required this.credentialRef,
    required this.endpointTrust,
    required this.enabled,
    required this.revision,
    required this.credential,
    this.headers = const {},
    this.query = const {},
  });

  factory AiProvider.fromJson(Map<String, dynamic> json) => AiProvider(
    id: (json['id'] ?? '').toString(),
    displayName: (json['displayName'] ?? json['id'] ?? '').toString(),
    api: (json['api'] ?? '').toString(),
    baseURL: (json['baseURL'] ?? '').toString(),
    credentialRef: json['credentialRef']?.toString(),
    endpointTrust: (json['endpointTrust'] ?? 'public').toString(),
    enabled: json['enabled'] != false,
    revision: (json['revision'] as num?)?.toInt() ?? 1,
    credential: json['credential'] is Map
        ? AiCredentialStatus.fromJson(
            Map<String, dynamic>.from(json['credential'] as Map),
          )
        : AiCredentialStatus.none,
    headers: _stringMap(json['headers']),
    query: _stringMap(json['query']),
  );

  AiApi? get apiEnum => AiApi.parse(api);
  String get apiLabel => apiEnum?.label ?? api;

  /// 落本地缓存用（M6）。`credential` **不进缓存**：它是"这台机器上有没有 key"的
  /// 即时状态，缓存下来的那一刻就可能已经过期了（手机上是本机密钥库说了算）。
  ///
  /// `headers` / `query` **总是写成对象**（空表就写 `{}`）—— 更新接口把"缺省"解释为
  /// "保留原值"，只有显式空对象才能把最后一条删掉。
  Map<String, dynamic> toJson() => {
    'id': id,
    'displayName': displayName,
    'api': api,
    'baseURL': baseURL,
    if (credentialRef != null) 'credentialRef': credentialRef,
    'endpointTrust': endpointTrust,
    'enabled': enabled,
    'revision': revision,
    'headers': headers,
    'query': query,
  };

  /// 只换凭据状态。
  ///
  /// 手机上清单来自**桌面**（`GET /api/ai/providers`），而"这台手机有没有 key"这件事
  /// 只有本机密钥库知道 —— 所以拿到的清单要用本机状态**覆盖** `credential` 再交给界面，
  /// 否则手机上会显示"已配置"，点发送却 401（而界面从头到尾没说过一句实话）。
  AiProvider withCredential(AiCredentialStatus status) => AiProvider(
    id: id,
    displayName: displayName,
    api: api,
    baseURL: baseURL,
    credentialRef: credentialRef,
    endpointTrust: endpointTrust,
    enabled: enabled,
    revision: revision,
    credential: status,
    headers: headers,
    query: query,
  );
}

/// `{"X-Foo":"bar"}` → `Map<String, String>`（读不懂的项一律丢掉，不编值）。
Map<String, String> _stringMap(Object? raw) {
  if (raw is! Map) return const {};
  final out = <String, String>{};
  raw.forEach((key, value) {
    if (key == null || value == null) return;
    if (value is Map || value is List) return;
    out[key.toString()] = value.toString();
  });
  return out;
}

class AiModel {
  final String providerId;
  final String id;
  final String displayName;
  final List<String> inputModalities;
  final Map<String, List<String>> attachmentTransports;
  final List<String> mimeAllowlist;
  final bool tools;
  final bool parallelTools;
  final bool reasoning;

  /// 该模型可选的思考等级（AIH-056）；空 = 不声明，UI 上不给选。
  final Map<String, String> thinkingEfforts;

  /// 网关思考方言：openai / deepseek / qwen / openrouter / zai；null = 按协议默认。
  final String? thinkingFormat;
  final int? contextWindow;
  final int? maxOutputTokens;
  final int? maxAttachmentCount;
  final String capabilitySource;
  final bool enabled;

  const AiModel({
    required this.providerId,
    required this.id,
    required this.displayName,
    this.inputModalities = const [],
    this.attachmentTransports = const {},
    this.mimeAllowlist = const [],
    this.tools = false,
    this.parallelTools = false,
    this.reasoning = false,
    this.thinkingEfforts = const {},
    this.thinkingFormat,
    this.contextWindow,
    this.maxOutputTokens,
    this.maxAttachmentCount,
    this.capabilitySource = 'manual',
    this.enabled = true,
  });

  factory AiModel.fromJson(Map<String, dynamic> json) => AiModel(
    providerId: (json['providerId'] ?? '').toString(),
    id: (json['id'] ?? '').toString(),
    displayName: (json['displayName'] ?? json['id'] ?? '').toString(),
    inputModalities:
        (json['inputModalities'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    attachmentTransports:
        (json['attachmentTransports'] as Map?)?.map(
          (k, v) => MapEntry(
            k.toString(),
            (v as List?)?.map((e) => e.toString()).toList() ?? const <String>[],
          ),
        ) ??
        const {},
    mimeAllowlist:
        (json['mimeAllowlist'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    tools: json['tools'] == true,
    parallelTools: json['parallelTools'] == true,
    reasoning: json['reasoning'] == true,
    thinkingEfforts:
        (json['thinkingEfforts'] as Map?)?.map(
          (k, v) => MapEntry(k.toString(), (v ?? '').toString()),
        ) ??
        const {},
    thinkingFormat: json['thinkingFormat']?.toString(),
    contextWindow: (json['contextWindow'] as num?)?.toInt(),
    maxOutputTokens: (json['maxOutputTokens'] as num?)?.toInt(),
    maxAttachmentCount: (json['maxAttachmentCount'] as num?)?.toInt(),
    capabilitySource: (json['capabilitySource'] ?? 'manual').toString(),
    enabled: json['enabled'] != false,
  );

  /// 落本地缓存用（M6：手机把桌面下发的模型目录存下来，离线时接着用）。
  ///
  /// **键名与后端逐字一致**，所以缓存读回来走的还是 [AiModel.fromJson] 这一条路 ——
  /// 另写一套"缓存格式"就会与后端漂移，而漂移的表现是"离线时能力声明少了几项"
  /// （附件发不出去、工具卡不显示），且没有任何东西会报错。
  Map<String, dynamic> toJson() => {
    'providerId': providerId,
    'id': id,
    'displayName': displayName,
    'inputModalities': inputModalities,
    'attachmentTransports': attachmentTransports,
    'mimeAllowlist': mimeAllowlist,
    'tools': tools,
    'parallelTools': parallelTools,
    'reasoning': reasoning,
    'thinkingEfforts': thinkingEfforts,
    if (thinkingFormat != null) 'thinkingFormat': thinkingFormat,
    if (contextWindow != null) 'contextWindow': contextWindow,
    if (maxOutputTokens != null) 'maxOutputTokens': maxOutputTokens,
    if (maxAttachmentCount != null) 'maxAttachmentCount': maxAttachmentCount,
    'capabilitySource': capabilitySource,
    'enabled': enabled,
  };

  /// 模型选择器上的能力徽标（AIH-048）：只显示能力目录里的声明，不猜测。
  List<AiModality> get modalities =>
      inputModalities.map(AiModality.parse).whereType<AiModality>().toList();

  bool supports(AiModality m) => inputModalities.contains(m.wire);

  /// 该模型能不能调思考强度：必须声明推理能力，且**至少声明了一个具体档位**
  /// （只有「关闭」也算 —— 2026-11-09 起关闭是可以单独声明的能力）。
  bool get supportsReasoningEffort =>
      reasoning &&
      (canDisableThinking ||
          thinkingEfforts.keys.any(
            (k) =>
                k != AiReasoningEffort.off.wire &&
                k != AiReasoningEffort.disabled.wire,
          ));

  /// 目录里声明的「关闭」取值：历史上存在 `off` 键上（内置规则与老库），新写入的用
  /// `disabled` 键；两个都认。**null = 这个模型关不掉思考**，界面上不显示那一档。
  String? get disabledEffortWire =>
      thinkingEfforts[AiReasoningEffort.disabled.wire] ??
      thinkingEfforts[AiReasoningEffort.off.wire];

  bool get canDisableThinking => disabledEffortWire != null;

  /// 可选的思考档位（固定顺序：默认 → 关闭 → 极低 → 低 → 中 → 高 → 极高 → 最大）。
  ///
  /// **「默认」永远可选**：
  /// 它不发任何思考参数、任何网关都成立，所以不要求模型在 `thinkingEfforts` 里声明 `off`
  /// —— 否则不指定思考等级时需先修改模型声明。
  /// **但它不承诺"不会思考"**：网关若默认开思考，它照样会思考（看 [AiReasoningEffort.off]）。
  ///
  /// **「关闭」只在模型声明了关闭取值时出现**（[canDisableThinking]；缺少该档位时
  /// 无法关闭思考）：这一档会发送 `none` / `disabled`，未声明时发送等于依赖网关识别。
  /// 真正的思考档位仍然**只列模型声明过的**，不猜、不降级（AIH-056 第 2 条）。
  List<AiReasoningEffort> get selectableEfforts {
    if (!reasoning) return const [];
    final declared = thinkingEfforts.keys.toSet();
    return [
      AiReasoningEffort.off,
      if (canDisableThinking) AiReasoningEffort.disabled,
      ...AiReasoningEffort.values.where(
        (e) => e.isThinking && declared.contains(e.wire),
      ),
    ];
  }

  /// 该等级的线上表达（网关改名时用于界面显示）。数字表示 Anthropic 的思考预算。
  /// 「关闭」没有自己的键，读的是 `off` / `disabled` 两个历史键（见 [disabledEffortWire]）。
  String? effortWireValue(AiReasoningEffort effort) =>
      effort == AiReasoningEffort.disabled
      ? disabledEffortWire
      : thinkingEfforts[effort.wire];
  AiThinkingFormat? get thinkingFormatEnum =>
      AiThinkingFormat.parse(thinkingFormat);

  /// 能力来源提示：标明该声明来自人工填写还是探测（AIH-011）。
  String get capabilitySourceLabel => switch (capabilitySource) {
    'builtin' => '内置',
    'discovered' => '探测所得',
    'tested' => '已实测',
    _ => '手工声明',
  };
}

/// 连接测试结果（AIH-008）：只有状态与稳定错误码，没有任何凭据内容。
class AiProviderTestResult {
  final bool ok;
  final String? errorCode;
  final String message;
  final int? httpStatus;
  final int? modelCount;

  const AiProviderTestResult({
    required this.ok,
    required this.message,
    this.errorCode,
    this.httpStatus,
    this.modelCount,
  });

  factory AiProviderTestResult.fromJson(Map<String, dynamic> json) =>
      AiProviderTestResult(
        ok: json['ok'] == true,
        errorCode: json['errorCode']?.toString(),
        message: (json['message'] ?? '').toString(),
        httpStatus: (json['httpStatus'] as num?)?.toInt(),
        modelCount: (json['modelCount'] as num?)?.toInt(),
      );

  /// 完整说明：稳定错误码在前，便于报障时对齐。
  String get display => errorCode == null ? message : '[$errorCode] $message';
}

/// 模型发现候选（AIH-009）。
///
/// 能力字段是**预填建议**而非断言：`capabilitySource` 说明判断从哪来
/// （接口声明 / 内置目录 / 未识别），加入前可以修改。
class AiModelCandidate {
  final String id;
  final String displayName;
  final int? contextWindow;
  final int? maxOutputTokens;
  final List<AiModality> modalities;
  final bool tools;
  final bool reasoning;

  /// 预填的思考档位（来自内置目录；接口一般不声明这个）。
  final Map<String, String> thinkingEfforts;

  /// 预填的思考方言；null = 按协议默认。
  final String? thinkingFormat;

  /// discovered / builtin / unknown
  final String capabilitySource;
  final String? capabilityNote;

  const AiModelCandidate({
    required this.id,
    required this.displayName,
    this.contextWindow,
    this.maxOutputTokens,
    this.modalities = const [AiModality.text],
    this.tools = false,
    this.reasoning = false,
    this.thinkingEfforts = const {},
    this.thinkingFormat,
    this.capabilitySource = 'unknown',
    this.capabilityNote,
  });

  factory AiModelCandidate.fromJson(Map<String, dynamic> json) =>
      AiModelCandidate(
        id: (json['id'] ?? '').toString(),
        displayName: (json['displayName'] ?? json['id'] ?? '').toString(),
        contextWindow: (json['contextWindow'] as num?)?.toInt(),
        maxOutputTokens: (json['maxOutputTokens'] as num?)?.toInt(),
        modalities: ((json['modalities'] as List?) ?? const ['text'])
            .map((e) => AiModality.parse(e.toString()))
            .whereType<AiModality>()
            .toList(),
        tools: json['tools'] == true,
        reasoning: json['reasoning'] == true,
        thinkingEfforts:
            (json['thinkingEfforts'] as Map?)?.map(
              (k, v) => MapEntry(k.toString(), (v ?? '').toString()),
            ) ??
            const {},
        thinkingFormat: json['thinkingFormat']?.toString(),
        capabilitySource: (json['capabilitySource'] ?? 'unknown').toString(),
        capabilityNote: json['capabilityNote']?.toString(),
      );

  /// 能力来源的中文标签 —— 必须标明来源。
  String get sourceLabel => switch (capabilitySource) {
    'discovered' => '接口声明',
    'builtin' => '内置目录',
    'tested' => '已实测',
    'manual' => '手工声明',
    _ => '未识别（默认仅文本）',
  };

  bool get sourceIsGuess => capabilitySource == 'builtin';

  String get detail {
    final parts = <String>[];
    if (contextWindow != null) parts.add('上下文 $contextWindow');
    if (maxOutputTokens != null) parts.add('输出上限 $maxOutputTokens');
    return parts.isEmpty ? id : '$id · ${parts.join(' · ')}';
  }

  AiModelCandidate copyWith({List<AiModality>? modalities, bool? tools}) =>
      AiModelCandidate(
        id: id,
        displayName: displayName,
        contextWindow: contextWindow,
        maxOutputTokens: maxOutputTokens,
        modalities: modalities ?? this.modalities,
        tools: tools ?? this.tools,
        reasoning: reasoning,
        capabilitySource: capabilitySource,
        capabilityNote: capabilityNote,
      );
}

class AiDiscoverResult {
  final bool ok;
  final String? errorCode;
  final String message;
  final List<AiModelCandidate> candidates;

  const AiDiscoverResult({
    required this.ok,
    required this.message,
    this.errorCode,
    this.candidates = const [],
  });

  factory AiDiscoverResult.fromJson(Map<String, dynamic> json) =>
      AiDiscoverResult(
        ok: json['ok'] == true,
        errorCode: json['errorCode']?.toString(),
        message: (json['message'] ?? '').toString(),
        candidates:
            (json['candidates'] as List?)
                ?.whereType<Map>()
                .map(
                  (e) =>
                      AiModelCandidate.fromJson(Map<String, dynamic>.from(e)),
                )
                .toList() ??
            const [],
      );

  String get display => errorCode == null ? message : '[$errorCode] $message';
}

/// Run 启动结果（AIH-020）：POST 返回 202 + runId，执行在后台。
class AiRunStart {
  final String runId;
  final String assistantMessageId;
  final String? userMessageId;

  const AiRunStart({
    required this.runId,
    required this.assistantMessageId,
    this.userMessageId,
  });

  factory AiRunStart.fromJson(Map<String, dynamic> json) => AiRunStart(
    runId: (json['runId'] ?? '').toString(),
    assistantMessageId: (json['assistantMessageId'] ?? '').toString(),
    userMessageId: json['userMessageId']?.toString(),
  );
}

/// 统一 Harness 事件（AIH-021）。Flutter 只认这一套，不解析供应商 SSE。
class AiRunEvent {
  final String type;
  final Map<String, dynamic> data;

  const AiRunEvent(this.type, this.data);

  String? get text => data['text']?.toString();
  String? get code => data['code']?.toString();
  String? get message => data['message']?.toString();
  String? get messageId => data['messageId']?.toString();

  /// 工具调用相关（M4）：`tool.*` 事件共用这几个字段。
  String? get callId => data['callId']?.toString();
  String? get toolName => data['name']?.toString();
  String? get arguments => data['arguments']?.toString();

  /// 模型写的一句"为什么调用"（`tool.requested` 里的可选字段，只给界面看）。
  String? get reason => data['reason']?.toString();
  String? get approval => data['approval']?.toString();
  String? get preview => data['preview']?.toString();
  int? get elapsedMs => (data['elapsedMs'] as num?)?.toInt();

  /// 工具轮数（`message.completed` 新增）。
  int? get steps => (data['steps'] as num?)?.toInt();

  /// 这一轮累计的思考正文（`message.completed` 里的 `reasoning`）。
  String? get reasoning => data['reasoning']?.toString();

  /// `message.completed` 的有序 parts（权威）；不是列表就是 null（老后端没有）。
  List<AiMessagePart>? get parts {
    final raw = data['parts'];
    if (raw is! List) return null;
    return raw
        .whereType<Map>()
        .map((e) => AiMessagePart.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  bool get isTerminal =>
      type == 'run.completed' ||
      type == 'run.failed' ||
      type == 'run.cancelled';
}

class AiConversation {
  final String id;
  final String title;
  final String? providerId;
  final String? modelId;
  final bool archived;
  final int messageCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const AiConversation({
    required this.id,
    required this.title,
    this.providerId,
    this.modelId,
    this.archived = false,
    this.messageCount = 0,
    this.createdAt,
    this.updatedAt,
  });

  factory AiConversation.fromJson(Map<String, dynamic> json) => AiConversation(
    id: (json['id'] ?? '').toString(),
    title: (json['title'] ?? '新对话').toString(),
    providerId: json['providerId']?.toString(),
    modelId: json['modelId']?.toString(),
    archived: json['archived'] == true,
    messageCount: (json['messageCount'] as num?)?.toInt() ?? 0,
    // 后端给的是 `Instant.toString()`（UTC，带 Z）；不转本地时区的话，
    // 列表里那个"最近一次对话"时间会整体偏掉一个时差（本机是 +08:00）。
    createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString())
        ?.toLocal(),
    updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString())
        ?.toLocal(),
  );

  /// 最近一次改动（消息 / 标题）。给"在几条空壳之间挑最新的一条"用。
  ///
  /// 列表**排序**不要用它：空壳的 `updated_at` 是"被建出来那一刻"，而列表的规则是
  /// "点哪条哪条到最前、其余不动"（见 `AiWorkspaceStore._placeCurrent`）。
  DateTime? get lastTouched => updatedAt ?? createdAt;

  AiConversation copyWith({
    String? title,
    int? messageCount,
    DateTime? updatedAt,
  }) => AiConversation(
    id: id,
    title: title ?? this.title,
    providerId: providerId,
    modelId: modelId,
    archived: archived,
    messageCount: messageCount ?? this.messageCount,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// 一次请求的 token 用量（AIH-057）。
///
/// 后端已经把各家 `usage` 方言归一化成这四个数，前端**不要再解析供应商字段**。
class AiTokenUsage {
  final int inputTokens;
  final int outputTokens;
  final int cachedTokens;
  final int reasoningTokens;

  const AiTokenUsage({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cachedTokens = 0,
    this.reasoningTokens = 0,
  });

  static const empty = AiTokenUsage();

  factory AiTokenUsage.fromJson(Map<String, dynamic> json) => AiTokenUsage(
    inputTokens: (json['inputTokens'] as num?)?.toInt() ?? 0,
    outputTokens: (json['outputTokens'] as num?)?.toInt() ?? 0,
    cachedTokens: (json['cachedTokens'] as num?)?.toInt() ?? 0,
    reasoningTokens: (json['reasoningTokens'] as num?)?.toInt() ?? 0,
  );

  /// 兼容后端历史数据：某些老消息的 `usage` 还是供应商原始对象（OpenAI/Anthropic 两种方言）。
  factory AiTokenUsage.fromRaw(Object? raw) {
    final map = raw is Map ? Map<String, dynamic>.from(raw) : null;
    if (map == null) return empty;
    int pick(List<String> keys) {
      for (final k in keys) {
        final v = map[k];
        if (v is num) return v.toInt();
        if (v is String) {
          final n = int.tryParse(v);
          if (n != null) return n;
        }
      }
      return 0;
    }

    int nested(String parent, String key) {
      final child = map[parent];
      if (child is Map) {
        final v = child[key];
        if (v is num) return v.toInt();
      }
      return 0;
    }

    var input = pick(['inputTokens', 'prompt_tokens', 'input_tokens']);
    final output = pick(['outputTokens', 'completion_tokens', 'output_tokens']);
    if (input == 0 && output == 0) {
      input = pick(['total_tokens', 'totalTokens']);
    }
    return AiTokenUsage(
      inputTokens: input,
      outputTokens: output,
      cachedTokens: [
        nested('prompt_tokens_details', 'cached_tokens'),
        nested('input_tokens_details', 'cached_tokens'),
        pick(['cachedTokens']),
      ].reduce((a, b) => a > b ? a : b),
      reasoningTokens: [
        nested('completion_tokens_details', 'reasoning_tokens'),
        pick(['reasoningTokens']),
      ].reduce((a, b) => a > b ? a : b),
    );
  }

  int get totalTokens => inputTokens + outputTokens;

  bool get isEmpty =>
      totalTokens == 0 && cachedTokens == 0 && reasoningTokens == 0;

  /// `↑1.2k ↓340` —— 输入/输出，聊天里最常看的一对。
  String get shortLabel => '↑${compact(inputTokens)} ↓${compact(outputTokens)}';

  String get detailLabel {
    final parts = <String>['输入 $inputTokens', '输出 $outputTokens'];
    if (cachedTokens > 0) parts.add('缓存命中 $cachedTokens');
    if (reasoningTokens > 0) parts.add('思考 $reasoningTokens');
    parts.add('合计 $totalTokens');
    return parts.join(' · ');
  }

  /// 大数字压缩成 `1.2K` / `15K` / `2.5M` / `1.1B`，聊天里不占地方。
  ///
  /// **单位逐级上台阶 K → M → B**：token 用量数值过大时切换 K/M/B 单位。
  /// 旧实现只有 `k` 一档，`1_500_000` 会写成 **`1500k`** —— 四位数仍带单位，
  /// 比不压缩更长。
  ///
  /// 小数位口径沿用老实现：**换算后整数位不到两位才留一位小数**（`1.2K` / `15K`），
  /// 正好整数的尾巴（`2.0K`）去掉，别写成 `2.0K` 白占一个字。
  static String compact(int n) {
    final abs = n.abs();
    final (double scaled, String unit) = abs < 1000
        ? (n.toDouble(), '')
        : abs < 1000000
        ? (n / 1000, 'K')
        : abs < 1000000000
        ? (n / 1000000, 'M')
        : (n / 1000000000, 'B');
    if (unit.isEmpty) return '$n';
    final digits = scaled.abs() < 10
        ? scaled.toStringAsFixed(1)
        : scaled.toStringAsFixed(0);
    final trimmed = digits.endsWith('.0')
        ? digits.substring(0, digits.length - 2)
        : digits;
    return '$trimmed$unit';
  }

  /// 精确整数分组：`868,213`（用量详情里的未缩写数字）。
  static String exact(int n) {
    final digits = n.abs().toString();
    final groups = <String>[];
    for (var end = digits.length; end > 0; end -= 3) {
      groups.insert(0, digits.substring(end - 3 < 0 ? 0 : end - 3, end));
    }
    return '${n < 0 ? '-' : ''}${groups.join(',')}';
  }

  /// 缓存命中率，整数百分比；部分命中不四舍五入成 100%。
  ///
  /// [cached] 与 [input] 都是归一化后的口径：`input` 含缓存读取。
  static String? cacheHitPercent(int cached, int input) {
    if (input <= 0) return null;
    final hit = cached < 0 ? 0 : (cached > input ? input : cached);
    if (hit == input) return '100';
    final exact = hit * 100 / input;
    if (exact < 99.5) return exact.round().toString();
    var decimals = 1;
    while (decimals <= 6) {
      final text = exact.toStringAsFixed(decimals);
      if (double.parse(text) < 100) {
        var trimmed = text.replaceFirst(RegExp(r'0+$'), '');
        if (trimmed.endsWith('.')) {
          trimmed = trimmed.substring(0, trimmed.length - 1);
        }
        return trimmed;
      }
      decimals++;
    }
    return '99.9';
  }
}

/// 一个 Run 内已完成节点的累计统计（`stats.updated`）。
///
/// 字段全部由后端实测：`steps` 是已完成的模型节点数，耗时不含审批等待；
/// `contextTokens` 取最近一步的输入 token（不是多轮累加），因此能直接和
/// `contextWindow` 算出上下文占用比例。
class AiRunStats {
  final int steps;
  final int llmMs;
  final int toolMs;
  final int ttftMs;
  final int ttftSteps;
  final int decodeMs;
  final int decodeTokens;
  final int elapsedMs;
  final int? contextTokens;
  final int? contextWindow;

  const AiRunStats({
    this.steps = 0,
    this.llmMs = 0,
    this.toolMs = 0,
    this.ttftMs = 0,
    this.ttftSteps = 0,
    this.decodeMs = 0,
    this.decodeTokens = 0,
    this.elapsedMs = 0,
    this.contextTokens,
    this.contextWindow,
  });

  static const empty = AiRunStats();

  factory AiRunStats.fromJson(Map<String, dynamic> json) {
    int read(String key) => (json[key] as num?)?.toInt() ?? 0;
    return AiRunStats(
      steps: read('steps'),
      llmMs: read('llmMs'),
      toolMs: read('toolMs'),
      ttftMs: read('ttftMs'),
      ttftSteps: read('ttftSteps'),
      decodeMs: read('decodeMs'),
      decodeTokens: read('decodeTokens'),
      elapsedMs: read('elapsedMs'),
      contextTokens: (json['contextTokens'] as num?)?.toInt(),
      contextWindow: (json['contextWindow'] as num?)?.toInt(),
    );
  }

  double? get tokensPerSecond =>
      decodeMs > 0 && decodeTokens > 0 ? decodeTokens * 1000 / decodeMs : null;

  int? get averageTtftMs => ttftSteps > 0 ? (ttftMs / ttftSteps).round() : null;

  int? get contextPercent {
    final used = contextTokens;
    final window = contextWindow;
    if (used == null || window == null || window <= 0) return null;
    final percent = (used * 100 / window).round();
    return percent < 0 ? 0 : (percent > 100 ? 100 : percent);
  }
}

/// 会话级的 token 汇总（AIH-057）：列表里一眼看出"这个对话花了多少"。
class AiUsageSummary {
  final int inputTokens;
  final int outputTokens;
  final int cachedTokens;
  final int reasoningTokens;

  /// 带 usage 的助手回复条数（不是上游请求次数：一次回复里的工具循环会发多次请求）。
  final int replies;

  /// 已完成至少一个模型节点的对话轮数（一条助手回复算一轮）。
  final int turns;

  /// 各条回复里已完成模型节点数之和。
  final int steps;
  final int llmMs;
  final int toolMs;
  final int ttftMs;
  final int ttftSteps;
  final int decodeMs;
  final int decodeTokens;
  final int? contextTokens;
  final int? contextWindow;

  const AiUsageSummary({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cachedTokens = 0,
    this.reasoningTokens = 0,
    this.replies = 0,
    this.turns = 0,
    this.steps = 0,
    this.llmMs = 0,
    this.toolMs = 0,
    this.ttftMs = 0,
    this.ttftSteps = 0,
    this.decodeMs = 0,
    this.decodeTokens = 0,
    this.contextTokens,
    this.contextWindow,
  });

  static const empty = AiUsageSummary();

  int get totalTokens => inputTokens + outputTokens;

  bool get isEmpty => replies == 0 && steps == 0;

  /// 未命中缓存的输入（后端 `inputTokens` 已包含 `cachedTokens`）。
  int get uncachedInputTokens {
    final value = inputTokens - cacheReadTokens;
    return value < 0 ? 0 : value;
  }

  int get cacheReadTokens {
    final value = cachedTokens;
    if (value < 0) return 0;
    return value > inputTokens ? inputTokens : value;
  }

  String? get cacheHitPercent =>
      AiTokenUsage.cacheHitPercent(cacheReadTokens, inputTokens);

  double? get tokensPerSecond =>
      decodeMs > 0 && decodeTokens > 0 ? decodeTokens * 1000 / decodeMs : null;

  int? get averageTtftMs => ttftSteps > 0 ? (ttftMs / ttftSteps).round() : null;

  int? get contextPercent {
    final used = contextTokens;
    final window = contextWindow;
    if (used == null || window == null || window <= 0) return null;
    final percent = (used * 100 / window).round();
    return percent < 0 ? 0 : (percent > 100 ? 100 : percent);
  }

  /// 把一个会话里的消息用量加起来；没有 usage 的消息不计入 requests。
  factory AiUsageSummary.of(Iterable<AiMessage> messages) {
    var input = 0,
        output = 0,
        cached = 0,
        reasoning = 0,
        replies = 0,
        turns = 0,
        steps = 0,
        llmMs = 0,
        toolMs = 0,
        ttftMs = 0,
        ttftSteps = 0,
        decodeMs = 0,
        decodeTokens = 0;
    int? contextTokens;
    int? contextWindow;
    for (final m in messages) {
      if (m.isUser) continue;
      final u = m.usage;
      final hasUsage = u != null && !u.isEmpty;
      final stats = m.runStats;
      if (!hasUsage && stats == null) continue;
      turns++;
      if (hasUsage) {
        input += u.inputTokens;
        output += u.outputTokens;
        cached += u.cachedTokens;
        reasoning += u.reasoningTokens;
        replies++;
      }
      if (stats != null) {
        steps += stats.steps > 0 ? stats.steps : 1;
        llmMs += stats.llmMs;
        toolMs += stats.toolMs;
        ttftMs += stats.ttftMs;
        ttftSteps += stats.ttftSteps;
        decodeMs += stats.decodeMs;
        decodeTokens += stats.decodeTokens;
        contextTokens = stats.contextTokens;
        contextWindow = stats.contextWindow;
      } else {
        // 旧消息没有节点统计：每条带用量的回复至少算一步，不能显示 0 步。
        steps += 1;
      }
    }
    return AiUsageSummary(
      inputTokens: input,
      outputTokens: output,
      cachedTokens: cached,
      reasoningTokens: reasoning,
      replies: replies,
      turns: turns,
      steps: steps,
      llmMs: llmMs,
      toolMs: toolMs,
      ttftMs: ttftMs,
      ttftSteps: ttftSteps,
      decodeMs: decodeMs,
      decodeTokens: decodeTokens,
      contextTokens: contextTokens,
      contextWindow: contextWindow,
    );
  }

  /// `3 条回复 · ↑12.4k ↓3.1k · 合计 15.5k`
  String get label {
    if (replies == 0) return '本对话暂无 token 统计';
    final buf = StringBuffer(
      '$replies 条回复 · ↑${AiTokenUsage.compact(inputTokens)} '
      '↓${AiTokenUsage.compact(outputTokens)} · 合计 ${AiTokenUsage.compact(totalTokens)}',
    );
    if (cachedTokens > 0) {
      buf.write(' · 缓存命中 ${AiTokenUsage.compact(cachedTokens)}');
    }
    return buf.toString();
  }
}

/// 有序消息块（AIH-019）：正文、附件、工具调用、工具结果各占一块。
class AiMessagePart {
  final String type;
  final String? text;
  final String? attachmentId;
  final String? toolCallId;
  final Map<String, dynamic>? payload;

  /// `jsonPayload` 解码后的**原文**（Map 或 List 都可能是）。
  ///
  /// 为什么不能只看 [payload]：手机 harness 在一个"多工具轮次"里把**全部调用**
  /// 塞进同一个 `tool_call` 块（`[{id,name}, …]`），而 `payload` 只收 Map ——
  /// 于是那一块永远解不出名字，界面上就是两张「未知工具 · 失败」的空卡
  /// （2026-11-09 真机，MOSS 那轮同时调了 `load_skill` + `list_skills`）。
  /// 见 [AiToolCallState.listFromParts]：数组形状在那里被展开成多张卡。
  final Object? rawPayload;

  /// 后端只给了这一块的**位置**（类型与次序），内容要用户点开时才去取。
  ///
  /// 打开会话时后几条消息给全，更早的只给占位（见 [AiMessage.partsTotal]）：
  /// 占位块照常参与"按流顺序排版"—— 思考 / 正文 / 工具卡的位置因此完全正确，
  /// 只有内容缺着；气泡一进视口就由 `AiWorkspaceStore.loadFullBody` 自动补齐。
  /// 这也是内存版的 [AiMessagePart] 与"从库读回的那一份"之间唯一的差别，
  /// 所以取回正文之后这块要补上真内容（不能留着一个占位）。
  final bool truncated;

  const AiMessagePart({
    required this.type,
    this.text,
    this.attachmentId,
    this.toolCallId,
    this.payload,
    this.rawPayload,
    this.truncated = false,
  });

  factory AiMessagePart.fromJson(Map<String, dynamic> json) => AiMessagePart(
    type: (json['type'] ?? 'text').toString(),
    text: json['text']?.toString(),
    attachmentId: json['attachmentId']?.toString(),
    toolCallId: json['toolCallId']?.toString(),
    // `jsonPayload` 有**两种来路**，必须都认：
    // ① 桌面后端（Kotlin/JSON 对象）→ 直接就是 Map；
    // ② 手机桥（`MethodChannel` 的字符串载荷）→ 是一段 JSON 文本。
    // 只认 Map 的话，手机上每条 `tool_call` 的 `payload` 都是 null，
    // 表现是**工具卡上的工具名与参数永远空着**（正文还在，所以看着像"只是没显示全"）。
    payload: _payloadOf(json['jsonPayload']),
    rawPayload: _decodePayload(json['jsonPayload']),
  );

  static Object? _decodePayload(Object? raw) {
    if (raw is Map || raw is List) return raw;
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        return jsonDecode(raw);
      } catch (_) {
        // 坏 payload 不能影响整条消息的解析
      }
    }
    return null;
  }

  static Map<String, dynamic>? _payloadOf(Object? raw) {
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {
        // 坏 payload 不能影响整条消息的解析
      }
    }
    return null;
  }

  /// `tool_call` 部分里模型给的工具名（其它类型返回 null）。
  String? get toolName {
    if (type != 'tool_call') return null;
    final map = payload;
    return map == null ? null : map['name']?.toString();
  }

  /// `tool_call` 部分里模型给的参数（JSON 文本，原样展示，前端不解析）。
  String? get toolArguments {
    if (type != 'tool_call') return null;
    final map = payload;
    return map == null ? null : map['arguments']?.toString();
  }
}

/// 六个**固定环节名**（与后端 `server-rs/src/step_mark.rs` 的 `PHASES` 逐字一致）。
///
/// 系统提示第 21 条只让模型用这六个；后端摘标记时也只认这六个（枚举外的名字会被摘掉、
/// 但**不记环节**）。这里再列一份是为了**手机端**：手机 harness 是本地跑模型的，
/// 后端那条摘取链路不在它前面 —— 不兜这一下，`[步骤]正在查资料[/步骤]` 就会原样显示在手机上。
const List<String> kStepPhases = [
  '正在分析请求',
  '正在查资料',
  '正在读文件',
  '正在生成图片',
  '正在写文件',
  '正在收尾',
];

/// 摘掉正文里的环节标记（`[步骤]正在查资料[/步骤]`）。
///
/// **只摘"名字恰好是那六个"的**：别的方括号文本（`[1]`、代码块里的 `[步骤]xxx`）一个字都不动
/// —— 与后端的"绝不吞内容"同一条纪律。桌面后端已经摘过一遍，这里是个幂等的兜底。
String stripStepMarkers(String text) {
  if (text.isEmpty || !text.contains('[步骤]')) return text;
  final pattern = RegExp(
    r'\[步骤\]\s*(' + kStepPhases.join('|') + r')\s*\[/步骤\]',
  );
  return text.replaceAll(pattern, '');
}

/// 一条助手消息里**按流顺序**排好的一段内容：思考段 / 正文段 / 环节段。
///
/// 为什么需要它：工具循环会让一次回复变成
/// `思考 → 正文 → 工具 → 思考 → 正文 …`，而人想看到的就是这个顺序。
/// 后端给的 `parts` 已经是权威的有序块，这里只是把**相邻的同类块合并**成段，
/// 免得一个气泡里冒出十几个碎段。
///
/// `step` 段的 `text` 是**环节名**（后端从 `[步骤]…[/步骤]` 里摘的，
/// 只可能是那六个之一）：界面按它把这一环节里的工具卡折进一组。
class AiMessageSegment {
  /// reasoning / text / step（工具卡的位置占位是 `tool_call`，`text` 是 callId）
  final String type;
  final String text;

  const AiMessageSegment(this.type, this.text);

  bool get isReasoning => type == 'reasoning';

  /// 关键步骤（环节）段：`text` 是环节名。
  bool get isStep => type == 'step';

  /// 从有序块还原成段（相邻同类合并）。没有 parts 时返回空列表，调用方回退到实时状态。
  static List<AiMessageSegment> fromParts(List<AiMessagePart> parts) {
    final out = <AiMessageSegment>[];
    for (final p in parts) {
      if (p.type != 'reasoning' && p.type != 'text' && p.type != 'step') {
        continue;
      }
      final text = p.text ?? '';
      if (text.isEmpty) continue;
      // ⚠ 环节段**不合并**（哪怕相邻同名）：分不清"一个环节里的两段操作"与"两个环节"
      // —— 与实时段那边 `_appendLiveStep` 同一条纪律。
      if (p.type == 'step') {
        out.add(AiMessageSegment('step', text));
        continue;
      }
      if (out.isNotEmpty && out.last.type == p.type) {
        out[out.length - 1] = AiMessageSegment(p.type, out.last.text + text);
      } else {
        out.add(AiMessageSegment(p.type, text));
      }
    }
    return out;
  }

  /// 反过来：把段落列表拼回有序块（测试与排错时用）。
  static List<AiMessagePart> toParts(List<AiMessageSegment> segments) => [
    for (final s in segments) AiMessagePart(type: s.type, text: s.text),
  ];
}

class AiMessage {
  final String id;
  final String conversationId;
  final int seq;
  final String role; // user / assistant / tool / system_note
  final String status;
  final String text;
  final String? modelId;
  final List<AiMessagePart> parts;

  /// token 用量（AIH-057）：只对助手消息有值；老数据可能是供应商原始对象，已兼容解析。
  final AiTokenUsage? usage;

  /// 本条回复的节点累计统计（`stats.updated` / 消息历史里的 `stats`）。
  final AiRunStats? runStats;

  /// 本消息实际使用的思考强度（AIH-056），来自 `message.completed` 事件。
  final String? reasoningEffort;

  /// 这一轮**为什么失败**（只有 `status == 'failed'` 时才可能有）。
  ///
  /// 真源是后端 `ai_runs.error_code` / `error_message`，由
  /// `GET /api/ai/conversations/{id}/messages` 挂在消息上。界面把它画在**气泡里**、
  /// 与「重试」同一行 —— 不再作为一条关不掉的横幅挂在输入框上方（2026-11-18 用户要求）。
  final AiReplyFailure? failure;

  /// 这条消息**真实**有序块的条数（`parts` 被精简时它才是真值）。
  ///
  /// 打开一次会话时只把最后几条消息的有序块取全了（思考好几万字、工具结果
  /// 两三万字，20 多条消息就是近 1MB）：更早的助手消息只拿回正文与块的位置。
  /// 那时 `parts` 里只有 `count` 个占位块 —— 位置对了、内容在气泡进入视口时
  /// 自动去取（`AiWorkspaceStore.loadFullBody`）。
  ///
  /// 为 null 表示 `parts` 就是全部（老后端 / 手机本地库都走这条路）。
  final int? partsTotal;

  const AiMessage({
    required this.id,
    required this.conversationId,
    required this.seq,
    required this.role,
    required this.status,
    required this.text,
    this.modelId,
    this.parts = const [],
    this.usage,
    this.runStats,
    this.reasoningEffort,
    this.failure,
    this.partsTotal,
  });

  factory AiMessage.fromJson(Map<String, dynamic> json) => AiMessage(
    id: (json['id'] ?? '').toString(),
    conversationId: (json['conversationId'] ?? '').toString(),
    seq: (json['seq'] as num?)?.toInt() ?? 0,
    role: (json['role'] ?? 'assistant').toString(),
    status: (json['status'] ?? 'complete').toString(),
    text: (json['text'] ?? '').toString(),
    modelId: json['modelId']?.toString(),
    parts:
        (json['parts'] as List?)
            ?.whereType<Map>()
            .map((e) => AiMessagePart.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const [],
    usage: json['usage'] == null ? null : AiTokenUsage.fromRaw(json['usage']),
    runStats: json['stats'] is Map
        ? AiRunStats.fromJson(Map<String, dynamic>.from(json['stats'] as Map))
        : null,
    reasoningEffort: json['reasoningEffort']?.toString(),
    failure: json['failure'] is Map
        ? AiReplyFailure.fromJson(
            Map<String, dynamic>.from(json['failure'] as Map),
          )
        : null,
    // 只有后端真的精简过时才会带这个键（见 `server-rs` 的 `list_messages`）
    partsTotal: (json['partsTotal'] as num?)?.toInt(),
  );

  AiMessage copyWith({
    String? text,
    String? status,
    AiTokenUsage? usage,
    AiRunStats? runStats,
    String? reasoningEffort,
    List<AiMessagePart>? parts,
    AiReplyFailure? failure,
    int? partsTotal,
  }) => AiMessage(
    id: id,
    conversationId: conversationId,
    seq: seq,
    role: role,
    status: status ?? this.status,
    text: text ?? this.text,
    modelId: modelId,
    parts: parts ?? this.parts,
    usage: usage ?? this.usage,
    runStats: runStats ?? this.runStats,
    reasoningEffort: reasoningEffort ?? this.reasoningEffort,
    failure: failure ?? this.failure,
    // `partsTotal` **不跟着 `parts` 走**：
    //   · 不给（null）= 原样保留 —— 流式过程中 `_overlayInflight` / `_reloadMessages`
    //     只换正文、不动"这一条本来是精简的"这件事；
    //   · 给了 `partsTotal: null` 才是显式清掉（调用方确认这份 `parts` 就是完整的）。
    partsTotal: partsTotal ?? this.partsTotal,
  );

  /// 有序块是否被精简过（正文 / 思考 / 工具卡都还在 `parts` 里，只是只剩占位）。
  ///
  /// 两条判据取"或"：
  ///   ① 后端报的真实块数比给的多（`partsTotal`）；
  ///   ② 块里带着"我只给了占位"的标记（[AiMessagePart.truncated]）。
  /// ② 是必需的兜底：只由后端填的 `partsTotal` 在**从库里重读回来的那一份**上
  /// （其它设备同步 / 本地 harness / 解析后重建的副本）可能不存在，而占位块里那
  /// 三个标记是跟着块一起回来的。只看 ① 的话，那种消息的「展开全文」会直接消失
  /// —— 用户没处点，静默少掉思考与工具输出。
  ///
  /// ⚠ 取回完整正文之后**不要**把它连同 `partsTotal` 一起置空：这一条"本来是精简的"
  /// 要一直成立（展开与否由 `AiMessageStore.bodyLoaded` 另外记）。
  ///
  /// ③ 再兜一层：所有 `text` 块拼起来**比 `message.text` 短**，说明正文块被截过。
  ///    这一条不依赖后端把 `partsTotal` 带齐（别的设备同步 / 旧后端 / 解析后重建的
  ///    副本都可能丢这个键），也不会把完整正文误判成精简 —— 后端写库时两者始终
  ///    是同一份正文（真库 973 条助手消息逐条核对过，长度全等）。
  bool get bodyTruncated {
    // 请求消息的 `parts` 后端从不精简（见 `conversations::truncate_older_bodies`）。
    // 而带卡片 / 预设的请求消息，`message.text` 是「卡片正文 + 输入正文」（给模型的完整
    // 那份），`parts` 里的 `text` 块只放界面显示的输入正文（`displayText`）—— 两者
    // 本来就不等长。下面第 ③ 条拿它们比长度，会把每条带卡的消息都误判成"正文被截过"：
    // 气泡里因此冒出「展开全文」，还会回退成把整份 `message.text`（含卡正文）直接铺出来。
    if (isUser) return false;
    if ((partsTotal ?? parts.length) > parts.length) return true;
    if (parts.any((p) => p.truncated)) return true;
    if (parts.isEmpty || text.isEmpty) return false;
    final textParts = parts.where((p) => p.type == 'text');
    if (textParts.isEmpty) return false;
    final textInParts = textParts.fold<int>(
      0,
      (sum, p) => sum + (p.text?.length ?? 0),
    );
    return textInParts < text.length;
  }

  bool get isUser => role == 'user';
}

/// 一条失败回复的原因（消息 DTO 的 `failure`）。
///
/// 形状与 `run.failed` 事件的两个键一致：`code`（稳定错误码）+ `message`（人话）。
/// 两者都可能缺：老后端只给一句"运行失败"，本机 harness 也可能只给码。
class AiReplyFailure {
  final String? code;
  final String message;

  const AiReplyFailure({this.code, this.message = ''});

  factory AiReplyFailure.fromJson(Map<String, dynamic> json) => AiReplyFailure(
    code: json['code']?.toString(),
    message: (json['message'] ?? '').toString(),
  );

  /// 界面上那一句：有人话就带码显示，只有码就说清"原因没上报"，
  /// 两样都没有也得说一句 —— 不许把失败画成一句没有信息量的空话。
  String get display {
    if (message.trim().isNotEmpty) {
      return code == null || code!.isEmpty ? message : '[$code] $message';
    }
    if (code != null && code!.isNotEmpty) return '这一轮失败了（$code），没有更具体的原因。';
    return '这一轮失败了，没有上报原因。';
  }
}

/// 画廊产物的界面称呼：标题优先，其次原始文件名，最后退回 media id。
///
/// 名字可能被用户写成很长一段或多行，压成一行并限长，避免 mention 名字超限。
String galleryMediaMentionName(MediaAsset media) {
  String clean(String value) => value.trim().replaceAll(RegExp(r'\s+'), ' ');
  var name = clean(media.title);
  if (name.isEmpty) name = clean(media.originalName);
  if (name.isEmpty) name = '#${media.id}';
  final runes = name.runes.toList();
  if (runes.length <= 200) return name;
  return '${String.fromCharCodes(runes.take(199))}…';
}

/// 画廊产物的发送时快照（界面弹窗只读，模型侧的正式版本由桌面后端从库里重建）。
Map<String, dynamic> galleryMediaMentionSnapshot(MediaAsset media) => {
  'id': media.id,
  'kind': media.kind.wire,
  'title': media.title,
  'originalName': media.originalName,
  'width': media.width,
  'height': media.height,
  'nsfw': media.nsfw,
};

/// 画廊产物 mention 的默认正文块（手机本机 harness 直接用这一份；桌面由后端现查库）。
String galleryMediaMentionModelText(MediaAsset media) {
  final name = galleryMediaMentionName(media);
  final size = media.width != null && media.height != null
      ? ' · ${media.width}×${media.height}'
      : '';
  final buffer = StringBuffer('[GALLERY MEDIA]\n')
    ..writeln('$name（mediaId=${media.id}）')
    ..writeln('类型：${media.kind.label}$size')
    ..writeln('[引用来源] 用户从画廊明确引用的已登记产物。')
    ..write('[使用要求] 需要核对画面时先查看这一条；看不到画面就不要凭文件名编内容。');
  return buffer.toString();
}

/// 发送消息时附带的一张卡 / 一个技能 / 一条画廊产物（只在 `POST .../runs` 与消息 parts 中出现）。
///
/// 携带 snapshot：卡和技能可能在下次打开会话前被修改，快照用于核对发送时的版本。
class OutgoingMention {
  const OutgoingMention({
    required this.kind,
    required this.name,
    this.modelText,
    this.snapshot,
  });

  /// character_card / style_card / regular_preset / gallery_media / skill
  final String kind;
  final String name;

  /// 给模型看的那段原文（卡正文块）；技能不需要，后端现读磁盘。
  final String? modelText;

  /// 发送那一刻的卡片快照（界面弹窗用）。
  final Map<String, dynamic>? snapshot;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'name': name,
    if (modelText != null) 'modelText': modelText,
    if (snapshot != null) 'snapshot': snapshot,
  };
}

/// 一条要发送的消息：给模型的正文 + 界面显示的正文 + 卡片/技能引用。
class OutgoingMessage {
  const OutgoingMessage({
    required this.text,
    required this.displayText,
    this.mentions = const [],
  });

  const OutgoingMessage.plain(this.text)
    : displayText = text,
      mentions = const [];

  /// 给模型的完整正文（含卡片块）。
  final String text;

  /// 界面显示的正文（不含卡片块，也不含 `/技能` 标记）。
  final String displayText;

  final List<OutgoingMention> mentions;
}

/// 附件（AIH-029 / M3）：准入结论由后端 preflight 给出，前端不自行放行。
///
/// 上传成功后后端会返回 `id`：界面靠它取**缩略图 / 视频预览帧**
/// （`GET /api/ai/attachments/{id}/thumb`），发送时也只传 id —— 文件在后端手里，
/// 前端不再需要把字节读进内存。
class AiAttachment {
  /// 后端附件 id；还没上传成功时为 null（本地占位 / 老用例直接构造）
  final String? id;
  final String name;

  /// image / video / audio / document / text（真源是后端的签名判定，AIH-027）
  final String? modality;
  final String mimeType;
  final int sizeBytes;

  /// 图片像素尺寸（后端探测；非图片为 null）
  final int? width;
  final int? height;

  /// **手机本机**那份文件的路径（桌面端恒 null）。
  ///
  /// 为什么后端 DTO 里没有它：附件真源在桌面，后端只需要 id。但手机上的 Run 由
  /// **本机 Kotlin harness** 执行，它拿不到桌面的 HTTP 文件地址（离线时更拿不到）；
  /// 要让 r2i 的参考图真的进模型，必须把用户选中时的本机路径一起带过去。
  /// 草稿会保存它（同一台手机上重开 App 仍可用）；文件被系统清掉时由发送前检查拦住。
  final String? localPath;

  const AiAttachment({
    this.id,
    required this.name,
    required this.modality,
    required this.mimeType,
    required this.sizeBytes,
    this.width,
    this.height,
    this.localPath,
  });

  /// 后端 `AiAttachmentDto` → 前端模型。
  factory AiAttachment.fromJson(Map<String, dynamic> json) => AiAttachment(
    id: json['id']?.toString(),
    name: (json['name'] ?? '附件').toString(),
    modality: json['modality']?.toString(),
    mimeType: (json['mimeType'] ?? 'application/octet-stream').toString(),
    sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
    width: (json['width'] as num?)?.toInt(),
    height: (json['height'] as num?)?.toInt(),
    localPath: json['localPath']?.toString(),
  );

  /// 预检用的"线索"（后端有 id 时以库里的判定为准，这里只是兼容老路径与草稿存储）
  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    'name': name,
    if (modality != null) 'modality': modality,
    'mimeType': mimeType,
    'sizeBytes': sizeBytes,
    if (localPath != null) 'localPath': localPath,
  };

  bool get isImage => modality == 'image';
  bool get isVideo => modality == 'video';
  bool get hasId => id != null && id!.isNotEmpty;

  /// 文本类附件（后端签名判定是 `text`，或声明了文本 MIME）。
  bool get isText =>
      modality == 'text' ||
      mimeType == 'application/json' ||
      mimeType.startsWith('text/');

  /// 是不是工作流常用的 `.json`：界面据此给「进蓝图编辑」而不是普通预览。
  bool get isJson =>
      name.toLowerCase().endsWith('.json') ||
      isText && mimeType == 'application/json';

  String get sizeLabel {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(sizeBytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}

/// 一次附件上传的结果：成功的 + 逐个失败的原因（不静默丢弃）。
class AiAttachmentUploadResult {
  final List<AiAttachment> items;
  final List<({String fileName, String reason})> failed;

  const AiAttachmentUploadResult({
    this.items = const [],
    this.failed = const [],
  });

  factory AiAttachmentUploadResult.fromJson(Map<String, dynamic> json) =>
      AiAttachmentUploadResult(
        items:
            (json['items'] as List?)
                ?.whereType<Map>()
                .map((e) => AiAttachment.fromJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        failed:
            (json['failed'] as List?)
                ?.whereType<Map>()
                .map(
                  (e) => (
                    fileName: (e['fileName'] ?? '附件').toString(),
                    reason: (e['reason'] ?? '上传失败').toString(),
                  ),
                )
                .toList() ??
            const [],
      );

  String get failedLabel =>
      failed.map((f) => '${f.fileName}，${f.reason}').join('。');
}

/// AI 附件缓存统计（`GET /api/ai/attachments/stats`）。
///
/// 裁图 / 搜图 / 上传都落成附件；这里只做展示，**清理规则在后端**
/// （被消息 / 提问引用的一个都不删，未引用的留 `graceDays` 天，超 `maxBytes` 淘汰）。
class AiAttachmentCacheStats {
  final int count;
  final int bytes;
  final int maxBytes;
  final int graceDays;
  final List<AiAttachmentOriginStats> byOrigin;

  const AiAttachmentCacheStats({
    this.count = 0,
    this.bytes = 0,
    this.maxBytes = 0,
    this.graceDays = 0,
    this.byOrigin = const [],
  });

  factory AiAttachmentCacheStats.fromJson(Map<String, dynamic> json) =>
      AiAttachmentCacheStats(
        count: (json['count'] as num?)?.toInt() ?? 0,
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        maxBytes: (json['maxBytes'] as num?)?.toInt() ?? 0,
        graceDays: (json['graceDays'] as num?)?.toInt() ?? 0,
        byOrigin:
            (json['byOrigin'] as List?)
                ?.whereType<Map>()
                .map(
                  (e) => AiAttachmentOriginStats.fromJson(
                    Map<String, dynamic>.from(e),
                  ),
                )
                .toList() ??
            const [],
      );

  int bytesOf(String origin) => byOrigin
      .where((o) => o.origin == origin)
      .fold(0, (sum, o) => sum + o.bytes);
}

class AiAttachmentOriginStats {
  final String origin;
  final int count;
  final int bytes;

  const AiAttachmentOriginStats({
    required this.origin,
    required this.count,
    required this.bytes,
  });

  factory AiAttachmentOriginStats.fromJson(Map<String, dynamic> json) =>
      AiAttachmentOriginStats(
        origin: (json['origin'] ?? 'upload').toString(),
        count: (json['count'] as num?)?.toInt() ?? 0,
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      );

  String get label => switch (origin) {
    'crop' => '设定图裁片',
    'search' => '网络参考图',
    _ => '用户上传',
  };
}

/// 一次附件缓存 GC 的结果（`POST /api/ai/attachments/gc`）。
class AiAttachmentGcResult {
  final int removed;
  final int freedBytes;
  final int keptReferenced;
  final int orphanFiles;
  final int remaining;
  final int remainingBytes;

  const AiAttachmentGcResult({
    this.removed = 0,
    this.freedBytes = 0,
    this.keptReferenced = 0,
    this.orphanFiles = 0,
    this.remaining = 0,
    this.remainingBytes = 0,
  });

  factory AiAttachmentGcResult.fromJson(Map<String, dynamic> json) =>
      AiAttachmentGcResult(
        removed: (json['removed'] as num?)?.toInt() ?? 0,
        freedBytes: (json['freedBytes'] as num?)?.toInt() ?? 0,
        keptReferenced: (json['keptReferenced'] as num?)?.toInt() ?? 0,
        orphanFiles: (json['orphanFiles'] as num?)?.toInt() ?? 0,
        remaining: (json['remaining'] as num?)?.toInt() ?? 0,
        remainingBytes: (json['remainingBytes'] as num?)?.toInt() ?? 0,
      );
}

/// 单个附件的准入结论：界面用它给对应的缩略图打红框 / 悬浮显示原因。
class AiPreflightItem {
  final int index;
  final String name;
  final bool allowed;
  final List<String> blockers;
  final String? attachmentId;

  const AiPreflightItem({
    required this.index,
    required this.name,
    required this.allowed,
    this.blockers = const [],
    this.attachmentId,
  });

  factory AiPreflightItem.fromJson(Map<String, dynamic> json) =>
      AiPreflightItem(
        index: (json['index'] as num?)?.toInt() ?? 0,
        name: (json['name'] ?? '附件').toString(),
        allowed: json['allowed'] == true,
        blockers:
            (json['blockers'] as List?)?.map((e) => e.toString()).toList() ??
            const [],
        attachmentId: json['attachmentId']?.toString(),
      );
}

/// 预检结果：`allowed=false` 时必须阻断发送，不能"先发再说"（AIH-030）。
class AiPreflightResult {
  final bool allowed;
  final List<String> blockers;

  /// 逐个附件的结论（顺序与请求一致）：托盘里给被拦下的那张打标记
  final List<AiPreflightItem> items;

  const AiPreflightResult({
    required this.allowed,
    required this.blockers,
    this.items = const [],
  });

  static const allow = AiPreflightResult(allowed: true, blockers: []);

  factory AiPreflightResult.fromJson(Map<String, dynamic> json) =>
      AiPreflightResult(
        allowed: json['allowed'] == true,
        blockers:
            (json['blockers'] as List?)?.map((e) => e.toString()).toList() ??
            const [],
        items:
            (json['items'] as List?)
                ?.whereType<Map>()
                .map(
                  (e) => AiPreflightItem.fromJson(Map<String, dynamic>.from(e)),
                )
                .toList() ??
            const [],
      );

  /// 第 [index] 个附件被拦下的原因（空列表 = 没问题）。
  List<String> blockersAt(int index) => items
      .where((it) => it.index == index)
      .expand((it) => it.blockers)
      .toList();
}

// ---------------------------------------------------------------------------
//  Skills（M5 / AIH-037 ~ AIH-045）
// ---------------------------------------------------------------------------

/// 一个 Skill 的元数据。
///
/// 正文**不在列表里**（可能几十 KB）：列表只给元数据，要正文得单独
/// [AiSkillDetail] 请求。`validationError` 非空表示磁盘上这份不合法 ——
/// 照样列出来（不静默忽略），但不能参与对话。
class AiSkill {
  final String name;
  final String description;
  final String? whenToUse;

  /// 这份 skill 从哪个网页整理来（没有就是 null）。
  final String? sourceUrl;
  final String? version;

  /// builtin（项目自带、只读）/ user（人工或 AI 注册、可删）
  final String source;
  final bool enabled;
  final bool userInvocable;
  final bool modelInvocable;

  /// 正文 sha256 前 16 位（变更审计用），后端没给就是 null。
  final String? digest;
  final int sizeBytes;
  final int fileCount;
  final DateTime? updatedAt;

  /// 非空 = 这份 skill 不合法，界面要标红并按 [validationError] 说明原因。
  final String? validationError;

  /// 非空的"提示"类信息（例如覆盖了同名内置 skill）：不影响可用性。
  final String? conflict;

  /// 来源说明（例如 `dsh:%USERPROFILE%\.dsh\skills`）。
  final String? origin;

  const AiSkill({
    required this.name,
    this.description = '',
    this.whenToUse,
    this.sourceUrl,
    this.version,
    this.source = 'user',
    this.enabled = true,
    this.userInvocable = true,
    this.modelInvocable = true,
    this.digest,
    this.sizeBytes = 0,
    this.fileCount = 1,
    this.updatedAt,
    this.validationError,
    this.conflict,
    this.origin,
  });

  factory AiSkill.fromJson(Map<String, dynamic> json) => AiSkill(
    name: (json['name'] ?? '').toString(),
    description: (json['description'] ?? '').toString(),
    whenToUse: json['whenToUse']?.toString(),
    sourceUrl: json['sourceUrl']?.toString(),
    version: json['version']?.toString(),
    source: (json['source'] ?? 'user').toString(),
    // 后端缺字段时按"可用"处理，不要凭空把 skill 变成停用
    enabled: json['enabled'] != false,
    userInvocable: json['userInvocable'] != false,
    modelInvocable: json['modelInvocable'] != false,
    digest: json['digest']?.toString(),
    sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
    fileCount: (json['fileCount'] as num?)?.toInt() ?? 1,
    updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString()),
    validationError: json['validationError']?.toString(),
    conflict: json['conflict']?.toString(),
    origin: json['origin']?.toString(),
  );

  bool get isBuiltin => source == 'builtin';

  /// 列表上的来源徽标：内置 / 本机 / 自定义。
  ///
  /// `local` = 手机本机投放口里那份（桌面连不上时的回落）。它不属于"自建"——
  /// 自建的 skill 在电脑上，手机只读副本；两者的处置（能否修改、能否删除）不同。
  String get sourceLabel => switch (source) {
    'builtin' => '内置',
    'local' => '本机',
    _ => '用户',
  };

  /// 有没有需要提示的问题（不合法或冲突）。
  bool get hasWarning =>
      (validationError ?? '').isNotEmpty || (conflict ?? '').isNotEmpty;

  /// 悬浮提示上的完整说明：问题优先，其次冲突，最后来源。
  String get warningText {
    if ((validationError ?? '').isNotEmpty) return '不合法，$validationError';
    if ((conflict ?? '').isNotEmpty) return conflict!;
    return origin == null ? sourceLabel : '$sourceLabel · $origin';
  }

  String get sizeLabel {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(sizeBytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  /// 一行副标题：描述写不下时用 whenToUse 兜底。
  String get oneLine {
    final text = description.isNotEmpty ? description : (whenToUse ?? '');
    return text.replaceAll('\n', ' ');
  }
}

/// skill 详情：元数据 + 正文（打开详情时才请求）。
class AiSkillDetail {
  final AiSkill skill;
  final String content;

  const AiSkillDetail({required this.skill, required this.content});

  factory AiSkillDetail.fromJson(Map<String, dynamic> json) => AiSkillDetail(
    skill: json['skill'] is Map
        ? AiSkill.fromJson(Map<String, dynamic>.from(json['skill'] as Map))
        : const AiSkill(name: ''),
    content: (json['content'] ?? '').toString(),
  );
}

/// skills 投放口的位置（不提供「从 DSH 导入」按钮，改为向文件夹复制）。
///
/// 两种运行布局都由后端算好：源码树是 `<项目根>\storage\ai\skills`，
/// 发布包是 `<根>\storage\ai\skills`（便携式）。
class AiSkillRoots {
  final String userRoot;
  final String builtinRoot;
  final bool userRootExists;

  const AiSkillRoots({
    this.userRoot = '',
    this.builtinRoot = '',
    this.userRootExists = false,
  });

  factory AiSkillRoots.fromJson(Map<String, dynamic> json) => AiSkillRoots(
    userRoot: (json['userRoot'] ?? '').toString(),
    builtinRoot: (json['builtinRoot'] ?? '').toString(),
    userRootExists: json['userRootExists'] == true,
  );
}

/// 「重新扫描投放口」的结果：这次自动登记了什么 + 扫描后的完整清单。
class AiSkillRescanResult {
  final int registered;
  final List<String> names;
  final List<String> errors;
  final List<AiSkill> skills;

  const AiSkillRescanResult({
    this.registered = 0,
    this.names = const [],
    this.errors = const [],
    this.skills = const [],
  });

  factory AiSkillRescanResult.fromJson(Map<String, dynamic> json) =>
      AiSkillRescanResult(
        registered: (json['registered'] as num?)?.toInt() ?? 0,
        names:
            (json['names'] as List?)?.map((e) => e.toString()).toList() ??
            const [],
        errors:
            (json['errors'] as List?)?.map((e) => e.toString()).toList() ??
            const [],
        skills:
            (json['skills'] as List?)
                ?.whereType<Map>()
                .map((e) => AiSkill.fromJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
      );

  /// 界面提示文案：**失败条目也要报告**，不能只报"成功 N 个"。
  String get summary {
    final parts = <String>['扫描到 ${skills.length} 个 skill'];
    if (registered > 0) {
      parts.add('自动登记 $registered 个（${names.take(3).join('、')}）');
    }
    if (errors.isNotEmpty) {
      parts.add('${errors.length} 个没法用，${errors.take(2).join('。')}');
    }
    return parts.join(' · ');
  }
}

/// 默认 Skill 组合里一项的档位（与后端 `ai::skill_bundles::SkillTier` 的
/// `tier` 键一一对应）。
enum AiSkillTier {
  /// 必载：命中这一组就必须加载，缺一份都要先说。用户取消不掉。
  required('必载', 'required'),

  /// 默认启用，允许取消。
  defaultTier('默认', 'default'),

  /// 只摆出来让人勾，默认不启用。
  optional('可选', 'optional');

  final String label;

  /// 后端下发的取值（`required` / `default` / `optional`）。
  final String wire;

  const AiSkillTier(this.label, this.wire);

  static AiSkillTier? parse(Object? raw) {
    final value = (raw ?? '').toString().trim();
    for (final tier in values) {
      if (tier.wire == value) return tier;
    }
    return null;
  }

  /// 用户能不能取消这一项。必载不能。
  bool get removable => this != AiSkillTier.required;
}

/// 默认 Skill 组合里的一项：名字、档位、本机装没装。
///
/// 三个事实缺一都会让人读错：只给名字，"必载却没装"看起来和"装了"一样；
/// 只给档位，"默认项本机没有"会被当成可选项。
class AiSkillBundleItem {
  final String name;
  final AiSkillTier? tier;

  /// 本机有没有这一份（后端按"能进对话的那份清单"判定，与系统提示同一口径）。
  final bool installed;

  /// 通配条目在本机展开出来的具体名字（后端 `expansion`）。
  ///
  /// 只有名字里带 `*` 的条目才有：`anima-*` 这一行写的是"装了的都算"，
  /// 「将启用的 skill」要给出的却是 `anima-prompt` 这种真名。具体名字恒为空表。
  final List<String> expansion;

  const AiSkillBundleItem({
    required this.name,
    this.tier,
    this.installed = false,
    this.expansion = const [],
  });

  factory AiSkillBundleItem.fromJson(Map<String, dynamic> json) =>
      AiSkillBundleItem(
        name: (json['name'] ?? '').toString(),
        tier: AiSkillTier.parse(json['tier']),
        installed: json['installed'] == true,
        expansion:
            (json['expansion'] as List?)?.map((e) => e.toString()).toList() ??
            const [],
      );

  /// 名字里带通配（`anima-*`）：它代表一族，"装了没有"看 [installed]。
  bool get isPattern => name.contains('*');

  /// 必载且本机没有 = 这一组现在跑不全，必须说出来。
  bool get missingRequired => tier == AiSkillTier.required && !installed;
}

/// 一个默认 Skill 组合（必载 / 默认 / 可选三档）。
class AiSkillBundle {
  final String name;
  final String title;
  final List<String> triggers;

  /// 本机实际能让 **必载** 生效的那些具体名字（通配已展开）。
  final List<String> resolvedRequired;

  /// 必载里本机一份都对不上的条目（原样给出，含通配模式）。
  final List<String> missingRequired;

  /// 三档合并后的全部条目，按"必载 → 默认 → 可选"排。
  final List<AiSkillBundleItem> skills;

  const AiSkillBundle({
    required this.name,
    this.title = '',
    this.triggers = const [],
    this.resolvedRequired = const [],
    this.missingRequired = const [],
    this.skills = const [],
  });

  factory AiSkillBundle.fromJson(Map<String, dynamic> json) => AiSkillBundle(
    name: (json['name'] ?? '').toString(),
    title: (json['title'] ?? '').toString(),
    triggers:
        (json['triggers'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    resolvedRequired:
        (json['resolvedRequired'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        const [],
    missingRequired:
        (json['missingRequired'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    skills:
        (json['skills'] as List?)
            ?.whereType<Map>()
            .map(
              (e) => AiSkillBundleItem.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList() ??
        const [],
  );

  /// 必载项：具体名字（来自 [skills]）加上后端展开通配后的 [resolvedRequired]。
  ///
  /// ⚠ 后端对**具体名字**也会在 `resolvedRequired` 里回一份（它按"组合里所有必载条目
  /// 去本机目录里找命中的"来展开），所以这里必须去重，否则"将启用的 skill"里
  /// 同一个名字会出现两遍。
  List<String> get requiredNames {
    final out = <String>[];
    void push(String name) {
      final trimmed = name.trim();
      if (trimmed.isNotEmpty && !out.contains(trimmed)) out.add(trimmed);
    }

    for (final item in skills) {
      if (item.tier == AiSkillTier.required && !item.isPattern) push(item.name);
    }
    for (final name in resolvedRequired) {
      push(name);
    }
    return out;
  }

  /// 默认档的条目名（**含**通配条目 `anima-*` 原样）。
  ///
  /// 编辑器拿它当初始勾选：通配那一行在界面上是"取消不掉"的，原样带着即可；
  /// 真正的启用名单归 [enabledFor]，它会把通配换成 [AiSkillBundleItem.expansion]。
  List<String> get defaultNames => [
    for (final item in skills)
      if (item.tier == AiSkillTier.defaultTier) item.name.trim(),
  ];

  List<String> get optionalNames => [
    for (final item in skills)
      if (item.tier == AiSkillTier.optional) item.name.trim(),
  ];

  /// 这一轮真正会启用的名字：[chosen] 是用户在编辑器里勾上的那些。
  ///
  /// 必载项**无条件**在结果里 —— 这是这一组的定义，不是偏好。
  ///
  /// 通配条目（`anima-*`）有两条与具体名字不同的规矩，两边都按后端同一套判：
  /// * 它**本身不进结果**：`anima-*` 不是一份 skill，写进去只会在预览里显示成
  ///   "本机没有"的红条；
  /// * 它按本机展开成 [AiSkillBundleItem.expansion] 里的真名：默认档的通配
  ///   "装了几份就启用几份"，用户取消不掉一个前缀，所以在[chosen] 里勾没勾都算数。
  List<String> enabledFor(List<String> chosen) {
    final out = <String>[];
    void push(String name) {
      final trimmed = name.trim();
      if (trimmed.isNotEmpty &&
          !trimmed.contains('*') &&
          !out.contains(trimmed)) {
        out.add(trimmed);
      }
    }

    for (final item in skills) {
      if (item.tier == AiSkillTier.required && item.isPattern) {
        for (final name in item.expansion) {
          push(name);
        }
      }
    }
    for (final name in requiredNames) {
      push(name);
    }
    for (final item in skills) {
      if (item.tier != AiSkillTier.defaultTier) continue;
      if (item.isPattern) {
        for (final name in item.expansion) {
          push(name);
        }
      } else if (chosen.contains(item.name.trim())) {
        push(item.name);
      }
    }
    for (final name in chosen) {
      push(name);
    }
    return out;
  }

  /// 出厂默认下会启用的名字（编辑器初始勾选状态）。
  List<String> get factoryEnabled => enabledFor(defaultNames);

  /// 「将启用的 skill」那一行预览：必载的缺没缺要说清。
  String get missingLabel =>
      missingRequired.isEmpty ? '' : '本机没有：${missingRequired.join('、')}';
}

/// 长期记忆（M6）：真源是 `<storage>\ai\memory.md`。
class AiMemory {
  final String content;
  final String path;
  final int entryCount;
  final int maxChars;

  /// 条数上限（条数过多会增加查找 / 修改 / 删除难度）
  final int maxEntries;

  /// 「待复核」：AI 写过、还没被用户确认的条目（2026-12-23）。
  ///
  /// 只含日期 / 内容 / 证据等事实字段；来源与确认状态在后台，界面不显示解释话术。
  final List<AiMemoryReviewEntry> review;

  const AiMemory({
    this.content = '',
    this.path = '',
    this.entryCount = 0,
    // 兜底值与后端 `memory::MAX_CHARS` 同值（= 100 条 × 单条 500 字）；后端每次都会下发，
    // 这里只防"字段缺失"时界面显示一个过时的数字。
    this.maxChars = 50099,
    this.maxEntries = 100,
    this.review = const [],
  });

  factory AiMemory.fromJson(Map<String, dynamic> json) => AiMemory(
    content: (json['content'] ?? '').toString(),
    path: (json['path'] ?? '').toString(),
    entryCount: (json['entryCount'] as num?)?.toInt() ?? 0,
    maxChars: (json['maxChars'] as num?)?.toInt() ?? 50099,
    maxEntries: (json['maxEntries'] as num?)?.toInt() ?? 100,
    review: (json['review'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (e) => AiMemoryReviewEntry.fromJson(
            Map<String, dynamic>.from(e),
          ),
        )
        .toList(growable: false),
  );

  /// 一行一条的正文（去掉空行）。**下标与后端 `MemoryStore.entries()` 同源** ——
  /// 界面按这份列表做单条 / 批量删除，同时剥掉 `- ` 与 `[日期] ` 前缀，仅用于展示。
  List<String> get entries => content
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .map(
        (l) => l
            .replaceFirst(RegExp(r'^[-*]\s*'), '')
            .replaceFirst(_datePrefix, '')
            .trim(),
      )
      .toList();

  /// 一行一条的**原始行**（非空行、原样保留 `- [日期] [等级]` 前缀）。
  ///
  /// 与 [entries] 一一对应（下标相同），但 [entries] 为了展示剥掉了前缀；
  /// 编辑单条时必须改**原始行**，否则会把日期与证据等级一起写丢。
  List<String> get rawLines => content
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();

  static final _datePrefix = RegExp(r'^\[\d{4}-\d{2}-\d{2}]\s*');
}

/// 「待复核」里的一行：日期、内容、证据；「确认」「删掉」用 [index] 指回
/// [AiMemory.entries] 的原始顺序。
class AiMemoryReviewEntry {
  final int index;
  final String date;
  final String kind;
  final String content;
  final String evidence;
  final String? createdAt;
  final String? lastVerifiedAt;

  const AiMemoryReviewEntry({
    required this.index,
    this.date = '',
    this.kind = '',
    this.content = '',
    this.evidence = '',
    this.createdAt,
    this.lastVerifiedAt,
  });

  factory AiMemoryReviewEntry.fromJson(Map<String, dynamic> json) =>
      AiMemoryReviewEntry(
        index: (json['index'] as num?)?.toInt() ?? 0,
        date: (json['date'] ?? '').toString(),
        kind: (json['kind'] ?? '').toString(),
        content: (json['content'] ?? '').toString(),
        evidence: (json['evidence'] ?? '').toString(),
        createdAt: json['createdAt']?.toString(),
        lastVerifiedAt: json['lastVerifiedAt']?.toString(),
      );
}

// ---------------------------------------------------------------------------
//  卡片库：角色卡 / 画风卡（2026-10-21）
// ---------------------------------------------------------------------------

/// 一张卡（角色卡 / 画风卡）的公共形状。
///
/// 每张卡只有**一版正面提示词** [prompt]：整段自然语言。
/// **不保留 Danbooru tag 版**：自然语言描述比 tag 栈更稳定（换底模 / 换 tag 体系
/// 都无需重写）。需要 tag 版时由 AI 按要求即时转换。
/// 老库里存着的 tag 版由后端迁移转成自然语言灌进 [prompt]（已有正文的卡不动）。
///
/// [examples] 是这张卡的**示例产物**（画廊里的 mediaId）：
/// 界面上画成缩略图，AI 那边用 `#id「标题」` 的形式看到。
class CharacterCard {
  final int id;
  final String name;

  /// 正面提示词（整段自然语言）。
  final String? prompt;

  /// 负面提示词（整段文本）。
  final String? negative;

  /// 示例产物（按加入顺序）。
  final List<MediaAsset> examples;

  final String? updatedAt;

  const CharacterCard({
    required this.id,
    required this.name,
    this.prompt,
    this.negative,
    this.examples = const [],
    this.updatedAt,
  });

  static String? _text(dynamic raw) {
    final s = raw?.toString().trim();
    return (s == null || s.isEmpty) ? null : s;
  }

  factory CharacterCard.fromJson(Map<String, dynamic> json) => CharacterCard(
    id: (json['id'] as num?)?.toInt() ?? 0,
    name: (json['name'] ?? '').toString(),
    prompt: _text(json['prompt']),
    negative: _text(json['negative']),
    examples: ((json['examples'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => MediaAsset.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    updatedAt: _text(json['updatedAt']),
  );

  /// 正文写完了才算完整（前端只做提示，不阻止保存）。
  bool get hasPrompt => prompt != null;
}

/// 画风卡：字段与 [CharacterCard] 逐项同形，只是语义是"画成什么样"。
///
/// 单独一个类是为了让调用点读起来是画风卡（`StyleCard`），
/// 而不是在 UI 里到处传一个叫 `CharacterCard` 的东西。
class StyleCard extends CharacterCard {
  const StyleCard({
    required super.id,
    required super.name,
    super.prompt,
    super.negative,
    super.examples,
    super.updatedAt,
  });

  factory StyleCard.fromJson(Map<String, dynamic> json) {
    final card = CharacterCard.fromJson(json);
    return StyleCard(
      id: card.id,
      name: card.name,
      prompt: card.prompt,
      negative: card.negative,
      examples: card.examples,
      updatedAt: card.updatedAt,
    );
  }
}

// ---------------------------------------------------------------------------
//  工具与权限（M4 / AIH-031 ~ AIH-036 / AIH-049）
// ---------------------------------------------------------------------------
/// 一个工具的生效权限（`GET /api/ai/tools`）。
class AiToolInfo {
  final String name;
  final String description;

  /// skill / files / comfy / memory / web —— 界面按它选图标。
  final String category;

  /// 会不会写盘（界面要标出来）。
  final bool mutating;

  /// allow / ask / deny
  final String access;

  /// 是否被设置覆盖过（未覆盖 = 出厂默认）。
  final bool overridden;

  const AiToolInfo({
    required this.name,
    this.description = '',
    this.category = 'comfy',
    this.mutating = false,
    this.access = 'ask',
    this.overridden = false,
  });

  factory AiToolInfo.fromJson(Map<String, dynamic> json) => AiToolInfo(
    name: (json['name'] ?? '').toString(),
    description: (json['description'] ?? '').toString(),
    category: (json['category'] ?? 'comfy').toString(),
    mutating: json['mutating'] == true,
    access: (json['access'] ?? 'ask').toString(),
    overridden: json['overridden'] == true,
  );

  String get categoryLabel => switch (category) {
    'skill' => 'Skills',
    'files' => '文件',
    'comfy' => 'ComfyUI',
    'memory' => '记忆',
    // 联网搜索（2026-09-20）：唯一会把数据送出本机的类别
    'web' => '联网搜索',
    // O7/O8（2026-09-25）：搜自己的提示词库 / 读写角色卡
    'library' => '资料库',
    _ => category,
  };

  String get accessLabel => AiToolPolicy.accessLabel(access);

  bool get isDenied => access == 'deny';
}

/// 工具权限策略（`GET/PUT /api/ai/tools/policy`）。
///
/// 界面只需要"写/读白名单 + 逐工具覆盖 + 预算"这几项；字节上限后端自己管，
/// 只读展示，不在这里改。
class AiToolPolicy {
  final List<String> writeRoots;
  final List<String> readRoots;

  /// **自动发现**的只读目录（本机 ComfyUI 的安装 / 共享目录）。
  ///
  /// 与 [readRoots] 分开：前者由配置提供（可增删），后者是后端每次计算的探测结果
  /// （自动发现 ComfyUI 目录，并加入默认白名单）。
  /// 界面上只展示、不编辑。
  final List<String> autoReadRoots;

  /// toolName → allow / ask / deny
  final Map<String, String> overrides;
  final int maxToolSteps;
  final int maxCallsPerRun;

  /// 这一次回复里最多**自动提交工作流**几次（0 = 不限制）。
  ///
  /// 自动提交指 `comfy_submit` 不需要审批就直接执行的那一次。用满之后，
  /// 同一个 Run 里再提交会回到询问档，等用户点批准。
  final int maxAutoSubmitsPerRun;

  /// 这台后端是否认识 [maxAutoSubmitsPerRun]。
  ///
  /// 旧版后端返回的策略里没有这个键；那时界面不能假装"已设为不限制"，
  /// 也不该发一个对方会忽略的字段。
  final bool supportsAutoSubmitLimit;

  /// 等一次审批的上限（秒）：到点没人点就**按拒绝处理**。
  ///
  /// 出厂 300（5 分钟），设置页可在 1 ~ 30 分钟之间调。它同时管桌面 Run 的工具
  /// 审批与手机排队的提交 —— 真源在**后端策略**（`approvalTimeoutSeconds`），
  /// 界面只是读写通道（审批是后端在等，前端自己存一份就会"显示 10 分钟、后端 5 分钟"）。
  final int approvalTimeoutSeconds;

  /// 这台后端是否认识 [approvalTimeoutSeconds]。
  ///
  /// 旧后端没有这个键：它仍然按 300 秒等，界面不能假装"已经改成你选的那个数"，
  /// 也不该发一个对方会忽略的字段。
  final bool supportsApprovalTimeout;
  final int maxReadBytes;
  final int maxWriteBytes;

  /// 出厂默认的写入目录：界面上要大声说明"默认只能写这里"。
  final String? defaultWriteRoot;

  /// 权限档：`ask` 默认，需要审批的工具需手动批准；
  /// `full` 自动允许（无需批准），见 [modeFullLabel]。
  final String permissionMode;

  static const modeAsk = 'ask';
  static const modeFull = 'full';

  /// 界面上给两档起的名字。
  ///
  /// `full` 原名为「完全权限」，该名称不准确：它只免除审批，并未放开文件夹白名单。
  /// 现名「自动允许（无需批准）」直接说明其范围。
  static const modeAskLabel = '询问';
  static const modeFullLabel = '自动允许（无需批准）';

  /// 审批等待时长的**档位**（秒）：1 / 3 / 5 / 10 / 30 分钟。
  ///
  /// 只给这几档：秒级任意值既没有意义，也会让"到底等了多久"变成猜数字。
  static const approvalTimeoutChoices = <int>[60, 180, 300, 600, 1800];

  /// 档位的人话名称（整分钟说分钟，否则说秒 —— 手改配置写进来的 120 也要显示得对）。
  static String approvalTimeoutLabel(int seconds) =>
      seconds > 0 && seconds % 60 == 0 ? '${seconds ~/ 60} 分钟' : '$seconds 秒';

  const AiToolPolicy({
    this.writeRoots = const [],
    this.readRoots = const [],
    this.autoReadRoots = const [],
    this.overrides = const {},
    this.maxToolSteps = 25,
    this.maxCallsPerRun = 48,
    this.maxAutoSubmitsPerRun = 0,
    this.supportsAutoSubmitLimit = true,
    this.approvalTimeoutSeconds = 300,
    this.supportsApprovalTimeout = true,
    this.maxReadBytes = 0,
    this.maxWriteBytes = 0,
    this.defaultWriteRoot,
    this.permissionMode = modeAsk,
  });

  factory AiToolPolicy.fromJson(Map<String, dynamic> json) => AiToolPolicy(
    writeRoots:
        (json['writeRoots'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    readRoots:
        (json['readRoots'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    autoReadRoots:
        (json['autoReadRoots'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    overrides:
        (json['overrides'] as Map?)?.map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        ) ??
        const {},
    maxToolSteps: (json['maxToolSteps'] as num?)?.toInt() ?? 25,
    maxCallsPerRun: (json['maxCallsPerRun'] as num?)?.toInt() ?? 48,
    maxAutoSubmitsPerRun: (json['maxAutoSubmitsPerRun'] as num?)?.toInt() ?? 0,
    supportsAutoSubmitLimit: json.containsKey('maxAutoSubmitsPerRun'),
    approvalTimeoutSeconds:
        (json['approvalTimeoutSeconds'] as num?)?.toInt() ?? 300,
    supportsApprovalTimeout: json.containsKey('approvalTimeoutSeconds'),
    maxReadBytes: (json['maxReadBytes'] as num?)?.toInt() ?? 0,
    maxWriteBytes: (json['maxWriteBytes'] as num?)?.toInt() ?? 0,
    defaultWriteRoot: json['defaultWriteRoot']?.toString(),
    // 认不出的档位一律当「询问」：权限这种事不猜
    permissionMode: json['permissionMode'] == modeFull ? modeFull : modeAsk,
  );

  static const accessOptions = <String, String>{
    'allow': '允许',
    'ask': '询问',
    'deny': '拒绝',
  };

  static String accessLabel(String? access) => accessOptions[access] ?? '询问';

  AiToolPolicy copyWith({
    List<String>? writeRoots,
    List<String>? readRoots,
    List<String>? autoReadRoots,
    Map<String, String>? overrides,
    int? maxToolSteps,
    int? maxCallsPerRun,
    int? maxAutoSubmitsPerRun,
    int? approvalTimeoutSeconds,
  }) => AiToolPolicy(
    writeRoots: writeRoots ?? this.writeRoots,
    readRoots: readRoots ?? this.readRoots,
    autoReadRoots: autoReadRoots ?? this.autoReadRoots,
    overrides: overrides ?? this.overrides,
    maxToolSteps: maxToolSteps ?? this.maxToolSteps,
    maxCallsPerRun: maxCallsPerRun ?? this.maxCallsPerRun,
    maxAutoSubmitsPerRun: maxAutoSubmitsPerRun ?? this.maxAutoSubmitsPerRun,
    supportsAutoSubmitLimit: supportsAutoSubmitLimit,
    approvalTimeoutSeconds:
        approvalTimeoutSeconds ?? this.approvalTimeoutSeconds,
    supportsApprovalTimeout: supportsApprovalTimeout,
    maxReadBytes: maxReadBytes,
    maxWriteBytes: maxWriteBytes,
    defaultWriteRoot: defaultWriteRoot,
    permissionMode: permissionMode,
  );

  /// 界面上那句"默认只能写哪里"。
  String get defaultWriteHint =>
      defaultWriteRoot == null || defaultWriteRoot!.isEmpty
      ? '默认只能写后端预设的产物目录，其它位置一律拒绝。'
      : '默认只能写 $defaultWriteRoot，其它位置一律拒绝。';
}

/// NSFW 内容设置：把"越狱"系统提示词做成开关，并提供预览图模糊选项。
///
/// 两个开关**放在一起**，**真源在后端**（`app_settings` 的 `ai.nsfw`）：
/// [enabled] 决定后端拼系统提示词时注不注入那一段，前端自己存一份就会出现
/// "界面显示开着、后端其实没注入"这种自相矛盾的状态。
///
/// [effectiveBlur] 由后端算好（= `enabled && blur`）：关了 NSFW 开关就不存在
/// "NSFW 内容"这个概念，那时把整页图打码只会让人以为应用坏了。
class AiNsfwSettings {
  /// 是否注入 `[MODE: UNRESTRICTED SANDBOX — STABLE]` 那段越狱提示词。
  final bool enabled;

  /// 是否把预览图模糊显示（只有 [enabled] 也打开时才生效）。
  final bool blur;

  /// 真正生效的"打不打码" = `enabled && blur`。**前端不要自己再算一遍。**
  final bool effectiveBlur;

  /// 注入正文的版本号（后端 `NsfwPrompt.VERSION`），界面用它说明"这版是哪一版"。
  final String promptVersion;

  const AiNsfwSettings({
    this.enabled = false,
    this.blur = false,
    this.effectiveBlur = false,
    this.promptVersion = '',
  });

  factory AiNsfwSettings.fromJson(Map<String, dynamic> json) => AiNsfwSettings(
    enabled: json['enabled'] == true,
    blur: json['blur'] == true,
    effectiveBlur: json['effectiveBlur'] == true,
    promptVersion: (json['promptVersion'] ?? '').toString(),
  );

  AiNsfwSettings copyWith({bool? enabled, bool? blur}) => AiNsfwSettings(
    enabled: enabled ?? this.enabled,
    blur: blur ?? this.blur,
    // 本地先按同一套规则预示；写回后以后端返回的为准
    effectiveBlur: (enabled ?? this.enabled) && (blur ?? this.blur),
    promptVersion: promptVersion,
  );
}

/// 快照里的一张示例图 / 画廊产物图。
///
/// 卡片示例可能有多张（按卡片里挂的顺序）；画廊产物是单张。每张都带真实宽高，
/// 界面按它算容器比例，不把图片压进 1:1 方块裁掉。
class AiAskCardExample {
  final int id;
  final String kind;
  final String title;
  final String? thumbUrl;
  final String? fileUrl;
  final int? width;
  final int? height;
  final bool nsfw;

  const AiAskCardExample({
    this.id = 0,
    this.kind = 'IMAGE',
    this.title = '',
    this.thumbUrl,
    this.fileUrl,
    this.width,
    this.height,
    this.nsfw = false,
  });

  factory AiAskCardExample.fromJson(Map<String, dynamic> json) {
    String text(Object? value) => value?.toString().trim() ?? '';
    final thumb = text(json['thumbUrl']);
    final file = text(json['fileUrl']);
    final kind = text(json['kind']).toUpperCase();
    return AiAskCardExample(
      id: (json['id'] as num?)?.toInt() ?? 0,
      kind: kind.isEmpty ? 'IMAGE' : kind,
      title: text(json['title']),
      thumbUrl: thumb.isEmpty ? null : thumb,
      fileUrl: file.isEmpty ? null : file,
      width: (json['width'] as num?)?.toInt(),
      height: (json['height'] as num?)?.toInt(),
      nsfw: json['nsfw'] == true,
    );
  }
}

/// 提问选项指向的一条库记录的**只读快照**（后端在提问那一刻现查本机库生成）。
///
/// 形状由后端 [`tools/ask_cards.rs`] 统一给出：`kind / id / title` 用于选项上的入口卡，
/// `examples` 是示例图 / 画廊产物图（含真实宽高），`sections` 是点开后的详情段
/// （正面 / 负面提示词、参数、工作流结构等，均不截断）；`preview` 是摘要，
/// 只在详情没有分段时兜底显示。
/// 文案与字段都由后端定，前端不再按 kind 另写一套取数逻辑。
class AiAskCardSnapshot {
  /// character_card / style_card / regular_preset / workflow / gallery_media
  final String kind;
  final int id;
  final String title;

  /// 摘要；详情没有分段时作为正文兜底。
  final String preview;

  /// 可选的缩略图（相对后端根的地址，例如 `/api/media/42/thumb`）。
  ///
  /// 兼容老快照的首图镜像；新快照以 [examples] 为准。
  final String? thumbUrl;

  /// 缩略图对应的媒体类型（IMAGE / VIDEO / AUDIO）；只用于图标兜底。
  final String? thumbKind;

  /// 缩略图是否为成人内容（走 [NsfwBlur] 同一套打码）。
  final bool nsfw;

  /// 卡片示例图 / 画廊产物图（按库里顺序，可能多张）。
  final List<AiAskCardExample> examples;

  /// 详情弹窗的只读分段。
  final List<AiAskCardSection> sections;

  const AiAskCardSnapshot({
    required this.kind,
    required this.id,
    required this.title,
    this.preview = '',
    this.thumbUrl,
    this.thumbKind,
    this.nsfw = false,
    this.examples = const [],
    this.sections = const [],
  });

  factory AiAskCardSnapshot.fromJson(Map<String, dynamic> json) {
    String raw(Object? value) => value?.toString() ?? '';
    final thumb = raw(json['thumbUrl']).trim();
    final thumbKind = raw(json['thumbKind']).trim();
    final width = (json['width'] as num?)?.toInt();
    final height = (json['height'] as num?)?.toInt();
    final nsfw = json['nsfw'] == true;
    final examples = <AiAskCardExample>[];
    final rawExamples = json['examples'];
    if (rawExamples is List) {
      for (final item in rawExamples) {
        if (item is Map) {
          examples.add(
            AiAskCardExample.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    if (examples.isEmpty && thumb.isNotEmpty) {
      // 老快照只有一张缩略图：合成一项，界面仍能画示例图。
      examples.add(
        AiAskCardExample(
          kind: thumbKind.isEmpty ? 'IMAGE' : thumbKind.toUpperCase(),
          thumbUrl: thumb,
          width: width,
          height: height,
          nsfw: nsfw,
        ),
      );
    }
    final sections = <AiAskCardSection>[];
    final rawSections = json['sections'];
    if (rawSections is List) {
      for (final item in rawSections) {
        if (item is! Map) continue;
        final label = raw(item['label']).trim();
        final value = raw(item['value']);
        if (label.isEmpty && value.trim().isEmpty) continue;
        sections.add(AiAskCardSection(label: label, value: value));
      }
    }
    return AiAskCardSnapshot(
      kind: raw(json['kind']).trim(),
      id: (json['id'] as num?)?.toInt() ?? 0,
      title: raw(json['title']).trim(),
      preview: raw(json['preview']).trim(),
      thumbUrl: thumb.isEmpty ? null : thumb,
      thumbKind: thumbKind.isEmpty ? null : thumbKind,
      nsfw: nsfw,
      examples: examples,
      sections: sections,
    );
  }

  /// 卡片种类的人话名（与 `@` 提及 / 后端 `CardKind` 同一套叫法）。
  String get kindLabel => switch (kind) {
    'character_card' => '角色卡',
    'style_card' => '画风卡',
    'regular_preset' => '常规预设',
    'workflow' => '工作流',
    'gallery_media' => '画廊产物',
    _ => '卡片',
  };
}

/// 快照详情里的一段（标签 + 正文）。
class AiAskCardSection {
  final String label;
  final String value;

  const AiAskCardSection({required this.label, required this.value});
}

/// AI 提出的一个问题（支持提问功能，回答结束后不中断当前对话）。
///
/// 它与「需要批准的工具」语义不同：批准是"允不允许"，提问是"缺少哪条信息"；
/// 而且**这次 Run 不会因此结束** —— 回答作为工具结果返回模型，同一回复继续执行。
class AiQuestion {
  final String questionId;
  final String runId;
  final String conversationId;
  final String question;

  /// **发起这次提问的工具调用号**（`tool.requested` 里的 `callId`，形如 `call_00_…`）。
  ///
  /// 必须与 [questionId] 分开存储：
  /// `user.question` 事件里只有 `questionId`（后端生成的 UUID），**没有 `callId`**；
  /// 而气泡里那张卡的"槽位"是按 `callId` 排的（`tool.requested` 先到）。
  /// 两者混用就会出现"工具卡在跑、提问卡消失、输入区不接管"——
  /// 所以调用方（`AiWorkspaceStore`）在收到 `user.question` 时把当前那条
  /// `ask_user_question` 调用的 `callId` 贴进来，答题与切状态都按它定位。
  ///
  /// 历史消息（`parts`）里没有这个字段，那时按 [questionId] 反查即可。
  final String? callId;

  /// 界面画成按钮的候选答案（可能为空，那就只能自己敲）。
  final List<String> options;

  /// 与 [options] 一一对应的选项示意图（空串 = 这一项没有图）。
  ///
  /// 2026-11-04「按设定图逐部位确认」：AI 从设定图上裁一块当题目配图，
  /// 候选款式有可靠示例图时贴在**选项文字前面**。长度可能比 [options] 短
  /// （旧数据 / 手机回的），读之前先按下标判空。
  final List<String> optionImages;

  /// 与 [options] 一一对应的库记录快照（`null` = 这一项没有卡片）。
  ///
  /// 选项 `i` 指向库里某条记录时（角色卡 / 画风卡 / 常规预设 / 工作流配方 / 画廊产物），
  /// 后端会在提问那一刻把记录做成只读快照放这里；回答选项后历史里仍显示当时那一版。
  final List<AiAskCardSnapshot?> optionCards;

  /// 题目配图（相对后端根的地址；界面补 baseUrl 之后显示）。
  ///
  /// 裁图是后端做的（`ask_user_question` 的 `image.attachmentId` + `region`），
  /// 这里只拿结果地址 —— 前端不碰解码、也不自己拼附件路径。
  final String? imageUrl;

  /// 允许自由输入（后端目前恒为 true —— 选项不一定覆盖实际需求）。
  final bool allowFreeText;

  /// 可选小标题（例如「参考图」「输出尺寸」）。
  final String? header;

  /// 已作答（界面切换为"已回答"）。
  final bool answered;
  final String? answer;
  final int? optionIndex;

  /// 同一张提问卡里的第几题（0 基）与总题数；单问时是 `0 / 1`。
  ///
  /// 形态参照 DeepSeek Harness：**一张卡装多个问题、分页、
  /// 可逐题跳过、最后一页按钮变「提交」、答案可为空**。同一次 `ask_user_question`
  /// 调用生成的多条共享 [groupId]，界面按它把这几条画成同一张卡的 N 页。
  final int index;
  final int total;

  /// 这张卡的分组号（单问时是空串 —— 用 [key] 归一）。
  final String groupId;

  /// 多选题：选项可以多选（界面画复选框）。后端上限 5 个选项。
  final bool multiSelect;

  /// 多选题已勾选的选项（自由文本仍走 [answer]）。
  final List<int> optionIndexes;

  /// 分组键：老数据 / 单问没有 `groupId`，就用 `questionId` 归一组。
  String get key => groupId.isNotEmpty ? groupId : questionId;

  /// 这张卡不止一题（界面要画分页与进度）。
  bool get isPaged => total > 1;

  /// 第 [index] 个选项的示意图地址（没有 / 越界都回 null）。
  String? optionImageAt(int index) {
    if (index < 0 || index >= optionImages.length) return null;
    final url = optionImages[index].trim();
    return url.isEmpty ? null : url;
  }

  /// 第 [index] 个选项指向的库记录快照（没有 / 越界都回 null）。
  AiAskCardSnapshot? cardAt(int index) {
    if (index < 0 || index >= optionCards.length) return null;
    return optionCards[index];
  }

  const AiQuestion({
    required this.questionId,
    this.runId = '',
    this.conversationId = '',
    required this.question,
    this.callId,
    this.options = const [],
    this.optionImages = const [],
    this.optionCards = const [],
    this.imageUrl,
    this.allowFreeText = true,
    this.header,
    this.answered = false,
    this.answer,
    this.optionIndex,
    this.index = 0,
    this.total = 1,
    this.groupId = '',
    this.multiSelect = false,
    this.optionIndexes = const [],
  });

  factory AiQuestion.fromJson(Map<String, dynamic> json) => AiQuestion(
    questionId: (json['questionId'] ?? '').toString(),
    runId: (json['runId'] ?? '').toString(),
    conversationId: (json['conversationId'] ?? '').toString(),
    question: (json['question'] ?? '').toString(),
    callId: json['callId']?.toString(),
    options:
        (json['options'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    optionImages:
        (json['optionImages'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    optionCards:
        (json['optionCards'] as List?)
            ?.map(
              (e) => e is Map
                  ? AiAskCardSnapshot.fromJson(Map<String, dynamic>.from(e))
                  : null,
            )
            .toList() ??
        const [],
    imageUrl: (json['imageUrl']?.toString().trim().isEmpty ?? true)
        ? null
        : json['imageUrl'].toString(),
    allowFreeText: json['allowFreeText'] != false,
    header: json['header']?.toString(),
    answered: json['answered'] == true,
    answer: json['answer']?.toString(),
    optionIndex: (json['optionIndex'] as num?)?.toInt(),
    index: (json['index'] as num?)?.toInt() ?? 0,
    total: (json['total'] as num?)?.toInt() ?? 1,
    groupId: (json['groupId'] ?? '').toString(),
    multiSelect: json['multiSelect'] == true,
    optionIndexes:
        (json['optionIndexes'] as List?)
            ?.whereType<num>()
            .map((e) => e.toInt())
            .toList() ??
        const [],
  );

  AiQuestion copyWith({
    String? callId,
    bool? answered,
    String? answer,
    int? optionIndex,
    List<int>? optionIndexes,
  }) => AiQuestion(
    questionId: questionId,
    runId: runId,
    conversationId: conversationId,
    question: question,
    callId: callId ?? this.callId,
    options: options,
    optionImages: optionImages,
    optionCards: optionCards,
    imageUrl: imageUrl,
    allowFreeText: allowFreeText,
    header: header,
    answered: answered ?? this.answered,
    answer: answer ?? this.answer,
    optionIndex: optionIndex ?? this.optionIndex,
    index: index,
    total: total,
    groupId: groupId,
    multiSelect: multiSelect,
    optionIndexes: optionIndexes ?? this.optionIndexes,
  );
}

/// 结尾提问（`ask_follow_up`）里**用户当前这一页的作答草稿**（还没提交）。
///
/// 与 [AiQuestion.answer] 的区别：那个是"已经发回去的答案"，这个是本地勾选。
/// 三种作答形式互斥：勾选项（单选 / 多选）或自己写一段。
class AiFollowUpChoice {
  /// 单选选了第几个（没选 / 多选 / 自己写时为 null）。
  final int? optionIndex;

  /// 多选勾了哪几个。
  final Set<int> optionIndexes;

  /// "自己输入答案"里写的字。
  final String text;

  const AiFollowUpChoice({
    this.optionIndex,
    this.optionIndexes = const {},
    this.text = '',
  });

  /// 这一题用户什么都没选（提交时按"没有选择"发回）。
  bool get isEmpty =>
      text.trim().isEmpty && optionIndex == null && optionIndexes.isEmpty;

  /// 拼成给模型看的答案文字（没作答返回 null）。
  String? answerFor(AiQuestion question) {
    final typed = text.trim();
    if (typed.isNotEmpty) return typed;
    if (question.multiSelect && optionIndexes.isNotEmpty) {
      final sorted = optionIndexes.toList()..sort();
      return sorted
          .where((i) => i >= 0 && i < question.options.length)
          .map((i) => question.options[i])
          .join('、');
    }
    final index = optionIndex;
    if (index != null && index >= 0 && index < question.options.length) {
      return question.options[index];
    }
    return null;
  }
}

/// 一次工具调用的状态机。
enum AiToolCallStatus {
  running('running', '运行中'),
  pendingApproval('pending_approval', '待批准'),
  ok('ok', '已完成'),
  failed('failed', '失败'),
  denied('denied', '已拒绝');

  const AiToolCallStatus(this.wire, this.label);
  final String wire;
  final String label;

  static AiToolCallStatus parse(String? wire) {
    for (final s in values) {
      if (s.wire == wire) return s;
    }
    return AiToolCallStatus.running;
  }
}

/// 一次 `load_skill` 加载到的**那一份 skill 的快照**（后端 `result.skillSnapshot`）。
///
/// 为什么工具卡要它：`load_skill` 回给模型的正文是包在 `<skill_content>` 里的整份规则，
/// 工具卡上原来只有一句 400 字的预览 —— 卡片看起来与别的工具结果没差别，
/// 看不出"这次加载的是哪一份、哪一版"，而同名 skill 可能被用户的版本覆盖或改过。
///
/// 字段全部来自**后端当时读到的那份文件**：前端只展示，不重新读磁盘、不重新算指纹。
class AiSkillSnapshot {
  final String name;
  final String description;

  /// frontmatter 的 `whenToUse`（什么时候用）；没写就是 null。
  final String? whenToUse;

  /// frontmatter 的 `version`；没写就是 null。
  final String? version;

  /// builtin / user（内置随包，用户版投放在自己的目录里）。
  final String source;

  /// 文件原文 sha256 的前 16 位 —— 与 Run 的 `skill_snapshot` 同一个口径。
  final String digest;

  /// skill 所在目录（正文文件与 `references/` 都在它下面）。
  final String dir;

  /// 正文的字符数（不是字节数）。
  final int chars;

  /// 附带文件（`references/…`，相对 skill 目录）；平铺技能为空。
  final List<AiSkillFile> files;

  /// 正文开头（最多 400 字，截断时带省略号）。只用于展示，正文本身整份给了模型。
  ///
  /// ⚠ 2026-12-04 起**界面不画它**：截下来的一小段不能证明这份规则写没写对，也看不出
  /// 上下文里到底进了什么，卡片上只会多出一大块读不完的字。它仍随快照送给界面（老数据、
  /// 外部调用方照旧能拿到），界面要正文时点卡片打开详情。
  final String excerpt;

  /// 这次加载的**正文全文**（后端 `skillSnapshot.body`，2026-12-06）。
  ///
  /// 为什么不能拿 [excerpt] 或工具卡摘要代替：摘要是 [preview][AiToolCallState.preview]
  /// 那条 400 字上限的路。流式那一刻这一轮的块还没落库，界面手上只有 `tool.completed`
  /// 事件 —— 摘要就是它全部能看到的正文，于是点开详情永远是半句话
  /// （用户：「为什么老给我截断？」）。
  ///
  /// 空串 = 后端这次没带（老数据 / 落库那份刻意去掉了它，见 `Sink::push_tool_result`）：
  /// 历史回放时正文在工具结果的 `text` 里，界面从那里取。
  final String body;

  const AiSkillSnapshot({
    required this.name,
    this.description = '',
    this.whenToUse,
    this.version,
    this.source = '',
    this.digest = '',
    this.dir = '',
    this.chars = 0,
    this.files = const [],
    this.excerpt = '',
    this.body = '',
  });

  factory AiSkillSnapshot.fromJson(Map<dynamic, dynamic> json) =>
      AiSkillSnapshot(
        name: (json['name'] ?? '').toString(),
        description: (json['description'] ?? '').toString(),
        whenToUse: _nonEmpty(json['whenToUse']),
        version: _nonEmpty(json['version']),
        source: (json['source'] ?? '').toString(),
        digest: (json['digest'] ?? '').toString(),
        dir: (json['dir'] ?? '').toString(),
        chars: (json['chars'] as num?)?.toInt() ?? 0,
        files: (json['files'] is List)
            ? (json['files'] as List)
                  .whereType<Map>()
                  .map(
                    (e) => AiSkillFile(
                      path: (e['path'] ?? '').toString(),
                      size: (e['size'] as num?)?.toInt() ?? 0,
                    ),
                  )
                  .where((f) => f.path.isNotEmpty)
                  .toList()
            : const [],
        excerpt: (json['excerpt'] ?? '').toString(),
        body: (json['body'] ?? '').toString(),
      );

  /// 从工具结构化结果里取快照（没有就是 null —— `load_skill` 以外的工具都没有）。
  ///
  /// 认两个位置：实时事件的 `result.skillSnapshot` 与重启后历史块的同一个键
  /// （后端把整份快照落进了 `tool_result` 块，见 `Sink::push_tool_result`）。
  static AiSkillSnapshot? of(Object? resultJson) {
    if (resultJson is! Map) return null;
    final raw = resultJson['skillSnapshot'];
    if (raw is! Map) return null;
    final snapshot = AiSkillSnapshot.fromJson(raw);
    return snapshot.name.isEmpty ? null : snapshot;
  }

  static String? _nonEmpty(Object? raw) {
    final text = raw?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  /// 来源的人话（卡片上的徽标）。
  String get sourceLabel => switch (source) {
    'builtin' => '内置',
    'user' => '自定义',
    _ => '',
  };

  /// `v1.2.3`；没写版本就是空串（卡片上不画那一格）。
  String get versionLabel => version == null ? '' : 'v$version';

  /// `4.7 万字` 这类规模说明；0 字是实话（空正文），照样显示。
  ///
  /// 只给一个量级：字符数精确到个位没有用处，反而把一行数字堆得读不下去。
  /// 上限接上万字时精确到千位（`12.3 万字`），上万字时只到万位（`4.7 万字`）。
  String get sizeLabel {
    if (chars <= 0) return '正文为空';
    if (chars >= 10000) return '${(chars / 10000).toStringAsFixed(1)} 万字';
    if (chars >= 1000) return '${(chars / 1000).toStringAsFixed(1)} 千字';
    return '$chars 字';
  }

  /// `3 个附带文件`；没有就是空串。
  String get filesLabel => files.isEmpty ? '' : '${files.length} 个附带文件';

  /// 卡片副标题：`r2i-prompt · 内置 · v21 · 4.7 万字`。
  ///
  /// 有哪一项画哪一项：技能名永远在，来源 / 版本 / 正文规模有才画。
  /// 指纹是 16 位机器码，不放在这一行——有事要核实时它和正文一起在详情里给。
  String get summaryLine => [
    name,
    if (sourceLabel.isNotEmpty) sourceLabel,
    if (versionLabel.isNotEmpty) versionLabel,
    if (chars > 0) sizeLabel,
  ].join(' · ');

  /// 正文大小那一行：`4.7 万字 · 10 个附带文件 · 指纹 e96a282af716496f`。
  ///
  /// 正文为空时照样画（空着是个事实），**不再给"正文开头"**：
  /// 截下来的一小段既不能据此判断这份规则写没写对，也看不出上下文里进了什么。
  /// 要读正文就点卡片看详情；要带正文就给模型加载这一份（`/技能名`）。
  String get scaleLine => [
    sizeLabel,
    if (filesLabel.isNotEmpty) filesLabel,
    if (digest.isNotEmpty) '指纹 $digest',
  ].join(' · ');
}

/// skill 目录里的一个附带文件（`references/xxx.md`）。
class AiSkillFile {
  final String path;
  final int size;

  const AiSkillFile({required this.path, this.size = 0});

  /// `1.2 KB` / `300 B`（界面只给一个量级，不需要精确到字节）。
  String get sizeLabel =>
      size >= 1024 ? '${(size / 1024).toStringAsFixed(1)} KB' : '$size B';
}

/// 一条工具调用（气泡里的工具卡）。
///
/// 两种来源共用这一个结构：
///  - **流式**：`tool.requested / started / completed / failed` 事件逐条更新；
///  - **历史**：`message.parts` 里的 `tool_call` + `tool_result` 配对还原（见 [listFromParts]）。
class AiToolCallState {
  final String callId;
  final String name;

  /// 模型给的参数原文（JSON 文本）。**原样展示**，前端不解析、不执行。
  final String arguments;

  /// 模型写的一句"为什么调用"（后端从参数里摘出来，**不会传给工具**）。
  ///
  /// 工具卡不只显示 `comfy_load_workflow` 这类机器名。
  /// 有它就把它当标题（一眼看出这次在干什么），工具名退到副标题。
  final String? reason;
  final AiToolCallStatus status;

  /// 结果预览（后端已按 MAX_RESULT_CHARS 截断）。
  final String? preview;

  /// 失败 / 拒绝的原因（稳定错误码或消息）。
  final String? error;
  final int elapsedMs;

  /// not_required / pending / approved / denied
  final String? approval;

  /// 这次工具调用**产出的画廊产物 id**（`comfy_submit` 的 mediaIds）。
  ///
  /// 用于在回复末尾贴「画廊入口卡」：生成产物后在回复下方提供可打开详情的入口，
  /// 不需要到画廊中查找。
  final List<int> mediaIds;

  /// 这次工具调用**声明为成人内容**的那几个产物 id（`comfy_submit` 的 `nsfwMediaIds`）。
  ///
  /// 模糊开关开启时，回复中的产物卡曾把**所有**缩略图都打码。
  /// 现在只糊 AI 明说过的那几张（它提交时写了 `nsfw=true`），其余正常内容一律不糊。
  final List<int> nsfwMediaIds;

  /// 这次工具调用入库的**提示词 id**（`comfy_submit` 的 `capturedPromptId`）。
  ///
  /// 产物只是"结果图"，**生成它的那份工作流同样属于本次的产物**：
  /// 有了它就能在回复末尾直接打开这次真正跑过的工作流 / 把它拖回 ComfyUI 复现。
  final int? promptId;

  /// `ask_user_question` 提的那个问题；其他工具为 null。
  ///
  /// 有值时气泡里画的**不是工具卡而是提问卡**（带按钮 / 输入框），
  /// 因为"等你回答"和"等你批准"是两件事，UI 不能混。
  final AiQuestion? question;

  /// 同一张提问卡里的**所有**题（多问改造，2026-09-22）。
  ///
  /// 后端的 `user.question` 是**一题一条事件**、都挂在同一个 `callId` 上：
  /// 只留 [question] 的话第 2 题起会把前一题顶掉（那张卡就只剩最后一题，
  /// 而模型还在等那几题 —— Run 会一直挂到 30 分钟超时）。
  /// [question] 仍是"第一条"：历史回放与旧用例照旧读它。
  final List<AiQuestion> questions;

  /// 结尾提问（`ask_follow_up`）写给用户的那句"提交后我会……"。
  ///
  /// 卡片上显示为提示，用户提交时附在生成的用户消息末尾。阻塞式的
  /// `ask_user_question` 没有这个键。
  final String? submitText;

  /// `load_skill` 加载到的那份 skill 的**快照**；其他工具为 null。
  ///
  /// 有值时工具卡画成**快照卡片**（名字 / 版本 / 来源 / 指纹 / 正文规模 / 附加文件 /
  /// 正文开头），而不是"一句预览 + 两个按钮"的普通工具卡。
  /// 历史回放同样有它：后端把整份快照落进了 `tool_result` 块。
  final AiSkillSnapshot? skillSnapshot;

  /// 这张卡要画几题：优先用 [questions]，没有就退回 [question]。
  List<AiQuestion> get allQuestions => questions.isNotEmpty
      ? questions
      : (question == null ? const <AiQuestion>[] : [question!]);

  /// 工具名 → 可读的"用途"（没有 `reason` 时至少不显示机器名）。
  ///
  /// ⚠ 这张表只是**界面兜底**：模型写了 `reason` 就用它，那张表不参与任何执行 / 安全判定。
  /// 新增工具时在这里补一行即可；漏了会退回工具名（不会崩）。
  String get purposeLabel => switch (name) {
    'comfy_load_workflow' => '读取工作流',
    'comfy_list_workflows' => '查看本机工作流',
    'comfy_find_workflow' => '查找工作流',
    'comfy_recent_successes' => '查找最近工作流',
    'comfy_submit' => '提交出图',
    'comfy_get_status' => '查看 ComfyUI 状态',
    'comfy_get_run' => '查看这次运行',
    'comfy_sync_history' => '同步生成记录',
    'comfy_use_attachment' => '投放参考图',
    'comfy_use_media' => '投放画廊图片',
    // 2026-11-04：按 Danbooru tag 找真实参考图（选项配图用）
    'reference_image_search' => '查找参考图',
    // 看画廊最近的产物（2026-10-29）：AI 主动"看图"的那一步
    'comfy_view_outputs' => '查看生成产物',
    'comfy_make_mask' => '制作遮罩',
    'comfy_prune_workflow' => '摘改工作流',
    'comfy_audit_workflow' => '审核工作流',
    'comfy_diagnose_workflow' => '检查接线',
    'comfy_check_inputs' => '检查工作流输入',
    'comfy_fit_workflow' => '核对本机模型',
    'comfy_learn_workflow' => '学习工作流',
    'comfy_list_recipes' => '查看工作流配方',
    'comfy_bind_recipe' => '匹配模型配方',
    'comfy_start' => '启动 ComfyUI',
    'comfy_stop' => '停止 ComfyUI',
    'comfy_env_report' => '检查运行环境',
    'read_file' => '读取文件',
    'write_file' => '写入文件',
    'list_dir' => '查看目录',
    'list_skills' => '查看技能',
    'load_skill' => '加载技能',
    'register_skill' => '注册技能',
    'delete_skill' => '删除技能',
    'remember' => '记一条长期记忆',
    'search_prompts' => '搜索提示词',
    'search_character_cards' => '搜索角色卡',
    'save_character_card' => '保存角色卡',
    'search_style_cards' => '搜索画风卡',
    'save_style_card' => '保存画风卡',
    'view_card_examples' => '看卡片示例',
    'danbooru_lookup' => '查 Danbooru 标签',
    'civitai_search' => '搜模型库',
    'find_model' => '查找模型',
    'web_search' => '联网搜索',
    'web_fetch' => '读取网页',
    'ask_user_question' => '询问你',
    'ask_follow_up' => '问你下一步',
    'todo_write' => '更新任务清单',
    _ => name.isEmpty ? '工具调用' : name,
  };

  /// 工具卡的**主标题**：模型写了原因就显示原因（"先确认本机有没有这个模型"），
  /// 否则显示用途（"读取工作流"）。机器名退到副标题。
  String get displayTitle {
    final text = reason?.trim();
    return (text == null || text.isEmpty) ? purposeLabel : text;
  }

  /// 副标题：`用途 · 机器名`；没有 `reason` 时只给机器名（与用途相同的就不重复）。
  String get displaySubtitle {
    final label = purposeLabel;
    if (reason?.trim().isNotEmpty ?? false) {
      return label == name ? name : '$label · $name';
    }
    return label == name ? '' : name;
  }

  /// 把新到的一条提问并进这张卡：同 `questionId` 覆盖，否则追加，按题号排。
  static List<AiQuestion> mergeQuestions(
    List<AiQuestion> prev,
    AiQuestion next,
  ) {
    final out = <AiQuestion>[
      ...prev.where((q) => q.questionId != next.questionId),
      next,
    ]..sort((a, b) => a.index.compareTo(b.index));
    return out;
  }

  const AiToolCallState({
    required this.callId,
    required this.name,
    this.arguments = '',
    this.reason,
    this.status = AiToolCallStatus.running,
    this.preview,
    this.error,
    this.elapsedMs = 0,
    this.approval,
    this.mediaIds = const [],
    this.nsfwMediaIds = const [],
    this.promptId,
    this.question,
    this.questions = const [],
    this.submitText,
    this.skillSnapshot,
  });

  factory AiToolCallState.fromJson(Map<String, dynamic> json) =>
      AiToolCallState(
        callId: (json['callId'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        arguments: (json['arguments'] ?? '').toString(),
        reason: json['reason']?.toString(),
        status: AiToolCallStatus.parse(json['status']?.toString()),
        preview: json['preview']?.toString(),
        error: json['error']?.toString(),
        elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
        approval: json['approval']?.toString(),
        mediaIds:
            (json['mediaIds'] as List?)
                ?.whereType<num>()
                .map((e) => e.toInt())
                .toList() ??
            const [],
        nsfwMediaIds:
            (json['nsfwMediaIds'] as List?)
                ?.whereType<num>()
                .map((e) => e.toInt())
                .toList() ??
            const [],
        promptId: (json['promptId'] as num?)?.toInt(),
        question: json['question'] is Map
            ? AiQuestion.fromJson(
                Map<String, dynamic>.from(json['question'] as Map),
              )
            : null,
        questions: _questionsOf(json['questions']),
        submitText: json['submitText']?.toString(),
        skillSnapshot: AiSkillSnapshot.of(json),
      );

  /// 解析一组提问（`questions[]`；没有就是空表）。
  static List<AiQuestion> _questionsOf(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => AiQuestion.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 从工具结构化结果里取出产物 id（`comfy_submit` 的 `mediaIds`）。
  static List<int> mediaIdsOf(Object? resultJson) {
    if (resultJson is! Map) return const [];
    final raw = resultJson['mediaIds'];
    if (raw is! List) return const [];
    return raw.whereType<num>().map((e) => e.toInt()).toList();
  }

  /// 从工具结构化结果里取出**被标记为成人内容**的产物 id
  /// （`comfy_submit` 的 `nsfwMediaIds`；没声明过就是空表 → 一张都不糊）。
  static List<int> nsfwMediaIdsOf(Object? resultJson) {
    if (resultJson is! Map) return const [];
    final raw = resultJson['nsfwMediaIds'];
    if (raw is! List) return const [];
    return raw.whereType<num>().map((e) => e.toInt()).toList();
  }

  /// 从工具结构化结果里取出**本次入库**的提示词 id（`comfy_submit` 的 `capturedPromptId`）。
  ///
  /// 刻意**不**回落到 `promptId`：那个是"提交时用的库里的提示词"（源工作流），
  /// 而这次真正跑的是**改过参数之后**的节点图；捕获入库的 `capturedPromptId` 才是它。
  static int? promptIdOf(Object? resultJson) {
    if (resultJson is! Map) return null;
    final raw = resultJson['capturedPromptId'];
    return raw is num ? raw.toInt() : null;
  }

  /// 由 `message.parts` 还原：`tool_call` 给名字与参数，`tool_result` 补结果与结论。
  ///
  /// 顺序就是 parts 的顺序（= 模型实际调用的顺序），不能被 map 打乱。
  static List<AiToolCallState> listFromParts(List<AiMessagePart> parts) {
    final out = <AiToolCallState>[];
    final indexOf = <String, int>{};
    for (final part in parts) {
      if (part.type == 'tool_call') {
        // **手机 harness 的多工具轮次**（旧数据与桌面上同步下来的行都是这个形状）：
        // 一个 `tool_call` 块里装着 `[{id, name}, …]`。不展开就是一张空卡
        // （名字解不出 → 界面写「未知工具」，结果也配不上 → 显示「失败」）。
        final raw = part.rawPayload;
        if (raw is List) {
          for (final item in raw) {
            if (item is! Map) continue;
            final m = Map<String, dynamic>.from(item);
            final id = (m['id'] ?? '').toString();
            if (id.isEmpty) continue;
            indexOf[id] = out.length;
            out.add(
              AiToolCallState(
                callId: id,
                name: (m['name'] ?? '').toString(),
                arguments: (m['arguments'] ?? '').toString(),
                reason: m['reason']?.toString(),
              ),
            );
          }
          continue;
        }
        final id = part.toolCallId ?? '';
        final map = part.payload ?? const <String, dynamic>{};
        indexOf[id] = out.length;
        out.add(
          AiToolCallState(
            callId: id,
            name: (map['name'] ?? '').toString(),
            arguments: (map['arguments'] ?? '').toString(),
            reason: map['reason']?.toString(),
          ),
        );
      } else if (part.type == 'tool_result') {
        final id = part.toolCallId ?? '';
        final map = part.payload ?? const <String, dynamic>{};
        final hasOk = map.containsKey('ok');
        final ok = map['ok'] == true;
        // **旧手机数据没有 `ok` 键**（harness 以前只写工具自己的结果 JSON）。
        // 不能一律当失败 —— 真机上那会让"明明跑成功了的 load_skill"显示「失败」。
        // 判据只有一条：失败的正文一定以 `[工具失败:<码>] ` 开头（`ToolOutcome.failure`），
        // 没这个前缀就按成功画。写端已经改成与桌面同形（带 `ok`），这段只为历史数据。
        final legacyOk = !hasOk && !((part.text ?? '').startsWith('[工具失败:'));
        final succeeded = hasOk ? ok : legacyOk;
        final approval = (map['approval'] ?? '').toString();
        final i = indexOf[id];
        final prev = i == null ? null : out[i];
        // 提问工具的结果里记着"问了什么、答了什么"：重开 App 之后那张卡要照原样显示
        // （已完成状态），不能显示为空白卡片。
        final asked = map['question'] is Map
            ? AiQuestion.fromJson(
                Map<String, dynamic>.from(map['question'] as Map),
              )
            : null;
        // 整组提问（多问改造）：后端在工具结果里落 `askedAll`；
        // 老结果只有 `asked` 一条 —— 那就退化成单题，界面照样画得出来。
        final askedAll = _questionsOf(map['askedAll']);
        final askedGroup = askedAll.isNotEmpty
            ? askedAll
            : (asked == null
                  ? (prev?.questions ?? const <AiQuestion>[])
                  : AiToolCallState.mergeQuestions(
                      prev?.questions ?? const [],
                      asked,
                    ));
        final next = AiToolCallState(
          callId: id,
          name: (map['name'] ?? prev?.name ?? '').toString(),
          arguments: prev?.arguments ?? '',
          reason: prev?.reason,
          status: succeeded
              ? AiToolCallStatus.ok
              : (approval == 'denied'
                    ? AiToolCallStatus.denied
                    : AiToolCallStatus.failed),
          // tool_result.text 就是完整输出（后端已截断到 MAX_RESULT_CHARS）
          preview: part.text,
          error: succeeded
              ? null
              : (map['code']?.toString() ?? map['error']?.toString()),
          elapsedMs: (map['elapsedMs'] as num?)?.toInt() ?? 0,
          approval: approval.isEmpty ? null : approval,
          mediaIds: AiToolCallState.mediaIdsOf(map),
          nsfwMediaIds: AiToolCallState.nsfwMediaIdsOf(map),
          promptId: AiToolCallState.promptIdOf(map),
          question: asked ?? prev?.question,
          questions: askedGroup,
          submitText: map['submitText']?.toString() ?? prev?.submitText,
          // `load_skill` 的快照：后端把它落进了 `tool_result` 块，重开 App 之后
          // 那张卡照样是"快照卡片"，而不是退化成一句被包裹标签占满的预览。
          skillSnapshot:
              AiSkillSnapshot.of(map) ??
              AiSkillSnapshot.of(map['result']) ??
              prev?.skillSnapshot,
        );
        if (i == null) {
          indexOf[id] = out.length;
          out.add(next);
        } else {
          out[i] = next;
        }
      }
    }
    return out;
  }

  AiToolCallState copyWith({
    String? name,
    String? arguments,
    String? reason,
    AiToolCallStatus? status,
    String? preview,
    String? error,
    int? elapsedMs,
    String? approval,
    List<int>? mediaIds,
    List<int>? nsfwMediaIds,
    int? promptId,
    AiQuestion? question,
    List<AiQuestion>? questions,
    String? submitText,
    AiSkillSnapshot? skillSnapshot,
  }) => AiToolCallState(
    callId: callId,
    name: name ?? this.name,
    arguments: arguments ?? this.arguments,
    reason: reason ?? this.reason,
    status: status ?? this.status,
    preview: preview ?? this.preview,
    error: error ?? this.error,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    approval: approval ?? this.approval,
    mediaIds: mediaIds ?? this.mediaIds,
    nsfwMediaIds: nsfwMediaIds ?? this.nsfwMediaIds,
    promptId: promptId ?? this.promptId,
    question: question ?? this.question,
    questions: questions ?? this.questions,
    submitText: submitText ?? this.submitText,
    skillSnapshot: skillSnapshot ?? this.skillSnapshot,
  );

  /// 等待批准：气泡上显示「批准 / 拒绝」。
  bool get needsApproval => status == AiToolCallStatus.pendingApproval;

  bool get isRunning => status == AiToolCallStatus.running;

  /// 展开后能看到的详情（没有就不给展开箭头）。
  String get detailText {
    if ((error ?? '').isNotEmpty) return error!;
    if ((preview ?? '').isNotEmpty) return preview!;
    return '';
  }

  /// 工具的**结果正文**（`preview`）。
  ///
  /// 与 [noteText] 分开：工具卡中"参数"与"结果"各占一块，
  /// 失败原因作为第三块"说明"；`error` 不得放到结果位置。
  String get resultText => (preview ?? '').trim();

  /// 失败 / 拒绝的**说明**（稳定错误码或消息）；成功时为空。
  String get noteText => (error ?? '').trim();

  bool get hasDetail => detailText.isNotEmpty || arguments.isNotEmpty;

  /// 这张卡是不是 `load_skill` 的**快照卡片**（有快照才画成那张卡的样子）。
  bool get hasSkillSnapshot => name == 'load_skill' && skillSnapshot != null;

  String get elapsedLabel => elapsedMs <= 0
      ? ''
      : (elapsedMs < 1000
            ? '$elapsedMs ms'
            : '${(elapsedMs / 1000).toStringAsFixed(1)} s');
}

// ---------------------------------------------------------------------------
//  ComfyUI 提交任务与实时进度
// ---------------------------------------------------------------------------

/// 一次提交给 ComfyUI 的运行（后端 `ComfySubmission`）。
class AiComfySubmission {
  final String promptId;
  final String submittedBy;

  /// 提交时用的标题（能给界面一个好认的名字）。
  final String? title;

  /// queued / running / success / error / empty / timeout
  final String status;
  final String submittedAt;
  final String? finishedAt;
  final int elapsedMs;

  /// 已经入库的产物 id（完成后才有）—— 画廊入口卡就是用它跳过去的。
  final List<int> mediaIds;
  final int? capturedPromptId;
  final String? error;
  final String? message;

  /// 这一次的**实时进度**（后端从 ComfyUI 的 WebSocket 帧里拿的）。
  ///
  /// 只在"我们自己提交、且进度 WS 连着"时才有；拿不到就是 `null`
  /// （= **进度未知**，不是 0%）。别拿它跟 `status` 混：`status` 是"跑到哪一档"，
  /// 这个是"这一档里面跑到哪一步了"。
  final AiComfyProgress? progress;

  const AiComfySubmission({
    required this.promptId,
    this.submittedBy = 'ai',
    this.title,
    this.status = 'queued',
    this.submittedAt = '',
    this.finishedAt,
    this.elapsedMs = 0,
    this.mediaIds = const [],
    this.capturedPromptId,
    this.error,
    this.message,
    this.progress,
  });

  factory AiComfySubmission.fromJson(Map<String, dynamic> json) =>
      AiComfySubmission(
        promptId: (json['promptId'] ?? '').toString(),
        submittedBy: (json['submittedBy'] ?? 'ai').toString(),
        title: json['title']?.toString(),
        status: (json['status'] ?? 'queued').toString(),
        submittedAt: (json['submittedAt'] ?? '').toString(),
        finishedAt: json['finishedAt']?.toString(),
        elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
        mediaIds:
            (json['mediaIds'] as List?)
                ?.whereType<num>()
                .map((e) => e.toInt())
                .toList() ??
            const [],
        capturedPromptId: (json['capturedPromptId'] as num?)?.toInt(),
        error: json['error']?.toString(),
        message: json['message']?.toString(),
        progress: json['progress'] is Map
            ? AiComfyProgress.fromJson(
                Map<String, dynamic>.from(json['progress'] as Map),
              )
            : null,
      );

  /// 还在跑（界面据此显示"实时进度"）。
  bool get isActive => status == 'queued' || status == 'running';

  bool get isFailed => status == 'error';

  /// 界面上的状态文案。
  String get statusLabel => switch (status) {
    'queued' => '排队中',
    'running' => '生成中',
    'success' => '已完成',
    'empty' => '已完成（无产物）',
    'error' => '失败',
    'timeout' => '仍在运行',
    _ => status,
  };

  String get elapsedLabel {
    if (elapsedMs <= 0) return '';
    final s = elapsedMs / 1000;
    return s < 60
        ? '${s.toStringAsFixed(0)} 秒'
        : '${(s / 60).toStringAsFixed(1)} 分钟';
  }

  /// 界面上显示的名字（标题 → promptId 前 8 位）。
  String get label => (title == null || title!.trim().isEmpty)
      ? '任务 ${promptId.length > 8 ? promptId.substring(0, 8) : promptId}'
      : title!;
}

/// 一次生成的**实时进度**（后端 `comfy_progress.rs` 维护，来自 ComfyUI 的 WS 帧）。
///
/// 三个"不许骗人"的地方，模型这层就把它表达清楚：
///  · [percent] 为空 = **进度未知**（ComfyUI 没发 `value/max`）—— 界面**不许**画成 0%，
///    也不许自己拿"已执行节点数/总节点数"凑一个；
///  · [nodeName] 为空时只有 [nodeId]：如实说"正在执行节点 9"，而不是编一个名字；
///  · 终态的 [percent] 保持最后一次真实读数（后端刻意不抬到 100），
///    "完成没完成"由 `status` 说，不由进度条说。
class AiComfyProgress {
  /// 这次提交在 ComfyUI 里的 prompt id。
  final String promptId;

  /// `queued` / `running` / `success` / `error` / `cancelled`（后端给的原值）。
  final String state;

  final double? value;
  final double? max;

  /// 0~100（整数，后端算好的高水位）；为空 = 未知。
  final int? percent;

  final String? nodeId;

  /// 当前步骤的可读名（提交时登记过的 API 图里 `_meta.title` → `class_type`）。
  final String? nodeName;

  final String? error;
  final String? updatedAt;

  const AiComfyProgress({
    required this.promptId,
    this.state = 'queued',
    this.value,
    this.max,
    this.percent,
    this.nodeId,
    this.nodeName,
    this.error,
    this.updatedAt,
  });

  factory AiComfyProgress.fromJson(Map<String, dynamic> json) =>
      AiComfyProgress(
        promptId: (json['promptId'] ?? '').toString(),
        state: (json['state'] ?? 'queued').toString(),
        value: (json['value'] as num?)?.toDouble(),
        max: (json['max'] as num?)?.toDouble(),
        percent: (json['percent'] as num?)?.toInt(),
        nodeId: json['nodeId']?.toString(),
        nodeName: json['nodeName']?.toString(),
        error: json['error']?.toString(),
        updatedAt: json['updatedAt']?.toString(),
      );

  bool get isRunning => state == 'running';

  /// **当前步骤**那一句人话（没有名字就只说节点 id；什么都没有就说"进度未知"）。
  ///
  /// `value/max` 有值时附带 `12/30` —— 那是 ComfyUI 自己发的采样步数，
  /// 不是我们数的节点数。
  String get stepLabel {
    final name = (nodeName != null && nodeName!.trim().isNotEmpty)
        ? nodeName!.trim()
        : (nodeId != null && nodeId!.trim().isNotEmpty
              ? '节点 ${nodeId!.trim()}'
              : null);
    final steps = (value != null && max != null && max! > 0)
        ? '${value!.round()}/${max!.round()}'
        : null;
    if (name == null && steps == null) return '进度未知';
    if (name == null) return '步骤 $steps';
    if (steps == null) return '正在执行 $name';
    return '正在执行 $name（$steps）';
  }
}

/// 实时进度快照（后端 `GET /api/capture/jobs`）。
class AiComfyJobs {
  final int queueRunning;
  final int queuePending;
  final bool comfyReachable;

  /// 队列里正在跑的那一个的名字（ComfyUI 里给工作流起的标题）。
  final String? runningLabel;

  /// 最近提交的任务（新的在前）。
  final List<AiComfySubmission> submissions;

  /// 后端现在**正在跑**的那一条（没有就是 null）。
  ///
  /// 与 `submissions[].progress` 是同一份数据源（`comfy_progress` 的 `current`），
  /// 放在顶层只是为了界面不必先找到"哪条在跑"。
  final AiComfyProgress? current;

  const AiComfyJobs({
    this.queueRunning = 0,
    this.queuePending = 0,
    this.comfyReachable = false,
    this.runningLabel,
    this.submissions = const [],
    this.current,
  });

  static const empty = AiComfyJobs();

  factory AiComfyJobs.fromJson(Map<String, dynamic> json) => AiComfyJobs(
    queueRunning: (json['queueRunning'] as num?)?.toInt() ?? 0,
    queuePending: (json['queuePending'] as num?)?.toInt() ?? 0,
    comfyReachable: json['comfyReachable'] == true,
    runningLabel: json['runningLabel']?.toString(),
    submissions:
        (json['submissions'] as List?)
            ?.whereType<Map>()
            .map(
              (e) => AiComfySubmission.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList() ??
        const [],
    current: json['current'] is Map
        ? AiComfyProgress.fromJson(
            Map<String, dynamic>.from(json['current'] as Map),
          )
        : null,
  );

  /// 有没有"正在跑"的东西 —— 界面据此决定要不要显示进度块、要不要继续轮询。
  bool get hasActivity =>
      queueRunning > 0 ||
      queuePending > 0 ||
      submissions.any((s) => s.isActive);
}

// ---------------------------------------------------------------------------
//  模型能力目录的在线更新（2026-09-23"全做了"）
//
//  链路：custom.json（手工）> remote.json（models.dev 拉取）> 内置表，逐维度合并。
//  状态 / 手动刷新 / 实测校准开关与触发都从后端读 —— 前端不存一份自己的，
//  否则就会出现"界面说更新了、后端其实没刷新"（与 NSFW 开关同一条纪律）。
// ---------------------------------------------------------------------------

/// `GET /api/ai/capabilities/status`（也用于刷新 / 开关的回读）。
class AiCapabilityStatus {
  final String version;
  final int builtinRules;
  final String? customSource;
  final String? customFetchedAt;
  final int? customEntries;
  final String? remoteSource;
  final String? remoteFetchedAt;
  final int? remoteEntries;

  /// 在线目录的年龄（小时）；null = 没有 remote.json
  final int? remoteAgeHours;
  final bool remoteStale;
  final int refreshIntervalDays;

  /// 是否允许实测校准（发真实请求；默认关）
  final bool probeEnabled;

  /// 最近一次（手动）操作的人话结果
  final String? lastMessage;

  /// 拉状态失败时的原因（界面如实显示，不静默）
  final String? error;

  const AiCapabilityStatus({
    this.version = '',
    this.builtinRules = 0,
    this.customSource,
    this.customFetchedAt,
    this.customEntries,
    this.remoteSource,
    this.remoteFetchedAt,
    this.remoteEntries,
    this.remoteAgeHours,
    this.remoteStale = false,
    this.refreshIntervalDays = 7,
    this.probeEnabled = false,
    this.lastMessage,
    this.error,
  });

  factory AiCapabilityStatus.fromJson(Map<String, dynamic> json) =>
      AiCapabilityStatus(
        version: json['version'] as String? ?? '',
        builtinRules: (json['builtinRules'] as num?)?.toInt() ?? 0,
        customSource: json['customSource'] as String?,
        customFetchedAt: json['customFetchedAt'] as String?,
        customEntries: (json['customEntries'] as num?)?.toInt(),
        remoteSource: json['remoteSource'] as String?,
        remoteFetchedAt: json['remoteFetchedAt'] as String?,
        remoteEntries: (json['remoteEntries'] as num?)?.toInt(),
        remoteAgeHours: (json['remoteAgeHours'] as num?)?.toInt(),
        remoteStale: json['remoteStale'] == true,
        refreshIntervalDays:
            (json['refreshIntervalDays'] as num?)?.toInt() ?? 7,
        probeEnabled: json['probeEnabled'] == true,
        lastMessage: json['lastMessage'] as String?,
      );

  /// 在线目录的一句话描述（界面直接显示）。
  String get remoteLabel {
    if (remoteSource == null) return '还没有在线目录';
    final h = remoteAgeHours;
    final age = h == null ? '' : (h < 24 ? '$h小时前' : '${(h / 24).round()}天前');
    return '$remoteSource · $remoteEntries 条 · $age';
  }
}

/// 单个模型的校准结果（`POST /api/ai/capabilities/probe`）。
class AiCapabilityProbeOutcome {
  final String providerId;
  final String modelId;
  final bool ok;
  final String? acceptedTop;
  final Map<String, String>? ladder;
  final bool written;
  final bool skipped;
  final String message;

  const AiCapabilityProbeOutcome({
    required this.providerId,
    required this.modelId,
    required this.ok,
    this.acceptedTop,
    this.ladder,
    this.written = false,
    this.skipped = false,
    required this.message,
  });

  factory AiCapabilityProbeOutcome.fromJson(Map<String, dynamic> json) =>
      AiCapabilityProbeOutcome(
        providerId: json['providerId'] as String? ?? '',
        modelId: json['modelId'] as String? ?? '',
        ok: json['ok'] == true,
        acceptedTop: json['acceptedTop'] as String?,
        ladder: (json['ladder'] as Map?)?.map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        ),
        written: json['written'] == true,
        skipped: json['skipped'] == true,
        message: json['message'] as String? ?? '',
      );
}

class AiCapabilityProbeResponse {
  final bool ok;
  final String message;
  final List<AiCapabilityProbeOutcome> outcomes;

  const AiCapabilityProbeResponse({
    required this.ok,
    required this.message,
    this.outcomes = const [],
  });

  factory AiCapabilityProbeResponse.fromJson(Map<String, dynamic> json) =>
      AiCapabilityProbeResponse(
        ok: json['ok'] == true,
        message: json['message'] as String? ?? '',
        outcomes:
            (json['outcomes'] as List?)
                ?.whereType<Map>()
                .map(
                  (e) => AiCapabilityProbeOutcome.fromJson(
                    Map<String, dynamic>.from(e),
                  ),
                )
                .toList() ??
            const [],
      );
}

// ---------------------------------------------------------------------------
//  跨端待办总览（`GET /api/ai/pending`，M1 定的契约；M5 起 approvals 里并进
//  手机排队的提交）
//
//  它是给"另一台设备刚连上来"用的：手机、第二个窗口、刚重启完的桌面 App ——
//  它们**没有经历**那条 SSE 事件流，所以"正在等人"的卡片（AI 的提问、需要批准的
//  调用）靠这一个接口一次补齐，而不是逐个 Run 去问。
//
//  ⚠ 键名逐字对齐 `server-rs/src/pending.rs`（那里少一个键，界面上就少一块内容）：
//    * `approvals[].askedAt` 是 **ISO 文本**；
//    * `asks[].askedAt` 是 **epoch 毫秒**（数字）。
//  两个 `askedAt` 类型不同，别想着"统一一下"。
// ---------------------------------------------------------------------------

/// `GET /api/ai/pending` 的响应体：`{ asks: [...], approvals: [...] }`。
class AiPendingOverview {
  /// AI 还在等的提问（Rust 侧直接读 `ai_questions` 里 `status='pending'` 的行）。
  final List<AiPendingAsk> asks;

  /// 还在等批准的调用 —— **两类合成一个列表**：[AiPendingApproval] 那一份注释写了为什么。
  final List<AiPendingApproval> approvals;

  const AiPendingOverview({this.asks = const [], this.approvals = const []});

  static const empty = AiPendingOverview();

  factory AiPendingOverview.fromJson(Map<String, dynamic> json) =>
      AiPendingOverview(
        asks:
            (json['asks'] as List?)
                ?.whereType<Map>()
                .map((e) => AiPendingAsk.fromJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        approvals:
            (json['approvals'] as List?)
                ?.whereType<Map>()
                .map(
                  (e) =>
                      AiPendingApproval.fromJson(Map<String, dynamic>.from(e)),
                )
                .toList() ??
            const [],
      );

  /// 一件待办都没有（界面上"整块不占位"用得上）。
  bool get isEmpty => asks.isEmpty && approvals.isEmpty;

  /// 摘掉一条已被后端接受的审批（返回新对象，不改原对象）。
  ///
  /// 点了「批准 / 拒绝」且 `accepted=true` 之后就地摘掉它：后端那一刻**确实**
  /// 把它移出了待办（`submit_jobs` / `ai_tool_calls` 的 `approval` 当场置位），
  /// 不该等"下一次轮询刚好拉回来"才从界面上消失。
  AiPendingOverview withoutApproval(String callId) => AiPendingOverview(
    asks: asks,
    approvals: approvals.where((a) => a.callId != callId).toList(),
  );
}

/// `approvals[]` 的一条 —— 正在等人批准的调用。
///
/// **两类东西共用这一个形状**（`pending.rs` 的文件头）：
///   1. 桌面 Run 的工具调用（`ai_tool_calls.status='pending'`）；
///   2. **手机排队的提交**（M5，契约 §4.1）：`callId` 形如 `submit:<queueId>`，
///      后端把 `name` 写成它真正要干的事（`comfy_submit`）。
///
/// 为什么并成一个列表：**审批在桌面上必须看得见**，而复用的是同一条通道
/// （同一个 `POST /api/ai/tool-calls/{callId}/approve|deny`）——
/// 客户端因此不必分两路处理。
class AiPendingApproval {
  final String callId;
  final String runId;
  final String conversationId;

  /// 工具名。手机排队的提交这里是 `comfy_submit`。
  final String name;

  /// 参数原文（**JSON 文本**，不是对象）。界面只把它当一行字显示，不在这里解析。
  final String argumentsJson;

  /// **ISO 文本**（`rs.isoTime` 的口径）；后端拿不到时间时是 null。
  ///
  /// ⚠ 与 [AiPendingAsk.askedAt] 的类型不同，别互换。
  final String? askedAt;

  const AiPendingApproval({
    required this.callId,
    this.runId = '',
    this.conversationId = '',
    this.name = '',
    this.argumentsJson = '',
    this.askedAt,
  });

  factory AiPendingApproval.fromJson(Map<String, dynamic> json) =>
      AiPendingApproval(
        callId: (json['callId'] ?? '').toString(),
        runId: (json['runId'] ?? '').toString(),
        conversationId: (json['conversationId'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        argumentsJson: (json['argumentsJson'] ?? '').toString(),
        askedAt: json['askedAt']?.toString(),
      );

  /// 这条是不是**手机排上来的提交**（桌面 Run 的工具调用是 `call_00_…`）。
  ///
  /// 判据就是后端的 `call_id_for()`：`submit:<queueId>`（`submit_queue.rs`）。
  /// 界面靠它说人话（"手机排队的提交"）并提醒"手机点的那一下只是排队"。
  bool get isQueuedSubmit => callId.startsWith('submit:');
}

/// `asks[]` 的一条（提问）。
///
/// 形状与 `questions.rs::row_to_json` 逐字一致 —— 它与界面上的 [AiQuestion] 是
/// **同一份 wire 形状的两个用处**：`AiQuestion` 是"气泡里那张正在被 SSE 打的卡"
/// （会被 `copyWith` 就地改状态），而这一份是 `GET /api/ai/pending` 的**只读快照**
/// （"另一台设备刚连上来"的补卡场景，还多带一个 `askedAt`）。
class AiPendingAsk {
  final String questionId;
  final String runId;
  final String conversationId;
  final String question;
  final List<String> options;
  final bool allowFreeText;
  final bool answered;

  /// **epoch 毫秒**（数字）。别当成 ISO 文本 —— 审批那一份才是 ISO。
  final int askedAt;

  final int index;
  final int total;
  final String groupId;
  final bool multiSelect;

  /// 下面这几个是**可空键**：后端没有就整个键不出现（`explicitNulls = false`）。
  final String? header;
  final String? answer;
  final int? optionIndex;
  final List<int> optionIndexes;

  const AiPendingAsk({
    required this.questionId,
    this.runId = '',
    this.conversationId = '',
    this.question = '',
    this.options = const [],
    this.allowFreeText = true,
    this.answered = false,
    this.askedAt = 0,
    this.index = 0,
    this.total = 1,
    this.groupId = '',
    this.multiSelect = false,
    this.header,
    this.answer,
    this.optionIndex,
    this.optionIndexes = const [],
  });

  factory AiPendingAsk.fromJson(Map<String, dynamic> json) => AiPendingAsk(
    questionId: (json['questionId'] ?? '').toString(),
    runId: (json['runId'] ?? '').toString(),
    conversationId: (json['conversationId'] ?? '').toString(),
    question: (json['question'] ?? '').toString(),
    options:
        (json['options'] as List?)?.map((e) => e.toString()).toList() ??
        const [],
    allowFreeText: json['allowFreeText'] != false,
    answered: json['answered'] == true,
    askedAt: (json['askedAt'] as num?)?.toInt() ?? 0,
    index: (json['index'] as num?)?.toInt() ?? 0,
    total: (json['total'] as num?)?.toInt() ?? 1,
    groupId: (json['groupId'] ?? '').toString(),
    multiSelect: json['multiSelect'] == true,
    header: json['header']?.toString(),
    answer: json['answer']?.toString(),
    optionIndex: (json['optionIndex'] as num?)?.toInt(),
    optionIndexes:
        (json['optionIndexes'] as List?)
            ?.whereType<num>()
            .map((e) => e.toInt())
            .toList() ??
        const [],
  );
}

// ---------------------------------------------------------------------------
//  会话状态（S2）：跨轮次保留的当前任务 / 计划 / 事实 / 未决问题
// ---------------------------------------------------------------------------

/// 计划里的一步（状态取 `pending` / `doing` / `done` / `blocked`）。
class AiSessionPlanStep {
  final String step;
  final String status;

  const AiSessionPlanStep({required this.step, this.status = 'pending'});

  factory AiSessionPlanStep.fromJson(Map<String, dynamic> json) =>
      AiSessionPlanStep(
        step: (json['step'] ?? '').toString(),
        status: (json['status'] ?? 'pending').toString(),
      );

  /// 界面上那一行状态字（与后端 `session_state::status_marker` 同一套口径）。
  String get statusLabel => switch (status) {
    'done' => '已完成',
    'doing' => '进行中',
    'blocked' => '被卡住',
    _ => '待办',
  };
}

/// 一条已确认的事实：键 + 值 + **来源与时间**（模型写的，还是 Run 收尾自动沉淀的）。
///
/// 旧状态文件没有 `source` / `at` —— 缺省即空串，界面就不显示那截后缀。
class AiSessionFact {
  final String key;
  final String value;
  final String source;

  /// ISO8601（UTC），例如 `2026-12-08T12:55:55.042Z`。
  final String at;

  const AiSessionFact({
    required this.key,
    required this.value,
    this.source = '',
    this.at = '',
  });

  factory AiSessionFact.fromJson(Map<String, dynamic> json) => AiSessionFact(
    key: (json['key'] ?? '').toString(),
    value: (json['value'] ?? '').toString(),
    source: (json['source'] ?? '').toString(),
    at: (json['at'] ?? '').toString(),
  );

  /// 界面上那截后缀（`模型 · 12-08`）；两项都没有时是空串。
  ///
  /// 只取日期不换算时区：`at` 是 UTC，但这一栏的用途是"这条是哪天记的"，
  /// 跨零点的几小时误差比在侧栏里塞一个时区标注更不碍事。
  String get metaLabel {
    final parts = <String>[
      if (source.trim().isNotEmpty) source.trim(),
      if (at.length >= 10) at.substring(5, 10),
    ];
    return parts.join(' · ');
  }
}

/// 这个会话里加载过的一份 Skill（名称 + 正文指纹 + 时间）。
///
/// 手指纹与 Run 的 `skill_snapshot`、快照卡同一个口径（文件原文 sha256 前 16 位），
/// 界面只显示前 8 位 —— 空间不够，且足够区分。
class AiLoadedSkill {
  final String name;
  final String digest;
  final String at;

  const AiLoadedSkill({required this.name, this.digest = '', this.at = ''});

  factory AiLoadedSkill.fromJson(Map<String, dynamic> json) => AiLoadedSkill(
    name: (json['name'] ?? '').toString(),
    digest: (json['digest'] ?? '').toString(),
    at: (json['at'] ?? '').toString(),
  );

  String get shortDigest => digest.length > 8 ? digest.substring(0, 8) : digest;
}

/// 会话状态（只读；写只走模型的 `session_state` 工具）。
class AiSessionState {
  final String task;
  final List<AiSessionPlanStep> plan;
  final List<AiSessionFact> facts;
  final List<AiLoadedSkill> loadedSkills;

  /// 本会话累计计数（`runs` / `toolCalls`）；只做展示，不参与额度。
  final Map<String, int> counters;
  final List<String> openQuestions;
  final String updatedAt;
  final int doneSteps;

  const AiSessionState({
    this.task = '',
    this.plan = const [],
    this.facts = const [],
    this.loadedSkills = const [],
    this.counters = const {},
    this.openQuestions = const [],
    this.updatedAt = '',
    this.doneSteps = 0,
  });

  factory AiSessionState.fromJson(Map<String, dynamic> json) => AiSessionState(
    task: (json['task'] ?? '').toString(),
    plan:
        (json['plan'] as List?)
            ?.whereType<Map>()
            .map(
              (e) => AiSessionPlanStep.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList() ??
        const [],
    facts:
        (json['facts'] as List?)
            ?.whereType<Map>()
            .map((e) => AiSessionFact.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const [],
    loadedSkills:
        (json['loadedSkills'] as List?)
            ?.whereType<Map>()
            .map((e) => AiLoadedSkill.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const [],
    counters: {
      for (final entry
          in ((json['counters'] as Map?) ?? const <String, dynamic>{}).entries)
        entry.key.toString(): (entry.value as num?)?.toInt() ?? 0,
    },
    openQuestions:
        (json['openQuestions'] as List?)
            ?.map((e) => e.toString())
            .where((e) => e.trim().isNotEmpty)
            .toList() ??
        const [],
    updatedAt: (json['updatedAt'] ?? '').toString(),
    doneSteps: (json['doneSteps'] as num?)?.toInt() ?? 0,
  );

  /// 累计计数的界面文字（`3 轮 · 21 次工具调用`）；没有计数时是空串。
  String get countersLabel {
    final runs = counters['runs'] ?? 0;
    final calls = counters['toolCalls'] ?? 0;
    final parts = <String>[
      if (runs > 0) '$runs 轮',
      if (calls > 0) '$calls 次工具调用',
    ];
    return parts.join(' · ');
  }

  /// 一条都没有：界面上说"还没开始记录"，而不是画一个空壳。
  bool get isEmpty =>
      task.trim().isEmpty &&
      plan.isEmpty &&
      facts.isEmpty &&
      loadedSkills.isEmpty &&
      counters.isEmpty &&
      openQuestions.isEmpty;
}
