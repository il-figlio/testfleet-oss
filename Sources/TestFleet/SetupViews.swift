import AppKit
import Observation
import TestFleetCore
import SwiftUI
import UniformTypeIdentifiers

/// A folder being set up as an app. Nothing is written to it until Add App.
@MainActor
@Observable
final class SetupState: Identifiable {
    enum Phase: Equatable {
        case reading
        case ready
        case failed(title: String, detail: String)
    }

    nonisolated let folder: String
    var phase: Phase = .reading
    var setup: AppSetup?
    var containers: [ProjectContainer] = []
    var saveError: String?
    var isChecking = false
    @ObservationIgnored private var task: Task<Void, Never>?

    nonisolated var id: String { folder }
    var name: String { setup?.facts.name ?? (folder as NSString).lastPathComponent }

    init(folder: String) {
        self.folder = folder
    }

    func read(container: ProjectContainer? = nil, scheme: String? = nil) {
        phase = .reading
        load(container: container, scheme: scheme, keepingChoices: false)
    }

    /// Reads it all again after something was fixed elsewhere, keeping what was chosen here.
    func checkAgain() {
        guard phase == .ready, !isChecking, let facts = setup?.facts else { return }
        load(container: facts.container, scheme: facts.scheme, keepingChoices: true)
    }

    private func load(container: ProjectContainer?, scheme: String?, keepingChoices: Bool) {
        task?.cancel()
        isChecking = true
        let folder = folder
        task = Task {
            let result = await Task.detached { () -> Result<(AppSetup, [ProjectContainer]), Error> in
                do {
                    let read = try await AppSetup.read(folder: folder, container: container, scheme: scheme)
                    return .success((read, ProjectReader.containers(in: read.repo)))
                } catch {
                    return .failure(error)
                }
            }.value
            guard !Task.isCancelled else { return }
            isChecking = false
            switch result {
            case .success(let (fresh, found)):
                var read = fresh
                if keepingChoices, let old = setup {
                    read.runTests = old.runTests && read.facts.hasTests
                    if read.groups.contains(where: { $0.name == old.group }) { read.group = old.group }
                }
                (setup, containers, phase) = (read, found, .ready)
            case .failure(let error):
                phase = .failed(title: Self.title(for: error), detail: error.localizedDescription)
            }
        }
    }

    private static func title(for error: Error) -> String {
        switch error as? ProjectError {
        case .notAFolder: "No Folder There"
        case .notGit: "Not a Git Repo"
        case .noProject: "No Xcode Project in This Folder"
        case .noApp: "No iPhone or iPad App"
        case .xcode, nil: "Xcode Couldn’t Read This Project"
        }
    }
}

// MARK: - First launch

struct WelcomeView: View {
    @Bindable var model: TestFleetModel
    @State private var xcode: String?
    @State private var isXcodeMissing = false

    var body: some View {
        VStack(spacing: Style.spaceSM) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: Style.welcomeIconSize, height: Style.welcomeIconSize)
                .accessibilityHidden(true)
            Text("Ship your first build")
                .font(Style.welcomeTitle)
                .foregroundStyle(Style.ink)
            Text("TestFleet tests, archives and uploads from a clean copy of your branch, then waits for Apple.")
                .font(Style.body)
                .foregroundStyle(Style.secondary)
                .multilineTextAlignment(.center)

