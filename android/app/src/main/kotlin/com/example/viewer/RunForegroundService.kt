package com.example.viewer

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * 一次本机 Run 的**前台服务**（M7）。
 *
 * 手机上的 AI Run 由本机 Kotlin harness 在协程里跑，一次工具循环可能几分钟到十几分钟。
 * 没有前台服务时，切到别的 App / 锁屏后进程会被系统冻结或杀掉 —— 用户回来只看到
 * "上一轮被中断"，而界面上连一句"正在跑"都没有（[docs/implementation-master-plan.md] §7 风险表）。
 *
 * 三条边界：
 *  1. **只保活，不执行**：Run 本身仍在 `HarnessRunner` 的协程里；这里只拿前台优先级与
 *     partial wakelock，绝不把业务逻辑搬进 Service；
 *  2. **引用计数**：同时只该有一次 Run，但接口允许并发（`activeRuns`），
 *     最后一个结束才停服务，避免两次 Run 互相把对方的通知收掉；
 *  3. **失败也要收**：`HarnessRunner` 的 `finally` 会回调 stop；通知不会永远挂着。
 *
 * Android 14+ 的 `dataSync` 类型有 6 小时配额，单次 Run 远小于它；`onTimeout` 里
 * 主动停掉并如实留一条通知，不假装还在跑。
 */
class RunForegroundService : Service() {

    private val activeRuns = mutableSetOf<String>()
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val runId = intent.getStringExtra(EXTRA_RUN_ID).orEmpty()
                if (runId.isNotBlank()) activeRuns.add(runId)
                startAsForeground()
                acquireWakeLock()
            }
            ACTION_STOP -> {
                val runId = intent.getStringExtra(EXTRA_RUN_ID).orEmpty()
                activeRuns.remove(runId)
                if (activeRuns.isEmpty()) {
                    stopSelfAndNotify()
                }
            }
            else -> Unit
        }
        return START_NOT_STICKY
    }

    /** Android 15+：`dataSync` 到 6 小时会被系统叫停。**如实收尾**，不假装还在跑。 */
    override fun onTimeout(startId: Int) {
        activeRuns.clear()
        postFinishedNotification("生成已超时结束", "前台服务到了系统时限，这一轮已停止。点开查看详情。")
        stopSelfAndNotify(alreadyPosted = true)
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun startAsForeground() {
        val notification = buildOngoingNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopSelfAndNotify(alreadyPosted: Boolean = false) {
        if (!alreadyPosted && !MainActivity.appVisible) {
            postFinishedNotification(
                "生成已结束",
                "ComfyHub 的这一轮已经结束，点开查看结果。",
            )
        }
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val manager = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        wakeLock = manager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "ComfyHub:run",
        ).apply {
            setReferenceCounted(false)
            // 2 小时足够单次 Run；到期后系统可以睡，服务仍在（前台优先级）。
            acquire(2 * 60 * 60 * 1000L)
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { lock ->
            if (lock.isHeld) runCatching { lock.release() }
        }
        wakeLock = null
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "AI 生成",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "生成进行中与结束后的提醒"
                setShowBadge(false)
            },
        )
    }

    private fun buildOngoingNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        }
        return builder
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle("ComfyHub 正在生成")
            .setContentText("切到别的 App 或锁屏也不会中断；结束后会通知你。")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openAppIntent())
            .build()
    }

    private fun postFinishedNotification(title: String, text: String) {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_DEFAULT)
        }
        val notification = builder
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .setContentIntent(openAppIntent())
            .build()
        manager.notify(FINISHED_NOTIFICATION_ID, notification)
    }

    private fun openAppIntent(): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        private const val CHANNEL_ID = "comfyhub_runs"
        private const val NOTIFICATION_ID = 4101
        private const val FINISHED_NOTIFICATION_ID = 4102
        private const val ACTION_START = "com.example.viewer.RUN_START"
        private const val ACTION_STOP = "com.example.viewer.RUN_STOP"
        private const val EXTRA_RUN_ID = "runId"

        /** 起一次 Run 的保活（重复调用按 runId 叠加，最后一个结束才停）。 */
        fun start(context: Context, runId: String) {
            if (runId.isBlank()) return
            val intent = Intent(context, RunForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_RUN_ID, runId)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        /** 收掉一次 Run（幂等；服务没在跑时也安全）。 */
        fun stop(context: Context, runId: String) {
            val intent = Intent(context, RunForegroundService::class.java).apply {
                action = ACTION_STOP
                putExtra(EXTRA_RUN_ID, runId)
            }
            // ⚠ 这里**不能**用 startForegroundService：服务若已经不在，系统会要求
            // 5 秒内 startForeground，而我们只是来收尾的 —— 用普通 startService 即可
            // （服务在跑时能收到；不在跑时启动后立即 stopSelf）。后台启动被系统拒也不影响
            // 下一次冷启动的收尾。
            context.startService(intent)
        }
    }
}
