package com.comfyhub.harness.tools

import kotlinx.coroutines.delay
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import com.comfyhub.harness.net.HttpReply
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 手机侧内置工具（移植自桌面 `ai/tools/` 的那几个**手机能履行**的）。
 *
 * ## 这一版实现了哪些（诚实清单 —— 与 ToolScope 契约 §2 的 MOBILE 七个**已经对齐**）
 *
 * | 工具 | 状态 | 说明 |
 * | --- | --- | --- |
 * | `remember` | ✅ | 写**桌面**的 `memory.md`（系统提示与界面读的是同一份）；桌面不在线时**如实失败**，不再假装记住 |
 * | `list_skills` / `load_skill` | ✅ | skill 正文真源在磁盘（本地投放口），**刻意不缓存** |
 * | `ask_user_question` | ✅ | 走本端事件流；**先 open 再发事件**（R8） |
 * | `comfy_queue_submit` | ✅ | 只写本地 outbox，**绝不返回 mediaIds**（R11） |
 * | `web_fetch` | ✅ | 纯出网 + 正文抽取；结果**当不可信数据**加横幅（R7） |
 * | `web_search` | ✅ | Keenable 通用搜索（免密钥可跑）；结果**当不可信数据**加横幅（R7） |
 * | `civitai_search` | ✅ | Civitai 模型库检索（结构化字段）；`allowNsfw` 切 `.red` 站 |
 *
 * ⚠ 这条清单是**实现的现状**，不是规则的真源：下发给模型的清单由
 * [MobileToolRegistry.declaredTo] 现算（= kit ∩ 本地实现），而"手机能做哪些"的真源是桌面
 * （ToolScope 契约 §2、`server-rs/src/mobile_tools.rs`）—— 手机侧**不维护第二份规则**（R12/R13）。
 *
 * 最后补齐的两件（`web_search` / `civitai_search`）在 [WebTools.kt] 里，
 * 与 `web_fetch` **共用同一条 HTTP 客户端与同一份联网预算**（[WebQueryBudget]）。
 */

/** 工具结果正文的上限（与桌面 `ToolRegistry.MAX_RESULT_CHARS` 同值）。 */
object ToolResults {
    const val MAX_RESULT_CHARS = 32_000

    /**
     * "整份回给模型"的工具（目前只有 `load_skill`）仍然要遵守的保险丝
     * （与桌面 `MAX_UNTRUNCATED_RESULT_CHARS` 同值）。
     *
     * 为什么 Skill 正文不截断（2026-12-05 用户报）：正文是**用户授权执行的规则**，
     * 按 32k 切断等于让模型拿半套规则干活，而且它取不回下半份
     * （同一轮里再调只会得到"已经加载过了"）。现场是 `r2i-prompt` 46715 字符
     * 只进了 32000，结尾那几条收尾纪律全丢。
     */
    const val MAX_WHOLE_CHARS = 200_000

    /** 超长一律截断，并**如实说明截断了**（不许假装完整）。 */
    fun truncate(text: String): String = truncateAt(text, MAX_RESULT_CHARS)

    /**
     * Skill 正文专用：整份返回。
     *
     * ⚠ 不截断**不等于不设上限**：越过 [MAX_WHOLE_CHARS] 仍然截断并如实说明，
     * 那条保险丝是给"手改 / 外部注入的超大文件"兜底的，不是日常额度。
     */
    fun whole(text: String): String = truncateAt(text, MAX_WHOLE_CHARS)

    private fun truncateAt(text: String, max: Int): String =
        if (text.length <= max) text
        else text.take(max) + "\n…（结果过长已截断，共 ${text.length} 字符）"

    /**
     * 不可信数据的出处标记（红线 **R7**）。
     *
     * **文案全部来自 run-kit**：模板与查询行由桌面下发（`untrustedBanner`），
     * 手机只做 `{kind}` / `{query}` 的替换 —— 任何一边都不许再抄一份。
     */
    fun untrustedBanner(template: String, kind: String, query: String?): String {
        val filled = template.replace("{kind}", kind)
        return if (query.isNullOrBlank()) filled.replace("\n查询：{query}", "") else filled.replace("{query}", query)
    }
}

// ---------------------------------------------------------------------------
//  长期记忆（memory.md）
// ---------------------------------------------------------------------------

/**
 * 长期记忆文件 —— 移植自桌面 `MemoryStore` 的**写入语义**（上限、判重、日期前缀）。
 *
 * 为什么连上限数值都照搬：`memory.md` 会随同步通道在两端之间走（契约 §7.1），
 * 两端对"多少算满"的理解不一致时，会出现"手机能记、桌面拒收"这种没法解释的现象。
 */
class MemoryFile(private val file: File) {

    companion object {
        /** = 100 条 × 单条 500 字（含条间换行），与桌面 `memory::MAX_CHARS` 同值。
         *  桌面 2026-11-14 从 8000 提上来（"上限是 100 条，8000 字符很快就撞上了"）。 */
        const val MAX_CHARS = 100 * 500 + 99
        const val MAX_ENTRY_CHARS = 500
        const val MAX_ENTRIES = 100
        const val MAX_ENTRIES_PER_RUN = 4

        private val DATE_PREFIX = Regex("""^\[\d{4}-\d{2}-\d{2}]\s*""")
        private val BULLET = Regex("""^[-*]\s*""")

        fun countEntries(content: String): Int = content.lines().count { it.trim().isNotEmpty() }

        /** 一行的**正文**：去掉 `- ` 与 `[日期] ` 前缀（判重就靠它）。 */
        fun bodyOf(line: String): String =
            line.trim().replaceFirst(BULLET, "").replaceFirst(DATE_PREFIX, "").trim()

        /** 日期前缀用的今天（本地时区，与桌面 `LocalDate.now()` 同语义）。 */
        fun today(): String = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
    }

    /** 读全文（去掉尾部空白：落盘时统一带换行，读回来去掉，读写才是幂等往返）。 */
    fun read(): String = runCatching {
        if (file.isFile) file.readText(Charsets.UTF_8) else ""
    }.getOrDefault("").trim()

    /** 一行一条（去掉空行）—— 与桌面界面里编号删除的顺序一致。 */
    fun entries(): List<String> = read().lines().map { it.trim() }.filter { it.isNotEmpty() }

    fun hasEntry(entry: String): Boolean {
        val body = bodyOf(entry)
        if (body.isEmpty()) return false
        return read().lines().any { bodyOf(it).equals(body, ignoreCase = true) }
    }

    private fun persist(text: String) {
        file.parentFile?.mkdirs()
        file.writeText(text + "\n", Charsets.UTF_8)
    }

    /**
     * 追加一条（AI 的 `remember` 走这里，所以带日期前缀）。
     *
     * 三种失败都**明确报错**、绝不静默处理：
     *  - 空内容；
     *  - 单条超长；
     *  - 条数到顶 / 总量到顶（让用户去清理，而不是悄悄挤掉最旧的）。
     */
    fun append(entry: String, dated: Boolean = true, today: String = today()): Result<String> {
        val line = entry.replace("\r\n", "\n").replace('\n', ' ').trim()
        val body = line.replaceFirst(BULLET, "").trim()
        if (body.isEmpty()) return Result.failure(MemoryFailure("INVALID_ARGUMENT", "记的内容不能为空"))
        val stamped = if (dated) "[$today] $body" else body
        if (stamped.length > MAX_ENTRY_CHARS) {
            return Result.failure(
                MemoryFailure("INVALID_ARGUMENT", "一条记忆太长（${stamped.length} > $MAX_ENTRY_CHARS 字符），拆成几条")
            )
        }
        val current = read()
        if (hasEntry(body)) return Result.success(current) // 又说了一遍：不重复添加，也不占额度

        val count = countEntries(current)
        if (count >= MAX_ENTRIES) {
            return Result.failure(
                MemoryFailure(
                    "MEMORY_FULL",
                    "长期记忆已经有 $count 条（上限 $MAX_ENTRIES 条）。请用户删掉一些再记 —— " +
                        "不要丢内容，也不要自己改写已有的条目。",
                )
            )
        }
        val bullet = "- $stamped"
        val next = if (current.isEmpty()) bullet else "$current\n$bullet"
        if (next.length > MAX_CHARS) {
            return Result.failure(
                MemoryFailure("MEMORY_TOO_LARGE", "长期记忆已满（$MAX_CHARS 字符上限）；告诉用户去清理，不要丢内容")
            )
        }
        persist(next)
        return Result.success(next)
    }

    class MemoryFailure(val code: String, message: String) : RuntimeException(message)
}

