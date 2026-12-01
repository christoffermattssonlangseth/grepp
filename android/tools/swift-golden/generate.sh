#!/bin/sh
# Regenerates app/src/test/resources/swift_golden.jsonl from the iOS app's own
# Swift sources, so SwiftGoldenTest checks the Kotlin port against them.
# Copies the sources to a temp dir; touches nothing in the iOS tree.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
CORE="$ROOT/LiftLog/Core"
T=$(mktemp -d)
cp "$CORE/WorkoutParser.swift" "$CORE/Models.swift" "$CORE/PendingWrites.swift" "$HERE/main.swift" "$T/"
python3 - "$CORE/MuscleMap.swift" "$T/Stubs.swift" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
grab = lambda p: re.search(p, src, re.S).group(0)
key = grab(r'    static func key\(_ exercise: String\) -> String \{.*?\n    \}\n')
canon = grab(r'    static func canonical\(_ exercise: String\) -> String \{.*?\n    \}\n')
aliases = grab(r'    static let aliases: \[String: String\] = \[.*?\n    \]\n')
open(sys.argv[2], 'w').write("import Foundation\nenum MuscleMap {\n" + key + canon + aliases + "}\n"
    "enum Analytics {\n    static func matches(_ a: String, _ b: String) -> Bool { MuscleMap.canonical(a) == MuscleMap.canonical(b) }\n}\n")
PY
(cd "$T" && swiftc -O -o golden Stubs.swift Models.swift WorkoutParser.swift PendingWrites.swift main.swift)
"$T/golden" "$HERE/../../app/src/test/resources/swift_golden.jsonl"
rm -rf "$T"
