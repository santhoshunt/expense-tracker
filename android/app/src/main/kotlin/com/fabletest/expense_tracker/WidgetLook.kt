package com.fabletest.expense_tracker

import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.widget.RemoteViews
import org.json.JSONObject

/** A colour in light mode and in dark. */
class Tone(val day: Int, val night: Int) {
    constructor(both: Int) : this(both, both)
}

/**
 * How the widgets draw, and the New widgets' colours, as widget_look.dart
 * writes them. The skin is one of three words. The colours come as one set
 * for light and one for dark, so a widget follows the phone's dark mode with
 * the app closed (see [tint]).
 */
class WidgetLook private constructor(
    val skin: Skin,
    private val json: JSONObject?,
    private val nightNow: Boolean,
) {
    enum class Skin { CLASSIC, MAP, SPACE }

    val space = skin == Skin.SPACE

    private val mode = json?.optString("mode", "system") ?: "system"
    private val light = json?.optJSONObject("light")
    private val dark = json?.optJSONObject("dark")

    /** [key]'s colours for the theme set in the app; the defaults are the
     * New look's own, for a widget placed before the app has run. */
    private fun tone(key: String, day: Long, night: Long): Tone {
        val d = (light?.optLong(key, day) ?: day).toInt()
        val n = (dark?.optLong(key, night) ?: night).toInt()
        return when (mode) {
            "light" -> Tone(d)
            "dark" -> Tone(n)
            else -> Tone(d, n)
        }
    }

    val bg = tone("bg", 0xFFFFFFFF, 0xFF0F0F10)

    /** Quiet buttons, empty days and plain blocks. */
    val panel = tone("panel", 0xFFF0F0EE, 0xFF1F1F21)
    val ink = tone("ink", 0xFF141414, 0xFFFBFBFA)
    val mute = tone("mute", 0xFF51514F, 0xFFBDBDBA)
    val line = tone("line", 0xFF8B8B88, 0xFF5C5C5A)

    /** Money out, over a budget, below zero. */
    val out = tone("out", 0xFFA62A17, 0xFFFF9A86)
    val income = tone("income", 0xFF0A6847, 0xFF74DEB0)

    /** The main button and the words on it. */
    val main = tone("main", 0xFF141414, 0xFFFBFBFA)
    val onMain = tone("onMain", 0xFFFFFFFF, 0xFF0F0F10)

    /** Bars and columns that stand for no category. */
    val bar = tone("bar", 0xFFA7A5FF, 0xFFA7A5FF)

    fun money(kind: String?) = when (kind) {
        "in" -> income
        "out" -> out
        else -> ink
    }

    /** Sets a colour through [method]. From Android 12 the launcher picks
     * the light or the dark one itself, whenever it draws; before that it is
     * picked here and follows at the next redraw. */
    private fun set(views: RemoteViews, id: Int, method: String, tone: Tone) {
        if (tone.day != tone.night && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            views.setColorInt(id, method, tone.day, tone.night)
        } else {
            views.setInt(id, method, if (nightNow) tone.night else tone.day)
        }
    }

    fun tint(views: RemoteViews, id: Int, tone: Tone) = set(views, id, "setColorFilter", tone)

    fun ink(views: RemoteViews, id: Int, tone: Tone) = set(views, id, "setTextColor", tone)

    /** Today's colours for the setup screens, which draw once in the app's
     * own window. */
    fun forSetup(): WidgetTheme {
        fun now(t: Tone) = if (nightNow) t.night else t.day
        return WidgetTheme(
            JSONObject()
                .put("surface", now(panel)).put("cardFill", now(panel)).put("bg", now(bg))
                .put("text", now(ink)).put("textSecondary", now(mute))
                .put("accent", now(main)).put("onAccent", now(onMain))
        )
    }

    companion object {
        const val KEY = "flutter.widget_look_v1"

        fun read(context: Context): WidgetLook {
            val stored = WidgetKit.readObject(context, KEY)
            val night = context.resources.configuration.uiMode and
                Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
            val skin = when {
                stored != null -> when (stored.optString("skin")) {
                    "classic" -> Skin.CLASSIC
                    "space" -> Skin.SPACE
                    // A word this version does not know is still not Classic.
                    else -> Skin.MAP
                }
                // Written by a version without the New widgets: they stay as
                // they are until the app runs again.
                WidgetKit.has(context, WidgetKit.THEME_KEY) ||
                    WidgetKit.has(context, HomeWidgets.DATA_KEY) -> Skin.CLASSIC
                // The app has never run: New, as it will be.
                else -> Skin.MAP
            }
            return WidgetLook(skin, stored, night)
        }

        /** The setup screens' colours: the New look's where it is on. */
        fun setupTheme(context: Context): WidgetTheme {
            val look = read(context)
            return if (look.skin == Skin.CLASSIC) WidgetTheme.read(context) else look.forSetup()
        }
    }
}
