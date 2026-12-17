package app.tether.helper

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** REGISTER: a dead system service is recognised however AudioManager wraps it (2026-12-14, A73). */
class SystemWatchTest {
    @Test fun deadSystemIsRecognisedThroughWrappers() {
        val dead = android.os.DeadSystemException()
        assertTrue(SystemWatch.isDead(dead))
        assertTrue(SystemWatch.isDead(RuntimeException(dead)))
        assertTrue(SystemWatch.isDead(RuntimeException(RuntimeException(android.os.DeadObjectException()))))
    }

    @Test fun otherErrorsAreNot() {
        assertFalse(SystemWatch.isDead(null))
        assertFalse(SystemWatch.isDead(SecurityException("no permission")))
        assertFalse(SystemWatch.isDead(RuntimeException(IllegalStateException("x"))))
    }
}
