package com.fabletest.expense_tracker

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * The New look's widgets, as a money map or as planets. Every figure, date
 * rule and tap is the one the Classic widget uses ([HomeWidgets],
 * [BudgetWidgetProvider]); what New adds comes in the snapshot's `look`
 * block (buildLookBlock in widget_look.dart). [LookParts] draws.
 */
object LookWidgets {
    private val fullMonth = DateTimeFormatter.ofPattern("MMMM", Locale.ENGLISH)
    private val justDay = DateTimeFormatter.ofPattern("d", Locale.ENGLISH)
    private val monthDay = DateTimeFormatter.ofPattern("d MMM", Locale.ENGLISH)
    private val dayMonthDay = DateTimeFormatter.ofPattern("EEE d MMM", Locale.ENGLISH)

    private val budgetProviders = setOf(
        BudgetWidgetProvider::class.java.name,
        BudgetWidgetDetailedProvider::class.java.name,
        BudgetsListWidgetProvider::class.java.name,
    )
    private val needsNothing = setOf(
        QuickActionsWidgetProvider::class.java.name,
        SearchBarWidgetProvider::class.java.name,
    )

    /**
     * What draws widget [id] of [provider] in the New look, or null where
     * the Classic widget stays: in Classic, and while the stored figures are
     * from a version without New's. Nothing stored at all is New's own empty
     * card.
     */
    fun builder(
        context: Context,
        provider: String,
        id: Int,
    ): ((Int, Int, WidgetKit.Bitmaps) -> RemoteViews)? {
        val look = WidgetLook.read(context)
        if (look.skin == WidgetLook.Skin.CLASSIC) return null
        val data = WidgetKit.readObject(context, HomeWidgets.DATA_KEY)
        val budgets = WidgetKit.readArray(context, BudgetWidgetProvider.DATA_KEY)
        val ready = when (provider) {
            in needsNothing -> true
            in budgetProviders -> budgets == null || (0 until budgets.length()).all {
                budgets.optJSONObject(it)?.has("fill") == true
            }
            else -> data == null || data.has("look")
        }
        if (!ready) return null
        return { w, h, bitmaps ->
            val draw = Draw(LookParts(context, look, w, h), id, data, budgets, !bitmaps.enabled)
            draw.widget(provider)
        }
    }

    /** One widget at one size. [lean]: the card with its header and figure
     * alone, after the system refused the whole. */
    private class Draw(
        private val p: LookParts,
        private val id: Int,
        private val data: JSONObject?,
        private val budgets: JSONArray?,
        private val lean: Boolean,
    ) {
        private val context = p.context
        private val look = p.look
        private val extra = data?.optJSONObject("look")
        private val now = LocalDate.now()
        private val today = now.toEpochDay()

        /** The snapshot is from a month that has ended: nothing is spent in
         * this one as far as it knows. */
        private val pastMonth =
            data != null && data.optInt("monthKey", -1) < BudgetWidgetProvider.monthKeyNow()
        private val monthName = now.format(fullMonth)

        fun widget(provider: String): RemoteViews = when (provider) {
            BudgetWidgetProvider::class.java.name -> budget(false)
            BudgetWidgetDetailedProvider::class.java.name -> budget(true)
            MonthPaceWidgetProvider::class.java.name -> pace()
            UpcomingWidgetProvider::class.java.name -> upcoming()
            TodayAddWidgetProvider::class.java.name -> today()
            SpendingSplitWidgetProvider::class.java.name -> split()
            BudgetsListWidgetProvider::class.java.name -> budgetsList()
            RecentWidgetProvider::class.java.name -> recent()
            QuickActionsWidgetProvider::class.java.name -> actions()
            BigBillsWidgetProvider::class.java.name -> bigBills()
            BigBillsCompactWidgetProvider::class.java.name -> bigBillsCompact()
            ThisWeekWidgetProvider::class.java.name -> week(true)
            ThisWeekCompactWidgetProvider::class.java.name -> week(false)
            AccountsWidgetProvider::class.java.name -> accounts()
            PaymentsToCheckWidgetProvider::class.java.name -> checks()
            ExpectedBalanceWidgetProvider::class.java.name -> expected(true)
            ExpectedBalanceCompactWidgetProvider::class.java.name -> expected(false)
            CardCycleWidgetProvider::class.java.name -> cardCycle()
            SearchBarWidgetProvider::class.java.name -> search()
            TripBudgetWidgetProvider::class.java.name -> trip()
            CashInHandWidgetProvider::class.java.name -> cash()
            SubscriptionsWidgetProvider::class.java.name -> subscriptions()
            WhoOwesYouWidgetProvider::class.java.name -> owed()
            CashbacksWidgetProvider::class.java.name -> cashbacks()
            HeatmapWidgetProvider::class.java.name -> heatmap()
            else -> throw IllegalArgumentException(provider)
        }

        private fun open(action: String, purpose: Int = HomeWidgets.PURPOSE_OPEN) =
            HomeWidgets.openApp(context, id, action, purpose)

        private fun setUp() = context.getString(R.string.home_widget_empty)

        private fun JSONArray?.objects(): List<JSONObject> =
            if (this == null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it) }

        private fun JSONArray?.doubles(): List<Double> =
            if (this == null) emptyList() else (0 until length()).map { optDouble(it, 0.0) }

        private fun fill(o: JSONObject, or: Tone = look.bar) =
            if (o.has("fill")) Tone(o.optLong("fill").toInt()) else or

        // --- budgets ---------------------------------------------------------

        private inner class Budget(e: JSONObject) {
            val past = BudgetWidgetProvider.pastMonth(e)
            val name: String = e.optString("name")
            val overall = e.optString("id") == BudgetWidgetProvider.OVERALL_ID
            val spent = if (past) 0.0 else e.optDouble("spent", 0.0)
            val limit = e.optDouble("limit", 0.0)
            val over = !past && e.optBoolean("over", spent > limit)
            val part = if (limit <= 0) 0.0 else spent / limit
            val percent = (part * 100).toInt().coerceAtLeast(0)
            val limitLabel: String = e.optString("limitLabel")
            val spentLabel = if (past) WidgetKit.rupees(0.0) else e.optString("spentLabel")

            /** What is left, or how far over it is. */
            val amount = if (past) limitLabel else e.optString("amountLabel")
            val month = if (past) BudgetWidgetProvider.monthNameNow()
            else e.optString("monthName").ifEmpty { e.optString("monthLabel") }
            val updated: String = e.optString("updatedShort")
            val icon = WidgetKit.icon(e.optString("icon", "wallet"))
            val tone = if (over) look.out else fill(e)

            /** Its first category's planet; null, the star, for one over all
             * spending. */
            val planet = if (e.has("planet")) e.optInt("planet") else null
            val figure = if (over) look.out else look.ink
            val of = if (over) "over $limitLabel" else "left of $limitLabel"
        }

        private fun budget(detailed: Boolean): RemoteViews {
            val picked = BudgetWidgetProvider.selectionOf(context, id)
            val open = BudgetWidgetProvider.open(context, id, picked)
            val e = budgets.objects().firstOrNull { it.optString("id") == picked }
                ?: return p.note(open, context.getString(R.string.budget_widget_empty))
            val b = Budget(e)
            val name = if (b.overall) "" else "${b.name}, "
            val v = if (detailed) p.card(
                open,
                title = if (b.overall) "${b.month} budget" else "${b.name}, ${b.month}",
                side = if (b.past || look.space) emptyList() else listOf("updated ${b.updated}", b.updated),
                icon = b.icon,
                figure = LookParts.Figure(
                    b.amount, b.figure,
                    subs = listOf(b.of),
                    subTone = if (b.over) look.out else null,
                    sub2 = listOf("${b.spentLabel} spent, ${b.percent}% used", "${b.percent}% used"),
                    clear = p.starRoom,
                ),
                // The star stands at the header's end in space, so the date
                // goes under the figure.
                pieces = listOfNotNull(
                    if (b.past || !look.space) null else LookParts.Piece(
                        p.lineHeight - 4, 30, p.line(null, "updated ${b.updated}", "", "", nameTone = look.mute)
                    ),
                    LookParts.Piece(p.barHeight(false, false), 58, p.bar(b.part, b.tone, world = b.planet)),
                ),
                lean = lean,
            ) else if (p.oneLine) p.card(
                open,
                figure = LookParts.Figure(
                    b.amount, b.figure,
                    // No room for a line under it: what the figure is follows
                    // it, with the budget's name where that fits.
                    after = p.fitting(
                        listOfNotNull(
                            if (b.overall) null else "${if (b.over) "over" else "left"}, ${b.name}",
                            if (b.over) "over" else "left",
                        ),
                        p.inner - p.starRoom - p.width(b.amount, 22f, true) - 8,
                    ),
                    beside = if (look.space) emptyList() else listOf("${b.percent}% used", "${b.percent}%"),
                    clear = p.starRoom,
                ),
            ) else p.card(
                open,
                figure = LookParts.Figure(
                    b.amount, b.figure,
                    subs = listOf(
                        "$name${b.of}, ${b.spentLabel} spent",
                        if (look.space) "$name${b.of}, ${b.percent}%" else "$name${b.of}",
                        "$name${b.of}", b.of,
                    ),
                    subTone = if (b.over) look.out else null,
                    subIcon = b.icon,
                    // The star stands there in space.
                    beside = if (look.space) emptyList() else listOf(
                        "${b.percent}% used in ${b.month}", "${b.percent}% used", "${b.percent}%",
                    ),
                    whole = "$name${b.of}",
                    clear = p.starRoom,
                ),
            )
            p.star(v, b.over)
            return v
        }

