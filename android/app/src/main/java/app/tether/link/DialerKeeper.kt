package app.tether.link

import android.util.Log
import app.tether.TetherApp
import app.tether.adb.Adb

/**
 * REGISTER: keeps REGISTER the default phone app. Samsung's Phone app took the role back now and then (seen
 * 2026-12-10…17 on the A73, likely when it updated): Android then revokes REGISTER's call permissions and kills it,
 * the iPhone loses its link, and calls are no longer bridged until someone sets the default again by hand.
 *
 * Once REGISTER has held the role, losing it is undone through the shell (`cmd role add-role-holder`, the same ADB
 * access as the helper). When that cannot run (Wireless debugging off), the link log says so once.
 */
object DialerKeeper {
    private const val TAG = "Tether"
    private const val HELD = "dialer_held_once"
    private const val ROLE = "android.app.role.DIALER"
    @Volatile private var lastNote: String? = null

    private val busy = java.util.concurrent.atomic.AtomicBoolean(false)

    /** [check] on a thread of its own: an ADB session can take seconds and must never hold up call audio. */
    fun checkSoon(app: TetherApp) {
        if (!busy.compareAndSet(false, true)) return
        Thread({ try { runCatching { check(app) } } finally { busy.set(false) } }, "dialer-keeper").apply { isDaemon = true }.start()
    }

    fun check(app: TetherApp) {
        val held = runCatching { app.sims.isDialer() }.getOrDefault(true)
        if (held) {
            if (!app.prefs.getBoolean(HELD, false)) app.prefs.edit().putBoolean(HELD, true).apply()
            lastNote = null
            return
        }
        if (!app.prefs.getBoolean(HELD, false)) return   // never set up: the setup screen asks for it
        val out = try {
            Adb.get(app).shell("cmd role add-role-holder --user 0 $ROLE ${app.packageName} 0 2>&1").trim()
        } catch (t: Throwable) {
            "adb: ${t.message ?: t.javaClass.simpleName}"
        }
        val ok = runCatching { app.sims.isDialer() }.getOrDefault(false)
        val note = if (ok) "default phone app was taken from REGISTER: given back" else
            "default phone app was taken from REGISTER and could not be given back (${out.ifEmpty { "no answer" }.take(120)}): set it again in REGISTER"
        Log.i(TAG, "dialer keeper: $note")
        if (note != lastNote) { LinkLog.add(note); lastNote = if (ok) null else note }
    }
}
