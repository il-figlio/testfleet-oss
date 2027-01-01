import AppKit
import ServiceManagement
import TestFleetCore
import SwiftUI
import UserNotifications

/// The app's own choices, in UserDefaults. How each app ships is in its `release.json`.
enum Prefs {
    static let menuBar = "showInMenuBar"
    static let keepBuildFiles = "keepBuildFilesDays"
    static let askBeforeShipping = "askBeforeShipping"
    static let confirmedApps = "confirmedApps"
    static let tellAboutUpdates = "tellAboutUpdates"
    static let notifyLive = "notifyLive"
    static let notifyFailed = "notifyFailed"
    static let sound = "sound"

    enum Ask: String { case first, always, never }

    static func register() {
        UserDefaults.standard.register(defaults: [
            menuBar: true, keepBuildFiles: 30, askBeforeShipping: Ask.first.rawValue, tellAboutUpdates: false,
            notifyLive: true, notifyFailed: true, sound: true,
        ])
    }

    static func needsConfirmation(_ appID: String) -> Bool {
        let defaults = UserDefaults.standard
        return switch Ask(rawValue: defaults.string(forKey: askBeforeShipping) ?? "") ?? .first {
        case .always: true
        case .never: false
        case .first: !(defaults.stringArray(forKey: confirmedApps) ?? []).contains(appID)
        }
    }

    static func noteConfirmed(_ appID: String) {
        let known = UserDefaults.standard.stringArray(forKey: confirmedApps) ?? []
        if !known.contains(appID) { UserDefaults.standard.set(known + [appID], forKey: confirmedApps) }
    }
}

enum SettingsPane: String { case general, accounts, notifications, commandLine }

struct SettingsView: View {
    @Bindable var model: TestFleetModel

    var body: some View {
        TabView(selection: $model.settingsPane) {
            Tab("General", systemImage: "gearshape", value: SettingsPane.general) { GeneralPane() }
            Tab("Accounts", systemImage: "key", value: SettingsPane.accounts) { AccountsPane(model: model) }
            Tab("Notifications", systemImage: "bell", value: SettingsPane.notifications) { NotificationsPane() }
            Tab("Command Line", systemImage: "terminal", value: SettingsPane.commandLine) { CommandLinePane() }
        }
        .frame(width: Style.settingsWidth, height: Style.settingsHeight)
    }
}

private struct GeneralPane: View {
    @AppStorage(Prefs.menuBar) private var menuBar = true
    @AppStorage(Prefs.keepBuildFiles) private var keepDays = 30
    @AppStorage(Prefs.askBeforeShipping) private var ask = Prefs.Ask.first.rawValue
    @AppStorage(Prefs.tellAboutUpdates) private var updates = false
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setLogin))
                if let loginProblem {
                    Text(loginProblem).font(Style.caption).foregroundStyle(Style.bad)
                }
                Toggle("Show in menu bar", isOn: $menuBar)
            }
            Section {
                Picker("Ask before shipping", selection: $ask) {
                    Text("First per app").tag(Prefs.Ask.first.rawValue)
                    Text("Always").tag(Prefs.Ask.always.rawValue)
                    Text("Never").tag(Prefs.Ask.never.rawValue)
                }
                Picker("Keep build files", selection: $keepDays) {
                    Text("30 days").tag(30)
                    Text("7 days").tag(7)
                    Text("Always").tag(0)
                }
            }
            Section {
                Toggle(isOn: $updates) {
                    Text("Notify me about upstream Shipyard releases")
                    Text("This is TestFleet \(Updates.current)")
                }
            }
        }
        .pickerStyle(.segmented)
        .formStyle(.grouped)
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
        } catch {
            loginProblem = error.localizedDescription
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

private struct AccountsPane: View {
    @Bindable var model: TestFleetModel
    @State private var removing: ASCAccount?
    @State private var isAdding = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                if model.accounts.isEmpty {
                    Text("No keys yet. TestFleet uses an App Store Connect key to sign, upload and set What to Test.")
                        .foregroundStyle(Style.secondary)
                }
                ForEach(model.accounts) { account in
                    LabeledContent {
                        Button("Remove…") { removing = account }
                    } label: {
                        Text(account.name)
                        Text("Key \(account.keyId)\(appCount(account))")
                    }
                }
                if let problem {
                    Text(problem).foregroundStyle(Style.bad)
                }
            } footer: {
                HStack(spacing: Style.spaceMD) {
                    Text("Each app signs in with the key for its own team.")
                        .font(Style.caption)
                        .foregroundStyle(Style.secondary)
                    Spacer()
                    Button("Add Key…") { isAdding = true }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isAdding) { KeySheet(model: model) }
        .confirmationDialog(
            "Remove \(removing?.name ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { account in
            Button("Remove", role: .destructive) {
                do {
                    try model.removeAccount(account)
                    problem = nil
                } catch {
                    problem = error.localizedDescription
                }
            }
        } message: { _ in
            Text("Deletes TestFleet’s copy of the key. Apple lets you download a key only once, so keep your own copy. The key still works until you revoke it.")
        }
    }

    private func appCount(_ account: ASCAccount) -> String {
        let count = model.states.filter { $0.app.asc.issuerId.caseInsensitiveCompare(account.issuerId) == .orderedSame }.count
        return count == 0 ? "" : " · \(count) \(count == 1 ? "app" : "apps")"
    }
}

