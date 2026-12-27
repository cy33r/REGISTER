package app.tether.data

/** REGISTER: the phone number in a copied text, as on the iPhone (TetherCore's PastedNumber). */
object PastedNumber {
    private val WHOLE = Regex("""^[+\d\s().\-–/*#]+$""")
    private val INSIDE = Regex("""(?<!\d)(\+|00)?\d[\d \-().]{6,18}\d(?!\d)""")

    /** The whole text as a number ("0912 345 67 89", "۰۲۱-۱۲۳۴۵۶۷۸", "*140*1#"), else the first one in it. */
    fun find(text: String): String? {
        // Persian and Arabic digits as 0-9; direction marks come along when a number is copied from a Persian page.
        val t = text.filter { Character.getType(it) != Character.FORMAT.toInt() }
            .map { if (it.isDigit()) ('0' + Character.digit(it, 10)) else it }.joinToString("").trim()
        if (t.isEmpty() || t.length > 2000) return null
        if (t.length <= 40 && WHOLE.matches(t)) return dialable(t)
        return INSIDE.find(t)?.let { dialable(it.value) }
    }

    private fun dialable(s: String): String? {
        val out = StringBuilder()
        for (c in s) if (c in '0'..'9' || c == '*' || c == '#' || (c == '+' && out.isEmpty())) out.append(c)
        return out.toString().takeIf { r -> r.any { it in '0'..'9' } }
    }
}
