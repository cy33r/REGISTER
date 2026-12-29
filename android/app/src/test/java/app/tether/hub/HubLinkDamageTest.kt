package app.tether.hub

import app.tether.core.Bytes
import app.tether.core.Record
import app.tether.core.T
import app.tether.screens.ScreenRunner
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * A session on a packet transport (L2CAP) keeps going through records that arrive twice, never or damaged, replaying
 * what a Bluetooth capture showed between an iPhone 17 and a OnePlus Nord N100 (2026-12-05), where each one used to end
 * the session (protocol §4, LinkDamage). Each `toPeerBytes` is one read, as one L2CAP packet arrives.
 */
@RunWith(ScreenRunner::class)
class HubLinkDamageTest {
    private val app get() = Phone.app

    @Before fun setUp() = Phone.reset()
    @After fun tearDown() = Phone.tearDown()

    private val BUDGET = 30   // LinkDamage's default

    private fun up() = app.hub.conns.any { it.isUp }

    private fun FakeClient.ping(): Pair<Record, Int> { val id = 900 + (Math.random() * 10000).toInt(); return sealed(T.PING, JSONObject().put("ts", 1), id) to id }

    /** Sends [r] as one packet and expects its pong. */
    private fun FakeClient.answered(r: Pair<Record, Int>) { pipe.toPeerBytes(r.first.encoded()); await(T.PONG, r.second) }

    private fun damagedCopy(r: Record) = r.encoded().also { it[20] = (it[20].toInt() xor 0x40).toByte() }

    @Test fun aDuplicateRecordKeepsTheSession() {
        val c = FakeClient(app, packets = true).connect()
        val p1 = c.ping()
        c.answered(p1)
        c.pipe.toPeerBytes(p1.first.encoded())
        // The captured duplicate was 16 bytes longer than the record it repeated (same counter, a consistent length).
        val e = p1.first.encoded(); val len = ((e[0].toInt() and 0xff) shl 8 or (e[1].toInt() and 0xff)) + 16
        c.pipe.toPeerBytes(byteArrayOf((len ushr 8).toByte(), len.toByte()) + e.copyOfRange(2, e.size) + ByteArray(16) { 7 })
        c.answered(c.ping())
        assertTrue(up())
    }

    @Test fun aMissingRecordKeepsTheSession() {
        val c = FakeClient(app, packets = true).connect()
        val p1 = c.ping(); c.ping(); val p3 = c.ping()   // the second is never sent
        c.answered(p1)
        c.answered(p3)
        assertTrue(up())
    }

    @Test fun aDamagedRecordIsDroppedAndTheNextPacketGoesOn() {
        val c = FakeClient(app, packets = true).connect()
        val p1 = c.ping(); val p2 = c.ping()
        c.pipe.toPeerBytes(damagedCopy(p1.first))
        assertTrue("dropped, not answered", c.none(T.PONG, 200))
        c.answered(p2)
        assertTrue(up())
    }

    @Test fun aDamagedHeaderMidPacketDropsTheRestAndAWrongStartIsSkipped() {
        val c = FakeClient(app, packets = true).connect()
        val p1 = c.ping(); val p2 = c.ping(); val p3 = c.ping()
        // A good record, then a header claiming a far counter and a long body: the rest of that packet goes.
        val junk = byteArrayOf(0x30, 0x00, 0x10) + Bytes.be64(99_999) + ByteArray(20)
        c.pipe.toPeerBytes(p1.first.encoded() + junk + p2.first.encoded())
        c.await(T.PONG, p1.second)
        // A packet that starts mid-record is skipped while resyncing; the next one that starts like a record is taken.
        c.pipe.toPeerBytes(p2.first.encoded().copyOfRange(5, 30))
        c.answered(p3)
        assertTrue(c.all(T.PONG).none { it.re == p2.second })
        assertTrue(up())
    }

