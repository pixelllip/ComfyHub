package com.comfyhub.harness.tools

import com.comfyhub.harness.kit.RunKit
import com.comfyhub.harness.net.HttpTransport
import com.comfyhub.harness.store.HarnessStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/**
 * 一次"取密钥"的结果。
 *
 * ⚠ **为什么不是 `String?`**（2026-09-27 补的一处诚实缺口）：`null` 同时表示
 * "本机没配这把 key"与"配了但**解不开**"（换过系统用户 / Keystore 里那把钥匙没了）。
 * 把后者当成前者，按两端各自的语义都是**静默降级**：
 *  - 出网工具：用户以为自己在用登录态，实际走的是免密钥 / 匿名通道（AIH-015 的原话：
 *    "把解不开当成没有"是最坏的一种安静）；
 *  - 上游调用：本该清楚的"密钥坏了"会变成一次 401，用户看到的是"模型不认我"。
 *
 * 所以取密钥这件事**必须**能把三件事分开：[Found] / [Missing] / [Unreadable]。
 */
sealed interface SecretLookup {
    /** 取到了明文（**只当场用，不许落库、不许进日志或事件**）。 */
    data class Found(val value: String) : SecretLookup

    /** 本机没配这把 key —— 这是**正常状态**（免密钥 / 匿名通道照常可用）。 */
    object Missing : SecretLookup

    /** 配了，但解不开（密钥库换了、密文坏了）—— **不许当成"没配"**。 */
    object Unreadable : SecretLookup
}

/** 取到明文就用它，其余（没配 / 解不开）都回 `null`。 */
fun SecretLookup.valueOrNull(): String? = (this as? SecretLookup.Found)?.value

/**
 * 工具调用的一次请求（模型给的原始 JSON 文本，**不替它猜类型**）。
 */
data class ToolCallRequest(val callId: String, val name: String, val argumentsJson: String)

/**
 * 工具执行结果。
 *
 * [content] 是**回给模型**的正文（会被截断），[jsonPayload] 是给界面的事件载荷
 * （例如产物入口卡只认 `mediaIds`）。
 */
data class ToolOutcome(
    val status: String,
    val content: String,
    val jsonPayload: JsonObject? = null,
    val errorCode: String? = null,
    val error: String? = null,
) {
    val ok: Boolean get() = status == "success"

    companion object {
        fun success(content: String, jsonPayload: JsonObject? = null) =
            ToolOutcome("success", content, jsonPayload)

        /**
         * 失败**如实报**（带上稳定错误码，让模型能区分"重试有用"与"永远不行"）。
         *
         * 措辞与桌面 `ToolRegistry.fail` 一致：`[工具失败:CODE] message`。
         */
        fun failure(code: String, message: String) =
            ToolOutcome("failed", "[工具失败:$code] $message", errorCode = code, error = message)
    }
}

/**
 * 手机侧的一件事：Skill 目录 + 长期记忆。
 *
 * 手机上这两样都是**本地文件**（`<files>/ai/skills` / `<files>/ai/memory.md`），
 * 与桌面是同一个约定、各自一份（`docs/mobile-harness-design.md` §3）。
 * 走接口注入是为了单测能用临时目录（也便于将来抽 commonMain）。
 */
interface HarnessFiles {
    /** skill 目录（不存在时返回空目录语义，不报错）。 */
    val skillsDir: File

    /** 长期记忆文件。 */
    val memoryFile: File
}

/** 默认布局：`<root>/ai/skills` 与 `<root>/ai/memory.md`（root 通常是 Android 的 `filesDir`）。 */
class DefaultHarnessFiles(private val root: File) : HarnessFiles {
    override val skillsDir: File get() = File(root, "ai/skills")
    override val memoryFile: File get() = File(root, "ai/memory.md")
}

/**
 * `ask_user_question` 的闸门（手机侧）。
 *
 * 与桌面的顺序硬约束一致（红线 **R8**）：**先 [open] 再发 `user.question` 事件** ——
 * 反过来的话用户手快先答，答案会落空，只能等超时。
 *
 * 三条与桌面同语义的边角：
 *  - **跳过**（[skip]）按"用户没回答"放行，但不能当成已作答；
 *  - **一次 Run 收尾**（[cancelRun]）要把这条 Run 上还挂着的提问全部放掉 ——
 *    否则用户点了「停止」之后那张卡还写着"等你回答"（点了跳过又回"提问不存在或已过期"）；
 *  - 提问的**归属**（questionId → runId）记在这里，因为工具上下文是每轮新建的。
 */
