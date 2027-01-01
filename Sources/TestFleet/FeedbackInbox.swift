import SwiftUI
import AppKit

private struct Inbox: Decodable {
    struct Report: Decodable, Identifiable {
        let id, source, app, build, date, device, note: String
        let images: [String]
    }
    let reports: [Report]
    let apple: String
}

struct FeedbackInbox: View {
    @Environment(\.dismiss) private var dismiss
    @State private var inbox: Inbox?
    @State private var selection: String?
    private let root = URL.homeDirectory.appending(path: ".local/state/testfleet/feedback")

    private func reload() {
        do {
            let data = try Data(contentsOf: root.appending(path: "index.json"))
            let next = try JSONDecoder().decode(Inbox.self, from: data)
            inbox = next
            if !next.reports.contains(where: { $0.id == selection }) {
                selection = next.reports.first?.id
            }
        } catch { inbox = nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Feedback", systemImage: "bubble.left.and.exclamationmark.bubble.right").font(.headline)
                Spacer()
                if let inbox { Text(inbox.apple).foregroundStyle(.secondary) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            if let inbox, !inbox.reports.isEmpty {
                HStack(spacing: 0) {
                    List(inbox.reports, selection: $selection) { r in
                        VStack(alignment:.leading, spacing:5) {
                            Text(r.app).font(.headline)
                            Text(r.source + " · Build " + r.build)
                            Text(r.note.isEmpty ? "Screenshot" : r.note).lineLimit(2).foregroundStyle(.secondary)
                        }.padding(.vertical,6).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle()).tag(r.id)
                    }.frame(width:245)
                    Divider()
                    if let r = inbox.reports.first(where: { $0.id == selection }) {
                        ScrollView {
                            VStack(alignment:.leading, spacing:12) {
                                Text(r.app + " · Build " + r.build).font(.title2.bold())
                                Text(r.device + " · " + String(r.date.prefix(10)) + " · " + r.id.prefix(8).uppercased()).foregroundStyle(.secondary)
                                Text(r.note).textSelection(.enabled)
                                ForEach(r.images,id:\.self) { name in
                                    if !name.contains("/"), let image = NSImage(contentsOf:root.appending(path:name)) {
                                        Image(nsImage:image).resizable().scaledToFit().frame(maxHeight:560).clipShape(RoundedRectangle(cornerRadius:10))
                                    }
                                }
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(20)
                        }.id(r.id)
                    }
                }
            } else {
                ContentUnavailableView(inbox == nil ? "Waiting for feedback sync" : "No reports yet",systemImage:"tray")
            }
        }.frame(width:810,height:580)
        .task {
            while !Task.isCancelled {
                reload()
                try? await Task.sleep(for:.seconds(15))
            }
        }
    }
}
