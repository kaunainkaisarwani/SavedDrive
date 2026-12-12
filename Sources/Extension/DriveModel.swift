import Foundation

// Pure storage model: how files and folders are written into Saved Messages, and the local index
// that turns those messages into a folder tree. No Telegram or Finder code here, so it can be tested alone.
//
// Every item is one message in Saved Messages:
//   file   = a document message, caption  "<name>\n#sdrive p<parent message id>"
//   folder = a text message,              "📁 <name>\n#sdrive p<parent message id>"
// Parent 0 means the top of the folder. Renaming or moving only edits the caption, so it is one edit
// no matter how many files a folder holds.
// Files added from a phone may also be photos, videos or audio, with a shorter caption ending in "#sdrive"
// (see parseLoose). SavedDrive always writes the exact form above.

enum DriveFormat {
    static let tag = "#sdrive"
    static let folderPrefix = "📁 "
    static let maxNameBytes = 255

    static func caption(name: String, parent: Int64, isFolder: Bool) -> String {
        (isFolder ? folderPrefix : "") + cleanName(name) + "\n" + tag + " p" + String(parent)
    }

    /// Parses a caption or text. Returns nil when the message is not a SavedDrive item.
    static func parse(_ text: String) -> (name: String, parent: Int64)? {
        var lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        guard lines.count >= 2, let last = lines.last else { return nil }
        let prefix = tag + " p"
        guard last.hasPrefix(prefix), let parent = Int64(last.dropFirst(prefix.count)), parent >= 0 else { return nil }
        var name = lines.dropLast().joined(separator: " ")
        if name.hasPrefix(folderPrefix) { name.removeFirst(folderPrefix.count) }
        name = cleanName(name)
        return (name, parent)
    }

    /// The forgiving forms, for people adding files from Telegram on their phone. Used only when `parse` (the
    /// exact form SavedDrive writes itself) doesn't match, so nothing SavedDrive wrote reads differently.
    /// The tag has to end the caption:
    ///   "#sdrive"                                 top of the folder; the file keeps its own name
    ///   "Holiday #sdrive" or "Holiday\n#sdrive"   named "Holiday" (plus the file's extension, see looseName)
    ///   any of these with " p<folder id>" after the tag, to put it in a folder
    /// `name` is nil when the caption gives none. Letter case doesn't matter, as in Telegram's hashtag search.
    static func parseLoose(_ text: String) -> (name: String?, parent: Int64)? {
        var lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        guard let last = lines.popLast() else { return nil }
        let ns = last as NSString
        guard let m = looseTag.firstMatch(in: last, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var parent: Int64 = 0
        if m.range(at: 1).location != NSNotFound {
            guard let p = Int64(ns.substring(with: m.range(at: 1))) else { return nil }
            parent = p
        }
        let before = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
        let name = (lines + [before]).filter { !$0.isEmpty }.joined(separator: " ")
        return (name.isEmpty ? nil : name, parent)
    }
    private static let looseTag = try! NSRegularExpression(pattern: #"(?:^|\s)#sdrive(?:\s+p(\d+))?$"#, options: [.caseInsensitive])

    /// The Finder name for a file added from a phone: the caption's name, else the file's own name, else
    /// `fallback`. A caption name without an extension gets the file's, so the file still opens in the right app.
    static func looseName(caption: String?, fileName: String, fallback: String) -> String {
        let own = fileName.trimmingCharacters(in: .whitespaces).isEmpty ? fallback : fileName
        guard let caption, !caption.isEmpty else { return cleanName(own) }
        let ext = fileExtension(own)
        if fileExtension(caption).isEmpty, !ext.isEmpty { return cleanName(caption + "." + ext) }
        return cleanName(caption)
    }

    /// "pdf" for "a.pdf"; "" when the name has no real extension (1 to 8 letters or digits after the last dot).
    static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let ext = name[name.index(after: dot)...]
        return (1...8).contains(ext.count) && ext.allSatisfy({ $0.isLetter || $0.isNumber }) ? String(ext) : ""
    }

    /// A name for a photo or video sent without one, in the style of Mac screenshots:
    /// "Photo 2026-12-13 at 03.10.22.jpg".
    static func fallbackName(kind: String, date: Int64, ext: String, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(kind) \(f.string(from: Date(timeIntervalSince1970: TimeInterval(date)))).\(ext)"
    }

    /// Makes a name safe for both Finder and a caption: one line, no slash, not empty, at most 255 bytes.
    static func cleanName(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "/", with: ":")
            .trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s == "." || s == ".." { s = "Untitled" }
        while s.utf8.count > maxNameBytes { s.removeLast() }
        return s
    }

