package app.tether.screens

import app.tether.helper.LocalMutes.Memory
import android.view.View
import android.widget.RadioButton
import app.tether.R
import app.tether.audio.UplinkPreference
import app.tether.audio.UplinkPreference.Method
import app.tether.ui.SettingsActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

@RunWith(ScreenRunner::class)
class UplinkSettingsTest {
    private val app get() = PhoneFixture.app
    private val preference get() = app.hub.uplinkPreference

    @Before fun setUp() = Screens.fresh()

    @Test fun aFailedMuteCheckDoesNotLeaveBothMicsOpenOnAnotherRoute() {
        val audio = app.hub.audio
        preference.select(Method.TELEPHONY_TX)
        audio.remember(Memory.BREAKS_UPLINK)
        assertEquals(Memory.BREAKS_UPLINK, audio.memory())
        preference.select(Method.INTERCEPT)
        assertEquals(null, audio.memory())
        audio.remember(Memory.OK)
        preference.select(Method.TELEPHONY_TX)
        assertEquals(Memory.BREAKS_UPLINK, audio.memory())
        assertEquals(Memory.OK, audio.memory("intercept"))
        audio.setMic(audio.mic)
        assertEquals(null, audio.memory())
        assertEquals(null, audio.memory("intercept"))
    }

    @Test fun manualChoiceSurvivesASelfTest() {
        app.prefs.edit().putString("inject", "intercept").apply()
        val settings = PhoneFixture.open(SettingsActivity::class.java).get()

        assertEquals(Method.INTERCEPT, preference.preferred)
        assertTrue(Screens.has(settings, settings.getString(R.string.ui_uplink_auto_preferred, "intercept")))
        Screens.tap(settings, "telephony_tx")
        assertTrue(isChecked(settings, "telephony_tx"))

        preference.rememberSelfTest("policy_mix")
        val saved = UplinkPreference(app.prefs)
        assertEquals(Method.TELEPHONY_TX, saved.selection)
        assertEquals(Method.TELEPHONY_TX, saved.preferred)
    }

    @Test fun automaticWorksAsBeforeWithTheSelfTestsChoiceFirst() {
        preference.select(Method.TELEPHONY_TX)
        preference.rememberSelfTest("policy_mix")
        val settings = PhoneFixture.open(SettingsActivity::class.java).get()
        Screens.tap(settings, settings.getString(R.string.ui_uplink_auto))

        // Back on Automatic, the self-test's choice goes first again, exactly as the stored "inject" did before.
        assertEquals(Method.AUTO, preference.selection)
        assertEquals(Method.POLICY_MIX, preference.preferred)
        assertTrue(isChecked(settings, settings.getString(R.string.ui_uplink_auto_preferred, "policy_mix")))
        preference.rememberSelfTest("intercept")
        assertEquals(Method.INTERCEPT, preference.preferred)
        // Tapping Automatic again (the screen still shows the earlier label) forgets nothing.
        Screens.tap(settings, settings.getString(R.string.ui_uplink_auto_preferred, "policy_mix"))
        assertTrue(isChecked(settings, settings.getString(R.string.ui_uplink_auto_preferred, "intercept")))
        assertEquals(Method.INTERCEPT, preference.preferred)
    }

    @Test fun withNothingStoredAutomaticLeavesTheOrderToTheHelper() {
        assertEquals(Method.AUTO, preference.selection)
        assertEquals("auto", preference.preferred.wire)
        preference.rememberSelfTest("")
        preference.rememberSelfTest("auto")
        preference.rememberSelfTest("callfwd")
        assertEquals(Method.AUTO, preference.preferred)
        preference.select(Method.INTERCEPT)
        preference.rememberSelfTest("telephony_tx")
        preference.reset()
        assertEquals(Method.AUTO, preference.selection)
        assertEquals(Method.AUTO, preference.preferred)
    }

    @Test @Config(qualifiers = "fa") fun persianChoicesAreLocalizedAndRightToLeft() {
        val settings = PhoneFixture.open(SettingsActivity::class.java).get()
        val title = Screens.require(settings, "روش ارسال صدا")

        assertEquals(View.LAYOUT_DIRECTION_RTL, title.layoutDirection)
        Screens.tap(settings, "policy_mix")
        assertEquals(Method.POLICY_MIX, preference.preferred)
        assertTrue(isChecked(settings, "policy_mix"))
        Screens.tap(settings, "خودکار")
        assertEquals(Method.AUTO, preference.preferred)
    }

    private fun isChecked(settings: SettingsActivity, label: String): Boolean {
        val slot = Screens.require(settings, label)
        val row = generateSequence(slot as View) { it.parent as? View }.first { it.isClickable }
        return Screens.all(row).filterIsInstance<RadioButton>().single().isChecked
    }
}
