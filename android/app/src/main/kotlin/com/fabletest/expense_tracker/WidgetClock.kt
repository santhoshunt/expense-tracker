package com.fabletest.expense_tracker

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime

/**
 * Keeps the home-screen widgets on today's date without waking the phone.
 * The widgets have no timer of their own (updatePeriodMillis 0 in every
 * *_info.xml): the app redraws them whenever their data changes, and this
 * redraws them for what changes with the date alone, such as "Today" on a
 * row, a heatmap's today mark, a month's figures starting again at zero, a
 * card's days to its due date and an "Overdue" line.
 *
 * Every widget draw books one alarm at the next local midnight ([arm]).
 * It is an RTC alarm, so it never wakes the phone: asleep at midnight, it
 * goes off when the phone next wakes. [WidgetClockReceiver] then redraws
 * every widget, which books the next midnight. A time or time-zone change,
 * a restart and an app update redraw at once and book again.
 */
object WidgetClock {
    /** The midnight alarm's action; only this app's own alarm sends it. */
    const val ACTION_MIDNIGHT = "com.fabletest.expense_tracker.action.WIDGET_MIDNIGHT"

    /** How late Android may deliver the alarm when the phone is awake.
     * From Android 12 a window under 10 minutes is stretched to 10; an
     * inexact window needs no exact-alarm permission. */
    private const val WINDOW_MILLIS = 15 * 60_000L

    /** Past midnight by this much, so the redraw always reads the new day. */
    private const val AFTER_MIDNIGHT_MILLIS = 2_000L

    /** The midnight booked in this process, so the draws in one day book
     * the alarm once. Zero until the first booking and after [forget]. */
    @Volatile
    private var armedFor = 0L

    /** The time to redraw after [now]: the next local midnight of [now]'s
     * zone, plus [AFTER_MIDNIGHT_MILLIS]. */
    fun nextRedrawMillis(now: ZonedDateTime): Long =
        redrawMillis(now.toLocalDate().plusDays(1), now.zone)

    /** The start of [day] in [zone] plus [AFTER_MIDNIGHT_MILLIS].
     * atStartOfDay takes a day whose midnight a clock change skips to its
     * first valid time. */
    private fun redrawMillis(day: LocalDate, zone: ZoneId): Long =
        day.atStartOfDay(zone).toInstant().toEpochMilli() + AFTER_MIDNIGHT_MILLIS

    /** Books the redraw at the next midnight, unless this process already
     * booked that one. Booking the same day again replaces its alarm; the
     * alarm for the day after has the other slot ([midnightIntent]), so a
     * draw just after midnight never cancels a midnight redraw that has
     * not gone off yet (an asleep phone holds it). */
    fun arm(context: Context) {
        val now = ZonedDateTime.now()
        val day = now.toLocalDate().plusDays(1)
        val at = redrawMillis(day, now.zone)
        if (at == armedFor) return
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return
        alarms.setWindow(
            AlarmManager.RTC, at, WINDOW_MILLIS, midnightIntent(context, day.toEpochDay())
        )
        armedFor = at
    }

    /** Makes the next [arm] book again: after the alarm went off, or the
     * clock or zone moved under it. Cancels nothing: an alarm left in the
     * other slot goes off once and costs one redraw of every widget. */
    fun forget() {
        armedFor = 0L
    }

    /** One of two alarms, by the epoch day it starts: even and odd days
     * never share a PendingIntent. The receiver treats both alike. */
    private fun midnightIntent(context: Context, epochDay: Long): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            Math.floorMod(epochDay, 2L).toInt(),
            Intent(context, WidgetClockReceiver::class.java).setAction(ACTION_MIDNIGHT),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

    /** Redraws every widget instance of this app, each once. Books the
     * next midnight whenever it found a widget, even when a draw failed
     * (a failed draw books nothing itself). */
    fun drawAll(context: Context) {
        var found = false
        try {
            val manager = AppWidgetManager.getInstance(context)
            for (cls in listOf(
                BudgetWidgetProvider::class.java,
                BudgetWidgetDetailedProvider::class.java,
            )) {
                for (id in manager.getAppWidgetIds(ComponentName(context, cls))) {
                    found = true
                    BudgetWidgetProvider.render(context, manager, id)
                }
            }
            for (cls in HomeWidgets.providers) {
                for (id in manager.getAppWidgetIds(ComponentName(context, cls))) {
                    found = true
                    HomeWidgets.render(context, manager, id)
                }
            }
        } finally {
            if (found) arm(context)
        }
    }

    /** Guards the full redraw waiting to start: [batchQueued], whether one
     * is queued and not started; [batchMustDraw], whether a request in it
     * must draw; [batchWaiting], the broadcasts it holds open. */
    private val batchLock = Any()
    private var batchQueued = false
    private var batchMustDraw = false
    private val batchWaiting = ArrayList<BroadcastReceiver.PendingResult>()

    /** Redraws every widget on the redraw thread, holding [pending] open
     * until it is done. Requests made while one is queued and not started
     * join it, so a burst of broadcasts draws once. With [always] false
     * (a clock set) the redraw is skipped when the next local midnight is
     * still the one booked: the date shown cannot have changed. */
    fun requestFullRedraw(
        context: Context,
        pending: BroadcastReceiver.PendingResult?,
        always: Boolean,
    ) {
        val app = context.applicationContext
        val start: Boolean
        synchronized(batchLock) {
            if (pending != null) batchWaiting += pending
            batchMustDraw = batchMustDraw || always
            start = !batchQueued
            batchQueued = true
        }
        if (!start) return
        WidgetKit.inBackground(null) {
            val must: Boolean
            val waiting: List<BroadcastReceiver.PendingResult>
            synchronized(batchLock) {
                must = batchMustDraw
                waiting = batchWaiting.toList()
                batchWaiting.clear()
                batchMustDraw = false
                batchQueued = false
            }
            try {
                val booked = armedFor
                val same = booked != 0L && nextRedrawMillis(ZonedDateTime.now()) == booked
                if (must || !same) {
                    forget()
                    drawAll(app)
                }
            } finally {
                for (p in waiting) p.finish()
            }
        }
    }
}

/**
 * Redraws every widget at midnight ([WidgetClock.ACTION_MIDNIGHT]), after
 * the time or time zone is changed, after a restart and after an app
 * update. The time, zone and restart broadcasts are among those Android 8+
 * still delivers to a receiver declared in the manifest; MY_PACKAGE_REPLACED
 * is sent to this app alone. Not exported: the system sends all of these,
 * and no other app can make it redraw. The draws book the next midnight,
 * so with no widget on the home screen nothing is booked again.
 */
class WidgetClockReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // TIME_SET also comes with every network time correction: it
        // redraws only when the next midnight moved. A zone change always
        // redraws (rare, and the check would depend on this process having
        // taken the new zone already).
        val always = when (intent.action) {
            WidgetClock.ACTION_MIDNIGHT,
            Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> true
            Intent.ACTION_TIME_CHANGED -> false
            else -> return
        }
        WidgetClock.requestFullRedraw(context, goAsync(), always)
    }
}