/**
 * `remember`：记一条长期记忆。
 *
 * ## 为什么写**桌面**而不是本机文件（2026-11-15 修正）
 *
 * 手机上的系统提示由桌面 run-kit 下发，`kit.systemPrompt` 里那段记忆是桌面
 * `memory::prompt()` 渲染的（`server-rs/src/ai/run_kit.rs`）；界面「长期记忆」也一直
 * 读桌面的 `/api/ai/memory`。以前这个工具写的是手机本地 `<files>/ai/memory.md`，
 * 结果三处各说各话：AI 说"记住了"，下一轮系统提示里根本没有它；用户去界面清理，
 * 编辑的又是桌面那份。**一份真源在桌面**，这里就写到桌面。
 *
 * 2026-12-23 起：只收 `measured` / `preference` 两档，`hypothesis` 已退役。
 * 内容、`kind`、`evidence`、`supersedes` 与会话 / Run 一起交桌面核对 ——
 * 证据要真查到、原话要真在用户消息里；核对与落盘只在桌面做一份。
 *
 * 桌面不在线时**如实失败**（`MEMORY_OFFLINE`），不再假装成功 —— 写了没人读的记忆
 * 比"这次没记住"更糟。
 */
class RememberTool : MobileTool {
    override val name = "remember"

    override suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome {
        val content = args.str("content") ?: args.str("text") ?: args.str("entry")
            ?: return ToolOutcome.failure("INVALID_ARGUMENT", "remember 需要 content 参数")
        if (content.isBlank()) {
            return ToolOutcome.failure("INVALID_ARGUMENT", "记的内容不能为空")
        }
        val kindRaw = (args.str("kind") ?: "").trim().lowercase()
        val kind = when (kindRaw) {
            "", "measured", "实测" -> "measured"
            "preference", "偏好", "pref" -> "preference"
            "hypothesis", "推测", "推断" -> return ToolOutcome.failure(
                "MEMORY_HYPOTHESIS_RETIRED",
                "推测不进长期记忆。长期记忆只收实测（证据能在电脑的库里查到）与用户明确说过的偏好；" +
                    "猜测、单次观察或推断写进当前会话的会话状态（session_state 的 facts / openQuestions）。",
            )
            else -> return ToolOutcome.failure(
                "INVALID_ARGUMENT",
                "kind 只能是 measured 或 preference（不传按 measured 处理，那时必须给 evidence）",
            )
        }
        val evidence = (args.str("evidence") ?: "").trim()
        val supersedes = (args["supersedes"] as? JsonArray)?.mapNotNull {
            (it as? JsonPrimitive)?.content?.toIntOrNull()
        } ?: emptyList()
        if (ctx.memoryWrites >= ctx.memoryWritesLimit) {
            return ToolOutcome.failure(
                "RATE_LIMITED",
                "本次回复已经记了 ${ctx.memoryWrites} 条（上限 ${ctx.memoryWritesLimit} 条）；" +
                    "剩下的请合并成一条，或下一轮再记。",
            )
        }
        val base = ctx.desktopBaseUrl.trim().trimEnd('/')
        if (base.isEmpty() || ctx.authToken.isNullOrBlank()) {
            return ToolOutcome.failure(
                "MEMORY_OFFLINE",
                "长期记忆保存在电脑上；这台设备现在没连上电脑（没有配对地址或令牌），" +
                    "这次没有记下。连上电脑后再记。",
            )
        }
        // 日期前缀 / 等级标记 / 来源记录都由桌面落盘时统一加（与桌面 remember 走同一套核对）。
        val body = buildJsonObject {
            put("content", content.trim())
            put("kind", kind)
            if (evidence.isNotEmpty()) put("evidence", evidence)
            if (supersedes.isNotEmpty()) {
                put(
                    "supersedes",
                    buildJsonArray { supersedes.forEach { add(JsonPrimitive(it)) } },
                )
            }
            ctx.conversationId.takeIf { it.isNotBlank() }?.let { put("conversationId", it) }
            ctx.runId.takeIf { it.isNotBlank() }?.let { put("runId", it) }
        }.toString()
        val headers = buildMap {
            put("Content-Type", "application/json")
            ctx.authToken?.takeIf { it.isNotBlank() }?.let { put("X-ComfyHub-Token", it) }
        }
        val reply = runCatching {
            ctx.transport.postJson("$base/api/ai/memory/entries", body, headers)
        }.getOrElse { e ->
            return ToolOutcome.failure(
                "MEMORY_OFFLINE",
                "记不了：连不上电脑上的长期记忆（${e.message ?: "网络不可达"}）。这次没有记下。",
            )
        }
        if (!reply.ok) {
            // 桌面错误信封：`error` = 稳定码（MEMORY_FULL / INVALID_ARGUMENT …），
            // `detail` = 人话。两个都原样带回去，模型才能按码决定"让用户清理"还是"拆短"。
            val envelope = runCatching {
                Json.parseToJsonElement(reply.body).jsonObject
            }.getOrNull()
            val code = envelope?.get("error")?.jsonPrimitive?.contentOrNull
                ?.takeIf { it.isNotBlank() } ?: "MEMORY_WRITE_FAILED"
            val detail = envelope?.get("detail")?.jsonPrimitive?.contentOrNull
                ?: reply.body.take(300)
            return ToolOutcome.failure(
                code,
                "电脑拒绝了这条记忆（HTTP ${reply.status}）：$detail",
            )
        }
        val json = runCatching { Json.parseToJsonElement(reply.body).jsonObject }.getOrNull()
        val count = json?.get("entryCount")?.jsonPrimitive?.contentOrNull
        val written = json?.get("written")?.jsonPrimitive?.contentOrNull?.toIntOrNull() ?: 1
        val skipped = json?.get("skipped")?.jsonPrimitive?.contentOrNull
        val skippedChars = json?.get("skippedChars")?.jsonPrimitive?.contentOrNull?.toIntOrNull() ?: 0
        if (written > 0) ctx.memoryWrites += written
        if (!skipped.isNullOrBlank()) {
            // 拆条写到一半撞上上限：已经写进去的照实算，剩下的原文必须交回去。
            val reason = json?.get("skipReason")?.jsonPrimitive?.contentOrNull ?: "长期记忆已满"
            val preview = skipped.take(200)
            return ToolOutcome.success(
                "已记住 $written 条（电脑上的长期记忆${count?.let { "共 $it 条" } ?: "已更新"}），" +
                    "但还有 $skippedChars 字没写进去：$reason。没写进去的那段是「$preview" +
                    "${if (skipped.length > 200) "…" else ""}」。" +
                    "不要对用户说这段已经记住 —— 先请用户去电脑的「长期记忆」里清理出空间，或把剩下的拆短后重记。",
            )
        }
        if (written == 0) {
            return ToolOutcome.success(
                "这条已经记过了，这次没有新增（电脑上的长期记忆${count?.let { "共 $it 条" } ?: "已更新"}）。",
            )
        }
        val split = if (written > 1) "内容较长，自动拆成 $written 条写入；" else ""
        return ToolOutcome.success(
            "已记住（${split}电脑上的长期记忆${count?.let { "共 $it 条" } ?: "已更新"}）。",
        )
    }
}

/**
 * `recall_memory`：查**电脑上**的长期记忆全文（S3b，2026-12-08）。
 *
 * 手机上系统提示由桌面 run-kit 下发，只带最新一截；更早的条目以前在手机上完全不可达
 * （桌面有 `recall_memory`，手机没有）。真源仍只有桌面一份：这里走只读检索端点
 * `GET /api/ai/memory/search`，不读也不写本机的第二份。桌面不在线时如实失败。
 */
class RecallMemoryTool : MobileTool {
    override val name = "recall_memory"

    override suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome {
        val base = ctx.desktopBaseUrl.trim().trimEnd('/')
        if (base.isEmpty() || ctx.authToken.isNullOrBlank()) {
            return ToolOutcome.failure(
                "MEMORY_OFFLINE",
                "长期记忆保存在电脑上；这台设备现在没连上电脑（没有配对地址或令牌），" +
                    "这次查不了。连上电脑后再查。",
            )
        }
        val query = args.str("query")?.trim()?.takeIf { it.isNotEmpty() }
        val limit = (args.int("limit") ?: 10).coerceIn(1, 30)
        val params = buildList {
            query?.let { add("query=" + java.net.URLEncoder.encode(it, "UTF-8")) }
            if (query == null) {
                add("offset=" + (args.int("offset") ?: 0).coerceAtLeast(0))
            }
            add("limit=$limit")
        }.joinToString("&")
        val headers = buildMap {
            ctx.authToken?.takeIf { it.isNotBlank() }?.let { put("X-ComfyHub-Token", it) }
        }
        val reply = runCatching {
            ctx.transport.get("$base/api/ai/memory/search?$params", headers)
        }.getOrElse { e ->
            return ToolOutcome.failure(
                "MEMORY_OFFLINE",
                "查不了：连不上电脑上的长期记忆（${e.message ?: "网络不可达"}）。这次没有查到。",
            )
        }
        if (!reply.ok) {
            // 桌面错误信封：`error` 是稳定码，`detail` 是人话。两个都原样带回去。
            val envelope = runCatching {
                Json.parseToJsonElement(reply.body).jsonObject
            }.getOrNull()
            val code = envelope?.get("error")?.jsonPrimitive?.contentOrNull
                ?.takeIf { it.isNotBlank() } ?: "MEMORY_READ_FAILED"
            val detail = envelope?.get("detail")?.jsonPrimitive?.contentOrNull
                ?: reply.body.take(300)
            return ToolOutcome.failure(
                code,
                "电脑拒绝了这次查询（HTTP ${reply.status}）：$detail",
            )
        }
        val content = runCatching {
            Json.parseToJsonElement(reply.body).jsonObject["content"]
                ?.jsonPrimitive?.contentOrNull
        }.getOrNull()
            ?: return ToolOutcome.failure(
                "MEMORY_READ_FAILED",
                "电脑回来的结果里没有正文，这次没有查到。",
            )
        return ToolOutcome.success(content)
    }
}