    @Test fun aSkippedReadWhileResyncingLeavesNoStallBehind() {
        val c = FakeClient(app, packets = true).connect()
        val p1 = c.ping(); val p2 = c.ping(); val p3 = c.ping()
        c.pipe.toPeerBytes(damagedCopy(p1.first))
        // The first part of a record (it starts like one, so it is kept and waits), then a read that starts mid-record:
        // that one clears what was waiting and is skipped, and nothing is half received any more.
        val e2 = p2.first.encoded()
        c.pipe.toPeerBytes(e2.copyOfRange(0, 20))
        c.pipe.toPeerBytes(e2.copyOfRange(20, e2.size))
        val conn = app.hub.conns.first { it.isUp }
        assertEquals("the hub's stall check (10 s) must not end the session for bytes already dropped", 0L,
            conn.stalledMs(Long.MAX_VALUE / 2))
        c.answered(p3)
        assertTrue(up())
    }

    @Test fun recordsBackToBackAreNoStall() {
        val c = FakeClient(app, packets = true).connect()
        val p = List(3) { c.ping() }
        val all = p.map { it.first.encoded() }
        val conn = app.hub.conns.first { it.isUp }
        // Every read ends inside the next record, as while a file comes: the wait counts from the newest one.
        c.pipe.toPeerBytes(all[0] + all[1].copyOfRange(0, 10))
        val first = conn.stalledMs()
        Thread.sleep(120)
        c.pipe.toPeerBytes(all[1].copyOfRange(10, all[1].size) + all[2].copyOfRange(0, 10))
        assertTrue("$first then ${conn.stalledMs()} ms", conn.stalledMs() < 100)
        c.pipe.toPeerBytes(all[2].copyOfRange(10, all[2].size))
        c.await(T.PONG, p[2].second)
        assertEquals(0L, conn.stalledMs())
    }

    /** A ringing call the clients have seen; the count of call.state messages [c] got for it so far. */
    private fun ringing(c: FakeClient): Int {
        Phone.hubHearsCalls()
        Phone.ring("+10000000001")
        c.await(T.CALL_STATE) { it.b.optString("state") == "ringing" }
        return c.all(T.CALL_STATE).size
    }

    @Test fun callStatesGoOutAgainAfterALostRecordNowAndOnceMoreLater() {
        app.hub.lostRecordResendMs = 1_500   // room for the damaged record below to arrive before the second resend
        val c = FakeClient(app, packets = true).connect()
        val before = ringing(c)
        val p1 = c.ping(); c.ping(); val p3 = c.ping(); val p4 = c.ping()   // the second (it could be a call.answer) is lost
        c.answered(p1)
        c.answered(p3)
        waitFor { (c.all(T.CALL_STATE).size == before + 1).takeIf { it } }
        assertEquals("ringing", c.all(T.CALL_STATE).last().b.getString("state"))
        // A damaged record within the wait shares the second resend: one more, not two.
        c.pipe.toPeerBytes(damagedCopy(p4.first))
        waitFor { (c.all(T.CALL_STATE).size == before + 2).takeIf { it } }
        Thread.sleep(600)
        assertEquals("coalesced: no third", before + 2, c.all(T.CALL_STATE).size)
        assertTrue(up())
    }

    @Test fun noCallStateGoesOutAgainWithoutALostRecordOrWithoutACall() {
        app.hub.lostRecordResendMs = 300
        val c = FakeClient(app, packets = true).connect()
        val p1 = c.ping(); c.ping(); val p3 = c.ping()
        c.answered(p1)
        c.answered(p3)   // a lost record, but no call: nothing to re-send
        assertTrue(c.none(T.CALL_STATE, 600))
        val before = ringing(c)
        c.answered(c.ping()); c.answered(c.ping())   // nothing lost
        Thread.sleep(600)
        assertEquals(before, c.all(T.CALL_STATE).size)
    }

    @Test fun aLinkThatKeepsDamagingRecordsStillEnds() {
        val c = FakeClient(app, packets = true).connect()
        for (i in 0..BUDGET) { if (!up()) break; c.pipe.toPeerBytes(damagedCopy(c.ping().first)) }
        assertFalse("over the budget", up())
    }

    @Test fun aStreamTransportStillEndsTheSessionOnTheFirstBadRecord() {
        val c = FakeClient(app).connect()   // memory pipe: no packet boundaries
        c.pipe.toPeerBytes(damagedCopy(c.ping().first))
        assertFalse(up())
        assertEquals(0, app.hub.conns.count { it.isUp })
    }
}