        private fun budgetsList(): RemoteViews {
            val open = open(QuickActions.OPEN_BUDGETS)
            val all = budgets.objects()
            if (all.isEmpty()) {
                return p.note(
                    open,
                    if (budgets == null) setUp()
                    else "No budgets yet. Set a monthly cap or a budget in the app."
                )
            }
            // Room to spare goes to thicker bars with the spending under them.
            val headDp = p.line(15f, true) + 6
            val fullDp = p.barHeight(true, false) + 6 + p.line(14f)
            if (p.tall && all.size * (fullDp + 2) + headDp <= p.room) {
                val each = min(fullDp + 30, (p.room - headDp) / all.size)
                return p.card(
                    open, budgetsTitle(all),
                    pieces = listOf(LookParts.Piece(each * all.size - 4, 80, box(all.flatMap { o ->
                        val b = Budget(o)
                        listOf(
                            budgetBar(b, false, each - fullDp),
                            p.small("${b.spentLabel} spent of ${b.limitLabel}, ${b.percent}%"),
                        )
                    }))),
                    gap = 6f,
                )
            }
            val rowDp = p.barHeight(true, true) + 4
            val moreDp = p.line(14f) + 4
            // The month heads the list when every row has its place with it.
            val head = all.size * rowDp + headDp <= p.room
            val (shown, more) = p.rowsIn(
                p.room - if (head) headDp else 0f, all.size, rowDp, 8, moreDp
            )
            // The rest of the room goes between the rows.
            val apart = if (!head || more) 0f else min(18f, (p.room - headDp) / shown - rowDp)
            val rows = all.take(shown).map { budgetBar(Budget(it), true, apart) }
            return p.card(
                open,
                title = if (head) budgetsTitle(all) else "",
                pieces = rows.map { LookParts.Piece(rowDp + apart - 4, 80, it) } +
                    if (more) listOf(LookParts.Piece(moreDp - 4, 80, p.small("+${all.size - shown} more"))) else emptyList(),
                gap = 6f,
            )
        }

        private fun budgetsTitle(all: List<JSONObject>): String {
            // A trip carries its dates in place of a month.
            val monthly = all.firstOrNull { it.has("monthKey") }?.let { Budget(it).month }
            return if (monthly == null) "Budgets" else "Budgets, $monthly"
        }

        private fun budgetBar(b: Budget, low: Boolean, over: Float): RemoteViews {
            val v = p.bar(
                b.part, if (b.overall && !b.over) look.ink else b.tone, b.name,
                "${b.amount} ${if (b.over) "over" else "left"}", b.figure, low = low, world = b.planet,
            )
            if (over > 0) with(p) { v.pad(R.id.lw_bar_words, 0f, over, 0f, 0f) }
            return v
        }

        // --- the month -------------------------------------------------------

        private fun pace(): RemoteViews {
            val open = open(QuickActions.OPEN_PACE)
            val pace = data?.optJSONObject("pace") ?: return p.note(open, setUp())
            val spent = if (pastMonth) 0.0 else pace.optDouble("spent", 0.0)
            val cap = pace.optDouble("cap", 0.0)
            val usual = pace.optJSONArray("usualByDay").doubles()
            // A month's last day compares whole months, as the app does.
            val index = if (now.dayOfMonth == now.lengthOfMonth()) 30 else now.dayOfMonth - 1
            val usualToday = usual.getOrNull(index)
            val over = cap > 0 && spent > cap
            val last = extra?.optJSONArray("lastByDay").doubles().getOrNull(index)
                ?.takeIf { !pastMonth }
            val side = if (last == null) "" else {
                val d = spent - last
                "${if (d < 0) "−" else "+"}${WidgetKit.rupees(d)} on ${extra?.optString("lastLabel")}"
            }
            val gap = when {
                usualToday == null -> null
                abs(spent - usualToday) < 1 -> "about the same as usual by today"
                spent < usualToday -> "${WidgetKit.rupees(usualToday - spent)} under usual by today"
                else -> "${WidgetKit.rupees(spent - usualToday)} over usual by today"
            }
            val ofCap = if (cap > 0) "${(spent / cap * 100).toInt()}% of ${pace.optString("capLabel")} cap" else null
            // Both bars on one scale: the larger of the cap, or of the two.
            val scale = max(cap, max(spent, usualToday ?: 0.0)).takeIf { it > 0 } ?: 1.0
            val spentLabel = if (spent >= 0.5) pace.optString("spentLabel") else "₹0"
            val bars = listOfNotNull(
                p.bar(spent / scale, if (over) look.out else look.bar, monthName, spentLabel),
                usualToday?.let {
                    p.bar(it / scale, look.line, "Usual by today", WidgetKit.rupees(it))
                },
            )
            return p.card(
                open,
                title = "$monthName so far, day ${now.dayOfMonth}",
                side = listOf(side),
                figure = LookParts.Figure(
                    spentLabel, if (over) look.out else look.ink,
                    subs = listOfNotNull(
                        if (ofCap != null && gap != null) "$ofCap, $gap" else null,
                        ofCap ?: gap ?: "spent this month",
                    ),
                    subTone = if (over) look.out else null,
                ),
                pieces = bars.mapIndexed { i, v -> LookParts.Piece(p.barHeight(true, false), 58 - 20 * i, v) },
                lean = lean,
            )
        }

        private fun split(): RemoteViews {
            val open = open(QuickActions.OPEN_BREAKDOWN)
            if (extra == null) return p.note(open, setUp())
            val rows = if (pastMonth) emptyList() else extra.optJSONArray("blocks").objects()
            val more = if (pastMonth) 0.0 else extra.optDouble("more", 0.0)
            val moreCount = if (pastMonth) 0 else extra.optInt("moreCount", 0)
            val spent = if (pastMonth) 0.0 else extra.optDouble("spent", 0.0)
            val cap = extra.optDouble("cap", 0.0)
            val balance = if (extra.has("balance")) extra.optDouble("balance") else null
            if (rows.isEmpty() && cap <= 0 && balance == null) {
                return p.note(open, "Nothing spent yet this month.")
            }
            val spentWords = "${WidgetKit.rupees(spent)} spent"
            // The striped block: what is left, how far over, or what was
            // spent; a balance below zero comes first, with the rest kept.
            val budget = when {
                cap <= 0 -> null
                spent > cap -> "Over ${WidgetKit.rupees(spent - cap)}"
                else -> "Left ${WidgetKit.rupees(cap - spent)}"
            }
            val over = cap > 0 && spent > cap
            val name = when {
                balance != null -> "Below zero"
                cap <= 0 -> "Spent"
                over -> "Over"
                else -> "Left"
            }
            val figure = when {
                balance != null -> LookParts.signed(balance)
                cap <= 0 -> WidgetKit.rupees(spent)
                else -> WidgetKit.rupees(abs(cap - spent))
            }
            val bad = if (balance != null || over) look.out else null
            val subs = when {
                rows.isEmpty() -> listOf("nothing spent yet")
                balance != null && budget != null -> listOf("$spentWords\n$budget", "$spentWords, $budget", spentWords)
                cap <= 0 && balance == null -> listOf("this month")
                else -> listOf(spentWords)
            }
            return if (look.space) {
                p.map(open, listOf(system(rows, more, moreCount, spentWords, name, figure, bad, budget.takeIf { balance != null }, balance != null)))
            } else {
                p.map(open, splitMap(rows, more, moreCount, if (cap > 0) max(0.0, cap - spent) else spent * 0.42, name, figure, subs, bad))
            }
        }

        private fun splitMap(
            rows: List<JSONObject>,
            more: Double,
            moreCount: Int,
            left: Double,
            name: String,
            figure: String,
            subs: List<String>,
            bad: Tone?,
        ): List<RemoteViews> {
            val mw = p.w - 12f
            val mh = p.h - 12f
            val gap = LookMap.GAP
            val money = rows.map { it.optDouble("amount", 0.0) }
            val spent = money.sum() + more
            fun striped(at: LookMap.Rect) = p.block(
                at, mw, mh, LookParts.Fills.YOURS, null, name, figure, subs, bad, 25f, hold = true
            )
            if (rows.isEmpty()) return listOf(striped(LookMap.Rect(0f, 0f, mw, mh)))
            val words = max(p.width(figure, 16f, true), p.width(subs.last(), 14f)) + 17
            // Beside the categories on a wide widget, under them on a tall one.
            val beside = mw > mh * 1.15f
            val least = p.blockLeastHeight
            val area = if (beside) {
                val parts = LookMap.shareOut(
                    (mw - gap).toDouble(), listOf(spent, left),
                    // Large text may take some of the categories' room: what
                    // was spent stays.
                    listOf(
                        mw * 0.44, min(words, max(mw * 0.48f, min(mw * 0.55f, p.heldWidth(subs.last())))).toDouble()
                    )
                )
                LookMap.Rect(0f, 0f, parts[0].toFloat(), mh)
            } else {
                val low = 12 + 2 * p.line(14f) + p.line(20f, true)
                val parts = LookMap.shareOut(
                    (mh - gap).toDouble(), listOf(spent, left),
                    listOf(mh * 0.45, min(low, mh * 0.5f).toDouble())
                )
                LookMap.Rect(0f, 0f, mw, parts[0].toFloat())
            }
            val own = if (beside) LookMap.Rect(area.w + gap, 0f, mw - area.w - gap, mh)
            else LookMap.Rect(0f, area.h + gap, mw, mh - area.h - gap)

            // As many named blocks as have room for their words, then the
            // rest in one short strip of colours.
            val leastW = rows.take(4).maxOf {
                p.blockLeast(it.optString("label"), it.optString("amountLabel"), area.w / 2 - gap)
            }
            var named = rows.size
            var placed: List<LookMap.Rect>? = null
            var strip = 0f
            while (named >= 1) {
                strip = if (named < rows.size || moreCount > 0) 16f else 0f
                val high = area.h - if (strip > 0) strip + gap else 0f
                placed = LookMap.blocks(money.take(named), area.w, high, 4, leastW, least)
                if (placed != null) break
                named--
            }
            if (placed == null) {
                // No room for words: the largest, and the rest still stand
                // for their money.
                named = 1
                strip = if ((rows.size > 1 || moreCount > 0) && area.h > 40) 16f else 0f
                placed = listOf(LookMap.Rect(0f, 0f, area.w, area.h - if (strip > 0) strip + gap else 0f))
            }
            val out = ArrayList<RemoteViews>()
            placed.forEachIndexed { i, at ->
                val o = rows[i]
                out += p.block(
                    at, mw, mh, LookParts.Fills.SOLID, fill(o),
                    o.optString("label"), o.optString("amountLabel")
                )
            }
            if (strip > 0) {
                val rest = rows.drop(named).map { Triple(it.optString("label"), it.optDouble("amount", 0.0), fill(it)) } +
                    if (moreCount > 0) listOf(Triple("$moreCount smaller", more, SMALLER)) else emptyList()
                val widths = LookMap.shareOut(
                    (area.w - gap * (rest.size - 1)).toDouble(), rest.map { it.second }, rest.map { 6.0 }
                )
                var x = 0f
                rest.forEachIndexed { i, (label, amount, tone) ->
                    val at = LookMap.Rect(x, area.h - strip, widths[i].toFloat(), strip)
                    out += p.block(at, mw, mh, LookParts.Fills.SOLID, tone, label, WidgetKit.rupees(amount))
                    x += widths[i].toFloat() + gap
                }
            }
            out += striped(own)
            return out
        }

