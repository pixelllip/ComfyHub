package com.comfyhub.harness.agent

import com.comfyhub.harness.attachment.Base64Codec
import com.comfyhub.harness.attachment.InlineBudget
import com.comfyhub.harness.event.RunEvent
import com.comfyhub.harness.event.RunEventBus
import com.comfyhub.harness.event.RunEventType
import com.comfyhub.harness.event.payload
import com.comfyhub.harness.kit.KitModel
import com.comfyhub.harness.kit.RunKit
import com.comfyhub.harness.kit.RunKitGuard
import com.comfyhub.harness.kit.KitStatus
import com.comfyhub.harness.net.HttpTransport
import com.comfyhub.harness.protocol.Adapters
import com.comfyhub.harness.protocol.AiApiRef
import com.comfyhub.harness.protocol.AttachmentKindRef
import com.comfyhub.harness.protocol.ChatAttachment
import com.comfyhub.harness.protocol.ChatTurn
import com.comfyhub.harness.protocol.ReasoningEffort
import com.comfyhub.harness.protocol.ReasoningRequest
import com.comfyhub.harness.protocol.StreamEvent
import com.comfyhub.harness.protocol.ThinkingFormat
import com.comfyhub.harness.protocol.ToolCallRef
import com.comfyhub.harness.protocol.ToolSpec
import com.comfyhub.harness.store.ConversationRecord
import com.comfyhub.harness.store.HarnessStore
import com.comfyhub.harness.store.MessageStatus
import com.comfyhub.harness.store.PartType
import com.comfyhub.harness.store.RunStatus
import com.comfyhub.harness.store.Timestamps
import com.comfyhub.harness.text.TitleStripper
import com.comfyhub.harness.tools.HarnessFiles
import com.comfyhub.harness.tools.MobileAskGate
import com.comfyhub.harness.tools.MobileToolRegistry
import com.comfyhub.harness.tools.SecretLookup
import com.comfyhub.harness.tools.ToolCallRequest
import com.comfyhub.harness.tools.ToolContext
import com.comfyhub.harness.tools.ToolOutcome
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/**
 * 一次 Run 的输入。
 *
 * ⚠ Provider 的 **baseUrl / api / secret 由调用方给**（不是从 kit 里读）：
 * kit 的 `models[]` **刻意不带 base_url 与凭据引用**（契约 §5：手机拿了没用还多漏一样）。
 * M6（凭据）落地后由平台通道从设置里注入；在那之前，界面必须显式给。
 */
data class RunRequest(
    val conversationId: String,
    val providerId: String,
    val modelId: String,
    val api: AiApiRef,
    /** Provider 的端点（上游模型）。 */
    val baseUrl: String,
    /** 桌面后端地址（长期记忆 / 附件 / 同步都在这台桌面上；与 provider 的 baseUrl 不是一回事）。 */
    val desktopBaseUrl: String = "",
    /** 桌面配对令牌（写长期记忆等入站请求要带）。 */
    val authToken: String? = null,
    val credentialRef: String? = null,
    /** Provider 的额外请求头（每一次上游请求都带，例如 OpenCode 的 `x-opencode-session`）。 */
    val headers: Map<String, String> = emptyMap(),
    /** Provider 的额外查询参数（追加在每一次请求的 URL 上）。 */
    val query: Map<String, String> = emptyMap(),
    /** 本次 Run 用的规则工件（**必须来自 run-kit**，R13）。 */
    val kit: RunKit,
    val userText: String,
    /**
     * 用户**看到的**那段正文（`@` 卡片块与 `/技能` 标记已经剥掉）；缺省 = [userText]。
     *
     * 为什么要分两个：`userText` 是**给模型**的完整正文（卡正文 + 用户这句话），
     * 而界面上那条气泡只该显示用户自己敲的字 —— 卡片由 [mentions] 画成小卡片。
     * 只写 `userText` 的表现是"刚发出去时是小卡片，重开会话就变回一大段卡正文"。
     */
    val displayText: String? = null,
    /** `@` 卡片 / `/技能` 的发送时快照，落成用户消息的有序块（`mention`）。 */
    val mentions: List<MentionSpec> = emptyList(),
    /**
     * 用户随这条消息发来的附件（**本机文件路径**）。
     *
     * 手机上的附件先由 Flutter 上传到桌面（缩略图、入库都在那边），但本次 Run 由
     * **本机 harness** 执行 —— 桌面那份 URL 它拿不到（离线时更拿不到）。界面因此把
     * 选中时的本机路径一起传下来，这里直接读字节内联给模型。没有路径 / 文件不在了
     * 就**如实记一条"没随本次请求发送"**，绝不静默丢掉（R9）。
     */
    val attachments: List<AttachmentInput> = emptyList(),
    val reasoningEffort: ReasoningEffort? = null,
    /**
     * 单次回复的工具轮数上限。
     *
     * **8 → 25（2026-09-27）**：与桌面 `ToolPolicyConfig.DEFAULT_MAX_TOOL_STEPS` 同值。
     * 手机上不去读桌面那份 policy（离线也要能跑），所以这里是"两处同值"的约定 ——
     * 改一处要同时改另一处（`server-rs/src/policy.rs` 的 `DEFAULT_MAX_TOOL_STEPS`）。
     */
    val maxSteps: Int = 25,
    val maxContinuations: Int = 2,
    /**
     * 调用方（平台通道 / 界面）**自己指定**的消息主键。
     *
     * 为什么要有这两个字段：界面在"发出请求"的同一刻就会乐观插一条用户气泡 + 一条空的
     * 助手流式气泡，随后的 `text.delta` 事件要靠 `messageId` **找到**那条气泡往上写。
     * 所以这里必须用调用方给的 id 落库，否则界面手里那个 id 与库里对不上，
     * 表现是"事件一条不少，界面上却一个字都不长"。
     * 传 null 就自己生成（单测与"不用乐观渲染"的调用方）。
     */
    val userMessageId: String? = null,
    val assistantMessageId: String? = null,
)

/**
 * [HarnessRunner.start] 的返回值：一次 Run 的**全部句柄**。
 *
 * 只给 `runId` 是不够的 —— 界面还要拿 [assistantMessageId] 去订阅 / 关联重试
 * （桌面侧对应 `AiRunStart.assistantMessageId`），拿 [userMessageId] 去认自己乐观插的那条。
 */
data class StartedRun(
    val runId: String,
    val conversationId: String,
    val userMessageId: String,
    val assistantMessageId: String,
)

/** 一次 Run 的结果摘要（给平台通道回话用）。 */
data class RunOutcome(
    val runId: String,
    val assistantMessageId: String,
    val status: String,
    val text: String,
    val errorCode: String? = null,
)

/**
 * 一条 `@` 卡片 / `/技能` 引用（用户消息里的 `mention` 块）。
 *
 * 与桌面 `POST /api/ai/conversations/{id}/runs` 的 `mentions[]` **同一套键名**
 * （`docs/ai-tools-and-skills.md` §2.0.2）：手机只是把"发送那一刻的快照"落进本地库，
 * 界面据此画小卡片、点开看当时的卡正文。
 *
 * ⚠ 桌面对 `skill` 是**现读磁盘**取正文（不采信前端）；手机没有那份文件，
 * 所以这里也**不编正文** —— 只记 `kind` / `name`，要正文时由模型自己去 `load_skill`
 * （手机侧那个工具读的是本机投放口，取不到就如实报 `SKILL_NOT_FOUND`）。
 */
