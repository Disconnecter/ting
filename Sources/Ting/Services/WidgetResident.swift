import Foundation
import Darwin
import os
import TingWidga

/// The block definitions that panel records are bound with, read by the stdout reader off
/// the main thread.
final class WidgetPanelDefinitions: Sendable {
    private let lock = OSAllocatedUnfairLock<[String: WidgetDefinition]>(initialState: [:])

    func set(_ definitions: [String: WidgetDefinition]) { lock.withLock { $0 = definitions } }
    func get() -> [String: WidgetDefinition] { lock.withLock { $0 } }

    /// Binds a record for display; nil when it has no data, no definition or does not bind.
    func bind(_ item: WidgetPanelData) -> WidgetSnapshot? {
        guard let data = item.data, let widget = lock.withLock({ $0[item.id] }) else { return nil }
        return try? WidgetSnapshot(widget: widget, data: data)
    }
}

/// One child owned by this Ting process.
@MainActor final class WidgetResident {
    private var child: Process?
    // A previous process may still be draining writes during recovery.
    private struct Control {
        let input: FileHandle
        let writer = DispatchQueue(label: "io.bobuk.ting.widga.control", qos: .utility)
        let slots = DispatchSemaphore(value: 64)
    }
    private var stopping = false
    var onStatus: (([String: WidgetRuntimeState]) -> Void)?
    /// A panel record, already bound off the main thread (nil when it does not bind).
    var onPanelData: ((WidgetPanelData, WidgetSnapshot?) -> Void)?
    let panelDefinitions = WidgetPanelDefinitions()
    private let readDock: @Sendable (Set<String>) async throws -> [String: Data]
    /// How long `stop` waits for a clean exit before TERM. Tests of the clean exit allow more on a busy Mac.
    private let stopGrace: TimeInterval

    init(stopGrace: TimeInterval = 1.5,
         readDock: @escaping @Sendable (Set<String>) async throws -> [String: Data] = { [dock = DockBadges()] ids in
        try await dock.read(ids)
    }) {
        self.stopGrace = stopGrace
        self.readDock = readDock
    }

    var badgeIDs: () -> Set<String> = { [] }
    private var badgeTask: Task<Void, Never>?
    private var statusReader: Task<Void, Never>?
    var onExit: ((_ intentional: Bool) -> Void)?
    var isStopping: Bool { stopping && isRunning }
    private var control: Control?
    private(set) var lastTerminationStatus: Int32?
    var isRunning: Bool { child?.isRunning == true }