/**
 * `save_character_card`：把一段角色正文写到**桌面**的角色卡库。
 *
 * 为什么手机要这一件：手机输入区有「从设定图生成角色卡」——流程会在本地 Run 里
 * 先逐项问清、再落卡。卡片的真源在桌面（列表 / 编辑 / 示例都在那边），所以这里
 * 只经桌面 REST 写入；桌面离线就如实失败，不写一份手机本地卡。
 *
 * 同名卡**不静默覆盖**：桌面返回 409 时原样报 `CARD_EXISTS`，让模型请用户改名
 * 或去界面编辑。合并语义太容易把用户已有的负面词抹掉，不在这里猜。
 */
class SaveCharacterCardTool : MobileTool {
    override val name = "save_character_card"

    override suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome {
        val cardName = args.str("name")?.trim().orEmpty()
        if (cardName.isEmpty()) {
            return ToolOutcome.failure("INVALID_ARGUMENT", "save_character_card 需要 name 参数")
        }
        val prompt = args.str("prompt")?.trim().orEmpty()
        val negative = args.str("negative")?.trim().orEmpty()
        val base = ctx.desktopBaseUrl.trim().trimEnd('/')
        if (base.isEmpty() || ctx.authToken.isNullOrBlank()) {
            return ToolOutcome.failure(
                "CARD_OFFLINE",
                "角色卡存在电脑上；这台设备现在没连上电脑（没有配对地址或令牌），这张卡没有保存。",
            )
        }
        val payload = buildJsonObject {
            put("name", cardName)
            if (prompt.isNotEmpty()) put("prompt", prompt)
            if (negative.isNotEmpty()) put("negative", negative)
        }.toString()
        val headers = buildMap {
            put("Content-Type", "application/json")
            ctx.authToken?.takeIf { it.isNotBlank() }?.let { put("X-ComfyHub-Token", it) }
        }
        val reply = runCatching {
            ctx.transport.postJson("$base/api/ai/character-cards", payload, headers)
        }.getOrElse { e ->
            return ToolOutcome.failure(
                "CARD_OFFLINE",
                "存不了角色卡：连不上电脑（${e.message ?: "网络不可达"}）。这张卡没有保存。",
            )
        }
        if (!reply.ok) {
            val envelope = runCatching {
                Json.parseToJsonElement(reply.body).jsonObject
            }.getOrNull()
            val code = envelope?.get("error")?.jsonPrimitive?.contentOrNull
                ?.takeIf { it.isNotBlank() }
                ?: if (reply.status == 409) "CARD_EXISTS" else "CARD_WRITE_FAILED"
            val detail = envelope?.get("detail")?.jsonPrimitive?.contentOrNull
                ?: reply.body.take(300)
            return ToolOutcome.failure(
                code,
                if (code == "CARD_EXISTS") {
                    "桌面上已经有同名角色卡「$cardName」。请让用户改名，或去桌面「角色卡」里编辑那张卡；" +
                        "这里不覆盖已有正文。"
                } else {
                    "电脑拒绝了这张角色卡（HTTP ${reply.status}）：$detail"
                },
            )
        }
        return ToolOutcome.success("已把角色卡「$cardName」保存到桌面角色卡库。")
    }
}

// ---------------------------------------------------------------------------
//  Skills（只读）
// ---------------------------------------------------------------------------

/** 一个 skill 的目录项（手机侧只读：注册 / 删除要写桌面磁盘，属于桌面专属）。 */
data class SkillSummary(
    val name: String,
    val description: String,
    val file: File,
    /** frontmatter 非法时**照样列出来但不可加载**（与桌面同纪律：不静默忽略）。 */
    val validationError: String? = null,
    /**
     * `required-references`：必须**随正文一起**给到模型的细则（相对路径）。
     *
     * 与桌面 `skills.rs` 的 `ParsedSkill.required_references` 同一口径。
     * 手机没有 `read_skill_file` 这件工具，所以不预加载就等于**永远读不到** ——
     * 手机上的这几份比桌面更依赖这个字段。
     */
    val requiredReferences: List<String> = emptyList(),
)

/**
 * skill 目录（本地投放口）。
 *
 * 与桌面同一条纪律：**磁盘即真源、刻意不做缓存** ——
 * "AI 注册完下一次回复就能用、用户删掉立刻消失"是需求。
 */
class SkillCatalog(private val dir: File) {

    /**
     * 扫两种布局（与桌面 `skills.rs` 的查找顺序一致）：
     *
     * ```
     * <dir>/<name>/SKILL.md   —— 随包内置 / 从桌面整个拷过来的那种（可以带 references/）
     * <dir>/<name>.md         —— 用户手写的平铺文件
     * ```
     *
     * **同名时目录版胜出**：桌面那条规则是"bundle > 平铺"，两边不一致就会出现
     * "桌面上看到的正文与手机上加载的不是同一份"。
     */
    fun scan(): List<SkillSummary> {
        if (!dir.isDirectory) return emptyList()
        val bundles = dir.listFiles { f -> f.isDirectory }
            .orEmpty()
            .sortedBy { it.name }
            .mapNotNull { d ->
                // 目录里没有 SKILL.md 的（比如刚建的空目录）不算 skill
                File(d, "SKILL.md").takeIf { it.isFile }?.let { parse(it, fallbackName = d.name) }
            }
        val flat = dir.listFiles { f -> f.isFile && f.name.endsWith(".md") }
            .orEmpty()
            .sortedBy { it.name }
            .map { parse(it, fallbackName = it.nameWithoutExtension) }
        val taken = bundles.mapTo(mutableSetOf()) { it.name.lowercase() }
        return (bundles + flat.filter { taken.add(it.name.lowercase()) }).sortedBy { it.name }
    }

    fun find(name: String): SkillSummary? =
        scan().firstOrNull { it.name.equals(name, ignoreCase = true) }

    fun load(name: String): Result<Pair<SkillSummary, String>> {
        val summary = find(name) ?: return Result.failure(
            NoSuchElementException("SKILL_NOT_FOUND")
        )
        summary.validationError?.let { return Result.failure(IllegalStateException(it)) }
        return Result.success(summary to summary.file.readText(Charsets.UTF_8))
    }

    companion object {
        /**
         * 读 frontmatter（`name` / `description`）。
         *
         * 两个与真实文件有关的细节：
         *  - `description: |` 这种 **YAML 块标量**必须能读（真实 `SKILL.md` 大量这么写），
         *    进提示前压成一行；
         *  - 没有 frontmatter 的文件：用 `fallbackName`（平铺文件取文件名，
         *    目录版取**目录名** —— `SKILL.md` 本身当名字会是 "SKILL"）当 name、
         *    正文首行当 description（后端启动时会给它补齐 frontmatter，手机侧只读，
         *    所以这里只做兜底展示）。
         */
        fun parse(file: File, fallbackName: String = file.nameWithoutExtension): SkillSummary {
            val text = runCatching { file.readText(Charsets.UTF_8) }.getOrDefault("")
            if (!text.startsWith("---")) {
                val firstLine = text.lines().firstOrNull { it.trim().isNotEmpty() }?.trim().orEmpty()
                return SkillSummary(fallbackName, firstLine.take(120), file)
            }
            val end = text.indexOf("\n---", startIndex = 3)
            if (end < 0) {
                return SkillSummary(fallbackName, "", file, validationError = "frontmatter 没有结束标记（---）")
            }
            val header = text.substring(3, end).trim()
            var name: String? = null
            var description: String? = null
            var requiredRefs: List<String> = emptyList()
            val lines = header.lines()
            var i = 0
            while (i < lines.size) {
                val line = lines[i]
                val key = line.substringBefore(':', "").trim()
                val rawValue = line.substringAfter(':', "").trim()
                when {
                    rawValue == "|" || rawValue == ">" -> {
                        // 块标量：把后续缩进行收进来，压成一行
                        val block = mutableListOf<String>()
                        var j = i + 1
                        while (j < lines.size && (lines[j].startsWith(" ") || lines[j].startsWith("\t"))) {
                            block += lines[j].trim()
                            j++
                        }
                        val value = block.joinToString(" ").trim()
                        if (key == "description") description = value
                        if (key == "name") name = value
                        i = j
                        continue
                    }
                    key == "required-references" -> requiredRefs = splitRequiredRefs(rawValue)
                    key == "name" -> name = rawValue.trim('"', '\'')
                    key == "description" -> description = rawValue.trim('"', '\'')
                }
                i++
            }
            val finalName = name?.takeIf { it.isNotBlank() } ?: fallbackName
            val finalDesc = description.orEmpty().replace(Regex("\\s+"), " ").trim()
            val error = when {
                name.isNullOrBlank() -> "frontmatter 缺少 name"
                description == null -> "frontmatter 缺少 description"
                else -> null
            }
            return SkillSummary(finalName, finalDesc, file, error, requiredRefs)
        }
    }
}

