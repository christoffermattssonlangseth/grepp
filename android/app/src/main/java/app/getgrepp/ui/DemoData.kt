package app.getgrepp.ui

import app.getgrepp.core.Day
import java.time.LocalDate

/** A few weeks of plausible training, ending today, for trying the app. */
object DemoData {
    fun log(today: LocalDate): String {
        val days = listOf(
            27 to listOf("squat 90x5 90x5 90x5", "bench-press 65x5 65x5 65x5", "barbell-row 60x8 60x8 60x8"),
            25 to listOf("deadlift 120x5", "over-head-press 40x5 40x5 40x5", "chin-ups bwx8 bwx7 bwx6"),
            22 to listOf("squat 92.5x5 92.5x5 92.5x5", "bench-press 67.5x5 67.5x5 67.5x4", "barbell-row 62.5x8 62.5x8 62.5x8"),
            20 to listOf("deadlift 125x5", "over-head-press 41.25x5 41.25x5 41.25x5", "chin-ups bwx8 bwx8 bwx7"),
            18 to listOf("squat 95x5 95x5 95x5", "bench-press 67.5x5 67.5x5 67.5x5 felt quick", "barbell-row 65x8 65x8 65x7"),
            15 to listOf("deadlift 130x5", "over-head-press 42.5x5 42.5x5 42.5x4", "chin-ups bw+2.5x6 bw+2.5x6 bwx8"),
            13 to listOf("squat 97.5x5 97.5x5 97.5x5", "bench-press 70x5 70x5 70x4", "barbell-row 65x8 65x8 65x8"),
            11 to listOf("deadlift 135x5", "over-head-press 42.5x5 42.5x5 42.5x5", "chin-ups bw+5x6 bw+5x5 bwx8"),
            8 to listOf("squat 100x5 100x5 100x5", "bench-press 70x5 70x5 70x5", "barbell-row 67.5x8 67.5x8 67.5x8"),
            6 to listOf("deadlift 140x5 belt", "over-head-press 43.75x5 43.75x5 43.75x5", "chin-ups bw+5x6 bw+5x6 bw+5x5"),
            4 to listOf("squat 102.5x5 102.5x5 102.5x4", "bench-press 72.5x5 72.5x4 72.5x4", "barbell-row 67.5x8 67.5x8 67.5x8"),
            1 to listOf("deadlift 142.5x5", "over-head-press 45x5 45x4 45x4", "chin-ups bw+7.5x5 bw+7.5x5 bw+5x6"),
            0 to listOf("squat 105x5 105x5 105x5", "bench-press 72.5x5 72.5x5 72.5x5"),
        )
        return days.joinToString("\n\n") { (ago, lines) ->
            val d = Day.key(today.minusDays(ago.toLong()))
            lines.joinToString("\n") { "$d $it" }
        } + "\n"
    }
}
