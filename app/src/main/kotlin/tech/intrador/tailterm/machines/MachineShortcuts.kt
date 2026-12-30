package tech.intrador.tailterm.machines

import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineDirectory
import tech.intrador.tailterm.R

/**
 * The launcher shortcuts to the recent Machines: long-pressing Tailterm's icon offers them, newest
 * first, and a tap opens a Session on that Machine or resumes its open one — the Machine list's
 * own rule, which MainActivity applies to the Machine a shortcut names.
 *
 * A shortcut carries the Machine's name only, its identity in every per-Machine store; never an
 * address, a Login user or anything secret. It targets the activity alias
 * [OPEN_MACHINE_ALIAS], which is not exported: the system starts a shortcut as Tailterm itself,
 * so only Tailterm's own shortcuts reach it, and [machineName] reads the name from an intent
 * that came through it and from nowhere else.
 */
internal class MachineShortcuts(private val context: Context) {
    private val manager: ShortcutManager? = context.getSystemService(ShortcutManager::class.java)

    /**
     * Replaces the dynamic shortcuts with [recent], newest first. A Machine that left [recent],
     * a removed manual Machine included, loses its shortcut here; a copy the owner pinned stays
     * on the home screen and, tapped, finds no Machine ([machineName] then names one the list
     * no longer has).
     */
    fun publish(recent: List<Machine>) {
        val manager = manager ?: return
        val shortcuts = recent
            .take(minOf(MachineDirectory.RECENT_LIMIT, manager.maxShortcutCountPerActivity))
            .mapIndexed { rank, machine ->
                ShortcutInfo.Builder(context, SHORTCUT_ID_PREFIX + machine.name)
                    .setShortLabel(machine.name)
                    .setLongLabel(context.getString(R.string.machine_shortcut_long_label, machine.name))
                    .setIcon(Icon.createWithResource(context, R.drawable.shortcut_machine))
                    .setIntent(openIntent(machine.name))
                    .setRank(rank)
                    .build()
            }
        try {
            // False while the system rate-limits a background app; the next change publishes again.
            manager.setDynamicShortcuts(shortcuts)
        } catch (_: IllegalArgumentException) {
            // A launcher-side refusal (such as a shortcut ID it holds disabled) must not crash the app.
        } catch (_: IllegalStateException) {
            // Raised while the user is locked; the next change publishes again.
        }
    }

    /**
     * Tells the launcher the owner opened [machine], from a shortcut or from the list, so it can
     * rank Tailterm's shortcuts; it changes none of them.
     */
    fun reportOpened(machine: Machine) {
        manager?.reportShortcutUsed(SHORTCUT_ID_PREFIX + machine.name)
    }

    private fun openIntent(name: String): Intent = Intent(ACTION_OPEN_MACHINE)
        .setClassName(context.packageName, OPEN_MACHINE_ALIAS)
        .putExtra(EXTRA_MACHINE, name)
        // Reach the running MainActivity through onNewIntent instead of stacking a second one,
        // with its own Machine list and discovery, on top of the task.
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)

    companion object {
        private const val ACTION_OPEN_MACHINE = "tech.intrador.tailterm.action.OPEN_MACHINE"
        private const val EXTRA_MACHINE = "machine"
        private const val SHORTCUT_ID_PREFIX = "machine:"

        /** The manifest's non-exported alias of MainActivity that only shortcuts target. */
        private const val OPEN_MACHINE_ALIAS = "tech.intrador.tailterm.OpenMachineShortcut"

        /** A tailnet name is at most 253 characters; anything longer is no Machine's. */
        private const val MAX_NAME_LENGTH = 253

        /**
         * The Machine name a launcher shortcut asks to open, or null when [intent] is not one of
         * Tailterm's shortcuts: another action, another component, a replay from Recents, or a
         * missing, blank or oversized name. A name it returns may still be one the list no longer has.
         */
        fun machineName(intent: Intent?): String? {
            if (intent?.action != ACTION_OPEN_MACHINE || intent.component?.className != OPEN_MACHINE_ALIAS) return null
            // Reopening the task from Recents replays its first intent: the shortcut was already
            // handled then, so the replay opens the app as the owner left it.
            if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
            return intent.getStringExtra(EXTRA_MACHINE)?.takeIf { it.isNotBlank() && it.length <= MAX_NAME_LENGTH }
        }
    }
}
