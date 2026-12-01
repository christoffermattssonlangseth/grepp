package app.getgrepp.core

import java.time.LocalDate

/** A point on a progression chart: one session of one lift. */
data class TrendPoint(
    val date: LocalDate,
    val value: Double,
    /** The day's sets as the log has them: "100x5 102.5x5 102.5x3". */
    val tokens: String = "",
    val name: String = "",
    /** The day this metric first went past everything before it. */
    val isRecord: Boolean = false,
)

/** Progression metrics. A port of the parts of LiftLog/Core/Analytics.swift the Trends tab uses. */
object Analytics {

    enum class Metric(val label: String, val unit: String) {
        TOP_SET("Top set", "kg"), ONE_REP_MAX("Est. 1RM", "kg"), ADDED_LOAD("Added load", "kg"),
        MAX_REPS("Max reps", "reps"), BEST_THREE("Best 3 sets", "reps"),
    }

    /**
     * Epley estimated one-rep max. A single is its own max, and the formula is
     * only trusted to a dozen reps: past that the reps are capped.
     */
    fun epley(weight: Double, reps: Long): Double {
        if (reps <= 1) return weight
        return weight * (1 + minOf(reps, 12L).toDouble() / 30)
    }

    fun entries(name: String, session: Session): List<ExerciseEntry> =
        session.exercises.filter { LiftNames.matches(it.name, name) }

    fun allSets(name: String, sessions: List<Session>): List<WorkSet> =
        sessions.flatMap { s -> entries(name, s).flatMap { it.sets } }

    /** Most of its sets are bodyweight: pull-ups, dips. */
    fun isBodyweight(name: String, sessions: List<Session>): Boolean {
        val sets = allSets(name, sessions)
        return sets.isNotEmpty() && sets.count { it.isBodyweight } * 2 > sets.size
    }

    fun hasAddedLoad(name: String, sessions: List<Session>): Boolean =
        allSets(name, sessions).any { (it.added ?: 0.0) > 0 || it.weight != null }

    fun availableMetrics(name: String, sessions: List<Session>): List<Metric> {
        if (!isBodyweight(name, sessions)) return listOf(Metric.ONE_REP_MAX, Metric.TOP_SET)
        return if (hasAddedLoad(name, sessions)) listOf(Metric.ADDED_LOAD, Metric.MAX_REPS)
        else listOf(Metric.BEST_THREE, Metric.MAX_REPS)
    }

    /**
     * One value per session for the metric, every line of the lift that day
     * counted. A line dated after `today` is a typo, not a forecast; a set
     * with no reps is not a set.
     */
    fun series(name: String, metric: Metric, sessions: List<Session>, today: LocalDate = LocalDate.now()): List<TrendPoint> =
        sessions.mapNotNull { session ->
            if (session.date > today) return@mapNotNull null
            val day = entries(name, session)
            val sets = day.flatMap { it.sets }.filter { it.reps > 0 }
            if (sets.isEmpty()) return@mapNotNull null
            val value: Double? = when (metric) {
                Metric.TOP_SET -> sets.mapNotNull { it.weight }.maxOrNull()
                Metric.ONE_REP_MAX -> sets.mapNotNull { s -> s.weight?.let { epley(it, s.reps) } }.maxOrNull()
                Metric.ADDED_LOAD -> sets.maxOf { it.added ?: (it.weight ?: 0.0) }
                Metric.MAX_REPS -> sets.maxOf { it.reps.toDouble() }
                Metric.BEST_THREE -> sets.map { it.reps }.sortedDescending().take(3).sum().toDouble()
            }
            value?.let {
                TrendPoint(session.date, it, sets.joinToString(" ") { s -> s.token }, day.firstOrNull()?.name ?: name)
            }
        }.sortedBy { it.date }.flagged()

    private fun List<TrendPoint>.flagged(): List<TrendPoint> {
        var best = Double.NEGATIVE_INFINITY
        return mapIndexed { i, p ->
            val out = p.copy(isRecord = i > 0 && p.value > best)
            best = maxOf(best, p.value)
            out
        }
    }

    /** A lift on the Trends list: its name as last written, how often, when last. */
    data class Lift(val canonical: String, val name: String, val sessions: Int, val last: LocalDate)

    /** Every lift in the log, most recently trained first. */
    fun lifts(sessions: List<Session>): List<Lift> {
        val byCanon = LinkedHashMap<String, Lift>()
        for (s in sessions.sortedBy { it.date }) {
            val seen = HashSet<String>()
            for (e in s.exercises) {
                val c = LiftNames.canonical(e.name)
                val prev = byCanon[c]
                val count = (prev?.sessions ?: 0) + if (seen.add(c)) 1 else 0
                byCanon[c] = Lift(c, e.name, count, s.date)
            }
        }
        return byCanon.values.sortedWith(compareByDescending<Lift> { it.last }.thenByDescending { it.sessions })
    }

    /** The change from the first point to the last. */
    fun change(points: List<TrendPoint>): Double? =
        if (points.size < 2) null else points.last().value - points.first().value
}
