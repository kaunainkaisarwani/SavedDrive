import Foundation
import FileProvider
import UniformTypeIdentifiers
import os

/// The heart of the extension: owns the Telegram session, keeps the folder index in step with
/// Saved Messages, and carries out what Finder asks for. All state lives on `q`.
final class Engine {
    static let shared = Engine()

    private let log = Logger(subsystem: SD.logSubsystem, category: "engine")
    let q = DispatchQueue(label: "io.github.saveddrive.engine")

    private var td: TDClient!
    private var started = false
    private var manager: NSFileProviderManager?
    private var container: URL!
    private var uploadsDir: URL { container.appendingPathComponent("uploads", isDirectory: true) }
    private var indexURL: URL { container.appendingPathComponent("index.json") }
    /// "<account id> <unix time>" of the last complete scan, so a restart soon after doesn't scan again.
    private var lastScanURL: URL { container.appendingPathComponent("last-scan") }
    /// macOS stops an idle extension and starts it again on the next request; skip the startup scan
    /// when the saved index is this fresh. Changes made elsewhere still arrive with the 5-minute refresh.
    private static let startupScanSkip: TimeInterval = 120

    // MARK: login state
    private var auth: AuthState = .starting
    private var qrLink = ""
    private var codeHint = ""
    private var passwordHint = ""
    private var lastError: String?
    private var wantQR = false
    private var pendingPhone: (phone: String, reply: (String?) -> Void)?
    private var restartingForPhone = false
    private var wasLoggingOut = false
    private struct Me { var id: Int64; var name: String; var phone: String; var premium: Bool }
    private var me: Me?

    // MARK: index state
    private var index: DriveIndex?
    private var indexFromDisk = false
    private var scanDone = false
    private var scanning = false
    private var scanCallbacks: [() -> Void] = []
    private var lastScan: Date?
    private var recent: [Int64: Date] = [:]          // items we changed lately (server search may lag)
    private var waiters: [Int: () -> Void] = [:]
    private var waiterCounter = 0
    private var savePending = false
    private var signalPending = false
    private var refetchPending: Set<Int64> = []

    // MARK: sending and transfers
    private var sendWaiters: [Int64: (Result<JSON, Error>) -> Void] = [:]
    private var earlySends: [Int64: Result<JSON, Error>] = [:]
    private var fileWatchers: [Int: (JSON) -> Void] = [:]
    private var pathWatchers: [String: (JSON) -> Void] = [:]
    private var activeTransfers = 0
    // Telegram slows transfers for accounts without Premium and says so.
    private var uploadLimitedAt: Date?
    private var downloadLimitedAt: Date?
    private var premiumUploadSpeedup = 0
    private var premiumDownloadSpeedup = 0

    // MARK: - start

    func attach(domain: NSFileProviderDomain) {
        q.async {
            self.manager = NSFileProviderManager(for: domain)
            self.startIfNeeded()
        }
    }

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        let fm = FileManager.default
        // The extension's own sandbox folder. (Not the app-group folder: macOS only lets apps signed with a
        // paid developer account write there, and the app never needs this data: it asks the extension.)
        container = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SavedDrive", isDirectory: true)
        try? fm.createDirectory(at: container.appendingPathComponent("td/db"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: container.appendingPathComponent("td/files"), withIntermediateDirectories: true)
        // Uploads left from a process that was stopped can't finish: remove them, so TDLib's automatic
        // resend fails instead of creating duplicates (Finder sends the file again itself).
        try? fm.removeItem(at: uploadsDir)
        try? fm.createDirectory(at: uploadsDir, withIntermediateDirectories: true)

        if let idx = DriveIndex.load(from: indexURL) {
            index = idx
            indexFromDisk = idx.accountId != 0
        }
        td = TDClient(logFile: container.appendingPathComponent("td/tdlib.log"))
        td.onUpdate = { [weak self] u, from in self?.q.async { self?.handle(u, from: from) } }
        td.open()
        log.info("engine started")
    }

    // MARK: - waiting until the state is known

    private var loggedOutStates: Set<AuthState> { [.waitPhone, .waitQR, .waitCode, .waitPassword, .waitEmail, .waitRegistration, .other] }

    private var isSettled: Bool {
        switch auth {
        case .starting, .loggingOut, .closed: return false
        case .ready: return me != nil && index != nil && (indexFromDisk || scanDone)
        default: return true
        }
    }

    /// Runs `body` once login state and the index are known, or after `timeout` seconds at the latest.
    private func whenSettled(timeout: Double = 25, _ body: @escaping () -> Void) {
        if isSettled { body(); return }
        waiterCounter += 1
        let id = waiterCounter
        waiters[id] = body
        q.asyncAfter(deadline: .now() + timeout) { [weak self] in
            if let w = self?.waiters.removeValue(forKey: id) { w() }
        }
    }

    private func fireWaitersIfSettled() {
        guard isSettled, !waiters.isEmpty else { return }
        let all = waiters.values
        waiters.removeAll()
        all.forEach { $0() }
    }

    private func notReadyError() -> Error {
        loggedOutStates.contains(auth) ? NSFileProviderError(.notAuthenticated) : NSFileProviderError(.serverUnreachable)
    }

    // MARK: - updates from Telegram

