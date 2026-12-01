package app.getgrepp.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.util.UUID

/**
 * One line of the log, pinned down: its day, the lift, the line's text, and
 * which of that day's lines for the lift it is. Port of `LineRef`.
 */
data class LineRef(val day: String, val name: String, val text: String, val occurrence: Int) {

    /** Where the line is now: by its text first, else the same-numbered line of the lift. */
    fun index(exercises: List<ExerciseEntry>): Int? {
        val same = exercises.indices.filter { LiftNames.matches(exercises[it].name, name) }
        val sameText = same.filter { SwiftText.same(exercises[it].line(day), text) }
        if (occurrence < same.size && same[occurrence] in sameText) return same[occurrence]
        sameText.firstOrNull()?.let { return it }
        return if (occurrence < same.size) same[occurrence] else null
    }

    /** Where the line is, by its text only: for a delete or a move. */
    fun exactIndex(exercises: List<ExerciseEntry>): Int? {
        val same = exercises.indices.filter { LiftNames.matches(exercises[it].name, name) }
        val sameText = same.filter { SwiftText.same(exercises[it].line(day), text) }
        if (occurrence < same.size && same[occurrence] in sameText) return same[occurrence]
        return sameText.firstOrNull()
    }

    companion object {
        /** The ref for `entry` as it stands in `session`. */
        fun of(entry: ExerciseEntry, session: Session): LineRef {
            val day = session.dateString
            val same = session.exercises.filter { LiftNames.matches(it.name, entry.name) }
            val occ = same.indexOfFirst { it.id == entry.id }.takeIf { it >= 0 } ?: 0
            return LineRef(day, entry.name, entry.line(day), occ)
        }
    }
}

/** What to do to the given day's session on replay. */
sealed class Operation {
    data class Upsert(val entry: ExerciseEntry) : Operation()
    data class Delete(val name: String) : Operation()
    data class Move(val name: String?, val toDay: String) : Operation()
    data class Merge(val sessions: List<Session>) : Operation()
    data class ImportAlongside(val sessions: List<Session>) : Operation()
}

/**
 * A change that couldn't reach the file yet — kept on the phone so it
 * survives an offline gym session or a process kill, and replays on the next
 * reconnect. Port of `PendingWrite`, persisted in the same JSON shape Swift's
 * Codable gives it.
 */
data class PendingWrite(
    val operation: Operation,
    /** The day the write is for, `yyyy-MM-dd`. */
    val day: String,
    val message: String,
    val target: LineRef? = null,
    val cautious: Boolean = false,
    val id: String = UUID.randomUUID().toString().uppercase(),
) {
    val exerciseName: String
        get() = when (operation) {
            is Operation.Upsert -> operation.entry.name
            is Operation.Delete -> operation.name
            is Operation.Move -> operation.name ?: "the day"
            is Operation.Merge -> sessionsLabel(operation.sessions.size)
            is Operation.ImportAlongside -> sessionsLabel(operation.sessions.size)
        }

    private fun sessionsLabel(n: Int) = "$n ${if (n == 1) "session" else "sessions"}"

    companion object {
        fun upsert(entry: ExerciseEntry, day: String, message: String, replacing: LineRef? = null) =
            PendingWrite(Operation.Upsert(entry), day, message, replacing)
    }
}

/** The queue's JSON, field for field as Swift encodes it. */
object PendingCodec {
    private val json = Json { ignoreUnknownKeys = true }

    fun encode(queue: List<PendingWrite>): String = buildJsonArray { queue.forEach { add(write(it)) } }.toString()

    /** Null when the stored queue can't be read: the caller must not treat that as empty and overwrite it. */
    fun decode(text: String): List<PendingWrite>? = try {
        json.parseToJsonElement(text).jsonArray.map { readWrite(it.jsonObject) }
    } catch (_: Exception) {
        null
    }

    fun write(w: PendingWrite): JsonObject = buildJsonObject {
        put("id", w.id)
        put("operation", operation(w.operation))
        put("day", w.day)
        put("message", w.message)
        w.target?.let { t ->
            put("target", buildJsonObject {
                put("day", t.day); put("name", t.name); put("text", t.text); put("occurrence", t.occurrence)
            })
        }
        if (w.cautious) put("cautious", true)
    }