data class MentionSpec(
    val kind: String,
    val name: String,
    /** 卡片正文块（给模型看的原文）；技能不需要，手机也拿不到。 */
    val modelText: String? = null,
    /** 发送那一刻的卡片快照（原样 JSON 文本；界面弹窗只读）。 */
    val snapshotJson: String? = null,
)

/**
 * 一条随消息发来的附件（平台通道传下来的**本机路径**）。
 *
 * `id` 是桌面附件库里的 id（缩略图 / 落块 / 排队提交都要用它）；`path` 是手机本地
 * 那份文件，给本机模型内联用。`mimeType` 与 `modality` 由 Flutter 在选文件时给出，
 * harness 仍会按 `image/` 前缀再判一次 —— 不能只信调用方。
 */
data class AttachmentInput(
    val id: String,
    val path: String,
    val name: String,
    val mimeType: String,
    val sizeBytes: Long = 0,
    val modality: String? = null,
)

/**
 * 手机端 harness 的**主循环**（M3 的核心）。
 *
 * 结构照搬桌面 `HarnessRunner`，只保留手机能履行的那部分：
 * 上游流式调用 → 事件流（同一套 RunEvent 协议）→ 工具循环 → 本地落库 → **R6 的三条失败纪律**。
 *
 * ```
 * run.started → message.started
 *   ┌─ 每一轮：拼上下文 → 流式收（text.delta / reasoning.delta / tool 分片）
 *   │    有工具调用 → tool.requested/started/completed|failed → 结果回填 → 下一轮
 *   └─ 没有工具调用 → 收口
 * message.completed → run.completed（失败/取消则 run.failed / run.cancelled）
 * ```
 *
 * **R6：失败/取消时"已经说出去的话一个字都不能丢"** —— 三条纪律都在 [rescueAlreadySaid]：
 *  ① 正文必须落块（`PartSink.flushInflight`）；② 标题缓冲要 flush；③ 正文绝不抹成空串。
 */
