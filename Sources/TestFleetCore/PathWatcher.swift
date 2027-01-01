import Darwin
import Foundation

/// Watches a directory for file writes/renames/deletes (catching atomic temp+rename writes)
/// and invokes a debounced callback on the main actor.
public final class PathWatcher: @unchecked Sendable {
    private let source: DispatchSourceFileSystemObject
    private let queue: DispatchQueue
    private var debounceWork: DispatchWorkItem?
    private let lock = NSLock()
    private let debounceInterval: TimeInterval
    private let onChange: @MainActor @Sendable () -> Void

    public init?(
        directoryPath: String,
        debounce: TimeInterval = 0.15,
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        let fd = open(directoryPath, O_EVTONLY)
        guard fd >= 0 else { return nil }
        self.queue = DispatchQueue(label: "local.testfleet.watcher.\(UUID().uuidString)", qos: .utility)
        self.debounceInterval = debounce
        self.onChange = onChange
        self.source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.scheduleCallback()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
    }

    private func scheduleCallback() {
        lock.lock()
        debounceWork?.cancel()
        let callback = onChange
        let item = DispatchWorkItem {
            Task { @MainActor in
                callback()
            }
        }
        debounceWork = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }

    deinit {
        lock.lock()
        debounceWork?.cancel()
        debounceWork = nil
        lock.unlock()
        source.cancel()
    }
}
