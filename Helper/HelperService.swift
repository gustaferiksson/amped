import Foundation

final class HelperService: NSObject, HelperProtocol {
    // Main queue only. The connection that turned disablesleep on; losing it means Amped died without turning it off.
    private static var holder: HelperService?

    func setDisableSleep(_ enabled: Bool, withReply reply: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            let succeeded = Self.runPmset(disableSleep: enabled)
            if succeeded { Self.holder = enabled ? self : nil }
            reply(succeeded)
        }
    }

    func connectionEnded() {
        if Self.holder === self { Self.releaseSleep() }
    }

    static func releaseSleep() {
        guard holder != nil, runPmset(disableSleep: false) else { return }
        holder = nil
    }

    private static func runPmset(disableSleep: Bool) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-a", "disablesleep", disableSleep ? "1" : "0"]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    func ping(withReply reply: @escaping () -> Void) {
        reply()
    }
}

final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private var liveConnections = 0
    private var pendingExit: DispatchWorkItem?

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard CodeSigning.currentCodeIsIntact() else { exit(0) }
        if let requirement = CodeSigning.sameTeamRequirement(identifier: HelperConstants.appIdentifier) {
            connection.setCodeSigningRequirement(requirement)
        }
        connection.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        let service = HelperService()
        connection.exportedObject = service
        connection.invalidationHandler = { [weak self] in
            DispatchQueue.main.async {
                service.connectionEnded()
                self?.connectionEnded()
            }
        }
        DispatchQueue.main.async { self.connectionStarted() }
        connection.resume()
        return true
    }

    private func connectionStarted() {
        liveConnections += 1
        pendingExit?.cancel()
    }

    // Exit when idle so launchd respawns us from the current bundle after an update; 30s clears its ~10s respawn throttle.
    private func connectionEnded() {
        liveConnections -= 1
        guard liveConnections == 0 else { return }
        let exitWork = DispatchWorkItem { exit(0) }
        pendingExit = exitWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: exitWork)
    }
}
