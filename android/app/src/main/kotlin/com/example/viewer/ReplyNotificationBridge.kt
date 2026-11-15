package com.example.viewer

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicInteger

/**
 * `comfyhub/notifications`：AI **完成答复 / 回复失败**时的系统通知。
 *
 * 与 `RunForegroundService` 的分工：
 *   * 前台服务那条通知说的是"**正在**生成、别把 App 杀掉"（长任务保活，必须常驻）；
 *   * 这里说的是"**这一轮结束了**" —— 成功给摘要，失败给原因。两者不合并：
 *     保活通知在 Run 结束时就该收掉，而"答完了"的提醒要留在通知栏里等用户点开。
 *
 * 权限：Android 13+ 需要 `POST_NOTIFICATIONS` 运行时权限。设置里打开开关时请求一次；
 * 没授权时 `showReply` 直接返回 false，**不假装发出去了**（Dart 侧只把它当 best-effort，
 * 不会因此让聊天失败）。
 */
class ReplyNotificationBridge(private val activity: Activity) :
    MethodChannel.MethodCallHandler {

    private var channel: MethodChannel? = null

    fun attach(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "requestPermission" -> result.success(requestPermission())
            "showReply" -> {
                val title = call.argument<String>("title").orEmpty()
                val body = call.argument<String>("body").orEmpty()
                val failed = call.argument<Boolean>("failed") ?: false
                result.success(show(title, body, failed))
            }
            else -> result.notImplemented()
        }
    }

    private fun requestPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return true
        }
        // 系统弹窗是异步的：这里只能如实回报"这一刻还没授权"。
        activity.requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            PERMISSION_REQUEST,
        )
        return false
    }

    private fun hasPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun show(title: String, body: String, failed: Boolean): Boolean {
        if (!hasPermission()) return false
        ensureChannel()
        val manager = activity.getSystemService(NotificationManager::class.java)
            ?: return false
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(activity, NOTIFICATION_CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(activity).setPriority(Notification.PRIORITY_DEFAULT)
        }
        val notification = builder
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle(title.ifBlank { "AI 工作台" })
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setContentIntent(openAppIntent())
            .build()
        manager.notify(nextId.getAndIncrement(), notification)
        return true
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = activity.getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(NOTIFICATION_CHANNEL) != null) return
        manager.createNotificationChannel(
            NotificationChannel(
                NOTIFICATION_CHANNEL,
                "AI 回复",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "AI 答完或没答成功时提醒你"
                setShowBadge(true)
            },
        )
    }

    private fun openAppIntent(): PendingIntent {
        val intent = Intent(activity, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        return PendingIntent.getActivity(
            activity,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        const val CHANNEL = "comfyhub/notifications"
        private const val NOTIFICATION_CHANNEL = "comfyhub_replies"
        private const val PERMISSION_REQUEST = 7303

        /** 每条通知一个 id：同一对话连答几轮也都会留在通知栏里，而不是互相覆盖。 */
        private val nextId = AtomicInteger(4200)
    }
}