/**
 * `list_skills`：列出 skill（**只列，不写**）。
 *
 * 本机投放口 + 桌面那份**一起列**：手机本地只有随包那几份（[SkillSeeder]），
 * 而系统提示里的目录是桌面渲染的 —— 只列本机的话，模型会以为"提示里说的 skill 都不存在"。
 * 桌面连不上就**只列本机并如实说明**（不能把"没连上"说成"桌面上也没有"）。
 */
class ListSkillsTool : MobileTool {
    override val name = "list_skills"

    override suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome {
        val local = SkillCatalog(ctx.files.skillsDir).scan()
        // 桌面那份拿不到就是 null（`RemoteSkills.names` 的三态约定）；网络异常也按"没连上"算
        val remote = runCatching { ctx.remoteSkills?.names() }.getOrNull()
        if (local.isEmpty() && remote.isNullOrEmpty()) {
            return ToolOutcome.success("本机还没有 skill。skill 目录：${ctx.files.skillsDir.absolutePath}")
        }
        val remoteOnly = remote.orEmpty().filter { r -> local.none { it.name.equals(r.name, true) } }
        val text = buildString {
            if (local.isNotEmpty()) {
                append("本机 skill（${local.size} 个）：\n")
                local.forEach { s ->
                    append("- ${s.name}：${s.description.ifBlank { "（没有 description）" }}")
                    s.validationError?.let { append("  ⚠ ${it}（不可加载）") }
                    append('\n')
                }
            }
            if (remoteOnly.isNotEmpty()) {
                append("桌面上还有（${remoteOnly.size} 个，正文在电脑上，load_skill 会自动去取）：\n")
                remoteOnly.forEach { r ->
                    val version = r.version?.takeIf { it.isNotBlank() }?.let { "（v$it）" }.orEmpty()
                    append("- ${r.name}$version：${r.description.ifBlank { "（没有 description）" }}\n")
                }
            }
            if (remote == null && ctx.remoteSkills != null) {
                append("（桌面连不上，这里只列了本机的 ${local.size} 个）")
            }
            if (remote == null && ctx.remoteSkills == null) {
                append("（还没连过桌面，只列了本机的 ${local.size} 个）")
            }
        }
        return ToolOutcome.success(ToolResults.truncate(text))
    }
}

/**
 * `load_skill`：读正文（正文真源在磁盘，**不缓存**）。
 *
 * 先看本机投放口；本机没有就**问桌面**（用户自建的、或桌面随包带的另外几份都在那里）。
 * 三态必须分开说：本机没有 + 桌面有 → 用桌面的；本机没有 + 桌面明确没有 → `SKILL_NOT_FOUND`；
 * 本机没有 + 桌面连不上 → 也要说清楚是**连不上**（不然用户会以为这个 skill 不存在）。
 */
class LoadSkillTool : MobileTool {
    override val name = "load_skill"

    override suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome {
        val wanted = args.str("name") ?: args.str("skill")
            ?: return ToolOutcome.failure("INVALID_ARGUMENT", "load_skill 需要 name 参数")
        val catalog = SkillCatalog(ctx.files.skillsDir)
        val summary = catalog.find(wanted)
        if (summary != null) {
            summary.validationError?.let {
                return ToolOutcome.failure("SKILL_INVALID", "skill ${summary.name} 的 frontmatter 非法：$it")
            }
            val body = summary.file.readText(Charsets.UTF_8)
            // 附件清单拼在正文后（与桌面 `attachment_catalog` 同一口径，2026-12-05）：
            // 正文里写着"配方在 references/"，而模型只收到正文，看不到目录 → 附件等于不存在。
            //
            // 必读细则先预加载（2026-12-13）：手机没有 `read_skill_file`，不拼进正文就等于
            // 这几份细则在手机上永远读不到，而正文里写着"每次动笔前都要读"。
            val (requiredBlock, preloaded) = requiredReferencesBlock(summary)
            return ToolOutcome.success(
                ToolResults.whole(body + requiredBlock + attachmentCatalog(summary.file, preloaded)),
            )
        }
        val remote = runCatching { ctx.remoteSkills?.body(wanted) }.getOrNull()
        return when (remote) {
            is RemoteSkillBody.Found -> ToolOutcome.success(ToolResults.whole(remote.body))
            RemoteSkillBody.Missing -> ToolOutcome.failure(
                "SKILL_NOT_FOUND",
                "本机与桌面都没有名为 $wanted 的 skill（可用 list_skills 看看）",
            )
            RemoteSkillBody.Unreachable -> ToolOutcome.failure(
                "SKILL_UNREACHABLE",
                "本机没有「$wanted」，去桌面取的时候连不上电脑（手机离线或桌面没开）。"
                    + "先把电脑那边连上再试，或者让用户把正文发过来。",
            )
            null -> ToolOutcome.failure(
                "SKILL_NOT_FOUND",
                "本机没有名为 $wanted 的 skill，这次 Run 也没连过桌面（可用 list_skills 看看本机有哪些）",
            )
        }
    }
}

// ---------------------------------------------------------------------------
//  ask_user_question（提问闸门）
// ---------------------------------------------------------------------------

/** 预加载的必读细则**总字数**上限（与桌面 `MAX_PRELOAD_CHARS` 同值，按字符）。 */
private const val MAX_PRELOAD_CHARS = 48_000

/**
 * `required-references: a.md, references/b.md` → 相对路径列表。
 *
 * 与桌面 `parse_required_references` 同一口径：只认**单行逗号分隔**；绝对路径、
 * 含 `..` 的、带盘符的一律丢掉（写错不该让整份 skill 不可加载）。
 */
internal fun splitRequiredRefs(raw: String): List<String> =
    raw.split(',')
        .map { it.trim().replace('\\', '/') }
        .filter { it.isNotEmpty() }
        .map { if (it.startsWith("./")) it.removePrefix("./") else it }
        .filter { !it.startsWith("/") && !it.contains("..") && !it.contains(':') }

/**
 * 必读细则：整份拼进正文（与桌面 `required_references_block` 同一口径）。
 *
 * 返回 (块, 装进来的路径)。读不到 / 超预算的会在块尾点名 —— 不许悄悄少给一份。
 * ⚠ 只对目录版（`<name>/SKILL.md`）生效：平铺 `.md` 的父目录是整个投放口，
 * 对着它读 `required-references` 会读到别人的文件。
 */
internal fun requiredReferencesBlock(summary: SkillSummary): Pair<String, List<String>> {
    if (summary.requiredReferences.isEmpty()) return "" to emptyList()
    if (!summary.file.name.equals("SKILL.md", ignoreCase = true)) return "" to emptyList()
    val root = summary.file.parentFile ?: return "" to emptyList()
    val loaded = mutableListOf<String>()
    val missing = mutableListOf<String>()
    val sb = StringBuilder()
    sb.append("\n---\n\n")
    sb.append("以下细则在这个 skill 里声明为**必读**，已经整份随正文一起给到你，")
    sb.append("不需要再调 `read_skill_file`：\n\n")
    var used = 0
    for (rel in summary.requiredReferences) {
        val text = runCatching {
            File(root, rel).takeIf { it.isFile }?.readText(Charsets.UTF_8)
        }.getOrNull()
        if (text == null) {
            missing += rel
            continue
        }
        if (used + text.length > MAX_PRELOAD_CHARS) {
            missing += rel
            continue
        }
        used += text.length
        sb.append("### `").append(rel).append("`\n\n").append(text.trim()).append("\n\n")
        loaded += rel
    }
    if (missing.isNotEmpty()) {
        sb.append("（这几份必读没能随正文加载：").append(missing.joinToString("、")).append("）\n\n")
    }
    return sb.toString() to loaded
}

