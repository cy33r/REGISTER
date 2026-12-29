package app.tether.hub

import android.telephony.SmsManager
import app.tether.core.T
import app.tether.link.Hub
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import app.tether.screens.ScreenRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowSmsManager

/**
 * The A54 hub end to end, texts: sms.send (and its sent / delivered results), sms.schedule / sms.unschedule, sms.read,
 * sms.delete, sms.new and sms.unread, through the real SmsRepo and ScheduledSms over a SQLite SMS provider.
 */
@RunWith(ScreenRunner::class)
class HubTextsTest {
    private val app get() = Phone.app
    private val radio get() = Phone.radio()

    @Before fun setUp() { Phone.reset(); ShadowSmsManager.reset() }
    @After fun tearDown() = Phone.tearDown()

    @Test fun smsSendHandsTheTextToTheRadioAndReportsSentThenDelivered() {
        val c = FakeClient(app).connect()
        val id = c.send(T.SMS_SEND, JSONObject().put("to", "+10000000001").put("body", "hello there"))
        val sent = waitFor { radio.lastSentMultipartTextMessageParams }
        assertEquals("+10000000001", sent.destinationAddress)
        assertEquals("hello there", sent.parts.joinToString(""))
        assertTrue("no answer before the radio says so", c.none(T.SMS_RESULT, 100))
        // The radio's callbacks (SmsStatusReceiver): sent, then delivered, each answering the request.
        val req = shadowOf(sent.sentIntents[0]).savedIntent.getIntExtra("req", -1)
        app.hub.smsResult(req, 0, 1, delivery = false, error = null)
        assertEquals("sent", c.await(T.SMS_RESULT, id).b.getString("state"))
        c.clear()
        app.hub.smsResult(req, 0, 1, delivery = true, error = null)
        val delivered = c.await(T.SMS_RESULT, id)
        assertEquals("delivered", delivered.b.getString("state")); assertTrue(delivered.b.getBoolean("ok"))
    }

    @Test fun aRefusedTextIsReportedFailedWithTheRadiosError() {
        val c = FakeClient(app).connect()
        val id = c.send(T.SMS_SEND, JSONObject().put("to", "+10000000001").put("body", "hello"))
        val req = shadowOf(waitFor { radio.lastSentMultipartTextMessageParams }.sentIntents[0]).savedIntent.getIntExtra("req", -1)
        app.hub.smsResult(req, 0, 1, delivery = false, error = SmsManager.RESULT_ERROR_NO_SERVICE)
        val r = c.await(T.SMS_RESULT, id)
        assertFalse(r.b.getBoolean("ok")); assertEquals("failed", r.b.getString("state"))
        assertEquals("error ${SmsManager.RESULT_ERROR_NO_SERVICE}", r.b.getString("err"))
    }

    @Test fun anEmptyTextIsRefusedAtOnceAndNeverReachesTheRadio() {
        val c = FakeClient(app).connect()
        val r = c.ask(T.SMS_SEND, JSONObject().put("to", "+10000000001").put("body", ""), T.SMS_RESULT)
        assertFalse(r.b.getBoolean("ok")); assertEquals("failed", r.b.getString("state")); assertTrue(r.b.has("err"))
        assertNull(radio.lastSentMultipartTextMessageParams)
    }

    @Test fun scheduledTextsAreKeptListedToEveryClientAndUnscheduled() {
        val a = FakeClient(app).connect(name = "Test A"); val b = FakeClient(app).connect(name = "Test B")
        a.clear(); b.clear()
        val at = System.currentTimeMillis() + 3_600_000
        val r = a.ask(T.SMS_SCHEDULE, JSONObject().put("id", "s1").put("to", "+10000000001").put("body", "later").put("at", at), T.SMS_SCHEDULED)
        val item = r.b.getJSONArray("items").getJSONObject(0)
        assertEquals("s1", item.getString("id")); assertEquals(at, item.getLong("at")); assertFalse(r.b.has("err"))
        assertEquals(1, b.await(T.SMS_SCHEDULED).b.getJSONArray("items").length())
        assertEquals(listOf("s1"), app.scheduled.list().map { it.id })
        assertNull("not sent now", radio.lastSentMultipartTextMessageParams)
        // The same id replaces it (a new time or text).
        a.ask(T.SMS_SCHEDULE, JSONObject().put("id", "s1").put("to", "+10000000001").put("body", "changed").put("at", at + 60_000), T.SMS_SCHEDULED)
        assertEquals(listOf("changed"), app.scheduled.list().map { it.body })
        val gone = a.ask(T.SMS_UNSCHEDULE, JSONObject().put("id", "s1"), T.SMS_SCHEDULED)
        assertEquals(0, gone.b.getJSONArray("items").length())
        assertTrue(app.scheduled.list().isEmpty())
    }

