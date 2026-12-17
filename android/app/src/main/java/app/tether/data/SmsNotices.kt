package app.tether.data

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.provider.Telephony
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log

/**
 * REGISTER: a text read (or deleted) on the iPhone also takes its notification off this phone. The default SMS app
 * (Samsung Messages) keeps its own list, so marking the row read is not enough to clear what it shows; this listener
 * removes that app's notification for the conversation. Access is granted through adb ([app.tether.adb.Adb.allowNotices]).
 */
class SmsNoticeListener : NotificationListenerService() {
    override fun onListenerConnected() { instance = this; Log.i(TAG, "sms notices: listener connected") }
    override fun onListenerDisconnected() { if (instance === this) instance = null }
    override fun onDestroy() { if (instance === this) instance = null; super.onDestroy() }

    /**
     * REGISTER: the default SMS app's notification for a text went away on this phone (opened, swiped, or taken away
     * by that app because the text was read). Samsung Messages often keeps "read" to itself, so the SMS list never
     * changed and the iPhone kept its notification (2026-12-17). The texts it stood for count as seen here: the
     * iPhone marks them read and removes their notifications. Not when REGISTER itself removed it (read on the iPhone).
     */
    override fun onNotificationRemoved(sbn: StatusBarNotification?, rankingMap: NotificationListenerService.RankingMap?, reason: Int) {
        if (sbn == null || !seenReason(reason)) return
        val ctx = applicationContext
        val pkg = runCatching { Telephony.Sms.getDefaultSmsPackage(ctx) }.getOrNull() ?: return
        if (sbn.packageName != pkg || pkg == ctx.packageName || sbn.isOngoing) return
        val summary = sbn.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0
        val texts = texts(sbn)
        val posted = sbn.postTime
        val title = sbn.notification.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()
        Thread({
            runCatching {
                // The SMS app also takes a conversation's notification away to post it again with a new text: that
                // is no "seen". Only when, 3 s later, nothing of that conversation is shown again.
                Thread.sleep(3000)
                val active = activeNotifications.filter { it.packageName == pkg && !it.isOngoing }
                val back = active.any { it.key == sbn.key || (title != null && it.notification.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() == title) }
                if (back) return@runCatching
                onSeen?.invoke(Seen(texts, summary, active.isEmpty(), posted))
            }.onFailure { Log.w(TAG, "sms notices: seen: ${it.message}") }
        }, "sms-seen").apply { isDaemon = true }.start()
    }

    /** What a removed notification of the SMS app said (see [onNotificationRemoved]). */
    class Seen(val texts: List<String>, val summary: Boolean, val noneLeft: Boolean, val postedAt: Long)

    companion object {
        private const val TAG = "Tether"
        @Volatile private var instance: SmsNoticeListener? = null

        val connected: Boolean get() = instance != null

        /** Set by the hub: texts seen on this phone through the SMS app's notification (see [onNotificationRemoved]). */
        @Volatile var onSeen: ((Seen) -> Unit)? = null

        /** Removed by the person or by the SMS app itself; not by us, a snooze, a timeout or a blocked channel. */
        internal fun seenReason(reason: Int): Boolean = reason == NotificationListenerService.REASON_CLICK || reason == NotificationListenerService.REASON_CANCEL ||
            reason == NotificationListenerService.REASON_CANCEL_ALL || reason == NotificationListenerService.REASON_APP_CANCEL || reason == NotificationListenerService.REASON_APP_CANCEL_ALL ||
            reason == NotificationListenerService.REASON_GROUP_SUMMARY_CANCELED

        internal fun texts(sbn: StatusBarNotification): List<String> {
            val e = sbn.notification.extras
            return listOfNotNull(
                e.getCharSequence(Notification.EXTRA_TITLE), e.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE),
                e.getCharSequence(Notification.EXTRA_TEXT), e.getCharSequence(Notification.EXTRA_SUB_TEXT),
                sbn.notification.tickerText,
            ).map { it.toString() } + listOfNotNull(sbn.tag, sbn.notification.shortcutId)
        }

        fun component(ctx: Context) = ComponentName(ctx, SmsNoticeListener::class.java)

        /** The last 9 digits of a number, enough to match "+98 912…" against "0912…". */
        internal fun key(number: String): String = number.filter { it.isDigit() }.takeLast(9)

        /** True when a notification's texts name this conversation (its number or its contact's name). */
        internal fun matches(texts: List<String>, numbers: List<String>, names: List<String>): Boolean {
            val keys = numbers.map(::key).filter { it.length >= 5 }
            for (t in texts) {
                val digits = key(t.filter { it.isDigit() }.let { if (it.length > 15) "" else it })
                if (digits.length >= 5 && digits in keys) return true
                if (keys.any { k -> t.filter { it.isDigit() }.contains(k) }) return true
                // Senders with a name instead of a number (banks, carriers).
                if (numbers.any { n -> n.isNotBlank() && t.trim().equals(n.trim(), ignoreCase = true) }) return true
                if (names.any { n -> n.isNotBlank() && t.trim().equals(n.trim(), ignoreCase = true) }) return true
            }
            return false
        }

        /**
         * Clears the default SMS app's notifications for [numbers] / [names]; with [all], every one of them (nothing
         * unread is left). Returns how many were cleared, or -1 when the listener is not connected.
         */
        fun clear(ctx: Context, numbers: List<String>, names: List<String>, all: Boolean): Int {
            val l = instance ?: return -1
            val pkg = runCatching { Telephony.Sms.getDefaultSmsPackage(ctx) }.getOrNull() ?: return 0
            if (pkg == ctx.packageName) return 0
            var n = 0
            val active: Array<StatusBarNotification> = runCatching { l.activeNotifications }.getOrNull() ?: return 0
            for (sbn in active) {
                if (sbn.packageName != pkg || sbn.isOngoing) continue
                val texts = texts(sbn)
                if (all || matches(texts, numbers, names)) {
                    runCatching { l.cancelNotification(sbn.key) }.onSuccess { n++ }
                }
            }
            return n
        }
    }
}
