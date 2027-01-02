import AppKit
import TestFleetCore
import SwiftUI

// Mail-style v3: 3-column NavigationSplitView (grouped Sidebar -> 3-line Build/Job List -> flat Detail).

struct TestFleetWindow: View {
    @Bindable var model: TestFleetModel

    @Environment(\.openSettings) private var openSettings
    @State private var width = Style.defaultWindowWidth
    /// The sidebar was hidden to make room, so it comes back when the ship settings close.
    @State private var selectedBuild: String?
    @State private var didHideSidebar = false

    var body: some View {
        Group {
            if model.isFirstLaunch && model.monitored == nil {
                NavigationSplitView(columnVisibility: $model.columnVisibility) {
                    sidebar
                } detail: {
                    TabView {
                        LocalFleet(configure:{ model.add(folder:$0) }).tabItem { Label("This Mac",systemImage:"desktopcomputer") }
                        WelcomeView(model:model).tabItem { Label("Connect Apple",systemImage:"apple.logo") }
                    }
                }
            } else {
                columns
            }
        }
        .sheet(isPresented: $model.isAddingKey) { KeySheet(model: model) }
        .confirmationDialog(
            model.shipRequest?.shipTitle ?? "Ship",
            isPresented: Binding(get: { model.shipRequest != nil }, set: { if !$0 { model.shipRequest = nil } }),
            titleVisibility: .visible,
            presenting: model.shipRequest
        ) { state in
            Button("Ship") { model.shipNow(state) }
            Button("Cancel", role: .cancel) {}
        } message: { state in
            Text("Uploads \(state.app.name) to TestFlight for \(state.app.asc.betaGroup). An uploaded build can’t be taken back.")
        }
        .alert(model.notice?.title ?? "", isPresented: Binding(
            get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }
        ), presenting: model.notice) { notice in
            if let url = notice.url {
                Button("Download") { NSWorkspace.shared.open(url) }
                Button("Later", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: { Text($0.detail) }
        .task {
            while !Task.isCancelled && !model.isDemoMode {
                if let rows = (try? await MonitoredApp.workspace()) ?? (try? MonitoredApp.load()) { model.portfolio = rows }
                try? await Task.sleep(for:.seconds(45))
            }
        }
        .onAppear { model.openSettings = { openSettings() } }
    }

    private var sidebar: some View {
        SidebarColumn(model: model)
            .navigationSplitViewColumnWidth(
                min: Style.sidebarMinWidth,
                ideal: Style.sidebarWidth,
                max: Style.sidebarMaxWidth
            )
    }

    private var columns: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            sidebar
        } content: {
            Group {
                if let app = model.monitored { MonitorList(app:app,selected:$selectedBuild) }
                else { ContentListColumn(model:model) }
            }
                .navigationSplitViewColumnWidth(
                    min: Style.listMinWidth,
                    ideal: Style.listWidth,
                    max: Style.listMaxWidth
                )
        } detail: {
            Group {
                if let app = model.monitored { MonitorDetail(app:app,selected:selectedBuild).id(app.id) }
                else { DetailColumn(model:model) }
            }
                .navigationSplitViewColumnWidth(min: Style.detailMinWidth, ideal: Style.defaultWindowWidth)
                .inspector(isPresented: $model.showsShipSettings) {
                    ShipSettingsView(model: model)
                        .inspectorColumnWidth(
                            min: Style.inspectorMinWidth, ideal: Style.inspectorWidth, max: Style.inspectorMaxWidth
                        )
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; makeRoom() }
        .onChange(of: model.showsShipSettings, initial: true) { makeRoom() }
        // In the sidebar, so the toolbar's trailing edge is free for the main button.
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search builds")
        .onChange(of: model.selection) { _, next in
            model.persistSelection(next)
            model.detailSelection = model.defaultDetailSelection(for: next)
        }
        .onChange(of: model.selectedState?.snapshot) { _, _ in
            syncDetailSelectionForIdleApp()
        }
    }

    private func makeRoom() {
        if model.showsShipSettings, width < Style.fourColumnWidth, model.columnVisibility == .all {
            model.columnVisibility = .doubleColumn
            didHideSidebar = true
        } else if didHideSidebar, !model.showsShipSettings || width >= Style.fourColumnWidth {
            model.columnVisibility = .all
            didHideSidebar = false
        }
    }

    /// If the selected app finishes loading with nothing to ship, select its top past build so
    /// the middle list highlight and detail pane stay in sync.
    private func syncDetailSelectionForIdleApp() {
        guard case .app(let appID) = model.selection,
              case .currentBuild(let detailAppID) = model.detailSelection,
              appID == detailAppID,
              let st = model.state(for: appID),
              st.hasNothingToShip,
              st.phase == .ready,
              st.unwatched == nil,
              let latestPast = st.snapshot?.pastBuilds.first
        else { return }
        model.detailSelection = .pastBuild(appID: appID, buildNumber: latestPast.number)
    }
}

// MARK: - Column 1: Grouped Sidebar

private struct SidebarColumn: View {
    @State private var feedback = false
    @State private var local = false
    @State private var overview: WorkTarget?
    private struct WorkTarget: Identifiable { let id: String }
    @State private var target: WorkTarget?
    private func work(_ id: String?) {
        target = WorkTarget(id: id ?? "")
    }
    @Bindable var model: TestFleetModel