        /** The month as a star with a planet for each category, sized by its
         * money, and the names beside it. */
        private fun system(
            rows: List<JSONObject>,
            more: Double,
            moreCount: Int,
            spentWords: String,
            name: String,
            figure: String,
            bad: Tone?,
            budget: String?,
            low: Boolean,
        ): RemoteViews {
            val v = p.views(R.layout.look_system)
            val mw = p.w - 12f
            val mh = p.h - 12f
            // The list alone where the names would have no room beside a sky.
            val rest = rows.drop(3).sumOf { it.optDouble("amount", 0.0) } + more
            val widest = (rows.map { it.optString("amountLabel") } + WidgetKit.rupees(rest))
                .maxOf { p.width(it, 15f, true) }
            val listed = mw * 11 / 20 - 12 - 30 - 8 - widest - p.width("${rows.size + moreCount} smaller", 15f, true)
            val own = mw * 11 / 20 - 12 - 8 - p.width(figure, 15f, true) - p.width(name, 15f, true)
            val sky = listed >= 0 && own >= 0
            with(p) {
                v.show(R.id.lw_sky, sky)
                if (sky) {
                    val sw = mw * 9 / 20
                    val words = line(14f)
                    val named = mh >= 80
                    v.words(R.id.lw_star_words, if (named) spentWords else "", look.mute)
                    small(listOf(spentWords), sw)?.let { v.size(R.id.lw_star_words, it.second) }
                    val sh = if (named) mh - words - 2 else mh
                    val s = min(sw, sh)
                    val cx = sw / 2
                    val cy = sh / 2
                    val star = s * 0.66f
                    v.setImageViewResource(R.id.lw_star, starArt(low))
                    v.pad(R.id.lw_star_box, cx - star / 2, cy - star / 2, cx - star / 2, mh - cy - star / 2)
                    // The words close under the orbits.
                    v.pad(R.id.lw_star_words, 0f, 0f, 0f, max(0f, mh - cy - s / 2 - words - 6))
                    v.pad(R.id.lw_orbits, cx - s / 2, cy - s / 2, cx - s / 2, mh - cy - s / 2)
                    val top = rows.firstOrNull()?.optDouble("amount", 0.0) ?: 0.0
                    // The largest planet, and the same area for the same money
                    // whichever category it is.
                    val largest = s * 0.27f
                    val rx = min(sw * 0.42f, s * 0.72f)
                    val ry = s * 0.37f
                    val planets = rows.take(PLACES.size).mapIndexed { i, o ->
                        val a = Math.toRadians(PLACES[i])
                        planet(
                            cx + rx * cos(a).toFloat(), cy + ry * sin(a).toFloat(),
                            max(5f, largest * LookParts.across(o.optDouble("amount", 0.0) / top)),
                            sw, mh, fill(o), o.optInt("planet")
                        )
                    }
                    v.put(R.id.lw_planets, *planets.toTypedArray())
                }
                // What matters most keeps its row: the striped block's words.
                val spare = mw - 12 - width(name, 15f, true) - width(figure, 15f, true) - 14
                val told = sky && mh >= 80 || name == "Spent"
                val beside = if (told || width(spentWords, 14f) > spare) "" else spentWords
                // Under it what was spent, where nothing else says it, and
                // the budget while the balance comes first.
                val tight = max(22f, line(15f))
                val under = small(
                    when {
                        told || beside.isNotEmpty() -> listOfNotNull(budget)
                        else -> listOfNotNull(budget?.let { "$spentWords, $it" }, spentWords)
                    },
                    (if (sky) mw * 11 / 20 else mw) - 16, mh - 2 * tight
                )
                val rowsOwn = listOfNotNull(
                    line(null, name, beside, figure, bad, high = 22f), under?.let { small(it.first, look.ink, it.second) },
                )
                val free = mh - tight - (under?.let { line(it.second) } ?: 0f)
                val all = rows.size + if (moreCount > 0) 1 else 0
                // Rows closer together rather than no category named.
                val high = if (all == 0 || free / lineHeight >= 2) lineHeight else tight
                val fits = max(1, (free / high).toInt())
                val shown = if (all <= fits) rows.size else fits - 1
                val rest = rows.drop(shown)
                val restCount = rest.size + moreCount
                fun named(o: JSONObject, meta: String) = line(
                    LookParts.Mark(fill(o), 0, o.optInt("planet"), o.optString("label")),
                    o.optString("label"), meta, o.optString("amountLabel"), high = high
                )
                val list = (if (shown == 0 && rows.isNotEmpty()) {
                    listOf(named(rows[0], if (restCount > 1) "+${restCount - 1}" else ""))
                } else rows.take(shown).map { named(it, "") } + if (restCount == 0) emptyList() else listOf(
                    line(
                        LookParts.Mark(SMALLER, 0, 2, ""), "$restCount smaller", "",
                        WidgetKit.rupees(rest.sumOf { it.optDouble("amount", 0.0) } + more), high = high
                    )
                )) + rowsOwn
                v.put(R.id.lw_system_rows, *list.toTypedArray())
            }
            return v
        }

        private fun today(): RemoteViews {
            val t = data?.optJSONObject("today")
            val fresh = t != null && t.optLong("day", -1) == today
            val spent = if (fresh) t.optDouble("spent", 0.0) else 0.0
            val count = if (fresh) t.optInt("count", 0) else 0
            val pending = HomeWidgets.toReview(data)
            val amount = HomeWidgets.reviewAmount(data)
            val payments = if (count == 0) "no payments yet" else "$count payment${if (count == 1) "" else "s"}"
            val balance = extra?.takeIf { it.has("balance") }?.optDouble("balance")
            val waits = if (pending > 0) "$pending to review" else ""
            val subs = when {
                t == null -> listOf("Open the app once to start")
                balance != null -> {
                    val b = "Balance ${LookParts.signed(balance)}"
                    listOf(listOf("today. $b", waits), listOf(b, waits))
                        .map { l -> l.filter { it.isNotEmpty() }.joinToString(". ") }
                }
                pending > 0 -> listOfNotNull(
                    if (amount.isEmpty()) null else "today, $payments, $waits, $amount",
                    if (amount.isEmpty()) "today, $payments, $waits" else "today, $waits, $amount",
                    "today, $waits", waits,
                )
                else -> listOf("today, $payments", "today")
            }
            val figure = if (t != null && spent >= 0.5) t.optString("spentLabel") else "₹0"
            val add = context.getString(R.string.home_widget_add)
            val button = p.button(
                add, context.getString(R.string.shortcut_add_expense),
                open(QuickActions.ADD_EXPENSE, HomeWidgets.PURPOSE_ADD), true, p.h.toFloat()
            )
            return actionCard(
                open(QuickActions.OPEN_TODAY), figure, subs, waits, listOf(button), p.buttonWidth(add),
                if (balance != null) look.out else null,
                if (balance != null) "Balance ${LookParts.signed(balance)}" else "",
            )
        }

        /** A widget one row high: words that open [open], then [buttons].
         * [waits] joins the figure where there is no room for a second line,
         * or where [under] takes that line. */
        private fun actionCard(
            open: PendingIntent,
            figure: String,
            subs: List<String>,
            waits: String,
            buttons: List<RemoteViews>,
            taken: Float,
            subTone: Tone?,
            under: String,
        ): RemoteViews {
            val v = p.views(R.layout.look_action_widget)
            p.ground(v)
            v.setOnClickPendingIntent(R.id.hw_root, open)
            with(p) {
                v.show(R.id.lw_open)
                v.setOnClickPendingIntent(R.id.lw_open, open)
                val wide = inner - taken - 8
                val high = h - 2f * 4
                val both = pair(figure, subs, wide, high)
                val split = if (both != null || under.isEmpty() || waits.isEmpty()) null
                else beside(figure, ", $waits", under, wide, high)
                val two = both ?: split?.let { Triple(it.second, under, it.third) }
                    ?: pair(figure, listOf(under, waits).filter { it.isNotEmpty() } + "", wide, high)
                // One line where there is room for no more.
                fun size(text: String) = figures().firstOrNull { line(it, true) <= high && width(text, it, true) <= wide }
                val long = "$figure, $waits"
                val words = if (two == null && waits.isNotEmpty() && size(long) != null) long else figure
                v.words(R.id.lw_big, split?.first ?: words, look.ink)
                v.size(R.id.lw_big, two?.first ?: size(words) ?: figures().last())
                v.words(R.id.lw_sub, two?.second.orEmpty(), subTone ?: look.mute)
                v.size(R.id.lw_sub, two?.third ?: 14f)
                v.put(R.id.lw_buttons, *buttons.toTypedArray())
                v.put(R.id.lw_buttons_wide)
            }
            return v
        }

        private fun actions(): RemoteViews {
            val v = p.views(R.layout.look_action_widget)
            p.ground(v)
            val each = (p.inner - 18) / 3
            val full = listOf(
                context.getString(R.string.home_widget_action_expense),
                context.getString(R.string.home_widget_action_income),
                context.getString(R.string.look_widget_read_sms),
            )
            // The shorter words where the longer would be cut or tiny.
            val brief = listOf(full[0].removePrefix("− "), full[1].removePrefix("+ "), "SMS")
            val (words, sp) = listOf(full, brief).firstNotNullOfOrNull { all ->
                listOf(15f, 14f, 13f, 12f).firstOrNull { s -> all.all { p.width(it, s, true) + 18 <= each } }
                    ?.let { all to it }
            } ?: (brief to 11f)
            val high = p.h.toFloat()
            fun button(i: Int, spoken: Int, action: String, purpose: Int) = p.button(
                words[i], context.getString(spoken), open(action, purpose), i == 0, high, true, sp = sp
            )
            with(p) {
                v.show(R.id.lw_open, false)
                v.put(R.id.lw_buttons)
                v.put(
                    R.id.lw_buttons_wide,
                    button(0, R.string.shortcut_add_expense, QuickActions.ADD_EXPENSE, HomeWidgets.PURPOSE_ADD),
                    button(1, R.string.shortcut_add_income, QuickActions.ADD_INCOME, HomeWidgets.PURPOSE_INCOME),
                    button(2, R.string.shortcut_import_sms, QuickActions.IMPORT_SMS, HomeWidgets.PURPOSE_IMPORT),
                )
            }
            return v
        }

