package com.example.viewer

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.view.WindowManager
import com.comfyhub.harness.bridge.HarnessBridge
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 手机端的入口 Activity。
 *
 * 除了 Flutter 自己，它只挂一件事：**harness 桥**（M3）。
 *
 * | 通道 | 方向 | 用途 |
 * | --- | --- | --- |
 * | `comfyhub/harness`（MethodChannel） | Dart → Kotlin | 取 run-kit、起 Run、取消、答提问、读本地会话 |
 * | `comfyhub/harness/events`（EventChannel） | Kotlin → Dart | 与桌面**同一套** `RunEvent` 事件流 |
 * | `comfyhub/system_theme`（MethodChannel） | Dart → Kotlin | 系统强调色（Android 12+ 的 Material You 取色） |
 *
 * ⚠ 桥里**没有任何规则文案**：系统提示、工具描述、安全横幅全部来自桌面下发的 run-kit
 * （红线 R13）。这里只做搬运。
 */
class MainActivity : FlutterActivity() {

    private var bridge: HarnessBridge? = null
    private var discovery: DiscoveryBridge? = null
    private var replyNotifications: ReplyNotificationBridge? = null

    override fun onResume() {
        super.onResume()
        appVisible = true
    }

    override fun onPause() {
        appVisible = false
        super.onPause()
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            return
        }
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            NOTIFICATION_PERMISSION_REQUEST,
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        bridge = HarnessBridge(
            applicationContext,
            keepScreenOn = { on ->
                // 回主线程改窗口标志：桥的收尾回调在协程线程上
                runOnUiThread {
                    if (on) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                }
            },
            ensureNotificationPermission = {
                runOnUiThread { requestNotificationPermissionIfNeeded() }
            },
        ).also {
            it.attach(flutterEngine.dartExecutor.binaryMessenger)
        }
        // 产物保存到系统相册（这条通道不走 harness：它要 Activity 的权限与 MediaStore）
        MediaSaver.attach(flutterEngine.dartExecutor.binaryMessenger, this)
        // 产物分享到其他 App（ACTION_SEND + FileProvider）
        ShareBridge.attach(flutterEngine.dartExecutor.binaryMessenger, this)
        // 拍照 + 上传前压缩（ACTION_IMAGE_CAPTURE + BitmapFactory）
        PhotoBridge.attach(flutterEngine.dartExecutor.binaryMessenger, this)
        // 局域网桌面发现（UDP 4039；与 Rust mobile::discovery 配套）
        discovery = DiscoveryBridge(applicationContext).also {
            it.attach(flutterEngine.dartExecutor.binaryMessenger)
        }
        // AI 答完 / 失败的系统通知（`comfyhub/notifications`）。
        // 与前台服务的"正在生成"通知是两件事：一个保活，一个提醒结果。
        replyNotifications = ReplyNotificationBridge(this).also {
            it.attach(flutterEngine.dartExecutor.binaryMessenger)
        }
        // 平台主题色（`lib/core/system_accent.dart`）：Android 12+ 从系统资源里读
        // Material You 的强调色；更老的版本没有壁纸取色，回 null（Dart 侧回默认紫）。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SYSTEM_THEME_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "accentColor" -> result.success(readSystemAccentColor())
                else -> result.notImplemented()
            }
        }
    }

    /** `android:color/system_accent1_500`（API 31+）。读不到 / 老系统一律 null。 */
    private fun readSystemAccentColor(): Int? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        return try {
            val id = resources.getIdentifier("system_accent1_500", "color", "android")
            if (id == 0) null else resources.getColor(id, theme)
        } catch (_: Throwable) {
            null
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        // 拍照的结果由 PhotoBridge 收（FlutterActivity 自己不处理这个 requestCode）
        if (PhotoBridge.handleActivityResult(requestCode, resultCode, data)) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        bridge?.detach()
        bridge = null
        discovery?.detach()
        discovery = null
        replyNotifications?.detach()
        replyNotifications = null
        super.onDestroy()
    }

    companion object {
        const val SYSTEM_THEME_CHANNEL = "comfyhub/system_theme"
        const val NOTIFICATION_PERMISSION_REQUEST = 7301

        /**
         * App 是否在前台（`RunForegroundService` 用它决定要不要发"生成结束"通知）。
         *
         * 不能靠 `ActivityManager` 现查（要额外权限 / 有延迟）；`onResume` / `onPause`
         * 已经能给出"用户此刻是否看着这个 App"这个足够准的事实。
         */
        @Volatile
        var appVisible: Boolean = false
            private set
    }
}
