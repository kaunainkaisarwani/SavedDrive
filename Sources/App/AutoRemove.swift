import Foundation
import FileProvider
import os

/// Turns downloaded files back into cloud-only ones when nobody has opened them for a while, so the SavedDrive
/// folder doesn't slowly fill the Mac. It's the same as Finder's Remove Download: the files stay in Telegram and
/// download again when opened. macOS itself leaves alone files that are open or have changes still uploading.
enum AutoRemove {
    static let enabledKey = "autoRemoveEnabled"
    static let daysKey = "autoRemoveDays"
    static let choices = [7, 30, 90]
    static let defaultDays = 30
    /// How often the app looks, and how long after it starts before the first look.
    static let interval: TimeInterval = 6 * 3600
    static let firstDelay: TimeInterval = 120

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var days: Int {
        let d = UserDefaults.standard.integer(forKey: daysKey)
        return choices.contains(d) ? d : defaultDays
    }

    private static let log = Logger(subsystem: SD.logSubsystem, category: "auto-remove")
    /// From <sys/stat.h>: the file's content isn't on this Mac (a cloud-only file or folder).
    private static let SF_DATALESS: UInt32 = 0x4000_0000

    /// Downloaded files under `root` that haven't been read or changed for `days` days. Reading a file updates its
    /// access time at most once a day, which is plenty for a limit counted in weeks. Folders that are still
    /// cloud-only are skipped without looking inside, so the walk never downloads anything.
    static func candidates(root: URL, days: Int, now: Date = Date()) -> [(url: URL, size: Int64)] {
        let cutoff = now.timeIntervalSince1970 - Double(days) * 86_400
        var found: [(URL, Int64)] = []
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        for case let url as URL in walker {
            var st = stat()
            guard lstat(url.path, &st) == 0 else { continue }
            let dataless = st.st_flags & SF_DATALESS != 0
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                if dataless { walker.skipDescendants() }
            case S_IFREG:
                guard !dataless, st.st_size > 0 else { continue }
                let lastUsed = max(Double(st.st_atimespec.tv_sec), Double(st.st_mtimespec.tv_sec))
                if lastUsed < cutoff { found.append((url, Int64(st.st_size))) }
            default:
                continue
            }
        }
        return found
    }

    /// One pass: finds the old downloads and asks macOS to remove them. `done` gets how many were removed and
    /// how many bytes that freed. Logs counts and sizes only, never names.
    /// `only` limits the pass to one folder inside SavedDrive (for testing).
    static func sweep(days: Int, only: URL? = nil, _ done: @escaping @Sendable (_ removed: Int, _ bytes: Int64) -> Void) {
        guard let mgr = NSFileProviderManager(for: SD.domain) else { done(0, 0); return }
        mgr.getUserVisibleURL(for: .rootContainer) { domainRoot, error in
            guard let domainRoot else {
                log.error("auto-remove: no folder: \(error?.localizedDescription ?? "?", privacy: .public)")
                done(0, 0); return
            }
            let root = only.flatMap { $0.path.hasPrefix(domainRoot.path + "/") ? $0 : nil } ?? domainRoot
            DispatchQueue.global(qos: .utility).async {
                let files = candidates(root: root, days: days)
                let lock = NSLock()
                var removed = 0, bytes: Int64 = 0, failed = 0
                let group = DispatchGroup()
                for file in files {
                    group.enter()
                    NSFileProviderManager.getIdentifierForUserVisibleFile(at: file.url) { id, domain, _ in
                        guard let id, domain == SD.domain.identifier else {
                            lock.lock(); failed += 1; lock.unlock(); group.leave(); return
                        }
                        mgr.evictItem(identifier: id) { error in
                            lock.lock()
                            if error == nil { removed += 1; bytes += file.size } else { failed += 1 }
                            lock.unlock()
                            group.leave()
                        }
                    }
                }
                group.notify(queue: .global(qos: .utility)) {
                    log.info("auto-remove: \(removed, privacy: .public) of \(files.count, privacy: .public) downloads not opened for \(days, privacy: .public) days removed (\(bytes / 1_048_576, privacy: .public) MB), \(failed, privacy: .public) left (open or busy)")
                    done(removed, bytes)
                }
            }
        }
    }
}