    var body: some View {
        List(selection: $model.selection) {
            Section("Workspace") {
                Button { local = true } label: {
                    Label("Apps on this Mac", systemImage:"internaldrive")
                        .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .sheet(isPresented:$local) {
                    VStack {
                        LocalFleet(configure:{ local = false; model.add(folder:$0) })
                        Button("Done"){ local = false }.keyboardShortcut(.cancelAction).padding(.bottom)
                    }.frame(width:760,height:590)
                }
                Button { if FleetEndpoint.origin == nil { local = true } else { overview = WorkTarget(id: "overview") } } label: {
                    Label("Home", systemImage:"square.grid.2x2")
                        .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .background {
                    Button("Search TestFleet") { overview = WorkTarget(id: "search") }
                        .keyboardShortcut("k", modifiers:.command)
                        .frame(width:0,height:0).clipped().accessibilityHidden(true)
                }
                .sheet(item:$overview) { target in
                    VStack {
                        let selectedApp = model.monitored?.id ?? model.selectedState?.app.asc.appId
                        WorkPanel(id:target.id == "productionList" ? nil : selectedApp,section:target.id)
                        Button("Done") { overview = nil }.keyboardShortcut(.cancelAction).padding(.bottom)
                    }.frame(minWidth:780,idealWidth:930,minHeight:560,idealHeight:685)
                }

                if FleetEndpoint.origin != nil && !model.isDemoMode {
                    Button { overview = WorkTarget(id:"updateList") } label: {
                        HStack {
                            Label("Updates",systemImage:"arrow.triangle.2.circlepath")
                            Spacer()
                            let count = model.portfolio.filter { $0.updateNotice != nil }.count
                            if count > 0 { SidebarCount(text:String(count)) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button { overview = WorkTarget(id:"productionList") } label: {
                        Label("App Store",systemImage:"storefront")
                            .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }

                HStack(spacing: Style.spaceSM) {
                    Image(systemName: "waveform.path.ecg")
                        .font(Style.glyph)
                        .foregroundStyle(model.selection == .active ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                        .frame(width: Style.appIconSize, height: Style.appIconSize)
                        .accessibilityHidden(true)
                    Text("Activity")
                        .font(Style.body)
                        .lineLimit(1)
                    Spacer(minLength: Style.spaceXS)
                    SidebarSlot {
                        if model.activeItemCount > 0 {
                            SidebarCount(text: "\(model.activeItemCount)")
                        }
                    }
                    .help("Builds and jobs that are running, failed or with Apple")
                }
                .tag(SidebarSelection.active)

                Button { feedback = true } label: {
                    Label("Feedback", systemImage: "tray.full")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $feedback) { FeedbackInbox() }

                Button { if FleetEndpoint.origin == nil { local = true } else { overview = WorkTarget(id:"machines") } } label: {
                    Label("Machines",systemImage:"desktopcomputer")
                        .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .sheet(item:$target,onDismiss:{
                    if let apps = try? MonitoredApp.load() { model.portfolio = apps }
                }) { selected in
                    VStack {
                        WorkPanel(id:selected.id)
                        Button("Done"){ target = nil }.keyboardShortcut(.cancelAction).padding(.bottom)
                    }.frame(width:870,height:640)
                }
                if model.hasSimulatorPool {
                    HStack(spacing: Style.spaceSM) {
                        Image(systemName: "ipad.and.iphone")
                            .font(Style.glyph)
                            .foregroundStyle(model.selection == .simulators ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                            .frame(width: Style.appIconSize, height: Style.appIconSize)
                            .accessibilityHidden(true)
                        Text("Simulators")
                            .font(Style.body)
                            .lineLimit(1)
                        Spacer(minLength: Style.spaceXS)
                        SidebarSlot {
                            if model.simulatorPool.busyCount > 0 || !model.simulatorPool.waiters.isEmpty {
                                SidebarCount(text: model.simulatorPool.sidebarSummary)
                            }
                        }
                        .help("Simulators in use")
                    }
                    .tag(SidebarSelection.simulators)
                }
            }

            Section {
                ForEach(model.states) { item in
                    let remote = model.portfolio.first { $0.id == item.app.asc.appId }
                    SidebarAppRow(
                        item: item,
                        title: remote?.name ?? item.app.name,
                        icon: remote?.image ?? model.icons.image(for: item.app),
                        jobs: model.jobs(for: item.app),
                        isSelected: model.selection == .app(item.id)
                    )
                    .tag(SidebarSelection.app(item.id))
                    .contextMenu {
                        Button("Changes & Macs") { work(item.app.asc.appId) }
                        Button("Refresh Queue") { item.refreshQueue() }
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: item.app.repoPath)
                        }
                        Divider()
                        Button("Remove from TestFleet", role: .destructive) {
                            model.removeRepo(item.app)
                        }
                    }
                }
                ForEach(model.portfolio.filter { app in
                    !model.isDemoMode && !model.states.contains { $0.app.asc.appId == app.id } &&
                    (model.searchText.isEmpty || app.name.localizedCaseInsensitiveContains(model.searchText) ||
                     app.builds.contains { $0.number.contains(model.searchText) })
                }) { app in
                    HStack(spacing:Style.spaceSM) {
                        AppIconTile(name:app.name,icon:app.image)
                        Text(app.name).font(Style.body).lineLimit(1)
                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle()).tag(SidebarSelection.monitor(app.id))
                        .contextMenu { Button("Changes & Macs") { work(app.id) } }
                }
                ForEach(model.setups) { setup in
                    HStack(spacing: Style.spaceSM) {
                        AppIconTile(name: setup.name, icon: model.icons.image(at: setup.folder))
                        Text(setup.name)
                            .font(Style.body)
                            .lineLimit(1)
                        Spacer(minLength: Style.spaceXS)
                        Text("Setup")
                            .font(Style.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(SidebarSelection.setup(setup.folder))
                    .contextMenu {
                        Button("Cancel Setup") { model.cancelSetup(setup) }
                    }
                }
            } header: {
                HStack(spacing: Style.spaceSM) {
                    Text("Apps")
                    Spacer()
                    Button { model.addAppPanel() } label: {
                        SidebarSlot { Image(systemName: "plus") }
                            .contentShape(Rectangle())
                            .accessibilityLabel("Add an app")
                    }
                    .buttonStyle(.borderless)
                    .help("Add an app (⌘O)")
                    .padding(.trailing, Style.sidebarHeaderOutset) // the plus sits over the slots below
                }
            }
        }
        .listStyle(.sidebar)
        .contentMargins(.top, Style.spaceSM, for: .scrollContent)
    }
}

/// The end of a sidebar row. A mark, a count and the plus share one center line; anything wider grows to the left.
private struct SidebarSlot<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .frame(minWidth: Style.sidebarSlotWidth, minHeight: Style.sidebarSlotWidth)
    }
}

private struct SidebarCount: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Style.caption)
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(.secondary)
    }
}

private struct SidebarAppRow: View {
    let item: AppReleaseState
    let title: String
    let icon: NSImage?
    let jobs: [JobRecord]
    let isSelected: Bool

    var body: some View {
        HStack(spacing: Style.spaceSM) {
            AppIconTile(name: title, icon: icon)
            Text(title)
                .font(Style.body)
                .lineLimit(1)
            Spacer(minLength: Style.spaceXS)
            SidebarSlot { trailing }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if item.phase == .failed || jobs.contains(where: { $0.status == .failed }) {
            StatusMark(kind: .failed, isSelected: isSelected)
        } else if item.phase.isBusy || jobs.contains(where: { $0.status == .running }) {
            StatusMark(kind: .running, isSelected: isSelected, isQuiet: true)
        } else if item.unwatched != nil {
            StatusMark(kind: .withApple, isSelected: isSelected)
        } else if item.waitingCount > 0 {
            SidebarCount(text: "\(item.waitingCount)")
                .help("\(item.waitingCount) \(item.waitingCount == 1 ? "commit" : "commits") to ship")
        }
    }
}

/// A shape for each state, so none of them depends on color.
struct StatusMark: View {
    enum Kind { case queued, running, failed, withApple }
    let kind: Kind
    var isSelected = false
    /// Gray, for the sidebar, where color is kept for what needs the owner.
    var isQuiet = false

    var body: some View {
        Image(systemName: symbol)
            .font(Style.statusMark)
            .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : isQuiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(color))
            .frame(width: Style.statusMarkSize, height: Style.statusMarkSize)
            .accessibilityLabel(label)
    }

    private var symbol: String {
        switch kind {
        case .queued: "circle"
        case .running: "arrow.up.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .withApple: "clock"
        }
    }

    private var color: Color {
        switch kind {
        case .queued, .running: Style.accent
        case .failed: Style.bad
        case .withApple: Style.warn
        }
    }

    private var label: String {
        switch kind {
        case .queued: "Queued"
        case .running: "Running"
        case .failed: "Failed"
        case .withApple: "With Apple"
        }
    }
}

private struct AppIconTile: View {
    let name: String
    let icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(Style.captionStrong)
                    .foregroundStyle(Style.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Style.inset)
                    .overlay(
                        RoundedRectangle(cornerRadius: Style.radiusSM, style: .continuous)
                            .strokeBorder(Style.line, lineWidth: Style.hairline)
                    )
            }
        }
        .frame(width: Style.appIconSize, height: Style.appIconSize)
        .clipShape(RoundedRectangle(cornerRadius: Style.radiusSM, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: - Column 2: Mail-Style 3-Line List

private struct ListRowItem: Identifiable {
    let selection: DetailSelection
    let leadMark: LeadMark
    let title: String
    let dateText: String
    let dateTone: DateTone
    let subtitle: String
    let preview: String
    let isActiveOrQueued: Bool

    var id: DetailSelection { selection }

    enum LeadMark {
        case none
        case checking
        case status(StatusMark.Kind)
    }

    enum DateTone {
        case muted
        case accent
        case bad
        case warn
    }
}

private struct ContentListColumn: View {
    @Bindable var model: TestFleetModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let items = buildItems(at: context.date)
            Group {
                if items.isEmpty {
                    QuietEmptyView(
                        title: emptyTitle,
                        detail: emptyDetail
                    )
                } else {
                    List(items, selection: $model.detailSelection) { row in
                        MailListRow(row: row, isSelected: model.detailSelection == row.selection)
                            .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                            .tag(row.selection)
                            .listRowInsets(EdgeInsets(
                                top: Style.spaceSM,
                                leading: Style.spaceXS,
                                bottom: Style.spaceSM,
                                trailing: Style.spaceMD
                            ))
                            .listRowSeparator(.visible)
                            .contextMenu { rowContextMenu(for: row.selection) }
                    }
                    .listStyle(.inset)
                }
            }
            .navigationTitle(columnTitle)
            .navigationSubtitle(columnSubtitle(count: items.count))
            .safeAreaInset(edge:.top,spacing:0) {
                if !model.isDemoMode, case .app(let id) = model.selection,
                   let state = model.state(for:id),
                   let app = model.portfolio.first(where:{ $0.id == state.app.asc.appId }) {
                    AppStoreEntry(app:app)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    Button {
                        model.filterActiveOnly.toggle()
                    } label: {
                        ToolbarIconLabel(
                            title: model.filterActiveOnly ? "Show All" : "Filter Active",
                            systemImage: "line.3.horizontal.decrease",
                            isActive: model.filterActiveOnly
                        )
                    }
                    .help(model.filterActiveOnly ? "Showing active and queued only" : "Filter active and queued")
                }
            }
        }
    }

    private var columnTitle: String {
        switch model.selection {
        case .active: return "Active"
        case .monitor: return "TestFlight"
        case .simulators: return "Simulators"
        case .app(let id): return model.state(for: id)?.app.name ?? "TestFleet"
        case .setup(let id): return model.setup(for: id)?.name ?? "TestFleet"
        case nil: return "TestFleet"
        }
    }

    private func columnSubtitle(count: Int) -> String {
        switch model.selection {
        case .active:
            return "\(count) \(count == 1 ? "item" : "items")"
        case .monitor: return "Monitoring"
        case .simulators:
            let busy = model.simulatorPool.busyCount
            let total = model.simulatorPool.simulators.count
            return total == 0 ? "No pool" : "\(busy) of \(total) in use"
        case .app(let id):
            if let st = model.state(for: id) {
                return "\(count) \(count == 1 ? "item" : "items") · origin/\(st.app.branch)"
            }
            return ""
        case .setup:
            return "Setting up"
        case nil:
            return ""
        }
    }

    private var emptyTitle: String {
        if !model.searchText.isEmpty { return "No Matches" }
        if model.filterActiveOnly { return "Nothing Active" }
        switch model.selection {
        case .active: return "All Quiet"
        case .simulators: return "No Simulators"
        case .app, .setup, .monitor: return "No Builds"
        case nil: return "No Apps"
        }
    }

    private var emptyDetail: String {
        if !model.searchText.isEmpty { return "No items match “\(model.searchText)”." }
        if model.filterActiveOnly { return "Turn off the filter to view earlier builds." }
        switch model.selection {
        case .active: return "No builds or local CLI jobs are running."
        case .simulators: return "This Mac has no shared simulator pool."
        case .setup: return "This app isn’t set up yet."
        case .app, .monitor: return "No queued changes or past builds found."
        case nil: return "Click + to add an app."
        }
    }

    private func buildItems(at now: Date) -> [ListRowItem] {
        var rows: [ListRowItem] = []

        switch model.selection {
        case .active:
            for st in model.states where st.phase.isBusy || st.phase == .failed || st.unwatched != nil {
                rows.append(makeCurrentBuildRow(st, prefixAppName: true))
            }
            for job in model.activeJobs(at: now) {
                rows.append(makeJobRow(job, at: now, prefixAppName: true))
            }

        case .monitor: break
        case .simulators:
            for sim in model.simulatorPool.simulators {
                let leased = sim.lease != nil
                let dateText: String = if let lease = sim.lease {
                    formatClock(lease.elapsedSeconds(at: now))
                } else {
                    "Free"
                }
                let sub: String = if let lease = sim.lease {
                    "In use · \(lease.project)" + (lease.purpose.isEmpty ? "" : " · \(lease.purpose)")
                } else {
                    (sim.booted ? "Booted (unleased)" : "Shut down") + " · \(sim.displayDevice)"
                }
                let preview: String = if let lease = sim.lease {
                    [sim.displayDevice, sim.formattedSize, "PID \(lease.holderPid)"]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                } else {
                    [sim.formattedSize, "Ready for agent or release run"]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                }
                let mark: ListRowItem.LeadMark = if let lease = sim.lease {
                    lease.isHolderAlive ? .status(.running) : .status(.failed)
                } else {
                    .none
                }
                let dateTone: ListRowItem.DateTone = if let lease = sim.lease {
                    lease.isHolderAlive ? .accent : .bad
                } else {
                    .muted
                }
                rows.append(ListRowItem(
                    selection: .simulator(udid: sim.id),
                    leadMark: mark,
                    title: sim.name,
                    dateText: dateText,
                    dateTone: dateTone,
                    subtitle: sub,
                    preview: preview,
                    isActiveOrQueued: leased
                ))
            }
            for (idx, waiter) in model.simulatorPool.waiters.enumerated() {
                rows.append(ListRowItem(
                    selection: .simulatorWaiter(id: waiter.id),
                    leadMark: .status(.withApple),
                    title: "Queue #\(idx + 1) · \(waiter.project)",
                    dateText: formatClock(waiter.waitingSeconds(at: now)),
                    dateTone: .warn,
                    subtitle: waiter.purpose.isEmpty ? "Waiting for simulator" : waiter.purpose,
                    preview: "\(waiter.deviceClass.lowercased() == "ipad" ? "iPad" : "iPhone") simulator requested",
                    isActiveOrQueued: true
                ))
            }

        case .app(let id):
            if let st = model.state(for: id) {
                let showCurrent = !st.hasNothingToShip || st.phase != .ready || st.unwatched != nil || st.queueError != nil || st.snapshot == nil
                if showCurrent {
                    rows.append(makeCurrentBuildRow(st, prefixAppName: false))
                }
                for job in model.jobs(for: st.app, at: now) {
                    rows.append(makeJobRow(job, at: now, prefixAppName: false))
                }
                let currentNum = st.titleBuild ?? Int.max
                let past = (st.snapshot?.pastBuilds ?? []).filter { !showCurrent || $0.number < currentNum }.prefix(20)
                for build in past {
                    let appleText = build.appleSeconds.map { "\(PipelineFormat.minutes($0)) with Apple" } ?? "TestFlight"
                    let timeOnly = build.uploadedAt.formatted(date: .omitted, time: .shortened)
                    rows.append(ListRowItem(
                        selection: .pastBuild(appID: st.id, buildNumber: build.number),
                        leadMark: .none,
                        title: "Build \(build.number)",
                        dateText: Self.shortDate(build.uploadedAt, now: now),
                        dateTone: .muted,
                        subtitle: "\(st.snapshot?.version ?? "") · \(appleText)".trimmingCharacters(in: CharacterSet(charactersIn: " ·")),
                        preview: "\(build.sha) · \(timeOnly)",
                        isActiveOrQueued: false
                    ))
                }
            }

        case .setup(let id):
            if let setup = model.setup(for: id), let read = setup.setup {
                rows.append(ListRowItem(
                    selection: .setup(id), leadMark: .status(.queued),
                    title: "Build \((read.facts.build ?? 0) + 1)", dateText: "Setup", dateTone: .accent,
                    subtitle: "\(read.facts.version) · origin/\(read.branch)",
                    preview: read.isReady ? "Ready to add" : "Finish setup to ship", isActiveOrQueued: true
                ))
            }

        case nil:
            break
        }

        if model.filterActiveOnly {
            rows = rows.filter(\.isActiveOrQueued)
        }
        let q = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            rows = rows.filter {
                $0.title.lowercased().contains(q)
                    || $0.subtitle.lowercased().contains(q)
                    || $0.preview.lowercased().contains(q)
            }
        }
        return rows
    }

    private func makeCurrentBuildRow(_ st: AppReleaseState, prefixAppName: Bool) -> ListRowItem {
        let baseTitle = st.titleBuild.map { "Build \($0)" } ?? st.app.name
        let title = prefixAppName ? "\(st.app.name) · \(baseTitle)" : baseTitle

        let mark: ListRowItem.LeadMark
        let dateText: String
        let dateTone: ListRowItem.DateTone
        let sub: String
        let preview: String

        if st.phase == .failed {
            mark = .status(.failed)
            dateText = "Failed"
            dateTone = .bad
            sub = "\(st.snapshot?.version ?? "") · \(st.retryTitle)".trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
            preview = st.failureGuide?.preview ?? st.error ?? "Build failed"
        } else if st.phase.isBusy {
            mark = .status(.running)
            dateText = st.phase.shortLabel
            dateTone = .accent
            sub = [st.snapshot?.version, st.activeFact].compactMap { $0 }.joined(separator: " · ")
            preview = [st.snapshot?.commit, st.runStartedAt.map { "Started \(PipelineFormat.clock($0))" }]
                .compactMap { $0 }.joined(separator: " · ")
        } else if st.unwatched != nil {
            mark = .status(.withApple)
            dateText = "With Apple"
            dateTone = .warn
            sub = "Not watching · Resume to finish"
            preview = st.commits.first?.title ?? "Uploaded to App Store Connect"
        } else if let err = st.queueError {
            mark = .status(.failed)
            dateText = "Offline"
            dateTone = .bad
            sub = "origin/\(st.app.branch)"
            preview = err
        } else if st.snapshot == nil {
            mark = .checking
            dateText = "Checking"
            dateTone = .muted
            sub = "origin/\(st.app.branch)"
            preview = "Fetching latest commits…"
        } else if st.phase == .live {
            mark = .none
            dateText = "Live"
            dateTone = .muted
            sub = "\(st.snapshot?.version ?? "") · Live on TestFlight".trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
            preview = st.commits.first?.title ?? "Approved and available to testers."
        } else {
            mark = .status(.queued)
            dateText = "Queued"
            dateTone = .accent
            let count = st.waitingCount
            let countText = "\(count) \(count == 1 ? "commit" : "commits")"
            sub = [st.snapshot?.version, "origin/\(st.app.branch)", countText].compactMap { $0 }.joined(separator: " · ")
            preview = st.commits.first?.title ?? "Ready to ship"
        }

        return ListRowItem(
            selection: .currentBuild(appID: st.id),
            leadMark: mark,
            title: title,
            dateText: dateText,
            dateTone: dateTone,
            subtitle: sub,
            preview: preview,
            isActiveOrQueued: true
        )
    }

    private func makeJobRow(_ job: JobRecord, at now: Date, prefixAppName: Bool) -> ListRowItem {
        let title = prefixAppName ? "\(job.appName) · \(job.title)" : job.title
        let mark: ListRowItem.LeadMark = switch job.status {
        case .running: .status(.running)
        case .failed: .status(.failed)
        default: .none
        }
        let dateText: String = switch job.status {
        case .running: formatClock(job.elapsedSeconds(at: now))
        case .succeeded: "Done"
        case .failed: "Failed"
        case .cancelled: "Stopped"
        }
        let dateTone: ListRowItem.DateTone = switch job.status {
        case .running: .accent
        case .failed: .bad
        default: .muted
        }
        let sub: String = if let cur = job.current, let tot = job.total, tot > 0 {
            "Local CLI job · \(cur.formatted()) / \(tot.formatted())"
        } else {
            "Local CLI job · \(job.source)"
        }
        return ListRowItem(
            selection: .job(jobID: job.id),
            leadMark: mark,
            title: title,
            dateText: dateText,
            dateTone: dateTone,
            subtitle: sub,
            preview: job.lastLine.map { splitLogLine($0).message } ?? "Running…",
            isActiveOrQueued: job.status == .running || job.status == .failed
        )
    }

    @ViewBuilder
    private func rowContextMenu(for selection: DetailSelection) -> some View {
        switch selection {
        case .currentBuild(let appID):
            if let st = model.state(for: appID) {
                Button("Refresh Queue") { st.refreshQueue() }
                if let sha = st.unwatched?.commit ?? st.snapshot?.commit, !sha.isEmpty {
                    Button("Copy Commit SHA") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(sha, forType: .string)
                    }
                }
                if let logPath = RunStore.loadLatest(appName: st.app.name)?.logPath {
                    Button("Open Log") { NSWorkspace.shared.open(URL(fileURLWithPath: logPath)) }
                }
            }
        case .pastBuild(let appID, let buildNumber):
            if let st = model.state(for: appID),
               let build = st.snapshot?.pastBuilds.first(where: { $0.number == buildNumber })
            {
                Button("Copy Commit SHA") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(build.sha, forType: .string)
                }
                Button("Refresh Queue") { st.refreshQueue() }
                if let run = RunStore.listRuns(limit: 40, appName: st.app.name).first(where: { $0.buildNumber == buildNumber }) {
                    Button("Open Log") { NSWorkspace.shared.open(URL(fileURLWithPath: run.logPath)) }
                }
            }
        case .job(let jobID):
            if let job = model.jobs.first(where: { $0.id == jobID }) {
                if let path = job.logPath {
                    Button("Open Log") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                }
                if job.status == .running {
                    Button("Stop Job", role: .destructive) { model.cancelJob(job) }
                } else {
                    Button("Dismiss") { model.dismissJob(job) }
                }
            }
        case .simulator(let udid):
            if let sim = model.simulatorPool.simulators.first(where: { $0.id == udid }) {
                if sim.lease != nil {
                    Button("Open Simulator") { _ = try? SimulatorPool.openSimulator(udid: sim.id) }
                } else {
                    Button("Slim") {
                        Task.detached {
                            _ = try? SimulatorPool.slim(udidOrName: sim.id)
                            await MainActor.run { model.reloadSimulatorPool() }
                        }
                    }
                    .disabled(sim.booted)
                }
            }
        case .simulatorWaiter, .setup:
            EmptyView()
        }
    }