private struct NotificationsPane: View {
    @AppStorage(Prefs.notifyLive) private var live = true
    @AppStorage(Prefs.notifyFailed) private var failed = true
    @AppStorage(Prefs.sound) private var sound = true
    @State private var isBlocked = false

    var body: some View {
        Form {
            Section {
                Toggle("Build is live", isOn: $live)
                Toggle("Build failed", isOn: $failed)
                Toggle("Play a sound", isOn: $sound)
            } footer: {
                if isBlocked {
                    HStack(spacing: Style.spaceMD) {
                        Text("macOS is blocking notifications from TestFleet.")
                            .font(Style.caption)
                            .foregroundStyle(Style.warn)
                        Spacer()
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { isBlocked = await Notifier.isBlocked() }
    }
}

private struct CommandLinePane: View {
    @State private var link = CommandLineTool.installedPath()
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    if link == nil {
                        Button("Install") { change(CommandLineTool.install) }
                    } else {
                        Button("Remove") { change(CommandLineTool.remove) }
                    }
                } label: {
                    Text("testfleet")
                    Text(link ?? "Not installed")
                }
                if let problem {
                    Text(problem)
                        .foregroundStyle(Style.bad)
                        .textSelection(.enabled)
                }
            } footer: {
                Text("Ships, checks and watches builds from a terminal, or from an agent such as Claude Code or Codex. Start with testfleet --help.")
                    .font(Style.caption)
                    .foregroundStyle(Style.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }

    private func change(_ work: () throws -> Void) {
        do {
            try work()
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        link = CommandLineTool.installedPath()
    }
}

/// The `testfleet` command is a link to the tool inside the app.
enum CommandLineTool {
    static let folders = ["/opt/homebrew/bin", "/usr/local/bin", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path]
    private static var tool: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/testfleet-cli") }

    /// Only a link that ends at a `testfleet-cli` counts. Another tool with the same name is left alone.
    static func installedPath() -> String? {
        folders.map { $0 + "/testfleet" }.first {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: $0))?.hasSuffix("/testfleet-cli") == true
        }
    }

    static func install() throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: tool.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "This copy of TestFleet has no command line tool in it."])
        }
        guard let folder = folders.first(where: { fm.isWritableFile(atPath: $0) }) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
                "Installing in /usr/local/bin needs an administrator. In Terminal, run: sudo ln -s \"\(tool.path)\" /usr/local/bin/testfleet"])
        }
        let path = folder + "/testfleet"
        if (try? fm.attributesOfItem(atPath: path)) != nil {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "Something else is already at \(path)."])
        }
        try fm.createSymbolicLink(atPath: path, withDestinationPath: tool.path)
    }

    static func remove() throws {
        if let path = installedPath() { try FileManager.default.removeItem(atPath: path) }
    }
}

@MainActor
enum Notifier {
    /// Notifications need an app bundle. `swift run` has none, and asking there crashes.
    private static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    static func askOnce() {
        guard isAvailable else { return }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    static func isBlocked() async -> Bool {
        guard isAvailable else { return false }
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    static func runEnded(_ state: AppReleaseState) {
        let defaults = UserDefaults.standard
        let isLive = state.phase == .live
        if defaults.bool(forKey: Prefs.sound) { NSSound(named: isLive ? "Glass" : "Basso")?.play() }
        guard isAvailable, defaults.bool(forKey: isLive ? Prefs.notifyLive : Prefs.notifyFailed) else { return }
        let content = UNMutableNotificationContent()
        let build = state.displayBuild ?? 1
        content.title = isLive ? "\(state.app.name) build \(build) is live" : "\(state.app.name) build \(build) failed"
        content.body = isLive ? "Out in TestFlight for \(state.app.asc.betaGroup)." : state.failureGuide?.title ?? state.error ?? "Open TestFleet to see why."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// Checks the upstream Shipyard project on GitHub. TestFleet never installs one by itself.
enum Updates {
    static let repo = "https://github.com/il-figlio/testfleet-oss"
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "in development" }

    struct Release: Sendable {
        let version: String
        let page: URL
    }

    enum Outcome: Sendable {
        case newer(Release)
        case upToDate
        case unreachable
    }

    static func check() async -> Outcome {
        guard let url = URL(string: "https://api.github.com/repos/il-figlio/testfleet-oss/releases/latest"),
              let (data, response) = try? await URLSession.shared.data(from: url),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .unreachable }
        if status == 404 { return .upToDate } // no release yet
        guard status == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { return .unreachable }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        // The page is built here, not read from the reply.
        guard version.allSatisfy({ $0.isNumber || $0 == "." }), let page = URL(string: "\(repo)/releases/tag/\(tag)") else { return .unreachable }
        return isNewer(version, than: current) ? .newer(Release(version: version, page: page)) : .upToDate
    }

    static func isNewer(_ version: String, than other: String) -> Bool {
        guard other.first?.isNumber == true else { return false }
        return version.compare(other, options: .numeric) == .orderedDescending
    }
}
