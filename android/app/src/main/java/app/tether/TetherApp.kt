package app.tether

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import app.tether.data.CallLogRepo
import app.tether.data.ContactsRepo
import app.tether.data.SimRepo
import app.tether.data.SmsRepo
import app.tether.link.Hub
import app.tether.link.Keys
import app.tether.telecom.CallRegistry

class TetherApp : Application() {
    lateinit var keys: Keys; private set
    lateinit var sms: SmsRepo; private set
    lateinit var contacts: ContactsRepo; private set
    lateinit var sims: SimRepo; private set
    lateinit var callLog: CallLogRepo; private set
    lateinit var lists: app.tether.data.Lists; private set
    lateinit var hub: Hub; private set
    /** Texts a client scheduled, sent from here at their time (also without a client). */
    lateinit var scheduled: app.tether.data.ScheduledSms; private set
    /** REGISTER: the answering machine, and files to and from the iPhone. */
    val voicemail by lazy { app.tether.telecom.Voicemail(this) }
    val share by lazy { app.tether.ext.PhoneShare(this) }
    val prefs by lazy { getSharedPreferences("app", Context.MODE_PRIVATE) }

    /**
     * REGISTER: the reasons Android recorded for this app's earlier ends that were not logged yet. For a freeze (ANR)
     * the main thread's stack from Android's trace says what it was waiting for.
     */
    @android.annotation.TargetApi(30)
    private fun logExitReasons() {
        val am = getSystemService(android.app.ActivityManager::class.java) ?: return
        val prefs = getSharedPreferences("register_exits", MODE_PRIVATE)
        val seen = prefs.getLong("last", 0L)
        val list = am.getHistoricalProcessExitReasons(packageName, 0, 8).filter { it.timestamp > seen }.sortedBy { it.timestamp }
        if (list.isEmpty()) return
        app.tether.link.LinkLog.init(this)
        val fmt = java.text.SimpleDateFormat("MM-dd HH:mm:ss", java.util.Locale.US)
        for (e in list) {
            val why = when (e.reason) {
                android.app.ApplicationExitInfo.REASON_ANR -> "not responding (ANR)"
                android.app.ApplicationExitInfo.REASON_CRASH -> "crash"
                android.app.ApplicationExitInfo.REASON_CRASH_NATIVE -> "native crash"
                android.app.ApplicationExitInfo.REASON_LOW_MEMORY -> "low memory"
                android.app.ApplicationExitInfo.REASON_USER_REQUESTED -> "stopped by the user"
                android.app.ApplicationExitInfo.REASON_USER_STOPPED -> "force-stopped"
                android.app.ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "too much battery or CPU"
                android.app.ApplicationExitInfo.REASON_SIGNALED -> "signal ${e.status}"
                android.app.ApplicationExitInfo.REASON_OTHER -> "other"
                android.app.ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "a dependency died"
                android.app.ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "permission changed"
                android.app.ApplicationExitInfo.REASON_EXIT_SELF -> "ended itself"
                else -> "reason ${e.reason}"
            }
            var line = "earlier run ended ${fmt.format(java.util.Date(e.timestamp))}: $why" +
                (e.description?.takeIf { it.isNotBlank() }?.let { " · ${it.take(160)}" } ?: "")
            if (e.reason == android.app.ApplicationExitInfo.REASON_ANR) runCatching {
                // The main thread's first frames of our own code: what it was stuck in.
                val trace = e.traceInputStream?.bufferedReader()?.use { it.readText() }.orEmpty()
                val main = trace.substringAfter("\"main\"", "").lineSequence().take(60)
                    .filter { it.trim().startsWith("at app.tether") || it.contains("- waiting") || it.contains("- locked") }
                    .take(6).joinToString(" < ") { it.trim().removePrefix("at ").take(110) }
                if (main.isNotEmpty()) line += " · main: $main"
            }
            app.tether.link.LinkLog.add(line)
        }
        prefs.edit().putLong("last", list.maxOf { it.timestamp }).apply()
    }

