package app.tether.screens

import android.content.Intent
import android.net.Uri
import android.provider.CallLog
import android.telecom.TelecomManager
import android.telephony.TelephonyManager
import android.widget.EditText
import app.tether.R
import app.tether.screens.PhoneFixture.ADA
import app.tether.screens.PhoneFixture.BOB
import app.tether.screens.PhoneFixture.LogRow
import app.tether.screens.PhoneFixture.app
import app.tether.screens.Screens.has
import app.tether.screens.Screens.tap
import app.tether.screens.Screens.texts
import app.tether.ui.DialerActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf

/** The phone's own dial pad and recent calls: typing, one Call button per SIM, carrier and secret codes, recents. */
@RunWith(ScreenRunner::class)
class DialerScreenTest {
    private fun s(id: Int, vararg args: Any) = app.getString(id, *args)
    private val telecom get() = shadowOf(app.getSystemService(TelecomManager::class.java))

    @Before fun setUp() {
        Screens.fresh()
    }

    private fun open(intent: Intent.() -> Unit = {}): DialerActivity {
        val a = PhoneFixture.open(DialerActivity::class.java, intent).get()
        Screens.settle { texts(a).any { it == s(R.string.dialer_recents_empty) } || PhoneFixture.log.isNotEmpty() && texts(a).size > 20 }
        return a
    }

    private fun number(a: DialerActivity) = Screens.all(Screens.root(a)).filterIsInstance<EditText>().single().text.toString()

    /** Types [digits] on the keys ("+" is a long press on 0, as on the pad). */
    private fun type(a: DialerActivity, digits: String) {
        for (d in digits) if (d == '+') Screens.longTap(Screens.require(a, "0")) else tap(a, d.toString())
    }

    @Test fun keysTypeDeleteAndClear() {
        val a = open()
        type(a, "123")
        assertEquals("123", number(a))
        tap(Screens.byDesc(a, s(R.string.dial_delete)))
        assertEquals("12", number(a))
        Screens.longTap(Screens.byDesc(a, s(R.string.dial_delete)))
        assertEquals("", number(a))
        Screens.longTap(Screens.require(a, "0"))
        assertEquals("a long press on 0 types +", "+", number(a))
    }

    @Test fun aCopiedNumberIsPastedAndEditedAtTheCursor() {
        val a = open()
        val clips = app.getSystemService(android.content.ClipboardManager::class.java)
        clips.setPrimaryClip(android.content.ClipData.newPlainText("", "دفتر: ۰۲۱-۱۲۳۴ ۵۶۷۸ داخلی"))
        type(a, "99")
        tap(Screens.byDesc(a, s(R.string.dial_paste)))
        assertEquals("only the number, in place of what was there", "02112345678", number(a))
        val field = Screens.all(Screens.root(a)).filterIsInstance<EditText>().single()
        field.setSelection(3)
        type(a, "7")
        assertEquals("021712345678", number(a))
        tap(Screens.byDesc(a, s(R.string.dial_delete)))
        assertEquals("02112345678", number(a))
        clips.setPrimaryClip(android.content.ClipData.newPlainText("", "سلام"))
        tap(Screens.byDesc(a, s(R.string.dial_paste)))
        assertEquals("a text without a number changes nothing", "02112345678", number(a))
    }

    @Test fun aTelLinkFillsTheNumber() {
        val a = open { data = Uri.parse("tel:$ADA") }
        assertEquals(ADA, number(a))
    }

    @Test fun oneSimHasOneCallButtonThatPlacesTheCall() {
        PhoneFixture.oneSim()
        val a = open()
        assertTrue(texts(a).toString(), has(a, s(R.string.dial)))
        type(a, "+10000000002")
        tap(a, s(R.string.dial))
        val out = telecom.lastOutgoingCall
        assertEquals(Uri.fromParts("tel", BOB, null), out.address)
        assertEquals("the field empties after dialing", "", number(a))
    }

    @Test fun twoSimsHaveACallButtonEachOnItsOwnSim() {
        PhoneFixture.twoSims()
        val a = open()
        // REGISTER: only the SIM's name on the button ("CALL · IR-…" did not fit); TalkBack still hears "call".
        val b = "LINE B"
        assertTrue(texts(a).toString(), has(a, "LINE A") && has(a, b))
        Screens.byDesc(a, s(R.string.dial_on_sim, b))
        type(a, "+10000000002")
        tap(a, b)
        @Suppress("DEPRECATION")
        assertEquals("placed on Line B's calling account", PhoneFixture.handle(3),
            telecom.lastOutgoingCall.extras.getParcelable<android.telecom.PhoneAccountHandle>(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE))
    }

    @Test fun aCarrierCodeGoesToUssdNotToACall() {
        PhoneFixture.oneSim()
        val a = open()
        type(a, "*100#")
        tap(a, s(R.string.dial))
        assertTrue("no call placed", telecom.allOutgoingCalls.isEmpty())
        val d = Screens.alert()!!
        assertTrue(Screens.dialogTexts(d).toString(), Screens.dialogTexts(d).contains("*100#"))
    }

    @Test fun aSecretCodeGoesToTheAppThatRegisteredIt() {
        PhoneFixture.oneSim()
        val a = open()
        type(a, "*#*#4636#*#*")
        tap(a, s(R.string.dial))
        assertTrue(telecom.allOutgoingCalls.isEmpty())
        assertEquals(listOf("4636"), shadowOf(app.getSystemService(TelephonyManager::class.java)).sentDialerSpecialCodes)
        assertEquals("", number(a))
    }

    @Test fun aLongPressOnOneCallsVoicemail() {
        PhoneFixture.oneSim()
        val a = open()
        Screens.longTap(Screens.require(a, "1"))
        assertEquals("voicemail", telecom.lastOutgoingCall.address.scheme)
    }

    @Test fun recentsListCallsWithNamesAndATapFillsTheNumber() {
        PhoneFixture.providers(listOf(LogRow(1, ADA, CallLog.Calls.MISSED_TYPE, 60_000), LogRow(2, BOB, CallLog.Calls.OUTGOING_TYPE, 120_000)),
            mapOf(ADA to "Ada Test"))
        val a = open()
        Screens.settle { has(a, "Ada Test") }
        assertTrue(texts(a).toString(), has(a, "Ada Test") && has(a, BOB))
        assertTrue(texts(a).toString(), texts(a).any { it.startsWith(s(R.string.call_type_missed)) })
        assertTrue(texts(a).toString(), texts(a).any { it.startsWith(s(R.string.call_type_out)) })
        tap(a, "Ada Test")
        assertEquals(ADA, number(a))
    }

    @Test fun noRecentCallsSaysSo() {
        PhoneFixture.providers()
        val a = open()
        Screens.settle { has(a, s(R.string.dialer_recents_empty)) }
        assertTrue(texts(a).toString(), has(a, s(R.string.dialer_recents_empty)))
    }
}
