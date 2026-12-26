package com.fabletest.expense_tracker

import android.app.NotificationManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.abs

/**
 * The Month pace, Upcoming, Today and Add, Spending split, Budgets
 * list, Recent, Quick actions, Big bills and This week widgets (the last
 * two in a 4x2 and a compact 4x1 size), Accounts, Payments to check,
 * Expected balance (4x2 and a compact 2x1), Card cycle, Search bar, Trip
 * budget, Cash in hand, Subscriptions, Who owes you, Cashbacks (the one
 * widget with a list that scrolls; [CashbacksWidgetService] draws its rows)
 * and Spending heatmap.
 * Pure display, like [BudgetWidgetProvider]: the Dart side writes the
 * snapshots (`flutter.home_widget_data_v1`, home_widgets_service.dart, and
 * the budget one for Budgets list) and this draws them. The snapshot
 * carries dates rather than "today" labels, so a redraw after midnight
 * ([WidgetClock], without waking the phone) shows the new day without
 * the app running. The one write is Payments to check's Keep, which queues
 * the tap under [KEPT_KEY] for the app to apply ([CheckKeepReceiver]).
 */
object HomeWidgets {
    /** The shared snapshot; the Accounts widget's setup screen lists its
     * accounts too. */
    const val DATA_KEY = "flutter.home_widget_data_v1"

    /** The card padding every 4x2 layout uses, in dp: 16 at the sides and
     * 10 above and below. The fit sums below count on these. */
    private const val PAD_H = 16
    private const val PAD_V = 10

    /** The gap above each list row (Upcoming, Budgets list, Recent). */
    private const val ROW_GAP = 4f

    /** What a widget's PendingIntent is for; see [requestCode]. */
    const val PURPOSE_OPEN = 1
    const val PURPOSE_ADD = 2
    const val PURPOSE_BUDGET = 3
    const val PURPOSE_INCOME = 4
    const val PURPOSE_IMPORT = 5

    /** The This week widget's review count. */
    const val PURPOSE_REVIEW = 6

    /** The Payments to check widget's "+N more" line. */
    const val PURPOSE_CHECKS_MORE = 7

    /** A Payments to check row tap, plus the row's slot (0 to 2). */
    const val PURPOSE_CHECK_ROW = 8

    /** A Payments to check row's Keep, plus the row's slot (0 to 2). */
    const val PURPOSE_CHECK_KEEP = 11

    /** The Card cycle widget with no card: the tap opens its card picker.
     * After the Keep slots (11 to 13). */
    const val PURPOSE_PICK_CARD = 14

    /** The Cashbacks widget's rows: the template each row's tap fills in.
     * The last purpose [requestCode] has room for. */
    private const val PURPOSE_ROWS = 15

    /** Keep taps from the Payments to check widget not yet applied: a JSON
     * array of the rows' Keep payloads, written as a plain string so the
     * shared_preferences plugin hands it to Dart as it is
     * (ImportChecks.applyKept drains it). */
    const val KEPT_KEY = "flutter.import_checks_widget_kept_v1"

    /** [CheckKeepReceiver]'s extras: the Keep payload and the row's note id. */
    const val EXTRA_KEEP = "keep"
    const val EXTRA_NOTE = "note_id"

    /** One request code per widget and purpose. Every tap is an ACTION_RUN
     * intent on the same activity, and intents differing only in extras are
     * the same PendingIntent: a shared code would let one widget's tap
     * overwrite another's. Widget ids are unique and purposes stay below 16,
     * so id and purpose never collide. */
    fun requestCode(id: Int, purpose: Int): Int = id * 16 + purpose

    /** The Keep payloads queued under [KEPT_KEY]; empty when none are. */
    fun keptPayloads(context: Context): List<String> {
        val arr = WidgetKit.readArray(context, KEPT_KEY) ?: return emptyList()
        return (0 until arr.length()).map { arr.optString(it) }.filter { it.isNotEmpty() }
    }

