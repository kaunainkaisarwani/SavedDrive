import Foundation

// Tests for DriveModel.swift. Build and run with: scripts/test.sh

var failures = 0
var checks = 0
func expect(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    checks += 1
    if !cond() { failures += 1; print("FAIL line \(line): \(msg)") }
}

func item(_ id: Int64, _ parent: Int64, _ name: String, folder: Bool = false, key: String = "k") -> DriveItem {
    DriveItem(id: id, rawParent: parent, name: name, isFolder: folder, size: folder ? 0 : 10, date: 1, editDate: 0,
              contentKey: folder ? "" : key, mimeType: "")
}

// --- captions ---
do {
    let c = DriveFormat.caption(name: "report.pdf", parent: 0, isFolder: false)
    expect(c == "report.pdf\n#sdrive p0", "file caption format")
    let p = DriveFormat.parse(c)
    expect(p?.name == "report.pdf" && p?.parent == 0, "file caption round trip")

    let f = DriveFormat.caption(name: "Taxes", parent: 123, isFolder: true)
    expect(f == "📁 Taxes\n#sdrive p123", "folder caption format")
    let fp = DriveFormat.parse(f)
    expect(fp?.name == "Taxes" && fp?.parent == 123, "folder caption round trip")

    expect(DriveFormat.parse("just a note") == nil, "plain note is not an item")
    expect(DriveFormat.parse("#sdrive p5") == nil, "tag without a name is not an item")
    expect(DriveFormat.parse("x\n#sdrive pabc") == nil, "bad parent number")
    expect(DriveFormat.parse("x\n#sdrive p-4") == nil, "negative parent")
    expect(DriveFormat.parse("x\n#sdrive p7\n\n  ")?.parent == 7, "trailing blank lines are ignored")
    expect(DriveFormat.parse("  a.txt  \n #sdrive p0 ")?.name == "a.txt", "spaces trimmed")
    expect(DriveFormat.parse("line one\nline two\n#sdrive p0")?.name == "line one line two", "multi-line name joined")
    expect(DriveFormat.caption(name: "a\nb/c", parent: 0, isFolder: false) == "a b:c\n#sdrive p0", "name cleaned when writing")
    expect(DriveFormat.cleanName("   ") == "Untitled", "empty name")
    expect(DriveFormat.cleanName(String(repeating: "é", count: 200)).utf8.count <= 255, "name byte limit")
    expect(DriveFormat.isExcluded(".DS_Store") && DriveFormat.isExcluded("._x") && !DriveFormat.isExcluded("a.txt"), "excluded names")
    expect(DriveFormat.maxUploadBytes(premium: false) == 2_097_152_000, "2000 MB limit")
}

