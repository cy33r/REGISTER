package app.tether.helper

import android.accessibilityservice.AccessibilityServiceInfo
import android.annotation.SuppressLint
import android.app.UiAutomation
import android.graphics.Rect
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PowerManager
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONObject

/**
 * REGISTER: reads and answers the phone's own carrier-code dialog. `uiautomator dump` first waits until nothing on the
 * screen moves and gives up when something always does (an app with an animation behind the dialog), so the carrier's
 * menu stood on the Android phone and the iPhone heard "no answer" (2026-12-29). This looks at once, at the phone
 * service's windows only, and presses their buttons themselves instead of a place on the screen.
 *
 * `{do: "read"}` → `{ok, xml}`: the topmost dialog of the phone service as uiautomator writes it, "" without one;
 * `{do: "press", id}`, `{do: "type", text}` → `{ok}`; `{do: "end"}` lets go of the screen.
 */
@SuppressLint("PrivateApi", "DiscouragedPrivateApi")
object UiReader {
    /** The packages that draw carrier-code dialogs (the same as the app's UssdScreen). */
    private val PHONE = Regex("com\\.android\\.phone|com\\.samsung.*tele.*|com\\.android\\.mms.*")
    private const val IDLE_MS = 180_000L

    private val handler by lazy { Handler(HandlerThread("ui-reader").apply { start() }.looper) }
    private var ui: UiAutomation? = null
    private val letGo = Runnable { end() }

    @Synchronized fun handle(req: JSONObject): JSONObject = try {
        handler.removeCallbacks(letGo)
        handler.postDelayed(letGo, IDLE_MS)
        when (req.optString("do")) {
            "end" -> { end(); JSONObject().put("ok", true) }
            "press" -> JSONObject().put("ok", find { it.viewIdResourceName?.endsWith("id/${req.optString("id")}") == true }
                ?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true)
            "type" -> JSONObject().put("ok", find { it.className == "android.widget.EditText" }?.performAction(
                AccessibilityNodeInfo.ACTION_SET_TEXT,
                Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, req.optString("text")) }) == true)
            else -> { wake(); JSONObject().put("ok", true).put("xml", dialog()?.let(::xml).orEmpty()) }
        }
    } catch (t: Throwable) {
        ShellEnv.log("ui: $t")
        end()
        JSONObject().put("ok", false).put("err", (t.cause ?: t).toString())
    }

    @Synchronized private fun end() {
        handler.removeCallbacks(letGo)
        val u = ui ?: return
        ui = null
        runCatching { UiAutomation::class.java.getDeclaredMethod("disconnect").apply { isAccessible = true }.invoke(u) }
    }

    /** An off screen shows no dialog; a screen that is on is left alone. */
    private fun wake() {
        val on = runCatching { (ShellEnv.context.getSystemService(android.content.Context.POWER_SERVICE) as PowerManager).isInteractive }.getOrDefault(true)
        if (!on) { runCatching { ProcessBuilder("input", "keyevent", "KEYCODE_WAKEUP").start().waitFor() }; Thread.sleep(400) }
    }

    /** What `uiautomator` itself connects with; other accessibility services stay on. */
    private fun connected(): UiAutomation {
        ui?.let { return it }
        val link = Class.forName("android.app.UiAutomationConnection").getDeclaredConstructor().apply { isAccessible = true }.newInstance()
        val ctors = UiAutomation::class.java.declaredConstructors.onEach { it.isAccessible = true }
        fun ctor(vararg first: Class<*>) = ctors.firstOrNull { c ->
            c.parameterTypes.size == first.size + 1 && first.indices.all { c.parameterTypes[it] == first[it] }
        }
        val looper = handler.looper
        val u = (ctor(Looper::class.java)?.newInstance(looper, link)
            ?: ctor(Int::class.javaPrimitiveType!!, Looper::class.java)?.newInstance(0, looper, link)
            ?: error("no way to connect on this Android")) as UiAutomation
        val withFlags = runCatching { UiAutomation::class.java.getDeclaredMethod("connect", Int::class.javaPrimitiveType).apply { isAccessible = true } }.getOrNull()
        if (withFlags != null) withFlags.invoke(u, UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        else UiAutomation::class.java.getDeclaredMethod("connect").apply { isAccessible = true }.invoke(u)
        ui = u
        u.serviceInfo = u.serviceInfo.apply {
            flags = flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or
                AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS or AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS
        }
        Thread.sleep(300)   // the window list comes a moment after it is asked for
        return u
    }

    /** The phone service's topmost window: an error can stand over the menu it belongs to. */
    private fun dialog(): AccessibilityNodeInfo? {
        val u = connected()
        if (android.os.Build.VERSION.SDK_INT >= 34) runCatching { u.clearCache() }
        val roots = u.windows.sortedByDescending { it.layer }.mapNotNull { it.root }
        return (roots.ifEmpty { listOfNotNull(u.rootInActiveWindow) }).firstOrNull { PHONE.matches(it.packageName ?: "") }
    }

    private fun walk(n: AccessibilityNodeInfo, depth: Int = 0, f: (AccessibilityNodeInfo) -> Unit) {
        f(n)
        if (depth < 40) for (i in 0 until n.childCount) n.getChild(i)?.let { walk(it, depth + 1, f) }
    }

    private fun find(ok: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        var hit: AccessibilityNodeInfo? = null
        dialog()?.let { walk(it) { n -> if (hit == null && ok(n)) hit = n } }
        return hit
    }

    private fun xml(root: AccessibilityNodeInfo): String {
        val s = StringBuilder("<hierarchy>")
        val r = Rect()
        walk(root) { n ->
            n.getBoundsInScreen(r)
            s.append(line(n.text, n.viewIdResourceName, n.className, n.packageName, "[${r.left},${r.top}][${r.right},${r.bottom}]"))
        }
        return s.append("</hierarchy>").toString()
    }

    internal fun line(text: CharSequence?, id: CharSequence?, cls: CharSequence?, pkg: CharSequence?, bounds: String): String =
        "<node text=\"${esc(text)}\" resource-id=\"${esc(id)}\" class=\"${esc(cls)}\" package=\"${esc(pkg)}\" bounds=\"$bounds\" />"

    private fun esc(c: CharSequence?): String = c?.toString().orEmpty().replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        .replace("\"", "&quot;").replace("\r", "").replace("\n", "&#10;")
}
