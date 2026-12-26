package com.fabletest.expense_tracker

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Where the blocks of a map go. No Android in here: the rules are those of
 * the app's month map (lib/look/map_layout.dart), and one list of cases
 * checks both (test/fixtures/share_out.json).
 */
object LookMap {
    /** The space between blocks, in dp. */
    const val GAP = 3f

    class Rect(val x: Float, val y: Float, val w: Float, val h: Float)

    /** [room] shared by [weights], none getting less than its [least]. With
     * no weight at all the last one takes the spare; without room for every
     * least, they shrink together. */
    fun shareOut(room: Double, weights: List<Double>, least: List<Double>): List<Double> {
        val need = least.sum()
        if (room <= need) {
            val k = if (need <= 0) 0.0 else max(0.0, room) / need
            return least.map { it * k }
        }
        val held = HashSet<Int>()
        while (true) {
            var free = room
            var weight = 0.0
            for (i in weights.indices) if (i in held) free -= least[i] else weight += weights[i]
            if (weight <= 0) {
                return least.mapIndexed { i, v -> if (i == least.size - 1) v + room - need else v }
            }
            val short = weights.indices.filter { it !in held && free * weights[it] / weight < least[it] }
            if (short.isEmpty()) {
                return weights.indices.map { if (it in held) least[it] else free * weights[it] / weight }
            }
            held.addAll(short)
        }
    }

    /**
     * [money], largest first, as blocks in a space [w] by [h]: rows of at
     * most [across], each block at least [leastW] by [leastH]. Rows share the
     * height and blocks their row's width by their money. Of the ways to cut
     * them into rows it takes the one whose areas are closest to the money.
     * Null when the blocks do not fit, or only with one larger than another
     * that has more.
     */
    fun blocks(
        money: List<Double>,
        w: Float,
        h: Float,
        across: Int,
        leastW: Float,
        leastH: Float,
    ): List<Rect>? {
        if (money.isEmpty()) return emptyList()
        // A block with next to nothing still has a place.
        val shown = money.map { max(it, max(money.first(), 1.0) / 50) }
        var best: List<Rect>? = null
        var bestOff = Double.MAX_VALUE
        for (rows in cuts(shown.size, across)) {
            if (rows.any { it * leastW + (it - 1) * GAP > w + 0.01f }) continue
            if (rows.size * leastH + (rows.size - 1) * GAP > h + 0.01f) continue
            val placed = place(shown, rows, w, h, leastW, leastH)
            if (!ordered(placed, money)) continue
            val off = off(placed, shown)
            if (off < bestOff - 1e-6) {
                best = placed
                bestOff = off
            }
        }
        return best
    }

    /** Every way to put [n] blocks into rows of one to [across]. */
    private fun cuts(n: Int, across: Int): List<List<Int>> {
        if (n == 0) return listOf(emptyList())
        return (1..min(across, n)).flatMap { first -> cuts(n - first, across).map { listOf(first) + it } }
    }

    private fun place(
        money: List<Double>,
        rows: List<Int>,
        w: Float,
        h: Float,
        leastW: Float,
        leastH: Float,
    ): List<Rect> {
        val starts = rows.runningFold(0) { s, n -> s + n }
        val heights = shareOut(
            (h - GAP * (rows.size - 1)).toDouble(),
            rows.indices.map { money.subList(starts[it], starts[it + 1]).sum() },
            rows.map { leastH.toDouble() },
        )
        val out = ArrayList<Rect>()
        var y = 0f
        for ((r, n) in rows.withIndex()) {
            val widths = shareOut(
                (w - GAP * (n - 1)).toDouble(),
                money.subList(starts[r], starts[r + 1]),
                List(n) { leastW.toDouble() },
            )
            var x = 0f
            for (i in 0 until n) {
                out += Rect(x, y, widths[i].toFloat(), heights[r].toFloat())
                x += widths[i].toFloat() + GAP
            }
            y += heights[r].toFloat() + GAP
        }
        return out
    }

    /** No block is larger than one with more money, beyond what the gaps
     * between them take. */
    private fun ordered(placed: List<Rect>, money: List<Double>): Boolean {
        val areas = placed.map { it.w * it.h }
        return areas.indices.all { i ->
            areas.indices.all { j -> money[i] <= money[j] || areas[i] >= areas[j] * 0.98f }
        }
    }

    /** How far the areas are from the money. */
    private fun off(placed: List<Rect>, money: List<Double>): Double {
        val areas = placed.map { (it.w * it.h).toDouble() }
        val area = areas.sum()
        val sum = money.sum()
        return areas.indices.sumOf { abs(areas[it] / area - money[it] / sum) }
    }
}