class MobileAskGate(private val timeoutMs: Long = DEFAULT_TIMEOUT_MS) {

    private val pending = ConcurrentHashMap<String, CompletableDeferred<AskAnswer>>()

    /** questionId → runId（取消 Run 时按它清理）。 */
    private val runs = ConcurrentHashMap<String, String>()

    /**
     * 作答 / 跳过时的通知（HarnessRunner 用它立刻发 `user.question.answered`）。
     *
     * 由闸门统一发（而不是等工具轮询到再发）：同一张卡可能开在多个界面上，
     * 晚一步就会出现"这边已经答了、那边还在等"。
     */
    var onAnswered: ((questionId: String, runId: String, answer: AskAnswer) -> Unit)? = null

    /**
     * 一次作答。
     *
     * [skipped] 与"回答了一个空串"必须分开：前者是"他明确不答"，
     * 后者是"他答了但内容为空"；两者的界面文案与模型提示都不同。
     */
    data class AskAnswer(val text: String, val optionIndex: Int? = null, val skipped: Boolean = false)

    /** 登记一个等回答的提问（**必须在发事件之前**调用）。 */
    fun open(questionId: String, runId: String = "") {
        if (runId.isNotBlank()) runs[questionId] = runId
        pending[questionId] = CompletableDeferred()
    }

    /** 用户答了。 */
    fun answer(questionId: String, text: String, optionIndex: Int? = null): Boolean {
        val deferred = pending[questionId] ?: return false
        val answer = AskAnswer(text, optionIndex)
        if (!deferred.complete(answer)) return false
        runs[questionId]?.takeIf { it.isNotBlank() }?.let { onAnswered?.invoke(questionId, it, answer) }
        return true
    }

    /** 用户点了「跳过」：与"没答"同语义，但界面据此显示"已跳过"。 */
    fun skip(questionId: String): Boolean {
        val deferred = pending[questionId] ?: return false
        val answer = AskAnswer("", skipped = true)
        if (!deferred.complete(answer)) return false
        runs[questionId]?.takeIf { it.isNotBlank() }?.let { onAnswered?.invoke(questionId, it, answer) }
        return true
    }

    /**
     * 非阻塞地取一条**已有结论**的提问（等答案的轮询用它，与桌面读库轮询同形）。
     *
     * 还没答 → `null`（条目留着，下次再取）；没有这条 id 也回 `null`。
     */
    fun takeDone(questionId: String): AskAnswer? {
        val deferred = pending[questionId] ?: return null
        if (!deferred.isCompleted) return null
        pending.remove(questionId)
        runs.remove(questionId)
        return deferred.getCompleted()
    }

    /** 超时 / Run 取消都算"没答"，一律按 [AskAnswer] 的空答案收尾（桌面同语义）。 */
    fun cancel(questionId: String) {
        runs.remove(questionId)
        pending.remove(questionId)?.complete(AskAnswer(""))
    }

    /** 放弃一条还在等的提问（等答案那一侧自己收尾了，之后用户再点一律回 false）。 */
    fun discard(questionId: String) {
        runs.remove(questionId)
        pending.remove(questionId)
    }

    /**
     * 一次 Run 收尾：它上面还挂着的提问**全部按"没答"放行**，并清掉登记。
     *
     * 不做这一步的后果（2026-11-16 真机）：用户点「停止」后提问卡还在等，
     * 过一会儿点「跳过」得到的却是"提问不存在或已过期"。
     */
    fun cancelRun(runId: String): Int {
        val ids = runs.filterValues { it == runId }.keys.toList()
        ids.forEach { cancel(it) }
        return ids.size
    }

    /** 进程 / 引擎销毁：所有提问都不再可能被回答。 */
    fun cancelAll(): Int {
        val ids = pending.keys.toList()
        ids.forEach { cancel(it) }
        return ids.size
    }

