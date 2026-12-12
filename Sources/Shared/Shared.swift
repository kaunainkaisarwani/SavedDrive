import Foundation
import FileProvider

/// Constants shared by the app and the Finder extension.
enum SD {
    static let appName = "SavedDrive"
    static let appBundleID = "io.github.saveddrive.app"
    static let domainID = NSFileProviderDomainIdentifier("saved-messages")
    /// The name Finder shows for the folder.
    static let domainDisplayName = "Saved Messages"
    static let loginServiceName = NSFileProviderServiceName("io.github.saveddrive.login")
    static let appGroup = "group.io.github.saveddrive"
    static let logSubsystem = "io.github.saveddrive"

    static var domain: NSFileProviderDomain {
        NSFileProviderDomain(identifier: domainID, displayName: domainDisplayName)
    }
}

/// Keys of the status dictionary the extension sends to the app.
enum StatusKey {
    static let state = "state"            // see AuthState
    static let qrLink = "qrLink"
    static let codeHint = "codeHint"
    static let passwordHint = "passwordHint"
    static let userName = "userName"
    static let phone = "phone"
    static let isPremium = "isPremium"
    static let lastError = "lastError"
    static let itemCount = "itemCount"
    static let syncing = "syncing"        // uploads/downloads running
    static let scanDone = "scanDone"
    static let uploadLimited = "uploadLimited"        // Telegram slowed uploads in the last hour (no Premium)
    static let downloadLimited = "downloadLimited"
    static let premiumUploadSpeedup = "premiumUploadSpeedup"     // how many times faster with Premium
    static let premiumDownloadSpeedup = "premiumDownloadSpeedup"
}

enum AuthState: String {
    case starting, waitPhone, waitQR, waitCode, waitPassword, waitEmail, waitRegistration, ready, loggingOut, closed, other
}

/// The channel the app uses to drive login inside the extension (the extension owns the Telegram session).
/// Every reply is an error message, or nil on success.
@objc protocol LoginServiceProtocol {
    func getStatus(reply: @escaping (NSDictionary) -> Void)
    func startQRLogin(reply: @escaping (String?) -> Void)
    func submitPhone(_ phone: String, reply: @escaping (String?) -> Void)
    func submitCode(_ code: String, reply: @escaping (String?) -> Void)
    func submitPassword(_ password: String, reply: @escaping (String?) -> Void)
    func logOut(reply: @escaping (String?) -> Void)
    func refresh(reply: @escaping (String?) -> Void)
}
