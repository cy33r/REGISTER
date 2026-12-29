package app.tether.ext

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import app.tether.R
import app.tether.TetherApp
import app.tether.core.ext.ShareExtension
import app.tether.core.ext.WifiFile
import app.tether.link.LinkLog
import app.tether.ui.UiPrefs
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.OutputStream
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** REGISTER: the Android phone's end of ShareExtension: files to and from the iPhone, and the voicemail's messages. */
class PhoneShare(private val app: TetherApp) : ShareExtension.Host {
    val extension = ShareExtension(this)
    private val timer = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "share").apply { isDaemon = true } }
    private val files = Executors.newSingleThreadExecutor { r -> Thread(r, "share-files").apply { isDaemon = true } }
    private var ticking: java.util.concurrent.ScheduledFuture<*>? = null
    private val ctx get() = UiPrefs.wrap(app)

    /** Runs only while something is on its way. */
    @Synchronized private fun watch() {
        if (ticking != null) return
        ticking = timer.scheduleWithFixedDelay({
            if (extension.busy && extension.linked) extension.tick() else synchronized(this) { ticking?.cancel(false); ticking = null }
        }, 1, 1, TimeUnit.SECONDS)
    }

    private companion object {
        /** The first time the iPhone asks its owner for the local network. */
        const val COME_MS = 45_000
        val WIFI = Regex("(wlan|swlan|softap|ap_br_\\w+)\\d*")
    }

    // ---- to the iPhone

    /** A file picked in another app's Share menu, copied first: the permission to read it ends with that menu. */
    fun sendFile(uri: Uri): String? {
        if (!extension.linked) return ctx.getString(R.string.share_no_iphone)
        val name = (app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
            ?: uri.lastPathSegment?.substringAfterLast('/') ?: "file").take(120)
        val copy = File.createTempFile("send", null, File(app.cacheDir, "share").apply { mkdirs() })
        val ok = runCatching { app.contentResolver.openInputStream(uri)!!.use { i -> copy.outputStream().use { i.copyTo(it) } } }.isSuccess
        if (!ok || copy.length() == 0L) { copy.delete(); return ctx.getString(R.string.share_unreadable) }
        val f = UUID.randomUUID().toString().take(12)
        note(f, ctx.getString(R.string.share_sending, name), 0)
        files.execute { try { send(f, name, copy) } catch (t: Throwable) { failed(f, name, t) } finally { copy.delete() } }
        return null
    }

    /** Straight over Wi-Fi when the iPhone comes for it, else (up to 10 MB) over Bluetooth. */
    private fun send(f: String, name: String, file: File) {
        val size = file.length()
        if (overWifi(f, name, file, size)) { note(f, ctx.getString(R.string.share_sent, name), null); return }
        if (size > ShareExtension.MAX_SIZE) { note(f, ctx.getString(R.string.share_too_big), null); return }
        extension.send(ShareExtension.Offer(f, name, size.toInt(), "file"), file.readBytes()); watch()
    }

    private fun overWifi(f: String, name: String, file: File, size: Long): Boolean {
        val addrs = wifiAddresses().ifEmpty { return false }
        WifiFile.Door(f) { it.hostAddress in addrs }.use { door ->
            extension.askWifi(JSONObject().put("f", f).put("name", name).put("size", size).put("dir", "down").where(door, addrs)) {
                if (it?.optBoolean("ok") != true) door.close()
            }
            val pipe = door.await(COME_MS) ?: return false
            return try {
                awake { pipe.use { p -> file.inputStream().use { i -> p.send(i, size, { extension.resting }, percents(f, name, size)) } } }
                LinkLog.add("file to the iPhone over Wi-Fi: ${size / 1024} KB"); true
            } catch (t: Exception) { LinkLog.add("file to the iPhone over Wi-Fi broke off: ${t.message}"); if (size > ShareExtension.MAX_SIZE) throw t; false }
        }
    }

    /** The iPhone has a file for this phone: a door for it, and what came through into Downloads. */
    override fun wifi(ask: JSONObject, answer: (JSONObject) -> Unit) {
        val f = ask.optString("f"); val name = ask.optString("name").ifBlank { "file" }.take(120); val size = ask.optLong("size", -1)
        val addrs = wifiAddresses()
        if (ask.optString("dir") != "up" || f.isEmpty() || size < 1 || addrs.isEmpty()) { answer(JSONObject().put("ok", false)); return }
        val door = WifiFile.Door(f) { it.hostAddress in addrs }
        Thread({
            door.use {
                // Nobody came: the iPhone sends it over Bluetooth instead, or says that it cannot.
                val pipe = door.await(COME_MS) ?: return@use
                try {
                    val uri = awake { pipe.use { p ->
                        store(name) { o -> p.receive(o, size, percents(f, name, size)) }.also { p.stored() }
                    } }
                    LinkLog.add("file from the iPhone over Wi-Fi: ${size / 1024} KB")
                    note(f, ctx.getString(R.string.share_received, name), null, uri)
                } catch (t: Throwable) { failed(f, name, t) }
            }
        }, "wifi-file").start()
        answer(JSONObject().put("ok", true).where(door, addrs))
    }

    private fun JSONObject.where(d: WifiFile.Door, addrs: List<String>) = put("addrs", JSONArray(addrs)).put("port", d.port)
        .put("key", java.util.Base64.getEncoder().encodeToString(d.key))

    private fun failed(f: String, name: String, t: Throwable) {
        Log.w("Tether", "file: $t"); LinkLog.add("file not moved: ${t.message ?: t.javaClass.simpleName}")
        note(f, ctx.getString(R.string.share_failed, name), null)
    }

    /** The notification follows whole percents only. */
    private fun percents(f: String, name: String, size: Long): (Long) -> Unit {
        var last = 0
        return { at -> (100 * at / size).toInt().let { if (it >= last + 2) { last = it; note(f, ctx.getString(R.string.share_sending, name), it) } } }
    }

    private fun <T> awake(work: () -> T): T {
        val lock = app.getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tether:file")
        lock.acquire(60 * 60_000L)
        try { return work() } finally { runCatching { lock.release() } }
    }

    /** This phone's own addresses on Wi-Fi: as a guest and as the hotspot; never the mobile network's or a VPN's. */
    private fun wifiAddresses(): List<String> = runCatching {
        NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && WIFI.matches(it.name) }
            .flatMap { it.inetAddresses.toList() }.filterIsInstance<Inet4Address>().mapNotNull { it.hostAddress }
    }.getOrDefault(emptyList())

    fun sendVoicemail() { if (extension.linked) { app.voicemail.waiting().forEach { (o, b) -> extension.send(o, b) }; watch() } }

    override fun linked() { timer.execute { runCatching { sendVoicemail() } } }

    override fun progress(o: ShareExtension.Offer, sent: Int, error: String?) {
        when (o.kind) {
            "voicemail" -> if (error == null && sent >= o.size) app.voicemail.arrived(o.f)
            "file" -> when {
                error != null -> note(o.f, ctx.getString(R.string.share_failed, o.name), null)
                sent >= o.size -> note(o.f, ctx.getString(R.string.share_sent, o.name), null)
                else -> note(o.f, ctx.getString(R.string.share_sending, o.name), (100L * sent / o.size).toInt())
            }
        }
    }

    // ---- from the iPhone

    override fun accepts(o: ShareExtension.Offer): String? = if (o.kind == "file" || o.kind == "greeting") null else "kind"

    override fun received(o: ShareExtension.Offer, bytes: ByteArray) {
        if (o.kind == "greeting") { app.voicemail.setGreeting(bytes); return }
        val uri = runCatching { store(o.name) { it.write(bytes) } }.onFailure { Log.w("Tether", "file from the iPhone not saved: ${it.message}") }.getOrNull()
        note(o.f, if (uri != null) ctx.getString(R.string.share_received, o.name) else ctx.getString(R.string.share_failed, o.name), null, uri)
    }

    /** Into Downloads/REGISTER; the name keeps no path, and a file that broke off leaves nothing. */
    private fun store(name: String, write: (OutputStream) -> Unit): Uri {
        val clean = name.substringAfterLast('/').substringAfterLast('\\').filter { it >= ' ' }.trimStart('.').ifBlank { "file" }.take(120)
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(clean.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
        if (android.os.Build.VERSION.SDK_INT < 29) {
            val file = File(File(app.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "REGISTER").apply { mkdirs() }, clean)
            try { file.outputStream().use(write) } catch (t: Throwable) { file.delete(); throw t }
            return Uri.EMPTY
        }
        val v = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, clean); put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/REGISTER"); put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = app.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw java.io.IOException("no place in Downloads")
        try { app.contentResolver.openOutputStream(uri)!!.buffered().use(write) }
        catch (t: Throwable) { runCatching { app.contentResolver.delete(uri, null, null) }; throw t }
        app.contentResolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        return uri
    }

    override fun voicemail(change: JSONObject): JSONObject = app.voicemail.settings(change, app.hub.helper.connected && !app.hub.helper.audioBlocked())

    private fun note(f: String, text: String, percent: Int?, open: Uri? = null) {
        val nm = app.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("share", ctx.getString(R.string.share_channel), NotificationManager.IMPORTANCE_LOW))
        val b = Notification.Builder(app, "share").setSmallIcon(R.drawable.ic_ui_smartphone).setContentTitle(text).setAutoCancel(true)
        if (percent != null) b.setProgress(100, percent, false).setOngoing(true)
        if (open != null && open != Uri.EMPTY) {
            val i = Intent(Intent.ACTION_VIEW).setDataAndType(open, app.contentResolver.getType(open)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            b.setContentIntent(android.app.PendingIntent.getActivity(app, f.hashCode(), i, android.app.PendingIntent.FLAG_IMMUTABLE))
        }
        runCatching { nm.notify("share-$f", 71, b.build()) }
    }
}
