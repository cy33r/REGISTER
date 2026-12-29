package app.tether.telecom

import android.util.Log
import app.tether.TetherApp
import app.tether.core.G711
import app.tether.core.ext.ShareExtension
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.PI
import kotlin.math.sin

/**
 * REGISTER: the answering machine's side of one call, without Android: the greeting and a tone go out, then what the
 * caller says is kept (8 kHz µ-law, as the phone network carries it). Fed 20 ms of 16 kHz sound at a time.
 */
class VoiceMachine(greeting: ByteArray, private val maxSeconds: Int = 120, private val quietSeconds: Int = 8) {
    companion object {
        const val RATE = 16_000
        const val FRAME = RATE / 50
        /** Loudness (RMS) above which a frame counts as somebody speaking. */
        const val VOICE = 350.0

        fun rms(p: ShortArray): Double { var s = 0.0; for (v in p) s += v.toDouble() * v; return if (p.isEmpty()) 0.0 else kotlin.math.sqrt(s / p.size) }
    }

    private val out: ShortArray = run {
        val voice = G711.decode(greeting)
        val lead = RATE * 7 / 10; val beep = RATE * 4 / 10; val gap = RATE / 5
        ShortArray(lead + voice.size * 2 + gap + beep) { i ->
            val v = i - lead
            when {
                v < 0 -> 0
                // 8 → 16 kHz: every second sample is the middle of its neighbours.
                v < voice.size * 2 -> { val a = voice[v / 2].toInt(); val b = voice.getOrElse(v / 2 + 1) { 0 }.toInt(); (if (v % 2 == 0) a else (a + b) / 2).toShort() }
                v < voice.size * 2 + gap -> 0
                else -> (sin(2 * PI * 1000 * v / RATE) * 7000).toInt().toShort()
            }
        }
    }
    private var at = 0
    private val kept = ByteArrayOutputStream()
    private var frames = 0
    private var voiced = 0
    private var quiet = 0

    val greeted: Boolean @Synchronized get() = at >= out.size
    /** The message is over: nobody speaks any more, or it is as long as it may be. */
    val done: Boolean @Synchronized get() = frames >= maxSeconds * 50 || quiet >= quietSeconds * 50

    /** The next 20 ms to say, or null once the tone is over. */
    @Synchronized fun next(): ShortArray? {
        if (at >= out.size) return null
        return ShortArray(FRAME) { out.getOrElse(at + it) { 0 } }.also { at += FRAME }
    }

    /** What the caller said in 20 ms; nothing is kept before the tone is over. */
    @Synchronized fun heard(pcm: ShortArray) {
        if (at < out.size || frames >= maxSeconds * 50) return
        frames++
        if (rms(pcm) > VOICE) { voiced++; quiet = 0 } else quiet++
        for (i in 0 until pcm.size / 2) kept.write(G711.encode(((pcm[2 * i] + pcm[2 * i + 1]) / 2).toShort()).toInt())
    }

    /** The message, or null when nobody said anything (half a second of voice at least). */
    @Synchronized fun message(): ByteArray? = if (voiced < 25) null else kept.toByteArray().let { b ->
        // The quiet at its end is not part of it (a second stays).
        b.copyOf((b.size - (quiet * 160 - 8000).coerceAtLeast(0)).coerceAtLeast(8000).coerceAtMost(b.size))
    }
}

/**
 * REGISTER: voicemail of the Android phone, off until the owner recorded a greeting on the iPhone and turned it on: a call
 * nobody answers is taken after a while, the greeting says that the message is recorded, and the message goes to the
 * iPhone (kept here until it arrived there).
 */
class Voicemail(private val app: TetherApp) {
    private val dir = File(app.filesDir, "voicemail").apply { mkdirs() }
    private val greetingFile = File(dir, "greeting.ulaw")

    val on: Boolean get() = app.prefs.getBoolean("vm_on", false) && greetingFile.exists()
    val delaySeconds: Int get() = app.prefs.getInt("vm_delay", 25).coerceIn(10, 40)
    fun greeting(): ByteArray? = runCatching { greetingFile.takeIf { it.exists() }?.readBytes()?.takeIf { it.size >= 8000 } }.getOrNull()

    fun setGreeting(bytes: ByteArray) { greetingFile.writeBytes(bytes) }

    fun settings(change: JSONObject, ready: Boolean): JSONObject {
        app.prefs.edit().apply {
            if (change.has("on")) putBoolean("vm_on", change.optBoolean("on"))
            if (change.has("delay")) putInt("vm_delay", change.optInt("delay", 25))
        }.apply()
        return JSONObject().put("on", on).put("delay", delaySeconds).put("greeting", greetingFile.exists()).put("ready", ready)
    }

    /** Whether this ringing call is one for the machine: only a real call, alone, from somebody not blocked. */
    fun takes(calls: List<app.tether.core.CallInfo>, cid: String): Boolean {
        val c = calls.firstOrNull { it.cid == cid } ?: return false
        return on && c.state == "ringing" && calls.count { it.state != "ended" } == 1 && !app.lists.isBlocked(c.num)
    }

    fun store(number: String, at: Long, bytes: ByteArray) {
        val name = "$at-${bytes.size}"
        runCatching {
            File(dir, "$name.ulaw").writeBytes(bytes)
            File(dir, "$name.json").writeText(JSONObject().put("num", number).put("date", at).toString())
        }.onFailure { Log.e("Tether", "voicemail not kept", it) }
    }

    /** Messages the iPhone does not have yet, oldest first. */
    fun waiting(): List<Pair<ShareExtension.Offer, ByteArray>> = dir.listFiles { f -> f.extension == "json" }.orEmpty().sortedBy { it.name }.mapNotNull { j ->
        runCatching {
            val sound = File(dir, j.nameWithoutExtension + ".ulaw").readBytes()
            ShareExtension.Offer("vm-" + j.nameWithoutExtension, "voicemail", sound.size, "voicemail", JSONObject(j.readText())) to sound
        }.getOrNull()
    }

    fun arrived(f: String) {
        val name = f.removePrefix("vm-").filter { it.isDigit() || it == '-' }
        File(dir, "$name.ulaw").delete(); File(dir, "$name.json").delete()
    }
}
