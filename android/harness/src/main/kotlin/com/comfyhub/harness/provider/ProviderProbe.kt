package com.comfyhub.harness.provider

import com.comfyhub.harness.net.HttpFailure
import com.comfyhub.harness.net.HttpTransport
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import java.net.URI
import java.net.URLEncoder
import java.nio.charset.StandardCharsets

/**
 * 手机本机 Provider 的**连接测试 / 模型发现**（M6 的最后一块）。
 *
 * 为什么这件事必须由手机自己做：手机上 provider 清单与密钥都在本机（`ai_providers` +
 * Android Keystore），桌面既不知道这条 id、也没有这把 key。桌面那套 `provider_probe.rs`
 * 复用了 SSRF 闸门、代理选择与内置能力目录；手机只需要"这个地址 + 这把 key 能不能用"
 * 和"它列出哪些模型"这两件事。
 *
 * 与桌面**逐条对齐**的四条判据：
 *  1. Base URL 带不带 `/v1` 是两个地址，**两个候选都试**；
 *  2. `/models` 回 404 **不等于鉴权失败**（很多网关没有这个端点），只要不是 401/403
 *     就认为连通，模型列表算"不可用"；
 *  3. 密钥不进日志、不进错误正文（这里只报状态码与截断后的正文）；
 *  4. 能力**不猜**：接口只给 id 时，候选按"仅文本、未识别"交给界面，由用户自己补。
 */
data class ProviderSpec(
    val api: String,
    val baseUrl: String,
    val trust: String = "public",
    val headers: Map<String, String> = emptyMap(),
    val query: Map<String, String> = emptyMap(),
)

data class ProbeResult(
    val ok: Boolean,
    val httpStatus: Int?,
    val code: String?,
    val message: String,
    val modelIds: List<String>,
    val modelCount: Int?,
)

object ProviderProbe {

    /** 探测一次（同时拿模型列表；够用，不再发第二次请求）。 */
    fun probe(transport: HttpTransport, spec: ProviderSpec, secret: String?): ProbeResult {
        trustFailure(spec)?.let { return ProbeResult(false, null, "CONFIG_ERROR", it, emptyList(), null) }
        val headers = headersFor(spec, secret)
        var sawModelListUnavailable = false
        var lastDetail = ""
        for (url in candidates(spec.baseUrl, spec.api)) {
            val full = withQuery(url, spec.query)
            val reply = try {
                transport.get(full, headers)
            } catch (e: HttpFailure) {
                return ProbeResult(
                    ok = false,
                    httpStatus = e.status,
                    code = "PROVIDER_UNREACHABLE",
                    message = "连不上这个地址：${e.message ?: "网络不可达"}",
                    modelIds = emptyList(),
                    modelCount = null,
                )
            }
            when {
                reply.status in 200..299 -> {
                    val ids = parseModelIds(reply.body)
                    return ProbeResult(
                        ok = true,
                        httpStatus = reply.status,
                        code = null,
                        message = if (ids.isEmpty()) {
                            "连接正常，但服务端没有列出任何模型；可以手动添加模型。"
                        } else {
                            "连接正常，发现 ${ids.size} 个模型。"
                        },
                        modelIds = ids,
                        modelCount = ids.size,
                    )
                }
                reply.status == 404 -> {
                    // 这个候选没有 /models（或者整条路径不对）：试另一个候选
                    sawModelListUnavailable = true
                    lastDetail = reply.body.take(200)
                }
                reply.status == 401 || reply.status == 403 -> {
                    return ProbeResult(
                        ok = false,
                        httpStatus = reply.status,
                        code = "AUTH_FAILED",
                        message = "鉴权失败（HTTP ${reply.status}）：密钥不对、没有权限，或这个端点不接受当前鉴权方式。",
                        modelIds = emptyList(),
                        modelCount = null,
                    )
                }
                reply.status in 500..599 -> {
                    return ProbeResult(
                        ok = false,
                        httpStatus = reply.status,
                        code = "UPSTREAM_ERROR",
                        message = "服务端报错（HTTP ${reply.status}）；地址可能对，但上游自己坏了。",
                        modelIds = emptyList(),
                        modelCount = null,
                    )
                }
                else -> {
                    return ProbeResult(
                        ok = false,
                        httpStatus = reply.status,
                        code = "HTTP_${reply.status}",
                        message = "连接返回了 HTTP ${reply.status}：${reply.body.take(200)}",
                        modelIds = emptyList(),
                        modelCount = null,
                    )
                }
            }
        }
        if (sawModelListUnavailable) {
            // 不是鉴权失败：能连上，只是没有列表端点。与桌面 `MODEL_LIST_UNAVAILABLE` 同义。
            return ProbeResult(
                ok = true,
                httpStatus = 404,
                code = "MODEL_LIST_UNAVAILABLE",
                message = "能连上这个地址，但它没有模型列表端点（HTTP 404）；" +
                    "可以手动添加模型，或确认 Base URL 是否该带 /v1。" +
                    if (lastDetail.isBlank()) "" else "（服务端说：${lastDetail}）",
                modelIds = emptyList(),
                modelCount = null,
            )
        }
        return ProbeResult(false, null, "CONFIG_ERROR", "Base URL 为空，无法探测。", emptyList(), null)
    }

