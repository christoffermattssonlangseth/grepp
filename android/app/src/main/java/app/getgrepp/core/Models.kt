package app.getgrepp.core

import java.math.BigDecimal
import java.math.RoundingMode
import java.time.LocalDate
import java.util.UUID

/**
 * One set within an exercise. Port of `WorkSet` in LiftLog/Core/Models.swift.
 *
 * Three shapes of load, matching the training.md tokens:
 * - absolute barbell load — `weight` set, `added` null       → "82.5x8"
 * - pure bodyweight        — `weight` null, `added` null/0   → "bwx8"
 * - bodyweight + extra     — `weight` null, `added` > 0      → "bw+5x8"
 *
 * Reps are a Long because Swift's `Int` is 64-bit: a line iOS reads must
 * read here too.
 */
class WorkSet(
    val weight: Double?,
    val added: Double?,
    val reps: Long,
    val id: String = UUID.randomUUID().toString(),
) {
    /** Two sets are the same set when they read the same; the id is for lists. */
    override fun equals(other: Any?): Boolean =
        other is WorkSet && weight == other.weight && added == other.added && reps == other.reps

    override fun hashCode(): Int = (weight?.hashCode() ?: 0) * 31 * 31 + (added?.hashCode() ?: 0) * 31 + reps.hashCode()

    override fun toString(): String = "WorkSet($token)"

    val isBodyweight: Boolean get() = weight == null

    /** "46.5x8", "bwx3" or "bw+5x8". */
    val token: String
        get() {
            val load = when {
                weight != null -> formatWeight(weight)
                added != null && added > 0 -> "bw+" + formatWeight(added)
                else -> "bw"
            }
            return "${load}x$reps"
        }

    val loadLabel: String
        get() = when {
            weight != null -> "${formatWeight(weight)} kg"
            added != null && added > 0 -> "BW +${formatWeight(added)} kg"
            else -> "Bodyweight"
        }

    fun copy(weight: Double? = this.weight, added: Double? = this.added, reps: Long = this.reps) =
        WorkSet(weight, added, reps, id)

    companion object {
        /**
         * Port of `WorkSet.formatWeight`. Whole numbers print bare; otherwise
         * two decimals with trailing zeros trimmed, always ".". Rounded the way
         * C's `%.2f` rounds (the exact binary value, ties to even), not the way
         * Java's `String.format` does (half-up on the shortest decimal), so
         * 1.005 is "1" on both phones.
         */
        fun formatWeight(w: Double): String {
            if (!w.isFinite() || Math.abs(w) >= 1e9) return SwiftDouble.describe(w)
            if (w == Math.rint(w)) return w.toLong().toString()
            var s = BigDecimal(w).setScale(2, RoundingMode.HALF_EVEN).toPlainString()
            while (s.endsWith("0")) s = s.dropLast(1)
            if (s.endsWith(".")) s = s.dropLast(1)
            if (s == "-0") s = "0"
            return s
        }
    }
}

/** One exercise line: a name plus its sets. Port of `ExerciseEntry`. */
class ExerciseEntry(
    val name: String,
    val sets: List<WorkSet>,
    /** The line exactly as the file had it; written back untouched. */
    val raw: String? = null,
    /** Words after the sets on the line, kept across an edit of the sets. */
    val note: String? = null,
    val id: String = UUID.randomUUID().toString(),
) {
    fun line(date: String): String {
        if (raw != null) return raw
        val setStr = sets.joinToString(" ") { it.token }
        return if (!note.isNullOrEmpty()) "$date $name $setStr $note" else "$date $name $setStr"
    }

    /** The same entry as something the app is writing: no line to keep. */
    val rewritten: ExerciseEntry get() = copy(raw = null)

    fun copy(
        name: String = this.name,
        sets: List<WorkSet> = this.sets,
        raw: String? = this.raw,
        note: String? = this.note,
    ) = ExerciseEntry(name, sets, raw, note, id)

    override fun equals(other: Any?): Boolean =
        other is ExerciseEntry && name == other.name && sets == other.sets && raw == other.raw && note == other.note

    override fun hashCode(): Int = listOf(name, sets, raw, note).hashCode()
    override fun toString(): String = "ExerciseEntry(${line("…")})"
}

