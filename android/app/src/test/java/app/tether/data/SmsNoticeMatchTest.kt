package app.tether.data

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** REGISTER: which SMS-app notification belongs to a conversation read on the iPhone. */
class SmsNoticeMatchTest {
    @Test fun theSameNumberWrittenDifferentlyMatches() {
        assertTrue(SmsNoticeListener.matches(listOf("0912 345 6789"), listOf("+989123456789"), emptyList()))
        assertTrue(SmsNoticeListener.matches(listOf("+98 912 345 6789"), listOf("09123456789"), emptyList()))
    }

    @Test fun theContactsNameMatches() {
        assertTrue(SmsNoticeListener.matches(listOf("Ali", "hello"), listOf("+989123456789"), listOf("Ali")))
    }

    @Test fun anotherConversationDoesNot() {
        assertFalse(SmsNoticeListener.matches(listOf("Sara", "see you"), listOf("+989123456789"), listOf("Ali")))
        assertFalse(SmsNoticeListener.matches(listOf("0935 111 2222"), listOf("+989123456789"), emptyList()))
    }

    @Test fun aShortCodeSenderMatchesOnlyItself() {
        assertTrue(SmsNoticeListener.matches(listOf("10002000"), listOf("10002000"), emptyList()))
        assertFalse(SmsNoticeListener.matches(listOf("Your code is 12345"), listOf("10002000"), emptyList()))
    }

    @Test fun aNamedSenderMatches() {
        assertTrue(SmsNoticeListener.matches(listOf("BANK MELLAT"), listOf("Bank Mellat"), emptyList()))
    }

    /** REGISTER: only the person or the SMS app removing a notification means the text was seen on this phone. */
    @Test fun onlyRemovalsByThePersonOrTheAppMeanSeen() {
        val ns = android.service.notification.NotificationListenerService::class.java
        fun r(name: String) = ns.getField(name).getInt(null)
        for (n in listOf("REASON_CLICK", "REASON_CANCEL", "REASON_CANCEL_ALL", "REASON_APP_CANCEL", "REASON_APP_CANCEL_ALL"))
            assertTrue(n, SmsNoticeListener.seenReason(r(n)))
        for (n in listOf("REASON_LISTENER_CANCEL", "REASON_SNOOZED", "REASON_TIMEOUT", "REASON_CHANNEL_BANNED", "REASON_PACKAGE_BANNED"))
            assertFalse(n, SmsNoticeListener.seenReason(r(n)))
    }
}
