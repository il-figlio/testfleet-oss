import AppKit
import TestFleetCore
import SwiftUI

/// The one thing to do next with an app: ship, retry or resume. The toolbar and the Build menu share it.
struct MainAction {
    let title: String
    let isEnabled: Bool
    let run: @MainActor () -> Void
}

extension AppReleaseState {
    var stopTitle: String { phase.isTimerPhase ? "Stop Watching" : "Stop" }
    var shipTitle: String { displayBuild.map { "Ship Build \($0)" } ?? "Ship Build" }
    func stop() { phase.isTimerPhase ? stopWatching() : cancel() }
}

extension TestFleetModel {
    func mainAction(for item: AppReleaseState) -> MainAction? {
        let busyElsewhere: @MainActor () -> Bool = { [weak self] in self?.isOtherXcodeBusy(excluding: item.id) ?? false }
        if item.phase == .failed {
            return MainAction(title: item.retryTitle, isEnabled: true) { item.retry(isOtherXcodeBusy: busyElsewhere) }
        }
        guard item.phase == .ready else { return nil }
        if item.unwatched != nil {
            return MainAction(title: item.resumeTitle, isEnabled: !item.isRunActive) { item.resumeUnwatched(isOtherXcodeBusy: busyElsewhere) }
        }
        guard !item.hasNothingToShip else { return nil }
        return MainAction(title: item.shipTitle, isEnabled: item.snapshot != nil && item.queueError == nil) { [weak self] in self?.ship(item) }
    }

    func canDryRun(_ item: AppReleaseState) -> Bool {
        item.phase == .ready && item.unwatched == nil && !item.isRunActive && item.snapshot != nil && item.queueError == nil
    }

    /// Asks first when Settings says to.
    func ship(_ item: AppReleaseState) {
        if Prefs.needsConfirmation(item.id) { shipRequest = item } else { shipNow(item) }
    }

    func shipNow(_ item: AppReleaseState) {
        shipRequest = nil
        guard !isDemoMode else { return }
        Prefs.noteConfirmed(item.id)
        Notifier.askOnce()
        item.ship { [weak self] in self?.isOtherXcodeBusy(excluding: item.id) ?? false }
    }

    func hasLog(_ item: AppReleaseState) -> Bool {
        !item.logLines.isEmpty || RunStore.loadLatest(appName: item.app.name) != nil
    }

    func openLog(_ item: AppReleaseState) {
        let path = RunStore.loadLatest(appName: item.app.name)?.logPath ?? RunStore.latestLogURL().path
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}

/// Everything the toolbar does is here too, because a toolbar can be hidden.
struct BuildCommands: View {
    let model: TestFleetModel

    var body: some View {
        let item = model.selectedState
        let main = item.flatMap { model.mainAction(for: $0) }
        Button(main?.title ?? "Ship Build") { main?.run() }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(main?.isEnabled != true)
        Button("Dry Run") {
            guard let item else { return }
            item.dryRun { model.isOtherXcodeBusy(excluding: item.id) }
        }
        .keyboardShortcut(.return, modifiers: [.command, .shift])
        .disabled(item.map { !model.canDryRun($0) } ?? true)
        Button(item?.stopTitle ?? "Stop") { item?.stop() }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(item?.phase.isBusy != true)
        Divider()
        Button("Copy Commits") { item?.copyCommits() }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(item?.commits.isEmpty ?? true)
        Button("Open Log") { if let item { model.openLog(item) } }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(item.map { !model.hasLog($0) } ?? true)
        Button("Open in App Store Connect") {
            if let item { AppStoreConnectPage.testFlight(appId: item.app.asc.appId).open() }
        }
        .disabled(item == nil)
    }
}

/// Comes first in a detail toolbar and pushes the rest to the trailing edge, where macOS puts the main button.
struct ToTrailingEdge: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible, placement: .automatic)
        } else {
            ToolbarItem(placement: .automatic) { Spacer() }
        }
    }
}

/// Gives the main button its own glass, apart from the icons before it.
struct MainButtonGap: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) { ToolbarSpacer(.fixed, placement: .automatic) }
    }
}

struct ShipSettingsToggle: ToolbarContent {
    @Bindable var model: TestFleetModel

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) { ToolbarSpacer(.fixed, placement: .automatic) }
        ToolbarItem(placement: .automatic) {
            Button {
                model.showsShipSettings.toggle()
            } label: {
                ToolbarIconLabel(title: "Ship Settings", systemImage: "slider.horizontal.3", isActive: model.showsShipSettings)
            }
            .help("How this app ships (⌥⌘I)")
        }
    }
}