    private func handle(_ u: JSON, from: Int32) {
        if from != td.currentClientId { return }   // a closed client
        switch u.type {
        case "updateAuthorizationState":
            handleAuth(u.obj("authorization_state") ?? [:])
        case "updateNewMessage":
            if let m = u.obj("message"), let item = parseItem(m), let index {
                if index.upsert(item) { changed() }
            }
        case "updateMessageSendSucceeded":
            guard let m = u.obj("message") else { return }
            let old = u.int64("old_message_id")
            if let item = parseItem(m), let index {
                recent[item.id] = Date()
                if index.upsert(item) { changed() }
            }
            resolveSend(old, .success(m))
        case "updateMessageSendFailed":
            guard let m = u.obj("message") else { return }
            let old = u.int64("old_message_id")
            let err = TDError(u.obj("error") ?? [:])
            log.error("send failed: \(err.description, privacy: .public)")
            // A failed message stays in the chat as a local leftover: remove it.
            td.send(["@type": "deleteMessages", "chat_id": m.int64("chat_id"), "message_ids": [m.int64("id")], "revoke": true])
            resolveSend(old, .failure(Self.fpError(err)))
        case "updateMessageContent", "updateMessageEdited":
            if u.int64("chat_id") == me?.id { refetch(u.int64("message_id")) }
        case "updateDeleteMessages":
            guard u.int64("chat_id") == me?.id, u.bool("is_permanent"), !u.bool("from_cache"), let index else { return }
            var any = false
            for id in (u["message_ids"] as? [NSNumber] ?? []).map(\.int64Value) where index.remove(id) { any = true }
            if any { changed() }
        case "updateFile":
            guard let f = u.obj("file") else { return }
            if let w = fileWatchers[f.int("id")] { w(f) }
            if let path = f.obj("local")?.str("path"), !path.isEmpty, let w = pathWatchers[path] { w(f) }
        case "updateUser":
            if let user = u.obj("user"), user.int64("id") == me?.id { me = Self.makeMe(user) }
        case "updateSpeedLimitNotification":
            let upload = u.bool("is_upload")
            log.info("Telegram limited \(upload ? "upload" : "download", privacy: .public) speed (account without Premium)")
            if upload { uploadLimitedAt = Date() } else { downloadLimitedAt = Date() }
        case "updateOption":
            let value = Int(u.obj("value")?.int64("value") ?? 0)
            switch u.str("name") {
            case "premium_upload_speedup": premiumUploadSpeedup = value
            case "premium_download_speedup": premiumDownloadSpeedup = value
            default: break
            }
        default:
            break
        }
    }

    private func resolveSend(_ tempId: Int64, _ result: Result<JSON, Error>) {
        if let w = sendWaiters.removeValue(forKey: tempId) { w(result) } else { earlySends[tempId] = result }
    }

    /// Waits for a message we sent to reach the server.
    private func waitSent(_ message: JSON, _ done: @escaping (Result<JSON, Error>) -> Void) {
        let ss = message["sending_state"]
        if ss == nil || ss is NSNull { done(.success(message)); return }
        let id = message.int64("id")
        if let early = earlySends.removeValue(forKey: id) { done(early) } else { sendWaiters[id] = done }
    }

    // MARK: - login

    private func handleAuth(_ state: JSON) {
        log.info("auth state \(state.type, privacy: .public)")
        switch state.type {
        case "authorizationStateWaitTdlibParameters":
            auth = .starting
            sendParameters()
        case "authorizationStateWaitPhoneNumber":
            auth = .waitPhone
            becameLoggedOut()
            if let p = pendingPhone {
                pendingPhone = nil
                doSubmitPhone(p.phone, p.reply)
            } else if wantQR {
                requestQR(nil)
            }
        case "authorizationStateWaitOtherDeviceConfirmation":
            auth = .waitQR
            qrLink = state.str("link")
            becameLoggedOut()
        case "authorizationStateWaitCode":
            auth = .waitCode
            codeHint = Self.describeCode(state.obj("code_info") ?? [:])
        case "authorizationStateWaitPassword":
            auth = .waitPassword
            passwordHint = state.str("password_hint")
        case "authorizationStateWaitEmailAddress", "authorizationStateWaitEmailCode":
            auth = .waitEmail
        case "authorizationStateWaitRegistration":
            auth = .waitRegistration
        case "authorizationStateWaitPremiumPurchase":
            auth = .other
            lastError = "Telegram wants Telegram Premium to send a login code to this number. Log in with the QR code instead."
        case "authorizationStateReady":
            auth = .ready
            lastError = nil
            qrLink = ""
            onLoggedIn()
        case "authorizationStateLoggingOut":
            auth = .loggingOut
            wasLoggingOut = true
        case "authorizationStateClosing":
            auth = .closed
        case "authorizationStateClosed":
            auth = .closed
            me = nil
            scanDone = false
            if wasLoggingOut { wasLoggingOut = false; becameLoggedOut() }
            restartingForPhone = false
            td.open()   // a new client starts at WaitTdlibParameters
        default:
            auth = .other
        }
        fireWaitersIfSettled()
    }

    private func sendParameters() {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        td.call(["@type": "setTdlibParameters",
                 "use_test_dc": Secrets.useTestDC,
                 "database_directory": container.appendingPathComponent("td/db").path,
                 "files_directory": container.appendingPathComponent("td/files").path,
                 "database_encryption_key": "",
                 "use_file_database": true,
                 "use_chat_info_database": true,
                 "use_message_database": true,
                 "use_secret_chats": false,
                 "api_id": Secrets.apiId,
                 "api_hash": Secrets.apiHash,
                 "system_language_code": Locale.current.language.languageCode?.identifier ?? "en",
                 "device_model": "Mac",
                 "system_version": "macOS \(os.majorVersion).\(os.minorVersion)",
                 "application_version": version]) { [weak self] r in
            if case .failure(let e) = r {
                self?.log.error("setTdlibParameters failed: \(e.description, privacy: .public)")
                self?.q.async { self?.lastError = TD.friendly(e) }
            }
        }
    }

