package app.tether.telecom

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Galaxy A54, 2026-11-29: an ended call came back under a new id and stayed "going" for hours. */
class CallTableTest {
    private var n = 0
    private val table = CallTable<String> { "id${++n}" }

    @Test fun aLookupNeverAddsACall() {
        val id = table.register("call")
        assertEquals(id, table.register("call"))
        table.remove("call")
        // Before 1.3.1 the id lookup of a late callback registered the removed call again.
        assertNull(table.idOf("call"))
        assertTrue(table.values().isEmpty())
    }

    @Test fun callsAndroidNoLongerHasArePruned() {
        val a = table.register("a"); table.register("b")
        assertEquals(listOf("b" to "id2"), table.pruneTo(listOf("a")))
        assertEquals(listOf("a"), table.values())
        assertEquals("a", table[a])
        assertEquals("no in-call service: Android has no calls", 1, table.pruneTo(emptyList()).size)
        assertTrue(table.byIds.isEmpty())
    }

    @Test fun aCallThatComesBackKeepsItsId() {
        assertEquals("old", table.register("a", "old"))
        assertEquals("a", table["old"])
        assertEquals("old", table.register("a"))
    }

    @Test fun aHungUpCallAndroidKeepsGoesBackToThePhone() {
        assertEquals(true, Linger.bridges(lingering = true, hungUp = false, otherCall = false))
        assertEquals("the phone's microphone is back", false, Linger.bridges(lingering = true, hungUp = true, otherCall = false))
        assertEquals("no other call takes the phone's microphone", false, Linger.bridges(lingering = true, hungUp = true, otherCall = true))
        assertEquals(true, Linger.bridges(lingering = false, hungUp = false, otherCall = true))
        assertEquals(false, Linger.bridges(lingering = false, hungUp = false, otherCall = false))
    }

    @Test fun onlyTheOneOutgoingSimCallCanLinger() {
        assertEquals(true, Linger.holdsEnd(outgoing = true, testLine = false, otherCalls = 0))
        assertEquals(false, Linger.holdsEnd(outgoing = false, testLine = false, otherCalls = 0))
        assertEquals(false, Linger.holdsEnd(outgoing = true, testLine = true, otherCalls = 0))
        assertEquals(false, Linger.holdsEnd(outgoing = true, testLine = false, otherCalls = 1))
        assertEquals("dialing", Linger.state("alerting"))
        assertEquals("active", Linger.state(null))
    }
}
