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

    @Test fun aDamagedFileIsNoticed() {
        val file = java.io.File.createTempFile("wifi", null)
        try {
            for (good in listOf(true, false)) WifiFile.Door("f1").use { d ->
                val start = 100_000
                file.writeBytes(bytes.copyOf(start).also { if (!good) it[5] = 1 })
                val t = Thread { come(d, "f1").use { p -> runCatching {
                    val md = java.security.MessageDigest.getInstance("SHA-256").apply { update(bytes, 0, start) }
                    p.send(ByteArrayInputStream(bytes, start, bytes.size - start), bytes.size.toLong(), start = start.toLong(), sum = md)
                } } }.apply { start() }
                d.await(5_000)!!.use { p ->
                    java.io.FileOutputStream(file, true).use { p.receive(it, bytes.size.toLong(), start.toLong()) }
                    assertEquals(good, p.intact(file)); if (good) p.stored()
                }
                t.join(5_000)
            }
        } finally { file.delete() }
    }

    @Test fun aStrangerIsTurnedAwayAndTheDoorStaysOpen() {
        WifiFile.Door("f1").use { d ->
            val stranger = come(d, "f1", ByteArray(32)); val wrong = come(d, "other"); val right = come(d, "f1")
            assertNotNull(d.await(5_000))
            listOf(stranger, wrong, right).forEach { it.close() }
            assertNull(d.await(50))
        }
    }

    /** An iPhone that listens: takes the caller that knows the file and says the id back. */
    private fun iphone(f: String, work: (WifiFile.Pipe) -> Unit): WifiFile.Place {
        val s = java.net.ServerSocket(0, 1, InetAddress.getLoopbackAddress())
        Thread { s.use { WifiFile.Pipe(it.accept(), key, WifiFile.IPHONE).use { p -> if (p.read().contentEquals(f.toByteArray())) { p.write(f.toByteArray()); work(p) } } } }.start()
        return WifiFile.Place(listOf("127.0.0.1"), s.localPort, key)
    }

    @Test fun theAndroidPhoneReachesAnIphoneThatCannotCome() {
        val got = ByteArrayOutputStream()
        val to = iphone("f1") { it.send(ByteArrayInputStream(bytes, 700_000, 1), bytes.size.toLong(), start = 700_000) }
        WifiFile.Door("f1").use { d ->
            val p = WifiFile.meet(d, 5_000) { stop -> WifiFile.call("f1", to, 5_000, stop) { a -> Socket(a.address, a.port) } }!!
            p.use { it.receive(got, bytes.size.toLong(), start = 700_000); it.stored() }
        }
        assertArrayEquals("only what was missing", bytes.copyOfRange(700_000, 700_001), got.toByteArray())
    }

    @Test fun theDoorWinsWhenNobodyAnswersTheCall() {
        WifiFile.Door("f1").use { d ->
            val t = Thread { come(d, "f1").use { it.write("ok".toByteArray()); it.read() } }.apply { start() }
            val none = WifiFile.Place(listOf("127.0.0.1"), 1, key)
            val p = WifiFile.meet(d, 5_000) { stop -> WifiFile.call("f1", none, 5_000, stop) { a -> Socket(a.address, a.port) } }!!
            p.use { assertEquals("ok", String(it.read())); it.stored() }
            t.join(5_000)
        }
    }

    @Test fun nobodyAtAll() { WifiFile.Door("f1").use { d -> assertNull(WifiFile.meet(d, 100) { null }) } }

    @Test fun aClosedDoorEndsTheWait() {
        val d = WifiFile.Door("f1")
        Thread { Thread.sleep(50); d.close() }.start()
        assertNull(d.await(5_000))
    }
}