// --- captions typed on a phone ---
do {
    let bare = DriveFormat.parseLoose("#sdrive")
    expect(bare != nil && bare?.name == nil && bare?.parent == 0, "bare tag: top of the folder, no name")
    expect(DriveFormat.parseLoose("#SDrive")?.parent == 0, "tag is case-insensitive")
    expect(DriveFormat.parseLoose("  #sdrive  \n\n")?.name == nil, "spaces and blank lines around the tag")
    expect(DriveFormat.parseLoose("Holiday #sdrive")?.name == "Holiday", "name before the tag on one line")
    expect(DriveFormat.parseLoose("Holiday\n#sdrive")?.name == "Holiday", "name on the line above")
    expect(DriveFormat.parseLoose("Holiday #sdrive p42")?.parent == 42, "folder id after the tag")
    expect(DriveFormat.parseLoose("#sdrive p7")?.name == nil && DriveFormat.parseLoose("#sdrive p7")?.parent == 7, "bare tag with folder id")
    expect(DriveFormat.parseLoose("Trip\nwith friends #sdrive")?.name == "Trip with friends", "multi-line name joined")
    expect(DriveFormat.parseLoose("about #sdrive later") == nil, "tag in the middle is ignored")
    expect(DriveFormat.parseLoose("#sdrivex") == nil && DriveFormat.parseLoose("x#sdrive") == nil, "tag must be a whole word")
    expect(DriveFormat.parseLoose("just a note") == nil && DriveFormat.parseLoose("") == nil, "no tag, no item")
    // the exact form wins: whatever SavedDrive wrote is read exactly as before
    expect(DriveFormat.parse("a.pdf\n#sdrive p3")?.name == "a.pdf", "exact form still parsed exactly")

    expect(DriveFormat.looseName(caption: nil, fileName: "scan.pdf", fallback: "x.bin") == "scan.pdf", "no caption name: file's own name")
    expect(DriveFormat.looseName(caption: nil, fileName: "", fallback: "Photo 1.jpg") == "Photo 1.jpg", "no names at all: fallback")
    expect(DriveFormat.looseName(caption: "Passport", fileName: "scan.pdf", fallback: "") == "Passport.pdf", "extension added from the file")
    expect(DriveFormat.looseName(caption: "Holiday", fileName: "", fallback: "Photo 1.jpg") == "Holiday.jpg", "extension added from the fallback")
    expect(DriveFormat.looseName(caption: "Notes.txt", fileName: "a.pdf", fallback: "") == "Notes.txt", "caption's own extension kept")
    expect(DriveFormat.looseName(caption: "v1.2 draft", fileName: "a.pdf", fallback: "") == "v1.2 draft.pdf", "a dot is not an extension")
    expect(DriveFormat.fileExtension("a.HEIC") == "HEIC" && DriveFormat.fileExtension(".hidden") == "" && DriveFormat.fileExtension("noext") == "", "extensions")
    let utc = TimeZone(identifier: "UTC")!
    expect(DriveFormat.fallbackName(kind: "Photo", date: 1797110222, ext: "jpg", timeZone: utc) == "Photo 2026-12-12 at 21.17.02.jpg", "fallback name")
}

// --- tree ---
do {
    let idx = DriveIndex(accountId: 42)
    idx.upsert(item(10, 0, "Docs", folder: true))
    idx.upsert(item(11, 10, "a.txt"))
    idx.upsert(item(12, 10, "Sub", folder: true))
    idx.upsert(item(13, 12, "b.txt"))
    idx.upsert(item(14, 0, "top.txt"))
    idx.upsert(item(15, 999, "orphan.txt"))       // parent missing -> shows at top
    idx.upsert(item(16, 11, "under-a-file.txt"))  // parent is a file -> shows at top

    expect(idx.children(of: 0).map(\.id) == [10, 14, 15, 16], "top level, orphans included")
    expect(idx.children(of: 10).map(\.id) == [11, 12], "folder children")
    expect(idx.descendants(of: 10) == [11, 13, 12], "descendants deepest first")
    expect(idx.effectiveParent(of: 13) == 12, "nested parent")

    // Loop made by hand-edited captions: both folders fall back to the top.
    idx.upsert(item(20, 21, "LoopA", folder: true))
    idx.upsert(item(21, 20, "LoopB", folder: true))
    expect(idx.effectiveParent(of: 20) == 0 && idx.effectiveParent(of: 21) == 0, "loop resolves to top")
    idx.upsert(item(22, 22, "Self", folder: true))
    expect(idx.effectiveParent(of: 22) == 0, "self parent resolves to top")
}