        private fun search(): RemoteViews {
            val v = p.views(R.layout.look_action_widget)
            p.ground(v)
            val open = open(QuickActions.OPEN_SEARCH)
            v.setOnClickPendingIntent(R.id.hw_root, open)
            val high = p.h.toFloat()
            val room = p.inner - 48 - 6 - 12
            val hint = listOf(
                context.getString(R.string.home_widget_search_hint), "Search payments, people", "Search",
            ).let { all -> all.firstOrNull { p.width(it, 15f, true) <= room } ?: all.last() }
            with(p) {
                v.show(R.id.lw_open, false)
                v.put(
                    R.id.lw_buttons_wide,
                    button(hint, context.getString(R.string.home_widget_search_hint), open, false, high, true),
                    button(
                        "+", context.getString(R.string.shortcut_add_expense),
                        open(QuickActions.ADD_EXPENSE, HomeWidgets.PURPOSE_ADD), true, high,
                        sp = if (p.line(20f, true) <= high - 8) 20f else 12f
                    ),
                )
                v.put(R.id.lw_buttons)
            }
            return v
        }

        // --- lists -----------------------------------------------------------

        /** [rows] under [title], as many as fit. Each draws itself roomy or
         * not, for the height it is given. */
        private fun list(
            open: PendingIntent,
            title: String,
            side: List<String>,
            rows: List<(Boolean, Float) -> RemoteViews>,
            comet: Boolean = false,
        ): RemoteViews {
            val headDp = p.line(15f, true) + 4
            // One row and no header rather than a header alone.
            val head = headDp + p.lineHeight <= p.room
            val free = p.room - if (head) headDp else 0f
            val roomy = head && rows.size * p.roomyHeight <= free
            val fit = min(rows.size, if (head) (free / p.lineHeight).toInt() else 1)
            // The rows share the room, so none of it lies empty under them.
            val each = if (roomy) min(68f, free / fit) else min(p.lineHeight + 8, max(p.lineHeight, free / fit))
            val v = p.card(
                open, title, side,
                pieces = listOf(LookParts.Piece(each * fit - 4, 80, box(rows.take(fit).map { it(roomy, each) }))),
                headKeep = 70, gap = 6f,
            )
            if (comet && head) {
                p.comet(v, p.inner - p.width(title, 15f, true) - (side.maxOfOrNull { p.width(it, 14f) } ?: 0f))
            }
            return v
        }

        /** Rows one under another as one part. */
        private fun box(rows: List<RemoteViews>): RemoteViews {
            val v = p.views(R.layout.look_rows)
            with(p) { v.put(R.id.lw_rows, *rows.toTypedArray()) }
            return v
        }

        private fun mark(o: JSONObject): LookParts.Mark {
            val card = o.optString("icon") == "card" && !o.has("fill")
            return LookParts.Mark(
                if (card) LookParts.BILL else fill(o, look.panel),
                WidgetKit.icon(o.optString("icon")),
                if (o.has("planet")) o.optInt("planet") else null,
                if (card) "Card bill" else o.optString("cat"),
            )
        }

        private fun upcoming(): RemoteViews {
            val open = open(QuickActions.OPEN_UPCOMING)
            if (data == null) return p.note(open, setUp())
            val rows = (data.optJSONArray("upcoming").objects() + extra?.optJSONArray("upcoming").objects())
                .filter { it.optLong("dueDay", today) - today >= -HomeWidgets.BILL_GRACE_DAYS }
            if (rows.isEmpty()) return p.note(open, "Nothing due soon.")
            val due = extra?.optJSONArray("dueDays").doubles()
                .count { it.toLong() - today >= -HomeWidgets.BILL_GRACE_DAYS }
            val views = rows.map { o ->
                val day = o.optLong("dueDay", today)
                val days = day - today
                val date = LocalDate.ofEpochDay(day)
                val urgent = days <= o.optInt("urgentDays", -1)
                val m = mark(o)
                val amount = if (o.isNull("amountLabel")) "" else o.optString("amountLabel")
                val metas = when {
                    days < 0 -> listOf("Overdue since ${date.format(monthDay)}", "Overdue")
                    days == 0L -> listOf("Today")
                    days == 1L -> listOf("Tomorrow")
                    else -> listOf(date.format(dayMonthDay), date.format(monthDay))
                }
                val name = o.optString("label")
                val long = if (m.name.isEmpty()) emptyList() else listOf("${metas[0]}, ${m.name}")
                row(
                    LookParts.Mark(m.fill, m.icon, m.world, m.name, comet = true),
                    name, long, metas, amount, look.money(o.optString("kind", "out")),
                    if (urgent) look.out else null, warn = urgent || days < 0,
                    // More than its colour says that a bill is close, where
                    // the words are only a date.
                    dot = if (urgent && days > 1) LookParts.Dot(look.out, "due soon") else null,
                )
            }
            return list(open, "Upcoming", listOf("${max(due, rows.size)} due"), views, comet = true)
        }

        /** A row for [list]: [metas] after the name, or under it where rows
         * are roomy, with [long] first where there is room for more. */
        private fun row(
            mark: LookParts.Mark?,
            name: String,
            long: List<String>,
            metas: List<String>,
            amount: String,
            amountTone: Tone? = null,
            metaTone: Tone? = null,
            warn: Boolean = false,
            dot: LookParts.Dot? = null,
        ): (Boolean, Float) -> RemoteViews = { roomy, high ->
            if (roomy) p.line(
                mark, name, "", amount, amountTone, metaTone, dot, roomy = true, high = high,
                under = p.fitting(
                    long + metas,
                    p.inner - (if (mark == null) 0 else 46) - p.width(amount, 19f, true) - 8,
                ),
            ) else p.line(
                mark, name,
                meta(name, amount, (if (look.space) long else emptyList()) + metas, warn, if (dot == null) 0f else 11f),
                amount, amountTone, metaTone, dot, high = high,
            )
        }

        /** The words after a row's name: the longest of [texts] that leaves
         * the name whole, else the shortest; none where the name would keep
         * next to nothing, unless they [warn]. [taken]: a dot's room. */
        private fun meta(
            name: String, amount: String, texts: List<String>, warn: Boolean = false, taken: Float = 0f,
        ): String {
            val room = p.inner - 32 - taken - p.width(name, 15f, true) - 6 -
                (if (amount.isEmpty()) 0f else p.width(amount, 15f, true) + 8)
            val text = p.fitting(texts, room)
            val whole = p.width(name, 15f, true)
            val kept = whole + room - p.width(text, 14f)
            return if (warn || kept >= min(whole, NAME_LEAST)) text else ""
        }

        private fun recent(): RemoteViews {
            val open = open(QuickActions.OPEN_TRANSACTIONS)
            if (data == null) return p.note(open, setUp())
            val rows = data.optJSONArray("recent").objects() + extra?.optJSONArray("recent").objects()
            if (rows.isEmpty()) return p.note(open, "No transactions yet.")
            val pending = HomeWidgets.toReview(data)
            val views = rows.map { o ->
                val merchant = if (o.isNull("merchant")) "" else o.optString("merchant")
                val name = merchant.ifEmpty { o.optString("label") }
                val day = HomeWidgets.dayName(o.optLong("day", -1), o.optString("dateLabel"))
                val time = if (o.isNull("timeLabel")) "" else o.optString("timeLabel")
                val at = if (day == "Today" && time.isNotEmpty()) time else day
                val amount = o.optString("amountLabel")
                val cat = o.optString("cat")
                row(
                    mark(o), name, if (merchant.isEmpty()) emptyList() else listOf("$cat, $at"), listOf(at),
                    amount, look.money(o.optString("kind")),
                    dot = if (o.optBoolean("unseen", false)) LookParts.Dot(look.ink, "new") else null,
                )
            }
            return list(
                open, context.getString(R.string.home_widget_recent_title),
                if (pending == 0) emptyList() else listOf(
                    HomeWidgets.reviewLabel(pending, HomeWidgets.reviewAmount(data)).replace(" · ", ", "),
                    "$pending to review",
                ),
                views
            )
        }

