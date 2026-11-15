package com.comfyhub.harness.attachment

/**
 * 标准 Base64（带 `=` 补位，**不含**换行）。
 *
 * 为什么不用 `java.util.Base64`：它从 Android **API 26** 才有，而本工程的 `minSdk = 24`
 * （Android 7）。手机内联图片的 base64 必须在所有受支持系统上都能算出来，所以这里只做
 * 一张查表、一个纯函数，不依赖任何 Android / JDK 版本。
 *
 * 与 `android.util.Base64.NO_WRAP`、Dart `base64Encode` 的输出逐字节一致；
 * 用例 `Base64CodecTest` 钉住三种补位长度（无补位 / `=` / `==`）。
 */
internal object Base64Codec {
    private const val TABLE = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

    fun encode(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        val out = StringBuilder((bytes.size + 2) / 3 * 4)
        var i = 0
        while (i + 2 < bytes.size) {
            val n = ((bytes[i].toInt() and 0xff) shl 16) or
                ((bytes[i + 1].toInt() and 0xff) shl 8) or
                (bytes[i + 2].toInt() and 0xff)
            out.append(TABLE[(n ushr 18) and 0x3f])
            out.append(TABLE[(n ushr 12) and 0x3f])
            out.append(TABLE[(n ushr 6) and 0x3f])
            out.append(TABLE[n and 0x3f])
            i += 3
        }
        when (bytes.size - i) {
            1 -> {
                val n = (bytes[i].toInt() and 0xff) shl 16
                out.append(TABLE[(n ushr 18) and 0x3f])
                out.append(TABLE[(n ushr 12) and 0x3f])
                out.append("==")
            }
            2 -> {
                val n = ((bytes[i].toInt() and 0xff) shl 16) or
                    ((bytes[i + 1].toInt() and 0xff) shl 8)
                out.append(TABLE[(n ushr 18) and 0x3f])
                out.append(TABLE[(n ushr 12) and 0x3f])
                out.append(TABLE[(n ushr 6) and 0x3f])
                out.append('=')
            }
        }
        return out.toString()
    }
}
