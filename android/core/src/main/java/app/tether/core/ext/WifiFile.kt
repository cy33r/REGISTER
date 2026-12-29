package app.tether.core.ext

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * REGISTER: one file straight between the two phones over the Wi-Fi both are on (or the Android phone's hotspot), any
 * size. Same rules on the iPhone (WifiFile.swift).
 *
 * The Android phone listens, the iPhone connects; the port and a key made for this one file travel over the encrypted
 * Bluetooth link (ShareExtension `.wifi`). On the wire: frames of a 4-byte length and AES-256-GCM ciphertext with its
 * tag; the nonce is the sender's side (0 the iPhone, 1 the Android phone), three zero bytes and the frame's number. The
 * iPhone's first frame is the file's id. Then the file in pieces, an empty frame while nothing goes (a call), and the
 * receiver's "ok" once all of it is stored.
 */
object WifiFile {
    const val CHUNK = 64 * 1024
    const val IPHONE = 0
    const val ANDROID = 1
    /** Silence that ends a transfer; a waiting sender says so every [REST_MS]. */
    const val SILENCE_MS = 30_000
    const val REST_MS = 5_000L
    private const val TAG = 16
    private val OK = "ok".toByteArray()

    fun newKey(): ByteArray = ByteArray(32).also { SecureRandom().nextBytes(it) }

    private fun nonce(side: Int, n: Long) = GCMParameterSpec(TAG * 8, ByteBuffer.allocate(12).put(side.toByte()).put(ByteArray(3)).putLong(n).array())

    fun seal(key: ByteArray, side: Int, n: Long, plain: ByteArray, len: Int = plain.size): ByteArray =
        Cipher.getInstance("AES/GCM/NoPadding").run { init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), nonce(side, n)); doFinal(plain, 0, len) }

    fun open(key: ByteArray, side: Int, n: Long, sealed: ByteArray): ByteArray =
        Cipher.getInstance("AES/GCM/NoPadding").run { init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), nonce(side, n)); doFinal(sealed) }

    /** The connected phones; [side] is this one. */
    class Pipe(private val socket: Socket, private val key: ByteArray, private val side: Int) : AutoCloseable {
        private val input = DataInputStream(socket.getInputStream().buffered(CHUNK))
        private val output = DataOutputStream(socket.getOutputStream().buffered(CHUNK))
        private var sent = 0L
        private var got = 0L

        fun write(b: ByteArray, len: Int = b.size) {
            val s = seal(key, side, sent++, b, len)
            output.writeInt(s.size); output.write(s); output.flush()
        }

        fun read(): ByteArray {
            val n = input.readInt()
            if (n !in TAG..CHUNK + TAG) throw IOException("a frame of $n bytes")
            return open(key, 1 - side, got++, ByteArray(n).also { input.readFully(it) })
        }

        /** The whole of [from] ([size] bytes); [rest] says when to wait. Returns once the other phone stored it. */
        fun send(from: InputStream, size: Long, rest: () -> Boolean = { false }, progress: (Long) -> Unit = {}) {
            val buf = ByteArray(CHUNK)
            var at = 0L
            while (at < size) {
                while (rest()) { write(ByteArray(0)); Thread.sleep(REST_MS) }
                val n = from.read(buf, 0, minOf(CHUNK.toLong(), size - at).toInt())
                if (n < 0) throw IOException("the file ended at $at of $size")
                write(buf, n); at += n; progress(at)
            }
            if (!read().contentEquals(OK)) throw IOException("not stored")
        }

        /** [size] bytes into [to]; the caller stores them and then says [stored]. */
        fun receive(to: OutputStream, size: Long, progress: (Long) -> Unit = {}) {
            var at = 0L
            while (at < size) {
                val b = read()
                if (at + b.size > size) throw IOException("more than $size bytes")
                to.write(b); at += b.size; progress(at)
            }
        }
        fun stored() = write(OK)

        override fun close() { runCatching { socket.close() } }
    }

    /** The Android phone's end: one port for one file, open until the iPhone that knows [key] came or it is closed. */
    class Door(private val f: String, val key: ByteArray = newKey(), private val local: (InetAddress) -> Boolean = { true }) : AutoCloseable {
        private val server = ServerSocket().apply { bind(InetSocketAddress(0), 4) }
        val port: Int get() = server.localPort

        /** Null when nobody came within [waitMs]. */
        fun await(waitMs: Int): Pipe? {
            val until = System.nanoTime() + waitMs * 1_000_000L
            while (true) {
                val left = ((until - System.nanoTime()) / 1_000_000).toInt()
                if (left <= 0) return null
                server.soTimeout = left
                val s = try { server.accept() } catch (_: IOException) { return null }
                try {
                    if (!local(s.localAddress)) throw IOException("not over Wi-Fi")
                    s.tcpNoDelay = true; s.soTimeout = 5_000
                    val p = Pipe(s, key, ANDROID)
                    if (!p.read().contentEquals(f.toByteArray())) throw IOException("another file")
                    s.soTimeout = SILENCE_MS
                    return p
                } catch (_: Exception) { runCatching { s.close() } }   // someone else on the Wi-Fi: keep waiting
            }
        }

        override fun close() { runCatching { server.close() } }
    }
}