    /**
     * 等回答。[timeoutMs] 之后返回 null（调用方按"用户没答"处理，**不许假装答了**）。
     */
    suspend fun await(questionId: String, timeoutMs: Long = this.timeoutMs): AskAnswer? {
        val deferred = pending[questionId] ?: return null
        return kotlinx.coroutines.withTimeoutOrNull(timeoutMs) { deferred.await() }
            .also { pending.remove(questionId); runs.remove(questionId) }
    }

    /** 一次提问的等待上限（与桌面 `QUESTION_TIMEOUT_SECONDS` = 30 分钟同值）。 */
    fun timeoutMs(): Long = timeoutMs

    companion object {
        /** 与桌面 `QUESTION_TIMEOUT_SECONDS` 同值（30 分钟）。 */
        const val DEFAULT_TIMEOUT_MS = 30 * 60 * 1000L

        /** 拿到任意一条结论后再给其余题多久（与桌面 `DEFAULT_GRACE_MS` 同值）。 */
        const val GRACE_MS = 20_000L

        /** 等答案的轮询间隔（桌面读库轮询是 150ms；这里读内存，同一个数量级足够）。 */
        const val POLL_MS = 150L
    }
}

/**
 * 工具执行上下文 —— 工具 handler **只能从这里拿东西**（策略 / 存储 / 文件 / 闸门）。
 *
 * 与桌面同一条纪律（AGENTS §10）：handler 不许读环境变量或全局单例，
 * 否则"策略在 Run 开始时快照一次"这个前提就破了（用户中途改设置不该影响在飞的请求）。
 */
class ToolContext(
    val runId: String,
    val conversationId: String,
    /** 本次 Run 用的规则工件（工具清单、横幅模板、内联预算都来自它）。 */
    val kit: RunKit,
    val store: HarnessStore,
    val transport: HttpTransport,
    val files: HarnessFiles,
    val askGate: MobileAskGate,
    /** 事件出口：`emit(type, payload)` —— 与桌面同一套 RunEvent 协议。 */
    val emit: (String, JsonObject) -> Unit,
    /**
     * `credential_ref` → 密钥（Android Keystore 那条路由平台通道注入，见
     * `HarnessBridge` 的 `secretLookup`）。
     *
     * **出网工具的 key 只有这一个口子**：`web_search` 取 `keenable`、`civitai_search` 取
     * `civitai`（ref 名与桌面 `credentials::KEENABLE_REF` / `civitai::CREDENTIAL_REF` 同名）。
     * 工具 handler 不许自己去读环境变量或全局单例（与桌面同纪律：策略/凭据在 Run 开始时
     * 快照一次，用户中途改设置不该影响在飞的请求）。
     *
     * ⚠ 返回 [SecretLookup] 而**不是** `String?`：**"没配"与"解不开"是两件事**
     * （[SecretLookup] 的注释写了为什么）。调用方对这两件事的处置也必须不同：
     * 没配是正常状态（免密钥 / 匿名通道照搜），解不开要**如实报码**让人去重填。
     */
    val lookupSecret: (String?) -> SecretLookup = { SecretLookup.Missing },
    /**
     * 桌面的**后端**地址（不是 Provider 的 baseURL）。
     *
     * 手机上的长期记忆真源在桌面（`<storage>\ai\memory.md`，界面与系统提示都读它）；
     * `remember` 要写那里，不能用 `RunRequest.baseUrl`（那是 OpenAI / Anthropic 的端点）。
     * 空 = 这台手机还没配对 / 没拿到地址，此时 `remember` 应如实报"连不上桌面"。
     */
    val desktopBaseUrl: String = "",
    /** 桌面的配对令牌；没有它，闸门打开后的写请求一律 403。 */
    val authToken: String? = null,
    /**
     * 桌面上那份 skill（手机本地没有时去拿）。
     *
     * `null` = 这次 Run 不知道该连哪台桌面（没取过 run-kit / 没同步过）——
     * 那时 `load_skill` 只认本机投放口，并**如实说**"没连过桌面"。
     */
    val remoteSkills: RemoteSkills? = null,
) {
    /** 一次 Run 里 AI 最多新增几条记忆（与桌面 `MemoryStore.MAX_ENTRIES_PER_RUN` 同值）。 */
    var memoryWrites: Int = 0
    var memoryWritesLimit: Int = 4

    /**
     * 一次 Run 里已经**成功**联网查询几次（`web_fetch` / `web_search` / `civitai_search`
     * **共用这一条**，见 [WebQueryBudget]）。
     *
     * 与桌面执行器同一条纪律：**预检在调用之前、计数只在成功之后**（失败 / 参数错不占额度）。
     */
    var webQueries: Int = 0
    var webQueriesLimit: Int = WebQueryBudget.MAX_QUERIES_PER_RUN

    /**
     * 联网预算的预检（三支出网工具**共用这一份**；各写一份的下场是"某一条工具的额度
     * 悄悄不算数"，而系统提示里那句"一次回复最多联网 8 次"就变成了空话）。
     */
    fun webBudgetFailure(): ToolOutcome? =
        if (webQueries < webQueriesLimit) null
        else ToolOutcome.failure("QUERY_BUDGET_EXCEEDED", WebQueryBudget.exceededMessage(webQueriesLimit))
}