    private func formatClock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func shortDate(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return sameYear
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.defaultDigits).day().year(.twoDigits))
    }

    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "Yesterday, \(time)"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = sameYear
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
        return "\(day), \(time)"
    }
}

private struct MailListRow: View {
    let row: ListRowItem
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: Style.spaceXS) {
            leadMarkView
                .frame(width: Style.statusMarkSize, alignment: .center)
                .padding(.top, Style.leadMarkTopPad)

            VStack(alignment: .leading, spacing: Style.spaceXS / 2) {
                HStack(alignment: .firstTextBaseline, spacing: Style.spaceSM) {
                    Text(row.title)
                        .font(Style.bodyStrong)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: Style.spaceXS)
                    Text(row.dateText)
                        .font(row.dateTone == .muted ? Style.caption : Style.captionStrong)
                        .monospacedDigit()
                        .foregroundStyle(dateStyle)
                        .lineLimit(1)
                }

                Text(row.subtitle)
                    .font(Style.subbody)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(row.preview)
                    .font(Style.subbody)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    private var dateStyle: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(.secondary) }
        switch row.dateTone {
        case .muted: return AnyShapeStyle(.secondary)
        case .accent: return AnyShapeStyle(Style.accentText)
        case .bad: return AnyShapeStyle(Style.bad)
        case .warn: return AnyShapeStyle(Style.warn)
        }
    }

    @ViewBuilder
    private var leadMarkView: some View {
        switch row.leadMark {
        case .none:
            Color.clear.frame(width: Style.statusMarkSize, height: Style.statusMarkSize)
        case .checking:
            ProgressView()
                .controlSize(.mini)
        case .status(let kind):
            StatusMark(kind: kind, isSelected: isSelected)
        }
    }
}

