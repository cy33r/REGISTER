package app.tether.ui

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.CallLog
import android.telecom.TelecomManager
import android.telephony.TelephonyManager
import android.text.format.DateUtils
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import app.tether.R
import app.tether.TetherApp
import app.tether.core.CallEntry
import app.tether.data.PastedNumber
import app.tether.data.Ussd
import app.tether.data.UssdCode
import app.tether.telecom.CallRegistry
import app.tether.telecom.CallScreen
import org.json.JSONObject

/**
 * The Android phone's own dial pad and recent calls (ACTION_DIAL, tel: links, the call log view, the missed-call
 * notification), for when no client is near: a key pad, one Call button per SIM, carrier codes with their answer shown
 * here, dialer secret codes, voicemail on a long press of 1. Until 1.3.0 it was a bare number field.
 */
class DialerActivity : Activity() {
    private lateinit var app: TetherApp
    private lateinit var number: EditText
    private lateinit var recents: LinearLayout
    private var calls: List<Pair<CallEntry, String?>> = emptyList()
    private var search = ""
    private var missedOnly = false
    private val main = Handler(Looper.getMainLooper())

    // REGISTER: the app's own language and look (UiPrefs), right to left in Persian.
    override fun attachBaseContext(base: android.content.Context) { super.attachBaseContext(UiPrefs.wrap(base)) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val rtl = UiPrefs.isFa(this)
        window.decorView.layoutDirection = if (rtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
        app = application as TetherApp
        // REGISTER: laid out like the iPhone's keypad: a top bar, the number large in the middle, round keys with
        // their letters, a round green Call, and the recent calls below in a card.
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(dp(20), dp(4), dp(20), dp(24)); gravity = Gravity.CENTER_HORIZONTAL
        }

        // Top bar: back, title.
        val bar = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; minimumHeight = dp(52) }
        bar.addView(android.widget.ImageButton(this).apply {
            setImageResource(R.drawable.ic_ui_arrow_back); setColorFilter(getColor(R.color.accent))
            background = null; contentDescription = getString(R.string.dialer_back)
            if (rtl) scaleX = -1f
            setOnClickListener { finish() }
        }, LinearLayout.LayoutParams(dp(44), dp(44)))
        bar.addView(TextView(this).apply {
            text = getString(R.string.dialer_title); textSize = 20f; setTextColor(getColor(R.color.text))
            typeface = resources.getFont(R.font.vazirmatn_bold); setPadding(dp(4), 0, dp(4), 0)
        })
        root.addView(bar, LinearLayout.LayoutParams(-1, -2))