    static var executable: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("ting-widgets")
    }

    func start(helper: URL, widgets: URL, micro: URL, maxTimeout: Int, disabled: Set<String> = [],
               suppressedFailures: Set<String> = [], hidden: Set<String> = [],
               approvals: URL = MicroAppApprovalStore.defaultURL()) throws {
        guard !isRunning else { return }
        lastTerminationStatus = nil
        let process = Process()
        process.executableURL = helper
        process.arguments = ["resident", String(ProcessInfo.processInfo.processIdentifier),
                             widgets.path, micro.path, String(maxTimeout), disabled.sorted().joined(separator: ","),
                             approvals.path, suppressedFailures.sorted().joined(separator: ","), hidden.sorted().joined(separator: ",")]
        let controlPipe = Pipe()
        guard fcntl(controlPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        stopping = false
        process.standardInput = controlPipe
        let statusPipe = Pipe()
        process.standardOutput = statusPipe
        process.terminationHandler = { [weak self] finished in
            // Run before recovery, off the UI thread, even if a replacement
            // resident has already been requested.
            if finished.terminationReason == .uncaughtSignal || finished.terminationStatus != 0 {
                Self.stopSession(finished.processIdentifier)
            }
            Task { @MainActor in
                guard let self, self.child === finished else { return }
                self.lastTerminationStatus = finished.terminationStatus
                self.statusReader?.cancel()
                self.statusReader = nil
                self.child = nil
                self.closeInput()
                self.onExit?(self.stopping)
            }
        }
        try process.run()
        control = Control(input: controlPipe.fileHandleForWriting)
        child = process
        let output = statusPipe.fileHandleForReading
        let definitions = panelDefinitions
        statusReader = Task.detached(priority: .utility) { [weak self] in
            defer { try? output.close() }
            do {
                var line = Data()
                for try await byte in output.bytes {
                    if Task.isCancelled { return }
                    if byte != 10 {
                        if line.count <= 65536 { line.append(byte) }
                        continue
                    }
                    defer { line.removeAll(keepingCapacity: true) }
                    guard line.count <= 65536 else {
                        NSLog("Widga status exceeds 64 KiB. Reduce the number of enabled blocks.")
                        continue
                    }
                    let decoder = JSONDecoder()
                    if let states = try? decoder.decode([String: WidgetRuntimeState].self, from: line) {
                        await self?.receive(states, from: process)
                    } else if let request = try? decoder.decode(WidgetBadgeRequest.self, from: line) {
                        await self?.requestBadges(request, from: process)
                    } else if let item = WidgetPanelData.decode(line: line) {
                        // Bind here, never on the main thread: an open panel only reads the result.
                        let snapshot = definitions.bind(item)
                        await self?.receive(item, snapshot: snapshot, from: process)
                    }
                }
            } catch { return }
        }
    }

    /// Each source program owns a separate process group. Its session survives the
    /// resident, so it also covers grandchildren whose parent is now launchd.
    /// Returns only when every killed program has stopped running (or after two
    /// seconds), so `onExit`, and any replacement it starts, comes after them.
    private nonisolated static func stopSession(_ session: pid_t) {
        guard session > 1, session != getsid(0) else { return }
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(count) * 2)
        let written = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard written > 0 else { return }
        var killed: [pid_t] = []
        for pid in pids.prefix(Int(written)) where pid > 1 && getsid(pid) == session {
            let group = getpgid(pid)
            if group > 1 && getsid(pid) == session {
                killpg(group, SIGKILL)
                killed.append(pid)
            }
        }
        // SIGKILL is delivered asynchronously; wait until the programs no longer run.
        for _ in 0..<200 where killed.contains(where: isExecuting) { usleep(10_000) }
    }

    /// True while `pid` exists and is not a zombie waiting to be reaped.
    nonisolated static func isExecuting(_ pid: pid_t) -> Bool {
        guard pid > 0, kill(pid, 0) == 0 else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_status != UInt32(SZOMB)
    }

    private func receive(_ states: [String: WidgetRuntimeState], from process: Process) {
        guard child === process, !stopping else { return }
        onStatus?(states)
    }

    private func receive(_ item: WidgetPanelData, snapshot: WidgetSnapshot?, from process: Process) {
        guard child === process, !stopping else { return }
        onPanelData?(item, snapshot)
    }

    // Keep draining status messages during AX calls. The resident awaits
    // only one batch, so a newer request supersedes any unfinished read.
    private func requestBadges(_ request: WidgetBadgeRequest, from process: Process) {
        guard child === process, !stopping else { return }
        badgeTask?.cancel()
        badgeTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.readBadges(request, from: process)
        }
    }

    /// Only read apps authorized by the current, enabled layout. A helper cannot
    /// select arbitrary Dock items or request macOS permissions.
    private func readBadges(_ request: WidgetBadgeRequest, from process: Process) async {
        guard child === process, !stopping else { return }
        let ids = badgeIDs()
        var response = WidgetBadgeResponse(badgeRequest: request.badgeRequest)
        if !ids.isEmpty {
            do { response.values = try await readDock(ids) }
            catch { response.failure = (error as? WidgetError)?.category ?? .dockUnavailable }
        }
        guard !Task.isCancelled, child === process, !stopping else { return }
        let active = badgeIDs()
        response.values = response.values.filter { active.contains($0.key) }
        send(.badges(response))
    }

    @discardableResult
    func send(_ command: WidgetCommand) -> Bool {
        guard var body = try? JSONEncoder().encode(command) else { return false }
        if body.count > WidgetCommand.byteLimit {
            guard case .badges(let response) = command else {
                NSLog("Widga control message exceeds 64 KiB (%ld bytes)", body.count)
                return false
            }
            var fallback = WidgetBadgeResponse(badgeRequest: response.badgeRequest)
            fallback.failure = .tooLarge
            return send(.badges(fallback))
        }
        guard let control, let process = child, process.isRunning else { return false }
        // Never block Ting or accumulate commands for a stalled child. Recovery
        // launches a new resident with the current configuration and approvals.
        guard control.slots.wait(timeout: .now()) == .success else {
            Self.abort(process)
            return false
        }
        body.append(10)
        control.writer.async { [body] in
            defer { control.slots.signal() }
            guard process.isRunning else { return }
            let timeout = DispatchWorkItem { Self.abort(process) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: timeout)
            defer { timeout.cancel() }
            do { try control.input.write(contentsOf: body) }
            catch { Self.abort(process) }
        }
        return true
    }

    private nonisolated static func abort(_ process: Process) {
        guard process.isRunning, process.processIdentifier > 1 else { return }
        kill(process.processIdentifier, SIGKILL)
    }

    private func closeInput() {
        badgeTask?.cancel()
        badgeTask = nil
        guard let control else { return }
        self.control = nil
        control.writer.async { try? control.input.close() }
    }

    func stop() {
        stopping = true
        closeInput() // EOF asks the resident to close all stream process groups.
        guard let child, child.isRunning else { return }
        // ChildProcess allows one second between TERM and KILL on cancellation.
        DispatchQueue.main.asyncAfter(deadline: .now() + stopGrace) {
            guard child.isRunning else { return }
            child.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.75) { Self.abort(child) }
        }
    }
}
