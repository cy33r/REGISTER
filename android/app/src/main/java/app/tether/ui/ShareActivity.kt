package app.tether.ui

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import app.tether.R
import app.tether.TetherApp

/** REGISTER: "Share › REGISTER" in any app: the file goes to the iPhone over the link. No screen of its own. */
class ShareActivity : Activity() {
    override fun attachBaseContext(base: android.content.Context) { super.attachBaseContext(UiPrefs.wrap(base)) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        @Suppress("DEPRECATION") val uris = when (intent?.action) {
            Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
            Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty().take(10)
            else -> emptyList()
        // Only what another app hands over (content:), never a path of this app's own files.
        }.filter { it.scheme == "content" && it.authority?.startsWith(packageName) != true }
        val app = application as TetherApp
        if (uris.isEmpty()) { Toast.makeText(this, R.string.share_unreadable, Toast.LENGTH_LONG).show(); finish(); return }
        // Read before the screen closes: the permission to read ends with it.
        Thread {
            val wrong = uris.firstNotNullOfOrNull { app.share.sendFile(it) }
            runOnUiThread { Toast.makeText(app, wrong ?: getString(R.string.share_started), Toast.LENGTH_LONG).show(); finish() }
        }.start()
    }
}
