package com.example.frontend

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** A scheduled alarm (or snooze) went off: start ringing. */
class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(AlarmScheduler.EXTRA_ALARM_ID, -1)
        val label = intent.getStringExtra(AlarmScheduler.EXTRA_LABEL) ?: "Alarm"
        val snooze = intent.getBooleanExtra(AlarmScheduler.EXTRA_SNOOZE, false)
        // Ring first: re-arming the next occurrence must never delay the alarm.
        AlarmRingService.start(context, id, label)
        val at = intent.getLongExtra(AlarmScheduler.EXTRA_AT, 0L)
        val late = if (at > 0) (System.currentTimeMillis() - at) / 1000 else null
        AlarmLog.i(context, "fired id=$id \"$label\"${if (snooze) " (snooze)" else ""}" +
            (if (late != null) ", ${late}s after ${AlarmLog.whenText(at)}" else ""))
        AlarmScheduler.onFired(context, id, snooze)
    }
}

/**
 * Android drops every scheduled alarm on reboot, and on an app update
 * (every beta install), so re-arm them. Also on clock or time-zone changes.
 */
class AlarmBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: ""
        AlarmLog.i(context, "re-arming after ${action.substringAfterLast('.')}")
        // A restart can swallow an alarm that came due mid-reboot: ring it
        // now (not for app updates or clock changes, which don't lose time).
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_LOCKED_BOOT_COMPLETED) {
            AlarmScheduler.catchUpMissed(context)
        }
        AlarmScheduler.rescheduleAll(context)
    }
}
