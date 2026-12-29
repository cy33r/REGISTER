package app.tether.core.ext

import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.Socket

class WifiFileTest {
    private val key = ByteArray(32) { it.toByte() }
    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

    /** The same values as in WifiFileTests.swift. */
    @Test fun framesReadTheSameOnBothPhones() {
        assertEquals("67b3d8953780556c0994cbc04abd58351754599e0d46ab6b", hex(WifiFile.seal(key, WifiFile.IPHONE, 1, "register".toByteArray())))
        assertEquals("f530a5dc235ea2548f8801e4515be674f34a", hex(WifiFile.seal(key, WifiFile.ANDROID, (1L shl 33) + 5, "ok".toByteArray())))
    }

    private fun come(d: WifiFile.Door, f: String, key: ByteArray = d.key) =
        WifiFile.Pipe(Socket(InetAddress.getLoopbackAddress(), d.port), key, WifiFile.IPHONE).apply { write(f.toByteArray()) }

    private val bytes = ByteArray(700_001) { (it * 31).toByte() }

    @Test fun aFileGoesBothWays() {
        WifiFile.Door("f1").use { d ->
            val got = ByteArrayOutputStream()
            val t = Thread { come(d, "f1").use { it.receive(got, bytes.size.toLong()); it.stored() } }.apply { start() }
            var said = 0L
            d.await(5_000)!!.use { it.send(ByteArrayInputStream(bytes), bytes.size.toLong(), { false }) { n -> said = n } }
            t.join(5_000)
            assertArrayEquals(bytes, got.toByteArray()); assertEquals(bytes.size.toLong(), said)
        }
        WifiFile.Door("f2").use { d ->
            val t = Thread { come(d, "f2").use { it.write(ByteArray(0)); it.send(ByteArrayInputStream(bytes), bytes.size.toLong()) } }.apply { start() }
            val got = ByteArrayOutputStream()
            d.await(5_000)!!.use { it.receive(got, bytes.size.toLong()); it.stored() }
            t.join(5_000)
            assertArrayEquals(bytes, got.toByteArray())
        }
    }

    @Test fun aStrangerIsTurnedAwayAndTheDoorStaysOpen() {
        WifiFile.Door("f1").use { d ->
            val stranger = come(d, "f1", ByteArray(32)); val wrong = come(d, "other"); val right = come(d, "f1")
            assertNotNull(d.await(5_000))
            listOf(stranger, wrong, right).forEach { it.close() }
            assertNull(d.await(50))
        }
    }

    @Test fun aClosedDoorEndsTheWait() {
        val d = WifiFile.Door("f1")
        Thread { Thread.sleep(50); d.close() }.start()
        assertNull(d.await(5_000))
    }
}