/**
 * 一个手机侧可执行的工具。
 *
 * ⚠ **手机侧实现哪些工具，与"桌面说手机能做哪些"是两件事**：
 * run-kit 的 `tools[]` 说手机能做 7 个（ToolScope 契约 §2），但手机这版只实现了一部分。
 * 没实现的一律**不对外宣称**（见 [MobileToolRegistry.declaredTo]）——
 * 宁可让模型少看见一个工具，也不让它看见一个"调了必然失败"的工具。
 */
interface MobileTool {
    val name: String
    suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome
}

/**
 * 手机侧的工具表 + 分发。
 *
 * 三条纪律：
 *  1. **只声明自己真实现了的**（[declaredTo]）—— 从 kit 的工具清单里筛选，而不是照单全收；
 *  2. **未知工具明确失败**（`UNKNOWN_TOOL`），不许静默成功；
 *  3. **参数解析失败明确失败**（`BAD_ARGUMENTS`），不许拿空参数硬跑。
 */
class MobileToolRegistry(val tools: List<MobileTool>) {

    private val byName = tools.associateBy { it.name }

    fun find(name: String): MobileTool? = byName[name]

    /**
     * 真正要下发给模型的工具清单：**kit 说的 ∩ 本地实现的**。
     *
     * 为什么不是直接用 kit 的清单：kit 是"桌面认为手机有能力做"的集合，
     * 而这一版手机 harness 还没把每个都实现完。下发给模型一个跑不了的工具，
     * 代价是模型一本正经地调用、然后拿到失败 —— 不如不让它看见。
     */
    fun declaredTo(kit: RunKit): List<com.comfyhub.harness.kit.KitTool> =
        kit.tools.filter { byName.containsKey(it.name) }

    suspend fun invoke(request: ToolCallRequest, ctx: ToolContext): ToolOutcome {
        val tool = byName[request.name]
            ?: return ToolOutcome.failure("UNKNOWN_TOOL", "设备端没有名为 ${request.name} 的工具")
        val args = runCatching {
            com.comfyhub.harness.protocol.ProtocolJson.parseToJsonElement(request.argumentsJson) as? JsonObject
        }.getOrNull() ?: JsonObject(emptyMap())

        return runCatching { tool.invoke(args, ctx) }
            .getOrElse { e ->
                // 工具崩溃不许把整个 Run 带走：如实回报，让模型自己决定下一步
                ToolOutcome.failure("TOOL_INTERNAL_ERROR", "${e::class.simpleName}: ${e.message}")
            }
    }
}

// ---------------------------------------------------------------------------
//  参数取值小工具（模型给的 JSON **不保证类型正确**，一律容错）
// ---------------------------------------------------------------------------

internal fun JsonObject.str(field: String): String? =
    (this[field] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }

internal fun JsonObject.int(field: String): Int? =
    (this[field] as? JsonPrimitive)?.contentOrNull?.toIntOrNull()

internal fun JsonObject.bool(field: String): Boolean? =
    (this[field] as? JsonPrimitive)?.contentOrNull?.toBooleanStrictOrNull()

internal fun JsonObject.strList(field: String): List<String> =
    (this[field] as? kotlinx.serialization.json.JsonArray)
        ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull?.takeIf { s -> s.isNotBlank() } }
        .orEmpty()
