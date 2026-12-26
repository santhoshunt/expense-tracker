package com.fabletest.expense_tracker

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/**
 * Per-instance setup for the Spending heatmap widget: shown by the launcher
 * when the widget is added and again from its long-press menu
 * (reconfigurable, from Android 12). Lists what the app's heatmap pill
 * offers, from the shared snapshot (home_widgets_service.dart): All
 * spending, then the categories and the tags. A tap stores that choice's
 * id as the snapshot spells it for this appWidgetId, renders the widget
 * once and finishes. Built in code in the app's own colours, as
 * [CardWidgetConfigActivity] is.
 */
class HeatmapWidgetConfigActivity : Activity() {
    private var appWidgetId = AppWidgetManager.INVALID_APPWIDGET_ID

    /** The app's colours (not Activity.getTheme, the window theme). */
    private lateinit var colors: WidgetTheme

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        appWidgetId = intent?.extras?.getInt(
            AppWidgetManager.EXTRA_APPWIDGET_ID,
            AppWidgetManager.INVALID_APPWIDGET_ID
        ) ?: AppWidgetManager.INVALID_APPWIDGET_ID

        // Android contract: cancelled until a choice is picked, so backing
        // out aborts the widget add. A reconfigure the user backs out of
        // keeps the widget as it was.
        setResult(RESULT_CANCELED)
        if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) {
            finish()
            return
        }
        colors = WidgetLook.setupTheme(this)
        val data = WidgetKit.readObject(this, HomeWidgets.DATA_KEY)
        val block = data?.optJSONObject("heatmap")
        // A choice no longer offered shows as All spending, as the widget.
        val current = block?.let {
            HeatmapWidgetProvider.choiceIn(it, HeatmapWidgetProvider.selectionOf(this, appWidgetId))
        }?.optString("id") ?: HeatmapWidgetProvider.selectionOf(this, appWidgetId)
        // Last month's totals say nothing about this month.
        val stale = data == null || data.optInt("monthKey") < BudgetWidgetProvider.monthKeyNow()

        val list = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(20), dp(20), dp(28))
        }
        list.addView(
            TextView(this).apply {
                text = "Spending heatmap widget"
                setTextColor(colors.textSecondary)
                setTypeface(typeface, Typeface.BOLD)
                letterSpacing = 0.09f
                isAllCaps = true
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                setPadding(dp(2), 0, 0, dp(6))
            }
        )
        list.addView(
            TextView(this).apply {
                text = "Show on the heatmap"
                setTextColor(colors.text)
                setTypeface(typeface, Typeface.BOLD)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
                setPadding(0, 0, 0, dp(20))
            }
        )

        for ((header, choices) in HeatmapWidgetProvider.sections(block)) {
            if (header != null) {
                list.addView(
                    TextView(this).apply {
                        text = header
                        setTextColor(colors.textSecondary)
                        setTypeface(typeface, Typeface.BOLD)
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                        setPadding(dp(2), dp(10), 0, dp(8))
                    }
                )
            }
            for (c in choices) {
                val id = c.optString("id")
                val on = id == (current ?: "")
                val total = c.optString("total").takeIf { !stale && it.isNotEmpty() }
                    ?: getString(R.string.home_widget_heatmap_nothing)
                list.addView(
                    row().apply {
                        setTextColor(colors.text)
                        text = "${c.optString("label")}\n" +
                            "$total this month" + if (on) " · on this widget" else ""
                        // The choice on this widget now is outlined in the
                        // accent; the text stays on the card fill.
                        background = ripple(
                            colors.cardFill,
                            if (on) colors.accent else colors.border
                        )
                        setOnClickListener { save(id) }
                    }
                )
            }
        }

        setContentView(
            ScrollView(this).apply {
                setBackgroundColor(colors.bg)
                // Keeps the header out from under the status bar: Android
                // 15 draws edge-to-edge by default.
                fitsSystemWindows = true
                addView(list)
            }
        )
        // Dark status bar icons over a light page, so they stay readable.
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            Color.luminance(colors.bg) > 0.5f
        ) {
            window.decorView.systemUiVisibility =
                window.decorView.systemUiVisibility or
                    View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
        }
    }

    private fun row(): TextView = TextView(this).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        setLineSpacing(0f, 1.2f)
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(16), dp(15), dp(16), dp(15))
        val lp = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        )
        lp.bottomMargin = dp(10)
        layoutParams = lp
    }

    /** The app's card: 16dp corners, the fill, and a 1dp line when given. */
    private fun shape(fill: Int, line: Int?) = GradientDrawable().apply {
        cornerRadius = dp(16).toFloat()
        setColor(fill)
        if (line != null) setStroke(dp(1).coerceAtLeast(1), line)
    }

    private fun ripple(fill: Int, line: Int?) = RippleDrawable(
        // The text colour at 20%: a press shows on light and dark cards.
        ColorStateList.valueOf(
            Color.argb(
                0x33,
                Color.red(colors.text),
                Color.green(colors.text),
                Color.blue(colors.text)
            )
        ),
        shape(fill, line),
        null
    )

    /** Stores [choiceId] for this widget, draws it once and finishes. */
    private fun save(choiceId: String) {
        HeatmapWidgetProvider.saveSelection(this, appWidgetId, choiceId)
        HomeWidgets.render(this, AppWidgetManager.getInstance(this), appWidgetId)
        setResult(
            RESULT_OK,
            android.content.Intent()
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId)
        )
        finish()
    }

    private fun dp(v: Int): Int =
        (v * resources.displayMetrics.density).toInt()
}
