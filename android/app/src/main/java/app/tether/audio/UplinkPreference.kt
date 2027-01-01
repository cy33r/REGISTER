package app.tether.audio

import android.content.SharedPreferences

/**
 * The first route to try when opening a call's uplink (Settings › Uplink method). The helper still tries the others
 * after it (`UplinkRoutes.fixedOrAuto`), so a manual choice that does not open never leaves a call without uplink.
 * [Method.AUTO] is what every version before this setting did: the last self-test's choice first, else the helper's
 * own order.
 */
internal class UplinkPreference(private val prefs: SharedPreferences) {
    enum class Method(val wire: String) {
        AUTO("auto"), INTERCEPT("intercept"), TELEPHONY_TX("telephony_tx"), POLICY_MIX("policy_mix");

        companion object {
            fun fromWire(value: String?): Method? = entries.firstOrNull { it.wire == value }
        }
    }

    init {
        // 1.8.3: a false alarm had left `policy_mix` here, and nobody heard the iPhone any more (Galaxy A73, 2027-01-01).
        if (!prefs.getBoolean(CLEARED, false)) prefs.edit().apply {
            if (prefs.getString(RECOMMENDED, null) == Method.POLICY_MIX.wire) remove(RECOMMENDED)
            putBoolean(CLEARED, true)
        }.apply()
    }

    val selection: Method
        get() = Method.fromWire(prefs.getString(OVERRIDE, null)) ?: Method.AUTO

    val preferred: Method
        get() = selection.takeUnless { it == Method.AUTO }
            ?: Method.fromWire(prefs.getString(RECOMMENDED, null)) ?: Method.AUTO

    /** A manual choice, or back to Automatic (the self-test's remembered choice is kept: Automatic works as before). */
    fun select(method: Method) {
        prefs.edit().apply {
            if (method == Method.AUTO) remove(OVERRIDE)
            else putString(OVERRIDE, method.wire)
        }.apply()
    }

    /** Forgets the manual choice and the self-test's choice: the helper's own order (`dbg.sh inject auto`). */
    fun reset() {
        prefs.edit().remove(OVERRIDE).remove(RECOMMENDED).apply()
    }

    fun rememberSelfTest(value: String?) {
        val method = Method.fromWire(value)?.takeUnless { it == Method.AUTO } ?: return
        prefs.edit().putString(RECOMMENDED, method.wire).apply()
    }

    /**
     * A call in Automatic whose injection the helper switched away from a track that was stuck or taken too slowly
     * (stats `injectSwitched` "old → new: why") to one whose uplink check heard the iPhone's voice: the next calls start with that
     * one, as after a self-test (#104: a Xiaomi took `intercept` at ~14.8 kHz, the far end heard nothing).
     */
    fun learnFromCall(stats: org.json.JSONObject) {
        learned(selection, stats.optString("injectSwitched").ifEmpty { null }, stats.optString("inject").ifEmpty { null },
            stats.optInt("uplinkSpeechFrames", -1), stats.optJSONObject("uplink")?.optString("state"))?.let { prefs.edit().putString(RECOMMENDED, it.wire).apply() }
    }

    companion object {
        /** What [learnFromCall] remembers, or null: Automatic only, a switch to another method, the iPhone's voice heard. */
        fun learned(selection: Method, switched: String?, inject: String?, uplinkSpeechFrames: Int, uplink: String?): Method? {
            if (selection != Method.AUTO || switched == null || uplinkSpeechFrames <= 0 || uplink != "ok") return null
            val to = Method.fromWire(inject)?.takeUnless { it == Method.AUTO } ?: return null
            return to.takeUnless { switched.substringBefore(" →").trim() == inject }
        }

        private const val CLEARED = "inject_cleared_183"
        private const val OVERRIDE = "inject_override"
        // Older versions stored both their self-test and ADB preference here.
        private const val RECOMMENDED = "inject"
    }
}
