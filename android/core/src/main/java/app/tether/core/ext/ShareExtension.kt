package app.tether.core.ext

import app.tether.core.Message
import app.tether.core.T
import org.json.JSONObject
import java.util.Base64

/**
 * REGISTER: `x.register.share`: files between the two phones, voicemail messages and the voicemail greeting, in small
 * pieces over the link that is there anyway (no Wi-Fi). Same rules on the iPhone (ShareExtension.swift).
 *
 * - `.offer` request `{f, name, size, kind, meta?, sum?}` (`sum`: SHA-256 of the whole, in hex) → `{f, ok, err?, at?}`: `at` bytes of it are here already (the link
 *   dropped in the middle): it goes on from there
 * - `.part` request `{f, at, d}` (Base64) → `{f, at}`: how many bytes the receiver has now
 * - `.cancel` `{f}`
 * - `.wifi` request `{f, name, size, dir: "up"|"down", addrs?, port?, key?, sum?}` → `{f, ok, at?, addrs?, port?, key?, sum?}`: a
 *   file (any size) straight over Wi-Fi ([WifiFile]), "up" from the iPhone, "down" to it. Both phones listen and each
 *   says where and with which key; the first connection is used. `at`: bytes the receiver kept of an earlier try. Not
 *   possible: the parts above.
 * - `.vm` request `{on?, delay?}` → `{on, delay, greeting, ready}` (the phone's voicemail)
 *
 * One file at a time in each direction. Nothing is sent while a call has the link's audio.
 */
class ShareExtension(private val host: Host, private val clock: () -> Long = { System.nanoTime() / 1_000_000 }) : TetherExtension {
    /** What is offered: [kind] is "file", "voicemail" or "greeting". */
    data class Offer(val f: String, val name: String, val size: Int, val kind: String, val meta: JSONObject? = null) {
        fun json(): JSONObject = JSONObject().put("f", f).put("name", name).put("size", size).put("kind", kind).apply { meta?.let { put("meta", it) } }
    }

    interface Host {
        /** Null to take it, else why not. */
        fun accepts(o: Offer): String?
        /** A whole file came. */
        fun received(o: Offer, bytes: ByteArray)
        /** [sent] of the file's bytes are over there; [error] ends it. */
        fun progress(o: Offer, sent: Int, error: String?)
        /** The voicemail's settings, changed first when [change] names them. */
        fun voicemail(change: JSONObject): JSONObject
        fun linked() {}
        /** The other phone asks for a file straight over Wi-Fi: [answer] once. */
        fun wifi(ask: JSONObject, answer: (JSONObject) -> Unit) = answer(JSONObject().put("ok", false))
    }

