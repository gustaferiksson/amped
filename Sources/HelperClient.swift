import Foundation
import ServiceManagement

enum HelperState {
    case ready
    case needsApproval
    case notRegistered
    case unresponsive
}

private enum CallOutcome {
    case replied(Bool)
    case holding(NSXPCConnection)
    case dropped
    case timedOut

    var succeeded: Bool {
        if case .replied(true) = self { return true }
        if case .holding = self { return true }
        return false
    }
}

private enum AfterSuccess {
    case disconnect
    case stayConnected
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

private final class OutcomeBox: @unchecked Sendable {
    var value = CallOutcome.timedOut
}

@MainActor
final class HelperClient {
    static let shared = HelperClient()
    private init() {}

    private static let checkedBuildKey = "helperCheckedBuild"

    private var checking: Task<HelperState, Never>?
    private var sleepHold: NSXPCConnection?

    private var service: SMAppService { SMAppService.daemon(plistName: HelperConstants.plistName) }
    private var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    var registrationState: HelperState {
        let status = service.status
        if status == .enabled { return .ready }
        if status == .requiresApproval { return .needsApproval }
        return .notRegistered
    }

    @discardableResult
    func register() -> SMAppService.Status {
        try? service.register()
        UserDefaults.standard.set(currentBuild, forKey: Self.checkedBuildKey)
        return service.status
    }

    func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func checkForThisBuild() async -> HelperState {
        if let checking { return await checking.value }
        let task = Task { await recoverIfNeeded() }
        checking = task
        let state = await task.value
        checking = nil
        return state
    }

    // After an update SMAppService still reports .enabled but launchd refuses to spawn the new helper (needs LWCR update) until the app registers it again.
    private func recoverIfNeeded() async -> HelperState {
        guard service.status == .enabled else { return registrationState }
        guard UserDefaults.standard.string(forKey: Self.checkedBuildKey) != currentBuild else { return .ready }

        if await responds() {
            UserDefaults.standard.set(currentBuild, forKey: Self.checkedBuildKey)
            return .ready
        }

        UserDefaults.standard.set(currentBuild, forKey: Self.checkedBuildKey)
        // Unregister then register left the helper unregistered after the 0.4.0 update; register alone resubmits the launchd job.
        register()
        guard service.status == .enabled else { return registrationState }
        return await responds() ? .ready : .unresponsive
    }

    func setDisableSleep(_ enabled: Bool) async -> Bool {
        guard service.status == .enabled else { return false }
        let outcome = await callWithRetry(afterSuccess: enabled ? .stayConnected : .disconnect) { proxy, reply in
            proxy.setDisableSleep(enabled, withReply: reply)
        }
        guard outcome.succeeded else { return false }

        sleepHold?.invalidate()
        sleepHold = nil
        if case .holding(let connection) = outcome { sleepHold = connection }
        return true
    }

    // Quit can't await, so this blocks; the timeout fires off the main queue, so it can't deadlock there.
    func setDisableSleepBlocking(_ enabled: Bool) -> Bool {
        guard service.status == .enabled else { return false }
        let invoke: @Sendable (HelperProtocol, @escaping @Sendable (Bool) -> Void) -> Void = { proxy, reply in
            proxy.setDisableSleep(enabled, withReply: reply)
        }

        let first = callBlocking(invoke)
        guard case .dropped = first else { return first.succeeded }
        Thread.sleep(forTimeInterval: 0.3)
        return callBlocking(invoke).succeeded
    }

    private func responds() async -> Bool {
        let outcome = await callWithRetry { proxy, reply in proxy.ping { reply(true) } }
        return outcome.succeeded
    }

    // A stale helper drops its first connection and launchd then spawns the current one; a timeout is never retried.
    private func callWithRetry(
        afterSuccess: AfterSuccess = .disconnect,
        _ invoke: @escaping @Sendable (HelperProtocol, @escaping @Sendable (Bool) -> Void) -> Void
    ) async -> CallOutcome {
        let first = await callAsync(afterSuccess, invoke)
        guard case .dropped = first else { return first }
        try? await Task.sleep(for: .milliseconds(300))
        return await callAsync(afterSuccess, invoke)
    }

    private func callAsync(
        _ afterSuccess: AfterSuccess,
        _ invoke: @escaping @Sendable (HelperProtocol, @escaping @Sendable (Bool) -> Void) -> Void
    ) async -> CallOutcome {
        await withCheckedContinuation { continuation in
            call(afterSuccess, invoke) { continuation.resume(returning: $0) }
        }
    }

    private func callBlocking(_ invoke: @escaping @Sendable (HelperProtocol, @escaping @Sendable (Bool) -> Void) -> Void) -> CallOutcome {
        let semaphore = DispatchSemaphore(value: 0)
        let box = OutcomeBox()
        call(.disconnect, invoke) {
            box.value = $0
            semaphore.signal()
        }
        semaphore.wait()
        return box.value
    }

    private nonisolated func call(
        _ afterSuccess: AfterSuccess,
        _ invoke: @escaping @Sendable (HelperProtocol, @escaping @Sendable (Bool) -> Void) -> Void,
        completion: @escaping @Sendable (CallOutcome) -> Void
    ) {
        nonisolated(unsafe) let connection = NSXPCConnection(machServiceName: HelperConstants.machServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
        if let requirement = CodeSigning.sameTeamRequirement(identifier: HelperConstants.helperIdentifier) {
            connection.setCodeSigningRequirement(requirement)
        }

        let once = Once()
        let finish: @Sendable (CallOutcome) -> Void = { outcome in
            guard once.claim() else { return }
            if case .holding = outcome {} else { connection.invalidate() }
            completion(outcome)
        }
        connection.interruptionHandler = { finish(.dropped) }
        connection.invalidationHandler = { finish(.dropped) }
        connection.resume()

        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in finish(.dropped) }) as? HelperProtocol else {
            finish(.dropped)
            return
        }

        invoke(proxy) { finish($0 && afterSuccess == .stayConnected ? .holding(connection) : .replied($0)) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { finish(.timedOut) }
    }
}