// MARK: - Column 3: Detail Router

private struct DetailColumn: View {
    private func portfolioApp(_ state: AppReleaseState) -> MonitoredApp? {
        guard !model.isDemoMode else { return nil }
        return model.portfolio.first { $0.id == state.app.asc.appId }
    }

    @ViewBuilder private func shortcuts(_ app: MonitoredApp?, build: BetaBuild?) -> some View {
        if let app {
            VStack(alignment:.leading,spacing:6) {
                if let build {
                    Text("TestFlight · " + build.version + " (" + build.number + ") · " + build.badge).font(.callout.bold())
                }
                ReleaseShortcuts(app:app,build:build)
            }.padding(.horizontal,16).padding(.vertical,10).background(.bar)
        }
    }

    @Bindable var model: TestFleetModel

    var body: some View {
        switch model.detailSelection {
        case .currentBuild(let appID):
            if let st = model.state(for: appID) {
                let app = portfolioApp(st)
                ReleaseDetailView(item: st, model: model)
                    .id(st.id)
                    .safeAreaInset(edge:.top,spacing:0) {
                        shortcuts(app,build:app?.iosBuild(number:st.titleBuild,version:st.snapshot?.version))
                    }
            } else {
                QuietEmptyView(title: "No Build Selected", detail: "Choose a build or job from the list.")
            }

        case .pastBuild(let appID, let buildNumber):
            if let st = model.state(for: appID),
               let build = st.snapshot?.pastBuilds.first(where: { $0.number == buildNumber })
            {
                let app = portfolioApp(st)
                let upload = app?.iosBuild(number:build.number)
                let isUpToDateLatest = st.hasNothingToShip
                    && st.phase == .ready
                    && st.snapshot?.lastBuild == build.number
                PastBuildDetailView(
                    app: st.app,
                    version: upload?.version ?? st.snapshot?.version,
                    build: build,
                    upload: upload,
                    isRefreshing: st.isRefreshing,
                    isUpToDateLatest: isUpToDateLatest
                )
                .id("\(appID)-\(buildNumber)")
                .safeAreaInset(edge:.top,spacing:0) {
                    shortcuts(app,build:upload)
                }
            } else {
                QuietEmptyView(title: "No Build Selected", detail: "Choose a build or job from the list.")
            }

        case .job(let jobID):
            if let job = model.jobs.first(where: { $0.id == jobID }) {
                JobDetailView(job: job, model: model)
                    .id(job.id)
            } else {
                QuietEmptyView(title: "Job Finished", detail: "This local CLI job is no longer in the list.")
            }

        case .simulator(let udid):
            if let sim = model.simulatorPool.simulators.first(where: { $0.id == udid }) {
                SimulatorDetailView(sim: sim, model: model)
                    .id(sim.id)
            } else {
                QuietEmptyView(title: "No Simulator Selected", detail: "Choose a simulator from the pool.")
            }

        case .simulatorWaiter(let id):
            if let waiter = model.simulatorPool.waiters.first(where: { $0.id == id }) {
                SimulatorWaiterDetailView(waiter: waiter)
                    .id(waiter.id)
            } else {
                QuietEmptyView(title: "No Waiter Selected", detail: "This agent has already acquired a simulator.")
            }

        case .setup(let id):
            if let setup = model.setup(for: id) {
                SetupDetailView(setup: setup, model: model)
                    .id(id)
            } else {
                QuietEmptyView(title: "No App Selected", detail: "Choose an app from the sidebar.")
            }

        case nil:
            QuietEmptyView(
                title: model.states.isEmpty ? "No Apps Yet" : "No Build Selected",
                detail: model.states.isEmpty
                    ? "Click + to add an app."
                    : "Choose a build or job from the list to inspect its pipeline and notes."
            )
        }
    }
}