    companion object {
        const val ID = "x.register.share"
        const val OFFER = "$ID.offer"; const val PART = "$ID.part"; const val CANCEL = "$ID.cancel"; const val VM = "$ID.vm"; const val WIFI = "$ID.wifi"
        const val MAX_SIZE = 10 * 1024 * 1024
        /** Raw bytes of one part: under the 16 KB an extension message may have. */
        const val PART_BYTES = 9_000
        const val WINDOW = 3
        const val STALL_MS = 12_000L
        private fun sha256(b: ByteArray) = java.security.MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) }
    }

    private class Out(val o: Offer, val bytes: ByteArray) { val sum = sha256(bytes); var accepted = false; var acked = 0; var next = 0; var at = 0L }
    private class In(val o: Offer, val sum: String) { val data = java.io.ByteArrayOutputStream(o.size.coerceAtMost(1 shl 20)) }

    override val id = ID
    override val types = setOf(OFFER, PART, CANCEL, VM, WIFI)

    private var session: ExtensionSession? = null
    private val queue = ArrayDeque<Out>()
    private var incoming: In? = null
    private val asked = HashMap<Int, (JSONObject?) -> Unit>()

    /** A call has the link's audio: files wait. */
    val resting: Boolean @Synchronized get() = session?.link?.inCall == true

    /** Asks the other phone for a file straight over Wi-Fi; [answer] gets null when it cannot (an older build) or went. */
    fun askWifi(b: JSONObject, answer: (JSONObject?) -> Unit) {
        val went = synchronized(this) { session?.request(WIFI, b)?.also { asked[it] = answer } }
        if (went == null) answer(null)
    }

    val linked: Boolean @Synchronized get() = session != null
    val busy: Boolean @Synchronized get() = queue.isNotEmpty()

    /** Queued; goes out now or once the other phone is back. */
    @Synchronized fun send(o: Offer, bytes: ByteArray) {
        if (queue.any { it.o.f == o.f }) return
        queue.addLast(Out(o, bytes)); pump()
    }

    @Synchronized fun cancel(f: String) {
        val out = queue.firstOrNull { it.o.f == f } ?: return
        queue.remove(out)
        session?.send(CANCEL, JSONObject().put("f", f))
        pump()
    }

    /** Called about once a second while [busy]: sends on after a call, and again what got no answer. */
    @Synchronized fun tick() {
        val out = queue.firstOrNull() ?: return
        if (session?.link?.inCall == true) { out.at = clock(); return }
        if (clock() - out.at > STALL_MS) { out.next = out.acked; out.at = 0 }
        pump()
    }

    override fun onLink(session: ExtensionSession, up: Boolean) {
        val left = ArrayList<(JSONObject?) -> Unit>()
        synchronized(this) {
            if (!up) { left += asked.values; asked.clear() }
            if (up) { this.session = session } else if (this.session == session) this.session = null   // what came of a file stays: it goes on from there
            for (o in queue) { o.accepted = false; o.acked = 0; o.next = 0; o.at = 0 }
            if (up) pump()
        }
        left.forEach { it(null) }
        if (up) host.linked()
    }

    private fun pump() {
        val s = session ?: return
        if (s.link.inCall) return
        val out = queue.firstOrNull() ?: return
        if (!out.accepted) {
            if (out.at != 0L) return
            out.at = clock()
            s.request(OFFER, out.o.json().put("sum", out.sum))
            return
        }
        while (out.next < out.bytes.size && out.next - out.acked < WINDOW * PART_BYTES) {
            val end = minOf(out.next + PART_BYTES, out.bytes.size)
            val d = Base64.getEncoder().encodeToString(out.bytes.copyOfRange(out.next, end))
            // Refused (too many a second): the next answer or tick goes on from here.
            if (s.request(PART, JSONObject().put("f", out.o.f).put("at", out.next).put("d", d)) == null) return
            out.next = end; out.at = clock()
        }
    }

    override fun onMessage(session: ExtensionSession, message: Message) {
        if (session.dry) return
        val b = message.b
        message.re?.let { re ->
            val a = synchronized(this) { asked.remove(re) }
            if (a != null) a(b.takeIf { message.t == WIFI }) else if (message.t != WIFI) answered(message)
            return
        }
        when (message.t) {
            OFFER -> {
                val o = Offer(b.optString("f"), b.optString("name"), b.optInt("size", -1), b.optString("kind"), b.optJSONObject("meta"))
                val why = if (o.f.isEmpty() || o.size !in 1..MAX_SIZE) "size" else host.accepts(o)
                val at = synchronized(this) {
                    if (why != null) 0 else {
                        if (incoming?.o.let { it?.f != o.f || it.size != o.size || it.kind != o.kind } || incoming?.sum != b.optString("sum")) incoming = In(o, b.optString("sum"))
                        incoming!!.data.size()
                    }
                }
                session.reply(message, JSONObject().put("f", o.f).put("ok", why == null).put("at", at).apply { why?.let { put("err", it) } })
            }
            PART -> {
                var whole: Pair<Offer, ByteArray>? = null
                val have = synchronized(this) {
                    val i = incoming?.takeIf { it.o.f == b.optString("f") } ?: return@synchronized -1
                    if (b.optInt("at", -1) == i.data.size()) {
                        val d = runCatching { Base64.getDecoder().decode(b.optString("d")) }.getOrDefault(ByteArray(0))
                        if (i.data.size() + d.size <= i.o.size) i.data.write(d)
                    }
                    if (i.data.size() == i.o.size) {
                        incoming = null
                        val all = i.data.toByteArray()
                        // Damaged: refused, and the sender says that the file did not go.
                        if (i.sum.isNotEmpty() && i.sum != sha256(all)) -1 else { whole = i.o to all; i.o.size }
                    } else i.data.size()
                }
                whole?.let { (o, bytes) -> host.received(o, bytes) }
                session.reply(message, JSONObject().put("f", b.optString("f")).put("at", have))
            }
            CANCEL -> synchronized(this) { if (incoming?.o?.f == b.optString("f")) incoming = null }
            WIFI -> host.wifi(b) { session.reply(message, it.put("f", b.optString("f"))) }
            VM -> session.reply(message, host.voicemail(b))
        }
    }

    private fun answered(m: Message) {
        var told: Triple<Offer, Int, String?>? = null
        synchronized(this) {
            val out = queue.firstOrNull() ?: return
            if (m.t != T.ERROR && m.b.optString("f") != out.o.f) return
            out.at = clock()
            when {
                m.t == T.ERROR -> { queue.removeFirst(); told = Triple(out.o, out.acked, m.b.optString("code", "failed")) }
                m.t == OFFER -> if (m.b.optBoolean("ok")) { out.accepted = true; out.acked = m.b.optInt("at", 0).coerceIn(0, out.bytes.size); out.next = out.acked }
                    else { queue.removeFirst(); told = Triple(out.o, 0, m.b.optString("err", "refused")) }
                m.t == PART -> {
                    val at = m.b.optInt("at", -1)
                    if (at < 0) { queue.removeFirst(); told = Triple(out.o, out.acked, "stopped") }
                    else {
                        out.acked = maxOf(out.acked, at)
                        if (out.acked >= out.bytes.size) queue.removeFirst()
                        told = Triple(out.o, out.acked, null)
                    }
                }
            }
            pump()
        }
        told?.let { (o, sent, err) -> host.progress(o, sent, err) }
    }
}
