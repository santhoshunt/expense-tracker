package com.fabletest.expense_tracker

import android.app.PendingIntent
import android.content.Context
import android.graphics.Typeface
import android.os.Build
import android.text.SpannableString
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.AbsoluteSizeSpan
import android.text.style.StyleSpan
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * The parts the New widgets are put together from, for one widget [w] by [h]
 * dp. A bar, a column, a planet and a star are drawables of the app filled
 * to a level, and every word is a text view: no part sends a picture, so no
 * update can be too large. Map and space differ only in the drawables.
 */
class LookParts(val context: Context, val look: WidgetLook, val w: Int, val h: Int) {
    val space = look.space
    private val density = context.resources.displayMetrics.density

    /** The card's padding, less on a widget one low row high. */
    val padV = if (h < 60) 4 else if (h < 100) 8 else 12
    val inner = w - 2f * PAD_H

    /** What the parts share, a dp short for the rounding of each to pixels. */
    val room = h - 2f * padV - 1

    /** Room for rows of two lines and a larger figure. */
    val tall = h >= 240

    /** No room for a second line under a figure that can still be read. */
    val oneLine get() = line(14f, true) + line(14f) > room

    fun views(layout: Int) = RemoteViews(context.packageName, layout)

    fun px(dp: Float) = Math.round(dp * density)

    private val lines = HashMap<Pair<Float, Boolean>, Float>()

