package app.tether.ui

import android.app.Activity
import android.content.Intent
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.telecom.CallAudioState
import android.text.format.DateUtils
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import app.tether.R
import app.tether.TetherApp
import app.tether.core.CallInfo
import app.tether.telecom.CallRegistry
import app.tether.telecom.CallScreen

/**
 * The Android phone's own call screen. A call on the phone itself (answered or dialed here, or with no client linked)
 * gets what a phone app owes: mute, keypad (DTMF), hold / swap, the audio route (earpiece, speaker, Bluetooth), call
 * waiting, the SIM choice and the screen going dark at the ear. A call bridged to a client keeps Speaker and End.
 */
class CallActivity : Activity() {
    private val main = Handler(Looper.getMainLooper())
    private lateinit var title: TextView
    private lateinit var state: TextView
    private lateinit var second: TextView
    private lateinit var digits: TextView
    private lateinit var buttons: LinearLayout
    private var lookedUp: String? = null
    private var lookedUpName: String? = null
    /** What the buttons were built for; they are rebuilt only when it changes (the keypad must keep its taps). */
    private var shape = ""
    private var shownCid: String? = null
    private var keypad = false
    private var proximity: PowerManager.WakeLock? = null
    private var started = false
    private val tick = Runnable { refresh() }

    // REGISTER: the app's own language and look (UiPrefs), right to left in Persian.
    override fun attachBaseContext(base: android.content.Context) { super.attachBaseContext(UiPrefs.wrap(base)) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.decorView.layoutDirection = if (UiPrefs.isFa(this)) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
        // The manifest's showWhenLocked / turnScreenOn exist from Android 8.1; on 8.0 the window flags do the same.
        @Suppress("DEPRECATION")
        if (android.os.Build.VERSION.SDK_INT < 27) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
            android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        // REGISTER 1.6: always dark, whatever the theme, with the bridge on top and the controls on a panel below.
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL; setBackgroundColor(getColor(R.color.hero))
            setPadding(dp(16), dp(40), dp(16), dp(20))
            setOnApplyWindowInsetsListener { v, insets ->
                @Suppress("DEPRECATION")
                v.setPadding(dp(16), insets.systemWindowInsetTop + dp(16), dp(16), insets.systemWindowInsetBottom + dp(16)); insets
            }
        }
        @Suppress("DEPRECATION") run {
            window.statusBarColor = getColor(R.color.hero); window.navigationBarColor = getColor(R.color.hero)
            window.decorView.systemUiVisibility = 0   // light icons on the dark screen
        }
        root.addView(BridgeView(this), LinearLayout.LayoutParams(dp(220), dp(44)))
        root.addView(View(this), LinearLayout.LayoutParams(1, 0, 1f))
        root.addView(android.widget.ImageView(this).apply {
            setImageResource(R.drawable.ic_person); setColorFilter(getColor(R.color.on_mint))
            setPadding(dp(28), dp(28), dp(28), dp(28))
            background = Look.shape(this@CallActivity, R.color.mint, 40)
            layoutParams = LinearLayout.LayoutParams(dp(112), dp(112)).apply { bottomMargin = dp(16) }
        })
        title = TextView(this).apply {
            textSize = 29f; setTextColor(getColor(R.color.hero_text)); gravity = Gravity.CENTER; maxLines = 2
            typeface = resources.getFont(R.font.vazirmatn_bold)
            textDirection = View.TEXT_DIRECTION_FIRST_STRONG_LTR; ellipsize = android.text.TextUtils.TruncateAt.END
        }
        state = TextView(this).apply { textSize = 16f; setTextColor(getColor(R.color.hero_muted)); gravity = Gravity.CENTER; setPadding(0, dp(8), 0, dp(8)) }
        second = TextView(this).apply { textSize = 14f; setTextColor(getColor(R.color.hero_muted)); gravity = Gravity.CENTER; setPadding(0, 0, 0, dp(8)) }
        digits = TextView(this).apply {
            textSize = 22f; setTextColor(getColor(R.color.hero_text)); gravity = Gravity.CENTER; textDirection = View.TEXT_DIRECTION_LTR
        }
        buttons = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            setPadding(dp(14), dp(16), dp(14), dp(14)); background = Look.shape(this@CallActivity, R.color.call_panel, 38) }
        root.addView(title); root.addView(state); root.addView(second); root.addView(digits)
        root.addView(View(this), LinearLayout.LayoutParams(1, 0, 1f))
        root.addView(buttons, LinearLayout.LayoutParams(-1, -2))
        setContentView(root)
        handle(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    private fun handle(i: Intent) {
        val cid = i.getStringExtra("cid")
        when (i.getStringExtra("action")) {
            "answer" -> cid?.let(CallRegistry::answer)
            "decline" -> cid?.let(CallRegistry::reject)
            "end" -> cid?.let(CallRegistry::end)
        }
        if (i.getBooleanExtra("keypad", false)) { keypad = true; shape = "" }
    }

    // The screen keeps itself current from start to stop, not resume to pause: the proximity sensor's dark screen must
    // not end what turns it dark (Android's own in-call screen releases it in onStop too).
    override fun onStart() { super.onStart(); started = true; refresh() }
    override fun onStop() {
        started = false
        main.removeCallbacks(tick)
        proximity(false)
        super.onStop()
    }

    private fun hub() = runCatching { (application as TetherApp).hub }.getOrNull()

    private fun refresh() {
        main.removeCallbacks(tick)
        if (!started) return
        val calls = CallRegistry.list()
        val call = CallScreen.main(calls)
        if (call == null) { proximity(false); finish(); return }
        // Opened by the call pop-up and the call is now with a client: the owner chose not to see the phone's screen.
        if (intent?.getBooleanExtra("auto", false) == true && hub()?.showsCallScreen() == false) { finish(); return }
        val other = CallScreen.other(calls, call)
        val onPhone = hub()?.callOnPhone() ?: true
        val audio = CallRegistry.audioNow()
        if (call.cid != shownCid) { shownCid = call.cid; digits.text = ""; if (call.state == "ringing") keypad = false }
        if (call.name == null && call.num.isNotEmpty() && lookedUp != call.num) {
            lookedUp = call.num; lookedUpName = null
            Thread { val n = (application as TetherApp).contacts.nameFor(call.num); main.post { lookedUpName = n } }.start()
        }
        title.text = nameOf(call, if (lookedUp == call.num) lookedUpName else null)
        state.text = stateLine(call, onPhone)
        second.text = other?.let { getString(R.string.call_second, nameOf(it, null), getString(stateText(it.state))) } ?: ""
        second.visibility = if (other == null) View.GONE else View.VISIBLE
        digits.visibility = if (keypad && digits.text.isNotEmpty()) View.VISIBLE else View.GONE
        val needsSim = CallRegistry.needsAccount(call.cid)
        val now = listOf(call.cid, call.state, call.hold, other?.cid, other?.state, other?.hold, onPhone, keypad, needsSim,
            audio?.route, audio?.mask, audio?.muted).joinToString("|")
        if (now != shape) { shape = now; build(call, other, onPhone, needsSim, audio) }
        proximity(CallScreen.proximity(onPhone, call.state, audio?.route) && !keypad)
        main.postDelayed(tick, 500)
    }

    private fun nameOf(c: CallInfo, looked: String?) =
        c.name ?: looked ?: if (c.num.isEmpty()) getString(R.string.unknown_caller) else displayNumber(c.num)

    private fun stateText(s: String) = when (s) {
        "ringing" -> R.string.call_incoming
        "dialing", "connecting" -> R.string.call_outgoing
        "holding" -> R.string.call_holding
        "ended" -> R.string.call_ended
        else -> R.string.call_active
    }

    /** "On call · 1:23", and for a bridged call where its audio is ("on iPhone"). */
    private fun stateLine(c: CallInfo, onPhone: Boolean): String {
        var s = getString(stateText(c.state))
        val since = c.since
        if (c.state == "active" && since != null && since > 0)
            s += " · " + DateUtils.formatElapsedTime(((System.currentTimeMillis() - since) / 1000).coerceAtLeast(0))
        if (!onPhone && c.state != "ringing") hub()?.callClientName()?.let { s += " · " + getString(R.string.call_on_client, it) }
        return s
    }

    private fun build(call: CallInfo, other: CallInfo?, onPhone: Boolean, needsSim: Boolean, audio: CallRegistry.AudioNow?) {
        buttons.removeAllViews()
        val cid = call.cid
        when {
            needsSim -> {
                buttons.addView(label(getString(R.string.call_choose_sim)))
                val sims = runCatching { (application as TetherApp).sims.sims() }.getOrDefault(emptyList())
                buttons.addView(row(sims.map { s ->
                    round(s.optString("name"), R.color.ok, 84) { CallRegistry.selectAccount(cid, s.optInt("sub")) }
                }))
                buttons.addView(endButton(cid))
            }
            call.state == "ringing" -> {
                val answers = CallScreen.answers(call, other)
                val size = if (answers.size > 1) 84 else 96
                val row = mutableListOf(round(getString(R.string.decline), R.color.bad, size) { CallRegistry.reject(cid) })
                for (a in answers) row += when (a) {
                    CallScreen.Answer.ANSWER -> round(getString(R.string.answer), R.color.ok, size) { CallRegistry.answer(cid) }
                    CallScreen.Answer.HOLD_AND_ANSWER -> round(getString(R.string.call_hold_answer), R.color.ok, size) { CallRegistry.answer(cid) }
                    CallScreen.Answer.END_AND_ANSWER -> round(getString(R.string.call_end_answer), R.color.warn, size) { CallRegistry.endActiveAndAnswer(cid) }
                }
                buttons.addView(row(row))
            }
            !onPhone -> {
                // Bridged to a client: as before 1.3.1, Speaker and End only (the client has mute, keypad and hold).
                val speaker = audio?.route == CallAudioState.ROUTE_SPEAKER
                buttons.addView(row(listOf(
                    toggle(getString(R.string.speaker), speaker, icon = R.drawable.ic_speaker) { CallRegistry.speaker(!speaker) })))
                buttons.addView(endButton(cid))
            }
            keypad -> {
                for (line in listOf("123", "456", "789", "*0#")) buttons.addView(row(line.map { d ->
                    key(d.toString()) {
                        if (CallRegistry.dtmf(cid, d)) { digits.append(d.toString()); digits.visibility = View.VISIBLE }
                    }
                }, gap = 10))
                buttons.addView(row(listOf(
                    wide(getString(R.string.call_keypad_hide), R.color.call_key, null) { keypad = false; digits.text = "" })))
                buttons.addView(endButton(cid))
            }
            else -> {
                val muted = audio?.muted == true
                val mask = audio?.mask ?: 0
                val route = audio?.route ?: CallScreen.PHONE
                val routeButton = if (CallScreen.cycles(mask)) {
                    toggle(getString(when (route) {
                        CallAudioState.ROUTE_SPEAKER -> R.string.speaker
                        CallAudioState.ROUTE_BLUETOOTH -> R.string.call_route_bluetooth
                        CallAudioState.ROUTE_WIRED_HEADSET -> R.string.call_route_headset
                        else -> R.string.call_route_phone
                    }), route != CallAudioState.ROUTE_EARPIECE, icon = R.drawable.ic_speaker) { CallRegistry.route(CallScreen.nextRoute(route, mask)) }
                } else {
                    val speaker = route == CallAudioState.ROUTE_SPEAKER
                    toggle(getString(R.string.speaker), speaker, icon = R.drawable.ic_speaker) { CallRegistry.speaker(!speaker) }
                }
                buttons.addView(row(listOf(
                    toggle(getString(R.string.call_mute), muted, icon = R.drawable.ic_mic_off) { CallRegistry.mute(!muted) },
                    toggle(getString(R.string.call_keypad), false, enabled = call.state == "active", icon = R.drawable.ic_ui_dialpad) { keypad = true },
                    routeButton)))
                val more = mutableListOf<View>()
                if (CallScreen.canHold(call, other)) {
                    val held = call.state == "holding"
                    more += toggle(getString(if (held) R.string.call_resume else R.string.call_hold), held) { CallRegistry.hold(cid, !held) }
                }
                if (CallScreen.canSwap(call, other)) more += toggle(getString(R.string.call_swap), false) { CallRegistry.hold(other!!.cid, false) }
                if (more.isNotEmpty()) buttons.addView(row(more))
                buttons.addView(endButton(cid))
            }
        }
    }

    /** The screen goes dark at the ear ([CallScreen.proximity]); it comes back once the phone leaves the ear. */
    private fun proximity(on: Boolean) {
        val pm = getSystemService(PowerManager::class.java) ?: return
        if (on) {
            if (proximity == null && pm.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK))
                proximity = pm.newWakeLock(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "Tether:call-proximity").apply { setReferenceCounted(false) }
            // A long call renews it (refresh runs every 500 ms); the timeout only bounds a lock nothing released.
            proximity?.takeIf { !it.isHeld }?.acquire(3 * 60 * 60 * 1000L)
        } else proximity?.takeIf { it.isHeld }?.release(PowerManager.RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY)
    }

    /** Right after a tap: Telecom's answer takes a moment. */
    private fun soon() { main.removeCallbacks(tick); main.postDelayed(tick, 200) }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun label(t: String) = TextView(this).apply {
        text = t; textSize = 15f; setTextColor(getColor(R.color.hero_text)); gravity = Gravity.CENTER; setPadding(0, 0, 0, dp(12))
    }

    private fun row(views: List<View>, gap: Int = 12) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER
        setPadding(0, dp(gap / 2), 0, dp(gap / 2))
        for (v in views) addView(v)
    }

    /** The red button at the bottom, as wide as the panel. */
    private fun endButton(cid: String) = row(listOf(wide(getString(R.string.end_call), R.color.call_red, R.drawable.ic_call_end) { CallRegistry.end(cid) }))

    /** A wide button with an icon before its text (centred together). */
    private fun wide(t: String, colorId: Int, icon: Int?, onClick: () -> Unit) = Button(this).apply {
        text = t
        if (icon != null) {
            val i = getDrawable(icon)!!.mutate().apply { setTint(getColor(R.color.hero_text)); setBounds(0, 0, dp(26), dp(26)) }
            setCompoundDrawablesRelative(i, null, null, null); compoundDrawablePadding = dp(10)
            // The icon sits at the button's start edge: this much room on both sides brings the pair to the middle.
            addOnLayoutChangeListener { v, l, _, r, _, _, _, _, _ ->
                val pad = ((r - l) - (paint.measureText(t) + dp(36)).toInt()) / 2
                if (pad > 0 && v.paddingStart != pad) v.post { v.setPaddingRelative(pad, 0, 0, 0) }
            }
            gravity = Gravity.CENTER_VERTICAL or Gravity.START
        }
        isAllCaps = false; textSize = 17f; setTextColor(getColor(R.color.hero_text)); typeface = resources.getFont(R.font.vazirmatn_bold)
        background = Look.shape(this@CallActivity, colorId, 26); stateListAnimator = null
        layoutParams = LinearLayout.LayoutParams(0, dp(66), 1f).apply { marginStart = dp(4); marginEnd = dp(4) }
        setOnClickListener { onClick(); shape = ""; soon() }
    }

    /** A main action (Answer, Decline, a SIM): a large rounded square, its text inside. */
    private fun round(t: String, colorId: Int, size: Int = 96, onClick: () -> Unit) = Button(this).apply {
        text = t; isAllCaps = false; textSize = if (size < 90) 13f else 15f; setTextColor(getColor(R.color.hero_text))
        typeface = resources.getFont(R.font.vazirmatn_bold); stateListAnimator = null
        val fill = when (colorId) { R.color.ok -> R.color.call_answer; R.color.bad -> R.color.call_red; R.color.warn -> R.color.call_key; else -> colorId }
        background = Look.shape(this@CallActivity, fill, 28)
        layoutParams = LinearLayout.LayoutParams(0, dp(size), 1f).apply { marginStart = dp(5); marginEnd = dp(5) }
        setPadding(dp(6), 0, dp(6), 0)
        setOnClickListener { onClick(); shape = ""; soon() }
    }

    /** A call control: a rounded square with its icon above its name, mint while it is on (Mute, Speaker, Hold). */
    private fun toggle(t: String, on: Boolean, enabled: Boolean = true, icon: Int? = null, onClick: () -> Unit) = Button(this).apply {
        text = t; isAllCaps = false; textSize = 13f; isEnabled = enabled; isSingleLine = true
        val ink = getColor(if (on) R.color.on_mint else if (enabled) R.color.hero_text else R.color.hero_muted)
        setTextColor(ink); typeface = resources.getFont(R.font.vazirmatn_bold)
        background = Look.shape(this@CallActivity, if (on) R.color.mint else R.color.call_key, 26); stateListAnimator = null
        layoutParams = LinearLayout.LayoutParams(0, dp(82), 1f).apply { marginStart = dp(5); marginEnd = dp(5) }
        gravity = Gravity.CENTER; setPadding(dp(4), if (icon != null) dp(12) else 0, dp(4), if (icon != null) dp(8) else 0)
        if (icon != null) {
            val i = getDrawable(icon)!!.mutate().apply { setTint(ink); setBounds(0, 0, dp(26), dp(26)) }
            setCompoundDrawables(null, i, null, null); compoundDrawablePadding = dp(2)
        }
        setOnClickListener { onClick(); shape = ""; soon() }
    }

    /** A keypad key: plays the tone; the buttons stay as they are. The digit is drawn exactly in the middle. */
    private fun key(t: String, onClick: () -> Unit) = GlyphView(this, UiPrefs.isFa(this)).apply {
        text = t; textSize = 28f; setTextColor(getColor(R.color.hero_text)); typeface = resources.getFont(R.font.vazirmatn_bold)
        background = Look.shape(this@CallActivity, R.color.call_key, 24); isClickable = true; isFocusable = true
        layoutParams = LinearLayout.LayoutParams(0, dp(60), 1f).apply { marginStart = dp(4); marginEnd = dp(4) }
        setOnClickListener { onClick() }
    }
}

/** The number grouped for display by the SIM / network country ("+98 912 345 6789"); unchanged when Android cannot. */
internal fun Activity.displayNumber(n: String): String {
    val tm = getSystemService(android.telephony.TelephonyManager::class.java)
    val iso = (tm?.simCountryIso?.takeIf { it.isNotBlank() } ?: tm?.networkCountryIso?.takeIf { it.isNotBlank() }
        ?: java.util.Locale.getDefault().country).uppercase()
    return android.telephony.PhoneNumberUtils.formatNumber(n, iso) ?: n
}