    /// Clears everything that belonged to an account, so Finder drops the local copies too.
    private func becameLoggedOut() {
        me = nil
        guard let idx = index else { index = DriveIndex(accountId: 0); return }
        if idx.accountId != 0 || idx.count > 0 {
            log.info("logged out: clearing the index")
            idx.reset(accountId: 0)
            indexFromDisk = false
            scanDone = false
            try? FileManager.default.removeItem(at: indexURL)
            try? FileManager.default.removeItem(at: lastScanURL)
            signalSoon()
        }
    }

    private func onLoggedIn() {
        td.call(["@type": "getMe"]) { [weak self] r in
            self?.q.async {
                guard let self else { return }
                switch r {
                case .success(let user):
                    let m = Self.makeMe(user)
                    self.me = m
                    var scanNow = true
                    if let idx = self.index, idx.accountId == m.id {
                        // same account as before: serve the saved index right away, then rescan,
                        // unless the last scan was moments ago (macOS restarts idle extensions often)
                        if self.indexFromDisk, let at = self.savedScanTime(account: m.id),
                           Date().timeIntervalSince(at) < Self.startupScanSkip {
                            scanNow = false
                            self.lastScan = at
                            self.scanDone = true
                            self.log.info("startup scan skipped: last scan \(Int(Date().timeIntervalSince(at)), privacy: .public) s ago")
                            self.signalSoon()
                        }
                    } else {
                        if let idx = self.index { idx.reset(accountId: m.id) } else { self.index = DriveIndex(accountId: m.id) }
                        self.indexFromDisk = false
                        self.scanDone = false
                    }
                    self.td.call(["@type": "createPrivateChat", "user_id": m.id, "force": false]) { _ in
                        if scanNow { self.q.async { self.fullScan() } }
                    }
                    self.fireWaitersIfSettled()
                case .failure(let e):
                    self.log.error("getMe failed: \(e.description, privacy: .public)")
                    self.q.asyncAfter(deadline: .now() + 5) { if self.auth == .ready && self.me == nil { self.onLoggedIn() } }
                }
            }
        }
    }

    private static func makeMe(_ user: JSON) -> Me {
        let name = [user.str("first_name"), user.str("last_name")].filter { !$0.isEmpty }.joined(separator: " ")
        return Me(id: user.int64("id"), name: name, phone: user.str("phone_number"), premium: user.bool("is_premium"))
    }

    private static func describeCode(_ info: JSON) -> String {
        let phone = info.str("phone_number")
        switch info.obj("type")?.type ?? "" {
        case "authenticationCodeTypeTelegramMessage":
            return "Telegram sent the code to your Telegram app on your phone or another device. Look for a message from Telegram."
        case "authenticationCodeTypeSms", "authenticationCodeTypeSmsWord", "authenticationCodeTypeSmsPhrase":
            return "Telegram sent the code by SMS to +\(phone)."
        case "authenticationCodeTypeCall":
            return "Telegram is calling +\(phone) to tell you the code."
        case "authenticationCodeTypeFragment":
            return "Get the code on fragment.com."
        default:
            return "Enter the code Telegram sent you."
        }
    }

    private func requestQR(_ reply: ((String?) -> Void)?) {
        td.call(["@type": "requestQrCodeAuthentication", "other_user_ids": [] as [Any]]) { [weak self] r in
            self?.q.async {
                switch r {
                case .success: reply?(nil)
                case .failure(let e):
                    self?.log.error("QR login request failed: \(e.description, privacy: .public)")
                    self?.lastError = TD.friendly(e)
                    reply?(TD.friendly(e))
                }
            }
        }
    }

    private func doSubmitPhone(_ phone: String, _ reply: @escaping (String?) -> Void) {
        td.call(["@type": "setAuthenticationPhoneNumber", "phone_number": phone]) { [weak self] r in
            switch r {
            case .success: reply(nil)
            case .failure(let e):
                self?.log.error("phone login failed: \(e.description, privacy: .public)")
                reply(TD.friendly(e))
            }
        }
    }

    // Called by the login service (the app).

    func status() -> NSDictionary { q.sync { statusDict() } }

    /// The status once the login state and the index are known (10 s at most). A status request is often
    /// what starts the extension, and an answer of "starting" would leave the app with a wrong picture.
    func settledStatus(_ reply: @escaping (NSDictionary) -> Void) {
        q.async { self.whenSettled(timeout: 10) { reply(self.statusDict()) } }
    }

    /// Runs on `q`.
    private func statusDict() -> NSDictionary {
        do {
            var d: [String: Any] = [StatusKey.state: auth.rawValue,
                                    StatusKey.itemCount: index?.count ?? 0,
                                    StatusKey.syncing: activeTransfers > 0,
                                    StatusKey.scanDone: scanDone]
            if auth == .waitQR { d[StatusKey.qrLink] = qrLink }
            if auth == .waitCode { d[StatusKey.codeHint] = codeHint }
            if auth == .waitPassword { d[StatusKey.passwordHint] = passwordHint }
            if let me {
                d[StatusKey.userName] = me.name
                d[StatusKey.phone] = me.phone
                d[StatusKey.isPremium] = me.premium
            }
            if let lastError { d[StatusKey.lastError] = lastError }
            let hourAgo = Date().addingTimeInterval(-3600)
            d[StatusKey.uploadLimited] = (uploadLimitedAt ?? .distantPast) > hourAgo
            d[StatusKey.downloadLimited] = (downloadLimitedAt ?? .distantPast) > hourAgo
            d[StatusKey.premiumUploadSpeedup] = premiumUploadSpeedup
            d[StatusKey.premiumDownloadSpeedup] = premiumDownloadSpeedup
            return d as NSDictionary
        }
    }

    func startQRLogin(_ reply: @escaping (String?) -> Void) {
        q.async {
            self.wantQR = true
            self.lastError = nil
            switch self.auth {
            case .waitQR, .ready, .starting, .loggingOut, .closed: reply(nil)
            default: self.requestQR(reply)
            }
        }
    }

