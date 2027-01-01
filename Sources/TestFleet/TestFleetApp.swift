import AppKit
import Observation
import TestFleetCore
import SwiftUI

enum SidebarSelection: Hashable {
    case active
    case simulators
    case monitor(String)
    case app(String)
    /// A folder being added, which has no `release.json` yet.
    case setup(String)

    var storageValue: String {
        switch self {
        case .active: return "active"
        case .simulators: return "simulators"
        case .monitor(let id): return "monitor:" + id
        case .app(let id): return "app:\(id)"
        case .setup: return "active"
        }
    }

    static func from(storageValue: String) -> SidebarSelection? {
        if storageValue == "active" { return .active }
        if storageValue == "simulators" { return .simulators }
        if storageValue.hasPrefix("monitor:") { return .monitor(String(storageValue.dropFirst(8))) }
        if storageValue.hasPrefix("app:") {
            return .app(String(storageValue.dropFirst(4)))
        }
        return nil
    }
}

enum DetailSelection: Hashable {
    case currentBuild(appID: String)
    case pastBuild(appID: String, buildNumber: Int)
    case job(jobID: String)
    case simulator(udid: String)
    case simulatorWaiter(id: String)
    case setup(String)
}

/// A short message in an alert.
struct Notice {
    let title: String
    let detail: String
    /// Offers a Download button.
    var url: URL?
}

@MainActor
@Observable
final class TestFleetModel {
    var states: [AppReleaseState] = []
    var portfolio = (try? MonitoredApp.load()) ?? []
    var monitored: MonitoredApp? {
        if case .monitor(let id) = selection { return portfolio.first { $0.id == id } }
        return nil
    }
    var selection: SidebarSelection?
    var detailSelection: DetailSelection?
    var filterActiveOnly = false
    var searchText = ""
    var columnVisibility: NavigationSplitViewVisibility = .all
    var simulatorPool = SimulatorPoolSnapshot()
    var jobs: [JobRecord] = []
    let icons = AppIconStore()
    /// What the menu bar says while a run or CLI job is going. Nil shows the icon.
    var menuBarText: String?
    var isDemoMode = false
    /// Folders being added. Kept only while the app is open.
    var setups: [SetupState] = []
    var accounts: [ASCAccount] = []
    var isAddingKey = false
    var showsShipSettings = false
    /// Waiting for the "Ship build?" answer.
    var shipRequest: AppReleaseState?
    var notice: Notice?
    var settingsPane = SettingsPane.general
    @ObservationIgnored var openSettings: () -> Void = {}

    var isFirstLaunch: Bool { states.isEmpty && setups.isEmpty && jobs.isEmpty && !hasSimulatorPool }
    var hasSimulatorPool: Bool { !simulatorPool.simulators.isEmpty || !simulatorPool.waiters.isEmpty }

    @ObservationIgnored private var tickerTask: Task<Void, Never>?
    @ObservationIgnored private var configWatcher: PathWatcher?
    @ObservationIgnored private var runsWatcher: PathWatcher?
    @ObservationIgnored private var gardenWatcher: PathWatcher?
    @ObservationIgnored private var jobsWatcher: PathWatcher?
    @ObservationIgnored private var repoWatchers: [String: PathWatcher] = [:]
    @ObservationIgnored private var testfleetDirWatchers: [String: PathWatcher] = [:]
    @ObservationIgnored private var observedRunningJobIDs: Set<String> = []
    @ObservationIgnored private var hasLoadedJobsOnce = false

    init() {
        #if DEBUG
        isDemoMode = ProcessInfo.processInfo.environment["TESTFLEET_DEMO"] != nil
        #endif
        Prefs.register()
        accounts = isDemoMode ? [] : AccountStore().all()
        reloadApps()
        startMenuBarTicker()
        #if DEBUG
        if isDemoMode {
            DebugDemo.start(model: self)
            return
        }
        #endif
        reloadSimulatorPool()
        reloadJobs()
        startWatchers()
        startDailyChores()
    }

