package com.example.viewer

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

/**
 * 「拍一张照片」与「上传前压缩」的窄通道。
 *
 * 为什么不用 image_picker：相机只需要一个 `ACTION_IMAGE_CAPTURE` + FileProvider，
 * 压缩只需要 `BitmapFactory`；多引一个插件（及其 Android 原生依赖）不划算，而
 * 本工程已经为“保存相册 / 分享”开过两条同样窄的通道。
 *
 * 两条边界：
 *  1. 拍到的照片**只写 App 缓存**（FileProvider 授权），不碰公共相册；
 *  2. 压缩失败**原样返回原图**，由调用方决定是否继续上传 —— 不因为压缩失败就丢掉用户选的图。
 */
object PhotoBridge {
    private const val CHANNEL = "comfyhub/photo"
    private const val REQUEST_CAPTURE = 7302

    private var pendingResult: MethodChannel.Result? = null
    private var pendingFile: File? = null
    private val worker = Executors.newSingleThreadExecutor()

    fun attach(messenger: BinaryMessenger, activity: Activity) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "capture" -> capture(activity, result)
                "compress" -> {
                    val path = call.argument<String>("path").orEmpty()
                    val maxSide = call.argument<Int>("maxSide") ?: 2048
                    val quality = call.argument<Int>("quality") ?: 88
                    if (path.isBlank()) {
                        result.error("BAD_ARGUMENTS", "没有文件路径", null)
                        return@setMethodCallHandler
                    }
                    worker.execute {
                        val out = runCatching { compress(path, maxSide, quality) }.getOrNull()
                        activity.runOnUiThread {
                            if (out != null) result.success(out) else result.error(
                                "COMPRESS_FAILED",
                                "这张图压缩失败，已保留原图",
                                null,
                            )
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun capture(activity: Activity, result: MethodChannel.Result) {
        if (pendingResult != null) {
            result.error("BUSY", "上一次拍照还没结束", null)
            return
        }
        val dir = File(activity.cacheDir, "captures").apply { mkdirs() }
        val file = File(dir, "capture-${System.currentTimeMillis()}.jpg")
        val uri: Uri = FileProvider.getUriForFile(
            activity,
            "${activity.packageName}.fileprovider",
            file,
        )
        val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
            putExtra(MediaStore.EXTRA_OUTPUT, uri)
            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        if (intent.resolveActivity(activity.packageManager) == null) {
            result.error("NO_CAMERA_APP", "这台设备没有可用的相机应用", null)
            return
        }
        pendingResult = result
        pendingFile = file
        activity.startActivityForResult(intent, REQUEST_CAPTURE)
    }

    /** MainActivity.onActivityResult 转进来。 */
    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CAPTURE) return false
        val result = pendingResult ?: return true
        val file = pendingFile
        pendingResult = null
        pendingFile = null
        if (resultCode != Activity.RESULT_OK || file == null || !file.isFile || file.length() <= 0L) {
            file?.delete()
            result.error("CANCELLED", "没有拍到照片", null)
        } else {
            result.success(file.absolutePath)
        }
        return true
    }

    /**
     * 长边压到 [maxSide]、JPEG 质量 [quality]，写进缓存。
     *
     * 手机原图常见 4000×3000 / 5~12MB，直接传会让局域网很慢、也容易撞 8MB 内联上限。
     * 压缩只在上传链路里用，**不改用户相册里的原图**。
     */
    private fun compress(path: String, maxSide: Int, quality: Int): String {
        val source = File(path)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw IllegalArgumentException("不是图片")
        if (bounds.outWidth <= maxSide && bounds.outHeight <= maxSide && source.length() <= 8L * 1024 * 1024) {
            return path
        }
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
        val decoded = BitmapFactory.decodeFile(
            path,
            BitmapFactory.Options().apply { inSampleSize = sample },
        ) ?: throw IllegalArgumentException("解码失败")
        val scale = minOf(1f, maxSide.toFloat() / maxOf(decoded.width, decoded.height))
        val scaled = if (scale < 1f) {
            Bitmap.createScaledBitmap(
                decoded,
                (decoded.width * scale).toInt().coerceAtLeast(1),
                (decoded.height * scale).toInt().coerceAtLeast(1),
                true,
            )
        } else {
            decoded
        }
        val dir = File(source.parentFile ?: File("."), ".comfyhub-compressed").apply { mkdirs() }
        val out = File(dir, "upload-${System.currentTimeMillis()}.jpg")
        FileOutputStream(out).use { stream ->
            scaled.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(40, 95), stream)
        }
        if (scaled !== decoded) scaled.recycle()
        decoded.recycle()
        if (out.length() <= 0L) throw IllegalStateException("写文件失败")
        return out.absolutePath
    }
}