            VStack(spacing: 0) {
                HairlineRule()
                CheckRow(
                    mark: isXcodeMissing ? .problem : xcode == nil ? .waiting : .done, name: "Xcode",
                    detail: isXcodeMissing ? "Not found. Install it, then open it once" : xcode ?? "Checking…"
                ) {
                    if isXcodeMissing {
                        Link("Get Xcode ↗", destination: URL(string: "https://apps.apple.com/app/xcode/id497799835")!)
                    }
                }
                HairlineRule()
                CheckRow(
                    mark: model.accounts.isEmpty ? .todo : .done, name: "Apple key",
                    detail: model.accounts.isEmpty
                        ? "Lets TestFleet sign, upload and set What to Test" : model.accounts.map(\.name).joined(separator: ", ")
                ) {
                    if model.accounts.isEmpty { Button("Connect…") { model.isAddingKey = true } }
                }
                HairlineRule()
                CheckRow(mark: .todo, name: "Your app", detail: "A git repo with an Xcode project") {
                    Button("Choose Folder…") { model.addAppPanel() }
                }
                HairlineRule()
            }
            .environment(\.checkRowHeight, Style.welcomeRowHeight)
            .padding(.top, Style.spaceLG)
        }
        .frame(width: Style.welcomeWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Style.canvas)
        .task {
            let version = await Task.detached { XcodeCheck.version() }.value
            (xcode, isXcodeMissing) = (version, version == nil)
        }
    }
}

enum XcodeCheck {
    /// "27.3", or nil when `xcodebuild` can't run.
    static func version() -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        proc.arguments = ["-version"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        return text.split(separator: "\n").first.map { $0.replacingOccurrences(of: "Xcode ", with: "") }
    }
}

// MARK: - Rows

private struct CheckRowHeightKey: EnvironmentKey {
    static let defaultValue = Style.stepRowHeight
}

extension EnvironmentValues {
    fileprivate var checkRowHeight: CGFloat {
        get { self[CheckRowHeightKey.self] }
        set { self[CheckRowHeightKey.self] = newValue }
    }
}

/// One thing that is done or still needed, with the button that fixes it.
private struct CheckRow<Action: View>: View {
    enum Mark { case done, todo, problem, waiting }
    let mark: Mark
    let name: String
    let detail: String
    @ViewBuilder let action: Action
    @Environment(\.checkRowHeight) private var height

