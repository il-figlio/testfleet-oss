import TestFleetCore
import SwiftUI

extension AfterShip {
    var title: String {
        switch self {
        case .push: "Push"
        case .pullRequest: "Pull request"
        case .tag: "Tag only"
        case .nothing: "Nothing"
        }
    }

    func detail(build: Int, branch: String) -> String {
        switch self {
        case .push: "Pushes the new build number to \(branch) after Apple approves."
        case .pullRequest: "For a protected \(branch). TestFleet pushes the branch testfleet/build-\(build) and the tag testflight/\(build), never \(branch)."
        case .tag: "Adds the tag testflight/\(build) to the commit that shipped. No commit."
        case .nothing: "Writes nothing to the repo. This Mac remembers what shipped."
        }
    }
}

/// How the selected app ships, in an inspector. Saves to its `release.json`.
struct ShipSettingsView: View {
    @Bindable var model: TestFleetModel

    var body: some View {
        if let state = model.selectedState {
            ShipSettingsForm(item: state, model: model)
                .id(state.id)
        } else {
            QuietEmptyView(title: "No App Selected", detail: "Choose a build to see how it ships.")
        }
    }
}

private struct ShipSettingsForm: View {
    let item: AppReleaseState
    let model: TestFleetModel
    @State private var groups: [String] = []
    @State private var changesFolder: String?
    @State private var isUnpushed = false
    @State private var problem: String?

    var body: some View {
        let app = item.app
        let after = app.afterShip ?? .push
        Form {
            Section {
                Picker("After it ships", selection: choice(\.afterShip, default: .push)) {
                    ForEach(AfterShip.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                note(after.detail(build: item.displayBuild ?? 1, branch: app.branch))
            }
            // Only a repo's own draft command reads these.
            if app.hooks?.draftCommand != nil {
                Section {
                    Picker("Draft notes", selection: Binding(
                        get: { app.changesDir ?? "" }, set: { new in save { $0.changesDir = new.isEmpty ? nil : new } }
                    )) {
                        if let folder = app.changesDir ?? changesFolder { Text("From \(folder)").tag(folder) }
                        Text("From commits").tag("")
                    }
                    note(app.changesDir.map { "What the Draft hook gets: one file for each change, in the \($0) folder." }
                        ?? "Commit titles since the last build.")
                }
            }
            Section {
                Picker("Tests", selection: Binding(
                    get: { !app.skipsTests }, set: { new in save { $0.runTests = new ? nil : false } }
                )) {
                    Text("Every build").tag(true)
                    Text("Skip").tag(false)
                }
                note(app.skipsTests ? "Builds go out untested." : "The \(app.scheme) scheme on \(app.simulatorName). A test that fails is tried once more.")
            }
            Section {
                Picker("Owner group", selection: Binding(
                    get: { app.asc.betaGroup }, set: { new in save { $0.asc.betaGroup = new } }
                )) {
                    ForEach(groups.contains(app.asc.betaGroup) ? groups : [app.asc.betaGroup] + groups, id: \.self) { Text($0).tag($0) }
                }
                note("Owner only · Verified before and after upload.")
            }
            if let hooks = app.hooks {
                Section("Hooks") {
                    hook("After live", hooks.latestJsonPath.map { "Updates \($0)" })
                    hook("Then runs", hooks.postLiveCommand)
                    hook("Draft", hooks.draftCommand)
                    hook("Before upload", hooks.archiveCheckCommand)
                }
            }
            Section {
                if let problem {
                    note(problem).foregroundStyle(Style.bad)
                }
                if isUnpushed {
                    Label("Commit and push release.json. TestFleet ships from origin/\(app.branch), which still has the old choices.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(Style.subbody)
                        .foregroundStyle(Style.warn)
                } else {
                    note("Saved in release.json")
                }
            }
        }
        .pickerStyle(.radioGroup)
        .formStyle(.grouped)
        .disabled(item.phase.isBusy)
        .task(id: item.snapshot?.commit) { await load() }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Style.caption)
            .foregroundStyle(Style.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func hook(_ name: String, _ value: String?) -> some View {
        if let value {
            VStack(alignment: .leading, spacing: Style.spaceXS) {
                Text(name)
                    .font(Style.caption)
                    .foregroundStyle(Style.secondary)
                Text(value)
                    .font(Style.mono)
                    .foregroundStyle(Style.ink)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
    }

    private func choice<Value>(_ key: WritableKeyPath<AppEntry, Value?>, default fallback: Value) -> Binding<Value> {
        Binding(get: { item.app[keyPath: key] ?? fallback }, set: { new in save { $0[keyPath: key] = new } })
    }

    private func save(_ change: (inout AppEntry) -> Void) {
        var entry = item.app
        change(&entry)
        do {
            try model.save(entry, for: item)
            problem = nil
            Task { await load() }
        } catch {
            problem = "Couldn’t save release.json. \(error.localizedDescription)"
        }
    }

    private func load() async {
        guard !model.isDemoMode else {
            (groups, changesFolder) = (["Friends", "Internal"], "changes")
            return
        }
        let app = item.app
        let read = await Task.detached { () -> (String?, Bool) in
            (ProjectReader.changesFolder(in: app.repoPath), AppConfigLoader.hasUnpushedManifest(app))
        }.value
        (changesFolder, isUnpushed) = read
        if groups.isEmpty, let client = try? AppStoreConnectClient(config: app.asc),
           let found = try? await client.testerGroups(appId: app.asc.appId) {
            groups = found.map(\.name)
        }
    }
}