    func submitPhone(_ phone: String, _ reply: @escaping (String?) -> Void) {
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        q.async {
            self.wantQR = false
            self.lastError = nil
            if self.auth == .waitQR {
                // TDLib won't take a phone number while a QR login is pending, and it remembers that
                // QR login across a restart. Nobody is logged in yet, so wipe the unfinished session;
                // the fresh client starts at WaitPhoneNumber, where the number is sent.
                self.log.info("switching from QR to phone login")
                self.pendingPhone = (digits, reply)
                self.restartingForPhone = true
                self.td.send(["@type": "destroy"])
            } else {
                self.doSubmitPhone(digits, reply)
            }
        }
    }

    func submitCode(_ code: String, _ reply: @escaping (String?) -> Void) {
        let digits = code.filter { !$0.isWhitespace }
        td.call(["@type": "checkAuthenticationCode", "code": digits]) { [weak self] r in
            if case .failure(let e) = r { self?.log.error("code check failed: \(e.description, privacy: .public)") }
            switch r { case .success: reply(nil); case .failure(let e): reply(TD.friendly(e)) }
        }
    }

    func submitPassword(_ password: String, _ reply: @escaping (String?) -> Void) {
        td.call(["@type": "checkAuthenticationPassword", "password": password]) { [weak self] r in
            if case .failure(let e) = r { self?.log.error("password check failed: \(e.description, privacy: .public)") }
            switch r { case .success: reply(nil); case .failure(let e): reply(TD.friendly(e)) }
        }
    }

    func logOut(_ reply: @escaping (String?) -> Void) {
        q.async {
            self.wantQR = false
            self.td.call(["@type": "logOut"]) { r in
                switch r { case .success: reply(nil); case .failure(let e): reply(TD.friendly(e)) }
            }
        }
    }

    func refresh(_ reply: @escaping (String?) -> Void) {
        q.async {
            guard self.auth == .ready else { reply(nil); return }
            self.fullScan { reply(nil) }
        }
    }

    // MARK: - reading Saved Messages

    /// Turns a message into an item, or nil when it isn't a SavedDrive file or folder.
    private func parseItem(_ m: JSON) -> DriveItem? {
        guard let me, m.int64("chat_id") == me.id else { return nil }
        let ss = m["sending_state"]
        guard ss == nil || ss is NSNull else { return nil }
        let content = m.obj("content") ?? [:]
        let id = m.int64("id")
        switch content.type {
        case "messageText":
            let text = content.obj("text")?.str("text") ?? ""
            guard text.hasPrefix(DriveFormat.folderPrefix) else { return nil }
            let name: String, parent: Int64
            if let p = DriveFormat.parse(text) { name = p.name; parent = p.parent }
            else if let p = DriveFormat.parseLoose(text), let n = p.name {
                name = DriveFormat.cleanName(n.hasPrefix(DriveFormat.folderPrefix) ? String(n.dropFirst(DriveFormat.folderPrefix.count)) : n)
                parent = p.parent
            } else { return nil }
            return DriveItem(id: id, rawParent: parent, name: name, isFolder: true, size: 0,
                             date: m.int64("date"), editDate: m.int64("edit_date"), contentKey: "", mimeType: "")
        default:
            guard let media = Self.media(content) else { return nil }
            let caption = content.obj("caption")?.str("text") ?? ""
            let name: String, parent: Int64
            if let p = DriveFormat.parse(caption) { name = p.name; parent = p.parent }
            else if let p = DriveFormat.parseLoose(caption) {
                let fallback = DriveFormat.fallbackName(kind: media.kind, date: m.int64("date"), ext: media.ext)
                name = DriveFormat.looseName(caption: p.name, fileName: media.fileName, fallback: fallback)
                parent = p.parent
            } else { return nil }
            let file = media.file
            var key = file.obj("remote")?.str("unique_id") ?? ""
            if key.isEmpty { key = "\(id):\(m.int64("edit_date"))" }
            return DriveItem(id: id, rawParent: parent, name: name, isFolder: false,
                             size: max(file.int64("size"), file.int64("expected_size")),
                             date: m.int64("date"), editDate: m.int64("edit_date"),
                             contentKey: key, mimeType: media.mime)
        }
    }

    /// The file inside a document, photo, video or audio message, with the name and type its sender gave it
    /// (empty for photos), and the kind and extension for a made-up name. Nil for any other message.
    private static func media(_ content: JSON) -> (file: JSON, fileName: String, mime: String, kind: String, ext: String)? {
        switch content.type {
        case "messageDocument":
            guard let d = content.obj("document"), let f = d.obj("document") else { return nil }
            return (f, d.str("file_name"), d.str("mime_type"), "File", "bin")
        case "messagePhoto":
            // the biggest of the sizes Telegram keeps
            let sizes = content.obj("photo")?.arr("sizes") ?? []
            guard let best = sizes.max(by: { $0.int("width") * $0.int("height") < $1.int("width") * $1.int("height") }),
                  let f = best.obj("photo") else { return nil }
            return (f, "", "image/jpeg", "Photo", "jpg")
        case "messageVideo":
            guard let v = content.obj("video"), let f = v.obj("video") else { return nil }
            let mime = v.str("mime_type")
            return (f, v.str("file_name"), mime.isEmpty ? "video/mp4" : mime, "Video", "mp4")
        case "messageAudio":
            guard let a = content.obj("audio"), let f = a.obj("audio") else { return nil }
            let mime = a.str("mime_type")
            return (f, a.str("file_name"), mime.isEmpty ? "audio/mpeg" : mime, "Audio", "mp3")
        default:
            return nil
        }
    }