class HarnessRunner(
    private val store: HarnessStore,
    val bus: RunEventBus = RunEventBus(),
    private val tools: MobileToolRegistry,
    private val transport: HttpTransport,
    private val files: HarnessFiles,
    private val askGate: MobileAskGate = MobileAskGate(),
    /**
     * `credential_ref` → 密钥（Android Keystore 实现由平台通道注入；M6）。
     *
     * ⚠ 返回 [SecretLookup] 而不是 `String?`：**"没配"与"解不开"是两件事**（AIH-015）。
     * 没配 ⇒ 这条上游不需要 key；解不开 ⇒ 要**当场说清楚**（见 [execute] 里的那一段），
     * 否则一次"密钥坏了"会退化成莫名其妙的 401。
     */
    private val secretLookup: (String?) -> SecretLookup = { SecretLookup.Missing },
    /**
     * 桌面上那份 skill（手机本地没有时 `load_skill` 去取）。
     *
     * `null` = 这台手机还没连过桌面：那时只认本机投放口，取不到的会**如实说**原因。
     */
    private val remoteSkills: com.comfyhub.harness.tools.RemoteSkills? = null,
    /**
     * 一次 Run 收尾（正常 / 失败 / 取消都算）时回调一次，给平台层收掉前台服务与通知。
     *
     * 用 [runId] 而不是整个 outcome：平台层只需要知道"哪一条结束了"，
     * 成败细节已经在库里、事件流里，不需要再抄一份。
     */
    private val onFinished: ((String) -> Unit)? = null,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
    private val upstream: UpstreamClient = UpstreamClient(transport),
) {

    private val jobs = ConcurrentHashMap<String, Job>()

    /**
     * 等人批准的调用（`callId -> true/false`）。
     *
     * 与桌面 `ToolApprovalGate.open(callId)` 同一语义：**先开闸门、再发
     * `tool.requested`**，这样用户点得再快也不会落空（R8）。
     * 超时与取消一律按拒绝处理（[APPROVAL_TIMEOUT_MS]）。
     */
    private val approvalGates = ConcurrentHashMap<String, CompletableDeferred<Boolean>>()

    /** 界面点了「批准 / 拒绝」。闸门不存在（已超时 / 已收尾）回 false。 */
    fun answerToolApproval(callId: String, approved: Boolean): Boolean =
        approvalGates[callId]?.complete(approved) ?: false

    /** 库里每条消息保留多少事件（与桌面 `HarnessRunner.EVENT_KEEP` / 手机 store 同值，R5）。 */
    private val eventKeep = HarnessStore.EVENT_KEEP

    /** 工具审批最多等人多久（5 分钟）；超时按拒绝，绝不让 Run 永远挂着。 */
    private val approvalTimeoutMs = 5 * 60 * 1000L

    /** 用户点了「跳过」：与"没回答"同语义（Run 继续，模型据已有信息往下做）。 */
    fun skipQuestion(questionId: String): Boolean = askGate.skip(questionId)

    init {
        // 作答 / 跳过**立刻**发 `user.question.answered`（与桌面那个 HTTP 端点同形）：
        // 同一张卡可能开在多个界面上，等工具轮询到再发就会出现"这边已答、那边还在等"。
        askGate.onAnswered = { questionId, runId, answer ->
            bus.emit(
                runId,
                RunEventType.USER_QUESTION_ANSWERED,
                buildJsonObject {
                    put("questionId", questionId)
                    put("answer", answer.text)
                    if (answer.skipped) put("skipped", true)
                },
            )
        }
    }

    // -----------------------------------------------------------------------
    //  生命周期
    // -----------------------------------------------------------------------

    /**
     * 后台起一次 Run（平台通道用这个；事件从 [bus] 走 EventChannel）。
     *
     * 返回 [StartedRun]（不是光一个 `runId`）：界面在同一刻就要用
     * `conversationId` + 两个 `messageId` 去认自己乐观插的那些气泡。
     * 建库与 `bus.open` 都在返回**之前**完成 —— 所以 Dart 拿到返回值再订阅，
     * 一定来得及收到第一个事件。
     */
    fun start(request: RunRequest, onStarted: ((String) -> Unit)? = null): StartedRun {
        val prepared = prepare(request)
        // 在**起协程之前**同步回调：平台层要在这里起前台服务 / 打屏幕常亮。
        // 放到 start 返回之后做会有一场竞态 —— 极快失败（缺 key / 参数错）的 Run
        // 可能先触发 onFinished，再被外层补上一个"正在生成"的服务，通知就永远挂着。
        onStarted?.invoke(prepared.runId)
        jobs[prepared.runId] = scope.launch {
            try {
                execute(prepared)
            } finally {
                // 无论正常 / 失败 / 取消都要走到这里：不收掉服务，通知会一直挂着
                // （用户看到"正在生成"却早就不跑了）。
                runCatching { onFinished?.invoke(prepared.runId) }
            }
        }
        return StartedRun(
            runId = prepared.runId,
            conversationId = prepared.request.conversationId,
            userMessageId = prepared.userMessageId,
            assistantMessageId = prepared.assistantMessageId,
        )
    }

    /**
     * 前台跑完一次 Run（单测与"同步等结果"的调用方用这个）。
     *
     * 返回值是 [RunOutcome]，**失败也算正常返回**（不抛）：失败的事实写在事件流与库里，
     * 抛异常只会让调用方多一层没用的 try/catch。
     */
    suspend fun run(request: RunRequest): RunOutcome {
        val prepared = prepare(request)
        return execute(prepared)
    }

    fun cancel(runId: String): Boolean {
        val job = jobs[runId] ?: return false
        // 先把这条 Run 上还挂着的提问放掉：用户点了「停止」，那张卡不该继续"等你回答"
        // （再点跳过就只剩"提问不存在或已过期"，2026-11-16 真机）。
        askGate.cancelRun(runId)
        job.cancel()
        return true
    }

    fun isRunning(runId: String): Boolean = jobs[runId]?.isActive == true

    fun shutdown() {
        scope.coroutineContext[Job]?.cancelChildren()
        jobs.clear()
        // 进程里的闸门不会再有界面的作答进来了
        askGate.cancelAll()
    }

    /** 待回答的提问（界面答完之后调 [MobileAskGate.answer]）。 */
    fun answerQuestion(questionId: String, text: String, optionIndex: Int? = null): Boolean =
        askGate.answer(questionId, text, optionIndex)

    // -----------------------------------------------------------------------
    //  建会话 / 建 Run（写库与事件都在这里，execute 只管跑）
    // -----------------------------------------------------------------------

    private data class Prepared(
        val runId: String,
        val request: RunRequest,
        val userMessageId: String,
        val assistantMessageId: String,
    )

    private fun prepare(request: RunRequest): Prepared {
        // 会话不存在就按**调用方给的 id** 建（不是另起一个，否则界面拿的 id 与库里对不上）
        val conversation = store.getConversation(request.conversationId)
            ?: store.createConversation(
                id = request.conversationId,
                providerId = request.providerId,
                modelId = request.modelId,
                promptVersion = request.kit.promptVersion,
            )

        // 用户轮先落库（它是历史的一部分），再建助手占位（状态 streaming）。
        // 两条都用**调用方给的 id**（给了的话）：界面已经按这两个 id 插好气泡了
        val user = store.appendMessage(
            conversationId = conversation.id,
            role = "user",
            text = request.userText,
            id = request.userMessageId ?: Timestamps.newId(),
        )
        writeUserParts(user.id, request)
        val assistant = store.appendMessage(
            conversationId = conversation.id,
            role = "assistant",
            text = null,
            status = MessageStatus.STREAMING,
            providerId = request.providerId,
            modelId = request.modelId,
            id = request.assistantMessageId ?: Timestamps.newId(),
        )
        val run = store.createRun(
            conversationId = conversation.id,
            providerId = request.providerId,
            modelId = request.modelId,
            userMessageId = user.id,
            assistantMessageId = assistant.id,
            promptVersion = request.kit.promptVersion,
            reasoningEffort = request.reasoningEffort?.wire,
        )
        // 事件总线**在这里就 open**（不是等 execute 跑起来）：
        // 平台通道那侧 `startRun` 一返回，Dart 立刻就会订阅这个 runId ——
        // 若总线还没开，那次订阅会落到"从库里回放"的分支上，于是**一个实时事件都收不到**。
        bus.open(run.id)
        return Prepared(run.id, request.copy(conversationId = conversation.id), user.id, assistant.id)
    }

    /**
     * 用户消息的有序块：`@` 卡片 / `/技能` 的 `mention` + **用户看到的正文**（`text`）。
     *
     * 为什么非有不可（2026-11-07 用户报的现象）：只写 `text` 的话，界面上那条气泡在
     * "刚发出去"时靠内存里的乐观状态画成小卡片，**重开会话**读回库就只剩一大段卡正文 ——
     * 同一句话在两个时刻长得不一样。桌面是完整的（`POST /runs` 会落
     * `mention` 块 + `text(displayText)`），手机要跟它对齐。
     *
     * 三条纪律：
     * ① **没有任何引用、且用户看到的与发出去的相同 → 不落块**（老行为一个字节都不变，
     *    也省掉每条消息多几行上行）；
     * ② 只要落了块，就**必须**落那条 `text` 块 —— 前端在 `parts` 非空时**只渲染 parts**，
     *    少写它等于把用户敲的字弄丢；
     * ③ `message.text` 仍写**完整正文**（含卡正文）：手机的历史轮是直接拿 `text` 拼的
     *    （不像桌面会按块拼回来），改它就会让模型看不到卡正文。
     */
    private fun writeUserParts(messageId: String, request: RunRequest) {
        val display = request.displayText ?: request.userText
        if (request.mentions.isEmpty() && request.attachments.isEmpty() && display == request.userText) return
        var ordinal = 0
        // 附件块放在最前面：界面的消息气泡按块顺序画，缩略图在正文前（与桌面同序）。
        // `text` 存原始文件名 —— 历史里只有 attachmentId 时界面靠它显示可读的名字。
        for (attachment in request.attachments) {
            if (attachment.id.isBlank()) continue // 没有 id 的占位画不出图，落下去只是垃圾行
            store.appendPart(
                messageId = messageId,
                ordinal = ordinal++,
                type = PartType.ATTACHMENT,
                text = attachment.name,
                attachmentId = attachment.id,
            )
        }
        for (mention in request.mentions) {
            if (mention.name.isBlank()) continue // 没有名字就画不出卡片，落下去只是垃圾行
            store.appendPart(
                messageId = messageId,
                ordinal = ordinal++,
                type = PartType.MENTION,
                jsonPayload = mentionPayload(mention),
            )
        }
        store.appendPart(messageId, ordinal, PartType.TEXT, text = display)
    }

    /** 一条 `mention` 块的 `json_payload`（键名与桌面 `prepare_mentions` 对齐）。 */
    private fun mentionPayload(mention: MentionSpec): String = buildJsonObject {
        put("kind", mention.kind)
        put("name", mention.name)
        mention.modelText?.takeIf { it.isNotBlank() }?.let { put("modelText", it) }
        // 快照是**发送那一刻**的只读副本：能解析就原样嵌进去（界面弹窗要的是对象）。
        // 解析不了就只丢这一份快照 —— 卡片本身、正文、模型看到的内容都不受影响。
        mention.snapshotJson?.let { raw ->
            runCatching { Json.parseToJsonElement(raw) }.getOrNull()?.let { put("snapshot", it) }
        }
    }.toString()

    /** 本次消息的附件内联计划：真发出去的 + 没发出去的名字（后者必须说出来）。 */
    private data class InlineAttachmentPlan(
        val attachments: List<ChatAttachment>,
        val skipped: List<String>,
    )

    /**
     * 把本机文件读成模型能吃的 `ChatAttachment`（目前只有图片内联）。
     *
     * 三条判据都**必须**在发请求前过一遍，任何一条不满足都记进 [InlineAttachmentPlan.skipped]：
     *  1. 模型声明了 `image` 模态，且该协议的图片传输方式里有 `inline_base64`
     *     （不满足就根本不该发，发出去只会换回 400）；
     *  2. 单文件 ≤ run-kit 下发的 `perImageBytes`，累计 ≤ `totalBytes`
     *     （与桌面同一套预算，避免"桌面发得出、手机发不出"）；
     *  3. 文件真的在（路径失效 / 用户清过缓存）。
     */
    private fun inlineAttachments(request: RunRequest, model: KitModel?): InlineAttachmentPlan {
        if (request.attachments.isEmpty()) return InlineAttachmentPlan(emptyList(), emptyList())
        val canInlineImage = model?.inputModalities?.contains("image") == true &&
            model.attachmentTransports["image"]?.contains("inline_base64") == true
        if (!canInlineImage) {
            return InlineAttachmentPlan(emptyList(), request.attachments.map { it.name })
        }
        val limits = request.kit.inlineBudget
        var total = 0L
        val sent = mutableListOf<ChatAttachment>()
        val skipped = mutableListOf<String>()
        for (attachment in request.attachments) {
            val isImage = attachment.modality == "image" ||
                attachment.mimeType.startsWith("image/", ignoreCase = true)
            if (!isImage) {
                skipped += attachment.name
                continue
            }
            val file = File(attachment.path)
            val size = runCatching { file.length() }.getOrDefault(0L)
            if (!file.isFile || size <= 0L || size > limits.perImageBytes || total + size > limits.totalBytes) {
                skipped += attachment.name
                continue
            }
            val bytes = runCatching { file.readBytes() }.getOrNull()
            if (bytes == null || bytes.isEmpty()) {
                skipped += attachment.name
                continue
            }
            total += size
            sent += ChatAttachment(
                kind = AttachmentKindRef.IMAGE,
                mimeType = attachment.mimeType.ifBlank { "image/jpeg" },
                base64 = Base64Codec.encode(bytes),
                fileName = attachment.name,
            )
        }
        return InlineAttachmentPlan(sent, skipped)
    }

    // -----------------------------------------------------------------------
    //  主循环
    // -----------------------------------------------------------------------

    private suspend fun execute(prepared: Prepared): RunOutcome = withContext(Dispatchers.Default) {
        val runId = prepared.runId
        val request = prepared.request
        val assistantId = prepared.assistantMessageId
        val conversationId = request.conversationId

        val events = store.EventBatcher(runId)
        fun emit(type: String, body: JsonObject) {
            val event: RunEvent = bus.emit(runId, type, body) ?: return
            events.add(event.seq, type, event.payload.toString())
        }

        // 已说出的正文 / 思考：**声明在 try 外面**，失败分支要用它把已经产生的部分保留下来
        val text = StringBuilder()
        val reasoning = StringBuilder()

        // 有序块落库器（同样声明在 try 外面）：失败 / 取消时要能补落"这一轮已经流出去、
        // 但还没落成 part"的那一段
        val parts = PartSink(store, assistantId)

        // 标题摘取状态机：按 Run 建，但**声明在 try 外面** —— 失败 / 取消时要把缓冲里
        // 压着的那一小段放出来（那也是模型说过的话）
        var titleStripper: TitleStripper? = null
        var status = RunStatus.RUNNING
        var errorCode: String? = null
        var errorMessage: String? = null
        val startedAtMs = System.currentTimeMillis()
        // token 用量**多轮累加**（与桌面同口径：工具循环里每一轮都要加进去）
        var usageTotal = EventPayloads.usage(0, 0)
        // 节点累计统计（与桌面 RunMetrics / stats.updated 同名同义）
        var completedSteps = 0
        var llmMs = 0L
        var toolMs = 0L
        var ttftMs = 0L
        var ttftSteps = 0
        var decodeMs = 0L
        var decodeTokens = 0L
        var contextTokens: Long? = null

        try {
            val adapter = Adapters.of(request.api)
                ?: throw UpstreamFailure(UpstreamErrorCode.CONFIG_ERROR, "未知协议：${request.api.wire}")
            val model = request.kit.models.firstOrNull {
                it.providerId == request.providerId && it.modelId == request.modelId
            }
            val contextWindow = (model?.contextWindow ?: 128000).toLong()
            fun emitStats() {
                emit(
                    RunEventType.STATS_UPDATED,
                    EventPayloads.statsUpdated(
                        messageId = assistantId,
                        steps = completedSteps,
                        llmMs = llmMs,
                        toolMs = toolMs,
                        ttftMs = ttftMs,
                        ttftSteps = ttftSteps,
                        decodeMs = decodeMs,
                        decodeTokens = decodeTokens,
                        contextTokens = contextTokens,
                        contextWindow = contextWindow,
                        elapsedMs = System.currentTimeMillis() - startedAtMs,
                    ),
                )
            }

            // 工具清单：kit 说的 ∩ 本地实现的（没实现的不给模型看见）
            val declared = tools.declaredTo(request.kit)
            val toolSpecs = if (model?.tools == false) emptyList() else declared.map {
                ToolSpec(it.name, it.description, it.inputSchema)
            }

            emit(
                RunEventType.RUN_STARTED,
                payload(
                    "runId" to runId,
                    "conversationId" to conversationId,
                    "providerId" to request.providerId,
                    "modelId" to request.modelId,
                    // 规则的可追溯性：这次回答用的是哪版规则（契约 §3.4）
                    "kitVersion" to request.kit.kitVersion,
                    "promptVersion" to request.kit.promptVersion,
                    "nsfw" to request.kit.nsfwEnabled,
                ),
            )
            emit(RunEventType.MESSAGE_STARTED, payload("messageId" to assistantId))

            val history = store.listMessages(conversationId)
            val userMessageCount = history.count { it.role == "user" }
            val conversation = store.getConversation(conversationId)
            val wantsTitle = shouldSummarizeTitle(conversation, userMessageCount) && !request.kit.titleInstruction.isNullOrBlank()
            titleStripper = if (wantsTitle) TitleStripper(enabled = true) else null

            // 上游密钥：**解不开 ≠ 没配**（AIH-015）。解不开时当场失败并说清怎么办 ——
            // 静默按"无 key"发出去只会换回一个 401，用户看到的是"模型不认我"。
            val secret = when (val found = secretLookup(request.credentialRef)) {
                is SecretLookup.Found -> found.value
                SecretLookup.Missing -> null
                SecretLookup.Unreadable -> throw UpstreamFailure(
                    UpstreamErrorCode.CONFIG_ERROR,
                    "本机这把密钥解不开（换过系统用户 / 密钥库里的钥匙丢了）：请在这台设备上重新填一次",
                )
            }
            val reasoningRequest = buildReasoningRequest(request, model)
            val maxOutputTokens = model?.maxOutputTokens

            // 历史轮（去掉当前这条助手占位）
            val historyTurns = history.filter { it.id != assistantId }.mapNotNull { m ->
                if (m.role == "user" || (m.role == "assistant" && !m.text.isNullOrEmpty())) {
                    ChatTurn(m.role, m.text.orEmpty())
                } else {
                    null
                }
            }.toMutableList()

            // 本次消息的附件**挂在最后一条用户轮上**（它就是当前这条）。
            // 历史里更早的图片暂不重放（它们仍在桌面附件库；手机本地路径只保证当前这次），
            // 但一张都不能静默丢：超出预算 / 文件不在了会拼成一句"没随本次请求发送"。
            val inlined = inlineAttachments(request, model)
            if (inlined.attachments.isNotEmpty() || inlined.skipped.isNotEmpty()) {
                val current = historyTurns.indexOfLast { it.role == "user" }
                if (current >= 0) {
                    val turn = historyTurns[current]
                    // 附件 id 对照：模型要把某张图交给桌面排队提交（i2i / r2i）时，
                    // 只能从这条说明里拿到 id（它看不到桌面附件库）。没有内联成功也要列 ——
                    // 图在桌面上仍然可用，只是这一轮模型自己看不见它。
                    val ids = request.attachments
                        .filter { it.id.isNotBlank() }
                        .joinToString("；") { "${it.name}=id:${it.id}" }
                    val idNote = if (ids.isEmpty()) "" else "（本消息附件：$ids）"
                    val skippedNote = InlineBudget.skippedNote(inlined.skipped)
                    val extra = listOf(idNote, skippedNote).filter { it.isNotEmpty() }
                    val content = (listOf(turn.content) + extra)
                        .filter { it.isNotBlank() }
                        .joinToString("\n\n")
                    historyTurns[current] = turn.copy(
                        content = content,
                        attachments = inlined.attachments,
                    )
                }
            }

            val toolTurns = mutableListOf<ChatTurn>()
            var step = 0
            var continuations = 0
            var continueFrom: String? = null
            var finishReason: String? = null

            var titleApplied = false
            fun applyTitleOnce(title: String) {
                if (titleApplied) return
                titleApplied = true
                applyConversationTitle(runId, conversationId, title, ::emit)
            }

            while (true) {
                // 取消检查：`HttpURLConnection` 的阻塞读不是协程取消点，不主动查就一直跑到底
                currentCoroutineContext().ensureActive()
                // 上下文拼装：system（**稳定段**）→ **起标题指令（第 2 条）** → 历史 →
                // **实时数据段** → 工具轮 → 续写指令
                //
                // ⚠ 起标题指令的位置**必须**在系统提示之后、历史之前：挂到末尾会挡住
                // "最后一条消息是工具结果"这个事实，模型靠它判断"工具跑完了、该收口"（AGENTS §10.1）。
                //
                // ①（2026-12-14）：`systemPromptTail` 是桌面拆出来的**实时数据段**
                // （长期记忆 / 附件标志 / 审批档）。它挂在**历史之后**，所以它怎么变都只废
                // 自己，不会把整段历史一起作废 —— 与桌面 `executor::run_once` 同一个位置。
                // 老桌面不下发它（`null`）时整段仍在系统提示里，行为与改造前一致。
                val (stablePrompt, realtimeBlock) = splitSystemPrompt(request.kit)
                val roundTurns = buildList {
                    add(ChatTurn("system", stablePrompt))
                    if (titleStripper != null && titleStripper.title == null) {
                        add(ChatTurn("system", request.kit.titleInstruction.orEmpty()))
                    }
                    addAll(historyTurns)
                    if (realtimeBlock.isNotEmpty()) add(ChatTurn("user", realtimeBlock))
                    addAll(toolTurns)
                    continueFrom?.let { add(ChatTurn("system", request.kit.continueInstruction.orEmpty())) }
                }

                val outOfSteps = step >= request.maxSteps
                val roundTools = if (outOfSteps) emptyList() else toolSpecs
                val body = adapter.buildBody(
                    model = request.modelId,
                    messages = roundTurns,
                    stream = true,
                    reasoning = reasoningRequest,
                    tools = roundTools,
                    maxOutputTokens = maxOutputTokens,
                ).toString()

                val dedupe = ContinuationDedupe(continueFrom)
                var idle = true
                val roundText = StringBuilder()
                val stepStartedAtMs = System.currentTimeMillis()
                var firstTokenAtMs: Long? = null
                var roundUsage: JsonObject? = null
                val round = upstream.stream(
                    baseUrl = request.baseUrl,
                    api = request.api,
                    secret = secret,
                    body = body,
                    adapter = adapter,
                    extraHeaders = request.headers,
                    query = request.query,
                    conversationId = request.conversationId,
                ) { event ->
                    when (event) {
                        is StreamEvent.TextDelta -> {
                            idle = false
                            if (firstTokenAtMs == null) firstTokenAtMs = System.currentTimeMillis()
                            roundText.append(event.text)
                            val visible = titleStripper?.push(event.text) ?: event.text
                            // 标题**一摘到就落库**：这一轮后面无论怎么结束（正常/失败/取消），
                            // 已经知道的名字都不该丢
                            titleStripper?.title?.let { title -> applyTitleOnce(title) }
                            val out = dedupe.accept(visible, last = false)
                            if (out.isNotEmpty()) {
                                text.append(out)
                                parts.buffer(PartType.TEXT, out)
                                emit(RunEventType.TEXT_DELTA, payload("text" to out))
                            }
                        }
                        is StreamEvent.ReasoningDelta -> {
                            idle = false
                            if (firstTokenAtMs == null) firstTokenAtMs = System.currentTimeMillis()
                            reasoning.append(event.text)
                            parts.buffer(PartType.REASONING, event.text)
                            emit(RunEventType.REASONING_DELTA, payload("text" to event.text))
                        }
                        is StreamEvent.Usage -> {
                            // 一轮可能分几条 usage 事件（Anthropic 在开始给输入、结束给输出）；
                            // 先在轮内累加，等这一轮流结束后再和本 Run 的累计值合并。
                            roundUsage = EventPayloads.mergeUsage(
                                roundUsage ?: EventPayloads.usage(0, 0),
                                EventPayloads.usageOf(event.usage),
                            )
                        }
                        is StreamEvent.ProviderId -> Unit
                        is StreamEvent.ToolCallDelta -> {
                            idle = false
                            if (firstTokenAtMs == null) firstTokenAtMs = System.currentTimeMillis()
                        }
                    }
                }

                // 取消检查：流刚跑完也要查一次 —— 否则"取消"落在最后一轮里会被当成正常结束
                currentCoroutineContext().ensureActive()

                // 续写去重的尾巴（这一轮流完了，把压着的那一段放出来）
                val tail = dedupe.accept("", last = true)
                if (tail.isNotEmpty()) {
                    text.append(tail)
                    parts.buffer(PartType.TEXT, tail)
                    emit(RunEventType.TEXT_DELTA, payload("text" to tail))
                }
                if (continueFrom != null) continueFrom = null

                finishReason = round.outcome.finishReason

                // 正文与思考 → 有序块（一轮跑完才落块，顺序 = 到达顺序）
                parts.flushInflight()
                // 标题摘到了就写进会话（**改的一次**才算数）
                titleStripper?.title?.let { title -> applyTitleOnce(title) }

                if (idle) {
                    // 200 但一个事件都没有：如实报"上游没返回内容"，不许假装完成
                    throw UpstreamFailure(
                        UpstreamErrorCode.PROVIDER_UNREACHABLE,
                        "上游没有返回任何内容（空流）",
                    )
                }

                // 模型节点结束：更新累计用量与节点统计，界面底栏当场刷新（不等整轮收尾）。
                val stepEndedAtMs = System.currentTimeMillis()
                val stepUsage = roundUsage
                if (stepUsage != null) {
                    usageTotal = EventPayloads.mergeUsage(usageTotal, stepUsage)
                    emit(RunEventType.USAGE_UPDATED, usageTotal)
                }
                completedSteps++
                llmMs += stepEndedAtMs - stepStartedAtMs
                firstTokenAtMs?.let { first ->
                    ttftMs += first - stepStartedAtMs
                    ttftSteps++
                    val outputTokens = stepUsage?.let { EventPayloads.usageValue(it, "outputTokens") } ?: 0L
                    if (outputTokens > 0) {
                        decodeMs += stepEndedAtMs - first
                        decodeTokens += outputTokens
                    }
                }
                stepUsage?.let { usage ->
                    val inputTokens = EventPayloads.usageValue(usage, "inputTokens")
                    if (inputTokens > 0) contextTokens = inputTokens
                }
                emitStats()

                val drafts = round.toolCalls.drafts()
                if (drafts.isEmpty() || outOfSteps) {
                    // 没有工具调用（或轮数用尽）→ 收口
                    if (outOfSteps && drafts.isNotEmpty()) {
                        val note = "\n\n（已达到本次回复的工具轮数上限 ${request.maxSteps}，" +
                            "先在这里收口。你可以直接说「继续」，我再往下做。）"
                        text.append(note)
                        parts.add(PartType.TEXT, note)
                        emit(RunEventType.TEXT_DELTA, payload("text" to note))
                    }
                    // 输出被长度上限截断 → 接着写（措辞来自 run-kit，手机上不许自己写一份）
                    if (isTruncatedByOutputLimit(finishReason) &&
                        continuations < request.maxContinuations &&
                        !request.kit.continueInstruction.isNullOrBlank() &&
                        drafts.isEmpty()
                    ) {
                        // 这一轮到此为止：把标题状态机压着的缓冲放出来（那也是模型说过的话），
                        // 否则"接着写"的去重看不到上一轮的结尾，会把重复的话显示给用户
                        titleStripper?.flush()?.takeIf { it.isNotEmpty() }?.let { held ->
                            text.append(held)
                            parts.add(PartType.TEXT, held)
                            emit(RunEventType.TEXT_DELTA, payload("text" to held))
                        }
                        titleStripper?.title?.let { title -> applyTitleOnce(title) }
                        continuations++
                        continueFrom = text.toString()
                        step++
                        continue
                    }
                    break
                }

                // 工具轮：助手发起调用 → 逐个执行 → 结果回填
                step++
                val calls = drafts.map { ToolCallRef(it.callId, it.name, it.arguments) }
                toolTurns += ChatTurn("assistant", "", toolCalls = calls)
                // **一次调用一个 `tool_call` 块**，与桌面后端的形状逐字一致
                // （`{name, arguments}` + `toolCallId` = 那个 callId）。
                //
                // ⚠ 以前是一个块里塞 `[{id,name}, …]`（一整轮的调用挤在一起）：
                // 共享的 Flutter 界面按 `payload['name']` 取名字、按 `toolCallId` 配结果，
                // 于是多工具那一轮全部显示成「未知工具 · 失败」的空卡（2026-11-09 真机，
                // MOSS 那轮同时调了 `load_skill` + `list_skills`）。参数也确实丢了 ——
                // 数组里只有 id 与 name。桌面同步下来的历史行照旧由
                // `AiToolCallState.listFromParts` 兼容展开。
                calls.forEach { call ->
                    parts.add(
                        PartType.TOOL_CALL,
                        text = null,
                        toolCallId = call.id,
                        jsonPayload = toolCallPayload(call),
                    )
                }
                val ctx = ToolContext(
                    runId = runId,
                    conversationId = conversationId,
                    kit = request.kit,
                    store = store,
                    transport = transport,
                    files = files,
                    askGate = askGate,
                    emit = { type, body -> emit(type, body) },
                    // 出网工具（web_search / civitai_search）的 key 从这里取：
                    // **同一个 lambda**，不另开一个口子（凭据只在 Run 开始时快照一次）。
                    lookupSecret = secretLookup,
                    // `remember` 要写桌面的 memory.md（本机没有第二份真源）
                    desktopBaseUrl = request.desktopBaseUrl,
                    authToken = request.authToken,
                    // 本机没有的 skill 去桌面取（只读 GET；"没有"与"连不上"分开报）
                    remoteSkills = remoteSkills,
                )
                calls.forEach { call ->
                    // 先看 run-kit 给的出厂权限档，再决定"直接跑 / 等人批 / 直接拒"。
                    // 手机侧不是没有写操作：`comfy_queue_submit` 会写本机 outbox、
                    // `web_*` 会把查询发出本机 —— ASK 档必须真的等人点。
                    val access = request.kit.tool(call.name)?.access?.uppercase() ?: "ALLOW"
                    var approval = "not_required"
                    var denied: ToolOutcome? = null
                    when (access) {
                        "DENY" -> {
                            approval = "denied"
                            emit(
                                RunEventType.TOOL_REQUESTED,
                                EventPayloads.toolRequested(
                                    runId = runId,
                                    callId = call.id,
                                    name = call.name,
                                    arguments = call.arguments,
                                    approval = "denied",
                                ),
                            )
                            denied = ToolOutcome.failure(
                                "APPROVAL_DENIED",
                                "这个工具被策略禁用（DENY），没有执行。",
                            )
                        }
                        "ASK" -> {
                            approval = "pending"
                            val gate = CompletableDeferred<Boolean>()
                            approvalGates[call.id] = gate
                            emit(
                                RunEventType.TOOL_REQUESTED,
                                EventPayloads.toolRequested(
                                    runId = runId,
                                    callId = call.id,
                                    name = call.name,
                                    arguments = call.arguments,
                                    approval = "pending",
                                ),
                            )
                            val approved = withTimeoutOrNull(approvalTimeoutMs) { gate.await() } ?: false
                            approvalGates.remove(call.id)
                            approval = if (approved) "approved" else "denied"
                            if (!approved) {
                                denied = ToolOutcome.failure(
                                    "APPROVAL_DENIED",
                                    "用户没有批准这次工具调用（拒绝或超时），没有执行。",
                                )
                            }
                        }
                        else -> {
                            emit(
                                RunEventType.TOOL_REQUESTED,
                                EventPayloads.toolRequested(
                                    runId = runId,
                                    callId = call.id,
                                    name = call.name,
                                    arguments = call.arguments,
                                    approval = "not_required",
                                ),
                            )
                        }
                    }

                    val startedAt = System.currentTimeMillis()
                    // ★ 工具调用**落库**（`ai_tool_calls`）：桌面要能回答"手机那次 Run 跑过哪些工具、
                    //   成没成、花了多久"（总纲 §3.3 的 2026-09-27 拍板）。三条纪律：
                    //   ① **开始与结束都落**（status: pending → completed / failed）；
                    //   ② **失败也落行**（失败的 error 就是这次调用的结果，不是"没发生"）；
                    //   ③ 行的主键是本机 UUID（不是 `provider_call_id`：那个 id 跨 Run 会重）。
                    val toolRowId = store.startToolCall(
                        runId = runId,
                        providerCallId = call.id,
                        name = call.name,
                        argumentsJson = call.arguments,
                        approval = approval,
                    )
                    val outcome = denied ?: run {
                        emit(RunEventType.TOOL_STARTED, EventPayloads.toolStarted(call.id, call.name))
                        tools.invoke(ToolCallRequest(call.id, call.name, call.arguments), ctx)
                    }
                    val elapsed = System.currentTimeMillis() - startedAt
                    store.finishToolCall(
                        id = toolRowId,
                        status = if (outcome.ok) HarnessStore.STATUS_COMPLETED else HarnessStore.STATUS_FAILED,
                        content = outcome.content,
                        resultJson = outcome.jsonPayload?.toString(),
                        error = outcome.error,
                        elapsedMs = elapsed,
                    )
                    parts.add(
                        PartType.TOOL_RESULT,
                        text = outcome.content,
                        toolCallId = call.id,
                        jsonPayload = toolResultPayload(call.name, outcome, elapsed),
                    )
                    val (type, body) = EventPayloads.forToolOutcome(
                        callId = call.id,
                        name = call.name,
                        outcome = outcome,
                        elapsedMs = elapsed,
                    )
                    emit(type, body)
                    // 工具节点结束即刷新累计统计（耗时只算工具真正执行的那段）。
                    toolMs += elapsed
                    emitStats()
                    // 工具结果回填给模型：**当不可信数据**（横幅文案由 run-kit 下发，R7）
                    toolTurns += ChatTurn("tool", outcome.content, toolCallId = call.id)
                }

                if (step >= request.maxSteps) {
                    // 下一轮已经没有工具可用了（outOfSteps），再跑一次让模型收口
                    continue
                }
            }

            // 收尾：flush 标题缓冲（流结束时压着的那一段也是模型说的话）
            titleStripper?.flush()?.takeIf { it.isNotEmpty() }?.let { tail ->
                text.append(tail)
                parts.add(PartType.TEXT, tail)
                emit(RunEventType.TEXT_DELTA, payload("text" to tail))
            }
            titleStripper?.title?.let { title -> applyTitleOnce(title) }

            status = RunStatus.COMPLETED
            store.updateMessage(assistantId, text = text.toString(), status = MessageStatus.COMPLETE)
            store.finishRun(runId, status)
            emit(
                RunEventType.MESSAGE_COMPLETED,
                EventPayloads.messageCompleted(
                    messageId = assistantId,
                    text = text.toString(),
                    reasoning = reasoning.toString().takeIf { it.isNotEmpty() },
                    finishReason = finishReason,
                    elapsedMs = System.currentTimeMillis() - startedAtMs,
                    reasoningEffort = request.reasoningEffort?.wire,
                    steps = step,
                    parts = store.listParts(assistantId),
                    usage = usageTotal,
                ),
            )
            emit(RunEventType.RUN_COMPLETED, EventPayloads.runCompleted(runId, System.currentTimeMillis() - startedAtMs))
        } catch (e: kotlinx.coroutines.CancellationException) {
            // 取消：与失败同一条兜底（已经说出去的话一个字都不能丢）
            status = RunStatus.CANCELLED
            errorCode = "CANCELLED"
            errorMessage = "用户取消了这次回复"
            rescueAlreadySaid(assistantId, text, parts, titleStripper)
            store.updateMessage(assistantId, text = text.toString(), status = MessageStatus.CANCELLED)
            store.finishRun(runId, status, errorCode = errorCode, errorMessage = errorMessage)
            emit(
                RunEventType.MESSAGE_COMPLETED,
                EventPayloads.messageCompleted(
                    messageId = assistantId,
                    text = text.toString(),
                    reasoning = reasoning.toString().takeIf { it.isNotEmpty() },
                    finishReason = null,
                    elapsedMs = System.currentTimeMillis() - startedAtMs,
                    reasoningEffort = request.reasoningEffort?.wire,
                    steps = 0,
                    parts = store.listParts(assistantId),
                    usage = usageTotal,
                ),
            )
            emit(RunEventType.RUN_CANCELLED, EventPayloads.runCancelled(runId))
        } catch (e: Throwable) {
            val (code, message) = when (e) {
                is UpstreamFailure -> e.code to (e.message ?: "上游调用失败")
                else -> UpstreamErrorCode.PROTOCOL_ERROR to "${e::class.simpleName}: ${e.message}"
            }
            status = RunStatus.FAILED
            errorCode = code
            errorMessage = message
            rescueAlreadySaid(assistantId, text, parts, titleStripper)
            store.updateMessage(assistantId, text = text.toString(), status = MessageStatus.FAILED)
            store.finishRun(runId, status, errorCode = code, errorMessage = message)
            emit(
                RunEventType.MESSAGE_COMPLETED,
                EventPayloads.messageCompleted(
                    messageId = assistantId,
                    text = text.toString(),
                    reasoning = reasoning.toString().takeIf { it.isNotEmpty() },
                    finishReason = null,
                    elapsedMs = System.currentTimeMillis() - startedAtMs,
                    reasoningEffort = request.reasoningEffort?.wire,
                    steps = 0,
                    parts = store.listParts(assistantId),
                    usage = usageTotal,
                ),
            )
            emit(RunEventType.RUN_FAILED, EventPayloads.runFailed(runId, code, message))
        } finally {
            // 这条 Run 已经结束：它上面还没答的提问一律不可再答（卡片不该继续"等你回答"）
            askGate.cancelRun(runId)
            // P1 的纪律：事件批量落库，收尾（正常/失败/取消三条路都汇进这里）时 ①flush ②裁剪
            events.flush()
            runCatching { store.pruneEvents(runId, eventKeep) }
            bus.close(runId)
            jobs.remove(runId)
        }

        RunOutcome(
            runId = runId,
            assistantMessageId = assistantId,
            status = status,
            text = text.toString(),
            errorCode = errorCode,
        )
    }

    /**
     * **R6：失败 / 取消时"已经说出去的话一个字都不能丢"。**
     *
     * 三条纪律缺一不可（桌面 2026-09-19 的 429 现场逐条换来）：
     *  ① **正文要落块** —— 前端在 parts 非空时只渲染 parts，只写正文不落块 = 用户看不见；
     *  ② **标题缓冲要 flush** —— 第一句刚开口就断时，那压着的一段就是整段话；
     *  ③ **正文绝不抹空** —— 调用方随后的 `updateMessage` 用的是累积了内容的 [text]。
     */
    private fun rescueAlreadySaid(
        assistantId: String,
        text: StringBuilder,
        parts: PartSink,
        stripper: TitleStripper?,
    ) {
        stripper?.flush()?.takeIf { it.isNotEmpty() }?.let { held ->
            text.append(held)
            parts.buffer(PartType.TEXT, held)
        }
        parts.flushInflight()
    }

    // -----------------------------------------------------------------------
    //  小工具（纯逻辑，单测盯着）
    // -----------------------------------------------------------------------

    private fun shouldSummarizeTitle(conversation: ConversationRecord?, userMessageCount: Int): Boolean {
        if (conversation == null) return false
        // 只在"第一问"上起标题，且**只对还没起过名字的会话**
        return userMessageCount <= 1 && (conversation.title.isBlank() || conversation.title == DEFAULT_TITLE)
    }

    private fun applyConversationTitle(
        runId: String,
        conversationId: String,
        title: String,
        emit: (String, JsonObject) -> Unit,
    ) {
        store.renameConversation(conversationId, title)
        emit(
            RunEventType.CONVERSATION_UPDATED,
            payload("runId" to runId, "conversationId" to conversationId, "title" to title),
        )
    }

    private fun buildReasoningRequest(request: RunRequest, model: com.comfyhub.harness.kit.KitModel?): ReasoningRequest {
        val declared = model?.reasoning ?: false
        val levelMap = model?.thinkingEfforts.orEmpty().mapValues { (_, v) ->
            com.comfyhub.harness.protocol.LevelSpec.of(v)
                ?: com.comfyhub.harness.protocol.LevelSpec.Name(v)
        }
        val format = ThinkingFormat.parse(model?.thinkingFormat) ?: ThinkingFormat.OPENAI
        return ReasoningRequest.of(request.reasoningEffort, declared, levelMap, format)
    }

    /**
     * 工具卡片的 payload：一个调用一块（名字 + 参数），**与桌面后端同形**。
     *
     * 以前这里返回的是 `[{id, name}, …]`（一整轮挤在一个块里），界面按
     * `payload['name']` 解不出来 → 多工具轮次全是「未知工具 · 失败」的空卡，
     * 而且参数根本不在里面（2026-11-09 真机）。见上面写 `PartType.TOOL_CALL` 处。
     */
    private fun toolCallPayload(call: ToolCallRef): String = buildJsonObject {
        put("name", call.name)
        put("arguments", call.arguments)
    }.toString()

    /**
     * `tool_result` 块的 payload：**与桌面 `executor.rs::push_tool_result` 同形**。
     *
     * 桌面那块至少带 `name` / `ok`（另有 `code` / `elapsedMs` / `approval`），界面靠 `ok`
     * 判断成败、靠 `name` 显示标题。手机以前只写工具自己的结果 JSON（连 `ok` 都没有），
     * 于是重开 App / 在桌面上看那段历史时，**所有手机跑过的工具卡都显示「失败」**
     * （2026-11-09 真机：`load_skill` / `list_skills` 明明成功了）。
     *
     * 工具自己的字段（`mediaIds` / `question` / `askedAll` / `layoutTemplates`）原样并进去 ——
     * 那几个是"重开 App 之后卡片还要能画出来"的数据，不能留在外面。
     */
    private fun toolResultPayload(
        name: String,
        outcome: ToolOutcome,
        elapsedMs: Long,
    ): String = buildJsonObject {
        put("name", name)
        put("ok", outcome.ok)
        outcome.errorCode?.let { put("code", it) }
        outcome.error?.let { put("error", it) }
        put("elapsedMs", elapsedMs)
        put("approval", "not_required")
        outcome.jsonPayload?.forEach { (k, v) -> put(k, v) }
    }.toString()

    companion object {
        /** 会话还没起名时的默认标题（与 schema 的 `DEFAULT '新对话'` 同值）。 */
        const val DEFAULT_TITLE = "新对话"

        /** 续写查重窗口（与桌面 `HarnessRunner.OVERLAP_WINDOW` 同值）。 */
        const val OVERLAP_WINDOW = 80

        /**
         * 上游给出的结束原因里，哪些表示"是被输出长度上限截断的"（三家协议各不相同）。
         *
         * 移植自桌面 `HarnessRunner.isTruncatedByOutputLimit`。
         */
        fun isTruncatedByOutputLimit(finishReason: String?): Boolean = when (finishReason?.lowercase()) {
            "length", "max_tokens", "max_output_tokens", "max_output_token" -> true
            else -> false
        }

        /**
         * [previous] 的**结尾**与 [next] 的**开头**最长的重叠长度（用于去掉续写时的重复）。
         *
         * 只在 [OVERLAP_WINDOW] 范围内找：模型重复的通常是最后半句话，
         * 超过这个长度的"巧合"不值得为它付出截断正文的风险。
         */
        fun longestSuffixOverlap(previous: String?, next: String): Int {
            if (previous.isNullOrEmpty() || next.isEmpty()) return 0
            val max = minOf(next.length, OVERLAP_WINDOW)
            for (k in max downTo 1) {
                if (previous.endsWith(next.substring(0, k))) return k
            }
            return 0
        }
    }
}