        private fun checks(): RemoteViews {
            val open = open(QuickActions.OPEN_TRANSACTIONS)
            val block = data?.optJSONObject("checks") ?: return p.note(open, setUp())
            val kept = HomeWidgets.keptPayloads(context).toSet()
            fun keepOf(o: JSONObject) = if (o.isNull("keep")) "" else o.optString("keep")
            val all = block.optJSONArray("rows").objects()
            val rows = all.filter { keepOf(it).isEmpty() || keepOf(it) !in kept }
            val waiting = max(block.optInt("count", 0) - (all.size - rows.size), 0)
            val title = context.getString(R.string.home_widget_checks_title)
            if (waiting == 0) {
                return p.card(
                    open, title,
                    figure = LookParts.Figure(
                        context.getString(R.string.home_widget_checks_done), look.income,
                        subs = listOf(context.getString(R.string.home_widget_checks_open)),
                        sub2 = listOf(
                            context.getString(R.string.home_widget_checks_done_hint),
                            "Guessed imports show here with Keep.",
                            "Guesses show here.",
                        ),
                        sizes = listOf(24f, 22f, 20f, 18f),
                    ),
                )
            }
            val headDp = p.line(15f, true) + 1
            // Three at the most, each with numbers of its own for its taps;
            // a tall widget sets them further apart.
            val rowDp = max(
                max(48f, p.line(15f) + p.line(14f) + 2),
                if (p.tall) min(84f, (p.room - headDp - p.moreHeight) / min(waiting, 3)) else 0f
            )
            val head = headDp + rowDp <= p.room
            val (shown, more) = p.rowsIn(p.room - if (head) headDp else 0f, waiting, rowDp, 3)
            val pieces = rows.take(shown).mapIndexed { i, o ->
                val merchant = if (o.isNull("merchant")) "" else o.optString("merchant")
                val label = o.optString("label")
                val guessed = o.optBoolean("guessed", false)
                val keep = keepOf(o)
                val row = open(QuickActions.OPEN_TX_PREFIX + o.optString("id"), HomeWidgets.PURPOSE_CHECK_ROW + i)
                val can = guessed && keep.isNotEmpty()
                val word = context.getString(if (can) R.string.home_widget_checks_keep else R.string.look_widget_sort)
                val button = p.button(
                    // What was guessed is what Keep keeps.
                    word, if (can) "$word ${merchant.ifEmpty { label }} as $label" else "$word ${merchant.ifEmpty { label }}",
                    if (can) HomeWidgets.keepTap(context, id, i, keep, o.optInt("noteId", 0)) else row,
                    can, 48f, drawn = 34f, sp = 14f
                )
                val name = merchant.ifEmpty { label }
                val amount = o.optString("amountLabel")
                val room = p.inner - 30 - p.buttonWidth(word, 14f) - 8
                // The guess has a line of its own beside Keep; only the name
                // gives way.
                val (what, whatSp) = (if (guessed) listOf("guessed $label", label) else listOf("to sort")).let { texts ->
                    listOf(14f, 12f).firstNotNullOfOrNull { sp ->
                        texts.firstOrNull { p.width(it, sp) <= room }?.let { it to sp }
                    } ?: (texts.last() to 12f)
                }
                val amountSp = p.rowSp(amount, room - 24, 14f)
                val v = p.line(
                    mark(o), name, p.bold(amount, true), "", metaTone = look.ink, button = button,
                    under = what, underSp = min(whatSp, amountSp), high = rowDp, metaSp = amountSp,
                    nameSp = if (amountSp < 14f) amountSp else 15f,
                )
                with(p) { look.ink(v, R.id.lw_under, look.mute) }
                v.setOnClickPendingIntent(R.id.lw_line, row)
                LookParts.Piece(rowDp - 4, 80, v)
            }
            val left = waiting - min(shown, rows.size)
            val tail = if (!more && left <= 0) emptyList() else {
                val v = p.more(left)
                v.setOnClickPendingIntent(
                    R.id.lw_line, open(QuickActions.OPEN_CHECKS, HomeWidgets.PURPOSE_CHECKS_MORE)
                )
                listOf(LookParts.Piece(p.moreHeight - 4, 78, v))
            }
            return p.card(open, title, listOf("$waiting"), pieces = pieces + tail, headKeep = 79, gap = 0f)
        }

        // --- bills -----------------------------------------------------------

        /** The next big bill, from the fullest words to the fewest, its
         * amount never without its name. */
        private fun nextBill(bills: JSONObject): List<String> {
            val o = HomeWidgets.nextBill(bills) ?: return emptyList()
            val day = o.optLong("dueDay")
            val at = HomeWidgets.dueName(day, LocalDate.ofEpochDay(day).format(dayMonthDay))
            val short = HomeWidgets.dueName(day, LocalDate.ofEpochDay(day).format(monthDay))
            val bill = "${o.optString("label")} ${o.optString("amountLabel")}"
            return listOf("$bill, $at", "$bill, $short", bill)
        }

        private fun bigBills(): RemoteViews {
            val open = open(QuickActions.OPEN_BIG_BILLS)
            val bills = data?.optJSONObject("bigBills")
                ?: return p.note(open, HomeWidgets.bigBillsEmpty(context, data))
            val next = nextBill(bills)
            val v = p.card(
                open, context.getString(R.string.home_widget_big_bills_title),
                listOf("${bills.optString("yearlyLabel")} a year"),
                figure = LookParts.Figure(
                    bills.optString("monthlyLabel"), look.ink,
                    subs = listOf("to set aside each month", "a month"),
                    sub2 = next.take(1).map { "Next: $it" } + next,
                ),
                fill = LookParts.Fill(p.line(14f) + 21, 40, false) { high ->
                    p.columns(HomeWidgets.billsByMonth(bills), HomeWidgets.monthInitials(), LookParts.BILL, high)
                },
                lean = lean,
            )
            p.comet(v)
            return v
        }

        private fun bigBillsCompact(): RemoteViews {
            val open = open(QuickActions.OPEN_BIG_BILLS)
            val bills = data?.optJSONObject("bigBills")
                ?: return p.note(open, HomeWidgets.bigBillsEmpty(context, data))
            val next = nextBill(bills)
            val subs = (if (next.isEmpty()) listOf("a month. ${bills.optString("yearlyLabel")} a year")
            else next.map { "a month. Next: $it" } + next.map { "a month. $it" }) + listOf("a month for big bills", "a month")
            return p.card(
                open,
                figure = LookParts.Figure(
                    bills.optString("monthlyLabel"), look.ink,
                    subs = if (p.oneLine) emptyList() else subs,
                    tails = if (!p.oneLine) emptyList() else next.map { LookParts.Tail("a month", it) } +
                        LookParts.Tail("a month") + LookParts.Tail("a month", sp = 12f),
                ),
            )
        }

        private fun week(full: Boolean): RemoteViews {
            val open = open(QuickActions.OPEN_WEEKLY_DIGEST)
            val w = data?.optJSONObject("week")?.let { HomeWidgets.weekView(it) }
            HomeWidgets.weekEmpty(context, w)?.let { return p.note(open, it) }
            w!!
            val figure = if (w.spent >= 0.5) w.spentLabel else "₹0"
            val usual = w.usual
            val over = usual != null && w.spent - usual >= 1
            if (!full) {
                val part = when {
                    usual == null -> null
                    usual > 0 -> w.spent / usual
                    else -> if (w.spent >= 0.5) 1.0 else 0.0
                }
                // The usual week and being over it stay longest.
                val tails = if (usual == null) listOf(LookParts.Tail("this week")) else {
                    val u = "usual ${WidgetKit.rupees(usual)}"
                    if (over) listOf(
                        LookParts.Tail("this week", "${WidgetKit.rupees(w.spent - usual)} over $u", tone = look.out),
                        LookParts.Tail("this week", "over $u", tone = look.out),
                        LookParts.Tail("", "over $u", tone = look.out),
                        LookParts.Tail("", "over $u", 12f, look.out),
                        LookParts.Tail("", "over usual", 12f, look.out),
                        LookParts.Tail("", "over", 12f, look.out),
                    ) else listOf(
                        LookParts.Tail("this week", u), LookParts.Tail("", u), LookParts.Tail("", u, 12f),
                    )
                }
                return p.card(
                    open,
                    figure = LookParts.Figure(figure, look.ink, tails = tails),
                    pieces = if (part == null) emptyList() else listOf(
                        LookParts.Piece(p.barHeight(false, false), 58, p.bar(part, if (over) look.out else look.bar))
                    ),
                )
            }
            val review = HomeWidgets.reviewLabel(w.toReview, w.reviewAmount).replace(" · ", ", ")
            val short = "${w.toReview} to review"
            val figureDp = p.width(figure, 24f, true) + 10
            val text = if (p.buttonWidth(review, 14f) + figureDp <= p.inner) review else short
            val button = if (w.toReview == 0) null else p.button(
                text, review, open(QuickActions.OPEN_REVIEW, HomeWidgets.PURPOSE_REVIEW), false, 48f,
                drawn = 34f, sp = 14f
            )
            val side = when {
                usual == null -> listOf("no usual week yet")
                abs(w.spent - usual) < 1 -> listOf("about the same as usual", "as usual")
                over -> listOf("${WidgetKit.rupees(w.spent - usual)} over usual", "over usual")
                else -> listOf("${WidgetKit.rupees(usual - w.spent)} under usual", "under usual")
            }
            val sort = if (w.toSort.isEmpty()) null else "incl. ${w.toSort} to sort"
            val usualWords = usual?.let { "usual ${WidgetKit.rupees(it)}" }
            val names = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
            return p.card(
                open, context.getString(R.string.home_widget_week_title), side,
                figure = LookParts.Figure(
                    figure, look.ink,
                    subs = listOfNotNull(
                        if (sort != null && usualWords != null) "$usualWords, $sort" else null,
                        sort ?: usualWords, usualWords,
                        // Beside the review button there may be room for
                        // neither: a cut figure says a wrong one.
                        if (button != null) "" else null,
                    ),
                    button = button, buttonWidth = p.buttonWidth(text, 14f),
                ),
                fill = LookParts.Fill(p.line(14f) + 21, 40, false) { high ->
                    val labels = if (p.width("Wed", 14f, true) <= p.inner / 7) names else names.map { it.take(1) }
                    p.columns(w.byDay, labels, look.bar, high, strong = w.today)
                },
                lean = lean,
            )
        }

        // --- money ahead, in accounts and between people ----------------------