    @Test fun anInvalidScheduleIsRefusedWithItsReasonAndNotKept() {
        val c = FakeClient(app).connect()
        val r = c.ask(T.SMS_SCHEDULE, JSONObject().put("id", "s1").put("to", "").put("body", "x").put("at", System.currentTimeMillis() + 60_000), T.SMS_SCHEDULED)
        assertEquals("empty recipient", r.b.getString("err"))
        assertTrue(app.scheduled.list().isEmpty())
    }

    @Test fun aScheduleForATimeAlreadyPastIsSentAtOnce() {
        val c = FakeClient(app).connect()
        c.ask(T.SMS_SCHEDULE, JSONObject().put("id", "now").put("to", "+10000000001").put("body", "due").put("at", System.currentTimeMillis() - 1000), T.SMS_SCHEDULED)
        assertEquals("due", waitFor { radio.lastSentMultipartTextMessageParams }.parts.joinToString(""))
        waitFor { app.scheduled.list().isEmpty().takeIf { it } }
    }

    @Test fun readOnAClientMarksTheThreadReadHereAndTellsTheOtherClients() {
        val t1 = Phone.sms("+10000000001", "one", read = false)
        val t2 = Phone.sms("+10000000001", "two", read = false)
        val t3 = Phone.sms("+10000000001", "three", read = false)
        val other = Phone.sms("+10000000002", "other thread", read = false)
        val a = FakeClient(app).connect(name = "Test A"); val b = FakeClient(app).connect(name = "Test B")
        a.clear(); b.clear()
        a.send(T.SMS_READ, JSONObject().put("thread", Phone.threadOf("+10000000001")).put("upTo", t2), id = null)
        val fwd = b.await(T.SMS_READ)
        assertEquals(t2, fwd.b.getLong("upTo"))
        assertTrue(Phone.isRead(t1)); assertTrue(Phone.isRead(t2))
        assertFalse("newer than upTo", Phone.isRead(t3)); assertFalse("another thread", Phone.isRead(other))
        assertTrue("never echoed to the client that read it", a.none(T.SMS_READ))
    }

    /** REGISTER: "Mark as unread" on the iPhone: that text only, and the asking client gets the list as it is now. */
    @Test fun unreadOnAClientMarksOnlyThatReceivedText() {
        val one = Phone.sms("+10000000001", "one", read = true)
        val two = Phone.sms("+10000000001", "two", read = true)
        val c = FakeClient(app).connect(name = "Test A")
        c.clear()
        c.send(T.SMS_UNREAD, JSONObject().put("ids", JSONArray().put(two)).put("all", false), id = null)
        assertEquals("[$two]", c.await(T.SMS_UNREAD).b.getJSONArray("ids").toString())
        assertFalse(Phone.isRead(two)); assertTrue(Phone.isRead(one))
    }

    /** REGISTER: the iPhone names the texts it read (one person's part of a thread shared by a bulk text). */
    @Test fun readByIdsMarksOnlyThoseTexts() {
        val mine = Phone.sms("+10000000001", "mine", read = false)
        val theirs = Phone.sms("+10000000001", "someone else's in the same thread", read = false)
        val a = FakeClient(app).connect(name = "Test A"); val b = FakeClient(app).connect(name = "Test B")
        a.clear(); b.clear()
        a.send(T.SMS_READ, JSONObject().put("thread", Phone.threadOf("+10000000001")).put("upTo", theirs)
            .put("ids", JSONArray().put(mine)), id = null)
        val fwd = b.await(T.SMS_READ)
        assertEquals(listOf(mine), longs(fwd.b.getJSONArray("ids")))
        assertTrue(Phone.isRead(mine)); assertFalse("not named", Phone.isRead(theirs))
    }

