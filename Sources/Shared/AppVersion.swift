import Foundation

/// Compares dotted version numbers part by part, so "0.1.10" is newer than "0.1.9". A leading "v" (as in
/// GitHub tags like "v0.1.3") is ignored, and missing parts count as 0 ("1.2" equals "1.2.0").
enum AppVersion {
    static func parts(_ version: String) -> [Int] {
        var s = version.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        return s.split(separator: ".").map { part in Int(part.prefix { $0.isNumber }) ?? 0 }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