/**
 * 把 kit 的 `systemPrompt` 拆成（稳定段, 实时数据段）。
 *
 * 桌面把实时段拼在整份正文的**末尾**（Rust `system_prompt::Rendered::full`），
 * 手机只需确认"它真的是后缀"，然后把它挪到历史之后 —— 两端的系统提示因此仍是
 * **同一份逐字正文**，只是摆放位置一样地分成了两截（①2026-12-14）。
 *
 * ⚠ 判据是**后缀必须真的是后缀**：两端版本错位（旧桌面 / 新手机）或字段为空时
 * **一个字都不切**，整段留在系统轮里 —— 宁可少省一点缓存，也不能把规则切走。
 */
private fun splitSystemPrompt(kit: RunKit): Pair<String, String> {
    val tail = kit.systemPromptTail.orEmpty()
    if (tail.isEmpty() || tail == kit.systemPrompt || !kit.systemPrompt.endsWith(tail)) {
        return kit.systemPrompt to ""
    }
    return kit.systemPrompt.dropLast(tail.length) to tail
}

/**
 * 续写去重（把"接着写"那一段开头重复的部分剪掉）。
 *
 * 为什么需要一个小类：判断重叠要**等看清开头那一小段**（最多 [HarnessRunner.OVERLAP_WINDOW] 个字符），
 * 而流式增量是一片片到的。所以这里压住开头、够长了才一次性放行 —— 压住的代价是
 * "续写的头几十个字符晚一点点出现"，换来的是**不会把重复的话显示给用户**。
 */
class ContinuationDedupe(private val previous: String?) {

    private val held = StringBuilder()
    private var decided = previous.isNullOrEmpty()

    /** 喂一片（[last] = true 表示这一轮结束了，剩下的全放行）。 */
    fun accept(chunk: String, last: Boolean): String {
        if (decided) return chunk
        held.append(chunk)
        if (!last && held.length <= HarnessRunner.OVERLAP_WINDOW) return ""
        val overlap = HarnessRunner.longestSuffixOverlap(previous, held.toString())
        decided = true
        val out = held.substring(overlap)
        held.setLength(0)
        return out
    }
}
