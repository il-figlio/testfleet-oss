import AppKit
import TestFleetCore
import SwiftUI

// MARK: - Simulator Detail (Mail v3)

struct SimulatorDetailView: View {
    let sim: PoolSimulator
    @Bindable var model: TestFleetModel

    @State private var busyAction: String?
    @State private var errorMessage: String?
    @State private var confirmRelease = false
    @State private var confirmSlim = false
    @State private var confirmErase = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DetailHeaderBar(
                        title: sim.name,
                        badge: badge,
                        metaParts: metaParts
                    )

                    HStack {
                        if sim.lease != nil {
                            Button("Force Release…", role: .destructive) { confirmRelease = true }
                        } else {
                            Button("Slim") {
                                runGardenAction("Slimming \(sim.name)…") {
                                    _ = try SimulatorPool.slim(udidOrName: sim.id)
                                }
                            }
                            .disabled(sim.booted)
                            Button("Erase…", role: .destructive) { confirmErase = true }
                                .disabled(sim.booted)
                        }
                        Button("Slim All…") { confirmSlim = true }
                    }
                    .disabled(busyAction != nil)
                    .padding(.vertical, Style.spaceMD)

                    if let errorMessage {
                        HStack(spacing: Style.spaceMD) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(Style.glyph)
                                .foregroundStyle(Style.bad)
                            Text(errorMessage)
                                .font(Style.mono)
                                .foregroundStyle(Style.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Dismiss") { self.errorMessage = nil }
                                .buttonStyle(.link)
                                .font(Style.subbody)
                        }
                        .padding(Style.spaceMD)
                        .background(Style.inset, in: RoundedRectangle(cornerRadius: Style.radiusSM, style: .continuous))
                        .padding(.top, Style.spaceMD)
                    }

                    FlatSection(title: "Now") {
                        VStack(spacing: 0) {
                            if let lease = sim.lease {
                                HairlineRule()
                                KeyValueRow(key: "Project", value: lease.project)
                                HairlineRule()
                                KeyValueRow(key: "Purpose", value: lease.purpose.isEmpty ? "—" : lease.purpose)
                                HairlineRule()
                                KeyValueRow(key: "Elapsed", value: formatClock(lease.elapsedSeconds(at: context.date)))
                                HairlineRule()
                                KeyValueRow(
                                    key: "Holder PID",
                                    value: "\(lease.holderPid) (\(lease.isHolderAlive ? "alive" : "stale"))",
                                    isMono: true
                                )
                                HairlineRule()
                            } else {
                                HairlineRule()
                                KeyValueRow(key: "Status", value: sim.booted ? "Booted (unleased)" : "Shut down · Ready")
                                HairlineRule()
                                KeyValueRow(key: "Device", value: sim.displayDevice)
                                HairlineRule()
                                KeyValueRow(key: "Disk usage", value: sim.formattedSize ?? "—")
                                HairlineRule()
                            }
                        }
                    }