    /// Clears old build files and looks for a new version, at launch and once a day.
    private func startDailyChores() {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.clearOldBuildFiles()
                if UserDefaults.standard.bool(forKey: Prefs.tellAboutUpdates) { await self.checkForUpdates(isQuiet: true) }
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
            }
        }
    }

    /// Build files can be made again, so an app that hasn't shipped in a while gives its space back.
    private func clearOldBuildFiles() {
        let days = UserDefaults.standard.integer(forKey: Prefs.keepBuildFiles)
        guard days > 0 else { return }
        let entries = states.map(\.app)
        Task.detached(priority: .background) {
            for entry in entries where RunAudit.isIdle(entry, days: days) {
                _ = try? RunAudit.pruneDerivedData(for: entry)
            }
        }
    }

    func checkForUpdates(isQuiet: Bool) async {
        switch await Updates.check() {
        case .newer(let release):
            notice = Notice(title: "Shipyard \(release.version) is out", detail: "Upstream release only. You’re running TestFleet \(Updates.current).", url: release.page)
        case .upToDate where !isQuiet:
            notice = Notice(title: "No newer upstream Shipyard version", detail: "This is TestFleet \(Updates.current).")
        case .unreachable where !isQuiet:
            notice = Notice(title: "Couldn’t check for updates", detail: "GitHub didn’t answer. Try again in a while.")
        default: break
        }
    }

    // MARK: Accounts

    func addAccount(_ account: ASCAccount, pem: String) throws {
        try AccountStore().add(account, pem: pem)
        accounts = AccountStore().all()
        for setup in setups { setup.checkAgain() }
    }

    func removeAccount(_ account: ASCAccount) throws {
        try AccountStore().remove(keyId: account.keyId)
        accounts = AccountStore().all()
    }

    // MARK: Adding an app

    func setup(for folder: String) -> SetupState? {
        setups.first { $0.folder == folder }
    }

    func addAppPanel(replacing old: SetupState? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder of an iPhone or iPad app"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let old { cancelSetup(old) }
        add(folder: url.path)
    }

    /// Adds a repo that already has a `release.json`, and opens setup for one that doesn't.
    func add(folder: String) {
        let repo = (try? ProjectReader.repoRoot(of: folder)) ?? AppConfigLoader.standardizePath(folder)
        if states.contains(where: { $0.id == repo }) {
            selection = .app(repo)
        } else if AppConfigLoader.hasManifest(at: repo) {
            do {
                try AppConfigLoader.addRepo(path: repo)
                reloadApps()
                selection = .app(repo)
            } catch {
                notice = Notice(title: "Couldn’t add this app", detail: error.localizedDescription)
            }
        } else {
            if setup(for: repo) == nil {
                let fresh = SetupState(folder: repo)
                setups.append(fresh)
                icons.load(folder: repo)
                fresh.read()
            }
            selection = .setup(repo)
        }
    }

    /// Writes `release.json` and turns the setup into an app.
    func finish(_ setup: SetupState) {
        guard !isDemoMode, let read = setup.setup, read.isReady else { return }
        do {
            try read.save()
        } catch {
            setup.saveError = "Couldn’t write release.json. \(error.localizedDescription)"
            return
        }
        setups.removeAll { $0.id == setup.id }
        reloadApps()
        selection = .app(AppConfigLoader.standardizePath(read.repo))
    }

    func cancelSetup(_ setup: SetupState) {
        setups.removeAll { $0.id == setup.id }
        if selection == .setup(setup.folder) { selection = states.first.map { .app($0.id) } ?? .active }
    }

    /// Saves a change from the ship settings inspector.
    func save(_ entry: AppEntry, for state: AppReleaseState) throws {
        if !isDemoMode { try AppConfigLoader.saveEntry(entry) }
        let old = state.app
        state.app = entry
        if !isDemoMode, entry.changesDir != old.changesDir || entry.afterShip != old.afterShip { state.refreshQueue() }
    }

    var selectedState: AppReleaseState? {
        switch selection {
        case .app(let id):
            return states.first { $0.id == id }
        case .active:
            if case .currentBuild(let appID) = detailSelection {
                return states.first { $0.id == appID }
            }
            if case .pastBuild(let appID, _) = detailSelection {
                return states.first { $0.id == appID }
            }
            return nil
        default:
            return nil
        }
    }

    func state(for appID: String) -> AppReleaseState? {
        states.first { $0.id == appID }
    }

    func activeJobs(at now: Date = Date()) -> [JobRecord] {
        jobs.filter { job in
            if job.status == .running { return true }
            if job.status == .failed {
                let ref = job.finishedAt ?? job.startedAt
                return now.timeIntervalSince(ref) <= 1800
            }
            return false
        }
    }

    var activeItemCount: Int {
        let activeApps = states.filter { $0.phase.isBusy || $0.phase == .failed || $0.unwatched != nil }.count
        return activeApps + activeJobs().count
    }

    func defaultDetailSelection(for sidebar: SidebarSelection?) -> DetailSelection? {
        switch sidebar {
        case .active:
            if let busy = states.first(where: { $0.phase.isBusy || $0.phase == .failed || $0.unwatched != nil }) {
                return .currentBuild(appID: busy.id)
            }
            if let job = activeJobs().first {
                return .job(jobID: job.id)
            }
            return nil
        case .monitor: return nil
        case .simulators:
            if let first = simulatorPool.simulators.first {
                return .simulator(udid: first.id)
            }
            if let waiter = simulatorPool.waiters.first {
                return .simulatorWaiter(id: waiter.id)
            }
            return nil
        case .app(let id):
            if let st = states.first(where: { $0.id == id }) {
                if !st.hasNothingToShip || st.phase != .ready || st.unwatched != nil || st.queueError != nil || st.snapshot == nil {
                    return .currentBuild(appID: id)
                }
                if let job = jobs(for: st.app).first {
                    return .job(jobID: job.id)
                }
                if let past = st.snapshot?.pastBuilds.first {
                    return .pastBuild(appID: id, buildNumber: past.number)
                }
                return .currentBuild(appID: id)
            }
            return nil
        case .setup(let id):
            return .setup(id)
        case nil:
            return nil
        }
    }

    func jobs(for app: AppEntry, at now: Date = Date()) -> [JobRecord] {
        jobs.filter { job in
            guard job.matches(app: app) else { return false }
            if job.status == .running { return true }
            let ref = job.finishedAt ?? job.startedAt
            return now.timeIntervalSince(ref) <= 1800
        }
    }

    func reloadSimulatorPool() {
        let snap = SimulatorPool.load()
        simulatorPool = snap
        Task.detached(priority: .utility) {
            let enriched = SimulatorPool.enrich(snap)
            await MainActor.run { [weak self] in
                guard let self, !self.isDemoMode else { return }
                if self.simulatorPool.loadedAt == snap.loadedAt {
                    self.simulatorPool = enriched
                }
            }
        }
    }

    func reloadJobs() {
        let fresh = JobStore.loadAll()
        if hasLoadedJobsOnce && !isDemoMode {
            for job in fresh where observedRunningJobIDs.contains(job.id) && job.status != .running {
                if job.elapsedSeconds() >= 10 {
                    if job.status == .succeeded {
                        NSSound(named: NSSound.Name("Glass"))?.play()
                    } else if job.status == .failed {
                        NSSound(named: NSSound.Name("Basso"))?.play()
                    }
                }
            }
        }
        observedRunningJobIDs = Set(fresh.filter { $0.status == .running }.map(\.id))
        hasLoadedJobsOnce = true
        jobs = fresh
    }

    func cancelJob(_ job: JobRecord) {
        JobStore.cancel(job)
        reloadJobs()
    }

    func dismissJob(_ job: JobRecord) {
        JobStore.remove(id: job.id)
        reloadJobs()
    }

    private func startMenuBarTicker() {
        tickerTask?.cancel()
        tickerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                let next = self.computeMenuBarText()
                if next != self.menuBarText {
                    self.menuBarText = next
                }
            }
        }
    }

    private func computeMenuBarText() -> String? {
        if let shipText = activeMenuBarState?.menuBarText() {
            return shipText
        }
        if let job = jobs.first(where: { $0.status == .running }) {
            if let cur = job.current, let tot = job.total, tot > 0 {
                return "\(job.appName) \(cur)/\(tot)"
            }
            let elapsed = job.elapsedSeconds()
            return String(format: "%@ %d:%02d", job.appName, elapsed / 60, elapsed % 60)
        }
        return nil
    }

    private func startWatchers() {
        let fm = FileManager.default
        let configDir = AppConfigLoader.configDirectory
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        configWatcher = PathWatcher(directoryPath: configDir.path) { [weak self] in
            self?.reloadApps()
        }

        let runsDir = RunStore.runsDirectory()
        try? fm.createDirectory(at: runsDir, withIntermediateDirectories: true)
        runsWatcher = PathWatcher(directoryPath: runsDir.path) { [weak self] in
            guard let self else { return }
            for state in self.states {
                state.syncExternalRun()
            }
        }

        let gardenDir = SimulatorPool.defaultRegistryDirectory
        if fm.fileExists(atPath: gardenDir.path) {
            gardenWatcher = PathWatcher(directoryPath: gardenDir.path) { [weak self] in
                self?.reloadSimulatorPool()
            }
        }

        let jobsDir = JobStore.jobsDirectory()
        try? fm.createDirectory(at: jobsDir, withIntermediateDirectories: true)
        jobsWatcher = PathWatcher(directoryPath: jobsDir.path) { [weak self] in
            self?.reloadJobs()
        }

        reconcileRepoWatchers()
    }

    private func reconcileRepoWatchers() {
        let activeIDs = Set(states.map(\.id))
        for key in repoWatchers.keys where !activeIDs.contains(key) {
            repoWatchers.removeValue(forKey: key)
        }
        for key in testfleetDirWatchers.keys where !activeIDs.contains(key) {
            testfleetDirWatchers.removeValue(forKey: key)
        }
        for state in states {
            let repoPath = state.app.repoPath
            if repoWatchers[state.id] == nil {
                repoWatchers[state.id] = PathWatcher(directoryPath: repoPath) { [weak self] in
                    self?.handleRepoDirChange(repoId: state.id)
                }
            }
            attachTestFleetDirWatcherIfPresent(for: state)
        }
    }

    private func attachTestFleetDirWatcherIfPresent(for state: AppReleaseState) {
        guard testfleetDirWatchers[state.id] == nil else { return }
        let dir = (state.app.repoPath as NSString).appendingPathComponent(".testfleet")
        guard FileManager.default.fileExists(atPath: dir) else { return }
        let stateId = state.id
        testfleetDirWatchers[stateId] = PathWatcher(directoryPath: dir) { [weak self] in
            guard let self, let match = self.states.first(where: { $0.id == stateId }) else { return }
            match.syncFromDisk()
        }
    }

    private func handleRepoDirChange(repoId: String) {
        guard let state = states.first(where: { $0.id == repoId }) else { return }
        attachTestFleetDirWatcherIfPresent(for: state)
        let fresh = AppConfigLoader.loadEntry(inDirectory: state.app.repoPath, fallback: state.app)
        if fresh != state.app {
            let queueConfigChanged = fresh.branch != state.app.branch
                || fresh.changesDir != state.app.changesDir
                || fresh.changesWhere != state.app.changesWhere
                || fresh.afterShip != state.app.afterShip
            state.app = fresh
            if queueConfigChanged {
                state.refreshQueue()
            }
        }
    }

    func reloadApps() {
        #if DEBUG
        let entries = isDemoMode ? DebugDemo.entries : AppConfigLoader.loadAll()
        #else
        let entries = AppConfigLoader.loadAll()
        #endif
        let existing = Dictionary(uniqueKeysWithValues: states.map { ($0.id, $0) })
        states = entries.map { entry in
            if let kept = existing[entry.id] {
                let queueConfigChanged = entry.branch != kept.app.branch
                    || entry.changesDir != kept.app.changesDir
                    || entry.changesWhere != kept.app.changesWhere
                    || entry.afterShip != kept.app.afterShip
                kept.app = entry
                if queueConfigChanged {
                    kept.refreshQueue()
                }
                return kept
            }
            let fresh = AppReleaseState(app: entry, isDemoMode: isDemoMode)
            // Mirroring a live release would overwrite the sample failure while checking the window.
            if !isDemoMode {
                fresh.onEnd = { Notifier.runEnded($0) }
                fresh.refreshQueue()
                fresh.syncFromDisk()
            }
            return fresh
        }
        switch selection {
        case .active, .simulators, .monitor:
            break
        case .app(let id) where states.contains(where: { $0.id == id }):
            break
        case .setup(let id) where setup(for: id) != nil:
            break
        default:
            if let saved = UserDefaults.standard.string(forKey: Self.lastSidebarKey),
               let restored = SidebarSelection.from(storageValue: saved),
               isValidSelection(restored)
            {
                selection = restored
                detailSelection = defaultDetailSelection(for: restored)
            } else if let first = states.first {
                selection = .app(first.id)
                detailSelection = defaultDetailSelection(for: .app(first.id))
            } else {
                selection = .active
                detailSelection = defaultDetailSelection(for: .active)
            }
        }
        icons.load(entries)
        if configWatcher != nil {
            reconcileRepoWatchers()
        }
    }

    private static let lastSidebarKey = "testfleet.lastSidebarSelection"

    func persistSelection(_ sel: SidebarSelection?) {
        if let sel {
            UserDefaults.standard.set(sel.storageValue, forKey: Self.lastSidebarKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.lastSidebarKey)
        }
    }

    private func isValidSelection(_ sel: SidebarSelection) -> Bool {
        switch sel {
        case .active: return true
        case .simulators: return hasSimulatorPool
        case .monitor(let id): return portfolio.contains { $0.id == id }
        case .setup(let id): return setup(for: id) != nil
        case .app(let id): return states.contains { $0.id == id }
        }
    }

    func removeRepo(_ app: AppEntry) {
        _ = try? AppConfigLoader.removeRepo(target: app.repoPath)
        reloadApps()
    }

    func refreshAll() {
        for s in states { s.refreshQueue() }
        if !isDemoMode {
            reloadSimulatorPool()
            reloadJobs()
        }
    }

    func isOtherXcodeBusy(excluding id: String) -> Bool {
        states.contains { $0.id != id && $0.phase.isLocalXcode }
    }

    var activeMenuBarState: AppReleaseState? {
        states.first { $0.phase.isBusy }
    }

    var failedMenuBarState: AppReleaseState? {
        states.first { $0.phase == .failed }
    }

    var failedRecentJob: JobRecord? {
        let now = Date()
        return jobs.first { job in
            job.status == .failed && now.timeIntervalSince(job.finishedAt ?? job.startedAt) <= 1800
        }
    }

    var unwatchedMenuBarState: AppReleaseState? {
        states.first { $0.phase == .ready && $0.unwatched != nil }
    }
}