    /// Files Finder makes for itself that should never be uploaded.
    static func isExcluded(_ name: String) -> Bool {
        name == ".DS_Store" || name == ".localized" || name.hasPrefix("._") || name == ".TemporaryItems" || name == "Icon\r"
    }

    /// Telegram's per-file upload limit: 2000 MB, or 4000 MB with Premium.
    static func maxUploadBytes(premium: Bool) -> Int64 {
        (premium ? 4000 : 2000) * 1024 * 1024
    }
}

struct DriveItem: Codable, Equatable {
    var id: Int64          // message id in Saved Messages
    var rawParent: Int64   // parent as written in the caption (0 = top)
    var name: String
    var isFolder: Bool
    var size: Int64
    var date: Int64        // unix time the message was sent
    var editDate: Int64    // unix time of the last edit, 0 if never
    var contentKey: String // the file's remote unique id; changes when the content changes
    var mimeType: String
}

/// The folder tree built from the messages, with a change counter so Finder can ask "what changed since X".
final class DriveIndex {
    private struct Stored: Codable { var item: DriveItem; var gen: Int64 }
    private struct Tomb: Codable { var id: Int64; var gen: Int64 }
    private struct FileForm: Codable {
        var version: Int
        var accountId: Int64
        var gen: Int64
        var floor: Int64
        var items: [Stored]
        var tombstones: [Tomb]
    }

    private(set) var accountId: Int64
    private(set) var gen: Int64 = 1
    /// Change anchors older than this can no longer be answered (tombstones were pruned).
    private(set) var floor: Int64 = 0
    private var items: [Int64: Stored] = [:]
    private var tombstones: [Int64: Int64] = [:]
    static let maxTombstones = 20_000

    init(accountId: Int64) { self.accountId = accountId }

    var count: Int { items.count }
    func item(_ id: Int64) -> DriveItem? { items[id]?.item }
    var allItems: [DriveItem] { items.values.map(\.item) }

    // MARK: changes

    /// Adds or updates an item. Returns true when something changed.
    @discardableResult
    func upsert(_ item: DriveItem) -> Bool {
        let old = items[item.id]?.item
        if old == item { return false }
        gen += 1
        items[item.id] = Stored(item: item, gen: gen)
        tombstones.removeValue(forKey: item.id)
        // A folder appearing, disappearing as a folder, or moving changes where its children resolve to.
        if item.isFolder || old?.isFolder == true { touchChildren(of: item.id) }
        return true
    }

    @discardableResult
    func remove(_ id: Int64) -> Bool {
        guard let old = items.removeValue(forKey: id) else { return false }
        gen += 1
        tombstones[id] = gen
        if old.item.isFolder { touchChildren(of: id) }
        pruneTombstonesIfNeeded()
        return true
    }

    /// Applies a full listing from Telegram. Items not in the listing are removed, except the protected
    /// ones (for example messages sent moments ago that the server search may not show yet).
    /// Returns true when anything changed.
    @discardableResult
    func applyFullScan(_ found: [DriveItem], protected: Set<Int64>) -> Bool {
        var changed = false
        let foundIds = Set(found.map(\.id))
        for item in found where upsert(item) { changed = true }
        for id in Array(items.keys) where !foundIds.contains(id) && !protected.contains(id) {
            if remove(id) { changed = true }
        }
        return changed
    }

    /// Resets everything, for example after logging out or switching accounts.
    func reset(accountId: Int64) {
        self.accountId = accountId
        items.removeAll()
        tombstones.removeAll()
        gen += 1
        floor = gen
    }