    /** Adds [payload] to the [KEPT_KEY] queue, once. */
    fun queueKeep(context: Context, payload: String) {
        val queued = keptPayloads(context)
        if (payload in queued) return
        context.getSharedPreferences(WidgetKit.FLUTTER_PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(KEPT_KEY, JSONArray(queued + payload).toString())
            .apply()
    }

    /** Every provider drawn here; WidgetClock.drawAll walks them too. */
    val providers = listOf(
        MonthPaceWidgetProvider::class.java,
        UpcomingWidgetProvider::class.java,
        TodayAddWidgetProvider::class.java,
        SpendingSplitWidgetProvider::class.java,
        BudgetsListWidgetProvider::class.java,
        RecentWidgetProvider::class.java,
        QuickActionsWidgetProvider::class.java,
        BigBillsWidgetProvider::class.java,
        BigBillsCompactWidgetProvider::class.java,
        ThisWeekWidgetProvider::class.java,
        ThisWeekCompactWidgetProvider::class.java,
        AccountsWidgetProvider::class.java,
        PaymentsToCheckWidgetProvider::class.java,
        ExpectedBalanceWidgetProvider::class.java,
        ExpectedBalanceCompactWidgetProvider::class.java,
        CardCycleWidgetProvider::class.java,
        SearchBarWidgetProvider::class.java,
        TripBudgetWidgetProvider::class.java,
        CashInHandWidgetProvider::class.java,
        SubscriptionsWidgetProvider::class.java,
        WhoOwesYouWidgetProvider::class.java,
        CashbacksWidgetProvider::class.java,
        HeatmapWidgetProvider::class.java,
    )

    private fun today(): Long = LocalDate.now().toEpochDay()

    fun refreshAll(context: Context) {
        for (cls in providers) refresh(context, cls)
    }

    /** Redraws every instance of one widget. */
    fun refresh(context: Context, cls: Class<out AppWidgetProvider>) {
        val manager = AppWidgetManager.getInstance(context)
        for (id in manager.getAppWidgetIds(ComponentName(context, cls))) {
            render(context, manager, id)
        }
    }

    fun render(context: Context, manager: AppWidgetManager, id: Int) {
        // The system calls this from the widget broadcast, where an escaping
        // exception kills the whole app process: a widget that cannot draw
        // keeps its last picture instead.
        try {
            val provider = manager.getAppWidgetInfo(id)?.provider?.className ?: return
            draw(context, manager, id, provider)
        } catch (_: Exception) {
            // Drawn again on the next data change or midnight redraw.
        }
    }

    /** Reads the snapshot and sends widget [id] drawn as [provider], under
     * [WidgetKit.drawLock] so read and send stay together. */
    private fun draw(context: Context, manager: AppWidgetManager, id: Int, provider: String) {
        synchronized(WidgetKit.drawLock) {
            val data = WidgetKit.readObject(context, DATA_KEY)
            val theme = WidgetTheme.read(context)
            // Each builder gets the width and height it is drawn at, in dp,
            // and keeps to it: rows drop out and lines hide rather than clip.
            // The New look has builders of its own; the ones here are Classic.
            val build: (Int, Int, WidgetKit.Bitmaps) -> RemoteViews =
                LookWidgets.builder(context, provider, id) ?: when (provider) {
                MonthPaceWidgetProvider::class.java.name ->
                    ({ w, h, b -> pace(context, w, h, b, id, data, theme) })
                UpcomingWidgetProvider::class.java.name ->
                    ({ _, h, _ -> upcoming(context, h, id, data, theme) })
                TodayAddWidgetProvider::class.java.name ->
                    ({ w, h, _ -> todayAdd(context, w, h, id, data, theme) })
                SpendingSplitWidgetProvider::class.java.name ->
                    ({ w, h, b -> split(context, w, h, b, id, data, theme) })
                BudgetsListWidgetProvider::class.java.name ->
                    ({ _, h, b -> budgets(context, h, b, id, theme) })
                RecentWidgetProvider::class.java.name ->
                    ({ w, h, _ -> recent(context, w, h, id, data, theme) })
                QuickActionsWidgetProvider::class.java.name ->
                    ({ w, _, _ -> actions(context, w, id, theme) })
                BigBillsWidgetProvider::class.java.name ->
                    ({ w, h, b -> bigBills(context, w, h, b, id, data, theme) })
                BigBillsCompactWidgetProvider::class.java.name ->
                    ({ _, h, _ -> bigBillsCompact(context, h, id, data, theme) })
                ThisWeekWidgetProvider::class.java.name ->
                    ({ w, h, b -> thisWeek(context, w, h, b, id, data, theme) })
                ThisWeekCompactWidgetProvider::class.java.name ->
                    ({ w, h, b -> thisWeekCompact(context, w, h, b, id, data, theme) })
                AccountsWidgetProvider::class.java.name ->
                    ({ w, h, _ -> accounts(context, w, h, id, data, theme) })
                PaymentsToCheckWidgetProvider::class.java.name ->
                    ({ w, h, _ -> checks(context, w, h, id, data, theme) })
                ExpectedBalanceWidgetProvider::class.java.name ->
                    ({ w, h, b -> ahead(context, w, h, b, id, data, theme) })
                ExpectedBalanceCompactWidgetProvider::class.java.name ->
                    ({ w, h, _ -> aheadCompact(context, w, h, id, data, theme) })
                CardCycleWidgetProvider::class.java.name ->
                    ({ w, h, b -> card(context, w, h, b, id, data, theme) })
                SearchBarWidgetProvider::class.java.name ->
                    ({ _, _, _ -> search(context, id, theme) })
                TripBudgetWidgetProvider::class.java.name ->
                    ({ w, h, b -> trip(context, w, h, b, id, data, theme) })
                CashInHandWidgetProvider::class.java.name ->
                    ({ w, h, _ -> cash(context, w, h, id, data, theme) })
                SubscriptionsWidgetProvider::class.java.name ->
                    ({ w, h, _ -> subscriptions(context, w, h, id, data, theme) })
                WhoOwesYouWidgetProvider::class.java.name ->
                    ({ w, h, _ -> owed(context, w, h, id, data, theme) })
                CashbacksWidgetProvider::class.java.name ->
                    ({ _, _, _ -> cashbacks(context, id, data, theme) })
                HeatmapWidgetProvider::class.java.name ->
                    ({ w, h, b -> heatmap(context, w, h, b, id, data, theme) })
                else -> return
            }
            // The fallbacks are the smallest a launcher gives: 4 columns of
            // about 62dp (2 for the compact Expected balance, Cash in hand
            // and Who owes you), and one row of 48dp or two of 110dp.
            val oneRow = provider == TodayAddWidgetProvider::class.java.name ||
                provider == QuickActionsWidgetProvider::class.java.name ||
                provider == BigBillsCompactWidgetProvider::class.java.name ||
                provider == ThisWeekCompactWidgetProvider::class.java.name ||
                provider == ExpectedBalanceCompactWidgetProvider::class.java.name ||
                provider == SearchBarWidgetProvider::class.java.name ||
                provider == CashInHandWidgetProvider::class.java.name
            val fallbackW = if (
                provider == ExpectedBalanceCompactWidgetProvider::class.java.name ||
                provider == CashInHandWidgetProvider::class.java.name ||
                provider == WhoOwesYouWidgetProvider::class.java.name
            ) 110 else 250
            // The Spending heatmap is placed 4x4: four rows of about 62dp.
            val fallbackH = when {
                oneRow -> 48
                provider == HeatmapWidgetProvider::class.java.name -> 250
                else -> 110
            }
            WidgetKit.update(context, manager, id, fallbackW, fallbackH, build)
            // The Cashbacks rows come from CashbacksWidgetService, which
            // reads the snapshot again only when told it changed. The call
            // is deprecated from Android 15 for a way to send the rows that
            // needs Android 12; this app runs from Android 7.
            if (provider == CashbacksWidgetProvider::class.java.name) {
                @Suppress("DEPRECATION")
                manager.notifyAppWidgetViewDataChanged(id, R.id.hw_list)
            }
        }
    }

    /** Opens the app on [action]: the part of it this widget shows. */
    internal fun openApp(
        context: Context,
        id: Int,
        action: String,
        purpose: Int = PURPOSE_OPEN,
    ): PendingIntent =
        PendingIntent.getActivity(
            context,
            requestCode(id, purpose),
            QuickActions.intent(context, action)
                ?: BudgetWidgetProvider.launchIntent(context),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

    private fun base(
        context: Context,
        layout: Int,
        theme: WidgetTheme,
        id: Int,
        action: String,
    ): RemoteViews =
        RemoteViews(context.packageName, layout).apply {
            WidgetKit.applyCard(this, theme)
            setOnClickPendingIntent(R.id.hw_root, openApp(context, id, action))
        }

    /** "Today", "Yesterday" or the date, for an epoch [day]. */
    internal fun dayName(day: Long, dateLabel: String): String = when (today() - day) {
        0L -> "Today"
        1L -> "Yesterday"
        else -> dateLabel
    }

    // --- Month pace ---------------------------------------------------------

    private fun pace(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(context, R.layout.home_widget_pace, theme, id, QuickActions.OPEN_PACE)
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_sub, theme.text)
        views.setTextColor(R.id.hw_marker_label, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val pace = data?.optJSONObject("pace")
        if (pace == null) {
            views.setViewVisibility(R.id.hw_body, View.GONE)
            views.setViewVisibility(R.id.hw_empty, View.VISIBLE)
            return views
        }
        views.setViewVisibility(R.id.hw_body, View.VISIBLE)
        views.setViewVisibility(R.id.hw_empty, View.GONE)

        val now = LocalDate.now()
        // A plain number, not a formatted string: a device language with
        // its own digits would never match the snapshot's. Forward only, as
        // the other widgets: a snapshot from a later month (a clock moved
        // back) draws as written; one with no key counts as past.
        val pastMonth = data.optInt("monthKey", -1) < BudgetWidgetProvider.monthKeyNow()
        // A new month the app has not seen yet: nothing is spent in it.
        val spent = if (!pastMonth) pace.optDouble("spent", 0.0) else 0.0
        val cap = pace.optDouble("cap", 0.0)
        val usualArr = pace.optJSONArray("usualByDay")
        val usual = usualArr?.let { a -> DoubleArray(a.length()) { a.optDouble(it, 0.0) } }
        // On a month's last day the app compares whole months (entry 30 is
        // each month's total), not the same day number.
        val usualIndex =
            if (now.dayOfMonth == now.lengthOfMonth()) 30 else now.dayOfMonth - 1
        val usualToday = usual?.getOrNull(usualIndex)
        val usualFull = usual?.lastOrNull()

        val monthName = if (!pastMonth) data.optString("monthLabel")
        else now.month.getDisplayName(java.time.format.TextStyle.FULL, Locale.ENGLISH)
        views.setTextViewText(R.id.hw_title, "$monthName so far · day ${now.dayOfMonth}")
        // The amount (2dp under the title), the 14dp bar 6dp under it and
        // the gap line 4dp under that always show; the title only when the
        // height has room for it as well, so large text never clips.
        val core = 2 + WidgetKit.lineDp(context, 22f) + 6 + 14 + 4 +
            maxOf(WidgetKit.lineDp(context, 13f), WidgetKit.lineDp(context, 11f))
        val withTitle = core + WidgetKit.lineDp(context, 12f)
        views.setViewVisibility(
            R.id.hw_title,
            if (withTitle <= heightDp - 2 * PAD_V) View.VISIBLE else View.GONE
        )
        // A running total, not one payment: no minus sign, and red only
        // once a set monthly cap is passed.
        val over = cap > 0 && spent > cap
        views.setTextViewText(
            R.id.hw_amount,
            if (spent >= 0.5) pace.optString("spentLabel") else "₹0"
        )
        views.setTextColor(R.id.hw_amount, if (over) theme.over else theme.text)
        val sub = when {
            cap > 0 -> "${(spent / cap * 100).toInt()}% of ${pace.optString("capLabel")} cap"
            usualToday == null -> "Spent this month"
            abs(spent - usualToday) < 1 -> "About the same as usual by today"
            spent < usualToday -> "${WidgetKit.rupees(usualToday - spent)} under usual by today"
            else -> "${WidgetKit.rupees(spent - usualToday)} over usual by today"
        }
        views.setTextViewText(R.id.hw_sub, sub)
        views.setTextColor(R.id.hw_sub, if (over) theme.over else theme.text)

        // The bar's scale: the cap when there is one, else a usual month.
        val scale = if (cap > 0) cap else usualFull ?: 0.0
        views.setViewVisibility(
            R.id.hw_marker_label,
            if (usualToday != null && scale > 0) View.VISIBLE else View.GONE
        )
        val fill = if (scale > 0) (spent / scale).coerceIn(0.0, 1.0) else 0.0
        val marker = if (usualToday != null && scale > 0) {
            (usualToday / scale).coerceIn(0.0, 1.0)
        } else null
        val barColor = if (over) theme.over else theme.accent
        // One bar per width: both orientations share it where the widths
        // match. Without bitmaps (the fallback update) the bar stays empty.
        bitmaps.get("bar:$widthDp") {
            paceBar(context, widthDp, fill, marker, barColor, theme)
        }?.let { views.setImageViewBitmap(R.id.hw_bar, it) }
        return views
    }

    /** Track, fill and the usual-by-today tick, drawn at the width the bar
     * has (the widget's width less the card's side padding), so fitXY
     * keeps its proportions and never squashes the rounded ends or the
     * tick. At most 2 pixels per dp and 1200 pixels wide: flat shapes
     * stay sharp scaled up, and the two orientations' bars stay under
     * about 270 KB together. */
    private fun paceBar(
        context: Context,
        widgetW: Int,
        fill: Double,
        marker: Double?,
        barColor: Int,
        theme: WidgetTheme,
    ): Bitmap {
        val density = minOf(context.resources.displayMetrics.density, 2f)
        val w = ((widgetW - 2 * PAD_H) * density).toInt().coerceIn(64, 1200)
        val h = (14 * density).toInt().coerceAtLeast(8)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        val barH = 8 * density
        val top = (h - barH) / 2
        val r = 4 * density
        paint.color = theme.track
        canvas.drawRoundRect(RectF(0f, top, w.toFloat(), top + barH), r, r, paint)
        if (fill > 0) {
            paint.color = barColor
            canvas.drawRoundRect(
                RectF(0f, top, (w * fill).toFloat().coerceAtLeast(barH), top + barH),
                r, r, paint
            )
        }
        if (marker != null) {
            val tick = 2 * density
            val x = (w * marker).toFloat().coerceIn(0f, w - tick)
            paint.color = theme.textSecondary
            canvas.drawRect(x, 0f, x + tick, h.toFloat(), paint)
        }
        return bmp
    }

    // --- Upcoming -----------------------------------------------------------

    private class UpcomingRow(
        val row: Int,
        val icon: Int,
        val name: Int,
        val meta: Int,
        val amount: Int,
    )

    private val upcomingRows = listOf(
        UpcomingRow(R.id.hw_row1, R.id.hw_icon1, R.id.hw_name1, R.id.hw_meta1, R.id.hw_amt1),
        UpcomingRow(R.id.hw_row2, R.id.hw_icon2, R.id.hw_name2, R.id.hw_meta2, R.id.hw_amt2),
        UpcomingRow(R.id.hw_row3, R.id.hw_icon3, R.id.hw_name3, R.id.hw_meta3, R.id.hw_amt3),
    )

    private fun upcoming(
        context: Context,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        // Every row opens the Upcoming card, so the whole widget shares one
        // intent.
        val views = base(
            context, R.layout.home_widget_upcoming, theme, id, QuickActions.OPEN_UPCOMING
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        // As many rows as the height holds under the title: a row is its
        // gap and its tallest part (the 16dp icon or the 14sp name).
        val room = heightDp - 2 * PAD_V - WidgetKit.lineDp(context, 12f)
        val rowDp = ROW_GAP + maxOf(16f, WidgetKit.lineDp(context, 14f))
        val fit = WidgetKit.rowsThatFit(room, rowDp, 1, upcomingRows.size)
        val today = today()
        val items = data?.optJSONArray("upcoming")
        val rows = mutableListOf<JSONObject>()
        if (items != null) {
            for (i in 0 until items.length()) {
                val o = items.optJSONObject(i) ?: continue
                // Same grace as the app: a week overdue, then it drops off.
                if (o.optLong("dueDay", today) - today < -7) continue
                rows += o
                if (rows.size == fit) break
            }
        }
        upcomingRows.forEachIndexed { i, ids ->
            val o = rows.getOrNull(i)
            views.setViewVisibility(ids.row, if (o == null) View.GONE else View.VISIBLE)
            if (o == null) return@forEachIndexed
            // Overdue and urgent from the dates on the day it draws, so a
            // redraw after midnight is right without the app.
            val days = o.optLong("dueDay", today) - today
            // A threshold, not a flag: urgency moves with the day it draws.
            val urgent = days <= o.optInt("urgentDays", -1)
            val line = WidgetKit.Line()
            if (urgent) line.add("● ", theme.over)
            when {
                days < 0 -> line.add("Overdue", theme.over, bold = true)
                days == 0L -> line.add("Today", theme.textSecondary)
                days == 1L -> line.add("Tomorrow", theme.textSecondary)
                else -> line.add("In $days days", theme.textSecondary)
            }
            // The amount at the right edge, coloured as the app does: money
            // out red, income due green, card bills plain ("neutral").
            val amount = if (o.isNull("amountLabel")) "" else o.optString("amountLabel")
            views.setTextViewText(ids.amount, amount)
            views.setViewVisibility(ids.amount, if (amount.isEmpty()) View.GONE else View.VISIBLE)
            views.setTextColor(ids.amount, theme.moneyColor(o.optString("kind", "out")))
            // The category colour; a card bill's card by urgency. A snapshot
            // from before the colours draws grey.
            val glyph = when {
                o.optString("icon") == "card" -> if (urgent) theme.over else theme.warn
                o.has("color") && !o.isNull("color") -> o.optLong("color").toInt()
                else -> theme.textSecondary
            }
            views.setTextViewText(ids.name, o.optString("label"))
            views.setTextColor(ids.name, theme.text)
            views.setTextViewText(ids.meta, line.build())
            views.setImageViewResource(ids.icon, WidgetKit.icon(o.optString("icon")))
            views.setInt(ids.icon, "setColorFilter", glyph)
        }
        views.setViewVisibility(R.id.hw_empty, if (rows.isEmpty()) View.VISIBLE else View.GONE)
        views.setTextViewText(
            R.id.hw_empty,
            if (data == null) context.getString(R.string.home_widget_empty)
            else "Nothing due soon."
        )
        return views
    }

    // --- Today and Add ------------------------------------------------------

    private fun todayAdd(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(context, R.layout.home_widget_today, theme, id, QuickActions.OPEN_TODAY)
        views.setOnClickPendingIntent(R.id.hw_open, openApp(context, id, QuickActions.OPEN_TODAY))

        val t = data?.optJSONObject("today")
        // Written on an earlier day: nothing is recorded for today.
        val fresh = t != null && t.optLong("day", -1) == today()
        val count = if (fresh) t?.optInt("count", 0) ?: 0 else 0
        val pending = toReview(data)
        val pendingAmount = reviewAmount(data)

        // Line one: "Today · 2 payments · 3 to review · ₹45,000". Where that
        // is wider than the text has (the width less the 16dp and 8dp
        // padding, the 8dp gap and the Add button), the payment count goes
        // first, then the amount, so the review count never ends in an
        // ellipsis.
        val payments = if (count == 0) "no payments yet"
        else "$count payment${if (count == 1) "" else "s"}"
        val titles = when {
            pending > 0 && pendingAmount.isNotEmpty() -> listOf(
                "Today · $payments · $pending to review · $pendingAmount",
                "Today · $pending to review · $pendingAmount",
                "Today · $pending to review",
            )
            pending > 0 -> listOf(
                "Today · $payments · $pending to review",
                "Today · $pending to review",
            )
            else -> listOf("Today · $payments")
        }
        val addDp = 32 + WidgetKit.textWidthDp(
            context, context.getString(R.string.home_widget_add), 14f, bold = true
        )
        val textDp = widthDp - 16 - 8 - 8 - addDp
        val title = titles.firstOrNull { WidgetKit.textWidthDp(context, it, 12f) <= textDp }
            ?: titles.last()
        views.setTextViewText(R.id.hw_title, title)
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        // Both lines inside the 4dp padding, or the day's spend alone: a
        // one-row cell with large text has room for one line.
        val twoLines = WidgetKit.lineDp(context, 12f) + WidgetKit.lineDp(context, 14f)
        val showTitle = twoLines <= heightDp - 8
        views.setViewVisibility(R.id.hw_title, if (showTitle) View.VISIBLE else View.GONE)

        // Line two: the day's spend. An older snapshot's "safe" block is
        // not read.
        val line = WidgetKit.Line()
        if (t == null) {
            line.add("Open the app once to start", theme.textSecondary)
        } else {
            val spent = if (fresh) t.optDouble("spent", 0.0) else 0.0
            // Today's running total, not one payment: plain, in the text colour.
            line.add(if (spent >= 0.5) t.optString("spentLabel") else "₹0", theme.text, bold = true)
            // With the first line hidden, the review count moves here.
            if (!showTitle && pending > 0) {
                line.add(" · ", theme.textSecondary)
                line.add(
                    reviewLabel(pending, pendingAmount),
                    theme.accentText,
                    bold = true
                )
            }
        }
        views.setTextViewText(R.id.hw_amount, line.build())

        // The app's onAccent rule: white on the accent unless it is light.
        views.setInt(R.id.hw_add_bg, "setColorFilter", theme.accent)
        views.setTextColor(R.id.hw_add_label, theme.onAccent)
        views.setOnClickPendingIntent(
            R.id.hw_add,
            openApp(context, id, QuickActions.ADD_EXPENSE, PURPOSE_ADD)
        )
        return views
    }

    // --- Spending split -----------------------------------------------------

    private val splitRows = listOf(
        Triple(R.id.hw_split_row1, R.id.hw_split_name1, R.id.hw_split_amt1),
        Triple(R.id.hw_split_row2, R.id.hw_split_name2, R.id.hw_split_amt2),
        Triple(R.id.hw_split_row3, R.id.hw_split_name3, R.id.hw_split_amt3),
        Triple(R.id.hw_split_row4, R.id.hw_split_name4, R.id.hw_split_amt4),
    )
    private val splitDots = listOf(
        R.id.hw_split_dot1, R.id.hw_split_dot2, R.id.hw_split_dot3,
        R.id.hw_split_dot4,
    )

    /** This month's spend as a donut, beside the largest categories. */
    private fun split(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_split, theme, id, QuickActions.OPEN_BREAKDOWN
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val now = LocalDate.now()
        // Last month's snapshot is not this month's split. Forward only, as
        // the other widgets: a snapshot from a later month (a clock moved
        // back) draws as written; one with no key counts as past.
        val pastMonth =
            (data?.optInt("monthKey", -1) ?: -1) < BudgetWidgetProvider.monthKeyNow()
        val split = if (!pastMonth) data?.optJSONObject("split") else null
        val rows = split?.optJSONArray("rows")
        val total = split?.optDouble("total", 0.0) ?: 0.0
        val monthName = if (!pastMonth) data?.optString("monthLabel")
        else now.month.getDisplayName(java.time.format.TextStyle.FULL, Locale.ENGLISH)
        views.setTextViewText(R.id.hw_title, "$monthName spending")
        if (rows == null || rows.length() == 0 || total <= 0) {
            views.setViewVisibility(R.id.hw_body, View.GONE)
            views.setViewVisibility(R.id.hw_empty, View.VISIBLE)
            views.setTextViewText(
                R.id.hw_empty,
                if (data == null) context.getString(R.string.home_widget_empty)
                else "Nothing spent yet this month."
            )
            return views
        }
        views.setViewVisibility(R.id.hw_body, View.VISIBLE)
        views.setViewVisibility(R.id.hw_empty, View.GONE)
        // The body is the height under the title (the card's padding, the
        // title and its 4dp gap). The legend shows as many rows as that
        // holds (1dp gap, then the 12sp line or the 8dp dot); a row that
        // does not fit is left out rather than cut, and its slice stays in
        // the donut.
        val bodyDp = splitBodyDp(context, heightDp)
        val rowDp = 1 + maxOf(8f, WidgetKit.lineDp(context, 12f))
        val fit = WidgetKit.rowsThatFit(bodyDp, rowDp, 1, splitRows.size)
        val slices = mutableListOf<Pair<Double, Int>>()
        splitRows.forEachIndexed { i, (row, name, amount) ->
            val o = rows.optJSONObject(i)
            val color = o?.optLong("color", 0xFF888780)?.toInt() ?: 0
            if (o != null) slices += o.optDouble("amount", 0.0) to color
            if (o == null || i >= fit) {
                views.setViewVisibility(row, View.GONE)
                return@forEachIndexed
            }
            views.setViewVisibility(row, View.VISIBLE)
            views.setTextViewText(name, o.optString("label"))
            views.setTextViewText(amount, o.optString("amountLabel"))
            views.setTextColor(name, theme.text)
            views.setTextColor(amount, theme.textSecondary)
            // The colour is on the dot only; the text stays on the surface.
            views.setInt(splitDots[i], "setColorFilter", color)
        }
        // One donut for both orientations, drawn for the larger of the two
        // and at most 300 pixels across (360 KB); fitCenter shows it
        // at each orientation's size, square, with no distortion. Without
        // bitmaps (the fallback update) the rows take the width.
        val drawDp = bitmaps.sizes.maxOf { (w, h) -> donutDp(context, w, h) }
        bitmaps.get("donut") {
            donut(context, drawDp, slices, total, split.optString("totalLabel"), theme)
        }?.let { views.setImageViewBitmap(R.id.hw_donut, it) }
        return views
    }

    /** The height under Spending split's title: the card's padding, the
     * title and its 4dp gap taken off. */
    private fun splitBodyDp(context: Context, heightDp: Int): Float =
        heightDp - 2 * PAD_V - 4 - WidgetKit.lineDp(context, 12f)

    /** The donut's size: as tall as the body, and never more than 40% of
     * the width, so the rows keep their room. */
    private fun donutDp(context: Context, widthDp: Int, heightDp: Int): Int =
        minOf(splitBodyDp(context, heightDp).toInt(), (widthDp * 0.4).toInt())
            .coerceIn(32, 160)

    /** A ring of [slices] (amount, colour) on the track, the total inside,
     * [sizeDp] across; the stroke and the label scale with it. At most 300
     * pixels across (360 KB): a larger donut on a dense screen is drawn at
     * fewer pixels per dp and scaled up by fitCenter. */
    private fun donut(
        context: Context,
        sizeDp: Int,
        slices: List<Pair<Double, Int>>,
        total: Double,
        label: String,
        theme: WidgetTheme,
    ): Bitmap {
        val density = minOf(context.resources.displayMetrics.density, 300f / sizeDp)
        val size = (sizeDp * density).toInt().coerceAtLeast(32)
        val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        // 10dp of stroke and 13dp of label at the old fixed 68dp.
        val stroke = size * 10f / 68f
        val inset = stroke / 2 + density
        val oval = RectF(inset, inset, size - inset, size - inset)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = stroke
        }
        paint.color = theme.track
        canvas.drawArc(oval, 0f, 360f, false, paint)
        var start = -90f
        for ((amount, color) in slices) {
            val sweep = (amount / total * 360).toFloat()
            if (sweep <= 0f) continue
            paint.color = color
            // A hairline gap between slices, so neighbours read apart; one
            // category alone is the whole ring.
            val gap = if (slices.size > 1) 1.5f else 0f
            canvas.drawArc(oval, start, (sweep - gap).coerceAtLeast(0.5f), false, paint)
            start += sweep
        }
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = theme.text
            textAlign = Paint.Align.CENTER
            isFakeBoldText = true
            textSize = size * 13f / 68f
        }
        // Shrinks a long total to fit inside the ring.
        val room = size - 2 * (stroke + 4 * density)
        while (text.measureText(label) > room && text.textSize > 8 * density) {
            text.textSize -= density
        }
        val y = size / 2f - (text.descent() + text.ascent()) / 2
        canvas.drawText(label, size / 2f, y, text)
        return bmp
    }

    // --- Budgets list -------------------------------------------------------

    private class ListRow(val row: Int, val lead: Int, val name: Int, val amount: Int)

    private val budgetRows = listOf(
        ListRow(R.id.hw_row1, R.id.hw_ring1, R.id.hw_name1, R.id.hw_amt1),
        ListRow(R.id.hw_row2, R.id.hw_ring2, R.id.hw_name2, R.id.hw_amt2),
        ListRow(R.id.hw_row3, R.id.hw_ring3, R.id.hw_name3, R.id.hw_amt3),
        ListRow(R.id.hw_row4, R.id.hw_ring4, R.id.hw_name4, R.id.hw_amt4),
    )

    /** Up to four budgets from the budget snapshot, the overall cap first:
     * a small ring each, the name, and what is left or over; past what the
     * height holds, one row fewer and a count of the rest. */
    private fun budgets(
        context: Context,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_budgets, theme, id, QuickActions.OPEN_BUDGETS
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_side, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val list = WidgetKit.readArray(context, BudgetWidgetProvider.DATA_KEY)
        val entries = if (list == null) emptyList()
        else (0 until list.length()).mapNotNull { list.optJSONObject(it) }
        // The month the monthly budgets are for (today's once theirs has
        // ended); nothing when only trips are listed, whose dates are no
        // month. A monthly entry has a monthKey, or, written before v2.4.4,
        // a month name that differs from its "July 2026" label; a trip
        // carries its dates as both.
        val monthly = entries.firstOrNull {
            it.has("monthKey") || it.optString("monthName") != it.optString("monthLabel")
        }
        views.setTextViewText(
            R.id.hw_side,
            when {
                monthly == null -> ""
                BudgetWidgetProvider.pastMonth(monthly) -> BudgetWidgetProvider.monthNameNow()
                else -> monthly.optString("monthName").ifEmpty { monthly.optString("monthLabel") }
            }
        )
        // As many rows as the height holds under the header (a row is its
        // gap and the 16dp ring or the 13sp line, whichever is taller), up
        // to four. With more budgets than that, one row fewer and a
        // "+N more" line, which is shorter than the row it replaces; with
        // room for one row only, that row alone.
        val room = heightDp - 2 * PAD_V - WidgetKit.lineDp(context, 12f)
        val rowDp = ROW_GAP + maxOf(16f, WidgetKit.lineDp(context, 13f))
        val fit = WidgetKit.rowsThatFit(room, rowDp, 1, budgetRows.size)
        val shown = when {
            entries.size <= fit -> entries.size
            fit >= 2 -> fit - 1
            else -> 1
        }
        budgetRows.forEachIndexed { i, ids ->
            val e = if (i < shown) entries.getOrNull(i) else null
            views.setViewVisibility(ids.row, if (e == null) View.GONE else View.VISIBLE)
            if (e == null) return@forEachIndexed
            // As the budget widgets: a monthly budget from an ended month
            // shows nothing spent yet and its whole limit left.
            val past = BudgetWidgetProvider.pastMonth(e)
            val spent = if (past) 0.0 else e.optDouble("spent", 0.0)
            val limit = e.optDouble("limit", 0.0)
            val pct = if (limit <= 0) 0 else ((spent / limit) * 100).toInt().coerceAtLeast(0)
            val over = !past && e.optBoolean("over", spent > limit)
            // Keyed by row, so both orientations send each ring once.
            bitmaps.get("ring:$i") {
                WidgetKit.ring(context, 16, 3f, pct, theme.ringColor(pct), theme.track)
            }?.let { views.setImageViewBitmap(ids.lead, it) }
            views.setTextViewText(ids.name, e.optString("name"))
            views.setTextColor(ids.name, theme.text)
            views.setTextViewText(
                ids.amount,
                if (past) "${e.optString("limitLabel")} left"
                else e.optString("leftLabel").ifEmpty { e.optString("statusLabel") }
            )
            views.setTextColor(ids.amount, if (over) theme.over else theme.text)
        }
        // The rest are not dropped silently: a muted count, and the tap
        // opens every budget in the app.
        val more = entries.size - shown
        views.setViewVisibility(
            R.id.hw_more,
            if (more > 0 && fit >= 2) View.VISIBLE else View.GONE
        )
        views.setTextViewText(R.id.hw_more, "+$more more")
        views.setTextColor(R.id.hw_more, theme.textSecondary)
        views.setViewVisibility(R.id.hw_empty, if (entries.isEmpty()) View.VISIBLE else View.GONE)
        views.setTextViewText(
            R.id.hw_empty,
            if (list == null) context.getString(R.string.home_widget_empty)
            else "No budgets yet. Set a monthly cap or a budget in the app."
        )
        return views
    }

    // --- Recent -------------------------------------------------------------

    private class RecentRow(
        val row: Int,
        val dot: Int,
        val icon: Int,
        val name: Int,
        val time: Int,
        val amount: Int,
    )

    private val recentRows = listOf(
        RecentRow(R.id.hw_row1, R.id.hw_dot1, R.id.hw_icon1, R.id.hw_name1, R.id.hw_when1, R.id.hw_amt1),
        RecentRow(R.id.hw_row2, R.id.hw_dot2, R.id.hw_icon2, R.id.hw_name2, R.id.hw_when2, R.id.hw_amt2),
        RecentRow(R.id.hw_row3, R.id.hw_dot3, R.id.hw_icon3, R.id.hw_name3, R.id.hw_when3, R.id.hw_amt3),
        RecentRow(R.id.hw_row4, R.id.hw_dot4, R.id.hw_icon4, R.id.hw_name4, R.id.hw_when4, R.id.hw_amt4),
    )

    /** The newest four confirmed rows, and how many rows wait for review. */
    private fun recent(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_recent, theme, id, QuickActions.OPEN_TRANSACTIONS
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val pending = toReview(data)
        views.setViewVisibility(R.id.hw_side, if (pending > 0) View.VISIBLE else View.GONE)
        // The amount joins the count where the header row has room for it
        // beside the title (the width less the side padding and the 8dp gap).
        val full = reviewLabel(pending, reviewAmount(data))
        val headDp = WidgetKit.textWidthDp(
            context, context.getString(R.string.home_widget_recent_title), 12f
        ) + 8 + WidgetKit.textWidthDp(context, full, 12f, bold = true)
        views.setTextViewText(
            R.id.hw_side,
            if (headDp <= widthDp - 2 * PAD_H) full else "$pending to review"
        )
        views.setTextColor(R.id.hw_side, theme.accentText)
        val items = data?.optJSONArray("recent")
        // As many rows as the height holds under the header: a row is its
        // gap and the 13sp name (taller than the 15dp icon and the 11sp
        // time), up to four, the newest first.
        val room = heightDp - 2 * PAD_V - WidgetKit.lineDp(context, 12f)
        val rowDp = ROW_GAP + maxOf(15f, WidgetKit.lineDp(context, 13f))
        val fit = WidgetKit.rowsThatFit(room, rowDp, 1, recentRows.size)
        recentRows.forEachIndexed { i, ids ->
            val o = if (i < fit) items?.optJSONObject(i) else null
            views.setViewVisibility(ids.row, if (o == null) View.GONE else View.VISIBLE)
            if (o == null) return@forEachIndexed
            // The merchant names a row best; the category when there is none.
            val merchant = if (o.isNull("merchant")) "" else o.optString("merchant")
            views.setTextViewText(ids.name, merchant.ifEmpty { o.optString("label") })
            views.setTextColor(ids.name, theme.text)
            val day = dayName(o.optLong("day", -1), o.optString("dateLabel"))
            val time = if (o.isNull("timeLabel")) "" else o.optString("timeLabel")
            views.setTextViewText(
                ids.time,
                if (day == "Today" && time.isNotEmpty()) time else day
            )
            views.setTextColor(ids.time, theme.textSecondary)
            views.setTextViewText(ids.amount, o.optString("amountLabel"))
            views.setTextColor(ids.amount, theme.moneyColor(o.optString("kind")))
            views.setImageViewResource(ids.icon, WidgetKit.icon(o.optString("icon")))
            // The category colour ties the row to its ledger row; the name
            // stays the merchant.
            views.setInt(
                ids.icon,
                "setColorFilter",
                if (o.has("color") && !o.isNull("color")) o.optLong("color").toInt()
                else theme.textSecondary
            )
            // The accent dot marks a row that counted at once and is not
            // opened yet; invisible, not gone, so the icons stay in line.
            views.setViewVisibility(
                ids.dot,
                if (o.optBoolean("unseen", false)) View.VISIBLE else View.INVISIBLE
            )
            views.setInt(ids.dot, "setColorFilter", theme.accent)
        }
        val empty = items == null || items.length() == 0
        views.setViewVisibility(R.id.hw_empty, if (empty) View.VISIBLE else View.GONE)
        views.setTextViewText(
            R.id.hw_empty,
            if (data == null) context.getString(R.string.home_widget_empty)
            else "No transactions yet."
        )
        return views
    }

    // --- Quick actions ------------------------------------------------------

    private fun actions(context: Context, widthDp: Int, id: Int, theme: WidgetTheme): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.home_widget_actions)
        WidgetKit.applyCard(views, theme)
        // Each label has a third of the width less the 6dp card padding,
        // the 3dp button margins and its own 6dp padding. The three share
        // one size: 13sp, or smaller down to 11sp where "Import SMS" would
        // otherwise end in an ellipsis on a narrow widget or with large text.
        val labels = listOf(
            R.id.hw_act_expense_label to R.string.home_widget_action_expense,
            R.id.hw_act_income_label to R.string.home_widget_action_income,
            R.id.hw_act_import_label to R.string.shortcut_import_sms,
        )
        val roomDp = (widthDp - 12 - 18) / 3f - 12
        val sp = listOf(13f, 12f, 11f).firstOrNull { size ->
            labels.all { (_, text) ->
                WidgetKit.textWidthDp(context, context.getString(text), size, bold = true) <= roomDp
            }
        } ?: 11f
        for ((label, _) in labels) {
            views.setTextViewTextSize(label, TypedValue.COMPLEX_UNIT_SP, sp)
        }
        // Expense is the main action: the accent fill with the app's label
        // colour on it. The other two sit on the neutral track colour.
        views.setInt(R.id.hw_act_expense_bg, "setColorFilter", theme.accent)
        views.setTextColor(R.id.hw_act_expense_label, theme.onAccent)
        views.setInt(R.id.hw_act_income_bg, "setColorFilter", theme.track)
        views.setTextColor(R.id.hw_act_income_label, theme.text)
        views.setInt(R.id.hw_act_import_bg, "setColorFilter", theme.track)
        views.setTextColor(R.id.hw_act_import_label, theme.text)
        views.setOnClickPendingIntent(
            R.id.hw_act_expense,
            openApp(context, id, QuickActions.ADD_EXPENSE, PURPOSE_ADD)
        )
        views.setOnClickPendingIntent(
            R.id.hw_act_income,
            openApp(context, id, QuickActions.ADD_INCOME, PURPOSE_INCOME)
        )
        views.setOnClickPendingIntent(
            R.id.hw_act_import,
            openApp(context, id, QuickActions.IMPORT_SMS, PURPOSE_IMPORT)
        )
        return views
    }

    // --- Big bills and This week --------------------------------------------

    /** Days a bill stays listed past its date: the app's grace days
     * (kSubscriptionGraceDays). */
    internal const val BILL_GRACE_DAYS = 7L

    /** Monday first, as the app's week runs. */
    private val dayInitials = List(7) {
        java.time.DayOfWeek.of(it + 1)
            .getDisplayName(java.time.format.TextStyle.NARROW, Locale.ENGLISH)
    }

    /** [text] in place of the body. */
    private fun showEmpty(views: RemoteViews, text: String) {
        views.setViewVisibility(R.id.hw_body, View.GONE)
        views.setViewVisibility(R.id.hw_empty, View.VISIBLE)
        views.setTextViewText(R.id.hw_empty, text)
    }

    private fun showBody(views: RemoteViews) {
        views.setViewVisibility(R.id.hw_body, View.VISIBLE)
        views.setViewVisibility(R.id.hw_empty, View.GONE)
    }

    /** "Today", "Tomorrow" or the date, for a bill due on epoch [day]. */
    internal fun dueName(day: Long, dateLabel: String): String = when (day - today()) {
        0L -> "Today"
        1L -> "Tomorrow"
        else -> dateLabel
    }

    /** The first of the snapshot's next bills not past its grace days, so
     * a bill paid late drops off on the day the widget draws. */
    internal fun nextBill(bills: JSONObject): JSONObject? {
        val next = bills.optJSONArray("next") ?: return null
        val today = today()
        for (i in 0 until next.length()) {
            val o = next.optJSONObject(i) ?: continue
            if (o.optLong("dueDay", today) - today >= -BILL_GRACE_DAYS) return o
        }
        return null
    }

    internal fun bigBillsEmpty(context: Context, data: JSONObject?): String =
        if (data == null) context.getString(R.string.home_widget_empty)
        else "No quarterly, half-yearly or yearly bills yet."

    /** The 12 months from this one. A snapshot from an earlier month is
     * shifted along, so the strip moves on with the month; the months past
     * its end are null and draw as stubs. */
    internal fun billsByMonth(bills: JSONObject): List<Double?> {
        val now = LocalDate.now()
        val key = now.year * 12 + now.monthValue
        // A plain number, as Month pace compares it.
        val shift = (key - bills.optInt("monthKey", key)).coerceAtLeast(0)
        val months = bills.optJSONArray("months")
        return List(12) { i ->
            val k = i + shift
            if (months != null && k < months.length()) months.optDouble(k, 0.0) else null
        }
    }

    /** The initials of the 12 months from this one, from today's date. */
    internal fun monthInitials(): List<String> {
        val now = LocalDate.now()
        return List(12) {
            now.plusMonths(it.toLong()).month
                .getDisplayName(java.time.format.TextStyle.NARROW, Locale.ENGLISH)
        }
    }

    private fun bigBills(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_big_bills, theme, id, QuickActions.OPEN_BIG_BILLS
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_side, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val bills = data?.optJSONObject("bigBills")
        if (bills == null) {
            showEmpty(views, bigBillsEmpty(context, data))
            return views
        }
        showBody(views)
        views.setTextViewText(R.id.hw_side, "${bills.optString("yearlyLabel")} a year")
        // The figure and the 24dp strip 4dp under it always show; the next
        // bill (2dp under the strip) when the height has room for it, and
        // the title row when it has room for that as well, so large text
        // never clips.
        val room = heightDp - 2 * PAD_V
        val core = WidgetKit.lineDp(context, 18f) + 4 + 24
        val nextDp = 2 + WidgetKit.lineDp(context, 13f)
        val next = nextBill(bills)
        val showNext = next != null && core + nextDp <= room
        val showTitle =
            core + WidgetKit.lineDp(context, 12f) + (if (showNext) nextDp else 0f) <= room
        views.setViewVisibility(R.id.hw_head, if (showTitle) View.VISIBLE else View.GONE)
        // A target, not money spent: plain, as the app's headline prints
        // it. Without the title row the line says what it is for.
        views.setTextViewText(
            R.id.hw_amount,
            WidgetKit.Line()
                .add(bills.optString("monthlyLabel"), theme.text, bold = true)
                .add(
                    if (showTitle) " a month" else " a month for big bills",
                    theme.textSecondary
                )
                .build()
        )
        // One strip per width: both orientations share it where the widths
        // match. Without bitmaps (the fallback update) it stays empty.
        bitmaps.get("strip:$widthDp") {
            strip(context, widthDp, billsByMonth(bills), monthInitials(), 0, theme)
        }?.let { views.setImageViewBitmap(R.id.hw_strip, it) }
        views.setViewVisibility(R.id.hw_next_row, if (showNext) View.VISIBLE else View.GONE)
        if (next != null) {
            views.setTextViewText(
                R.id.hw_next,
                WidgetKit.Line()
                    .add("Next: ", theme.textSecondary)
                    .add(next.optString("label"), theme.text)
                    .add(
                        " · ${dueName(next.optLong("dueDay"), next.optString("dueLabel"))}",
                        theme.textSecondary
                    )
                    .build()
            )
            // The bill's amount in the money-out red, as the app's card has it.
            views.setTextViewText(R.id.hw_next_amt, next.optString("amountLabel"))
            views.setTextColor(R.id.hw_next_amt, theme.over)
        }
        return views
    }

    private fun bigBillsCompact(
        context: Context,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_big_bills_compact, theme, id,
            QuickActions.OPEN_BIG_BILLS
        )
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val bills = data?.optJSONObject("bigBills")
        if (bills == null) {
            showEmpty(views, bigBillsEmpty(context, data))
            return views
        }
        showBody(views)
        views.setTextViewText(
            R.id.hw_title,
            WidgetKit.Line()
                .add(bills.optString("monthlyLabel"), theme.text, bold = true)
                .add(" a month for big bills", theme.textSecondary)
                .build()
        )
        // Both lines inside the 4dp padding, or the figure alone: a one-row
        // cell with large text has room for one line.
        val twoLines = WidgetKit.lineDp(context, 14f) + WidgetKit.lineDp(context, 12f)
        views.setViewVisibility(R.id.hw_sub, if (twoLines <= heightDp - 8) View.VISIBLE else View.GONE)
        val next = nextBill(bills)
        val sub = WidgetKit.Line()
        if (next == null) {
            sub.add("${bills.optString("yearlyLabel")} a year", theme.textSecondary)
        } else {
            sub.add("Next: ", theme.textSecondary)
            sub.add(next.optString("label"), theme.text)
            sub.add(
                " · ${dueName(next.optLong("dueDay"), next.optString("dueLabel"))} · ",
                theme.textSecondary
            )
            sub.add(next.optString("amountLabel"), theme.over, bold = true)
        }
        views.setTextViewText(R.id.hw_sub, sub.build())
        return views
    }

    /** Everything the review sheet lists: the app's badge. A snapshot from
     * before 1.43.6 carries only its pending imports. */
    internal fun toReview(data: JSONObject?): Int =
        data?.optInt("toReview", data.optInt("pendingCount", 0)) ?: 0

    /** What the waiting imports add up to ("₹45,000"), or "" when nothing
     * waits, only suggestions do, or an older snapshot carries none. */
    internal fun reviewAmount(data: JSONObject?): String =
        data?.optString("reviewAmountLabel", "") ?: ""

    /** "3 to review · ₹45,000", or "3 to review" with no [amount]. */
    internal fun reviewLabel(count: Int, amount: String): String =
        if (amount.isEmpty()) "$count to review" else "$count to review · $amount"

    /** The week block as of today. Once its week is over (a new Monday the
     * app has not seen), nothing is spent and the bars are empty. [usual]
     * is the usual week cut to today, null under 2 weeks of history or once
     * the block's week is over: last week's usual is not this week's.
     * [toReview] and [reviewAmount] stay whatever the week: the review
     * sheet is not dated. [toSort] is the week's spend still in To sort,
     * "" once the week is over or when there is none. */
    internal class WeekView(
        val spent: Double,
        val spentLabel: String,
        val byDay: List<Double>,
        val usual: Double?,
        val toReview: Int,
        val reviewAmount: String,
        val toSort: String,
        val today: Int,
    )

    internal fun weekView(week: JSONObject): WeekView {
        val now = LocalDate.now()
        val day = now.dayOfWeek.value - 1
        val monday = now.minusDays(day.toLong()).toEpochDay()
        val fresh = week.optLong("weekStart", -1) == monday
        val byDay = week.optJSONArray("byDay")
        // isNull, not optDouble: no usual week yet is not a usual of ₹0.
        val usual = week.optJSONArray("usualByDay")
        return WeekView(
            spent = if (fresh) week.optDouble("spent", 0.0) else 0.0,
            spentLabel = if (fresh) week.optString("spentLabel") else "₹0",
            byDay = List(7) { i ->
                if (fresh && i <= day && byDay != null) byDay.optDouble(i, 0.0) else 0.0
            },
            usual = if (!fresh || usual == null || day >= usual.length() || usual.isNull(day)) null
            else usual.optDouble(day),
            toReview = week.optInt("toReview", 0),
            reviewAmount = week.optString("reviewAmountLabel", ""),
            toSort = if (fresh) week.optString("toSortLabel", "") else "",
            today = day,
        )
    }

    /** The empty line, or null when there is a week to show: nothing spent
     * and no usual week to compare against leaves nothing to draw. */
    internal fun weekEmpty(context: Context, w: WeekView?): String? = when {
        w == null -> context.getString(R.string.home_widget_empty)
        w.spent < 0.5 && w.usual == null -> "Nothing spent this week."
        else -> null
    }

    private fun thisWeek(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_week, theme, id, QuickActions.OPEN_WEEKLY_DIGEST
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_side, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val w = data?.optJSONObject("week")?.let { weekView(it) }
        val empty = weekEmpty(context, w)
        if (w == null || empty != null) {
            showEmpty(views, empty ?: context.getString(R.string.home_widget_empty))
            return views
        }
        showBody(views)
        val usual = w.usual
        views.setViewVisibility(R.id.hw_side, if (usual != null) View.VISIBLE else View.GONE)
        if (usual != null) views.setTextViewText(R.id.hw_side, "usual ${WidgetKit.rupees(usual)}")
        // As Big bills: the figure and the strip always, then the gap line,
        // then the title row, as the height allows.
        val room = heightDp - 2 * PAD_V
        val core = WidgetKit.lineDp(context, 18f) + 4 + 24
        // The review count is a 44dp tap target, so its row is at least that.
        val subDp = 2 + if (w.toReview > 0) {
            maxOf(WidgetKit.lineDp(context, 13f), 44f)
        } else {
            WidgetKit.lineDp(context, 13f)
        }
        val showSub = core + subDp <= room
        val titleDp = WidgetKit.lineDp(context, 12f)
        val showTitle = core + titleDp + (if (showSub) subDp else 0f) <= room
        // The To sort part of the spend, under the figure, only with room
        // left once the title and the gap line have theirs.
        val toSortDp = WidgetKit.lineDp(context, 12f)
        val showToSort = w.toSort.isNotEmpty() &&
            core + (if (showTitle) titleDp else 0f) + (if (showSub) subDp else 0f) +
            toSortDp <= room
        views.setViewVisibility(R.id.hw_head, if (showTitle) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.hw_sub_row, if (showSub) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.hw_to_sort, if (showToSort) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.hw_to_sort, "incl. ${w.toSort} to sort")
        views.setTextColor(R.id.hw_to_sort, theme.textSecondary)
        // A running total, not one payment out: plain text, never red.
        val amount = WidgetKit.Line()
        amount.add(if (w.spent >= 0.5) w.spentLabel else "₹0", theme.text, bold = true)
        amount.add(if (showTitle) " spent so far" else " spent this week", theme.textSecondary)
        views.setTextViewText(R.id.hw_amount, amount.build())
        bitmaps.get("week:$widthDp") {
            strip(context, widthDp, w.byDay, dayInitials, w.today, theme)
        }?.let { views.setImageViewBitmap(R.id.hw_strip, it) }
        // The app's ₹1 cut-off for "about the same".
        val sub = WidgetKit.Line()
        when {
            usual == null -> sub.add("No usual week yet", theme.textSecondary)
            abs(w.spent - usual) < 1 -> sub.add("About the same as usual", theme.text)
            w.spent > usual ->
                sub.add("${WidgetKit.rupees(w.spent - usual)} more than usual", theme.text)
            else -> sub.add("${WidgetKit.rupees(usual - w.spent)} less than usual", theme.text)
        }
        views.setTextViewText(R.id.hw_sub, sub.build())
        // The review count has its own tap: it opens the review sheet, the
        // rest of the widget the digest.
        views.setViewVisibility(R.id.hw_review, if (w.toReview > 0) View.VISIBLE else View.GONE)
        // The amount joins the count while the pair takes no more than half
        // the row (the width less the side padding), so the gap line keeps
        // its room.
        val review = reviewLabel(w.toReview, w.reviewAmount)
        val reviewDp = 8 + WidgetKit.textWidthDp(context, review, 13f, bold = true)
        views.setTextViewText(
            R.id.hw_review,
            if (reviewDp <= (widthDp - 2 * PAD_H) / 2f) review else "${w.toReview} to review"
        )
        views.setTextColor(R.id.hw_review, theme.accentText)
        views.setOnClickPendingIntent(
            R.id.hw_review,
            openApp(context, id, QuickActions.OPEN_REVIEW, PURPOSE_REVIEW)
        )
        return views
    }

    private fun thisWeekCompact(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_week_compact, theme, id,
            QuickActions.OPEN_WEEKLY_DIGEST
        )
        views.setTextColor(R.id.hw_side, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val w = data?.optJSONObject("week")?.let { weekView(it) }
        val empty = weekEmpty(context, w)
        if (w == null || empty != null) {
            showEmpty(views, empty ?: context.getString(R.string.home_widget_empty))
            return views
        }
        showBody(views)
        // A running total, not one payment out: plain text, never red.
        val title = WidgetKit.Line().add("This week ", theme.textSecondary)
            .add(if (w.spent >= 0.5) w.spentLabel else "₹0", theme.text, bold = true)
        views.setTextViewText(R.id.hw_title, title.build())
        val usual = w.usual
        views.setViewVisibility(R.id.hw_side, if (usual != null) View.VISIBLE else View.GONE)
        if (usual != null) views.setTextViewText(R.id.hw_side, "usual ${WidgetKit.rupees(usual)}")
        // The bar under the line when both fit inside the 4dp padding: a
        // one-row cell with large text shows the line alone. No usual week,
        // nothing to fill against.
        val fits = WidgetKit.lineDp(context, 14f) + 2 + 14 <= heightDp - 8
        views.setViewVisibility(
            R.id.hw_bar,
            if (usual != null && fits) View.VISIBLE else View.GONE
        )
        if (usual != null && fits) {
            val over = w.spent - usual >= 1
            val fill = when {
                usual > 0 -> (w.spent / usual).coerceIn(0.0, 1.0)
                w.spent >= 0.5 -> 1.0
                else -> 0.0
            }
            // Month pace's bar, without its tick: full and red once past usual.
            bitmaps.get("weekbar:$widthDp") {
                paceBar(context, widthDp, fill, null, if (over) theme.over else theme.accent, theme)
            }?.let { views.setImageViewBitmap(R.id.hw_bar, it) }
        }
        return views
    }

    // --- Accounts -----------------------------------------------------------

    private class AccountRow(
        val row: Int,
        val icon: Int,
        val name: Int,
        val spent: Int,
        val left: Int,
    )

    private val accountRows = listOf(
        AccountRow(R.id.hw_row1, R.id.hw_icon1, R.id.hw_name1, R.id.hw_spent1, R.id.hw_left1),
        AccountRow(R.id.hw_row2, R.id.hw_icon2, R.id.hw_name2, R.id.hw_spent2, R.id.hw_left2),
        AccountRow(R.id.hw_row3, R.id.hw_icon3, R.id.hw_name3, R.id.hw_spent3, R.id.hw_left3),
        AccountRow(R.id.hw_row4, R.id.hw_icon4, R.id.hw_name4, R.id.hw_spent4, R.id.hw_left4),
        AccountRow(R.id.hw_row5, R.id.hw_icon5, R.id.hw_name5, R.id.hw_spent5, R.id.hw_left5),
        AccountRow(R.id.hw_row6, R.id.hw_icon6, R.id.hw_name6, R.id.hw_spent6, R.id.hw_left6),
    )

    /** The glyph for an account kind in the snapshot. */
    private fun accountIcon(kind: String): Int = when (kind) {
        "card", "debit" -> R.drawable.widget_ic_card
        "wallet" -> R.drawable.widget_ic_wallet
        "savings", "cash" -> R.drawable.widget_ic_income
        else -> R.drawable.widget_ic_bank
    }

    /** The accounts picked for this widget, in the app's order: each row
     * the name, then spent and left ("₹12,400 · ₹84,210 left"), or spent
     * alone ("₹4,120 spent") for an account with no left of its own. An id
     * missing from the snapshot (closed or deleted since) is skipped. Past
     * what the height holds, one row fewer and a count of the rest. */
    private fun accounts(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_accounts, theme, id, QuickActions.OPEN_ACCOUNTS
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val picked = AccountsWidgetProvider.selectionOf(context, id).toSet()
        val all = data?.optJSONArray("accounts")
        val entries = mutableListOf<JSONObject>()
        if (all != null) {
            for (i in 0 until all.length()) {
                val o = all.optJSONObject(i) ?: continue
                if (o.optString("id") in picked) entries += o
            }
        }
        // As Budgets list: as many rows as the height holds under the title
        // (a row is its gap and the 16dp icon or the 13sp line, whichever
        // is taller); with more accounts than that, one row fewer and a
        // "+N more" line; with room for one row only, that row alone.
        val room = heightDp - 2 * PAD_V - WidgetKit.lineDp(context, 12f)
        val rowDp = ROW_GAP + maxOf(16f, WidgetKit.lineDp(context, 13f))
        val fit = WidgetKit.rowsThatFit(room, rowDp, 1, accountRows.size)
        // A snapshot from a month that has ended: nothing is spent in the
        // new one yet, as Month pace shows. A snapshot with no key, or one
        // from a later month (a clock moved back), draws as written.
        val pastMonth = data?.let {
            it.has("monthKey") && it.optInt("monthKey") < BudgetWidgetProvider.monthKeyNow()
        } == true
        val shown = when {
            entries.size <= fit -> entries.size
            fit >= 2 -> fit - 1
            else -> 1
        }
        accountRows.forEachIndexed { i, ids ->
            val o = if (i < shown) entries.getOrNull(i) else null
            views.setViewVisibility(ids.row, if (o == null) View.GONE else View.VISIBLE)
            if (o == null) return@forEachIndexed
            views.setImageViewResource(ids.icon, accountIcon(o.optString("kind")))
            views.setInt(ids.icon, "setColorFilter", theme.textSecondary)
            views.setTextViewText(ids.name, o.optString("name"))
            views.setTextColor(ids.name, theme.text)
            val left = o.optString("leftLabel")
            // A credit card's spend is its cycle's: ₹0 once that cycle has
            // ended, as Card cycle shows. Every other account's is the
            // month's. What is left is a balance, not a period's figure,
            // and stays.
            val periodOver = if (o.optString("kind") == "card") {
                o.day("cycleEnd")?.let { it < today() } == true
            } else {
                pastMonth
            }
            val spent = if (periodOver) WidgetKit.rupees(0.0) else o.optString("spentLabel")
            // Where spent and left would squeeze the name under 64dp (the
            // width less the side padding, the 16dp icon and its 8dp gap),
            // the row keeps what is left alone.
            val bothDp = 8 + WidgetKit.textWidthDp(context, spent, 13f) +
                4 + WidgetKit.textWidthDp(context, "· $left left", 13f, bold = true)
            val leftOnly = left.isNotEmpty() && widthDp - 2 * PAD_H - 24 - bothDp < 64
            views.setViewVisibility(ids.spent, if (leftOnly) View.GONE else View.VISIBLE)
            views.setTextViewText(ids.spent, if (left.isEmpty()) "$spent spent" else spent)
            views.setTextColor(ids.spent, theme.textSecondary)
            views.setViewVisibility(ids.left, if (left.isEmpty()) View.GONE else View.VISIBLE)
            views.setTextViewText(ids.left, if (leftOnly) "$left left" else "· $left left")
            views.setTextColor(ids.left, theme.text)
        }
        val more = entries.size - shown
        views.setViewVisibility(
            R.id.hw_more,
            if (more > 0 && fit >= 2) View.VISIBLE else View.GONE
        )
        views.setTextViewText(R.id.hw_more, "+$more more")
        views.setTextColor(R.id.hw_more, theme.textSecondary)
        views.setViewVisibility(R.id.hw_empty, if (entries.isEmpty()) View.VISIBLE else View.GONE)
        views.setTextViewText(
            R.id.hw_empty,
            if (data == null) context.getString(R.string.home_widget_empty)
            else context.getString(R.string.home_widget_accounts_empty)
        )
        return views
    }

    // --- Payments to check --------------------------------------------------

    private class CheckRow(
        val row: Int,
        val divider: Int?,
        val name: Int,
        val pillBg: Int,
        val pill: Int,
        val amount: Int,
        val keep: Int,
        val keepBg: Int,
        val keepLabel: Int,
        val go: Int,
    )

    private val checkRows = listOf(
        CheckRow(
            R.id.hw_row1, null, R.id.hw_name1, R.id.hw_pill_bg1, R.id.hw_pill1,
            R.id.hw_amt1, R.id.hw_keep1, R.id.hw_keep_bg1, R.id.hw_keep_label1, R.id.hw_go1,
        ),
        CheckRow(
            R.id.hw_row2, R.id.hw_div2, R.id.hw_name2, R.id.hw_pill_bg2, R.id.hw_pill2,
            R.id.hw_amt2, R.id.hw_keep2, R.id.hw_keep_bg2, R.id.hw_keep_label2, R.id.hw_go2,
        ),
        CheckRow(
            R.id.hw_row3, R.id.hw_div3, R.id.hw_name3, R.id.hw_pill_bg3, R.id.hw_pill3,
            R.id.hw_amt3, R.id.hw_keep3, R.id.hw_keep_bg3, R.id.hw_keep_label3, R.id.hw_go3,
        ),
    )

    /** The rows a background import counted with a guessed category or as
     * To sort and nobody has opened yet, newest first: the merchant over a
     * Guessed or To sort pill, the amount, and Keep on a guessed row or a
     * chevron on a To sort one. A row whose Keep was tapped here leaves at
     * once, before the app has applied it. Past what the height holds, one
     * row fewer and "+N more"; with nothing waiting, "All checked". */
    private fun checks(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_checks, theme, id, QuickActions.OPEN_TRANSACTIONS
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setInt(R.id.hw_head_go, "setColorFilter", theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val block = data?.optJSONObject("checks")
        if (block == null) {
            views.setViewVisibility(R.id.hw_body, View.GONE)
            views.setViewVisibility(R.id.hw_empty, View.VISIBLE)
            return views
        }
        val kept = keptPayloads(context).toSet()
        val all = block.optJSONArray("rows")
        val rows = mutableListOf<JSONObject>()
        var hidden = 0
        if (all != null) {
            for (i in 0 until all.length()) {
                val o = all.optJSONObject(i) ?: continue
                val keep = if (o.isNull("keep")) "" else o.optString("keep")
                if (keep.isNotEmpty() && keep in kept) hidden++ else rows += o
            }
        }
        val waiting = maxOf(block.optInt("count", 0) - hidden, 0)
        views.setTextViewText(
            R.id.hw_title,
            if (waiting > 0) "${context.getString(R.string.home_widget_checks_title)} · $waiting"
            else context.getString(R.string.home_widget_checks_title)
        )
        if (waiting == 0) {
            views.setViewVisibility(R.id.hw_body, View.GONE)
            views.setViewVisibility(R.id.hw_done, View.VISIBLE)
            views.setInt(R.id.hw_done_icon, "setColorFilter", theme.safe)
            views.setTextColor(R.id.hw_done_title, theme.text)
            views.setTextColor(R.id.hw_done_hint, theme.textSecondary)
            views.setTextColor(R.id.hw_done_link, theme.accentText)
            views.setInt(R.id.hw_done_link_go, "setColorFilter", theme.accentText)
            // The hint goes first where the height cannot hold it: the
            // title line, the link line, their gaps and two 12sp lines.
            val room = heightDp - 2 * PAD_V - maxOf(WidgetKit.lineDp(context, 12f), 18f)
            val doneDp = 6 + maxOf(22f, WidgetKit.lineDp(context, 17f)) + 6 +
                maxOf(16f, WidgetKit.lineDp(context, 12f))
            val hintDp = 4 + 2 * WidgetKit.lineDp(context, 12f)
            views.setViewVisibility(
                R.id.hw_done_hint,
                if (doneDp + hintDp <= room) View.VISIBLE else View.GONE
            )
            return views
        }
        // As many rows as the height holds under the header (the 12sp title
        // or the 18dp chevron): a row is its 6dp padding above and below and
        // the 40dp Keep target or the name over the pill, whichever is
        // taller; each row after the first adds its 1dp divider and 4dp of
        // margin.
        val room = heightDp - 2 * PAD_V - maxOf(WidgetKit.lineDp(context, 12f), 18f)
        val rowDp = 12 + maxOf(
            40f,
            WidgetKit.lineDp(context, 13f) + 2 + WidgetKit.lineDp(context, 11f) + 2
        )
        val fit = WidgetKit.rowsThatFit(room + 5, rowDp + 5, 1, checkRows.size)
        val shown = minOf(
            rows.size,
            when {
                waiting <= fit -> waiting
                fit >= 2 -> fit - 1
                else -> 1
            },
        )
        checkRows.forEachIndexed { i, ids ->
            val o = if (i < shown) rows.getOrNull(i) else null
            val visibility = if (o == null) View.GONE else View.VISIBLE
            views.setViewVisibility(ids.row, visibility)
            ids.divider?.let {
                views.setViewVisibility(it, visibility)
                views.setInt(it, "setColorFilter", theme.track)
            }
            if (o == null) return@forEachIndexed
            val merchant = if (o.isNull("merchant")) "" else o.optString("merchant")
            val label = o.optString("label")
            views.setTextViewText(ids.name, merchant.ifEmpty { label })
            views.setTextColor(ids.name, theme.text)
            val guessed = o.optBoolean("guessed", false)
            val keep = if (o.isNull("keep")) "" else o.optString("keep")
            val pillColor = if (guessed) theme.accentText else theme.warn
            views.setTextViewText(ids.pill, if (guessed) "Guessed $label" else "To sort")
            views.setTextColor(ids.pill, pillColor)
            views.setInt(ids.pillBg, "setColorFilter", if (guessed) theme.accent else theme.warn)
            views.setTextViewText(ids.amount, o.optString("amountLabel"))
            views.setTextColor(ids.amount, theme.moneyColor(o.optString("kind")))
            views.setOnClickPendingIntent(
                ids.row,
                openApp(
                    context, id,
                    QuickActions.OPEN_TX_PREFIX + o.optString("id"),
                    PURPOSE_CHECK_ROW + i,
                )
            )
            val canKeep = guessed && keep.isNotEmpty()
            views.setViewVisibility(ids.keep, if (canKeep) View.VISIBLE else View.GONE)
            views.setViewVisibility(ids.go, if (canKeep) View.GONE else View.VISIBLE)
            if (canKeep) {
                views.setInt(ids.keepBg, "setColorFilter", theme.accent)
                views.setTextColor(ids.keepLabel, theme.accentText)
                // The payload as the data URI gives each row its own token:
                // a second tap on a row already kept, landing after the
                // redraw moved the next row into this slot, still carries
                // the kept payload, which queueKeep drops as a duplicate.
                views.setOnClickPendingIntent(
                    ids.keep, keepTap(context, id, i, keep, o.optInt("noteId", 0))
                )
            } else {
                views.setInt(ids.go, "setColorFilter", theme.textSecondary)
            }
        }
        // With every carried row kept here and more still waiting, the line
        // stands alone at any height.
        val more = waiting - shown
        views.setViewVisibility(
            R.id.hw_more,
            if (more > 0 && (fit >= 2 || shown == 0)) View.VISIBLE else View.GONE
        )
        views.setTextViewText(R.id.hw_more, "+$more more")
        views.setTextColor(R.id.hw_more, theme.textSecondary)
        views.setOnClickPendingIntent(
            R.id.hw_more,
            openApp(context, id, QuickActions.OPEN_CHECKS, PURPOSE_CHECKS_MORE)
        )
        return views
    }

    /** Keep on the row in [slot] of widget [id]: queues [keep] without
     * opening the app ([CheckKeepReceiver]). */
    internal fun keepTap(context: Context, id: Int, slot: Int, keep: String, note: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            requestCode(id, PURPOSE_CHECK_KEEP + slot),
            Intent(context, CheckKeepReceiver::class.java)
                .setData(Uri.fromParts("keep", keep, null))
                .putExtra(EXTRA_KEEP, keep)
                .putExtra(EXTRA_NOTE, note),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

    // --- Expected balance ---------------------------------------------------

    private val dayMonth = DateTimeFormatter.ofPattern("d MMM", Locale.ENGLISH)
    private val weekdayDayMonth = DateTimeFormatter.ofPattern("EEE d MMM", Locale.ENGLISH)

    /** The Ahead days still to come: the snapshot's balances from today on,
     * each with its date. Null without the block, or once every day in it
     * has passed. */
    internal fun aheadDays(data: JSONObject?): List<Pair<LocalDate, Double>>? {
        val ahead = data?.optJSONObject("ahead") ?: return null
        val balances = ahead.optJSONArray("balances") ?: return null
        if (!ahead.has("startDay")) return null
        val start = ahead.optLong("startDay")
        val skip = (today() - start).coerceAtLeast(0L)
        if (skip >= balances.length()) return null
        return (skip.toInt() until balances.length()).map {
            LocalDate.ofEpochDay(start + it) to balances.optDouble(it, 0.0)
        }
    }

    /** Whole rupees with a leading minus below 0. */
    private fun signedRupees(v: Double): String =
        if (v < 0) "−${WidgetKit.rupees(v)}" else WidgetKit.rupees(v)

    /** The earliest day with the lowest balance, as the Ahead tab picks it. */
    internal fun lowestIndex(days: List<Pair<LocalDate, Double>>): Int =
        days.indices.minByOrNull { days[it].second } ?: 0

    /** "31 days", or "1 day": the days the snapshot still holds, which
     * drop as the widget moves on without the app. */
    internal fun daysName(n: Int): String = if (n == 1) "1 day" else "$n days"

    /** The first of [sizes] at which bold [text] fits [roomDp], else the
     * last scaled down until it fits (never under 8sp): a figure in a
     * half-width column shrinks rather than ending in an ellipsis at large
     * text or on a narrow widget. */
    private fun figureSp(context: Context, text: String, roomDp: Float, sizes: List<Float>): Float =
        sizes.firstOrNull { WidgetKit.textWidthDp(context, text, it, bold = true) <= roomDp }
            ?: run {
                val last = sizes.last()
                val wide = WidgetKit.textWidthDp(context, text, last, bold = true)
                // Width grows with the size; 0.97 leaves room for rounding.
                if (wide <= 0f) last else (last * roomDp / wide * 0.97f).coerceIn(8f, last)
            }

    /** The [sizes] whose one line fits [roomDp] at the user's font size,
     * else the last size alone: a figure steps down by height before
     * [figureSp] picks by width, so large text never clips it. */
    private fun fitHeight(context: Context, sizes: List<Float>, roomDp: Float): List<Float> =
        sizes.filter { WidgetKit.lineDp(context, it) <= roomDp }.ifEmpty { listOf(sizes.last()) }

    /** [text] when it fits [roomDp] at [sp], else the longest start of it
     * that fits with "…" after it, or "…" alone: a name trimmed by hand
     * where a row cannot shrink it ahead of what follows. */
    private fun fitText(
        context: Context,
        text: String,
        sp: Float,
        roomDp: Float,
        bold: Boolean = false,
    ): String {
        if (WidgetKit.textWidthDp(context, text, sp, bold) <= roomDp) return text
        for (end in text.length - 1 downTo 1) {
            // Never between the two halves of an emoji.
            if (Character.isHighSurrogate(text[end - 1])) continue
            val cut = text.substring(0, end).trimEnd() + "…"
            if (WidgetKit.textWidthDp(context, cut, sp, bold) <= roomDp) return cut
        }
        return "…"
    }

    /** The width each of two figure columns has: the content width less
     * the 8dp gap, halved. */
    private fun halfColumnDp(widthDp: Int): Float = (widthDp - 2 * PAD_H - 8) / 2f

    private val LEFT_FIGURE_SP = listOf(22f, 20f, 18f, 16f)
    private val RIGHT_FIGURE_SP = listOf(16f, 15f, 14f, 13f, 12f)
    private val COMPACT_FIGURE_SP = listOf(18f, 16f, 14f, 12f)

    /** The Who owes you figure: the mockup's 20px, stepping down. */
    private val TWO_COLUMN_FIGURE_SP = listOf(20f, 18f, 16f, 14f)

    /** The first of [labels] that fits [roomDp] at 12sp, else the last: a
     * date label drops its weekday, then the date, rather than ending in
     * an ellipsis that cuts the date. */
    private fun fittingLabel(context: Context, roomDp: Float, vararg labels: String): String =
        labels.firstOrNull { WidgetKit.textWidthDp(context, it, 12f) <= roomDp } ?: labels.last()

    private fun ahead(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(context, R.layout.home_widget_ahead, theme, id, QuickActions.OPEN_AHEAD)
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setInt(R.id.hw_icon, "setColorFilter", theme.textSecondary)
        views.setTextColor(R.id.hw_left_label, theme.textSecondary)
        views.setTextColor(R.id.hw_right_label, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val days = aheadDays(data)
        if (days == null) {
            showEmpty(views, context.getString(R.string.home_widget_empty))
            return views
        }
        showBody(views)
        views.setTextViewText(R.id.hw_title, "Next ${daysName(days.size)}")
        val last = days.last()
        val column = halfColumnDp(widthDp)
        val lastText = signedRupees(last.second)
        val lastDay = last.first.format(dayMonth)
        views.setTextViewText(
            R.id.hw_left_label,
            fittingLabel(context, column, "Expected on $lastDay", "On $lastDay")
        )
        views.setTextViewText(R.id.hw_left, lastText)
        views.setTextViewTextSize(
            R.id.hw_left, TypedValue.COMPLEX_UNIT_SP,
            figureSp(context, lastText, column, LEFT_FIGURE_SP)
        )
        views.setTextColor(R.id.hw_left, if (last.second < 0) theme.over else theme.text)
        val low = lowestIndex(days)
        val lowest = days[low]
        val lowestText = signedRupees(lowest.second)
        views.setTextViewText(
            R.id.hw_right_label,
            fittingLabel(
                context, column,
                "Lowest · ${lowest.first.format(weekdayDayMonth)}",
                "Lowest · ${lowest.first.format(dayMonth)}",
                "Lowest",
            )
        )
        views.setTextViewText(R.id.hw_right, lowestText)
        views.setTextViewTextSize(
            R.id.hw_right, TypedValue.COMPLEX_UNIT_SP,
            figureSp(context, lowestText, column, RIGHT_FIGURE_SP)
        )
        views.setTextColor(R.id.hw_right, if (lowest.second < 0) theme.over else theme.warn)

        // The figures always show; the line (6dp under them, 40dp tall) only
        // when the title fits too, and the title only when it has room, so
        // large text never clips the figures.
        val figures = WidgetKit.lineDp(context, 12f) +
            maxOf(WidgetKit.lineDp(context, 22f), WidgetKit.lineDp(context, 16f))
        val withTitle = maxOf(16f, WidgetKit.lineDp(context, 12f)) + 2 + figures
        val room = heightDp - 2 * PAD_V
        val showChart = withTitle + 6 + 40 <= room
        views.setViewVisibility(
            R.id.hw_header,
            if (withTitle <= room) View.VISIBLE else View.GONE
        )
        views.setViewVisibility(R.id.hw_chart, if (showChart) View.VISIBLE else View.GONE)
        if (showChart) {
            val values = days.map { it.second }
            bitmaps.get("line:$widthDp") {
                lineChart(context, widthDp, values, low, theme)
            }?.let { views.setImageViewBitmap(R.id.hw_chart, it) }
        }
        return views
    }

    /** The balance line: a 2dp accent polyline over the days, scaled to
     * their range, and a 3.5dp ring on the lowest. Drawn at the width the
     * line has, 40dp tall, at most 2 pixels per dp and 1200 pixels wide, as
     * [paceBar] is. */
    private fun lineChart(
        context: Context,
        widgetW: Int,
        values: List<Double>,
        lowest: Int,
        theme: WidgetTheme,
    ): Bitmap {
        val density = minOf(context.resources.displayMetrics.density, 2f)
        val w = ((widgetW - 2 * PAD_H) * density).toInt().coerceIn(64, 1200)
        val h = (40 * density).toInt().coerceAtLeast(16)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 2 * density
            strokeJoin = Paint.Join.ROUND
            strokeCap = Paint.Cap.ROUND
        }
        // Room for the ring at the edges.
        val inset = 5.5f * density
        val min = values.min()
        val max = values.max()
        fun x(i: Int): Float =
            if (values.size < 2) w / 2f
            else inset + (w - 2 * inset) * i / (values.size - 1)
        fun y(v: Double): Float =
            if (max - min < 1) h / 2f
            else (h - inset - (h - 2 * inset) * ((v - min) / (max - min))).toFloat()
        val path = Path()
        values.forEachIndexed { i, v ->
            if (i == 0) path.moveTo(x(i), y(v)) else path.lineTo(x(i), y(v))
        }
        paint.color = theme.accent
        canvas.drawPath(path, paint)
        paint.color = theme.warn
        canvas.drawCircle(x(lowest), y(values[lowest]), 3.5f * density, paint)
        return bmp
    }

    /** The lowest balance in the days still ahead and its day. Where the
     * height cannot hold the three lines, the date drops first, then the
     * title; the title also drops where the width cannot hold it, and the
     * figure shrinks rather than clip. */
    private fun aheadCompact(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_ahead_compact, theme, id, QuickActions.OPEN_AHEAD
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_sub, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val days = aheadDays(data)
        if (days == null) {
            showEmpty(views, context.getString(R.string.home_widget_empty))
            return views
        }
        showBody(views)
        val lowest = days[lowestIndex(days)]
        // The width inside the 12dp side padding.
        val across = (widthDp - 24).toFloat()
        val title = "Lowest in ${daysName(days.size)}"
        views.setTextViewText(R.id.hw_title, title)
        val amount = signedRupees(lowest.second)
        views.setTextViewText(R.id.hw_amount, amount)
        val amountSp = figureSp(context, amount, across, COMPACT_FIGURE_SP)
        views.setTextViewTextSize(R.id.hw_amount, TypedValue.COMPLEX_UNIT_SP, amountSp)
        views.setTextColor(R.id.hw_amount, if (lowest.second < 0) theme.over else theme.warn)
        views.setTextViewText(R.id.hw_sub, lowest.first.format(weekdayDayMonth))
        // Inside the 4dp padding: the figure always, then the title, then
        // the date, as the height allows.
        val room = heightDp - 8
        val withTitle = WidgetKit.lineDp(context, 12f) + WidgetKit.lineDp(context, amountSp)
        val withDate = withTitle + WidgetKit.lineDp(context, 11f)
        val titleFits = withTitle <= room && WidgetKit.textWidthDp(context, title, 12f) <= across
        views.setViewVisibility(R.id.hw_title, if (titleFits) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.hw_sub, if (withDate <= room) View.VISIBLE else View.GONE)
        return views
    }

    // --- Card cycle ---------------------------------------------------------

    /** [key]'s text, or null when the snapshot has none (missing, JSON null
     * or empty). */
    private fun JSONObject.text(key: String): String? =
        if (isNull(key)) null else optString(key).ifEmpty { null }

    /** [key]'s epoch day, or null when the snapshot has none. */
    private fun JSONObject.day(key: String): Long? =
        if (isNull(key)) null else optLong(key)

    /** Opens [CardWidgetConfigActivity] for widget [id], as the launcher's
     * Reconfigure does. A task of its own, so picking a card goes back to
     * the home screen, not into the app. */
    internal fun pickCard(context: Context, id: Int): PendingIntent =
        PendingIntent.getActivity(
            context,
            requestCode(id, PURPOSE_PICK_CARD),
            Intent(context, CardWidgetConfigActivity::class.java)
                .setAction(AppWidgetManager.ACTION_APPWIDGET_CONFIGURE)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK
                ),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

    /** "Statement today", "Statement tomorrow" or "Statement in 6 days"; null
     * once the day has passed (a snapshot from before the statement). */
    internal fun statementName(day: Long): String? = when (val n = day - today()) {
        0L -> "Statement today"
        1L -> "Statement tomorrow"
        else -> if (n > 1) "Statement in $n days" else null
    }

    /** The card picked for this widget: the name and when the statement
     * comes, this cycle's spend and rewards estimate, a bar of the spend
     * against the limit, and the limit and the due date under it. A card
     * not in the snapshot (none picked, closed or deleted since) shows how
     * to pick one. */
    private fun card(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val picked = CardCycleWidgetProvider.selectionOf(context, id)
        val cards = data?.optJSONArray("cards")
        val c = if (picked == null || cards == null) null else {
            (0 until cards.length()).mapNotNull { cards.optJSONObject(it) }
                .firstOrNull { it.optString("id") == picked }
        }
        val views = base(
            context, R.layout.home_widget_card, theme, id,
            if (c == null) QuickActions.OPEN_ACCOUNTS
            else QuickActions.OPEN_CARD_PREFIX + c.optString("id")
        )
        views.setTextColor(R.id.hw_title, theme.text)
        views.setTextColor(R.id.hw_statement, theme.textSecondary)
        views.setTextColor(R.id.hw_left_label, theme.textSecondary)
        views.setTextColor(R.id.hw_left, theme.text)
        views.setTextColor(R.id.hw_right_label, theme.textSecondary)
        views.setTextColor(R.id.hw_right, theme.safe)
        views.setTextColor(R.id.hw_sub, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        if (c == null) {
            showEmpty(
                views,
                if (data == null) context.getString(R.string.home_widget_empty)
                else context.getString(R.string.home_widget_card_empty)
            )
            // With the snapshot in, the tap opens this widget's card picker:
            // Reconfigure on the long-press menu only exists from Android 12.
            if (data != null) {
                views.setOnClickPendingIntent(R.id.hw_root, pickCard(context, id))
            }
            return views
        }
        showBody(views)
        val name = c.optString("name")
        views.setTextViewText(R.id.hw_title, name)
        // The countdown sits beside the name only where both fit the row
        // (the width less the side padding and the 8dp gap); at large text
        // it would otherwise take the whole row from the name.
        val statement = c.day("statementDay")?.let { statementName(it) }?.takeIf {
            WidgetKit.textWidthDp(context, name, 13f, bold = true) + 8 +
                WidgetKit.textWidthDp(context, it, 12f) <= widthDp - 2 * PAD_H
        }
        views.setViewVisibility(
            R.id.hw_statement,
            if (statement == null) View.GONE else View.VISIBLE
        )
        views.setTextViewText(R.id.hw_statement, statement ?: "")
        views.setTextViewText(R.id.hw_left_label, "Spent this cycle")
        // A snapshot from a cycle that has ended since: the new cycle shows
        // ₹0 with no rewards, limit or bar until the app sends its figures,
        // as This week does for a new week.
        val over = c.day("cycleEnd")?.let { it < today() } == true
        val spentLabel = if (over) WidgetKit.rupees(0.0) else c.text("spentLabel") ?: "₹0"
        val rewards = if (over) null else c.text("rewardsLabel")
        // Alone, the spend has the whole row; beside the rewards, half.
        val column = if (rewards == null) (widthDp - 2 * PAD_H).toFloat() else halfColumnDp(widthDp)
        views.setTextViewText(R.id.hw_left, spentLabel)
        views.setTextViewTextSize(
            R.id.hw_left, TypedValue.COMPLEX_UNIT_SP,
            figureSp(context, spentLabel, column, LEFT_FIGURE_SP)
        )
        views.setViewVisibility(R.id.hw_right_col, if (rewards == null) View.GONE else View.VISIBLE)
        views.setTextViewText(R.id.hw_right_label, "Rewards so far")
        views.setTextViewText(R.id.hw_right, rewards ?: "")
        if (rewards != null) {
            views.setTextViewTextSize(
                R.id.hw_right, TypedValue.COMPLEX_UNIT_SP,
                figureSp(context, rewards, column, RIGHT_FIGURE_SP)
            )
        }

        val limitLabel = if (over) null else c.text("limitLabel")
        val limit = c.optDouble("limit", 0.0).takeIf { !over && !it.isNaN() && it > 0 }
        // As the Accounts card row, by this clock between syncs: the app
        // sends a due day only while the card owes, and a bill day while
        // that bill is not billed yet (not generated, or the cycle before
        // marked paid). Nothing before the bill day, "Due" till the due
        // day, "Overdue" for the week the app keeps showing it, then
        // nothing.
        val t = today()
        val due = c.day("dueDay")?.takeIf { d ->
            c.day("billDay")?.let { t >= it } != false && d - t >= -BILL_GRACE_DAYS
        }
        val limitPart = limitLabel?.let { "$spentLabel of $it limit" }
        val dueParts = when {
            due == null -> listOf(null)
            due >= t -> listOf("Due ${LocalDate.ofEpochDay(due).format(dayMonth)}")
            // The date only where the line has room for it.
            else -> listOf(
                "Overdue · was due ${LocalDate.ofEpochDay(due).format(dayMonth)}",
                "Overdue",
            )
        }
        val subs = dueParts.map { listOfNotNull(limitPart, it).joinToString(" · ") }
        val sub = subs.firstOrNull {
            WidgetKit.textWidthDp(context, it, 12f) <= widthDp - 2 * PAD_H
        } ?: subs.last()

        // The header and figures always fit a 4x2 cell; under it the bar
        // (6dp above, 14dp tall) drops first, then the line under it, then
        // the header, so large text never clips the figures.
        val figures = WidgetKit.lineDp(context, 12f) +
            maxOf(WidgetKit.lineDp(context, 22f), WidgetKit.lineDp(context, 16f))
        val header = maxOf(WidgetKit.lineDp(context, 13f), WidgetKit.lineDp(context, 12f)) + 2
        val subDp = if (sub.isEmpty()) 0f else 4 + WidgetKit.lineDp(context, 12f)
        val room = heightDp - 2 * PAD_V
        val showHeader = header + figures <= room
        val showSub = sub.isNotEmpty() && header + figures + subDp <= room
        // Only with a limit to measure against.
        val showBar = limit != null && header + figures + subDp + 6 + 14 <= room
        views.setViewVisibility(R.id.hw_header, if (showHeader) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.hw_sub, if (showSub) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.hw_sub, sub)
        views.setViewVisibility(R.id.hw_bar, if (showBar) View.VISIBLE else View.GONE)
        if (showBar) {
            val spent = c.optDouble("spent", 0.0)
            val fill = (spent / limit).coerceIn(0.0, 1.0)
            bitmaps.get("bar:$widthDp") {
                paceBar(context, widthDp, fill, null, theme.accent, theme)
            }?.let { views.setImageViewBitmap(R.id.hw_bar, it) }
        }
        return views
    }

    // --- Trip budget --------------------------------------------------------

    /** The trip to draw on epoch day [t]: the first in the snapshot running
     * on it, else the earliest still to start (the snapshot lists running
     * ones in Budgets order, then upcoming ones by start date), else null. A
     * trip that ended overnight drops without the app. */
    internal fun pickTrip(trips: JSONArray?, t: Long): JSONObject? {
        if (trips == null) return null
        val all = (0 until trips.length()).mapNotNull { trips.optJSONObject(it) }
        return all.firstOrNull { it.optLong("startDay") <= t && t <= it.optLong("endDay") }
            ?: all.filter { it.optLong("startDay") > t }.minByOrNull { it.optLong("startDay") }
    }

    /** A trip's dates, longest first: "12 till 16 Dec", "28 Nov till 2 Dec"
     * or "5 Dec", with the year after it when the trip ends in another year,
     * as the app's fmtDayRange writes them; then without the year, then with
     * only the end's month ("28 till 2 Dec"), for a column too narrow. */
    internal fun tripDates(start: LocalDate, end: LocalDate): List<String> {
        val range = when {
            start == end -> start.format(dayMonth)
            start.year == end.year && start.month == end.month ->
                "${start.dayOfMonth} till ${end.format(dayMonth)}"
            else -> "${start.format(dayMonth)} till ${end.format(dayMonth)}"
        }
        val short = if (start == end) range else "${start.dayOfMonth} till ${end.format(dayMonth)}"
        return listOfNotNull(
            if (end.year != LocalDate.now().year) "$range ${end.year}" else null,
            range,
            short,
        ).distinct()
    }

    /** A dated budget (a trip): while it runs, its name and day, what is
     * left, the spend so far, today's spend against the limit over its days
     * and a bar per day; before it starts, its name, when it starts, the
     * budget and the dates. With neither, a line saying no trip runs. The
     * tap opens Overview's Budgets when that section lists something, else
     * Cockpit's Budgets tab. */
    private fun trip(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val block = data?.optJSONObject("trip")
        val toOverview =
            block?.optBoolean("hasBudgets") == true && block.optBoolean("sectionVisible", true)
        val views = base(
            context, R.layout.home_widget_trip, theme, id,
            if (toOverview) QuickActions.OPEN_BUDGETS else QuickActions.OPEN_BUDGETS_TAB
        )
        views.setTextColor(R.id.hw_title, theme.text)
        views.setTextColor(R.id.hw_side, theme.textSecondary)
        views.setTextColor(R.id.hw_left_label, theme.textSecondary)
        views.setTextColor(R.id.hw_right_label, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        if (block == null) {
            showEmpty(views, context.getString(R.string.home_widget_empty))
            return views
        }
        val t = today()
        val trip = pickTrip(block.optJSONArray("trips"), t)
        if (trip == null) {
            showEmpty(views, context.getString(R.string.home_widget_trip_none))
            return views
        }
        showBody(views)
        val name = trip.optString("name")
        val startDay = trip.optLong("startDay")
        val endDay = trip.optLong("endDay")
        val days = (endDay - startDay + 1).toInt().coerceAtLeast(1)
        val limit = trip.optDouble("limit", 0.0)
        val spent = trip.optDouble("spent", 0.0)
        // Missing days (a malformed snapshot) read 0.
        val byDayArr = trip.optJSONArray("byDay")
        val byDay = List(days) { byDayArr?.optDouble(it, 0.0) ?: 0.0 }
        // The app's own allowance, only on the day it was worked out: on a
        // later day the days ahead draw as stubs until the app syncs.
        val allowance = if (trip.has("allowance") && data.optLong("computedDay") == t) {
            trip.optDouble("allowance", 0.0).takeIf { it > 0 }
        } else null
        val running = startDay <= t
        val todayIndex = if (running) (t - startDay).toInt() else -1

        val column = halfColumnDp(widthDp)
        val room = (heightDp - 2 * PAD_V).toFloat()
        val leftSizes = fitHeight(context, LEFT_FIGURE_SP, room)
        val rightSizes = fitHeight(context, RIGHT_FIGURE_SP, room)
        val suffix: String
        val side: String
        val sideColor: Int
        val leftText: String
        val leftColor: Int
        val rightText: String
        val rightColor: Int
        if (running) {
            val over = spent > limit + 0.5
            suffix = " · day ${todayIndex + 1} of $days"
            side = if (over) "${WidgetKit.rupees(spent - limit)} over"
            else "${WidgetKit.rupees(limit - spent)} left"
            sideColor = if (over) theme.over else theme.textSecondary
            views.setTextViewText(R.id.hw_left_label, "Spent")
            leftText = WidgetKit.rupees(spent)
            leftColor = if (over) theme.over else theme.text
            // Today against the limit spread evenly over the trip's days;
            // " of ₹B" drops where it cannot fit even at the smallest size.
            val todaySpent = byDay.getOrElse(todayIndex) { 0.0 }
            val share = limit / days
            val full = "${WidgetKit.rupees(todaySpent)} of ${WidgetKit.rupees(share)}"
            views.setTextViewText(R.id.hw_right_label, "Today")
            rightText = if (
                WidgetKit.textWidthDp(context, full, rightSizes.last(), bold = true) <= column
            ) full else WidgetKit.rupees(todaySpent)
            rightColor = if (todaySpent > share + 0.5) theme.over else theme.text
        } else {
            val n = startDay - t
            suffix = ""
            side = if (n == 1L) "Starts tomorrow" else "Starts in $n days"
            sideColor = theme.textSecondary
            views.setTextViewText(R.id.hw_left_label, "Budget")
            leftText = WidgetKit.rupees(limit)
            leftColor = theme.text
            views.setTextViewText(R.id.hw_right_label, "Dates")
            // The longest form that fits the column at the smallest size.
            val dates = tripDates(LocalDate.ofEpochDay(startDay), LocalDate.ofEpochDay(endDay))
            rightText = dates.firstOrNull {
                WidgetKit.textWidthDp(context, it, rightSizes.last(), bold = true) <= column
            } ?: dates.last()
            rightColor = theme.text
        }

        // Only the name is trimmed, so "day N of M" stays; the side figure
        // drops where the name would get under 48dp beside it, as the
        // Subscriptions pill does.
        val row = (widthDp - 2 * PAD_H).toFloat()
        val sideDp = WidgetKit.textWidthDp(context, side, 12f)
        val suffixDp = WidgetKit.textWidthDp(context, suffix, 13f, bold = true)
        val showSide = row - 8 - sideDp - suffixDp >= 48
        views.setViewVisibility(R.id.hw_side, if (showSide) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.hw_side, side)
        views.setTextColor(R.id.hw_side, sideColor)
        val nameRoom = (if (showSide) row - 8 - sideDp else row) - suffixDp
        views.setTextViewText(
            R.id.hw_title,
            fitText(context, name, 13f, nameRoom, bold = true) + suffix
        )
        val leftSp = figureSp(context, leftText, column, leftSizes)
        val rightSp = figureSp(context, rightText, column, rightSizes)
        views.setTextViewText(R.id.hw_left, leftText)
        views.setTextViewTextSize(R.id.hw_left, TypedValue.COMPLEX_UNIT_SP, leftSp)
        views.setTextColor(R.id.hw_left, leftColor)
        views.setTextViewText(R.id.hw_right, rightText)
        views.setTextViewTextSize(R.id.hw_right, TypedValue.COMPLEX_UNIT_SP, rightSp)
        views.setTextColor(R.id.hw_right, rightColor)

        // The figures always show; as the height shrinks the Spent and Today
        // labels drop first, then the strip (6dp above, 20dp tall), then the
        // header.
        val figure = maxOf(WidgetKit.lineDp(context, leftSp), WidgetKit.lineDp(context, rightSp))
        val labels = WidgetKit.lineDp(context, 12f)
        val header = maxOf(WidgetKit.lineDp(context, 13f), WidgetKit.lineDp(context, 12f)) + 2
        val strip = 6f + 20f
        val showHeader = header + figure <= room
        val headerDp = if (showHeader) header else 0f
        val showStrip = headerDp + figure + strip <= room
        val stripDp = if (showStrip) strip else 0f
        val showLabels = headerDp + figure + stripDp + labels <= room
        views.setViewVisibility(R.id.hw_header, if (showHeader) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.hw_left_label, if (showLabels) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.hw_right_label, if (showLabels) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.hw_strip, if (showStrip) View.VISIBLE else View.GONE)
        if (showStrip) {
            bitmaps.get("trip:$widthDp") {
                tripStrip(context, widthDp, byDay, days, todayIndex, allowance, theme)
            }?.let { views.setImageViewBitmap(R.id.hw_strip, it) }
        }
        return views
    }

    /** One bar per day of a trip: days up to [todayIndex] filled in the
     * accent at their spend (a 2dp stub on the track with none), the days
     * after as dashed boxes at [allowance] (the Trip card's dashed boxes),
     * or stubs without one. Scaled to the largest day so far or the
     * allowance. Drawn at the width the strip has, 20dp tall, at most 2
     * pixels per dp and 1200 pixels wide, as [strip] is. */
    private fun tripStrip(
        context: Context,
        widgetW: Int,
        byDay: List<Double>,
        days: Int,
        todayIndex: Int,
        allowance: Double?,
        theme: WidgetTheme,
    ): Bitmap {
        val density = minOf(context.resources.displayMetrics.density, 2f)
        val w = ((widgetW - 2 * PAD_H) * density).toInt().coerceIn(64, 1200)
        val h = (20 * density).toInt().coerceAtLeast(16)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        val dashed = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = density
            color = theme.textSecondary
            pathEffect = DashPathEffect(floatArrayOf(3 * density, 3 * density), 0f)
        }
        val n = days.coerceAtLeast(1)
        // Narrower gaps as the days grow: a trip can run 3 months.
        val gap = density * when {
            n <= 14 -> 4
            n <= 31 -> 2
            else -> 1
        }
        val barW = ((w - gap * (n - 1)) / n).coerceAtLeast(1f)
        val floor = h.toFloat()
        val stub = 2 * density
        val top = maxOf(
            (0..minOf(todayIndex, n - 1)).maxOfOrNull { byDay.getOrElse(it) { 0.0 } } ?: 0.0,
            allowance ?: 0.0,
        )
        val r = minOf(2 * density, barW / 2)
        for (i in 0 until n) {
            val x = i * (barW + gap)
            val v = if (i <= todayIndex) byDay.getOrElse(i) { 0.0 } else allowance
            if (v == null || v <= 0 || top <= 0) {
                paint.color = theme.track
                canvas.drawRect(x, floor - stub, x + barW, floor, paint)
                continue
            }
            val barH = (floor * (v / top)).toFloat().coerceIn(stub, floor)
            if (i <= todayIndex) {
                paint.color = theme.accent
                canvas.drawRoundRect(RectF(x, floor - barH, x + barW, floor), r, r, paint)
            } else {
                // Inset by half the stroke, so the outline stays inside.
                val half = density / 2
                canvas.drawRoundRect(
                    RectF(x + half, floor - barH + half, x + barW - half, floor - half),
                    r, r, dashed
                )
            }
        }
        return bmp
    }

    // --- Cash in hand -------------------------------------------------------

    /** What the open Cash accounts hold, and "Count cash", which the whole
     * widget opens. Where the height cannot hold the three lines, Count
     * cash drops first, then the title, as [aheadCompact] drops its lines:
     * the tap still counts cash. With no Cash account the tap opens
     * Accounts. */
    private fun cash(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val block = data?.optJSONObject("cash")
        val count = block?.optInt("count", 0) ?: 0
        val views = base(
            context, R.layout.home_widget_cash, theme, id,
            if (count > 0) QuickActions.OPEN_COUNT_CASH else QuickActions.OPEN_ACCOUNTS
        )
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_sub, theme.accentText)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        if (block == null) {
            showEmpty(views, context.getString(R.string.home_widget_empty))
            return views
        }
        if (count == 0) {
            showEmpty(views, context.getString(R.string.home_widget_cash_none))
            return views
        }
        showBody(views)
        // The width inside the 12dp side padding, the height inside the 4dp.
        val across = (widthDp - 24).toFloat()
        val room = (heightDp - 8).toFloat()
        val title = context.getString(R.string.home_widget_cash_label)
        views.setTextViewText(R.id.hw_title, title)
        val total = block.optDouble("total", 0.0)
        val amount = signedRupees(total)
        views.setTextViewText(R.id.hw_amount, amount)
        val amountSp = figureSp(
            context, amount, across, fitHeight(context, COMPACT_FIGURE_SP, room)
        )
        views.setTextViewTextSize(R.id.hw_amount, TypedValue.COMPLEX_UNIT_SP, amountSp)
        views.setTextColor(R.id.hw_amount, if (total < 0) theme.over else theme.text)
        views.setTextViewText(R.id.hw_sub, context.getString(R.string.home_widget_cash_count))
        // The figure always, then the title, then Count cash.
        val withTitle = WidgetKit.lineDp(context, 12f) + WidgetKit.lineDp(context, amountSp)
        val withCount = withTitle + WidgetKit.lineDp(context, 13f)
        val titleFits = withTitle <= room && WidgetKit.textWidthDp(context, title, 12f) <= across
        views.setViewVisibility(R.id.hw_title, if (titleFits) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.hw_sub, if (withCount <= room) View.VISIBLE else View.GONE)
        return views
    }

    // --- Subscriptions ------------------------------------------------------

    private class SubscriptionRow(
        val row: Int,
        val name: Int,
        val pillWrap: Int,
        val pillBg: Int,
        val pill: Int,
        val date: Int,
    )

    private val subscriptionRows = listOf(
        SubscriptionRow(
            R.id.hw_row1, R.id.hw_name1, R.id.hw_pill_wrap1, R.id.hw_pill_bg1, R.id.hw_pill1,
            R.id.hw_date1,
        ),
        SubscriptionRow(
            R.id.hw_row2, R.id.hw_name2, R.id.hw_pill_wrap2, R.id.hw_pill_bg2, R.id.hw_pill2,
            R.id.hw_date2,
        ),
        SubscriptionRow(
            R.id.hw_row3, R.id.hw_name3, R.id.hw_pill_wrap3, R.id.hw_pill_bg3, R.id.hw_pill3,
            R.id.hw_date3,
        ),
    )

    /** What the subscriptions cost a month (spending only; with only
     * savings plans, what those set aside) and the next renewals soonest
     * first: the name, an "Up ₹X" pill for a price rise or "Savings" for a
     * savings plan, and the date. A renewal more than [BILL_GRACE_DAYS]
     * past its date drops on the day the widget draws. Rows drop from the
     * end as the height shrinks; a name that would fall under 48dp loses
     * its pill first. */
    private fun subscriptions(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_subs, theme, id, QuickActions.OPEN_SUBSCRIPTIONS
        )
        views.setTextColor(R.id.hw_title, theme.text)
        views.setTextColor(R.id.hw_side, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val block = data?.optJSONObject("subscriptions")
        if (block == null) {
            showEmpty(views, context.getString(R.string.home_widget_empty))
            return views
        }
        val t = today()
        val all = block.optJSONArray("rows")
        val rows = mutableListOf<JSONObject>()
        if (all != null) {
            for (i in 0 until all.length()) {
                val o = all.optJSONObject(i) ?: continue
                if (o.optLong("dueDay", t) >= t - BILL_GRACE_DAYS) rows += o
            }
        }
        if (rows.isEmpty()) {
            showEmpty(views, context.getString(R.string.home_widget_subs_none))
            return views
        }
        showBody(views)
        val row = (widthDp - 2 * PAD_H).toFloat()
        val title = context.getString(R.string.home_widget_subs_label)
        views.setTextViewText(R.id.hw_title, title)
        val monthly = block.optDouble("monthly", 0.0)
        val savings = block.optDouble("savingsMonthly", 0.0)
        val side = when {
            monthly >= 0.5 -> "${WidgetKit.rupees(monthly)} a month"
            savings >= 0.5 -> "${WidgetKit.rupees(savings)} savings a month"
            else -> ""
        }
        // As card(): the total shows only beside the whole title.
        val showSide = side.isNotEmpty() &&
            WidgetKit.textWidthDp(context, title, 13f, bold = true) + 8 +
            WidgetKit.textWidthDp(context, side, 12f) <= row
        views.setViewVisibility(R.id.hw_side, if (showSide) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.hw_side, side)

        // As many rows as the height holds under the header: a row is its
        // 4dp gap and the 13sp name or the 11sp pill, whichever is taller.
        val header = maxOf(WidgetKit.lineDp(context, 13f), WidgetKit.lineDp(context, 12f)) + 2
        val room = heightDp - 2 * PAD_V - header
        val rowDp = 4 + maxOf(WidgetKit.lineDp(context, 13f), WidgetKit.lineDp(context, 11f) + 2)
        val fit = WidgetKit.rowsThatFit(room, rowDp, 1, subscriptionRows.size)
        subscriptionRows.forEachIndexed { i, ids ->
            val o = if (i < fit) rows.getOrNull(i) else null
            views.setViewVisibility(ids.row, if (o == null) View.GONE else View.VISIBLE)
            if (o == null) return@forEachIndexed
            val day = o.optLong("dueDay", t)
            val date = dueName(day, LocalDate.ofEpochDay(day).format(weekdayDayMonth))
            views.setTextViewText(ids.date, date)
            views.setTextColor(ids.date, theme.textSecondary)
            val rise = if (o.has("rise")) o.optDouble("rise", 0.0) else 0.0
            val pill = when {
                rise >= 0.5 -> "Up ${WidgetKit.rupees(rise)}"
                o.optBoolean("savings", false) -> "Savings"
                else -> ""
            }
            // The name and its pill share what the date and an 8dp gap
            // leave; the pill (6dp margin, 6dp padding each side) goes
            // where the name would keep under 48dp.
            val beside = row - WidgetKit.textWidthDp(context, date, 13f) - 8
            val pillDp = 6 + 12 + WidgetKit.textWidthDp(context, pill, 11f)
            val showPill = pill.isNotEmpty() && beside - pillDp >= 48
            views.setViewVisibility(ids.pillWrap, if (showPill) View.VISIBLE else View.GONE)
            if (showPill) {
                views.setTextViewText(ids.pill, pill)
                views.setTextColor(ids.pill, theme.textSecondary)
                views.setInt(
                    ids.pillBg, "setColorFilter", if (rise >= 0.5) theme.warn else theme.accent
                )
            }
            views.setTextViewText(
                ids.name,
                fitText(context, o.optString("label"), 13f, if (showPill) beside - pillDp else beside)
            )
            views.setTextColor(ids.name, theme.text)
        }
        return views
    }

    // --- Who owes you -------------------------------------------------------

    private class OwedRow(val row: Int, val name: Int, val amount: Int)

    private val owedRows = listOf(
        OwedRow(R.id.hw_row1, R.id.hw_name1, R.id.hw_amt1),
        OwedRow(R.id.hw_row2, R.id.hw_name2, R.id.hw_amt2),
        OwedRow(R.id.hw_row3, R.id.hw_name3, R.id.hw_amt3),
        OwedRow(R.id.hw_row4, R.id.hw_name4, R.id.hw_amt4),
    )

    /** What people owe the user, the people who owe the most, each a name
     * and an amount, "+N more" for the rest, and last "You owe ₹Y" when the
     * user owes someone. Room goes to the figure, which always shows; then
     * the title; then the "You owe" line; then as many people as the height
     * holds, costing the "+N more" line at its own 11sp height. A snapshot
     * from before v2.9.0 has no `youOwe` and draws as it always did. */
    private fun owed(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(context, R.layout.home_widget_owed, theme, id, QuickActions.OPEN_PEOPLE)
        views.setTextColor(R.id.hw_title, theme.textSecondary)
        views.setTextColor(R.id.hw_more, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        val block = data?.optJSONObject("owed")
        if (block == null) {
            showEmpty(views, context.getString(R.string.home_widget_empty))
            return views
        }
        val count = block.optInt("count", 0)
        val youOwe = block.optDouble("youOwe", 0.0)
        if (count == 0) {
            showEmpty(
                views,
                if (youOwe > 0) {
                    context.getString(R.string.home_widget_owed_only_you, WidgetKit.rupees(youOwe))
                } else {
                    context.getString(R.string.home_widget_owed_none)
                }
            )
            return views
        }
        showBody(views)
        val title = context.getString(R.string.home_widget_owed_title)
        views.setTextViewText(R.id.hw_title, title)
        val amount = WidgetKit.rupees(block.optDouble("total", 0.0))
        // The width inside the 12dp side padding, the height inside the 10dp.
        val amountSp = figureSp(
            context, amount, widthDp - 24f,
            fitHeight(context, TWO_COLUMN_FIGURE_SP, heightDp - 20f)
        )
        views.setTextViewText(R.id.hw_amount, amount)
        views.setTextViewTextSize(R.id.hw_amount, TypedValue.COMPLEX_UNIT_SP, amountSp)
        views.setTextColor(R.id.hw_amount, theme.safe)
        val room = heightDp - 20f - WidgetKit.lineDp(context, amountSp)
        // Dropped rather than cut to "Owed to…" when too wide, as Cash in
        // hand's title is.
        val showTitle = WidgetKit.lineDp(context, 12f) <= room &&
            WidgetKit.textWidthDp(context, title, 12f) <= widthDp - 24f
        views.setViewVisibility(R.id.hw_title, if (showTitle) View.VISIBLE else View.GONE)
        val underTitle = room - (if (showTitle) WidgetKit.lineDp(context, 12f) else 0f)
        // Dropped rather than cut: "You owe ₹1,…" would misstate the sum.
        val owe = context.getString(R.string.home_widget_owed_you_owe, WidgetKit.rupees(youOwe))
        val oweDp = 2 + WidgetKit.lineDp(context, 13f)
        val showOwe = youOwe > 0 && oweDp <= underTitle &&
            WidgetKit.textWidthDp(context, owe, 13f) <= widthDp - 24f
        views.setViewVisibility(R.id.hw_owe, if (showOwe) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.hw_owe, owe)
        views.setTextColor(R.id.hw_owe, theme.text)
        val left = underTitle - (if (showOwe) oweDp else 0f)
        val rowDp = 2 + WidgetKit.lineDp(context, 13f)
        val moreDp = 2 + WidgetKit.lineDp(context, 11f)
        val people = block.optJSONArray("people")
        val entries = mutableListOf<JSONObject>()
        if (people != null) {
            for (i in 0 until people.length()) people.optJSONObject(i)?.let { entries += it }
        }
        val fit = WidgetKit.rowsThatFit(left, rowDp, 0, owedRows.size)
        val shown = when {
            count <= fit -> minOf(count, entries.size)
            else -> {
                // The "+N more" line costs its own 11sp height, not a row.
                val withMore = WidgetKit.rowsThatFit(left - moreDp, rowDp, 0, owedRows.size)
                when {
                    withMore >= 1 -> minOf(withMore, entries.size)
                    fit == 1 -> 1
                    else -> 0
                }
            }
        }
        val showMore = count > shown && shown >= 1 && shown * rowDp + moreDp <= left
        owedRows.forEachIndexed { i, ids ->
            val o = if (i < shown) entries.getOrNull(i) else null
            views.setViewVisibility(ids.row, if (o == null) View.GONE else View.VISIBLE)
            if (o == null) return@forEachIndexed
            views.setTextViewText(ids.name, o.optString("name"))
            views.setTextColor(ids.name, theme.textSecondary)
            views.setTextViewText(ids.amount, WidgetKit.rupees(o.optDouble("owed", 0.0)))
            views.setTextColor(ids.amount, theme.textSecondary)
        }
        views.setViewVisibility(R.id.hw_more, if (showMore) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.hw_more, "+${count - shown} more")
        return views
    }

    // --- Cashbacks ----------------------------------------------------------

    /** The snapshot's Cashbacks rows to show, in its order (the most rupees
     * earned first); null without the block. A row whose cycle has ended is
     * left out: its figure belongs to the cycle before, and the new cycle
     * has earned nothing as far as this snapshot knows. The header and
     * [CashbacksWidgetService] both read the rows here, so the total, the
     * count and the list always agree. */
    fun cashbackRows(data: JSONObject?): List<JSONObject>? {
        val rows = data?.optJSONArray("cashbacks") ?: return null
        return (0 until rows.length()).mapNotNull { rows.optJSONObject(it) }
            .filter { cashbackTill(it) != null }
    }

    /** " · till 20 Nov", the day a Cashbacks [row]'s statement cycle ends;
     * null once that day has passed, when [cashbackRows] leaves the row
     * out. */
    fun cashbackTill(row: JSONObject): String? =
        row.day("cycleEnd")?.takeIf { it >= today() }
            ?.let { " · till ${LocalDate.ofEpochDay(it).format(dayMonth)}" }

    /** What every credit card with rewards earned in its current cycle: the
     * title and the total in the header, and under it a list of the cards
     * that scrolls, so it needs no width or height to fit rows to
     * ([CashbacksWidgetService] draws them). The total adds the rupee
     * figures of the rows shown; a points card with no value per point has
     * none, and with no such row the total hides. */
    private fun cashbacks(
        context: Context,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val views = base(
            context, R.layout.home_widget_cashbacks, theme, id, QuickActions.OPEN_ACCOUNTS
        )
        views.setTextColor(R.id.hw_title, theme.text)
        views.setTextColor(R.id.hw_right, theme.safe)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        cashbackList(context, views, id, "widget")
        val rows = cashbackRows(data)
        val counted = rows.orEmpty().filter { !it.isNull("rupees") }
        views.setViewVisibility(R.id.hw_right, if (counted.isEmpty()) View.GONE else View.VISIBLE)
        views.setTextViewText(
            R.id.hw_right,
            "≈ ${WidgetKit.rupees(counted.sumOf { it.optDouble("rupees", 0.0) })}"
        )
        val empty = rows.isNullOrEmpty()
        views.setViewVisibility(R.id.hw_list, if (empty) View.GONE else View.VISIBLE)
        views.setViewVisibility(R.id.hw_empty, if (empty) View.VISIBLE else View.GONE)
        views.setTextViewText(R.id.hw_empty, cashbackEmpty(context, data))
        return views
    }

    /** Gives the Cashbacks list of widget [id] its rows and their taps.
     * [host] tells the Classic rows ("widget") from the New ones ("look"),
     * so a change of look asks for a new list. */
    internal fun cashbackList(context: Context, views: RemoteViews, id: Int, host: String) {
        // The adapter and the template are set on every build, so both
        // orientation copies WidgetKit.update sends carry them. The widget
        // id in the data gives each widget its own rows factory: the system
        // keeps one per distinct intent, and extras do not make one distinct.
        // CashbacksWidgetService reads the id back from it, as the last path
        // part, to find this widget's width.
        // Deprecated from Android 15, as the data-changed call in render is.
        @Suppress("DEPRECATION")
        views.setRemoteAdapter(
            R.id.hw_list,
            Intent(context, CashbacksWidgetService::class.java)
                .setData(Uri.parse("cashbacks://$host/$id"))
        )
        // A list takes the taps on its rows, so hw_root's tap never fires
        // over it: each row fills in this template instead
        // (setOnClickFillInIntent). From Android 12 a fill-in needs a
        // mutable PendingIntent. The intent names the app's own launcher
        // entry, which nothing a fill-in adds can change.
        val mutable =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
        views.setPendingIntentTemplate(
            R.id.hw_list,
            PendingIntent.getActivity(
                context,
                requestCode(id, PURPOSE_ROWS),
                QuickActions.intent(context, QuickActions.OPEN_ACCOUNTS)
                    ?: BudgetWidgetProvider.launchIntent(context),
                PendingIntent.FLAG_UPDATE_CURRENT or mutable
            )
        )
    }

    /** Why the Cashbacks list is empty. */
    internal fun cashbackEmpty(context: Context, data: JSONObject?): String {
        // The app lists only cards that earned, so an empty list alone does
        // not say whether any card has reward rules: cashbacksSetUp does. A
        // snapshot from before it listed every card with rules, so there
        // any row at all means rules are set up.
        val setUp = data != null && data.optBoolean(
            "cashbacksSetUp",
            (data.optJSONArray("cashbacks")?.length() ?: 0) > 0
        )
        return context.getString(
            when {
                cashbackRows(data) == null -> R.string.home_widget_empty
                setUp -> R.string.home_widget_cashbacks_none
                else -> R.string.home_widget_cashbacks_empty
            }
        )
    }

    // --- Spending heatmap ---------------------------------------------------

    /** The most pixels the heatmap grid's bitmap may have: 200,000 in
     * ARGB_8888 is about 800 KB, about 1.6 pixels per dp at 4x4, inside
     * the binder's 1 MB limit. An update refused at that size is tried
     * once at [HEAT_PIXELS_SMALL] (about 400 KB) before going without. */
    private const val HEAT_PIXELS = 200_000
    private const val HEAT_PIXELS_SMALL = 100_000

    private val shortMonth = DateTimeFormatter.ofPattern("MMM", Locale.ENGLISH)
    private val fullMonth = DateTimeFormatter.ofPattern("MMMM", Locale.ENGLISH)

    /** [sp] text as dp at the user's font size (Android 14's nonlinear
     * scaling included). */
    private fun spDp(context: Context, sp: Float): Float {
        val dm = context.resources.displayMetrics
        return TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, dm) / dm.density
    }

    /** The side of one day's square in dp for a widget [widthDp] by
     * [heightDp]: seven across, and the weeks plus the weekday letters
     * (half a square) under the header and the total line. */
    private fun heatCellDp(context: Context, widthDp: Int, heightDp: Int, weeks: Int): Float {
        val above = maxOf(WidgetKit.lineDp(context, 13f), WidgetKit.lineDp(context, 12f)) +
            2 + WidgetKit.lineDp(context, 12f) + 6
        val roomW = (widthDp - 2 * PAD_H).toFloat()
        val roomH = heightDp - 2 * PAD_V - above
        return minOf(roomW / 7, roomH / (weeks + 0.5f))
    }

    /** The Spending heatmap: the choice picked for this widget (All
     * spending, a category or a tag) over this month's days, shaded as the
     * app shades them, each day with its date and, where the squares are
     * large enough for a legible amount, what was spent. The header and the
     * total are text views, so the widget still says something if the grid
     * bitmap is refused. A snapshot from an earlier month draws this month
     * with nothing spent yet. */
    private fun heatmap(
        context: Context,
        widthDp: Int,
        heightDp: Int,
        bitmaps: WidgetKit.Bitmaps,
        id: Int,
        data: JSONObject?,
        theme: WidgetTheme,
    ): RemoteViews {
        val block = data?.optJSONObject("heatmap")
        val choice = block?.let {
            HeatmapWidgetProvider.choiceIn(it, HeatmapWidgetProvider.selectionOf(context, id))
        }
        val views = base(
            context, R.layout.home_widget_heatmap, theme, id,
            QuickActions.OPEN_HEATMAP_PREFIX + (choice?.optString("id") ?: "")
        )
        views.setTextColor(R.id.hw_title, theme.text)
        views.setTextColor(R.id.hw_month, theme.textSecondary)
        views.setTextColor(R.id.hw_sub, theme.textSecondary)
        views.setTextColor(R.id.hw_empty, theme.textSecondary)
        if (block == null || choice == null) {
            showEmpty(views, context.getString(R.string.home_widget_empty))
            return views
        }
        showBody(views)
        val now = LocalDate.now()
        // Forward only: a snapshot from last month is this month at nothing.
        val stale = data.optInt("monthKey") < BudgetWidgetProvider.monthKeyNow()
        val spend = HashMap<Int, Double>()
        val tiles = HashMap<Int, String>()
        val days = if (stale) null else choice.optJSONArray("days")
        for (i in 0 until (days?.length() ?: 0)) {
            val d = days?.optJSONArray(i) ?: continue
            spend[d.optInt(0)] = d.optDouble(1, 0.0)
            tiles[d.optInt(0)] = d.optString(2)
        }
        val bills = HashSet<Int>()
        val billDays = if (stale) null else block.optJSONArray("bills")
        for (i in 0 until (billDays?.length() ?: 0)) {
            billDays?.optInt(i)?.takeIf { it >= now.dayOfMonth }?.let { bills.add(it) }
        }
        val label = choice.optString("label")
        val total = choice.optString("total").takeIf { !stale && it.isNotEmpty() }
            ?: context.getString(R.string.home_widget_heatmap_nothing)
        views.setTextViewText(R.id.hw_title, label)
        views.setTextViewText(R.id.hw_month, now.format(shortMonth))
        views.setTextViewText(R.id.hw_sub, total)

        val first = now.withDayOfMonth(1)
        val lead = first.dayOfWeek.value - 1
        val weeks = (lead + now.lengthOfMonth() + 6) / 7
        // One bitmap for both orientations: worked out for the smaller
        // square (whose text must stay legible) and drawn at the larger's
        // sharpness, so fitCenter shows the same grid in each. A square
        // under 20dp, too small for a readable date, leaves the grid out:
        // the header and the total stay.
        val cells = bitmaps.sizes.map { (w, h) -> heatCellDp(context, w, h, weeks) }
            .filter { it >= 20f }
        val cell = heatCellDp(context, widthDp, heightDp, weeks)
        if (cells.isEmpty() || cell < 20f) {
            views.setViewVisibility(R.id.hw_grid, View.GONE)
            return views
        }
        views.setViewVisibility(R.id.hw_grid, View.VISIBLE)
        // TalkBack would read a tag's "#" as "number", as in the app.
        views.setContentDescription(
            R.id.hw_grid,
            "${label.replaceFirst("# ", "tag ")} by day in ${now.format(fullMonth)}"
        )
        bitmaps.shrinkable = true
        bitmaps.get("heat") {
            heatGrid(
                context, cells.min(), cells.max(), now, lead, weeks,
                spend, tiles, bills, theme,
                if (bitmaps.small) HEAT_PIXELS_SMALL else HEAT_PIXELS
            )
        }?.let { views.setImageViewBitmap(R.id.hw_grid, it) }
        return views
    }

    /** The heatmap grid: the weekday letters, then a rounded square per
     * day, laid out for squares [cellDp] across (the smaller orientation's)
     * and drawn sharp enough for [largestDp]. Amounts show on every square
     * or none: only when the widest fits a square at 10sp or more, at the
     * user's font size, with the date and a bill dot above and below it. */
    private fun heatGrid(
        context: Context,
        cellDp: Float,
        largestDp: Float,
        now: LocalDate,
        lead: Int,
        weeks: Int,
        spend: Map<Int, Double>,
        tiles: Map<Int, String>,
        bills: Set<Int>,
        theme: WidgetTheme,
        pixels: Int,
    ): Bitmap {
        val wDp = 7 * cellDp
        val hDp = (weeks + 0.5f) * cellDp
        // Pixels per dp of this layout: the screen's (at most 2) at the
        // larger squares, within [pixels].
        val sharp = minOf(context.resources.displayMetrics.density, 2f) * largestDp / cellDp
        val s = minOf(sharp, kotlin.math.sqrt(pixels / (wDp * hDp)))
        val bmp = Bitmap.createBitmap(
            (wDp * s).toInt().coerceAtLeast(7), (hDp * s).toInt().coerceAtLeast(7),
            Bitmap.Config.ARGB_8888
        )
        val canvas = Canvas(bmp)
        // Measured in dp; drawn below at s pixels per dp.
        val gap = maxOf(1f, cellDp * 0.04f)
        val inner = cellDp - 4 * gap
        val dot = 4f
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
        fun use(sizeDp: Float, bold: Boolean) {
            text.textSize = sizeDp * s
            text.typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        }
        fun lineDp(sizeDp: Float, bold: Boolean): Float {
            use(sizeDp, bold)
            return text.fontMetrics.let { it.descent - it.ascent } / s
        }
        fun widthDp(t: String, sizeDp: Float, bold: Boolean): Float {
            use(sizeDp, bold)
            return text.measureText(t) / s
        }
        val sp10 = spDp(context, 10f)
        val sp11 = spDp(context, 11f)
        // The widest amount at 10sp sets the size for every square, up to
        // 11sp; under 10sp, or with no room for the date over it (and a
        // bill dot under it, where a day has both), no square shows its
        // amount.
        val widest = tiles.values.maxOfOrNull { widthDp(it, sp10, false) } ?: 0f
        val amountDp = if (widest == 0f) 0f else minOf(sp11, sp10 * inner / widest)
        val dateDp = minOf(sp11, sp11 * inner / widthDp("30", sp11, true))
        val dotRoom = if (tiles.keys.any { it in bills }) 1 + dot else 0f
        val amounts = widest > 0f && amountDp >= sp10 &&
            lineDp(dateDp, true) + lineDp(amountDp, false) + dotRoom <= inner
        // Dates only: as large as fits beside a bill dot, up to 12sp.
        val dateOnlyDp = if (amounts) dateDp else {
            val wide = spDp(context, 12f) * inner / widthDp("30", spDp(context, 12f), true)
            val tall = spDp(context, 12f) * (inner - 1 - dot) / lineDp(spDp(context, 12f), true)
            minOf(spDp(context, 12f), wide, tall)
        }

        // The weekday letters, Monday first, in the top half square.
        use(minOf(sp11, cellDp * 0.36f), false)
        text.color = theme.textSecondary
        val letterBase = cellDp * 0.25f * s - (text.ascent() + text.descent()) / 2
        for ((i, l) in listOf("M", "T", "W", "T", "F", "S", "S").withIndex()) {
            canvas.drawText(l, (i + 0.5f) * cellDp * s, letterBase, text)
        }

        val maxDay = spend.values.maxOrNull() ?: 0.0
        val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
        val radius = cellDp * 0.2f * s
        val today = now.dayOfMonth
        for (day in 1..now.lengthOfMonth()) {
            val idx = lead + day - 1
            val x = (idx % 7) * cellDp
            val y = 0.5f * cellDp + (idx / 7) * cellDp
            val v = spend[day] ?: 0.0
            val hot = v > 0
            val intensity = if (maxDay > 0) (v / maxDay).coerceIn(0.0, 1.0).toFloat() else 0f
            // As the app: neutral with nothing spent, deepening toward the
            // error colour with the day's share of the biggest day; the text
            // flips to black or white once the fill is strong.
            val color = if (hot) blend(theme.heatCell, theme.heatHot, 0.25f + 0.75f * intensity)
            else theme.heatCell
            val ink = when {
                !hot -> theme.textSecondary
                intensity >= 0.35f ->
                    if (android.graphics.Color.luminance(color) > 0.179f) android.graphics.Color.BLACK
                    else android.graphics.Color.WHITE
                else -> theme.text
            }
            // A day still to come with nothing on it is an outline only;
            // today has the accent's outline.
            val outlined = day > today && !hot
            val stroke = when {
                day == today -> 1.5f
                outlined -> 1f
                else -> 0f
            }
            val r = RectF(
                (x + gap + stroke / 2) * s, (y + gap + stroke / 2) * s,
                (x + cellDp - gap - stroke / 2) * s, (y + cellDp - gap - stroke / 2) * s
            )
            if (!outlined) {
                fill.color = color
                canvas.drawRoundRect(r, radius, radius, fill)
            }
            if (stroke > 0f) {
                line.strokeWidth = stroke * s
                line.color = if (day == today) theme.accent else theme.track
                canvas.drawRoundRect(r, radius, radius, line)
            }
            val amount = if (amounts) tiles[day] else null
            val bill = day in bills
            val dateH = lineDp(dateOnlyDp, hot)
            val amountH = if (amount != null) lineDp(amountDp, false) else 0f
            var top = y + (cellDp - dateH - amountH - if (bill) 1 + dot else 0f) / 2
            text.color = ink
            use(dateOnlyDp, hot)
            val cx = (x + cellDp / 2) * s
            canvas.drawText("$day", cx, top * s - text.ascent(), text)
            top += dateH
            if (amount != null) {
                use(amountDp, false)
                canvas.drawText(amount, cx, top * s - text.ascent(), text)
                top += amountH
            }
            if (bill) {
                fill.color = ink
                canvas.drawCircle(cx, (top + 1 + dot / 2) * s, dot / 2 * s, fill)
            }
        }
        return bmp
    }

    /** [a] moved toward [b] by [t] in each channel, as Flutter's Color.lerp. */
    private fun blend(a: Int, b: Int, t: Float): Int {
        fun ch(shift: Int): Int {
            val x = (a shr shift) and 0xFF
            val y = (b shr shift) and 0xFF
            return Math.round(x + (y - x) * t).coerceIn(0, 255) shl shift
        }
        return ch(24) or ch(16) or ch(8) or ch(0)
    }

    // --- Search bar ---------------------------------------------------------

    /** A search field that opens the search screen, and an Add button at its
     * end. It shows nothing from the snapshot, so it draws the same before
     * the app has ever run. */
    private fun search(context: Context, id: Int, theme: WidgetTheme): RemoteViews {
        val views = base(context, R.layout.home_widget_search, theme, id, QuickActions.OPEN_SEARCH)
        views.setOnClickPendingIntent(R.id.hw_open, openApp(context, id, QuickActions.OPEN_SEARCH))
        views.setInt(R.id.hw_search_icon, "setColorFilter", theme.textSecondary)
        views.setTextColor(R.id.hw_hint, theme.textSecondary)
        views.setInt(R.id.hw_add_icon, "setColorFilter", theme.accent)
        views.setOnClickPendingIntent(
            R.id.hw_add,
            openApp(context, id, QuickActions.ADD_EXPENSE, PURPOSE_ADD)
        )
        return views
    }

    /** One bar per entry of [values], scaled to the largest, in the
     * money-out red; an entry with nothing (zero or null) is a 2dp stub on
     * the track. [labels] sit under the bars, the one at [bold] in bold.
     * Drawn at the width the strip has, 24dp tall, at most 2 pixels per dp
     * and 1200 pixels wide, as [paceBar] is. */
    private fun strip(
        context: Context,
        widgetW: Int,
        values: List<Double?>,
        labels: List<String>,
        bold: Int,
        theme: WidgetTheme,
    ): Bitmap {
        val density = minOf(context.resources.displayMetrics.density, 2f)
        val w = ((widgetW - 2 * PAD_H) * density).toInt().coerceIn(64, 1200)
        val h = (24 * density).toInt().coerceAtLeast(16)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = theme.textSecondary
            textAlign = Paint.Align.CENTER
            textSize = 9 * density
        }
        // The labels take the bottom 11dp; the bars stand on the line above.
        val floor = h - 11 * density
        val n = values.size
        val gap = 4 * density
        val barW = (w - gap * (n - 1)) / n
        val largest = values.maxOf { it ?: 0.0 }
        val r = minOf(2 * density, barW / 2)
        for (i in 0 until n) {
            val x = i * (barW + gap)
            val v = values[i] ?: 0.0
            if (v > 0 && largest > 0) {
                // A small amount stays visible beside a big one.
                val barH = (floor * (v / largest).coerceIn(0.06, 1.0)).toFloat()
                paint.color = theme.over
                canvas.drawRoundRect(RectF(x, floor - barH, x + barW, floor), r, r, paint)
            } else {
                paint.color = theme.track
                canvas.drawRect(x, floor - 2 * density, x + barW, floor, paint)
            }
            text.typeface = if (i == bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
            labels.getOrNull(i)?.let {
                canvas.drawText(it, x + barW / 2, h - text.descent(), text)
            }
        }
        return bmp
    }
}

/** Month pace (4x2): spent so far against the cap or a usual month. */
class MonthPaceWidgetProvider : HomeWidgetProviderBase()

/** Upcoming (4x2): the next three bills or income due. */
class UpcomingWidgetProvider : HomeWidgetProviderBase()

/** Today and Add (4x1): today's spend and an Add expense button. */
class TodayAddWidgetProvider : HomeWidgetProviderBase()

/** Spending split (4x2): this month's spend by category, as a donut. */
class SpendingSplitWidgetProvider : HomeWidgetProviderBase()

/** Budgets list (4x2): every budget's left or over, from the budget
 * snapshot. */
class BudgetsListWidgetProvider : HomeWidgetProviderBase()

/** Recent (4x2): the newest four transactions and the review count. */
class RecentWidgetProvider : HomeWidgetProviderBase()

/** Quick actions (4x1): Expense, Income and Import SMS buttons. */
class QuickActionsWidgetProvider : HomeWidgetProviderBase()

/** Big bills (4x2): the monthly figure to set aside for quarterly,
 * half-yearly and yearly bills, a 12-month strip and the next bill. */
class BigBillsWidgetProvider : HomeWidgetProviderBase()

/** Big bills (compact, 4x1): the monthly figure and the next bill. */
class BigBillsCompactWidgetProvider : HomeWidgetProviderBase()

/** This week (4x2): spent so far against the usual week, a bar per day. */
class ThisWeekWidgetProvider : HomeWidgetProviderBase()

/** This week (compact, 4x1): spent so far against usual, as one bar. */
class ThisWeekCompactWidgetProvider : HomeWidgetProviderBase()

/** Accounts (4x2): spent and left on the accounts picked for this widget
 * in its setup screen ([AccountsWidgetConfigActivity]). */
class AccountsWidgetProvider : HomeWidgetProviderBase() {
    companion object {
        /** Native-only state: which accounts each widget instance shows. */
        private const val PREFS = "accounts_widget_prefs"
        private const val KEY_PREFIX = "accounts_"

        /** Stores [accountIds] for [appWidgetId], comma-joined. */
        fun saveSelection(context: Context, appWidgetId: Int, accountIds: List<String>) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString("$KEY_PREFIX$appWidgetId", accountIds.joinToString(","))
                .apply()
        }

        /** The ids picked for [appWidgetId]; empty when none are. */
        fun selectionOf(context: Context, appWidgetId: Int): List<String> =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString("$KEY_PREFIX$appWidgetId", null)
                ?.split(",")
                ?.filter { it.isNotEmpty() }
                ?: emptyList()
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        for (id in appWidgetIds) prefs.remove("$KEY_PREFIX$id")
        prefs.apply()
    }
}