// MARK: - Current Build Detail (Flat, Edge-to-Edge)

private struct ReleaseDetailView: View {
    @Bindable var item: AppReleaseState
    @Bindable var model: TestFleetModel

    @State private var flash: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
    @State private var isLogExpanded = ProcessInfo.processInfo.environment["TESTFLEET_DEMO_LOG"] != nil
    #else
    @State private var isLogExpanded = false
    #endif

    var body: some View {
        Group {
            if item.queueError == nil && (item.snapshot == nil || item.hasNothingToShip) {
                VStack(alignment: .leading, spacing: 0) {
                    headerBar
                        .padding(.horizontal, Style.gutter)
                        .padding(.top, Style.spaceMD)

                    if item.snapshot == nil {
                        QuietEmptyView(
                            title: "Checking origin/\(item.app.branch)…",
                            detail: "Fetching latest queue and build history."
                        )
                    } else {
                        QuietEmptyView(
                            title: "Nothing to Ship",
                            detail: "No changes on origin/\(item.app.branch) since Build \(item.snapshot?.lastBuild ?? 0)."
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        headerBar

                        if let message = item.queueError, item.phase == .ready {
                            FlatErrorSection(
                                title: "Couldn’t check origin/\(item.app.branch)",
                                detail: message,
                                actionTitle: "Try Again",
                                action: { item.refreshQueue() }
                            )
                        } else {
                            pipelineSection
                            // A build picked up again after the branch moved on has no list to show.
                            if !item.commits.isEmpty { commitsSection }
                            draftProblem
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
        .toolbar { toolbarContent }
    }

    private var headerBar: some View {
        DetailHeaderBar(
            title: item.titleBuild.map { "Build \($0)" } ?? item.app.name,
            badge: statusBadge,
            metaParts: metaParts,
            commit: item.unwatched?.commit ?? item.snapshot?.commit,
            isRefreshing: item.isRefreshing,
            copiedFlash: flash == "sha",
            onCopyCommit: { sha in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(sha, forType: .string)
                showFlash("sha")
            }
        )
    }

    private var metaParts: [String] {
        var parts: [String] = []
        if item.titleBuild != nil {
            parts.append([item.app.name, item.snapshot?.version].compactMap { $0 }.joined(separator: " "))
        }
        parts.append("origin/\(item.app.branch)")
        return parts
    }

    private var statusBadge: DetailBadge? {
        if item.phase == .failed { return DetailBadge(text: "Failed", tone: .bad) }
        if item.phase == .live { return DetailBadge(text: "Live on TestFlight", tone: .good) }
        if item.phase.isBusy { return nil } // the pipeline right below says which step
        if item.unwatched != nil { return DetailBadge(text: "With Apple", tone: .warn) }
        if item.queueError != nil { return DetailBadge(text: "Offline", tone: .bad) }
        if item.hasNothingToShip { return DetailBadge(text: "Up to Date", tone: .neutral) }
        return DetailBadge(text: "Ready for TestFlight", tone: .neutral)
    }

    // MARK: Native Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToTrailingEdge()
        ToolbarItemGroup(placement: .automatic) {
            if !item.hasNothingToShip, !item.commits.isEmpty {
                Button {
                    item.copyCommits()
                    showFlash("notes")
                } label: {
                    ToolbarIconLabel(
                        title: flash == "notes" ? "Copied" : "Copy Commits",
                        systemImage: flash == "notes" ? "checkmark" : "square.on.square"
                    )
                }
                .help("Copy the commits in this build (⇧⌘C)")
            }

            Button {
                model.openLog(item)
            } label: {
                ToolbarIconLabel(title: "Open Log", systemImage: "doc.text")
            }
            .disabled(!model.hasLog(item))
            .help("Open the full log (⌘L)")
        }

        ShipSettingsToggle(model: model)
        MainButtonGap()

        ToolbarItemGroup(placement: .automatic) {
            if item.phase == .live {
                Button("Next Build") { item.startNextBuild() }
                    .disabled(item.isRunActive || item.externalRunID != nil)
                    .help("Show the next build")
                if item.app.hooks?.draftCommand != nil || item.app.hooks?.openAfterDraftUrl != nil {
                    Button(draftTitle) { item.runDraftHook() }
                        .buttonStyle(.borderedProminent)
                        .disabled(item.hookStatus == "Saving draft…")
                }
            } else if item.phase.isBusy {
                Button(item.stopTitle) { item.stop() }
                    .help(item.phase.isTimerPhase
                        ? "Stop watching (⌘.). The build stays with Apple and you can resume it later."
                        : "Stop this run (⌘.). Nothing is pushed.")
            } else if let main = model.mainAction(for: item) {
                if item.phase == .ready, let parked = item.unwatched, item.hasMovedPastUnwatched {
                    Button("Skip Build \(parked.buildNumber)") { item.skipUnwatched() }
                }
                if item.phase == .failed, item.isDryRun {
                    Button("Dismiss") { item.dismissDryRun() }
                        .help("Leave this dry run and go back to the build")
                }
                Button(main.title, action: main.run)
                    .buttonStyle(.borderedProminent)
                    .disabled(!main.isEnabled)
                    .help("\(main.title) (⌘↩)")
            }
        }
    }

    private var draftTitle: String {
        switch item.hookStatus {
        case "Saving draft…": "Saving Draft…"
        case "Draft saved.": "Draft Saved"
        default: "Draft & Open Admin"
        }
    }

    // MARK: Flat Pipeline

    private var pipelineSection: some View {
        TimelineView(.periodic(from: .now, by: Style.noteRefreshSeconds)) { context in
            let steps = item.pipelineSteps
            let focus = steps.first { $0.status == .active || $0.status == .failed || $0.status == .unwatched }?.id

            FlatSection(
                title: "Release steps",
                note: item.pipelineNote(at: context.date),
                shortNote: item.pipelineNote(at: context.date, isShort: true)
            ) {
                if let note = item.dryRunNote {
                    HStack(spacing: Style.spaceSM) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(Style.caption)
                            .foregroundStyle(Style.good)
                            .accessibilityHidden(true)
                        Text(note)
                            .font(Style.subbody)
                            .foregroundStyle(Style.secondary)
                    }
                    .padding(.bottom, Style.spaceMD)
                }
                if item.phase != .failed, let message = item.error {
                    FlatInlineError(text: message, copied: flash == "err") { copyError(message) }
                }

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(steps) { step in
                        let isFocus = step.id == focus
                        VStack(alignment: .leading, spacing: 0) {
                            StepRow(step: step)
                            if isFocus {
                                focusDetail(for: step)
                            }
                        }
                        .padding(.horizontal, isFocus ? Style.spaceMD : 0)
                        .background(
                            isFocus ? Style.inset : Color.clear,
                            in: RoundedRectangle(cornerRadius: Style.radiusSM, style: .continuous)
                        )
                        .padding(.horizontal, isFocus ? -Style.spaceMD : 0)
                    }
                }

                if focus == nil, !item.logLines.isEmpty {
                    VStack(alignment: .leading, spacing: Style.spaceSM) {
                        logToggle
                        if isLogExpanded { LogConsole(lines: item.logLines) }
                    }
                    .padding(.leading, Style.keyline)
                    .padding(.top, Style.spaceSM)
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: Style.focusSeconds), value: focus)
        }
    }

    /// The step's own words say what is happening; Xcode's raw lines stay behind this.
    private var logToggle: some View {
        Button(isLogExpanded ? "Hide Log" : "Show Log") {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { isLogExpanded.toggle() }
        }
        .buttonStyle(.link)
        .font(Style.subbody)
    }

    @ViewBuilder
    private func focusDetail(for step: PipelineStep) -> some View {
        let hasLog = !item.logLines.isEmpty
        if step.status != .active || hasLog || step.progress != nil || step.isWaiting {
            VStack(alignment: .leading, spacing: Style.spaceSM) {
                if let progress = step.progress {
                    ProgressLine(fraction: progress)
                } else if step.isWaiting {
                    WaitingLine()
                }
                if step.status == .failed {
                    FailureDetail(item: item, flash: flash, isLogExpanded: $isLogExpanded,
                                  copyError: copyError, showFlash: showFlash, openLog: { model.openLog(item) })
                        .id(item.error)
                } else {
                    if step.status == .unwatched {
                        Text(item.unwatched?.applePhase == .live
                            ? "Resume runs the hook and the push."
                            : "Resume waits for Apple, then runs the hook and the push.")
                            .font(Style.subbody)
                            .foregroundStyle(Style.secondary)
                    }
                    if hasLog { logToggle }
                }
                if isLogExpanded, hasLog {
                    LogConsole(lines: item.logLines)
                }
            }
            .padding(.leading, Style.keyline)
            .padding(.bottom, Style.spaceMD)
        }
    }

    // MARK: In this build

    private var commitsSection: some View {
        let count = item.commits.count
        return FlatSection(title: "Changes since the last upload", note: "\(count) \(count == 1 ? "commit" : "commits")") {
            CommitList(commits: item.commits)
        }
    }

    @ViewBuilder
    private var draftProblem: some View {
        if let status = item.hookStatus, status.hasPrefix("Draft error") {
            Text(status)
                .font(Style.caption)
                .foregroundStyle(Style.bad)
                .textSelection(.enabled)
                .padding(.top, Style.spaceSM)
        }
    }

    private func copyError(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showFlash("err")
    }

    private func showFlash(_ key: String) {
        flash = key
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            if flash == key { flash = nil }
        }
    }
}

// MARK: - Earlier Build Detail

private struct PastBuildDetailView: View {
    let app: AppEntry
    let version: String?
    let build: PastBuild
    let upload: BetaBuild?
    let isRefreshing: Bool
    let isUpToDateLatest: Bool

    @State private var flash: String?
    @State private var savedRun: RunRecord?

    private var uploadBadge: DetailBadge {
        if upload?.live == true { return DetailBadge(text:"Live on TestFlight",tone:.good) }
        if upload?.expired == true { return DetailBadge(text:"TestFlight expired",tone:.neutral) }
        return DetailBadge(text:"TestFlight upload",tone:.neutral)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DetailHeaderBar(
                    title: "Build \(build.number)",
                    badge: uploadBadge,
                    metaParts: [
                        [app.name, savedRun?.version ?? version].compactMap { $0 }.joined(separator: " "),
                        "origin/\(app.branch)"
                    ],
                    commit: build.sha,
                    isRefreshing: isRefreshing,
                    copiedFlash: flash == "sha",
                    onCopyCommit: copySha
                )

                FlatSection(title: "Release Summary", note: ContentListColumn.when(build.uploadedAt)) {
                    VStack(spacing: 0) {
                        HairlineRule()
                        KeyValueRow(key: "Uploaded", value: ContentListColumn.when(build.uploadedAt))
                        HairlineRule()
                        KeyValueRow(
                            key: "Apple processing & review",
                            value: build.appleSeconds.map { PipelineFormat.minutes($0) } ?? "—"
                        )
                        HairlineRule()
                        KeyValueRow(key: "Commit", value: build.sha, isMono: true)
                        HairlineRule()
                    }

                    if isUpToDateLatest {
                        HStack(spacing: Style.spaceXS) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(Style.caption)
                                .foregroundStyle(Style.good)
                            Text("Up to date · No new commits on origin/\(app.branch) since Build \(build.number).")
                                .font(Style.subbody)
                                .foregroundStyle(Style.secondary)
                        }
                        .padding(.top, Style.spaceMD)
                    }
                }

                if let run = savedRun, !run.steps.isEmpty {
                    FlatSection(title: "Recorded Pipeline", note: run.source.uppercased()) {
                        VStack(spacing: 0) {
                            ForEach(run.steps, id: \.step) { step in
                                HStack(spacing: Style.spaceMD) {
                                    Image(systemName: step.status == "failed" ? "xmark.circle.fill" : "checkmark")
                                        .font(Style.glyph)
                                        .foregroundStyle(step.status == "failed" ? Style.bad : Style.secondary)
                                        .frame(width: Style.glyphSize)
                                    Text(step.step.rawValue.capitalized)
                                        .font(Style.body)
                                        .foregroundStyle(Style.ink)
                                        .frame(width: Style.stepNameWidth, alignment: .leading)
                                    Text(step.detail ?? step.status)
                                        .font(Style.body)
                                        .foregroundStyle(Style.secondary)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if let end = step.finishedAt {
                                        Text(PipelineFormat.duration(end.timeIntervalSince(step.startedAt)))
                                            .font(Style.subbody)
                                            .monospacedDigit()
                                            .foregroundStyle(Style.secondary)
                                    }
                                }
                                .frame(minHeight: Style.stepRowHeight)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Style.gutter)
            .padding(.top, Style.spaceMD)
            .padding(.bottom, Style.space2XL)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Style.canvas)
        .toolbar {
            ToTrailingEdge()
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    copySha(build.sha)
                } label: {
                    ToolbarIconLabel(
                        title: flash == "sha" ? "Copied" : "Copy Commit",
                        systemImage: flash == "sha" ? "checkmark" : "square.on.square"
                    )
                }
                .help("Copy commit SHA")

                if let logPath = savedRun?.logPath {
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
                    } label: {
                        ToolbarIconLabel(title: "Open Log", systemImage: "doc.text")
                    }
                    .help("Open saved run log")
                }
            }
        }
        .task {
            let runs = RunStore.listRuns(limit: 40, appName: app.name)
            savedRun = runs.first { $0.buildNumber == build.number }
        }
    }

