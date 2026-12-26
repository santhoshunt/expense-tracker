package com.fabletest.expense_tracker

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.time.LocalDate
import java.time.format.TextStyle
import java.util.Locale

/**
 * Home-screen budget widget. Pure display: the Flutter side computes every
 * figure and writes a per-budget snapshot into FlutterSharedPreferences
 * (`flutter.budget_widget_data_v1`, see budget_widget_service.dart); this
 * provider only picks the entry the widget instance was configured for and
 * renders it. Figures refresh whenever the app runs (there is no background
 * service, the same model as budget alerts), so the widget states its month
 * and last-updated date, and tapping it opens the app.
 */
open class BudgetWidgetProvider : AppWidgetProvider() {
    companion object {
        /** Native-only state: which budget each widget instance shows. */
        private const val PREFS = "budget_widget_prefs"
        private const val KEY_PREFIX = "budget_"

        /** Snapshot written by the Dart side (shared_preferences adds the
         * `flutter.` prefix and stores everything in this one file). */
        const val DATA_KEY = "flutter.budget_widget_data_v1"

        /** The overall monthly cap's snapshot id (kOverallBudgetWidgetId). */
        const val OVERALL_ID = "_overall"

        fun saveSelection(context: Context, appWidgetId: Int, budgetId: String) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString("$KEY_PREFIX$appWidgetId", budgetId).apply()
        }

        /** Whichever launcher entry is currently enabled: MainActivity or
         * one of the icon aliases. */
        fun launchIntent(context: Context): Intent =
            context.packageManager.getLaunchIntentForPackage(context.packageName)
                ?: Intent(context, MainActivity::class.java)

        fun selectionOf(context: Context, appWidgetId: Int): String? =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString("$KEY_PREFIX$appWidgetId", null)

        /** Today's month as the snapshots key it: year * 12 + month, a
         * plain number no device language can change. */
        fun monthKeyNow(): Int {
            val now = LocalDate.now()
            return now.year * 12 + now.monthValue
        }

        /** Today's month name, as the snapshot's monthName spells it. */
        fun monthNameNow(): String =
            LocalDate.now().month.getDisplayName(TextStyle.FULL, Locale.ENGLISH)

        /** Whether [entry] is a monthly budget written in a month that has
         * ended: as far as the snapshot knows, nothing is spent in the new
         * one yet. Trips, and entries from before v2.4.4, carry no
         * monthKey and draw as written. Forward only: a clock moved back
         * into an earlier month leaves the figures as written. */
        fun pastMonth(entry: JSONObject): Boolean =
            entry.has("monthKey") && entry.optInt("monthKey") < monthKeyNow()