        private fun accounts(): RemoteViews {
            val open = open(QuickActions.OPEN_ACCOUNTS)
            if (data == null) return p.note(open, setUp())
            val picked = AccountsWidgetProvider.selectionOf(context, id).toSet()
            val all = data.optJSONArray("accounts").objects().filter { it.optString("id") in picked }
                .sortedByDescending { it.optDouble("weight", 0.0) }
            if (all.isEmpty()) return p.note(open, context.getString(R.string.home_widget_accounts_empty))
            val mw = p.w - 12f
            val mh = p.h - 12f
            fun spentOf(o: JSONObject): String {
                val over = if (o.optString("kind") == "card") {
                    !o.isNull("cycleEnd") && o.optLong("cycleEnd") < today
                } else pastMonth
                return if (over) WidgetKit.rupees(0.0) else o.optString("spentLabel")
            }
            fun figure(o: JSONObject) = when {
                !o.has("figure") -> "${spentOf(o)} spent"
                o.optString("fill") == "owed" -> "−${o.optString("figure")}"
                else -> o.optString("figure")
            }

            // The app writes a size below nothing for one no payments use
            // (accountBlock).
            fun counted(o: JSONObject) = o.optDouble("weight", 0.0) >= 0
            val least = p.blockLeastHeight
            var shown = min(all.size, 6)
            var placed: List<LookMap.Rect>? = null
            var strip = 0f
            while (shown >= 1) {
                strip = if (shown < all.size) p.line(14f) + 4 else 0f
                val part = all.take(shown)
                val leastW = part.maxOf { p.blockLeast(it.optString("name").take(9), figure(it), mw / 2 - 2) }
                // Room for "Not counted" under an amount, where all stay.
                val highs = if (part.all(::counted)) listOf(least)
                else listOf(least + p.line(12f), p.blockHeldHeight, least)
                placed = highs.firstNotNullOfOrNull { high ->
                    LookMap.blocks(
                        part.map { it.optDouble("weight", 0.0) }, mw,
                        mh - if (strip > 0) strip + LookMap.GAP else 0f, 4, leastW, high
                    )
                }
                if (placed != null) break
                shown--
            }
            if (placed == null) {
                shown = 1
                strip = 0f
                placed = listOf(LookMap.Rect(0f, 0f, mw, mh))
            }
            val out = placed.mapIndexed { i, at ->
                val o = all[i]
                val low = o.optBoolean("low", false)
                val left = o.optString("leftLabel")
                p.block(
                    at, mw, mh,
                    when (o.optString("fill")) {
                        // Out's colour never stands on a colour: a balance
                        // below zero gets the plain block in space.
                        "yours" -> if (low && look.space) LookParts.Fills.PLAIN else LookParts.Fills.YOURS
                        "owed" -> LookParts.Fills.SOLID
                        else -> LookParts.Fills.PLAIN
                    },
                    if (o.optString("fill") == "owed") LookParts.OWED else null,
                    o.optString("name"), figure(o),
                    when {
                        !o.has("figure") -> emptyList()
                        !counted(o) -> listOf("Not counted. No payments use it", "Not counted")
                        o.optString("kind") == "card" && left.isNotEmpty() ->
                            listOf("${spentOf(o)} spent, $left left to use", "$left left to use", "$left left")
                        else -> listOf("${spentOf(o)} spent this month", "${spentOf(o)} spent")
                    },
                    if (low) look.out else null,
                    figureSp = 20f, hold = !counted(o),
                )
            }.toMutableList()
            if (strip > 0) {
                out += p.block(
                    LookMap.Rect(0f, mh - strip, mw, strip), mw, mh, LookParts.Fills.PLAIN, look.bg, "", ""
                ).also {
                    // One line of words, with no room for a block's padding.
                    it.setViewPadding(R.id.lw_block_words, p.px(8f), p.px(2f), p.px(8f), 0)
                    with(p) {
                        it.show(R.id.lw_block_words)
                        it.show(R.id.lw_block_fill, false)
                        it.words(R.id.lw_block_name, "+${all.size - shown} more", look.mute)
                        it.show(R.id.lw_block_figure, false)
                    }
                }
            }
            return p.map(open, out)
        }

        private fun expected(full: Boolean): RemoteViews {
            val open = open(QuickActions.OPEN_AHEAD)
            val days = HomeWidgets.aheadDays(data) ?: return p.note(open, setUp())
            val low = HomeWidgets.lowestIndex(days)
            val (date, balance) = days[low]
            val figure = LookParts.signed(balance)
            val tone = if (balance < 0) look.out else look.ink
            val title = "Lowest in ${HomeWidgets.daysName(days.size)}"
            if (!full) {
                val v = p.card(
                    open,
                    figure = LookParts.Figure(
                        figure, tone,
                        subs = listOf(
                            "lowest, ${date.format(dayMonthDay)}", "lowest, ${date.format(monthDay)}", "lowest",
                        ),
                        sizes = SMALL,
                    ),
                )
                v.setContentDescription(R.id.hw_root, "$title: $figure, ${date.format(dayMonthDay)}")
                return v
            }
            val last = days.last()
            // The lowest day's date first, then the ends, then a week apart.
            val ticks = (listOf(low, 0, days.size - 1) + (7 until days.size step 7)).distinct()
                .map { LookParts.Tick(it, days[it].first.format(monthDay), it == low) }
            return p.card(
                open, title, listOf(date.format(dayMonthDay), date.format(monthDay)),
                figure = LookParts.Figure(
                    figure, tone,
                    subs = listOf(
                        "${LookParts.signed(last.second)} expected on ${last.first.format(monthDay)}",
                        "${LookParts.signed(last.second)} on ${last.first.format(monthDay)}",
                    ),
                ),
                fill = LookParts.Fill(p.line(14f) + 21, 40, false) { high ->
                    // A column a day, so the days between two balances show.
                    listOf(p.chart(days.map { it.second }, ticks, high) { if (it == low) look.ink else look.bar })
                },
                lean = lean,
            )
        }

        private fun cardCycle(): RemoteViews {
            val picked = CardCycleWidgetProvider.selectionOf(context, id)
            val c = data?.optJSONArray("cards").objects().firstOrNull { it.optString("id") == picked }
            if (c == null) {
                return if (data == null) p.note(open(QuickActions.OPEN_ACCOUNTS), setUp())
                else p.note(HomeWidgets.pickCard(context, id), context.getString(R.string.home_widget_card_empty))
            }
            fun day(key: String) = if (c.isNull(key)) null else c.optLong(key)
            val ended = day("cycleEnd")?.let { it < today } == true
            val spentLabel = if (ended) WidgetKit.rupees(0.0) else c.optString("spentLabel").ifEmpty { "₹0" }
            val rewards = if (ended || c.isNull("rewardsLabel")) null else c.optString("rewardsLabel")
            val limitLabel = if (ended) "" else c.optString("limitLabel")
            val limit = c.optDouble("limit", 0.0).takeIf { !ended && !it.isNaN() && it > 0 }
            // As Classic: nothing before the bill day, then due, then overdue
            // for the week the app keeps showing it.
            val due = day("dueDay")?.takeIf { d ->
                day("billDay")?.let { today >= it } != false && d - today >= -HomeWidgets.BILL_GRACE_DAYS
            }
            val statement = day("statementDay")?.let { HomeWidgets.statementName(it) }
            fun at(d: Long, f: DateTimeFormatter) = LocalDate.ofEpochDay(d).format(f)
            val side = when {
                due == null -> listOf(statement.orEmpty())
                due >= today -> listOf("Bill due ${at(due, monthDay)}", "Due ${at(due, monthDay)}")
                else -> listOf("Overdue since ${at(due, monthDay)}", "Overdue")
            }
            val rowDp = if (p.tall) p.roomyHeight else p.lineHeight
            fun row(name: String, amount: String, tone: Tone? = null) =
                p.line(null, name, "", amount, tone, roomy = p.tall, high = rowDp)
            val rows = listOfNotNull(
                rewards?.let { row("Rewards so far", it, look.income) },
                day("cycleEnd")?.takeIf { it >= today }?.let {
                    row(if (c.has("statementDay")) "Cycle ends" else "Month ends", at(it, dayMonthDay))
                },
                // The header has one of the two.
                if (!p.tall || due == null || statement == null) null
                else row("Statement", statement.removePrefix("Statement ")),
            )
            val share = if (limit == null) 0.0 else c.optDouble("spent", 0.0) / limit
            return p.card(
                open(QuickActions.OPEN_CARD_PREFIX + c.optString("id")),
                c.optString("name"), side, if (due != null && due < today) look.out else null,
                figure = LookParts.Figure(
                    spentLabel, look.ink,
                    subs = listOfNotNull(
                        if (limitLabel.isEmpty()) null else "spent this cycle, of $limitLabel limit",
                        if (limitLabel.isEmpty()) null else "of $limitLabel limit",
                        "spent this cycle",
                    ).let { if (limitLabel.isEmpty()) listOf("spent this cycle") else it },
                ),
                pieces = rows.mapIndexed { i, v -> LookParts.Piece(rowDp - 4, 58 - 15 * i, v) } +
                    if (limit == null) emptyList() else listOf(
                        LookParts.Piece(
                            p.barHeight(p.tall, !p.tall), 45,
                            if (p.tall) p.bar(share, look.bar, "Spent of the limit", "${(share * 100).toInt()}%")
                            else p.bar(share, look.bar, low = true)
                        )
                    ),
                headKeep = 70,
                lean = lean,
            )
        }

        private fun trip(): RemoteViews {
            val block = data?.optJSONObject("trip")
            val open = open(
                if (block?.optBoolean("hasBudgets") == true && block.optBoolean("sectionVisible", true)) {
                    QuickActions.OPEN_BUDGETS
                } else QuickActions.OPEN_BUDGETS_TAB
            )
            if (block == null) return p.note(open, setUp())
            val trip = HomeWidgets.pickTrip(block.optJSONArray("trips"), today)
                ?: return p.note(open, context.getString(R.string.home_widget_trip_none))
            val start = trip.optLong("startDay")
            val end = trip.optLong("endDay")
            val days = (end - start + 1).toInt().coerceAtLeast(1)
            val limit = trip.optDouble("limit", 0.0)
            val spent = trip.optDouble("spent", 0.0)
            val name = trip.optString("name")
            val dates = HomeWidgets.tripDates(LocalDate.ofEpochDay(start), LocalDate.ofEpochDay(end))
            if (start > today) {
                val n = start - today
                return p.card(
                    open, name, listOf(if (n == 1L) "starts tomorrow" else "starts in $n days"),
                    figure = LookParts.Figure(
                        WidgetKit.rupees(limit), look.ink, subs = dates.map { "budget, $it" } + dates,
                    ),
                )
            }
            val byDay = trip.optJSONArray("byDay").doubles()
            val at = (today - start).toInt()
            val over = spent > limit + 0.5
            val left = if (over) "${WidgetKit.rupees(spent - limit)} over ${WidgetKit.rupees(limit)}"
            else "${WidgetKit.rupees(limit - spent)} left of ${WidgetKit.rupees(limit)}"
            val spentToday = "${WidgetKit.rupees(byDay.getOrElse(at) { 0.0 })} today"
            val values = List(days) { if (it <= at) byDay.getOrElse(it) { 0.0 } else null }
            return p.card(
                open, name, dates,
                figure = LookParts.Figure(
                    WidgetKit.rupees(spent), if (over) look.out else look.ink,
                    subs = listOf(left), subTone = if (over) look.out else null,
                    sub2 = listOf("day ${at + 1} of $days, $spentToday", spentToday),
                ),
                fill = LookParts.Fill(p.line(14f) + 21, 40, false) { high ->
                    // A column a day, and a week once there are more than 31,
                    // with as many dates under them as have room.
                    val step = if (days <= 31) 1 else 7
                    val columns = values.chunked(step)
                        .map { w -> if (w.all { it == null }) null else w.sumOf { it ?: 0.0 } }
                    fun date(i: Int, f: DateTimeFormatter) = LocalDate.ofEpochDay(start + i * step).format(f)
                    if (days <= 14) {
                        p.columns(columns, columns.indices.map { date(it, justDay) }, LookParts.BILL, high, strong = at)
                    } else {
                        val now = at / step
                        val picks = listOf(now, 0, columns.size - 1) +
                            if (step == 1) (7 until days step 7).toList() else columns.indices.toList()
                        listOf(
                            p.chart(
                                columns, picks.distinct().map { LookParts.Tick(it, date(it, monthDay), it == now) }, high,
                                if (step == 1) emptyList() else listOf("a column is a week", "by week"),
                            ) { LookParts.BILL }
                        )
                    }
                },
                lean = lean,
            )
        }