final class TestFleetAppDelegate: NSObject, NSApplicationDelegate {
    var onReopen: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        #if DEBUG
        if DebugDemo.isQuiet { return }
        #endif
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopen?()
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }
}

@main
struct TestFleetApp: App {
    @NSApplicationDelegateAdaptor(TestFleetAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var model = TestFleetModel()
    @AppStorage(Prefs.menuBar) private var showsInMenuBar = true

    var body: some Scene {
        Window("TestFleet", id: "main") {
            TestFleetWindow(model: model)
                .frame(minWidth: Style.minWindowWidth, minHeight: Style.minWindowHeight)
                .onAppear {
                    appDelegate.onReopen = { openWindow(id: "main") }
                }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: Style.defaultWindowWidth, height: Style.defaultWindowHeight)
        .defaultLaunchBehavior(.presented)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check Upstream Shipyard Releases…") { Task { await model.checkForUpdates(isQuiet: false) } }
            }
            CommandGroup(after: .newItem) {
                Button("Add App…") { model.addAppPanel() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Remove App") { if let app = model.selectedState?.app { model.removeRepo(app) } }
                    .disabled(model.selectedState.map(\.phase.isBusy) ?? true)
            }
            SidebarCommands()
            CommandGroup(after: .sidebar) {
                Button(model.showsShipSettings ? "Hide Ship Settings" : "Show Ship Settings") { model.showsShipSettings.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button(model.filterActiveOnly ? "Show All Builds" : "Show Active Only") { model.filterActiveOnly.toggle() }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Button("Refresh") { model.refreshAll() }
                    .keyboardShortcut("r", modifiers: .command)
                Divider()
                Button("Active") { model.selection = .active }
                    .keyboardShortcut("1", modifiers: .command)
                if model.hasSimulatorPool {
                    Button("Simulators") { model.selection = .simulators }
                        .keyboardShortcut("2", modifiers: .command)
                }
                ForEach(Array(model.states.prefix(7).enumerated()), id: \.element.id) { idx, st in
                    Button(st.app.name) { model.selection = .app(st.id) }
                        .keyboardShortcut(KeyEquivalent(Character("\(idx + 3)")), modifiers: .command)
                }
                Divider()
            }
            CommandMenu("Build") { BuildCommands(model: model) }
            CommandGroup(replacing: .help) {
                Link("Upstream Shipyard README", destination: URL(string: Updates.repo + "#readme")!)
            }
        }

        Settings { SettingsView(model: model) }

        MenuBarExtra(isInserted: $showsInMenuBar) {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
    }
}

private struct MenuBarLabel: View {
    let model: TestFleetModel

    var body: some View {
        // The text comes from the model's one-second ticker: a TimelineView here hangs the app at launch.
        if let text = model.menuBarText {
            Text("✦ \(text)")
                .monospacedDigit()
        } else if model.failedMenuBarState != nil || model.failedRecentJob != nil {
            Image(systemName: "exclamationmark.circle.fill")
        } else if model.unwatchedMenuBarState != nil {
            Image(systemName: "clock.badge")
        } else {
            Image(systemName: "shippingbox")
        }
    }
}

private struct MenuBarContent: View {
    @Environment(\.openWindow) private var openWindow
    let model: TestFleetModel

    var body: some View {
        Button("Open TestFleet") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        if !model.simulatorPool.simulators.isEmpty {
            Divider()
            ForEach(model.simulatorPool.simulators) { sim in
                Button {
                    model.selection = .simulators
                    model.detailSelection = .simulator(udid: sim.id)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    let status = sim.lease.map { "\($0.project) · \($0.purpose)" } ?? "Free"
                    Text("\(sim.name) — \(status)")
                }
            }
        }
        let runningJobs = model.jobs.filter { $0.status == .running }
        if !runningJobs.isEmpty {
            Divider()
            ForEach(runningJobs) { job in
                Button {
                    if let matched = model.states.first(where: { job.matches(app: $0.app) }) {
                        model.selection = .app(matched.id)
                    } else {
                        model.selection = .active
                    }
                    model.detailSelection = .job(jobID: job.id)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    let suffix: String = if let c = job.current, let t = job.total, t > 0 {
                        "\(c)/\(t)"
                    } else {
                        "running"
                    }
                    Text("\(job.appName) — \(job.title) (\(suffix))")
                }
            }
        }
        Divider()
        ForEach(model.states) { item in
            Button {
                model.selection = .app(item.id)
                model.detailSelection = .currentBuild(appID: item.id)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                let summary: String = if item.phase.isBusy {
                    item.statusLine
                } else if item.phase == .failed {
                    "Failed"
                } else if item.unwatched != nil {
                    "With Apple"
                } else if item.phase == .live, item.waitingCount == 0 {
                    "Live"
                } else {
                    "\(item.waitingCount) queued"
                }
                Text("\(item.app.name) — \(summary)")
            }
        }
        Divider()
        Button("Refresh Queues") { model.refreshAll() }
        Button("Quit TestFleet") { NSApp.terminate(nil) }
    }
}
