package app.getgrepp.core

/**
 * One lift, whatever the log calls it. Port of `MuscleMap.key`,
 * `MuscleMap.canonical`, `MuscleMap.aliases` and `Analytics.matches`.
 * The alias table must stay in step with LiftLog/Core/MuscleMap.swift.
 */
object LiftNames {

    fun key(exercise: String): String =
        SwiftText.trimmingWhitespace(exercise).lowercase(java.util.Locale.ROOT)
            .replace(" ", "-")
            .replace("_", "-")

    fun canonical(exercise: String): String {
        val k = key(exercise)
        // Swift's dictionary matches canonically equal keys; the aliases are ASCII, so NFC finds them.
        return aliases[k] ?: aliases[SwiftText.canon(k)] ?: k
    }

    /** Whether two names are the same lift: case, spaces and aliases aside. */
    fun matches(a: String, b: String): Boolean = SwiftText.same(canonical(a), canonical(b))

    val aliases: Map<String, String> = mapOf(
        "bench" to "bench-press", "flat-bench" to "bench-press", "incline-bench" to "incline-bench-press",
        "incline-press" to "incline-bench-press", "db-bench" to "dumbbell-bench-press",
        "ohp" to "over-head-press", "overhead-press" to "over-head-press", "press" to "over-head-press",
        "military-press" to "over-head-press", "shoulder-press" to "dumbbell-shoulder-press",
        "rdl" to "romanian-deadlift", "sldl" to "stiff-leg-deadlift", "dl" to "deadlift",
        "back-squat" to "squat", "squats" to "squat", "hip-thrusts" to "hip-thrust",
        "row" to "barbell-row", "bent-over-row" to "barbell-row", "rows" to "barbell-row",
        "db-row" to "dumbbell-row", "one-arm-row" to "dumbbell-row",
        "pullup" to "pull-ups", "pullups" to "pull-ups", "pull-up" to "pull-ups",
        "chinup" to "chin-ups", "chinups" to "chin-ups", "chin-up" to "chin-ups",
        "pulldown" to "lat-pulldown", "lat-pull-down" to "lat-pulldown",
        "curl" to "dumbbell-curl", "curls" to "dumbbell-curl", "bicep-curl" to "dumbbell-curl",
        "pushdown" to "tricep-pushdown", "triceps-pushdown" to "tricep-pushdown",
        "dip" to "dips", "pushup" to "push-ups", "pushups" to "push-ups", "push-up" to "push-ups",
        "calf-raises" to "calf-raise", "calves" to "calf-raise",
        "lunges" to "lunge", "split-squat" to "bulgarian-split-squat",
        "leg-raise" to "hanging-leg-raise", "leg-raises" to "hanging-leg-raise",
        "ab-rollout" to "ab-wheel", "crunches" to "crunch", "shrugs" to "shrug",
        "lateral-raises" to "lateral-raise", "side-raise" to "lateral-raise",
        "face-pulls" to "face-pull", "fly" to "chest-fly", "flyes" to "chest-fly",
    )

    /** Names offered when adding an exercise, beside what the log already has. */
    val common: List<String> = listOf(
        "squat", "bench-press", "deadlift", "over-head-press", "barbell-row", "romanian-deadlift",
        "front-squat", "incline-bench-press", "pull-ups", "chin-ups", "dips", "lat-pulldown",
        "hip-thrust", "leg-press", "dumbbell-row", "dumbbell-curl", "lateral-raise", "face-pull",
    )
}
