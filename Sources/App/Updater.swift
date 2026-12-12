import AppKit
import CryptoKit
import UserNotifications
import os

/// A newer release on GitHub.
struct AvailableUpdate: Equatable {
    let version: String   // "0.1.3"
    let tag: String       // "v0.1.3"
    let page: URL         // the release page, with what's new
}

/// Checks GitHub for a newer release and installs it in place, with the same checks as install.sh: the download's
/// SHA-256 checksum, the app's signature and its bundle ID. The check sends GitHub nothing but the request itself
/// (with "SavedDrive/<version>" as the user agent), once a day, and can be turned off in the window.
enum Updater {
    static let repo = "kaunainkaisarwani/SavedDrive"
    static let autoCheckKey = "autoCheckUpdates"
    private static let notifiedKey = "updateNotifiedVersion"
    /// The first automatic check runs this long after SavedDrive starts, then once a day.
    static let firstDelay: TimeInterval = 300
    static let interval: TimeInterval = 24 * 3600

    static var autoCheck: Bool { UserDefaults.standard.object(forKey: autoCheckKey) as? Bool ?? true }
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private static let log = Logger(subsystem: SD.logSubsystem, category: "update")

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: checking

    /// The newest release if it's newer than this copy, else nil.
    static func check() async throws -> AvailableUpdate? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("SavedDrive/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else {
            throw Failure(message: "GitHub didn't say which version is the latest. Try again later.")
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        log.info("update check: latest \(version, privacy: .public), this copy \(currentVersion, privacy: .public)")
        return AppVersion.isNewer(version, than: currentVersion) ? AvailableUpdate(version: version, tag: tag, page: page) : nil
    }

    /// Shows a notification about `u`, once per version.
    static func notifyOnce(_ u: AvailableUpdate) {
        let d = UserDefaults.standard
        guard d.string(forKey: notifiedKey) != u.version else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, error in
            if let error { log.error("notifications: \(error.localizedDescription, privacy: .public)") }
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "SavedDrive \(u.version) is available"
            content.body = "Click here or use the SavedDrive menu bar icon to update. You stay logged in."
            center.add(UNNotificationRequest(identifier: "update-\(u.version)", content: content, trigger: nil)) { error in
                if let error { log.error("notification: \(error.localizedDescription, privacy: .public)") }
                else { d.set(u.version, forKey: notifiedKey) }
            }
        }
    }

    // MARK: installing

    /// Downloads and checks `u`, then starts a small helper that quits SavedDrive, swaps in the new copy and
    /// opens it. The caller should quit right after this returns. Throws a readable error, and changes nothing,
    /// when any check fails.
    static func install(_ u: AvailableUpdate) async throws {
        let dest = Bundle.main.bundleURL
        guard dest.pathExtension == "app", FileManager.default.isWritableFile(atPath: dest.deletingLastPathComponent().path) else {
            throw Failure(message: "SavedDrive can't replace itself in \(dest.deletingLastPathComponent().path). Download the update from GitHub instead.")
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SavedDrive-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        var keepTmp = false
        defer { if !keepTmp { try? FileManager.default.removeItem(at: tmp) } }

        let base = "https://github.com/\(repo)/releases/download/\(u.tag)"
        log.info("update: downloading \(u.version, privacy: .public)")
        let zip = tmp.appendingPathComponent("SavedDrive.zip")
        try await download(URL(string: "\(base)/SavedDrive.zip")!, to: zip)
        let sums = tmp.appendingPathComponent("SavedDrive.zip.sha256")
        try await download(URL(string: "\(base)/SavedDrive.zip.sha256")!, to: sums)

        let expected = (try? String(contentsOf: sums, encoding: .utf8))?.split(separator: " ").first.map(String.init) ?? ""
        guard expected.count == 64, try sha256(zip) == expected.lowercased() else {
            throw Failure(message: "The download is damaged (checksum mismatch). Nothing was changed.")
        }
        let unzipped = tmp.appendingPathComponent("unzipped", isDirectory: true)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, unzipped.path]) == 0 else {
            throw Failure(message: "The download couldn't be unpacked. Nothing was changed.")
        }
        let new = unzipped.appendingPathComponent("SavedDrive.app")
        let info = Bundle(url: new)?.infoDictionary ?? [:]
        guard info["CFBundleIdentifier"] as? String == SD.appBundleID else {
            throw Failure(message: "The download isn't SavedDrive. Nothing was changed.")
        }
        guard info["CFBundleShortVersionString"] as? String == u.version else {
            throw Failure(message: "The download is a different version than expected. Nothing was changed.")
        }
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=identifier \"\(SD.appBundleID)\"", new.path]) == 0 else {
            throw Failure(message: "The new version's signature doesn't check out. Nothing was changed.")
        }

        // The helper runs on after SavedDrive quits: it waits for it to close, swaps the app (putting the old one
        // back if the copy fails), restarts the Finder extension, opens the new SavedDrive and cleans up.
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = """
        #!/bin/sh
        DEST=\(q(dest.path)); NEW=\(q(new.path)); TMP=\(q(tmp.path))
        sleep 1
        i=0; while pgrep -x SavedDrive >/dev/null && [ $i -lt 30 ]; do sleep 0.5; i=$((i+1)); done
        pkill -x SavedDrive; pkill -x SavedDriveFinder
        rm -rf "$DEST.updating-old"
        if mv "$DEST" "$DEST.updating-old" && ditto "$NEW" "$DEST"; then rm -rf "$DEST.updating-old"
        else rm -rf "$DEST"; mv "$DEST.updating-old" "$DEST"; fi
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1
        open "$DEST"
        rm -rf "$TMP"
        """
        let scriptURL = tmp.appendingPathComponent("update.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try spawnDetached("/bin/sh", [scriptURL.path])
        keepTmp = true
        log.info("update: \(u.version, privacy: .public) checked, installing")
    }

    private static func download(_ url: URL, to dest: URL) async throws {
        var req = URLRequest(url: url)
        req.setValue("SavedDrive/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await URLSession.shared.download(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(message: "The update couldn't be downloaded from GitHub. Try again later.")
        }
        try FileManager.default.moveItem(at: file, to: dest)
    }

    private static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Starts a process in its own session, so it keeps running when SavedDrive quits.
    private static func spawnDetached(_ path: String, _ args: [String]) throws {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + args).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, nil, &attr, &argv, environ)
        guard rc == 0 else { throw Failure(message: "The update couldn't be started (error \(rc)). Nothing was changed.") }
    }
}