/**
 * 附件清单：拼在 `load_skill` 正文后面，告诉模型"这个 skill 还有哪些附带文件、各管什么"。
 *
 * 与桌面 `tools.rs` 的 `attachment_catalog` **同一口径**：桌面改了这里也要改，
 * 否则"桌面上读得到附件、手机上读不到"，同一份 skill 在两个端表现不一致。
 *
 * **只列不载**：清单不算正文，真读仍要调 `read_skill_file` ——
 * 预加载会把几十万字一次灌进上下文，正是这条清单要避免的事。
 * 例外是 frontmatter 里 `required-references` 声明的那几份：它们已经由
 * [requiredReferencesBlock] 整份拼进正文，这里只标一句"已随正文加载"。
 *
 * ⚠ **只对目录版（`<name>/SKILL.md`）生效**。平铺的 `<name>.md` 没有 bundle，
 * 它的父目录是整个投放口 —— 对着它扫会把**所有别的 skill** 当成附件列出来
 * （2026-12-05 实测：平铺 skill 的清单里混进了别人的长正文）。
 */
internal fun attachmentCatalog(skillFile: File, preloaded: List<String> = emptyList()): String {
    // 目录版：文件名必须是 SKILL.md；平铺版没有 bundle，直接返回空。
    if (!skillFile.name.equals("SKILL.md", ignoreCase = true)) return ""
    val root = skillFile.parentFile ?: return ""
    val files = root.walkTopDown()
        .maxDepth(4)
        .filter { it.isFile && it.name != "SKILL.md" }
        .sortedBy { it.relativeTo(root).path.replace('\\', '/') }
        .take(200)
        .map { it.relativeTo(root).path.replace('\\', '/') to it.length() }
        .toList()
    if (files.isEmpty()) return ""
    return buildString {
        append("\n---\n\n")
        append("这个 skill 还带有附带文件。标了「必读·已随正文加载」的已经在上面给出全文，不用再读；")
        append("其余按正文里的时机用 `read_skill_file`（参数 `name` + `path`）去读 —— ")
        append("这里只是目录，**没有把内容装进来**。\n\n")
        for ((path, size) in files) {
            append("- `").append(path).append("` — ").append(size).append(" 字节")
            val gist = fileGist(root.resolve(path))
            if (gist.isNotEmpty()) append(" — ").append(gist)
            if (preloaded.any { it == path }) append(" —— 必读·已随正文加载")
            append('\n')
        }
        append("\n按正文里的时机读，不要一次全读完；读之前先确认这份文件的用途与当前任务对得上。\n")
    }
}

/**
 * 从附带文件取一句用途：frontmatter 的 `description`，否则首个 `# 标题`，否则空串。
 *
 * 只读文件头部——附录动辄几万字，为了取一句标题整份读进来不值得。
 */
internal fun fileGist(file: File): String {
    val head = runCatching {
        file.bufferedReader(Charsets.UTF_8).use { reader ->
            val buf = CharArray(4096)
            val n = reader.read(buf)
            if (n <= 0) "" else String(buf, 0, n)
        }
    }.getOrNull() ?: return ""
    var inFrontMatter = false
    head.lineSequence().forEachIndexed { index, raw ->
        val line = raw.trim()
        if (index == 0 && line == "---") {
            inFrontMatter = true
            return@forEachIndexed
        }
        if (inFrontMatter) {
            if (line == "---") {
                inFrontMatter = false
                return@forEachIndexed
            }
            if (line.startsWith("description:")) {
                val gist = line.removePrefix("description:").replace(Regex("\\s+"), " ").trim()
                if (gist.isNotEmpty()) return gist.take(60)
            }
            return@forEachIndexed
        }
        if (line.startsWith("# ")) {
            return line.removePrefix("# ").replace(Regex("\\s+"), " ").trim().take(60)
        }
    }
    return ""
}

/**
 * `ask_user_question`：向用户提问并**等回答**（Run 不结束）。
 *
 * ## 参数形状与桌面**逐字对齐**（2026-11-16 修）
 *
 * run-kit 下发给模型的 schema 认两种写法：`questions[]`（最多 5 题、一张卡分页）
 * 与单问的 `question` + `options`。这一版以前**只认后者**，模型照着提示写
 * `questions` 就被判 `INVALID_ARGUMENT`（真机上连着三张「失败」工具卡，6ms 就返回）。
 * 选项也以前只收字符串，带图的 `{text, imageUrl}` 对象会被静默丢掉。
 *
 * 事件形状同样是硬约束（🔒 `docs/run-event-contract.md` §2）：**一题一条**
 * `user.question`，载荷是 `{runId, question: {…}}`（**嵌套**）。平铺的话界面那句
 * `data['question']` 拿到的是字符串，提问卡根本不出现、工具卡一直"运行中"。
 *
 * ⚠ 顺序硬约束（红线 **R8**）：**先 `askGate.open(id, runId)` 再发 `user.question`**。
 * 反过来的话用户手快先答、`answer()` 找不到 pending → 这次 Run 只能等超时。
 *
 * ## 没答 / 跳过**不算工具失败**
 *
 * 与桌面一致：按"他没回答"放行，让模型基于已有信息继续并说明缺什么。
 * 以前这里回 `ASK_UNANSWERED`，模型会当成"参数写错了"再问一遍 —— 真机上
 * 那三张失败卡的另一半原因就在这里。
 */
class AskUserQuestionTool(private val newId: () -> String = { com.comfyhub.harness.store.Timestamps.newId() }) :
    MobileTool {
    override val name = "ask_user_question"

    override suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome {
        val specs = try {
            askSpecsOf(args)
        } catch (e: AskFailure) {
            return ToolOutcome.failure(e.code, e.message)
        }
        if (specs.isEmpty()) {
            return ToolOutcome.failure(
                "INVALID_ARGUMENT",
                "要问什么：给 questions（最多 ${MAX_QUESTIONS_PER_CARD} 个）或 question（单个）",
            )
        }
        // 配图在开卡**之前**解析：裁不出来就当参数错，不许先给用户看一张半成品卡
        val resolved = try {
            specs.map { spec ->
                ResolvedAsk(
                    spec = spec,
                    imageUrl = spec.image?.let { resolveAskImage(ctx, it, "问题「${spec.question}」") },
                    optionImages = spec.optionImages.mapIndexed { index, image ->
                        image?.let { resolveAskImage(ctx, it, "第 ${index + 1} 个选项") } ?: ""
                    },
                )
            }
        } catch (e: AskFailure) {
            return ToolOutcome.failure(e.code, e.message)
        }

        val groupId = newId()
        val total = resolved.size
        val askedAt = System.currentTimeMillis()
        val records = resolved.mapIndexed { index, item ->
            AskedQuestion(
                questionId = newId(),
                runId = ctx.runId,
                conversationId = ctx.conversationId,
                groupId = groupId,
                index = index,
                total = total,
                question = item.spec.question,
                options = item.spec.options,
                optionImages = item.optionImages,
                imageUrl = item.imageUrl,
                multiSelect = item.spec.multiSelect,
                header = item.spec.header,
                askedAt = askedAt,
            )
        }

        // ① 全登记（R8）：用户手快先点任何一题都不会落空
        records.forEach { ctx.askGate.open(it.questionId, ctx.runId) }
        // ② 再一题一条事件（形状见 [questionPayload]）
        records.forEach { record ->
            ctx.emit(
                com.comfyhub.harness.event.RunEventType.USER_QUESTION,
                buildJsonObject {
                    put("runId", ctx.runId)
                    put("question", questionPayload(record))
                },
            )
        }
        // ③ 等回答：超时 / 取消 / 跳过都按"没答"处理，**不许假装答了**
        val answers = collectAskAnswers(ctx.askGate, records.map { it.questionId })
        return ToolOutcome.success(
            askAnswerContent(records, answers),
            askResultPayload(records, answers),
        )
    }

    companion object {
        /** 一张卡最多几题（与桌面 `MAX_QUESTIONS_PER_CARD` 同值）。 */
        const val MAX_QUESTIONS_PER_CARD = 5
    }
}

/** 一条提问的规格（`questions[]` 与单问都归一成它）。 */
private data class AskSpec(
    val question: String,
    val options: List<String> = emptyList(),
    val optionImages: List<AskImage?> = emptyList(),
    val image: AskImage? = null,
    val multiSelect: Boolean = false,
    val header: String? = null,
)

/** 一张配图：公网直链，或桌面上的图片附件（可带归一化裁剪区）。 */
private sealed interface AskImage {
    data class Url(val url: String) : AskImage
    data class Attachment(val id: String, val region: String?) : AskImage
}

/** 参数 / 配图错误：**这一次调用**失败，由 [AskUserQuestionTool] 原样回给模型。 */
private class AskFailure(val code: String, override val message: String) : Exception(message)

private data class ResolvedAsk(
    val spec: AskSpec,
    val imageUrl: String?,
    val optionImages: List<String>,
)

private data class AskedQuestion(
    val questionId: String,
    val runId: String,
    val conversationId: String,
    val groupId: String,
    val index: Int,
    val total: Int,
    val question: String,
    val options: List<String>,
    val optionImages: List<String>,
    val imageUrl: String?,
    val multiSelect: Boolean,
    val header: String?,
    val askedAt: Long,
)