    private func copySha(_ sha: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sha, forType: .string)
        flash = "sha"
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            if flash == "sha" { flash = nil }
        }
    }
}

// MARK: - Shared Mail-v3 Detail Components

struct ToolbarIconLabel: View {
    let title: String
    let systemImage: String
    var isActive: Bool = false

    var body: some View {
        Image(systemName: systemImage)
            .imageScale(.medium)
            .foregroundStyle(isActive ? AnyShapeStyle(Style.accent) : AnyShapeStyle(.primary))
            .accessibilityLabel(title)
    }
}

struct DetailBadge {
    enum Tone { case neutral, active, good, bad, warn }
    let text: String
    let tone: Tone

    var foreground: Color {
        switch tone {
        case .neutral: Style.secondary
        case .active: Style.accentText
        case .good: Style.good
        case .bad: Style.bad
        case .warn: Style.warn
        }
    }

    var background: Color {
        switch tone {
        case .neutral: Style.inset
        case .active: Style.accentTint
        case .good: Style.goodTint
        case .bad: Style.badTint
        case .warn: Style.warnTint
        }
    }
}

struct DetailHeaderBar: View {
    let title: String
    let badge: DetailBadge?
    let metaParts: [String]
    var commit: String? = nil
    var isRefreshing: Bool = false
    var copiedFlash: Bool = false
    var onCopyCommit: ((String) -> Void)? = nil
    @State private var isHoveringCommit = false

