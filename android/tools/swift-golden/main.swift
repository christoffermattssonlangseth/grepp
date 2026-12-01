import Foundation

// Golden cases for the Android port: every line is a JSON array of strings,
// [kind, inputs..., expected output], computed by the iOS app's own code.

var out = ""
func emit(_ fields: [String]) {
    let data = try! JSONSerialization.data(withJSONObject: fields, options: [.withoutEscapingSlashes])
    out += String(data: data, encoding: .utf8)! + "\n"
}
func d(_ x: Double?) -> String { x.map { $0.isNaN ? "nan" : String(describing: $0) } ?? "nil" }

struct LCG { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 }
    mutating func pick<T>(_ a: [T]) -> T { a[Int(next() % UInt64(a.count))] } }
var rng = LCG(s: 20261201)

// --- set tokens
var tokens = ["82.5x8", "bwx6", "bw+5x8", "", "82.5", "x8", "abc", "bw+xx8", "100dx5", "100fx5", " 100x5", "100\tx5",
              "0x10x5", "1_000x5", "٥x5", "5x٥", ".5x5", "5.x5", "1e3x5", "1E3x5", "100x+5", "100x-5", "infx5", "NaNx5", "Infinityx5",
              "BW+5X8", "82.5xx8", "100x3000000000", "100x99999999999999999999", "bw+x5", "bw+-5x5", "-5x5", "+5x5", "5e400x5",
              "BWx5", "bWx5", "1,5x5", "١٠٠x5", "100x5x", "x", "xx", "100x05", "100x5.0", "0.000001x5", "1e-7x5", "bw+0x5",
              "100x0", "100X5", "ⅹ", "100\u{0301}x5", "100x\u{0301}5", "100x5\u{0301}", "nan(0x1)x5", "-infx5", "+.5x5", "00100x5", "1e+3x5"]
for _ in 0..<300 {
    let parts = ["1", "0", "5", ".", "x", "X", "bw", "+", "-", "e", "2", "7", "BW", " ", "inf", "\u{0301}", "ı", "İ"]
    tokens.append((0..<Int(rng.next() % 6 + 1)).map { _ in rng.pick(parts) }.joined())
}
for t in tokens {
    if let s = WorkoutParser.parseSet(t) { emit(["set", t, "w=\(d(s.weight)) a=\(d(s.added)) r=\(s.reps)"]) }
    else { emit(["set", t, "nil"]) }
}

// --- formatWeight
var weights: [Double] = [0, -0.0, 1.25, 81.25, 82.5, 82.50000001, 100, 99.999, 0.125, 1.005, 2.675, 0.005, 0.015, 0.025, -2.5, 1e9, 999999999.995,
    1e15, 1e16, 9007199254740992, 1e30, -1e30, 1e-5, 123456.785, .infinity, -.infinity, .nan, 0.1, 0.2, 0.3, 2.5e-3, 46.5, 1234567.891]
for _ in 0..<300 { weights.append(Double(rng.next() % 2_000_000) / Double([1, 10, 100, 1000, 8, 3][Int(rng.next() % 6)])) }
for w in weights { emit(["fmt", String(w.bitPattern), WorkSet.formatWeight(w)]) }

// --- days
for t in ["2026-08-03", "2026-8-3", "2026-02-30", "2026-13-01", "2026/08/03", "yesterday", "2024-02-29", "26-08-03", "02026-08-03",
          "2026-08-3 ", "2026-008-03", "0001-01-01", "2026-08-00", "+2026-08-03", "2026-W32-1", "2026-08-03T10:00", "２０２６-08-03",
          "2026.08.03", "2026-Aug-03", "2026-08-1e1", "02026-08-03", "1-1-1", "0000-01-01", "1582-10-10", "1582-10-20", "1583-01-01",
          "1500-02-29", "1600-02-29", "1700-02-29", "1900-02-29", "2000-02-29", "2100-02-29", "9999-12-31", "2026-8-31", "2026-9-31",
          "2026-08-03\u{200B}", "٢٠٢٦-٠٨-٠٣"] + (0..<400).map({ _ in
            "\(1583 + Int(rng.next() % 8417))-\(rng.pick(["", "0"]))\(Int(rng.next() % 14))-\(rng.pick(["", "0"]))\(Int(rng.next() % 33))"
          }) {
    if let p = WorkoutParser.parseLine("\(t) squat 100x5") { emit(["day", t, p.0]) } else { emit(["day", t, "nil"]) }
}

// --- names
for n in ["bench", "Bench press", "bench_press", " OHP ", "Pull Up", "chin-up", "pr\u{00E9}ss", "pre\u{0301}ss", "\tSquats\t", "\u{00A0}squat", "İnclıne-bench", "ROW"] {
    emit(["canon", n, MuscleMap.canonical(n)])
}