// --- changes and anchors ---
do {
    let idx = DriveIndex(accountId: 7)
    idx.upsert(item(1, 0, "F", folder: true))
    idx.upsert(item(2, 1, "x.txt"))
    let g = idx.gen
    expect(idx.gen(fromAnchor: idx.anchor) == g, "anchor round trip")
    expect(DriveIndex(accountId: 8).gen(fromAnchor: idx.anchor) == nil, "anchor from another account rejected")
    expect(idx.gen(fromAnchor: Data("v1:7:\(g)".utf8)) == nil, "anchor from an older format rejected")
    expect(idx.changes(since: g)!.updated.isEmpty && idx.changes(since: g)!.deleted.isEmpty, "no changes yet")

    expect(idx.upsert(item(2, 1, "x.txt")) == false, "same item is not a change")
    idx.upsert(item(2, 1, "renamed.txt"))
    var ch = idx.changes(since: g)!
    expect(ch.updated.map(\.id) == [2] && ch.deleted.isEmpty, "rename shows as update")

    let g2 = idx.gen
    idx.remove(1) // folder gone: child must be re-reported (it now sits at the top)
    ch = idx.changes(since: g2)!
    expect(ch.deleted == [1], "folder delete reported")
    expect(ch.updated.map(\.id) == [2], "orphaned child re-reported")
    expect(idx.effectiveParent(of: 2) == 0, "orphan moves to top")

    expect(idx.changes(since: idx.gen + 5) == nil, "future anchor rejected")
    idx.reset(accountId: 9)
    expect(idx.count == 0 && idx.changes(since: g2) == nil, "reset expires old anchors")
}

// --- full scan ---
do {
    let idx = DriveIndex(accountId: 1)
    idx.upsert(item(1, 0, "keep.txt"))
    idx.upsert(item(2, 0, "gone.txt"))
    idx.upsert(item(3, 0, "just-sent.txt"))
    let changed = idx.applyFullScan([item(1, 0, "keep.txt"), item(4, 0, "new.txt")], protected: [3])
    expect(changed, "scan changed things")
    expect(idx.item(2) == nil, "missing item removed")
    expect(idx.item(3) != nil, "protected item kept")
    expect(idx.item(4) != nil, "new item added")
    expect(idx.applyFullScan([item(1, 0, "keep.txt"), item(4, 0, "new.txt")], protected: [3]) == false, "same scan twice is no change")
}

// --- tombstone pruning ---
do {
    let idx = DriveIndex(accountId: 1)
    for i in 1...Int64(DriveIndex.maxTombstones + 10) { idx.upsert(item(i, 0, "f\(i)")) }
    let early = idx.gen
    for i in 1...Int64(DriveIndex.maxTombstones + 10) { idx.remove(i) }
    expect(idx.changes(since: early) == nil, "anchor before pruned tombstones is expired")
    expect(idx.changes(since: idx.gen) != nil, "current anchor still fine")
}

// --- save and load ---
do {
    let idx = DriveIndex(accountId: 5)
    idx.upsert(item(1, 0, "A", folder: true))
    idx.upsert(item(2, 1, "b.txt", key: "abc"))
    idx.remove(1)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sd-index-test-\(UUID().uuidString).json")
    try! idx.save(to: url)
    let back = DriveIndex.load(from: url)!
    expect(back.accountId == 5 && back.gen == idx.gen, "header survives")
    expect(back.item(2) == idx.item(2), "item survives")
    expect(back.changes(since: 0)?.deleted == [1], "tombstone survives")
    try? FileManager.default.removeItem(at: url)
}

// --- version numbers (for the update check) ---
do {
    expect(AppVersion.isNewer("0.1.3", than: "0.1.2"), "patch is newer")
    expect(AppVersion.isNewer("v0.1.10", than: "0.1.9"), "numbers, not text: 10 > 9, tag prefix ignored")
    expect(AppVersion.isNewer("0.2", than: "0.1.9"), "minor beats patch")
    expect(!AppVersion.isNewer("0.1.2", than: "0.1.2"), "same is not newer")
    expect(!AppVersion.isNewer("0.1.2", than: "0.1.3"), "older is not newer")
    expect(!AppVersion.isNewer("1.2", than: "1.2.0") && !AppVersion.isNewer("1.2.0", than: "1.2"), "missing parts count as 0")
    expect(AppVersion.parts("v1.4.0-beta") == [1, 4, 0], "suffix after a number is ignored")
}

print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