    /** How high a line of [sp] text is here: no font padding, as the New
     * layouts draw. Laid out with a rupee sign, which a phone may take from
     * a taller font than its digits. */
    fun line(sp: Float, bold: Boolean = false): Float = lines.getOrPut(sp to bold) {
        val paint = TextPaint().apply {
            textSize = TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_SP, sp, context.resources.displayMetrics
            )
            typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        }
        val words = "₹8g"
        val b = StaticLayout.Builder.obtain(words, 0, words.length, paint, 10000).setIncludePad(false)
        if (Build.VERSION.SDK_INT >= 28) b.setUseLineSpacingFromFallbacks(true)
        b.build().height / density
    }

    /** How large [sp] text is here, in dp. */
    private fun dp(sp: Float) =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, context.resources.displayMetrics) / density

    /** The text size that is [dp] dp large here, for small text, which a
     * phone enlarges evenly. */
    private fun spOf(dp: Float) = dp * 10 / dp(10f)

    /** [of] with steps for little room between them, none under [LEAST]. */
    fun figures(of: List<Float> = BIG) =
        (of + listOf(18f, 16f, 14.5f, 13f, LEAST).map(::spOf))
            .filter { dp(it) >= LEAST - 0.01f }.distinct().sortedDescending()

    /** The sizes of the words round a figure, the largest first. */
    private val smalls = (listOf(14f, 12f, 11f) + listOf(14f, 13f, 12f, 11f).map(::spOf))
        .filter { dp(it) >= 10.9f }.distinct().sortedDescending()

    /** The first of [texts] that fits [room] and [high] in one of [smalls],
     * and which: words get smaller before they get fewer. */
    fun small(texts: List<String>, room: Float, high: Float = 1000f): Pair<String, Float>? =
        texts.firstNotNullOfOrNull { t ->
            smalls.firstOrNull { width(t, it) <= room && line(it) <= high }?.let { t to it }
        }

    /** The largest amount [figure] over the first of [texts] that fit [room]
     * and [high] together. The words get smaller first, and stay smaller
     * than the amount. */
    fun pair(figure: String, texts: List<String>, room: Float, high: Float): Triple<Float, String, Float>? =
        listOf(1.15f, 1f).firstNotNullOfOrNull { rise ->
            smalls.firstNotNullOfOrNull { s ->
                val text = texts.firstOrNull { width(it, s) <= room }
                figures().firstOrNull {
                    it >= s * rise && line(it, true) + line(s) <= high && width(figure, it, true) <= room
                }?.let { sp -> text?.let { Triple(sp, it, s) } }
            }
        }

    /** The largest amount [figure] with [after] behind it, over [under]: the
     * first line, the amount's size and that of the words, which are as small
     * as they get. */
    fun beside(figure: String, after: String, under: String, room: Float, high: Float): Triple<CharSequence, Float, Float>? {
        val s = smalls.last()
        if (width(under, s) > room) return null
        val sp = figures().firstOrNull {
            line(it, true) + line(s) <= high && width(figure, it, true) + width(after, s, true) <= room
        } ?: return null
        val words = SpannableString(figure + after)
        words.setSpan(
            AbsoluteSizeSpan(dp(s).roundToInt(), true), figure.length, words.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
        )
        return Triple(words, sp, s)
    }

    /** The largest size up to [most] in which a row's amount [text] fits
     * [room]. */
    fun rowSp(text: String, room: Float, most: Float): Float {
        val all = figures(listOf(most, 14f, 12f)).filter { it <= most }
        return all.firstOrNull { width(text, it, true) <= room } ?: all.last()
    }

    /** How wide [text] draws, with a little over: a text view may round each
     * letter up. */
    fun width(text: String, sp: Float, bold: Boolean = false) =
        if (text.isEmpty()) 0f else WidgetKit.textWidthDp(context, text, sp, bold) * 1.02f + 1

    /** The first of [texts] that fits [room], else the last. */
    fun fitting(texts: List<String>, room: Float, sp: Float = 14f): String =
        texts.firstOrNull { width(it, sp) <= room } ?: texts.last()

    fun RemoteViews.show(id: Int, on: Boolean = true) =
        setViewVisibility(id, if (on) View.VISIBLE else View.GONE)

    /** [text] in [tone]; hidden when empty. */
    fun RemoteViews.words(id: Int, text: CharSequence, tone: Tone) {
        show(id, text.isNotEmpty())
        setTextViewText(id, text)
        look.ink(this, id, tone)
    }

    fun RemoteViews.tint(id: Int, tone: Tone) = look.tint(this, id, tone)

    fun RemoteViews.size(id: Int, sp: Float) =
        setTextViewTextSize(id, TypedValue.COMPLEX_UNIT_SP, sp)

    /** [part] alone in [holder]: a launcher may reuse the view tree, with
     * the last update's parts still in it. */
    fun RemoteViews.put(holder: Int, vararg parts: RemoteViews) {
        removeAllViews(holder)
        for (p in parts) addView(holder, p)
        show(holder, parts.isNotEmpty())
    }

    fun RemoteViews.pad(id: Int, left: Float, top: Float, right: Float, bottom: Float) =
        setViewPadding(id, px(left), px(top), px(right), px(bottom))

    /** The card's ground: its fill, and in space the glow and the stars. */
    fun ground(views: RemoteViews) {
        // The words read out for the last update go with it: the launcher
        // keeps them too.
        views.setContentDescription(R.id.hw_root, "")
        if (space) {
            views.setImageViewResource(R.id.lw_bg, R.drawable.look_card_space)
            // A launcher keeps the views of the last update: a map's colour
            // would paint over the night. Clear paints nothing.
            views.setInt(R.id.lw_bg, "setColorFilter", 0)
        } else {
            views.setImageViewResource(R.id.lw_bg, R.drawable.look_card)
            views.tint(R.id.lw_bg, look.bg)
        }
        views.show(R.id.lw_art, false)
    }

    /** A picture [across] dp wide with its middle at [x], [y] of the card.
     * It may run off the card's end, top and bottom by [OFF]. */
    private fun art(views: RemoteViews, picture: Int, x: Float, y: Float, across: Float, high: Float = across) {
        views.setImageViewResource(R.id.lw_art, picture)
        views.pad(
            R.id.lw_art, max(0f, x - across / 2), max(0f, y + OFF - high / 2),
            max(0f, w + OFF - x - across / 2), max(0f, h + OFF - y - high / 2)
        )
        views.show(R.id.lw_art)
    }

    /** How wide the star of a budget card is, its light included. */
    private val starDp = if (h < 100) min(104f, h + 28f) else min(168f, h - 6f)

    /** The room at the card's end that the star takes from its words. */
    val starRoom = if (!space) 0f else starDp * (if (h < 100) 0.70f else 0.78f) - PAD_H + 4

    /** The star at the card's end, an ember where it is [low]: over the
     * budget the card is about. Space only. */
    fun star(views: RemoteViews, low: Boolean) {
        if (!space) return
        val y = if (h < 100) h / 2f else starDp / 2 - 4
        art(views, starArt(low), w - starDp * (if (h < 100) 0.28f else 0.36f), y, starDp)
    }

    /** A comet beside the figure, or in the header where [head]. Space only,
     * and only where it crosses no words. */
    fun comet(views: RemoteViews, head: Float = -1f) {
        if (!space) return
        if (head < 0) art(views, R.drawable.look_comet, w - 64f, padV + line(15f, true) + 26, 112f, 48f)
        else if (head >= 84) art(views, R.drawable.look_comet, w / 2f + 20, padV + 9f, 70f, 28f)
    }

    fun starArt(low: Boolean) = if (low) R.drawable.look_art_ember else R.drawable.look_art_star

    // --- parts ---------------------------------------------------------------

    /** Words on the figure's own line, whole or not at all: [after] it, and
     * [beside] at the card's end in [tone]. */
    class Tail(val after: String = "", val beside: String = "", val sp: Float = 14f, val tone: Tone? = null)

    /** What a card leads with. [subs] and the others are the same words from
     * the longest to the shortest: the first that fits shows. */
    class Figure(
        val big: String,
        val tone: Tone,
        val after: String = "",
        val subs: List<String> = emptyList(),
        val subTone: Tone? = null,
        val subIcon: Int? = null,
        val sub2: List<String> = emptyList(),
        val beside: List<String> = emptyList(),
        /** The line under the figure that [beside] may not shorten. */
        val whole: String = subs.lastOrNull().orEmpty(),
        val button: RemoteViews? = null,
        val buttonWidth: Float = 0f,
        val sizes: List<Float> = BIG,
        /** Kept free at the end, for the star. */
        val clear: Float = 0f,
        /** In place of [after] and [beside], words that say what the figure
         * is or how it stands, the fullest first. The figure gets smaller to
         * keep them. */
        val tails: List<Tail> = emptyList(),
    )

    /** The first of [texts] that fits [room], a little smaller if need be.
     * With none, a name may be cut but never money, which would then read as
     * another amount. */
    private fun whole(texts: List<String>, room: Float, most: Float): Pair<String, Float> {
        for (sp in listOf(min(14f, most), min(12f, most))) {
            texts.firstOrNull { width(it, sp) <= room }?.let { return it to sp }
        }
        return texts.lastOrNull().orEmpty().takeIf { "₹" !in it }.orEmpty() to min(14f, most)
    }

    private fun figure(f: Figure, sp: Float, sub: Boolean, sub2: Boolean, tail: Tail?): RemoteViews {
        val v = views(R.layout.look_figure)
        v.words(R.id.lw_big, f.big, f.tone)
        v.size(R.id.lw_big, sp)
        val taken = f.clear + if (f.button != null) f.buttonWidth + 10 else 0f
        val icon = if (f.subIcon == null) 0f else 19f
        // No words are larger than the figure they are about.
        val small = min(tail?.sp ?: 14f, sp)
        // What stands beside the figure leaves the line under it whole.
        val beside = if (tail != null) tail.beside else f.beside.firstOrNull {
            width(it, small) + 10 + max(
                width(f.big, sp, true) + (if (f.after.isEmpty()) 0f else 6 + width(f.after, small)),
                if (sub && f.subs.isNotEmpty()) icon + width(f.whole, 14f) else 0f
            ) <= inner - taken
        }.orEmpty()
        v.words(R.id.lw_beside, beside, tail?.tone ?: look.mute)
        v.words(R.id.lw_big_after, tail?.after ?: f.after, look.mute)
        v.size(R.id.lw_beside, small)
        v.size(R.id.lw_big_after, small)
        val left = inner - taken - icon - (if (beside.isEmpty()) 0f else width(beside, small) + 10)
        val (under, underSp) = whole(if (sub) f.subs else emptyList(), left, sp)
        v.words(R.id.lw_sub, under, f.subTone ?: look.mute)
        v.size(R.id.lw_sub, underSp)
        v.show(R.id.lw_sub_row, under.isNotEmpty())
        v.show(R.id.lw_sub_icon, f.subIcon != null)
        if (f.subIcon != null) {
            v.setImageViewResource(R.id.lw_sub_icon, f.subIcon)
            v.tint(R.id.lw_sub_icon, look.mute)
        }
        val (second, secondSp) = whole(if (sub2) f.sub2 else emptyList(), left, sp)
        v.words(R.id.lw_sub2, second, look.mute)
        v.size(R.id.lw_sub2, secondSp)
        if (f.button != null) v.put(R.id.lw_button_slot, f.button)
        return v
    }

    /** A part under the figure: how high it is, and how long it stays when
     * the room gets short (higher stays longer). */
    class Piece(val height: Float, val keep: Int, val views: RemoteViews)

    /** What takes the room left: drawn for the height it gets. */
    class Fill(val least: Float, val keep: Int, val down: Boolean, val draw: (Float) -> List<RemoteViews>)

    /**
     * A card: [title] with [side] at the end, [figure], [pieces] and [fill].
     * With room for all of it the figure is as large as fits; without, parts
     * go in the order of their `keep`, the figure never.
     * [headKeep] and [subKeep] place the header and the line under the
     * figure in that order.
     */
    fun card(
        open: PendingIntent,
        title: String = "",
        side: List<String> = emptyList(),
        sideTone: Tone? = null,
        icon: Int? = null,
        figure: Figure? = null,
        pieces: List<Piece> = emptyList(),
        fill: Fill? = null,
        headKeep: Int = 50,
        subKeep: Int = 60,
        lean: Boolean = false,
        /** The most room between two parts. */
        gap: Float = if (tall) 30f else 18f,
    ): RemoteViews {
        val v = views(R.layout.look_widget)
        ground(v)
        v.setOnClickPendingIntent(R.id.hw_root, open)
        v.show(R.id.lw_empty, false)
        v.show(R.id.lw_map, false)
        v.show(R.id.lw_body)

        class Item(val name: String, val height: Float, val keep: Int)
        val items = ArrayList<Item>()
        if (title.isNotEmpty()) items += Item("head", line(15f, true), headKeep)
        if (figure != null && figure.subs.isNotEmpty()) items += Item("sub", line(14f), subKeep)
        if (figure != null && figure.sub2.isNotEmpty()) items += Item("sub2", line(14f), subKeep - 25)
        if (!lean) {
            pieces.forEachIndexed { i, p -> items += Item("p$i", p.height + 4, p.keep) }
            if (fill != null) items += Item("fill", fill.least + 6, fill.keep)
        }
        // A tall card has room for a larger figure.
        val sizes = (if (tall && figure != null) listOf(44f, 38f) else emptyList()) +
            (figure?.let { figures(it.sizes) } ?: listOf(0f))
        val taken = (figure?.clear ?: 0f) + (if (figure?.button != null) figure.buttonWidth + 10 else 0f)
        // A long amount on a narrow card takes some of the edge: a smaller
        // one could not be read.
        val edge = if (figure != null && width(figure.big, sizes.last(), true) > inner - taken) 4f else PAD_H
        v.pad(R.id.lw_body, edge, padV.toFloat(), edge, padV.toFloat())
        val figureRoom = w - 2 * edge - taken
        fun wideAt(sp: Float, t: Tail) = figure == null || width(figure.big, sp, true) +
            (if (t.after.isEmpty()) 0f else 6 + width(t.after, min(t.sp, sp))) +
            (if (t.beside.isEmpty()) 0f else 10 + width(t.beside, min(t.sp, sp))) <= figureRoom
        fun held(least: Float, t: Tail) = sizes.any { it >= least && line(it, true) <= room && wideAt(it, t) }
        val tails = figure?.tails.orEmpty()
        val tail = if (tails.isEmpty()) null
        else tails.firstOrNull { held(16f, it) } ?: tails.lastOrNull { held(10f, it) } ?: Tail()
        val beyond = tail ?: Tail(figure?.after.orEmpty())
        val wide = sizes.filter { wideAt(it, beyond) }.ifEmpty { listOf(sizes.last()) }
        fun big(sp: Float) = if (figure == null) 0f else line(sp, true)
        fun fits(sp: Float, on: Collection<Item>): Boolean {
            val words = big(sp) + on.filter { it.name.startsWith("sub") }.sumOf { it.height.toDouble() }.toFloat()
            // A button is 48dp high beside the figure and its lines.
            val block = if (figure?.button != null) max(48f, words) else words
            return block + on.filter { !it.name.startsWith("sub") }.sumOf { it.height.toDouble() } <= room + 0.01f
        }
        // Everything, with the figure as large as that allows, down to 24;
        // else the parts that matter most, and the figure smaller if need be.
        var sp = wide.firstOrNull { (it >= 24f || it == wide.first()) && fits(it, items) }
        val on = ArrayList<Item>()
        if (sp != null) {
            on += items
        } else {
            val order = items.sortedByDescending { it.keep }
            var must = order.filter { it.keep >= 60 }
            // A figure too small to read is no price for a second line.
            while (sp == null && must.isNotEmpty()) {
                sp = wide.firstOrNull { it >= 14f && fits(it, must) }
                must = must.dropLast(1)
            }
            sp = sp ?: wide.firstOrNull { fits(it, emptyList()) } ?: wide.last()
            for (i in order) if (fits(sp, on + i)) on += i
        }
        val shown = on.map { it.name }.toSet()

        val head = "head" in shown
        v.show(R.id.lw_head, head)
        if (head) {
            v.show(R.id.lw_head_icon, icon != null)
            if (icon != null) {
                v.setImageViewResource(R.id.lw_head_icon, icon)
                v.tint(R.id.lw_head_icon, look.mute)
            }
            v.words(R.id.lw_title, title, look.ink)
            val most = if (figure == null) 15f else sp
            v.size(
                R.id.lw_title, listOf(15f, 14f, 13f, 12f, 11f).map { min(it, most) }.firstOrNull {
                    width(title, it, true) + (if (icon == null) 0 else 22) <= inner - (figure?.clear ?: 0f)
                } ?: min(11f, most)
            )
            val besideTitle = inner - (if (icon == null) 0f else 22f) - 8 - width(title, 15f, true)
            // Smaller rather than none.
            val told = side.firstOrNull { width(it, 14f) <= besideTitle }?.let { it to 14f } ?: small(side, besideTitle)
            v.words(R.id.lw_side, told?.first.orEmpty(), sideTone ?: look.mute)
            v.size(R.id.lw_side, min(told?.second ?: 14f, most))
        }
        val parts = ArrayList<List<RemoteViews>>()
        if (figure != null) parts += listOf(figure(figure, sp, "sub" in shown, "sub2" in shown, tail))
        val under = pieces.indices.filter { "p$it" in shown }.map { pieces[it].views }
        if (under.isNotEmpty()) parts += under
        val slots = listOf(R.id.lw_slot1, R.id.lw_slot2, R.id.lw_slot3)
        val gaps = listOf(R.id.lw_gap1, R.id.lw_gap2, R.id.lw_gap3)
        val filled = "fill" in shown
        slots.forEachIndexed { i, id -> v.put(id, *(parts.getOrNull(i) ?: emptyList()).toTypedArray()) }
        val used = big(sp) + on.filter { it.name != "fill" }.sumOf { it.height.toDouble() }.toFloat()
        // The room left over goes between the parts, up to [gap] each, unless
        // one takes it all.
        val between = parts.size - if (head) 0 else 1
        val each = if (between <= 0) 0f else min(gap, max(0f, room - used) / between)
        gaps.forEachIndexed { i, id ->
            val here = !filled && i < parts.size && (i > 0 || head) && each > 0
            v.show(id, here)
            if (here) v.pad(id, 0f, each, 0f, 0f)
        }
        for (id in listOf(R.id.lw_fill, R.id.lw_fill_down)) v.put(id)
        // Under a header the rest stays below; without one the parts stand in
        // the middle.
        v.show(R.id.lw_fill_down, head && !filled && room - used - each * between > 8)
        if (filled && fill != null) {
            val drawn = fill.draw(room - used - 6)
            v.put(if (fill.down) R.id.lw_fill_down else R.id.lw_fill, *drawn.toTypedArray())
        }
        return v
    }

    /** A card that only says [text]. */
    fun note(open: PendingIntent, text: String): RemoteViews {
        val v = views(R.layout.look_widget)
        ground(v)
        v.setOnClickPendingIntent(R.id.hw_root, open)
        v.show(R.id.lw_body, false)
        v.show(R.id.lw_map, false)
        v.words(R.id.lw_empty, text, look.mute)
        // Whole at any size: the words shrink before a line is cut.
        v.size(
            R.id.lw_empty, listOf(14f, 13f, 12f, 11f, 10f, 9f, 8f, 7f).firstOrNull {
                val lines = ceil(width(text, it) * (if (width(text, it) > w - 32) 1.12f else 1f) / (w - 32))
                lines <= 3 && lines * line(it) <= h - 4
            } ?: 7f
        )
        return v
    }

    /** A card that is a map of [parts] from edge to edge. */
    fun map(open: PendingIntent, parts: List<RemoteViews>): RemoteViews {
        val v = views(R.layout.look_widget)
        ground(v)
        v.setOnClickPendingIntent(R.id.hw_root, open)
        v.show(R.id.lw_body, false)
        v.show(R.id.lw_empty, false)
        v.put(R.id.lw_map, *parts.toTypedArray())
        return v
    }

    /** How high [bar] draws. */
    fun barHeight(words: Boolean, low: Boolean) =
        (if (space || !low) 16f else 10f) + if (words) 2 + line(14f, true) else 0f

    /** [share] of something used, in [tone], with [name] and [amount] over
     * it where it has them. In space it ends in the planet [world] of what it
     * is about, or in the star, an ember past its end. */
    fun bar(
        share: Double,
        tone: Tone,
        name: String = "",
        amount: String = "",
        amountTone: Tone? = null,
        low: Boolean = false,
        world: Int? = 0,
    ): RemoteViews {
        val v = views(
            if (space) R.layout.look_bar_space else if (low) R.layout.look_bar_low else R.layout.look_bar
        )
        v.show(R.id.lw_bar_words, name.isNotEmpty())
        if (name.isNotEmpty()) {
            v.words(R.id.lw_bar_name, name, look.mute)
            v.words(R.id.lw_bar_amount, amount, amountTone ?: look.ink)
            // The name is no larger than the amount.
            val sp = rowSp(amount, inner - 40, 14f)
            v.size(R.id.lw_bar_name, sp)
            v.size(R.id.lw_bar_amount, sp)
        }
        val s = share.coerceIn(0.0, 1.0)
        // A trace of something still shows.
        val level = if (s <= 0) 0 else max(120, (s * 10000).toInt())
        v.setInt(R.id.lw_bar_fill, "setImageLevel", level)
        v.tint(R.id.lw_bar_fill, tone)
        if (space) {
            v.tint(R.id.lw_bar_ball, tone)
            v.show(R.id.lw_bar_ball, world != null)
            v.setImageViewResource(
                R.id.lw_bar_world, if (world == null) starArt(tone === look.out) else WORLDS[world.mod(WORLDS.size)]
            )
            v.pad(R.id.lw_bar_end, ((inner - 14) * s).toFloat(), 0f, 0f, 0f)
        } else {
            v.tint(R.id.lw_bar_edge, look.line)
        }
        return v
    }

    /**
     * [values] as columns with [labels] under them, for [high] dp. A null or
     * zero value is a stub; one below zero hangs from the zero line in the
     * out colour. The label at [strong] is bold.
     */
    fun columns(
        values: List<Double?>,
        labels: List<String>,
        tone: Tone,
        high: Float,
        strong: Int = -1,
    ): List<RemoteViews> {
        val each = inner / values.size
        val widest = labels.maxOfOrNull { width(it, 14f, true) } ?: 0f
        val labelSp = if (widest <= each) 14f else 12f
        val named = labels.isNotEmpty() && widest * labelSp / 14f <= each &&
            high - line(labelSp) - 3 >= 14
        return stand(values, R.layout.look_column, high - if (named) line(labelSp) + 3 else 0f) { tone }
            .onEachIndexed { i, v ->
                v.show(R.id.lw_col_label, named)
                if (named) v.words(R.id.lw_col_label, bold(labels[i], i == strong), if (i == strong) look.ink else look.mute)
                v.size(R.id.lw_col_label, labelSp)
            }
    }

    /** A label under the column [at]. */
    class Tick(val at: Int, val text: String, val bold: Boolean = false)

    /** A chart of any number of [values], each its own column in the tone
     * [toneOf] gives, for [high] dp. The labels of [ticks] stand under their
     * columns where they do not run into one before them in the list, and
     * [note] at the end. */
    fun chart(
        values: List<Double?>,
        ticks: List<Tick>,
        high: Float,
        note: List<String> = emptyList(),
        toneOf: (Int) -> Tone,
    ): RemoteViews {
        val v = views(R.layout.look_chart)
        val sp = if (w >= 300) 14f else 12f
        val named = high - line(sp) - 3 >= 14
        v.show(R.id.lw_chart_ticks, named)
        v.put(
            R.id.lw_chart_columns,
            *stand(values, R.layout.look_column_thin, high - if (named) line(sp) + 3 else 0f, toneOf)
                .onEach { it.show(R.id.lw_col_label, false) }.toTypedArray()
        )
        if (!named) return v
        val taken = ArrayList<ClosedFloatingPointRange<Float>>()
        val labels = ArrayList<RemoteViews>()
        fun label(text: String, strong: Boolean, x: Float, across: Float) {
            if (taken.any { x < it.endInclusive + 8 && it.start < x + across + 8 }) return
            taken += x..(x + across)
            labels += views(R.layout.look_tick).also {
                it.words(R.id.lw_tick, bold(text, strong), if (strong) look.ink else look.mute)
                it.size(R.id.lw_tick, sp)
                it.pad(R.id.lw_tick, x, 0f, 0f, 0f)
            }
        }
        if (note.isNotEmpty()) {
            val text = note.firstOrNull { width(it, sp) <= inner * 0.45f } ?: note.last()
            label(text, false, inner - width(text, sp), width(text, sp))
        }
        val each = inner / values.size
        for (t in ticks) {
            val across = width(t.text, sp, t.bold)
            label(t.text, t.bold, (each * (t.at + 0.5f) - across / 2).coerceIn(0f, max(0f, inner - across)), across)
        }
        v.put(R.id.lw_chart_ticks, *labels.toTypedArray())
        return v
    }

    /** [values] as columns [high] dp high at the most, side by side. */
    private fun stand(
        values: List<Double?>, layout: Int, high: Float, toneOf: (Int) -> Tone,
    ): List<RemoteViews> {
        val full = max(1f, high)
        val top = max(0.0, values.maxOf { it ?: 0.0 })
        val below = max(0.0, -values.minOf { it ?: 0.0 })
        val over = if (top + below <= 0) 1f else (full * top / (top + below)).toFloat()
        val stub = 3 / max(3f, if (below > 0) over else full)
        return values.mapIndexed { i, value ->
            val v = views(layout)
            val x = value ?: 0.0
            if (x < 0) {
                v.show(R.id.lw_col_box, false)
                v.show(R.id.lw_col_down_box)
                v.pad(R.id.lw_col_down_box, 0f, over, 0f, 0f)
                v.setInt(R.id.lw_col_down, "setImageLevel", max(600, (-x / below * 10000).toInt()))
                v.tint(R.id.lw_col_down, look.out)
            } else {
                v.show(R.id.lw_col_box)
                v.show(R.id.lw_col_down_box, false)
                v.pad(R.id.lw_col_box, 0f, 0f, 0f, if (below > 0) full - over else 0f)
                val part = if (top <= 0) 0.0 else x / top
                v.setInt(
                    R.id.lw_col, "setImageLevel",
                    (max(part, stub.toDouble()) * 10000).toInt().coerceIn(1, 10000)
                )
                v.tint(R.id.lw_col, if (x > 0) toneOf(i) else look.panel)
            }
            v
        }
    }

    /** A mark for a row: the category's icon on its colour, or its planet. */
    class Mark(val fill: Tone, val icon: Int, val world: Int?, val name: String, val comet: Boolean = false)

    /** A dot after a row's name, and what is read out for it. */
    class Dot(val tone: Tone, val said: String)

    /** A row [high] dp high. [under]: a second line, under the name. [roomy]:
     * the larger row of a tall widget. */
    fun line(
        mark: Mark?,
        name: String,
        meta: CharSequence,
        amount: String,
        amountTone: Tone? = null,
        metaTone: Tone? = null,
        dot: Dot? = null,
        button: RemoteViews? = null,
        nameTone: Tone = look.ink,
        under: String = "",
        underSp: Float = 14f,
        metaSp: Float = 14f,
        roomy: Boolean = false,
        nameSp: Float = if (roomy) 17f else 15f,
        high: Float = lineHeight,
    ): RemoteViews {
        val v = views(if (roomy) R.layout.look_line_tall else R.layout.look_line)
        // The name gives way first, and then the amount's size, never a
        // part of the amount.
        val most = inner - 40 - (if (mark == null) 0 else if (roomy) 46 else 30)
        val amountSp = rowSp(amount, most, if (roomy) 19f else 15f)
        // No words are larger than their amount.
        val nameOf = min(nameSp, amountSp)
        val underOf = min(underSp, amountSp)
        val words = line(nameOf) + if (under.isEmpty()) 0f else line(underOf)
        val content = max(max(words, line(amountSp, true)), if (button != null) 48f else if (mark == null) 0f else if (roomy) 34f else 22f)
        // Half a pixel less, so that no list outgrows its room by rounding.
        val spare = max(0f, (high - content - 1 / density) / 2)
        v.pad(R.id.lw_line, 0f, spare, 0f, spare)
        v.show(R.id.lw_mark, mark != null)
        if (mark != null) {
            v.setContentDescription(R.id.lw_mark, mark.name)
            val planet = space && mark.world != null && !mark.comet
            v.setImageViewResource(
                R.id.lw_mark_fill,
                when {
                    space && mark.comet -> R.drawable.look_comet_mark
                    space -> R.drawable.look_ball
                    else -> R.drawable.look_block
                }
            )
            if (!(space && mark.comet)) v.tint(R.id.lw_mark_fill, mark.fill)
            v.show(R.id.lw_mark_icon, !space)
            if (!space) {
                v.setImageViewResource(R.id.lw_mark_icon, mark.icon)
                v.tint(R.id.lw_mark_icon, BLOCK_INK)
            }
            v.show(R.id.lw_mark_world, planet)
            if (planet) v.setImageViewResource(R.id.lw_mark_world, WORLDS[mark.world.mod(WORLDS.size)])
        }
        v.words(R.id.lw_name, name, nameTone)
        v.size(R.id.lw_name, nameOf)
        v.words(R.id.lw_meta, meta, metaTone ?: look.mute)
        v.size(R.id.lw_meta, min(metaSp, amountSp))
        v.words(R.id.lw_under, under, metaTone ?: look.mute)
        v.size(R.id.lw_under, underOf)
        v.words(R.id.lw_amount, amount, amountTone ?: look.ink)
        v.size(R.id.lw_amount, amountSp)
        v.show(R.id.lw_new, dot != null)
        if (dot != null) {
            v.tint(R.id.lw_new, dot.tone)
            v.setContentDescription(R.id.lw_new, dot.said)
        }
        if (button != null) v.put(R.id.lw_line_button, button)
        return v
    }

    /** "+2 more" under a list. */
    fun more(n: Int) = line(null, "+$n more", "", "", nameTone = look.mute)

    /** One line of words, quiet unless [tone] says otherwise, in [sp] or
     * smaller where they would be cut. */
    fun small(
        text: String, tone: Tone = look.mute, sp: Float = small(listOf(text), inner)?.second ?: smalls.last(),
    ): RemoteViews {
        val v = views(R.layout.look_figure)
        v.show(R.id.lw_big, false)
        v.show(R.id.lw_sub_row)
        v.words(R.id.lw_sub, text, tone)
        v.size(R.id.lw_sub, sp)
        return v
    }

    val moreHeight get() = max(26f, line(14f))
    val lineHeight get() = max(26f, line(15f))

    /** The least a roomy row takes: a name, a line under it and some air. */
    val roomyHeight get() = max(34f, line(17f) + line(14f)) + 10

    /** How many of [count] rows [rowDp] high fit [roomDp], and whether the
     * rest are counted under them; at least one row. */
    fun rowsIn(
        roomDp: Float, count: Int, rowDp: Float, most: Int, moreDp: Float = moreHeight,
    ): Pair<Int, Boolean> {
        val all = min(count, most)
        if (all * rowDp <= roomDp && all == count) return count to false
        val some = ((roomDp - moreDp) / rowDp).toInt().coerceIn(0, all)
        if (some >= 1) return some to (count > some)
        return 1 to false
    }

    /** A button. [high] is the room it stands in; it is drawn at 48dp or
     * less, and all of the room takes the tap. */
    fun button(
        text: String,
        spoken: String,
        tap: PendingIntent,
        main: Boolean,
        high: Float,
        wide: Boolean = false,
        drawn: Float = 48f,
        sp: Float = 15f,
    ): RemoteViews {
        val v = views(if (wide) R.layout.look_button_wide else R.layout.look_button_part)
        val star = main && space
        v.setImageViewResource(
            R.id.lw_btn_fill,
            if (star) R.drawable.look_button_star else R.drawable.look_button
        )
        if (!star) v.tint(R.id.lw_btn_fill, if (main) look.main else look.panel)
        v.words(R.id.lw_btn_text, text, if (star) look.ink else if (main) look.onMain else look.ink)
        v.size(R.id.lw_btn_text, sp)
        val over = max(if (high < 48) 4f else 0f, (high - drawn) / 2)
        v.pad(R.id.lw_btn, if (wide) 3f else 0f, over, if (wide) 3f else 0f, over)
        v.setContentDescription(R.id.lw_btn, spoken)
        v.setOnClickPendingIntent(R.id.lw_btn, tap)
        return v
    }

    fun buttonWidth(text: String, sp: Float = 15f) = max(48f, width(text, sp, true) + 24)

    /** How a block is filled: a category's or a debt's colour, striped for
     * what is yours, or plain. */
    enum class Fills { SOLID, YOURS, PLAIN }

    /** A block at [at] in a map [mw] by [mh]. The words go in as far as the
     * block has room; [name] and [figure] go together. [hold]: the figure
     * gets smaller to keep one of [subs] under it. */
    fun block(
        at: LookMap.Rect,
        mw: Float,
        mh: Float,
        fills: Fills,
        fill: Tone?,
        name: String,
        figure: String,
        subs: List<String> = emptyList(),
        figureTone: Tone? = null,
        figureSp: Float = 16f,
        hold: Boolean = false,
    ): RemoteViews {
        val v = views(R.layout.look_block_part)
        v.pad(
            R.id.lw_block, at.x, at.y,
            // The last block of a row and a column keeps to the edge, where a
            // widget turns out larger than the launcher said.
            max(0f, mw - at.x - at.w), max(0f, mh - at.y - at.h)
        )
        val striped = fills == Fills.YOURS && !space
        val deep = fills == Fills.YOURS && space
        v.show(R.id.lw_block_stripes, striped)
        v.show(R.id.lw_block_edge, striped)
        v.show(R.id.lw_block_fill, !striped)
        if (striped) v.tint(R.id.lw_block_edge, look.line)
        if (deep) {
            v.setImageViewResource(R.id.lw_block_fill, R.drawable.look_yours_space)
        } else if (!striped) {
            v.setImageViewResource(R.id.lw_block_fill, R.drawable.look_block)
            v.tint(R.id.lw_block_fill, fill ?: look.panel)
        }
        val ink = if (fills == Fills.SOLID) BLOCK_INK else look.ink
        val wide = at.w - 16
        val high = at.h - 12
        val sizes = figures(listOf(figureSp, 20f, 18f, 16f, 15f, 14f, 13f, 12f)).filter {
            it <= figureSp && (hold || it >= min(12f, blockSp)) && width(figure, it, true) <= wide
        }
        // The name over an amount is no larger than it.
        fun fits(sp: Float, under: Float) = line(sp, true) + line(min(14f, sp)) + under <= high
        // One of [subs] may be two lines.
        fun across(t: String, s: Float) = t.split('\n').maxOf { width(it, s) }
        fun tall(t: String, s: Float) = line(s) * t.split('\n').size
        val kept = if (!hold) null else subs.firstNotNullOfOrNull { t ->
            val rise = if ('\n' in t) 1.15f else 1f
            smalls.firstOrNull { s -> across(t, s) <= wide && sizes.any { it >= s * rise && fits(it, tall(t, s)) } }
                ?.let { t to it }
        }
        val sp = kept?.let { (t, s) -> sizes.firstOrNull { fits(it, tall(t, s)) } }
            ?: sizes.firstOrNull { fits(it, 0f) }
        val named = sp != null || (figure.isEmpty() && line(14f) <= high)
        v.show(R.id.lw_block_words, named)
        if (!named) {
            v.setContentDescription(R.id.lw_block, "$name $figure".trim())
            return v
        }
        v.words(R.id.lw_block_name, name, ink)
        v.words(R.id.lw_block_figure, figure, figureTone ?: ink)
        v.size(R.id.lw_block_figure, sp ?: 12f)
        val nameSp = min(14f, sp ?: 14f)
        v.size(R.id.lw_block_name, nameSp)
        val left = high - line(nameSp) - line(sp ?: 12f, true)
        val sub = if (kept != null && tall(kept.first, kept.second) <= left) kept.first
        else if (left < line(14f) || nameSp < 14f) "" else subs.firstOrNull { '\n' !in it && width(it, 14f) <= wide }.orEmpty()
        v.words(R.id.lw_block_sub, sub, if (fills == Fills.SOLID) BLOCK_INK else look.mute)
        v.size(R.id.lw_block_sub, if (sub == kept?.first) kept.second else 14f)
        return v
    }

    /** The width a block needs: its figure whole, and up to [most] for its
     * name. */
    fun blockLeast(name: String, figure: String, most: Float): Float =
        max(width(figure, blockSp, true) + 17, min(most, width(name, 14f) + 17))

    /** The smallest amount a block is made for. */
    private val blockSp = max(13f, spOf(LEAST))

    val blockLeastHeight get() = 12 + line(14f) + line(blockSp, true)

    /** The least height that keeps a line under a block's amount, with all
     * three at their smallest. */
    val blockHeldHeight get() = max(blockLeastHeight, 12.5f + figures().last().let { line(it, true) + line(it) } + line(smalls.last()))

    /** The width the striped block needs to keep [words] under its amount. */
    fun heldWidth(words: String) = width(words, smalls.last()) + 17

    /** A planet [across] dp wide with its middle at [x], [y] of a sky [mw]
     * by [mh]. */
    fun planet(x: Float, y: Float, across: Float, mw: Float, mh: Float, tone: Tone, world: Int): RemoteViews {
        val v = views(R.layout.look_planet)
        val r = across / 2
        v.pad(
            R.id.lw_planet, max(0f, x - r), max(0f, y - r),
            max(0f, mw - x - r), max(0f, mh - y - r)
        )
        v.tint(R.id.lw_ball, tone)
        v.setImageViewResource(R.id.lw_world, WORLDS[world.mod(WORLDS.size)])
        return v
    }

    fun bold(text: String, on: Boolean): CharSequence = if (!on) text else
        SpannableString(text).apply {
            setSpan(StyleSpan(Typeface.BOLD), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }

    companion object {
        const val PAD_H = 14f

        /** How far a star may run off the card: lw_art's margins. */
        const val OFF = 40f

        /** The figure's sizes, the drawing's first. */
        val BIG = listOf(32f, 28f, 24f, 22f, 20f, 18f, 16f, 14f, 12f)

        /** The smallest a main amount is drawn, in dp, at any text size. */
        const val LEAST = 11.5f

        /** Words on a category's colour, light in every theme. */
        val BLOCK_INK = Tone(0xFF141414.toInt())

        /** Bills: what is due, and the big bills' columns. */
        val BILL = Tone(0xFFFFB572.toInt())

        /** What a card owes. */
        val OWED = Tone(0xFFF28D7B.toInt())

        /** The app's nine worlds, in the order of worldOf (planets_month.dart). */
        val WORLDS = intArrayOf(
            R.drawable.look_world_0, R.drawable.look_world_1, R.drawable.look_world_2,
            R.drawable.look_world_3, R.drawable.look_world_4, R.drawable.look_world_5,
            R.drawable.look_world_6, R.drawable.look_world_7, R.drawable.look_world_8,
        )

        /** [a] moved toward [b] by [t]. */
        fun mix(a: Int, b: Int, t: Float): Int {
            fun ch(s: Int): Int {
                val x = (a shr s) and 0xFF
                val y = (b shr s) and 0xFF
                return Math.round(x + (y - x) * t).coerceIn(0, 255) shl s
            }
            return ch(24) or ch(16) or ch(8) or ch(0)
        }

        /** Black or white, whichever reads better on [fill]: one of the two
         * always has 4.5 to 1 or more, which softer inks have not on a
         * middling colour. */
        fun inkOn(fill: Int): Int {
            val l = android.graphics.Color.luminance(fill) + 0.05f
            return if (l / 0.05f >= 1.05f / l) 0xFF000000.toInt() else 0xFFFFFFFF.toInt()
        }

        /** A disc's width for [part] of the largest, so its area follows the
         * money. */
        fun across(part: Double) = sqrt(part.coerceIn(0.0, 1.0)).toFloat()

        /** "−₹8,250": whole rupees with a minus below zero. */
        fun signed(v: Double) = if (v < 0) "−${WidgetKit.rupees(abs(v))}" else WidgetKit.rupees(v)
    }
}