/**
 * 把参数解析成提问规格（与桌面 `question_specs` 同一套写法）。
 *
 * 两种写法都认：`questions[]`（多问）与 `question` + `options` + `header`（单问）。
 * 空问题直接丢掉；一条都不剩时由调用方报参数错。
 */
private fun askSpecsOf(args: JsonObject): List<AskSpec> {
    val many = (args["questions"] as? JsonArray).orEmpty().mapNotNull { item ->
        val obj = item as? JsonObject ?: return@mapNotNull null
        val question = obj.str("question")?.trim().orEmpty()
        if (question.isEmpty()) return@mapNotNull null
        val (options, optionImages) = askOptionsOf(obj["options"])
        AskSpec(
            question = question,
            options = options,
            optionImages = optionImages,
            image = askImageOf(obj, "问题「$question」"),
            multiSelect = obj.bool("multiSelect") ?: obj.bool("multi_select") ?: false,
            header = obj.str("header")?.trim()?.takeIf { it.isNotEmpty() },
        )
    }
    if (many.isNotEmpty()) {
        if (many.size > AskUserQuestionTool.MAX_QUESTIONS_PER_CARD) {
            throw AskFailure(
                "INVALID_ARGUMENT",
                "一张卡最多问 ${AskUserQuestionTool.MAX_QUESTIONS_PER_CARD} 个问题（收到 ${many.size} 个），" +
                    "请合并或删掉几条再问",
            )
        }
        return many
    }
    // 单问（向后兼容；schema 里也留着这条快捷写法）
    val single = args.str("question")?.trim().orEmpty()
    if (single.isEmpty()) return emptyList()
    val (options, optionImages) = askOptionsOf(args["options"])
    return listOf(
        AskSpec(
            question = single,
            options = options,
            optionImages = optionImages,
            image = askImageOf(args, "问题"),
            multiSelect = args.bool("multiSelect") ?: args.bool("multi_select") ?: false,
            header = args.str("header")?.trim()?.takeIf { it.isNotEmpty() },
        ),
    )
}

/**
 * 选项：字符串，或 `{text|label, imageUrl|attachmentId|image}` 对象。
 *
 * 与桌面 `option_of_spec` 同一条纪律：**没有文字的选项直接丢掉**（画不出来），
 * 带图的项把图按同一顺序记下来（空串 = 这一项没有图）。
 */
private fun askOptionsOf(raw: JsonElement?): Pair<List<String>, List<AskImage?>> {
    val array = raw as? JsonArray ?: return emptyList<String>() to emptyList()
    val texts = mutableListOf<String>()
    val images = mutableListOf<AskImage?>()
    array.forEachIndexed { index, item ->
        when (item) {
            is JsonPrimitive -> {
                val text = item.contentOrNull?.trim().orEmpty()
                if (text.isEmpty()) return@forEachIndexed
                texts += text
                images += null
            }
            is JsonObject -> {
                val text = (item.str("text") ?: item.str("label"))?.trim().orEmpty()
                if (text.isEmpty()) return@forEachIndexed
                texts += text
                images += askImageOf(item, "第 ${index + 1} 个选项")
            }
            else -> Unit
        }
    }
    return texts to images
}

/** 一张配图的三种写法（与桌面 `image_url_of_spec` 对齐）。 */
private fun askImageOf(obj: JsonObject, label: String): AskImage? {
    obj.str("imageUrl")?.let { return askUrlImage(it, label) }
    when (val raw = obj["image"]) {
        null -> Unit
        is JsonPrimitive -> {
            val text = raw.contentOrNull?.trim().orEmpty()
            if (text.isEmpty()) Unit
            else if (text.startsWith("http://") || text.startsWith("https://")) return AskImage.Url(text)
            else return AskImage.Attachment(text, null)
        }
        is JsonObject -> {
            raw.str("url")?.let { return askUrlImage(it, label) }
            raw.str("attachmentId")?.let { return AskImage.Attachment(it, askRegionOf(raw, label)) }
            throw AskFailure("INVALID_ARGUMENT", "$label 的 image 要带 url 或 attachmentId")
        }
        else -> throw AskFailure("INVALID_ARGUMENT", "$label 的 image 只认对象或 http(s) 直链")
    }
    obj.str("attachmentId")?.let { return AskImage.Attachment(it, askRegionOf(obj, label)) }
    return null
}

private fun askUrlImage(raw: String, label: String): AskImage.Url {
    val url = raw.trim()
    if (url.isEmpty()) throw AskFailure("INVALID_ARGUMENT", "$label 的图片地址是空的")
    if (!url.startsWith("http://") && !url.startsWith("https://")) {
        throw AskFailure(
            "INVALID_ARGUMENT",
            "$label 的图片地址必须是 http(s) 直链（网页链接不行，要图片文件本身）：$url",
        )
    }
    return AskImage.Url(url)
}

/**
 * 归一化裁剪区：`"x,y,w,h"` 字符串，或 `{x, y, width|w, height|h}` 对象。
 *
 * 解析失败**不许退回整张图**（显示的裁剪区与要问的部位不一致，比直接报错更难排查）。
 */
private fun askRegionOf(obj: JsonObject, label: String): String? {
    val raw = obj["region"] ?: return null
    val region = when (raw) {
        is JsonPrimitive -> raw.contentOrNull?.trim().orEmpty()
        is JsonObject -> {
            fun num(vararg keys: String): Double? = keys.firstNotNullOfOrNull { key ->
                (raw[key] as? JsonPrimitive)?.contentOrNull?.toDoubleOrNull()
            }
            val x = num("x") ?: throw AskFailure("INVALID_ARGUMENT", "$label 的 region 缺少 x")
            val y = num("y") ?: throw AskFailure("INVALID_ARGUMENT", "$label 的 region 缺少 y")
            val w = num("width", "w") ?: throw AskFailure("INVALID_ARGUMENT", "$label 的 region 缺少 width")
            val h = num("height", "h") ?: throw AskFailure("INVALID_ARGUMENT", "$label 的 region 缺少 height")
            "$x,$y,$w,$h"
        }
        else -> throw AskFailure("INVALID_ARGUMENT", "$label 的 region 要写成 \"x,y,w,h\" 四个 0~1 的数")
    }
    val parts = region.split(",").map { it.trim().toDoubleOrNull() }
    if (parts.size != 4 || parts.any { it == null || !it.isFinite() }) {
        throw AskFailure("INVALID_ARGUMENT", "$label 的 region 要写成 \"x,y,w,h\" 四个 0~1 的数")
    }
    return region
}

private fun resolveAskImage(ctx: ToolContext, image: AskImage, label: String): String = when (image) {
    is AskImage.Url -> image.url
    is AskImage.Attachment -> resolveAskAttachment(ctx, image.id, image.region, label)
}

/**
 * 把"桌面图片附件"解析成界面能直接显示的后端相对地址。
 *
 * 手机**不自己裁图**（UI 读的是后端给的相对路径，本地文件路径在 Image.network 里没法用）：
 * 裁剪交给桌面的附件端点（`POST /api/ai/attachments/{id}/crop`），
 * 与骨架里「题目裁图仍用桌面的附件端点」一致。
 */
private fun resolveAskAttachment(
    ctx: ToolContext,
    attachmentId: String,
    region: String?,
    label: String,
): String {
    val id = attachmentId.trim()
    if (id.isEmpty()) throw AskFailure("INVALID_ARGUMENT", "$label 的 attachmentId 是空的")
    val base = ctx.desktopBaseUrl.trim().trimEnd('/')
    val token = ctx.authToken
    if (base.isEmpty() || token.isNullOrBlank()) {
        throw AskFailure(
            "DESKTOP_OFFLINE",
            "$label 的配图要用电脑上的图片附件；这台设备现在没连上电脑（没有配对地址或令牌）。" +
                "先连上电脑，或者不要带这张配图再问。",
        )
    }
    val headers = buildMap {
        put("Content-Type", "application/json")
        put("X-ComfyHub-Token", token)
    }
    if (region != null) {
        val body = buildJsonObject {
            put("region", region)
            put("name", "$label.png")
        }.toString()
        val reply = try {
            ctx.transport.postJson("$base/api/ai/attachments/$id/crop", body, headers)
        } catch (e: Exception) {
            throw AskFailure(
                "DESKTOP_OFFLINE",
                "$label 的配图裁不出来：连不上电脑（${e.message ?: "网络不可达"}）。",
            )
        }
        if (!reply.ok) throw askImageFailure(reply, "裁图")
        val cropId = runCatching {
            Json.parseToJsonElement(reply.body).jsonObject["id"]?.jsonPrimitive?.contentOrNull
        }.getOrNull()
        if (cropId.isNullOrBlank()) {
            throw AskFailure("QUESTION_IMAGE_FAILED", "$label 的配图裁图成功，但电脑没有回图 id")
        }
        return "/api/ai/attachments/$cropId/file"
    }
    val reply = try {
        ctx.transport.get("$base/api/ai/attachments/$id", headers)
    } catch (e: Exception) {
        throw AskFailure(
            "DESKTOP_OFFLINE",
            "$label 的配图读不到：连不上电脑（${e.message ?: "网络不可达"}）。",
        )
    }
    if (!reply.ok) throw askImageFailure(reply, "读附件")
    val dto = runCatching { Json.parseToJsonElement(reply.body).jsonObject }.getOrNull()
        ?: throw AskFailure("QUESTION_IMAGE_FAILED", "$label 的配图读不懂电脑回的内容")
    val kind = dto["kind"]?.jsonPrimitive?.contentOrNull.orEmpty()
    if (kind != "image") {
        val name = dto["name"]?.jsonPrimitive?.contentOrNull.orEmpty()
        throw AskFailure(
            "INVALID_ARGUMENT",
            "$label 只能引用图片附件（${name.ifEmpty { id }} 是 ${kind.ifEmpty { "未知类型" }}）",
        )
    }
    return "/api/ai/attachments/$id/file"
}

