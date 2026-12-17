package app.tether.helper

/**
 * REGISTER: the helper outlives a restart of Android's system services (it is started by adbd, not by zygote). After
 * one (2026-12-14 10:32 on the A73) every AudioManager call in it threw DeadSystemException until the phone was
 * restarted: the audio mode read as unknown, so every call's paths waited 3 s before opening (the iPhone heard the
 * far end 3 s late), and the phone's own earpiece could no longer be muted (the far end stayed audible, quietly, on
 * the Android phone). A dead system cannot be reached again from this process, so the helper ends itself while no
 * call is bridged; the app starts a fresh one within seconds (it keeps the helper warm).
 */
object SystemWatch {
    /** Whether [t] (or a cause of it) says the system service the call went to is gone. */
    fun isDead(t: Throwable?): Boolean {
        var e = t
        var depth = 0
        while (e != null && depth++ < 8) {
            val n = e.javaClass.name
            if (n == "android.os.DeadSystemException" || n == "android.os.DeadObjectException" ||
                n == "android.os.DeadSystemRuntimeException") return true
            e = e.cause
        }
        return false
    }

    /** One read of the audio mode; true when the system answering it is dead. */
    fun audioSystemDead(): Boolean = try {
        ShellEnv.audioManager.mode
        false
    } catch (t: Throwable) {
        isDead(t)
    }

    /**
     * Every [periodMs]: when [idle] (no call bridged) and the audio system is dead, logs it and ends the process
     * (exit code 75, "try again"), so the app starts a helper bound to the live system.
     */
    fun start(idle: () -> Boolean, periodMs: Long = 15_000) {
        Thread({
            while (true) {
                try {
                    Thread.sleep(periodMs)
                    if (idle() && audioSystemDead()) {
                        ShellEnv.log("Android's audio system restarted under this helper (DeadSystemException): ending it so a fresh one starts")
                        System.err.flush()
                        System.exit(75)
                    }
                } catch (_: InterruptedException) {
                    return@Thread
                } catch (_: Throwable) {
                }
            }
        }, "system-watch").apply { isDaemon = true }.start()
    }
}
