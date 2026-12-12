import Foundation
import FileProvider
import UniformTypeIdentifiers

/// What Finder sees for one file or folder.
final class FPItem: NSObject, NSFileProviderItem {
    let it: DriveItem
    let parent: Int64

    init(_ it: DriveItem, parent: Int64) {
        self.it = it
        self.parent = parent
    }

    var itemIdentifier: NSFileProviderItemIdentifier { Engine.ident(it.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { parent == 0 ? .rootContainer : Engine.ident(parent) }
    var filename: String { it.name }
    var contentType: UTType {
        if it.isFolder { return .folder }
        let ext = (it.name as NSString).pathExtension
        return (ext.isEmpty ? nil : UTType(filenameExtension: ext)) ?? .data
    }
    var documentSize: NSNumber? { it.isFolder ? nil : NSNumber(value: it.size) }
    var creationDate: Date? { Date(timeIntervalSince1970: TimeInterval(it.date)) }
    var contentModificationDate: Date? { Date(timeIntervalSince1970: TimeInterval(max(it.date, it.editDate))) }
    var capabilities: NSFileProviderItemCapabilities {
        it.isFolder
            ? [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems, .allowsRenaming, .allowsReparenting, .allowsDeleting, Self.allowsEvicting]
            : [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsDeleting, Self.allowsEvicting]
    }
    /// Lets Finder's "Remove Download" and macOS's low-disk cleanup drop local copies. Apple marks the flag as
    /// replaced by content policies, but macOS still refuses to evict items without it (tested on macOS 27).
    static let allowsEvicting = NSFileProviderItemCapabilities(rawValue: 1 << 6)
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data((it.isFolder ? "dir" : it.contentKey).utf8),
                                  metadataVersion: Data("\(it.editDate):\(parent):\(it.name)".utf8))
    }
}

/// The top of the folder.
final class RootItem: NSObject, NSFileProviderItem {
    var itemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    var parentItemIdentifier: NSFileProviderItemIdentifier { .rootContainer }
    var filename: String { SD.domainDisplayName }
    var contentType: UTType { .folder }
    var capabilities: NSFileProviderItemCapabilities { [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems] }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data("root".utf8), metadataVersion: Data("root".utf8))
    }
}

final class Enumerator: NSObject, NSFileProviderEnumerator {
    let container: NSFileProviderItemIdentifier
    init(_ container: NSFileProviderItemIdentifier) { self.container = container }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        Engine.shared.list(container) { result in
            switch result {
            case .failure(let e):
                observer.finishEnumeratingWithError(e)
            case .success(let items):
                var i = 0
                while i < items.count {
                    observer.didEnumerate(Array(items[i..<min(i + 500, items.count)]))
                    i += 500
                }
                observer.finishEnumerating(upTo: nil)
            }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        Engine.shared.changes(container, since: anchor.rawValue) { result in
            switch result {
            case .failure(let e):
                observer.finishEnumeratingWithError(e)
            case .success(let ch):
                if !ch.updated.isEmpty { observer.didUpdate(ch.updated) }
                if !ch.deleted.isEmpty { observer.didDeleteItems(withIdentifiers: ch.deleted) }
                observer.finishEnumeratingChanges(upTo: NSFileProviderSyncAnchor(ch.anchor), moreComing: false)
            }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        Engine.shared.currentAnchor { completionHandler(NSFileProviderSyncAnchor($0)) }
    }
}

@objc(FileProviderExtension)
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension, NSFileProviderServicing {
    let domain: NSFileProviderDomain

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
        Engine.shared.attach(domain: domain)
    }

    func invalidate() {}

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        Engine.shared.item(identifier, completionHandler)
        return Progress()
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        Engine.shared.fetch(itemIdentifier, progress: progress, completionHandler)
        return progress
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        Engine.shared.create(itemTemplate, contents: url, progress: progress, completionHandler)
        return progress
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        Engine.shared.modify(item, fields: changedFields, contents: newContents, progress: progress, completionHandler)
        return progress
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        Engine.shared.delete(identifier, recursive: options.contains(.recursive), completionHandler)
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        Enumerator(containerItemIdentifier)
    }

    func supportedServiceSources(for itemIdentifier: NSFileProviderItemIdentifier,
                                 completionHandler: @escaping ([NSFileProviderServiceSource]?, Error?) -> Void) -> Progress {
        completionHandler([LoginServiceSource.shared], nil)
        return Progress()
    }
}

// MARK: - login channel for the app

/// Lets the SavedDrive app drive the login. Restricted: only the app that manages the folder can connect.
final class LoginServiceSource: NSObject, NSFileProviderServiceSource, NSXPCListenerDelegate {
    static let shared = LoginServiceSource()
    let serviceName: NSFileProviderServiceName = SD.loginServiceName
    var isRestricted: Bool { true }
    private let listener = NSXPCListener.anonymous()
    private var resumed = false
    private let lock = NSLock()

    func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {
        lock.lock(); defer { lock.unlock() }
        if !resumed {
            listener.delegate = self
            listener.resume()
            resumed = true
        }
        return listener.endpoint
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: LoginServiceProtocol.self)
        connection.exportedObject = LoginHandler()
        connection.resume()
        return true
    }
}

final class LoginHandler: NSObject, LoginServiceProtocol {
    func getStatus(reply: @escaping (NSDictionary) -> Void) { Engine.shared.settledStatus(reply) }
    func startQRLogin(reply: @escaping (String?) -> Void) { Engine.shared.startQRLogin(reply) }
    func submitPhone(_ phone: String, reply: @escaping (String?) -> Void) { Engine.shared.submitPhone(phone, reply) }
    func submitCode(_ code: String, reply: @escaping (String?) -> Void) { Engine.shared.submitCode(code, reply) }
    func submitPassword(_ password: String, reply: @escaping (String?) -> Void) { Engine.shared.submitPassword(password, reply) }
    func logOut(reply: @escaping (String?) -> Void) { Engine.shared.logOut(reply) }
    func refresh(reply: @escaping (String?) -> Void) { Engine.shared.refresh(reply) }
}