    var body: some View {
        VStack(alignment: .leading, spacing: Style.spaceXS) {
            HStack(alignment: .firstTextBaseline, spacing: Style.spaceSM) {
                Text(title)
                    .font(Style.detailTitle)
                    .tracking(Style.detailTitleTracking)
                    .monospacedDigit()
                    .foregroundStyle(Style.ink)

                if let badge {
                    Text(badge.text)
                        .font(Style.captionStrong)
                        .foregroundStyle(badge.foreground)
                        .padding(.horizontal, Style.pillPadH)
                        .padding(.vertical, Style.pillPadV)
                        .background(badge.background, in: Capsule())
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: Style.spaceXS) {
                ForEach(Array(metaParts.enumerated()), id: \.offset) { idx, part in
                    if idx > 0 {
                        Text("·").foregroundStyle(Style.tertiary)
                    }
                    Text(part)
                        .font(part.hasPrefix("origin/") ? Style.subbodyMono : Style.subbody)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .monospacedDigit()
                }
                if let commit, !commit.isEmpty {
                    Text("·").foregroundStyle(Style.tertiary)
                    Button {
                        onCopyCommit?(commit)
                    } label: {
                        HStack(spacing: Style.spaceXS) {
                            Text(isRefreshing ? "Checking…" : copiedFlash ? "Copied" : commit)
                                .font(Style.subbodyMono)
                            if isHoveringCommit || copiedFlash {
                                Image(systemName: copiedFlash ? "checkmark" : "square.on.square")
                                    .font(Style.glyphSmall)
                            }
                        }
                        .foregroundStyle(isHoveringCommit || copiedFlash ? Style.ink : Style.secondary)
                        .padding(.horizontal, Style.spaceXS)
                        .padding(.vertical, Style.pillPadV)
                        .background(
                            isHoveringCommit ? Style.hover : Color.clear,
                            in: RoundedRectangle(cornerRadius: Style.radiusSM, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { isHoveringCommit = $0 }
                    .help("Copy commit")
                }
            }
            .foregroundStyle(Style.secondary)
        }
        .padding(.bottom, Style.spaceLG)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { HairlineRule() }
    }
}

struct FlatSection<Content: View>: View {
    let title: String
    var note: String? = nil
    /// Shown when the note doesn't fit beside the title.
    var shortNote: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Style.spaceSM) {
                Text(title)
                    .font(Style.subbodyStrong)
                    .foregroundStyle(Style.secondary)
                    .fixedSize()
                ViewThatFits(in: .horizontal) {
                    if let note { Text(note) }
                    if let shortNote { Text(shortNote) }
                }
                .font(Style.caption)
                .monospacedDigit()
                .foregroundStyle(Style.tertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.bottom, Style.spaceSM)

            content
        }
        .padding(.top, Style.sectionGap)
    }
}

struct HairlineRule: View {
    var body: some View {
        Rectangle()
            .fill(Style.line)
            .frame(height: Style.hairline)
            .accessibilityHidden(true)
    }
}

struct KeyValueRow: View {
    let key: String
    let value: String
    var isMono: Bool = false

    var body: some View {
        HStack(spacing: Style.spaceMD) {
            Text(key)
                .font(Style.body)
                .foregroundStyle(Style.secondary)
            Spacer(minLength: Style.spaceSM)
            Text(value)
                .font(isMono ? Style.mono : Style.body)
                .monospacedDigit()
                .foregroundStyle(Style.ink)
                .textSelection(.enabled)
        }
        .frame(minHeight: Style.stepRowHeight)
    }
}

struct QuietEmptyView: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: Style.spaceXS) {
            Text(title)
                .font(Style.quietEmptyTitle)
                .foregroundStyle(Style.tertiary)
            Text(detail)
                .font(Style.body)
                .foregroundStyle(Style.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(Style.space2XL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Style.canvas)
    }
}

private struct FlatErrorSection: View {
    let title: String
    let detail: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Style.spaceSM) {
            Text(title)
                .font(Style.bodyStrong)
                .foregroundStyle(Style.bad)
            Text(detail)
                .font(Style.mono)
                .foregroundStyle(Style.secondary)
                .textSelection(.enabled)
            Button(actionTitle, action: action)
                .buttonStyle(.bordered)
                .padding(.top, Style.spaceXS)
        }
        .padding(.top, Style.sectionGap)
    }
}

private struct FlatInlineError: View {
    let text: String
    let copied: Bool
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Style.spaceSM) {
            Text(text)
                .font(Style.mono)
                .foregroundStyle(Style.bad)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy Error", action: onCopy)
                .buttonStyle(.link)
                .font(Style.subbody)
        }
        .padding(Style.spaceMD)
        .background(Style.inset, in: RoundedRectangle(cornerRadius: Style.radiusSM, style: .continuous))
        .padding(.bottom, Style.spaceMD)
    }
}

// MARK: - Pipeline & Log Rows

private struct FailureDetail: View {
    let item: AppReleaseState
    let flash: String?
    @Binding var isLogExpanded: Bool
    let copyError: (String) -> Void
    let showFlash: (String) -> Void
    let openLog: () -> Void
    @State private var details = false

