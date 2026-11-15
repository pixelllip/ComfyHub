package com.example.viewer

import android.app.Activity
import android.content.Intent
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 「分享产物」的窄通道：把**已经缓存到本机**的一条产物交给系统分享面板。
 *
 * 为什么不用第三方 share 插件：需求只有一个 `ACTION_SEND`（图片 / 视频 / 音频），
 * 而 FileProvider 的授权与 MIME 都由系统处理；多引一个依赖只会让装配面变大。
 *
 * 安全边界：
 *  1. 只接受**本机缓存文件**（FileProvider 的 path 配置限定在 cache / files 下，
 *     越界的路径会直接抛异常，不会把任意文件分享出去）；
 *  2. 只给 `FLAG_GRANT_READ_URI_PERMISSION`，不给写；
 *  3. 分享面板由系统弹出，App 不持有对方的生命周期。
 */
object ShareBridge {
    private const val CHANNEL = "comfyhub/share"

    fun attach(messenger: BinaryMessenger, activity: Activity) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "shareFile" -> {
                    val path = call.argument<String>("path").orEmpty()
                    val mime = call.argument<String>("mime")?.takeIf { it.isNotBlank() }
                        ?: "application/octet-stream"
                    if (path.isBlank()) {
                        result.error("BAD_ARGUMENTS", "没有要分享的文件路径", null)
                        return@setMethodCallHandler
                    }
                    val file = File(path)
                    if (!file.isFile) {
                        result.error("FILE_MISSING", "要分享的文件不在本机：$path", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val uri = FileProvider.getUriForFile(
                            activity,
                            "${activity.packageName}.fileprovider",
                            file,
                        )
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = mime
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        activity.startActivity(Intent.createChooser(send, "分享"))
                        result.success(true)
                    } catch (e: Throwable) {
                        result.error("SHARE_FAILED", "打不开系统分享：${e.message}", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