    /// Marks the children of a folder as changed, so Finder re-reads where they sit.
    private func touchChildren(of folderId: Int64) {
        for (id, s) in items where s.item.rawParent == folderId && id != folderId {
            items[id]?.gen = gen
        }
    }

    private func pruneTombstonesIfNeeded() {
        guard tombstones.count > Self.maxTombstones else { return }
        let sorted = tombstones.sorted { $0.value < $1.value }
        let drop = sorted.prefix(tombstones.count - Self.maxTombstones / 2)
        for (id, _) in drop { tombstones.removeValue(forKey: id) }
        if let newest = drop.last?.value { floor = max(floor, newest) }
    }

    // MARK: tree

    /// Where an item really sits: its parent when that is an existing folder with no loop above it, else the top (0).
    func effectiveParent(of id: Int64) -> Int64 {
        guard let item = items[id]?.item else { return 0 }
        let p = item.rawParent
        if p == 0 || p == id { return 0 }
        guard let parent = items[p]?.item, parent.isFolder else { return 0 }
        // Walk up to make sure there is no loop (possible only if captions were edited by hand).
        var seen: Set<Int64> = [id]
        var cur = p
        var depth = 0
        while cur != 0 {
            if seen.contains(cur) || depth > 512 { return 0 }
            seen.insert(cur)
            guard let c = items[cur]?.item, c.isFolder else { return 0 }
            cur = c.rawParent == cur ? 0 : c.rawParent
            depth += 1
        }
        return p
    }

    func children(of parent: Int64) -> [DriveItem] {
        items.values.map(\.item).filter { $0.id != parent && effectiveParent(of: $0.id) == parent }
            .sorted { $0.id < $1.id }
    }

    /// All items below a folder, deepest first (safe order for deleting).
    func descendants(of folder: Int64) -> [Int64] {
        var out: [Int64] = []
        func walk(_ f: Int64, _ depth: Int) {
            guard depth < 512 else { return }
            for c in children(of: f) {
                if c.isFolder { walk(c.id, depth + 1) }
                out.append(c.id)
            }
        }
        walk(folder, 0)
        return out
    }

    func isFolder(_ id: Int64) -> Bool { id == 0 || items[id]?.item.isFolder == true }

    // MARK: change enumeration

    /// What changed after `since`. nil means the anchor is too old and Finder must re-list everything.
    func changes(since: Int64) -> (updated: [DriveItem], deleted: [Int64])? {
        if since < floor || since > gen { return nil }
        let updated = items.values.filter { $0.gen > since }.map(\.item).sorted { $0.id < $1.id }
        let deleted = tombstones.filter { $0.value > since }.map(\.key).sorted()
        return (updated, deleted)
    }

    /// Part of every change anchor. Bump it when what Finder is told about items changes (capabilities,
    /// versions): old anchors then expire, and Finder re-reads every item.
    static let anchorVersion = "v2"

    var anchor: Data { Data("\(Self.anchorVersion):\(accountId):\(gen)".utf8) }

    /// Reads an anchor back. nil when it was made for another account or format.
    func gen(fromAnchor data: Data) -> Int64? {
        guard let s = String(data: data, encoding: .utf8) else { return nil }
        let parts = s.split(separator: ":")
        guard parts.count == 3, parts[0] == Self.anchorVersion, Int64(parts[1]) == accountId, let g = Int64(parts[2]) else { return nil }
        return g
    }

    // MARK: saving

    func save(to url: URL) throws {
        let form = FileForm(version: 1, accountId: accountId, gen: gen, floor: floor,
                            items: Array(items.values), tombstones: tombstones.map { Tomb(id: $0.key, gen: $0.value) })
        let data = try JSONEncoder().encode(form)
        try data.write(to: url, options: .atomic)
    }

    static func load(from url: URL) -> DriveIndex? {
        guard let data = try? Data(contentsOf: url),
              let form = try? JSONDecoder().decode(FileForm.self, from: data), form.version == 1 else { return nil }
        let idx = DriveIndex(accountId: form.accountId)
        idx.gen = form.gen
        idx.floor = form.floor
        for s in form.items { idx.items[s.item.id] = s }
        for t in form.tombstones { idx.tombstones[t.id] = t.gen }
        return idx
    }
}