/** Payments to check (4x2): the rows an import counted with a guessed
 * category or as To sort, with Keep on guessed ones. */
class PaymentsToCheckWidgetProvider : HomeWidgetProviderBase()

/** Expected balance (4x2): the Ahead tab's next 31 days, the balance on
 * the last day and the lowest, over the balance line. */
class ExpectedBalanceWidgetProvider : HomeWidgetProviderBase()

/** Expected balance (compact, 2x1): the lowest balance in the next 31 days
 * and its day. */
class ExpectedBalanceCompactWidgetProvider : HomeWidgetProviderBase()

/** Search bar (4x1): opens the search screen, with an Add expense button. */
class SearchBarWidgetProvider : HomeWidgetProviderBase()

/** Card cycle and rewards (4x2): the credit card picked for this widget in
 * its setup screen ([CardWidgetConfigActivity]). */
class CardCycleWidgetProvider : HomeWidgetProviderBase() {
    companion object {
        /** Native-only state: which card each widget instance shows. */
        private const val PREFS = "card_widget_prefs"
        private const val KEY_PREFIX = "card_"

        /** Stores [cardId] for [appWidgetId]. */
        fun saveSelection(context: Context, appWidgetId: Int, cardId: String) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString("$KEY_PREFIX$appWidgetId", cardId)
                .apply()
        }

