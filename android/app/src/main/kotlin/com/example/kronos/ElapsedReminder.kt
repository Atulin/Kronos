package com.example.kronos

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/**
 * Time-elapsed reminders ("notify every N minutes") for running tasks.
 *
 * flutter_local_notifications anchors periodic repeats to the moment the
 * reminder was scheduled, so every re-arm (app restart, reminder edit, task
 * update) shifts the phase away from the task's start. These reminders are
 * chained here instead: one alarm at a time, each firing occurrence arming
 * the next, always aligned to `startedAt + n * interval`. The chain runs
 * until Dart cancels it, which happens when the task stops or is edited.
 */
object ElapsedReminder {
    private const val STORE = "elapsed_reminders"
    private const val TITLE = "title"
    private const val BODY = "body"
    private const val NOTIFICATION_CHANNEL = "channelId"
    private const val SOUND = "sound"
    private const val STARTED_AT = "startedAt"
    private const val INTERVAL = "interval"
    private const val NEXT = "next"

    /** Handles the `schedule`, `cancel`, and `cancelAll` methods from Dart. */
    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "schedule" -> {
                    schedule(
                        context,
                        id = call.argument<Int>("id")!!,
                        title = call.argument<String>("title")!!,
                        body = call.argument<String>("body")!!,
                        notificationChannel = call.argument<String>("channelId")!!,
                        sound = call.argument<String>("sound") ?: "",
                        startedAt = call.argument<Long>("startedAt")!!,
                        interval = call.argument<Long>("interval")!!,
                    )
                    result.success(null)
                }
                "cancel" -> {
                    cancel(context, call.argument<Int>("id")!!)
                    result.success(null)
                }
                "cancelAll" -> {
                    cancelAll(context)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error("elapsed_reminder_failed", error.message, null)
        }
    }

    private fun schedule(
        context: Context,
        id: Int,
        title: String,
        body: String,
        notificationChannel: String,
        sound: String,
        startedAt: Long,
        interval: Long,
    ) {
        val entry =
            JSONObject()
                .put(TITLE, title)
                .put(BODY, body)
                .put(NOTIFICATION_CHANNEL, notificationChannel)
                .put(SOUND, sound)
                .put(STARTED_AT, startedAt)
                .put(INTERVAL, interval)
                .put(
                    NEXT,
                    occurrenceAfter(startedAt, interval, System.currentTimeMillis()),
                )
        store(context).edit().putString(id.toString(), entry.toString()).apply()
        setAlarm(context, id, entry.getLong(NEXT))
    }

    fun cancel(context: Context, id: Int) {
        store(context).edit().remove(id.toString()).apply()
        context.getSystemService(AlarmManager::class.java).cancel(pendingIntent(context, id))
        context.getSystemService(NotificationManager::class.java).cancel(id)
    }

    private fun cancelAll(context: Context) {
        for (id in store(context).all.keys.toList()) {
            cancel(context, id.toInt())
        }
    }

    /** Shows the notification and chains the next occurrence. */
    fun onFired(context: Context, id: Int) {
        val entry = readEntry(context, id) ?: return
        showNotification(context, id, entry)
        val startedAt = entry.getLong(STARTED_AT)
        val interval = entry.getLong(INTERVAL)
        // Guard against early delivery and missed ticks alike: the next
        // occurrence is always strictly later than the one just shown.
        val next =
            maxOf(
                occurrenceAfter(startedAt, interval, System.currentTimeMillis()),
                entry.getLong(NEXT) + interval,
            )
        setNext(context, id, entry, next)
    }

    /** Re-arms every stored chain after a reboot or an app update. */
    fun rearmAll(context: Context) {
        val now = System.currentTimeMillis()
        for ((id, entry) in readEntries(context)) {
            val startedAt = entry.getLong(STARTED_AT)
            val interval = entry.getLong(INTERVAL)
            val next =
                if (entry.getLong(NEXT) > now) {
                    entry.getLong(NEXT)
                } else {
                    occurrenceAfter(startedAt, interval, now)
                }
            setNext(context, id.toInt(), entry, next)
        }
    }

    private fun setNext(context: Context, id: Int, entry: JSONObject, next: Long) {
        entry.put(NEXT, next)
        store(context).edit().putString(id.toString(), entry.toString()).apply()
        setAlarm(context, id, next)
    }

    private fun setAlarm(context: Context, id: Int, triggerAt: Long) {
        val alarmManager = context.getSystemService(AlarmManager::class.java)
        val pendingIntent = pendingIntent(context, id)
        val exact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarmManager.canScheduleExactAlarms()
        if (exact) {
            alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pendingIntent)
        } else {
            alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pendingIntent)
        }
    }

    private fun pendingIntent(context: Context, id: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            id,
            Intent(context, ElapsedReminderReceiver::class.java).putExtra(EXTRA_ID, id),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun showNotification(context: Context, id: Int, entry: JSONObject) {
        val channelId = entry.optString(NOTIFICATION_CHANNEL)
        ensureChannel(context, channelId, entry.optString(SOUND))
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val contentIntent =
            PendingIntent.getActivity(
                context,
                id,
                launch ?: Intent(),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val notification =
            NotificationCompat.Builder(context, channelId)
                .setSmallIcon(R.drawable.ic_kronos_notification)
                .setContentTitle(entry.optString(TITLE))
                .setContentText(entry.optString(BODY))
                .setTicker("Task timer")
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setContentIntent(contentIntent)
                .setAutoCancel(true)
                .build()
        context.getSystemService(NotificationManager::class.java).notify(id, notification)
    }

    /** Mirrors the channels flutter_local_notifications creates for reminders. */
    private fun ensureChannel(context: Context, channelId: String, sound: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java)
        if (manager.getNotificationChannel(channelId) != null) return
        val channel =
            NotificationChannel(channelId, "Task timers", NotificationManager.IMPORTANCE_HIGH)
                .apply {
                    description =
                        "Reminders fired while a timed task is running, with the chosen sound."
                    val uri =
                        if (sound.isEmpty()) {
                            RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                        } else {
                            Uri.parse("android.resource://${context.packageName}/raw/$sound")
                        }
                    setSound(
                        uri,
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                            .build(),
                    )
                    enableVibration(true)
                }
        manager.createNotificationChannel(channel)
    }

    /** First `startedAt + n * interval` (n >= 0) strictly after [after]. */
    private fun occurrenceAfter(startedAt: Long, interval: Long, after: Long): Long {
        if (after < startedAt) return startedAt
        return startedAt + ((after - startedAt) / interval + 1) * interval
    }

    private fun store(context: Context): SharedPreferences =
        context.getSharedPreferences(STORE, Context.MODE_PRIVATE)

    private fun readEntry(context: Context, id: Int): JSONObject? {
        val json = store(context).getString(id.toString(), null) ?: return null
        return JSONObject(json)
    }

    private fun readEntries(context: Context): Map<String, JSONObject> =
        store(context).all.mapValues { (_, json) -> JSONObject(json.toString()) }
}

/** Shows the notification for [EXTRA_ID] and arms the next occurrence. */
class ElapsedReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(EXTRA_ID, -1)
        if (id != -1) ElapsedReminder.onFired(context, id)
    }
}

/** Restores every chain after a reboot or an app update. */
class ElapsedReminderBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        ElapsedReminder.rearmAll(context)
    }
}

private const val EXTRA_ID = "id"
