import Foundation

/// The iCloud version token, and which conflict copies a write may settle.
///
/// iCloud keeps a conflicting copy when two devices wrote while apart. A read
/// merges the copies it can read into what it returns; the token it hands
/// back names the file's modification time and each copy it saw, marked
/// merged (`r`) or not (`u`, couldn't be read). A write then settles only the
/// copies the token says were merged — one that couldn't be read, or that
/// turned up after the read, was never in the content being written, and
/// survives the write.
///
/// Pure, so the rule can be tested without iCloud; `ICloudBackend` supplies
/// the copies.
enum ConflictToken {
    /// One conflicting copy: a stable identity (its stored path and time)
    /// and whether its text could be read.
    struct Copy: Equatable {
        var id: String
        var readable: Bool
    }

    static func make(modified: Int64, copies: [Copy]) -> String {
        var token = String(modified)
        for copy in copies.sorted(by: { $0.id < $1.id }) {
            token += "|" + (copy.readable ? "r:" : "u:") + escape(copy.id)
        }
        return token
    }

    /// The copies a token says were merged. Empty for a token without any
    /// — one from before copies were named, which then settles nothing.
    static func merged(in token: String) -> Set<String> {
        var out = Set<String>()
        for part in token.split(separator: "|").dropFirst() where part.hasPrefix("r:") {
            out.insert(unescape(String(part.dropFirst(2))))
        }
        return out
    }

    /// Of the copies there now, the ones a write carrying the content read
    /// with `token` may mark resolved: merged then, and readable still.
    static func resolvable(_ current: [Copy], token: String) -> [Copy] {
        let merged = merged(in: token)
        return current.filter { $0.readable && merged.contains($0.id) }
    }

    /// Whether the write may also clear the file's other versions: only when
    /// every copy there now is one it settles — clearing would delete the rest.
    static func mayClearVersions(_ current: [Copy], token: String) -> Bool {
        resolvable(current, token: token).count == current.count
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "|", with: "%7C")
    }
    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "%7C", with: "|").replacingOccurrences(of: "%25", with: "%")
    }
}
