package com.comfyhub.harness.provider

import com.comfyhub.harness.net.HttpFailure
import com.comfyhub.harness.net.HttpReply
import com.comfyhub.harness.net.HttpTransport
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProviderProbeTest {

    private class FakeTransport(
        private val routes: MutableMap<String, HttpReply> = mutableMapOf(),
    ) : HttpTransport {
        val gets = mutableListOf<Pair<String, Map<String, String>>>()

        override fun get(url: String, headers: Map<String, String>): HttpReply {
            gets += url to headers
            routes[url]?.let { return it }
            // 候选里的第二个地址默认 404（模拟"带不带 /v1 只有一个能用"）
            return HttpReply(404, "not found")
        }

        override fun postJson(url: String, body: String, headers: Map<String, String>): HttpReply =
            HttpReply(404, "not found")

        override fun postJsonStreaming(
            url: String,
            body: String,
            headers: Map<String, String>,
            onLine: (String) -> Unit,
        ): Int = 404
    }

    private val spec = ProviderSpec(
        api = "openai-completions",
        baseUrl = "https://api.example.com/v1",
        trust = "public",
    )

    @Test
    fun `200 时解析 data 里的模型 id，并带上鉴权头`() {
        val transport = FakeTransport(
            mutableMapOf(
                "https://api.example.com/v1/models" to HttpReply(
                    200,
                    """{"data":[{"id":"m-1"},{"id":"m-2"},{"id":"m-1"}]}""",
                ),
            ),
        )
        val result = ProviderProbe.probe(transport, spec, "sk-1")
        assertTrue(result.message, result.ok)
        assertEquals(listOf("m-1", "m-2"), result.modelIds)
        assertEquals(2, result.modelCount)
        assertEquals("Bearer sk-1", transport.gets.single().second["Authorization"])
    }

    @Test
    fun `401 是鉴权失败，不是撞了第二个地址`() {
        val transport = FakeTransport(
            mutableMapOf(
                "https://api.example.com/v1/models" to HttpReply(401, "bad key"),
            ),
        )
        val result = ProviderProbe.probe(transport, spec, "bad")
        assertFalse(result.ok)
        assertEquals("AUTH_FAILED", result.code)
        assertEquals(1, transport.gets.size)
    }

    @Test
    fun `两个候选都 404：算连通，只是没有模型列表`() {
        val transport = FakeTransport()
        val result = ProviderProbe.probe(transport, spec, null)
        assertTrue(result.message, result.ok)
        assertEquals("MODEL_LIST_UNAVAILABLE", result.code)
        assertEquals(2, transport.gets.size)
    }

    @Test
    fun `公网明文 http 直接拒绝（密钥不能裸奔）`() {
        val result = ProviderProbe.probe(
            FakeTransport(),
            spec.copy(baseUrl = "http://api.example.com/v1", trust = "public"),
            "sk",
        )
        assertFalse(result.ok)
        assertEquals("CONFIG_ERROR", result.code)
        assertTrue(result.message.contains("https"))
    }

    @Test
    fun `内网明文 http 放行，且地址带不带 v1 都能找到`() {
        val transport = FakeTransport(
            mutableMapOf(
                "http://192.168.1.8:11434/v1/models" to HttpReply(200, """{"data":[{"id":"qwen"}]}"""),
            ),
        )
        val result = ProviderProbe.probe(
            transport,
            spec.copy(baseUrl = "http://192.168.1.8:11434", trust = "private-network"),
            null,
        )
        assertTrue(result.message, result.ok)
        assertEquals(listOf("qwen"), result.modelIds)
    }

    @Test
    fun `网络层失败归到 PROVIDER_UNREACHABLE`() {
        val transport = object : HttpTransport {
            override fun get(url: String, headers: Map<String, String>): HttpReply =
                throw HttpFailure(null, "拒绝连接")
            override fun postJson(url: String, body: String, headers: Map<String, String>): HttpReply =
                HttpReply(404, "")
            override fun postJsonStreaming(
                url: String,
                body: String,
                headers: Map<String, String>,
                onLine: (String) -> Unit,
            ): Int = 404
        }
        val result = ProviderProbe.probe(transport, spec, "sk")
        assertFalse(result.ok)
        assertEquals("PROVIDER_UNREACHABLE", result.code)
    }

    @Test
    fun `候选地址：带 v1 去掉试一个，不带 v1 补上试一个`() {
        assertEquals(
            listOf("https://x/v1/models", "https://x/models"),
            ProviderProbe.candidates("https://x/v1", "openai-completions"),
        )
        assertEquals(
            listOf("https://x/models", "https://x/v1/models"),
            ProviderProbe.candidates("https://x", "openai-completions"),
        )
    }
}