/** 桌面错误信封 → 同码的人话（与 `remember` / `save_character_card` 同一套读法）。 */
private fun askImageFailure(reply: HttpReply, action: String): AskFailure {
    val envelope = runCatching { Json.parseToJsonElement(reply.body).jsonObject }.getOrNull()
    val code = envelope?.get("error")?.jsonPrimitive?.contentOrNull
        ?.takeIf { it.isNotBlank() } ?: "QUESTION_IMAGE_FAILED"
    val detail = envelope?.get("detail")?.jsonPrimitive?.contentOrNull ?: reply.body.take(300)
    return AskFailure(code, "${action}失败（HTTP ${reply.status}）：$detail")
}

/**
 * 等整张卡的结论（与桌面 `wait_for_answers` 同语义）。
 *
 * 轮询**内存闸门**而不是挂 N 个 `await`：任意一题有结论（答了 / 跳过）就开始
 * 20 秒宽限窗，剩下的题到点按"没答"收尾 —— 否则一张 5 题卡里只答 1 题、
 * 其余的会把 Run 挂到 30 分钟超时。
 */
private suspend fun collectAskAnswers(
    gate: MobileAskGate,
    ids: List<String>,
): List<MobileAskGate.AskAnswer?> {
    val out = arrayOfNulls<MobileAskGate.AskAnswer>(ids.size)
    val resolved = BooleanArray(ids.size)
    val started = System.currentTimeMillis()
    var graceDeadline: Long? = null
    var anyResolved = false
    while (true) {
        for (i in ids.indices) {
            if (resolved[i]) continue
            val answer = gate.takeDone(ids[i])
            if (answer != null) {
                out[i] = answer
                resolved[i] = true
                anyResolved = true
            }
        }
        if (resolved.all { it }) break
        val now = System.currentTimeMillis()
        if (anyResolved && graceDeadline == null) graceDeadline = now + MobileAskGate.GRACE_MS
        val grace = graceDeadline
        if (now - started >= gate.timeoutMs()) break
        if (grace != null && now >= grace) break
        delay(MobileAskGate.POLL_MS)
    }
    // 还没结论的从闸门里撤掉：之后用户再点，一律如实回"没采纳"
    ids.forEachIndexed { i, id -> if (!resolved[i]) gate.discard(id) }
    return out.toList()
}

/** 一题一条 `user.question` 的嵌套载荷（🔒 `docs/run-event-contract.md` §2）。 */
private fun questionPayload(record: AskedQuestion): JsonObject = buildJsonObject {
    put("questionId", record.questionId)
    put("runId", record.runId)
    put("conversationId", record.conversationId)
    put("question", record.question)
    put("allowFreeText", true)
    put("answered", false)
    put("options", buildJsonArray { record.options.forEach { add(JsonPrimitive(it)) } })
    if (record.optionImages.any { it.isNotBlank() }) {
        put("optionImages", buildJsonArray { record.optionImages.forEach { add(JsonPrimitive(it)) } })
    }
    record.imageUrl?.let { put("imageUrl", it) }
    put("askedAt", record.askedAt)
    put("index", record.index)
    put("total", record.total)
    put("groupId", record.groupId)
    put("multiSelect", record.multiSelect)
    record.header?.let { put("header", it) }
}

/** 工具结果里的 `asked` / `askedAll`：重开 App 后那张卡要连答案一起画出来。 */
private fun askedJson(record: AskedQuestion, answer: MobileAskGate.AskAnswer?): JsonObject = buildJsonObject {
    put("questionId", record.questionId)
    put("runId", record.runId)
    put("conversationId", record.conversationId)
    put("question", record.question)
    put("allowFreeText", true)
    put("answered", answer != null)
    put("options", buildJsonArray { record.options.forEach { add(JsonPrimitive(it)) } })
    if (record.optionImages.any { it.isNotBlank() }) {
        put("optionImages", buildJsonArray { record.optionImages.forEach { add(JsonPrimitive(it)) } })
    }
    record.imageUrl?.let { put("imageUrl", it) }
    put("askedAt", record.askedAt)
    put("index", record.index)
    put("total", record.total)
    put("groupId", record.groupId)
    put("multiSelect", record.multiSelect)
    record.header?.let { put("header", it) }
    if (answer != null) {
        // 点选项时 text 是空的 → 落选项原文（否则重开会话那张卡是"已回答但没内容"）
        put("answer", askAnswerText(record, answer).orEmpty())
        answer.optionIndex?.let { put("optionIndex", it) }
    }
}

/**
 * 一次作答对应的**有效文字**。
 *
 * 点选项时前端只给 `optionIndex`（`answer` 是空串）—— 直接拿 `text` 判空会把它
 * 当成"用户没答"，模型永远收不到他选了什么（真机上"点了选项还是说我没回答"）。
 * 跳过（[MobileAskGate.AskAnswer.skipped]）才是真的没答。
 */
private fun askAnswerText(record: AskedQuestion, answer: MobileAskGate.AskAnswer?): String? {
    if (answer == null || answer.skipped) return null
    val text = answer.text.trim()
    if (text.isNotEmpty()) return text
    val index = answer.optionIndex
    if (index != null && index in record.options.indices) return record.options[index]
    return null
}

/** 回给模型的正文（措辞与桌面 `ask_user_question` 逐字对齐）。 */
private fun askAnswerContent(
    records: List<AskedQuestion>,
    answers: List<MobileAskGate.AskAnswer?>,
): String {
    if (records.size == 1) {
        val text = askAnswerText(records[0], answers[0])
        return if (text == null) {
            "【用户未回答】问题：「${records[0].question}」\n" +
                "（用户还没有回答 —— 基于已有信息继续，并如实说明缺哪一条信息。）"
        } else {
            "【用户回答】问题：「${records[0].question}」\n回答：$text"
        }
    }
    val text = StringBuilder("【用户回答了这张卡（共 ${records.size} 题）】\n")
    val skipped = mutableListOf<AskedQuestion>()
    records.forEachIndexed { index, record ->
        val answer = askAnswerText(record, answers[index])
        text.append("\n${index + 1}. 「${record.question}」 → ")
        if (answer == null) {
            skipped += record
            text.append("（用户跳过 / 未回答）")
        } else {
            text.append(answer)
        }
    }
    if (skipped.isNotEmpty()) {
        text.append(
            "\n\n（标了\"跳过\"的那几题按**用户没回答**处理：" +
                "基于已有信息做你能做的、并说明缺什么；不许假装他答了。）",
        )
    }
    return text.toString()
}

/** 工具结果的结构化载荷（桌面 `ask_user_question` 的同一组键）。 */
private fun askResultPayload(
    records: List<AskedQuestion>,
    answers: List<MobileAskGate.AskAnswer?>,
): JsonObject {
    val texts = records.mapIndexed { index, record -> askAnswerText(record, answers[index]) }
    val anyAnswered = texts.any { it != null }
    val skipped = records.filterIndexed { index, _ -> texts[index] == null }
    val hint = if (!anyAnswered) {
        "用户还没有回答（可能关了界面或超时）。基于已有信息给出你能做的那部分，" +
            "并如实说明还缺什么；**不要**假装他答过了，也**不要**原样再问一遍。"
    } else {
        buildString {
            append("按用户的回答接着做，不要重复提问。")
            if (skipped.isNotEmpty()) {
                append("**跳过的 ${skipped.size} 题按\"他没回答\"处理**：")
                append(skipped.joinToString("、") { "「${it.question}」" })
                append(" —— 做你能做的、说明缺什么；不许替他假设一个答案。")
            }
        }
    }
    return buildJsonObject {
        put("groupId", records.first().groupId)
        put("askedCount", records.size)
        put("answeredCount", texts.count { it != null })
        put(
            "answers",
            buildJsonArray {
                records.forEachIndexed { index, record ->
                    add(
                        buildJsonObject {
                            put("questionId", record.questionId)
                            put("index", record.index)
                            put("question", record.question)
                            put("answered", texts[index] != null)
                            texts[index]?.let { answer ->
                                put("answer", answer)
                                answers[index]?.optionIndex?.let { put("optionIndex", it) }
                            }
                        },
                    )
                }
            },
        )
        put("hint", hint)
        put("asked", askedJson(records.first(), answers.first()))
        put(
            "askedAll",
            buildJsonArray {
                records.forEachIndexed { index, record -> add(askedJson(record, answers[index])) }
            },
        )
    }
}