        /** The card id picked for [appWidgetId]; null when none is. */
        fun selectionOf(context: Context, appWidgetId: Int): String? =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString("$KEY_PREFIX$appWidgetId", null)
                ?.ifEmpty { null }
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        for (id in appWidgetIds) prefs.remove("$KEY_PREFIX$id")
        prefs.apply()
    }
}

/** Trip budget (4x2): a running trip's spend, today's share and a bar per
 * day, or the next trip. */
class TripBudgetWidgetProvider : HomeWidgetProviderBase()

/** Cash in hand (2x1): the Cash accounts' total; the tap opens Count cash. */
class CashInHandWidgetProvider : HomeWidgetProviderBase()

/** Subscriptions (4x2): the monthly cost and the next three renewals. */
class SubscriptionsWidgetProvider : HomeWidgetProviderBase()

/** Who owes you (2x2): the total owed back, what the user owes and the people
 * who owe most. */
class WhoOwesYouWidgetProvider : HomeWidgetProviderBase()

/** Cashbacks (4x2): what each credit card with rewards earned this cycle,
 * in a list that scrolls, and their total. */
class CashbacksWidgetProvider : HomeWidgetProviderBase()

/** Spending heatmap (4x4, resizable): this month by day for the choice
 * picked for this widget in its setup screen ([HeatmapWidgetConfigActivity]):
 * All spending, a category or a tag. */
