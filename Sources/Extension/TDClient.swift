import Foundation
import os

typealias JSON = [String: Any]

/// A Telegram error from TDLib, for example `PHONE_CODE_INVALID` (code 400).
struct TDError: Error, CustomStringConvertible {
    let code: Int
    let message: String
    init(_ json: JSON) {
        code = json.int("code")
        message = json.str("message")
    }
    init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
    var description: String { "\(code) \(message)" }
}

extension Dictionary where Key == String, Value == Any {
    var type: String { self["@type"] as? String ?? "" }
    func str(_ k: String) -> String { self[k] as? String ?? "" }
    func int(_ k: String) -> Int { (self[k] as? NSNumber)?.intValue ?? 0 }
    func int64(_ k: String) -> Int64 {
        if let n = self[k] as? NSNumber { return n.int64Value }
        if let s = self[k] as? String { return Int64(s) ?? 0 }   // TDLib sends int64 values as strings
        return 0
    }
    func bool(_ k: String) -> Bool { (self[k] as? NSNumber)?.boolValue ?? false }
    func obj(_ k: String) -> JSON? { self[k] as? JSON }
    func arr(_ k: String) -> [JSON] { self[k] as? [JSON] ?? [] }
}

/// One TDLib client. Responses come back through callbacks, updates through `onUpdate`.
/// Both run on TDLib's receive thread: hop to your own queue before touching state.
final class TDClient {
    private let log = Logger(subsystem: SD.logSubsystem, category: "td")
    private let lock = NSLock()
    private var clientId: Int32 = 0
    private var pending: [String: (JSON) -> Void] = [:]
    private var counter = 0
    private var started = false

    /// Called for every update (and for responses nobody waits for). The Int32 is the client the update came from.
    var onUpdate: ((JSON, Int32) -> Void)?

    var currentClientId: Int32 { lock.lock(); defer { lock.unlock() }; return clientId }

    init(logFile: URL?) {
        _ = Self.execute(["@type": "setLogVerbosityLevel", "new_verbosity_level": 1])
        if let logFile {
            _ = Self.execute(["@type": "setLogStream",
                              "log_stream": ["@type": "logStreamFile", "path": logFile.path,
                                             "max_file_size": 5_000_000, "redirect_stderr": false]])
        }
    }

    /// Creates a fresh client (also after the old one closed, for example after logging out).
    func open() {
        lock.lock()
        clientId = td_create_client_id()
        let id = clientId
        let first = !started
        started = true
        lock.unlock()
        log.info("TDLib client \(id, privacy: .public) created")
        if first {
            let t = Thread { [weak self] in self?.receiveLoop() }
            t.name = "tdlib-receive"
            t.qualityOfService = .userInitiated
            t.start()
        }
        // TDLib starts a client when it gets its first request.
        send(["@type": "getOption", "name": "version"])
    }

    func send(_ request: JSON, completion: ((JSON) -> Void)? = nil) {
        var req = request
        lock.lock()
        let id = clientId
        if let completion {
            counter += 1
            let extra = "q\(counter)"
            pending[extra] = completion
            req["@extra"] = extra
        }
        lock.unlock()
        guard let data = try? JSONSerialization.data(withJSONObject: req),
              let text = String(data: data, encoding: .utf8) else {
            log.error("could not encode request \(request.type, privacy: .public)")
            return
        }
        td_send(id, text)
    }

    /// Sends a request and turns an `error` reply into a failure.
    func call(_ request: JSON, _ done: @escaping (Result<JSON, TDError>) -> Void) {
        send(request) { reply in
            if reply.type == "error" { done(.failure(TDError(reply))) } else { done(.success(reply)) }
        }
    }

    static func execute(_ request: JSON) -> JSON? {
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let text = String(data: data, encoding: .utf8),
              let out = td_execute(text) else { return nil }
        let s = String(cString: out)
        return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? JSON
    }

    private func receiveLoop() {
        while true {
            guard let ptr = td_receive(30.0) else { continue }
            let s = String(cString: ptr)
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? JSON else { continue }
            let from = Int32(obj.int("@client_id"))
            if let extra = obj["@extra"] as? String {
                lock.lock()
                let cb = pending.removeValue(forKey: extra)
                lock.unlock()
                if let cb { cb(obj); continue }
            }
            onUpdate?(obj, from)
        }
    }
}

/// Small builders for the TDLib objects SavedDrive sends.
enum TD {
    static func text(_ s: String) -> JSON { ["@type": "formattedText", "text": s, "entities": [] as [Any]] }

    static func documentContent(path: String, caption: String) -> JSON {
        ["@type": "inputMessageDocument",
         "document": ["@type": "inputDocument",
                      "document": ["@type": "inputFileLocal", "path": path],
                      "disable_content_type_detection": true],
         "caption": text(caption)]
    }

    static func textContent(_ s: String) -> JSON {
        ["@type": "inputMessageText", "text": text(s), "clear_draft": false]
    }

    /// Turns Telegram's error codes into sentences for the login screen.
    static func friendly(_ e: TDError) -> String {
        let m = e.message
        if m.hasPrefix("FLOOD_WAIT_") || m.contains("Too Many Requests") {
            let secs = Int(m.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) ?? 0
            return secs > 0 ? "Telegram asks you to wait \(waitText(secs)) before trying again." : "Too many tries. Please wait a while and try again."
        }
        switch m {
        case "PHONE_NUMBER_INVALID": return "That phone number isn't valid. Include the country code, for example +91 98765 43210."
        case "PHONE_NUMBER_BANNED": return "Telegram has banned this phone number."
        case "PHONE_CODE_INVALID": return "That code is wrong. Check it and try again."
        case "PHONE_CODE_EXPIRED": return "That code has expired. Start again to get a new one."
        case "PASSWORD_HASH_INVALID": return "That password is wrong."
        case "API_ID_INVALID", "API_ID_PUBLISHED_FLOOD": return "This build of SavedDrive has an invalid Telegram app ID (api_id)."
        case "AUTH_KEY_UNREGISTERED", "SESSION_REVOKED": return "This Mac was logged out of Telegram. Please log in again."
        default: return "Telegram error: \(m)"
        }
    }

    private static func waitText(_ s: Int) -> String {
        if s < 120 { return "\(s) seconds" }
        if s < 7200 { return "\(s / 60) minutes" }
        return "\(s / 3600) hours"
    }
}
