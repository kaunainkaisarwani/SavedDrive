import Foundation
import AppKit
import FileProvider
import ServiceManagement
import os

enum FolderState: Equatable {
    case checking, needsEnable, enabled
    case failed(String)
}

/// The app's view of things: whether the Finder folder is on, and the login state the extension reports.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    private let log = Logger(subsystem: SD.logSubsystem, category: "app")

    @Published var folder: FolderState = .checking
    @Published var auth: AuthState = .starting
    @Published var connected = false
    @Published var qrLink = ""
    @Published var codeHint = ""
    @Published var passwordHint = ""
    @Published var userName = ""
    @Published var phone = ""
    @Published var isPremium = false
    @Published var itemCount = 0
    @Published var syncing = false
    @Published var scanDone = false
    @Published var uploadLimited = false
    @Published var downloadLimited = false
    @Published var premiumUploadSpeedup = 0
    @Published var premiumDownloadSpeedup = 0
    @Published var extensionError: String?
    @Published var actionError: String?
    @Published var busy = false
    @Published var openAtLogin = false
    @Published var usePhone = false
    @Published var windowVisible = false { didSet { schedulePoll() } }
    /// Remove downloads nobody has opened for `autoRemoveDays` days (see AutoRemove). On by default.
    @Published var autoRemoveEnabled = AutoRemove.enabled {
        didSet { UserDefaults.standard.set(autoRemoveEnabled, forKey: AutoRemove.enabledKey); if autoRemoveEnabled { runAutoRemove() } }
    }
    @Published var autoRemoveDays = AutoRemove.days {
        didSet { UserDefaults.standard.set(autoRemoveDays, forKey: AutoRemove.daysKey); runAutoRemove() }
    }
    /// A newer release found on GitHub (see Updater), and whether it's being installed.
    @Published var availableUpdate: AvailableUpdate?
    @Published var updating = false
    @Published var autoCheckUpdates = Updater.autoCheck {
        didSet { UserDefaults.standard.set(autoCheckUpdates, forKey: Updater.autoCheckKey); if autoCheckUpdates { checkForUpdates() } }
    }

    private var connection: NSXPCConnection?
    private var proxy: LoginServiceProtocol?
    private var connecting = false
    private var pollTimer: Timer?
    private var refreshTimer: Timer?
    private var autoRemoveTimer: Timer?
    private var updateTimer: Timer?
    private var lastQRRequest = Date.distantPast
    private var startedAt = Date()

    var setupComplete: Bool { folder == .enabled && auth == .ready }

    // MARK: start and polling

    func start() {
        startedAt = Date()
        openAtLogin = SMAppService.mainApp.status == .enabled
        folder = .checking
        NSFileProviderManager.add(SD.domain) { error in
            Task { @MainActor in
                if let error {
                    self.log.error("add domain failed: \(error.localizedDescription, privacy: .public)")
                    self.folder = .failed("macOS refused to add the folder: \(error.localizedDescription)")
                } else {
                    self.tick()
                }
            }
        }
        schedulePoll()
        refreshTimer?.invalidate()
        // Every 5 minutes, ask the extension to re-read Saved Messages, so changes made on the phone show up.
        // This is the only regular contact while the window is closed: macOS stops an idle File Provider
        // extension, and every contact starts it again.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            Task { @MainActor in self.refreshNow() }
        }
        // Every 6 hours (first a little after start), remove downloads nobody has opened for a while.
        autoRemoveTimer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + AutoRemove.firstDelay) { self.runAutoRemove() }
        autoRemoveTimer = Timer.scheduledTimer(withTimeInterval: AutoRemove.interval, repeats: true) { _ in
            Task { @MainActor in self.runAutoRemove() }
        }
        // Once a day (first a few minutes after start), ask GitHub whether there's a newer SavedDrive.
        updateTimer?.invalidate()
        DispatchQueue.main.asyncAfter(deadline: .now() + Updater.firstDelay) { self.checkForUpdates() }
        updateTimer = Timer.scheduledTimer(withTimeInterval: Updater.interval, repeats: true) { _ in
            Task { @MainActor in self.checkForUpdates() }
        }
    }

    /// Asks GitHub for the newest release. Automatic checks only run with the setting on; a check from the menu
    /// (`manual`) always runs and reports the answer to `done`, whatever it is.
    func checkForUpdates(manual: Bool = false, _ done: ((Result<AvailableUpdate?, Error>) -> Void)? = nil) {
        guard manual || autoCheckUpdates else { return }
        Task {
            do {
                let u = try await Updater.check()
                self.availableUpdate = u
                if let u, !manual { Updater.notifyOnce(u) }
                done?(.success(u))
            } catch {
                self.log.error("update check failed: \(error.localizedDescription, privacy: .public)")
                done?(.failure(error))
            }
        }
    }

    /// Downloads, checks and installs the available update, then quits so the helper can swap the app.
    func installUpdate(_ failed: @escaping (Error) -> Void) {
        guard let u = availableUpdate, !updating else { return }
        updating = true
        Task {
            do {
                try await Updater.install(u)
                NSApp.terminate(nil)
            } catch {
                self.updating = false
                failed(error)
            }
        }
    }

    private func runAutoRemove() {
        guard autoRemoveEnabled, folder == .enabled else { return }
        AutoRemove.sweep(days: autoRemoveDays) { _, _ in }
    }

    /// Status is polled only while the window is open. With it closed, the status is read when the menu bar
    /// menu opens and after each 5-minute refresh. (Polling with the window closed woke the extension every
    /// 20 seconds: macOS stops it when idle, and each start logged in to Telegram and re-read everything.)
    private func schedulePoll() {
        pollTimer?.invalidate()
        pollTimer = nil
        if windowVisible {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
                Task { @MainActor in self.tick() }
            }
        }
        tick()
    }

    func tick() {
        NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
            let enabled = domains.first { $0.identifier == SD.domainID }.map(\.userEnabled)
            let message = error?.localizedDescription
            Task { @MainActor in
                if let message { self.folder = .failed(message); return }
                guard let enabled else {
                    if case .failed = self.folder { return }
                    self.folder = .checking
                    return
                }
                self.folder = enabled ? .enabled : .needsEnable
                if enabled { self.fetchStatus() } else { self.dropConnection() }
            }
        }
    }

    // MARK: talking to the extension

    private func fetchStatus() {
        withProxy { p in
            p.getStatus { dict in
                Task { @MainActor in self.apply(dict) }
            }
        }
    }

    private func apply(_ d: NSDictionary) {
        auth = AuthState(rawValue: d[StatusKey.state] as? String ?? "") ?? .other
        qrLink = d[StatusKey.qrLink] as? String ?? ""
        codeHint = d[StatusKey.codeHint] as? String ?? ""
        passwordHint = d[StatusKey.passwordHint] as? String ?? ""
        userName = d[StatusKey.userName] as? String ?? ""
        phone = d[StatusKey.phone] as? String ?? ""
        isPremium = d[StatusKey.isPremium] as? Bool ?? false
        itemCount = d[StatusKey.itemCount] as? Int ?? 0
        syncing = d[StatusKey.syncing] as? Bool ?? false
        scanDone = d[StatusKey.scanDone] as? Bool ?? false
        uploadLimited = d[StatusKey.uploadLimited] as? Bool ?? false
        downloadLimited = d[StatusKey.downloadLimited] as? Bool ?? false
        premiumUploadSpeedup = d[StatusKey.premiumUploadSpeedup] as? Int ?? 0
        premiumDownloadSpeedup = d[StatusKey.premiumDownloadSpeedup] as? Int ?? 0
        extensionError = d[StatusKey.lastError] as? String
        if setupComplete {
            UserDefaults.standard.set(true, forKey: "setupDone")
            applyOpenAtLoginDefault()
        }
        // Show a QR code by default once Telegram is waiting for a login.
        if windowVisible, !usePhone, auth == .waitPhone, Date().timeIntervalSince(lastQRRequest) > 10 {
            lastQRRequest = Date()
            run { p, done in p.startQRLogin(reply: done) }
        }
    }

    private func withProxy(_ body: @escaping (LoginServiceProtocol) -> Void) {
        if let proxy { body(proxy); return }
        guard !connecting, let mgr = NSFileProviderManager(for: SD.domain) else { return }
        connecting = true
        mgr.getService(named: SD.loginServiceName, for: .rootContainer) { service, error in
            guard let service else {
                let text = error?.localizedDescription
                Task { @MainActor in
                    self.connecting = false
                    self.connected = false
                    // The extension needs a few seconds to start the first time; don't show an error for that.
                    if Date().timeIntervalSince(self.startedAt) > 20 { self.extensionError = text }
                }
                return
            }
            service.getFileProviderConnection { conn, error in
                let text = error?.localizedDescription
                Task { @MainActor in
                    self.connecting = false
                    guard let conn else { self.extensionError = text; return }
                    conn.remoteObjectInterface = NSXPCInterface(with: LoginServiceProtocol.self)
                    conn.invalidationHandler = { Task { @MainActor in self.dropConnection() } }
                    conn.interruptionHandler = { Task { @MainActor in self.dropConnection() } }
                    conn.resume()
                    let p = conn.remoteObjectProxyWithErrorHandler { _ in
                        Task { @MainActor in self.dropConnection() }
                    } as? LoginServiceProtocol
                    self.connection = conn
                    self.proxy = p
                    self.connected = p != nil
                    if let p { body(p) }
                }
            }
        }
    }

    private func dropConnection() {
        connection?.invalidationHandler = nil
        connection?.interruptionHandler = nil
        connection?.invalidate()
        connection = nil
        proxy = nil
        connected = false
    }

    /// Runs one login step and shows its error, if any.
    private func run(_ op: @escaping (LoginServiceProtocol, @escaping (String?) -> Void) -> Void) {
        busy = true
        actionError = nil
        guard connected || folder == .enabled else {
            busy = false
            actionError = "Turn on the folder first."
            return
        }
        withProxy { p in
            op(p) { err in
                Task { @MainActor in
                    self.busy = false
                    self.actionError = err
                    self.fetchStatus()
                }
            }
        }
        // If the extension can't be reached, don't spin forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            if self.busy { self.busy = false }
        }
    }

    // MARK: actions

    func showQR() {
        usePhone = false
        actionError = nil
        lastQRRequest = Date()
        run { p, done in p.startQRLogin(reply: done) }
    }

    func submitPhone(_ phone: String) { run { p, done in p.submitPhone(phone, reply: done) } }
    func submitCode(_ code: String) { run { p, done in p.submitCode(code, reply: done) } }
    func submitPassword(_ password: String) { run { p, done in p.submitPassword(password, reply: done) } }

    func logOut() {
        run { p, done in p.logOut(reply: done) }
        usePhone = false
        UserDefaults.standard.set(false, forKey: "setupDone")
    }

    /// Asks the extension to re-read Saved Messages, then reads the status again. Needs only the folder to be
    /// on: the login state the app last saw may be out of date, and the extension skips the re-read itself
    /// when it isn't logged in.
    func refreshNow() {
        guard folder == .enabled else { tick(); return }
        withProxy { p in
            p.refresh { _ in Task { @MainActor in self.fetchStatus() } }
        }
        NSFileProviderManager(for: SD.domain)?.signalEnumerator(for: .workingSet) { _ in }
    }

    /// A plain sentence when Telegram is slowing transfers for this account, else nil.
    var speedLimitText: String? {
        guard !isPremium, uploadLimited || downloadLimited else { return nil }
        let what = uploadLimited && downloadLimited ? "uploads and downloads" : (uploadLimited ? "uploads" : "downloads")
        let factor = uploadLimited ? premiumUploadSpeedup : premiumDownloadSpeedup
        let premium = factor > 1 ? " Telegram says Premium makes them about \(factor) times faster." : ""
        return "Telegram is slowing \(what) for accounts without Telegram Premium.\(premium)"
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func openFolder() {
        NSFileProviderManager(for: SD.domain)?.getUserVisibleURL(for: .rootContainer) { url, error in
            Task { @MainActor in
                if let url { NSWorkspace.shared.open(url) } else { self.actionError = error?.localizedDescription }
            }
        }
    }

    /// For uninstalling: logs out (if logged in), removes the Finder folder and its local copies, then quits.
    func removeFolderAndQuit() {
        let finish = {
            NSFileProviderManager.remove(SD.domain, mode: .removeAll) { _, error in
                Task { @MainActor in
                    if let error { self.log.error("remove domain: \(error.localizedDescription, privacy: .public)") }
                    try? SMAppService.mainApp.unregister()
                    UserDefaults.standard.removeObject(forKey: "setupDone")
                    UserDefaults.standard.removeObject(forKey: Self.loginDefaultKey)
                    NSApp.terminate(nil)
                }
            }
        }
        guard auth == .ready, let proxy else { finish(); return }
        var done = false
        proxy.logOut { _ in Task { @MainActor in if !done { done = true; finish() } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if !done { done = true; finish() } }
    }

    private static let loginDefaultKey = "openAtLoginDefaultApplied"

    /// Open-at-login is on by default: switched on once, the first time setup is finished. After that it's
    /// the person's choice (in this window or System Settings); SavedDrive never turns it back on by itself.
    private func applyOpenAtLoginDefault() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: Self.loginDefaultKey) else { return }
        d.set(true, forKey: Self.loginDefaultKey)
        if SMAppService.mainApp.status != .enabled {
            do { try SMAppService.mainApp.register() } catch {
                log.error("open at login: \(error.localizedDescription, privacy: .public)")
            }
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setOpenAtLogin(_ on: Bool) {
        UserDefaults.standard.set(true, forKey: Self.loginDefaultKey)   // an explicit choice wins over the default
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            actionError = "Couldn't change the login setting: \(error.localizedDescription)"
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}