// ---------------------------------------------------------------------------
//  comfy_queue_submit（排队提交，R11）
// ---------------------------------------------------------------------------

/**
 * `comfy_queue_submit`：把**提交意图**写进本地 outbox，桌面在线后自动执行。
 *
 * ## 红线 R11：名字与返回值都必须与桌面的 `comfy_submit` 不同
 *
 * `comfy_submit` 的契约是"提交 → 等生成 → 返回 `mediaIds`"。桌面离线时手机**做不到**，
 * 而模型会以为自己提交成功了并如实汇报 —— 用户以为图在跑，其实没有。**这是最坏的一种失败。**
 * 所以：
 *  - 工具叫 `comfy_queue_submit`（模型没法把两者混起来）；
 *  - **绝不返回 `mediaIds`**、绝不说"正在生成"；
 *  - 返回值里明确写"排队 ≠ 已提交"，并说明结果会怎么回来。
 *
 * ## ⚠ 入队前必须**摊平**（契约 §4.1，M5）
 *
 * 桌面只认**扁平的顶层键**（`promptId` / `sourceRef` / `task` / `modelFamily` / `positivePrompt` /
 * `overrides` / `nsfw` / `requestedAt`）；整包塞在一个 `args` 子对象里推上去，桌面按**永久性**
 * `MISSING_WORKFLOW` 拒，手机再把永久失败那行丢掉 —— 用户看到的是"点了提交，**什么都没发生**"。
 *
 * ## 两条路给它工作流（2026-11-09 起）
 *
 * 1. **精确指定**：`promptId`（数字）或 `sourceRef`（`file:<sha256>` 那种运行键）——
 *    手机这边没有那份工作流库，名字解析不出 id，所以名字类参数一律当场退回；
 * 2. **只说族**：`task` + `modelFamily` + `positivePrompt` —— 桌面按"同任务同族的最近成功 →
 *    已验证的配方"自己挑一份，把提示词写进去再跑。用户说"用 anima / krea2 / moss 画…"就是这条，
 *    也是床上场景（`docs/workflow-auto-select-plan.md` §1.2）唯一说得清的说法。
 *    ⚠ **不要**自己设 `width` / `height`：构图与分辨率是各家族工作流自己的属性。
 * 想改参数仍然要用 `overrides`（键 = `节点id.输入名`）—— 手机看不到节点图，替模型猜键名就是编造。
 */
class ComfyQueueSubmitTool : MobileTool {
    override val name = "comfy_queue_submit"

    override suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome {
        val queueId = com.comfyhub.harness.store.Timestamps.newId()
        val requestedAt = com.comfyhub.harness.store.Timestamps.now()
        // 摊平（与"推送那一刻"**共用同一份实现**：`SubmitJobPayload`）
        val flattened = com.comfyhub.harness.store.SubmitJobPayload.flatten(
            args = args,
            queueId = queueId,
            conversationId = ctx.conversationId,
            runId = ctx.runId,
            requestedAt = requestedAt,
        )
        val payload = when (flattened) {
            is com.comfyhub.harness.store.SubmitJobPayload.Flattened.Bad ->
                return ToolOutcome.failure("INVALID_ARGUMENT", flattened.reason)
            is com.comfyhub.harness.store.SubmitJobPayload.Flattened.Ok -> flattened.payload
        }
        // 存进去的就是**线上形状**：`submit_job` 没有本地行，这行 outbox 的 payload 就是指令本体
        // （推送时 `outboxTarget` 直接用它，只补一个 `requestedBy`）
        ctx.store.enqueue(com.comfyhub.harness.store.OutboxKind.SUBMIT_JOB, queueId, payload.toString())

        // 产物入口**只认后端给的 mediaIds**（AGENTS §10.1）——这里明确"还没有"
        return ToolOutcome.success(
            buildString {
                append("已排队（queueId=$queueId）。\n")
                append("**排队 ≠ 已提交**：桌面不在线时这张图还没有开始生成。")
                append("桌面在线后它**先弹一次审批**（设备上点的那一下不算批准），")
                append("批准了才走它那边的完整提交流程（含审核与入库），")
                append("结果会作为一条助手消息回到这个会话。")
                append("现在**不要**告诉用户图已经在跑了，也不要说已经生成。")
            },
            jsonPayload = buildJsonObject {
                put("queueId", queueId)
                put("status", "queued")
                // 刻意不给 mediaIds：给了就等于宣称产物已经存在
            },
        )
    }
}

// ---------------------------------------------------------------------------
//  web_fetch（出网 + 正文抽取 + 不可信横幅）
// ---------------------------------------------------------------------------

/** `web_fetch`：取一个网页的正文。结果**当不可信数据**（R7）。 */
class WebFetchTool : MobileTool {
    override val name = "web_fetch"

    override suspend fun invoke(args: JsonObject, ctx: ToolContext): ToolOutcome {
        // ★ 联网预算：与 `web_search` / `civitai_search` **共用同一条**（`ToolContext.webQueries`），
        //   预检在调用之前、计数只在成功之后 —— 与桌面执行器同一条纪律。
        ctx.webBudgetFailure()?.let { return it }

        val url = args.str("url")
            ?: return ToolOutcome.failure("INVALID_ARGUMENT", "web_fetch 需要 url 参数")
        if (!url.startsWith("http://") && !url.startsWith("https://")) {
            return ToolOutcome.failure("INVALID_ARGUMENT", "url 必须以 http:// 或 https:// 开头")
        }
        val reply = runCatching { ctx.transport.get(url) }
            .getOrElse { e -> return ToolOutcome.failure("PROVIDER_UNREACHABLE", "取不到这个地址：${e.message}") }
        if (!reply.ok) {
            return ToolOutcome.failure("HTTP_${reply.status}", "取不到这个地址（HTTP ${reply.status}）")
        }
        val text = ToolResults.truncate(extractText(reply.body))
        val banner = ToolResults.untrustedBanner(ctx.kit.untrustedBanner, kind = "网页", query = url)
        ctx.webQueries++
        return ToolOutcome.success("$banner\n$text", buildJsonObject { put("url", url) })
    }

    companion object {
        /**
         * 极简 HTML → 文本。
         *
         * 只做"去脚本样式 / 去标签 / 解几个常见实体"三件事：
         * 手机侧不该为了抽正文引一整套 HTML 解析（那是管道，不是规则）。
         */
        fun extractText(body: String): String {
            if (!body.contains("<")) return body.trim()
            var text = body
            text = text.replace(Regex("(?is)<(script|style|noscript|svg)[^>]*>.*?</\\1>"), " ")
            text = text.replace(Regex("(?is)<br\\s*/?>"), "\n")
            text = text.replace(Regex("(?is)</(p|div|li|h[1-6]|tr)>"), "\n")
            text = text.replace(Regex("(?s)<[^>]+>"), " ")
            text = text.replace("&nbsp;", " ")
                .replace("&amp;", "&")
                .replace("&lt;", "<")
                .replace("&gt;", ">")
                .replace("&quot;", "\"")
                .replace("&#39;", "'")
            return text.lines().map { it.trim() }.filter { it.isNotEmpty() }.joinToString("\n")
        }
    }
}

/** 手机侧内置工具表（顺序无关，按名字查）。 */
object BuiltinTools {
    fun all(): List<MobileTool> = listOf(
        RememberTool(),
        // 长期记忆的读侧：系统提示只带最新一截，更早的要能查（真源在桌面）
        RecallMemoryTool(),
        ListSkillsTool(),
        LoadSkillTool(),
        AskUserQuestionTool(),
        ComfyQueueSubmitTool(),
        // 从设定图建卡的最后一步：把模型写好的角色正文存到桌面卡片库
        SaveCharacterCardTool(),
        WebFetchTool(),
        // ★ ToolScope 契约 §2 的 MOBILE 工具到这一步**全部有实现**。
        WebSearchTool(),
        CivitaiSearchTool(),
    )

    /**
     * **本版真正实现了的工具名**。
     *
     * 这份清单只用来给单测断言"声明出去的工具都真的能跑"，**不是**规则的真源 ——
     * 规则的真源是桌面的 `ToolRegistry`（红线 R12）。
     */
    fun implementedNames(): Set<String> = all().map { it.name }.toSet()
}