    @Test fun deleteByIdsRemovesTheRowsAndEveryClientHearsIt() {
        val keep = Phone.sms("+10000000001", "keep")
        val d1 = Phone.sms("+10000000001", "delete 1"); val d2 = Phone.sms("+10000000001", "delete 2")
        val a = FakeClient(app).connect(name = "Test A"); val b = FakeClient(app).connect(name = "Test B")
        val r = a.ask(T.SMS_DELETE, JSONObject().put("ids", JSONArray().put(d1).put(d2)), T.SMS_DELETED)
        assertTrue(r.b.getBoolean("ok")); assertEquals(setOf(d1, d2), longs(r.b.getJSONArray("ids")).toSet())
        assertEquals(listOf(keep), Phone.smsIds())
        assertEquals(setOf(d1, d2), longs(b.await(T.SMS_DELETED).b.getJSONArray("ids")).toSet())
    }

    @Test fun deletingAConversationRemovesItAllAndUnmutesIt() {
        Phone.sms("+10000000001", "a"); Phone.sms("+10000000001", "b")
        val other = Phone.sms("+10000000002", "other")
        val thread = Phone.threadOf("+10000000001")
        app.lists.setMuted(thread, true)
        val c = FakeClient(app).connect()
        val r = c.ask(T.SMS_DELETE, JSONObject().put("thread", thread), T.SMS_DELETED)
        assertTrue(r.b.getBoolean("ok")); assertEquals(thread, r.b.getLong("thread")); assertEquals(2, r.b.getJSONArray("ids").length())
        assertEquals(listOf(other), Phone.smsIds())
        assertFalse(app.lists.isMuted(thread))
    }

    @Test fun aNewTextIsPushedLiveButNotFromABlockedSender() {
        val before = Phone.sms("+10000000001", "already on the client")
        val c = FakeClient(app).connect()
        app.getSharedPreferences("sms", 0).edit().putLong("last_pushed", before).commit()
        app.lists.setBlocked("+10000000009", true)
        c.clear()
        val ok = Phone.sms("+10000000001", "live")
        Phone.sms("+10000000009", "from a blocked number")
        val sent = Phone.sms("+10000000009", "sent to a blocked number", type = 2)
        app.hub.pollSms()
        val news = waitFor { c.all(T.SMS_NEW).takeIf { it.size >= 2 } }
        assertEquals(listOf(ok, sent), news.map { it.b.getJSONObject("item").getLong("id") })
        // Polled again: nothing twice.
        c.clear(); app.hub.pollSms()
        assertTrue(c.none(T.SMS_NEW))
    }

    @Test fun theDebugDryRunSendsNothingAndKeepsNothing() {
        Hub.dryRun = true
        val doomed = Phone.sms("+10000000001", "stays")
        val c = FakeClient(app).connect()
        assertTrue(c.ask(T.SMS_SEND, JSONObject().put("to", "+10000000001").put("body", "x"), T.SMS_RESULT).b.getBoolean("ok"))
        assertNull(radio.lastSentMultipartTextMessageParams)
        c.ask(T.SMS_DELETE, JSONObject().put("ids", JSONArray().put(doomed)), T.SMS_DELETED)
        assertEquals(listOf(doomed), Phone.smsIds())
        val r = c.ask(T.SMS_SCHEDULE, JSONObject().put("id", "s").put("to", "+10000000001").put("body", "x").put("at", System.currentTimeMillis() + 60_000), T.SMS_SCHEDULED)
        assertEquals("dry run: not kept", r.b.getString("err")); assertTrue(app.scheduled.list().isEmpty())
    }

    private fun longs(a: JSONArray) = (0 until a.length()).map { a.getLong(it) }
}

/** Waits up to 5 s for [f] to give something (hub work runs on its own threads). */
fun <T : Any> waitFor(ms: Long = 5000, f: () -> T?): T {
    val end = System.currentTimeMillis() + ms
    while (System.currentTimeMillis() < end) { f()?.let { return it }; Thread.sleep(10) }
    throw AssertionError("nothing within $ms ms")
}
