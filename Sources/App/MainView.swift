import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

struct MainView: View {
    @EnvironmentObject var m: AppModel
    @State private var phone = ""
    @State private var code = ""
    @State private var password = ""
    @State private var changingNumber = false
    @State private var confirmLogout = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Divider()
            step(1, "Turn on the folder", done: m.folder == .enabled) { folderStep }
            step(2, "Log in to Telegram", done: m.auth == .ready) { loginStep }
                .opacity(m.folder == .enabled ? 1 : 0.45)
            if m.setupComplete { doneBox }
            if let err = m.actionError {
                Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
            }
            Divider()
            Text("SavedDrive uses the Telegram API. It is not an official Telegram app. Your files are stored in your own Telegram Saved Messages.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 480)
        .alert("Log out of Telegram?", isPresented: $confirmLogout) {
            Button("Log Out", role: .destructive) { m.logOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The files stay in your Saved Messages. The copies on this Mac are removed.")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text("SavedDrive").font(.title2.bold())
                Text("A Finder folder for your Telegram Saved Messages").foregroundStyle(.secondary)
            }
        }
    }

    private func step<Content: View>(_ n: Int, _ title: String, done: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Color.accentColor).frame(width: 26, height: 26)
                if done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) }
                else { Text("\(n)").font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content()
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: step 1

    @ViewBuilder private var folderStep: some View {
        switch m.folder {
        case .checking:
            HStack { ProgressView().controlSize(.small); Text("Adding the folder…").foregroundStyle(.secondary) }
        case .needsEnable:
            Text("macOS asks you to allow new cloud folders once. In System Settings, go to General → Login Items & Extensions, open File Providers, and turn on SavedDrive.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Open System Settings") { m.openSettings() }
        case .enabled:
            Text("The “SavedDrive” folder is on.").foregroundStyle(.secondary)
        case .failed(let text):
            Text(text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { m.start() }
        }
    }

    // MARK: step 2

    @ViewBuilder private var loginStep: some View {
        if m.folder != .enabled {
            Text("Turn on the folder first.").foregroundStyle(.secondary)
        } else if !m.connected {
            HStack { ProgressView().controlSize(.small); Text("Starting…").foregroundStyle(.secondary) }
            if let e = m.extensionError { Text(e).font(.callout).foregroundStyle(.red) }
        } else {
            switch m.auth {
            case .starting, .closed, .loggingOut:
                HStack { ProgressView().controlSize(.small); Text(m.auth == .loggingOut ? "Logging out…" : "Connecting to Telegram…").foregroundStyle(.secondary) }
            case .waitPhone, .waitQR:
                if m.usePhone { phoneEntry } else { qrEntry }
            case .waitCode:
                if changingNumber { phoneEntry } else { codeEntry }
            case .waitPassword:
                passwordEntry
            case .waitEmail:
                Text("Telegram wants a login email for this account before it sends codes. Set one up in Telegram on your phone (Settings → Privacy and Security), or log in with the QR code.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use QR Code") { m.showQR() }
            case .waitRegistration:
                Text("There is no Telegram account for this number. Create one in the Telegram app first, then come back.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use QR Code") { m.showQR() }
            case .ready:
                Text("Logged in as \(m.userName)\(m.phone.isEmpty ? "" : " (+\(m.phone))")").foregroundStyle(.secondary)
            case .other:
                Text(m.extensionError ?? "Telegram asked for a step SavedDrive doesn't support yet. Try the QR code.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use QR Code") { m.showQR() }
            }
            if let e = m.extensionError, m.auth != .other {
                Text(e).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var qrEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On your phone, open Telegram → Settings → Devices → Link Desktop Device, then scan this code.")
                .fixedSize(horizontal: false, vertical: true)
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.white).frame(width: 200, height: 200)
                if let img = QR.image(m.qrLink) {
                    Image(nsImage: img).interpolation(.none).resizable().frame(width: 180, height: 180)
                } else {
                    ProgressView()
                }
            }
            Button("Log in with phone number instead") {
                m.usePhone = true
                m.actionError = nil
            }
            .buttonStyle(.link)
        }
    }

    private var phoneEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your phone number, with the country code:")
            HStack {
                TextField("+91 98765 43210", text: $phone)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(sendPhone)
                Button("Send Code", action: sendPhone)
                    .keyboardShortcut(.defaultAction)
                    .disabled(phone.filter(\.isNumber).count < 6 || m.busy)
                if m.busy { ProgressView().controlSize(.small) }
            }
            Button("Use QR code instead") {
                changingNumber = false
                m.showQR()
            }
            .buttonStyle(.link)
        }
    }

    private func sendPhone() {
        guard phone.filter(\.isNumber).count >= 6 else { return }
        changingNumber = false
        m.submitPhone(phone)
    }

    private var codeEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(m.codeHint).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Code", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .onSubmit(sendCode)
                Button("Log In", action: sendCode)
                    .keyboardShortcut(.defaultAction)
                    .disabled(code.isEmpty || m.busy)
                if m.busy { ProgressView().controlSize(.small) }
            }
            Button("Use a different number") {
                changingNumber = true
                m.usePhone = true
            }
            .buttonStyle(.link)
        }
    }

    private func sendCode() {
        guard !code.isEmpty else { return }
        m.submitCode(code)
        code = ""
    }

    private var passwordEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your account has a two-step verification password.")
            if !m.passwordHint.isEmpty { Text("Hint: \(m.passwordHint)").foregroundStyle(.secondary) }
            HStack {
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(sendPassword)
                Button("Continue", action: sendPassword)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || m.busy)
                if m.busy { ProgressView().controlSize(.small) }
            }
        }
    }

    private func sendPassword() {
        guard !password.isEmpty else { return }
        m.submitPassword(password)
        password = ""
    }

    // MARK: done

    private var doneBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label("All set", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                Text(statusLine).foregroundStyle(.secondary)
                if let slow = m.speedLimitText {
                    Label(slow, systemImage: "tortoise").font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Tip: in Finder, drag “SavedDrive” from the sidebar's Locations into Favourites.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Open Folder in Finder") { m.openFolder() }.keyboardShortcut(.defaultAction)
                    Button("Log Out…") { confirmLogout = true }
                }
                Toggle("Open SavedDrive at login (keeps the folder up to date)", isOn: Binding(
                    get: { m.openAtLogin }, set: { m.setOpenAtLogin($0) }))
                HStack(spacing: 6) {
                    Toggle("Remove downloads I haven't opened for", isOn: $m.autoRemoveEnabled)
                    Picker("", selection: $m.autoRemoveDays) {
                        Text("1 week").tag(7)
                        Text("1 month").tag(30)
                        Text("3 months").tag(90)
                    }
                    .labelsHidden().fixedSize().disabled(!m.autoRemoveEnabled)
                }
                Text("They stay in Telegram and download again when you open them.")
                    .font(.callout).foregroundStyle(.secondary).padding(.leading, 20)
                Toggle("Check for updates automatically", isOn: $m.autoCheckUpdates)
                if let u = m.availableUpdate {
                    Label("SavedDrive \(u.version) is available. Use the menu bar icon to update.", systemImage: "arrow.down.circle")
                        .font(.callout).foregroundStyle(.blue)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var statusLine: String {
        let files = m.itemCount == 1 ? "1 item" : "\(m.itemCount) items"
        if m.syncing { return "\(files) · syncing…" }
        if !m.scanDone { return "\(files) · checking Saved Messages…" }
        let limit = m.isPremium ? "4 GB" : "2 GB"
        return "\(files) · up to date · up to \(limit) per file"
    }
}

enum QR {
    private static var cache: (String, NSImage)?

    static func image(_ text: String) -> NSImage? {
        guard !text.isEmpty else { return nil }
        if let cache, cache.0 == text { return cache.1 }
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: out.transformed(by: CGAffineTransform(scaleX: 10, y: 10)))
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        cache = (text, img)
        return img
    }
}