class HeatmapWidgetProvider : HomeWidgetProviderBase() {
    companion object {
        /** Native-only state: which choice each widget instance shows, as
         * the snapshot's `id` ('' for All spending). */
        private const val PREFS = "heatmap_widget_prefs"
        private const val KEY_PREFIX = "heatmap_"

        /** Stores [choiceId] for [appWidgetId]. */
        fun saveSelection(context: Context, appWidgetId: Int, choiceId: String) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString("$KEY_PREFIX$appWidgetId", choiceId)
                .apply()
        }

        /** The choice picked for [appWidgetId]; null when none is. */
        fun selectionOf(context: Context, appWidgetId: Int): String? =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString("$KEY_PREFIX$appWidgetId", null)

        /** The snapshot heatmap [block]'s choices in the app's picker
         * order: All spending, then "Categories" and "Tags" with their
         * entries (a section only with entries). */
        fun sections(block: JSONObject?): List<Pair<String?, List<JSONObject>>> {
            fun list(key: String) = block?.optJSONArray(key)?.let { arr ->
                (0 until arr.length()).mapNotNull { arr.optJSONObject(it) }
            } ?: emptyList()
            val all = block?.optJSONObject("all")
                ?: JSONObject().put("id", "").put("label", "All spending")
            return listOf(
                null to listOf(all),
                "Categories" to list("categories"),
                "Tags" to list("tags"),
            ).filter { it.second.isNotEmpty() }
        }