// --- whole files: serialize(parse(text)) with the file's ending, and the unreadable line numbers
var files = [
    "2026-08-01 squat 80x8 80x8 80x8\n2026-08-01 chin-ups bwx6 bw+5x6\n\n2026-08-03 deadlift 100x5",
    "\u{FEFF}2026-09-01 squat 100x5 100x5\r\n2026-09-01 bench 60x8\r\n",
    "2026-08-30 bench press 60x5  60x5\n2026-08-30 Squat 100x5\n\n2026-09-01 chin-ups bwx8\n",
    "2026-09-01 squat 100x5\n\n# a note\nyesterday bench 60x8\n2026-09-02 row 50x\n2026-09-02 row 50x8",
    "2026-8-3 squat 100x5\n2026-08-03 bench 60x8\n",
    "2026-09-01 squat 100x5\r2026-09-01 bench 60x5",
    "\u{00A0}2026-09-01 squat 100x5\t\n2026-09-01\tsquat 100x5\n",
    "\u{001F}2026-09-01 squat 100x5 \n\u{2028}2026-09-01 squat 100x5\u{0085}\n",
    "2026-09-01 squat \u{0301}x 100x5\n2026-09-01 cafe\u{0301} 100x5 note\u{0301} here\n",
    "2026-09-03 squat 100x5\n2026-09-01 bench 60x5\n2026-09-03 row 50x8 felt heavy 60x8\n",
    "2026-09-01 squat 100x5 100x5 rpe 8\n2026-09-01 squat 80x8\n",
    "", "\n\n", "\r\n", "2026-09-01 squat 100x5", "2026-09-01 x 100x5", "2026-09-01 100x5 100x5", "2026-09-01 squat bwx", "2026-09-01 squat 1e3x5 infx2",
]
let linesPool = ["2026-09-01 squat 100x5", "2026-9-1 Squat 100x5 100X5", "2026-09-02 bench press 60x8  60x8", "2026-09-02 chin-ups bw+5x6 bwx8",
                 "2026-09-03 deadlift 140x5 belt", "# heading", "", "  ", "\t2026-09-04 row 70x8\t", "2026-09-04 row 70x8 \u{00A0}",
                 "2026-09-05 dl 1.25x5 .5x3", "not a line", "2026-09-31 squat 100x5", "2026-09-05 curl bwx", "2026-09-06 ohp 40x5 felt good"]
for _ in 0..<200 {
    let n = Int(rng.next() % 8)
    let ending = rng.pick(["\n", "\r\n", "\n", "\r"])
    var f = (0..<n).map { _ in rng.pick(linesPool) }.joined(separator: ending)
    if rng.next() % 2 == 0 { f += ending }
    if rng.next() % 10 == 0 { f = "\u{FEFF}" + f }
    files.append(f)
}
for f in files {
    let s = WorkoutParser.parse(f)
    let bad = WorkoutParser.unreadableLines(in: f).map { "\($0.number)" }.joined(separator: ",")
    emit(["file", f, WorkoutParser.serialize(s, lineEnding: WorkoutParser.lineEnding(of: f)) + "|" + bad])
}

// --- union
for _ in 0..<60 {
    let a = (0..<Int(rng.next() % 5)).map { _ in rng.pick(linesPool) }.joined(separator: "\n") + (rng.next() % 2 == 0 ? "\n" : "")
    let b = (0..<Int(rng.next() % 5)).map { _ in rng.pick(linesPool) }.joined(separator: rng.pick(["\n", "\r\n"]))
    emit(["union", a, b, WorkoutParser.union(a, b)])
}

// --- writes: upsert / upsertRef / delete / deleteRef / move / moveRef onto a file, then serialize with its ending
let entryPool = ["2026-09-01 squat 105x5 105x5", "2026-09-02 Bench 62.5x8", "2026-09-04 rows 72.5x8 easy", "2026-09-07 squat 81.25x5",
                 "2026-09-01 chinup bw+2.5x5", "2026-09-03 deadlift 145x3"]
let opFiles = files.filter { !WorkoutParser.parse($0).isEmpty }
for i in 0..<300 {
    let f = opFiles[i % opFiles.count]
    var base = WorkoutParser.parse(f)
    let day = rng.pick(base.map(\.dateString) + ["2026-09-07"])
    let session = base.first { $0.dateString == day }
    let ending = WorkoutParser.lineEnding(of: f)
    let kind = rng.pick(["upsert", "upsertRef", "delete", "deleteRef", "move", "moveRef", "moveDay"])
    var ref: LineRef? = nil
    var refIndex = "-1"
    if let session, kind.hasSuffix("Ref") {
        let k = Int(rng.next() % UInt64(session.exercises.count))
        ref = LineRef(session.exercises[k], in: session); refIndex = "\(k)"
    }
    let line = rng.pick(entryPool)
    let parsed = WorkoutParser.parseLine(line)!.2
    let entry = ExerciseEntry(name: parsed.name, sets: parsed.sets, note: parsed.note)
    let name = ref?.name ?? rng.pick(["squat", "bench-press", "row", "chin-ups", "deadlift", "SQUAT"])
    let to = rng.pick(["2026-09-01", "2026-09-02", "2026-09-08", "2026-08-30"])
    var write: PendingWrite
    let date = Session.dateFormatter.date(from: day)!
    switch kind {
    case "upsert", "upsertRef": write = PendingWrite(entry: entry, date: date, message: "m", replacing: ref)
    case "delete", "deleteRef": write = PendingWrite(operation: .delete(name: name), date: date, message: "m", target: ref)
    case "moveDay": write = PendingWrite(operation: .move(name: nil, toDay: to), date: date, message: "m")
    default: write = PendingWrite(operation: .move(name: name, toDay: to), date: date, message: "m", target: ref)
    }
    WorkoutParser.apply(write, to: &base)
    emit(["write", f, kind, day, refIndex, line, name, to, WorkoutParser.serialize(base, lineEnding: ending)])
}

FileManager.default.createFile(atPath: CommandLine.arguments[1], contents: out.data(using: .utf8))
print("wrote", out.split(separator: "\n").count, "cases")
