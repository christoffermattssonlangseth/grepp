package app.getgrepp.core

import java.text.Normalizer

/**
 * The few places Swift's String behaves differently from Kotlin's, written
 * out so a line is split, trimmed and compared the same way on both phones.
 */
object SwiftText {

    /** Foundation's `CharacterSet.whitespaces`: Unicode Zs plus tab. */
    fun isWhitespace(c: Int): Boolean =
        c == 0x09 || c == 0x20 || c == 0xA0 || c == 0x1680 || c in 0x2000..0x200A ||
            c == 0x202F || c == 0x205F || c == 0x3000

    /** `CharacterSet.whitespacesAndNewlines`: the above, U+000A–U+000D, U+0085, U+2028, U+2029. */
    fun isWhitespaceOrNewline(c: Int): Boolean =
        isWhitespace(c) || c in 0x0A..0x0D || c == 0x85 || c == 0x2028 || c == 0x2029

    private fun trim(s: String, pred: (Int) -> Boolean): String {
        var start = 0
        var end = s.length
        while (start < end) {
            val cp = s.codePointAt(start)
            if (!pred(cp)) break
            start += Character.charCount(cp)
        }
        while (end > start) {
            val cp = s.codePointBefore(end)
            if (!pred(cp)) break
            end -= Character.charCount(cp)
        }
        return s.substring(start, end)
    }

    fun trimmingWhitespaceAndNewlines(s: String) = trim(s, ::isWhitespaceOrNewline)
    fun trimmingWhitespace(s: String) = trim(s, ::isWhitespace)

    /**
     * Code points that join the character before them into one Swift
     * `Character` (grapheme cluster): combining marks, ZWJ, variation
     * selectors. A space followed by one of these is not a space to Swift's
     * `split(separator: " ")`.
     */
    private fun extendsPrevious(cp: Int): Boolean {
        if (cp == 0x200D || cp == 0x200C) return true
        if (cp in 0xFE00..0xFE0F || cp in 0xE0100..0xE01EF) return true
        if (cp in 0x1F3FB..0x1F3FF) return true // skin-tone modifiers
        return when (Character.getType(cp).toByte()) {
            Character.NON_SPACING_MARK, Character.ENCLOSING_MARK, Character.COMBINING_SPACING_MARK -> true
            else -> false
        }
    }

    /**
     * `line.split(separator: " ", omittingEmptySubsequences: true)` as Swift
     * does it: on U+0020 only, and not on a space a combining mark clings to.
     */
    fun splitOnSpaces(line: String): List<String> = split(line, 0x20)

    /** `split(separator:)` on one ASCII character, Swift's way: empties omitted, graphemes kept whole. */
    fun split(line: String, sep: Int): List<String> {
        val out = mutableListOf<String>()
        val cur = StringBuilder()
        var i = 0
        while (i < line.length) {
            val cp = line.codePointAt(i)
            val n = Character.charCount(cp)
            if (cp == sep) {
                val next = if (i + n < line.length) line.codePointAt(i + n) else -1
                if (next != -1 && extendsPrevious(next)) {
                    cur.appendCodePoint(cp)
                } else {
                    if (cur.isNotEmpty()) out.add(cur.toString())
                    cur.setLength(0)
                }
            } else {
                cur.appendCodePoint(cp)
            }
            i += n
        }
        if (cur.isNotEmpty()) out.add(cur.toString())
        return out
    }

    /**
     * The form two strings are compared in: Swift's `==` and `Dictionary`
     * treat canonically equivalent strings (é and e + ◌́) as equal.
     */
    fun canon(s: String): String =
        if (Normalizer.isNormalized(s, Normalizer.Form.NFC)) s else Normalizer.normalize(s, Normalizer.Form.NFC)

    fun same(a: String, b: String): Boolean = a == b || canon(a) == canon(b)
}