        // The number, large and centered, with delete beside it (never over the keys).
        // REGISTER: the long-press menu's Paste takes only the number of the copied text too, at the cursor.
        number = object : EditText(this) {
            override fun onTextContextMenuItem(id: Int): Boolean {
                if (id != android.R.id.paste && id != android.R.id.pasteAsPlainText) return super.onTextContextMenuItem(id)
                paste(replace = false); return true
            }
        }.apply {
            hint = getString(R.string.dialer_hint); textSize = 32f; gravity = Gravity.CENTER; setTextColor(getColor(R.color.text))
            setHintTextColor(getColor(R.color.muted)); inputType = android.text.InputType.TYPE_CLASS_PHONE
            textDirection = View.TEXT_DIRECTION_LTR; showSoftInputOnFocus = false; background = null; isSingleLine = true
            layoutParams = LinearLayout.LayoutParams(0, dp(72), 1f)
        }
        val field = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            layoutDirection = View.LAYOUT_DIRECTION_LTR; setPadding(0, dp(8), 0, dp(12))
        }
        field.addView(android.widget.ImageButton(this).apply {
            setImageResource(R.drawable.ic_ui_paste); setColorFilter(getColor(R.color.on_soft))
            background = Look.shape(this@DialerActivity, R.color.soft, 15)
            contentDescription = getString(R.string.dial_paste)
            setOnClickListener { paste(replace = true) }
        }, LinearLayout.LayoutParams(dp(44), dp(44)))
        field.addView(number)
        field.addView(TextView(this).apply {
            text = "⌫"; textSize = 24f; gravity = Gravity.CENTER; setTextColor(getColor(R.color.muted))
            contentDescription = getString(R.string.dial_delete); isClickable = true; isLongClickable = true
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(android.graphics.Color.TRANSPARENT) }
            setOnClickListener { erase() }
            setOnLongClickListener { number.setText(""); true }
        }, LinearLayout.LayoutParams(dp(48), dp(48)))
        root.addView(field, LinearLayout.LayoutParams(-1, -2))

        // The keys: always 1 2 3 from the left, as on every phone, whatever the language.
        val pad = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; layoutDirection = View.LAYOUT_DIRECTION_LTR; gravity = Gravity.CENTER }
        for (line in listOf("123", "456", "789", "*0#")) {
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER }
            for (d in line) row.addView(key(d.toString()) { type(d.toString()) }.apply {
                when (d) {
                    '0' -> setOnLongClickListener { type("+"); true }
                    '1' -> setOnLongClickListener { voicemail(); true }
                }
            })
            pad.addView(row, LinearLayout.LayoutParams(-1, -2))
        }
        root.addView(pad, LinearLayout.LayoutParams(-1, -2))

        val calls = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER; setPadding(0, 0, 0, dp(8)) }
        val sims = runCatching { app.sims.sims() }.getOrDefault(emptyList())
        // One Call button per SIM on a dual-SIM phone (never Android's "ask every time"), one plain button otherwise.
        if (sims.size > 1) for (s in sims) calls.addView(callButton(simTitle(s), getString(R.string.dial_on_sim, simTitle(s))) { place(s.optInt("sub")) })
        else calls.addView(callButton(getString(R.string.dial)) { place(sims.firstOrNull()?.optInt("sub")) })
        root.addView(calls, LinearLayout.LayoutParams(-1, -2))

        root.addView(TextView(this).apply {
            text = getString(R.string.dialer_recents); textSize = 15f; typeface = resources.getFont(R.font.vazirmatn_bold)
            setTextColor(getColor(R.color.text)); setPadding(dp(6), dp(22), dp(6), dp(8))
            layoutParams = LinearLayout.LayoutParams(-1, -2); textAlignment = View.TEXT_ALIGNMENT_VIEW_START
        })
        // REGISTER: find a call by name or number, or only the missed ones.
        val chips = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; setPadding(0, 0, 0, dp(10)) }
        fun chip(t: Int, missed: Boolean) = TextView(this).apply {
            text = getString(t); textSize = 14f; gravity = Gravity.CENTER; typeface = resources.getFont(R.font.vazirmatn_bold)
            isClickable = true; isFocusable = true; setPadding(dp(18), 0, dp(18), 0); tag = missed
            setOnClickListener { missedOnly = missed; paintChips(chips); filterRecents() }
        }
        chips.addView(chip(R.string.dialer_all, false), LinearLayout.LayoutParams(-2, dp(40)).apply { marginEnd = dp(8) })
        chips.addView(chip(R.string.dialer_missed, true), LinearLayout.LayoutParams(-2, dp(40)))
        paintChips(chips)
        root.addView(EditText(this).apply {
            hint = getString(R.string.dialer_search); textSize = 15f; isSingleLine = true; setPadding(dp(18), 0, dp(18), 0)
            setTextColor(getColor(R.color.text)); setHintTextColor(getColor(R.color.muted)); background = Look.shape(this@DialerActivity, R.color.surface, 20)
            inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            addTextChangedListener(object : android.text.TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
                override fun afterTextChanged(s: android.text.Editable?) { search = s?.toString().orEmpty(); filterRecents() }
            })
        }, LinearLayout.LayoutParams(-1, dp(48)).apply { bottomMargin = dp(10) })
        root.addView(chips, LinearLayout.LayoutParams(-1, -2))
        recents = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(dp(14), dp(4), dp(14), dp(4))
            background = GradientDrawable().apply { setColor(getColor(R.color.surface)); cornerRadius = dp(26).toFloat() }
            layoutParams = LinearLayout.LayoutParams(-1, -2)
        }
        root.addView(recents)
        val scroll = ScrollView(this).apply { addView(root); setBackgroundColor(getColor(R.color.background)); isFillViewport = true }
        // Clear of the status bar and the gesture bar (Android 15+ draws every app edge to edge).
        scroll.setOnApplyWindowInsetsListener { v, insets ->
            val b = insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.displayCutout())
            v.setPadding(b.left, b.top, b.right, b.bottom); insets
        }
        setContentView(scroll)
        fill(intent)
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        fill(intent)
    }

    private fun fill(i: android.content.Intent?) {
        val n = i?.data?.takeIf { it.scheme == "tel" }?.schemeSpecificPart ?: return
        number.setText(n); number.setSelection(number.text.length)
    }

    @SuppressLint("MissingPermission")   // MODIFY_PHONE_STATE or the default phone app: Tether is the latter
    override fun onResume() {
        super.onResume()
        loadRecents()
        // Seen here: Android marks the missed calls read and takes their notification back (MissedCalls).
        runCatching { getSystemService(TelecomManager::class.java).cancelMissedCallsNotification() }
    }

    private fun type(s: String) {
        val a = minOf(number.selectionStart, number.selectionEnd); val b = maxOf(number.selectionStart, number.selectionEnd)
        if (a < 0) number.text.append(s) else number.text.replace(a, b, s)
    }

    /** The number of the copied text: in place of what is there (the button), or at the cursor (the menu). */
    private fun paste(replace: Boolean) {
        val clip = getSystemService(android.content.ClipboardManager::class.java).primaryClip
        val text = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(this)?.toString().orEmpty()
        val found = PastedNumber.find(text)
        if (found == null) { Toast.makeText(this, R.string.dial_paste_none, Toast.LENGTH_SHORT).show(); return }
        if (replace) number.setText("")
        type(found)
        if (replace) number.setSelection(number.text.length)
    }

    private fun erase() {
        val a = minOf(number.selectionStart, number.selectionEnd); val b = maxOf(number.selectionStart, number.selectionEnd)
        if (a in 0 until b) { number.text.delete(a, b); return }
        val at = if (b < 0) number.text.length else b
        if (at > 0) number.text.delete(at - 1, at)
    }

    private fun place(sub: Int?) {
        val n = number.text.toString().trim()
        if (n.isEmpty()) return
        // *#*#…#*#*: the code goes to the app that registered it, as the phone's own dialer would send it.
        CallScreen.secretCode(n)?.let { code ->
            runCatching { getSystemService(TelephonyManager::class.java).sendDialerSpecialCode(code) }
                .onFailure { Toast.makeText(this, getString(R.string.dial_failed, it.javaClass.simpleName), Toast.LENGTH_LONG).show() }
            number.setText(""); return
        }
        // A carrier code (*123#): sent as a USSD request so its answer shows here, whatever this phone's telephony does
        // with codes dialed as calls.
        if (UssdCode.valid(n)) { ussd(n, sub); return }
        val err = CallRegistry.dial(this, n, sub)
        if (err != null) Toast.makeText(this, getString(R.string.dial_failed, err), Toast.LENGTH_LONG).show() else number.setText("")
    }

    private fun ussd(code: String, sub: Int?) {
        val dialog = AlertDialog.Builder(this).setTitle(code).setMessage(R.string.ussd_waiting)
            .setPositiveButton(android.R.string.ok, null).show()
        Thread {
            val r: JSONObject = Ussd(this).send(code, sub)
            main.post {
                if (isFinishing) return@post
                dialog.setMessage(if (r.optBoolean("ok")) r.optString("text") else getString(R.string.ussd_failed) + "\n" + r.optString("err"))
            }
        }.start()
        number.setText("")
    }

    @SuppressLint("MissingPermission")
    private fun voicemail() {
        val extras = Bundle()
        app.sims.accountFor(null)?.let { extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, it) }
        runCatching { getSystemService(TelecomManager::class.java).placeCall(Uri.fromParts("voicemail", "", null), extras) }
            .onFailure { Toast.makeText(this, getString(R.string.dial_failed, it.message ?: it.javaClass.simpleName), Toast.LENGTH_LONG).show() }
    }

    private fun loadRecents() {
        Thread {
            val list = runCatching { app.callLog.since(0, 300).reversed() }.getOrDefault(emptyList())
            val names = list.map { it.name ?: it.num.takeIf { n -> n.isNotEmpty() }?.let(app.contacts::nameFor) }
            main.post { if (!isFinishing) { calls = list.zip(names); filterRecents() } }
        }.start()
    }

    private fun paintChips(row: LinearLayout) {
        for (i in 0 until row.childCount) (row.getChildAt(i) as TextView).apply {
            val on = tag == missedOnly
            isSelected = on; setTextColor(getColor(if (on) android.R.color.white else R.color.text))
            background = Look.shape(this@DialerActivity, if (on) R.color.call_green else R.color.surface, 20)
        }
    }

    /** The newest 60 that fit: every row is a view of its own. */
    private fun filterRecents() {
        val q = search.trim(); val digits = q.filter { it.isDigit() }.map { Character.digit(it, 10) }.joinToString("").trimStart('0')
        val list = calls.filter { (e, name) ->
            (!missedOnly || e.type == CallLog.Calls.MISSED_TYPE || e.type == CallLog.Calls.REJECTED_TYPE) &&
                (q.isEmpty() || name?.contains(q, ignoreCase = true) == true || (digits.length >= 2 && e.num.filter { it.isDigit() }.contains(digits)))
        }.take(60)
        showRecents(list.map { it.first }, list.map { it.second })
    }

    private fun showRecents(list: List<CallEntry>, names: List<String?>) {
        recents.removeAllViews()
        if (list.isEmpty()) {
            recents.addView(text(getString(R.string.dialer_recents_empty), R.color.muted, 14f).apply { setPadding(0, dp(14), 0, dp(14)) })
            return
        }
        for ((i, e) in list.withIndex()) {
            val missed = e.type == CallLog.Calls.MISSED_TYPE || e.type == CallLog.Calls.REJECTED_TYPE
            val title = names[i] ?: e.num.ifEmpty { getString(R.string.unknown_caller) }
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(10), 0, dp(10))
                // A tap puts the number in the field; Call (on the SIM chosen) places it.
                isClickable = true; setOnClickListener { number.setText(e.num); number.setSelection(number.text.length) }
            }
            // Avatar: the first letter of the name, or a person.
            val initial = names[i]?.trim()?.firstOrNull { it.isLetter() }?.uppercase()
            row.addView(TextView(this).apply {
                text = initial ?: ""; textSize = 17f; gravity = Gravity.CENTER; setTextColor(getColor(if (missed) R.color.bad else R.color.on_soft))
                typeface = resources.getFont(R.font.vazirmatn_bold)
                background = Look.shape(this@DialerActivity, if (missed) R.color.bad else R.color.soft, 15).apply { if (missed) alpha = 40 }
                if (initial == null) {
                    foreground = getDrawable(R.drawable.ic_person)?.mutate()?.apply { setTint(getColor(if (missed) R.color.bad else R.color.on_soft)) }
                    foregroundGravity = Gravity.CENTER
                }
            }, LinearLayout.LayoutParams(dp(42), dp(42)).apply { marginEnd = dp(12) })
            val texts = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            texts.addView(text(title, if (missed) R.color.bad else R.color.text, 16f).apply { isSingleLine = true; ellipsize = android.text.TextUtils.TruncateAt.END })
            val kind = getString(when (e.type) {
                CallLog.Calls.MISSED_TYPE -> R.string.call_type_missed
                CallLog.Calls.OUTGOING_TYPE -> R.string.call_type_out
                CallLog.Calls.REJECTED_TYPE -> R.string.call_type_rejected
                CallLog.Calls.BLOCKED_TYPE -> R.string.call_type_blocked
                else -> R.string.call_type_in
            })
            val arrow = when (e.type) { CallLog.Calls.OUTGOING_TYPE -> "↗"; CallLog.Calls.INCOMING_TYPE -> "↙"; else -> "" }
            // An isolate: without it the hours after a Latin SIM name jumped in front of it ("۱ · IR-MCI ساعت پیش").
            val sim = simName(e.sub)?.let { "\u2068$it\u2069" }
            texts.addView(text(listOfNotNull(kind, sim, DateUtils.getRelativeTimeSpanString(e.date).toString()).joinToString(" · ") +
                (if (arrow.isEmpty()) "" else " $arrow"), R.color.muted, 13f))
            row.addView(texts, LinearLayout.LayoutParams(0, -2, 1f))
            // Call back at once (on its own SIM when known).
            if (e.num.isNotEmpty()) row.addView(android.widget.ImageButton(this).apply {
                setImageResource(R.drawable.ic_ui_call); setColorFilter(getColor(R.color.on_soft))
                background = Look.shape(this@DialerActivity, R.color.soft, 15)
                contentDescription = getString(R.string.dialer_call_row, title)
                setOnClickListener { number.setText(e.num); place(e.sub) }
            }, LinearLayout.LayoutParams(dp(44), dp(44)))
            recents.addView(row)
            if (i < list.size - 1) recents.addView(View(this).apply { setBackgroundColor(getColor(R.color.hairline)) },
                LinearLayout.LayoutParams(-1, maxOf(1, dp(1) / 2)).apply { marginStart = dp(54) })
        }
    }

    private val simNames by lazy {
        runCatching { app.sims.sims() }.getOrDefault(emptyList()).takeIf { it.size > 1 }
            ?.associate { it.optInt("sub") to simTitle(it) } ?: emptyMap()
    }
    private fun simName(sub: Int?): String? = sub?.let { simNames[it] }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun text(t: String, colorId: Int, size: Float) = TextView(this).apply {
        text = t; textSize = size; setTextColor(getColor(colorId)); textAlignment = View.TEXT_ALIGNMENT_VIEW_START
    }

    /** A wide key with its digit exactly in the middle (GlyphView). The digit is its own text for TalkBack. */
    private fun key(t: String, onClick: () -> Unit) = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER; isClickable = true; isLongClickable = true; isFocusable = true
        contentDescription = t
        val face = { Look.shape(this@DialerActivity, R.color.surface, 26) }
        background = android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(getColor(R.color.hairline)), face(), face())
        layoutParams = LinearLayout.LayoutParams(0, dp(70), 1f).apply { setMargins(dp(5), dp(5), dp(5), dp(5)) }
        addView(GlyphView(context, UiPrefs.isFa(this@DialerActivity)).apply {
            text = t; textSize = 32f; setTextColor(getColor(R.color.text)); typeface = resources.getFont(R.font.vazirmatn_bold)
        }, LinearLayout.LayoutParams(-1, -1))
        setOnClickListener { onClick() }
    }

    /** The SIM's name, else its carrier's, in capitals. */
    private fun simTitle(s: org.json.JSONObject): String {
        val name = s.optString("name").trim().uppercase(java.util.Locale.ROOT); val carrier = s.optString("carrier").trim().uppercase(java.util.Locale.ROOT)
        // "IR-MCI" of the carrier MCI is just MCI, as on the iPhone.
        if (carrier.isNotEmpty() && name.split(Regex("[^\\p{L}\\p{N}]+")).contains(carrier)) return carrier
        return name.ifEmpty { carrier }.ifEmpty { "SIM ${s.optInt("slot") + 1}" }
    }

    /** Wide and teal, with the phone icon and its label (one per SIM on a dual-SIM phone). */
    private fun callButton(t: String, spoken: String = t, onClick: () -> Unit) = Button(this).apply {
        text = t; contentDescription = spoken; isAllCaps = false; textSize = 15f; setTextColor(getColor(android.R.color.white)); typeface = resources.getFont(R.font.vazirmatn_bold)
        background = GradientDrawable().apply { cornerRadius = dp(26).toFloat(); setColor(getColor(R.color.call_green)) }
        layoutParams = LinearLayout.LayoutParams(0, dp(68), 1f).apply { setMargins(dp(5), dp(5), dp(5), dp(5)) }
        setPadding(dp(18), 0, dp(18), 0); gravity = Gravity.CENTER; isSingleLine = true; ellipsize = android.text.TextUtils.TruncateAt.END
        setCompoundDrawablesRelativeWithIntrinsicBounds(getDrawable(R.drawable.ic_ui_call)?.mutate()?.apply { setTint(getColor(android.R.color.white)) }, null, null, null)
        compoundDrawablePadding = dp(8); stateListAnimator = null
        setOnClickListener { onClick() }
    }
}
