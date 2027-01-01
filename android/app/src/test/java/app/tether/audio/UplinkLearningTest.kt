package app.tether.audio

import app.tether.audio.UplinkPreference.Method
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Automatic learns the inject method a call switched to (#104: a Xiaomi took `intercept` at ~14.8 kHz and the far end
 * heard nothing; the helper now tries the next method during the call, and the next calls start with the one that
 * carried the iPhone's voice).
 */
class UplinkLearningTest {
    private val slow = "intercept → telephony_tx: taken at about 14815 Hz instead of 16000 Hz"

    @Test fun aSwitchThatCarriedTheVoiceIsRemembered() {
        assertEquals(Method.TELEPHONY_TX, UplinkPreference.learned(Method.AUTO, slow, "telephony_tx", 945, "ok"))
    }

    @Test fun nothingIsLearnedWithoutAWorkingSwitch() {
        assertNull("no switch", UplinkPreference.learned(Method.AUTO, null, "intercept", 945, "ok"))
        assertNull("the iPhone's voice never went out", UplinkPreference.learned(Method.AUTO, slow, "telephony_tx", 0, "ok"))
        assertNull("stats without the figure", UplinkPreference.learned(Method.AUTO, slow, "telephony_tx", -1, "ok"))
        assertNull("back to the old method (nothing else opened)", UplinkPreference.learned(Method.AUTO, "intercept → intercept: slow", "intercept", 945, "ok"))
        assertNull("nothing proved that the voice arrives", UplinkPreference.learned(Method.AUTO, "telephony_tx → policy_mix: slow", "policy_mix", 945, "unverified"))
        assertNull("none opened", UplinkPreference.learned(Method.AUTO, "intercept → none: slow", null, 945, "ok"))
    }

    @Test fun aManualChoiceIsNeverOverridden() {
        for (m in listOf(Method.INTERCEPT, Method.TELEPHONY_TX, Method.POLICY_MIX))
            assertNull(m.wire, UplinkPreference.learned(m, slow, "telephony_tx", 945, "ok"))
    }
}
