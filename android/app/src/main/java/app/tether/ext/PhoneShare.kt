package app.tether.ext

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import app.tether.R
import app.tether.TetherApp
import app.tether.core.ext.ShareExtension
import app.tether.ui.UiPrefs
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** REGISTER: the Android phone's end of ShareExtension: files to and from the iPhone, and the voicemail's messages. */
class PhoneShare(private val app: TetherApp) : ShareExtension.Host {
    val extension = ShareExtension(this)
    private val timer = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "share").apply { isDaemon = true } }
    private var ticking: java.util.concurrent.ScheduledFuture<*>? = null
    private val ctx get() = UiPrefs.wrap(app)

    /** Runs only while something is on its way. */
    @Synchronized private fun watch() {
        if (ticking != null) return
        ticking = timer.scheduleWithFixedDelay({
            if (extension.busy && extension.linked) extension.tick() else synchronized(this) { ticking?.cancel(false); ticking = null }
        }, 1, 1, TimeUnit.SECONDS)
    }

    // ---- to the iPhone

    /** A file picked in another app's Share menu. Returns what is wrong, or null. */
    fun sendFile(uri: Uri): String? {
        if (!extension.linked) return ctx.getString(R.string.share_no_iphone)
        val name = app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
            ?: uri.lastPathSegment?.substringAfterLast('/') ?: "file"
        val bytes = runCatching { app.contentResolver.openInputStream(uri)?.use { s ->
            val out = java.io.ByteArrayOutputStream(); val buf = ByteArray(64 * 1024)
            while (out.size() <= ShareExtension.MAX_SIZE) { val n = s.read(buf); if (n < 0) break; out.write(buf, 0, n) }
            out.toByteArray()
        } }.getOrNull() ?: return ctx.getString(R.string.share_unreadable)
        if (bytes.isEmpty()) return ctx.getString(R.string.share_unreadable)
        if (bytes.size > ShareExtension.MAX_SIZE) return ctx.getString(R.string.share_too_big)
        val o = ShareExtension.Offer(UUID.randomUUID().toString().take(12), name.take(120), bytes.size, "file")
        note(o, ctx.getString(R.string.share_sending, name), 0)
        extension.send(o, bytes); watch()
        return null
    }

    fun sendVoicemail() { if (extension.linked) { app.voicemail.waiting().forEach { (o, b) -> extension.send(o, b) }; watch() } }

    override fun linked() { timer.execute { runCatching { sendVoicemail() } } }

    override fun progress(o: ShareExtension.Offer, sent: Int, error: String?) {
        when (o.kind) {
            "voicemail" -> if (error == null && sent >= o.size) app.voicemail.arrived(o.f)
            "file" -> when {
                error != null -> note(o, ctx.getString(R.string.share_failed, o.name), null)
                sent >= o.size -> note(o, ctx.getString(R.string.share_sent, o.name), null)
                else -> note(o, ctx.getString(R.string.share_sending, o.name), (100L * sent / o.size).toInt())
            }
        }
    }

    // ---- from the iPhone

    override fun accepts(o: ShareExtension.Offer): String? = if (o.kind == "file" || o.kind == "greeting") null else "kind"

    override fun received(o: ShareExtension.Offer, bytes: ByteArray) {
        if (o.kind == "greeting") { app.voicemail.setGreeting(bytes); return }
        val uri = runCatching { save(o.name, bytes) }.onFailure { Log.w("Tether", "file from the iPhone not saved: ${it.message}") }.getOrNull()
        note(o, if (uri != null) ctx.getString(R.string.share_received, o.name) else ctx.getString(R.string.share_failed, o.name), null, uri)
    }

    /** Into Downloads/REGISTER; the name keeps no path. */
    private fun save(name: String, bytes: ByteArray): Uri? {
        val clean = name.substringAfterLast('/').substringAfterLast('\\').filter { it >= ' ' }.trimStart('.').ifBlank { "file" }.take(120)
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(clean.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
        if (android.os.Build.VERSION.SDK_INT < 29) {
            val dir = File(app.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "REGISTER").apply { mkdirs() }
            File(dir, clean).writeBytes(bytes); return Uri.EMPTY
        }
        val v = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, clean); put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/REGISTER"); put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = app.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: return null
        app.contentResolver.openOutputStream(uri)!!.use { it.write(bytes) }
        app.contentResolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        return uri
    }

    override fun voicemail(change: JSONObject): JSONObject = app.voicemail.settings(change, app.hub.helper.connected && !app.hub.helper.audioBlocked())

    private fun note(o: ShareExtension.Offer, text: String, percent: Int?, open: Uri? = null) {
        val nm = app.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("share", ctx.getString(R.string.share_channel), NotificationManager.IMPORTANCE_LOW))
        val b = Notification.Builder(app, "share").setSmallIcon(R.drawable.ic_ui_smartphone).setContentTitle(text).setAutoCancel(true)
        if (percent != null) b.setProgress(100, percent, false).setOngoing(true)
        if (open != null && open != Uri.EMPTY) {
            val i = Intent(Intent.ACTION_VIEW).setDataAndType(open, app.contentResolver.getType(open)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            b.setContentIntent(android.app.PendingIntent.getActivity(app, o.f.hashCode(), i, android.app.PendingIntent.FLAG_IMMUTABLE))
        }
        runCatching { nm.notify("share-${o.f}", 71, b.build()) }
    }
}