        private fun cash(): RemoteViews {
            val block = data?.optJSONObject("cash")
            val count = block?.optInt("count", 0) ?: 0
            val open = open(if (count > 0) QuickActions.OPEN_COUNT_CASH else QuickActions.OPEN_ACCOUNTS)
            if (block == null) return p.note(open, setUp())
            if (count == 0) return p.note(open, context.getString(R.string.home_widget_cash_none))
            val total = block.optDouble("total", 0.0)
            val figure = LookParts.signed(total)
            val title = context.getString(R.string.home_widget_cash_label)
            val tap = context.getString(R.string.home_widget_cash_count)
            val v = p.card(
                open, title,
                figure = LookParts.Figure(
                    figure, if (total < 0) look.out else look.ink, subs = listOf(tap), sizes = SMALL,
                ),
                headKeep = 40,
            )
            v.setContentDescription(R.id.hw_root, "$title: $figure. $tap")
            return v
        }

        private fun subscriptions(): RemoteViews {
            val open = open(QuickActions.OPEN_SUBSCRIPTIONS)
            val block = data?.optJSONObject("subscriptions") ?: return p.note(open, setUp())
            val stored = block.optJSONArray("rows").objects()
            val rows = stored.filter { it.optLong("dueDay", today) >= today - HomeWidgets.BILL_GRACE_DAYS }
            // The app sends the soonest ones and how many there are.
            val active = rows.size + max(0, (extra?.optInt("subscriptions", 0) ?: 0) - stored.size)
            if (rows.isEmpty()) return p.note(open, context.getString(R.string.home_widget_subs_none))
            val monthly = block.optDouble("monthly", 0.0)
            val savings = block.optDouble("savingsMonthly", 0.0)
            val views = rows.map { o ->
                val day = o.optLong("dueDay", today)
                val at = LocalDate.ofEpochDay(day)
                val rise = o.optDouble("rise", 0.0).takeIf { !it.isNaN() } ?: 0.0
                val note = when {
                    rise >= 0.5 -> ", up ${WidgetKit.rupees(rise)}"
                    o.optBoolean("savings", false) -> ", savings"
                    else -> ""
                }
                val name = o.optString("label")
                val amount = o.optString("amountLabel")
                row(
                    null, name, emptyList(), listOf(
                        HomeWidgets.dueName(day, at.format(dayMonthDay)) + note,
                        HomeWidgets.dueName(day, at.format(monthDay)) + note,
                        HomeWidgets.dueName(day, at.format(monthDay)),
                    ), amount
                )
            }
            val what = if (monthly >= 0.5) "a month" else "savings a month"
            return figureList(
                open, context.getString(R.string.home_widget_subs_label), listOf("$active active"),
                LookParts.Figure(
                    WidgetKit.rupees(if (monthly >= 0.5) monthly else savings), look.ink,
                    // On the figure's line, so that a renewal has room under it.
                    tails = listOf(LookParts.Tail(what), LookParts.Tail(what, sp = 12f)),
                ),
                views, active - rows.size, counted = true
            )
        }

        /** A figure over as many of [rows] as fit. The [last] of them come
         * last and stay when others go. [more]: how many more there are than
         * rows. [counted]: the header says how many there are. [bare]: the
         * title where no row fits, the first with room. */
        private fun figureList(
            open: PendingIntent,
            title: String,
            side: List<String>,
            figure: LookParts.Figure,
            rows: List<(Boolean, Float) -> RemoteViews>,
            more: Int,
            last: List<(Boolean, Float) -> RemoteViews> = emptyList(),
            counted: Boolean = false,
            bare: List<String> = listOf(title),
        ): RemoteViews {
            val all = rows.size + more
            val head = p.line(15f, true)
            fun free(sp: Float) = p.room - p.line(sp, true) - head - 4
            // A roomy widget has a large figure and shares the rest out.
            val lines = all + last.size
            val roomy = p.tall && more == 0 && lines * p.roomyHeight <= free(44f)
            // The rows' room with the figure at a middling size, or smaller
            // where none would fit.
            fun fit(sp: Float) = ((free(sp) / p.lineHeight).toInt() - last.size).coerceAtLeast(0)
            val fit = if (fit(24f) > 0) fit(24f) else fit(16f)
            val shown = when {
                roomy || all <= fit -> rows.size
                fit == 1 && counted -> 1
                else -> min(rows.size, max(0, fit - 1))
            }
            val tail: List<(Boolean, Float) -> RemoteViews> = if (shown == all || shown == 0 || fit == 1) emptyList()
            else listOf { r, h -> p.line(null, "+${all - shown} more", "", "", nameTone = look.mute, roomy = r, high = h) }
            val list = rows.take(shown) + tail + last
            val each = when {
                roomy -> min(68f, free(44f) / lines)
                p.tall && list.isNotEmpty() -> (free(44f) / list.size).coerceIn(p.lineHeight, p.lineHeight + 12)
                else -> p.lineHeight
            }
            return p.card(
                open, if (shown > 0) title else p.fitting(bare, p.inner - 8, 15f), side, figure = figure,
                pieces = if (list.isEmpty()) emptyList()
                else listOf(LookParts.Piece(each * list.size - 4, 62, box(list.map { it(roomy, each) }))),
                headKeep = 61,
            )
        }

        private fun owed(): RemoteViews {
            val open = open(QuickActions.OPEN_PEOPLE)
            val block = data?.optJSONObject("owed") ?: return p.note(open, setUp())
            val count = block.optInt("count", 0)
            val youOwe = block.optDouble("youOwe", 0.0)
            if (count == 0) {
                return p.note(
                    open,
                    if (youOwe > 0) context.getString(R.string.home_widget_owed_only_you, WidgetKit.rupees(youOwe))
                    else context.getString(R.string.home_widget_owed_none)
                )
            }
            val people = block.optJSONArray("people").objects()
            val mine = WidgetKit.rupees(youOwe)
            val owing = listOf("You owe", "Owe").firstOrNull {
                p.width(it, 15f, true) + 8 + p.width(mine, 15f, true) <= p.inner
            }
            return figureList(
                open, context.getString(R.string.home_widget_owed_title), emptyList(),
                LookParts.Figure(
                    WidgetKit.rupees(block.optDouble("total", 0.0)), look.income, sizes = SMALL,
                ),
                people.map { row(null, it.optString("name"), emptyList(), listOf(""), WidgetKit.rupees(it.optDouble("owed", 0.0))) },
                count - people.size,
                if (youOwe <= 0) emptyList()
                else if (owing != null) listOf(row(null, owing, emptyList(), listOf(""), mine, look.out))
                // As one run of words where the two do not fit apart.
                else listOf { _, _ -> p.small("Owe $mine", look.out) },
                // No room for a name: how many they are, in the title.
                bare = if (count == 1) listOfNotNull(
                    people.firstOrNull()?.optString("name")?.takeIf { it.isNotEmpty() }?.let { "$it owes you" }, "1 owes you"
                ) else listOf("$count people owe you", "$count owe you"),
            )
        }

        private fun cashbacks(): RemoteViews {
            val v = p.views(R.layout.look_list_widget)
            p.ground(v)
            v.setOnClickPendingIntent(R.id.hw_root, open(QuickActions.OPEN_ACCOUNTS))
            val rows = HomeWidgets.cashbackRows(data)
            HomeWidgets.cashbackList(context, v, id, "look")
            val counted = rows.orEmpty().filter { !it.isNull("rupees") }
            with(p) {
                v.words(R.id.lw_title, context.getString(R.string.home_widget_cashbacks_label), look.ink)
                v.words(
                    R.id.lw_side,
                    if (counted.isEmpty()) ""
                    else "≈ ${WidgetKit.rupees(counted.sumOf { it.optDouble("rupees", 0.0) })}",
                    look.income
                )
                val empty = rows.isNullOrEmpty()
                v.show(R.id.hw_list, !empty)
                v.words(R.id.lw_empty, if (empty) HomeWidgets.cashbackEmpty(context, data) else "", look.mute)
            }
            return v
        }

        // --- the month by day ------------------------------------------------

