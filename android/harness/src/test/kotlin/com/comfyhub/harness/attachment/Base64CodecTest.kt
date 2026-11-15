package com.comfyhub.harness.attachment

import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Base64

/**
 * 手机内联图片的 base64 必须与桌面 / Dart 逐字节一致。
 *
 * 这里用 JVM 自带的 `java.util.Base64` 当参照（只在测试进程里用；生产代码不能用它，
 * 因为 Android API 24 没有这个类，见 [Base64Codec] 的文件头）。
 */
class Base64CodecTest {

    @Test
    fun `三种补位长度都与标准编码一致`() {
        assertEquals("", Base64Codec.encode(ByteArray(0)))
        assertEquals("QQ==", Base64Codec.encode("A".toByteArray()))
        assertEquals("QUI=", Base64Codec.encode("AB".toByteArray()))
        assertEquals("QUJD", Base64Codec.encode("ABC".toByteArray()))
    }

    @Test
    fun `0 到 255 的每个字节都与标准编码一致`() {
        val bytes = ByteArray(256) { it.toByte() }
        assertEquals(
            Base64.getEncoder().encodeToString(bytes),
            Base64Codec.encode(bytes),
        )
    }
}
