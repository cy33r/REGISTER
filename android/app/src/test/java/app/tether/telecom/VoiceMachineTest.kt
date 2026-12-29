package app.tether.telecom

import app.tether.core.G711
import org.junit.Assert.*
import org.junit.Test
import kotlin.math.sin

class VoiceMachineTest {
    private val greeting = G711.encode(ShortArray(8000) { (sin(it / 5.0) * 8000).toInt().toShort() })
    private val voice = ShortArray(VoiceMachine.FRAME) { (sin(it / 7.0) * 6000).toInt().toShort() }
    private val quiet = ShortArray(VoiceMachine.FRAME)
    private fun greeted() = VoiceMachine(greeting, maxSeconds = 20).apply { while (next() != null) {} }

    @Test fun nothingIsKeptBeforeTheToneIsOver() {
        val m = VoiceMachine(greeting)
        assertEquals(VoiceMachine.FRAME, m.next()!!.size)
        repeat(100) { m.heard(voice) }
        assertFalse(m.greeted); assertNull(m.message())
    }

    @Test fun aMessageEndsWithTheQuietAfterIt() {
        val m = greeted()
        repeat(150) { m.heard(voice) }; assertFalse(m.done)
        repeat(400) { m.heard(quiet) }; assertTrue(m.done)
        assertEquals("3 s of voice and 1 s of quiet", 4 * 8000, m.message()!!.size)
    }

    @Test fun aCallerWhoSaysNothingLeavesNone() {
        val m = greeted(); repeat(400) { m.heard(quiet) }
        assertTrue(m.done); assertNull(m.message())
    }

    @Test fun aLongMessageStopsAtItsLimit() {
        val m = greeted(); repeat(1100) { m.heard(voice) }
        assertTrue(m.done); assertEquals(20 * 8000, m.message()!!.size)
    }
}
