package com.fabletest.expense_tracker

import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Log

/** Launcher shortcuts, the Quick Settings tile and the home-screen widgets:
 * intents that open the app with a "launch action" extra, which Dart turns
 * into a screen (LaunchActions.fromName in launch_actions.dart). */
object QuickActions {
    const val EXTRA = "launch_action"
    const val ADD_EXPENSE = "add_expense"
    const val IMPORT_SMS = "import_sms"

    /** The Quick actions widget's Income button. */
    const val ADD_INCOME = "add_income"

    /** Home-screen widget taps: each opens its own part of the app. */
    const val OPEN_BUDGET = "open_budget"
    const val OPEN_BUDGETS = "open_budgets"
    const val OPEN_PACE = "open_pace"
    const val OPEN_UPCOMING = "open_upcoming"
    const val OPEN_TODAY = "open_today"
    const val OPEN_BREAKDOWN = "open_breakdown"
    const val OPEN_TRANSACTIONS = "open_transactions"
    const val OPEN_BIG_BILLS = "open_big_bills"

    /** The This week widgets: the digest on the current week. */
    const val OPEN_WEEKLY_DIGEST = "open_weekly_digest"

    /** The This week widget's review count: the review sheet. */
    const val OPEN_REVIEW = "open_review"

    /** The Accounts widget: the Accounts tab. */
    const val OPEN_ACCOUNTS = "open_accounts"

    /** The Payments to check widget's +N more line: Transactions filtered to
     * the rows waiting when the tap arrives. */
    const val OPEN_CHECKS = "open_checks"

    /** Prefix on a Payments to check widget row tap, followed by the row id:
     * that row's edit sheet. */
    const val OPEN_TX_PREFIX = "open_tx:"

    /** The Expected balance widgets: the Expected balance section on Ahead. */
    const val OPEN_AHEAD = "open_ahead"

    /** Prefix on a Card cycle widget tap, followed by the card's account id:
     * that card on Accounts. */
    const val OPEN_CARD_PREFIX = "open_card:"

    /** The Search bar widget: the search screen with the keyboard up. */
    const val OPEN_SEARCH = "open_search"

    /** The Trip budget widget with no budget on Overview's Budgets (none
     * listed, or the section hidden): Cockpit's Budgets tab. */
    const val OPEN_BUDGETS_TAB = "open_budgets_tab"

    /** The Cash in hand widget: the Count cash dialog over Accounts. */
    const val OPEN_COUNT_CASH = "open_count_cash"

    /** The Subscriptions widget: Cockpit's Subscriptions tab. */
    const val OPEN_SUBSCRIPTIONS = "open_subscriptions"

    /** The Who owes you widget: the people page, pushed once. */
    const val OPEN_PEOPLE = "open_people"

    /** Prefix on a Spending heatmap widget tap, followed by the widget's
     * choice as the app stores it, nothing for All spending: the heatmap
     * on Breakdown showing that choice for the visit. */
    const val OPEN_HEATMAP_PREFIX = "open_heatmap:"

    /** Opens the enabled launcher entry with [action].
     *
     * The component comes from getLaunchIntentForPackage, never from
     * MainActivity's class: choosing an alternate icon disables .MainActivity,
     * and starting a disabled component does nothing. NEW_TASK + CLEAR_TOP
     * + SINGLE_TOP reuse the running task, where the existing instance gets
     * onNewIntent instead of the app restarting. CLEAR_TOP also closes any
     * system screen stacked above it (a save dialog, Google sign-in). */
    fun intent(context: Context, action: String): Intent? {
        val base = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?: return null
        return base
            .setAction(Intent.ACTION_RUN)
            .putExtra(EXTRA, action)
            .addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
    }

    /** The action [intent] carries, or null. Reopening from recents replays
     * the original intent, so a history launch carries none. */
    fun actionOf(intent: Intent?): String? {
        if (intent == null) return null
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
        return when (val action = intent.getStringExtra(EXTRA)) {
            ADD_EXPENSE, ADD_INCOME, IMPORT_SMS, OPEN_BUDGET, OPEN_BUDGETS,
            OPEN_PACE, OPEN_UPCOMING, OPEN_TODAY, OPEN_BREAKDOWN,
            OPEN_TRANSACTIONS, OPEN_BIG_BILLS, OPEN_WEEKLY_DIGEST,
            OPEN_REVIEW, OPEN_ACCOUNTS, OPEN_CHECKS, OPEN_AHEAD,
            OPEN_SEARCH, OPEN_BUDGETS_TAB, OPEN_COUNT_CASH,
            OPEN_SUBSCRIPTIONS, OPEN_PEOPLE -> action
            else -> action?.takeIf {
                (it.startsWith(OPEN_TX_PREFIX) && it.length > OPEN_TX_PREFIX.length) ||
                    (it.startsWith(OPEN_CARD_PREFIX) && it.length > OPEN_CARD_PREFIX.length) ||
                    // Empty after the prefix is All spending.
                    it.startsWith(OPEN_HEATMAP_PREFIX)
            }
        }
    }

    /** Publishes the long-press shortcuts against the launcher entry enabled
     * now. Dynamic (not a static shortcuts.xml) because static ones hang off
     * one manifest component, and the icon switcher moves the launcher entry
     * between ten of them. Call again after every icon switch. */
    fun publishShortcuts(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N_MR1) return
        try {
            val manager = context.getSystemService(ShortcutManager::class.java) ?: return
            val add = intent(context, ADD_EXPENSE) ?: return
            val sms = intent(context, IMPORT_SMS) ?: return
            val activity = add.component ?: return
            fun shortcut(id: String, label: Int, icon: Int, intent: Intent) =
                ShortcutInfo.Builder(context, id)
                    .setShortLabel(context.getString(label))
                    .setIcon(Icon.createWithResource(context, icon))
                    .setActivity(activity)
                    .setIntent(intent)
                    .build()
            manager.dynamicShortcuts = listOf(
                shortcut(ADD_EXPENSE, R.string.shortcut_add_expense, R.drawable.ic_shortcut_add, add),
                shortcut(IMPORT_SMS, R.string.shortcut_import_sms, R.drawable.ic_shortcut_sms, sms),
            )
        } catch (e: Exception) {
            // Best-effort: a launcher without shortcut support, or a target
            // entry the system has not switched yet, must never break startup
            // or an icon switch. MainActivity republishes on every resume.
            Log.w("QuickActions", "Publishing shortcuts failed", e)
        }
    }
}
