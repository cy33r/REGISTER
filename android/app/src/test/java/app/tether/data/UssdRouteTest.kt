package app.tether.data

import org.junit.Assert.*
import org.junit.Test

class UssdRouteTest {
    @Test fun aRefusalSaysWhatHelps() {
        assertEquals(UssdRoute.REFUSED, UssdRoute.refusedNote(adb = true))
        assertTrue(UssdRoute.refusedNote(adb = false).contains("Wireless debugging"))
    }

    private fun node(cls: String, text: String, id: String = "") =
        "<node text=\"$text\" resource-id=\"$id\" class=\"$cls\" package=\"com.android.phone\" bounds=\"[0,0][10,10]\" />"

    @Test fun aSpinnerIsNoAnswer() {
        val busy = "<hierarchy>" + node("android.widget.ProgressBar", "") + node("android.widget.TextView", "USSD code running…", "android:id/message") + "</hierarchy>"
        assertTrue(UssdScreen.running(busy))
        val menu = "<hierarchy>" + node("android.widget.TextView", "ستاره یک&#10;0-مکالمه&#10;1-شارژ", "android:id/message") +
            node("android.widget.EditText", "") + node("android.widget.Button", "Send", "android:id/button1") + "</hierarchy>"
        assertFalse(UssdScreen.running(menu)); assertTrue(UssdScreen.waitsForReply(menu))
        assertEquals("ستاره یک\n0-مکالمه\n1-شارژ", UssdScreen.text(menu))
    }
}