        /** [stored]'s choice in [block], or All spending when it is no
         * longer offered (a category gone or now a transfer, a tag no
         * counted row carries), as the app's heatmapChoice falls back. */
        fun choiceIn(block: JSONObject, stored: String?): JSONObject? {
            val all = sections(block).flatMap { it.second }
            return all.firstOrNull { it.optString("id") == (stored ?: "") }
                ?: block.optJSONObject("all")
        }
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        for (id in appWidgetIds) prefs.remove("$KEY_PREFIX$id")
        prefs.apply()
    }
}

/** Keep on a Payments to check widget row. Queues the row's payload under
 * [HomeWidgets.KEPT_KEY], cancels its payment-to-check note and redraws the
 * widget without the row. The app applies the queue on its next open,
 * resume or background run (ImportChecks.applyKept). Not exported, so no
 * other app can confirm a guess. */
class CheckKeepReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val payload = intent.getStringExtra(HomeWidgets.EXTRA_KEEP)
        if (payload.isNullOrEmpty()) return
        HomeWidgets.queueKeep(context, payload)
        val noteId = intent.getIntExtra(HomeWidgets.EXTRA_NOTE, 0)
        if (noteId != 0) {
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)
                ?.cancel(noteId)
        }
        val app = context.applicationContext
        WidgetKit.inBackground(goAsync()) {
            HomeWidgets.refresh(app, PaymentsToCheckWidgetProvider::class.java)
        }
    }
}

/** One picker entry per subclass; [HomeWidgets.render] picks the layout.
 * Draws off the main thread ([WidgetKit.inBackground]); the broadcast stays
 * open until the widgets are drawn. */
abstract class HomeWidgetProviderBase : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val app = context.applicationContext
        WidgetKit.inBackground(goAsync()) {
            for (id in ids) HomeWidgets.render(app, manager, id)
        }
    }

    /** A resize changes the rows that fit, the pace bar's width and the
     * donut's size. */
    override fun onAppWidgetOptionsChanged(
        context: Context,
        manager: AppWidgetManager,
        id: Int,
        newOptions: Bundle,
    ) {
        val app = context.applicationContext
        WidgetKit.inBackground(goAsync()) { HomeWidgets.render(app, manager, id) }
    }
}