    var body: some View {
        HStack(spacing: Style.spaceMD) {
            glyph
                .frame(width: Style.glyphSize, height: Style.glyphSize)
            Text(name)
                .font(Style.body)
                .foregroundStyle(Style.ink)
                .frame(width: Style.setupNameWidth, alignment: .leading)
            // The button goes under the text when beside it would squeeze the text.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Style.spaceMD) {
                    detailText
                        .frame(minWidth: Style.setupDetailMinWidth, idealWidth: Style.setupDetailMinWidth, maxWidth: .infinity, alignment: .leading)
                    action.fixedSize()
                }
                VStack(alignment: .leading, spacing: Style.spaceSM) {
                    detailText
                    action.fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Style.spaceXS)
            }
        }
        .padding(.vertical, Style.spaceXS)
        .frame(minHeight: height)
    }

    private var detailText: some View {
        Text(detail)
            .font(Style.body)
            .foregroundStyle(Style.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var glyph: some View {
        switch mark {
        case .done:
            Image(systemName: "checkmark").font(Style.glyph).foregroundStyle(Style.good).accessibilityLabel("Done")
        case .todo:
            Circle().strokeBorder(Style.tertiary, lineWidth: Style.ringStroke)
                .frame(width: Style.ringSize, height: Style.ringSize)
                .accessibilityLabel("To do")
        case .problem:
            Image(systemName: "exclamationmark.triangle.fill").font(Style.glyph).foregroundStyle(Style.warn).accessibilityLabel("Needs a fix")
        case .waiting:
            ProgressView().controlSize(.small)
        }
    }
}

private struct FactRow<Value: View>: View {
    let name: String
    var note = ""
    @ViewBuilder let value: Value

    var body: some View {
        // The note is the first thing to go in a narrow window.
        ViewThatFits(in: .horizontal) {
            row(note: note)
            row(note: "")
        }
    }

    private func row(note: String) -> some View {
        HStack(spacing: Style.spaceMD) {
            Text(name)
                .font(Style.body)
                .foregroundStyle(Style.secondary)
                .frame(width: Style.setupNameWidth, alignment: .leading)
            value
                .font(Style.body)
                .foregroundStyle(Style.ink)
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(note)
                .font(Style.subbody)
                .foregroundStyle(Style.tertiary)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(minHeight: Style.stepRowHeight)
    }
}

// MARK: - Add an app

struct SetupDetailView: View {
    @Bindable var setup: SetupState
    @Bindable var model: TestFleetModel

    var body: some View {
        Group {
            if case .failed(let title, let detail) = setup.phase {
                VStack(spacing: Style.spaceMD) {
                    Text(title)
                        .font(Style.welcomeTitle)
                        .foregroundStyle(Style.ink)
                    Text(detail)
                        .font(Style.body)
                        .foregroundStyle(Style.secondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                    HStack(spacing: Style.spaceSM) {
                        Button("Try Again") { setup.read() }
                        Button("Choose Another Folder…") {
                            model.addAppPanel(replacing: setup)
                        }
                    }
                }
                .frame(maxWidth: Style.welcomeWidth)
                .padding(Style.space2XL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        DetailHeaderBar(title: setup.name, badge: badge, metaParts: metaParts)
                        if let read = setup.setup {
                            found(read)
                            checks(read)
                        } else {
                            HStack(spacing: Style.spaceSM) {
                                ProgressView().controlSize(.small)
                                Text("Asking Xcode about the project. The first time can take a minute.")
                                    .font(Style.body)
                                    .foregroundStyle(Style.secondary)
                            }
                            .padding(.top, Style.sectionGap)
                        }
                    }
                    .padding(.horizontal, Style.gutter)
                    .padding(.top, Style.spaceMD)
                    .padding(.bottom, Style.space2XL)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(Style.canvas)
        .toolbar {
            ToTrailingEdge()
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    setup.checkAgain()
                } label: {
                    ToolbarIconLabel(title: "Check Again", systemImage: "arrow.clockwise")
                }
                .disabled(setup.isChecking || setup.setup == nil)
                .help("Check again")
            }
            MainButtonGap()
            ToolbarItem(placement: .automatic) {
                Button("Add App") { model.finish(setup) }
                    .buttonStyle(.borderedProminent)
                    .disabled(setup.phase != .ready || setup.setup?.isReady != true)
                    .help("Writes release.json to the repo and adds the app")
            }
        }
        // What's left is mostly fixed in Xcode or a browser, so look again on the way back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if let read = setup.setup, !read.isReady, !model.isDemoMode { setup.checkAgain() }
        }
    }

    private var badge: DetailBadge {
        guard setup.phase == .ready, let read = setup.setup else { return DetailBadge(text: "Reading", tone: .active) }
        return read.isReady ? DetailBadge(text: "Ready to Add", tone: .good) : DetailBadge(text: "\(read.left) Left", tone: .warn)
    }

    private var metaParts: [String] {
        [(setup.folder as NSString).abbreviatingWithTildeInPath] + (setup.setup.map { ["origin/\($0.branch)"] } ?? [])
    }

    private func found(_ read: AppSetup) -> some View {
        let facts = read.facts
        return FlatSection(title: "Found in the Project", note: "Change anything that’s wrong") {
            VStack(spacing: 0) {
                HairlineRule()
                FactRow(name: "Project", note: facts.spec == nil ? "" : "XcodeGen") {
                    if setup.containers.count > 1 {
                        Picker("Project", selection: Binding(get: { facts.container }, set: { setup.read(container: $0) })) {
                            ForEach(setup.containers, id: \.self) { Text($0.path).tag($0) }
                        }
                    } else {
                        Text(facts.container.path)
                    }
                }
                HairlineRule()
                FactRow(name: "Scheme") {
                    if facts.schemes.count > 1 {
                        Picker("Scheme", selection: Binding(
                            get: { facts.scheme }, set: { setup.read(container: facts.container, scheme: $0) }
                        )) {
                            ForEach(facts.schemes, id: \.self) { Text($0).tag($0) }
                        }
                    } else {
                        Text(facts.scheme)
                    }
                }
                HairlineRule()
                FactRow(name: "Bundle ID") { Text(facts.bundleId).textSelection(.enabled) }
                HairlineRule()
                FactRow(name: "Version") { Text("\(facts.version), \(facts.build.map { "build \($0)" } ?? "no build number")") }
                HairlineRule()
                FactRow(name: "Devices") { Text(facts.devices) }
                HairlineRule()
                FactRow(name: "Tests", note: read.runTests ? "On \(facts.simulator)" : "") {
                    if facts.hasTests {
                        Picker("Tests", selection: Binding(get: { read.runTests }, set: { setup.setup?.runTests = $0 })) {
                            Text("Every build").tag(true)
                            Text("Skip").tag(false)
                        }
                    } else {
                        Text("None in this scheme")
                    }
                }
                HairlineRule()
                FactRow(name: "Testers") {
                    if read.groups.isEmpty {
                        Text(read.app == nil ? "After the app record" : "No groups yet").foregroundStyle(Style.tertiary)
                    } else {
                        Picker("Testers", selection: Binding(get: { read.group }, set: { setup.setup?.group = $0 })) {
                            ForEach(read.groups, id: \.name) { group in
                                Text(group.isInternal ? "\(group.name) (internal)" : group.name).tag(group.name)
                            }
                        }
                    }
                }
                HairlineRule()
            }
        }
    }

    private func checks(_ read: AppSetup) -> some View {
        FlatSection(title: "Before the First Build", note: setup.isChecking ? "Checking…" : read.left == 0 ? "All set" : "\(read.left) of \(read.checks.count) left") {
            VStack(spacing: 0) {
                ForEach(read.checks) { check in
                    HairlineRule()
                    CheckRow(mark: check.isDone ? .done : .problem, name: check.title, detail: check.detail) {
                        if !check.isDone { fix(check, in: read) }
                    }
                }
                HairlineRule()
            }
            if let error = setup.saveError {
                Text(error)
                    .font(Style.subbody)
                    .foregroundStyle(Style.bad)
                    .textSelection(.enabled)
                    .padding(.top, Style.spaceMD)
            } else if read.isReady {
                Text("Add App writes release.json to the repo. Commit it, so the command line and other Macs ship the same way.")
                    .font(Style.subbody)
                    .foregroundStyle(Style.secondary)
                    .padding(.top, Style.spaceMD)
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private func fix(_ check: SetupCheck, in read: AppSetup) -> some View {
        switch check.kind {
        case .remote, .committed:
            Button("Check Again") { setup.checkAgain() }.disabled(setup.isChecking)
        case .team, .buildNumber:
            Button("Open in Xcode") {
                NSWorkspace.shared.open(URL(fileURLWithPath: read.repo).appendingPathComponent(read.facts.container.path))
            }
        case .key:
            Button("Connect…") { model.isAddingKey = true }
        case .record:
            if let app = read.app {
                Button("Open TestFlight ↗") { AppStoreConnectPage.testFlight(appId: app.id).open() }
            } else if read.checks.contains(where: { $0.kind == .key && $0.isDone }) {
                // Apple's API can't make an app record, so this one is done on its website.
                Button("Create It ↗") { AppStoreConnectPage.apps.open() }
            }
        }
    }
}

enum AppStoreConnectPage {
    case apps
    case testFlight(appId: String)
    case keys

    @MainActor
    func open() {
        let base = "https://appstoreconnect.apple.com"
        let path: String = switch self {
        case .apps: "/apps"
        case .testFlight(let id): UInt64(id) == nil ? "/apps" : "/apps/\(id)/testflight/ios"
        case .keys: "/access/integrations/api"
        }
        if let url = URL(string: base + path) { NSWorkspace.shared.open(url) }
    }
}

// MARK: - App Store Connect key

struct KeySheet: View {
    let model: TestFleetModel
    @Environment(\.dismiss) private var dismiss

    @State private var file: URL?
    @State private var issuerId = ""
    @State private var name = ""
    @State private var problem: String?
    @State private var isChecking = false
    @State private var isTargeted = false
    @State private var isChoosing = false

    init(model: TestFleetModel, problem: String? = nil) {
        self.model = model
        _name = State(initialValue: model.accounts.isEmpty ? "Personal" : "")
        _problem = State(initialValue: problem)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Style.spaceLG) {
            VStack(alignment: .leading, spacing: Style.spaceXS) {
                Text("Connect App Store Connect")
                    .font(Style.welcomeTitle)
                    .foregroundStyle(Style.ink)
                Text("In App Store Connect, under Users and Access → Integrations, make a team key with the Admin role, which signing needs. Apple lets you download it once, so keep a copy. TestFleet’s copy stays on this Mac, in a file only you can read.")
                    .font(Style.body)
                    .foregroundStyle(Style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button { isChoosing = true } label: {
                Text(file?.lastPathComponent ?? "Drop AuthKey_….p8 here, or click to choose it")
                    .font(Style.body)
                    .foregroundStyle(file == nil ? Style.secondary : Style.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: Style.dropHeight)
                    .background(isTargeted ? Style.accentTint : Style.inset, in: RoundedRectangle(cornerRadius: Style.radiusMD, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Style.radiusMD, style: .continuous)
                            .strokeBorder(isTargeted ? Style.accent : Style.faint, style: StrokeStyle(lineWidth: Style.hairline, dash: [Style.spaceXS]))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .dropDestination(for: URL.self) { urls, _ in
                take(urls.first)
                return true
            } isTargeted: { isTargeted = $0 }

            field("Issuer ID", text: $issuerId, prompt: "On the same page, above the list of keys")
            field("Name", text: $name, prompt: "The team, such as Studio")

            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(Style.body)
                    .foregroundStyle(Style.bad)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: Style.spaceSM) {
                Button("Make a Key ↗") { AppStoreConnectPage.keys.open() }
                    .buttonStyle(.link)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isChecking ? "Checking…" : "Connect") { connect() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isChecking || file == nil || trimmed(issuerId).isEmpty || trimmed(name).isEmpty)
            }
        }
        .padding(Style.spaceXL)
        .frame(width: Style.sheetWidth)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [UTType(filenameExtension: "p8") ?? .data]) { result in
            take(try? result.get())
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: Style.spaceXS) {
            Text(label)
                .font(Style.subbody)
                .foregroundStyle(Style.secondary)
            TextField(label, text: text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
        }
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func take(_ url: URL?) {
        guard let url else { return }
        guard AccountStore.keyId(fromFileName: url.lastPathComponent) != nil else {
            problem = "Choose the file as Apple named it: AuthKey_, the key ID, then .p8."
            return
        }
        (file, problem) = (url, nil)
    }

    private func connect() {
        guard let file, let keyId = AccountStore.keyId(fromFileName: file.lastPathComponent) else { return }
        guard let pem = try? String(contentsOf: file, encoding: .utf8) else {
            problem = "Couldn’t read \(file.lastPathComponent)."
            return
        }
        let account = ASCAccount(name: trimmed(name), issuerId: trimmed(issuerId), keyId: keyId)
        (isChecking, problem) = (true, nil)
        Task {
            let check = await AppStoreConnectClient.check(issuerId: account.issuerId, keyId: keyId, pem: pem)
            isChecking = false
            switch check {
            case .ok:
                do {
                    try model.addAccount(account, pem: pem)
                    dismiss()
                } catch {
                    problem = error.localizedDescription
                }
            case .notAKey: problem = "\(file.lastPathComponent) isn’t a private key."
            case .refused: problem = "Apple refused this key. Check the issuer ID, that the key hasn’t been revoked, and that App Store Connect isn’t asking you to accept an agreement."
            case .unreachable(let why): problem = "Couldn’t reach App Store Connect. \(why)"
            }
        }
    }
}
