package app.tether.data

import android.content.Context
import android.net.Uri
import android.util.Log

/**
 * REGISTER: after a read written from the iPhone, the default SMS app (Samsung Messages) is told that the
 * conversation changed, so it re-reads its unread marks instead of keeping its own (2026-12-11: the provider row was
 * read, Samsung Messages still showed the conversation unread). Best effort: what Samsung Messages does with it is
 * up to it; the log line says what the provider itself holds for the conversation, for the next report.
 */
object SmsAppRefresh {
    private const val TAG = "Tether"

    fun poke(ctx: Context, thread: Long) {
        val r = ctx.contentResolver
        val uris = listOf(
            Uri.parse("content://sms"), Uri.parse("content://sms/inbox"),
            Uri.parse("content://mms-sms/conversations"), Uri.parse("content://mms-sms/conversations/$thread"),
        )
        for (u in uris) runCatching { r.notifyChange(u, null) }
        // The thread row: Android's own trigger sets it read when its last unread text is read.
        val row = runCatching {
            r.query(Uri.parse("content://mms-sms/conversations?simple=true"), arrayOf("_id", "read", "message_count"),
                "_id = ?", arrayOf(thread.toString()), null)?.use { c ->
                if (c.moveToFirst()) "read=${c.getInt(1)} count=${c.getInt(2)}" else "no thread row"
            }
        }.getOrElse { "thread row: ${it.message}" }
        Log.i(TAG, "sms.read: default SMS app told (thread=$thread, $row)")
    }
}
