import AppKit
import FileProvider
import SwiftUI

@main
@MainActor
enum SavedDriveMain {
    static func main() {
        // Developer option: `SavedDrive --debug-evict m123 m456` removes local copies (by item identifier),
        // the same as Finder's "Remove Download", so tests can force a fresh download. Exits when done.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--debug-evict") {
            debugEvict(Array(args[(i + 1)...]))
            return
        }
        // Developer option: `SavedDrive --debug-auto-remove 30` runs one pass of the automatic removal now, with
        // that many days (0 removes every download), prints what it removed and exits. An optional folder inside
        // SavedDrive after the days limits it to that folder.
        if let i = args.firstIndex(of: "--debug-auto-remove") {
            let days = i + 1 < args.count ? Int(args[i + 1]) ?? AutoRemove.days : AutoRemove.days
            let sem = DispatchSemaphore(value: 0)
            let only = i + 2 < args.count ? URL(fileURLWithPath: args[i + 2]) : nil
            AutoRemove.sweep(days: days, only: only) { removed, bytes in
                print("removed \(removed) downloads (\(bytes) bytes) not opened for \(days) days")
                sem.signal()
            }
            sem.wait()
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private static func debugEvict(_ ids: [String]) {
        guard let mgr = NSFileProviderManager(for: SD.domain) else { print("no folder"); exit(1) }
        let group = DispatchGroup()
        for id in ids {
            group.enter()
            mgr.evictItem(identifier: NSFileProviderItemIdentifier(id)) { error in
                print(id, error.map { "failed: \($0.localizedDescription)" } ?? "evicted")
                group.leave()
            }
        }
        group.wait()
        exit(0)
    }
}

/// Menu bar icon, its menu, and the setup window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var window: NSWindow?
    private var model: AppModel { AppModel.shared }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "externaldrive.badge.icloud", accessibilityDescription: "SavedDrive")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        model.start()
        if !UserDefaults.standard.bool(forKey: "setupDone") { showWindow() }
    }

    /// Opening the app again (for example from Applications) shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    @objc func showWindow() {
        if window == nil {
            let host = NSHostingController(rootView: MainView().environmentObject(model))
            let w = NSWindow(contentViewController: host)
            w.title = "SavedDrive"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        model.windowVisible = true
    }

    func windowWillClose(_ notification: Notification) {
        model.windowVisible = false
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: menu bar menu

    /// The menu shows the last known status; opening it also asks for a fresh one.
    func menuWillOpen(_ menu: NSMenu) { model.tick() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let title: String
        if model.setupComplete {
            title = "Logged in as \(model.userName)"
        } else if model.folder == .needsEnable {
            title = "Folder not turned on yet"
        } else {
            title = "Not logged in"
        }
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        if model.setupComplete {
            let line = model.syncing ? "Syncing…" : "\(model.itemCount) items · up to date"
            menu.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
            if model.speedLimitText != nil {
                menu.addItem(withTitle: "Telegram is slowing transfers (no Premium)", action: nil, keyEquivalent: "").isEnabled = false
            }
        }
        menu.addItem(.separator())
        if model.setupComplete {
            menu.addItem(item("Open SavedDrive Folder", #selector(openFolder), "o"))
            menu.addItem(item("Check for Changes Now", #selector(refresh), "r"))
        }
        menu.addItem(item(model.setupComplete ? "SavedDrive Settings…" : "Set Up SavedDrive…", #selector(showWindow), ","))
        menu.addItem(.separator())
        menu.addItem(item("Remove Folder and Quit…", #selector(removeFolder), ""))
        menu.addItem(item("Quit SavedDrive", #selector(NSApplication.terminate(_:)), "q", target: NSApp))
    }

    @objc private func removeFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Remove the SavedDrive folder from this Mac?"
        alert.informativeText = "SavedDrive logs out of Telegram, removes the folder from Finder and deletes the downloaded copies on this Mac. Your files stay in Telegram's Saved Messages. Use this before deleting SavedDrive."
        alert.addButton(withTitle: "Remove and Quit")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { model.removeFolderAndQuit() }
    }

    private func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target ?? self
        return i
    }

    @objc private func openFolder() { model.openFolder() }
    @objc private func refresh() { model.refreshNow() }

    /// Without a main menu, copy and paste don't work in text fields.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit SavedDrive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }
}