    override fun onCreate() {
        app.tether.ui.UiPrefs.init(this)
        super.onCreate()
        // REGISTER: a call notification left by a process that ended mid-call goes; a call still on gets a new one as
        // soon as Telecom binds the call service again.
        runCatching { getSystemService(android.app.NotificationManager::class.java).cancel(app.tether.telecom.TetherInCallService.NOTIF_CALL) }
        // REGISTER: a crash leaves its cause in the link log (and so in problem reports) before Android ends the app.
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { t, e ->
            runCatching {
                app.tether.link.LinkLog.init(this)
                app.tether.link.LinkLog.add("app crashed: ${e.javaClass.simpleName}: ${e.message?.take(160)} at " +
                    e.stackTrace.take(5).joinToString(" < ") { "${it.className.substringAfterLast('.')}.${it.methodName}:${it.lineNumber}" })
            }
            previous?.uncaughtException(t, e)
        }
        // REGISTER: why Android ended the last run (a freeze "isn't responding", a crash, a kill), into the link log.
        if (android.os.Build.VERSION.SDK_INT >= 30) Thread({ runCatching { logExitReasons() } }, "exit-reasons").start()
        keys = Keys(this)
        sms = SmsRepo(this)
        contacts = ContactsRepo(this)
        sims = SimRepo(this)
        callLog = CallLogRepo(this, sims)
        lists = app.tether.data.Lists(this)
        CallRegistry.app = this
        hub = Hub(this)
        scheduled = app.tether.data.ScheduledSms(this)
        // A boot, an update or any start: the alarm for the next scheduled text (alarms do not survive a reboot).
        runCatching { scheduled.arm() }
        val nm =getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CH_LINK, getString(R.string.channel_link), NotificationManager.IMPORTANCE_LOW))
        nm.createNotificationChannel(NotificationChannel(CH_CALLS, getString(R.string.channel_calls), NotificationManager.IMPORTANCE_HIGH))
        nm.createNotificationChannel(NotificationChannel(CH_SETUP, getString(R.string.channel_setup), NotificationManager.IMPORTANCE_HIGH))
        nm.createNotificationChannel(NotificationChannel(CH_FIND, getString(R.string.channel_find), NotificationManager.IMPORTANCE_HIGH))
        nm.createNotificationChannel(NotificationChannel(CH_MISSED, getString(R.string.channel_missed), NotificationManager.IMPORTANCE_DEFAULT))
        ensureLinkService()
    }

    /**
     * Whatever started this process (a call, a notification action, a debug hook, a late boot or update broadcast),
     * the link service should be running once the app is set up: Samsung sometimes holds back MY_PACKAGE_REPLACED
     * after an update, and until then nothing would start it, so the iPhone could not link and calls were not bridged.
     * An app exempt from battery optimisation (part of setup) may start it from the background; refusals are logged.
     */
    private fun ensureLinkService() {
        if (app.tether.link.LinkService.running != null) return
        val bt = if (android.os.Build.VERSION.SDK_INT >= 31) android.Manifest.permission.BLUETOOTH_ADVERTISE else android.Manifest.permission.BLUETOOTH
        if (checkSelfPermission(bt) != android.content.pm.PackageManager.PERMISSION_GRANTED) return   // not set up yet
        try { app.tether.link.LinkService.start(this) }
        catch (t: Throwable) { android.util.Log.w("Tether", "link service not started at process start: ${t.javaClass.simpleName}") }
    }

    /** Same path as the notification's RemoteInput: pair with adbd, grant ourselves what we need, start the helper. */
    fun adbPairAndBootstrap(code: String): String {
        app.tether.adb.Adb.get(this).pairWithCode(code)
        prefs.edit().putBoolean("adb_paired", true).apply()
        val grants = app.tether.adb.Adb.bootstrap(this)
        val helper = hub.helper.ensureRunning() ?: "helper running"
        hub.refresh()
        return "paired; grants: ${grants.trim().ifEmpty { "ok" }}; $helper"
    }

    fun adbShell(cmd: String): String = app.tether.adb.Adb.get(this).shell(cmd)

    companion object {
        const val CH_LINK = "link"
        const val CH_CALLS = "calls"
        const val CH_SETUP = "setup"
        const val CH_FIND = "find"
        /** Missed calls on the phone itself (Telecom leaves them to the default phone app: MissedCalls). */
        const val CH_MISSED = "missed"
    }
}
