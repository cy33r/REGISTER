package app.tether.core.ext

import app.tether.core.Message
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.ArrayDeque

/** Two registries joined by a queue, as the two phones are. */
class ShareExtensionTest {
    class Side(var refuse: String? = null) : ShareExtension.Host {
        val got = ArrayList<Pair<ShareExtension.Offer, ByteArray>>(); var error: String? = null; var sent = 0
        override fun accepts(o: ShareExtension.Offer) = refuse
        override fun received(o: ShareExtension.Offer, bytes: ByteArray) { got += o to bytes }
        override fun progress(o: ShareExtension.Offer, sent: Int, error: String?) { this.sent = sent; this.error = error }
        override fun voicemail(change: JSONObject): JSONObject = JSONObject().put("on", change.optBoolean("on"))
    }

    private var now = 0L
    private val a = Side(); private val b = Side()
    private val ea = ShareExtension(a) { now }; private val eb = ShareExtension(b) { now }
    private val ra = ExtensionRegistry(clock = { now }); private val rb = ExtensionRegistry(clock = { now })
    private val wire = ArrayDeque<() -> Unit>()
    private var lose = 0

    private inner class Link(val to: () -> Pair<ExtensionRegistry, ExtensionLink>) : ExtensionLink {
        override val peerName = "Test"; override val peerKind = "phone"; override val transport = "memory"
        override var inCall = false
        override fun send(m: Message): Boolean {
            if (lose > 0 && m.id != null) {   // a request on its way, not an answer
                lose--; return true }
            val s = m.toJson()
            wire.add { val (r, l) = to(); r.route(l, Message.parse(s)) }; return true
        }
    }
    private val la: Link = Link { rb to lb }
    private val lb: Link = Link { ra to la }

    private fun join() {
        ra.register(ea); rb.register(eb); ra.start(); rb.start()
        ra.linkUp(la); rb.linkUp(lb)
        val caps = org.json.JSONArray().put("${ShareExtension.ID}/1")
        ra.peerCaps(la, caps); rb.peerCaps(lb, caps)
    }
    private fun run(rounds: Int = 5000) { var n = 0; while (n++ < rounds) { now += 60; (wire.poll() ?: return)() } }
    private val bytes = ByteArray(50_001) { (it * 31).toByte() }
    private val offer = ShareExtension.Offer("f1", "photo.jpg", bytes.size, "file")

    @Test fun aFileArrivesWhole() {
        join(); ea.send(offer, bytes); run()
        assertEquals(1, b.got.size); assertArrayEquals(bytes, b.got[0].second); assertEquals("photo.jpg", b.got[0].first.name)
        assertEquals(bytes.size, a.sent); assertFalse(ea.busy)
    }

    @Test fun lostPartsAreSentAgain() {
        join(); ea.send(offer, bytes); repeat(3) { now += 60; wire.poll()?.invoke() }
        lose = 2; run(); assertTrue(ea.busy)
        repeat(4) { now += ShareExtension.STALL_MS + 1; ea.tick(); run() }
        assertArrayEquals(bytes, b.got.single().second)
    }

    @Test fun aFileGoesOnAfterTheLinkDropped() {
        join(); ea.send(offer, bytes); repeat(8) { now += 60; wire.poll()?.invoke() }
        ra.linkDown(la); rb.linkDown(lb); wire.clear()
        val before = a.sent; assertTrue(before in 1 until bytes.size)
        var least = Int.MAX_VALUE
        ra.linkUp(la); rb.linkUp(lb)
        val caps = org.json.JSONArray().put("${ShareExtension.ID}/1"); a.sent = Int.MAX_VALUE
        ra.peerCaps(la, caps); rb.peerCaps(lb, caps)
        while (wire.isNotEmpty()) { now += 60; wire.poll()!!(); least = minOf(least, a.sent) }
        assertTrue("$least after $before", least >= before)
        assertArrayEquals(bytes, b.got.single().second)
    }

    @Test fun aRefusedFileSaysWhy() {
        join(); b.refuse = "full"; ea.send(offer, bytes); run()
        assertEquals("full", a.error); assertFalse(ea.busy); assertTrue(b.got.isEmpty())
    }

    @Test fun aWifiQuestionIsAnsweredOrGivenUp() {
        var heard: JSONObject? = null; var gone = false
        join(); ea.askWifi(JSONObject().put("f", "f1").put("dir", "up")) { heard = it }; run()
        assertEquals("a side without Wi-Fi says no", false, heard!!.getBoolean("ok")); assertEquals("f1", heard!!.getString("f"))
        ea.askWifi(JSONObject().put("f", "f2")) { gone = it == null }; ra.linkDown(la)
        assertTrue(gone)
    }

    @Test fun nothingGoesOutDuringACall() {
        join(); la.inCall = true; ea.send(offer, bytes); run()
        assertTrue(b.got.isEmpty()); la.inCall = false; ea.tick(); run()
        assertEquals(1, b.got.size)
    }
}