                    if let busyAction {
                        Text(busyAction)
                            .font(Style.subbody)
                            .foregroundStyle(Style.secondary)
                            .padding(.top, Style.spaceMD)
                    }
                }
                .padding(.horizontal, Style.gutter)
                .padding(.top, Style.spaceMD)
                .padding(.bottom, Style.space2XL)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Style.canvas)
            .toolbar { toolbarContent }
            .confirmationDialog("Slim all simulators?", isPresented: $confirmSlim) {
                Button("Slim All") {
                    runGardenAction("Slimming all simulators…") {
                        _ = try SimulatorPool.slimAll()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Force release \(sim.name)?",
                isPresented: $confirmRelease,
                titleVisibility: .visible
            ) {
                Button("Force Release", role: .destructive) {
                    runGardenAction("Releasing \(sim.name)…") {
                        _ = try SimulatorPool.forceRelease(udidOrName: sim.id)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Ends the current lease and shuts the simulator down via garden.py.")
            }
            .confirmationDialog(
                "Erase \(sim.name)?",
                isPresented: $confirmErase,
                titleVisibility: .visible
            ) {
                Button("Erase", role: .destructive) {
                    runGardenAction("Erasing \(sim.name)…") {
                        _ = try SimulatorPool.erase(udidOrName: sim.id)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes every project's installed apps and sign-ins from \(sim.name).")
            }
        }
    }

    private var badge: DetailBadge {
        if let lease = sim.lease {
            return lease.isHolderAlive
                ? DetailBadge(text: "In Use", tone: .active)
                : DetailBadge(text: "Stale Lease", tone: .bad)
        }
        return DetailBadge(text: "Free", tone: .good)
    }

    private var metaParts: [String] {
        var parts = [sim.displayDevice]
        if let size = sim.formattedSize { parts.append(size) }
        if let lease = sim.lease { parts.append("PID \(lease.holderPid)") }
        return parts
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToTrailingEdge()
        MainButtonGap()

        ToolbarItem(placement: .automatic) {
            Button("Open Simulator") {
                do {
                    try SimulatorPool.openSimulator(udid: sim.id)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func runGardenAction(_ label: String, work: @escaping @Sendable () throws -> Void) {
        busyAction = label
        errorMessage = nil
        Task.detached {
            do {
                try work()
                await MainActor.run {
                    busyAction = nil
                    model.reloadSimulatorPool()
                }
            } catch {
                await MainActor.run {
                    busyAction = nil
                    errorMessage = error.localizedDescription
                    model.reloadSimulatorPool()
                }
            }
        }
    }

    private func formatClock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: - Simulator Queue Waiter Detail

struct SimulatorWaiterDetailView: View {
    let waiter: SimulatorWaiter

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DetailHeaderBar(
                        title: waiter.project,
                        badge: DetailBadge(text: "Waiting in Queue", tone: .warn),
                        metaParts: [
                            waiter.deviceClass.lowercased() == "ipad" ? "iPad" : "iPhone",
                            waiter.purpose.isEmpty ? "Simulator requested" : waiter.purpose
                        ]
                    )

                    FlatSection(title: "Request", note: "FIFO Queue") {
                        VStack(spacing: 0) {
                            HairlineRule()
                            KeyValueRow(key: "Project", value: waiter.project)
                            HairlineRule()
                            KeyValueRow(key: "Purpose", value: waiter.purpose.isEmpty ? "—" : waiter.purpose)
                            HairlineRule()
                            KeyValueRow(key: "Device class", value: waiter.deviceClass)
                            HairlineRule()
                            let sec = waiter.waitingSeconds(at: context.date)
                            KeyValueRow(key: "Waiting", value: String(format: "%d:%02d", sec / 60, sec % 60))
                            HairlineRule()
                        }
                    }
                }
                .padding(.horizontal, Style.gutter)
                .padding(.top, Style.spaceMD)
                .padding(.bottom, Style.space2XL)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Style.canvas)
        }
    }
}

// MARK: - Local CLI Job Detail

struct JobDetailView: View {
    let job: JobRecord
    @Bindable var model: TestFleetModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DetailHeaderBar(
                        title: job.title,
                        badge: badge(at: context.date),
                        metaParts: metaParts(at: context.date)
                    )

                    FlatSection(title: "Progress", note: progressSummary(at: context.date)) {
                        if let fraction = job.progressFraction {
                            ProgressLine(fraction: fraction)
                                .padding(.bottom, Style.spaceLG)
                        }

                        let lines = logLines
                        if !lines.isEmpty {
                            LogConsole(lines: lines)
                        } else {
                            Text("Waiting for output…")
                                .font(Style.mono)
                                .foregroundStyle(Style.tertiary)
                                .padding(.vertical, Style.spaceSM)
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
                    if let path = job.logPath {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: path))
                        } label: {
                            ToolbarIconLabel(title: "Open Log", systemImage: "doc.text")
                        }
                        .help("Open full log file")
                    }
                }
                MainButtonGap()
                ToolbarItemGroup(placement: .automatic) {
                    if job.status == .running {
                        Button("Stop Job") { model.cancelJob(job) }
                    } else {
                        Button("Dismiss") {
                            model.dismissJob(job)
                            model.detailSelection = model.defaultDetailSelection(for: model.selection)
                        }
                    }
                }
            }
        }
    }

    private func badge(at now: Date) -> DetailBadge {
        switch job.status {
        case .running:
            if let f = job.progressFraction {
                return DetailBadge(text: "Running · \(Int((f * 100).rounded()))%", tone: .active)
            }
            return DetailBadge(text: "Running", tone: .active)
        case .succeeded:
            return DetailBadge(text: "Done", tone: .good)
        case .failed:
            return DetailBadge(text: "Failed", tone: .bad)
        case .cancelled:
            return DetailBadge(text: "Stopped", tone: .neutral)
        }
    }

    private func metaParts(at now: Date) -> [String] {
        var parts = [job.appName, job.source]
        let elapsed = formatElapsed(job.elapsedSeconds(at: now))
        if let eta = job.formattedETA(at: now) {
            parts.append("Elapsed \(elapsed) (\(eta))")
        } else {
            parts.append("Elapsed \(elapsed)")
        }
        return parts
    }

    private func progressSummary(at now: Date) -> String {
        if let cur = job.current, let tot = job.total, tot > 0 {
            return "\(cur.formatted()) / \(tot.formatted())"
        }
        return formatElapsed(job.elapsedSeconds(at: now))
    }

    private var logLines: [String] {
        guard let path = job.logPath else {
            return job.lastLine.map { [$0] } ?? []
        }
        let raw = JobStore.tailLog(path: path, maxBytes: 16_384, maxLines: 120)
        if raw.isEmpty {
            return job.lastLine.map { [$0] } ?? []
        }
        return raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private func formatElapsed(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