    /// Reads every SavedDrive message from Saved Messages and brings the index in line with it.
    private func fullScan(_ done: (() -> Void)? = nil) {
        guard auth == .ready, let me, let index else { done?(); return }
        if let done { scanCallbacks.append(done) }
        if scanning { return }
        scanning = true
        let accountAtStart = me.id
        var found: [DriveItem] = []

        func finish(ok: Bool) {
            scanning = false
            if ok, self.me?.id == accountAtStart {
                let cutoff = Date().addingTimeInterval(-15 * 60)
                recent = recent.filter { $0.value > cutoff }
                var protected = Set(recent.keys)
                for it in index.allItems where Double(it.date) > cutoff.timeIntervalSince1970 { protected.insert(it.id) }
                if index.applyFullScan(found, protected: protected) { changed() }
                // After the first scan of each run, ask Finder to check in, so it also notices a new anchor
                // format after an update.
                if !scanDone { signalSoon() }
                scanDone = true
                lastScan = Date()
                saveIndexNow()
                try? Data("\(accountAtStart) \(Date().timeIntervalSince1970)".utf8).write(to: lastScanURL, options: .atomic)
                log.info("scan done: \(found.count, privacy: .public) items")
                fireWaitersIfSettled()
            } else if !scanDone {
                q.asyncAfter(deadline: .now() + 15) { [weak self] in self?.fullScan() }
            }
            let cbs = scanCallbacks
            scanCallbacks.removeAll()
            cbs.forEach { $0() }
        }

        func page(_ from: Int64) {
            td.call(["@type": "searchChatMessages", "chat_id": me.id, "query": DriveFormat.tag,
                     "from_message_id": from, "offset": 0, "limit": 100]) { [weak self] r in
                self?.q.async {
                    guard let self else { return }
                    switch r {
                    case .failure(let e):
                        self.log.error("scan failed: \(e.description, privacy: .public)")
                        finish(ok: false)
                    case .success(let res):
                        let msgs = res.arr("messages")
                        for m in msgs { if let it = self.parseItem(m) { found.append(it) } }
                        let next = res.int64("next_from_message_id")
                        if next != 0 && !msgs.isEmpty { page(next) } else { finish(ok: true) }
                    }
                }
            }
        }
        page(0)
    }

    private func maybeRescan() {
        guard auth == .ready, !scanning else { return }
        if let lastScan, Date().timeIntervalSince(lastScan) < 120 { return }
        fullScan()
    }