    var body: some View {
        let guide = item.failureGuide
        VStack(alignment: .leading, spacing: Style.spaceSM) {
            if let guide {
                Text(verbatim: guide.summary)
                    .font(Style.body)
                    .textSelection(.enabled)
                VStack(alignment: .leading, spacing: Style.spaceXS) {
                    ForEach(guide.steps.indices, id: \.self) { index in
                        HStack(alignment: .firstTextBaseline, spacing: Style.spaceXS) {
                            Text("\(index + 1).")
                                .foregroundStyle(Style.secondary)
                                .monospacedDigit()
                            Text(verbatim: guide.steps[index])
                                .textSelection(.enabled)
                        }
                    }
                }
                .font(Style.body)
            } else {
                diagnostic
                    .foregroundStyle(Style.bad)
            }
            if let note = item.retryNote {
                Text(note)
                    .font(Style.subbody)
                    .foregroundStyle(Style.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Style.spaceLG) {
                    action(guide?.action)
                    controls(guide)
                }
                VStack(alignment: .leading, spacing: Style.spaceSM) {
                    action(guide?.action)
                    controls(guide)
                }
            }
            if details, guide != nil {
                diagnostic
                    .foregroundStyle(Style.secondary)
            }
            if details || guide == nil || isLogExpanded {
                HStack(spacing: Style.spaceLG) {
                    if !item.logLines.isEmpty {
                        Button(isLogExpanded ? "Hide Log" : "Show Log") { isLogExpanded.toggle() }
                    }
                    Button("Open Log", action: openLog)
                }
            }
        }
        .buttonStyle(.link)
        .font(Style.subbody)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var diagnostic: some View {
        Text(verbatim: item.error ?? "Failed")
            .font(Style.mono)
            .textSelection(.enabled)
    }

    private func controls(_ guide: BuildFailure?) -> some View {
        HStack(spacing: Style.spaceLG) {
            Button(flash == "err" ? "Copied" : "Copy Error") { copyError(item.error ?? "") }
            if guide != nil {
                Button(details ? "Hide Details" : "Show Details") {
                    details.toggle()
                    if !details { isLogExpanded = false }
                }
            }
        }
    }

    @ViewBuilder
    private func action(_ action: BuildFailure.Action?) -> some View {
        switch action {
        case .developer:
            Link("Open Apple Developer ↗", destination: URL(string: "https://developer.apple.com/account/resources/identifiers/list")!)
        case .testFlight:
            if let id = UInt64(item.app.asc.appId),
               let url = URL(string: "https://appstoreconnect.apple.com/apps/\(id)/testflight/ios") {
                Link("Open TestFlight ↗", destination: url)
            }
        case .copy(let label, let value):
            Button(flash == "value" ? "Copied" : label) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                showFlash("value")
            }
        case nil:
            EmptyView()
        }
    }
}

private struct StepRow: View {
    let step: PipelineStep
    /// Too narrow for a guess at the time as well as what the step does.
    @State private var isNarrow = false

    var body: some View {
        HStack(spacing: Style.spaceMD) {
            StepGlyph(status: step.status)
                .frame(width: Style.glyphSize, alignment: .center)
            Text(step.name)
                .font(isStrong ? Style.bodyStrong : Style.body)
                .foregroundStyle(nameColor)
                .frame(width: Style.stepNameWidth, alignment: .leading)
            Text(step.fact)
                .font(step.status == .failed ? Style.bodyStrong : Style.body)
                .monospacedDigit()
                .foregroundStyle(factColor)
                .padding(.vertical, Style.spaceXS)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            time
                .font(Style.subbody)
                .monospacedDigit()
                .foregroundStyle(step.status == .active ? Style.ink : step.status == .pending ? Style.tertiary : Style.secondary)
        }
        .frame(minHeight: Style.stepRowHeight)
        .onGeometryChange(for: Bool.self) { $0.size.width < Style.stepTimeMinRow } action: { isNarrow = $0 }
        .accessibilityElement(children: .combine)
    }

    private var isStrong: Bool {
        step.status == .active || step.status == .failed || step.status == .live || step.status == .unwatched
    }

    private var nameColor: Color {
        switch step.status {
        case .pending: Style.tertiary
        case .done: Style.secondary
        default: Style.ink
        }
    }

    private var factColor: Color {
        switch step.status {
        case .pending: Style.tertiary
        case .done: Style.secondary
        case .active, .unwatched: Style.ink
        case .failed: Style.bad
        case .live: Style.good
        }
    }

    @ViewBuilder
    private var time: some View {
        if let start = step.startedAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(PipelineFormat.duration(context.date.timeIntervalSince(start)))
            }
        } else if let duration = step.duration {
            Text(PipelineFormat.duration(duration))
        } else if let clock = step.clock {
            Text(PipelineFormat.clock(clock))
        } else if let estimate = step.estimate, !isNarrow {
            Text(estimate)
        }
    }
}

private struct StepGlyph: View {
    let status: StepStatus

    var body: some View {
        Group {
            switch status {
            case .pending:
                Circle()
                    .strokeBorder(Style.faint, lineWidth: Style.ringStroke)
                    .frame(width: Style.ringSize, height: Style.ringSize)
            case .active:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Running")
            case .done:
                Image(systemName: "checkmark")
                    .font(Style.glyph)
                    .foregroundStyle(Style.secondary)
                    .accessibilityLabel("Done")
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .font(Style.glyph)
                    .foregroundStyle(Style.bad)
                    .accessibilityLabel("Failed")
            case .live:
                Image(systemName: "checkmark.circle.fill")
                    .font(Style.glyph)
                    .foregroundStyle(Style.good)
                    .accessibilityLabel("Live")
            case .unwatched:
                Image(systemName: "clock")
                    .font(Style.glyph)
                    .foregroundStyle(Style.warn)
                    .accessibilityLabel("Not watching")
            }
        }
        .frame(width: Style.glyphSize, height: Style.glyphSize)
    }
}

struct ProgressLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Style.line)
                Capsule()
                    .fill(Style.accent)
                    .frame(width: max(0, geo.size.width * min(1, fraction)))
                    .animation(.linear(duration: 0.2), value: fraction)
            }
        }
        .frame(height: Style.progressHeight)
        .accessibilityHidden(true)
    }
}

/// A piece of the bar sliding along the track: working, with no percent to show yet.
private struct WaitingLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(paused: reduceMotion)) { context in
                let piece = geo.size.width * Style.waitingBarShare
                let turn = context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: Style.waitingBarSeconds) / Style.waitingBarSeconds
                ZStack(alignment: .leading) {
                    Capsule().fill(Style.line)
                    if !reduceMotion {
                        Capsule()
                            .fill(Style.accent)
                            .frame(width: piece)
                            .offset(x: -piece + (geo.size.width + piece) * turn)
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: Style.progressHeight)
        .accessibilityHidden(true)
    }
}

func splitLogLine(_ line: String) -> (stamp: String, message: String) {
    guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return ("", line) }
    let stamp = String(line[line.index(after: line.startIndex)..<end])
    let message = line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
    return (stamp, message)
}

struct LogConsole: View {
    let lines: [String]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    let parts = splitLogLine(line)
                    let isBad = parts.message.contains("error:") || parts.message.hasPrefix("Failed")
                    Text("\(Text(parts.stamp).foregroundStyle(Style.tertiary))  \(parts.message)")
                        .font(Style.mono)
                        .foregroundStyle(isBad ? Style.bad : Style.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .textSelection(.enabled)
            .padding(Style.spaceMD)
        }
        .defaultScrollAnchor(.bottom)
        .frame(height: Style.consoleHeight)
        .background(Style.well, in: RoundedRectangle(cornerRadius: Style.radiusSM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Style.radiusSM, style: .continuous)
                .strokeBorder(Style.line, lineWidth: Style.hairline)
        )
    }
}

// MARK: - In This Build

/// The commits a build carries, newest first. A first build can carry a whole history, so a long list starts short.
private struct CommitList: View {
    let commits: [QueuedCommit]
    @State private var showsAll = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(showsAll ? commits[...] : commits.prefix(Style.commitsShown)) { commit in
                HStack(alignment: .firstTextBaseline, spacing: Style.spaceMD) {
                    Text(verbatim: commit.title)
                        .font(Style.body)
                        .foregroundStyle(Style.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(commit.shortSHA)
                        .font(Style.mono)
                        .foregroundStyle(Style.tertiary)
                }
                .textSelection(.enabled)
                .padding(.vertical, Style.commitPadV)
            }
            if !showsAll, commits.count > Style.commitsShown {
                Button("Show All \(commits.count)") { showsAll = true }
                    .buttonStyle(.link)
                    .font(Style.subbody)
                    .padding(.top, Style.spaceSM)
            }
        }
    }
}

// MARK: - Phase Short Labels

private extension ReleasePhase {
    var shortLabel: String {
        switch self {
        case .ready: "Ready"
        case .testing: "Testing"
        case .archiving: "Archiving"
        case .uploading: "Uploading"
        case .processing: "Processing"
        case .review: "In Review"
        case .live: "Live"
        case .failed: "Failed"
        }
    }
}