/** All the exercises logged on one calendar date. */
class Session(
    val date: LocalDate,
    val exercises: List<ExerciseEntry>,
    val id: String = UUID.randomUUID().toString(),
) {
    val dateString: String get() = Day.key(date)

    fun copy(date: LocalDate = this.date, exercises: List<ExerciseEntry> = this.exercises) =
        Session(date, exercises, id)

    override fun equals(other: Any?): Boolean =
        other is Session && date == other.date && exercises == other.exercises

    override fun hashCode(): Int = date.hashCode() * 31 + exercises.hashCode()
    override fun toString(): String = "Session($dateString, $exercises)"
}

/**
 * The log's day keys, `yyyy-MM-dd`.
 *
 * iOS reads them with ICU's `DateFormatter` (`en_US_POSIX`, `yyyy-MM-dd`),
 * which is far more lenient than the format suggests: it also takes
 * "2026/08/03", "2026.08.03", "2026-Aug-03", "02026-08-03", full-width or
 * Arabic-Indic digits, and more. Mirroring ICU is not attempted. Android
 * takes a strict subset — four ASCII digits of year (1583 on, where ICU's
 * Julian/Gregorian switch is behind us), a dash, a month of 1–2 digits, a
 * dash, a day of 1–2 digits, a real calendar day — and every such text names
 * the same day on iOS (checked against Swift in SwiftGoldenTest).
 *
 * A line iOS reads but Android doesn't is reported as unreadable here, which
 * holds Android's writes until it's fixed: a disagreement can only stop a
 * save, never drop or move a line.
 */
object Day {
    private val pattern = Regex("^([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})$")

    fun parse(text: String): LocalDate? {
        val m = pattern.matchEntire(text) ?: return null
        val (y, mo, d) = m.destructured
        if (y.toInt() < 1583) return null
        return try {
            LocalDate.of(y.toInt(), mo.toInt(), d.toInt())
        } catch (_: Exception) {
            null
        }
    }

    fun key(date: LocalDate): String =
        "%04d-%02d-%02d".format(java.util.Locale.ROOT, date.year, date.monthValue, date.dayOfMonth)
}

/**
 * Swift's number parsing and printing, where Kotlin's differs: the file is
 * read the same on both phones.
 */
object SwiftDouble {
    // Swift's `Double(String)`: the whole string, decimal (hex can't occur in
    // a token split on "x"), or inf/infinity/nan. No whitespace, no "d"/"f"
    // suffix — which Java's parser would take.
    private val decimal = Regex("^[+-]?(([0-9]+\\.?[0-9]*)|(\\.[0-9]+))([eE][+-]?[0-9]+)?$")
    private val special = Regex("^[+-]?(inf|infinity|nan)$", RegexOption.IGNORE_CASE)

    fun parse(s: String): Double? {
        if (decimal.matches(s)) return s.toDoubleOrNull()
        val m = special.matchEntire(s) ?: return null
        val neg = s.startsWith("-")
        return when (m.groupValues[1].lowercase()) {
            "nan" -> Double.NaN
            else -> if (neg) Double.NEGATIVE_INFINITY else Double.POSITIVE_INFINITY
        }
    }

    /** Swift's `Int(String)` on a 64-bit phone: ASCII digits, optional sign. */
    private val integer = Regex("^[+-]?[0-9]+$")
    fun parseInt(s: String): Long? = if (integer.matches(s)) s.toLongOrNull() else null

    /**
     * `String(describing:)` of a Double, for the numbers `formatWeight` won't
     * round: "inf", "nan", "1e+30", "1000000000.0".
     */
    fun describe(w: Double): String {
        if (w.isNaN()) return "nan"
        if (w == Double.POSITIVE_INFINITY) return "inf"
        if (w == Double.NEGATIVE_INFINITY) return "-inf"
        val bd = BigDecimal(w.toString()).stripTrailingZeros()
        val abs = Math.abs(w)
        if (abs != 0.0 && (abs > 9007199254740992.0 || abs < 1e-4)) {
            // Shortest digits, exponent form: 1e+30, 1.5e-05.
            val unscaled = bd.unscaledValue().abs().toString()
            val exp = unscaled.length - 1 - bd.scale()
            val mantissa = if (unscaled.length == 1) unscaled else unscaled[0] + "." + unscaled.substring(1)
            val sign = if (w < 0) "-" else ""
            val e = if (exp < 0) "-" + "%02d".format(-exp) else "+" + "%02d".format(exp)
            return "$sign${mantissa}e$e"
        }
        val plain = bd.toPlainString()
        return if (plain.contains('.')) plain else "$plain.0"
    }
}