    /// Re-reads one message after it was edited, and updates or removes its item.
    private func refetch(_ id: Int64) {
        guard !refetchPending.contains(id) else { return }
        refetchPending.insert(id)
        q.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, let me = self.me else { return }
            self.td.call(["@type": "getMessage", "chat_id": me.id, "message_id": id]) { r in
                self.q.async {
                    self.refetchPending.remove(id)
                    guard let index = self.index else { return }
                    var didChange = false
                    switch r {
                    case .success(let m):
                        if let item = self.parseItem(m) { didChange = index.upsert(item) }
                        else if m["sending_state"] == nil || m["sending_state"] is NSNull { didChange = index.remove(id) }
                    case .failure(let e):
                        if e.code == 404 || e.message.contains("not found") { didChange = index.remove(id) }
                    }
                    if didChange { self.changed() }
                }
            }
        }
    }

    private func changed() {
        if !savePending {
            savePending = true
            q.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.savePending = false
                guard let idx = self.index, idx.accountId != 0 else { return }
                do { try idx.save(to: self.indexURL) } catch { self.log.error("index save failed: \(error.localizedDescription, privacy: .public)") }
            }
        }
        signalSoon()
    }

    /// Saves the index straight away (after a scan, so the saved copy matches the recorded scan time).
    private func saveIndexNow() {
        guard let idx = index, idx.accountId != 0 else { return }
        do { try idx.save(to: indexURL) } catch { log.error("index save failed: \(error.localizedDescription, privacy: .public)") }
    }

    private func savedScanTime(account: Int64) -> Date? {
        guard let text = try? String(contentsOf: lastScanURL, encoding: .utf8) else { return nil }
        let parts = text.split(separator: " ")
        guard parts.count == 2, Int64(parts[0]) == account, let t = Double(parts[1]) else { return nil }
        let at = Date(timeIntervalSince1970: t)
        return at <= Date() ? at : nil
    }

    private func signalSoon() {
        guard !signalPending else { return }
        signalPending = true
        q.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.signalPending = false
            self.manager?.signalEnumerator(for: .workingSet) { _ in }
        }
    }

    // MARK: - identifiers and errors

    static func ident(_ id: Int64) -> NSFileProviderItemIdentifier { NSFileProviderItemIdentifier("m\(id)") }

    static func messageId(_ ident: NSFileProviderItemIdentifier) -> Int64? {
        let s = ident.rawValue
        guard s.hasPrefix("m") else { return nil }
        return Int64(s.dropFirst())
    }

    /// 0 for the top of the folder, nil when the identifier can't be a parent here.
    static func parentId(_ ident: NSFileProviderItemIdentifier) -> Int64? {
        if ident == .rootContainer { return 0 }
        return messageId(ident)
    }

    static func fpError(_ e: TDError) -> Error {
        let m = e.message
        if e.code == 401 { return NSFileProviderError(.notAuthenticated) }
        if e.code == 429 || m.hasPrefix("FLOOD_WAIT") || e.code >= 500 { return NSFileProviderError(.serverUnreachable) }
        if m.contains("not found") || m == "MESSAGE_ID_INVALID" { return NSFileProviderError(.noSuchItem) }
        return NSError(domain: "SavedDrive", code: e.code,
                       userInfo: [NSLocalizedDescriptionKey: "Telegram: \(m)"])
    }

    private static func failure(_ text: String) -> NSError {
        NSError(domain: "SavedDrive", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private func fpItem(_ it: DriveItem) -> FPItem {
        FPItem(it, parent: index?.effectiveParent(of: it.id) ?? 0)
    }

    /// The POSIX file name for a Finder name (Finder shows ":" as "/").
    private static func posixName(_ name: String) -> String { name.replacingOccurrences(of: "/", with: ":") }

    // MARK: - Finder: reading

    func item(_ identifier: NSFileProviderItemIdentifier, _ done: @escaping (NSFileProviderItem?, Error?) -> Void) {
        if identifier == .rootContainer { done(RootItem(), nil); return }
        q.async {
            self.whenSettled {
                guard self.auth == .ready, let index = self.index else { done(nil, self.notReadyError()); return }
                guard let id = Self.messageId(identifier), let it = index.item(id) else {
                    done(nil, NSError.fileProviderErrorForNonExistentItem(withIdentifier: identifier)); return
                }
                done(self.fpItem(it), nil)
            }
        }
    }

    func list(_ container: NSFileProviderItemIdentifier, _ done: @escaping (Result<[NSFileProviderItem], Error>) -> Void) {
        q.async {
            self.whenSettled {
                if container == .trashContainer { done(.success([])); return }
                if container == .workingSet && self.loggedOutStates.contains(self.auth) { done(.success([])); return }
                guard self.auth == .ready, let index = self.index else { done(.failure(self.notReadyError())); return }
                self.maybeRescan()
                if container == .workingSet {
                    done(.success(index.allItems.map { self.fpItem($0) }))
                    return
                }
                guard let pid = Self.parentId(container), index.isFolder(pid) else {
                    done(.failure(NSError.fileProviderErrorForNonExistentItem(withIdentifier: container))); return
                }
                done(.success(index.children(of: pid).map { FPItem($0, parent: pid) }))
            }
        }
    }

    struct Changes { var updated: [NSFileProviderItem]; var deleted: [NSFileProviderItemIdentifier]; var anchor: Data }

    func changes(_ container: NSFileProviderItemIdentifier, since anchor: Data, _ done: @escaping (Result<Changes, Error>) -> Void) {
        q.async {
            self.whenSettled {
                guard let index = self.index else { done(.failure(self.notReadyError())); return }
                self.maybeRescan()
                guard let g = index.gen(fromAnchor: anchor), let ch = index.changes(since: g) else {
                    done(.failure(NSFileProviderError(.syncAnchorExpired))); return
                }
                var updated = ch.updated
                if container != .workingSet, let pid = Self.parentId(container) {
                    updated = updated.filter { index.effectiveParent(of: $0.id) == pid }
                }
                done(.success(Changes(updated: updated.map { self.fpItem($0) },
                                      deleted: ch.deleted.map { Self.ident($0) },
                                      anchor: index.anchor)))
            }
        }
    }

    func currentAnchor(_ done: @escaping (Data) -> Void) {
        q.async {
            self.whenSettled { done(self.index?.anchor ?? Data("\(DriveIndex.anchorVersion):0:0".utf8)) }
        }
    }

    // MARK: - Finder: download

    func fetch(_ identifier: NSFileProviderItemIdentifier, progress: Progress,
               _ done: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) {
        q.async {
            self.whenSettled {
                guard self.auth == .ready, let me = self.me, let index = self.index else { done(nil, nil, self.notReadyError()); return }
                guard let id = Self.messageId(identifier), let it = index.item(id), !it.isFolder else {
                    done(nil, nil, NSError.fileProviderErrorForNonExistentItem(withIdentifier: identifier)); return
                }
                progress.totalUnitCount = max(it.size, 1)
                self.td.call(["@type": "getMessage", "chat_id": me.id, "message_id": id]) { r in
                    self.q.async {
                        guard case .success(let m) = r, let file = Self.media(m.obj("content") ?? [:])?.file else {
                            done(nil, nil, NSError.fileProviderErrorForNonExistentItem(withIdentifier: identifier)); return
                        }
                        self.download(fileId: file.int("id"), item: it, progress: progress, done)
                    }
                }
            }
        }
    }

    private func download(fileId: Int, item: DriveItem, progress: Progress,
                          _ done: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) {
        var finished = false
        activeTransfers += 1
        let started = Date()
        log.info("download start: \(item.size, privacy: .public) bytes")
        let finish: (Result<String, Error>) -> Void = { [weak self] res in
            guard let self, !finished else { return }
            finished = true
            self.activeTransfers -= 1
            self.fileWatchers.removeValue(forKey: fileId)
            self.log.info("download \(res.isSuccess ? "done" : "failed", privacy: .public) in \(Date().timeIntervalSince(started), format: .fixed(precision: 1), privacy: .public) s")
            switch res {
            case .failure(let e): done(nil, nil, e)
            case .success(let path):
                do {
                    let url = try self.exportDownloaded(path: path, name: item.name)
                    // The system keeps its own copy now; drop TDLib's cached one.
                    self.td.send(["@type": "deleteFile", "file_id": fileId])
                    done(url, self.fpItem(item), nil)
                } catch {
                    done(nil, nil, error)
                }
            }
        }
        progress.cancellationHandler = { [weak self] in
            self?.q.async {
                self?.td.send(["@type": "cancelDownloadFile", "file_id": fileId, "only_if_pending": false])
                finish(.failure(CocoaError(.userCancelled)))
            }
        }
        fileWatchers[fileId] = { f in
            progress.completedUnitCount = f.obj("local")?.int64("downloaded_size") ?? 0
        }
        td.call(["@type": "downloadFile", "file_id": fileId, "priority": 16, "offset": 0, "limit": 0, "synchronous": true]) { [weak self] r in
            self?.q.async {
                switch r {
                case .success(let f):
                    let local = f.obj("local") ?? [:]
                    if local.bool("is_downloading_completed") { finish(.success(local.str("path"))) }
                    else { finish(.failure(NSFileProviderError(.serverUnreachable))) }
                case .failure(let e):
                    finish(.failure(Self.fpError(e)))
                }
            }
        }
    }

    private func exportDownloaded(path: String, name: String) throws -> URL {
        let tmp = (try? manager?.temporaryDirectoryURL()) ?? FileManager.default.temporaryDirectory
        let dest = tmp.appendingPathComponent(UUID().uuidString + "-" + Self.posixName(name))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: dest)   // an APFS clone: no extra space
        return dest
    }

    // MARK: - Finder: upload, rename, move, delete

    typealias ItemReply = (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void

    func create(_ template: NSFileProviderItem, contents: URL?, progress: Progress, _ done: @escaping ItemReply) {
        let asked = Date()
        q.async {
            self.whenSettled {
                let waited = Date().timeIntervalSince(asked)
                if waited > 0.5 { self.log.info("create waited \(waited, format: .fixed(precision: 1), privacy: .public) s for login/index") }
                guard self.auth == .ready, let me = self.me, let index = self.index else { done(nil, [], false, self.notReadyError()); return }
                let type = template.contentType ?? .data
                if DriveFormat.isExcluded(template.filename) || type.conforms(to: .symbolicLink)
                    || (type.conforms(to: .package) && !type.conforms(to: .folder)) {
                    done(nil, [], false, NSFileProviderError(.excludedFromSync)); return
                }
                guard let parent = Self.parentId(template.parentItemIdentifier), index.isFolder(parent) else {
                    done(nil, [], false, NSError.fileProviderErrorForNonExistentItem(withIdentifier: template.parentItemIdentifier)); return
                }
                let name = DriveFormat.cleanName(template.filename)
                if type.conforms(to: .folder) || type == .directory {
                    self.createFolder(name: name, parent: parent, chat: me.id, done)
                } else {
                    guard let contents else { done(nil, [], false, NSFileProviderError(.excludedFromSync)); return }
                    self.upload(contents: contents, name: name, parent: parent, editing: nil, me: me, progress: progress, done)
                }
            }
        }
    }

    private func createFolder(name: String, parent: Int64, chat: Int64, _ done: @escaping ItemReply) {
        let text = DriveFormat.caption(name: name, parent: parent, isFolder: true)
        td.call(["@type": "sendMessage", "chat_id": chat, "input_message_content": TD.textContent(text)]) { [weak self] r in
            self?.q.async {
                guard let self else { return }
                switch r {
                case .failure(let e): done(nil, [], false, Self.fpError(e))
                case .success(let m):
                    self.waitSent(m) { res in
                        switch res {
                        case .failure(let e): done(nil, [], false, e)
                        case .success(let sent):
                            guard let item = self.parseItem(sent) else { done(nil, [], false, Self.failure("Folder message unreadable")); return }
                            self.recent[item.id] = Date()
                            if self.index?.upsert(item) == true { self.changed() }
                            done(self.fpItem(item), [], false, nil)
                        }
                    }
                }
            }
        }
    }

    /// Uploads a file as a new message, or (with `editing`) replaces the file inside an existing message.
    private func upload(contents: URL, name: String, parent: Int64, editing: Int64?, me: Me,
                        progress: Progress, _ done: @escaping ItemReply) {
        let fm = FileManager.default
        let size = ((try? fm.attributesOfItem(atPath: contents.path))?[.size] as? NSNumber)?.int64Value ?? 0
        if size == 0 {
            // Telegram can't store empty files; Finder retries once the file has content.
            done(nil, [], false, NSFileProviderError(.excludedFromSync)); return
        }
        let limit = DriveFormat.maxUploadBytes(premium: me.premium)
        if size > limit {
            // cannotSynchronize: macOS shows the reason and doesn't retry until the file changes. A plain error
            // made it retry for ever with growing gaps, starting the extension each time.
            let text = "This file is larger than Telegram's \(limit / 1024 / 1024) MB limit per file."
            done(nil, [], false, NSError(domain: NSFileProviderErrorDomain, code: NSFileProviderError.Code.cannotSynchronize.rawValue,
                                         userInfo: [NSLocalizedDescriptionKey: text])); return
        }
        let stageDir = uploadsDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staged = stageDir.appendingPathComponent(Self.posixName(name))
        do {
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            try fm.copyItem(at: contents, to: staged)   // an APFS clone; TDLib uses this file name
        } catch {
            done(nil, [], false, error); return
        }
        progress.totalUnitCount = size
        activeTransfers += 1
        var finished = false
        let path = staged.path
        let started = Date()
        var firstByte: Date?
        var allSent: Date?
        log.info("upload start: \(size, privacy: .public) bytes, \(editing == nil ? "new" : "replace", privacy: .public)")
        pathWatchers[path] = { [weak self] f in
            let sent = f.obj("remote")?.int64("uploaded_size") ?? 0
            progress.completedUnitCount = sent
            if sent > 0, firstByte == nil {
                firstByte = Date()
                self?.log.info("upload first bytes after \(firstByte!.timeIntervalSince(started), format: .fixed(precision: 1), privacy: .public) s")
            }
            if sent >= size, allSent == nil {
                allSent = Date()
                self?.log.info("upload all bytes sent after \(allSent!.timeIntervalSince(started), format: .fixed(precision: 1), privacy: .public) s")
            }
        }

        let finish: (Result<JSON, Error>) -> Void = { [weak self] res in
            guard let self, !finished else { return }
            finished = true
            self.activeTransfers -= 1
            self.pathWatchers.removeValue(forKey: path)
            try? fm.removeItem(at: stageDir)
            let secs = Date().timeIntervalSince(started)
            switch res {
            case .failure(let e):
                self.log.error("upload failed after \(secs, format: .fixed(precision: 1), privacy: .public) s: \(e.localizedDescription, privacy: .public)")
                done(nil, [], false, e)
            case .success(let m):
                self.log.info("upload done in \(secs, format: .fixed(precision: 1), privacy: .public) s (\(Double(size) / 1024 / max(secs, 0.001), format: .fixed(precision: 0), privacy: .public) KB/s)")
                guard let item = self.parseItem(m) else { done(nil, [], false, Self.failure("Uploaded message unreadable")); return }
                self.recent[item.id] = Date()
                if self.index?.upsert(item) == true { self.changed() }
                done(self.fpItem(item), [], false, nil)
            }
        }

        let caption = DriveFormat.caption(name: name, parent: parent, isFolder: false)
        let content = TD.documentContent(path: path, caption: caption)
        if let messageId = editing {
            // Returns only after the new file is uploaded and the edit is done on the server.
            td.call(["@type": "editMessageMedia", "chat_id": me.id, "message_id": messageId,
                     "input_message_content": content]) { [weak self] r in
                self?.q.async {
                    switch r {
                    case .success(let m): finish(.success(m))
                    case .failure(let e): finish(.failure(Self.fpError(e)))
                    }
                }
            }
            return
        }
        td.call(["@type": "sendMessage", "chat_id": me.id, "input_message_content": content]) { [weak self] r in
            self?.q.async {
                guard let self else { return }
                switch r {
                case .failure(let e): finish(.failure(Self.fpError(e)))
                case .success(let m):
                    let tempId = m.int64("id")
                    progress.cancellationHandler = { [weak self] in
                        self?.q.async {
                            // Deleting a message that is still sending stops its upload.
                            self?.td.send(["@type": "deleteMessages", "chat_id": me.id, "message_ids": [tempId], "revoke": true])
                            self?.sendWaiters.removeValue(forKey: tempId)
                            finish(.failure(CocoaError(.userCancelled)))
                        }
                    }
                    self.waitSent(m) { res in finish(res) }
                }
            }
        }
    }

    func modify(_ template: NSFileProviderItem, fields: NSFileProviderItemFields, contents: URL?,
                progress: Progress, _ done: @escaping ItemReply) {
        q.async {
            self.whenSettled {
                guard self.auth == .ready, let me = self.me, let index = self.index else { done(nil, [], false, self.notReadyError()); return }
                guard let id = Self.messageId(template.itemIdentifier), let old = index.item(id) else {
                    done(nil, [], false, NSError.fileProviderErrorForNonExistentItem(withIdentifier: template.itemIdentifier)); return
                }
                var name = old.name
                var parent = old.rawParent
                if fields.contains(.filename) { name = DriveFormat.cleanName(template.filename) }
                if fields.contains(.parentItemIdentifier) {
                    guard let p = Self.parentId(template.parentItemIdentifier), index.isFolder(p), p != id else {
                        done(nil, [], false, NSError.fileProviderErrorForNonExistentItem(withIdentifier: template.parentItemIdentifier)); return
                    }
                    parent = p
                }
                if fields.contains(.contents), !old.isFolder, let contents {
                    self.upload(contents: contents, name: name, parent: parent, editing: id, me: me, progress: progress, done)
                    return
                }
                guard name != old.name || parent != old.rawParent else { done(self.fpItem(old), [], false, nil); return }
                let caption = DriveFormat.caption(name: name, parent: parent, isFolder: old.isFolder)
                let request: JSON = old.isFolder
                    ? ["@type": "editMessageText", "chat_id": me.id, "message_id": id, "input_message_content": TD.textContent(caption)]
                    : ["@type": "editMessageCaption", "chat_id": me.id, "message_id": id, "caption": TD.text(caption), "show_caption_above_media": false]
                self.td.call(request) { r in
                    self.q.async {
                        switch r {
                        case .success(let m):
                            guard let item = self.parseItem(m) else { done(nil, [], false, Self.failure("Edited message unreadable")); return }
                            self.recent[item.id] = Date()
                            if index.upsert(item) { self.changed() }
                            done(self.fpItem(item), [], false, nil)
                        case .failure(let e) where e.message == "MESSAGE_NOT_MODIFIED":
                            done(self.fpItem(old), [], false, nil)
                        case .failure(let e):
                            done(nil, [], false, Self.fpError(e))
                        }
                    }
                }
            }
        }
    }

    func delete(_ identifier: NSFileProviderItemIdentifier, recursive: Bool, _ done: @escaping (Error?) -> Void) {
        q.async {
            self.whenSettled {
                guard self.auth == .ready, let me = self.me, let index = self.index else { done(self.notReadyError()); return }
                guard let id = Self.messageId(identifier), let it = index.item(id) else { done(nil); return }   // already gone
                var ids = [id]
                if it.isFolder {
                    let kids = index.descendants(of: id)
                    if !kids.isEmpty && !recursive { done(NSFileProviderError(.directoryNotEmpty)); return }
                    ids = kids + [id]
                }
                self.deleteMessages(ids, chat: me.id) { err in
                    if err == nil {
                        for i in ids { index.remove(i) }
                        self.changed()
                    }
                    done(err)
                }
            }
        }
    }

    private func deleteMessages(_ ids: [Int64], chat: Int64, _ done: @escaping (Error?) -> Void) {
        let batch = Array(ids.prefix(100))
        let rest = Array(ids.dropFirst(100))
        td.call(["@type": "deleteMessages", "chat_id": chat, "message_ids": batch, "revoke": true]) { [weak self] r in
            self?.q.async {
                switch r {
                case .failure(let e): done(Self.fpError(e))
                case .success: if rest.isEmpty { done(nil) } else { self?.deleteMessages(rest, chat: chat, done) }
                }
            }
        }
    }
}

private extension Result {
    var isSuccess: Bool { if case .success = self { return true } else { return false } }
}