    /** Base URL 带 / 不带 `/v1` 的两个候选（先试协议推荐的那个）。 */
    fun candidates(baseUrl: String, api: String): List<String> {
        val base = baseUrl.trim().trimEnd('/')
        if (base.isEmpty()) return emptyList()
        val hasV1 = base.endsWith("/v1")
        val primary = if (api == "anthropic-messages") {
            if (hasV1) "$base/models" else "$base/v1/models"
        } else {
            "$base/models"
        }
        val alternateBase = if (hasV1) base.removeSuffix("/v1") else "$base/v1"
        val alternate = "$alternateBase/models"
        return listOf(primary, alternate).distinct()
    }

    /** 从 OpenAI 的 `data[]` / 富信息的 `models[]` / 裸数组里取模型 id（不猜能力）。 */
    fun parseModelIds(body: String): List<String> {
        val root = runCatching { Json.parseToJsonElement(body) }.getOrNull() ?: return emptyList()
        val array: JsonArray? = when (root) {
            is JsonArray -> root
            is JsonObject -> (root["data"] ?: root["models"]) as? JsonArray
            else -> null
        }
        return array.orEmpty().mapNotNull { item ->
            when (item) {
                is JsonPrimitive -> item.contentOrNull
                is JsonObject -> item["id"]?.jsonPrimitive?.contentOrNull
                    ?: item["name"]?.jsonPrimitive?.contentOrNull
                else -> null
            }
        }.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
    }

    private fun headersFor(spec: ProviderSpec, secret: String?): Map<String, String> {
        val headers = linkedMapOf<String, String>()
        if (!secret.isNullOrBlank()) {
            if (spec.api == "anthropic-messages") {
                headers["x-api-key"] = secret
                headers["anthropic-version"] = headers["anthropic-version"] ?: "2023-06-01"
            } else {
                headers["Authorization"] = "Bearer $secret"
            }
        }
        // Provider 自己配的额外头最后覆盖（例如 OpenCode 的 x-opencode-session）
        headers.putAll(spec.headers)
        return headers
    }

    private fun withQuery(url: String, query: Map<String, String>): String {
        if (query.isEmpty()) return url
        val encoded = query.entries.joinToString("&") { (key, value) ->
            "${URLEncoder.encode(key, StandardCharsets.UTF_8.name())}=" +
                URLEncoder.encode(value, StandardCharsets.UTF_8.name())
        }
        return if (url.contains('?')) "$url&$encoded" else "$url?$encoded"
    }

    /**
     * 端点信任判据（与桌面 `endpoint_guard` 同一套大意）：
     * 公网必须 https；标成 loopback / private-network 的必须真的落在对应网段。
     *
     * 手机上的 provider 是用户手填的，界面不提供"信任级别"选项，所以这里**按地址现判**：
     * 填了 `http://` 又落在本机 / 内网 / Tailscale 就放行，否则按公网拒绝。
     */
    private fun trustFailure(spec: ProviderSpec): String? {
        val uri = runCatching { URI(spec.baseUrl.trim()) }.getOrNull()
            ?: return "Base URL 不是合法地址：${spec.baseUrl}"
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") {
            return "Base URL 必须以 http:// 或 https:// 开头。"
        }
        val host = uri.host?.lowercase()?.trim('[', ']')
            ?: return "Base URL 里没有主机名：${spec.baseUrl}"
        if (scheme == "https") return null
        // http：只有本机 / 内网 / Tailscale / .local 才允许（公网明文密钥 = 泄密）
        val local = isLoopbackHost(host) || isPrivateHost(host)
        return when (spec.trust) {
            "unsafe-any" -> null
            "loopback" -> if (isLoopbackHost(host)) null else "这条 Provider 标了「仅本机」，但地址不是回环地址。"
            "private-network" -> if (isLoopbackHost(host) || isPrivateHost(host)) null
                else "这条 Provider 标了「局域网」，但地址不是内网地址。"
            else -> if (local) null else "公网地址必须用 https（明文 http 会把密钥暴露在网络上）。"
        }
    }

    private fun isLoopbackHost(host: String): Boolean =
        host == "localhost" || host == "::1" || host.startsWith("127.")

    private fun isPrivateHost(host: String): Boolean {
        if (host.endsWith(".local")) return true
        val octets = host.split('.').mapNotNull { it.toIntOrNull() }
        if (octets.size != 4) return false
        val (a, b) = octets[0] to octets[1]
        return when {
            a == 10 -> true
            a == 192 && b == 168 -> true
            a == 172 && b in 16..31 -> true
            // Tailscale CGNAT 100.64.0.0/10
            a == 100 && b in 64..127 -> true
            a == 169 && b == 254 -> true
            else -> false
        }
    }
}