    private fun operation(op: Operation): JsonObject = buildJsonObject {
        when (op) {
            is Operation.Upsert -> put("upsert", buildJsonObject { put("_0", entry(op.entry)) })
            is Operation.Delete -> put("delete", buildJsonObject { put("name", op.name) })
            is Operation.Move -> put("move", buildJsonObject {
                op.name?.let { put("name", it) }
                put("toDay", op.toDay)
            })
            is Operation.Merge -> put("merge", buildJsonObject { put("sessions", sessions(op.sessions)) })
            is Operation.ImportAlongside -> put("importAlongside", buildJsonObject { put("sessions", sessions(op.sessions)) })
        }
    }

    private fun sessions(list: List<Session>): JsonArray = buildJsonArray {
        list.forEach { s ->
            add(buildJsonObject {
                put("id", s.id)
                put("date", s.dateString)
                put("exercises", buildJsonArray { s.exercises.forEach { add(entry(it)) } })
            })
        }
    }

    private fun entry(e: ExerciseEntry): JsonObject = buildJsonObject {
        put("id", e.id)
        put("name", e.name)
        put("sets", buildJsonArray {
            e.sets.forEach { s ->
                add(buildJsonObject {
                    put("id", s.id)
                    s.weight?.let { put("weight", it) }
                    s.added?.let { put("added", it) }
                    put("reps", s.reps)
                })
            }
        })
        e.raw?.let { put("raw", it) }
        e.note?.let { put("note", it) }
    }

    private fun JsonObject.str(k: String): String? = (this[k] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.contentOrNull

    private fun readWrite(o: JsonObject): PendingWrite {
        val opObj = o["operation"]!!.jsonObject
        val op: Operation = when {
            "upsert" in opObj -> Operation.Upsert(readEntry(opObj["upsert"]!!.jsonObject["_0"]!!.jsonObject))
            "delete" in opObj -> Operation.Delete(opObj["delete"]!!.jsonObject.str("name")!!)
            "move" in opObj -> {
                val m = opObj["move"]!!.jsonObject
                Operation.Move(m.str("name"), m.str("toDay") ?: error("move without a day"))
            }
            "merge" in opObj -> Operation.Merge(readSessions(opObj["merge"]!!.jsonObject["sessions"]!!))
            "importAlongside" in opObj -> Operation.ImportAlongside(readSessions(opObj["importAlongside"]!!.jsonObject["sessions"]!!))
            else -> error("Unknown operation")
        }
        val target = (o["target"] as? JsonObject)?.let {
            LineRef(it.str("day")!!, it.str("name")!!, it.str("text")!!, it["occurrence"]!!.jsonPrimitive.longOrNull!!.toInt())
        }
        return PendingWrite(
            operation = op,
            day = o.str("day")!!,
            message = o.str("message") ?: "",
            target = target,
            cautious = (o["cautious"] as? JsonPrimitive)?.booleanOrNull ?: false,
            id = o.str("id") ?: UUID.randomUUID().toString().uppercase(),
        )
    }

    private fun readSessions(e: JsonElement): List<Session> = e.jsonArray.map { s ->
        val o = s.jsonObject
        Session(
            date = Day.parse(o.str("date")!!) ?: error("bad day"),
            exercises = o["exercises"]!!.jsonArray.map { readEntry(it.jsonObject) },
            id = o.str("id") ?: UUID.randomUUID().toString(),
        )
    }

    private fun readEntry(o: JsonObject): ExerciseEntry = ExerciseEntry(
        name = o.str("name")!!,
        sets = o["sets"]!!.jsonArray.map { s ->
            val so = s.jsonObject
            WorkSet(
                weight = (so["weight"] as? JsonPrimitive)?.doubleOrNull,
                added = (so["added"] as? JsonPrimitive)?.doubleOrNull,
                reps = so["reps"]!!.jsonPrimitive.longOrNull!!,
                id = so.str("id") ?: UUID.randomUUID().toString(),
            )
        },
        raw = o.str("raw"),
        note = o.str("note"),
        id = o.str("id") ?: UUID.randomUUID().toString(),
    )
}