        private fun heatmap(): RemoteViews {
            val block = data?.optJSONObject("heatmap")
            val choice = block?.let {
                HeatmapWidgetProvider.choiceIn(it, HeatmapWidgetProvider.selectionOf(context, id))
            }
            val picked = choice?.optString("id").orEmpty()
            val open = open(QuickActions.OPEN_HEATMAP_PREFIX + picked)
            if (block == null || choice == null) return p.note(open, setUp())
            val days = if (pastMonth) null else choice.optJSONArray("days")
            val spend = HashMap<Int, Double>()
            val words = HashMap<Int, String>()
            for (i in 0 until (days?.length() ?: 0)) {
                val d = days?.optJSONArray(i) ?: continue
                spend[d.optInt(0)] = d.optDouble(1, 0.0)
                words[d.optInt(0)] = d.optString(2)
            }
            val bills = if (pastMonth) emptySet() else
                block.optJSONArray("bills").doubles().map { it.toInt() }.filter { it >= now.dayOfMonth }.toSet()
            val label = choice.optString("label")
            val total = choice.optString("total").takeIf { !pastMonth && it.isNotEmpty() }
                ?: context.getString(R.string.home_widget_heatmap_nothing)
            val lead = now.withDayOfMonth(1).dayOfWeek.value - 1
            val length = now.lengthOfMonth()
            val weeks = (lead + length + 6) / 7
            val cellW = p.inner / 7 - 4
            // A bill's dot stands under its date, whole.
            fun least(sp: Float) = max(20f, p.line(sp, true) + if (bills.isEmpty()) 6 else 11)
            // Large text: smaller dates rather than a card with none.
            val daySp = listOf(14f, 12f, 11f, 10f, 9f, 8f).let { all ->
                all.firstOrNull {
                    p.width("30", it, true) <= cellW &&
                        p.line(min(12f, it)) + weeks * least(it) + 6 <= p.room - p.line(15f, true)
                } ?: all.last()
            }
            val nameSp = min(12f, daySp)
            val nameDp = p.line(nameSp)
            val dayDp = p.line(daySp, true)
            val leastCell = least(daySp)
            val short = total.substringBefore(" ")
            // The total matters more than the month's name.
            val month = if (p.width(monthName, 15f, true) + 8 + p.width(short, 14f) <= p.inner) monthName
            else monthName.take(3)
            val long = "$label in $monthName"
            val both = p.width(long, 15f, true) + 8 + p.width(short, 14f) <= p.inner
            val v = p.card(
                open,
                title = if (picked.isEmpty()) month else if (both) long else label,
                side = listOf(total, short),
                headKeep = 90,
                figure = null,
                fill = if (cellW < 20) null else LookParts.Fill(nameDp + weeks * leastCell, 80, true) { high ->
                    val cellH = (high - nameDp) / weeks - 4
                    val widest = words.values.maxOfOrNull { p.width(it, 12f) } ?: 0f
                    val dot = if (words.keys.any { it in bills }) 5f else 0f
                    // Amounts on every day or on none, and with a star only
                    // where it keeps a readable size.
                    val amounts = widest > 0 && widest <= cellW - 2 &&
                        dayDp + p.line(12f) + dot + (if (look.space) 14f else 2f) <= cellH
                    // Stars and rings only where they can be told apart; the
                    // dates' own brightness tells the days with spending.
                    val rings = dayDp + dot + 10 <= cellH
                    listOf(p.views(R.layout.look_week_names).also { v ->
                        for (n in WEEKDAYS) {
                            look.ink(v, n, look.mute)
                            with(p) { v.size(n, nameSp) }
                        }
                    }) + List(weeks) { week ->
                        weekOf(week, lead, length, spend, words, bills, amounts, rings, daySp)
                    }
                },
            )
            // Read out as one card: 31 days in a row tell nothing.
            v.setContentDescription(R.id.hw_root, "${if (picked.isEmpty()) monthName else long}: $total")
            return v
        }

        private fun weekOf(
            week: Int,
            lead: Int,
            length: Int,
            spend: Map<Int, Double>,
            words: Map<Int, String>,
            bills: Set<Int>,
            amounts: Boolean,
            rings: Boolean,
            daySp: Float,
        ): RemoteViews {
            val v = p.views(if (look.space) R.layout.look_week_space else R.layout.look_week)
            val most = spend.values.maxOrNull() ?: 0.0
            for (i in 0 until 7) {
                val day = week * 7 + i - lead + 1
                val c = CELLS[i]
                if (day < 1 || day > length) continue
                v.setViewVisibility(c.cell, android.view.View.VISIBLE)
                val x = spend[day] ?: 0.0
                val part = if (most > 0) (x / most).coerceIn(0.0, 1.0).toFloat() else 0f
                val ahead = day > now.dayOfMonth
                val bill = day in bills
                val quiet = x <= 0
                var ink = if (quiet) look.mute else look.ink
                if (!look.space) {
                    // Deeper with more spent, on the light card and the dark.
                    val a = 0.25f + 0.75f * part
                    val tile = Tone(
                        LookParts.mix(look.bg.day, look.bar.day, a), LookParts.mix(look.bg.night, look.bar.night, a)
                    )
                    if (!quiet) ink = Tone(LookParts.inkOn(tile.day), LookParts.inkOn(tile.night))
                    with(p) {
                        v.show(c.tile, !quiet || !ahead)
                        v.tint(c.tile, if (quiet) look.panel else tile)
                    }
                } else {
                    with(p) {
                        v.show(c.none, quiet && rings)
                        v.show(c.glow, !quiet && rings)
                        v.show(c.core, !quiet && rings)
                        v.tint(c.none, look.line)
                        if (!quiet) {
                            // A star's width by the root of its money, so its
                            // light goes with the amount; blue to white to
                            // orange as the day gets dearer.
                            val size = 0.45f + 0.55f * LookParts.across(part.toDouble())
                            v.setInt(c.glow, "setImageLevel", (size * 10000).toInt())
                            v.setInt(c.core, "setImageLevel", (size * 4800).toInt())
                            v.tint(c.glow, Tone(starColour(part)))
                            v.tint(c.core, WHITE)
                        }
                    }
                }
                val today = day == now.dayOfMonth
                with(p) {
                    v.show(c.ring, today)
                    if (today) v.tint(c.ring, if (look.space) look.bar else look.ink)
                    v.words(c.day, "$day", ink)
                    v.size(c.day, daySp)
                    v.words(c.spent, if (amounts) words[day].orEmpty() else "", ink)
                    v.show(c.due, bill)
                    if (bill) v.tint(c.due, ink)
                    // In space the dates of a week stand on one line, whatever
                    // is under them, and every star has the same room, so that
                    // its size tells its money.
                    if (look.space) {
                        if (amounts && words[day].isNullOrEmpty()) v.words(c.spent, " ", ink)
                        if (!bill && bills.isNotEmpty()) v.setViewVisibility(c.due, android.view.View.INVISIBLE)
                    }
                }
            }
            return v
        }

        private fun starColour(part: Float) = if (part < 0.45f) {
            LookParts.mix(0xFF7EA0FF.toInt(), 0xFFFFF0D6.toInt(), part / 0.45f)
        } else {
            LookParts.mix(0xFFFFF0D6.toInt(), 0xFFFFA642.toInt(), (part - 0.45f) / 0.55f)
        }
    }

    private val SMALL = LookParts.BIG.drop(1)

    /** The least of a row's name that still tells it, in dp. */
    private const val NAME_LEAST = 48f
    private val SMALLER = Tone(0xFFB3B3C4.toInt())
    private val WHITE = Tone(0xFFFFFFFF.toInt())

    /** Where the planets stand round the star, in degrees from its right,
     * the largest first. */
    private val PLACES = listOf(155.0, 22.0, 250.0, 318.0, 80.0, 205.0, 120.0)

    private val WEEKDAYS = intArrayOf(
        R.id.lw_wd1, R.id.lw_wd2, R.id.lw_wd3, R.id.lw_wd4, R.id.lw_wd5, R.id.lw_wd6, R.id.lw_wd7,
    )

    private class Cell(
        val cell: Int, val tile: Int, val ring: Int, val day: Int, val spent: Int, val due: Int,
        val glow: Int, val core: Int, val none: Int,
    )

    private val CELLS = listOf(
        Cell(R.id.lw_cell1, R.id.lw_tile1, R.id.lw_ring1, R.id.lw_day1, R.id.lw_spent1, R.id.lw_due1, R.id.lw_glow1, R.id.lw_core1, R.id.lw_none1),
        Cell(R.id.lw_cell2, R.id.lw_tile2, R.id.lw_ring2, R.id.lw_day2, R.id.lw_spent2, R.id.lw_due2, R.id.lw_glow2, R.id.lw_core2, R.id.lw_none2),
        Cell(R.id.lw_cell3, R.id.lw_tile3, R.id.lw_ring3, R.id.lw_day3, R.id.lw_spent3, R.id.lw_due3, R.id.lw_glow3, R.id.lw_core3, R.id.lw_none3),
        Cell(R.id.lw_cell4, R.id.lw_tile4, R.id.lw_ring4, R.id.lw_day4, R.id.lw_spent4, R.id.lw_due4, R.id.lw_glow4, R.id.lw_core4, R.id.lw_none4),
        Cell(R.id.lw_cell5, R.id.lw_tile5, R.id.lw_ring5, R.id.lw_day5, R.id.lw_spent5, R.id.lw_due5, R.id.lw_glow5, R.id.lw_core5, R.id.lw_none5),
        Cell(R.id.lw_cell6, R.id.lw_tile6, R.id.lw_ring6, R.id.lw_day6, R.id.lw_spent6, R.id.lw_due6, R.id.lw_glow6, R.id.lw_core6, R.id.lw_none6),
        Cell(R.id.lw_cell7, R.id.lw_tile7, R.id.lw_ring7, R.id.lw_day7, R.id.lw_spent7, R.id.lw_due7, R.id.lw_glow7, R.id.lw_core7, R.id.lw_none7),
    )

    /** One of the [count] rows of the New Cashbacks list, for
     * [CashbacksWidgetService]. On a widget [highDp] high, where known, few
     * rows are larger and share its room. */
    fun cashbackRow(
        context: Context, look: WidgetLook, row: JSONObject, rowDp: Int?, highDp: Int?, count: Int,
    ): RemoteViews {
        val v = RemoteViews(context.packageName, R.layout.look_list_row)
        val p = LookParts(context, look, (rowDp ?: 320) + 28, highDp ?: 0)
        val figure = row.optString("figure")
        val till = HomeWidgets.cashbackTill(row)?.removePrefix(" · ").orEmpty()
        // The list starts under the header, 4dp from it.
        val high = if (highDp == null) 34f
        else ((p.room - p.line(18f, true) - 4) / max(1, count)).coerceAtLeast(34f)
        val (nameSp, figureSp) = listOf(24f to 44f, 20f to 28f, 17f to 20f).firstOrNull { (n, f) ->
            high >= p.line(f, true) + 24 && p.width(row.optString("name"), n, true) + p.width(figure, f, true) +
                p.width(till, 14f) + 14 <= p.inner
        } ?: (15f to 15f)
        val spare = max(0f, (high - p.line(figureSp, true)) / 2)
        with(p) {
            v.pad(R.id.hw_row, 0f, spare, 0f, spare)
            v.size(R.id.lw_name, nameSp)
            v.size(R.id.lw_amount, figureSp)
        }
        // The date goes where the name would keep under 48dp.
        val room = p.inner - 8 - p.width(figure, figureSp, true) - 6 - p.width(till, 14f)
        fun words(id: Int, text: String, tone: Tone) {
            v.setTextViewText(id, text)
            look.ink(v, id, tone)
        }
        words(R.id.lw_name, row.optString("name"), look.ink)
        words(R.id.lw_meta, if (room >= 48) till else "", look.mute)
        words(R.id.lw_amount, figure, look.ink)
        v.setOnClickFillInIntent(R.id.hw_row, Intent())
        return v
    }
}