        /** Re-renders every widget drawn from the budget snapshot: both
         * budget variants and Budgets list. Called when the Dart side has
         * written a fresh snapshot (SmsBridge's updateBudgetWidgets). */
        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val providers = listOf(
                BudgetWidgetProvider::class.java,
                BudgetWidgetDetailedProvider::class.java,
            )
            for (cls in providers) {
                val ids = manager.getAppWidgetIds(ComponentName(context, cls))
                for (id in ids) render(context, manager, id)
            }
            HomeWidgets.refresh(context, BudgetsListWidgetProvider::class.java)
        }

        fun render(context: Context, manager: AppWidgetManager, appWidgetId: Int) {
            // The system calls this from the widget broadcast, where an
            // escaping exception kills the whole app process: a widget that
            // cannot draw keeps its last picture instead.
            try {
                // Only the two budget widgets: the receiver is exported and
                // any app may send it an update naming this app's other
                // widgets, which must keep their own layouts. No info at all
                // still draws compact: a launcher can report none just after
                // the widget is placed, and a forged id names another widget,
                // whose info is there.
                val provider = manager.getAppWidgetInfo(appWidgetId)?.provider?.className
                if (provider != null &&
                    provider != BudgetWidgetProvider::class.java.name &&
                    provider != BudgetWidgetDetailedProvider::class.java.name
                ) return
                val detailed = provider == BudgetWidgetDetailedProvider::class.java.name
                synchronized(WidgetKit.drawLock) {
                    WidgetKit.update(
                        context, manager, appWidgetId, 250, if (detailed) 110 else 48,
                        // With no provider known yet, a widget just placed.
                        LookWidgets.builder(
                            context, provider ?: BudgetWidgetProvider::class.java.name, appWidgetId
                        ) ?: { _, h, bitmaps -> build(context, appWidgetId, detailed, h, bitmaps) }
                    )
                }
            } catch (_: Exception) {
                // Drawn again on the next snapshot.
            }
        }

        /** The tap of widget [appWidgetId] showing [selected]: the budget it
         * shows, which is the overall cap's card or the Budgets list for one
         * of the user's own. The LAUNCH intent, not an explicit MainActivity
         * one: the alternate-icon feature disables .MainActivity in favour of
         * an alias, and starting a disabled component silently does nothing.
         * One request code per widget, so two widgets never share an intent. */
        internal fun open(context: Context, appWidgetId: Int, selected: String?): PendingIntent {
            val action = if (selected == null || selected == OVERALL_ID) {
                QuickActions.OPEN_BUDGET
            } else {
                QuickActions.OPEN_BUDGETS
            }
            return PendingIntent.getActivity(
                context,
                HomeWidgets.requestCode(appWidgetId, HomeWidgets.PURPOSE_BUDGET),
                QuickActions.intent(context, action) ?: launchIntent(context),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        /** [detailed]: which picker entry this instance came from decides
         * the layout. Compact (4x1) is the ring and two lines; detailed
         * (4x2) adds a larger ring and the updated line. [heightDp] is the
         * height it is drawn at: a line that does not fit hides. */
        private fun build(
            context: Context,
            appWidgetId: Int,
            detailed: Boolean,
            heightDp: Int,
            bitmaps: WidgetKit.Bitmaps,
        ): RemoteViews {
            val views = RemoteViews(
                context.packageName,
                if (detailed) R.layout.budget_widget_detailed
                else R.layout.budget_widget
            )
            val theme = WidgetTheme.read(context)
            WidgetKit.applyCard(views, theme)
            views.setTextColor(R.id.widget_empty, theme.textSecondary)

            val selected = selectionOf(context, appWidgetId)
            val entry = findEntry(context, selected)
            views.setOnClickPendingIntent(R.id.hw_root, open(context, appWidgetId, selected))
            if (entry == null) {
                // Never configured, budget deleted, or the app hasn't written
                // a snapshot yet.
                views.setViewVisibility(R.id.widget_body, View.GONE)
                views.setViewVisibility(R.id.widget_empty, View.VISIBLE)
                return views
            }

            // A monthly budget from a month that has ended: the new month
            // draws as nothing spent yet, the whole limit left, until the
            // app sends its figures (as Month pace does).
            val past = pastMonth(entry)
            val spent = if (past) 0.0 else entry.optDouble("spent", 0.0)
            val limit = entry.optDouble("limit", 0.0)
            // The text keeps counting past 100 ("110%"); only the ring stops
            // full, like the in-app budget ring.
            val pct =
                if (limit <= 0) 0 else ((spent / limit) * 100).toInt().coerceAtLeast(0)
            val over = !past && entry.optBoolean("over", spent > limit)
            val color = theme.ringColor(pct)

            views.setViewVisibility(R.id.widget_body, View.VISIBLE)
            views.setViewVisibility(R.id.widget_empty, View.GONE)
            // The same ring in both orientations: drawn and sent once.
            bitmaps.get("ring") {
                if (detailed) WidgetKit.ring(context, 64, 6f, pct, color, theme.track)
                else WidgetKit.ring(context, 36, 4f, pct, color, theme.track)
            }?.let { views.setImageViewBitmap(R.id.widget_ring, it) }
            views.setImageViewResource(
                R.id.widget_icon,
                WidgetKit.icon(entry.optString("icon", "wallet"))
            )
            views.setInt(R.id.widget_icon, "setColorFilter", theme.textSecondary)

            views.setTextViewText(R.id.widget_name, entry.optString("name"))
            views.setTextColor(
                R.id.widget_name,
                if (detailed) theme.textSecondary else theme.text
            )
            // Older snapshots carry statusLabel only.
            val left = if (past) "${entry.optString("limitLabel")} left"
            else entry.optString("leftLabel").ifEmpty { entry.optString("statusLabel") }
            views.setTextViewText(R.id.widget_left, left)
            views.setTextColor(R.id.widget_left, if (over) theme.over else theme.text)

            val month = if (past) monthNameNow()
            else entry.optString("monthName").ifEmpty { entry.optString("monthLabel") }
            val spentLabel = if (past) WidgetKit.rupees(0.0) else entry.optString("spentLabel")
            views.setTextViewText(
                R.id.widget_amounts,
                "$spentLabel of ${entry.optString("limitLabel")} · $pct% · $month"
            )
            views.setTextColor(R.id.widget_amounts, theme.textSecondary)
            // The lines under the name hide, last first, where the height
            // (less the card's padding: 4dp above and below in compact, 10dp
            // in detailed) cannot hold them, so large text never clips.
            if (detailed) {
                val room = heightDp - 20f
                val core = WidgetKit.lineDp(context, 13f) + WidgetKit.lineDp(context, 20f)
                val amounts = 2 + WidgetKit.lineDp(context, 12f)
                val meta = WidgetKit.lineDp(context, 11f)
                views.setViewVisibility(
                    R.id.widget_amounts,
                    if (core + amounts <= room) View.VISIBLE else View.GONE
                )
                // No "updated" date beside a new month's figures: that date
                // is last month's, so the line waits for the app's next sync.
                views.setViewVisibility(
                    R.id.widget_meta,
                    if (!past && core + amounts + meta <= room) View.VISIBLE else View.GONE
                )
            } else {
                val room = heightDp - 8f
                val two = WidgetKit.lineDp(context, 14f) + WidgetKit.lineDp(context, 12f)
                views.setViewVisibility(
                    R.id.widget_amounts,
                    if (two <= room) View.VISIBLE else View.GONE
                )
            }
            if (detailed) {
                // This view exists only in the detailed layout: RemoteViews
                // fails to apply when told to fill an id the layout lacks.
                val updated = entry.optString("updatedShort").ifEmpty {
                    entry.optString("updatedLabel")
                }
                views.setTextViewText(R.id.widget_meta, "updated $updated")
                views.setTextColor(R.id.widget_meta, theme.textSecondary)
            }
            return views
        }

        private fun findEntry(context: Context, budgetId: String?): JSONObject? {
            if (budgetId == null) return null
            val list = WidgetKit.readArray(context, DATA_KEY) ?: return null
            return (0 until list.length())
                .mapNotNull { list.optJSONObject(it) }
                .firstOrNull { it.optString("id") == budgetId }
        }
    }

    /** Off the main thread ([WidgetKit.inBackground]); the broadcast stays
     * open until the widgets are drawn. */
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        val app = context.applicationContext
        WidgetKit.inBackground(goAsync()) {
            for (id in appWidgetIds) render(app, appWidgetManager, id)
        }
    }

    /** A resize changes which lines fit. */
    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        val app = context.applicationContext
        WidgetKit.inBackground(goAsync()) { render(app, appWidgetManager, appWidgetId) }
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        for (id in appWidgetIds) prefs.remove("$KEY_PREFIX$id")
        prefs.apply()
    }
}
